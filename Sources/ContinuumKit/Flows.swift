import FlowKit
import Foundation
import MeepClient

// Flows between pipelines, and the boundary (design, section 3), from what Meep2 a5de139 gives: each Listen's arrivals
// by origin or client address, each Fetch's and Send's destinations by endpoint with which are Meep hosts (`peers`),
// the clients' names, and the addresses Fetches and Sends declare (`sends`). Its report's "What a client has to do" is
// the contract: Synesthesia matches addresses itself, and never works out Meeplang.

/// The parts of a network address: a Listen's or a Send's (`http://studio.local:8080/in/`), or an endpoint as
/// destinations are keyed (`studio.local:8080`).
public struct NetworkAddress: Sendable, Hashable {
    public enum Family: Sendable, Hashable {
        /// HTTP and WebSocket, which can share a port.
        case web
        case tcp
        case other(String)
    }

    /// `http`, `https`, `ws`, `wss`, `tcp` or `meep`; nil for an endpoint, which says only where.
    public var scheme: String?
    /// In lower case, without an IPv6 address's brackets.
    public var host: String
    public var port: Int?
    /// From its first `/`, without the query; nil for an endpoint or TCP.
    public var path: String?
    /// For an address worked out for each message: the path is only known this far.
    public var pathIsPartial = false

    public var family: Family? {
        switch scheme {
        case nil: nil
        case "http", "https", "ws", "wss": .web
        case "tcp": .tcp
        case let other?: .other(other)
        }
    }

    /// An endpoint, `host:port` or `[v6]:port`.
    public static func endpoint(_ text: String) -> NetworkAddress? {
        let (host, port) = splitHostPort(text)
        guard !host.isEmpty, let port else { return nil }
        return NetworkAddress(scheme: nil, host: host, port: port, path: nil)
    }

    /// A Listen's or a Send's address. One worked out for each message is read as far as its first `{`; nil when
    /// that leaves no host.
    public static func address(_ text: String, computed: Bool = false) -> NetworkAddress? {
        var literal = text.trimmingCharacters(in: .whitespaces)
        if literal.hasPrefix("\""), literal.count > 1 { literal.removeFirst() }
        if literal.hasSuffix("\"") { literal.removeLast() }
        var partial = false
        if computed || literal.contains("{"), let brace = literal.firstIndex(of: "{") {
            literal = String(literal[..<brace])
            partial = true
        }
        guard let schemeEnd = literal.range(of: "://") else { return nil }
        let scheme = literal[..<schemeEnd.lowerBound].lowercased()
        let rest = literal[schemeEnd.upperBound...]
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        // A brace inside the authority leaves the host or port unknown.
        if partial, authorityEnd == rest.endIndex { return nil }
        let (host, explicitPort) = splitHostPort(String(rest[..<authorityEnd]))
        guard !host.isEmpty else { return nil }
        let port = explicitPort ?? usualPort(of: scheme)
        var path: String?
        var pathIsPartial = false
        if scheme != "tcp" {
            let remainder = rest[authorityEnd...]
            let queryStart = remainder.firstIndex { $0 == "?" || $0 == "#" }
            path = queryStart.map { String(remainder[..<$0]) } ?? String(remainder)
            if path?.isEmpty ?? true { path = "/" }
            // Cut inside the path, its end is unknown; cut in the query, the path is whole.
            pathIsPartial = partial && queryStart == nil
        }
        return NetworkAddress(scheme: scheme, host: host, port: port, path: path, pathIsPartial: pathIsPartial)
    }

    /// The port an address means when it gives none, as Meep2's `Peers.EndpointOf` has it.
    private static func usualPort(of scheme: String) -> Int? {
        switch scheme {
        case "https", "wss": 443
        case "http", "ws": 80
        case "meep": 7380
        default: nil
        }
    }

    private static func splitHostPort(_ text: String) -> (String, Int?) {
        let text = text.lowercased()
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            let host = String(text[text.index(after: text.startIndex)..<close])
            let after = text[text.index(after: close)...]
            return (host, after.hasPrefix(":") ? Int(after.dropFirst()) : nil)
        }
        // A bare IPv6 address has several colons and no port.
        if text.filter({ $0 == ":" }).count > 1 { return (text, nil) }
        guard let colon = text.lastIndex(of: ":") else { return (text, nil) }
        return (String(text[..<colon]), Int(text[text.index(after: colon)...]))
    }

    /// `localhost`, `::1` or any of 127.0.0.0/8: this machine, whichever it is.
    public static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    /// A Listen bound to every address the machine has.
    public static func isWildcard(_ host: String) -> Bool {
        ["0.0.0.0", "::", "*", "+", ""].contains(host)
    }

    public static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// The domain a name belongs to, for grouping the boundary's endpoints: `api.example.com` is `example.com`,
    /// `shop.example.co.uk` is `example.co.uk`. Addresses and single names are their own.
    public static func domain(of name: String) -> String {
        let host = name.lowercased()
        guard !isIPAddress(host) else { return host }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let second = labels[labels.count - 2]
        let last = labels[labels.count - 1]
        if last.count == 2, ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"].contains(second) {
            return labels.suffix(3).joined(separator: ".")
        }
        return labels.suffix(2).joined(separator: ".")
    }
}

