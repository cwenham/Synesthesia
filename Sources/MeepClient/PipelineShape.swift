/// What a pipeline's graph says of its shape, for drawing it by the convention Meep2's drawings share
/// (`docs/drawing-pipelines.md` there): which Taps are on which module, and what crosses the pipeline's edge.

/// The Taps of one kind on one module: the plain ones, or those with `@errors`, which are counted apart, so listening
/// to a module's errors as well as its messages isn't held against it.
public struct TapGroup: Sendable, Equatable {
    /// The key of the module they tap.
    public var tapped: String
    /// Where that module comes among those tapped, from 0, so each can have a colour of its own.
    public var place: Int
    /// Whether they're the ones with `@errors`.
    public var takesErrors: Bool
    /// The links to them, and the Taps themselves, by key, in the order the graph gives them.
    public var links: [String]
    public var taps: [String]

    /// How much of a tangle they are, from 0 to 1. One Tap can hold every branch that listens to a module, and a second
    /// is let off; each past that adds a quarter.
    public var tangle: Double { min(1, max(0, Double(taps.count - 2) / 4)) }

    /// What's wrong and how to put it right, when there are too many, calling the tapped module `name`.
    public func advice(for name: String) -> String? {
        guard tangle > 0 else { return nil }
        let kind = takesErrors ? "Taps with @errors" : "Taps"
        return "\(name) has \(taps.count) \(kind), so their lines turn brown. Their branches could all sit under one Tap \(name)\(takesErrors ? " @errors" : "")."
    }
}

/// What comes in to a pipeline at an inlet, or goes out of it at an outlet.
public struct EdgeCrossing: Sendable, Equatable {
    /// The inlet's or outlet's key.
    public var module: String
    public var isInward: Bool
    /// The message types that cross there, such as `HttpRequest`.
    public var types: String

    public init(module: String, isInward: Bool, types: String) {
        self.module = module
        self.isInward = isInward
        self.types = types
    }
}

extension PipelineGraph {
    /// The Taps on each module, grouped by module and kind, in the order the links give the modules.
    public var tapGroups: [TapGroup] {
        let modules = Dictionary(modules.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var places: [String: Int] = [:]
        var groups: [TapGroup] = []
        for link in links {
            guard let tap = modules[link.to], tap.verbRole == .tap, tap.under != link.from else { continue }
            let place = places[link.from] ?? places.count
            places[link.from] = place
            let takesErrors = link.linkPort == .errors
            if let index = groups.firstIndex(where: { $0.place == place && $0.takesErrors == takesErrors }) {
                groups[index].links.append(link.key)
                groups[index].taps.append(link.to)
            } else {
                groups.append(TapGroup(tapped: link.from, place: place, takesErrors: takesErrors, links: [link.key], taps: [link.to]))
            }
        }
        return groups
    }

    /// What each inlet brings in and each outlet sends out: an inlet's outgoing links say what came in, and an outlet's
    /// incoming ones what goes out.
    public var edgeCrossings: [EdgeCrossing] {
        var into: [String: [GraphLink]] = [:]
        var outOf: [String: [GraphLink]] = [:]
        for link in links {
            into[link.to, default: []].append(link)
            outOf[link.from, default: []].append(link)
        }
        return modules.compactMap { module in
            switch module.verbRole {
            case .inlet: EdgeCrossing(module: module.key, isInward: true, types: Self.typesCarried(by: outOf[module.key] ?? []))
            case .outlet: EdgeCrossing(module: module.key, isInward: false, types: Self.typesCarried(by: into[module.key] ?? []))
            default: nil
            }
        }
    }

    /// The message types `links` carry, as a label: without `ErrorMessage`, which any link can carry, unless it's all they
    /// carry, and with an ellipsis when the loader can't name them all.
    public static func typesCarried(by links: [GraphLink]) -> String {
        var types: [String] = []
        for type in links.flatMap(\.types) where !types.contains(type) { types.append(type) }
        let named = types.filter { $0 != "ErrorMessage" }
        var shown = named.isEmpty ? types : named
        if links.contains(where: \.undeclared) { shown.append("…") }
        return shown.isEmpty ? "Message" : shown.joined(separator: " | ")
    }
}
