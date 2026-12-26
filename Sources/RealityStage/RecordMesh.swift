import Foundation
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
protocol RecordList {
    init()
    var recordCount: Int { get }
    var copies: Int { get }
    /// Empties it, keeping its room for the next frame's.
    mutating func empty()
    /// Whether it holds the same bytes, which every record's initialiser sets all of.
    func isSame(as other: Self) -> Bool
    /// What the kernel reads, from index 2 on, until it has finished with `commands`.
    func buffers(from pool: BufferPool, until commands: MTLCommandBuffer) -> [MTLBuffer]
}

/// A record a kernel reads, as it's laid out in memory.
protocol Record: BitwiseCopyable {}

extension ParticleInstance: Record {}
extension GlyphInstance: Record {}

/// A list of records that each become one copy of the pattern.
extension Array: RecordList where Element: Record {
    var recordCount: Int { count }
    var copies: Int { count }
    mutating func empty() { removeAll(keepingCapacity: true) }
    func isSame(as other: [Element]) -> Bool { hasSameBytes(as: other) }
    func buffers(from pool: BufferPool, until commands: MTLCommandBuffer) -> [MTLBuffer] { [pool.buffer(of: self, until: commands)].compactMap(\.self) }
}

/// Streams, each of which becomes as many particles as are on its path.
extension StreamBatch: RecordList {
    init() { self.init([]) }
    var recordCount: Int { streams.count }
    var copies: Int { count }
    mutating func empty() { removeAll() }
    func isSame(as other: StreamBatch) -> Bool { streams.hasSameBytes(as: other.streams) && points.hasSameBytes(as: other.points) }

    func buffers(from pool: BufferPool, until commands: MTLCommandBuffer) -> [MTLBuffer] {
        [pool.buffer(of: streams, until: commands), pool.buffer(of: points, until: commands)].compactMap(\.self)
    }
}

extension Array where Element: BitwiseCopyable {
    /// Compared as bytes: far quicker than field by field, with thousands to compare each frame.
    func hasSameBytes(as other: [Element]) -> Bool {
        guard count == other.count else { return false }
        return withUnsafeBytes { mine in other.withUnsafeBytes { mine.count == 0 || memcmp(mine.baseAddress!, $0.baseAddress!, mine.count) == 0 } }
    }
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
    private let pool: BufferPool
    var material: any Material {
        didSet { entity.components[ModelComponent.self]?.materials = [material] }
    }
    private let dependence: Placement.Dependence
    /// How many copies the smallest mesh it makes has room for.
    private let leastRoom: Int
    private var mesh: LowLevelMesh?
    private var capacity = 0
    private var records = Records()
    /// Where the next frame's are gathered: the ones before last's room, so none is made anew.
    private var gathered = Records()
    private var placement: Placement?
    /// How many copies are drawn, those past the last record as nothing, and the box they're said to be in.
    private var part: (copies: Int, bounds: BoundingBox)?

    init(kernel: MTLComputePipelineState, pattern: Pattern, pool: BufferPool, material: any Material, dependsOn dependence: Placement.Dependence, leastRoom: Int = 16) {
        self.kernel = kernel
        self.pattern = pattern
        self.pool = pool
        self.material = material
        self.dependence = dependence
        self.leastRoom = leastRoom
        entity.isEnabled = false
    }

