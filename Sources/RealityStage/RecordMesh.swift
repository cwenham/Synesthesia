import Metal
import MetalStage
import RealityKit
import simd

/// How the view sees the ground at its middle, as the kernels read it, for what keeps its size on screen, and where from, for
/// what faces it. Lengths and places are the stage's.
struct Placement: Equatable {
    var unitsPerPoint: Float
    var unitsPerPixel: Float
    var verticesPerRecord: UInt32 = 0
    var count: UInt32 = 0
    /// Where the camera is, and how far that is from the middle of the view.
    var eye: SIMD4<Float>
    /// The view's axes: right, up and back toward the camera.
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var back: SIMD4<Float>

    /// What about the view a mesh is made for, so it has to be written again when that changes.
    enum Dependence {
        case none
        /// Something in it keeps its size on screen.
        case zoom
        /// It faces the camera.
        case camera
    }

    func suits(_ other: Placement?, for dependence: Dependence) -> Bool {
        switch dependence {
        case .none: true
        case .zoom: unitsPerPoint == other?.unitsPerPoint && unitsPerPixel == other?.unitsPerPixel
        case .camera: self == other
        }
    }
}

/// What a ``RecordMesh`` is made from: records for a kernel to read, and how many times it repeats its pattern for them.
protocol RecordList: Equatable {
    var recordCount: Int { get }
    var copies: Int { get }
    /// What the kernel reads, from index 2 on.
    func buffers(on device: MTLDevice) -> [MTLBuffer]
    init()
}

/// A list of records that each become one copy of the pattern.
extension Array: RecordList where Element: Equatable {
    var recordCount: Int { count }
    var copies: Int { count }

    func buffers(on device: MTLDevice) -> [MTLBuffer] {
        withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }.map { [$0] } ?? []
        }
    }
}

/// Streams, each of which becomes as many particles as are on its path.
extension StreamBatch: RecordList {
    var recordCount: Int { streams.count }
    var copies: Int { count }
    func buffers(on device: MTLDevice) -> [MTLBuffer] { streams.buffers(on: device) + points.buffers(on: device) }
    init() { self.init([]) }
}

/// The vertices and triangles each copy in a ``RecordMesh`` becomes.
struct Pattern {
    var vertices: Int
    var indices: [UInt32]
    /// What the kernel reads besides the records, after them.
    var buffers: [MTLBuffer] = []

    /// A rectangle lying on the ground, facing up.
    @MainActor static let quad = Pattern(vertices: 4, indices: [0, 2, 1, 1, 2, 3])
}

/// One mesh holding many alike things, made from small records by a kernel: RealityKit's entities cost too much for
/// there to be one for each tile, and it can't draw instances before macOS 26.
///
/// Everything's written through a command buffer. Writing a `LowLevelMesh` from the CPU does nothing on a Mac whose GPU has
/// its own memory.
@MainActor
final class RecordMesh<Records: RecordList> {
    /// What showing some records took, for tests and for measuring.
    enum Change { case none, placed, rebuilt }

    let entity = Entity()
    private let kernel: MTLComputePipelineState
    private let pattern: Pattern
    var material: any Material {
        didSet { entity.components[ModelComponent.self]?.materials = [material] }
    }
    private let dependence: Placement.Dependence
    /// How many copies the smallest mesh it makes has room for.
    private let leastRoom: Int
    private var mesh: LowLevelMesh?
    private var capacity = 0
    private var records = Records()
    private var recordBuffers: [MTLBuffer] = []
    private var placement: Placement?

    init(kernel: MTLComputePipelineState, pattern: Pattern, material: any Material, dependsOn dependence: Placement.Dependence, leastRoom: Int = 16) {
        self.kernel = kernel
        self.pattern = pattern
        self.material = material
        self.dependence = dependence
        self.leastRoom = leastRoom
        entity.isEnabled = false
    }

    /// Shows `records`, doing no more than what has changed needs: nothing, writing the vertices again, or making a larger
    /// mesh. `bounds` holds them all, in the mesh's own units.
    func show(_ records: Records, placement: Placement, bounds: @autoclosure () -> BoundingBox, using commands: MTLCommandBuffer) throws -> Change {
        let changed = records != self.records
        let copies = records.copies
        guard changed || (copies > 0 && !placement.suits(self.placement, for: dependence)) else { return .none }
        entity.isEnabled = copies > 0
        self.placement = placement
        if changed {
            self.records = records
            // A buffer of its own each time, since the GPU may still be reading the last one.
            recordBuffers = copies > 0 ? records.buffers(on: kernel.device) : []
        }
        guard !recordBuffers.isEmpty else { return .placed }
        let grows = copies > capacity
        if grows { try makeMesh(for: copies, using: commands) }
        guard let mesh, let encoder = commands.makeComputeCommandEncoder() else { return .none }
        if changed {
            mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: copies * pattern.indices.count, topology: .triangle, bounds: bounds())])
        }
        var placed = placement
        placed.verticesPerRecord = UInt32(pattern.vertices)
        placed.count = UInt32(records.recordCount)
        encoder.setComputePipelineState(kernel)
        encoder.setBuffer(mesh.replace(bufferIndex: 0, using: commands), offset: 0, index: 0)
        encoder.setBytes(&placed, length: MemoryLayout<Placement>.stride, index: 1)
        for (index, buffer) in (recordBuffers + pattern.buffers).enumerated() { encoder.setBuffer(buffer, offset: 0, index: 2 + index) }
        encoder.dispatchThreads(
            MTLSize(width: copies * pattern.vertices, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: kernel.threadExecutionWidth, height: 1, depth: 1)
        )
        encoder.endEncoding()
        return grows ? .rebuilt : .placed
    }

    /// With room to grow, so tiles coming into view as it pans rarely make another.
    private func makeMesh(for count: Int, using commands: MTLCommandBuffer) throws {
        capacity = max(leastRoom, count + count / 2)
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
