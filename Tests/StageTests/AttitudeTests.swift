import CoreGraphics
import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import ContinuumKit
@testable import Stage

/// Tilting and turning the view, by itself as it zooms and by hand, and switching between its styles.
@MainActor
@Suite(.simulatedHosts)
struct AttitudeTests {
    let size = CGSize(width: 1200, height: 800)
    let orders = MeepAddress(host: "sim", pipeline: "orders")

    /// A canvas on the demo pipelines, and a clock to draw it by.
    @MainActor private final class Fixture {
        let canvas: ContinuumStage
        let host: VisualizationHost
        private let session: HostSession
        private let size: CGSize
        private(set) var time = 1.0

        init(size: CGSize) async throws {
            self.size = size
            let continuum = Continuum()
            let sim = continuum.add(host: "sim", kind: .simulated)
            let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: PipelineSpec.demo)
            session = HostSession(host: sim, settings: .init(replanEvery: .milliseconds(30), rateScale: 0.1)) { link }
            session.start()
            let deadline = ContinuousClock.now + .seconds(20)
            while sim.pipelines.isEmpty || sim.pipelines.contains(where: { $0.graph == nil }) {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(10))
            }
            canvas = ContinuumStage(continuum: continuum)
            host = VisualizationHost(canvas)
        }

        /// Draws frames for `seconds` of the stage's clock, telling `look` of each. What eases goes by the clock, so they
        /// can be far apart, which keeps the main actor free for other tests.
        func run(_ seconds: Double, _ look: (Camera) -> Void = { _ in }) {
            let frames = max((seconds * 15).rounded(.up), 1)
            for _ in 0..<Int(frames) {
                time += seconds / frames
                look(canvas.frame(at: time, viewSize: size).camera)
            }
        }

        func stop() { session.stop() }
    }

    @Test func cityTiltsOnceItCanBeDrawnAndFlatLevelsItAgain() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        canvas.show(orders, animated: false)
        fixture.run(0.1)
        // Moved by hand, so the view stays where it is, just as close.
        canvas.pan(by: CGVector(dx: 30, dy: -20))
        fixture.run(0.5)
        let before = canvas.currentCamera
        host.style = .city
        fixture.run(0.2) { #expect($0 == before) }
        #expect(!host.drawsCity, "its renderer isn't ready")

        host.canDrawCity = true
        var pitches: [CGFloat] = []
        fixture.run(1) { camera in
            pitches.append(camera.pitch)
            #expect(camera.center == before.center && camera.scale == before.scale)
        }
        let tilted = Theme.standard.city.tilt.pitch(atScale: before.scale)
        #expect(tilted > 0.3 && canvas.currentCamera.pitch == tilted)
        #expect(pitches.first! < tilted * 0.4 && pitches.count > 10 && zip(pitches, pitches.dropFirst()).allSatisfy(<=), "it eases there: \(pitches.prefix(5))")

        host.style = .flat
        fixture.run(0.3)
        #expect(host.drawsCity && !canvas.currentCamera.isFlat, "the city's drawn until it's level")
        fixture.run(0.8)
        #expect(!host.drawsCity && canvas.currentCamera == before)
    }

    @Test func aChosenTiltIsHeldAndTiltingWithTheZoomComesBack() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        host.canDrawCity = true
        host.style = .city
        canvas.show(nil, animated: false)
        fixture.run(1)
        canvas.zoom(by: 0.01, at: CGPoint(x: 600, y: 400))
        fixture.run(0.1)
        #expect(canvas.currentCamera.scale < Theme.standard.city.tilt.from && ViewTilt.held(canvas.currentCamera.pitch) == .fromAbove, "far out it's from above")
        host.tilt = .low
        fixture.run(1)
        #expect(ViewTilt.held(canvas.currentCamera.pitch) == .low)
        canvas.show(orders)
        fixture.run(1)
        #expect(ViewTilt.held(canvas.currentCamera.pitch) == .low)
        host.tilt = .withZoom
        fixture.run(1)
        #expect(canvas.currentCamera.pitch == Theme.standard.city.tilt.pitch(atScale: canvas.currentCamera.scale))
    }

    /// The tilt follows the zoom while the ground under the pointer stays there.
    @Test func zoomingTiltsAboutThePointer() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        host.canDrawCity = true
        host.style = .city
        canvas.show(nil, animated: false)
        fixture.run(1)
        let point = CGPoint(x: 700, y: 560), held = canvas.currentCamera.worldPoint(point, in: size)
        var pitch = canvas.currentCamera.pitch
        for _ in 0..<30 {
            canvas.zoom(by: 1.08, at: point)
            fixture.run(1.0 / 60)
            let camera = canvas.currentCamera, now = camera.worldPoint(point, in: size)
            #expect(hypot(now.x - held.x, now.y - held.y) * camera.scale < 0.01)
            #expect(camera.pitch >= pitch)
            pitch = camera.pitch
        }
        #expect(pitch > 0.3)
    }

    /// Whichever way it's turned and however it tilts, showing something brings all of it into view, and tilting what's
    /// shown whole keeps it so.
    @Test(arguments: [0, 0.8, 2.6])
    func whatsShownWholeStaysWhole(heading: Double) async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        let view = CGRect(origin: .zero, size: size)
        func shown() throws -> CGRect { canvas.currentCamera.viewRect(try #require(canvas.frame(of: orders)), in: size) }
        canvas.show(orders)
        fixture.run(1.2)
        host.canDrawCity = true
        host.style = .city
        for tilt in [ViewTilt.withZoom, .tilted, .low, .fromAbove] {
            host.tilt = tilt
            canvas.take(ViewAttitude(tilt: tilt, heading: heading), animated: true)
            fixture.run(1.2)
            let seen = try shown()
            #expect(view.contains(seen), "\(tilt): \(seen)")
            #expect(seen.width > 900 || seen.height > 500, "and fills it: \(seen)")
            #expect(abs(canvas.currentCamera.heading - heading) < 1e-9)
        }
        host.style = .flat
        fixture.run(1.2)
        let seen = try shown()
        #expect(canvas.currentCamera.isFlat && view.contains(seen))
    }

    @Test func turningGoesRoundThePointerAndBack() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        host.canDrawCity = true
        host.style = .city
        canvas.show(orders, animated: false)
        fixture.run(1)
        let point = CGPoint(x: 400, y: 600), held = canvas.currentCamera.worldPoint(point, in: size)
        for _ in 0..<40 {
            canvas.turn(by: 0.1, at: point)
            fixture.run(1.0 / 60)
            let now = canvas.currentCamera.worldPoint(point, in: size)
            #expect(hypot(now.x - held.x, now.y - held.y) < 0.01)
        }
        #expect(abs(canvas.attitude.heading - (4 - 2 * .pi)) < 1e-9, "past half way round, it's nearer the other way")
        host.faceUp()
        var furthest: CGFloat = 0
        fixture.run(1) { furthest = max(furthest, abs($0.heading.remainder(dividingBy: 2 * .pi))) }
        #expect(furthest <= 2 * .pi - 4 + 1e-6, "it goes back the short way")
        #expect(canvas.currentCamera.heading == 0)
        host.turn(clockwise: false)
        fixture.run(1)
        #expect(abs(canvas.currentCamera.heading + .pi / 4) < 1e-9)
    }

    /// Asked to turn before there's a city to turn, it does once there is, and the Flat view's map never turns.
    @Test func turningWaitsForTheCity() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host)
        canvas.show(orders, animated: false)
        host.face(1)
        host.turn(clockwise: true)
        host.style = .city
        host.turn(clockwise: true)
        host.turn(clockwise: true)
        host.turn(by: 0.3, at: CGPoint(x: 400, y: 300))
        fixture.run(1) { #expect($0.isFlat) }
        host.canDrawCity = true
        fixture.run(1)
        #expect(abs(canvas.currentCamera.heading - .pi / 2) < 1e-9, "two steps, since the City view was chosen")
        host.style = .flat
        fixture.run(1)
        host.style = .city
        fixture.run(1)
        #expect(canvas.currentCamera.heading == 0, "and not again")
    }

    @Test func withLessMotionItTiltsAtOnce() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        fixture.canvas.show(orders, animated: false)
        fixture.run(0.1)
        fixture.host.reducesMotion = true
        fixture.host.canDrawCity = true
        fixture.host.style = .city
        fixture.run(1.0 / 60) { #expect($0.pitch > 0.3) }
    }

    @Test func tiltsAreKeptAsText() {
        #expect(ViewTilt.choices.map(\.title) == ["With the Zoom", "From Above", "Tilted", "Low"] && ViewTilt.held(0.5).title == "29°")
        for tilt in ViewTilt.choices { #expect(ViewTilt(rawValue: tilt.rawValue) == tilt) }
        for text in ["", "askew", "-1", "3"] { #expect(ViewTilt(rawValue: text) == nil) }
    }

    /// Something else to show, which only takes down what it's told.
    private final class Blank: Visualization {
        var name = "Blank"
        var title = "Nothing"
        var viewFocus = ViewFocus()
        var isActive = true
        var attitude = ViewAttitude.map
        var currentCamera: Camera { attitude.applied(to: Camera(), look: Theme.standard.city.tilt) }
        var settledCamera: Camera { currentCamera }
        var currentViewSize = CGSize.zero
        func show(_ focus: ViewFocus, animated: Bool) { viewFocus = focus }
        func activate() { isActive = true }
        func deactivate() { isActive = false }
        func frame(at time: Double, viewSize size: CGSize) -> StageSnapshot { StageSnapshot() }
        func take(_ attitude: ViewAttitude, animated: Bool) { self.attitude = attitude }
        func hover(at point: CGPoint?) {}
        func click(at point: CGPoint, modifiers: StageModifiers) {}
        func doubleClick(at point: CGPoint) {}
        func pan(by offset: CGVector, to point: CGPoint?) {}
        func zoom(by factor: CGFloat, at point: CGPoint) {}
        func turn(by angle: CGFloat, at point: CGPoint) {}
        func step(zoomingIn: Bool) {}
        func fit() {}
        func accessibilityItems() -> [StageAccessibilityItem] { [] }
    }

    /// Another visualisation is about the same thing, in the same style, and only the one that shows asks for anything.
    @Test func anotherVisualisationTakesOver() async throws {
        let fixture = try await Fixture(size: size)
        defer { fixture.stop() }
        let (canvas, host) = (fixture.canvas, fixture.host), blank = Blank()
        host.register(blank)
        #expect(!blank.isActive && host.visualizations.count == 2)
        host.canDrawCity = true
        host.style = .city
        host.tilt = .tilted
        canvas.show(orders, animated: false)
        fixture.run(1)
        host.show(blank)
        #expect(host.showing === blank && blank.isActive && !canvas.isActive)
        #expect(blank.viewFocus == ViewFocus(orders) && blank.attitude.tilt == .tilted && host.drawsCity)
        host.style = .flat
        #expect(blank.attitude == .map && !host.drawsCity)
        host.show(canvas)
        #expect(canvas.isActive && !blank.isActive && canvas.attitude == .map)
    }
}
