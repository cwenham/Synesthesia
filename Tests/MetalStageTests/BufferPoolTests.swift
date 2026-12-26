import Metal
import Testing
@testable import MetalStage

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a GPU"))
struct BufferPoolTests {
    @Test func aBufferIsUsedAgainOnlyOnceTheGPUHasDoneWithIt() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
        let pool = BufferPool(device: device)
        let first = try #require(queue.makeCommandBuffer()), second = try #require(queue.makeCommandBuffer())
        let numbers = (0..<2000).map(UInt32.init)
        let one = try #require(pool.buffer(of: numbers, until: first)), two = try #require(pool.buffer(of: numbers, until: first))
        #expect(one !== two, "both are in use")
        #expect(one.length == 8192)
        #expect(Array(UnsafeBufferPointer(start: one.contents().assumingMemoryBound(to: UInt32.self), count: 2000)) == numbers)
        first.commit()
        await first.completed()
        // Handed back by a handler of its own, which may come a moment after.
        try await Task.sleep(for: .milliseconds(50))
        let again = try #require(pool.buffer(of: [UInt32](repeating: 7, count: 1500), until: second) { $0 + 1 })
        #expect(again === one || again === two)
        #expect(again.contents().load(as: UInt32.self) == 8)
        #expect(pool.buffer(of: [UInt32](), until: second) == nil)
        second.commit()
    }
}
