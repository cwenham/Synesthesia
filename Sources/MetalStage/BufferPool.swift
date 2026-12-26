import Metal
import Synchronization

/// Buffers for what's sent to the GPU anew each frame, used again once it has read them: making one takes longer than filling it.
package final class BufferPool: Sendable {
    /// Metal's buffers can be handed between threads, though the compiler isn't told so.
    private struct Spare: @unchecked Sendable { let buffer: any MTLBuffer }

    private let device: any MTLDevice
    /// Those not in use, by how large they are.
    private let free = Mutex<[Int: [Spare]]>([:])
    /// As many of a size as frames under way can need, a few times over.
    private static let mostKept = 12

    package init(device: any MTLDevice) { self.device = device }

    /// A buffer holding `items`, until the GPU has finished with `commands`; nil if there aren't any.
    package func buffer<Item: BitwiseCopyable>(of items: [Item], until commands: any MTLCommandBuffer) -> (any MTLBuffer)? {
        buffer(of: items.count, until: commands) { places in _ = places.initialize(from: items) }
    }

    /// The same for `items` as `made` makes each of them, written straight into it.
    package func buffer<Source, Item: BitwiseCopyable>(of items: [Source], until commands: any MTLCommandBuffer, as made: (Source) -> Item) -> (any MTLBuffer)? {
        buffer(of: items.count, until: commands) { places in
            for index in items.indices { places.initializeElement(at: index, to: made(items[index])) }
        }
    }

    private func buffer<Item>(of count: Int, until commands: any MTLCommandBuffer, fill: (UnsafeMutableBufferPointer<Item>) -> Void) -> (any MTLBuffer)? {
        guard count > 0 else { return nil }
        // Powers of two, so one size does for many.
        let bytes = count * MemoryLayout<Item>.stride, length = bytes <= 4096 ? 4096 : 1 << (Int.bitWidth - (bytes - 1).leadingZeroBitCount)
        guard let buffer = free.withLock({ $0[length]?.popLast() })?.buffer ?? device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
        fill(UnsafeMutableBufferPointer(start: buffer.contents().bindMemory(to: Item.self, capacity: count), count: count))
        let used = Spare(buffer: buffer)
        commands.addCompletedHandler { [weak self] _ in self?.takeBack(used, of: length) }
        return buffer
    }

    private func takeBack(_ used: Spare, of length: Int) {
        free.withLock { if $0[length, default: []].count < Self.mostKept { $0[length, default: []].append(used) } }
    }
}
