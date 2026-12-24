import Testing

/// Waits until `condition` holds, failing after `seconds`: long, since other suites can keep the main actor busy.
@MainActor
public func waitUntil(seconds: Double = 20, _ condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !(await condition()) {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting.")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}
