import Metal
import RealityKit
import Stage

/// The stage's materials. Each can take RealityKit a good part of a second to compile, so they're made once.
@MainActor
struct Materials {
    private(set) var tile: CustomMaterial
    private(set) var ghost: CustomMaterial
    private(set) var plate: CustomMaterial
    private(set) var wire: CustomMaterial
    private(set) var particle: CustomMaterial
    private(set) var glyph: CustomMaterial
    private(set) var ground: CustomMaterial
    private(set) var haze: CustomMaterial
    private(set) var star: CustomMaterial

    /// Compiles them off the main thread, one after another: asked for several at once, RealityKit now and then fails to load
    /// one, or crashes. `atlas` holds the glyphs that text is drawn from.
    init(device: MTLDevice, atlas: TextureResource) async throws {
        let library = try await device.makeLibrary(source: surfaceShaderSource, options: nil)
        tile = CustomMaterial(program: try await Self.program("tile_surface", .lit, in: library))
        ghost = Self.flat(try await Self.program("ghost_surface", .unlit, isFlat: true, in: library))
        plate = Self.flat(try await Self.program("plate_surface", .lit, isFlat: true, in: library))
        wire = Self.flat(try await Self.program("wire_surface", .unlit, isFlat: true, in: library))
        particle = Self.flat(try await Self.program("particle_surface", .unlit, isFlat: true, in: library))
        glyph = Self.flat(try await Self.program("glyph_surface", .unlit, isFlat: true, in: library))
        glyph.custom.texture = .init(atlas)
        // Nothing's under it, so it needn't hide anything: a particle facing the view would lose its lower half in it.
        ground = Self.flat(try await Self.program("ground_surface", .lit, isFlat: true, in: library))
        haze = Self.flat(try await Self.program("haze_surface", .unlit, isFlat: true, in: library))
        star = Self.flat(try await Self.program("star_surface", .unlit, isFlat: true, in: library))
    }

    private nonisolated static func program(
        _ name: String, _ lighting: CustomMaterial.LightingModel, isFlat: Bool = false, in library: MTLLibrary
    ) async throws -> CustomMaterial.Program {
        var descriptor = CustomMaterial.Program.Descriptor()
        descriptor.lightingModel = lighting
        if isFlat { descriptor.blendMode = .alpha }
        return try await CustomMaterial.Program(surfaceShader: .init(named: name, in: library), descriptor: descriptor)
    }

    /// What lies on the ground is layered by the order it's drawn in, and only hidden by what stands in front.
    private static func flat(_ program: CustomMaterial.Program) -> CustomMaterial {
        var material = CustomMaterial(program: program)
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        return material
    }

    /// Gives the surfaces what they take from a theme.
    mutating func adopt(_ theme: Theme) {
        let everywhere = 1 - theme.city.light.strength
        let (land, error) = (theme.city.ground.color, theme.colors.error)
        tile.custom.value = [everywhere, error.x, error.y, error.z]
        plate.custom.value = [everywhere, 0, 0, 0]
        particle.custom.value = [everywhere, land.x, land.y, land.z]
        glyph.custom.value = [everywhere, land.x, land.y, land.z]
        ground.custom.value = [everywhere, 0, 0, 0]
        let sky = theme.canvas.background
        haze.custom.value = [0, sky.x, sky.y, sky.z]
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
    let ground: MTLComputePipelineState
    let stars: MTLComputePipelineState

    init(device: MTLDevice) async throws {
        let library = try await device.makeLibrary(source: kernelSource, options: nil)
        func kernel(_ name: String) async throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw RealityStageError.noGPU }
            return try await device.makeComputePipelineState(function: function)
        }
        tiles = try await kernel("place_tiles")
        plates = try await kernel("place_plates")
        wires = try await kernel("place_wires")
        particles = try await kernel("place_particles")
        streams = try await kernel("place_streams")
        glyphs = try await kernel("place_glyphs")
        ground = try await kernel("place_ground")
        stars = try await kernel("place_stars")
    }

    /// The pattern ``tiles`` follows for tiles shaped as `prism` is.
    func pattern(for prism: Prism) throws -> Pattern {
        guard let vertices = tiles.device.makeBuffer(bytes: prism.vertices, length: prism.vertices.count * MemoryLayout<Prism.Vertex>.stride, options: .storageModeShared) else { throw RealityStageError.noMemory }
        return Pattern(vertices: prism.vertices.count, indices: prism.indices, buffers: [vertices])
    }
}
