import ContinuumKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import Metal
import MetalStage
import RealityStage
import Simulation
import Stage
import Synchronization

/// How long both views take to draw, for docs/Design/realitykit-renderer.md, step 8. Run it on a quiet Mac, released:
///
///     swift run -c release measure [scene…]
///
/// Scenes are `demo`, `mesh`, `worst` and `table`; all of them unless some are named. `MEASURE_SIZE=2560x1400` draws for another
/// size of view, in points at two pixels each, and `MEASURE_SECONDS` for longer than a second and a half each.
///
/// `stage` and `drawing` are the main thread's milliseconds of CPU, so other programs change them little; `held` is how long it
/// was held up by the clock, and `first` the longest of a scene's first few frames. `speed` is how fast macOS lets the processor
/// run: a hot Mac is held back, to a quarter of its speed at worst, and everything takes that much longer. Nothing waits for a
/// display: frames a second are as many as can be drawn, two under way at once, as in a window.
@main
@MainActor
struct Measure {
    static func main() async throws {
        let arguments = Set(CommandLine.arguments.dropFirst())
        let measure = try await Measure()
        print("A view of \(Int(measure.size.width)) × \(Int(measure.size.height)) points on \(measure.city.device.name)")
        // The first few frames compile what the rest use.
        for view in ["Flat", "City"] { try await measure.draw(in: view, for: 3, { _ in Self.worst(in: measure.size) }) { _ in } }
        print(Row.heading)
        for scene in Scene.allCases where arguments.isEmpty || arguments.contains(scene.rawValue) { try await measure.run(scene) }
    }

    enum Scene: String, CaseIterable {
        /// One pipeline of the demo host's, close up, as the app opens: what most people see.
        case demo
        /// Ten hosts with 400 pipelines, 10,400 modules between them, from near to far.
        case mesh
        /// 10,000 tiles and 50,000 particles all in view, which the Continuum never shows: far pipelines are drawn as one.
        case worst
        /// The modules' table under a pipeline, which shares the main thread with the canvas.
        case table
    }

    private let size: CGSize
    private let seconds: Double
    private let flat: StageRenderer
    private let city: CityRenderer
    private let queue: MTLCommandQueue
    private let targets: (flat: MTLTexture, city: MTLTexture)

    private init() async throws {
        let environment = ProcessInfo.processInfo.environment
        let sides = (environment["MEASURE_SIZE"] ?? "1300x860").split(separator: "x").compactMap { Double($0) }
        size = CGSize(width: sides[0], height: sides[1])
        seconds = environment["MEASURE_SECONDS"].flatMap(Double.init) ?? 1.5
        city = try await CityRenderer()
        flat = StageRenderer(device: city.device)!
        queue = city.device.makeCommandQueue()!
        targets = (Self.target(size, flat.pixelFormat, on: city.device), Self.target(size, CityRenderer.pixelFormat, on: city.device))
    }

