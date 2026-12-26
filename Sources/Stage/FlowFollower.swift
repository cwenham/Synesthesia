import ContinuumKit

/// Keeps a ``FlowMap`` up to date, looking at the model four times a second. A few hundred modules' flows are worked out at once,
/// so they're drawn in the frame that asks. Thousands' take longer than a frame, so they're worked out on another thread, and
/// come with a later one.
@MainActor
final class FlowFollower {
    private static let every = 0.25
    /// The most modules worked out at once: about two milliseconds' work.
    private static let most = 500

    private var readAt = -Double.infinity
    private var isWorking = false
    /// What another thread worked out, waiting for a frame.
    private var ready: FlowMap?

    /// The map at `time`, if it's not `known`, the last.
    func next(of continuum: Continuum, at time: Double, after known: FlowMap) -> FlowMap? {
        if let ready {
            self.ready = nil
            return ready
        }
        guard !isWorking, time - readAt > Self.every || time < readAt else { return nil }
        readAt = time
        let reading = continuum.flowReading()
        guard reading.count > Self.most else { return Self.map(reading, unless: known) }
        isWorking = true
        Task { [weak self] in
            let map = await Self.workOut(reading, unless: known)
            self?.ready = map
            self?.isWorking = false
        }
        return nil
    }

    @concurrent private nonisolated static func workOut(_ reading: FlowReading, unless known: FlowMap) async -> FlowMap? { map(reading, unless: known) }

    private nonisolated static func map(_ reading: FlowReading, unless known: FlowMap) -> FlowMap? {
        let map = reading.map()
        return map == known ? nil : map
    }
}
