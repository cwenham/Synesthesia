import Foundation
import MeepClient

/// A pretend Raft group that simulated hosts join, so groups can be seen and tested without several machines: it has a
/// leader, which can change, members that can be cut off, and pipelines its members share, on standby or merged.
///
///     let group = SimulatedGroup(standby: ["orders"], merged: ["counts"])
///     await group.join(ash)
///     await group.join(elm)
///     await group.lead("elm")   // elm runs orders now, and ash follows it
public actor SimulatedGroup {
    public nonisolated let id: String
    private let standby: [String]
    private let merged: [String]
    private var members: [Member] = []
    private var leader: String?
    private var term: Int64 = 0
    private var cutOff: Set<String> = []

    private struct Member {
        /// Its host, unless it's one that nothing here follows.
        let host: SimulatedHost?
        let name: String
        let id: String
        let role: String
        /// How many frames of state it's behind the leader.
        var behind: Int64 = 0
    }

    public init(name: String = "group", standby: [String] = [], merged: [String] = []) {
        id = SimulatedHost.id(for: name)
        self.standby = standby
        self.merged = merged
    }

    /// Adds a host to the group; the first to join leads it.
    public func join(_ host: SimulatedHost, role: String = "voter") async {
        members.append(Member(host: host, name: host.name, id: host.id, role: role))
        if leader == nil { elect(host.name) }
        await host.enter(self)
        await stand()
    }

    /// Adds a member that isn't a simulated host, as one Synesthesia doesn't follow.
    public func add(unfollowed name: String, role: String = "voter") {
        members.append(Member(host: nil, name: name, id: SimulatedHost.id(for: name), role: role))
        if leader == nil { elect(name) }
    }

    /// Hands leadership to a member, in a new term: it runs the standby pipelines, and the others follow it.
    public func lead(_ name: String) async {
        elect(name)
        await stand()
    }

    /// Cuts a member off from the others, or joins it up again. The others see it as not connected.
    public func cutOff(_ name: String, _ isCut: Bool = true) {
        if isCut { cutOff.insert(name) } else { cutOff.remove(name) }
    }

    /// Puts a follower some frames of state behind the leader.
    public func setBehind(_ name: String, by frames: Int64) {
        guard let index = members.firstIndex(where: { $0.name == name }) else { return }
        members[index].behind = frames
    }

    private func elect(_ name: String) {
        leader = name
        term += 1
    }

    /// Has each host run or stand by for the pipelines on standby.
    private func stand() async {
        for member in members {
            guard let host = member.host else { continue }
            await host.stand(by: standby, running: member.name == leader, following: leader.map { "\($0).local" })
            await host.stand(by: merged, running: true, following: nil)
        }
    }

    private func areInTouch(_ a: Member, _ b: Member) -> Bool {
        !cutOff.contains(a.name) && !cutOff.contains(b.name)
    }

    /// The group as one member sees it.
    func status(for name: String) -> GroupStatus {
        guard let asked = members.first(where: { $0.name == name }), let leading = members.first(where: { $0.name == leader }) else {
            return GroupStatus(daemon: SimulatedHost.id(for: name))
        }
        let seen = members.enumerated().map { index, member in
            let connected = areInTouch(asked, member)
            let isSelf = member.name == name
            return GroupMember(
                id: member.id, role: member.role, address: "meep://\(member.name).local:7380/@raft", isSelf: isSelf, leader: member.name == leader,
                connected: isSelf ? nil : connected, offsetMs: isSelf || !connected ? nil : 1.5, roundTripMs: isSelf || !connected ? nil : 0.8 + Double(index) * 0.2,
                suspect: !isSelf && !connected, problem: isSelf || connected ? nil : "it hasn't answered since it was cut off"
            )
        }
        let others = members.filter { $0.name != name && $0.role != "witness" }
        let standing: [StandbyStatus] = asked.role == "witness" ? [] : standby.map { pipeline in
            if asked.name == leader {
                return StandbyStatus(pipeline: pipeline, state: .active, followers: others.filter { areInTouch(asked, $0) }.map {
                    .init(member: $0.id, name: "\($0.name).local", behind: $0.behind, ackedMsAgo: 40)
                })
            }
            return areInTouch(asked, leading)
                ? StandbyStatus(pipeline: pipeline, state: .following, leader: "\(leading.name).local", note: "following \(leading.name).local")
                : StandbyStatus(pipeline: pipeline, state: .waiting, leader: "\(leading.name).local", note: "following \(leading.name).local: it doesn't answer")
        }
        let merging: [MergeStatus] = asked.role == "witness" ? [] : merged.map { pipeline in
            MergeStatus(pipeline: pipeline, serving: others.filter { areInTouch(asked, $0) }.count, peers: others.map {
                let connected = areInTouch(asked, $0)
                return .init(member: $0.id, name: "\($0.name).local", connected: connected, heardMsAgo: 60, problem: connected ? nil : "it doesn't answer", owner: true)
            })
        }
        return GroupStatus(
            daemon: asked.id, group: id, state: asked.name == leader ? .leader : .follower, term: term, leader: leading.id, members: seen,
            standby: standing, merging: merging
        )
    }
}