/// A flow between two pipelines' modules, on one host or across hosts: a Fetch or Send reaching a Listen.
public struct MeshFlow: Identifiable, Sendable, Equatable {
    /// `<from> > <to>`.
    public var id: String
    /// The Fetch or Send: a module on a host Synesthesia follows.
    public var from: MeepAddress
    /// The Listen; or its host alone, when its destinations say it's that host but not which Listen.
    public var to: MeepAddress
    public var fromLabel: String
    public var toLabel: String
    /// Its address matches the Listen's: a guess, which works before anything runs. Drawn dashed until observed.
    public var declared: Bool
    /// Messages were seen to cross: an arrival by origin, or a destination that says it's Meep.
    public var observed: Bool
    /// Seen only by address, as over TCP, which carries no origin.
    public var byAddress: Bool
    /// Messages sent along it so far, for single particles.
    public var count: Int64
    /// Messages a second along it, and replies back.
    public var rate: Double
    public var replies: Double
    /// Failures (5xx, no answer) and rejections (4xx) a second.
    public var failed: Double
    public var rejected: Double
    /// Bytes a second, each way.
    public var bytesOut: Double
    public var bytesBack: Double
    /// Whether its rates are current: its counts are being followed now, from a host that can be reached.
    public var current = true

    /// Whether both ends are in one pipeline, as a Fetch asking its own pipeline's Listen.
    public var isWithinPipeline: Bool { from.host == to.host && from.pipeline == to.pipeline }
    /// Whether it crosses between hosts.
    public var crossesHosts: Bool { from.host != to.host }

    /// How it's known, in words.
    public var evidence: String {
        switch (declared, observed) {
        case (true, true): byAddress ? "declared, and seen by address" : "declared and observed"
        case (false, true): byAddress ? "seen by address" : "observed"
        default: "declared only: nothing seen yet"
        }
    }
}

/// An endpoint outside the Continuum: a client outside Meep, an API or broker a Fetch or Send reaches, another Meep
/// Synesthesia doesn't follow, or everything past modules' limits.
public struct BoundaryEndpoint: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// Not built on Meep.
        case outside
        /// A Meep daemon Synesthesia doesn't follow, or a `meep run`, by its ID.
        case otherMeep
        /// Everything past a module's limit (`*`, or `meep://*`), and what was folded there.
        case pastLimit
    }

    public var id: String
    public var kind: Kind
    /// What it's called: its name, its address, or which Meep.
    public var name: String
    /// The group it's drawn in: its domain, `Meep` for other Meeps, or nothing for what's past limits.
    public var domain: String
    /// The addresses and `host:port`s it's known by.
    public var places: [String]
    /// Each module that talks to it, and how.
    public var links: [BoundaryLink]

    /// Messages a second from it into the Continuum, and to it from the Continuum.
    public var rateIn: Double { links.reduce(0) { $0 + $1.rateIn } }
    public var rateOut: Double { links.reduce(0) { $0 + $1.rateOut } }
    public var failed: Double { links.reduce(0) { $0 + $1.failed } }
    public var rejected: Double { links.reduce(0) { $0 + $1.rejected } }
    public var bytesIn: Double { links.reduce(0) { $0 + $1.bytesIn } }
    public var bytesOut: Double { links.reduce(0) { $0 + $1.bytesOut } }
    /// Messages a second either way: how much it matters, for placing labels.
    public var traffic: Double { rateIn + rateOut }
    /// Known only from a declared address: nothing has been seen to cross.
    public var isDeclaredOnly: Bool { links.allSatisfy { !$0.observed } }
}

/// One module's traffic with a boundary endpoint.
public struct BoundaryLink: Identifiable, Sendable, Equatable {
    public enum Direction: String, Sendable {
        /// Into a Listen, from a client.
        case inbound
        /// From a Fetch or Send, to what it reaches.
        case outbound
    }

