import Foundation

/// A version of Meep, as a daemon or `meep` gives it: `2.0.60`, where the last number counts the merges to Meep2's
/// `main`, or on another branch its commits. So different versions are different builds, but two builds can share one:
/// ``MeepBuild`` tells those apart by their commits.
public struct MeepVersion: Sendable, Hashable, CustomStringConvertible {
    public let description: String

    /// Nil for what isn't a version, such as a simulated host's.
    public init?(_ text: String) {
        // Without the commit an assembly's version can end with.
        let version = text.prefix { $0 != "+" }.trimmingCharacters(in: .whitespaces)
        guard version.first?.isNumber == true, version.contains(".") else { return nil }
        description = version
    }

    /// The version in what `meep --version` prints: `meep 2.0.60 on .NET 11.0.1`.
    public init?(printed text: String) {
        guard let word = text.split(whereSeparator: \.isWhitespace).first(where: { $0.first?.isNumber == true }) else { return nil }
        self.init(String(word))
    }

    /// Every build before Meep2 fa6b467 said `1.0.0`.
    private var isBeforeNumbering: Bool { description.hasPrefix("1.") }
    /// A build made without git, from a source archive, says `2.0.0`.
    private var isUnnumbered: Bool { description == "2.0.0" }

    /// What two versions say about whether they're the same build.
    public enum Comparison: Sendable, Equatable {
        /// The same version, so most likely the same build.
        case same
        case different
        /// They don't tell: one isn't known, or was given to more builds than one.
        case unknown
    }

    public static func compare(_ one: MeepVersion?, _ other: MeepVersion?) -> Comparison {
        guard let one, let other else { return .unknown }
        if one.isBeforeNumbering != other.isBeforeNumbering { return .different }
        if one.isBeforeNumbering || one.isUnnumbered || other.isUnnumbered { return .unknown }
        return one == other ? .same : .different
    }
}

extension MeepVersion {
    /// Whether it's `other` or later, going by the numbers. False when either isn't all numbers.
    public func isAtLeast(_ other: String) -> Bool {
        func numbers(_ text: String) -> [Int]? {
            let parts = text.split(separator: ".").map { Int($0) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }
        }
        guard let mine = numbers(description), let theirs = numbers(other) else { return false }
        return !mine.lexicographicallyPrecedes(theirs)
    }
}

/// Which build of Meep a program is: its version and, from Meep2 2497ba4, the commit it was built from, which
/// tells apart builds that share a version.
public struct MeepBuild: Sendable, Hashable, CustomStringConvertible {
    public let version: MeepVersion
    /// In full. Nil from an older Meep, or one built without git.
    public let commit: String?
    /// Whether it was built with changes that weren't in its commit.
    public let uncommitted: Bool

    public init(_ version: MeepVersion, commit: String? = nil, uncommitted: Bool = false) {
        self.version = version
        self.commit = commit
        self.uncommitted = uncommitted
    }

    /// As a daemon or a language server gives it. Nil when it gives no version, as a simulated host doesn't.
    public init?(version: String?, commit: String?, uncommitted: Bool?) {
        guard let version = version.flatMap({ MeepVersion($0) }) else { return nil }
        self.init(version, commit: commit, uncommitted: uncommitted ?? false)
    }

    public var description: String { version.description }

    /// With its commit, when it says: `2.0.74 at bdef38a`.
    public var inFull: String {
        guard let commit else { return description }
        return "\(description) at \(commit.prefix(7))\(uncommitted ? " with uncommitted changes" : "")"
    }

    /// Whether two are the same build: by their commits when both say, and otherwise as far as their versions can tell.
    public static func compare(_ one: MeepBuild?, _ other: MeepBuild?) -> MeepVersion.Comparison {
        guard let one, let other else { return .unknown }
        guard let first = one.commit, let second = other.commit else { return MeepVersion.compare(one.version, other.version) }
        if first != second || one.uncommitted != other.uncommitted { return .different }
        // The same commit, but each with changes nobody can see.
        return one.uncommitted ? .unknown : .same
    }

    /// Whether it's certainly the same build: both from the same commit, with nothing changed since.
    public func isExactly(_ other: MeepBuild?) -> Bool {
        commit != nil && commit == other?.commit && Self.compare(self, other) == .same
    }
}