    /// Shows the records that `gather` adds, doing no more than what has changed needs: nothing, writing the vertices again, or
    /// making a larger mesh. `bounds` holds them all, in the mesh's own units.
    func show(placement: Placement, using commands: MTLCommandBuffer, bounds: (Records) -> BoundingBox, _ gather: (inout Records) -> Void) throws -> Change {
        gathered.empty()
        gather(&gathered)
        let changed = !gathered.isSame(as: records)
        let copies = gathered.copies
        guard changed || (copies > 0 && !placement.suits(self.placement, for: dependence)) else { return .none }
        if entity.isEnabled != (copies > 0) { entity.isEnabled = copies > 0 }
        self.placement = placement
        swap(&records, &gathered)
        guard copies > 0 else { return .placed }
        let grows = copies > capacity
        if grows { try makeMesh(for: copies, using: commands) }
        let buffers = records.buffers(from: pool, until: commands)
        guard let mesh, !buffers.isEmpty, let encoder = commands.makeComputeCommandEncoder() else { throw RealityStageError.noMemory }
        let drawn = cover(copies, in: bounds(records), of: mesh)
        var placed = placement
        placed.verticesPerRecord = UInt32(pattern.vertices)
        placed.count = UInt32(records.recordCount)
        encoder.setComputePipelineState(kernel)
        encoder.setBuffer(mesh.replace(bufferIndex: 0, using: commands), offset: 0, index: 0)
        encoder.setBytes(&placed, length: MemoryLayout<Placement>.stride, index: 1)
        for (index, buffer) in (buffers + pattern.buffers).enumerated() { encoder.setBuffer(buffer, offset: 0, index: 2 + index) }
        encoder.dispatchThreads(
            MTLSize(width: drawn * pattern.vertices, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: kernel.threadExecutionWidth, height: 1, depth: 1)
        )
        encoder.endEncoding()
        return grows ? .rebuilt : .placed
    }

    /// Has the mesh draw at least `copies` in `bounds`, and says how many it does. Telling RealityKit takes longer than all the
    /// rest, and with particles coming and going both change every frame, so it's told of a few more in a somewhat larger box, and
    /// again only when they're outgrown, or far too large.
    private func cover(_ copies: Int, in bounds: BoundingBox, of mesh: LowLevelMesh) -> Int {
        if let part, part.copies >= copies, part.copies <= max(copies * 4, leastRoom), part.bounds.holds(bounds, noMoreThan: 4) { return part.copies }
        let rounded = min((copies + copies / 8 + 15) / 16 * 16, capacity)
        // Only what shifts about needs more room. What stands still, such as tiles, is where its shadows are worked out from.
        let roomy = dependence == .none ? bounds : bounds.grown(by: 0.125)
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: rounded * pattern.indices.count, topology: .triangle, bounds: roomy)])
        part = (rounded, roomy)
        return rounded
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
        let count = capacity * pattern.indices.count, bytes = count * MemoryLayout<UInt32>.stride
        guard let staging = kernel.device.makeBuffer(length: bytes, options: .storageModeShared),
              let blit = commands.makeBlitCommandEncoder() else { throw RealityStageError.noMemory }
        let indices = staging.contents().bindMemory(to: UInt32.self, capacity: count)
        pattern.indices.withUnsafeBufferPointer { one in
            for copy in 0..<capacity { for index in one.indices { indices[copy * one.count + index] = one[index] + UInt32(copy * pattern.vertices) } }
        }
        blit.copy(from: staging, sourceOffset: 0, to: mesh.replaceIndices(using: commands), destinationOffset: 0, size: bytes)
        blit.endEncoding()
        entity.components.set(ModelComponent(mesh: try MeshResource(from: mesh), materials: [material]))
        self.mesh = mesh
        part = nil
    }
}

extension BoundingBox {
    /// Larger by `share` of its size every way.
    fileprivate func grown(by share: Float) -> BoundingBox {
        let room = extents * share
        return BoundingBox(min: min - room, max: max + room)
    }

    /// Whether `box` is in it, and it's no more than `times` as large either way along the ground.
    fileprivate func holds(_ box: BoundingBox, noMoreThan times: Float) -> Bool {
        all(min .<= box.min) && all(max .>= box.max) && extents.x <= box.extents.x * times && extents.z <= box.extents.z * times
    }
}

public enum RealityStageError: Error {
    /// This device has no GPU that can draw it.
    case noGPU
    case noMemory
    case notDrawn
}
