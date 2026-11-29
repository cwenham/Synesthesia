import Foundation
import Testing
@testable import MeepClient

/// The fixtures are the daemon's own replies, with paths made anonymous: `busy` captured from Meep2 at 6d496dd, and
/// `shapes` (two timers merging, filters, a fan-out and handled errors) at ee030d7, with counts for each link.
struct ContractTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func infoReads() throws {
        let info = try MeepJSON.decoder.decode(DaemonInfo.self, from: fixture("info"))
        #expect(info.permissions == ["meep.daemon.observe", "meep.daemon.inject", "meep.daemon.control"])
        #expect(DaemonPermission.allCases.allSatisfy(info.holds))
        #expect(info.client == "example, the daemon's own user")
        #expect(info.pipelines.contains("busy"))
    }

    /// Captured from Meep2 at fa6b467: a WriteLine with `@permission=ReadNotes`, under an Interval whose ticks hold
    /// only the pipeline's own credential, so it refuses every one.
    @Test func aGatedModuleSaysWhatItNeedsAndCountsWhatItDenied() throws {
        let graph = try MeepJSON.decoder.decode(PipelineGraph.self, from: fixture("gated-graph"))
        #expect(graph.modules[0].permissions == nil)
        #expect(graph.modules[0].isGated == false)
        #expect(graph.modules[1].permissions == ["ReadNotes"])
        #expect(graph.modules[1].isGated)
        let detail = try MeepJSON.decoder.decode(PipelineDetail.self, from: fixture("gated-detail"))
        let gate = detail.modules[1].counts
        #expect(gate.denied > 0)
        // Each refusal is a PermissionDenied it emits, and none is received.
        #expect(gate.emitted == gate.denied)
        #expect(gate.received == 0)
    }

    @Test func aRefusalReadsOneReasonToEachPermission() throws {
        let event = try MeepJSON.decoder.decode(TapEvent.self, from: fixture("tap-denied"))
        let message = event.message
        #expect(message.isError)
        let refusal = try #require(message.refusal)
        #expect(refusal.gate == "WriteLine #2")
        #expect(refusal.needed == ["ReadNotes"])
        #expect(refusal.reasons == ["Nothing on one of the lines of this message's family is a verified credential."])
        #expect(refusal.summary == "WriteLine #2 needs ReadNotes")
        // The pipeline's own verification heads every family, made by Meep2, not a module.
        let top = try #require(message.fam?.last)
        #expect(top.type == "VerifiedMessage")
        #expect(top.isFromModule == false)
        #expect(top.maker == "the pipeline's own credential")
        #expect(message.fam?.first?.isFromModule == true)
    }

    @Test func aScopedPermissionReadsWithItsScope() throws {
        let message = TappedMessage(
            type: "PermissionDenied", id: "1", created: Date(),
            content: ["Gate": "Save #3", "Needed": [["Name": "meep.files.write", "Scope": "~/notes/**"]], "Reasons": ["It isn't held."]]
        )
        #expect(message.refusal?.needed == ["meep.files.write:~/notes/**"])
    }

    @Test func denialsReadFromASubscriptionInTheirPlace() {
        let order = CountOrder.standard
        #expect(order.modules.last == "denied")
        #expect(order.totals.suffix(4) == ["denied", "sourced", "bytesReceived", "bytesSent"])
        let (stats, _) = ModuleStats.zero.applying([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13], order: order.modules)
        #expect(stats.refused == 12)
        #expect(stats.denied == 13)
    }

    @Test func aDaemonFromBeforePermissionsIsRefusedSayingWhy() {
        let message = DaemonConnection.tooOld(version: "1.0.0")
        #expect(message.contains("older than Meep2's permissions"))
        #expect(message.contains("meep 1.0.0"))
    }

    @Test func pipelinesRead() throws {
        let pipelines = try MeepJSON.decoder.decode([PipelineSummary].self, from: fixture("pipelines"))
        #expect(pipelines.map(\.name) == ["busy", "slow"])
        // busy failed under Meep2's error policy when the fixture was captured, which shows how an ended one reads.
        #expect(pipelines[0].state == .failed)
        #expect(pipelines[0].ended != nil)
        #expect(pipelines[0].reason?.contains("errors nothing handled") == true)
        #expect(pipelines[1].state == .running)
        #expect(pipelines[1].ended == nil)
    }

    @Test func aPipelineReadsWithItsCounts() throws {
        let detail = try MeepJSON.decoder.decode(PipelineDetail.self, from: fixture("busy-detail"))
        #expect(detail.modules.map(\.module) == ["Ticks", "Thirds", "WriteLine #3", "Tap #4", "WriteLine #5"])
        #expect(detail.modules[0].name == "Ticks")
        #expect(detail.modules[2].name == nil)
        #expect(detail.graphVersion == 1)
        #expect(detail.modules[0].counts.emitted > 0)
    }

    @Test func aGraphReadsWithRolesPortsAndSpans() throws {
        let graph = try MeepJSON.decoder.decode(PipelineGraph.self, from: fixture("busy-graph"))
        #expect(graph.modules.map(\.key) == ["m1", "m2", "m3", "m4", "m5"])
        #expect(graph.modules.map(\.verbRole) == [.source, .filter, .outlet, .step, .outlet])
        let tap = try #require(graph.links.first { $0.to == "m4" })
        #expect(tap.from == "m2")
        #expect(tap.linkPort == .errors)
        #expect(graph.modules[1].parameters.first?.text == "msg.Count % 3 != 0")
        #expect(graph.modules[1].span.startLine == 3)
        #expect(graph.modules[3].modifiers.first?.name == "errors")
    }

    @Test func linksReadWithWhatTheyCarried() throws {
        let detail = try MeepJSON.decoder.decode(PipelineDetail.self, from: fixture("shapes-detail"))
        let graph = try MeepJSON.decoder.decode(PipelineGraph.self, from: fixture("shapes-graph"))
        let links = try #require(detail.links)
        #expect(links.map(\.key) == graph.links.map(\.key))
        let carried = Dictionary(uniqueKeysWithValues: links.map { ($0.key, $0) })
        // Two timers merge into Keep, on inputs 1 and 2.
        #expect(graph.links.filter { $0.to == "m3" }.map(\.input) == [1, 2])
        #expect(carried["m1>m3"]!.carried + carried["m2>m3"]!.carried == detail.modules[2].counts.received)
        // Risky's errors go down both its wires: past the WriteLine on the main one, and into the @errors one.
        #expect(carried["m5>m7"]!.carried == carried["m5>m7"]!.errors)
        #expect(carried["m5>m6"]!.errors == carried["m5>m7"]!.errors)
        #expect(carried["m5>m6"]!.carried - carried["m5>m6"]!.errors == detail.modules[5].counts.received)
    }

    @Test func aFiltersCountsAddUp() throws {
        let detail = try MeepJSON.decoder.decode(PipelineDetail.self, from: fixture("shapes-detail"))
        let keep = detail.modules[2].counts
        #expect(keep.passed > 0)
        #expect(keep.heldBack > 0, "Keep holds back every seventh tick")
        #expect(keep.passed + keep.emitted + keep.heldBack == keep.handled)
    }

    @Test func countsADaemonLeavesOutReadAsZero() throws {
        let stats = try MeepJSON.decoder.decode(ModuleStats.self, from: Data(#"{"received":3,"handled":3,"emitted":1}"#.utf8))
        #expect(stats == ModuleStats(received: 3, handled: 3, emitted: 1))
        let link = try MeepJSON.decoder.decode(LinkDetail.self, from: Data(#"{"key":"m1>m2","carried":4}"#.utf8))
        #expect(link.errors == 0)
    }

    @Test(arguments: [
        ("2026-11-16T16:22:01.325359+00:00", 1_794_846_121.325359),
        ("2026-11-16T16:22:01.3253591+00:00", 1_794_846_121.3253591),
        ("2026-11-16T16:22:01Z", 1_794_846_121.0),
        ("2026-11-16T17:22:01.5+01:00", 1_794_846_121.5),
        ("2026-11-16T11:22:01-05:00", 1_794_846_121.0),
    ])
    func datesReadAsDotNetWritesThem(text: String, seconds: Double) throws {
        let date = try #require(MeepJSON.parseDate(text))
        #expect(abs(date.timeIntervalSince1970 - seconds) < 0.000_001)
    }

    @Test(arguments: ["", "yesterday", "2026-11-16", "2026-11-16T16:22:01", "2026-11-16T16:22:01+0"])
    func notDatesAreRefused(text: String) {
        #expect(MeepJSON.parseDate(text) == nil)
    }

    @Test func streamEventsAreRead() throws {
        let detail = try String(decoding: fixture("busy-detail"), as: UTF8.self)
        #expect(try DaemonConnection.statsEvent(from: Data(#"{"id":3,"event":"stats","data":\#(detail)}"#.utf8)).isStats)
        #expect(try DaemonConnection.statsEvent(from: Data(#"{"id":3,"event":"graph","data":{"version":2,"reason":"reload"}}"#.utf8))
            == .graph(GraphNotice(version: 2, reason: "reload")))
        #expect(try DaemonConnection.statsEvent(from: Data(#"{"id":3,"event":"end","data":{"reason":"busy has finished."}}"#.utf8))
            == .end("busy has finished."))
    }

    @Test(arguments: [(Duration.seconds(1), "1s"), (.milliseconds(500), "500ms"), (.milliseconds(10), "50ms"), (.seconds(2), "2s")])
    func durationsAreWrittenAsTheDaemonReadsThem(duration: Duration, text: String) {
        #expect(duration.meepText == text)
    }

    @Test func namesAreEscapedAsOnePartOfAPath() {
        #expect(DaemonConnection.escape("busy") == "busy")
        #expect(DaemonConnection.escape("a b/c") == "a%20b%2Fc")
    }

    @Test func aTappedMessageHasItsContentAndAncestors() throws {
        let frame = try MeepJSON.decoder.decode(EventFrame<TapEvent>.self, from: fixture("tap-error"))
        let event = try #require(frame.data)
        #expect(event.dropped == 3)
        #expect(event.message.isError)
        #expect(event.message.emittedBy == "Risky")
        #expect(event.message.content?["Error"]?.string?.contains("divide by zero") == true)
        #expect(event.message.fam?.first?.emittedBy == "Fast")
        #expect(event.message.fam?.first?.type == "Tick")
    }

    @Test func aConditionStaysOneValueOfTheQuery() {
        #expect(DaemonConnection.escapeQuery("msg.Count % 2 == 0 and msg.Name = \"a+b\"")
            == "msg.Count%20%25%202%20%3D%3D%200%20and%20msg.Name%20%3D%20%22a%2Bb%22")
    }
}

extension StatsEvent {
    var isStats: Bool {
        if case .stats = self { return true }
        return false
    }

}
