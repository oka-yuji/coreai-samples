#include <metal_stdlib>
using namespace metal;

inline uint gateOffset(uint i, uint3 dims) {
    return (i / dims.x) * dims.y + dims.z + i % dims.x;
}

kernel void pack_gate(device const bfloat *qkvg [[buffer(0)]],
                      device bfloat *scratch [[buffer(1)]],
                      constant uint3 &dims [[buffer(4)]],
                      uint i [[thread_position_in_grid]]) {
    scratch[i] = qkvg[gateOffset(i, dims)];
}

template <bool direct>
kernel void apply_gate(device const bfloat *qkvg [[buffer(0)]],
                       device const bfloat *scratch [[buffer(1)]],
                       device const bfloat *input [[buffer(2)]],
                       device bfloat *output [[buffer(3)]],
                       constant uint3 &dims [[buffer(4)]],
                       constant uint2 &layout [[buffer(5)]],
                       uint i [[thread_position_in_grid]]) {
    uint t = i / dims.x;
    uint z = i % dims.x;
    uint h = z / layout.y;
    uint source = (h * layout.x + t) * layout.y + z % layout.y;
    float g = float(direct ? qkvg[gateOffset(i, dims)] : scratch[i]);
    output[i] = bfloat(float(input[source]) / (1.0f + exp(-g)));
}

template [[host_name("gate_direct")]] kernel decltype(apply_gate<true>) apply_gate<true>;
template [[host_name("gate_packed")]] kernel decltype(apply_gate<false>) apply_gate<false>;
