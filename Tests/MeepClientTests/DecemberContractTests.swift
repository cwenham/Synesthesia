import Foundation
import Testing
@testable import MeepClient

/// What Meep2 added between fa6b467 and 5ae3c08 (its hand-over, "Since phase 7"). `december-graph` and `copies-graph` were
/// captured from Meep2 at 5c3aa9d, with paths made anonymous: a scheduled Interval, `@trust`, a Listen, a Tap and SQL
/// verbs in the first, and a Distribute over a named branch in the second.
struct DecemberContractTests {
    private func graph(_ name: String) throws -> PipelineGraph {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try MeepJSON.decoder.decode(PipelineGraph.self, from: Data(contentsOf: url))
    }

    @Test func aScheduleHasAShortForm() throws {
        let graph = try graph("december-graph")
        #expect(graph.modules[0].summary == "07:00 Mon–Fri (Europe/London)")
        #expect(graph.modules[2].summary == nil, "a period says what it means already")
    }

    @Test func trustTellsNothingFromSomethingFromNotNarrowed() throws {
        let modules = try graph("december-graph").modules
        #expect(modules.first { $0.verb == "Listen" }?.trust == [])
        #expect(modules.first { $0.name == "Ticks" }?.trust == ["meep.data.write"])
        #expect(modules.first { $0.name == "Morning" }?.trust == nil)
    }

    @Test func parametersAreWrittenAsMeeplangWritesThem() throws {
        let modules = try graph("december-graph").modules
        #expect(modules.first { $0.verb == "Insert" }?.parameters.map(\.written) == ["into Orders"])
        #expect(modules.first { $0.verb == "Delete" }?.parameters.map(\.written) == ["from Orders", #"where "Count < 0""#])
        #expect(modules[0].parameters.map(\.written) == [#""07:00 on weekdays""#, #"zone="Europe/London""#])
    }

    @Test func tapsAndRoutersHaveRolesOfTheirOwn() throws {
        #expect(try graph("december-graph").modules.first { $0.verb == "Tap" }?.verbRole == .tap)
        #expect(try graph("copies-graph").modules.first { $0.verb == "Distribute" }?.verbRole == .router)
        let odd = #"{"key":"m1","number":1,"module":"X #1","verb":"X","role":"oracle","inflections":[],"parameters":[],"modifiers":[],"span":{"file":"x","startLine":1,"startColumn":1,"endLine":1,"endColumn":2},"feeder":false}"#
        #expect(try MeepJSON.decoder.decode(GraphModule.self, from: Data(odd.utf8)).verbRole == .step, "one not known yet is a step")
    }

    // MARK: States

    @Test func aPipelineOnStandbyIsLoadedButNotLive() throws {
        let json = #"{"name":"greenhouse","path":"/example/greenhouse.meep","state":"standby","started":"2026-12-23T20:00:00+00:00","warnings":[],"reason":"following strawberry.local, at frame 1204 of term 3","graphVersion":1,"restarts":0,"watching":true}"#
        let summary = try MeepJSON.decoder.decode(PipelineSummary.self, from: Data(json.utf8))
        #expect(summary.state == .standby)
        #expect(!summary.state.isLive && summary.state.isLoaded)
        #expect(summary.reason == "following strawberry.local, at frame 1204 of term 3")
        for state in PipelineState.allCases where state.isLive { #expect(state.isLoaded) }
        #expect(!PipelineState.stopped.isLoaded && !PipelineState.failed.isLoaded)
    }

    // MARK: Saved state and machines

    private func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try MeepJSON.decoder.decode(type, from: Data(contentsOf: url))
    }

