#include "Measure.hpp"
#include <chrono>
#include <random>
#include <atomic>
#include <memory>

struct Layer {
    Buffer in, gates, hidden, down, out;
    id<MTL4ArgumentTable> args;
};

static bool enabled(bool available, bool optedIn) { return available && optedIn; }

static void run(Device &d) {
    require(!enabled(false, true) && !enabled(true, false) && enabled(true, true), "Capability selection");
    auto first = d.build(@"hidden"), second = d.build(@"residual");
    bool requested = ![NSProcessInfo.processInfo.environment[@"QWEN4_LEGACY_ONLY"] isEqualToString:@"1"];
    bool available = enabled([d.gpu supportsFamily:MTLGPUFamilyMetal4], requested);
    id<MTL4CommandQueue> q4 = nil;
    id<MTL4CommandAllocator> allocator = nil;
    id<MTLResidencySet> set = nil;
    NSError *error = nil;
    if (available) {
        q4 = [d.gpu newMTL4CommandQueue];
        allocator = [d.gpu newCommandAllocator];
        set = [d.gpu newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
        available = q4 && allocator && set && !error;
    }
    Layer layers[4];
    std::mt19937 gen(13);
    auto sample = [&] { return float(int(gen() % 1000) - 500) / 24000; };
    auto state = d.allocate(2048 * 4);
    for (unsigned i = 0; i < 2048; ++i)
        static_cast<float *>(state.contents)[i] = sample() * 32;
    for (auto &layer : layers) {
        layer.in = state;
        layer.gates = d.allocate(2048 * 1024 * 2);
        layer.hidden = d.allocate(512 * 4);
        layer.down = d.allocate(2048 * 512 * 2);
        layer.out = d.allocate(2048 * 4);
        for (Buffer weights : {layer.gates, layer.down}) {
            auto ptr = static_cast<_Float16 *>(weights.contents);
            for (size_t i = 0; i < weights.length / 2; ++i)
                ptr[i] = _Float16(sample());
        }
        state = layer.out;
        if (available) {
            auto desc = [MTL4ArgumentTableDescriptor new];
            desc.maxBufferBindCount = 5;
            layer.args = [d.gpu newArgumentTableWithDescriptor:desc error:&error];
            if (!layer.args || error) {
                available = false;
                continue;
            }
            unsigned i = 0;
            for (Buffer buf : {layer.in, layer.gates, layer.hidden, layer.down, layer.out}) {
                [set addAllocation:buf];
                [layer.args setAddress:buf.gpuAddress atIndex:i++];
            }
        }
    }
    if (available) {
        [set commit];
        [q4 addResidencySet:set];
    }
    auto legacy = [&] {
        for (auto &layer : layers) {
            auto cmd = [d.queue commandBuffer];
            auto enc = [cmd computeCommandEncoder];
            require(cmd && enc, "Legacy encoder unavailable");
            unsigned i = 0;
            for (Buffer buf : {layer.in, layer.gates, layer.hidden, layer.down, layer.out})
                [enc setBuffer:buf offset:0 atIndex:i++];
            launch(enc, first, 512 * 32);
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            launch(enc, second, 2048 * 32);
            [enc endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            require(!cmd.error && cmd.status == MTLCommandBufferStatusCompleted, "Legacy error");
        }
    };
    auto modern = [&](int stride, bool drain) {
        [allocator reset];
        auto completion = dispatch_group_create();
        auto failed = std::make_shared<std::atomic<int>>(0);
        id<MTL4CommandBuffer> buffers[4] = {};
        for (int offset = 0; offset < 4; offset += stride) {
            auto cmd = buffers[offset] = [d.gpu newCommandBuffer];
            if (!cmd) {
                dispatch_group_wait(completion, DISPATCH_TIME_FOREVER);
                throw std::runtime_error("Missing Metal 4 buffer");
            }
            [cmd beginCommandBufferWithAllocator:allocator];
            auto e = [cmd computeCommandEncoder];
            if (!e) {
                dispatch_group_wait(completion, DISPATCH_TIME_FOREVER);
                throw std::runtime_error("Missing Metal 4 encoder");
            }
            if (offset && !drain)
                [e barrierAfterQueueStages:MTLStageDispatch
                              beforeStages:MTLStageDispatch
                         visibilityOptions:MTL4VisibilityOptionDevice];
            auto fence = [&] {
                [e barrierAfterEncoderStages:MTLStageDispatch
                         beforeEncoderStages:MTLStageDispatch
                           visibilityOptions:MTL4VisibilityOptionDevice];
            };
            for (int i = offset; i < offset + stride; ++i) {
                if (i != offset)
                    fence();
                [e setArgumentTable:layers[i].args];
                [e setComputePipelineState:first];
                [e dispatchThreads:MTLSizeMake(512 * 32, 1, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
                fence();
                [e setComputePipelineState:second];
                [e dispatchThreads:MTLSizeMake(2048 * 32, 1, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
            }
            [e endEncoding];
            [cmd endCommandBuffer];
            dispatch_group_enter(completion);
            auto options = [MTL4CommitOptions new];
            [options addFeedbackHandler:^(id<MTL4CommitFeedback> feedback) {
              if (feedback.error)
                  failed->fetch_add(1);
              dispatch_group_leave(completion);
            }];
            id<MTL4CommandBuffer> array[] = {cmd};
            [q4 commit:array count:1 options:options];
            if (drain)
                require(!dispatch_group_wait(completion, DISPATCH_TIME_FOREVER), "Layer wait failed");
        }
        require(!dispatch_group_wait(completion, DISPATCH_TIME_FOREVER) && !failed->load(),
                "Metal 4 completion failed");
    };
    std::vector<float> baseline;
    auto snapshot = [&] {
        std::vector<float> r;
        for (auto &layer : layers) {
            auto h = static_cast<float *>(layer.hidden.contents);
            r.insert(r.end(), h, h + 512);
            auto y = static_cast<float *>(layer.out.contents);
            r.insert(r.end(), y, y + 2048);
        }
        return r;
    };
    auto poison = [&] {
        for (auto &layer : layers) {
            std::memset(layer.out.contents, 255, layer.out.length);
            std::memset(layer.hidden.contents, 255, layer.hidden.length);
        }
    };
    poison();
    legacy();
    baseline = snapshot();
    for (float v : baseline)
        require(std::isfinite(v), "Invalid baseline");
    if (!available) {
        poison();
        legacy();
        require(snapshot() == baseline, "Legacy output mismatch");
        printf("supported=0 fallback=legacy\n");
        return;
    }
    std::vector<double> times[4];
    for (int step = 0; step < 40; ++step)
        for (int k = 0; k < 4; ++k) {
            @autoreleasepool {
                int mode = (step + k) % 4;
                poison();
                auto t = std::chrono::steady_clock::now();
                if (enabled(available, mode > 0))
                    modern(mode == 2 ? 4 : 1, mode == 1);
                else
                    legacy();
                double us =
                    std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - t).count();
                require(snapshot() == baseline, "Layer mismatch");
                require(NSProcessInfo.processInfo.thermalState < NSProcessInfoThermalStateSerious,
                        "Thermal limit");
                if (step >= 8)
                    times[mode].push_back(us);
            }
        }
    if (available)
        [q4 removeResidencySet:set];
    printf("supported=%d legacy_us=%.3f four_commits_us=%.3f grouped_us=%.3f pipelined_us=%.3f\n", available,
           median(times[0]), median(times[1]), median(times[2]), median(times[3]));
}

int main(int argc, char **argv) { return runTrial(argc, argv, run); }
