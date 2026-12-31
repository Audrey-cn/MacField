#include <metal_stdlib>
using namespace metal;

kernel void xeop_luma(texture2d<float, access::read> image [[texture(0)]],
                      texture2d<float, access::write> field [[texture(1)]],
                      uint2 xy [[thread_position_in_grid]]) {
    if (xy.x >= image.get_width() || xy.y >= image.get_height()) return;
    const float4 c = image.read(xy);
    const float y = dot(c.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    field.write(float4(y, c.a, 0.0f, 0.0f), xy);
}

// Filtering premultiplied luma together with coverage avoids black transparent fringes.
inline float2 xeop_filter(texture2d<float, access::read> field, uint2 xy, int2 step) {
    const int2 last = int2(field.get_width(), field.get_height()) - 1;
    const int2 p = int2(xy);
    const float2 a = field.read(uint2(clamp(p - step * 2, int2(0), last))).rg;
    const float2 b = field.read(uint2(clamp(p - step, int2(0), last))).rg;
    const float2 c = field.read(xy).rg;
    const float2 d = field.read(uint2(clamp(p + step, int2(0), last))).rg;
    const float2 e = field.read(uint2(clamp(p + step * 2, int2(0), last))).rg;
    return (a + e + 4.0f * (b + d) + 6.0f * c) * (1.0f / 16.0f);
}

kernel void xeop_horizontal(texture2d<float, access::read> field [[texture(0)]],
                            texture2d<float, access::write> row [[texture(1)]],
                            uint2 xy [[thread_position_in_grid]]) {
    if (xy.x >= field.get_width() || xy.y >= field.get_height()) return;
    row.write(float4(xeop_filter(field, xy, int2(1, 0)), 0.0f, 0.0f), xy);
}

kernel void xeop_finish(texture2d<float, access::read> image [[texture(0)]],
                        texture2d<float, access::read> field [[texture(1)]],
                        texture2d<float, access::read> row [[texture(2)]],
                        texture2d<float, access::write> output [[texture(3)]],
                        constant uint &preset [[buffer(0)]],
                        uint2 xy [[thread_position_in_grid]]) {
    if (xy.x >= image.get_width() || xy.y >= image.get_height()) return;
    const float4 c = image.read(xy);
    const float y = field.read(xy).r;
    const float2 blurred = xeop_filter(row, xy, int2(0, 1));
    const float detail = y - c.a * blurred.x / max(blurred.y, 1.0e-6f);
    float3 rgb = c.rgb + 0.88f * detail;
    if (preset == 1u) {
        rgb = float3(y + 0.20f * detail);
    } else if (preset == 3u) {
        rgb = c.rgb + 0.15f * detail + y * float3(0.075f, 0.01f, -0.095f)
              + c.a * float3(0.015f, 0.0f, -0.012f);
    }
    output.write(float4(clamp(rgb, float3(0.0f), float3(c.a)), c.a), xy);
}
