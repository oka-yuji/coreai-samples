#include <metal_stdlib>
using namespace metal;

kernel void hidden(device const float *input [[buffer(0)]], device const half *gateUp [[buffer(1)]],
                   device float *middle [[buffer(2)]], uint tid [[thread_position_in_grid]],
                   uint lane [[thread_index_in_simdgroup]]) {
    uint row = tid/32;
    float u=0, g=0;
    for (uint k=lane;k<2048;k+=32) {
        float x=input[k];
        g=fma(x,float(gateUp[row*2048+k]),g);
        u=fma(x,float(gateUp[(row+512)*2048+k]),u);
    }
    float a=simd_sum(g), b=simd_sum(u);
    if (!lane) middle[row]=b*a/(1+exp(-a));
}

kernel void residual(device const float *input [[buffer(0)]], device const float *middle [[buffer(2)]],
                     device const half *down [[buffer(3)]], device float *output [[buffer(4)]],
                     uint tid [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    uint row=tid/32;
    float s=0;
    for(uint k=lane;k<512;k+=32) s=fma(middle[k],float(down[row*512+k]),s);
    float y=simd_sum(s);
    if(!lane) output[row]=input[row]+y;
}
