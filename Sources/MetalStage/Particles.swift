import CoreGraphics
import Stage
import simd

/// What the stage's renderers share about particles, in Metal: where each of a stream's is, how large a quad one needs, and
/// how each style is drawn on it. It goes after `metal_stdlib` in a renderer's own shaders, which place the quads.
package let particleShaderSource = #"""
struct Particle {
    float4 color;
    float2 position;
    float2 direction;
    float size;
    int style;          // 0 message, 1 rate, 2 fading, 3 tracer
    float height;       // only seen at a tilt, as is how steeply it climbs
    float slope;
};

struct Stream {
    float4 color;
    int pointStart;
    int pointCount;
    int firstInstance;
    int style;
    float spacing;
    float phase;
    float size;
    float length;
    float startHeight;
    float endHeight;
    float lift;
    float padding;
};

/// One of the particles of `count` streams, placed from its stream's path, spacing and phase. Its size is 0 if it's past the
/// end of its path.
Particle streamed(int index, constant Stream *streams, int count, constant float4 *points) {
    // The stream this particle belongs to: the last whose first instance is at or before it.
    int low = 0, high = count - 1;
    while (low < high) {
        int middle = (low + high + 1) / 2;
        if (streams[middle].firstInstance <= index) low = middle; else high = middle - 1;
    }
    Stream s = streams[low];
    float along = s.phase + float(index - s.firstInstance) * s.spacing;
    Particle particle = {};
    if (along > s.length || s.pointCount < 2) return particle;
    // The segment of the path it's on.
    int first = s.pointStart, last = s.pointStart + s.pointCount - 1;
    while (last - first > 1) {
        int middle = (first + last) / 2;
        if (points[middle].z <= along) first = middle; else last = middle;
    }
    float4 a = points[first], b = points[last];
    float span = max(b.z - a.z, 0.0001);
    particle.position = mix(a.xy, b.xy, clamp((along - a.z) / span, 0.0, 1.0));
    particle.direction = normalize(b.xy - a.xy + float2(0.00001, 0));
    particle.color = s.color;
    if (s.style == 2) particle.color.a *= 1.0 - along / max(s.length, 1.0);
    // Fade in and out at the ends, so particles don't pop.
    particle.color.a *= smoothstep(0.0, 6.0, along) * smoothstep(0.0, 6.0, s.length - along);
    particle.size = s.size;
    particle.style = s.style;
    float t = along / max(s.length, 0.0001);
    particle.height = mix(s.startHeight, s.endHeight, t) + s.lift * 4 * t * (1 - t);
    particle.slope = (s.endHeight - s.startHeight + s.lift * 4 * (1 - 2 * t)) / max(s.length, 0.0001);
    return particle;
}

/// How far along and across a particle's quad reaches from its middle, with room for its halo.
float2 particleExtent(int style, float radius) {
    return style == 1 ? float2(radius * 4.0, radius * 1.6) : float2(radius * 3.2, radius * 3.2);
}

/// How opaque a particle of radius `r` is at `local`, along and across from its middle, where a pixel is `px` wide.
float particleAlpha(float2 local, int style, float r, float px) {
    if (style == 1) {
        // A streak, brightest at its head.
        float halfLength = r * 2.6;
        float along = clamp(local.x, -halfLength, halfLength);
        float d = length(float2(local.x - along, local.y));
        float core = clamp(0.5 - (d - r * 0.75) / px, 0.0, 1.0);
        float head = 0.25 + 0.75 * (along + halfLength) / (2 * halfLength);
        return core * head;
    }
    float d = length(local);
    if (style == 3) {
        // A real message: a ring round a bright core, with a glow, unlike the dots and streaks counts make.
        float ring = clamp(0.5 - (abs(d - r) - max(r * 0.18, 0.6 * px)) / px, 0.0, 1.0);
        float core = clamp(0.5 - (d - r * 0.38) / px, 0.0, 1.0);
        float halo = exp(-(d * d) / (r * r * 2.5)) * 0.35;
        return max(max(ring, core), halo);
    }
    float core = clamp(0.5 - (d - r) / px, 0.0, 1.0);
    float halo = style == 0 ? exp(-(d * d) / (r * r * 3.2)) * 0.5 : 0.0;
    return max(core, halo);
}
"""#

/// A particle as the shaders read it.
package struct ParticleInstance: Equatable, Sendable, BitwiseCopyable {
    package var color: SIMD4<Float>
    package var position: SIMD2<Float>
    package var direction: SIMD2<Float>
    package var size: Float
    package var style: Int32
    package var height: Float
    package var slope: Float = 0

    package init(_ particle: StageParticle) {
        color = particle.color
        position = SIMD2(Float(particle.position.x), Float(particle.position.y))
        direction = SIMD2(Float(particle.direction.dx), Float(particle.direction.dy))
        size = Float(particle.size)
        style = particle.style.rawValue
        height = Float(particle.height)
    }
}

/// Streams as the shaders read them: a record for each and all their paths' points, from which the GPU places every
/// particle, however many there are.
package struct StreamBatch: Equatable, Sendable {
    package struct Stream: Equatable, Sendable, BitwiseCopyable {
        package var color: SIMD4<Float>
        var pointStart: Int32
        var pointCount: Int32
        var firstInstance: Int32
        var style: Int32
        var spacing: Float
        var phase: Float
        package var size: Float
        var length: Float
        package var startHeight: Float
        package var endHeight: Float
        package var lift: Float
        var padding: Float = 0
    }

    package private(set) var streams: [Stream] = []
    /// Each path's points, with how far along it each is as `z`.
    package private(set) var points: [SIMD4<Float>] = []
    /// How many particles they have between them.
    package private(set) var count = 0

    package init(_ list: [ParticleStream] = []) { add(list) }

    package mutating func removeAll() {
        streams.removeAll(keepingCapacity: true)
        points.removeAll(keepingCapacity: true)
        count = 0
    }

    package mutating func add(_ list: [ParticleStream]) {
        for stream in list {
            let (path, particles) = (stream.path, stream.count)
            guard particles > 0 else { continue }
            streams.append(Stream(
                color: stream.color, pointStart: Int32(points.count), pointCount: Int32(path.points.count),
                firstInstance: Int32(count), style: stream.style.rawValue, spacing: Float(stream.spacing),
                phase: Float(stream.phase), size: Float(stream.size), length: Float(path.length),
                startHeight: Float(path.startHeight), endHeight: Float(path.endHeight), lift: Float(path.lift)
            ))
            for (point, along) in zip(path.points, path.lengths) { points.append(SIMD4(Float(point.x), Float(point.y), Float(along), 0)) }
            count += particles
        }
    }
}
