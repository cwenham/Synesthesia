import FlowKit
import Foundation
import MeepClient
import Synchronization

// Works out a ``FlowMap``. There can be thousands of modules on dozens of hosts, and it's done several times a second, so what's
// needed is read from the model on the main thread, and the rest can be done on another.

extension Continuum {
    /// The flows and the boundary as they are now.
    public func flowMap() -> FlowMap { flowReading().map() }

    /// What the flows and the boundary are worked out from, as it is now.
    public func flowReading() -> FlowReading { FlowReading(of: hosts, plan: flowPlan()) }

    /// The Listens on known hosts that a Fetch's or Send's endpoint reaches, best first: on the port it names, at an
    /// address that reaches it, and with a path that fits, the longest first.
    public func listens(reachedBy endpoint: String, address: String? = nil, computed: Bool = false, from sender: MeepHost) -> [(MeepHost, ListenAddress)] {
        flowPlan().listens(reachedBy: endpoint, address: address, computed: computed, from: FlowHost(sender)).map { (hosts[$0.host], $0.listen) }
    }

    private func flowPlan() -> FlowPlan {
        if let known = plannedFlows, !flowPlanWatch.isStale { return known }
        let made = FlowPlan(hosts: flowPlanWatch.read { hosts.map(FlowHost.init) })
        plannedFlows = made
        return made
    }
}

/// What a ``FlowMap`` is worked out from, read from the model at one moment, so it can be worked out on any thread.
public struct FlowReading: Sendable {
    /// A module that has counted where its messages come from or go.
    struct Seen: Sendable {
        /// Its host's place among the plan's.
        let host: Int
        let address: MeepAddress
        /// ``address``, written out.
        let id: String
        let kind: PlaceKind?
        let places: [String: CountSet]
        /// Which of its places are Meeps, by their daemons' IDs.
        let peers: [String: String]
        /// Whether its places are followed now. Those that aren't are as last seen: they say a place exists, but their rates mean
        /// nothing.
        let current: Bool
    }

    let plan: FlowPlan
    let modules: [Seen]
    /// Clients' names, from every pipeline.
    let clients: [[String: String]]
    /// What the modules at the ends of flows are called now.
    let labels: [MeepAddress: String]

    @MainActor init(of hosts: [MeepHost], plan: FlowPlan) {
        self.plan = plan
        var modules: [Seen] = [], clients: [[String: String]] = [], labels: [MeepAddress: String] = [:]
        for (index, host) in hosts.enumerated() {
            let reachable = host.isReachable
            let ends = plan.hosts[index].ends
            for pipeline in host.pipelines {
                for key in ends[pipeline.name] ?? [] { labels[pipeline.address.module(key)] = pipeline.module(key)?.label }
                if !pipeline.clients.isEmpty { clients.append(pipeline.clients) }
                for module in pipeline.modules where !module.places.isEmpty {
                    let address = pipeline.address.module(module.key)
                    labels[address] = module.label
                    modules.append(Seen(
                        host: index, address: address, id: address.description, kind: module.placeKind, places: module.places, peers: pipeline.peers,
                        current: module.placesFollowed && reachable
                    ))
                }
            }
        }
        (self.modules, self.clients, self.labels) = (modules, clients, labels)
    }

    /// How many modules it's about: a few can be worked out at once, and thousands take long enough to hold up a frame.
    public var count: Int { modules.count + plan.hosts.reduce(0) { $0 + $1.sends.count } }

    public func map() -> FlowMap {
        var builder = FlowMapBuilder(self)
        return builder.build()
    }
}

/// A host, as far as flows go: what it's called, and where its Listens are bound and its Fetches and Sends are declared to send.
struct FlowHost: Sendable {
    let address: MeepAddress
    let title: String
    let daemon: String?
    /// The names and addresses it goes by, in lower case.
    let names: Set<String>
    /// Those its machine goes by, for telling whether two hosts share one.
    let machine: Set<String>
    let pipelines: Set<String>
    let listens: [ListenAddress]
    let sends: [SendAddress]
    /// The modules flows are declared to begin and end at, by their pipelines.
    let ends: [String: [String]]

    @MainActor init(_ host: MeepHost) {
        address = host.address
        title = host.title
        daemon = host.identity?.id
        names = Set(((host.identity?.names ?? []) + (host.identity?.addresses ?? [])).map { $0.lowercased() })
        var machine = names.filter { !NetworkAddress.isLoopback($0) }
        switch host.kind {
        case .local: machine.insert("this mac")
        case .remote(let target) where NetworkAddress.isLoopback(target.destination.lowercased()): machine.insert("this mac")
        default: break
        }
        self.machine = machine
        pipelines = Set(host.pipelines.map(\.name))
        listens = host.listens
        sends = host.sends
        ends = Dictionary(grouping: listens.map { ($0.pipeline, $0.module) } + sends.map { ($0.pipeline, $0.module) }) { $0.0 }.mapValues { $0.map(\.1) }
    }

