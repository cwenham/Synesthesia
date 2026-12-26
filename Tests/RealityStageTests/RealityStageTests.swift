import ContinuumKit
import CoreGraphics
import Foundation
import ImageIO
import MeepClient
import Metal
import MetalStage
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
    private static let shared = Result { try RealityPicture(try RealityStage()) }
    private var picture: RealityPicture { get throws { try Self.shared.get() } }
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
        #expect(isNear(image.at(550, 320), fill, within: 3), "\(image.at(550, 320))")
        #expect(isNear(image.at(20, 20), snapshot.background, within: 3), "\(image.at(20, 20))")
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
        let stage = try picture.stage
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
        #expect(try work { $0.camera.center.x = 60 } == .init(), "panning moves the whole stage")
        #expect(try work { $0.camera.scale = 2 }.rebuilt == 0)
        #expect(try work { $0.tiles += $0.tiles + $0.tiles }.rebuilt == 1)
    }

    @Test func aRunningPipelineIsNeverRebuilt() async throws {
        let (canvas, session) = try await running(PipelineSpec.demo)
        defer { session.stop() }
        let stage = try picture.stage
        canvas.show(MeepAddress(host: "sim", pipeline: "orders"), animated: false)
        try await settle(canvas, seconds: 1.5) { try stage.show($0, size: size, pixelScale: 1) }
        let before = stage.work
        try await settle(canvas, seconds: 1) { try stage.show($0, size: size, pixelScale: 1) }
        #expect(stage.work.rebuilt == before.rebuilt)
    }

    // MARK: Pictures

    @Test func theCityIsDrawn() async throws {
        let (canvas, session) = try await running(PipelineSpec.demo)
        defer { session.stop() }
        let size = CGSize(width: 1400, height: 860)
        for name in ["orders", "warehouse"] {
            canvas.show(MeepAddress(host: "sim", pipeline: name), animated: false)
            var last = try await settle(canvas, size: size, seconds: 1.5)
            let level = try await picture.image(of: last, size: size)
            save(level, as: "city-\(name)-map")
            for (index, _) in last.tiles.enumerated() { last.tiles[index].height = Theme.standard.city.height(queued: [0, 5, 100, 3000, 100_000][index % 5]) }
            last.camera.pitch = 0.9
            let tilted = try await picture.image(of: last, size: size)
            save(tilted, as: "city-\(name)-tilted")
            let image = try pixels(tilted)
            #expect(await Task.detached { image.middle { $0.max()! > 180 } }.value != nil, "outlines are drawn")
        }
        try await drawTangle(size: size)
        canvas.show(nil, animated: false)
        var mesh = try await settle(canvas, size: size, seconds: 1.5)
        mesh.camera.pitch = 0.7
        save(try await picture.image(of: mesh, size: size), as: "city-mesh-tilted")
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
        guard let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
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

    /// The middle of the pixels that pass `test`, or nil if none do.
    func middle(where test: ([UInt8]) -> Bool) -> CGPoint? {
        var (x, y, count) = (0, 0, 0)
        for row in 0..<height {
            for column in 0..<width where test(at(column, row)) { (x, y, count) = (x + column, y + row, count + 1) }
        }
        return count > 0 ? CGPoint(x: Double(x) / Double(count) + 0.5, y: Double(y) / Double(count) + 0.5) : nil
    }
}
