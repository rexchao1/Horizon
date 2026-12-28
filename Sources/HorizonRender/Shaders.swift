/// Compiled at launch, so building needs no separate Metal toolchain.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Panel {
    float4x4 clipFromPanel;
    float2 size;        // metres
    float brightness;
    float glow;         // 0...1, edge light on the monitor being looked at
};

struct Varying {
    float4 position [[position]];
    float2 uv;          // 0...1 inside the monitor, beyond it in the margin
};

constant float margin = 0.02;   // metres around the monitor, for edge antialiasing and glow

vertex Varying panel_vertex(uint id [[vertex_id]], constant Panel &p [[buffer(0)]]) {
    float2 unit = float2(id & 1, id >> 1);
    float2 grow = 2.0 * margin / p.size;
    float2 uv = unit * (1.0 + grow) - grow * 0.5;
    Varying out;
    out.position = p.clipFromPanel * float4(uv.x - 0.5, 0.5 - uv.y, 0.0, 1.0);
    out.uv = uv;
    return out;
}

fragment float4 panel_fragment(Varying in [[stage_in]], constant Panel &p [[buffer(0)]],
                               texture2d<float> screen [[texture(0)]], sampler s [[sampler(0)]]) {
    float2 q = (in.uv - 0.5) * p.size;
    float radius = 0.008;
    float2 d = abs(q) - p.size * 0.5 + radius;
    float distance = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
    float pixel = max(fwidth(distance), 1e-6);
    float inside = saturate(0.5 - distance / pixel);
    float3 colour = screen.sample(s, saturate(in.uv)).rgb * p.brightness;
    float light = p.glow * 0.55 * exp(-max(distance, 0.0) * 260.0) * (1.0 - inside);
    // Black is transparent in the glasses: premultiplied alpha keeps the surround clear.
    float3 rim = float3(1.0, 0.80, 0.58) * light;
    return float4(colour * inside + rim, max(inside, light));
}

// A small note fixed to the head, drawn over the monitors.
struct Note { float2 centre; float2 half_size; float opacity; };

vertex Varying note_vertex(uint id [[vertex_id]], constant Note &n [[buffer(0)]]) {
    float2 unit = float2(id & 1, id >> 1);
    Varying out;
    out.position = float4(n.centre + (unit * 2.0 - 1.0) * n.half_size * float2(1, -1), 0.0, 1.0);
    out.uv = unit;
    return out;
}

fragment float4 note_fragment(Varying in [[stage_in]], constant Note &n [[buffer(0)]],
                              texture2d<float> picture [[texture(0)]], sampler s [[sampler(0)]]) {
    return picture.sample(s, in.uv) * n.opacity;
}
"""
