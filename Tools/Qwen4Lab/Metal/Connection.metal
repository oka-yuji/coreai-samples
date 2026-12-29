#include <metal_stdlib>
using namespace metal;

inline float sigmoid(float x) { return 1.0f/(1.0f+exp(-x)); }

kernel void low(device const float *x [[buffer(0)]], device const half *w [[buffer(1)]],
                device float *lower [[buffer(2)]], uint id [[thread_position_in_grid]],
                uint lane [[thread_index_in_simdgroup]]) {
    uint row=id/32;
    float y=0;
    for(uint i=lane;i<8192;i+=32) y=fma(x[i],float(w[row*8192+i]),y);
    float v=simd_sum(y)*0.25f;
    if(!lane) lower[row]=row<256 ? v*sigmoid(v) : 2*sigmoid(v);
}

template <bool fuse>
kernel void up(device const float *x [[buffer(0)]],device const float *lower [[buffer(2)]],
               device const half *w [[buffer(3)]],device float *gates [[buffer(4)]],
               device float *mixed [[buffer(5)]], uint index [[threadgroup_position_in_grid]],
               uint lane [[thread_index_in_simdgroup]],uint head [[simdgroup_index_in_threadgroup]]) {
    threadgroup float parts[4];
    uint row=index+head*2048;
    float y=0;
    for(uint i=lane;i<256;i+=32) y=fma(lower[i],float(w[row*256+i]),y);
    float gate=sigmoid(simd_sum(y));
    if(!lane) {
        if(fuse) parts[head]=gate*x[row];
        else gates[row]=gate;
    }
    if(fuse) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if(!lane && !head) mixed[index]=((parts[0]+parts[1])+(parts[2]+parts[3]))*.25f;
    }
}

template [[host_name("up_only")]] kernel decltype(up<false>) up<false>;
template [[host_name("up_and_mix")]] kernel decltype(up<true>) up<true>;

kernel void mix4(device const float *x [[buffer(0)]],device const float *gates [[buffer(4)]],
                 device float *mixed [[buffer(5)]],uint i [[thread_position_in_grid]]) {
    float4 y;
    for(uint h=0;h<4;++h) y[h]=gates[i+h*2048]*x[i+h*2048];
    mixed[i]=((y[0]+y[1])+(y[2]+y[3]))*.25f;
}

template <bool fuse>
kernel void transform(device const float *lower [[buffer(2)]],device const float *mixed [[buffer(5)]],
                      device const half *w [[buffer(6)]],device float *values [[buffer(7)]],
                      device const float *h [[buffer(8)]],device float *out [[buffer(9)]],
                      uint tid [[thread_position_in_grid]],uint lane [[thread_index_in_simdgroup]]) {
    uint row=tid/32;
    float y=0;
    for(uint i=lane;i<2048;i+=32) y=fma(mixed[i],float(w[row*2048+i]),y);
    float v=simd_sum(y);
    if(!lane) {
        if(fuse) {
            for(uint j=0;j<4;++j) {
                uint k=row+j*2048;
                out[k]=fma(v,lower[256+j],h[k]);
            }
        } else values[row]=v;
    }
}

template [[host_name("project")]] kernel decltype(transform<false>) transform<false>;
template [[host_name("project_add")]] kernel decltype(transform<true>) transform<true>;

kernel void inject4(device const float *lower [[buffer(2)]],device const float *values [[buffer(7)]],
                    device const float *h [[buffer(8)]],device float *out [[buffer(9)]],
                    uint i [[thread_position_in_grid]]) {
    out[i]=fma(values[i%2048],lower[256+i/2048],h[i]);
}