    public var id: String
    public var module: MeepAddress
    public var moduleLabel: String
    /// The place it's counted under: a client's address, `host:port`, a `meep://` origin, or `*`.
    public var place: String
    public var direction: Direction
    /// Messages have been counted; false for a declared address only.
    public var observed: Bool
    /// Messages crossing so far (requests in for a Listen, requests out for a Fetch or Send), for single particles.
    public var count: Int64
    /// Messages a second into the Continuum (requests to a Listen, replies to a Fetch) and out of it.
    public var rateIn: Double
    public var rateOut: Double
    public var failed: Double
    public var rejected: Double
    public var bytesIn: Double
    public var bytesOut: Double
    /// Whether its rates are current: its counts are being followed now, from a host that can be reached.
    public var current = true

    /// Messages a second in the direction it was started: what a client sends, or what a Fetch or Send sends.
    public var rate: Double { direction == .inbound ? rateIn : rateOut }
}

/// Every flow between pipelines and every endpoint on the boundary, worked out from the Continuum as it is now.
public struct FlowMap: Sendable, Equatable {
    public let flows: [MeshFlow]
    public let boundary: [BoundaryEndpoint]
    /// The same for as long as the boundary has the same endpoints, talking to the same pipelines, however busy they are: what
    /// decides where they go.
    public let boundaryShape: Int

    public init(flows: [MeshFlow] = [], boundary: [BoundaryEndpoint] = []) {
        self.flows = flows
        self.boundary = boundary
        var shape = Hasher()
        for endpoint in boundary {
            shape.combine(endpoint.id)
            shape.combine(endpoint.domain)
            var last: MeepAddress?
            // They're in order, so a pipeline's are together.
            for link in endpoint.links where link.module.parent != last {
                last = link.module.parent
                shape.combine(last)
            }
        }
        boundaryShape = shape.finalize()
    }

    /// The flows into or out of a pipeline, or a host's pipelines.
    public func flows(touching address: MeepAddress) -> [MeshFlow] {
        flows.filter { touches($0.from, address) || touches($0.to, address) }
    }

    /// The boundary's links with a pipeline, or a host's pipelines.
    public func boundaryLinks(touching address: MeepAddress) -> [(BoundaryEndpoint, BoundaryLink)] {
        boundary.flatMap { endpoint in endpoint.links.filter { touches($0.module, address) }.map { (endpoint, $0) } }
    }

    private func touches(_ end: MeepAddress, _ address: MeepAddress) -> Bool {
        end.host == address.host && (address.pipeline == nil || end.pipeline == address.pipeline)
            && (address.module == nil || end.module == address.module)
    }
}

extension MeshFlow {
    /// One nothing's known of yet but its ends.
    init(id: String, from: MeepAddress, to: MeepAddress, fromLabel: String, toLabel: String) {
        self.init(
            id: id, from: from, to: to, fromLabel: fromLabel, toLabel: toLabel, declared: false, observed: false, byAddress: false, count: 0, rate: 0,
            replies: 0, failed: 0, rejected: 0, bytesOut: 0, bytesBack: 0
        )
    }
}

extension BoundaryLink {
    /// One as a module has counted it, or, without counts, as it's declared.
    init(_ module: MeepAddress, id: String, label: String, place: String, _ direction: Direction, counts: CountSet? = nil, current: Bool = true) {
        func rate(_ name: String) -> Double { current ? counts?.rate(name) ?? 0 : 0 }
        self.init(
            id: id, module: module, moduleLabel: label, place: place, direction: direction, observed: counts != nil,
            count: counts?[direction == .inbound ? "received" : "sent"] ?? 0, rateIn: rate("received"), rateOut: rate("sent"),
            failed: rate("failed"), rejected: rate("rejected"), bytesIn: rate("bytesReceived"), bytesOut: rate("bytesSent"), current: current
        )
    }
}

/// An origin as a Listen's arrivals key it: `meep://<daemon ID>/<pipeline>/<module key>`, each part escaped as in a URL.
public struct MeepOrigin: Sendable, Hashable {
    public var daemon: String
    public var pipeline: String?
    public var module: String?

    public init?(_ place: String) {
        guard place.hasPrefix("meep://"), place != "meep://*" else { return nil }
        let parts = place.dropFirst("meep://".count).split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).removingPercentEncoding ?? String($0) }
        guard let daemon = parts.first, !daemon.isEmpty else { return nil }
        self.daemon = daemon
        pipeline = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        module = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
    }
}
