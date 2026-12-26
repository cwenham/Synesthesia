import CoreGraphics
import Foundation
import simd

/// Where the stage is seen from. The stage is flat ground, x to the right and y down; the camera looks at the point of it
/// in the middle of the view, from straight above unless it's tilted.
///
/// Seen from straight above, perspective changes nothing on flat ground, so `scale` and `center` say everything, as on a
/// map. Tilted, what's nearer is larger: `scale` is then the scale at the middle of the view, and how far away the camera
/// is follows from it, so tilting or turning keeps the middle where it is and at its size.
public struct Camera: Sendable, Equatable {
    /// The ground at the middle of the view.
    public var center: CGPoint
    /// How many view points a world unit takes, at the middle of the view.
    public var scale: CGFloat
    /// How far it's tilted from looking straight down, in radians: from 0 to ``maximumPitch``.
    public var pitch: CGFloat {
        didSet { pitch = Self.withinReach(pitch) }
    }
    /// Which way on the ground is up in the view, as on a compass: clockwise from up the page, in radians.
    public var heading: CGFloat
    /// The angle the view takes in from its top to its bottom, in radians. It shows only when tilted: how much smaller
    /// what's far away looks.
    public var fieldOfView: CGFloat

    public static let minimumScale: CGFloat = 0.08
    public static let maximumScale: CGFloat = 6
    /// As far as it tilts: short of level with the ground, which would show it edge on.
    public static let maximumPitch: CGFloat = 80 * .pi / 180
    public static let standardFieldOfView: CGFloat = 35 * .pi / 180
    /// How far it sees, in multiples of its distance from the middle of the view.
    static let farLimit: CGFloat = 8
    /// How near something can be before it's taken as being behind the camera, in the same multiples.
    static let nearLimit: CGFloat = 0.01
    /// How far away the ground can be and still be held by the pointer, in the same multiples. Close to the horizon a
    /// point of the view covers so much ground that following the pointer would fling the view about.
    static let gripLimit: CGFloat = 2.5

    public init(center: CGPoint = .zero, scale: CGFloat = 1, pitch: CGFloat = 0, heading: CGFloat = 0, fieldOfView: CGFloat = Camera.standardFieldOfView) {
        self.center = center
        self.scale = scale
        self.pitch = Self.withinReach(pitch)
        self.heading = heading
        self.fieldOfView = fieldOfView
    }

    private static func withinReach(_ pitch: CGFloat) -> CGFloat { min(max(pitch, 0), maximumPitch) }

    /// Looking straight down with up at the top, as a map is seen, when a view point is just a scale and an offset.
    public var isFlat: Bool { pitch == 0 && heading == 0 }

    // MARK: Between the world and the view

    /// Where a point on the ground is seen. One behind the camera comes out far below the view.
    public func viewPoint(_ world: CGPoint, in size: CGSize) -> CGPoint {
        if isFlat { return CGPoint(x: (world.x - center.x) * scale + size.width / 2, y: (world.y - center.y) * scale + size.height / 2) }
        return Projection(self, in: size).viewPoint(world)
    }

    /// Where a point `height` above the ground is seen. On a map, which has no perspective, that's where the ground is.
    public func viewPoint(_ world: CGPoint, height: CGFloat, in size: CGSize) -> CGPoint {
        isFlat ? viewPoint(world, in: size) : Projection(self, in: size).viewPoint(world, height: height)
    }

    /// The ground seen at a point of the view. Above the horizon there's none, so it's the ground as far off as the camera
    /// sees that way; ``ray(through:in:)`` tells the two apart.
    public func worldPoint(_ view: CGPoint, in size: CGSize) -> CGPoint {
        if isFlat { return CGPoint(x: (view.x - size.width / 2) / scale + center.x, y: (view.y - size.height / 2) / scale + center.y) }
        return Projection(self, in: size).worldPoint(view)
    }

    /// The box in the view that a rect on the ground is seen within; null if it's all behind the camera.
    public func viewRect(_ world: CGRect, in size: CGSize) -> CGRect {
        if isFlat {
            let origin = viewPoint(world.origin, in: size)
            return CGRect(x: origin.x, y: origin.y, width: world.width * scale, height: world.height * scale)
        }
        return Projection(self, in: size).viewRect(world)
    }

    /// The box in the view that something standing on a rect of the ground is seen within, `height` tall.
    public func viewRect(_ world: CGRect, standing height: CGFloat, in size: CGSize) -> CGRect {
        guard !isFlat, height > 0 else { return viewRect(world, in: size) }
        let projection = Projection(self, in: size)
        return projection.viewRect(world).union(projection.viewRect(world, height: height))
    }

