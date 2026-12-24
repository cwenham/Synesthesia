import Foundation
import Testing
@testable import MeepClient

/// What a graph says of its pipeline's shape, by the convention Meep2's drawings share (`docs/drawing-pipelines.md` there).
struct PipelineShapeTests {
    /// `source` with a Tap for each of `ports`.
    private func tapped(_ ports: [LinkPort]) -> PipelineGraph {
        let span = GraphSpan(file: "p.meep", startLine: 1, startColumn: 1, endLine: 1, endColumn: 2)
        let taps = ports.indices.map { GraphModule(key: "t\($0)", number: $0 + 2, module: "Tap #\($0 + 2)", verb: "Tap", role: .tap, span: span) }
        return PipelineGraph(
            name: "p", path: "p.meep", version: 1,
            modules: [GraphModule(key: "m1", number: 1, module: "Ticks", verb: "Interval", role: .source, span: span, name: "Ticks")] + taps,
            links: ports.enumerated().map { GraphLink(from: "m1", to: "t\($0)", port: $1, types: ["ErrorMessage", "Tick"]) }
        )
    }

    @Test(arguments: [(1, 0), (2, 0), (3, 0.25), (4, 0.5), (6, 1), (9, 1)])
    func tapsPastTwoOfAKindAreATangle(count: Int, tangle: Double) throws {
        let group = try #require(tapped(Array(repeating: .main, count: count)).tapGroups.first)
        #expect(group.taps.count == count && group.tangle == tangle)
        #expect((group.advice(for: "Ticks") == nil) == (tangle == 0))
    }

    @Test func tapsOnErrorsAreCountedApart() {
        let groups = tapped([.main, .errors, .main, .errors, .errors]).tapGroups
        #expect(groups.map(\.takesErrors) == [false, true])
        #expect(groups.map(\.taps.count) == [2, 3])
        #expect(groups.allSatisfy { $0.place == 0 && $0.tapped == "m1" }, "one module's Taps share a colour")
        #expect(groups[0].tangle == 0)
        #expect(groups[1].advice(for: "Ticks") == "Ticks has 3 Taps with @errors, so their lines turn brown. Their branches could all sit under one Tap Ticks @errors.")
    }

    @Test func whatALinkCarriesIsSaidWithoutTheErrorsAnyCan() {
        #expect(PipelineGraph.typesCarried(by: [GraphLink(from: "a", to: "b", types: ["ErrorMessage", "HttpRequest"])]) == "HttpRequest")
        #expect(PipelineGraph.typesCarried(by: [GraphLink(from: "a", to: "b", types: ["ErrorMessage"])]) == "ErrorMessage")
        #expect(PipelineGraph.typesCarried(by: [
            GraphLink(from: "a", to: "c", types: ["Tick"]), GraphLink(from: "b", to: "c", types: ["Row", "Tick"], undeclared: true),
        ]) == "Tick | Row | …")
        #expect(PipelineGraph.typesCarried(by: []) == "Message")
    }

    @Test func aRealGraphSaysWhatCrossesItsEdge() throws {
        let url = try #require(Bundle.module.url(forResource: "december-graph", withExtension: "json", subdirectory: "Fixtures"))
        let graph = try MeepJSON.decoder.decode(PipelineGraph.self, from: Data(contentsOf: url))
        let crossings = graph.edgeCrossings
        #expect(crossings.first { $0.module == "m6" } == EdgeCrossing(module: "m6", isInward: true, types: "HttpRequest"))
        #expect(crossings.first { $0.module == "m4" }?.isInward == false)
        #expect(graph.tapGroups.map(\.taps) == [["m9"]])
    }
}
