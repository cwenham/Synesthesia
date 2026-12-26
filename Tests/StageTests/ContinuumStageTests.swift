@testable import ContinuumKit
import CoreGraphics
import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import Stage

/// The continuous zoom (design, section 2): hosts and their pipelines in one world, drawn at the level the camera is
/// at, and asking each host only for what's shown.
@MainActor
@Suite(.simulatedHosts)
struct ContinuumStageTests {
    let size = CGSize(width: 1200, height: 800)

    /// Two simulated hosts, with their graphs in.
    private func mesh() async throws -> (Continuum, [HostSession]) {
        let continuum = Continuum()
        var sessions: [HostSession] = []
        for (name, pipelines) in [("west", Array(PipelineSpec.demo.prefix(2))), ("east", PipelineSpec.demo)] {
            let host = continuum.add(host: name, kind: .simulated)
            let link = SimulatedHost(name: name, latency: .milliseconds(1), pipelines: pipelines)
            let session = HostSession(host: host, settings: .init(replanEvery: .milliseconds(30), rateScale: 0.1)) { link }
            session.start()
            sessions.append(session)
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while continuum.hosts.contains(where: { $0.pipelines.isEmpty || $0.pipelines.contains { $0.graph == nil } }) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (continuum, sessions)
    }

    /// Draws frames for `seconds` of the stage's clock, so easing and settling run, without waiting that long.
    private func run(_ canvas: ContinuumStage, from time: inout Double, for seconds: Double) {
        let end = time + seconds
        while time < end {
            time += 1.0 / 60
            _ = canvas.frame(at: time, viewSize: size)
        }
    }

    @Test func pipelinesAreDistrictsOnTheirHostsPlates() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        let west = try #require(canvas.frame(of: MeepAddress(host: "west")))
        let east = try #require(canvas.frame(of: MeepAddress(host: "east")))
        #expect(!west.intersects(east))
        for host in continuum.hosts {
            let plate = try #require(canvas.frame(of: host.address))
            var districts: [CGRect] = []
            for pipeline in host.pipelines {
                let district = try #require(canvas.frame(of: pipeline.address))
                #expect(plate.contains(district))
                #expect(!districts.contains { $0.intersects(district) }, "districts don't overlap")
                districts.append(district)
                // The pipeline's own stage draws it there, in the same world.
                let stage = canvas.stage(for: pipeline)
                #expect(district.contains(stage.layoutBounds))
            }
        }
    }

    @Test func aPipelineOnStandbyIsQuietNotGone() async throws {
        var standby = try #require(PipelineSpec.demo.first { $0.name == "ticker" })
        standby.state = .standby
        var stopped = try #require(PipelineSpec.demo.first { $0.name == "warehouse" })
        stopped.state = .stopped
        let continuum = Continuum()
        let host = continuum.add(host: "sim", kind: .simulated)
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: PipelineSpec.demo.filter { $0.name == "orders" } + [standby, stopped])
        let session = HostSession(host: host, settings: .init(replanEvery: .milliseconds(30), rateScale: 0.1)) { link }
        session.start()
        defer { session.stop() }
        let deadline = ContinuousClock.now + .seconds(20)
        while host.pipelines.count < 3 || host.pipeline("orders")?.graph == nil {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
        let canvas = ContinuumStage(continuum: continuum)
        let snapshot = canvas.frame(at: 1, viewSize: size)
        func district(_ name: String) -> StageRegion? {
            host.pipeline(name).flatMap { pipeline in snapshot.regions.first { $0.id == "district:\(pipeline.id)" } }
        }
        #expect(try #require(district("orders")).isDashed == false)
        #expect(try #require(district("ticker")).isDashed == false, "waiting its turn, not missing")
        #expect(try #require(district("warehouse")).isDashed)
        #expect(PipelineSummaryLine(host.pipeline("ticker")!, current: false, standing: nil).line.contains("standby"))
    }

    @Test func showingSomethingZoomsToItAndSetsTheLevel() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        #expect(canvas.level == .mesh)

