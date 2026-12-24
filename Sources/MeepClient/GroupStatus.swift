import Foundation

// A daemon's Raft group as `GET /raft` gives it, mirroring Meep2's `src/Meep2.Client/Contracts/Raft.cs`: the daemons
// that keep one log between them, choose a leader, and share pipelines through it. There's no subscription to it, so
// it's asked for every few seconds.

/// The group a daemon is in, as that daemon sees it. Each member has its own view: the leader's says how far the others
/// have got, and one that's cut off may still say what was true before.
public struct GroupStatus: Codable, Sendable, Equatable {
    /// The daemon's ID, which is its member ID, and its host's in a subscription's `hello`.
    public var daemon: String
    /// Whether it's in a group. When it isn't, everything below is empty, but `problem` may say why.
    public var inGroup: Bool
    public var group: String?
    /// What it is in Raft now.
    public var state: GroupState?
    /// The term it's in: it goes up with each election, so of two members that disagree, the one in the later term is right.
    public var term: Int64
    /// The member it takes to lead, if it knows of one.
    public var leader: String?
    /// The last entry of the group's log it knows a majority holds, the last it has applied, and the last in its own log.
    public var commit: Int64
    public var applied: Int64
    public var lastIndex: Int64
    public var heartbeatMs: Int
    public var electionMs: Int
    public var members: [GroupMember]
    /// Why Raft isn't running there, such as a damaged log.
    public var problem: String?
    /// The standby pipelines it has: those it runs, and those it follows.
    public var standby: [StandbyStatus]
    /// The merged pipelines it runs, and whom each merges with.
    public var merging: [MergeStatus]

    public init(
        daemon: String, group: String? = nil, state: GroupState? = nil, term: Int64 = 0, leader: String? = nil, members: [GroupMember] = [],
        standby: [StandbyStatus] = [], merging: [MergeStatus] = [], problem: String? = nil
    ) {
        self.daemon = daemon
        inGroup = group != nil
        self.group = group
        self.state = state
        self.term = term
        self.leader = leader
        commit = 0
        applied = 0
        lastIndex = 0
        heartbeatMs = 200
        electionMs = 2000
        self.members = members
        self.problem = problem
        self.standby = standby
        self.merging = merging
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        daemon = try values.decode(String.self, forKey: .daemon)
        inGroup = try values.decode(Bool.self, forKey: .inGroup)
        group = try values.decodeIfPresent(String.self, forKey: .group)
        state = try values.decodeIfPresent(GroupState.self, forKey: .state)
        term = try values.decodeIfPresent(Int64.self, forKey: .term) ?? 0
        leader = try values.decodeIfPresent(String.self, forKey: .leader)
        commit = try values.decodeIfPresent(Int64.self, forKey: .commit) ?? 0
        applied = try values.decodeIfPresent(Int64.self, forKey: .applied) ?? 0
        lastIndex = try values.decodeIfPresent(Int64.self, forKey: .lastIndex) ?? 0
        heartbeatMs = try values.decodeIfPresent(Int.self, forKey: .heartbeatMs) ?? 0
        electionMs = try values.decodeIfPresent(Int.self, forKey: .electionMs) ?? 0
        members = try values.decodeIfPresent([GroupMember].self, forKey: .members) ?? []
        problem = try values.decodeIfPresent(String.self, forKey: .problem)
        // Daemons from before groups shared pipelines leave these out.
        standby = try values.decodeIfPresent([StandbyStatus].self, forKey: .standby) ?? []
        merging = try values.decodeIfPresent([MergeStatus].self, forKey: .merging) ?? []
    }
}

/// What a member is in Raft now, as Meep2 writes it.
public enum GroupState: String, Codable, Sendable {
    case follower
    /// Asking whether it could win an election before it starts one.
    case preCandidate = "pre-candidate"
    case candidate
    case leader
    case unknown

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One member of a group, as another sees it.
public struct GroupMember: Codable, Sendable, Equatable {
    /// Its daemon's ID.
    public var id: String
    /// As Meep2 writes it: `voter`, `witness`, or `learner (to be a voter)`.
    public var role: String
    /// Where the others reach it, as in `meep://strawberry.local:7380/@raft`.
    public var address: String
    /// The key its peer identity proves itself with.
    public var key: String?
    /// Whether it's the daemon that was asked, and whether that daemon takes it to lead.
    public var isSelf: Bool?
    public var leader: Bool?
    /// From the leader: how far its log is known to match, and how it's being brought up to date (`probe`,
    /// `replicate` or `snapshot`).
    public var match: Int64?
    public var progress: String?
    /// Whether the daemon that was asked has a connection open to it; nil for itself.
    public var connected: Bool?
    /// How far its clock is ahead of the asked daemon's, give or take half the round trip, and the shortest round trip
    /// to it in the last minute, in milliseconds.
    public var offsetMs: Double?
    public var roundTripMs: Double?
    /// How unlikely its silence is, as phi-accrual measures it, and whether that has passed 8. It's only reported: it
    /// starts no election.
    public var phi: Double?
    public var suspect: Bool?
    /// The last problem connecting to it, while the connection isn't open.
    public var problem: String?

