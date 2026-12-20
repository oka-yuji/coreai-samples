#include <metal_stdlib>
using namespace metal;

inline float normalized(float y, float gate, threadgroup float *totals, uint lane, uint simd) {
    const float part = simd_sum(y*y);
    if (lane == 0) totals[simd] = part;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const float sum = (totals[0]+totals[1]) + (totals[2]+totals[3]);
    return y * rsqrt(sum/128.0f + 1.0e-6f) * gate / (1.0f + exp(-gate));
}

template <bool direct>
kernel void update(device const float *initial [[buffer(0)]], device const float *projection [[buffer(1)]],
                   device float *states [[buffer(2)]], device float *mix [[buffer(3)]],
                   device float *result [[buffer(4)]], constant uint &step [[buffer(5)]],
                   uint index [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
                   uint simd [[simdgroup_index_in_threadgroup]]) {
    threadgroup float totals[4];
    uint head = index / 128, col = index % 128, start = head * 16384 + col;
    device const float *x = projection + (step*32 + head)*514;
    device const float *prior = step == 0 ? initial : states + (step-1)*524288;
    device float *next = states + step*524288;
    float decay = x[512];
    float memory = 0;
    for (uint i = 0; i < 128; ++i) memory = fma(x[i+128], prior[start+i*128]*decay, memory);
    float delta = (x[256+col] - memory)*x[513];
    float y = 0;
    for (uint i = 0; i < 128; ++i) {
        uint address = start + i*128;
        float m = fma(x[128+i], delta, prior[address]*decay);
        next[address] = m;
        y = fma(x[i], m, y);
    }
    if (direct) result[step*4096 + index] = normalized(y, x[384+col], totals, lane, simd);
    else mix[index] = y;
}

template [[host_name("step_only")]] kernel decltype(update<false>) update<false>;
template [[host_name("step_norm_gate")]] kernel decltype(update<true>) update<true>;

kernel void gate(device const float *projection [[buffer(1)]], device const float *mix [[buffer(3)]],
                 device float *result [[buffer(4)]], constant uint &step [[buffer(5)]],
                 uint index [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
                 uint simd [[simdgroup_index_in_threadgroup]]) {
    threadgroup float totals[4];
    float z = projection[(step*32 + index/128)*514 + 384 + index%128];
    result[step*4096 + index] = normalized(mix[index], z, totals, lane, simd);
}

kernel void readout(device const float *result [[buffer(4)]], constant uint &step [[buffer(5)]],
                    device const half *weights [[buffer(6)]], device float *output [[buffer(7)]],
                    uint id [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    uint row = id / 32;
    float y = 0;
    for (uint j = lane; j < 4096; j+=32) {
        y = fma(result[step*4096+j],float(weights[row*4096+j]),y);
    }
    y = simd_sum(y);
    if (!lane) output[step*2048+row] = y;
}
