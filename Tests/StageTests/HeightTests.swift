@testable import ContinuumKit
import CoreGraphics
import FlowKit
import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
import simd
@testable import Stage

/// How tall things stand, and what a line of sight meets, without a pipeline.
struct HeightTests {
    private let size = CGSize(width: 1200, height: 800)
    private let look = CityLook.standard

    @Test func aQueueRaisesATileByItsLogarithmUpToACap() {
        #expect(look.height(queued: 0) == look.baseHeight)
        let steps = [9, 99, 999, 9999].map { look.height(queued: $0) }
        for (a, b) in zip(steps, steps.dropFirst()) {
            #expect(abs((b - a) - (steps[0] - look.baseHeight)) < 0.01, "ten times the queue is a step taller")
        }
        #expect(look.height(queued: 1) > look.baseHeight, "one waiting shows")
        #expect(abs(look.height(queued: Int64(look.fullQueue)) - look.tallest) < 1e-9)
        #expect(look.height(queued: 50_000_000) == look.tallest)
    }

    @Test func aStoreyIsTenTimesTheQueue() {
        for (storeys, queued) in [(1, 9), (2, 99), (3, 999), (4, 9999)] {
            #expect(abs(look.height(queued: Int64(queued)) - look.baseHeight - look.storey * CGFloat(storeys)) < 0.01)
        }
    }

    @Test func dullLinesStandOutOnTheCitysGroundAndTheRestKeepTheirColours() {
        let theme = Theme.standard
        let (city, background) = (theme.city, theme.canvas.background)
        #expect(simd_distance(city.onGround(background, over: background), city.ground.color) < 0.001)
        #expect(city.onGround(StageColor(1, 0.8, 0.2, 1), over: background) == StageColor(1, 0.8, 0.2, 1), "a bright one's as it was")
        for dull in [theme.wires.color, theme.wires.errorColor.with(alpha: 0.6), theme.colors.dimmed] {
            let line = theme.onCityGround(line: dull)
            #expect(line.x > dull.x && line.y > dull.y && line.z > dull.z && line.w == dull.w)
        }
        for tangle in [0, 0.5, 1] {
            let tap = theme.taps.color(place: 0, tangle: tangle)
            #expect(theme.onCityGround(line: tap) == tap, "brown means a tangle, and pastels which module's tapped")
        }
    }

    @Test func aWireCanRunFromOneHeightToAnother() {
        var wire = StageWire(id: "a", kind: .main, points: [.zero, CGPoint(x: 100, y: 0)], color: .zero)
        (wire.startHeight, wire.endHeight) = (60, 20)
        #expect(wire.height(at: 0) == 60 && wire.height(at: 50) == 40 && wire.height(at: 100) == 20)
        wire.lift = 10
        #expect(wire.height(at: 0) == 60 && wire.height(at: 50) == 50)
    }

    @Test func theTiltFollowsTheZoom() {
        let tilt = look.tilt
        #expect(tilt.pitch(atScale: 0.01) == 0 && tilt.pitch(atScale: tilt.from) == 0)
        #expect(abs(tilt.pitch(atScale: tilt.to) - tilt.most) < 1e-9 && abs(tilt.pitch(atScale: 6) - tilt.most) < 1e-9)
        let pitches = stride(from: 0.1, through: 1, by: 0.05).map { tilt.pitch(atScale: $0) }
        #expect(zip(pitches, pitches.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(tilt.most < Camera.maximumPitch)
    }

    @Test func aHeightEasesToEachNewValueFromWhereItIs() {
        var height = EasedLength()
        height.ease(to: 10, at: 5, over: 1)
        #expect(height.value(at: 5) == 10, "nothing to come from")
        height.ease(to: 50, at: 6, over: 1)
        #expect(height.value(at: 6) == 10)
        let half = height.value(at: 6.2)
        #expect(half > 10 && half < 50)
        // The same value again doesn't start it over, and another goes on from where it is.
        height.ease(to: 50, at: 6.2, over: 1)
        #expect(height.value(at: 7) == 50)
        height.ease(to: 20, at: 6.2, over: 1)
        #expect(abs(height.value(at: 6.2) - half) < 1e-9 && height.value(at: 7.2) == 20)
    }