    public init(
        id: String, role: String = "voter", address: String, isSelf: Bool? = nil, leader: Bool? = nil, match: Int64? = nil,
        connected: Bool? = nil, offsetMs: Double? = nil, roundTripMs: Double? = nil, suspect: Bool? = nil, problem: String? = nil
    ) {
        self.id = id
        self.role = role
        self.address = address
        self.isSelf = isSelf
        self.leader = leader
        self.match = match
        self.connected = connected
        self.offsetMs = offsetMs
        self.roundTripMs = roundTripMs
        self.suspect = suspect
        self.problem = problem
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, address, key, isSelf = "self", leader, match, progress, connected, offsetMs, roundTripMs, phi, suspect, problem
    }

    /// Whether it votes, and so can lead, and run or follow a standby pipeline.
    public var isVoter: Bool { role == "voter" }
    /// Whether it votes but holds nothing that runs: it breaks ties.
    public var isWitness: Bool { role == "witness" }

    /// Where it's reached, for people: `strawberry.local:7380`.
    public var place: String {
        let rest = address.range(of: "://").map { address[$0.upperBound...] } ?? address[...]
        return String(rest.prefix { $0 != "/" })
    }

    /// The machine's name from its address, without its port or `.local`: `strawberry`.
    public var machine: String {
        var name = place
        if let colon = name.lastIndex(of: ":"), !name[colon...].contains("]") { name = String(name[..<colon]) }
        return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
    }
}

/// A standby pipeline on one member: one runs it, and the others follow its state, ready to take over.
public struct StandbyStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// It runs here.
        case active
        case following
        /// Neither yet: `note` says for what.
        case waiting
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var pipeline: String
    public var state: State
    /// While it runs here, the term it runs in.
    public var term: Int64?
    /// The last frame of its state written or applied here: each frame is a saved change.
    public var epoch: Int64?
    public var sequence: Int64?
    /// While following, the member it follows, by its host.
    public var leader: String?
    /// While it doesn't run here, what it's doing, for people.
    public var note: String?
    /// While it runs here, who follows it.
    public var followers: [Follower]?

    public struct Follower: Codable, Sendable, Equatable {
        /// The member's ID, and its host's name.
        public var member: String
        public var name: String
        public var epoch: Int64?
        public var sequence: Int64?
        /// How many frames it's behind, when that can be told.
        public var behind: Int64?
        public var ackedMsAgo: Int64?

        public init(member: String, name: String, behind: Int64? = nil, ackedMsAgo: Int64? = nil) {
            self.member = member
            self.name = name
            self.behind = behind
            self.ackedMsAgo = ackedMsAgo
        }
    }

    public init(pipeline: String, state: State, leader: String? = nil, note: String? = nil, followers: [Follower]? = nil) {
        self.pipeline = pipeline
        self.state = state
        self.leader = leader
        self.note = note
        self.followers = followers
    }
}

/// A merged pipeline on one member: every member runs it, and each takes in the others' state.
public struct MergeStatus: Codable, Sendable, Equatable {
    public var pipeline: String
    /// Whom it merges with, for people.
    public var note: String?
    /// How many members pull its state from here now.
    public var serving: Int?
    public var peers: [Peer]?

    public struct Peer: Codable, Sendable, Equatable {
        public var member: String
        public var name: String
        /// Whether it's connected and has taken the member's whole state.
        public var connected: Bool
        public var heardMsAgo: Int64?
        /// How many of its entries have been merged here since the daemon started.
        public var merged: Int64?
        /// Why it isn't merging, for people.
        public var problem: String?
        /// Whether it owns keys, as a voter does.
        public var owner: Bool?

        public init(member: String, name: String, connected: Bool, heardMsAgo: Int64? = nil, merged: Int64? = nil, problem: String? = nil, owner: Bool? = nil) {
            self.member = member
            self.name = name
            self.connected = connected
            self.heardMsAgo = heardMsAgo
            self.merged = merged
            self.problem = problem
            self.owner = owner
        }
    }

    public init(pipeline: String, note: String? = nil, serving: Int? = nil, peers: [Peer]? = nil) {
        self.pipeline = pipeline
        self.note = note
        self.serving = serving
        self.peers = peers
    }
}
