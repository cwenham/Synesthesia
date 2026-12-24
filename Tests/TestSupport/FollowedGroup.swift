import ContinuumKit
import Foundation
import Simulation

/// Three simulated hosts in one Raft group, followed as the app follows them: Ash, which leads, Elm and Oak, with a
/// witness, yew, that isn't followed. They share orders, on standby, and ticker, merged; Ash runs warehouse by itself.
@MainActor
public final class FollowedGroup {
    public let continuum = Continuum()
    public let group = SimulatedGroup(standby: ["orders"], merged: ["ticker"])
    private var sessions: [HostSession] = []

    /// Follows them, and waits until all three have said what they know of the group.
    public init() async throws {
        let demo = Dictionary(uniqueKeysWithValues: PipelineSpec.demo.map { ($0.name, $0) })
        let hosts = [("ash", ["orders", "ticker", "warehouse"]), ("elm", ["orders", "ticker"]), ("oak", ["orders", "ticker"])]
        for (name, pipelines) in hosts {
            let link = SimulatedHost(name: name, latency: .milliseconds(1), pipelines: pipelines.compactMap { demo[$0] })
            await group.join(link)
            let host = continuum.add(host: name, title: name.capitalized, kind: .simulated)
            var settings = HostSession.Settings(replanEvery: .milliseconds(50), rateScale: 0.2)
            settings.groupEvery = .milliseconds(100)
            let session = HostSession(host: host, settings: settings) { link }
            session.start()
            sessions.append(session)
        }
        await group.add(unfollowed: "yew", role: "witness")
        try await waitUntil { continuum in
            continuum.hosts.allSatisfy { host in
                host.daemonGroup?.members.count == 4 && host.standing(of: "ticker")?.isTroubled == false && !host.pipelines.isEmpty && host.pipelines.allSatisfy { $0.graph != nil }
            } && continuum.host("elm")?.pipeline("orders")?.state == .standby
        }
    }

    public func waitUntil(_ holds: (Continuum) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !holds(continuum) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    public func stop() {
        for session in sessions { session.stop() }
    }
}