    @Test func aLiftedWireArcsOverTheGround() {
        var wire = StageWire(id: "a", kind: .flow, points: [.zero, CGPoint(x: 60, y: 0), CGPoint(x: 100, y: 0)], color: .zero)
        #expect(wire.height(at: 50) == 0)
        wire.lift = 20
        #expect(wire.height(at: 0) == 0 && wire.height(at: 100) == 0 && wire.height(at: 50) == 20)
        #expect(abs(wire.height(at: 25) - 15) < 1e-9)
        #expect(look.lift(length: 1000, busy: 1) > look.lift(length: 1000, busy: 0))
    }

    @Test func aLineComesIntoEachShapeWhereItsEdgeIs() throws {
        let tile = CGSize(width: 100, height: 60)
        let left = CGPoint(x: -150, y: 0), right = CGPoint(x: 150, y: 0)
        for shape in TileShape.allCases {
            let size = shape == .circle ? CGSize(width: 60, height: 60) : tile
            let fromLeft = try #require(shape.entry(from: left, to: right, size: size))
            #expect(abs(-150 + 300 * fromLeft - shape.leftEdge(atY: 0, size: size)) < 2.01, "\(shape)")
            let fromRight = try #require(shape.entry(from: right, to: left, size: size))
            #expect(abs(150 - 300 * fromRight - shape.rightEdge(atY: 0, size: size)) < 2.01, "\(shape)")
            #expect(shape.entry(from: CGPoint(x: -150, y: -40), to: CGPoint(x: 150, y: -40), size: size) == nil, "past it")
            #expect(shape.entry(from: left, to: CGPoint(x: -120, y: 0), size: size) == nil, "short of it")
            #expect(shape.entry(from: .zero, to: right, size: size) == 0, "from inside")
            // Along any line, it's just outside before and inside after.
            for step in 0..<24 {
                let angle = CGFloat(step) * .pi / 12
                let a = CGPoint(x: 200 * cos(angle), y: 200 * sin(angle)), b = CGPoint(x: 5 - a.x, y: 3 - a.y)
                let entry = try #require(shape.entry(from: a, to: b, size: size))
                func at(_ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
                // To the shape's very edge: the pointer's few points of slack at its sides aren't part of it.
                func isWithin(_ p: CGPoint) -> Bool { abs(p.y) <= size.height / 2 && p.x >= shape.leftEdge(atY: p.y, size: size) && p.x <= shape.rightEdge(atY: p.y, size: size) }
                #expect(isWithin(at(entry + 0.002)), "\(shape) at \(step)")
                #expect(!isWithin(at(entry - 0.002)), "\(shape) at \(step)")
            }
        }
    }

    @Test func aMapIsLookedAtStraightDown() {
        let ray = Camera(center: CGPoint(x: 50, y: 70), scale: 0.5).ray(through: CGPoint(x: 10, y: 20), in: size)
        #expect(ray.point() == ray.point(atHeight: 130), "how tall something is makes no difference")
        #expect(ray.point() == Camera(center: CGPoint(x: 50, y: 70), scale: 0.5).worldPoint(CGPoint(x: 10, y: 20), in: size))
    }

    @Test(arguments: [0, 0.4, 1, 1.35] as [CGFloat])
    func aPointAboveTheGroundIsSeenWhereItsLineOfSightIs(pitch: CGFloat) throws {
        let camera = Camera(center: CGPoint(x: 30, y: -80), scale: 0.8, pitch: pitch, heading: 0.6)
        for view in [CGPoint(x: 200, y: 500), CGPoint(x: 600, y: 400), CGPoint(x: 1100, y: 790)] {
            let ray = camera.ray(through: view, in: size)
            let met = try #require(ray.point(atHeight: 90))
            let seen = camera.viewPoint(met, height: 90, in: size)
            #expect(hypot(seen.x - view.x, seen.y - view.y) < 1e-6)
            let back = camera.viewPoint(along: ray, in: size)
            #expect(hypot(back.x - view.x, back.y - view.y) < 1e-6)
        }
        // Above the horizon too, where it meets no ground.
        let sky = CGPoint(x: 700, y: 2), back = camera.viewPoint(along: camera.ray(through: sky, in: size), in: size)
        #expect(hypot(back.x - sky.x, back.y - sky.y) < 1e-6)
    }

    /// Something tall that stands just below the view reaches into it, so it isn't culled; and nothing in view ever is.
    @Test(arguments: [0.1, 0.35, 0.9, 1.3] as [CGFloat])
    func whatReachesIntoTheViewCounts(pitch: CGFloat) {
        let camera = Camera(scale: 1, pitch: pitch, heading: 0.4)
        let sight = Sight(camera, in: size, standing: 130), view = CGRect(origin: .zero, size: size)
        for x in stride(from: -1500.0, through: 1500, by: 60) {
            for y in stride(from: -1500.0, through: 1500, by: 60) {
                let foot = CGRect(x: x, y: y, width: 40, height: 40), middle = CGPoint(x: x + 20, y: y + 20)
                for height in [0, 60, 130] as [CGFloat] where view.contains(camera.viewPoint(middle, height: height, in: size)) && camera.scale(at: middle, in: size) > camera.scale / 7 {
                    #expect(sight.sees(foot), "\(x), \(y) at \(height)")
                }
            }
        }
        #expect(!sight.sees(CGRect(x: 4000, y: 4000, width: 40, height: 40)))
    }

    @Test func aScaleIsThePlacesOwn() throws {
        let camera = Camera(scale: 0.5, pitch: 1)
        let sight = Sight(camera, in: size)
        let near = CGRect(x: -100, y: 300, width: 200, height: 200), far = CGRect(x: -100, y: -3000, width: 200, height: 200)
        #expect(sight.scale(of: near) > 0.5 && sight.scale(of: far) < 0.5)
        #expect(sight.scale(of: CGRect(x: -900, y: -900, width: 1800, height: 1800)) == camera.scale(at: .zero, in: size), "one all round the middle has the middle's")
        #expect(sight.scale(at: CGPoint(x: 0, y: 50_000)) == nil, "behind the camera")
        #expect(sight.scale(at: CGPoint(x: 0, y: -50_000)) == nil, "past its far limit")
        #expect(Sight(Camera(scale: 0.5), in: size).scale(at: CGPoint(x: 0, y: -50_000)) == 0.5, "on a map it's the same everywhere")
    }
}

/// Heights, culling, detail and the pointer on a mesh seen at a tilt, as only the City view will.
@MainActor
@Suite(.simulatedHosts)
struct TiltedContinuumTests {
    private let size = CGSize(width: 1200, height: 800)
    private var view: CGRect { CGRect(origin: .zero, size: size) }