    /// How many view points a world unit takes at a point on the ground: more nearer the camera, less further off, and 0
    /// behind it. It's the size of something facing the camera there; lying on tilted ground, it's shorter up the view.
    public func scale(at world: CGPoint, in size: CGSize) -> CGFloat {
        isFlat ? scale : Projection(self, in: size).scale(at: world)
    }

    /// How far it is from the ground at the middle of the view, in world units, for a renderer that draws in perspective.
    public func distance(in size: CGSize) -> CGFloat { Projection(self, in: size).distance }

    /// The line of sight through a point of the view, for finding what it meets first. On a map it comes straight down, so
    /// how tall something is makes no difference to where it's pointed at.
    public func ray(through view: CGPoint, in size: CGSize) -> StageRay {
        isFlat ? StageRay(straightDownAt: worldPoint(view, in: size)) : Projection(self, in: size).ray(through: view)
    }

    /// The point of the view that a line of sight goes through: the other way about.
    func viewPoint(along ray: StageRay, in size: CGSize) -> CGPoint {
        // Any point on it is seen there; this one is ahead of the camera whichever way it looks.
        let distance = ray.origin.z
        return viewPoint(ray.ground(under: distance), height: CGFloat(ray.origin.z + ray.direction.z * distance), in: size)
    }

    /// The ground the view can see, as far as the camera sees, and with it the ground just out of sight below the view that
    /// something `height` tall would be seen standing on.
    public func visibleGround(in size: CGSize, standing height: CGFloat = 0) -> VisibleGround {
        var corners = [
            CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height),
        ].map { worldPoint($0, in: size) }
        // Only once it's tilted enough that the bottom of the view looks away from the camera's foot too: before that, what
        // stands there leans out of the view.
        if height > 0, pitch > fieldOfView / 2 {
            let nearest = [size.width, 0].map { x -> CGPoint in
                let ray = ray(through: CGPoint(x: x, y: size.height), in: size)
                return ray.point(atHeight: Double(height)) ?? ray.foot
            }
            corners.insert(contentsOf: nearest, at: 3)
        }
        return VisibleGround(corners: corners)
    }

    // MARK: Moving it

    /// Looking at another point from another distance, tilted and turned as it is.
    public func moved(to center: CGPoint, scale: CGFloat) -> Camera {
        var camera = self
        camera.center = center
        camera.scale = scale
        return camera
    }

    /// Changed by `change`, but moved to keep the ground under `anchor` (in view points) where it is.
    func holding(_ anchor: CGPoint, in size: CGSize, _ change: (inout Camera) -> Void) -> Camera {
        var changed = self
        change(&changed)
        // Low enough down the view for both to have ground there.
        let held = changed.gripped(gripped(anchor, in: size), in: size)
        let fixed = worldPoint(held, in: size)
        changed.center = .zero
        let offset = changed.worldPoint(held, in: size)
        changed.center = CGPoint(x: fixed.x - offset.x, y: fixed.y - offset.y)
        return changed
    }

    /// Zoomed by `factor`, keeping the ground under `anchor` (in view points) where it is, no further out than `minimum`.
    /// `looking` tilts and turns it for its new scale, if that's to change with it.
    public func zoomed(
        by factor: CGFloat, at anchor: CGPoint, in size: CGSize, minimum: CGFloat = Camera.minimumScale, looking: (Camera) -> Camera = { $0 }
    ) -> Camera {
        holding(anchor, in: size) { camera in
            camera.scale = min(max(scale * factor, minimum), Self.maximumScale)
            camera = looking(camera)
        }
    }

    /// Turned by `angle`, clockwise as on a compass, keeping the ground under `anchor` (in view points) where it is.
    public func turned(by angle: CGFloat, at anchor: CGPoint, in size: CGSize) -> Camera {
        holding(anchor, in: size) { $0.heading += angle }
    }

    /// Moved by `offset` in view points, as content dragged that far, ending with the pointer at `anchor`: the ground that
    /// was under the pointer still is.
    public func panned(by offset: CGVector, to anchor: CGPoint, in size: CGSize) -> Camera {
        if isFlat { return moved(to: CGPoint(x: center.x - offset.dx / scale, y: center.y - offset.dy / scale), scale: scale) }
        let before = CGPoint(x: anchor.x - offset.dx, y: anchor.y - offset.dy)
        // Whichever is nearer the horizon says how far down the ground must be held.
        let higher = before.y < anchor.y ? before : anchor
        let down = gripped(higher, in: size).y - higher.y
        let from = worldPoint(CGPoint(x: before.x, y: before.y + down), in: size)
        let to = worldPoint(CGPoint(x: anchor.x, y: anchor.y + down), in: size)
        return moved(to: CGPoint(x: center.x + from.x - to.x, y: center.y + from.y - to.y), scale: scale)
    }

    /// `point`, or the point below it nearest the horizon where the ground is close enough to hold.
    private func gripped(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard pitch > 0 else { return point }
        return CGPoint(x: point.x, y: max(point.y, Projection(self, in: size).height(ofGroundAt: Self.gripLimit)))
    }

    /// Tilted and turned as it is, but showing all of `rect` in a view of `size`, with a margin, no closer than `closest`
    /// nor further out than `furthest`. With no rect or no view to fit it in, it looks at its middle, at `otherwise`.
    /// `looking` tilts and turns it for its scale, if that goes by how close it is.
    public func fitting(
        _ rect: CGRect, in size: CGSize, margin: CGFloat = 48, closest: CGFloat = 1.5, furthest: CGFloat = Camera.minimumScale, otherwise: CGFloat = 1,
        looking: (Camera) -> Camera = { $0 }
    ) -> Camera {
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        guard rect.width > 0, rect.height > 0, size.width > 0, size.height > 0 else { return looking(moved(to: middle, scale: otherwise)) }
        let room = CGSize(width: size.width - margin * 2, height: size.height - margin * 2)
        func within(_ scale: CGFloat) -> CGFloat { min(max(min(scale, closest), furthest), Self.maximumScale) }
        var camera = looking(moved(to: middle, scale: within(min(room.width / rect.width, room.height / rect.height))))
        guard !camera.isFlat, room.width > 0, room.height > 0 else { return camera }
        // Tilted, how large it's seen depends on where it's seen, so it's brought to fit by steps, each much closer.
        for _ in 0..<24 {
            let shown = camera.viewRect(rect, in: size)
            let center = camera.worldPoint(CGPoint(x: shown.midX, y: shown.midY), in: size)
            camera = looking(camera.moved(to: center, scale: within(camera.scale * min(room.width / shown.width, room.height / shown.height))))
        }
        return camera
    }
}

