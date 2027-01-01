#include <metal_stdlib>
using namespace metal;
constant bool writing [[function_constant(0)]];
constant bool reading = !writing;
kernel void special(texturecube<half,access::write> dst [[texture(0),function_constant(writing)]],
                    texturecube<half> src [[texture(0),function_constant(reading)]],
                    device half4 *out [[buffer(0)]], uint face [[thread_position_in_grid]]) {
    if (writing) {
        half4 pixel = half4(32+face, 2, 3, 4);
        dst.write(pixel, uint2(0), face);
        out[face] = pixel;
    } else {
        constexpr sampler s(filter::nearest);
        float sign = (face & 1u) ? -1.0f : 1.0f;
        float3 dir(face < 2u ? sign : 0.0f, face / 2u == 1u ? sign : 0.0f, face >= 4u ? sign : 0.0f);
        out[face] = src.sample(s,dir,level(0));
    }
}
