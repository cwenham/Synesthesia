import MetalStage

/// Our own declarations of the RealityKit surface-shader functions the stage uses, so its shaders can be compiled when the
/// renderer starts, as the Metal stage's are: RealityKit's header is in Xcode, not on the system. The names, namespaces and
/// address spaces are those of `RealityKitSurfaceShader.h`, so they link to RealityKit's functions when a material is made.
/// If those ever change, making the material fails; `RealityStageTests` draws one and checks its colours.
let surfacePrelude = #"""
namespace realitykit {
namespace texture {
struct texture_data_t;
namespace api {
[[visible]] texture2d<half> custom(thread texture_data_t &data);
}
}
namespace surface {
struct surface_data_t;
namespace api {
[[visible]] thread texture::texture_data_t &textures(thread surface_data_t &data);
[[visible]] float4 custom_parameter(thread surface_data_t &data);
[[visible]] float2 uv0(thread surface_data_t &data);
[[visible]] float2 uv1(thread surface_data_t &data);
[[visible]] float4 uv2(thread surface_data_t &data);
[[visible]] float4 uv3(thread surface_data_t &data);
[[visible]] float4 uv4(thread surface_data_t &data);
[[visible]] float4 uv5(thread surface_data_t &data);
[[visible]] void set_base_color(half3 value, thread surface_data_t &data);
[[visible]] void set_emissive_color(half3 value, thread surface_data_t &data);
[[visible]] void set_opacity(half value, thread surface_data_t &data);
[[visible]] void set_roughness(half value, thread surface_data_t &data);
[[visible]] void set_metallic(half value, thread surface_data_t &data);
[[visible]] void set_specular(half value, thread surface_data_t &data);
[[visible]] void set_ambient_occlusion(half value, thread surface_data_t &data);
}
}
struct surface_parameters {
    thread surface::surface_data_t &data;
};
}
namespace rk = realitykit::surface::api;
"""#

/// What the kernels write and the surfaces read. Every mesh of the stage has these vertices; what the channels hold is up to
/// its kernel and its surface.
///
/// - A tile's face: `local` is a point of it from its middle; `extent` half its size; `a` the shape, flags, the outline's width
///   and how strong the bevel is; `b` the corner radius, the bevel's inset and the dashes' length and share.
/// - A tile's side: `local` is how far round it and up it a point is; `extent` the outline's width, less than 0 to tell it's a
///   side, and the height; `a` how brightly the lines between storeys glow; `b` how strong the line round the foot is, how
///   high the first line between storeys is, how tall a storey is, and how strong those lines are.
/// - Plates: `a` the shape, flags, the outline's width in pixels and the glow; `b` the corner radius and the glow's reach.
/// - Wires: `local` along and across; `extent` the length and half the width; `b` the dashes' length and share, and how far
///   into a dash the segment starts.
/// - Particles: `local` along and across; `extent` its radius; `a` its style.
/// - Glyphs: `local` the place in the atlas; `extent` the spread of its distances.
let stageVertexSource = #"""
struct StageVertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float2 local;
    packed_float2 extent;
    uint first;             // a colour
    uint second;
    packed_half4 a;
    packed_half4 b;
};
"""#

/// The surfaces. Colours come in as the theme has them, in sRGB, and are mixed so, as the Metal stage does; RealityKit
/// takes them linear.
let surfaceShaderSource = "#include <metal_stdlib>\nusing namespace metal;\n" + surfacePrelude + shapeShaderSource + particleShaderSource + glyphShaderSource + #"""

float3 linear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

/// A colour that's the same whichever way the light falls.
void glowing(float4 color, realitykit::surface_parameters params) {
    rk::set_emissive_color(half3(linear(color.rgb)), params.data);
    rk::set_opacity(half(color.a), params.data);
}

/// The opacity that makes a colour over the ground as bright as the Metal stage has it: that mixes colours in sRGB, and
/// RealityKit in linear light, where what's half clear, such as a halo, comes out brighter.
float asMixedInSRGB(float3 color, float opacity, float3 ground) {
    const float3 brightness = float3(0.2126, 0.7152, 0.0722);
    float below = dot(linear(ground), brightness), range = dot(linear(color), brightness) - below;
    if (abs(range) < 0.02) return opacity;
    return saturate((dot(linear(mix(ground, color, opacity)), brightness) - below) / range);
}