    private static func target(_ size: CGSize, _ format: MTLPixelFormat, on device: MTLDevice) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width * 2), height: Int(size.height * 2), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)!
    }

    // MARK: Scenes

    private func run(_ scene: Scene) async throws {
        switch scene {
        case .demo:
            try await following(hosts: 1, copies: 1) { canvas in
                canvas.show(MeepAddress(host: "host0", pipeline: "sensors"), animated: false)
                try await measure("sensors", canvas)
                canvas.show(nil, animated: false)
                try await measure("its host", canvas)
            }
        case .mesh:
            try await following(hosts: 10, copies: 40) { canvas in
                canvas.show(MeepAddress(host: "host3", pipeline: "sensors20"), animated: false)
                try await measure("a pipeline", canvas)
                canvas.show(MeepAddress(host: "host3"), animated: false)
                try await measure("a host", canvas)
                canvas.show(nil, animated: false)
                try await measure("the mesh", canvas)
            }
        case .worst:
            for tilt in [ViewTilt.fromAbove, .low] {
                var snapshot = Self.worst(in: size)
                if case .held(let pitch) = tilt { snapshot.camera.pitch = pitch }
                try await measure("10k tiles", in: "City, \(tilt.title)") { time in Self.moved(snapshot, to: time) }
                if tilt == .fromAbove { try await measure("10k tiles", in: "Flat") { time in Self.moved(snapshot, to: time) } }
            }
        case .table:
            try await following(hosts: 1, copies: 1) { canvas in
                canvas.show(MeepAddress(host: "host0", pipeline: "sensors"), animated: false)
                try await TableMeasure(canvas: canvas, size: size).run()
            }
        }
    }

    /// Runs `body` with a canvas of `hosts` simulated hosts, each with `copies` of the demo's four pipelines, once they're all
    /// followed.
    private func following(hosts: Int, copies: Int, _ body: (ContinuumStage) async throws -> Void) async throws {
        let continuum = Continuum()
        let sessions = (0..<hosts).map { index in
            // Each copy listens at a path of its own, and sends to the next host's.
            let next = "host\((index + 1) % hosts)"
            let pipelines = (0..<copies).flatMap { copy in
                PipelineSpec.demo.map { spec in
                    let modules = spec.modules.map { module in
                        var module = module
                        module.address = module.address?.replacingOccurrences(of: "simulated.simulated", with: "\(next).simulated")
                            .replacingOccurrences(of: "s/", with: "s\(copy)/")
                        if module.peer != nil { module.peer = SimulatedHost.id(for: next) }
                        return module
                    }
                    return PipelineSpec(name: copies == 1 ? spec.name : "\(spec.name)\(copy)", modules: modules)
                }
            }
            let host = continuum.add(host: "host\(index)", kind: .simulated)
            let link = SimulatedHost(name: host.name, latency: .milliseconds(1), pipelines: pipelines)
            return HostSession(host: host) { link }
        }
        for session in sessions { session.start() }
        defer { for session in sessions { session.stop() } }
        while !continuum.hosts.allSatisfy({ $0.pipelines.count == copies * 4 && $0.pipelines.allSatisfy { $0.graph != nil } }) { try await Task.sleep(for: .milliseconds(20)) }
        try await body(ContinuumStage(continuum: continuum))
    }

    /// 10,000 tiles in 50 different sizes and kinds, all in view, with 50,000 particles over them.
    private static func worst(in size: CGSize) -> StageSnapshot {
        var snapshot = StageSnapshot()
        let theme = snapshot.theme
        snapshot.tiles = (0..<10_000).map { index in
            let frame = CGRect(x: CGFloat(index % 125) * 220, y: CGFloat(index / 125) * 190, width: 120 + CGFloat(index % 10) * 6, height: 64)
            let shape = TileShape.allCases[index % TileShape.allCases.count]
            let queued = [0, 0, 3, 40, 2000][index / 7 % 5]
            return StageTile(id: "m\(index)", shape: shape, frame: frame, color: StageColor(0.4, 0.7, 1, 1), height: theme.city.height(queued: Int64(queued)))
        }
        snapshot.particles = (0..<50_000).map { index in
            StageParticle(position: CGPoint(x: CGFloat(index % 500) * 55, y: CGFloat(index / 500) * 152), color: StageColor(1, 0.8, 0.3, 1), size: 4, style: .message)
        }
        snapshot.camera = Camera(center: CGPoint(x: 125 * 110, y: 80 * 95), scale: size.width / (125 * 220))
        return snapshot
    }

    private static func moved(_ snapshot: StageSnapshot, to time: Double) -> StageSnapshot {
        var snapshot = snapshot
        snapshot.time = time
        let along = CGFloat(time.truncatingRemainder(dividingBy: 1)) * 55
        for index in snapshot.particles.indices { snapshot.particles[index].position.x += along }
        return snapshot
    }

    // MARK: Measuring

    private func measure(_ name: String, _ canvas: ContinuumStage) async throws {
        // Followed in the detail the place it's at asks for, and laid out.
        let end = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < end {
            _ = canvas.frame(at: ProcessInfo.processInfo.systemUptime, viewSize: size)
            try await Task.sleep(for: .milliseconds(30))
        }
        for (view, attitude) in [("Flat", ViewAttitude.map), ("City, From Above", ViewAttitude(tilt: .fromAbove)), ("City, Low", ViewAttitude(tilt: .low))] {
            canvas.take(attitude, animated: false)
            try await measure(name, in: view) { time in canvas.frame(at: time, viewSize: size) }
        }
    }

    private func measure(_ name: String, in view: String, _ snapshot: (Double) -> StageSnapshot) async throws {
        var row = Row(scene: name, view: view)
        // The first few make what the rest use, such as letters not drawn before.
        try await draw(in: view, for: seconds / 3, snapshot) { row.first = max(row.first, $0.held) }
        let start = ContinuousClock.now
        try await draw(in: view, for: seconds, snapshot) { row.frames.append($0) }
        row.elapsed = (ContinuousClock.now - start) / .seconds(1)
        row.speed = Self.speedLimit()
        print(row.description)
    }

    /// Draws as many frames as it can for `seconds`, telling `each` what the main thread took over it.
    private func draw(in view: String, for seconds: Double, _ snapshot: (Double) -> StageSnapshot, each: (Frame) -> Void) async throws {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        let underWay = UnderWay()
        while ProcessInfo.processInfo.systemUptime < end {
            let isFlat = view == "Flat"
            if isFlat ? underWay.count.load(ordering: .acquiring) == 2 : !city.isReady {
                try await Task.sleep(for: .microseconds(200))
                continue
            }
            let start = ContinuousClock.now
            let before = Self.cpu()
            let made = snapshot(ProcessInfo.processInfo.systemUptime)
            let between = Self.cpu()
            if isFlat { try drawFlat(made, underWay) } else { try drawCity(made) }
            each(Frame(stage: between - before, drawing: Self.cpu() - between, held: (ContinuousClock.now - start) / .milliseconds(1), snapshot: made))
            await Task.yield()
        }
        // Let what's under way finish, so the next has the GPU to itself.
        try await Task.sleep(for: .milliseconds(150))
    }

    private func drawFlat(_ snapshot: StageSnapshot, _ underWay: UnderWay) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.flat
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let commands = flat.makeCommandBuffer()!
        flat.encode(snapshot, into: commands, pass: pass, size: size, pixelScale: 2)
        underWay.count.add(1, ordering: .relaxed)
        commands.addCompletedHandler(Self.finishing(underWay))
        commands.commit()
    }

    private func drawCity(_ snapshot: StageSnapshot) throws {
        let commands = queue.makeCommandBuffer()!
        try city.draw(snapshot, into: targets.city, size: size, pixelScale: 2, before: commands)
        commands.commit()
    }

    /// The per cent of its full speed the processor is held to, as `pmset -g therm` says.
    static func speedLimit() -> Int? {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyCPUPowerStatus(&status) == kIOReturnSuccess, let values = status?.takeRetainedValue() as? [String: Any] else { return nil }
        return values[kIOPMCPUPowerLimitProcessorSpeedKey] as? Int
    }

    /// Milliseconds of CPU this thread has used.
    static func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

    /// How many frames the GPU has yet to finish.
    private final class UnderWay: Sendable {
        let count = Atomic<Int>(0)
    }

    private nonisolated static func finishing(_ underWay: UnderWay) -> @Sendable (any MTLCommandBuffer) -> Void {
        { _ in underWay.count.subtract(1, ordering: .releasing) }
    }
}

