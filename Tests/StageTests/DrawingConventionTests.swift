@testable import ContinuumKit
import CoreGraphics
import Foundation
import MeepClient
import Simulation
import Testing
import TestSupport
@testable import Stage

/// The canvas follows the convention Meep2's drawings share (`docs/drawing-pipelines.md` there).
@MainActor
@Suite(.simulatedHosts)
struct DrawingConventionTests {
    let size = CGSize(width: 1600, height: 1100)
    let look = TapLook.standard

    private func tangled() async throws -> (PipelineStage, StageSnapshot, HostSession) {
        let (pipeline, host, session) = try await simulated("tangled", pipelines: [.tangled])
        let stage = PipelineStage(pipeline: pipeline, host: host)
        return (stage, stage.frame(at: 1, viewSize: size), session)
    }

    @Test func aModulesTapsShareAPastelThatGoesBrownAsTheyTangle() async throws {
        let (_, snapshot, session) = try await tangled()
        defer { session.stop() }
        func wire(_ id: String) throws -> StageWire { try #require(snapshot.wires.first { $0.id == id }) }
        // Four plain Taps on Prices: half way to brown. Its one Tap on errors is counted apart, and dashed.
        for tap in ["m5", "m8", "m11", "m13"] { #expect(try wire("m3>\(tap)").color == look.color(place: 0, tangle: 0.5)) }
        #expect(try wire("m3>m15").color == look.color(place: 0, tangle: 0))
        #expect(try wire("m3>m15").kind == .errors)
        #expect(try wire("m1>m17").color == look.color(place: 1, tangle: 0), "another module's Taps have another hue")
        #expect(try wire("m3>m4").color == Theme.standard.wires.color)
        // A Tap is its line's colour, and its line passes over the others.
        #expect(snapshot.tiles.first { $0.id == "m5" }?.color == look.color(place: 0, tangle: 0.5))
        #expect(try wire("m3>m5").casing != nil && wire("m3>m4").casing == nil)
        let firstTap = try #require(snapshot.wires.firstIndex { $0.casing != nil })
        #expect(snapshot.wires[firstTap...].allSatisfy { $0.casing != nil })
    }

    @Test func aTangleIsExplainedBesideTheDrawing() async throws {
        let (stage, _, session) = try await tangled()
        defer { session.stop() }
        #expect(stage.advice.map(\.module) == ["m3"])
        #expect(stage.advice.first?.text == "Prices has 4 Taps, so their lines turn brown. Their branches could all sit under one Tap Prices.")
        #expect(stage.advice.first?.color == look.color(place: 0, tangle: 0.5))
        #expect(stage.taps(at: .wire("m1>m17"))?.tapped == "m1")
        #expect(stage.taps(at: .tile("m4")) == nil)
    }

    @Test func aTapsLineRunsClearOfTilesAndLabels() async throws {
        let (_, snapshot, session) = try await tangled()
        defer { session.stop() }
        let theme = Theme.standard
        for wire in snapshot.wires where wire.casing != nil {
            let ends = wire.id.split(separator: ">").map(String.init)
            for tile in snapshot.tiles where !ends.contains(tile.id) {
                let labelled = CGRect(x: tile.frame.minX, y: tile.frame.minY, width: max(tile.frame.width, theme.labels.minWidth),
                                      height: tile.frame.height + theme.tiles.depth + theme.labels.height)
                #expect(!wire.points.contains { labelled.insetBy(dx: -4, dy: -4).contains($0) }, "\(wire.id) runs through \(tile.id)")
            }
        }
    }

    @Test func arrowsInAndOutSayWhatTheyCarry() async throws {
        let (stage, snapshot, session) = try await tangled()
        defer { session.stop() }
        let inlet = try #require(snapshot.tiles.first { $0.id == "m1" })
        let arrow = try #require(snapshot.arrows.first { $0.id == "m1.in" })
        #expect(arrow.points.map(\.x).max()! <= inlet.frame.minX + 2)
        let label = try #require(snapshot.texts.first { $0.tile == "m1" && $0.string == "HttpRequest" })
        #expect(label.origin.x < arrow.points.map(\.x).min()!)
        // Every outlet has one, and nothing else does; what goes out is what it's given.
        let outlets = Set(snapshot.arrows.map(\.id).filter { $0.hasSuffix(".out") })
        #expect(outlets == Set(["m4", "m7", "m10", "m12", "m14", "m16", "m20", "m22"].map { "\($0).out" }))
        #expect(snapshot.texts.contains { $0.tile == "m7" && $0.string == "Batched" })
        #expect(snapshot.texts.contains { $0.tile == "m16" && $0.string == "ErrorMessage" })
        // They aren't links, but pointing at what one carries is pointing at its tile.
        #expect(!snapshot.wires.contains { $0.id.contains(".") })
        let view = snapshot.camera.viewPoint(CGPoint(x: label.origin.x + 10, y: label.origin.y - 4), in: size)
        #expect(stage.hit(at: view) == .tile("m1"))
        #expect(stage.crossing(of: "m1") == EdgeCrossing(module: "m1", isInward: true, types: "HttpRequest"))
    }

    @Test func anOutletWithMoreUnderItHasRoomForItsArrow() async throws {
        let spec = PipelineSpec(name: "through", modules: [
            .init("Interval", .source, name: "Ticks", rate: 5), .init("Save", .outlet, name: "Kept", from: [0]),
            .init("WriteLine", .outlet, from: [1]), .init("WriteLine", .outlet, from: [1]),
        ])
        let (pipeline, host, session) = try await simulated("through", pipelines: [spec])
        defer { session.stop() }
        let snapshot = PipelineStage(pipeline: pipeline, host: host).frame(at: 1, viewSize: size)
        let label = try #require(snapshot.texts.first { $0.tile == "m2" && $0.string == "Tick" })
        for tile in snapshot.tiles { #expect(!tile.frame.insetBy(dx: -4, dy: -4).contains(label.origin)) }
        for wire in snapshot.wires { #expect(wire.distance(to: CGPoint(x: label.origin.x + 8, y: label.origin.y - 4)) > 10, "\(wire.id) runs through the label") }
    }

    @Test func tilesAreArrangedAsTheTextIsWritten() async throws {
        let (stage, snapshot, session) = try await tangled()
        defer { session.stop() }
        func row(_ id: String, in snapshot: StageSnapshot) throws -> CGFloat { try #require(snapshot.tiles.first { $0.id == id }).frame.midY }
        // Orders, Valid, Prices and Reply are each other's first children; each Tap starts a tree below, in order.
        for id in ["m2", "m3", "m4"] { #expect(try row(id, in: snapshot) == row("m1", in: snapshot)) }
        let trees = try ["m1", "m5", "m8", "m11", "m13", "m15", "m17"].map { try row($0, in: snapshot) }
        #expect(trees == trees.sorted() && Set(trees).count == trees.count)
        #expect(try row("m20", in: snapshot) < row("m22", in: snapshot))
        // What a proposal takes out stays where it was among the rest, marked.
        var graph = try #require(stage.pipeline.graph)
        graph.modules.removeAll { ["m8", "m9", "m10"].contains($0.key) }
        graph.links.removeAll { ["m8", "m9", "m10"].contains($0.to) }
        stage.show(proposal: ProposalGraph(graph: graph, added: []))
        let proposed = stage.frame(at: 5, viewSize: size)
        #expect(try row("m5", in: proposed) < row("m8", in: proposed) && row("m8", in: proposed) < row("m11", in: proposed))
        // The person can have fewer wires cross instead.
        stage.show(proposal: nil)
        var theme = Theme.standard
        theme.arrangement = .fewestCrossings
        #expect(theme.layoutMetrics != Theme.standard.layoutMetrics)
    }

    @Test func copiesAndTextFromOutsideAreMarked() async throws {
        let (_, snapshot, session) = try await tangled()
        defer { session.stop() }
        #expect(snapshot.tiles.filter(\.isCopy).map(\.id) == ["m21", "m22"])
        // Orders brings in text, and so does what Prices fetches; Reply's answer goes nowhere, so has no funnel.
        #expect(Set(snapshot.arrows.map(\.id).filter { $0.hasSuffix(".outside") }) == ["m1.outside", "m3.outside"])
    }

    @Test func aTangleIsTidiedAsSoonAsAProposalIsShown() async throws {
        let (stage, _, session) = try await tangled()
        defer { session.stop() }
        var graph = try #require(stage.pipeline.graph)
        graph.modules.removeAll { ["m11", "m12", "m13", "m14"].contains($0.key) }
        graph.links.removeAll { ["m11", "m12", "m13", "m14"].contains($0.to) || ["m11", "m13"].contains($0.from) }
        stage.show(proposal: ProposalGraph(graph: graph, added: []))
        let snapshot = stage.frame(at: 2, viewSize: size)
        #expect(stage.advice.isEmpty)
        #expect(snapshot.wires.first { $0.id == "m3>m5" }?.color == look.color(place: 0, tangle: 0))
    }

    @Test func coloursComeFromOKLCH() {
        func near(_ a: StageColor, _ b: StageColor) -> Bool { (0..<4).allSatisfy { abs(a[$0] - b[$0]) < 0.01 } }
        #expect(near(StageColor(lightness: 1, chroma: 0, hue: 0), StageColor(hex: 0xFFFFFF)))
        #expect(near(StageColor(lightness: 0.62796, chroma: 0.25768, hue: 29.234), StageColor(hex: 0xFF0000)))
        // All the way tangled, every hue has come to the same brown, which no role has.
        let brown = look.color(place: 0, tangle: 1)
        for place in 1..<8 { #expect(near(look.color(place: place, tangle: 1), brown)) }
        for role in VerbRole.allCases { #expect(!near(Theme.standard.roles[role].color, brown)) }
        #expect(!near(look.color(place: 0, tangle: 0), look.color(place: 1, tangle: 0)))
    }
}
