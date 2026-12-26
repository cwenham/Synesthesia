import CoreGraphics
import Foundation
import Metal
import MetalStage
import RealityKit
import Stage
import simd

/// The ground, as the kernel reads it: a square round the middle of the view as far as the camera sees, with the theme's grid of
/// dots, and the haze over it, which it fades into far off.
struct GroundRecord: Record {
    var color: SIMD4<Float>
    var grid: SIMD4<Float>
    /// The middle of the view, and how far that is into a patch of the grid it's worked out from, where numbers stay fine.
    var center: SIMD2<Float>
    var into: SIMD2<Float>
    var spacing: Float
    /// In pixels.
    var dotRadius: Float
    /// Where it starts to fade and where it's gone, and how far it's drawn, in multiples of the camera's distance.
    var fadeFrom: Float
    var fadeTo: Float

    init(_ camera: Camera, theme: Theme, pixelScale: CGFloat) {
        let look = theme.city.ground
        (color, grid) = (look.color, look.grid)
        center = SIMD2(camera.center)
        // The grid's the same again after any number of its coarsest cells.
        let patch = look.gridSpacing * 3125
        func into(_ place: CGFloat) -> Float { Float((place - (place / patch).rounded(.down) * patch) / look.gridSpacing) }
        self.into = SIMD2(into(camera.center.x), into(camera.center.y))
        spacing = Float(look.gridSpacing)
        dotRadius = Float(theme.canvas.gridDotRadius * pixelScale)
        (fadeFrom, fadeTo) = (Float(look.fadeFrom), Float(look.fadeTo))
    }
}

/// The starfield as the kernel reads it. The city travels through it as the flat canvas does: stars come up from far off, pass
/// overhead and go behind, so in the sky they make a dome of particles round the camera.
struct Sky: RecordList {
    struct Record: BitwiseCopyable {
        var color: SIMD4<Float>
        var tint: SIMD4<Float>
        /// Star lifetimes travelled, which repeat every 100, as the Metal stage's do.
        var travel: Float
        /// A star's radius when nearest, in points.
        var size: Float
        var brightness: Float
        var stars: UInt32
        /// Where the ground they're beyond fades, in multiples of the camera's distance.
        var fadeFrom: Float
        var fadeTo: Float
        var padding: SIMD2<Float> = .zero
    }

    private var record: Record?

    init() {}

    mutating func show(_ snapshot: StageSnapshot) {
        let field = snapshot.theme.starfield, ground = snapshot.theme.city.ground
        guard snapshot.starOpacity > 0, field.density > 0 else { return }
        record = Record(
            color: field.color, tint: field.tint, travel: Float(snapshot.starTravel.truncatingRemainder(dividingBy: 100)), size: field.starSize,
            brightness: field.brightness * min(snapshot.starOpacity, 1), stars: UInt32(min(field.density, 1) * Self.most),
            fadeFrom: Float(ground.fadeFrom), fadeTo: Float(ground.fadeTo)
        )
    }

    /// How many there are all round, at the most, for about as many in a view of the sky as the flat view has.
    private static let most: Float = 12_000

    var recordCount: Int { record == nil ? 0 : 1 }
    var copies: Int { Int(record?.stars ?? 0) }
    mutating func empty() { record = nil }
    func isSame(as other: Sky) -> Bool { [record].compactMap(\.self).hasSameBytes(as: [other.record].compactMap(\.self)) }
    func buffers(from pool: BufferPool, until commands: MTLCommandBuffer) -> [MTLBuffer] {
        [pool.buffer(of: [record].compactMap(\.self), until: commands)].compactMap(\.self)
    }
}

extension Camera {
    /// Whether any of the view is of something more than `multiple` times as far off as its middle: the sky, or ground near it.
    func sees(past multiple: CGFloat, in size: CGSize) -> Bool {
        let up = fieldOfView / 2, highest = pitch + up
        guard highest < .pi / 2 else { return true }
        let depth = cos(pitch) / cos(highest) * cos(up), across = depth * tan(up) * size.width / max(size.height, 1)
        return hypot(depth / cos(up), across) > multiple
    }
}

extension BoundingBox {
    /// Round the middle of the view, out to `reach`.
    init(around center: CGPoint, reach: Float, height: Float) {
        self.init(min: SIMD3(Float(center.x) - reach, -height, Float(center.y) - reach), max: SIMD3(Float(center.x) + reach, height, Float(center.y) + reach))
    }
}