    /// Captured from a daemon running a pipeline, just after a Batch was taken out of it.
    @Test func savedStateSaysWhatEachModuleKeepsAndWhatWasTakenOut() throws {
        let state = try fixture("state", as: SavedState.self)
        #expect(state.pipeline == "lamps" && state.running && state.snapshot != nil && state.notices.isEmpty)
        #expect(state.containers.map(\.verb) == ["Interval", "Changed", "Expect", "Interval"])
        #expect(state.containers.map(\.name) == ["tick", "values", "keys", "tick"])
        #expect(state.containers.map(\.kind) == [.value, .map, .map, .value])
        #expect(state.containers[2].shape == "by=msg.Count % 4; after=; quiet")
        #expect(state.containers.allSatisfy { $0.entries == nil })
        #expect(state.bytes == state.containers.map(\.bytes).reduce(0, +))
        let aside = try #require(state.setAside.first)
        #expect(aside.containers.first?.verb == "Batch" && aside.containers.first?.kind == nil)
        #expect(aside.until.timeIntervalSince(aside.since) == 7 * 86_400)
    }

    @Test func savedEntriesHoldValuesAndWholeMessages() throws {
        let state = try fixture("state-entries", as: SavedState.self)
        let tick = try #require(state.containers.first?.entries?.first)
        #expect(tick.key.isEmpty && tick.value.array?.count == 2)
        let held = try #require(state.containers.first { $0.name == "held" }?.entries?.first)
        #expect(held.value["type"] == "Tick" && held.value["content"]?["Count"] == 1)
    }

    @Test func machinesSayWhereTheyAreAndWhoLoadedTheirModel() throws {
        let list = try fixture("machines", as: MachineList.self)
        #expect(list.store == "this daemon" && !list.isShared)
        #expect(list.machines.map(\.name) == ["hall", "porch"])
        #expect(list.machines.allSatisfy { $0.model == "Lamp" && $0.moves > 0 })
        let loader = try #require(list.models.first?.loadedBy)
        #expect(loader.pipeline == "lamps" && loader.daemon?.count == 36)
        #expect(MachineModel(name: "x", by: "on and on on ash.local").loadedBy == .init(pipeline: "on and on", daemon: "ash.local"))
    }

    // MARK: Groups

    private func groupStatus(_ name: String) throws -> GroupStatus {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try MeepJSON.decoder.decode(GroupStatus.self, from: Data(contentsOf: url))
    }

    /// Captured from three daemons in a group on one Mac.
    @Test func theLeaderSaysHowEachMemberIsDoing() throws {
        let status = try groupStatus("raft-leader")
        #expect(status.inGroup && status.state == .leader && status.leader == status.daemon)
        #expect(status.members.count == 3 && status.members.allSatisfy(\.isVoter))
        let own = try #require(status.members.first { $0.isSelf == true })
        #expect(own.id == status.daemon && own.leader == true && own.connected == nil)
        let other = try #require(status.members.first { $0.isSelf == false })
        #expect(other.connected == true && other.match != nil && other.progress == "replicate")
        #expect(other.machine == "127.0.0.1" && other.place.hasPrefix("127.0.0.1:739"))
        let standby = try #require(status.standby.first)
        #expect(standby.state == .active && standby.followers?.count == 2 && standby.followers?.first?.behind != nil)
        #expect(status.merging.first?.peers?.allSatisfy(\.connected) == true)
    }

    @Test func aFollowerSaysWhomItFollows() throws {
        let status = try groupStatus("raft-follower")
        #expect(status.state == .follower && status.leader != status.daemon)
        #expect(status.standby.first?.state == .following)
        #expect(status.standby.first?.note?.hasPrefix("following 127.0.0.1, at frame") == true)
    }

    @Test func aDaemonInNoGroupSaysLittle() throws {
        let json = #"{"daemon":"45b0d606","inGroup":false,"term":0,"commit":0,"members":[]}"#
        let status = try MeepJSON.decoder.decode(GroupStatus.self, from: Data(json.utf8))
        #expect(!status.inGroup && status.group == nil && status.standby.isEmpty)
        let named = GroupMember(id: "x", role: "learner (to be a voter)", address: "meep://strawberry.local:7380/@raft")
        #expect(named.machine == "strawberry" && !named.isVoter)
    }

    @Test func aListenerSaysWhatItServesAndWhichSecretOpensIt() throws {
        let json = #"[{"pipeline":"notes","module":"m1","label":"Tools","address":"http://127.0.0.1:7400/mcp/","protocol":"mcp","token":"notes-mcp"},{"pipeline":"p","module":"m2","label":"Peers","address":"meep://0.0.0.0:7380/orders"}]"#
        let listens = try MeepJSON.decoder.decode([ListenAddress].self, from: Data(json.utf8))
        #expect(listens[0].protocol == "mcp" && listens[0].token == "notes-mcp")
        #expect(listens[1].protocol == nil && listens[1].token == nil)
    }

