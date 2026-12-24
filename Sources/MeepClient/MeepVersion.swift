import Foundation

/// A version of Meep, as a daemon or `meep` gives it: `2.0.60`, where the last number counts the merges to Meep2's
/// `main`, or on another branch its commits. So different versions are different builds, but two builds can share one.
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
