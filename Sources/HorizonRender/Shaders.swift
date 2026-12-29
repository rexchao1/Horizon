/// Compiled at launch, so building needs no separate Metal toolchain.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Panel {
    float4x4 clipFromPanel;         // for the head when the first row lights up
    float4x4 clipFromPanelAtEnd;    // and the last; the same unless scan-out is corrected
    float4 tone;        // the tint, and the lightest white, all in linear light
    float2 size;        // metres
    float brightness;
    float opacity;      // of the whole monitor: what is behind shows through
    float glow;         // 0...1, edge light on the monitor being looked at
    float enhance;      // 0 leaves the picture as it is; above, text enhancement
    int pairs;          // the filter's width, and which level it reads: see `Compositor`
    int level;
    float light;        // what is left of the finished picture, so that the room shows through
};

struct Bend { float angle; int columns; };   // from side to side, about the axis of the circle

struct Varying {
    float4 position [[position]];
    float2 uv;          // 0...1 inside the monitor, beyond it in the margin
};

constant float margin = 0.02;   // metres around the monitor, for edge antialiasing and glow
constant int bands = 32;        // the same as in `Compositor`

// Puts a corner of the grid where it belongs for the head at the time its row lights up.
static float4 at_its_row(float4 at, constant Panel &p) {
    float4 first = p.clipFromPanel * at, last = p.clipFromPanelAtEnd * at, here = (first + last) * 0.5;
    // Which row this point lands on depends on the head, and the head on the row. The two poses are a degree apart at
    // most, so two rounds settle it.
    for (int i = 0; i < 2; i++) here = mix(first, last, here.w > 0.0 ? clamp(0.5 - 0.5 * here.y / here.w, -0.5, 1.5) : 0.5);
    return here;
}

// The monitor in bands, because each row of the glasses may belong to a slightly different head.
vertex Varying panel_vertex(uint id [[vertex_id]], constant Panel &p [[buffer(0)]]) {
    float2 unit = float2(id & 1, float(id >> 1) / bands);
    float2 grow = 2.0 * margin / p.size;
    float2 uv = unit * (1.0 + grow) - grow * 0.5;
    Varying out;
    out.position = at_its_row(float4(uv.x - 0.5, 0.5 - uv.y, 0.0, 1.0), p);
    out.uv = uv;
    return out;
}

// Bent around the wearer: the same bands in columns, one instance each, so narrow that they lie on the arc to a hundredth of a
// glasses pixel. The model stretches x by the width and leaves z in metres.
vertex Varying curved_vertex(uint id [[vertex_id]], uint column [[instance_id]], constant Panel &p [[buffer(0)]], constant Bend &b [[buffer(1)]]) {
    float2 unit = float2(float(column + (id & 1)) / b.columns, float(id >> 1) / bands);
    float2 grow = 2.0 * margin / p.size;
    float2 uv = unit * (1.0 + grow) - grow * 0.5;
    float angle = (uv.x - 0.5) * b.angle, half_sine = sin(angle * 0.5);
    Varying out;
    out.position = at_its_row(float4(sin(angle) / b.angle, 0.5 - uv.y, 2.0 * half_sine * half_sine * p.size.x / b.angle, 1.0), p);
    out.uv = uv;
    return out;
}

// The monitor's picture as if both textures were one with all its levels: `full` is the captured surface, level 0,
// and `smaller` holds level 1 and below.
static float3 picture_at(float2 uv, float level, float2 dx, float2 dy, texture2d<float> full, texture2d<float> smaller, sampler s) {
    gradient2d g(dx, dy);
    if (level <= 0.0) return full.sample(s, uv, g).rgb;
    float3 low = smaller.sample(s, uv, g).rgb;
    return level >= 1.0 ? low : mix(full.sample(s, uv, g).rgb, low, level);
}

// Text enhancement: a bicubic filter about as wide as one glasses pixel is on the monitor, wherever that pixel falls.
// Narrower and thin strokes flicker as the head moves; wider and they blur. It works in linear light, where a blurred
// stroke keeps its weight both light on dark and dark on light. `crisp` is how far it dips below zero, which is what
// sharpens. `horizon-probe text` compares it with a real monitor.
static float2 weights(float2 x, float crisp) {
    x = abs(x);
    float2 near = ((2.0 - crisp) * x + (crisp - 3.0)) * x * x + 1.0;
    float2 far = ((-crisp * x + 5.0 * crisp) * x - 8.0 * crisp) * x + 4.0 * crisp;
    return select(select(far, 0.0, x >= 2.0), near, x < 1.0);
}