/// A line of sight from the camera: across the ground, in world units, and up from it.
public struct StageRay: Sendable, Equatable {
    /// Where the camera is: x and y on the ground beneath it, and z its height.
    public let origin: SIMD3<Double>
    /// Which way it goes, one unit long.
    public let direction: SIMD3<Double>

    init(origin: SIMD3<Double>, direction: SIMD3<Double>) {
        self.origin = origin
        self.direction = direction
    }

    /// Straight down onto a point of the ground, from higher than anything stands.
    init(straightDownAt ground: CGPoint) {
        self.init(origin: SIMD3(Double(ground.x), Double(ground.y), 1e6), direction: SIMD3(0, 0, -1))
    }

    /// The ground beneath the camera.
    var foot: CGPoint { CGPoint(x: origin.x, y: origin.y) }

    /// Where it meets the level `height` above the ground, ahead of the camera; nil if it never does, as above the horizon.
    public func point(atHeight height: Double = 0) -> CGPoint? {
        guard direction.z != 0 else { return nil }
        let distance = (height - origin.z) / direction.z
        guard distance > 0 else { return nil }
        return ground(under: distance)
    }

    /// The ground under the point `distance` along it.
    func ground(under distance: Double) -> CGPoint {
        CGPoint(x: origin.x + direction.x * distance, y: origin.y + direction.y * distance)
    }

    /// How far along it is between the ground and the level `height` above it, ahead of the camera: from where it comes in to
    /// where it goes out. Nil if it's never there.
    func reach(upTo height: Double) -> ClosedRange<Double>? {
        guard direction.z != 0 else { return origin.z >= 0 && origin.z <= height ? 0...1e6 : nil }
        let ground = -origin.z / direction.z, top = (height - origin.z) / direction.z
        guard max(ground, top) >= 0 else { return nil }
        return max(min(ground, top), 0)...max(ground, top)
    }
}

/// The ground a view can see: its corners, in the order of the view's from its top left, clockwise as it's seen. There are
/// four, or six when it takes in what stands just below the view.
public struct VisibleGround: Sendable, Equatable {
    public let corners: [CGPoint]
    /// The box round it.
    public let bounds: CGRect

