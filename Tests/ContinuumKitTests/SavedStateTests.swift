import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import ContinuumKit

/// What pipelines save and where state machines are, asked for only while they're shown.
@MainActor
@Suite(.simulatedHosts)
struct SavedStateTests {
    private func following(readsState: Bool = true) async throws -> (MeepHost, HostSession) {
        let host = Continuum().add(host: "sim", title: "Sim", kind: .simulated)
        var doors = PipelineSpec(name: "doors", modules: [.init("Interval", .source, rate: 1)])
        doors.machines = [Machine(model: "Door", name: "front", value: "closed", moves: 12, since: Date())]
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: [.lamps, doors], readsState: readsState)
        let session = HostSession(host: host, settings: .init(statsEvery: .milliseconds(50), listEvery: .milliseconds(50))) { link }
        session.start()
        try await waitUntil { host.pipeline("lamps")?.graph != nil && host.pipeline("lamps")?.modules.isEmpty == false && host.identity != nil }
        return (host, session)
    }

    @Test func itsReadOnlyWhileFollowed() async throws {
        let (host, session) = try await following()
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        #expect(lamps.savedState.value == nil && host.machines.value == nil, "nothing shown, nothing asked for")
        let following = Task { await host.followSavedState(of: lamps, every: .milliseconds(20)) }
        try await waitUntil { lamps.savedState.value != nil && host.machines.value != nil }
        let first = try #require(lamps.savedState.readAt)
        try await waitUntil { lamps.savedState.readAt != first }
        following.cancel()
        await following.value
        #expect(lamps.savedContents.value == nil, "its contents only when asked for")
        #expect(lamps.savedState.value?.containers.allSatisfy { $0.entries == nil } == true)
        await host.readSavedContents(of: lamps)
        #expect(lamps.savedContents.value?.containers[2].entries?.count == 32)
    }

    @Test func anEntryIsSummedUpInALine() {
        let message = SavedEntry(key: "0", value: ["type": "Tick", "content": ["Count": 380], "id": "x"], written: Date())
        #expect(message.summary.hasPrefix("Tick {") && message.summary.contains("380") && !message.summary.contains("id"))
        #expect(SavedEntry(key: "a", value: .number(3), written: Date()).summary == "3")
        let long = SavedEntry(key: "b", value: .string(String(repeating: "word ", count: 90)), written: Date())
        #expect(long.summary.count == 120 && long.summary.hasSuffix("…"))
    }

    @Test func aContainerIsItsModulesWhileTheVerbAgrees() async throws {
        let (host, session) = try await following()
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        let state = try await host.savedState(of: lamps)
        #expect(lamps.module(keeping: state.containers[1])?.label == "Heartbeats")
        var moved = state.containers[1]
        moved.module = 5
        #expect(lamps.module(keeping: moved) == nil, "number 5 is a Batch")
        #expect(moved.moduleWords == "Expect #5")
        #expect(state.containers[3].mergeWords == "merges with the group's; 3 daemons have written to it")
    }

    @Test func aPipelinesMachinesAreThoseItLoadedOrNames() async throws {
        let (host, session) = try await following()
        defer { session.stop() }
        await host.machines.read { try await host.link!.machines() }
        #expect(host.machines(of: try #require(host.pipeline("lamps"))).map(\.name) == ["hall", "porch"])
        #expect(host.machines(of: try #require(host.pipeline("doors"))).map(\.name) == ["front"])
        #expect(host.loader(of: "Lamp") == "lamps on Sim")
        #expect(host.loader(of: "Radio") == nil)
    }

    @Test func aRefusalStopsTheAsking() async throws {
        let (host, session) = try await following(readsState: false)
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        // Ends by itself: a daemon's mind doesn't change until the credential does.
        await host.followSavedState(of: lamps, every: .milliseconds(10))
        await host.followMachines(every: .milliseconds(10))
        #expect(lamps.savedState.isForbidden && lamps.savedState.value == nil)
        #expect(lamps.savedState.problem?.contains("meep.state.read for lamps") == true)
        #expect(host.machines.isForbidden)
    }

    @Test func aGrantNamesWhatACredentialHolds() {
        let grant = CredentialGrant([.observe, .control], readsState: true)
        #expect(grant.names == ["meep.daemon.observe", "meep.daemon.control", "meep.state.read"])
        #expect(grant.words == "observe, control, saved state")
        #expect(CredentialGrant([.observe]) == [.observe], "saved state only when it's asked for")
        let setup = HostSetup(hostName: "pi", ssh: .init(destination: "pi"), permissions: grant)
        #expect(setup.issueCommand.contains("--permission meep.daemon.control --permission meep.state.read --out"))
    }
}

/// Against a real daemon, when `MEEP_TEST_STATE_SOCKET` names its socket, with a pipeline named by
/// `MEEP_TEST_PIPELINE` that saves state and moves a state machine. It only reads.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_STATE_SOCKET"] != nil))
struct LiveStateTests {
    @Test func realStateIsReadAndMatchedWithItsModules() async throws {
        let environment = ProcessInfo.processInfo.environment
        let socket = environment["MEEP_TEST_STATE_SOCKET"] ?? "", name = environment["MEEP_TEST_PIPELINE"] ?? "lamps"
        let host = Continuum().add(host: "real", title: "Real", kind: .local(socketPath: socket))
        let session = HostSession(host: host) { try await DaemonConnection.connect(socketPath: socket) }
        session.start()
        defer { session.stop() }
        try await waitUntil { host.pipeline(name)?.graph != nil && host.pipeline(name)?.modules.isEmpty == false && host.identity != nil }
        let pipeline = try #require(host.pipeline(name))
        let following = Task { await host.followSavedState(of: pipeline, every: .milliseconds(500)) }
        defer { following.cancel() }
        try await waitUntil { pipeline.savedState.value != nil && host.machines.value != nil }
        let state = try #require(pipeline.savedState.value)
        #expect(!state.containers.isEmpty)
        #expect(state.containers.allSatisfy { pipeline.module(keeping: $0) != nil }, "every one is a module's")
        #expect(!pipeline.machineModels.isEmpty && !host.machines(of: pipeline).isEmpty)
        #expect(host.loader(of: pipeline.machineModels[0]) == "\(name) on Real")
        await host.readSavedContents(of: pipeline)
        #expect(pipeline.savedContents.problem == nil)
        #expect(pipeline.savedContents.value?.containers.contains { $0.entries?.isEmpty == false } == true)
    }
}
