#include "Measure.hpp"
#include <bit>
#include <cstdint>

static uint16_t bf(float x) { return std::bit_cast<uint32_t>(x) >> 16; }
static float fp(uint16_t x) { return std::bit_cast<float>(uint32_t(x) << 16); }

static void bench(Device &d, unsigned length, unsigned heads, unsigned width, unsigned extra) {
    unsigned offset = (heads + 4) * width;
    unsigned stride = offset + heads * width + extra;
    unsigned n = length * heads * width;
    auto raw = d.allocate(length * stride * 2);
    auto scratch = d.allocate(n * 2);
    auto input = d.allocate(n * 2);
    auto output = d.allocate(n * 2);
    auto g = static_cast<uint16_t *>(raw.contents);
    auto x = static_cast<uint16_t *>(input.contents);
    std::vector<float> oracle(n);
    std::memset(g, 255, raw.length);
    for (unsigned h = 0; h < heads; ++h)
        for (unsigned t = 0; t < length; ++t)
            for (unsigned k = 0; k < width; ++k) {
                auto &a = x[(h * length + t) * width + k];
                auto &b = g[t * stride + offset + h * width + k];
                a = bf(std::sin(0.19f * k + t + h));
                b = bf(std::cos(0.17f * k - t + h) * 4);
                oracle[(t * heads + h) * width + k] = fp(a) / (1 + std::exp(-fp(b)));
            }
    auto packing = d.build(@"pack_gate");
    Pipeline apply[2] = {d.build(@"gate_packed"), d.build(@"gate_direct")};
    unsigned dims[] = {heads * width, stride, offset, 0}, layout[] = {length, width};
    std::vector<double> times[2];
    std::vector<uint16_t> reference(n);
    for (int iteration = 0; iteration < 44; ++iteration) {
        for (int i = 0; i < 2; ++i) {
            int j = (iteration + i) % 2;
            std::memset(output.contents, 255, output.length);
            std::memset(scratch.contents, 255, scratch.length);
            double us = d.measure(16, [&](Encoder enc) {
                [enc setBuffer:raw offset:0 atIndex:0];
                [enc setBuffer:scratch offset:0 atIndex:1];
                [enc setBuffer:input offset:0 atIndex:2];
                [enc setBuffer:output offset:0 atIndex:3];
                [enc setBytes:dims length:sizeof(dims) atIndex:4];
                [enc setBytes:layout length:sizeof(layout) atIndex:5];
                if (!j) {
                    launch(enc, packing, n);
                    [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
                }
                launch(enc, apply[j], n);
            });
            auto p = static_cast<const uint16_t *>(output.contents);
            if (iteration == 0 && j == 0) {
                std::copy_n(p, n, reference.begin());
                for (unsigned k = 0; k < n; ++k)
                    require(std::abs(fp(p[k]) - oracle[k]) < .004f, "Incorrect gate");
            }
            require(std::equal(p, p + n, reference.begin()), "Output mismatch");
            if (iteration >= 4) times[j].push_back(us);
        }
    }
    printf("%u %u %u %u %u %.4f %.4f\n", length, heads, width, stride, n, median(times[0]), median(times[1]));
}

int main(int argc, char **argv) {
    return runTrial(argc, argv, [](Device &d) {
        bench(d, 1, 16, 256, 0);
        bench(d, 17, 3, 253, 7);
        bench(d, 197, 16, 256, 0);
    });
}
