import Foundation

/// What Synesthesia needs from a host: a real Meep daemon (``DaemonConnection``), or a pretend one from the
/// Simulation package. The rest of the app can't tell them apart, which is how a remote host, the local one and a
/// simulated one all look the same.
public protocol HostLink: Sendable {
    /// What the host says about itself.
    func info() async throws -> DaemonInfo

    /// The pipelines it runs, or ran recently.
    func pipelines() async throws -> [PipelineSummary]

    /// One pipeline, with its modules and their counts.
    func pipeline(_ name: String) async throws -> PipelineDetail

    /// One pipeline's graph.
    func graph(_ name: String) async throws -> PipelineGraph

    /// The text a pipeline runs: its file as loaded or last reloaded, with any edits made through the API since.
    func source(_ name: String) async throws -> SourceText

    /// Every verb and inflection the host's own Meep has, or with `pipeline`, those that one can use, its plugins'
    /// included, each with where its C# is on the web. About 120 kB, and the same until the daemon restarts, so keep it.
    /// Refused with 404 by a daemon from before Meep2 4cde60b, and for a pipeline that isn't there; with 409 for one
    /// whose plugins aren't loaded, as it has ended or hasn't started.
    func verbs(for pipeline: String?) async throws -> [VerbEntry]

    /// Loads a pipeline's file again and applies the changes, keeping matched modules' state. Fails, leaving it
    /// running as it was, when the file doesn't load.
    func reload(_ name: String) async throws

    /// A copy of each message a module emits or passes on, as a debug tap sees it, until the stream is dropped or the
    /// pipeline stops. `module` is its number or name. `condition` is a Meeplang condition on `msg`, as `Where` takes;
    /// `sample` is the share of messages to show, from just over 0 to 1. A tap never holds the pipeline up: when its
    /// reader falls behind it leaves messages out, and says how many.
    func tap(_ pipeline: String, module: String, where condition: String?, sample: Double?) -> AsyncThrowingStream<TapEvent, any Error>

    /// Sends a message into a module as a test, as if it came from upstream (or for a source, as if it had made it).
    /// Needs the daemon's inject capability.
    func inject(_ pipeline: String, module: String, _ body: InjectBody) async throws -> Injected

    /// A pipeline's counts every so often, and notices when its graph changes, until it ends or the stream is
    /// dropped. A restarted pipeline's counts start again from zero.
    func stats(_ name: String, every interval: Duration) -> AsyncThrowingStream<StatsEvent, any Error>

    /// Starts one subscription (design, section 4): the daemon sends only what `plan` asks for, at its rates, and only
    /// what changed, until it's cancelled or the link closes. Daemons older than Meep2 0c83a49 refuse it.
    func subscribe(_ plan: SubscriptionPlan) async throws -> any HostSubscription

    /// The Raft group its daemon is in, as it sees it now, with who runs the pipelines it shares. There's no
    /// subscription to it, so ask every few seconds. Daemons from before groups answer 404.
    func group() async throws -> GroupStatus

    /// What a pipeline has saved, with every entry when `contents` is true. The daemon writes a running pipeline's state
    /// before it answers, so ask only while it's shown. Refused (403) without ``StatePermission/read``; 404 when it has
    /// saved nothing and isn't running.
    func savedState(of pipeline: String, contents: Bool) async throws -> SavedState

    /// The daemon's state machines, or its group's.
    func machines() async throws -> MachineList

    /// Closes the link. Streams end, and waiting requests fail.
    func close() async
}

/// One event from ``HostLink/stats(_:every:)``.
public enum StatsEvent: Sendable, Equatable {
    /// The pipeline and its modules' counts now.
    case stats(PipelineDetail)
    /// Its graph has a new version.
    case graph(GraphNotice)
    /// The stream has ended, and why.
    case end(String)
}

/// Why a request to a host failed.
public enum HostError: Error, Equatable, LocalizedError {
    /// The host answered with a refusal.
    case refused(status: Int, message: String, details: [String])
    /// The connection to the host has gone.
    case disconnected(String)
    /// The host sent something this version can't read.
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .refused(_, let message, let details): ([message] + details).joined(separator: "\n")
        case .disconnected(let reason): reason
        case .unreadable(let reason): reason
        }
    }
}

extension Duration {
    /// The duration as the daemon writes them, such as `500ms`.
    var meepText: String {
        let milliseconds = max(50, Int((Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15).rounded()))
        return milliseconds % 1000 == 0 ? "\(milliseconds / 1000)s" : "\(milliseconds)ms"
    }
}
