#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <vector>

using Buffer = id<MTLBuffer>;
using Pipeline = id<MTLComputePipelineState>;
using Encoder = id<MTLComputeCommandEncoder>;

inline void require(bool condition, const char *description) {
    if (!condition) throw std::runtime_error(description);
}

struct Device {
    id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    id<MTLLibrary> lib;

    explicit Device(const char *source) {
        NSString *path = [NSString stringWithUTF8String:source];
        require(path && path.length, "Invalid path");
        auto url = [NSURL fileURLWithPath:path];
        NSError *error = nil;
        lib = [gpu newLibraryWithURL:url error:&error];
        require(queue && lib && !error, "Metal initialization failed");
    }

    Pipeline build(NSString *name) {
        NSError *error = nil;
        auto fn = [lib newFunctionWithName:name];
        require(fn != nil, "Missing kernel");
        auto p = [gpu newComputePipelineStateWithFunction:fn error:&error];
        require(p && !error && p.threadExecutionWidth == 32 && p.maxTotalThreadsPerThreadgroup >= 128,
                "Unsupported compute pipeline");
        return p;
    }

    Buffer allocate(size_t length) {
        auto ptr = [gpu newBufferWithLength:length options:MTLResourceStorageModeShared];
        require(ptr != nil, "Allocation failed");
        return ptr;
    }

    template<class F> double measure(int repeats, F encode) {
        @autoreleasepool {
            require(repeats > 0, "Expected repetitions");
            auto cmd = [queue commandBuffer];
            auto enc = [cmd computeCommandEncoder];
            require(cmd && enc, "Encoder unavailable");
            for (int i = 0; i < repeats; ++i) {
                if (i) [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
                encode(enc);
            }
            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            double us = (cmd.GPUEndTime - cmd.GPUStartTime) * 1e6 / repeats;
            require(cmd.status == MTLCommandBufferStatusCompleted && !cmd.error && std::isfinite(us) && us > 0,
                    "Invalid GPU measurement");
            require(NSProcessInfo.processInfo.thermalState < NSProcessInfoThermalStateSerious, "Thermal limit");
            return us;
        }
    }
};

inline void launch(Encoder enc, Pipeline pipeline, size_t threads) {
    [enc setComputePipelineState:pipeline];
    [enc dispatchThreads:MTLSizeMake(threads,1,1) threadsPerThreadgroup:MTLSizeMake(128,1,1)];
}

inline double median(std::vector<double> times) {
    require(!times.empty(), "No time samples");
    std::sort(times.begin(), times.end());
    return (times[(times.size() - 1) / 2] + times[times.size() / 2]) * 0.5;
}

template<class F>
int runTrial(int argc, char **argv, F run) {
    if (argc != 2) {
        std::fprintf(stderr, "Expected a Metal library path\n");
        return 2;
    }
    @autoreleasepool {
        try {
            Device device(argv[1]);
            run(device);
            return 0;
        } catch (const std::exception &e) {
            std::fprintf(stderr, "Trial failed: %s\n", e.what());
            return 1;
        }
    }
}
