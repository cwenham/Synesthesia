import Foundation
import MeepClient

/// A Raft group of daemons, put together from what each member that Synesthesia follows says of it. Members can disagree
/// for a moment, or while one is cut off: the latest term's view is taken, and its leader's before the others', since
/// only the leader knows how far each has got.
public struct DaemonGroup: Sendable, Equatable, Identifiable {
    /// The group's own ID.
    public let id: String
    public var term: Int64
    /// Every member, by what it's called, whether Synesthesia follows it or not.
    public var members: [Member]
    /// The pipelines its members share, by name.
    public var pipelines: [SharedPipeline]

    /// A daemon in the group.
    public struct Member: Sendable, Equatable, Identifiable {
        /// Its daemon's ID.
        public var id: String
        /// The host it is in the Continuum, or nil when Synesthesia doesn't follow it.
        public var host: String?
        /// What it's called: its host's title, or its machine's name when it isn't followed.
        public var label: String
        /// Where the other members reach it, such as `strawberry.local:7380`.
        public var place: String
        /// `voter`, `witness`, or `learner (to be a voter)`.
        public var role: String
        public var leads: Bool
        /// Its connection with the leader, once either has said; nil for the leader itself.
        public var contact: Contact?

        /// What it is in the group, and how it's in touch: `follower, in touch, 1.2 ms there and back`.
        public var words: String {
            if leads { return "leads" }
            return [role == "voter" ? "follower" : role, contact?.words].compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// How a member and the leader are in touch, as the leader sees it, or as the member does when the leader isn't followed.
    public struct Contact: Sendable, Equatable {
        public var connected: Bool
        /// The shortest round trip between them in the last minute, in seconds.
        public var roundTrip: Double?
        /// How far the member's clock is ahead of the leader's, in seconds.
        public var clockAhead: Double?
        /// Whether it has been silent for longer than chance explains.
        public var suspect: Bool
        public var problem: String?

        public var isGood: Bool { connected && !suspect }

        init(_ member: GroupMember, seenFromLeader: Bool) {
            connected = member.connected ?? false
            roundTrip = member.roundTripMs.map { $0 / 1000 }
            clockAhead = member.offsetMs.map { (seenFromLeader ? $0 : -$0) / 1000 }
            suspect = member.suspect ?? false
            problem = member.problem
        }

        /// In a few words: `in touch, 1.2 ms there and back`, or what's wrong.
        public var words: String {
            if !connected { return problem.map { "not connected: \($0)" } ?? "not connected" }
            if suspect { return "connected, but quiet for longer than usual" }
            return roundTrip.map { "in touch, \(Self.milliseconds($0)) there and back" } ?? "in touch"
        }

        static func milliseconds(_ seconds: Double) -> String {
            let value = seconds * 1000
            if value < 0.05 { return "under 0.1 ms" }
            return String(format: value < 10 ? "%.1f ms" : "%.0f ms", value)
        }
    }

    /// The member that leads, or nil while they choose one.
    public var leader: Member? { members.first(where: \.leads) }

    public func member(_ id: String) -> Member? { members.first { $0.id == id } }
    public func member(onHost name: String) -> Member? { members.first { $0.host == name } }
    public func pipeline(_ name: String) -> SharedPipeline? { pipelines.first { $0.name == name } }
}

/// A pipeline that a group's members share: on standby, one member runs it and the others follow its state, ready to
/// take over; merged, each runs it, and takes in the others' state.
public struct SharedPipeline: Sendable, Equatable, Identifiable {
    public enum Way: String, Sendable {
        case standby
        case merged
    }

    public var name: String
    public var way: Way
    /// One for each member known to have it.
    public var copies: [Copy]

    public var id: String { name }

    /// The pipeline on one member.
    public struct Copy: Sendable, Equatable {
        public enum Part: Sendable, Equatable {
            /// It runs here for the group.
            case running
            /// It takes in each change, ready to take over.
            case following
            /// It doesn't run or follow yet.
            case waiting
            /// It runs here as it does on the others.
            case merging
        }

