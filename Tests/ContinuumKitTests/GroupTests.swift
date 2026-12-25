import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import ContinuumKit

/// A Raft group put together from what its members say: who leads, who's in touch, and who runs the pipelines they share.
@MainActor
struct DaemonGroupTests {
    private let continuum = Continuum()

    /// A host whose daemon says `status` of its group.
    @discardableResult
    private func host(_ name: String, reachable: Bool = true, says status: GroupStatus?) -> MeepHost {
        let host = continuum.add(host: name, title: name.capitalized, kind: .simulated)
        host.identity = HostIdentity(id: "id-\(name)", names: ["\(name).local"], addresses: [], version: "test", pid: 0)
        host.status = reachable ? .connected : .unreachable("gone")
        host.group = status
        return host
    }

    private func member(_ name: String, role: String = "voter", connected: Bool? = true, offset: Double? = nil, suspect: Bool = false) -> GroupMember {
        GroupMember(id: "id-\(name)", role: role, address: "meep://\(name).local:7380/@raft", connected: connected, offsetMs: offset, roundTripMs: connected == true ? 1.2 : nil, suspect: suspect)
    }

    @Test func aHostInNoGroupHasNone() {
        let alone = host("ash", says: GroupStatus(daemon: "id-ash"))
        #expect(continuum.groups.isEmpty)
        #expect(alone.daemonGroup == nil)
        #expect(alone.standing(of: "orders") == nil)
    }

    @Test func membersAreCalledWhatTheirHostsAre() throws {
        let members = [member("ash", connected: nil), member("elm", offset: 40), member("yew", role: "witness", connected: false)]
        let ash = host("ash", says: GroupStatus(daemon: "id-ash", group: "g", state: .leader, term: 3, leader: "id-ash", members: members))
        host("elm", says: GroupStatus(daemon: "id-elm", group: "g", state: .follower, term: 3, leader: "id-ash", members: members))
        let group = try #require(ash.daemonGroup)
        #expect(continuum.groups == [group])
        #expect(group.members.map(\.label) == ["Ash", "Elm", "yew"], "one that isn't followed goes by its machine's name")
        #expect(group.leader?.host == "ash")
        #expect(group.leader?.contact == nil)
        let elm = try #require(group.member(onHost: "elm"))
        #expect(elm.contact?.isGood == true)
        #expect(elm.contact?.clockAhead == 0.04)
        #expect(elm.contact?.words == "in touch, 1.2 ms there and back")
        let yew = try #require(group.members.last)
        #expect(yew.host == nil && yew.contact?.isGood == false && yew.place == "yew.local:7380")
        #expect(ash.place(in: group) == "leads its group of 3")
        #expect(continuum.host("elm")?.place(in: group) == "follows Ash")
    }

    /// The old leader, cut off, still says it leads and runs the pipeline; the later term is believed.
    @Test func theLatestTermIsBelieved() throws {
        let members = [member("ash"), member("elm"), member("yew")]
        host("ash", says: GroupStatus(daemon: "id-ash", group: "g", state: .leader, term: 3, leader: "id-ash", members: members,
                                      standby: [StandbyStatus(pipeline: "orders", state: .active)]))
        let elm = host("elm", says: GroupStatus(daemon: "id-elm", group: "g", state: .leader, term: 4, leader: "id-elm", members: members,
                                                standby: [StandbyStatus(pipeline: "orders", state: .active, followers: [.init(member: "id-yew", name: "yew.local", behind: 2)])]))
        let group = try #require(elm.daemonGroup)
        #expect(group.term == 4 && group.leader?.label == "Elm")
        let orders = try #require(group.pipeline("orders"))
        #expect(orders.runner?.label == "Elm")
        #expect(orders.copies.map(\.label) == ["Ash", "Elm", "yew"])
        #expect(orders.copy(onHost: "ash")?.part == .waiting)
        #expect(orders.copies.last?.behind == 2)
        #expect(orders.ties.map(\.to.label) == ["Ash", "yew"])
        #expect(orders.ties.map(\.isGood) == [false, true])
        #expect(elm.standing(of: "orders")?.short == "copy on yew")
    }

    @Test func membersOnOneMachineAreToldApart() throws {
        let members = [
            GroupMember(id: "id-ash", address: "meep://ash.local:7380/@raft"),
            GroupMember(id: "one", address: "meep://127.0.0.1:7391/@raft", connected: true, roundTripMs: 0),
            GroupMember(id: "two", address: "meep://127.0.0.1:7392/@raft", connected: true),
        ]
        let ash = host("ash", says: GroupStatus(daemon: "id-ash", group: "g", state: .leader, term: 1, leader: "id-ash", members: members))
        let group = try #require(ash.daemonGroup)
        #expect(group.members.map(\.label) == ["127.0.0.1:7391", "127.0.0.1:7392", "Ash"])
        #expect(group.members[0].words == "follower, in touch, under 0.1 ms there and back")
    }

