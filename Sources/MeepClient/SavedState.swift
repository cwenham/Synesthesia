import Foundation

/// What a pipeline has saved, so a restart carries on from there: `GET /pipelines/{name}/state`. A daemon writes a
/// running pipeline's state before it answers, so ask only while it's shown, and not often. Needs
/// `meep.state.read` for the pipeline (``StatePermission``).
public struct SavedState: Codable, Sendable, Equatable {
    public var pipeline: String
    /// Its folder on the host.
    public var folder: String
    public var running: Bool
    /// Each module's containers, in the order of its text.
    public var containers: [SavedContainer]
    /// What's kept from modules taken out of it, in case they're put back, oldest first.
    public var setAside: [StateSetAside]
    /// When its newest snapshot was written.
    public var snapshot: Date?
    /// What reading it found to say, such as a damaged file kept aside.
    public var notices: [String]

    public init(
        pipeline: String, folder: String = "", running: Bool = true, containers: [SavedContainer] = [], setAside: [StateSetAside] = [],
        snapshot: Date? = nil, notices: [String] = []
    ) {
        self.pipeline = pipeline
        self.folder = folder
        self.running = running
        self.containers = containers
        self.setAside = setAside
        self.snapshot = snapshot
        self.notices = notices
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        pipeline = try fields.decode(String.self, forKey: .pipeline)
        folder = try fields.decodeIfPresent(String.self, forKey: .folder) ?? ""
        running = try fields.decodeIfPresent(Bool.self, forKey: .running) ?? false
        containers = try fields.decodeIfPresent([SavedContainer].self, forKey: .containers) ?? []
        setAside = try fields.decodeIfPresent([StateSetAside].self, forKey: .setAside) ?? []
        snapshot = try fields.decodeIfPresent(Date.self, forKey: .snapshot)
        notices = try fields.decodeIfPresent([String].self, forKey: .notices) ?? []
    }

    /// Bytes its modules' entries take to write, without what's set aside.
    public var bytes: Int64 { containers.reduce(0) { $0 + $1.bytes } }
}

/// The state of modules taken out of a pipeline at one time.
public struct StateSetAside: Codable, Sendable, Equatable {
    public var since: Date
    /// When it's forgotten, unless they're put back.
    public var until: Date
    /// Their containers, by the numbers the modules had.
    public var containers: [SavedContainer]

    public init(since: Date, until: Date, containers: [SavedContainer]) {
        self.since = since
        self.until = until
        self.containers = containers
    }
}

/// One thing a module saves, such as an Expect's `keys` or a Batch's `held` messages.
public struct SavedContainer: Codable, Sendable, Equatable {
    /// What kind it is, which decides whether it merges with other daemons'.
    public enum Kind: String, Codable, Sendable {
        /// Entries by key, or one value, which stay on this daemon.
        case map, value
        /// Counts each daemon adds to, or values the latest write wins, which merge.
        case counters, latest
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }

        public var merges: Bool { self == .counters || self == .latest }
    }

    /// The module's number in the text, not its key.
    public var module: Int
    public var verb: String
    public var inflection: String?
    /// As the module opened it.
    public var name: String
    public var count: Int
    /// What its entries take to write.
    public var bytes: Int64
    /// One more for each change written.
    public var version: Int64
    public var changed: Date
    /// What must stay the same for its entries still to fit, as in `by=msg.Topic`.
    public var shape: String?
    /// While the pipeline runs there.
    public var kind: Kind?
    /// For one that merges: how many daemons have written to it, how many removals it remembers, and how many of its
    /// keys this daemon answers for.
    public var writers: Int?
    public var tombstones: Int?
    public var ownedHere: Int?
    /// Its entries, only when asked for.
    public var entries: [SavedEntry]?

    public init(
        module: Int, verb: String, inflection: String? = nil, name: String, count: Int, bytes: Int64, version: Int64 = 1, changed: Date,
        shape: String? = nil, kind: Kind? = nil, writers: Int? = nil, entries: [SavedEntry]? = nil
    ) {
        self.module = module
        self.verb = verb
        self.inflection = inflection
        self.name = name
        self.count = count
        self.bytes = bytes
        self.version = version
        self.changed = changed
        self.shape = shape
        self.kind = kind
        self.writers = writers
        self.entries = entries
    }
}

/// One entry of a container: real content, such as a message it holds whole.
public struct SavedEntry: Codable, Sendable, Equatable {
    /// Empty for a container that holds one value.
    public var key: String
    /// Numbers, text, lists and fields as they are, and each message as a tap shows it.
    public var value: JSONValue
    public var written: Date

    public init(key: String, value: JSONValue, written: Date) {
        self.key = key
        self.value = value
        self.written = written
    }
}

/// A daemon's state machines: `GET /machines`. They belong to the daemon, or to its group, and every pipeline there
/// shares them. Needs `meep.state.read` for `machines` (``StatePermission``).
public struct MachineList: Codable, Sendable, Equatable {
    /// Where they're kept: `this daemon`, or `group` and its ID.
    public var store: String
    public var models: [MachineModel]
    public var machines: [Machine]

    public init(store: String = "this daemon", models: [MachineModel] = [], machines: [Machine] = []) {
        self.store = store
        self.models = models
        self.machines = machines
    }

    /// Whether every member of a group has the same ones.
    public var isShared: Bool { store.hasPrefix("group") }
}

/// A `machine` block some pipeline loaded.
public struct MachineModel: Codable, Sendable, Equatable {
    public var name: String
    public var hash: String
    /// Which pipeline, on which daemon, loaded it last: `lamps on 6cb0b634-…`.
    public var by: String

    public init(name: String, hash: String = "", by: String) {
        self.name = name
        self.hash = hash
        self.by = by
    }

    /// Who loaded it, read from ``by``: a pipeline, and its daemon's ID or its host's name.
    public struct Loader: Sendable, Equatable {
        public var pipeline: String
        public var daemon: String?
    }

    public var loadedBy: Loader {
        guard let on = by.range(of: " on ", options: .backwards) else { return Loader(pipeline: by) }
        return Loader(pipeline: String(by[..<on.lowerBound]), daemon: String(by[on.upperBound...]))
    }
}

/// Where one machine is.
public struct Machine: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var model: String
    public var name: String
    /// Its state, with those it's inside of first: `radio:station2`.
    public var value: String
    public var moves: Int64
    /// When it last moved.
    public var since: Date

    public init(model: String, name: String, value: String, moves: Int64, since: Date) {
        self.model = model
        self.name = name
        self.value = value
        self.moves = moves
        self.since = since
    }

    public var id: String { "\(model)/\(name)" }
}

/// What reading saved state takes. A daemon doesn't list it in `GET /`, so a client finds out by asking.
public enum StatePermission {
    /// Every pipeline's saved state and the daemon's machines; `meep.state.read:orders` is one pipeline's.
    public static let read = "meep.state.read"
    /// What it lets a client do, for people.
    public static let meaning = "read what pipelines have saved, messages they hold included, and where state machines are"
}
