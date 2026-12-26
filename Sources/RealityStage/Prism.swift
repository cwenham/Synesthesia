import CoreGraphics
import Stage
import simd

/// A tile's shape standing up: its face, and the side under the face's outline, one unit tall. The kernel that places tiles
/// gives each its own height and colours.
struct Prism {
    /// A vertex as the kernel reads it. `local` is from the tile's middle, x to the right and y down.
    struct Vertex: Equatable {
        var local: SIMD2<Float>
        /// Straight out of the side there; the face's points straight up.
        var normal: SIMD2<Float>
        /// 1 on the side, 0 on the face.
        var side: Float
        /// 1 at the top, 0 at the foot.
        var top: Float
        /// How far round the side it is.
        var run: Float
        var padding: Float = 0
    }

    private(set) var vertices: [Vertex] = []
    private(set) var indices: [UInt32] = []
    /// The way round the side.
    private(set) var around: Float = 0

    init(_ shape: TileShape, size: CGSize, cornerRadius: Float) {
        let outline = Outline(shape, size: size, cornerRadius: cornerRadius).points
        // The face, a fan round its middle, which is inside every shape. Clockwise as seen on the page's axes, x right and y
        // down, is anticlockwise from above, which is the front.
        let middle = outline.reduce(SIMD2<Float>()) { $0 + $1.place } / Float(outline.count)
        vertices.append(Vertex(local: middle, normal: .zero, side: 0, top: 1, run: 0))
        vertices += outline.map { Vertex(local: $0.place, normal: .zero, side: 0, top: 1, run: 0) }
        let count = UInt32(outline.count)
        for index in 0..<count { indices += [0, 1 + (index + 1) % count, 1 + index] }
        // The side, a strip that ends where it began.
        for (index, point) in (outline + outline.prefix(1)).enumerated() {
            if index > 0 { around += simd_distance(point.place, outline[index - 1].place) }
            for top in [Float(0), 1] { vertices.append(Vertex(local: point.place, normal: point.normal, side: 1, top: top, run: around)) }
        }
        for index in 0..<count {
            let foot = 1 + count + index * 2
            indices += [foot, foot + 1, foot + 2, foot + 2, foot + 1, foot + 3]
        }
    }
}

/// A tile's outline, clockwise as seen, with its corners rounded as the shaders round them (`sdShape`).
struct Outline {
    struct Point {
        var place: SIMD2<Float>
        /// Straight out of it.
        var normal: SIMD2<Float>
    }

    let points: [Point]

    init(_ shape: TileShape, size: CGSize, cornerRadius: Float) {
        let half = SIMD2(Float(size.width), Float(size.height)) / 2
        switch shape {
        case .circle:
            points = Self.arc(round: .zero, radius: half.x, from: 0, turning: 2 * .pi, steps: 48).dropLast()
        case .rectangle:
            let radius = min(cornerRadius, half.x, half.y)
            let inner = half - radius
            points = Self.rounded([[-inner.x, -inner.y], [inner.x, -inner.y], [inner.x, inner.y], [-inner.x, inner.y]], radius: radius)
        case .filter:
            points = Self.triangle([[-half.x, -half.y], [half.x, -half.y], [0, half.y]], cornerRadius: cornerRadius)
        case .send:
            points = Self.triangle([[-half.x, -half.y], [half.x, 0], [-half.x, half.y]], cornerRadius: cornerRadius)
        case .receive:
            points = Self.triangle([[half.x, -half.y], [half.x, half.y], [-half.x, 0]], cornerRadius: cornerRadius)
        }
    }

    /// Shrunk toward its middle, then grown back round, so its size stays the same.
    private static func triangle(_ corners: [SIMD2<Float>], cornerRadius: Float) -> [Point] {
        let opposite = (0..<3).map { simd_distance(corners[($0 + 1) % 3], corners[($0 + 2) % 3]) }
        let perimeter = opposite.reduce(0, +)
        let middle = (corners[0] * opposite[0] + corners[1] * opposite[1] + corners[2] * opposite[2]) / perimeter
        let (u, v) = (corners[1] - corners[0], corners[2] - corners[0])
        let inradius = abs(u.x * v.y - v.x * u.y) / perimeter
        let radius = min(cornerRadius, inradius * 0.6)
        let shrink = (inradius - radius) / inradius
        return rounded(corners.map { middle + ($0 - middle) * shrink }, radius: radius)
    }

    /// The outline `radius` outside a clockwise polygon: an arc round each corner, which straight sides join.
    private static func rounded(_ corners: [SIMD2<Float>], radius: Float) -> [Point] {
        func outward(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { atan2(-(b.x - a.x), b.y - a.y) }
        return corners.indices.flatMap { index -> [Point] in
            let corner = corners[index]
            let from = outward(corners[(index + corners.count - 1) % corners.count], corner)
            var turn = outward(corner, corners[(index + 1) % corners.count]) - from
            if turn < 0 { turn += 2 * .pi }
            return arc(round: corner, radius: radius, from: from, turning: turn, steps: 8)
        }
    }

    private static func arc(round middle: SIMD2<Float>, radius: Float, from: Float, turning: Float, steps: Int) -> [Point] {
        (0...steps).map { step in
            let angle = from + turning * Float(step) / Float(steps)
            let normal = SIMD2(cos(angle), sin(angle))
            return Point(place: middle + normal * radius, normal: normal)
        }
    }
}
