import CoreGraphics
import Foundation
import Metal
import RealityKit
import Stage

/// Draws a ``RealityStage`` into images without a window, for tests and for pictures of the view. A stage can only be in one
/// scene, so it needs one that no window shows.
@MainActor
public final class RealityPicture {
    public let stage: RealityStage
    private let renderer: RealityRenderer
    private let device: MTLDevice
    private let queue: MTLCommandQueue

    public init(_ stage: RealityStage, device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RealityStageError.noGPU }
        self.stage = stage
        self.device = device
        self.queue = queue
        renderer = try RealityRenderer()
        renderer.entities.append(stage.root)
        renderer.activeCamera = stage.camera
        // Colours come out as the theme has them, as they do from the Metal stage.
        renderer.cameraSettings.isToneMappingEnabled = false
        renderer.cameraSettings.antialiasing = .multisample4X
    }

    /// What `snapshot` looks like in a view of `size` points. It waits without holding up the main thread, which RealityKit
    /// needs to finish on.
    public func image(of snapshot: StageSnapshot, size: CGSize, pixelScale: CGFloat = 2) async throws -> CGImage {
        let (width, height) = (Int(size.width * pixelScale), Int(size.height * pixelScale))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor) else { throw RealityStageError.noMemory }
        let background = snapshot.theme.city.ground.color
        renderer.cameraSettings.colorBackground = .color(CGColor(srgbRed: CGFloat(background.x), green: CGFloat(background.y), blue: CGFloat(background.z), alpha: 1))
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: target))
        // What a frame changes in the scene may only show in the next.
        for _ in 0..<2 {
            try stage.show(snapshot, size: size, pixelScale: pixelScale)
            try await draw(into: output)
        }
        return try await read(target)
    }

    private func draw(into output: RealityRenderer.CameraOutput) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            do {
                try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: Self.resuming(continuation))
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// RealityKit may call this on a thread of its own, which a closure made on the main actor would trap on.
    private nonisolated static func resuming(_ continuation: CheckedContinuation<Void, Error>) -> @Sendable (RealityRenderer) -> Void {
        { _ in continuation.resume() }
    }

    private nonisolated static func resuming(_ continuation: CheckedContinuation<Void, Never>) -> @Sendable (any MTLCommandBuffer) -> Void {
        { _ in continuation.resume() }
    }

    private func read(_ texture: MTLTexture) async throws -> CGImage {
        let row = texture.width * 4, length = row * texture.height
        guard let readback = device.makeBuffer(length: length, options: .storageModeShared), let commands = queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { throw RealityStageError.noMemory }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
            to: readback, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: length
        )
        blit.endEncoding()
        await withCheckedContinuation { continuation in
            commands.addCompletedHandler(Self.resuming(continuation))
            commands.commit()
        }
        guard let provider = CGDataProvider(data: Data(bytes: readback.contents(), count: length) as CFData), let image = CGImage(
            width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else { throw RealityStageError.notDrawn }
        return image
    }
}
