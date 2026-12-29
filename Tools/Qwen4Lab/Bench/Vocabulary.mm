#include "Measure.hpp"
#include <cstdint>

static void run(Device &d) {
    constexpr uint32_t rows = 248320, width = 2048;
    auto weights = d.allocate(rows * (width / 32) * 34);
    require(fread(weights.contents, 1, weights.length, stdin) == weights.length && fgetc(stdin) == EOF &&
                !ferror(stdin),
            "Missing weights");
    auto features = d.allocate(width * 4);
    auto work = d.allocate(rows * 8);
    auto answer = d.allocate(4);
    auto ids = static_cast<int32_t *>(answer.contents);
    auto x = static_cast<float *>(features.contents);
    auto w = static_cast<int8_t *>(weights.contents);
    auto pairs = static_cast<float *>(work.contents);
    auto temp = d.allocate(((rows + 127) / 128) * 8);
    auto tile = d.build(@"tile_best");
    auto final = d.build(@"reduce_best");
    auto choose = [&](Encoder e, unsigned n) {
        [e setBuffer:work offset:0 atIndex:2];
        [e setBuffer:answer offset:0 atIndex:3];
        [e setBytes:&n length:4 atIndex:4];
        [e setBuffer:temp offset:0 atIndex:5];
        unsigned groups = (n + 127) / 128;
        launch(e, tile, groups * 128);
        [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
        [e setBuffer:temp offset:0 atIndex:2];
        [e setBytes:&groups length:4 atIndex:4];
        launch(e, final, 128);
    };
    for (unsigned k = 0; k < width; ++k)
        x[k] = std::sin(k * .17f);
    for (unsigned k = 0; k < rows; ++k) {
        pairs[2 * k] = -65504;
        pairs[2 * k + 1] = k;
    }
    for (int test : {0, 1, 2, 3, 4, 5}) {
        if (test == 1)
            pairs[2 * (rows - 1)] = 1;
        if (test == 2)
            pairs[212] = 1;
        if (test == 3)
            pairs[4001 * 2] = NAN;
        if (test == 4)
            pairs[4001 * 2] = INFINITY;
        if (test == 5)
            pairs[4001 * 2] = -INFINITY;
        *ids = -9;
        d.measure(1, [&](Encoder e) { choose(e, rows); });
        require(*ids == (test == 0   ? 0
                         : test == 1 ? int(rows) - 1
                         : test == 2 ? 106
                                     : -1),
                "Reduction edge case");
    }
    Pipeline programs[2] = {d.build(@"full"), d.build(@"partial")};
    auto submit = [&](int m, int loops) {
        return d.measure(loops, [&](Encoder e) {
            [e setBuffer:weights offset:0 atIndex:0];
            [e setBuffer:features offset:0 atIndex:1];
            [e setBuffer:work offset:0 atIndex:2];
            launch(e, programs[m], rows * 32);
            [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
            choose(e, rows / (m ? 4 : 1));
        });
    };
    submit(0, 1);
    int best = 0, cpuBest = 0;
    float cpuPeak = -INFINITY;
    double error = 0;
    for (unsigned r = 0; r < rows; ++r) {
        double s = 0;
        for (unsigned j = 0; j < 64; ++j) {
            const auto block = w + (r * 64 + j) * 34;
            _Float16 scale;
            std::memcpy(&scale, block, sizeof(scale));
            for (unsigned l = 0; l < 32; ++l)
                s += double(x[j * 32 + l]) * float(scale) * block[2 + l];
        }
        require(std::isfinite(s), "Nonfinite reference");
        const float converted = float(_Float16(s));
        require(std::isfinite(converted), "Reference outside FP16 range");
        if (converted > cpuPeak) {
            cpuPeak = converted;
            cpuBest = int(r);
        }
        require(pairs[2 * r + 1] == r && std::isfinite(pairs[2 * r]), "Bad row");
        error = std::max(error, std::abs(s - pairs[2 * r]));
        if (pairs[2 * r] > pairs[2 * best])
            best = int(r);
    }
    require(error < .125 && *ids == best && best == cpuBest, "Projection or first-maximum mismatch");
    std::vector<float> reference(pairs, pairs + 2 * rows);
    std::vector<double> times[2];
    for (int step = 0; step < 26; ++step)
        for (int order = 0; order < 2; ++order) {
            int m = (step + order) % 2;
            *ids = -2;
            std::memset(work.contents, 255, work.length);
            double us = submit(m, 1);
            require(*ids == best, "Winner mismatch");
            if (!m) {
                require(std::equal(reference.begin(), reference.end(), pairs),
                        "Full projection is not repeatable");
            } else {
                for (unsigned k = 0; k < rows; k += 4) {
                    unsigned b = k;
                    for (unsigned i = k + 1; i < k + 4; ++i)
                        if (reference[2 * i] > reference[2 * b])
                            b = i;
                    require(pairs[k / 2] == reference[2 * b] && pairs[k / 2 + 1] == b, "Tile mismatch");
                }
            }
            if (step >= 4)
                times[m].push_back(us);
        }
    x[0] = NAN;
    for (int m : {0, 1}) {
        *ids = -9;
        submit(m, 1);
        require(*ids == -1, "Nonfinite projection");
    }
    printf("max_error=%.8g full_us=%.3f partial_us=%.3f\n", error, median(times[0]), median(times[1]));
}

int main(int argc, char **argv) { return runTrial(argc, argv, run); }
