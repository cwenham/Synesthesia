import CoreGraphics
import Foundation
import Metal
import QuartzCore
import RealityKit
import Stage
import Synchronization

/// Draws ``StageSnapshot``s as a city, with RealityKit: into the textures of a view that's drawing, or into images. The same
/// renderer serves both, and the Mac and the iPad; the platform supplies the drawable, as it does for the Metal
/// `StageRenderer`.
///
/// It draws with `RealityRenderer` rather than showing a `RealityView`, which changes the theme's colours by mapping their
/// tones, with no way to stop it on macOS 15, and goes on drawing while it's out of sight.
@MainActor
public final class CityRenderer {
    public nonisolated static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    public let stage: RealityStage
    public let device: MTLDevice
    private let renderer: RealityRenderer
    private let queue: MTLCommandQueue
    /// Says when a frame has been drawn, for whoever presents it to wait for on the GPU.
    private let drawn: MTLEvent
    private var frame: UInt64 = 0
    private let progress = Progress()

    /// How many frames have got how far, counted on whichever thread RealityKit says so.
    private final class Progress: Sendable {
        /// Handed to the GPU: RealityKit's done with the scene.
        let encoded = Atomic<UInt64>(0)
        /// Drawn whole.
        let drawn = Atomic<UInt64>(0)
    }
    private enum Point { case encoded, drawn }

    /// Compiles what it draws with, off the main thread, which takes a second or so.
    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) async throws {
        guard let device, let queue = device.makeCommandQueue(), let drawn = device.makeEvent() else { throw RealityStageError.noGPU }
        self.device = device
        self.queue = queue
        self.drawn = drawn
        stage = try await RealityStage(device: device)
        renderer = try RealityRenderer()
        renderer.entities.append(stage.root)
        renderer.activeCamera = stage.camera
        // Colours come out as the theme has them, as they do from the Metal stage.
        renderer.cameraSettings.isToneMappingEnabled = false
        renderer.cameraSettings.antialiasing = .multisample4X
    }

    /// How many frames have been drawn whole.
    public var framesDrawn: Int { Int(progress.drawn.load(ordering: .acquiring)) }

    /// Whether another frame can be drawn now. Not while RealityKit is still encoding the last, which it does on a thread of its
    /// own, reading the scene as it goes: changing the scene under it crashes. Nor while the GPU has as many to draw as are
    /// worth having under way, since another would only be late.
    public var isReady: Bool { isEncoded && frame - progress.drawn.load(ordering: .acquiring) < 2 }
    private var isEncoded: Bool { progress.encoded.load(ordering: .acquiring) == frame }

    /// Draws `snapshot` on `drawable` and presents it, for a view of `size` points with `pixelScale` pixels to a point. Only
    /// when it ``isReady``.
    public func draw(_ snapshot: StageSnapshot, on drawable: CAMetalDrawable, size: CGSize, pixelScale: CGFloat) throws {
        guard let commands = queue.makeCommandBuffer() else { throw RealityStageError.noMemory }
        try draw(snapshot, into: drawable.texture, size: size, pixelScale: pixelScale, before: commands)
        commands.present(drawable)
        commands.commit()
    }

    /// Draws `snapshot` into `texture`, only when it ``isReady``. What's in `commands` after this waits for it on the GPU.
    package func draw(_ snapshot: StageSnapshot, into texture: MTLTexture, size: CGSize, pixelScale: CGFloat, before commands: MTLCommandBuffer) throws {
        precondition(isEncoded, "the scene's still being read")
        try stage.show(snapshot, size: size, pixelScale: pixelScale)
        // The sky, where the ground has faded into it.
        let background = snapshot.background
        renderer.cameraSettings.colorBackground = .color(CGColor(srgbRed: CGFloat(background.x), green: CGFloat(background.y), blue: CGFloat(background.z), alpha: 1))
        try renderer.updateAndRender(
            deltaTime: 1.0 / 60, cameraOutput: RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture)),
            whenScheduled: Self.counting(progress, .encoded), onComplete: Self.counting(progress, .drawn), actionsAfterRender: [.signal(drawn, value: frame + 1)]
        )
        frame += 1
        commands.encodeWaitForEvent(drawn, value: frame)
    }

    /// What `snapshot` looks like in a view of `size` points. It waits without holding up the main thread, which RealityKit
    /// needs to finish on.
    public func image(of snapshot: StageSnapshot, size: CGSize, pixelScale: CGFloat = 2) async throws -> CGImage {
        let (width, height) = (Int(size.width * pixelScale), Int(size.height * pixelScale)), row = width * 4
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor),
              let readback = device.makeBuffer(length: row * height, options: .storageModeShared) else { throw RealityStageError.noMemory }
        // What a frame changes in the scene may only show in the next.
        for isLast in [false, true] {
            // A view may be drawing with it too.
            while !isEncoded { try await Task.sleep(for: .milliseconds(1)) }
            guard let commands = queue.makeCommandBuffer() else { throw RealityStageError.noMemory }
            try draw(snapshot, into: target, size: size, pixelScale: pixelScale, before: commands)
            if isLast, let blit = commands.makeBlitCommandEncoder() {
                blit.copy(
                    from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                    to: readback, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * height
                )
                blit.endEncoding()
            }
            await withCheckedContinuation { continuation in
                commands.addCompletedHandler(Self.resuming(continuation))
                commands.commit()
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes: readback.contents(), count: row * height) as CFData), let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else { throw RealityStageError.notDrawn }
        return image
    }

    // Called on threads of RealityKit's and Metal's own, which closures made on the main actor would trap on.

    private nonisolated static func counting(_ progress: Progress, _ point: Point) -> @Sendable (RealityRenderer) -> Void {
        { _ in
            switch point {
            case .encoded: progress.encoded.add(1, ordering: .releasing)
            case .drawn: progress.drawn.add(1, ordering: .releasing)
            }
        }
    }

    private nonisolated static func resuming(_ continuation: CheckedContinuation<Void, Never>) -> @Sendable (any MTLCommandBuffer) -> Void {
        { _ in continuation.resume() }
    }
}