    func address(of send: SendAddress) -> MeepAddress { MeepAddress(host: address.host, pipeline: send.pipeline, module: send.module) }
}

/// What a ``FlowMap`` takes from how hosts are set up, rather than from what's been counted: where their Listens are bound, and
/// where their Fetches and Sends are declared to send. It changes only when a pipeline starts, stops or is edited, and it's most
/// of the work, so it's kept from one map to the next, and worked out by whatever needs it first.
final class FlowPlan: Sendable {
    /// A Fetch's or Send's declared address, and what it reaches.
    struct Declaration {
        let from: MeepAddress
        /// ``from``, written out.
        let id: String
        /// Where it's declared to send, when no known Listen is there.
        var outside: String?
        /// The Listens it reaches.
        var listens: [ListenFinder.Bound] = []
    }

    private struct Work {
        var finder: ListenFinder
        let sends: [MeepAddress: SendAddress]
        let declarations: [Declaration]
    }

    let hosts: [FlowHost]
    private let work = Mutex<Work?>(nil)

    init(hosts: [FlowHost]) { self.hosts = hosts }

    /// Every Fetch and Send, by its address.
    var sends: [MeepAddress: SendAddress] { withWork { $0.sends } }
    var declarations: [Declaration] { withWork { $0.declarations } }

    /// See ``Continuum/listens(reachedBy:address:computed:from:)``.
    func listens(reachedBy endpoint: String, address: String?, computed: Bool, from sender: FlowHost) -> [ListenFinder.Bound] {
        withWork { $0.finder.listens(reachedBy: endpoint, address: address, computed: computed, from: sender) }
    }

    private func withWork<Result>(_ body: (inout Work) -> Result) -> Result {
        work.withLock { work in
            if work == nil { work = plan() }
            return body(&work!)
        }
    }

    private func plan() -> Work {
        var finder = ListenFinder(hosts: hosts), sends: [MeepAddress: SendAddress] = [:], declarations: [Declaration] = []
        for host in hosts {
            for send in host.sends {
                let from = host.address(of: send)
                if sends[from] == nil { sends[from] = send }
                guard let endpoint = send.endpoint else { continue }
                var declaration = Declaration(from: from, id: from.description)
                declaration.listens = finder.listens(reachedBy: endpoint, address: send.address, computed: send.isComputed, from: host)
                if declaration.listens.isEmpty { declaration.outside = endpoint }
                declarations.append(declaration)
            }
        }
        return Work(finder: finder, sends: sends, declarations: declarations)
    }
}

/// Finds the Listens an endpoint reaches among many hosts' without looking at them all: by port, then by the hosts that go by
/// the name it's sent to.
struct ListenFinder {
    /// A Listen, with its address read once.
    struct Bound {
        /// Its host's place among them.
        let host: Int
        let listen: ListenAddress
        let address: NetworkAddress
        /// The module that listens.
        let module: MeepAddress
        /// ``module``, written out.
        let id: String
    }

    private let hosts: [FlowHost]
    /// The Listens on each port of each host.
    private var onPort: [Int: [Int: [Bound]]] = [:]
    /// Hosts by each name and address they go by, and those with a Listen bound to one, in lower case.
    private var hostsNamed: [String: Set<Int>] = [:]
    private var hostsBound: [String: Set<Int>] = [:]
    /// What's been asked before: what a module sends to is asked for both as it's declared and as it's seen.
    private var answers: [Question: [Bound]] = [:]

    private struct Question: Hashable {
        var endpoint: String
        var address: String?
        var computed: Bool
        /// Only where the answer depends on it.
        var sender: MeepAddress?
    }

    init(hosts: [FlowHost]) {
        self.hosts = hosts
        for (index, host) in hosts.enumerated() {
            for name in host.names { hostsNamed[name, default: []].insert(index) }
            for listen in host.listens {
                guard let address = NetworkAddress.address(listen.address), let port = address.port else { continue }
                let module = host.address.pipeline(listen.pipeline).module(listen.module)
                onPort[port, default: [:]][index, default: []].append(Bound(host: index, listen: listen, address: address, module: module, id: module.description))
                hostsBound[address.host, default: []].insert(index)
            }
        }
    }