/// A matt colour that the sun lights, over what comes from everywhere, with `lines` over it that shine by themselves.
/// Nothing around it is reflected in it. It's as rough as can be, though RealityKit then lights it a little less from some
/// sides than others: anything smoother shows the sun as a white glint, whatever its specular is set to.
void matt(float3 color, float4 lines, float opacity, realitykit::surface_parameters params) {
    // Seen through, RealityKit would still add a little of the sun's glare.
    if (opacity < 0.002) discard_fragment();
    float everywhere = rk::custom_parameter(params.data).x;
    float3 lit = linear(color) * (1 - lines.a);
    rk::set_base_color(half3(lit), params.data);
    rk::set_emissive_color(half3(lit * everywhere + linear(lines.rgb) * lines.a), params.data);
    rk::set_opacity(half(opacity), params.data);
    rk::set_roughness(1, params.data);
    rk::set_metallic(0, params.data);
    rk::set_specular(0, params.data);
    rk::set_ambient_occlusion(0, params.data);
}

/// A line `width` pixels wide, but at least as wide as the Metal stage draws it close up.
float lineWidth(float width, float px) { return clamp(width * px, 0.9, width * 1.875 * px); }

float dashes(float place, float length, float share) {
    return length > 0 ? step(1.0 - share, fract(place / length)) : 1.0;
}

struct TileSurface {
    float2 local, extent;
    float4 color, line;
    int shape, flags;       // flags as the Metal stage's: 2 selected, 16 gated, 32 denying, 64 copy
    float width;
    float bevel;
    bool isSide;
    float foot, firstStorey, storey, storeyLine;
    float4 glow;            // of the lines between storeys, each at its number % 4
    float radius, inset, dashLength, dashShare;
};

TileSurface tileSurface(realitykit::surface_parameters params) {
    float4 a = rk::uv4(params.data), b = rk::uv5(params.data);
    TileSurface t;
    t.local = rk::uv0(params.data); t.extent = rk::uv1(params.data);
    t.color = rk::uv2(params.data); t.line = rk::uv3(params.data);
    t.shape = int(a.x + 0.5); t.flags = int(a.y + 0.5); t.width = a.z; t.bevel = a.w;
    t.isSide = t.extent.x < 0;
    if (t.isSide) { t.width = -t.extent.x; t.glow = a; }
    t.foot = b.x; t.firstStorey = b.y; t.storey = b.z; t.storeyLine = b.w;
    t.radius = b.x; t.inset = b.y; t.dashLength = b.z; t.dashShare = b.w;
    return t;
}

[[visible]] void tile_surface(realitykit::surface_parameters params) {
    TileSurface t = tileSurface(params);
    float3 color = t.line.rgb;
    float line;
    if (t.isSide) {
        // The outline carries on over the edge, and there's a faint one round the foot.
        float px = max(fwidth(t.local.y), 1e-5);
        float width = lineWidth(t.width, px) * 0.5;
        line = max(fill(t.extent.y - t.local.y - width, px), fill(t.local.y - width, px) * t.foot);
        // A line between storeys, fading out once they're too close together to tell apart.
        float storey = round((t.local.y - t.firstStorey) / max(t.storey, 1e-3));
        if (t.storey > 0 && storey >= 0) {
            float glow = storey > 0 ? t.glow[int(storey) % 4] : 0.0;
            glow *= glow;
            float d = t.local.y - t.firstStorey - storey * t.storey;
            float between = stroke(d, width * (1 + glow), px);
            line = max(line, between * mix(t.storeyLine * smoothstep(3.0, 8.0, t.storey / px), 1.0, glow));
            // Just reached, it shines, and lights the wall either side of it, fading out halfway to the next line.
            float lit = max(1 - abs(d) / (0.5 * t.storey), 0.0);
            line = max(line, 0.7 * glow * lit * lit * lit);
            color = mix(color, float3(1), 0.6 * glow * between);
        }
    } else {
        float d = sdShape(t.local, t.shape, t.extent, t.radius, t.radius);
        float px = max(fwidth(d), 1e-5);
        float width = lineWidth(t.width, px);
        line = stroke(d + width * 0.5, width, px);
        if ((t.flags & 64) != 0) line *= dashes(dashPlace(t.local, t.shape, t.extent), t.dashLength, t.dashShare);
        line = max(line, t.bevel * stroke(d + t.inset, width * 0.6, px));
        if ((t.flags & 16) != 0) {
            float size = min(t.extent.x, t.extent.y) * (t.shape == 0 || t.shape == 1 ? 0.8 : 0.55);
            float lock = sdLock(t.local - lockCentre(t.shape, t.extent), size);
            float lockPx = max(fwidth(lock), 1e-5);
            float covered = size / lockPx > 9.0 ? 0.85 * fill(lock, lockPx) * fill(d, px) : 0.0;
            // Refusing messages, the lock alone turns the colour of errors.
            if (covered > line && (t.flags & 32) != 0) color = rk::custom_parameter(params.data).yzw;
            line = max(line, covered);
        }
    }
    matt(t.color.rgb, float4(color, line), 1, params);
}