    /// The leader isn't followed: who it is and who runs what still come from those that are.
    @Test func aLeaderThatIsNotFollowedIsStillNamed() throws {
        let members = [member("elm", connected: nil), member("oak", offset: 30)]
        let elm = host("elm", says: GroupStatus(daemon: "id-elm", group: "g", state: .follower, term: 2, leader: "id-oak", members: members,
                                                standby: [StandbyStatus(pipeline: "orders", state: .following, leader: "oak.local", note: "following oak.local")]))
        let group = try #require(elm.daemonGroup)
        #expect(group.leader?.label == "oak" && group.leader?.host == nil)
        #expect(group.member(onHost: "elm")?.contact?.clockAhead == -0.03, "as the follower sees it, turned round")
        let standing = try #require(elm.standing(of: "orders"))
        #expect(standing.short == "standby for oak")
        #expect(!standing.isTroubled)
        #expect(standing.sentences == "On standby: oak runs it. This host is ready to take over. Its counts stay at 0 here.")
    }

    @Test func whileTheyChooseALeaderNoOneRunsIt() throws {
        let elm = host("elm", says: GroupStatus(daemon: "id-elm", group: "g", state: .candidate, term: 5, members: [member("elm"), member("oak")],
                                                standby: [StandbyStatus(pipeline: "orders", state: .waiting, note: "the group has no leader yet")]))
        #expect(elm.place(in: elm.daemonGroup) == "its group is choosing a leader")
        let standing = try #require(elm.standing(of: "orders"))
        #expect(standing.isTroubled)
        #expect(standing.short == "standby, waiting")
        #expect(standing.sentences.contains("the group has no leader yet"))
    }

    /// Merged copies are joined two by two; one direction that isn't merging breaks the tie.
    @Test func mergedCopiesAreJoinedToEachOther() throws {
        func merging(_ peers: [String: Bool]) -> [MergeStatus] {
            [MergeStatus(pipeline: "counts", peers: peers.sorted { $0.key < $1.key }.map { .init(member: "id-\($0.key)", name: "\($0.key).local", connected: $0.value, problem: $0.value ? nil : "it doesn't answer") })]
        }
        let members = [member("ash"), member("elm"), member("oak")]
        let ash = host("ash", says: GroupStatus(daemon: "id-ash", group: "g", state: .leader, term: 1, leader: "id-ash", members: members, merging: merging(["elm": true, "oak": false])))
        let elm = host("elm", says: GroupStatus(daemon: "id-elm", group: "g", state: .follower, term: 1, leader: "id-ash", members: members, merging: merging(["ash": true, "oak": true])))
        let counts = try #require(ash.daemonGroup?.pipeline("counts"))
        #expect(counts.runner == nil && counts.copies.count == 3)
        #expect(counts.ties.map { "\($0.from.label)-\($0.to.label) \($0.isGood)" } == ["Ash-Elm true", "Ash-oak false", "Elm-oak true"])
        #expect(elm.standing(of: "counts")?.sentences == "Merged: Ash and oak run it too, and they keep its state between them.")
        let troubled = try #require(ash.standing(of: "counts"))
        #expect(troubled.isTroubled && troubled.short == "merged with Elm")
        #expect(troubled.sentences.hasSuffix("It isn't merging with oak: it doesn't answer."))
    }
}

/// Following hosts in a group: their group is asked for beside their subscription, and followed as its leader changes.
@MainActor
@Suite(.simulatedHosts)
struct GroupSessionTests {
    @Test func theGroupFollowsItsLeader() async throws {
        let group = SimulatedGroup(standby: ["orders"], merged: ["warehouse"])
        let continuum = Continuum()
        var sessions: [HostSession] = []
        defer { for session in sessions { session.stop() } }
        for name in ["ash", "elm"] {
            let link = SimulatedHost(name: name, latency: .milliseconds(1))
            await group.join(link)
            let host = continuum.add(host: name, kind: .simulated)
            // Long enough that only a change of standing asks again within the test.
            var settings = HostSession.Settings(replanEvery: .milliseconds(50), rateScale: 0.1)
            settings.groupEvery = .seconds(600)
            let session = HostSession(host: host, settings: settings) { link }
            session.start()
            sessions.append(session)
        }
        let ash = try #require(continuum.host("ash")), elm = try #require(continuum.host("elm"))
        try await waitUntil { elm.pipeline("orders")?.state == .standby && elm.standing(of: "orders")?.short == "standby for ash" && ash.group != nil && ash.pipeline("orders") != nil }
        #expect(ash.pipeline("orders")?.state == .running)
        #expect(continuum.groups.count == 1)
        #expect(ash.standing(of: "warehouse")?.short == "merged with elm")

        await group.lead("elm")
        try await waitUntil { ash.pipeline("orders")?.state == .standby && ash.daemonGroup?.leader?.label == "elm" && ash.standing(of: "orders")?.short == "standby for elm" }
        #expect(elm.daemonGroup?.term == 2)
    }

    @Test func aHostInNoGroupIsFollowedAsBefore() async throws {
        let link = SimulatedHost(name: "alone", latency: .milliseconds(1))
        let host = Continuum().add(host: "alone", kind: .simulated)
        let session = HostSession(host: host) { link }
        session.start()
        defer { session.stop() }
        try await waitUntil { host.group != nil && !host.pipelines.isEmpty }
        #expect(host.group?.inGroup == false && host.daemonGroup == nil)
    }
}
