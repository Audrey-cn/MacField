#include <metal_stdlib>
using namespace metal;

vertex float4 xer_screen(uint i [[vertex_id]]) {
    return float4(i == 1 ? 3.f : -1.f, i == 2 ? 3.f : -1.f, 0.999f, 1.f);
}

fragment float4 xer_wipe(float4 p [[position]], constant uint& border [[buffer(0)]],
                         texture2d<float,access::read> original [[texture(0)]],
                         texture2d<float,access::read> edited [[texture(1)]]) {
    const uint2 xy = uint2(p.xy);
    return xy.x < border ? original.read(xy) : edited.read(xy);
}

struct XERVertex { float4 point, normal; };
struct XERShade {
    float4 clip [[position]];
    float3 world, normal;
    float2 uv;
    uint face [[flat]];
};

vertex XERShade xer_sculpture(uint i [[vertex_id]], device const XERVertex* mesh [[buffer(0)]],
                              constant float2& scale [[buffer(1)]]) {
    XERVertex v = mesh[i];
    XERShade o;
    o.clip = float4(v.point.xy*scale,0.5f-v.point.z*0.15f,1.f);
    o.world = v.point.xyz;
    o.normal = v.normal.xyz;
    o.uv = float2(v.point.w,v.normal.w);
    o.face = i;
    return o;
}

static float xer_noise(float2 p) {
    float3 v = fract(p.xyx*float3(0.1031f,0.1030f,0.0973f));
    v += dot(v,v.yzx+33.33f);
    return fract((v.x+v.y)*v.z)-0.5f;
}
static float xer_bell(float t) { return exp(-t*t); }

fragment float4 xer_studio(float4 p [[position]], constant float2& extent [[buffer(0)]]) {
    float2 v = (float2(p.x,extent.y-p.y)-extent*0.5f)/min(extent.x,extent.y);
    float glow = exp(-3.8f*dot(v-float2(-0.22f,0.09f),v-float2(-0.22f,0.09f)));
    float3 c = mix(float3(0.012f,0.031f,0.085f),float3(0.108f,0.36f,0.55f),glow);
    c += float3(0.07f,0.15f,0.19f)*xer_bell((v.y-0.5f*v.x-0.27f)*6.f)*glow;
    float floorLight = smoothstep(0.27f,0.54f,-v.y);
    float3 floorColor = float3(0.038f,0.08f,0.15f) + float3(0.1f,0.23f,0.31f)*xer_bell((v.x+0.45f)*1.9f);
    c = mix(c,floorColor,floorLight);
    c += float3(0.25f,0.079f,0.013f)*xer_bell((v.y+0.465f)*13.f)*xer_bell(2.4f*v.x);
    c *= 1.f-0.88f*xer_bell((v.y+0.422f)*30.f)*xer_bell(3.35f*v.x);
    c += xer_noise(p.xy)*0.011f;
    return float4(c,1.f);
}

// Analytic studio lights on a sculpted copper ribbon. The 48 points are
// samples of the actual centreline used to estimate occlusion between turns.
fragment float4 xer_copper(XERShade in [[stage_in]], constant float4* spine [[buffer(0)]]) {
    float3 n = normalize(in.normal);
    float3 v = normalize(float3(-0.055f*in.world.xy,1.f));
    float3 r = reflect(-v,n);
    float rim = pow(1.f-saturate(dot(n,v)),3.f);
    float visibility = 1.f;
    for (uint i=0;i<48;++i) {
        float3 d = spine[i].xyz-in.world;
        float d2 = dot(d,d)+0.10f;
        visibility -= 0.079f*max(dot(d,n),0.f)/(d2*d2);
    }
    visibility = clamp(visibility,0.2f,1.f);
    float key = saturate(dot(n,normalize(float3(-0.58f,0.77f,0.57f))));
    float3 orange = mix(float3(0.65f,0.102f,0.009f),float3(1.f,0.56f,0.095f),
                        saturate(0.63f+0.30f*in.world.y+0.20f*n.x));
    float3 c = orange*(0.29f+key*0.78f+0.30f*max(r.y,0.f));
    c += float3(0.37f,0.06f,0.015f)*saturate(dot(n,float3(0.87f,-0.5f,0.20f)));
    float band = r.y+0.22f*r.x+0.08f*in.world.x;
    c *= 1.f-0.62f*xer_bell((band+0.40f)*5.2f);
    c += float3(1.f,0.78f,0.44f)*xer_bell((band-0.57f)*6.f)*0.65f;
    c += float3(1.f,0.93f,0.78f)*xer_bell((band-0.68f)*25.f)*0.52f;
    c += float3(0.7f,0.93f,1.f)*xer_bell((r.x+0.85f)*12.f)*0.7f;
    c += float3(0.17f,0.50f,0.83f)*xer_bell((r.x-0.88f)*9.f);
    c += float3(0.95f,0.32f,0.019f)*xer_bell((band+0.79f)*12.f)*0.8f;
    c = mix(c,float3(0.22f,0.68f,0.98f),rim*0.86f);
    float grain = xer_noise(in.clip.xy)*0.017f;
    float groove = 68.f*in.uv.y + 19.f*in.uv.x;
    float brushed = sin(groove)*(1.f-smoothstep(0.8f,3.f,fwidth(groove)));
    c = c*visibility*(1.f+0.032f*brushed)+grain;
    return float4(saturate(c),1.f);
}

// Geometry-only control. Flat color tracks the surviving primitive without
// introducing order-sensitive interpolation, derivatives or light response.
fragment float4 xer_surface_id(XERShade in [[stage_in]]) {
    uint key = in.face * 2654435761u;
    return float4(float3(key & 255u,(key >> 8) & 255u,(key >> 16) & 255u)/255.f,1.f);
}