/// A tile that isn't running yet, or is being mended: a faint face and an outline of dashes, flat on the ground.
[[visible]] void ghost_surface(realitykit::surface_parameters params) {
    TileSurface t = tileSurface(params);
    float d = sdShape(t.local, t.shape, t.extent, t.radius, t.radius);
    float px = max(fwidth(d), 1e-5);
    float width = lineWidth(t.width, px) * ((t.flags & 2) != 0 ? 1.0 : 1.2);
    float dash = dashes(dashPlace(t.local, t.shape, t.extent), t.dashLength, t.dashShare);
    float4 color = premultiply(t.color.rgb, t.color.a);
    color = over(color, premultiply(t.line.rgb, dash * stroke(d + width * 0.5, width, px)));
    glowing(float4(color.rgb / max(color.a, 1e-4), color.a), params);
}

/// A plate on the ground, or only the glow round one: the Metal stage's regions, and the glow round its tiles.
[[visible]] void plate_surface(realitykit::surface_parameters params) {
    float2 local = rk::uv0(params.data), extent = rk::uv1(params.data);
    float4 plate = rk::uv2(params.data), edge = rk::uv3(params.data);
    float4 a = rk::uv4(params.data), b = rk::uv5(params.data);
    int shape = int(a.x + 0.5), flags = int(a.y + 0.5);     // 1 dashed, 2 only a glow, 4 facing the view
    float d = sdShape(local, shape, extent, b.x, b.x);
    float px = max(fwidth(d), 1e-5);
    float inside = fill(d, px);
    float outside = max(d, 0.0);
    if ((flags & 2) != 0) {
        // Brought to nothing where the plate's quad ends, so it doesn't end in a square.
        float reach = max(b.y, 0.01);
        float fade = saturate(1 - outside / (reach * 4));
        matt(float3(0), float4(edge.rgb, 1), a.w * exp(-outside / reach) * fade * fade * (1 - inside), params);
        return;
    }
    float width = a.z * px;
    float line = clamp(0.5 - (abs(d + width * 0.5) - width * 0.5) / px, 0.0, 1.0);
    if ((flags & 1) != 0) line *= step(0.45, fract((local.x + local.y) / (b.y * 0.75)));
    float halo = exp(-(outside * outside) / max(b.y * b.y, 1e-6)) * (1 - inside) * a.w * 0.5;
    // The outline and glow shine; the plate under them takes the light.
    float lines = max(edge.a * line, halo);
    float opacity = 1 - (1 - plate.a * inside) * (1 - lines);
    matt(plate.rgb, float4(edge.rgb, lines / max(opacity, 1e-4)), opacity, params);
}

[[visible]] void wire_surface(realitykit::surface_parameters params) {
    float2 local = rk::uv0(params.data), extent = rk::uv1(params.data);
    float4 color = rk::uv2(params.data), b = rk::uv5(params.data);
    float d = length(float2(local.x - clamp(local.x, 0.0, extent.x), local.y)) - extent.y;
    float coverage = fill(d, max(fwidth(d), 1e-5));
    if (b.x > 0) coverage *= step(fract((b.z + local.x) / b.x), b.y);
    glowing(float4(color.rgb, color.a * coverage), params);
}

