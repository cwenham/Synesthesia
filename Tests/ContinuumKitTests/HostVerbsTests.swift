import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
import Transport
@testable import ContinuumKit

/// Against two real daemons of Meep2 bdef38a or later: the one whose socket `MEEP_TEST_SOCKET` names, whose pipeline
/// `MEEP_TEST_RECEIVER` has a `meep://` Listen first, and the one `MEEP_TEST_SENDER_SOCKET` names, which sends to it.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_SENDER_SOCKET"] != nil))
struct LiveOriginTests {
    @Test func aMessageLeadsBackToTheDaemonThatSentIt() async throws {
        let environment = ProcessInfo.processInfo.environment
        let continuum = Continuum()
        var sessions: [HostSession] = []
        defer { for session in sessions { session.stop() } }
        for (name, socket) in [("office", environment["MEEP_TEST_SOCKET"] ?? ""), ("greenhouse", environment["MEEP_TEST_SENDER_SOCKET"] ?? "")] {
            let host = continuum.add(host: name, title: name.capitalized, kind: .local(socketPath: socket))
            let session = HostSession(host: host) { try await DaemonConnection.connect(socketPath: socket) }
            session.start()
            sessions.append(session)
        }
        let receiver = environment["MEEP_TEST_RECEIVER"] ?? "office"
        try await waitUntil { continuum.hosts.allSatisfy { $0.identity != nil && !$0.pipelines.isEmpty } && continuum.host("office")?.pipeline(receiver)?.graph?.modules.isEmpty == false }
        let host = try #require(continuum.host("office")), graph = try #require(host.pipeline(receiver)?.graph)
        #expect(host.info?.build?.commit != nil)
        // Its own verbs, with where their C# is in the repository.
        let verbs = try #require(await host.verbs())
        #expect(verbs.count > 30 && verbs.allSatisfy { $0.source?.file == nil && $0.source?.path != nil && $0.source?.line != nil })
        #expect(verbs.first { $0.verb == "Fetch" && $0.inflection == "HTTP" }?.source?.handler != nil)
        // A message out of its Listen descends from the sender's pipeline, which is followed here.
        let link = try #require(host.link)
        var message: TappedMessage?
        for try await event in link.tap(receiver, module: graph.modules[0].module, where: nil, sample: nil) {
            message = event.message
            break
        }
        #expect(message.map { graph.maker(of: $0, tappedAt: "m1") } == .module("m1"))
        let origins = (message?.fam ?? []).compactMap(\.from)
        #expect(!origins.isEmpty)
        for origin in origins {
            print("\(origin): \(continuum.place(of: origin)), \(continuum.address(of: origin)?.description ?? "nowhere")")
            #expect(continuum.address(of: origin)?.host == "greenhouse")
        }
    }
}