        /// The member's daemon's ID, the host it is in the Continuum if it's followed, and what it's called.
        public var member: String
        public var host: String?
        public var label: String
        public var part: Part
        /// While following: how many frames it's behind, each a saved change to the pipeline's state, once the runner says.
        public var behind: Int64?
        /// What the daemon says it's doing, while it's neither running nor following.
        public var note: String?
        /// While merging: whom it takes state from, by daemon ID.
        public var peers: [String: MergeStatus.Peer] = [:]
    }

    /// Two members' copies of it, and whether changes are getting across.
    public struct Tie: Sendable, Equatable {
        public var from: Copy
        public var to: Copy
        public var isGood: Bool

        /// What it joins, and how well, in sentences.
        public var sentences: String {
            switch to.part {
            case .following: return "\(from.label) runs it. \(to.label) \(PipelineStanding.readiness(to.behind))."
            case .waiting: return "\(from.label) runs it. \(to.label) isn't ready to take over\(to.note.map { ": \($0)" } ?? "")."
            case .running, .merging:
                if isGood { return "Both run it, and each takes in the other's state." }
                let broken = [(from, to), (to, from)].filter { $0.0.peers[$0.1.member]?.connected == false }
                return broken.map { "\($0.0.label) isn't merging with \($0.1.label)\($0.0.peers[$0.1.member]?.problem.map { ": \($0)" } ?? "")." }.joined(separator: " ")
            }
        }
    }

    public var runner: Copy? { copies.first { $0.part == .running } }

    public func copy(onHost name: String) -> Copy? { copies.first { $0.host == name } }

    /// What joins its copies: from the one that runs it to each of the others on standby, or between each two that merge.
    public var ties: [Tie] {
        switch way {
        case .standby:
            guard let runner else { return [] }
            return copies.filter { $0.member != runner.member }.map { Tie(from: runner, to: $0, isGood: $0.part == .following) }
        case .merged:
            return copies.indices.flatMap { first in
                copies[(first + 1)...].map { other in
                    let one = copies[first]
                    // Each takes the other's state over a connection of its own; one that hasn't said isn't held against it.
                    return Tie(from: one, to: other, isGood: one.peers[other.member]?.connected ?? true && other.peers[one.member]?.connected ?? true)
                }
            }
        }
    }
}

// MARK: Putting it together

/// What one member that Synesthesia follows says of its group.
@MainActor
private struct GroupReport {
    let host: MeepHost
    let status: GroupStatus

    init?(_ host: MeepHost, group: String) {
        guard let status = host.group, status.inGroup, status.group == group else { return nil }
        self.host = host
        self.status = status
    }

