import Darwin
import Foundation
import Testing

@_spi(Verification) @testable import CoreAIBackend

let performanceInputsPath = ProcessInfo.processInfo.environment["COREAI_PERFORMANCE_INPUTS"] ?? ""

@Suite(.serialized, .timeLimit(.minutes(120)))
struct PerformanceTests {
    static func machine() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0, size < 1_024 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "unknown" }
        let model = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return "\(model), \(ProcessInfo.processInfo.physicalMemory >> 30) GiB"
    }

    static func memory() -> [String: Any] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        func field<T>(_ path: KeyPath<task_vm_info_data_t, T>) -> T? {
            guard status == KERN_SUCCESS, let offset = MemoryLayout<task_vm_info_data_t>.offset(of: path),
                Int(count) * MemoryLayout<integer_t>.size >= offset + MemoryLayout<T>.size
            else { return nil }
            return info[keyPath: path]
        }
        var usage = rusage()
        return [
            "resident_size": PerformanceProcess.null(field(\.resident_size)),
            "phys_footprint": PerformanceProcess.null(field(\.phys_footprint)),
            "max_resident_size": PerformanceProcess.null(
                getrusage(RUSAGE_SELF, &usage) == 0 ? Int(usage.ru_maxrss) : nil),
            "lifetime_peak_footprint": PerformanceProcess.null(field(\.ledger_phys_footprint_peak).map { max(0, $0) }),
        ]
    }

    static func converse(
        _ engine: Engine, drafter: MTPDrafter?, input: [Int32], outputTokens count: Int,
        choose: @escaping (UnsafeBufferPointer<Float16>) -> Int32
    ) async -> ConversationLog {
        var log = ConversationLog()
        engine.reset()
        log.capacityStart = engine.kvCapacity
        let before = engine.stats
        let start = ContinuousClock.now
        do {
            if let drafter {
                let run = try await engine.generateSpeculatively(
                    input, maxTokens: count, stopTokens: [], hiddenOutput: MTPDrafter.hiddenOutput,
                    maxDrafts: drafter.draftCount, copies: MTPDrafter.copies,
                    drafter: { request in
                        let confirmed = log.tokens.count
                        let drafts = try await drafter.draft(request)
                        log.calls.append((confirmed, drafts))
                        return drafts
                    },
                    choose: { logits in
                        if log.prefill == nil { log.prefill = ContinuousClock.now - start }
                        return choose(logits)
                    },
                    onToken: { log.confirm($0, at: ContinuousClock.now - start) })
                log.speculation = run
            } else {
                try await engine.prefill(input, usePrefillFunction: true)
                log.prefill = ContinuousClock.now - start
                while log.tokens.count < count {
                    if let last = log.tokens.last { try await engine.step(last) }
                    let token = engine.withLogits(choose)
                    log.confirm(token, at: ContinuousClock.now - start)
                }
                log.steps = (
                    engine.stats.decodeTokens - before.decodeTokens, engine.stats.decodeSeconds - before.decodeSeconds
                )
            }
        } catch {
            log.error = String(describing: error)
        }
        log.capacityEnd = engine.kvCapacity
        return log
    }

    @Test(
        "One process of the performance plan runs its conversations in the planned order, confirms 256 output tokens in each and writes one record line per conversation and one for the process",
        .enabled(if: !performanceInputsPath.isEmpty))
    func oneProcessOfThePlan() async throws {
        let environment = ProcessInfo.processInfo.environment
        func required(_ name: String) throws -> String {
            try #require(environment[name].flatMap { $0.isEmpty ? nil : $0 }, "\(name) must be set")
        }
        let cold = environment["COREAI_PERFORMANCE_COLD"] != nil
        let mode = environment["COREAI_PERFORMANCE_MODE"] ?? "greedy"
        let sampling = mode == "sampling"
        try #require(
            mode == "greedy" || (sampling && !cold),
            "COREAI_PERFORMANCE_MODE must be greedy or sampling, and greedy with COREAI_PERFORMANCE_COLD")
        let round = try cold ? 0 : #require(Int(required("COREAI_PERFORMANCE_ROUND")))
        try #require(
            cold ? environment["COREAI_PERFORMANCE_ROUND"] == nil : (1...(sampling ? 1 : 3)).contains(round),
            "COREAI_PERFORMANCE_ROUND must be 1, 2 or 3 (1 with sampling), and unset with COREAI_PERFORMANCE_COLD")
        let recordsURL = URL(filePath: try required("COREAI_PERFORMANCE_RECORDS"))
        try #require(
            !FileManager.default.fileExists(atPath: recordsURL.path(percentEncoded: false)),
            "The records file already exists")
        #if DEBUG
            let build = "debug"
        #else
            let build = "release"
        #endif
        let context = try [
            "commit": required("COREAI_PERFORMANCE_COMMIT"),
            "model_revision": required("COREAI_PERFORMANCE_MODEL_REVISION"), "build": build,
            "os_build": ProcessInfo.processInfo.operatingSystemVersionString, "machine": Self.machine(),
        ]
        let bundle = try ModelBundle(url: URL(filePath: required("COREAI_PERFORMANCE_BUNDLE")))
        try #require(bundle.sourceModelID == "google/gemma-4-31B-it")
        let mainHash = try #require(bundle.mainHash, "The bundle has no main.hash")
        let drafterURL = environment["COREAI_PERFORMANCE_DRAFTER"].map { URL(filePath: $0) }
        let drafterHash = try drafterURL.map {
            try Data(contentsOf: $0.appending(path: "main.hash")).map { String(format: "%02x", $0) }.joined()
        }
        let plan = try PerformancePlan.load(repository: URL(filePath: required("COREAI_PERFORMANCE_REPOSITORY")))
        let inputs = try plan.check(
            EvaluationItem.read(Data(contentsOf: URL(filePath: performanceInputsPath)), vocabulary: bundle.vocabSize))

        var drafter: (drafter: MTPDrafter, stats: Engine.LoadStats)?
        if let drafterURL { drafter = try await MTPDrafter.load(contentsOf: drafterURL, function: "draft_7") }
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try #require(drafter != nil || engine.hasPrefillFunction, "Without speculation the bundle needs prefill")
        let unplanned = PerformanceProcess.unplannedLoads(
            [("main", engine.loadStats)] + (drafter.map { [("drafter", $0.stats)] } ?? []), cold: cold)
        let process = PerformanceProcess(
            plan: plan, mainHash: mainHash, drafterHash: drafterHash, draftCount: drafter?.drafter.draftCount ?? 0,
            sampling: sampling, round: round)
        let setting = SamplingSetting(seed: plan.constants.seed)
        try Data().write(to: recordsURL, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: recordsURL)
        var failed: [String] = []
        for slot in unplanned.isEmpty ? plan.schedule(round: round, sampling: sampling) : [] {
            if Task.isCancelled { break }
            let input = try #require(inputs[slot.input])
            var greedy = Sampler(mode: .greedy)
            var chooser = ItemChooser(setting, item: 0)
            var log = await Self.converse(
                engine, drafter: drafter?.drafter, input: input, outputTokens: plan.constants.maxNewTokens,
                choose: sampling ? { chooser.next($0) } : { greedy.next($0) })
            if !chooser.finite {
                log.error = log.error ?? "A logits row had a non-finite value, so the sampler was not called from it on"
            }
            let row = process.conversation(slot, input: input, log: log)
            try file.write(contentsOf: PerformanceProcess.line(row))
            if row["error"] is String || log.tokens.count != plan.constants.maxNewTokens {
                failed.append("\(slot.length)/\(slot.position)")
            }
            if !chooser.finite { break }
        }
        let loads: [String: Any] = [
            "main": PerformanceProcess.load(engine.loadStats),
            "drafter": PerformanceProcess.null(drafter.map { PerformanceProcess.load($0.stats) }),
        ]
        try file.write(
            contentsOf: PerformanceProcess.line(
                process.process(
                    environment: context,
                    sampler: sampling
                        ? "Sampler(mode: \(setting.sampler(item: 0).mode), temperature: \(SamplingSetting.temperature))"
                        : nil,
                    loads: loads, memory: Self.memory())))
        print(
            "performance mode=\(mode) round=\(round) speculative=\(drafter != nil) unplanned_loads=\(unplanned) failed=\(failed)"
        )
        try Task.checkCancellation()
        #expect(unplanned.isEmpty, "The specialization cache of these assets is not as planned: \(unplanned)")
        #expect(failed.isEmpty, "Conversations without 256 confirmed tokens or with an error: \(failed)")
    }
}
