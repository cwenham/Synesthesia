import Metal
import MetalStage
import RealityKit
import Stage

/// The glyphs text is drawn from, in a texture RealityKit's materials can read: a copy of the ``GlyphAtlas``, made again on the GPU
/// when a glyph is drawn for the first time.
@MainActor
final class AtlasCopy {
    let resource: TextureResource
    private let atlas: GlyphAtlas
    private let copy: LowLevelTexture
    /// How many glyphs the copy has.
    private var copied = 0

    init(device: MTLDevice) throws {
        guard let atlas = GlyphAtlas.shared(on: device) else { throw RealityStageError.noMemory }
        self.atlas = atlas
        copy = try LowLevelTexture(descriptor: .init(
            pixelFormat: atlas.texture.pixelFormat, width: GlyphAtlas.side, height: GlyphAtlas.side, textureUsage: [.shaderRead, .shaderWrite]
        ))
        resource = try TextureResource(from: copy)
    }

    func glyphs(of texts: [StageText]) -> [GlyphInstance] { atlas.glyphs(of: texts) }

    /// Brings the copy up to date with the glyphs drawn since the last.
    func update(using commands: MTLCommandBuffer) throws {
        guard atlas.drawn != copied else { return }
        let target = copy.replace(using: commands)
        guard let blit = commands.makeBlitCommandEncoder() else { throw RealityStageError.noMemory }
        blit.copy(from: atlas.texture, to: target)
        blit.endEncoding()
        copied = atlas.drawn
    }
}