    init(corners: [CGPoint]) {
        self.corners = corners
        bounds = CGRect(around: corners)
    }

    /// Whether any of `rect` can be seen. Turned or tilted, the ground seen fills only part of its ``bounds``, so this
    /// leaves out what's within them but off to the side.
    public func intersects(_ rect: CGRect) -> Bool {
        guard !rect.isNull, bounds.intersects(rect) else { return false }
        let box = rect.corners
        // It's out of sight if it's all on the far side of one edge.
        return !corners.indices.contains { index in
            let a = corners[index], b = corners[(index + 1) % corners.count]
            return box.allSatisfy { (b.x - a.x) * ($0.y - a.y) - (b.y - a.y) * ($0.x - a.x) < 0 }
        }
    }
}

extension CGRect {
    /// The smallest box round `points`, null if there are none.
    init(around points: some Sequence<CGPoint>) {
        var points = points.makeIterator()
        guard let first = points.next() else {
            self = .null
            return
        }
        var (low, high) = (first, first)
        while let next = points.next() {
            low = CGPoint(x: Swift.min(low.x, next.x), y: Swift.min(low.y, next.y))
            high = CGPoint(x: Swift.max(high.x, next.x), y: Swift.max(high.y, next.y))
        }
        self.init(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }

    /// Clockwise as seen, from the top left.
    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }
}

/// A tilted or turned camera's perspective in a view of one size. Distances along the ground are measured from the middle
/// of the view, `across` it and `ahead` up it, and a point's depth is how far it is from the camera the way it looks.
private struct Projection {
    let camera: Camera
    let size: CGSize
    /// From the camera to the middle of the view, in world units.
    let distance: CGFloat
    /// How far away, in view points, something as large as it looks would be.
    let focal: CGFloat
    /// Of the pitch and the heading.
    let tilt: (sin: CGFloat, cos: CGFloat)
    let turn: (sin: CGFloat, cos: CGFloat)

    init(_ camera: Camera, in size: CGSize) {
        self.camera = camera
        self.size = size
        focal = max(size.height, 1) / 2 / tan(camera.fieldOfView / 2)
        distance = focal / camera.scale
        tilt = (sin(camera.pitch), cos(camera.pitch))
        turn = (sin(camera.heading), cos(camera.heading))
    }

    private func ground(_ world: CGPoint) -> (across: CGFloat, ahead: CGFloat) {
        let x = world.x - camera.center.x, y = world.y - camera.center.y
        return (x * turn.cos + y * turn.sin, x * turn.sin - y * turn.cos)
    }

    private func world(across: CGFloat, ahead: CGFloat) -> CGPoint {
        CGPoint(x: camera.center.x + across * turn.cos + ahead * turn.sin, y: camera.center.y + across * turn.sin - ahead * turn.cos)
    }

    private func depth(ahead: CGFloat, height: CGFloat = 0) -> CGFloat { distance + ahead * tilt.sin - height * tilt.cos }

    private func seen(_ point: (across: CGFloat, ahead: CGFloat), height: CGFloat = 0) -> CGPoint {
        let near = max(depth(ahead: point.ahead, height: height), distance * Camera.nearLimit)
        return CGPoint(x: size.width / 2 + focal * point.across / near, y: size.height / 2 - focal * (point.ahead * tilt.cos + height * tilt.sin) / near)
    }

    func viewPoint(_ world: CGPoint, height: CGFloat = 0) -> CGPoint { seen(ground(world), height: height) }

    func scale(at world: CGPoint) -> CGFloat {
        let depth = depth(ahead: ground(world).ahead)
        return depth > distance * Camera.nearLimit ? focal / depth : 0
    }

    func worldPoint(_ view: CGPoint) -> CGPoint {
        let right = (view.x - size.width / 2) / focal, up = (size.height / 2 - view.y) / focal
        let steepness = tilt.cos - up * tilt.sin
        // Where the ground goes out of the camera's sight.
        let furthest = tilt.sin > 0 ? distance * (Camera.farLimit - 1) / tilt.sin : .infinity
        let ahead = steepness > 0 ? min(up * distance / steepness, furthest) : furthest
        return world(across: right * depth(ahead: ahead), ahead: ahead)
    }

