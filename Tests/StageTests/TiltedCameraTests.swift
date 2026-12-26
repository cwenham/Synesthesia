import CoreGraphics
import Foundation
import Testing
@testable import Stage

/// The camera tilted and turned, and that straight above it gives exactly what a flat map's arithmetic does.
struct TiltedCameraTests {
    let size = CGSize(width: 1200, height: 800)
    var middle: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    /// Tilts and turns to try, in degrees.
    static let angles: [(pitch: CGFloat, heading: CGFloat)] = [(0, 40), (25, 0), (45, -120), (60, 200), (78, 15)]

    private func camera(_ angle: (pitch: CGFloat, heading: CGFloat), scale: CGFloat = 0.7) -> Camera {
        Camera(center: CGPoint(x: 340, y: -120), scale: scale, pitch: angle.pitch * .pi / 180, heading: angle.heading * .pi / 180)
    }

    private func isClose(_ a: CGPoint, _ b: CGPoint, within tolerance: CGFloat = 1e-6) -> Bool {
        hypot(a.x - b.x, a.y - b.y) <= tolerance
    }

    // MARK: Flat

    @Test(arguments: [0.002, 0.11, 0.7, 1, 6] as [CGFloat])
    func flatItIsExactlyAScaleAndAnOffset(scale: CGFloat) {
        let camera = Camera(center: CGPoint(x: 1234.5, y: -987.25), scale: scale)
        for x in stride(from: -3000.0, through: 3000, by: 707) {
            for y in stride(from: -2000.0, through: 2000, by: 511) {
                let shown = camera.viewPoint(CGPoint(x: x, y: y), in: size)
                #expect(shown == CGPoint(x: (x - camera.center.x) * scale + size.width / 2, y: (y - camera.center.y) * scale + size.height / 2))
                let world = camera.worldPoint(CGPoint(x: x, y: y), in: size)
                #expect(world == CGPoint(x: (x - size.width / 2) / scale + camera.center.x, y: (y - size.height / 2) / scale + camera.center.y))
                let anchor = CGPoint(x: x, y: y)
                let zoomed = camera.zoomed(by: 1.3, at: anchor, in: size, minimum: 0.001)
                let closer = min(scale * 1.3, Camera.maximumScale)
                #expect(zoomed == Camera(center: CGPoint(x: world.x - (x - size.width / 2) / closer, y: world.y - (y - size.height / 2) / closer), scale: closer))
                #expect(camera.panned(by: CGVector(dx: 13, dy: -7), to: anchor, in: size)
                    == Camera(center: CGPoint(x: camera.center.x - 13 / scale, y: camera.center.y + 7 / scale), scale: scale))
            }
        }
        let rect = CGRect(x: 1000, y: -1100, width: 420, height: 160)
        #expect(camera.viewRect(rect, in: size) == CGRect(origin: camera.viewPoint(rect.origin, in: size), size: CGSize(width: 420 * scale, height: 160 * scale)))
        #expect(camera.scale(at: rect.origin, in: size) == scale)
        #expect(camera.visibleGround(in: size).bounds == CGRect(around: [camera.worldPoint(.zero, in: size), camera.worldPoint(CGPoint(x: size.width, y: size.height), in: size)]))
    }

    /// The flat shortcut and the perspective it stands for meet: a hair's tilt moves nothing that can be seen.
    @Test func theFirstOfATiltMovesNothing() {
        let flat = Camera(center: CGPoint(x: 340, y: -120), scale: 0.7)
        let tilted = Camera(center: flat.center, scale: flat.scale, pitch: 1e-7, heading: 1e-7)
        for corner in [CGPoint.zero, CGPoint(x: 1200, y: 0), CGPoint(x: 1200, y: 800), CGPoint(x: 0, y: 800), CGPoint(x: 700, y: 333)] {
            #expect(isClose(flat.worldPoint(corner, in: size), tilted.worldPoint(corner, in: size), within: 0.001))
            let world = flat.worldPoint(corner, in: size)
            #expect(isClose(flat.viewPoint(world, in: size), tilted.viewPoint(world, in: size), within: 0.001))
        }
    }

    // MARK: Tilted

    @Test(arguments: angles)
    func pointsGoThereAndBack(angle: (pitch: CGFloat, heading: CGFloat)) {
        let camera = camera(angle)
        #expect(isClose(camera.viewPoint(camera.center, in: size), middle), "the centre stays in the middle")
        for x in stride(from: 0.0, through: 1200, by: 150) {
            for y in stride(from: 330.0, through: 800, by: 94) {
                let view = CGPoint(x: x, y: y)
                let world = camera.worldPoint(view, in: size)
                #expect(isClose(camera.viewPoint(world, in: size), view), "\(view) at \(angle)")
                if let met = camera.ray(through: view, in: size).point() {
                    #expect(isClose(met, world, within: 1e-4), "the line of sight meets the same ground")
                } else {
                    Issue.record("no ground at \(view), \(angle)")
                }
            }
        }
    }

    @Test func whatsNearerIsLarger() {
        let camera = Camera(scale: 1, pitch: .pi / 4)
        let far = CGPoint(x: 0, y: -300), near = CGPoint(x: 0, y: 300)
        #expect(camera.scale(at: far, in: size) < 1)
        #expect(camera.scale(at: near, in: size) > 1)
        #expect(abs(camera.scale(at: .zero, in: size) - 1) < 1e-9, "the scale is the middle's")
        // A step across the view at a point is as long as the scale there says.
        let step = camera.viewPoint(CGPoint(x: 1, y: -300), in: size).x - camera.viewPoint(far, in: size).x
        #expect(abs(step - camera.scale(at: far, in: size)) < 1e-9)
        #expect(camera.viewPoint(far, in: size).y > camera.viewPoint(CGPoint(x: 0, y: -600), in: size).y, "further is higher up")
    }

    @Test func theHeadingIsUpInTheView() {
        // Heading east: what's to the right on the ground is up in the view, and what's down it is to the right.
        let camera = Camera(scale: 1, heading: .pi / 2)
        #expect(isClose(camera.viewPoint(CGPoint(x: 100, y: 0), in: size), CGPoint(x: middle.x, y: middle.y - 100)))
        #expect(isClose(camera.viewPoint(CGPoint(x: 0, y: 100), in: size), CGPoint(x: middle.x + 100, y: middle.y)))
    }

    @Test func theSkyHasNoGround() {
        let camera = Camera(scale: 1, pitch: Camera.maximumPitch)
        let sky = CGPoint(x: 600, y: 0)
        #expect(camera.ray(through: sky, in: size).point() == nil)
        let far = camera.worldPoint(sky, in: size)
        #expect(far.x.isFinite && far.y.isFinite && far.y < 0, "the furthest it sees that way")
        #expect(camera.ray(through: middle, in: size).point(atHeight: 40) != nil)
        #expect(Camera(pitch: 3).pitch == Camera.maximumPitch, "it never reaches level with the ground")
        var leaning = Camera()
        leaning.pitch = 5
        #expect(leaning.pitch == Camera.maximumPitch)
        leaning.pitch = -1
        #expect(leaning.pitch == 0)
    }

    @Test func aRayMeetsWhatStandsBeforeTheGroundBehindIt() throws {
        let camera = Camera(scale: 1, pitch: .pi / 3)
        let ray = camera.ray(through: middle, in: size)
        let ground = try #require(ray.point()), top = try #require(ray.point(atHeight: 50))
        #expect(isClose(ground, .zero, within: 1e-9))
        // At 60° a height of 50 comes nearer by 50 tan 60°.
        #expect(abs(top.y - 50 * tan(.pi / 3)) < 1e-9 && abs(top.x) < 1e-9)
    }

    @Test(arguments: angles)
    func aRectIsSeenWithinItsBox(angle: (pitch: CGFloat, heading: CGFloat)) {
        let camera = camera(angle)
        let rect = CGRect(x: 250, y: -200, width: 180, height: 140)
        let box = camera.viewRect(rect, in: size)
        var seen = CGRect.null
        for x in stride(from: rect.minX, through: rect.maxX, by: 20) {
            for y in stride(from: rect.minY, through: rect.maxY, by: 20) {
                seen = seen.union(CGRect(origin: camera.viewPoint(CGPoint(x: x, y: y), in: size), size: .zero))
            }
        }
        #expect(abs(box.minX - seen.minX) < 1e-6 && abs(box.maxX - seen.maxX) < 1e-6 && abs(box.minY - seen.minY) < 1e-6 && abs(box.maxY - seen.maxY) < 1e-6)
    }

    @Test func whatsBehindTheCameraIsntSeen() {
        let camera = Camera(scale: 1, pitch: 1.2)
        let screen = CGRect(origin: .zero, size: size)
        #expect(camera.viewRect(CGRect(x: -50, y: 5000, width: 100, height: 100), in: size).isNull)
        #expect(camera.scale(at: CGPoint(x: 0, y: 5000), in: size) == 0)
        #expect(camera.viewPoint(CGPoint(x: 0, y: 5000), in: size).y > size.height)
        // One that runs from ahead to behind is seen, down to the bottom of the view and past it.
        let under = camera.viewRect(CGRect(x: -50, y: -100, width: 100, height: 6000), in: size)
        #expect(under.intersects(screen) && under.maxY > size.height && under.maxY.isFinite)
    }

    @Test(arguments: angles)
    func theVisibleGroundIsWhatTheViewShows(angle: (pitch: CGFloat, heading: CGFloat)) {
        let camera = camera(angle)
        let ground = camera.visibleGround(in: size)
        #expect(ground.corners.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(ground.intersects(CGRect(x: camera.center.x - 1, y: camera.center.y - 1, width: 2, height: 2)))
        let reach = ground.bounds.insetBy(dx: -ground.bounds.width * 0.2, dy: -ground.bounds.height * 0.2)
        let view = CGRect(origin: .zero, size: size)
        for column in 0..<24 {
            for row in 0..<24 {
                let point = CGPoint(x: reach.minX + reach.width * CGFloat(column) / 23, y: reach.minY + reach.height * CGFloat(row) / 23)
                // Points right on the edge may fall either way, and those past the far limit are in view but left out.
                let shown = camera.viewPoint(point, in: size)
                let isVisible = ground.intersects(CGRect(origin: point, size: CGSize(width: 0.001, height: 0.001)))
                if isVisible { #expect(view.insetBy(dx: -1, dy: -1).contains(shown)) }
                if view.insetBy(dx: 1, dy: 1).contains(shown), camera.scale(at: point, in: size) > camera.scale / 7.9 { #expect(isVisible) }
            }
        }
    }

    @Test func groundOffToTheSideIsntVisible() {
        // Tilted, the view takes in a wedge: near and to the side is within its box, but not in it.
        let ground = Camera(scale: 1, pitch: 1).visibleGround(in: size)
        let nearLeft = CGRect(x: ground.bounds.minX, y: ground.bounds.maxY - 20, width: 20, height: 20)
        #expect(ground.bounds.intersects(nearLeft))
        #expect(!ground.intersects(nearLeft))
    }

    // MARK: Moving

    @Test(arguments: angles)
    func zoomingAndDraggingKeepTheGroundUnderThePointer(angle: (pitch: CGFloat, heading: CGFloat)) {
        let camera = camera(angle)
        let anchor = CGPoint(x: 820, y: 610)
        let held = camera.worldPoint(anchor, in: size)
        for factor in [0.4, 1.7] as [CGFloat] {
            let zoomed = camera.zoomed(by: factor, at: anchor, in: size)
            #expect(isClose(zoomed.worldPoint(anchor, in: size), held, within: 1e-4))
            #expect(zoomed.pitch == camera.pitch && zoomed.heading == camera.heading)
        }
        let offset = CGVector(dx: -120, dy: 65)
        let dragged = camera.panned(by: offset, to: CGPoint(x: anchor.x + offset.dx, y: anchor.y + offset.dy), in: size)
        #expect(isClose(dragged.worldPoint(CGPoint(x: anchor.x + offset.dx, y: anchor.y + offset.dy), in: size), held, within: 1e-4))
        #expect(dragged.scale == camera.scale && dragged.pitch == camera.pitch)
    }

    @Test func draggingTheSkyDoesntFlingTheView() {
        let camera = Camera(scale: 1, pitch: Camera.maximumPitch)
        let dragged = camera.panned(by: CGVector(dx: 0, dy: 20), to: CGPoint(x: 600, y: 10), in: size)
        #expect(hypot(dragged.center.x, dragged.center.y) < 2000)
        #expect(dragged.center.y < 0, "dragging down brings what's further off nearer")
        let zoomed = camera.zoomed(by: 1.2, at: CGPoint(x: 600, y: 0), in: size)
        #expect(hypot(zoomed.center.x, zoomed.center.y) < 2000)
    }

    @Test(arguments: angles)
    func fittingShowsAllOfItAndFillsTheView(angle: (pitch: CGFloat, heading: CGFloat)) {
        let rect = CGRect(x: -400, y: 900, width: 2600, height: 1100)
        let camera = camera(angle).fitting(rect, in: size, margin: 40)
        let shown = camera.viewRect(rect, in: size)
        #expect(CGRect(origin: .zero, size: size).insetBy(dx: 39, dy: 39).contains(shown), "\(shown)")
        #expect(shown.width > 1118 || shown.height > 718, "it fills the view one way: \(shown)")
        #expect(abs(shown.midX - middle.x) < 1 && abs(shown.midY - middle.y) < 1, "in the middle: \(shown)")
        #expect(abs(camera.pitch - angle.pitch * .pi / 180) < 1e-9)
    }

    @Test func turningGoesTheShortWayRound() {
        let easing = Easing(from: Camera(pitch: 0.2, heading: 350 * .pi / 180), to: Camera(pitch: 1, heading: 10 * .pi / 180), start: 0, duration: 1)
        let half = easing.value(at: 0.2)
        #expect(half.heading > 350 * .pi / 180 && half.heading < 370 * .pi / 180)
        #expect(half.pitch > 0.2 && half.pitch < 1)
        let end = easing.value(at: 1)
        #expect(abs((end.heading - 10 * .pi / 180).remainder(dividingBy: 2 * .pi)) < 1e-9 && abs(end.pitch - 1) < 1e-9)
        let flattened = Easing(from: Camera(pitch: 1.1, heading: 0.7), to: Camera(scale: 2), start: 0, duration: 1).value(at: 1)
        #expect(flattened.isFlat, "going back to flat ends exactly flat")
    }
}