    /// The hosts on the same machine as `sender`, itself among them.
    private func neighbours(of sender: FlowHost) -> [Int] {
        hosts.indices.filter { hosts[$0].address == sender.address || !hosts[$0].machine.isDisjoint(with: sender.machine) }
    }

    mutating func listens(reachedBy endpoint: String, address: String?, computed: Bool, from sender: FlowHost) -> [Bound] {
        guard let target = NetworkAddress.endpoint(endpoint), let port = target.port, let onHosts = onPort[port] else { return [] }
        let isLoopback = NetworkAddress.isLoopback(target.host)
        let question = Question(endpoint: endpoint, address: address, computed: computed, sender: isLoopback ? sender.address : nil)
        if let known = answers[question] { return known }
        // What a module has been seen to reach comes and goes, so don't keep every answer ever given.
        if answers.count > 10_000 { answers.removeAll(keepingCapacity: true) }
        let found = search(for: target, sent: address.flatMap { NetworkAddress.address($0, computed: computed) }, among: onHosts, from: sender)
        answers[question] = found
        return found
    }

    private func search(for target: NetworkAddress, sent: NetworkAddress?, among onHosts: [Int: [Bound]], from sender: FlowHost) -> [Bound] {
        let isLoopback = NetworkAddress.isLoopback(target.host)
        let named = hostsNamed[target.host] ?? []
        let reachable = isLoopback ? neighbours(of: sender) : named.union(hostsBound[target.host] ?? []).sorted()
        return reachable.flatMap { index in
            let fits = (onHosts[index] ?? []).compactMap { bound -> (Bound, Int)? in
                let reaches = if isLoopback {
                    NetworkAddress.isLoopback(bound.address.host) || NetworkAddress.isWildcard(bound.address.host)
                } else {
                    target.host == bound.address.host
                        || named.contains(index) && (NetworkAddress.isWildcard(bound.address.host) || hostsNamed[bound.address.host]?.contains(index) == true)
                }
                guard reaches, let length = Self.pathMatched(by: sent, at: bound.address) else { return nil }
                return (bound, length)
            }
            // Several Listens on one host and port: the one whose path fits longest, as routing would choose.
            let best = fits.map(\.1).max()
            return fits.filter { $0.1 == best }.map(\.0)
        }
    }

    /// How much of the path something's sent to a Listen matches, or nil if the Listen wouldn't get it.
    private static func pathMatched(by sent: NetworkAddress?, at bound: NetworkAddress) -> Int? {
        if let family = sent?.family, family != bound.family { return nil }
        // The path, where both have one: the Listen's is where the Send's starts, or, for a path known only so far, either
        // starts the other.
        guard let listenPath = bound.path, let sent, let sentPath = sent.path else { return 0 }
        // A meep:// path is an inbox's name, which is the whole of it or another inbox.
        let isInbox = bound.scheme == "meep"
        let fits = sent.pathIsPartial
            ? (!isInbox && sentPath.hasPrefix(listenPath)) || listenPath.hasPrefix(sentPath)
            : isInbox ? sentPath == listenPath : sentPath.hasPrefix(listenPath) || (sentPath + "/").hasPrefix(listenPath)
        guard fits else { return nil }
        // One inbox fits no better than another, however long its name.
        return isInbox ? 0 : listenPath.count
    }
}

/// Gathers the boundary's endpoints, from each module's links with them.
private struct BoundaryGatherer {
    private struct Entry {
        var endpoint: BoundaryEndpoint
        var places: Set<String> = []
        /// Where each link is in the endpoint's, by its ID.
        var links: [String: Int] = [:]

        mutating func add(_ link: BoundaryLink) {
            if places.insert(link.place).inserted { endpoint.places.append(link.place) }
            if let index = links[link.id] {
                if link.observed { endpoint.links[index] = link }
            } else {
                links[link.id] = endpoint.links.count
                endpoint.links.append(link)
            }
        }
    }

    /// Clients' names from every pipeline, so a destination at an address a client came from gets its name.
    let names: [String: String]
    private var entries: [String: Entry] = [:]

    init(names: [String: String]) { self.names = names }

    private mutating func add(_ link: BoundaryLink, to id: String, _ kind: BoundaryEndpoint.Kind, name: @autoclosure () -> String, domain: @autoclosure () -> String) {
        entries[id, default: Entry(endpoint: BoundaryEndpoint(id: id, kind: kind, name: name(), domain: domain(), places: [], links: []))].add(link)
    }