/// What a host's own Meep has, and where a message that came from another host was made.
@MainActor
@Suite(.simulatedHosts)
struct HostVerbsTests {
    private static let catalogue = try! JSONDecoder().decode([VerbEntry].self, from: Data(#"""
        [{"verb":"Where","inflection":"Where","role":"filter","kind":"inflection","parameters":[],"takes":["Message"],"emits":[]},
         {"verb":"Blink","inflection":"Blink","plugin":"Lights","role":"outlet","kind":"inflection","parameters":[],"takes":["Message"],"emits":[]}]
        """#.utf8))

    /// A host followed as the app follows it, as a daemon on another machine unless it's told otherwise.
    private func follow(_ link: SimulatedHost, in continuum: Continuum = Continuum(), as kind: MeepHost.Kind = .remote(SSHTarget(destination: "lab"))) async throws -> (MeepHost, HostSession) {
        let host = continuum.add(host: link.name, title: link.name.capitalized, kind: kind)
        let session = HostSession(host: host, settings: .init(replanEvery: .milliseconds(50), rateScale: 0.1)) { link }
        session.start()
        try await waitUntil { host.identity != nil && host.pipeline("orders")?.graph != nil }
        return (host, session)
    }

    @Test func aHostsVerbsAreAskedForOnceUntilTheyCouldHaveChanged() async throws {
        let link = SimulatedHost(name: "lab", latency: .milliseconds(1), version: "2.0.74", commit: "bdef38a", catalogue: Self.catalogue)
        let (host, session) = try await follow(link)
        defer { session.stop() }
        async let asking = host.verbs()
        async let askingToo = host.verbs()
        let (one, other) = await (asking, askingToo)
        #expect(one?.map(\.verb) == ["Where"] && other?.count == 1, "Meep's own, without a pipeline")
        #expect(await link.verbsAsked == 1)
        let orders = try #require(host.pipeline("orders"))
        #expect(await host.verbs(for: orders)?.map(\.verb) == ["Where", "Blink"], "with its plugins'")
        _ = await host.verbs(for: orders)
        #expect(await link.verbsAsked == 2)
        // A daemon started again may be another build.
        host.info?.processId += 1
        _ = await host.verbs(for: orders)
        #expect(await link.verbsAsked == 3)
    }

    @Test func theyreAskedForOnlyWhenTheyMayNotBeThisMacs() async throws {
        let link = SimulatedHost(name: "lab", latency: .milliseconds(1), version: "2.0.74", commit: "bdef38a", catalogue: Self.catalogue)
        let (away, session) = try await follow(link)
        defer { session.stop() }
        let same = MeepBuild(version: "2.0.74", commit: "bdef38a", uncommitted: false)
        #expect(await away.verbs(unlessThoseOf: same) != nil, "another machine's files aren't here, whatever it runs")
        let (here, second) = try await follow(link, as: .simulated)
        defer { second.stop() }
        #expect(await here.verbs(unlessThoseOf: same) == nil)
        #expect(await here.verbs(unlessThoseOf: MeepBuild(version: "2.0.74", commit: "edd74d4", uncommitted: false)) != nil)
        #expect(await here.verbs(unlessThoseOf: nil) == nil, "nothing to say it's different")
    }

    @Test func anOlderDaemonJustDoesntSay() async throws {
        let (host, session) = try await follow(SimulatedHost(name: "lab", latency: .milliseconds(1), version: "2.0.60"))
        defer { session.stop() }
        #expect(await host.verbs() == nil)
        #expect(host.isReachable)
    }

    @Test func aMessagesOriginIsFoundOnTheHostItCameFrom() async throws {
        let continuum = Continuum()
        let (_, session) = try await follow(SimulatedHost(name: "greenhouse", latency: .milliseconds(1)), in: continuum)
        defer { session.stop() }
        try await waitUntil { continuum.host("greenhouse")?.pipeline("orders")?.module("m2") != nil }
        let id = SimulatedHost.id(for: "greenhouse")
        let made = MessageOrigin(daemon: id, pipeline: "orders", module: "m2")
        #expect(continuum.address(of: made)?.description == "meep://greenhouse/orders/m2")
        #expect(continuum.place(of: made) == "orders on Greenhouse")
        // As far as it can be followed: a module since taken out, or one it doesn't name.
        #expect(continuum.address(of: MessageOrigin(daemon: id, pipeline: "orders", module: "m99"))?.description == "meep://greenhouse/orders")
        #expect(continuum.address(of: MessageOrigin(daemon: id, pipeline: "orders"))?.description == "meep://greenhouse/orders")
        let stranger = MessageOrigin(daemon: "7c3e9a1b", pipeline: "collector", module: "m2")
        #expect(continuum.address(of: stranger) == nil && continuum.place(of: stranger) == "collector on a host not followed here")
        // What was recorded there may not be what's there now.
        let recorded = MessageOrigin(via: "recording", daemon: id, pipeline: "orders", module: "m2")
        #expect(continuum.address(of: recorded) == nil && continuum.place(of: recorded) == "a recording of orders on Greenhouse")
    }

    @Test func aSimulatedMeepListenSaysWhoSentWhatItGives() async throws {
        let sender = SimulatedHost.id(for: "ash")
        let link = SimulatedHost(name: "lab", latency: .milliseconds(1), pipelines: [PipelineSpec(name: "office", modules: [
            .init("Listen", .inlet, name: "Frames", rate: 20, address: "meep://0.0.0.0:7380/Frames", clients: [.meep(sender, "greenhouse", "m3", share: 1)]),
            .init("WriteLine", .outlet, from: [0]),
        ])])
        var first: TappedMessage?
        for try await event in link.tap("office", module: "Frames", where: nil, sample: nil) {
            first = event.message
            break
        }
        #expect(first?.module == "m1" && first?.from == nil)
        #expect(first?.fam?.first?.from == MessageOrigin(daemon: sender, pipeline: "greenhouse", module: "m3"))
    }
}
