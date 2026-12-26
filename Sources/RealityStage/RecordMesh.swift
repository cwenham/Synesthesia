import Metal
import RealityKit
import simd

/// How the view sees the ground at its middle, as the kernels read it, for what keeps its size on screen.
struct Placement: Equatable {
    var unitsPerPoint: Float
    var unitsPerPixel: Float
    var verticesPerRecord: UInt32 = 0
    var count: UInt32 = 0
}

/// The vertices and triangles each record of a ``RecordMesh`` becomes.
struct Pattern {
    var vertices: Int
    var indices: [UInt32]
    /// What the kernel reads besides the records: buffers from index 3 on.
    var buffers: [MTLBuffer] = []

    /// A rectangle lying on the ground, facing up.
    @MainActor static let quad = Pattern(vertices: 4, indices: [0, 2, 1, 1, 2, 3])
}

/// One mesh holding many alike things, each made from a small record by a kernel: RealityKit's entities cost too much for
/// there to be one for each tile, and it can't draw instances before macOS 26.
///
/// Everything's written through a command buffer. Writing a `LowLevelMesh` from the CPU does nothing on a Mac whose GPU has
/// its own memory.
@MainActor
final class RecordMesh<Record: Equatable> {
    /// What showing some records took, for tests and for measuring.
    enum Change { case none, placed, rebuilt }

    let entity = Entity()
    private let kernel: MTLComputePipelineState
    private let pattern: Pattern
    var material: any Material {
        didSet { entity.components[ModelComponent.self]?.materials = [material] }
    }
    /// Whether anything it holds keeps its size on screen, so it has to be placed again when the view zooms.
    private let followsZoom: Bool
    private var mesh: LowLevelMesh?
    private var capacity = 0
    private var records: [Record] = []
    private var recordBuffer: MTLBuffer?
    private var placement: Placement?

    init(kernel: MTLComputePipelineState, pattern: Pattern, material: any Material, followsZoom: Bool) {
        self.kernel = kernel
        self.pattern = pattern
        self.material = material
        self.followsZoom = followsZoom
        entity.isEnabled = false
    }

    /// Shows `records`, doing no more than what has changed needs: nothing, writing the vertices again, or making a larger
    /// mesh. `bounds` holds them all, in the mesh's own units.
    func show(_ records: [Record], placement: Placement, bounds: @autoclosure () -> BoundingBox, using commands: MTLCommandBuffer) throws -> Change {
        let changed = records != self.records
        guard changed || (followsZoom && placement != self.placement && !records.isEmpty) else { return .none }
        entity.isEnabled = !records.isEmpty
        self.placement = placement
        if changed {
            self.records = records
            // A buffer of its own each time, since the GPU may still be reading the last one.
            recordBuffer = records.isEmpty ? nil : records.withUnsafeBytes {
                kernel.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
        }
        guard let recordBuffer else { return .placed }
        let grows = records.count > capacity
        if grows { try makeMesh(for: records.count, using: commands) }
        guard let mesh, let encoder = commands.makeComputeCommandEncoder() else { return .none }
        if changed {
            mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: records.count * pattern.indices.count, topology: .triangle, bounds: bounds())])
        }
        var placed = placement
        placed.verticesPerRecord = UInt32(pattern.vertices)
        placed.count = UInt32(records.count)
        encoder.setComputePipelineState(kernel)
        encoder.setBuffer(mesh.replace(bufferIndex: 0, using: commands), offset: 0, index: 0)
        encoder.setBuffer(recordBuffer, offset: 0, index: 1)
        encoder.setBytes(&placed, length: MemoryLayout<Placement>.stride, index: 2)
        for (index, buffer) in pattern.buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: 3 + index) }
        encoder.dispatchThreads(
            MTLSize(width: records.count * pattern.vertices, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: kernel.threadExecutionWidth, height: 1, depth: 1)
        )
        encoder.endEncoding()
        return grows ? .rebuilt : .placed
    }

    /// With room to grow, so tiles coming into view as it pans rarely make another.
    private func makeMesh(for count: Int, using commands: MTLCommandBuffer) throws {
        capacity = max(16, count + count / 2)
        let vertex = MemoryLayout<SIMD16<Float>>.stride
        let mesh = try LowLevelMesh(descriptor: .init(
            vertexCapacity: capacity * pattern.vertices,
            vertexAttributes: [
                .init(semantic: .position, format: .float3, offset: 0), .init(semantic: .normal, format: .float3, offset: 12),
                .init(semantic: .uv0, format: .float2, offset: 24), .init(semantic: .uv1, format: .float2, offset: 32),
                .init(semantic: .uv2, format: .uchar4Normalized, offset: 40), .init(semantic: .uv3, format: .uchar4Normalized, offset: 44),
                .init(semantic: .uv4, format: .half4, offset: 48), .init(semantic: .uv5, format: .half4, offset: 56),
            ],
            vertexLayouts: [.init(bufferIndex: 0, bufferStride: vertex)],
            indexCapacity: capacity * pattern.indices.count, indexType: .uint32
        ))
        let indices = (0..<capacity).flatMap { record in pattern.indices.map { $0 + UInt32(record * pattern.vertices) } }
        let bytes = indices.count * MemoryLayout<UInt32>.stride
        guard let staging = kernel.device.makeBuffer(bytes: indices, length: bytes, options: .storageModeShared),
              let blit = commands.makeBlitCommandEncoder() else { throw RealityStageError.noMemory }
        blit.copy(from: staging, sourceOffset: 0, to: mesh.replaceIndices(using: commands), destinationOffset: 0, size: bytes)
        blit.endEncoding()
        entity.components.set(ModelComponent(mesh: try MeshResource(from: mesh), materials: [material]))
        self.mesh = mesh
    }
}

public enum RealityStageError: Error {
    /// This device has no GPU that can draw it.
    case noGPU
    case noMemory
    case notDrawn
}
