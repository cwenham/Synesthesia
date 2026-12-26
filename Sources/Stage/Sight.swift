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

    /// Whether something on the ground that's somewhere within `box` might come within `reach` view points of the view.
    func sees(within box: CGRect, reach: CGFloat) -> Bool {
        camera.viewRect(box, in: viewSize).insetBy(dx: -reach, dy: -reach).intersects(CGRect(origin: .zero, size: viewSize))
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

    /// Where a tile is seen, from the ground to its roof; nil where it isn't drawn.
    func area(of tile: StageTile) -> CGRect? {
        let frame = tile.frame
        guard scale(at: CGPoint(x: frame.midX, y: frame.midY)) != nil else { return nil }
        let corners = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
        return CGRect(around: corners.flatMap { corner in [0, tile.height].map { camera.viewPoint(corner, height: $0, in: viewSize) } })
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

/// A rect on the ground as the view has it: turned by quarters to the heading, so its far side is at the top and its left is on
/// the left, for putting a label at one of its corners whichever way it's seen from.
struct ViewedRect {
    /// The far left corner.
    let corner: CGPoint
    /// Its size across the view, and into it.
    let width: CGFloat
    let depth: CGFloat
    private let right: CGVector
    private let near: CGVector

    init(_ rect: CGRect, heading: CGFloat) {
        let quarter = Int((heading / (.pi / 2)).rounded()) & 3
        right = [CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1)][quarter]
        near = CGVector(dx: -right.dy, dy: right.dx)
        corner = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)][quarter]
        (width, depth) = quarter & 1 == 0 ? (rect.width, rect.height) : (rect.height, rect.width)
    }

    /// The point `across` to the right of the far left corner, and `nearer` toward the viewer.
    func point(across: CGFloat, nearer: CGFloat) -> CGPoint {
        CGPoint(x: corner.x + right.dx * across + near.dx * nearer, y: corner.y + right.dy * across + near.dy * nearer)
    }
}

extension CGRect {
    /// Where a label of something standing on it goes from: the left end, in the view, of its near side.
    func labelAnchor(heading: CGFloat) -> CGPoint {
        guard heading != 0 else { return CGPoint(x: minX, y: maxY) }
        let (c, s) = (cos(heading), sin(heading))
        let across = width / 2 * abs(c) + height / 2 * abs(s), toward = width / 2 * abs(s) + height / 2 * abs(c)
        return CGPoint(x: midX - c * across - s * toward, y: midY - s * across + c * toward)
    }
}