    /// A canvas on simulated hosts, with their graphs in, and a clock of its own.
    @MainActor private final class Fixture {
        let continuum = Continuum()
        let canvas: ContinuumStage
        private var sessions: [HostSession] = []
        private var time = 1.0
        private let size: CGSize

        init(_ hosts: [(name: String, pipelines: [PipelineSpec])], size: CGSize) async throws {
            self.size = size
            canvas = ContinuumStage(continuum: continuum)
            for (name, pipelines) in hosts {
                let link = SimulatedHost(name: name, latency: .milliseconds(1), pipelines: pipelines)
                let session = HostSession(host: continuum.add(host: name, kind: .simulated), settings: .init(replanEvery: .milliseconds(30), rateScale: 0.1)) { link }
                session.start()
                sessions.append(session)
            }
            try await wait { fixture in !fixture.continuum.hosts.contains { $0.pipelines.isEmpty || $0.pipelines.contains { $0.graph == nil } } }
        }

        func stop() { sessions.forEach { $0.stop() } }

        /// Draws frames for `seconds` of the stage's clock. What eases goes by the clock, so they can be far apart, which
        /// keeps the main actor free for other tests.
        @discardableResult func run(_ seconds: Double) -> StageSnapshot {
            var snapshot = StageSnapshot()
            let frames = max((seconds * 15).rounded(.up), 1)
            for _ in 0..<Int(frames) {
                time += seconds / frames
                snapshot = canvas.frame(at: time, viewSize: size)
            }
            return snapshot
        }

