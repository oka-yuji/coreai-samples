#include "Measure.hpp"
#include <random>

static void benchmark(Device &d) {
    Buffer b[10] = {d.allocate(8192 * 4),        d.allocate(8192 * 260 * 2), d.allocate(260 * 4),
                    d.allocate(8192 * 256 * 2),  d.allocate(8192 * 4),       d.allocate(2048 * 4),
                    d.allocate(2048 * 2048 * 2), d.allocate(2048 * 4),       d.allocate(8192 * 4),
                    d.allocate(8192 * 4)};
    std::mt19937 gen(411);
    auto sample = [&] { return float(int(gen() % 2000) - 1000) * .001f; };
    for (int k : {0, 8})
        for (unsigned n = 0; n < 8192; ++n)
            static_cast<float *>(b[k].contents)[n] = sample();
    for (int k : {1, 3, 6})
        for (size_t n = 0; n < b[k].length / 2; ++n)
            static_cast<_Float16 *>(b[k].contents)[n] = _Float16(sample() * .02f);
    auto x = static_cast<float *>(b[0].contents), h = static_cast<float *>(b[8].contents);
    for (int stream = 0; stream < 4; ++stream) {
        double squares = 0;
        for (int i = 0; i < 2048; ++i) {
            const double v = h[2048 * stream + i];
            squares += v * v;
        }
        const double scale = 1 / std::sqrt(squares / 2048 + 1e-6);
        for (int i = 0; i < 2048; ++i)
            x[stream * 2048 + i] = float(h[stream * 2048 + i] * scale);
    }
    auto mul = [&](int slot, int row, int count, auto input) {
        auto w = static_cast<_Float16 *>(b[slot].contents) + row * count;
        double val = 0;
        for (int j = 0; j < count; ++j)
            val += double(w[j]) * input[j];
        return val;
    };
    std::vector<double> z(260), m(2048), expected(8192);
    for (int i = 0; i < 260; ++i) {
        double s = mul(1, i, 8192, x) * .25;
        z[i] = (i < 256 ? s : 2) / (1 + std::exp(-s));
    }
    for (int i = 0; i < 8192; ++i)
        m[i % 2048] += .25 * x[i] / (1 + std::exp(-mul(3, i, 256, z.data())));
    for (int i = 0; i < 2048; ++i) {
        double v = mul(6, i, 2048, m.data());
        for (int j = 0; j < 4; ++j)
            expected[i + 2048 * j] = h[i + 2048 * j] + v * z[256 + j];
    }
    auto low = d.build(@"low"), mix = d.build(@"mix4"), add = d.build(@"inject4");
    Pipeline up[2] = {d.build(@"up_only"), d.build(@"up_and_mix")};
    Pipeline end[2] = {d.build(@"project"), d.build(@"project_add")};
    std::vector<double> samples[4];
    double maximum[4] = {};
    for (int trial = 0; trial < 36; ++trial)
        for (int p = 0; p < 4; ++p) {
            int i = (trial + p) % 4;
            for (int k : {2, 4, 5, 7, 9})
                std::memset(b[k].contents, 255, b[k].length);
            auto elapsed = d.measure(8, [&](Encoder e) {
                for (int k = 0; k < 10; ++k)
                    [e setBuffer:b[k] offset:0 atIndex:k];
                auto next = [&](Pipeline pipeline, int n) {
                    [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
                    launch(e, pipeline, n);
                };
                launch(e, low, 260 * 32);
                next(up[i % 2], 8192 * 32);
                if (!(i % 2))
                    next(mix, 2048);
                next(end[i / 2], 2048 * 32);
                if (i < 2)
                    next(add, 8192);
            });
            auto check = [&](int slot, const std::vector<double> &ref) {
                for (unsigned k = 0; k < ref.size(); ++k) {
                    auto err = std::abs(ref[k] - static_cast<float *>(b[slot].contents)[k]);
                    if (!std::isfinite(err) || err >= 1e-4) {
                        std::fprintf(stderr, "Invalid trial=%d mode=%d slot=%d index=%u error=%g\n", trial, i,
                                     slot, k, err);
                        throw std::runtime_error("Residual mismatch");
                    }
                    maximum[i] = std::max(maximum[i], err);
                }
            };
            check(2, z);
            check(5, m);
            check(9, expected);
            if (trial >= 4)
                samples[i].push_back(elapsed);
        }
    const char *names[] = {"base", "pre", "post", "both"};
    for (int i = 0; i < 4; i++)
        printf("mode=%s max_error=%.8g median_us=%.4f\n", names[i], maximum[i], median(samples[i]));
}

int main(int argc, char **argv) { return runTrial(argc, argv, benchmark); }