    // MARK: Message families

    @Test func copiesThatShareANameAreToldApartByWhatAMessageCameThrough() throws {
        let graph = try graph("copies-graph")
        let pages = graph.modules.filter { $0.name == "Page" }
        #expect(pages.map(\.key) == ["m6", "m8"] && pages[1].copyOf == "m6")
        // Seen at each copy's own WriteLine, only that copy is upstream.
        #expect(graph.maker(called: "Page", ofMessagesFrom: "m7") == .module("m6"))
        #expect(graph.maker(called: "Page", ofMessagesFrom: "m9") == .module("m8"))
        #expect(graph.maker(called: "Slow", ofMessagesFrom: "m9") == .module("m4"))
        // Ticks is in the pipeline, but its messages never come this way.
        #expect(graph.maker(called: "Ticks", ofMessagesFrom: "m9") == .unknown)
        var joined = graph
        joined.links.append(GraphLink(from: "m8", to: "m7"))
        #expect(joined.maker(called: "Page", ofMessagesFrom: "m7") == .severalModules)
    }

    private func pipeline(from source: GraphModule) -> PipelineGraph {
        PipelineGraph(name: "p", path: "p.meep", version: 1, modules: [
            source,
            GraphModule(key: "m2", number: 2, module: "Where #2", verb: "Where", role: .filter, span: source.span),
        ], links: [GraphLink(from: "m1", to: "m2")])
    }

    @Test func messagesFromAnotherDaemonOrARecordingMayNameItsModules() {
        let span = GraphSpan(file: "p.meep", startLine: 1, startColumn: 1, endLine: 1, endColumn: 2)
        func source(_ verb: String, _ inflection: String, _ value: String) -> GraphModule {
            GraphModule(key: "m1", number: 1, module: "\(verb) #1", verb: verb, role: .inlet, inflections: [inflection],
                        parameters: [GraphParameter(text: value, span: span)], span: span)
        }
        for brings in [source("Listen", "Meep", #""meep://0.0.0.0:7380/orders""#), source("Replay", "Replay", #""orders.meeprec""#),
                       source("Listen", "Listen", #""meep://0.0.0.0/x""#)] {
            let graph = pipeline(from: brings)
            #expect(graph.carriesOthersMessages(outOf: "m2"))
            #expect(graph.maker(called: "Where #2", ofMessagesFrom: "m2") == .maybeElsewhere)
        }
        let web = pipeline(from: source("Listen", "HTTP", #""http://0.0.0.0:8080/""#))
        #expect(!web.carriesOthersMessages(outOf: "m2"))
        #expect(web.maker(called: "Listen #1", ofMessagesFrom: "m2") == .module("m1"))
    }

    @Test func aLoopInTheGraphEndsTheSearch() {
        let span = GraphSpan(file: "p.meep", startLine: 1, startColumn: 1, endLine: 1, endColumn: 2)
        var graph = pipeline(from: GraphModule(key: "m1", number: 1, module: "A", verb: "Batch", role: .step, span: span))
        graph.links.append(GraphLink(from: "m2", to: "m1"))
        #expect(graph.upstream(of: "m1") == ["m1", "m2"])
    }

    @Test func aMessageWhoseTypeIsntLoadedIsCalledWhatItWasRecordedAs() {
        let recorded = TappedMessage(
            type: "RecordedMessage", id: "1", created: Date(),
            content: ["Type": ["Name": "MeepQ.RabbitMessage", "Assembly": "MeepQ", "Version": "1.0", "ShortName": "RabbitMessage"], "Fields": ["Body": "hi"]]
        )
        #expect(recorded.typeName == "RabbitMessage" && recorded.recordedAs == "RabbitMessage")
        let tick = TappedMessage(type: "Tick", id: "2", created: Date())
        #expect(tick.typeName == "Tick" && tick.recordedAs == nil)
    }
}
