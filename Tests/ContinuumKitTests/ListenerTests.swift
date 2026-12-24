import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import ContinuumKit

/// Where a host's pipelines listen, their own MCP servers among them.
@MainActor
struct ListenerTests {
    private func host(_ listens: [ListenAddress]) -> MeepHost {
        let host = Continuum().add(host: "lab", title: "Lab", kind: .simulated)
        host.listens = listens
        return host
    }

    @Test func eachSaysWhatItServesAndWhoCanReachIt() {
        let host = host([
            .init(pipeline: "web", module: "m1", label: "Hooks", address: "http://0.0.0.0:8080/hooks/"),
            .init(pipeline: "web", module: "m2", label: "Private", address: "https://10.0.0.5:8443/"),
            .init(pipeline: "frames", module: "m1", label: "Frames", address: "meep://[::]:7380/Frames"),
            .init(pipeline: "frames", module: "m3", label: "Raw", address: "tcp://127.0.0.1:9000"),
            .init(pipeline: "home", module: "m1", label: "Tools", address: "http://127.0.0.1:7301/mcp/", protocol: "mcp", token: "meep.mcp"),
            .init(pipeline: "home", module: "m4", label: "Live", address: "ws://localhost:7302/live"),
        ])
        let listeners = host.listeners
        #expect(listeners.map(\.bound.label) == ["Tools", "Frames", "Raw", "Live", "Hooks", "Private"], "MCP servers first")
        #expect(listeners.map(\.serves) == ["MCP", "Meep", "TCP", "WebSocket", "HTTP", "HTTPS"])
        #expect(listeners.map(\.reach) == [.itsMachine, .itsNetworks, .itsMachine, .itsMachine, .itsNetworks, .one("10.0.0.5")])
        #expect(listeners[0].reachWords == "Lab only" && listeners[5].reachWords == "through 10.0.0.5")
        #expect(listeners[0].address.description == "meep://lab/home/m1")
        #expect(Set(listeners.map(\.id)).count == 6)
        #expect(listeners.allSatisfy { $0.rate == nil }, "nothing counted yet")
    }

    @Test(.simulatedHosts) func theyComeAndGoWithTheirPipelines() async throws {
        let host = Continuum().add(host: "sim", title: "Sim", kind: .simulated)
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: [.notes, .lamps])
        let session = HostSession(host: host, settings: .init(replanEvery: .milliseconds(50), rateScale: 0.1)) { link }
        session.start()
        defer { session.stop() }
        try await waitUntil { host.listeners.count == 2 && host.listeners[0].module != nil }
        #expect(host.listeners.allSatisfy { $0.rate == nil }, "not counted until a view shows its pipeline's modules")
        host.pipeline("notes")?.shownAs = .modules
        try await waitUntil { host.listeners.allSatisfy { ($0.rate ?? 0) > 0 } }
        #expect(host.listeners.map(\.serves) == ["MCP", "HTTP"])
        #expect(host.listeners[0].module?.label == "Tools" && host.listeners[0].bound.token == "notes.mcp")
        var quiet = PipelineSpec.notes
        quiet.state = .standby
        await link.reload("notes", as: quiet)
        try await waitUntil { host.listeners.isEmpty }
    }
}

/// Against a real daemon, when `MEEP_TEST_SOCKET` names its socket: every place it says it listens is a module's here.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_SOCKET"] != nil))
struct LiveListenerTests {
    @Test func everyListenerIsAModules() async throws {
        let socket = ProcessInfo.processInfo.environment["MEEP_TEST_SOCKET"]!
        let host = Continuum().add(host: "real", title: "Real", kind: .local(socketPath: socket))
        let session = HostSession(host: host) { try await DaemonConnection.connect(socketPath: socket) }
        session.start()
        defer { session.stop() }
        try await waitUntil { host.identity != nil && !host.pipelines.isEmpty && host.pipelines.allSatisfy { !$0.state.isLive || $0.graph != nil && !$0.modules.isEmpty } }
        for listener in host.listeners {
            print("\(listener.address): \(listener.serves) at \(listener.bound.address), from \(listener.reachWords), opened with \(listener.bound.token ?? "nothing")")
            #expect(listener.module?.label == listener.bound.label)
            #expect(listener.reach != nil && listener.serves != "—")
        }
    }
}
