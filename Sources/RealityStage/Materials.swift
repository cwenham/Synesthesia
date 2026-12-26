import Metal
import RealityKit
import Stage

/// The stage's materials. Each takes RealityKit a good part of a second to make, so they're made once.
@MainActor
struct Materials {
    private(set) var tile: CustomMaterial
    private(set) var ghost: CustomMaterial
    private(set) var plate: CustomMaterial
    private(set) var wire: CustomMaterial
    private(set) var particle: CustomMaterial
    private(set) var glyph: CustomMaterial
    private(set) var ground: CustomMaterial

    /// `atlas` holds the glyphs that text is drawn from.
    init(device: MTLDevice, atlas: TextureResource) throws {
        let library = try device.makeLibrary(source: surfaceShaderSource, options: nil)
        func material(_ name: String, _ lighting: CustomMaterial.LightingModel, isFlat: Bool = false) throws -> CustomMaterial {
            var material = try CustomMaterial(surfaceShader: .init(named: name, in: library), lightingModel: lighting)
            if isFlat {
                // What lies on the ground is layered by the order it's drawn in, and only hidden by what stands in front.
                material.blending = .transparent(opacity: 1.0)
                material.writesDepth = false
            }
            return material
        }
        tile = try material("tile_surface", .lit)
        ghost = try material("ghost_surface", .unlit, isFlat: true)
        plate = try material("plate_surface", .lit, isFlat: true)
        wire = try material("wire_surface", .unlit, isFlat: true)
        particle = try material("particle_surface", .unlit, isFlat: true)
        glyph = try material("glyph_surface", .unlit, isFlat: true)
        glyph.custom.texture = .init(atlas)
        ground = try material("ground_surface", .lit)
        // Nothing's under it, so it needn't hide anything: a particle facing the view would lose its lower half in it.
        ground.writesDepth = false
    }

    /// Gives the surfaces what they take from a theme.
    mutating func adopt(_ theme: Theme) {
        let everywhere = 1 - theme.city.light.strength
        let (land, error) = (theme.city.ground.color, theme.colors.error)
        tile.custom.value = [everywhere, error.x, error.y, error.z]
        plate.custom.value = [everywhere, 0, 0, 0]
        particle.custom.value = [everywhere, land.x, land.y, land.z]
        glyph.custom.value = [everywhere, land.x, land.y, land.z]
        ground.custom.value = [everywhere, land.x, land.y, land.z]
    }
}

/// The kernels that write the meshes.
@MainActor
struct Kernels {
    let tiles: MTLComputePipelineState
    let plates: MTLComputePipelineState
    let wires: MTLComputePipelineState
    let particles: MTLComputePipelineState
    let streams: MTLComputePipelineState
    let glyphs: MTLComputePipelineState

    init(device: MTLDevice) throws {
        let library = try device.makeLibrary(source: kernelSource, options: nil)
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw RealityStageError.noGPU }
            return try device.makeComputePipelineState(function: function)
        }
        tiles = try kernel("place_tiles")
        plates = try kernel("place_plates")
        wires = try kernel("place_wires")
        particles = try kernel("place_particles")
        streams = try kernel("place_streams")
        glyphs = try kernel("place_glyphs")
    }

    /// The pattern ``tiles`` follows for tiles shaped as `prism` is.
    func pattern(for prism: Prism) throws -> Pattern {
        guard let vertices = tiles.device.makeBuffer(bytes: prism.vertices, length: prism.vertices.count * MemoryLayout<Prism.Vertex>.stride, options: .storageModeShared) else { throw RealityStageError.noMemory }
        return Pattern(vertices: prism.vertices.count, indices: prism.indices, buffers: [vertices])
    }
}
