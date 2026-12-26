import CoreGraphics

/// What a camera sees in a view of one size: whether something is in sight, and how large it's seen where it is. Tilted,
/// that differs from place to place, so everything drawn at a size on screen, and every choice of how much detail to
/// draw, asks here about its own place. Flat, it's the camera's scale everywhere.
struct Sight {
    let camera: Camera
    let viewSize: CGSize
    private let ground: VisibleGround

    /// With room for what stands `height` tall just below the view.
    init(_ camera: Camera, in viewSize: CGSize, standing height: CGFloat = 0) {
        self.camera = camera
        self.viewSize = viewSize
        ground = camera.visibleGround(in: viewSize, standing: height)
    }

    /// Whether any of a rect of the ground is in sight, or what stands on it is.
    func sees(_ rect: CGRect) -> Bool { ground.intersects(rect) }

    /// Whether any of a wire comes within `reach` view points of the view, wherever it rises to.
    func sees(_ wire: StageWire, within reach: CGFloat) -> Bool {
        // Flat, its box does as well as its points, and there's no need to find where each is seen.
        let shown = camera.isFlat ? camera.viewRect(CGRect(around: wire.points), in: viewSize) : CGRect(around: seen(wire))
        return shown.insetBy(dx: -reach, dy: -reach).intersects(CGRect(origin: .zero, size: viewSize))
    }

    /// How many view points a world unit takes at a point on the ground; nil behind the camera or further off than it sees,
    /// where there's nothing to draw or to label.
    func scale(at point: CGPoint) -> CGFloat? {
        if camera.isFlat { return camera.scale }
        let scale = camera.scale(at: point, in: viewSize)
        return scale * Camera.farLimit >= camera.scale ? scale : nil
    }

    /// The same for a plate: at the part of it nearest what the view looks at, or 0 when that's out of sight.
    func scale(of rect: CGRect) -> CGFloat {
        let middle = camera.center
        return scale(at: CGPoint(x: min(max(middle.x, rect.minX), rect.maxX), y: min(max(middle.y, rect.minY), rect.maxY))) ?? 0
    }

    /// How far a point of the view is from a wire as it's seen there, in view points.
    func distance(from point: CGPoint, to wire: StageWire) -> CGFloat {
        if camera.isFlat { return wire.distance(to: camera.worldPoint(point, in: viewSize)) * camera.scale }
        return StageWire(id: wire.id, kind: wire.kind, points: seen(wire), color: wire.color).distance(to: point)
    }

    /// Where a label that keeps its size on screen is seen, given where it lies flat on the ground and the point it's the
    /// label of: tilted, it turns to face the camera about that point.
    func area(ofLabel label: CGRect, of point: CGPoint) -> CGRect {
        guard !camera.isFlat, let scale = scale(at: point) else { return camera.viewRect(label, in: viewSize) }
        let seen = camera.viewPoint(point, in: viewSize)
        return CGRect(x: seen.x + (label.minX - point.x) * scale, y: seen.y + (label.minY - point.y) * scale, width: label.width * scale, height: label.height * scale)
    }

    /// A wire's points as they're seen.
    private func seen(_ wire: StageWire) -> [CGPoint] {
        zip(wire.points, wire.lengths).map { camera.viewPoint($0, height: wire.height(at: $1), in: viewSize) }
    }
}
