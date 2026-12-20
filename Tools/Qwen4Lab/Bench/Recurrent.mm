#include "Measure.hpp"
#include <random>

static void execute(Device &d) {
    constexpr int steps = 3, size = 524288, inputs = 514 * 32, outputs = 2048;
    Buffer buf[8] = {d.allocate(size * 4),           d.allocate(steps * inputs * 4),
                     d.allocate(steps * size * 4),   d.allocate(4096 * 4),
                     d.allocate(steps * 4096 * 4),   nil,
                     d.allocate(4096 * outputs * 2), d.allocate(steps * outputs * 4)};
    auto start = static_cast<float *>(buf[0].contents);
    auto x = static_cast<float *>(buf[1].contents);
    auto w = static_cast<_Float16 *>(buf[6].contents);
    std::mt19937 rng(72);
    std::uniform_real_distribution<float> random(-.12f, .12f);
    for (int i = 0; i < size; ++i)
        start[i] = random(rng);
    for (int i = 0; i < steps * inputs; ++i)
        x[i] = random(rng);
    for (int i = 0; i < 4096 * outputs; ++i)
        w[i] = _Float16(random(rng) * .125f);
    std::vector<double> states(size * steps), act(steps * 4096), result(steps * outputs);
    for (int t = 0; t < steps; ++t) {
        for (int h = 0; h < 32; ++h) {
            auto q = x + (t * 32 + h) * 514;
            q[512] = .92f;
            q[513] = .35f;
            double squares = 0;
            for (int c = 0; c < 128; ++c) {
                double memory = 0;
                int addr = h * 16384 + c;
                for (int k = 0; k < 128; ++k) {
                    int j = addr + 128 * k;
                    double prev = t ? states[(t - 1) * size + j] : start[j];
                    states[t * size + j] = prev * q[512];
                    memory += states[t * size + j] * q[k + 128];
                }
                double diff = (q[256 + c] - memory) * q[513], y = 0;
                for (int k = 0; k < 128; ++k) {
                    int j = t * size + addr + 128 * k;
                    states[j] += diff * q[k + 128];
                    y += states[j] * q[k];
                }
                act[t * 4096 + h * 128 + c] = y;
                squares += y * y;
            }
            for (int c = 0; c < 128; ++c) {
                double z = q[384 + c];
                act[t * 4096 + h * 128 + c] *= z / (1 + std::exp(-z)) / std::sqrt(squares / 128 + 1e-6);
            }
        }
        for (int r = 0; r < outputs; ++r)
            for (int k = 0; k < 4096; ++k)
                result[t * outputs + r] += act[t * 4096 + k] * float(w[r * 4096 + k]);
    }
    auto separate = d.build(@"step_only"), combined = d.build(@"step_norm_gate");
    auto norm = d.build(@"gate"), last = d.build(@"readout");
    for (bool project : {false, true}) {
        std::vector<double> samples[2];
        double maximum = 0;
        for (int t = 0; t < 36; ++t)
            for (int i = 0; i < 2; ++i) {
                int mode = (t + i) % 2;
                for (int b : {2, 3, 4, 7})
                    std::memset(buf[b].contents, 255, buf[b].length);
                auto us = d.measure(4, [&](Encoder e) {
                    for (int b : {0, 1, 2, 3, 4, 6, 7})
                        [e setBuffer:buf[b] offset:0 atIndex:b];
                    for (unsigned s = 0; s < steps; ++s) {
                        [e setBytes:&s length:4 atIndex:5];
                        launch(e, mode ? combined : separate, 4096);
                        [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
                        if (!mode) {
                            launch(e, norm, 4096);
                            [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
                        }
                        if (project) {
                            launch(e, last, 32 * outputs);
                            [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
                        }
                    }
                });
                auto verify = [&](int slot, const std::vector<double> &ref) {
                    auto y = static_cast<const float *>(buf[slot].contents);
                    for (size_t n = 0; n < ref.size(); ++n) {
                        const double error = std::abs(y[n] - ref[n]);
                        require(error < 2e-5, "Recurrent state, gated readout or projection mismatch");
                        maximum = std::max(maximum, error);
                    }
                };
                verify(2, states);
                verify(4, act);
                if (project)
                    verify(7, result);
                if (t >= 4)
                    samples[mode].push_back(us / steps);
            }
        printf("projection=%d separate=%.4f combined=%.4f max_error=%.7g\n", project, median(samples[0]),
               median(samples[1]), maximum);
    }
}

int main(int argc, char **argv) { return runTrial(argc, argv, execute); }