[[visible]] void particle_surface(realitykit::surface_parameters params) {
    float2 local = rk::uv0(params.data);
    float4 color = rk::uv2(params.data);
    // Across it, since a streak seen end on is squashed along its length.
    float px = max(length(float2(dfdx(local.y), dfdy(local.y))), 1e-5);
    float alpha = particleAlpha(local, int(rk::uv4(params.data).x + 0.5), rk::uv1(params.data).x, px);
    glowing(float4(color.rgb, asMixedInSRGB(color.rgb, color.a * alpha, rk::custom_parameter(params.data).yzw)), params);
}

[[visible]] void glyph_surface(realitykit::surface_parameters params) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = rk::uv0(params.data);
    float4 color = rk::uv2(params.data);
    texture2d<half> atlas = realitykit::texture::api::custom(rk::textures(params.data));
    // Text faces the view, so a pixel's as many texels one way as the other.
    float texels = max(length(float2(dfdx(uv.x), dfdy(uv.x))) * atlas.get_width(), 1e-5);
    float alpha = color.a * glyphCoverage(float(atlas.sample(smooth, uv).r), rk::uv1(params.data).x, 1 / texels);
    glowing(float4(color.rgb, asMixedInSRGB(color.rgb, alpha, rk::custom_parameter(params.data).yzw)), params);
}

/// How much of the ground shows through the haze, `far` off in the camera's distances. It fades evenly down the view, not along
/// the ground, most of which the horizon has in a line or two.
float clearness(float far, float fadeFrom, float fadeTo) { return smoothstep(1 / fadeTo, 1 / fadeFrom, 1 / far); }

/// How much of a dot of the grid a pixel has, `radius` pixels round wherever it is. The grid's a cell wide each way, and `across`
/// and `down` are how far through it one pixel goes.
float gridDot(float2 place, float2 across, float2 down, float radius) {
    float2 from = place - round(place);
    float area = across.x * down.y - across.y * down.x;
    if (abs(area) < 1e-9) return 0;
    float2 pixels = float2(from.x * down.y - from.y * down.x, from.y * across.x - from.x * across.y) / area;
    return saturate(radius - length(pixels) + 0.5);
}

/// The ground, with its dots thinning out as they come closer together, to every fifth: 40 to 200 pixels apart wherever they are.
[[visible]] void ground_surface(realitykit::surface_parameters params) {
    float2 place = rk::uv0(params.data), fromEye = rk::uv1(params.data);
    float4 a = rk::uv4(params.data);
    float2 across = dfdx(place), down = dfdy(place);
    float cell = 1 / max(max(length(across), length(down)), 1e-6);
    float level = log(80 / cell) / log(5.0), fine = floor(level);
    float spacing = pow(5.0, fine);
    float dots = max(
        gridDot(place / spacing, across / spacing, down / spacing, a.x) * (1 - smoothstep(0.3, 0.9, level - fine)),
        gridDot(place / (spacing * 5), across / (spacing * 5), down / (spacing * 5), a.x)
    );
    // So dark and so even, its shades would show as bands, but for a grain finer than the eye sees.
    float grain = fract(sin(dot(fromEye, float2(127.1, 311.7))) * 43758.55) - 0.5;
    matt(mix(rk::uv2(params.data).rgb, rk::uv3(params.data).rgb, dots) + grain * 1.5 / 255, float4(0), 1, params);
}

/// The sky's colour over the ground, up to all of it far off. The ground can't be seen through instead: however clear, RealityKit
/// would have the sun glare on it toward the horizon, and it would end in an edge.
[[visible]] void haze_surface(realitykit::surface_parameters params) {
    float4 a = rk::uv4(params.data);
    float clear = clearness(length(float3(rk::uv1(params.data), a.y)), a.z, a.w);
    glowing(float4(rk::custom_parameter(params.data).yzw, 1 - clear), params);
}

[[visible]] void star_surface(realitykit::surface_parameters params) {
    float2 local = rk::uv0(params.data);
    float4 color = rk::uv2(params.data);
    glowing(float4(color.rgb, color.a * exp(-dot(local, local))), params);
}
"""#

/// The kernels that write the meshes: each takes a list of records the stage made, and writes every record's vertices.
let kernelSource = "#include <metal_stdlib>\nusing namespace metal;\n" + stageVertexSource + particleShaderSource + glyphShaderSource + #"""

