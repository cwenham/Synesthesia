import MeepClient

/// What a credential Synesthesia asks a daemon's `meep` to issue it will hold.
public struct CredentialGrant: Sendable, Equatable, ExpressibleByArrayLiteral {
    public var daemon: [DaemonPermission]
    /// Whether it may read what pipelines have saved, and where state machines are.
    public var readsState: Bool

    public init(_ daemon: [DaemonPermission], readsState: Bool = false) {
        self.daemon = daemon
        self.readsState = readsState
    }

    public init(arrayLiteral elements: DaemonPermission...) {
        self.init(elements)
    }

    /// The permissions by name, as `meep trust issue --permission` takes them.
    public var names: [String] { daemon.map(\.rawValue) + (readsState ? [StatePermission.read] : []) }

    /// For people: observe, inject, saved state.
    public var words: String { (daemon.map(\.shortName) + (readsState ? ["saved state"] : [])).joined(separator: ", ") }
}
