import Foundation
import MeepClient
import Testing
import TestSupport
@testable import ContinuumKit

/// Against a real Raft group, when `MEEP_TEST_GROUP_SOCKETS` names its daemons' sockets, separated by commas, with a
/// pipeline on standby and one merged on each. With `MEEP_TEST_GROUP_MOVES` set, it also waits for leadership to move,
/// for whoever runs it to move it with `meep raft lead` meanwhile. They only read.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_GROUP_SOCKETS"] != nil), .serialized)
struct LiveGroupTests {
    private let continuum = Continuum()

    private func follow() -> [HostSession] {
        let sockets = (ProcessInfo.processInfo.environment["MEEP_TEST_GROUP_SOCKETS"] ?? "").split(separator: ",").map(String.init)
        return sockets.enumerated().map { index, socket in
            let host = continuum.add(host: "member-\(index + 1)", title: "Member \(index + 1)", kind: .local(socketPath: socket))
            let session = HostSession(host: host) { try await DaemonConnection.connect(socketPath: socket) }
            session.start()
            return session
        }
    }

    /// Whether every host followed agrees on one group and leader, with every pipeline they share as it should be.
    private var isSettled: Bool {
        guard continuum.groups.count == 1, let group = continuum.groups.first, let leader = group.leader else { return false }
        return continuum.hosts.allSatisfy { host in
            guard host.group?.leader == leader.id, let member = group.member(onHost: host.name) else { return false }
            return group.pipelines.allSatisfy { shared in
                guard let state = host.pipeline(shared.name)?.state, let copy = shared.copy(onHost: host.name) else { return false }
                return shared.way == .merged ? state == .running && copy.part == .merging
                    : member.leads ? state == .running && copy.part == .running : state == .standby && copy.part == .following
            }
        }
    }

    /// Straight to the error stream, so whoever moves leadership sees it at once.
    private func say(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    private func say() {
        for group in continuum.groups {
            say("GROUP term \(group.term): " + group.members.map { "\($0.label): \($0.words)" }.joined(separator: "; "))
            for pipeline in group.pipelines { say("  \(pipeline.name) (\(pipeline.way)): " + pipeline.ties.map(\.sentences).joined(separator: " | ")) }
        }
    }

    @Test func aRealGroupIsPutTogether() async throws {
        let sessions = follow()
        defer { for session in sessions { session.stop() } }
        try await waitUntil(seconds: 40) { isSettled }
        say()
        let group = try #require(continuum.groups.first)
        #expect(Set(group.pipelines.map(\.way)) == [.standby, .merged])
        for shared in group.pipelines where shared.way == .standby {
            #expect(shared.runner?.member == group.leader?.id)
            #expect(shared.copies.filter { $0.part == .running }.count == 1)
        }
        for host in continuum.hosts {
            #expect(host.identity?.id == host.group?.daemon, "a member's ID is its daemon's")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_GROUP_MOVES"] != nil))
    func leadershipIsFollowed() async throws {
        let sessions = follow()
        defer { for session in sessions { session.stop() } }
        try await waitUntil(seconds: 40) { isSettled }
        let before = try #require(continuum.groups.first?.leader?.id)
        say("READY TO MOVE")
        try await waitUntil(seconds: 90) { continuum.hosts.contains { $0.group?.leader != before && $0.group?.leader != nil } }
        let noticed = ContinuousClock.now
        try await waitUntil(seconds: 40) { isSettled && continuum.groups.first?.leader?.id != before }
        say("SETTLED \(ContinuousClock.now - noticed) after the first host said so")
        say()
    }
}
