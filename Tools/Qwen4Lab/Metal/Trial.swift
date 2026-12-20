import Foundation
import Metal

@main
struct Trial {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary

    init(_ source: URL) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        device = gpu
        self.queue = queue
        library = try gpu.makeLibrary(URL: source)
    }

    func buffer(_ url: URL, _ size: Int) throws -> MTLBuffer {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == size, let buffer = device.makeBuffer(length: size, options: .storageModeShared)
        else { throw CocoaError(.fileReadCorruptFile) }
        data.copyBytes(to: buffer.contents().assumingMemoryBound(to: UInt8.self), count: size)
        return buffer
    }

    func measure(_ plans: [(String, Int)], _ inputs: [MTLBuffer], _ length: Int, _ dims: SIMD2<UInt32>, _ out: URL)
        throws
    {
        let pipes = try plans.map { name, _ in
            guard let function = library.makeFunction(name: name) else { throw CocoaError(.featureUnsupported) }
            let pipeline = try device.makeComputePipelineState(function: function)
            guard pipeline.threadExecutionWidth == 32, pipeline.maxTotalThreadsPerThreadgroup >= 128 else {
                throw CocoaError(.featureUnsupported)
            }
            return pipeline
        }
        guard let result = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw CocoaError(.fileReadTooLarge)
        }
        var recorded = [String: [Double]]()
        for step in 0..<42 {
            for offset in plans.indices {
                let index = (step + offset) % plans.count
                let (name, count) = plans[index]
                memset(result.contents(), 255, result.length)
                let repetitions = step < 6 ? 1 : 16
                guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
                    throw CocoaError(.featureUnsupported)
                }
                encoder.setComputePipelineState(pipes[index])
                for (i, buffer) in (inputs + [result]).enumerated() {
                    encoder.setBuffer(buffer, offset: 0, index: i)
                }
                var dimensions = dims
                encoder.setBytes(&dimensions, length: MemoryLayout.size(ofValue: dimensions), index: inputs.count + 1)
                for _ in 0..<repetitions {
                    encoder.dispatchThreads(
                        MTLSize(width: count, height: 1, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
                }
                encoder.endEncoding()
                command.commit()
                command.waitUntilCompleted()
                let elapsed = (command.gpuEndTime - command.gpuStartTime) * 1e6 / Double(repetitions)
                guard command.status == .completed, command.error == nil, elapsed.isFinite, elapsed > 0,
                    ProcessInfo.processInfo.thermalState.rawValue < 2
                else { throw CocoaError(.fileReadUnknown) }
                let url = out.appending(path: name + ".bin")
                let bytes = Data(bytes: result.contents(), count: length)
                if step == 0 {
                    try bytes.write(to: url, options: .withoutOverwriting)
                } else if try Data(contentsOf: url) != bytes {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if step >= 6 { recorded[name, default: []].append(elapsed) }
            }
        }
        try JSONEncoder().encode(recorded).write(to: out.appending(path: "gpu.json"), options: .withoutOverwriting)
    }

    func experts(_ folder: URL, _ out: URL, _ width: Int, _ rows: Int) throws {
        guard [512, 2048].contains(width), (1...2048).contains(rows) else { throw CocoaError(.fileReadCorruptFile) }
        let name = width == 512 ? "down_proj" : "gate_up_proj"
        let codes = try buffer(folder.appending(path: name + ".q4"), 256 * rows * (width / 256) * 144)
        let values = try buffer(folder.appending(path: name + ".x"), width * (width == 512 ? 8 : 1) * 4)
        let routes = try buffer(folder.appending(path: "routes"), 32)
        let ids = routes.contents().assumingMemoryBound(to: UInt32.self)
        guard (0..<8).allSatisfy({ ids[$0] < 256 }) else { throw CocoaError(.fileReadCorruptFile) }
        let plans = [("expert_one", 1), ("expert_two", 2), ("expert_four", 4)].map { name, size in
            (name, 8 * ((rows + size - 1) / size) * 32)
        }
        try measure(plans, [codes, values, routes], 8 * rows * 4, SIMD2(UInt32(width), UInt32(rows)), out)
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 6, let width = Int(args[4]), let rows = Int(args[5]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let bench = try Trial(URL(fileURLWithPath: args[1]))
        try bench.experts(URL(fileURLWithPath: args[2]), URL(fileURLWithPath: args[3]), width, rows)
    }
}
