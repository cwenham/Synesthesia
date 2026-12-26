@testable import ContinuumKit
import Foundation
import MeepClient
import Testing

@MainActor @Suite struct ChangeWatchTests {
    /// It goes stale when something it read changes, and stays fresh for anything else.
    @Test func onlyWhatWasReadMakesItStale() {
        let continuum = Continuum(), watch = ChangeWatch()
        let host = continuum.add(host: "local", kind: .simulated)
        #expect(watch.isStale, "nothing's been read yet")
        #expect(watch.read { host.title } == "local" && !watch.isStale)
        host.status = .connected
        #expect(!watch.isStale)
        host.title = "Studio"
        #expect(watch.isStale)
        #expect(watch.read { host.title } == "Studio" && !watch.isStale)
    }

    /// What an earlier reading saw no longer matters once there's been another.
    @Test func anEarlierReadingIsForgotten() {
        let continuum = Continuum(), watch = ChangeWatch()
        let host = continuum.add(host: "local", kind: .simulated)
        _ = watch.read { host.title }
        _ = watch.read { host.status }
        host.title = "Studio"
        #expect(!watch.isStale)
        host.status = .connected
        #expect(watch.isStale)
    }

    /// Flows follow what they're worked out from: a Listen that moves, and a module that's renamed, with nothing counted.
    @Test func plannedFlowsFollowTheirHosts() throws {
        let continuum = Continuum()
        let host = continuum.add(host: "local", kind: .simulated)
        host.identity = HostIdentity(id: "a0000000-0000-4000-8000-000000000000", names: ["studio"], addresses: [], version: "1")
        host.apply(["front", "caller"].map { PipelineSummary(name: $0, path: "/\($0).meep", state: .running, started: Date()) })
        host.listens = [ListenAddress(pipeline: "front", module: "m1", label: "Front", address: "http://0.0.0.0:80/in/")]
        host.sends = [SendAddress(pipeline: "caller", module: "m2", label: "Ask", address: "http://studio:80/in/", endpoint: "studio:80")]
        let flow = try #require(continuum.flowMap().flows.first)
        #expect(flow.toLabel == "front › m1" && continuum.flowMap().boundary.isEmpty)
        let module = host.pipeline("front")!.addModule("m1")
        #expect(continuum.flowMap().flows.first?.toLabel == "front › m1")
        module.label = "Front"
        #expect(continuum.flowMap().flows.first?.toLabel == "front › Front")
        host.listens = [ListenAddress(pipeline: "front", module: "m1", label: "Front", address: "http://0.0.0.0:81/in/")]
        #expect(continuum.flowMap().flows.isEmpty && continuum.flowMap().boundary.map(\.name) == ["studio"])
    }
}
