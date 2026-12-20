#include <metal_stdlib>
using namespace metal;

inline float2 decode_group(device const uchar *source, uint group) {
    const half2 base = *reinterpret_cast<device const half2 *>(source);
    const device uchar *metadata = source + 4;
    if (group < 4) {
        return float2(base.x, -base.y) * float2(metadata[group] & 63, metadata[group + 4] & 63);
    }
    const uint detail = metadata[group + 4];
    uint scale = (detail & 15) | ((metadata[group - 4] >> 6) << 4);
    uint shift = (detail >> 4) | ((metadata[group] >> 6) << 4);
    return float2(base.x, -base.y) * float2(scale, shift);
}

template <uint batch>
inline void project(device const uchar *packed, device const float4 *x, device const uint *route,
                    device float *output, constant uint2 &dims, uint tid, uint lane) {
    uint width = dims.x, rows = dims.y;
    uint tiles = (rows + batch - 1) / batch;
    uint expert = (tid / 32) / tiles;
    if (expert >= 8 || route[expert] >= 256) return;
    uint first = ((tid / 32) % tiles) * batch;
    uint stride = (width / 256) * 144;
    uint section = (lane / 8) * 2;
    float sum[batch] = {};
    for (uint k = 0; k < width / 256; k++) {
        uint offset = (width == 512 ? expert * 128 : 0) + k * 64 + section * 8 + lane % 8;
        float4 low = x[offset], high = x[offset + 8];
        for (uint r = 0; r < batch; ++r) {
            if (first + r >= rows) break;
            device const uchar *p = packed + (route[expert] * rows + first + r) * stride + k * 144;
            uchar4 bits = reinterpret_cast<device const uchar4 *>(p + 16)[lane];
            float2 a = decode_group(p, section), b = decode_group(p, section + 1);
            sum[r] += dot(low, float4(bits & uchar4(15)) * a.x + a.y)
                    + dot(high, float4(bits >> uchar4(4)) * b.x + b.y);
        }
    }
    for (uint r = 0; r < batch; ++r) {
        if (first + r >= rows) break;
        float value = simd_sum(sum[r]);
        if (lane == 0) output[expert * rows + first + r] = value;
    }
}

template <uint batch>
kernel void expert(device const uchar *packed [[buffer(0)]], device const float4 *x [[buffer(1)]],
                   device const uint *route [[buffer(2)]], device float *output [[buffer(3)]],
                   constant uint2 &dims [[buffer(4)]], uint tid [[thread_position_in_grid]],
                   uint lane [[thread_index_in_simdgroup]]) {
    project<batch>(packed, x, route, output, dims, tid, lane);
}

template [[host_name("expert_one")]] kernel decltype(expert<1>) expert<1>;
template [[host_name("expert_two")]] kernel decltype(expert<2>) expert<2>;
template [[host_name("expert_four")]] kernel decltype(expert<4>) expert<4>;