    /// How far down the view the ground is seen that's `multiple` times as far off as the middle.
    func height(ofGroundAt multiple: CGFloat) -> CGFloat {
        size.height / 2 - focal * (multiple - 1) * tilt.cos / (tilt.sin * multiple)
    }

    func viewRect(_ rect: CGRect, height: CGFloat = 0) -> CGRect {
        guard !rect.isNull else { return .null }
        let corners = rect.corners.map(ground)
        let near = distance * Camera.nearLimit
        var seen: [CGPoint] = []
        for (index, a) in corners.enumerated() {
            let b = corners[(index + 1) % corners.count]
            let (depthA, depthB) = (depth(ahead: a.ahead, height: height), depth(ahead: b.ahead, height: height))
            if depthA >= near { seen.append(self.seen(a, height: height)) }
            // An edge that goes behind the camera is cut where it does.
            if (depthA >= near) != (depthB >= near) {
                let t = (near - depthA) / (depthB - depthA)
                seen.append(self.seen((a.across + (b.across - a.across) * t, a.ahead + (b.ahead - a.ahead) * t), height: height))
            }
        }
        return CGRect(around: seen)
    }

    func ray(through view: CGPoint) -> StageRay {
        let right = (view.x - size.width / 2) / focal, up = (size.height / 2 - view.y) / focal
        let eye = world(across: 0, ahead: -distance * tilt.sin)
        // The way it looks, plus what's right and up of that in the view.
        let ahead = tilt.sin + up * tilt.cos
        let direction = SIMD3(Double(right * turn.cos + ahead * turn.sin), Double(right * turn.sin - ahead * turn.cos), Double(up * tilt.sin - tilt.cos))
        return StageRay(origin: SIMD3(Double(eye.x), Double(eye.y), Double(distance * tilt.cos)), direction: simd_normalize(direction))
    }
}

/// A change eased over time, starting fast and slowing down, as the UX notes ask for changes of scale.
public struct Easing<Value: Sendable>: Sendable {
    public var from: Value
    public var to: Value
    public var start: Double
    public var duration: Double

    public init(from: Value, to: Value, start: Double, duration: Double = 0.9) {
        self.from = from
        self.to = to
        self.start = start
        self.duration = duration
    }

    /// From 0 to 1 at `time`, eased out.
    public func progress(at time: Double) -> Double {
        guard duration > 0 else { return 1 }
        let t = min(max((time - start) / duration, 0), 1)
        return 1 - pow(1 - t, 3)
    }

    public func isDone(at time: Double) -> Bool { time >= start + duration }
}

extension Easing where Value == Camera {
    /// The camera at `time`. The scale eases in its logarithm, so zooming feels even, and the centre follows it. The heading
    /// turns the short way round.
    public func value(at time: Double) -> Camera {
        let p = CGFloat(progress(at: time))
        let scale = exp(log(from.scale) + (log(to.scale) - log(from.scale)) * p)
        let center = CGPoint(x: from.center.x + (to.center.x - from.center.x) * p, y: from.center.y + (to.center.y - from.center.y) * p)
        return Camera(
            center: center, scale: scale, pitch: from.pitch + (to.pitch - from.pitch) * p,
            heading: from.heading + (to.heading - from.heading).remainder(dividingBy: 2 * .pi) * p,
            fieldOfView: from.fieldOfView + (to.fieldOfView - from.fieldOfView) * p
        )
    }
}

extension Easing where Value == CGFloat {
    public func value(at time: Double) -> CGFloat { from + (to - from) * CGFloat(progress(at: time)) }
}

extension Easing where Value == CGRect {
    public func value(at time: Double) -> CGRect {
        let p = CGFloat(progress(at: time))
        return CGRect(
            x: from.minX + (to.minX - from.minX) * p, y: from.minY + (to.minY - from.minY) * p,
            width: from.width + (to.width - from.width) * p, height: from.height + (to.height - from.height) * p
        )
    }
}

/// A length that eases to each new value from where it is now, so one that changes every second moves smoothly.
struct EasedLength {
    private var easing: Easing<CGFloat>?

    /// Goes to `length` at once if it has never been given one, since there's nothing to come from.
    mutating func ease(to length: CGFloat, at time: Double, over seconds: Double) {
        guard let easing else {
            self.easing = Easing(from: length, to: length, start: time, duration: 0)
            return
        }
        guard easing.to != length else { return }
        self.easing = Easing(from: easing.value(at: time), to: length, start: time, duration: seconds)
    }

    func value(at time: Double) -> CGFloat { easing?.value(at: time) ?? 0 }
}