// Two texels for each sample, taken between them in proportion. The two next to the centre must share one, or the
// pairs would mix weights of opposite sign; with an even number of pairs they do not, which is harmless only for wide filters.
template <int pairs> static float3 filtered(float2 uv, float2 dx, float2 dy, float crisp, texture2d<float> tex, uint level) {
    constexpr sampler between(filter::linear, mip_filter::nearest, address::clamp_to_edge);
    float2 size = float2(tex.get_width(level), tex.get_height(level));
    float2 narrow = 1.0 / max(sqrt(dx * dx + dy * dy) * size * 0.9, 1.0);
    float2 p = uv * size - 0.5, first = floor(p) - (pairs - 1), f = p - first;
    float2 at[pairs], w[pairs], total = 0.0;
    for (int i = 0; i < pairs; i++) {
        float2 a = weights((2 * i - f) * narrow, crisp), b = weights((2 * i + 1 - f) * narrow, crisp);
        w[i] = a + b;
        total += w[i];
        at[i] = (first + 2 * i + 0.5 + saturate(select(b / w[i], 0.5, abs(w[i]) < 1e-4))) / size;
    }
    float3 c = 0.0, low = 1.0, high = 0.0;
    for (int y = 0; y < pairs; y++) for (int x = 0; x < pairs; x++) {
        float3 v = tex.sample(between, float2(at[x].x, at[y].y), metal::level(float(level))).rgb;
        c += v * (w[x].x * w[y].y);
        if (abs(x * 2 - pairs + 1) <= 2 && abs(y * 2 - pairs + 1) <= 2) { low = min(low, v); high = max(high, v); }
    }
    // Hardly past the darkest and lightest around, so letters get no halo.
    return clamp(c / (total.x * total.y), low * 0.7, min(high + (high - low) * 0.1, 1.0));
}

static float3 enhanced_at(float2 uv, float2 dx, float2 dy, constant Panel &p, texture2d<float> full, texture2d<float> smaller) {
    float crisp = 0.75 * p.enhance;
    if (p.level > 0) return filtered<4>(uv, dx, dy, crisp, smaller, uint(p.level - 1));
    if (p.pairs == 3) return filtered<3>(uv, dx, dy, crisp, full, 0);
    if (p.pairs == 4) return filtered<4>(uv, dx, dy, crisp, full, 0);
    return filtered<5>(uv, dx, dy, crisp, full, 0);
}

// Tint and soft white. Below half the lightest white nothing changes, so dark windows stay as they are.
static float3 toned(float3 c, float4 tone) {
    c *= tone.rgb;
    float peak = max3(c.r, c.g, c.b), knee = tone.w * 0.5;
    if (tone.w >= 1.0 || peak <= knee) return c;
    float x = (peak - knee) / (1.0 - knee);
    return c * ((knee + (1.0 - knee) * x / (1.0 + x * ((1.0 - knee) / knee - 1.0))) / peak);
}

// Level 1 from level 0: the mean of four pixels, in linear light.
vertex Varying halve_vertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    Varying out;
    out.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    out.uv = uv;
    return out;
}

fragment float4 halve_fragment(Varying in [[stage_in]], texture2d<float> full [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return full.sample(s, in.uv, level(0.0));
}

fragment float4 panel_fragment(Varying in [[stage_in]], constant Panel &p [[buffer(0)]],
                               texture2d<float> full [[texture(0)]], texture2d<float> smaller [[texture(1)]],
                               sampler s [[sampler(0)]]) {
    float2 q = (in.uv - 0.5) * p.size;
    float radius = 0.008;
    float2 d = abs(q) - p.size * 0.5 + radius;
    float distance = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
    float pixel = max(length(float2(dfdx(distance), dfdy(distance))), 1e-6);
    // Fades over 2.5 pixels, all inside the monitor: a sharper edge crawls as the head moves.
    float inside = smoothstep(0.0, 1.0, (0.5 - distance / pixel) / 2.5);
    // Taken before clamping: at the very edge the clamped place stops changing, and the filter would turn sharp there.
    float2 dx = dfdx(in.uv), dy = dfdy(in.uv), uv = saturate(in.uv);
    // Beyond the edge nothing of it is left, so it is not read there.
    float3 colour = p.enhance > 0.0 ? (inside > 0.0 ? enhanced_at(uv, dx, dy, p, full, smaller) : 0.0)
        : picture_at(uv, full.calculate_unclamped_lod(s, in.uv), dx, dy, full, smaller, s);
    // Dimmed only after toning: else a see-through page would no longer count as white, and be softened less.
    colour = toned(colour * p.brightness, p.tone) * p.light;
    // Less than one step of the 8 bits, so that dimmed and tinted gradients do not band. Exact colours stay exact.
    float grain = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    colour = max(colour + grain * 0.95 / 255.0 * max(0.077, 2.0 * sqrt(colour) - 0.05), 0.0);
    // A soft light that is gone at the end of the margin. Brighter, it would be one more line that crawls.
    float reach = saturate(1.0 - max(distance, 0.0) / margin);
    float light = p.light * p.glow * 0.05 * reach * reach * reach * (1.0 - inside);
    // Black is transparent in the glasses: premultiplied alpha keeps the surround clear.
    float3 rim = float3(1.0, 0.80, 0.58) * light;
    return float4(colour * inside + rim, max(inside, light)) * p.opacity;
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