/// How the view sees the ground at its middle, for what keeps its size on screen, and where from, for what faces it.
struct Placement {
    float unitsPerPoint;
    float unitsPerPixel;
    uint verticesPerRecord;
    uint count;
    float4 eye;             // and how far it is from the middle
    float4 right, up, back; // the view's axes
};

/// Heights that keep what lies on the ground apart: a share of a point on screen, so it's as good at every zoom.
float above(int layer, constant Placement &p) { return float(layer) * 0.4 * p.unitsPerPoint; }

/// What a mesh has past its last record, since it's told of a few more than there are: nothing, all of it in one place.
StageVertex spare() { return StageVertex {}; }

struct TileRecord {
    float4 face, side, line;
    float2 center, extent;
    float height, radius, inset, width;
    float dashLength, dashShare;
    float bevel, foot;
    int shape, flags;
    float firstStorey, storey, storeyLine;
    float padding[3];
    float4 storeyGlow;
};

struct PrismVertex {
    float2 local;
    float2 normal;
    float side, top, run, padding;
};

kernel void place_tiles(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                        const device TileRecord *tiles [[buffer(2)]], const device PrismVertex *prism [[buffer(3)]],
                        uint id [[thread_position_in_grid]]) {
    if (id / p.verticesPerRecord >= p.count) { out[id] = spare(); return; }
    TileRecord t = tiles[id / p.verticesPerRecord];
    PrismVertex v = prism[id % p.verticesPerRecord];
    bool side = v.side > 0.5;
    float height = t.height * v.top;
    StageVertex o;
    o.position = float3(t.center.x + v.local.x, t.height > 0 ? height : above(3, p), t.center.y + v.local.y);
    o.normal = side ? float3(v.normal.x, 0, v.normal.y) : float3(0, 1, 0);
    o.local = side ? float2(v.run, height) : v.local;
    o.extent = side ? float2(-t.width, t.height) : t.extent;
    o.first = pack_float_to_unorm4x8(side ? t.side : t.face);
    o.second = pack_float_to_unorm4x8(t.line);
    o.a = side ? half4(t.storeyGlow) : half4(half(t.shape), half(t.flags), half(t.width), half(t.bevel));
    o.b = side ? half4(half(t.foot), half(t.firstStorey), half(t.storey), half(t.storeyLine)) : half4(half(t.radius), half(t.inset), half(t.dashLength), half(t.dashShare));
    out[id] = o;
}

struct PlateRecord {
    float4 fill, stroke;
    float2 center, extent;
    float radius, width, glow, reach;       // the reach in points, or in world units if it's only a glow
    int shape, flags;
    float2 anchor;                          // what it turns about, if it faces the view
};

/// How large something is seen at a place, against the same at the middle of the view.
float nearness(float3 place, constant Placement &p) { return p.eye.w / max(dot(p.eye.xyz - place, p.back.xyz), 0.01 * p.eye.w); }

/// Where a point of a label goes when the label turns about its anchor to face the view.
float3 turned(float2 place, float2 anchor, constant Placement &p) {
    float2 off = place - anchor;
    return float3(anchor.x, 0, anchor.y) + p.right.xyz * off.x - p.up.xyz * off.y;
}

float2 corner(uint id) { return float2(float(id & 1), float((id >> 1) & 1)); }

kernel void place_plates(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                         const device PlateRecord *plates [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id / 4 >= p.count) { out[id] = spare(); return; }
    PlateRecord r = plates[id / 4];
    bool glow = (r.flags & 2) != 0, faces = (r.flags & 4) != 0;
    float point = p.unitsPerPoint / (faces ? nearness(float3(r.anchor.x, 0, r.anchor.y), p) : 1.0);
    float reach = glow ? r.reach : r.reach * point;
    float margin = reach * (glow ? 4.0 : 2.5) + (r.width + 2) * point;
    float2 local = (corner(id) * 2 - 1) * (r.extent + margin);
    StageVertex o;
    o.position = faces ? turned(r.center + local, r.anchor, p) : float3(r.center.x + local.x, above(1, p), r.center.y + local.y);
    o.normal = float3(0, 1, 0);
    o.local = local;
    o.extent = r.extent;
    o.first = pack_float_to_unorm4x8(r.fill);
    o.second = pack_float_to_unorm4x8(r.stroke);
    o.a = half4(half(r.shape), half(r.flags), half(r.width * p.unitsPerPoint / p.unitsPerPixel), half(r.glow));
    o.b = half4(half(min(r.radius, min(r.extent.x, r.extent.y))), half(reach), 0, 0);
    out[id] = o;
}

