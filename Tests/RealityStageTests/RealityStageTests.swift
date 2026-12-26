import ContinuumKit
import CoreGraphics
import Foundation
import ImageIO
import MeepClient
import Metal
import MetalStage
import QuartzCore
import Simulation
import Testing
import TestSupport
import UniformTypeIdentifiers
import simd
@testable import RealityStage
@testable import Stage

/// The city view, drawn off screen. With `SYNESTHESIA_SNAPSHOTS` set to a folder, the pictures are saved there as PNGs.
@MainActor
@Suite(.serialized, .simulatedHosts, .enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a GPU"))
struct RealityStageTests {
    /// Making one takes a second or two, so the tests share it, one at a time.
    private static let shared = Task { try await CityRenderer() }
    /// Where to save pictures, if anywhere.
    private static let pictures = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"]
    private var picture: CityRenderer { get async throws { try await Self.shared.value } }
    private let size = CGSize(width: 1100, height: 640)

    // MARK: Colours

    /// If RealityKit's shader functions change, what the prelude declares of them no longer reaches the vertices' channels,
    /// and these colours come out wrong or not at all.
    @Test func coloursAreTheMetalStages() async throws {
        let tap = Theme.standard.taps.color(place: 0, tangle: 0)
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 2)
        var wire = StageWire(id: "tap", kind: .main, points: [CGPoint(x: -200, y: 0), CGPoint(x: 200, y: 0)], color: tap)
        wire.width = 40
        snapshot.wires = [wire]
        let city = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
        let flat = try pixels(#require(StageRenderer()?.image(of: snapshot, size: size, pixelScale: 1)))
        #expect(isNear(city.at(550, 320), flat.at(550, 320), within: 1))
        #expect(isNear(city.at(550, 320), tap, within: 1))
    }

    @Test func whatLiesInTheSunHasTheThemesColour() async throws {
        var snapshot = StageSnapshot()
        snapshot.theme.city.light.color = StageColor(1, 1, 1, 1)
        snapshot.camera = Camera(center: .zero, scale: 1)
        let fill = StageColor(hex: 0x39332B)
        snapshot.regions = [StageRegion(id: "plate", frame: CGRect(x: -200, y: -200, width: 400, height: 400), cornerRadius: 10, fill: fill, stroke: fill)]
        let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
        let raised = snapshot.theme.city.onGround(fill, over: snapshot.background)
        #expect(isNear(image.at(550, 320), raised, within: 3), "\(image.at(550, 320))")
        #expect(isNear(image.at(20, 20), snapshot.theme.city.ground.color, within: 3), "\(image.at(20, 20))")
    }

    @Test func particlesAreTheMetalStages() async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 3)
        snapshot.theme.city.ground.color = snapshot.background
        let path = StageWire(id: "path", kind: .main, points: [CGPoint(x: -150, y: 60), CGPoint(x: 150, y: 60)], color: .zero)
        snapshot.streams = [ParticleStream(path: path, spacing: 30, phase: 0, color: StageColor(0.4, 0.9, 0.5, 1), size: 4, style: .rate)]
        for (index, style) in [ParticleStyle.message, .rate, .fading, .tracer].enumerated() {
            snapshot.particles.append(StageParticle(
                position: CGPoint(x: index * 60 - 90, y: 0), direction: CGVector(dx: 0.6, dy: 0.8), color: StageColor(1, 0.8, 0.3, 1), size: 8, style: style
            ))
        }
        let city = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
        let flat = try pixels(#require(StageRenderer()?.image(of: snapshot, size: size, pixelScale: 1)))
        for index in 0..<4 {
            let x = 550 + (index * 60 - 90) * 3
            #expect(isNear(city.at(x, 320), flat.at(x, 320), within: 6), "\(index): \(city.at(x, 320)) for \(flat.at(x, 320))")
        }
        let (drawn, expected) = await Task.detached { (city.middle { $0[1] > 120 }, flat.middle { $0[1] > 120 }) }.value
        #expect(try hypot(#require(drawn).x - #require(expected).x, #require(drawn).y - #require(expected).y) < 1.5, "the same places, facing the same way")
    }

    // MARK: Background

    @Test func theGroundHasTheGridsDots() async throws {
        var snapshot = StageSnapshot()
        snapshot.theme.city.light.color = StageColor(1, 1, 1, 1)
        // Far from the start of the grid, where its places have to stay fine.
        snapshot.camera = Camera(center: CGPoint(x: -120 * 40_000, y: 120 * 7), scale: 1)
        let look = snapshot.theme.city.ground
        let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 2))
        for (x, y) in [(0, 0), (1, 0), (-3, 2), (4, -1)] {
            let dot = image.at(1100 + x * 240, 640 + y * 240)
            #expect(isNear(dot, look.grid, within: 8), "\(x), \(y): \(dot)")
        }
        #expect(isNear(image.at(1100 + 100, 640 + 60), look.color, within: 3))
    }

    @Test func theGroundFadesIntoASkyWithStars() async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 1, pitch: Camera.maximumPitch)
        let size = Self.pictures == nil ? size : CGSize(width: 1400, height: 860)
        let empty = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
        #expect(isNear(empty.at(300, 2), snapshot.background, within: 1), "the sky is the flat view's: \(empty.at(300, 2))")
        // Down the left, toward the sun, whose glare would end the ground in an edge.
        let steps = (3..<Int(size.height) / 2).map { row in abs(Int(empty.at(60, row)[1]) - Int(empty.at(60, row - 3)[1])) }
        #expect(steps.max()! < 12, "no edge at the horizon: \(steps.max()!)")
        #expect(isNear(empty.at(310, Int(size.height) - 40), snapshot.theme.city.ground.color, within: 12))
        (snapshot.starOpacity, snapshot.starTravel) = (1, 0.4)
        let drawn = try await picture.image(of: snapshot, size: size, pixelScale: 1)
        save(drawn, as: "city-sky")
        let sky = try pixels(drawn), limit = Int(size.height) / 2
        // Along the top, above where the ground is gone; and nowhere on the ground.
        let (above, below) = await Task.detached {
            (sky.count { $0.min()! > 60 }, (limit..<sky.height).reduce(0) { sum, row in sum + (0..<sky.width).count { sky.at($0, row).min()! > 70 } })
        }.value
        #expect(above > 40 && below == 0, "\(above) bright pixels, \(below) of them on the ground")
        // From above it's all ground, so there's nothing to draw.
        let stage = try await picture.stage
        snapshot.camera.pitch = 0.4
        _ = try stage.show(snapshot, size: size, pixelScale: 1)
        let before = stage.work
        snapshot.starTravel = 0.5
        try stage.show(snapshot, size: size, pixelScale: 1)
        #expect(stage.work == before)
    }

    // MARK: Places

    @Test(arguments: [(0.0, 0.0), (0.8, 0.0), (0.9, 0.7)])
    func theCameraSeesWhatTheStagesDoes(pitch: Double, heading: Double) async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: CGPoint(x: 5000, y: -3000), scale: 1.2, pitch: pitch, heading: heading)
        // Dots far from each other, each found where the stage's camera has it.
        let places = [CGPoint(x: 5000, y: -3000), CGPoint(x: 5200, y: -2950), CGPoint(x: 4850, y: -3120)]
        for place in places {
            let dot = StageRegion(
                id: "dot", frame: CGRect(x: place.x - 8, y: place.y - 8, width: 16, height: 16), cornerRadius: 8, fill: .zero, stroke: StageColor(1, 0, 0, 1), strokeWidth: 20
            )
            snapshot.regions = [dot]
            let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
            let found = try #require(await Task.detached { image.middle { $0[0] > 200 && $0[1] < 60 } }.value)
            let expected = snapshot.camera.viewPoint(place, in: size)
            #expect(hypot(found.x - expected.x, found.y - expected.y) < 1.5, "\(found) for \(expected)")
        }
    }

    @Test(arguments: [(0.0, 0.0), (0.8, 0.0), (1.2, 0.7)])
    func particlesAreWhereTheStagePutsThem(pitch: Double, heading: Double) async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: CGPoint(x: 5000, y: -3000), scale: 1.2, pitch: pitch, heading: heading)
        // An arc between two heights, with room for one particle on it.
        var path = StageWire(id: "path", kind: .main, points: [CGPoint(x: 4850, y: -3080), CGPoint(x: 5000, y: -3080), CGPoint(x: 5100, y: -2960)], color: .zero)
        (path.startHeight, path.endHeight, path.lift) = (20, 60, 30)
        for along in [70.0, 200] {
            let place = path.point(at: along).point, height = path.height(at: along)
            let stream = ParticleStream(path: path, spacing: 1000, phase: along, color: StageColor(1, 0, 0, 1), size: 6, style: .message)
            let lone = StageParticle(position: place, color: StageColor(1, 0, 0, 1), size: 6, style: .message, height: height)
            // On a map the stage takes heights for nothing, though the city is still seen in perspective.
            let expected = Camera(center: snapshot.camera.center, scale: 1.2, pitch: max(pitch, 0.0001), heading: heading).viewPoint(place, height: height, in: size)
            for isStream in [true, false] {
                (snapshot.streams, snapshot.overParticles) = isStream ? ([stream], []) : ([], [lone])
                let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
                let found = try #require(await Task.detached { image.middle { $0[0] > 120 && $0[1] < 45 } }.value)
                #expect(hypot(found.x - expected.x, found.y - expected.y) < 1.5, "\(found) for \(expected)")
            }
        }
    }

    @Test func whatStandsInFrontHidesAParticleAndTheGroundDoesNot() async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 2, pitch: 1)
        snapshot.particles = [StageParticle(position: CGPoint(x: 0, y: -45), color: StageColor(1, 0, 0, 1), size: 6, style: .fading)]
        func red() async throws -> Int {
            let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
            return await Task.detached { image.count { $0[0] > 150 && $0[1] < 45 } }.value
        }
        let whole = try await red()
        let across = 6 * snapshot.camera.scale(at: CGPoint(x: 0, y: -45), in: size)
        #expect(abs(Double(whole) - .pi * across * across) < Double(whole) / 5, "round, not cut off by the ground: \(whole)")
        snapshot.tiles = [StageTile(id: "m1", shape: .rectangle, frame: CGRect(x: -54, y: -26, width: 108, height: 52), color: StageColor(0.2, 0.8, 0.4, 1), height: 100)]
        #expect(try await red() == 0)
        // On its roof it's whole again.
        snapshot.particles[0].position = .zero
        snapshot.particles[0].height = 106
        #expect(try await red() > whole)
    }

    @Test(arguments: TileShape.allCases)
    func outlinesAreTheShapes(shape: TileShape) {
        let size = Theme.standard.tiles.size(for: shape)
        let radius = Theme.standard.tiles.cornerRadius(of: shape)
        let points = Outline(shape, size: size, cornerRadius: radius).points
        for (index, point) in points.enumerated() {
            // Inside it, but only just: a step outward from any of its points is outside or on a rounded corner.
            #expect(shape.contains(CGPoint(x: CGFloat(point.place.x), y: CGFloat(point.place.y)), size: size))
            #expect(abs(simd_length(point.normal) - 1) < 0.001)
            // Clockwise as seen, turning the same way all round.
            let next = points[(index + 1) % points.count].place, after = points[(index + 2) % points.count].place
            let (u, v) = (next - point.place, after - next)
            #expect(u.x * v.y - u.y * v.x > -0.01)
        }
        let prism = Prism(shape, size: size, cornerRadius: radius)
        #expect(prism.indices.max().map(Int.init) == prism.vertices.count - 1)
    }

    // MARK: Work

    @Test func aStillStageDoesNothingAndAGrowingQueueRebuildsNothing() async throws {
        let stage = try await picture.stage
        var snapshot = StageSnapshot()
        snapshot.tiles = (0..<40).map { index in
            StageTile(id: "m\(index)", shape: .rectangle, frame: CGRect(x: CGFloat(index) * 130, y: 0, width: 108, height: 52), color: StageColor(1, 0.7, 0.2, 1), height: 10)
        }
        snapshot.wires = [StageWire(id: "w", kind: .main, points: [.zero, CGPoint(x: 100, y: 0)], color: StageColor(1, 1, 1, 1))]
        func work(_ change: (inout StageSnapshot) -> Void) throws -> RealityStage.Work {
            let before = stage.work
            change(&snapshot)
            try stage.show(snapshot, size: size, pixelScale: 1)
            return .init(rebuilt: stage.work.rebuilt - before.rebuilt, placed: stage.work.placed - before.placed)
        }
        _ = try work { _ in }
        #expect(try work { _ in } == .init())
        #expect(try work { $0.tiles[3].height = 40 } == .init(rebuilt: 0, placed: 1))
        #expect(try work { $0.tiles[3].isSelected = true } == .init(rebuilt: 0, placed: 2), "the tile, and its glow")
        #expect(try work { $0.tiles.removeLast(5) } == .init(rebuilt: 0, placed: 1), "tiles going leave room")
        #expect(try work { $0.camera.center.x = 60 } == .init(rebuilt: 0, placed: 1), "panning moves the whole stage, and the ground under it")
        #expect(try work { $0.camera.scale = 2 }.rebuilt == 0)
        #expect(try work { $0.tiles += $0.tiles + $0.tiles }.rebuilt == 1)
        _ = try work { $0.particles = [StageParticle(position: .zero, color: StageColor(1, 1, 1, 1), size: 3, style: .message)] }
        #expect(try work { _ in } == .init(), "a message that's still")
        #expect(try work { $0.camera.pitch = 0.5 } == .init(rebuilt: 0, placed: 2), "only the message turns to face the view, and the ground reaches further")
    }

    @Test func aRunningPipelineIsNeverRebuilt() async throws {
        let (canvas, session) = try await running(PipelineSpec.demo)
        defer { session.stop() }
        let stage = try await picture.stage
        canvas.show(MeepAddress(host: "sim", pipeline: "orders"), animated: false)
        try await settle(canvas, seconds: 1.5) { try stage.show($0, size: size, pixelScale: 1) }
        let before = stage.work
        try await settle(canvas, seconds: 1) { try stage.show($0, size: size, pixelScale: 1) }
        #expect(stage.work.rebuilt == before.rebuilt)
    }

    /// As a window draws: each frame as soon as it can, without waiting for the last to reach the screen, while meshes come,
    /// grow and go. RealityKit reads the scene on a thread of its own, and crashed when it changed too soon.
    @Test func framesFollowEachOtherWithoutWaiting() async throws {
        let picture = try await picture
        let layer = CAMetalLayer()
        layer.device = picture.device
        layer.pixelFormat = CityRenderer.pixelFormat
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 320, height: 200)
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 0.3, pitch: 0.6)
        let before = picture.framesDrawn
        var asked = 0
        let deadline = ContinuousClock.now + .seconds(30)
        while asked < 150 {
            guard ContinuousClock.now < deadline else { break }
            guard picture.isReady, let drawable = layer.nextDrawable() else {
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            asked += 1
            snapshot.tiles = (0..<(asked * 7 % 60)).map { index -> StageTile in
                let place = CGPoint(x: CGFloat(index % 10) * 130, y: CGFloat(index / 10) * 90)
                let frame = CGRect(origin: place, size: CGSize(width: 100 + CGFloat(asked % 5), height: 52))
                return StageTile(id: "m\(index)", shape: index % 2 == 0 ? .rectangle : .send, frame: frame, color: StageColor(1, 0.7, 0.2, 1), height: CGFloat(asked))
            }
            snapshot.particles = (0..<(asked * 40)).map { index -> StageParticle in
                StageParticle(position: CGPoint(x: CGFloat(index + asked), y: CGFloat(index % 300)), color: StageColor(1, 1, 1, 1), size: 3, style: .message)
            }
            try picture.draw(snapshot, on: drawable, size: CGSize(width: 160, height: 100), pixelScale: 2)
        }
        while picture.framesDrawn < before + asked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asked == 150 && picture.framesDrawn == before + asked)
    }

    // MARK: Pictures

    @Test func theCityIsDrawn() async throws {
        let (canvas, session) = try await running(PipelineSpec.demo)
        defer { session.stop() }
        // Small unless they're to be looked at, so the test is quick.
        let size = Self.pictures == nil ? CGSize(width: 560, height: 344) : CGSize(width: 1400, height: 860)
        for name in ["orders", "warehouse"] {
            canvas.show(MeepAddress(host: "sim", pipeline: name), animated: false)
            canvas.take(.map, animated: false)
            let level = try await picture.image(of: settle(canvas, size: size, seconds: 1.5), size: size)
            save(level, as: "city-\(name)-map")
            canvas.take(ViewAttitude(tilt: .held(0.9)), animated: false)
            var last = try await settle(canvas, size: size, seconds: 0.1)
            for (index, _) in last.tiles.enumerated() { last.raise(index, to: Theme.standard.city.height(queued: [0, 5, 100, 3000, 100_000][index % 5])) }
            let tilted = try await picture.image(of: last, size: size)
            save(tilted, as: "city-\(name)-tilted")
            if name == "orders", Self.pictures != nil {
                (last.camera.pitch, last.starOpacity, last.starTravel) = (76 * .pi / 180, 1, 3.3)
                save(try await picture.image(of: last, size: size), as: "city-\(name)-low")
            }
            let image = try pixels(tilted)
            #expect(await Task.detached { image.middle { $0.max()! > 180 } }.value != nil, "outlines are drawn")
        }
        try await drawTangle(size: size)
        canvas.show(nil, animated: false)
        canvas.take(ViewAttitude(tilt: .held(0.7)), animated: false)
        save(try await picture.image(of: settle(canvas, size: size, seconds: 1.5), size: size), as: "city-mesh-tilted")
    }

    /// Copies, casings and dashed wires, with one tile a ghost, one hovered over, one selected and one failing.
    private func drawTangle(size: CGSize) async throws {
        let (canvas, session) = try await running([.tangled])
        defer { session.stop() }
        canvas.show(MeepAddress(host: "sim", pipeline: "tangled"), animated: false)
        var tangle = try await settle(canvas, size: size, seconds: 1.5)
        guard tangle.tiles.count > 4 else { return }
        (tangle.tiles[0].isGhost, tangle.tiles[0].height) = (true, 0)
        tangle.tiles[1].isHovered = true
        tangle.tiles[2].isSelected = true
        tangle.tiles[3].flash = 1
        tangle.camera.pitch = 0.6
        save(try await picture.image(of: tangle, size: size), as: "city-tangled-tilted")
    }

    // MARK: Text and storeys

    /// Text is where the stage says it's seen, which is where the pointer finds it: turned to face the camera about what it's
    /// a label of.
    @Test(arguments: [(0.0, 0.0), (0.8, 0.0), (1.1, 0.7), (0.6, 3.0)])
    func textIsWhereTheStagePutsIt(pitch: Double, heading: Double) async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: CGPoint(x: 5000, y: -3000), scale: 1.2, pitch: pitch, heading: heading)
        let anchor = CGPoint(x: 5060, y: -3050), font = StageFont(size: 40, weight: .semibold), string = "HHHH"
        let origin = CGPoint(x: anchor.x + 10, y: anchor.y + 60)
        snapshot.texts = [StageText(string, at: origin, of: anchor, font: font, color: StageColor(1, 1, 1, 1))]
        // Capitals fill about 0.7 of a font's size above its baseline.
        let width = TextShaper.shared.width(of: string, font: font)
        let label = CGRect(x: origin.x, y: origin.y - 28, width: width, height: 28)
        let area = Sight(snapshot.camera, in: size).area(ofLabel: label, of: anchor)
        for renderer in ["city", "map"] where renderer == "city" || pitch == 0 {
            let image = try pixels(renderer == "city" ? await picture.image(of: snapshot, size: size, pixelScale: 1)
                : #require(StageRenderer()?.image(of: snapshot, size: size, pixelScale: 1)))
            let found = try #require(await Task.detached { image.middle { $0.min()! > 170 } }.value)
            #expect(abs(found.x - area.midX) < 4 && abs(found.y - area.midY) < 3, "\(renderer): \(found) for \(area)")
        }
    }

    /// Letters met for the first time are drawn too, though the atlas's copy was made before them.
    @Test func newLettersAreDrawn() async throws {
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 2)
        for string in ["Æ", "Þ", "ß"] {
            snapshot.texts = [StageText(string, at: CGPoint(x: -20, y: 20), font: StageFont(size: 60, weight: .medium), color: StageColor(1, 1, 1, 1))]
            let image = try pixels(await picture.image(of: snapshot, size: size, pixelScale: 1))
            #expect(await Task.detached { image.count { $0.min()! > 170 } }.value > 300, "\(string)")
        }
    }

    @Test func aNewStoreysLineGlows() async throws {
        let look = Theme.standard.city, color = StageColor(0.2, 0.8, 0.4, 1)
        var snapshot = StageSnapshot()
        snapshot.camera = Camera(center: .zero, scale: 3, pitch: 1.1)
        var tile = StageTile(id: "m1", shape: .rectangle, frame: CGRect(x: -54, y: -26, width: 108, height: 52), color: color, height: look.baseHeight + 3.4 * look.storey)
        // Halfway along the near wall, at a line and between two.
        func wall(_ storeys: Double, in image: PictureBytes) -> Int {
            let place = snapshot.camera.viewPoint(CGPoint(x: 0, y: 26), height: look.baseHeight + storeys * look.storey, in: size)
            return (-2...2).map { Int(image.at(Int(place.x), Int(place.y) + $0)[1]) }.max()!
        }
        var brightness: [[Int]] = []
        for glow in [0, 0.5, 1] as [Float] {
            tile.storeyGlow = [0, 0, 0, glow]
            snapshot.tiles = [tile]
            let image = try await picture.image(of: snapshot, size: size, pixelScale: 1)
            save(image, as: "city-glow-\(Int(glow * 100))")
            let drawn = try pixels(image)
            brightness.append([3, 2.5, 2].map { wall($0, in: drawn) })
        }
        #expect(brightness[1][0] > brightness[0][0] + 10 && brightness[2][0] > brightness[1][0] + 10, "the line, as its glow does: \(brightness)")
        #expect(brightness[2][2] - brightness[0][2] < 10, "and not the others: \(brightness)")
    }

    // MARK: Helpers

    private func running(_ pipelines: [PipelineSpec]) async throws -> (ContinuumStage, HostSession) {
        let continuum = Continuum()
        let host = continuum.add(host: "sim", kind: .simulated)
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: pipelines)
        let session = HostSession(host: host, settings: .init(leastDetail: .full, replanEvery: .milliseconds(50), rateScale: 0.2)) { link }
        session.start()
        while host.pipelines.first?.links.first?.isCounted != true { try await Task.sleep(for: .milliseconds(10)) }
        return (ContinuumStage(continuum: continuum), session)
    }

    @discardableResult
    private func settle(_ canvas: ContinuumStage, size: CGSize? = nil, seconds: Double, each: (StageSnapshot) throws -> Void = { _ in }) async throws -> StageSnapshot {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        var last = StageSnapshot()
        repeat {
            last = canvas.frame(at: ProcessInfo.processInfo.systemUptime, viewSize: size ?? self.size)
            try each(last)
            try await Task.sleep(for: .milliseconds(16))
        } while ProcessInfo.processInfo.systemUptime < end
        return last
    }

    private func isNear(_ pixel: [UInt8], _ other: [UInt8], within: Int) -> Bool { zip(pixel, other).allSatisfy { abs(Int($0) - Int($1)) <= within } }

    private func isNear(_ pixel: [UInt8], _ color: StageColor, within: Int) -> Bool {
        isNear(pixel, (0..<3).map { UInt8((color[$0] * 255).rounded()) }, within: within)
    }

    private func pixels(_ image: CGImage) throws -> PictureBytes { try #require(PictureBytes(image)) }

    private func save(_ image: CGImage, as name: String) {
        guard let folder = Self.pictures else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}

extension StageSnapshot {
    /// Makes a tile as tall as a queue would, with what's on its roof or falling from it.
    fileprivate mutating func raise(_ index: Int, to height: CGFloat) {
        let (rise, own) = (height - tiles[index].height, tiles[index].id + ".")
        tiles[index].height = height
        // Another pipeline's tile may have the same key.
        let near = tiles[index].frame.insetBy(dx: -40, dy: -60)
        for index in overParticles.indices where overParticles[index].owner.hasPrefix(own) && overParticles[index].height > 0 && near.contains(overParticles[index].position) {
            overParticles[index].height += rise
        }
        for index in overStreams.indices where overStreams[index].path.id.hasPrefix(own) && near.contains(overStreams[index].path.points[0]) {
            if overStreams[index].path.startHeight > 0 { overStreams[index].path.startHeight += rise }
            if overStreams[index].path.endHeight > 0 { overStreams[index].path.endHeight += rise }
        }
    }
}

/// A picture's pixels, as red, green and blue.
struct PictureBytes: Sendable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
    }

    func at(_ x: Int, _ y: Int) -> [UInt8] { Array(bytes[((y * width + x) * 4)..<((y * width + x) * 4 + 3)]) }

    /// How many pixels pass `test`.
    func count(where test: ([UInt8]) -> Bool) -> Int {
        (0..<height).reduce(0) { sum, row in sum + (0..<width).reduce(0) { test(at($1, row)) ? $0 + 1 : $0 } }
    }

    /// The middle of the pixels that pass `test`, or nil if none do.
    func middle(where test: ([UInt8]) -> Bool) -> CGPoint? {
        var (x, y, count) = (0, 0, 0)
        for row in 0..<height {
            for column in 0..<width where test(at(column, row)) { (x, y, count) = (x + column, y + row, count + 1) }
        }
        return count > 0 ? CGPoint(x: Double(x) / Double(count) + 0.5, y: Double(y) / Double(count) + 0.5) : nil
    }
}