    /// Whether it's to be believed before `other`: the later term first, since terms only go up, then a host that can
    /// still be asked, then the leader's own.
    func comes(before other: GroupReport) -> Bool {
        if status.term != other.status.term { return status.term > other.status.term }
        if host.isReachable != other.host.isReachable { return host.isReachable }
        return status.state == .leader && other.status.state != .leader
    }
}

extension DaemonGroup {
    /// The group `id`, from what those of `hosts` that are in it say; nil when none is.
    @MainActor
    init?(id: String, hosts: [MeepHost]) {
        let reports = hosts.compactMap { GroupReport($0, group: id) }.sorted { $0.comes(before: $1) }
        guard let newest = reports.first else { return nil }
        let latest = reports.filter { $0.status.term == newest.status.term }
        let leading = latest.first { $0.status.state == .leader }
        let leader = leading?.status.daemon ?? latest.lazy.compactMap(\.status.leader).first
        let known = Dictionary(hosts.compactMap { host in (host.identity?.id ?? host.group?.daemon).map { ($0, host) } }, uniquingKeysWith: { first, _ in first })

        self.id = id
        term = newest.status.term
        pipelines = []
        let listed = (leading ?? newest).status.members
        members = listed.map { member in
            let host = known[member.id]
            // A machine can run more than one of them, so its name alone may not say which.
            let isAlone = !listed.contains { $0.id != member.id && $0.machine == member.machine }
            return Member(
                id: member.id, host: host?.name, label: host?.title ?? (isAlone ? member.machine : member.place), place: member.place, role: member.role,
                leads: member.id == leader,
                contact: member.id == leader ? nil : Self.contact(of: member.id, with: leader, leading: leading, reports: reports)
            )
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        pipelines = (standbyPipelines(reports) + mergedPipelines(reports)).map { pipeline in
            var pipeline = pipeline
            pipeline.copies.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            return pipeline
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// How a member and the leader are in touch: as the leader sees it, or as the member does when the leader isn't followed.
    @MainActor
    private static func contact(of member: String, with leader: String?, leading: GroupReport?, reports: [GroupReport]) -> Contact? {
        if let seen = leading?.status.members.first(where: { $0.id == member }), seen.connected != nil {
            return Contact(seen, seenFromLeader: true)
        }
        guard let own = reports.first(where: { $0.status.daemon == member }),
              let seen = own.status.members.first(where: { $0.id == leader }), seen.connected != nil else { return nil }
        return Contact(seen, seenFromLeader: false)
    }

    /// The pipelines on standby. One member runs each: the latest to say so, since one that's cut off may still say it
    /// does. When none says so, the one that runs it isn't followed, and it's the leader, which runs every one.
    @MainActor
    private func standbyPipelines(_ reports: [GroupReport]) -> [SharedPipeline] {
        Set(reports.flatMap { $0.status.standby.map(\.pipeline) }).map { name in
            var claim: (member: String, status: StandbyStatus)?
            var copies: [SharedPipeline.Copy] = []
            for report in reports {
                guard let status = report.status.standby.first(where: { $0.pipeline == name }) else { continue }
                if status.state == .active, claim == nil { claim = (report.status.daemon, status) }
                copies.append(copy(on: report.status.daemon, part: status.state == .following ? .following : .waiting, note: status.note))
            }
            if let runner = claim?.member ?? leader?.id {
                if let index = copies.firstIndex(where: { $0.member == runner }) {
                    if claim != nil { copies[index].part = .running }
                } else {
                    copies.append(copy(on: runner, part: .running))
                }
            }
            for follower in claim?.status.followers ?? [] {
                if let index = copies.firstIndex(where: { $0.member == follower.member }) {
                    copies[index].behind = follower.behind
                } else {
                    var other = copy(on: follower.member, called: follower.name, part: .following)
                    other.behind = follower.behind
                    copies.append(other)
                }
            }
            return SharedPipeline(name: name, way: .standby, copies: copies)
        }
    }

    /// The merged pipelines, on each member that says it runs one, and on those the others name.
    @MainActor
    private func mergedPipelines(_ reports: [GroupReport]) -> [SharedPipeline] {
        Set(reports.flatMap { $0.status.merging.map(\.pipeline) }).map { name in
            var copies: [SharedPipeline.Copy] = []
            for report in reports {
                guard let status = report.status.merging.first(where: { $0.pipeline == name }) else { continue }
                var here = copy(on: report.status.daemon, part: .merging, note: status.note)
                here.peers = Dictionary((status.peers ?? []).map { ($0.member, $0) }, uniquingKeysWith: { first, _ in first })
                copies.append(here)
            }
            for peer in copies.flatMap({ $0.peers.values }) where !copies.contains(where: { $0.member == peer.member }) {
                copies.append(copy(on: peer.member, called: peer.name, part: .merging))
            }
            return SharedPipeline(name: name, way: .merged, copies: copies)
        }
    }

    /// A pipeline's copy on a member, called what the member is; `name` is for one the group no longer lists.
    private func copy(on id: String, called name: String? = nil, part: SharedPipeline.Copy.Part, note: String? = nil) -> SharedPipeline.Copy {
        let member = member(id)
        return SharedPipeline.Copy(member: id, host: member?.host, label: member?.label ?? name ?? String(id.prefix(8)), part: part, note: note)
    }
}

extension Continuum {
    /// The groups its hosts' daemons are in, as they are now.
    public var groups: [DaemonGroup] {
        var ids: [String] = []
        for host in hosts {
            if let status = host.group, status.inGroup, let id = status.group, !ids.contains(id) { ids.append(id) }
        }
        return ids.compactMap { DaemonGroup(id: $0, hosts: hosts) }
    }
}

extension MeepHost {
    /// The group its daemon is in, from what every member that's followed says.
    public var daemonGroup: DaemonGroup? {
        guard let group, group.inGroup, let id = group.group else { return nil }
        return DaemonGroup(id: id, hosts: continuum?.hosts ?? [self])
    }

    /// Its place in its group, in a few words for its header: `leads its group of 3`, or `follows Ash`; nil when it isn't in one.
    public func place(in group: DaemonGroup?) -> String? {
        guard let group, let member = group.member(onHost: name) else { return nil }
        let size = group.members.count
        if member.leads { return size == 1 ? "leads a group of one" : "leads its group of \(size)" }
        guard let leader = group.leader else { return "its group is choosing a leader" }
        return member.role == "voter" ? "follows \(leader.label)" : "\(member.role), \(leader.label) leads"
    }

    /// Where a pipeline here stands among its group's copies of it, in words; nil when it isn't shared.
    public func standing(of pipeline: String, in group: DaemonGroup?) -> PipelineStanding? {
        guard let group, let shared = group.pipeline(pipeline), let copy = shared.copy(onHost: name) else { return nil }
        return PipelineStanding(copy, of: shared, in: group)
    }

    public func standing(of pipeline: String) -> PipelineStanding? {
        standing(of: pipeline, in: daemonGroup)
    }
}

/// Where a pipeline stands among its group's copies of it, in the words the canvas, the cards and Claude's tools use.
public struct PipelineStanding: Sendable, Equatable {
    /// A few words, for a line that has others beside them.
    public let short: String
    /// Sentences: who runs it, and how ready the others are.
    public let sentences: String
    /// Whether something keeps the group from sharing it as it should.
    public let isTroubled: Bool

    init(_ copy: SharedPipeline.Copy, of shared: SharedPipeline, in group: DaemonGroup) {
        let others = shared.copies.filter { $0.member != copy.member }
        switch copy.part {
        case .running:
            let ready = others.filter { $0.part == .following }
            isTroubled = ready.isEmpty
            short = ready.isEmpty ? "no copy ready" : "copy on \(Self.list(ready.map(\.label)))"
            var words = ["This host runs it for its group."]
            if ready.isEmpty {
                words.append("No other member is following it, so none could take over from here.")
            } else {
                words += ready.map { "\($0.label) \(Self.readiness($0.behind))." }
            }
            words += others.filter { $0.part == .waiting }.map { "\($0.label) isn't ready to take over\($0.note.map { ": \($0)" } ?? "")." }
            sentences = words.joined(separator: " ")
        case .following:
            let runner = shared.runner?.label
            isTroubled = runner == nil
            short = runner.map { "standby for \($0)" } ?? "on standby: no member runs it now"
            sentences = (runner.map { "On standby: \($0) runs it. This host \(Self.readiness(copy.behind))." }
                ?? "On standby, and no member runs it now: the group is choosing a leader.") + " Its counts stay at 0 here."
        case .waiting:
            // Not ready to take over, and why: a witness never will be, which is as it should be.
            isTroubled = group.member(copy.member)?.role == "voter"
            short = shared.runner.map { "not following \($0.label)" } ?? "standby, waiting"
            sentences = "On standby, but not ready to take over\(copy.note.map { ": \($0)" } ?? "")."
                + (shared.runner.map { " \($0.label) runs it." } ?? "") + " Its counts stay at 0 here."
        case .merging:
            let broken = shared.ties.filter { !$0.isGood && ($0.from.member == copy.member || $0.to.member == copy.member) }
                .map { $0.from.member == copy.member ? $0.to : $0.from }
            let merged = others.filter { other in !broken.contains { $0.member == other.member } }
            isTroubled = !broken.isEmpty
            short = merged.isEmpty ? "merged with none" : "merged with \(Self.list(merged.map(\.label)))"
            var words: [String] = []
            if !merged.isEmpty {
                words.append("Merged: \(Self.list(merged.map(\.label))) \(merged.count == 1 ? "runs" : "run") it too, and they keep its state between them.")
            } else if broken.isEmpty {
                words.append("Merged, but no other member runs it yet.")
            }
            words += broken.map { "It isn't merging with \($0.label)\(copy.peers[$0.member]?.problem.map { ": \($0)" } ?? "")." }
            sentences = words.joined(separator: " ")
        }
    }

    /// How ready a follower is to take over, after its name.
    static func readiness(_ behind: Int64?) -> String {
        switch behind {
        case nil: "is ready to take over"
        case 0?: "is ready to take over, with every change to its state so far"
        case 1?: "is ready to take over, 1 change to its state behind"
        case let behind?: "is ready to take over, \(behind.formatted()) changes to its state behind"
        }
    }

    static func list(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