/// What a frame took of the main thread, in milliseconds.
struct Frame {
    /// Of the CPU: making the snapshot, and drawing it.
    var stage: Double
    var drawing: Double
    /// By the clock: with what it waited for as well, such as the window server.
    var held: Double
    var snapshot: StageSnapshot
}

/// What a scene took in one view.
struct Row: CustomStringConvertible {
    var scene: String
    var view: String
    var frames: [Frame] = []
    /// The longest of the first few held up the main thread, in milliseconds.
    var first = 0.0
    var elapsed = 1.0
    var speed: Int?

    static let heading = line(["scene", "view", "speed", "frames/s", "stage", "p95", "drawing", "p95", "held", "p95", "longest", "first", "tiles", "texts", "particles"])

    var description: String {
        func times(_ part: (Frame) -> Double, _ shares: [Double] = [0.5, 0.95]) -> [String] {
            let sorted = frames.map(part).sorted()
            return shares.map { share in sorted.isEmpty ? "–" : String(format: "%.2f", sorted[Int(Double(sorted.count - 1) * share)]) }
        }
        let last = frames.last?.snapshot ?? StageSnapshot()
        return Self.line(
            [scene, view, speed.map { "\($0)%" } ?? "full", String(format: "%.0f", Double(frames.count) / elapsed)] + times(\.stage) + times(\.drawing) + times(\.held, [0.5, 0.95, 1])
                + [String(format: "%.0f", first), "\(last.tiles.count)", "\(last.texts.count)"]
                + ["\(last.particles.count + last.overParticles.count) + \(last.streams.count + last.overStreams.count) streams"]
        )
    }

    private static func line(_ cells: [String]) -> String {
        zip(cells, [11, 16, 5, 8, 7, 7, 7, 7, 7, 7, 7, 6, 6, 6, 10]).map { cell, width in cell.padding(toLength: max(width, cell.count), withPad: " ", startingAt: 0) }.joined(separator: " ")
    }
}
