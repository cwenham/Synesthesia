import Foundation
import Testing
@testable import MeepClient

/// What a daemon says of itself from Meep2 bdef38a (2.0.74): which build it is, its own verbs, and which module made a
/// message, on whichever daemon. Each is its own reply, with names and addresses made anonymous: `office` listens for
/// what `greenhouse`, on another daemon, sends it over `meep://`.
struct HostContractTests {
    private func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try MeepJSON.decoder.decode(type, from: Data(contentsOf: url))
    }

    @Test func aDaemonSaysWhichCommitItWasBuiltFrom() throws {
        let info = try fixture("info-build", as: DaemonInfo.self)
        #expect(info.build?.inFull == "2.0.74 at bdef38a" && info.uncommitted == false)
        #expect(try fixture("info", as: DaemonInfo.self).build?.commit == nil, "an older one doesn't")
    }

    @Test func aDaemonsVerbsSayWhereTheirCSharpIsInItsRepository() throws {
        struct Reply: Decodable { var verbs: [VerbEntry] }
        let verbs = try fixture("host-verbs", as: Reply.self).verbs
        let fetch = try #require(verbs.first { $0.verb == "Fetch" && $0.inflection == "HTTP" }?.source)
        #expect(fetch.path == "src/Meep2.Modules/Fetch.cs" && fetch.file == nil, "its own files aren't here to read")
        #expect(fetch.line == 25 && fetch.handler == 59)
        #expect(fetch.url?.contains("/bdef38aad95954b27b18a6516d706f7444e497f2/") == true)
    }

    @Test func aMessageFromAnotherDaemonSaysSo() throws {
        let message = try fixture("tap-from", as: TapEvent.self).message
        #expect(message.module == "m1" && message.emittedBy == "Frames" && message.from == nil)
        let family = try #require(message.fam)
        #expect(family.map(\.type) == ["VerifiedMessage", "ConnectionProof", "VerifiedMessage"])
        let sent = try #require(family[0].from)
        #expect(sent.via == "meep" && sent.pipeline == "greenhouse" && sent.daemon == "5cfb650d-d745-4eea-bb4e-2dd98ef38b51" && !sent.isRecorded)
        #expect(sent.module == nil, "its pipeline's own credential, not a module's")
        #expect(family[2].from == nil, "this pipeline's own")
    }

    private func pipeline() -> PipelineGraph {
        let span = GraphSpan(file: "p.meep", startLine: 1, startColumn: 1, endLine: 1, endColumn: 2)
        return PipelineGraph(name: "p", path: "p.meep", version: 1, modules: [
            GraphModule(key: "m1", number: 1, module: "Frames", verb: "Listen", role: .inlet, inflections: ["Meep"], span: span),
            GraphModule(key: "m2", number: 2, module: "Page", verb: "Where", role: .filter, span: span),
            GraphModule(key: "m3", number: 3, module: "Page", verb: "Where", role: .filter, span: span),
        ], links: [GraphLink(from: "m1", to: "m2"), GraphLink(from: "m2", to: "m3")])
    }

    /// What a name alone can't tell, the daemon does: which of two modules called Page, and whose.
    @Test func theDaemonsWordOnWhoMadeAMessageComesFirst() {
        let graph = pipeline()
        func made(by name: String?, module: String? = nil, from: MessageOrigin? = nil) -> MessageMaker {
            graph.maker(of: TappedMessage.Ancestor(type: "Message", id: "1", created: Date(), emittedBy: name, module: module, from: from), tappedAt: "m3")
        }
        #expect(made(by: "Page", module: "m2") == .module("m2") && made(by: "Page", module: "m3") == .module("m3"))
        let origin = MessageOrigin(daemon: "d", pipeline: "greenhouse", module: "m2")
        #expect(made(by: "Page", module: "m2", from: origin) == .elsewhere(origin), "m2 is a key of the other pipeline's")
        #expect(made(by: "Gone", module: "m9") == .unknown, "one taken out since")
        // An older daemon gives only the name, which could be the other pipeline's.
        #expect(made(by: "Page") == .maybeElsewhere && made(by: nil) == .unknown)
    }
}
