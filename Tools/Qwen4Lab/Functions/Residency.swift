import Foundation

struct Residency {
    let directory: URL

    func capture(_ phase: String) throws {
        let started = ContinuousClock.now
        let rss = try read("/bin/ps", ["-o", "rss=", "-p", String(ProcessInfo.processInfo.processIdentifier)])
        let vm = try read("/usr/bin/vm_stat", [])
        let gpu = try read("/usr/sbin/ioreg", ["-r", "-a", "-c", "AGXAccelerator", "-d", "1"])
        guard let devices = try PropertyListSerialization.propertyList(from: gpu, format: nil) as? [[String: Any]],
            devices.count == 1, let stats = devices.first?["PerformanceStatistics"] as? [String: Any],
            let usage = stats["In use system memory"] as? UInt64
        else { throw Problem.invalid("Expected one GPU with usage counters") }
        let sample: [String: Any] = [
            "phase": phase, "rss": rss, "vm": vm, "gpu": usage,
            "durationMS": (ContinuousClock.now - started) / .milliseconds(1),
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: sample, format: .binary, options: 0)
        try data.write(to: directory.appending(path: phase + ".plist"), options: .withoutOverwriting)
    }

    private func read(_ executable: String, _ arguments: [String]) throws -> Data {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        try task.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0, !output.isEmpty else { throw Problem.invalid("Missing memory counters") }
        return output
    }
}
