import Observation

/// Whether what some work read from the model has changed since, so it's only done again then.
///
///     if watch.isStale { shown = watch.read { modulesToShow() } }
///
/// The canvas asks several times a frame about every pipeline there is, and most of what it asks for changes only when one's
/// edited. Counts change all the time, so read those outside it.
@MainActor
public final class ChangeWatch {
    public private(set) var isStale = true
    /// Which reading it's watching for: a change to what an earlier one read says nothing about this one.
    private var reading = 0

    public init() {}

    /// Does `work`, and watches everything observable it reads.
    public func read<Result>(_ work: () -> Result) -> Result {
        reading += 1
        isStale = false
        return withObservationTracking(work, onChange: Self.marking(self, reading))
    }

    /// The model changes only on the main actor, and says so just before it does.
    private nonisolated static func marking(_ watch: ChangeWatch, _ reading: Int) -> @Sendable () -> Void {
        { [weak watch] in
            MainActor.assumeIsolated {
                guard let watch, watch.reading == reading else { return }
                watch.isStale = true
            }
        }
    }
}