    /// With something that isn't built on Meep, at `host`.
    mutating func add(_ link: BoundaryLink, outside host: String) {
        let name = names[host] ?? host
        add(link, to: "outside:\(name.lowercased())", .outside, name: name, domain: NetworkAddress.domain(of: name))
    }

    /// With a Meep Synesthesia doesn't follow.
    mutating func add(_ link: BoundaryLink, daemon: String) {
        add(link, to: "meep:\(daemon)", .otherMeep, name: "Another Meep (\(daemon.prefix(8)))", domain: "Meep")
    }

    /// With what's past a module's limit, if that's what its place is.
    mutating func addPastLimit(_ link: BoundaryLink) -> Bool {
        switch link.place {
        case "*": add(link, to: "*", .pastLimit, name: "Others past limits", domain: "")
        case "meep://*": add(link, to: "meep://*", .pastLimit, name: "Meep origins past limits", domain: "Meep")
        default: return false
        }
        return true
    }

    /// The endpoints, each with its links in order.
    var endpoints: [BoundaryEndpoint] {
        entries.values.map { entry in
            var endpoint = entry.endpoint
            endpoint.links.sort { $0.id < $1.id }
            return endpoint
        }.sorted { $0.id < $1.id }
    }
}

/// Works a ``FlowMap`` out from what's been read: what's been counted, then what's only declared.
private struct FlowMapBuilder {
    typealias Seen = FlowReading.Seen

    private let reading: FlowReading
    private let plan: FlowPlan
    /// Hosts' places by their names, and by their daemons' IDs.
    private let byName: [String: Int]
    private let byID: [String: Int]
    private var labels: [MeepAddress: String] = [:]
    private var boundary: BoundaryGatherer
    private var flows: [String: MeshFlow] = [:]

    init(_ reading: FlowReading) {
        self.reading = reading
        plan = reading.plan
        byName = Dictionary(plan.hosts.enumerated().map { ($1.address.host, $0) }) { $1 }
        byID = Dictionary(plan.hosts.enumerated().compactMap { index, host in host.daemon.map { ($0, index) } }) { $1 }
        boundary = BoundaryGatherer(names: reading.clients.reduce(into: [:]) { names, more in names.merge(more) { first, _ in first } })
    }

    /// What an end of a flow is called.
    private mutating func label(_ address: MeepAddress) -> String {
        if let known = labels[address] { return known }
        let made: String
        if let host = byName[address.host].map({ plan.hosts[$0] }) {
            if let pipeline = address.pipeline, host.pipelines.contains(pipeline) {
                made = address.module.map { key in
                    let label = reading.labels[address] ?? ""
                    return "\(pipeline) › \(label.isEmpty ? key : label)"
                } ?? pipeline
            } else {
                made = host.title
            }
        } else {
            made = address.description
        }
        labels[address] = made
        return made
    }

    mutating func build() -> FlowMap {
        // Observed: what each Listen received, then what each Fetch and Send sent. The Listens come first, since they say
        // exactly which module a message came from, and a destination says only the host and port.
        for listen in reading.modules where listen.kind == .arrivals { addArrivals(at: listen) }
        let sends = plan.sends
        for sender in reading.modules where sender.kind == .destinations { addDestinations(of: sender, declared: sends[sender.address]) }
        joinHostOnlyFlows()
        addDeclared()
        return FlowMap(flows: flows.values.sorted { $0.id < $1.id }, boundary: boundary.endpoints)
    }

    private mutating func addArrivals(at listen: Seen) {
        for (place, counts) in listen.places.sorted(by: { $0.key < $1.key }) {
            let link = BoundaryLink(listen.address, id: "\(listen.id) < \(place)", label: label(listen.address), place: place, .inbound, counts: counts, current: listen.current)
            if boundary.addPastLimit(link) { continue }
            guard let origin = MeepOrigin(place) else {
                boundary.add(link, outside: place)
                continue
            }
            guard let source = byID[origin.daemon], let pipeline = origin.pipeline else {
                boundary.add(link, daemon: origin.daemon)
                continue
            }
            let from = MeepAddress(host: plan.hosts[source].address.host, pipeline: pipeline, module: origin.module)
            let id = "\(from) > \(listen.id)"
            var flow = flows[id] ?? MeshFlow(id: id, from: from, to: listen.address, fromLabel: label(from), toLabel: label(listen.address))
            flow.observed = true
            flow.byAddress = false
            flow.current = listen.current
            flow.count = link.count
            flow.rate = link.rateIn
            flow.replies = link.rateOut
            flow.failed = max(flow.failed, link.failed)
            flow.rejected = max(flow.rejected, link.rejected)
            flow.bytesOut = link.bytesIn
            flow.bytesBack = link.bytesOut
            flows[id] = flow
        }
    }

