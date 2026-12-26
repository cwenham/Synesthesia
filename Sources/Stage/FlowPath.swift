import CoreGraphics

/// The way a line between pipelines, hosts or endpoints runs. Its points are only worked out when it's asked for them, and only as
/// far as they're needed: there can be thousands of lines, most of them out of sight or drawn as stubs.
struct FlowPath {
    /// Only this much of it, from its start or up to its end.
    struct Stub {
        var length: CGFloat
        var atEnd: Bool
    }

    /// What it's drawn by, a Bézier curve's: its first and last are its ends, and it's all within the box round them.
    private let controls: [CGPoint]
    private let steps: Int
    var stub: Stub?

    /// Bows to the left of the way it runs, by `bend` of its length, so flows both ways don't lie on each other.
    static func curve(from a: CGPoint, to b: CGPoint, bend: CGFloat) -> FlowPath {
        let dx = b.x - a.x, dy = b.y - a.y
        return FlowPath(controls: [a, CGPoint(x: (a.x + b.x) / 2 + dy * bend, y: (a.y + b.y) / 2 - dx * bend), b], steps: 20)
    }

    /// Out of one tile's right side and into another's left, as wires are, looping round when `b` is behind `a`.
    static func cable(from a: CGPoint, to b: CGPoint) -> FlowPath {
        let dx = b.x - a.x, dy = b.y - a.y
        let reach = dx > 0 ? max(dx * 0.5, min(abs(dy) * 0.3, 600), 60) : max(abs(dy) * 0.6, -dx * 0.25, 160)
        return FlowPath(controls: [a, CGPoint(x: a.x + reach, y: a.y), CGPoint(x: b.x - reach, y: b.y), b], steps: 32)
    }

    func cut(to stub: Stub?) -> FlowPath {
        var path = self
        path.stub = stub
        return path
    }

    /// A box that holds all that's drawn of it, though it may be larger.
    var box: CGRect {
        guard let stub else { return CGRect(around: controls) }
        return CGRect(origin: stub.atEnd ? controls.last! : controls[0], size: .zero).insetBy(dx: -stub.length, dy: -stub.length)
    }

    var points: [CGPoint] {
        guard let stub else { return (0...steps).map(point) }
        // From the end that's kept, only as far as it goes.
        var kept = [point(stub.atEnd ? steps : 0)], left = stub.length
        for step in 1...steps {
            let last = kept.last!, next = point(stub.atEnd ? steps - step : step)
            let length = hypot(next.x - last.x, next.y - last.y)
            if length >= left {
                let t = length > 0 ? left / length : 0
                kept.append(CGPoint(x: last.x + (next.x - last.x) * t, y: last.y + (next.y - last.y) * t))
                break
            }
            kept.append(next)
            left -= length
        }
        return stub.atEnd ? kept.reversed() : kept
    }

    private func point(_ step: Int) -> CGPoint {
        let t = CGFloat(step) / CGFloat(steps), u = 1 - t
        let weights = controls.count == 3 ? SIMD4(u * u, 2 * u * t, t * t, 0) : SIMD4(u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
        return controls.indices.reduce(into: .zero) { point, index in
            point.x += weights[index] * controls[index].x
            point.y += weights[index] * controls[index].y
        }
    }
}