struct WireRecord {
    float4 color;
    float2 a, b;
    float heightA, heightB;
    float width;                            // pixels
    float along;
    float dashLength, dashShare;
    int dashInPixels;
    float padding;
};

kernel void place_wires(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                        const device WireRecord *wires [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id / 4 >= p.count) { out[id] = spare(); return; }
    WireRecord w = wires[id / 4];
    float2 delta = w.b - w.a;
    float length = metal::length(delta);
    float2 along = length > 0 ? delta / length : float2(1, 0);
    float halfWidth = max(w.width * p.unitsPerPixel, 0.8) * 0.5;
    // Room for its round ends and soft edges, more of it than on a map, since the view may tilt.
    float reach = halfWidth + 3 * p.unitsPerPixel;
    float2 c = corner(id);
    float2 local = float2(mix(-reach, length + reach, c.x), mix(-reach, reach, c.y));
    float2 place = w.a + along * local.x + float2(-along.y, along.x) * local.y;
    float dash = w.dashInPixels != 0 ? max(w.dashLength * p.unitsPerPixel, 1e-6) : w.dashLength;
    StageVertex o;
    o.position = float3(place.x, mix(w.heightA, w.heightB, c.x) + above(2, p), place.y);
    o.normal = float3(0, 1, 0);
    o.local = local;
    o.extent = float2(length, halfWidth);
    o.first = pack_float_to_unorm4x8(w.color);
    o.second = 0;
    o.a = half4(0);
    o.b = half4(half(dash), half(w.dashShare), dash > 0 ? half(fmod(w.along, dash)) : 0, 0);
    out[id] = o;
}

/// A quad facing the view, turned the way the particle goes as it's seen. Lone ones are written by `place_particles`, a
/// stream's by `place_streams`.
StageVertex facing(Particle particle, uint id, constant Placement &p) {
    float3 middle = float3(particle.position.x, particle.height + above(3, p), particle.position.y);
    // As small as a pixel lets it be, where it is.
    float px = p.unitsPerPixel / nearness(middle, p);
    float radius = max(particle.size, 0.9 * px);
    float3 ahead = normalize(float3(particle.direction.x, particle.slope, particle.direction.y) + float3(1e-6, 0, 0));
    float2 seen = float2(dot(ahead, p.right.xyz), dot(ahead, p.up.xyz));
    float share = length(seen);
    seen = share > 1e-4 ? seen / share : float2(1, 0);
    float2 local = particle.size > 0 ? (corner(id) * 2 - 1) * particleExtent(particle.style, radius) : float2(0);
    // A streak going toward the view or away looks shorter, down to a dot.
    float squash = particle.style == 1 ? max(share, 0.4) : 1.0;
    float3 along = p.right.xyz * seen.x + p.up.xyz * seen.y, across = p.right.xyz * seen.y - p.up.xyz * seen.x;
    StageVertex o;
    o.position = middle + along * local.x * squash + across * local.y;
    o.normal = p.back.xyz;
    o.local = local;
    o.extent = float2(radius, 0);
    o.first = pack_float_to_unorm4x8(particle.color);
    o.second = 0;
    o.a = half4(half(particle.style), 0, 0, 0);
    o.b = half4(0);
    return o;
}

kernel void place_particles(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                            const device Particle *particles [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id / 4 >= p.count) { out[id] = spare(); return; }
    out[id] = facing(particles[id / 4], id, p);
}

kernel void place_streams(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]], constant Stream *streams [[buffer(2)]],
                          constant float4 *points [[buffer(3)]], uint id [[thread_position_in_grid]]) {
    out[id] = facing(streamed(int(id / 4), streams, int(p.count), points), id, p);
}

