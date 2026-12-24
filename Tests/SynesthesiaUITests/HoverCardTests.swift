import ContinuumKit
import CoreGraphics
import Foundation
import ImageIO
import Simulation
import Stage
import SwiftUI
import Testing
import TestSupport
import UniformTypeIdentifiers
@testable import SynesthesiaUI

/// Renders the hover cards off screen. With `SYNESTHESIA_SNAPSHOTS` set to a folder, each is saved there as a PNG.
@MainActor
@Suite(.simulatedHosts)
struct HoverCardTests {
    @Test func aModulesCardShowsItsCountsAndWhereItsWritten() async throws {
        let (stage, session) = try await stage(for: "orders")
        defer { session.stop() }
        let image = try #require(render(HoverCard(hit: .tile("m2"), stage: stage)))
        save(image, as: "card-module")
        #expect(image.width > 200 && image.height > 150)
    }

    @Test func aWiresCardSaysWhatItsParticlesMean() async throws {
        let (stage, session) = try await stage(for: "orders")
        defer { session.stop() }
        let image = try #require(render(HoverCard(hit: .wire("m1>m2"), stage: stage)))
        save(image, as: "card-wire")
        #expect(image.width > 200)
    }

    @Test func aCardIsAsTallAsItsWrappedText() throws {
        let text = Text(String(repeating: "What it makes is trusted with nothing. ", count: 8))
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        let card = try #require(render(text.cardStyle()))
        let wrapped = try #require(render(text.frame(width: 340, alignment: .leading).cardStyle()))
        #expect(abs(card.height - wrapped.height) <= 2)
        let short = try #require(render(Text("Short").cardStyle()))
        #expect(short.width < card.width / 2, "a short one is no wider than it needs")
        #expect(short.height < card.height)
    }

    @Test func aTangleIsExplainedOnItsCardsAndBesideTheCanvas() async throws {
        let (stage, session) = try await stage(for: "tangled", pipelines: [.tangled])
        defer { session.stop() }
        _ = stage.frame(at: 1, viewSize: CGSize(width: 1200, height: 800))
        #expect(stage.advice.count == 1)
        save(try #require(render(HoverCard(hit: .wire("m3>m5"), stage: stage))), as: "card-tap-line")
        save(try #require(render(HoverCard(hit: .tile("m17"), stage: stage))), as: "card-tap")
        save(try #require(render(HoverCard(hit: .tile("m1"), stage: stage))), as: "card-inlet")
        let list = try #require(render(DesignAdviceList(stage: stage).frame(width: 340)))
        save(list, as: "advice")
        #expect(list.height > 60)
    }

    @Test func aListenersCardSaysWhatItServesAndWhatItsTrustedWith() async throws {
        var tools = PipelineSpec.ModuleSpec("Listen", .inlet, name: "Tools", rate: 5, address: "http://127.0.0.1:7400/mcp/")
        tools.serves = "mcp"
        tools.token = "notes-mcp"
        var morning = PipelineSpec.ModuleSpec("Interval", .source, name: "Morning", rate: 5)
        morning.summary = "07:00 Mon–Fri"
        morning.trust = ["meep.data.write"]
        let spec = PipelineSpec(name: "notes", modules: [tools, .init("WriteLine", .outlet, from: [0, 2]), morning])
        let (stage, session) = try await stage(for: "notes", pipelines: [spec])
        defer { session.stop() }
        save(try #require(render(HoverCard(hit: .tile("m1"), stage: stage))), as: "card-listen")
        save(try #require(render(HoverCard(hit: .tile("m3"), stage: stage))), as: "card-trust")
    }

    @Test func aGroupsCardsSayWhoRunsWhat() async throws {
        let fixture = try await FollowedGroup()
        defer { fixture.stop() }
        await fixture.group.setBehind("oak", by: 3)
        await fixture.group.cutOff("elm")
        try await fixture.waitUntil { continuum in
            continuum.groups.first?.pipeline("orders")?.copy(onHost: "oak")?.behind == 3 && continuum.host("elm")?.standing(of: "orders")?.isTroubled == true
        }
        let ash = try #require(fixture.continuum.host("ash")), elm = try #require(fixture.continuum.host("elm"))
        save(try #require(render(HostCard(host: ash))), as: "card-group-host")
        let running = try #require(ash.pipeline("orders")), cut = try #require(elm.pipeline("orders"))
        save(try #require(render(PipelineCard(pipeline: running, host: ash))), as: "card-group-runs")
        save(try #require(render(PipelineCard(pipeline: cut, host: elm))), as: "card-group-cut-off")
        let oak = try #require(fixture.continuum.host("oak")?.pipeline("orders"))
        #expect(oak.stateHelp(on: fixture.continuum.host("oak")) == "On standby: Ash runs it. This host is ready to take over, 3 changes to its state behind. Its counts stay at 0 here.")
        let canvas = ContinuumStage(continuum: fixture.continuum)
        canvas.show(nil, animated: false)
        for step in 1..<4 { _ = canvas.frame(at: Double(step), viewSize: CGSize(width: 1200, height: 800)) }
        let line = try #require(canvas.groupLinesOnScreen.first { $0.title == "Ash and Elm" })
        save(try #require(render(GroupLineCard(line: line))), as: "card-group-line")
    }

    private func stage(for name: String, pipelines: [PipelineSpec] = PipelineSpec.demo) async throws -> (PipelineStage, HostSession) {
        let continuum = Continuum()
        let host = continuum.add(host: "sim", kind: .simulated)
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: pipelines)
        let session = HostSession(host: host, settings: .init(leastDetail: .modules, replanEvery: .milliseconds(50), rateScale: 0.1)) { link }
        session.start()
        while host.pipeline(name)?.links.first?.isCounted != true || (host.pipeline(name)?.modules.first?.rates[.emitted] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (PipelineStage(pipeline: host.pipeline(name)!, host: host), session)
    }

    private func render(_ view: some View) -> CGImage? {
        let renderer = ImageRenderer(content: view.fixedSize().padding(8).background(Color(white: 0.2)))
        renderer.scale = 2
        return renderer.cgImage
    }

    private func save(_ image: CGImage, as name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}
