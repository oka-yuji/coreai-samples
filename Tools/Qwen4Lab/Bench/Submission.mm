#include "Measure.hpp"
#include <chrono>
#include <random>

using Clock = std::chrono::steady_clock;
struct Stats {
    double submit, wait, total;
    int count;
};

static void benchmark(Device &d) {
    auto delta = d.build(@"step_only");
    auto norm = d.build(@"gate");
    auto out = d.build(@"readout");
    Buffer b[8] = {d.allocate(524288 * 4),      d.allocate(3 * 514 * 32 * 4), d.allocate(3 * 524288 * 4),
                   d.allocate(4096 * 4),        d.allocate(3 * 4096 * 4),     nil,
                   d.allocate(2048 * 4096 * 2), d.allocate(3 * 2048 * 4)};
    std::mt19937 gen(124);
    auto fill = [&](int index) {
        auto data = static_cast<float *>(b[index].contents);
        for (size_t i = 0; i < b[index].length / 4; ++i)
            data[i] = float(int(gen() % 100) - 50) * .001f;
    };
    fill(0);
    fill(1);
    for (int i = 0; i < 96; ++i) {
        auto input = static_cast<float *>(b[1].contents) + 514 * i;
        input[512] = .9f;
        input[513] = .4f;
    }
    auto weights = static_cast<_Float16 *>(b[6].contents);
    for (size_t i = 0; i < b[6].length / 2; ++i)
        weights[i] = _Float16(float(int(gen() % 100) - 50) * .0001f);
    auto run = [&](int limit, int batch, bool cancel) -> Stats {
        @autoreleasepool {
            for (int i : {2, 3, 4, 7})
                std::memset(b[i].contents, 255, b[i].length);
            auto start = Clock::now();
            auto sent = [NSMutableArray<id<MTLCommandBuffer>> array];
            for (int index = 0; index < limit; index += batch) {
                auto cmd = [d.queue commandBuffer];
                auto enc = [cmd computeCommandEncoder];
                if (!cmd || !enc) {
                    for (id<MTLCommandBuffer> pending in sent)
                        [pending waitUntilCompleted];
                    throw std::runtime_error("Command buffer unavailable");
                }
                for (int i : {0, 1, 2, 3, 4, 6, 7})
                    [enc setBuffer:b[i] offset:0 atIndex:i];
                for (int k = index; k < std::min(index + batch, limit); ++k) {
                    if (k != index)
                        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
                    unsigned t = unsigned(k / 3);
                    [enc setBytes:&t length:4 atIndex:5];
                    if (k % 3 == 0)
                        launch(enc, delta, 4096);
                    else if (k % 3 == 1)
                        launch(enc, norm, 4096);
                    else
                        launch(enc, out, 32 * 2048);
                }
                [enc endEncoding];
                [cmd commit];
                [sent addObject:cmd];
                if (cancel)
                    break;
            }
            auto committed = Clock::now();
            for (id<MTLCommandBuffer> cmd in sent)
                [cmd waitUntilCompleted];
            auto end = Clock::now();
            for (id<MTLCommandBuffer> cmd in sent)
                require(cmd.status == MTLCommandBufferStatusCompleted && !cmd.error, "Command failed");
            require(NSProcessInfo.processInfo.thermalState < NSProcessInfoThermalStateSerious, "Thermal limit");
            using Time = std::chrono::duration<double, std::micro>;
            return {Time(committed - start).count(), Time(end - committed).count(), Time(end - start).count(),
                    int(sent.count)};
        }
    };
    run(9, 1, false);
    auto matrix = static_cast<float *>(b[2].contents);
    auto values = static_cast<float *>(b[7].contents);
    std::vector<float> expected(matrix, matrix + 3 * 524288), scores(values, values + 3 * 2048);
    for (auto y : expected)
        require(std::isfinite(y), "Baseline state not finite");
    for (auto y : scores)
        require(std::isfinite(y), "Baseline projection not finite");
    auto verify = [&] {
        require(std::equal(expected.begin(), expected.end(), matrix), "State leaked");
        require(std::equal(scores.begin(), scores.end(), values), "Output mismatch");
    };
    for (int batch : {1, 3, 9}) {
        require(run(3, batch, false).count == (3 + batch - 1) / batch, "EOS not honored");
        require(std::equal(scores.begin(), scores.begin() + 2048, values), "Bad final projection");
        require(std::equal(expected.begin(), expected.begin() + 524288, matrix), "Bad final state");
        auto sentinel = [](float value) { return std::isnan(value); };
        require(std::all_of(values + 2048, values + 3 * 2048, sentinel), "Unexpected output after EOS");
        require(std::all_of(matrix + 524288, matrix + 3 * 524288, sentinel), "Unexpected state after EOS");
        float backup = static_cast<float *>(b[0].contents)[0];
        static_cast<float *>(b[0].contents)[0] = 1;
        require(run(9, batch, true).count == 1, "Submissions after cancellation");
        require(std::isfinite(matrix[0]) && matrix[0] != expected[0], "Ineffective cancellation fixture");
        static_cast<float *>(b[0].contents)[0] = backup;
        run(9, batch, false);
        verify();
    }
    int widths[] = {1, 3, 9};
    std::vector<double> submit[3], wait[3], total[3];
    for (int step = 0; step < 42; ++step)
        for (int offset = 0; offset < 3; ++offset) {
            int slot = (step + offset) % 3;
            auto s = run(9, widths[slot], false);
            require(s.count == 9 / widths[slot], "Incorrect command count");
            verify();
            if (step >= 6) {
                submit[slot].push_back(s.submit);
                wait[slot].push_back(s.wait);
                total[slot].push_back(s.total);
            }
        }
    for (int i = 0; i < 3; ++i)
        printf("commands=%d submit_us=%.3f wait_us=%.3f total_us=%.3f\n", 9 / widths[i], median(submit[i]),
               median(wait[i]), median(total[i]));
}

int main(int argc, char **argv) { return runTrial(argc, argv, benchmark); }