        /// Draws frames until something the hosts send has come.
        func wait(_ condition: (Fixture) -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while !condition(self) {
                guard ContinuousClock.now < deadline else { throw CancellationError() }
                run(1.0 / 60)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// A pipeline of three in a row whose middle module has a long queue.
    private func queueing(_ name: String, queue: Double) -> PipelineSpec {
        PipelineSpec(name: name, modules: [
            .init("Interval", .source, name: "Ticks", rate: 500),
            .init("Transform", .step, name: "Slow", from: [0], queue: queue),
            .init("WriteLine", .outlet, name: "Out", from: [1]),
        ])
    }

    @Test func aTileRisesWithItsQueueAndEasesThere() async throws {
        let fixture = try await Fixture([("sim", [queueing("busy", queue: 400)])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas
        canvas.show(MeepAddress(host: "sim", pipeline: "busy"), animated: false)
        let slow = try #require(fixture.continuum.pipeline(at: MeepAddress(host: "sim", pipeline: "busy"))?.modules.first { $0.label == "Slow" || $0.name == "Slow" })
        try await fixture.wait { _ in slow.counts.queued > 20 }
        var last: CGFloat?
        var biggest: CGFloat = 0
        for _ in 0..<120 {
            let tile = try #require(fixture.run(1.0 / 60).tiles.first { $0.id == slow.key })
            if let last { biggest = max(biggest, abs(tile.height - last)) }
            last = tile.height
        }
        #expect(biggest < 12, "it eases, not jumps: \(biggest)")
        let snapshot = fixture.run(1.0 / 60)
        let look = snapshot.theme.city
        let tall = try #require(snapshot.tiles.first { $0.id == slow.key }), others = snapshot.tiles.filter { $0.id != slow.key }
        #expect(abs(tall.height - look.height(queued: slow.counts.queued)) < 1, "settled at what its queue makes it")
        #expect(others.count == 2 && others.allSatisfy { $0.height == look.baseHeight }, "nothing waits at the rest")
        // On a map, how tall it is changes nothing the pointer finds.
        #expect(canvas.hit(at: snapshot.camera.viewPoint(CGPoint(x: tall.frame.midX, y: tall.frame.midY), in: size)) == .inside(MeepAddress(host: "sim", pipeline: "busy"), .tile(slow.key)))
        #expect(canvas.hit(at: snapshot.camera.viewPoint(CGPoint(x: tall.frame.midX, y: tall.frame.minY - 20), in: size)) == .pipeline(MeepAddress(host: "sim", pipeline: "busy")))
    }

    @Test func aNewStoreyGlowsForAMoment() {
        let look = Theme.standard.city
        var storeys = Storeys()
        func reach(_ storey: CGFloat, at time: Double) -> SIMD4<Float> {
            storeys.follow(look.baseHeight + storey * look.storey, look: look, at: time)
            return storeys.glow(at: time, look: look)
        }
        #expect(reach(1.5, at: 0) == .zero, "it was that tall when first seen")
        #expect(reach(1.9, at: 1) == .zero)
        #expect(reach(2, at: 2) == [0, 0, 1, 0])
        let fading = reach(2.1, at: 2 + look.storeyGlowSeconds / 2)
        #expect(abs(fading.z - 0.5) < 0.01)
        #expect(reach(1.9, at: 10) == .zero && reach(2, at: 11) == .zero, "wavering about a line isn't growing")
        #expect(reach(1.5, at: 12) == .zero && reach(2, at: 13) == [0, 0, 1, 0], "but coming back to it is")
        #expect(reach(5, at: 20) == [1, 1, 0, 1], "every line it passes")
        #expect(reach(0, at: 30) == .zero, "none for falling")
    }

    @Test func labelsStandOutFromTheCitysGround() {
        let theme = Theme.standard
        let plate = theme.city.onGround(theme.continuum.districtFill, over: theme.canvas.background)
        for color in [theme.colors.detail, theme.colors.title] + ([.source, .inlet, .filter, .step, .outlet, .tap, .router] as [VerbRole]).map({ theme.roles[$0].color }) {
            let label = theme.onCityGround(text: color)
            #expect((label.luminance + 0.05) / (plate.luminance + 0.05) > theme.city.labelContrast - 0.05)
        }
        #expect(theme.onCityGround(text: theme.colors.title) == theme.colors.title, "what's bright enough is left alone")
    }

    /// Whichever way it's turned, a label is under the pointer where it's drawn: below its tile, reading left to right.
    @Test(arguments: [0, 0.2, 1.6, 3.1, -1.2])
    func tiltedThePointerFindsALabelWhereItsSeen(heading: Double) async throws {
        let fixture = try await Fixture([("sim", [queueing("busy", queue: 0)])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas, busy = MeepAddress(host: "sim", pipeline: "busy")
        canvas.show(busy, animated: false)
        canvas.take(ViewAttitude(tilt: .held(0.9), heading: heading), animated: false)
        canvas.fit()
        let snapshot = fixture.run(1.5), sight = Sight(snapshot.camera, in: size)
        for tile in snapshot.tiles {
            let label = try #require(snapshot.texts.first { $0.tile == tile.id && $0.font == snapshot.theme.labels.titleFont })
            let width = TextShaper.shared.width(of: label.string, font: label.font)
            let seen = sight.area(ofLabel: CGRect(x: label.origin.x, y: label.origin.y - label.font.size * 0.7, width: width, height: label.font.size * 0.7), of: label.anchor)
            #expect(canvas.hit(at: CGPoint(x: seen.midX, y: seen.midY)) == .inside(busy, .tile(tile.id)), "\(label.string)")
            let middle = snapshot.camera.viewPoint(CGPoint(x: tile.frame.midX, y: tile.frame.midY), in: size)
            #expect(seen.minY > middle.y, "below it")
            #expect(seen.minX < middle.x && seen.minX > middle.x - tile.frame.width * sight.scale(at: label.anchor)!, "from its left")
        }
    }

    /// From above, a tall tile away from the middle is seen leaning outward, and the pointer finds it where it's seen.
    @Test func fromAboveThePointerFindsATallTilesRoof() async throws {
        let fixture = try await Fixture([("sim", [queueing("busy", queue: 4000)])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas, busy = MeepAddress(host: "sim", pipeline: "busy")
        canvas.show(busy, animated: false)
        canvas.take(ViewAttitude(tilt: .fromAbove), animated: false)
        try await fixture.wait { $0.run(1.0 / 60).tiles.contains { $0.height > 20 } }
        canvas.pan(by: CGVector(dx: 380, dy: 0))
        let tall = try #require(fixture.run(3).tiles.max { $0.height < $1.height })
        let camera = fixture.run(0.5).camera, roof = CGPoint(x: tall.frame.maxX - 2, y: tall.frame.midY)
        let seen = camera.viewPoint(roof, height: tall.height, in: size), under = camera.viewPoint(roof, in: size)
        #expect(tall.height > 20 && seen.x > under.x + 4, "leaning by \(seen.x - under.x)")
        #expect(canvas.hit(at: seen) == .inside(busy, .tile(tall.id)))
    }

    /// Tilted, rows are seen closer together than labels are tall, so a label gives up what it is, then what it's doing now,
    /// before it would run into the tile in front or its name. From above there's room for everything.
    @Test(arguments: [0, 0.9, 1.2])
    func aLabelsLinesKeepOffTheTilesInFront(pitch: Double) async throws {
        let outlets = (0..<4).map { PipelineSpec.ModuleSpec("WriteLine", .outlet, name: "Out\($0)", from: [0], queue: 300) }
        let spec = PipelineSpec(name: "busy", modules: [.init("Interval", .source, name: "Ticks", rate: 500)] + outlets)
        let fixture = try await Fixture([("sim", [spec])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas
        canvas.show(MeepAddress(host: "sim", pipeline: "busy"), animated: false)
        canvas.take(ViewAttitude(tilt: .held(pitch), heading: 0), animated: false)
        canvas.fit()
        let snapshot = fixture.run(3), sight = Sight(snapshot.camera, in: size), labels = snapshot.theme.labels
        let lines = snapshot.texts.filter { text in snapshot.tiles.contains { $0.id == text.tile } }
        let names = lines.filter { $0.font == labels.titleFont }, rates = lines.filter { $0.font == labels.rateFont }
        #expect(names.count == snapshot.tiles.count, "every name's there")
        if pitch == 0 {
            #expect(rates.count == snapshot.tiles.count)
        } else {
            #expect(!rates.isEmpty)
            for rate in rates {
                let size = rate.font.size, width = TextShaper.shared.width(of: rate.string, font: rate.font)
                let seen = sight.area(ofLabel: CGRect(x: rate.origin.x, y: rate.origin.y - size * 0.7, width: width, height: size * 0.7), of: rate.anchor)
                for tile in snapshot.tiles where tile.id != rate.tile {
                    #expect(sight.area(of: tile)?.intersects(seen) != true, "\(rate.string) of \(rate.tile ?? "") runs into \(tile.id)")
                }
            }
        }
    }

    /// A pipeline's name stands on its plate when it's tilted, clear of the plate's far edge and of its tiles.
    @Test(arguments: [(0.6, 0), (0.9, 0), (0.9, 1.57), (0.9, 3.14)])
    func aPipelinesNameStandsClearOfItsPlatesEdge(pitch: Double, heading: Double) async throws {
        let fixture = try await Fixture([("sim", [queueing("busy", queue: 0)])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas, busy = MeepAddress(host: "sim", pipeline: "busy")
        canvas.show(busy, animated: false)
        canvas.take(ViewAttitude(tilt: .held(pitch), heading: heading), animated: false)
        canvas.fit()
        let snapshot = fixture.run(1.5), camera = snapshot.camera
        let name = try #require(snapshot.texts.first { $0.string == "busy" }), frame = try #require(canvas.frame(of: busy))
        let far = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY)]
            .map { camera.viewPoint($0, in: size).y }.min()!
        let seen = Sight(camera, in: size).area(ofLabel: CGRect(x: name.origin.x, y: name.origin.y - name.font.size * 0.7, width: 40, height: name.font.size * 0.7), of: name.anchor)
        #expect(seen.minY > far, "\(seen) with the edge at \(far)")
        #expect(frame.contains(name.anchor))
        #expect(!snapshot.tiles.contains { $0.frame.contains(name.anchor) })
    }

    @Test func whatATileHoldsBackIsOnItsRoofAndWhatItDropsFallsFromIt() async throws {
        let spec = PipelineSpec(name: "busy", modules: [
            .init("Interval", .source, name: "Ticks", rate: 500),
            .init("Where", .filter, name: "Some", from: [0], passes: 0.4, drops: 0.2, queue: 400),
            .init("WriteLine", .outlet, name: "Out", from: [1]),
        ])
        let fixture = try await Fixture([("sim", [spec])], size: size)
        defer { fixture.stop() }
        fixture.canvas.show(MeepAddress(host: "sim", pipeline: "busy"), animated: false)
        try await fixture.wait { fixture in
            let snapshot = fixture.run(1.0 / 60)
            return snapshot.overStreams.contains { $0.path.id == "m2.held" } && snapshot.overStreams.contains { $0.path.id == "m2.dropped" }
        }
        let snapshot = fixture.run(1.0 / 60)
        let tile = try #require(snapshot.tiles.first { $0.id == "m2" })
        #expect(tile.height > snapshot.theme.city.baseHeight)
        let held = try #require(snapshot.overStreams.first { $0.path.id == "m2.held" }).path
        #expect(held.startHeight > tile.height && held.endHeight > tile.height, "on the roof, not inside")
        let dropped = try #require(snapshot.overStreams.first { $0.path.id == "m2.dropped" }).path
        #expect(dropped.startHeight == tile.height && dropped.endHeight == 0)
        #expect(!tile.frame.contains(dropped.points[0]), "clear of the wall")
        // What waits stays on the ground, on the wire coming in.
        #expect(snapshot.overParticles.filter { $0.owner == "m2.queued" }.allSatisfy { $0.height == 0 })
    }

    @Test func tiltedThePointerFindsATilesTopAndSide() async throws {
        let fixture = try await Fixture([("sim", [queueing("busy", queue: 4000)])], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas, busy = MeepAddress(host: "sim", pipeline: "busy")
        canvas.show(busy, animated: false)
        let slow = try #require(fixture.continuum.pipeline(at: busy)?.modules.first { $0.label == "Slow" || $0.name == "Slow" })
        try await fixture.wait { _ in slow.counts.queued > 200 }
        canvas.take(ViewAttitude(tilt: .held(1), heading: 0.2), animated: false)
        canvas.fit()
        let snapshot = fixture.run(1.5), camera = snapshot.camera
        let tile = try #require(snapshot.tiles.first { $0.id == slow.key })
        #expect(tile.height > 60)
        let inside = ContinuumHit.inside(busy, .tile(slow.key))
        let middle = CGPoint(x: tile.frame.midX, y: tile.frame.midY)
        for height in [0, 0.5, 1] as [CGFloat] {
            #expect(canvas.hit(at: camera.viewPoint(middle, height: tile.height * height, in: size)) == inside, "its middle, \(height) of the way up")
        }
        // The top's far edge is drawn over ground beyond the tile, where a map would find something else.
        let edge = camera.viewPoint(CGPoint(x: middle.x, y: tile.frame.minY + 3), height: tile.height, in: size)
        #expect(!tile.frame.insetBy(dx: -5, dy: -5).contains(camera.worldPoint(edge, in: size)))
        #expect(canvas.hit(at: edge) == inside)
        #expect(canvas.pipelineStage(at: edge)?.pipeline.address == busy, "and a drag from there drags it")
        // Just above it there's nothing of it.
        #expect(canvas.hit(at: camera.viewPoint(CGPoint(x: middle.x, y: tile.frame.minY - 6), height: tile.height, in: size)) != inside)
        // The box the hover card stands by takes in all of it.
        let box = try #require(canvas.focusedStage?.viewFrame(of: slow.key))
        #expect(box.contains(edge) && box.contains(camera.viewPoint(middle, in: size)))
        // The sky has nothing in it.
        canvas.take(ViewAttitude(tilt: .held(Camera.maximumPitch)), animated: false)
        fixture.run(1.0 / 60)
        #expect(canvas.hit(at: CGPoint(x: 600, y: 0)) == nil)
    }

    /// Looking along a row of pipelines, near ones show their tiles and are asked for them, far ones are plates and asked
    /// for totals, and what's out of sight is asked for nothing.
    @Test func detailIsChosenPlaceByPlace() async throws {
        let hosts = (1...7).map { (name: "h\($0)", pipelines: PipelineSpec.demo) }
        let fixture = try await Fixture(hosts, size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas
        canvas.show(nil, animated: false)
        fixture.run(1.5)
        let frames = fixture.continuum.hosts.compactMap { canvas.frame(of: $0.address) }
        let nearest = try #require(frames.max { $0.maxY < $1.maxY })
        canvas.pan(by: .zero)
        canvas.take(ViewAttitude(tilt: .held(1.2)), animated: false)
        canvas.camera = canvas.camera.moved(to: CGPoint(x: nearest.midX, y: nearest.midY), scale: 0.2)
        let snapshot = fixture.run(1.0 / 60)
        let camera = snapshot.camera, sight = canvas.sight
        var shown: [SubscriptionPlanner.Detail: [CGFloat]] = [:]
        for pipeline in fixture.continuum.hosts.flatMap(\.pipelines) {
            let district = try #require(canvas.frame(of: pipeline.address))
            shown[pipeline.shownAs, default: []].append(sight.scale(of: district))
            if camera.viewRect(district, in: size).isNull || !sight.sees(district) { #expect(pipeline.shownAs == .listed) }
            #expect((pipeline.shownAs == .modules || pipeline.shownAs == .full) == (sight.sees(district) && canvas.showsTiles(pipeline)))
            #expect(pipeline.shownAs != .totals || pipeline.flowsShownAs == .near)
        }
        let tiles = (shown[.modules] ?? []) + (shown[.full] ?? []), totals = shown[.totals] ?? []
        #expect(!tiles.isEmpty && !totals.isEmpty && shown[.listed]?.isEmpty == false, "all three at once: \(shown)")
        #expect(try #require(tiles.min()) > #require(totals.max()), "the near ones have the tiles")
        #expect(snapshot.regions.contains { $0.id.hasPrefix("block:") } || totals.allSatisfy { $0 < 0.05 }, "far ones are blocks on a plate")
        // Text is only where it can be read, at a size of its own place's.
        for text in snapshot.texts {
            let scale = try #require(sight.scale(at: text.origin), "\(text.string) is out of the camera's sight")
            #expect(text.font.size * scale >= 4.4 && text.font.size.isFinite, "\(text.string)")
        }
    }

    @Test func flowsBetweenHostsArcAndArePointedAtWhereTheyreSeen() async throws {
        let site = SimulatedHost.id(for: "site")
        let fixture = try await Fixture([
            ("feeder", [PipelineSpec(name: "feed", modules: [
                .init("Interval", .source, name: "Ticks", rate: 40),
                .init("Fetch", .step, name: "Ask", from: [0], address: "http://site.simulated:8443/in/", peer: site),
            ])]),
            ("site", [PipelineSpec(name: "front", modules: [
                .init("Listen", .inlet, name: "In", rate: 60, address: "http://0.0.0.0:8443/in/", clients: [
                    .meep(SimulatedHost.id(for: "feeder"), "feed", "m2", share: 1),
                ]),
                .init("Send", .outlet, name: "Reply", from: [0]),
            ])]),
        ], size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas
        canvas.show(nil, animated: false)
        try await fixture.wait { $0.canvas.flowMap.flows.contains { $0.observed && $0.crossesHosts && $0.rate > 1 } }
        // Once the hosts have moved to where the flows pull them, and the view with them.
        fixture.run(1.5)
        canvas.take(ViewAttitude(tilt: .held(1)), animated: false)
        canvas.show(nil)
        let snapshot = fixture.run(2.5)
        let wire = try #require(snapshot.wires.first { $0.kind == .flow && $0.id.hasPrefix("flow:meep://feeder/feed") })
        #expect(wire.lift > wire.length * snapshot.theme.city.quietLift, "it carries messages, so it's higher than a quiet one")
        let middle = wire.point(at: wire.length / 2).point
        let top = snapshot.camera.viewPoint(middle, height: wire.lift, in: size)
        let id = String(wire.id.dropFirst("flow:".count))
        #expect(canvas.hit(at: top) == .flow(id))
        let under = snapshot.camera.viewPoint(middle, in: size)
        #expect(hypot(top.x - under.x, top.y - under.y) > 20)
        #expect(canvas.hit(at: under) != .flow(id), "not on the ground beneath it")
        #expect(snapshot.streams.contains { $0.path.lift == wire.lift } || snapshot.particles.contains { $0.owner == wire.id && $0.height > 0 }, "its messages go along the arc")
    }

    /// As nodes, hosts keep their size on screen wherever they are.
    @Test func nodesKeepTheirSizeOnScreen() async throws {
        let fixture = try await Fixture((1...5).map { (name: "h\($0)", pipelines: [queueing("busy", queue: 0)]) }, size: size)
        defer { fixture.stop() }
        let canvas = fixture.canvas
        fixture.run(0.1)
        canvas.showBoundary(animated: false)
        canvas.take(ViewAttitude(tilt: .held(0.9)), animated: false)
        let snapshot = fixture.run(1.0 / 60)
        #expect(canvas.drawsNodes)
        let nodes = snapshot.regions.filter { $0.id.hasPrefix("node:") }
        #expect(nodes.count == 5)
        var sizes: Set<Int> = []
        for node in nodes {
            let middle = CGPoint(x: node.frame.midX, y: node.frame.midY)
            #expect(abs(node.frame.width * snapshot.camera.scale(at: middle, in: size) - snapshot.theme.continuum.nodeSize) < 0.01)
            #expect(canvas.hit(at: snapshot.camera.viewPoint(middle, in: size)) == .host(String(node.id.dropFirst("node:".count))))
            sizes.insert(Int(node.frame.width))
        }
        #expect(sizes.count > 1, "further off, one takes more of the ground: \(sizes)")
    }
}
