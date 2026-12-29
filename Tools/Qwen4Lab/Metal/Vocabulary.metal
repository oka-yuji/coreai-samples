#include <metal_stdlib>
using namespace metal;

inline float2 winner(float2 a, float2 b) {
    if (!isfinite(a.x)) return a;
    if (!isfinite(b.x)) return b;
    return b.x > a.x || (b.x == a.x && b.y < a.y) ? b : a;
}

template <bool fuse>
kernel void project(device const char *weights [[buffer(0)]], device const float *x [[buffer(1)]],
                    device float2 *logits [[buffer(2)]], uint tid [[thread_position_in_grid]],
                    uint lane [[thread_index_in_simdgroup]], uint simd [[simdgroup_index_in_threadgroup]]) {
    uint row = tid / 32;
    float total = 0;
    for (uint block=0; block<64; ++block) {
        device const char *part = weights + (row*64+block)*34;
        float scale = float(*reinterpret_cast<device const half *>(part));
        total = fma(x[block*32+lane], float(part[2+lane])*scale, total);
    }
    float score = float(half(simd_sum(total)));
    if (fuse) {
        threadgroup float2 local[4];
        if (!lane) local[simd] = float2(score, float(row));
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (!lane && !simd) logits[row/4] = winner(winner(local[0],local[1]),winner(local[2],local[3]));
    } else if (!lane) logits[row] = float2(score, float(row));
}

template [[host_name("full")]] kernel decltype(project<false>) project<false>;
template [[host_name("partial")]] kernel decltype(project<true>) project<true>;

kernel void reduce_best(device const float2 *all [[buffer(2)]], device int *id [[buffer(3)]],
                        constant uint &count [[buffer(4)]], uint t [[thread_index_in_threadgroup]]) {
    threadgroup float2 pool[128];
    float2 pair = float2(-65504.0f, 248320.0f);
    for (uint i=t;i<count;i+=128) pair=winner(pair,all[i]);
    pool[t]=pair;
    for(uint n=64;n>0;n/=2) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if(t<n) pool[t]=winner(pool[t],pool[t+n]);
    }
    if(!t) *id = isfinite(pool[0].x) ? int(pool[0].y) : -1;
}

kernel void tile_best(device const float2 *all [[buffer(2)]], device float2 *tiles [[buffer(5)]],
                      constant uint &count [[buffer(4)]], uint group [[threadgroup_position_in_grid]],
                      uint t [[thread_index_in_threadgroup]]) {
    threadgroup float2 pool[128];
    uint i=group*128+t;
    pool[t]= i<count ? all[i] : float2(-65504.0f,248320.0f);
    for(uint n=64;n>0;n/=2) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if(t<n) pool[t]=winner(pool[t],pool[t+n]);
    }
    if(!t) tiles[group]=pool[0];
}