    private mutating func addDestinations(of sender: Seen, declared: SendAddress?) {
        for (place, counts) in sender.places.sorted(by: { $0.key < $1.key }) {
            let link = BoundaryLink(sender.address, id: "\(sender.id) > \(place)", label: label(sender.address), place: place, .outbound, counts: counts, current: sender.current)
            if place == "*", boundary.addPastLimit(link) { continue }
            func reached() -> [ListenFinder.Bound] {
                plan.listens(reachedBy: place, address: declared?.address, computed: declared?.isComputed ?? false, from: plan.hosts[sender.host])
            }
            let to: MeepAddress
            var byAddress = false
            if let daemon = sender.peers[place] {
                guard let target = byID[daemon] else {
                    boundary.add(link, daemon: daemon)
                    continue
                }
                let candidates = reached().filter { $0.host == target }
                // Of several it could be, one that has heard from this module.
                to = (candidates.first { flows["\(sender.id) > \($0.id)"]?.observed == true } ?? candidates.first)?.module ?? plan.hosts[target].address
            } else if let listen = reached().first {
                // Not known as Meep, but a known host's Listen is bound there: over TCP, which carries no origin, or before the
                // first answer.
                to = listen.module
                byAddress = true
            } else {
                boundary.add(link, outside: NetworkAddress.endpoint(place)?.host ?? place)
                continue
            }
            let id = "\(sender.id) > \(to)", known = flows[id]
            if var flow = known, flow.current || !sender.current {
                // Its Listen's arrivals already gave the rate; the sender adds failures the Listen never saw, such as refused
                // connections.
                flow.failed = max(flow.failed, link.failed)
                flow.rejected = max(flow.rejected, link.rejected)
                flows[id] = flow
            } else {
                // The sender's counts, where the Listen's aren't followed now or aren't known.
                var flow = MeshFlow(id: id, from: sender.address, to: to, fromLabel: label(sender.address), toLabel: label(to))
                flow.declared = known?.declared ?? false
                flow.observed = true
                flow.byAddress = byAddress && known == nil
                flow.current = sender.current
                flow.count = link.count
                flow.rate = link.rateOut
                flow.replies = link.rateIn
                flow.failed = max(link.failed, known?.failed ?? 0)
                flow.rejected = max(link.rejected, known?.rejected ?? 0)
                flow.bytesOut = link.bytesOut
                flow.bytesBack = link.bytesIn
                flows[id] = flow
            }
        }
    }

    /// A flow known from its sender only as reaching a host, when its Listen's arrivals name the same sender and a Listen on
    /// that host, is that flow.
    private mutating func joinHostOnlyFlows() {
        let hostOnly = flows.filter { $0.value.to.pipeline == nil }
        guard !hostOnly.isEmpty else { return }
        struct Reach: Hashable { var from: MeepAddress, host: String }
        let named = Set(flows.values.filter { $0.to.pipeline != nil }.map { Reach(from: $0.from, host: $0.to.host) })
        for (id, flow) in hostOnly where named.contains(Reach(from: flow.from, host: flow.to.host)) { flows[id] = nil }
    }

    /// Declared: each Fetch's and Send's address, matched with the Listens on known hosts.
    private mutating func addDeclared() {
        let observed = Set(flows.values.filter(\.observed).map(\.from))
        for declaration in plan.declarations {
            // Unless what's observed says it's Meep, and so already a flow.
            if let place = declaration.outside, !observed.contains(declaration.from) {
                let link = BoundaryLink(declaration.from, id: "\(declaration.id) > \(place)", label: label(declaration.from), place: place, .outbound)
                boundary.add(link, outside: NetworkAddress.endpoint(place)?.host ?? place)
            }
            for listen in declaration.listens {
                let id = "\(declaration.id) > \(listen.id)"
                if flows[id] != nil {
                    flows[id]?.declared = true
                } else if var flow = flows.removeValue(forKey: "\(declaration.id) > \(plan.hosts[listen.host].address)") {
                    // Observed reaching this host: the declaration says which Listen.
                    (flow.id, flow.to, flow.toLabel, flow.declared) = (id, listen.module, label(listen.module), true)
                    flows[id] = flow
                } else {
                    var flow = MeshFlow(id: id, from: declaration.from, to: listen.module, fromLabel: label(declaration.from), toLabel: label(listen.module))
                    flow.declared = true
                    flows[id] = flow
                }
            }
        }
    }
}