kernel void place_glyphs(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                         const device Glyph *glyphs [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id / 4 >= p.count) { out[id] = spare(); return; }
    Glyph g = glyphs[id / 4];
    float2 c = corner(id);
    StageVertex o;
    o.position = turned(g.origin + g.size * c, g.anchor, p);
    o.normal = p.back.xyz;
    o.local = mix(g.uvMin, g.uvMax, c);
    o.extent = float2(g.spread, 0);
    o.first = pack_float_to_unorm4x8(g.color);
    o.second = 0;
    o.a = half4(0);
    o.b = half4(0);
    out[id] = o;
}

struct GroundRecord {
    float4 color, grid;
    float2 center, into;
    float spacing, dotRadius, fadeFrom, fadeTo;
};

/// - Ground: `local` its place in the grid, in cells; `extent` how far it is along the ground from under the camera, `a` the
///   dots' radius in pixels, how high the camera is, and where the ground fades: all but the dots in the camera's distances.
kernel void place_ground(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]],
                         constant GroundRecord *grounds [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id / 4 >= p.count) { out[id] = spare(); return; }
    GroundRecord g = grounds[id / 4];
    float2 from = (corner(id) * 2 - 1) * g.fadeTo * 1.05 * p.eye.w;
    StageVertex o;
    o.position = float3(g.center.x + from.x, 0, g.center.y + from.y);
    o.normal = float3(0, 1, 0);
    o.local = g.into + from / g.spacing;
    o.extent = (g.center + from - p.eye.xz) / p.eye.w;
    o.first = pack_float_to_unorm4x8(g.color);
    o.second = pack_float_to_unorm4x8(g.grid);
    o.a = half4(half(g.dotRadius), half(p.eye.y / p.eye.w), half(g.fadeFrom), half(g.fadeTo));
    o.b = half4(0);
    out[id] = o;
}

struct Sky {
    float4 color, tint;
    float travel, size, brightness;
    uint stars;
    float fadeFrom, fadeTo;
    float padding[2];
};

/// Three numbers from 0 to 1 for each star on each of its journeys.
float3 scattered(uint star, uint journey, uint which) {
    uint3 v = uint3(star, journey, which) * 1664525u + 1013904223u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    return float3(v >> 8u) / 16777216.0;
}

/// A star, on its way from up the page, over the city and away down it, then again somewhere new. It's drawn far beyond the
/// ground, in the direction it's in.
kernel void place_stars(device StageVertex *out [[buffer(0)]], constant Placement &p [[buffer(1)]], constant Sky *sky [[buffer(2)]],
                        uint id [[thread_position_in_grid]]) {
    out[id] = spare();
    uint star = id / 4;
    if (p.count == 0 || star >= sky->stars) return;
    float age = sky->travel + scattered(star, 0, 0).x, along = fract(age);
    uint journey = uint(age) % 100;
    float3 place = scattered(star, journey, 1), own = scattered(star, journey, 2);
    float3 at = float3(place.x * 2.4 - 1.2, place.y * 1.1 - 0.1, along * 2 - 1);
    float near = 1 - saturate(length(at) / 1.4);
    float3 toward = normalize(at);
    // Over the ground they come out as it goes into the haze.
    float ground = toward.y < 0 ? smoothstep(1 / sky->fadeTo, 1 / sky->fadeFrom, -toward.y * p.eye.w / p.eye.y) : 0;
    toward *= 45 * p.eye.w;
    float depth = -dot(toward, p.back.xyz) / p.eye.w;
    if (depth <= 0) return;
    float size = sky->size * mix(0.5, 1.2, near) * mix(0.6, 1.25, own.x), least = 0.7 * p.unitsPerPixel / p.unitsPerPoint;
    float radius = max(size, least);
    float shows = smoothstep(0.0, 0.15, along) * (1 - smoothstep(0.85, 1.0, along)) * mix(0.35, 1.0, near) * (1 - ground) * size / radius;
    float2 local = (corner(id) * 2 - 1) * 2.2;
    StageVertex o;
    o.position = p.eye.xyz + toward + (p.right.xyz * local.x - p.up.xyz * local.y) * radius * p.unitsPerPoint * depth;
    o.normal = p.back.xyz;
    o.local = local;
    o.extent = float2(0);
    o.first = pack_float_to_unorm4x8(float4(own.y > 0.72 ? sky->tint.rgb : sky->color.rgb, saturate(shows * sky->brightness)));
    o.second = 0;
    o.a = half4(0);
    o.b = half4(0);
    out[id] = o;
}
"""#