        let warehouse = MeepAddress(host: "east", pipeline: "warehouse")
        canvas.show(warehouse)
        #expect(canvas.level == .pipeline)
        #expect(canvas.focus == warehouse)
        run(canvas, from: &time, for: 1)
        let district = try #require(canvas.frame(of: warehouse))
        let shown = canvas.currentCamera.viewRect(district, in: size)
        #expect(CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(shown), "the whole pipeline is in view")
        #expect(shown.width > size.width * 0.6 || shown.height > size.height * 0.6)
        let snapshot = canvas.frame(at: time, viewSize: size)
        #expect(snapshot.tiles.count >= 11, "its tiles are drawn")
        #expect(continuum.pipeline(at: warehouse)?.shownAs == .full, "the pipeline in focus is asked for in full")

        canvas.show(MeepAddress(host: "west"))
        #expect(canvas.level == .host)
        run(canvas, from: &time, for: 1)
        #expect(continuum.pipeline(at: warehouse)?.shownAs != .full, "out of focus, it's asked for less")

        canvas.show(nil)
        #expect(canvas.level == .mesh)
        #expect(canvas.focus == nil)
    }

    @Test func movingTheViewSettlesOnWhatFillsIt() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var focused: [MeepAddress?] = []
        canvas.onFocus = { focused.append($0) }
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        canvas.show(MeepAddress(host: "east", pipeline: "orders"), animated: false)
        run(canvas, from: &time, for: 0.2)
        // Zooming out a long way, around the middle, ends on the mesh, once the view stops moving.
        for _ in 0..<12 {
            canvas.zoom(by: 0.7, at: CGPoint(x: size.width / 2, y: size.height / 2))
            time += 1.0 / 60
            _ = canvas.frame(at: time, viewSize: size)
        }
        #expect(focused.isEmpty, "nothing settles while it moves")
        run(canvas, from: &time, for: 0.6)
        #expect(focused.last == .some(nil))
        // So far out that every host is a node: the edge of the Continuum, level 6.
        #expect(canvas.drawsNodes)
        #expect(canvas.level == .boundary)
        // Zooming back in over the same place settles on the pipeline again, past its host.
        for _ in 0..<12 {
            canvas.zoom(by: 1 / 0.7, at: CGPoint(x: size.width / 2, y: size.height / 2))
            time += 1.0 / 60
            _ = canvas.frame(at: time, viewSize: size)
        }
        run(canvas, from: &time, for: 0.6)
        #expect(canvas.level == .pipeline)
        #expect(focused.last == .some(MeepAddress(host: "east", pipeline: "orders")))
    }

    /// Tilted, as only the City view does, the camera keeps its tilt wherever it's sent, and the pointer still finds
    /// what's drawn under it.
    @Test func tiltedTheViewStillGoesWhereItsSent() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        canvas.take(ViewAttitude(tilt: .held(0.9), heading: 0.3), animated: false)
        let orders = MeepAddress(host: "east", pipeline: "orders")
        canvas.show(orders)
        run(canvas, from: &time, for: 1.2)
        #expect(canvas.currentCamera.pitch == 0.9 && abs(canvas.currentCamera.heading - 0.3) < 1e-9)
        let shown = canvas.currentCamera.viewRect(try #require(canvas.frame(of: orders)), in: size)
        #expect(CGRect(origin: .zero, size: size).contains(shown), "the whole pipeline is in view: \(shown)")

        // Close enough for tiles to be pointed at.
        canvas.focusedStage?.show("m3")
        run(canvas, from: &time, for: 1.2)
        #expect(canvas.currentCamera.pitch == 0.9)
        let camera = canvas.currentCamera
        var found: [String] = []
        for tile in try #require(canvas.focusedStage).tileFrames {
            // The middle of its face on the ground, which isn't the middle of its box in a tilted view.
            let seen = camera.viewPoint(CGPoint(x: tile.frame.midX, y: tile.frame.midY), in: size)
            guard CGRect(origin: .zero, size: size).contains(seen) else { continue }
            #expect(canvas.hit(at: seen) == .inside(orders, .tile(tile.key)), "\(tile.key) at \(seen)")
            found.append(tile.key)
        }
        #expect(found.contains("m3") && found.count > 1)
        canvas.step(zoomingIn: false)
        run(canvas, from: &time, for: 1.2)
        #expect(canvas.currentCamera.pitch == 0.9)
    }

    // MARK: As a visualisation

    @Test func outOfSightItAsksTheHostsForNothing() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        let pipelines = continuum.hosts.flatMap(\.pipelines)
        canvas.show(MeepAddress(host: "east", pipeline: "orders"), animated: false)
        run(canvas, from: &time, for: 0.2)
        #expect(pipelines.contains { $0.shownAs == .full } && pipelines.contains { $0.flowsShownAs != .none })

        canvas.deactivate()
        #expect(pipelines.allSatisfy { $0.shownAs == .listed && $0.flowsShownAs == .none })
        // Drawing it, as for the face that turns away in a flip, asks for nothing either.
        run(canvas, from: &time, for: 0.2)
        #expect(pipelines.allSatisfy { $0.shownAs == .listed && $0.flowsShownAs == .none })

        canvas.activate()
        run(canvas, from: &time, for: 0.1)
        #expect(pipelines.contains { $0.shownAs == .full })
    }

    @Test func theFocusGoesInAndComesOutWhole() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        #expect(canvas.viewFocus == ViewFocus())

        let orders = MeepAddress(host: "east", pipeline: "orders")
        let given = ViewFocus(orders.module("m3"), message: .init(probe: UUID(), id: "42"), path: ["lines", "0", "price"])
        canvas.show(given, animated: false)
        run(canvas, from: &time, for: 0.2)
        #expect(canvas.focus == orders)
        #expect(canvas.viewFocus == given, "a message it can't show is handed back as it came")

        canvas.focusedStage?.select(["m2"], reveal: false)
        #expect(canvas.viewFocus == ViewFocus(orders.module("m2")), "about something else, the message goes")
        canvas.focusedStage?.select([], reveal: false)
        #expect(canvas.viewFocus == ViewFocus(orders))
    }

    /// Takes down the edits the canvas's gestures ask for.
    private final class Edits: StageEditing {
        var made: [String] = []
        func probe(_ target: Probe.Target) {}
        func compose(into key: String) {}
        func delete(_ keys: Set<String>, branch: Bool) {}
        func move(_ key: String, under target: String?) { made.append("\(key) under \(target ?? "nothing")") }
        func drop(_ payload: String, on hit: StageHit?) -> Bool {
            made.append("\(payload) on \(hit.map { "\($0)" } ?? "nothing")")
            return true
        }
        var undoManager: UndoManager? { nil }
    }

    @Test func tilesAreHeldMovedAndDroppedOnThroughTheProtocol() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        let tiles: any TileEditing = canvas
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        canvas.show(MeepAddress(host: "east", pipeline: "orders"), animated: false)
        run(canvas, from: &time, for: 0.2)
        let stage = try #require(tiles.focusedStage)
        func middle(of key: String) throws -> CGPoint {
            let frame = try #require(stage.viewFrame(of: key))
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let keys = stage.tileKeys
        let pair = try #require(keys.lazy.flatMap { key in keys.map { (key, $0) } }.first { stage.canMove($0.0, under: $0.1) })
        #expect(try tiles.pressTile(at: middle(of: pair.0)) == nil, "nothing to edit with yet")
        #expect(try !tiles.lightDrop(at: middle(of: pair.1)))

        let edits = Edits()
        stage.editing = edits
        #expect(tiles.pressTile(at: CGPoint(x: 1, y: 1)) == nil)
        let pressed = try #require(try tiles.pressTile(at: middle(of: pair.0)))
        #expect(pressed.key == pair.0 && pressed.stage === stage)
        try pressed.drag(to: middle(of: pair.1))
        #expect(stage.dropTarget == .tile(pair.1), "the tile it would go under is lit")
        pressed.drop()
        #expect(edits.made == ["\(pair.0) under \(pair.1)"])
        #expect(stage.dropTarget == nil)

        edits.made = []
        #expect(try tiles.lightDrop(at: middle(of: pair.1)))
        #expect(stage.dropTarget == .tile(pair.1))
        #expect(!tiles.lightDrop(at: CGPoint(x: 1, y: 1)), "off the pipeline")
        #expect(stage.dropTarget == nil, "nothing stays lit")
        #expect(try tiles.drop("Verb", at: middle(of: pair.1)))
        #expect(edits.made == ["Verb on \(StageHit.tile(pair.1))"])
        #expect(stage.dropTarget == nil)
    }

    @Test func thePointerFindsTilesHostsAndPipelines() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        let orders = MeepAddress(host: "east", pipeline: "orders")
        canvas.show(orders, animated: false)
        run(canvas, from: &time, for: 0.2)
        let stage = try #require(canvas.focusedStage)
        let tile = try #require(stage.viewFrame(of: "m3"))
        #expect(canvas.hit(at: CGPoint(x: tile.midX, y: tile.midY)) == .inside(orders, .tile("m3")))
        #expect(canvas.pipelineStage(at: CGPoint(x: tile.midX, y: tile.midY)) === stage)

        // From further out, where tiles are too small to aim at, a pipeline is its plate, and a host's plate around it
        // is the host.
        canvas.show(nil, animated: false)
        canvas.zoom(by: 0.2 / canvas.currentCamera.scale, at: CGPoint(x: size.width / 2, y: size.height / 2))
        run(canvas, from: &time, for: 0.2)
        #expect(!canvas.drawsNodes)
        let camera = canvas.currentCamera
        let district = camera.viewRect(try #require(canvas.frame(of: orders)), in: size)
        #expect(canvas.hit(at: CGPoint(x: district.midX, y: district.midY)) == .pipeline(orders))
        let plate = camera.viewRect(try #require(canvas.frame(of: MeepAddress(host: "east"))), in: size)
        #expect(canvas.hit(at: CGPoint(x: plate.maxX - 3, y: plate.maxY - 3)) == .host("east"))
        #expect(canvas.hit(at: CGPoint(x: 2, y: 2)) == nil)
        // A double click on the plate zooms into the pipeline.
        var focused: MeepAddress??
        canvas.onFocus = { focused = .some($0) }
        canvas.doubleClick(at: CGPoint(x: district.midX, y: district.midY))
        #expect(focused == .some(orders))
        #expect(canvas.level == .pipeline)
    }

    @Test func farOutHostsBecomeNodesTogether() async throws {
        let (continuum, sessions) = try await mesh()
        defer { sessions.forEach { $0.stop() } }
        let canvas = ContinuumStage(continuum: continuum)
        var time = 1.0
        run(canvas, from: &time, for: 0.1)
        canvas.show(nil, animated: false)
        run(canvas, from: &time, for: 0.1)
        #expect(!canvas.drawsNodes)
        canvas.zoom(by: 0.15, at: CGPoint(x: size.width / 2, y: size.height / 2))
        run(canvas, from: &time, for: 0.1)
        #expect(canvas.drawsNodes)
        let snapshot = canvas.frame(at: time, viewSize: size)
        #expect(snapshot.regions.filter { $0.id.hasPrefix("node:") }.count == 2, "one node each, both drawn the same way")
        #expect(snapshot.tiles.isEmpty)
        #expect(continuum.hosts.flatMap(\.pipelines).allSatisfy { $0.shownAs == .listed }, "nodes need only the hosts' totals")
    }

    @Test func districtsArePackedWithoutOverlap() {
        let sizes = [CGSize(width: 400, height: 300), CGSize(width: 900, height: 500), CGSize(width: 200, height: 100), CGSize(width: 500, height: 300)]
        let (places, whole) = ContinuumStage.shelfPack(sizes, gap: 50, aspect: 1.6)
        let frames = zip(places, sizes).map { CGRect(origin: $0, size: $1) }
        for (index, frame) in frames.enumerated() {
            #expect(CGRect(origin: .zero, size: whole).contains(frame))
            for other in frames[(index + 1)...] { #expect(!frame.insetBy(dx: -24, dy: -24).intersects(other)) }
        }
        #expect(whole.width / whole.height < 4)
    }
}
