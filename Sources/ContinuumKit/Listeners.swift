import MeepClient

/// A place where one of a host's pipelines is listening now: the module that listens, what it serves there, and who can
/// reach it.
@MainActor
public struct Listener: Identifiable {
    public let bound: ListenAddress
    public let host: MeepHost
    public nonisolated let id: String

    init(_ bound: ListenAddress, on host: MeepHost) {
        self.bound = bound
        self.host = host
        id = "\(bound.pipeline)/\(bound.module)/\(bound.address)"
    }

    /// The module's address, to show it by.
    public var address: MeepAddress { host.address.pipeline(bound.pipeline).module(bound.module) }
    public var module: MeepModule? { host.pipeline(bound.pipeline)?.module(bound.module) }

    /// Whether it's a pipeline's own MCP server, whose tools the pipeline answers.
    public var isMCP: Bool { bound.protocol?.lowercased() == "mcp" }

    /// What it serves, in a word: the protocol its module names, or the one its address says.
    public var serves: String {
        if let named = bound.protocol { return named.uppercased() }
        return switch NetworkAddress.address(bound.address)?.scheme {
        case "http"?: "HTTP"
        case "https"?: "HTTPS"
        case "ws"?, "wss"?: "WebSocket"
        case "tcp"?: "TCP"
        case "meep"?: "Meep"
        case let other?: other
        case nil: "—"
        }
    }

    /// Who can reach the address it's bound to, before any firewall.
    public enum Reach: Sendable, Equatable {
        /// Programs on its own machine.
        case itsMachine
        /// Anything on a network its machine is on.
        case itsNetworks
        /// Anything that can reach this one of its machine's addresses.
        case one(String)
    }

    public var reach: Reach? {
        guard let host = NetworkAddress.address(bound.address)?.host else { return nil }
        if NetworkAddress.isLoopback(host) { return .itsMachine }
        return NetworkAddress.isWildcard(host) ? .itsNetworks : .one(host)
    }

    /// For people: who can reach it.
    public var reachWords: String {
        switch reach {
        case .itsMachine?: "\(host.title) only"
        case .itsNetworks?: "any network"
        case .one(let address)?: "through \(address)"
        case nil: "—"
        }
    }

    /// Messages a second it takes: from the places it hears from while they're followed, or else what its module makes
    /// of them while that's counted. Nil when neither is.
    public var rate: Double? {
        guard host.isReachable, let module else { return nil }
        if module.placeKind == .arrivals, module.placesFollowed { return module.places.values.reduce(0) { $0 + $1.rate("received") } }
        guard let pipeline = host.pipeline(bound.pipeline), pipeline.detail >= .modules else { return nil }
        return module.rates[.emitted]
    }
}

extension MeepHost {
    /// Where its pipelines are listening now, their own MCP servers first.
    public var listeners: [Listener] {
        let all = listens.map { Listener($0, on: self) }.sorted {
            ($0.bound.pipeline, $0.bound.label, $0.bound.address) < ($1.bound.pipeline, $1.bound.label, $1.bound.address)
        }
        return all.filter(\.isMCP) + all.filter { !$0.isMCP }
    }
}
