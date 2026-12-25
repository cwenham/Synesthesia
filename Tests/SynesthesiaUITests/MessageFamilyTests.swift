import Foundation
import MeepClient
import Stage
import SwiftUI
import Testing
@testable import ContinuumKit
@testable import SynesthesiaUI

/// A probe's message and who made each of its ancestors, wherever that was. With `SYNESTHESIA_SNAPSHOTS` set to a
/// folder, it's drawn there.
@MainActor
struct MessageFamilyTests {
    private static let elsewhere = MessageOrigin(daemon: "5cfb650d", pipeline: "greenhouse", module: "m1")

    private func ancestor(_ type: String, by maker: String?, module: String? = nil, from: MessageOrigin? = nil) -> TappedMessage.Ancestor {
        .init(type: type, id: UUID().uuidString, created: Date(timeIntervalSince1970: 1_798_000_000), emittedBy: maker, module: module, from: from)
    }

    @Test func anAncestorSaysWhoMadeItAndWhere() {
        #expect(AncestorMark.text(for: ancestor("Tick", by: "Beds"), in: nil) == "Tick from Beds")
        #expect(AncestorMark.text(for: ancestor("Tick", by: "Beds"), in: "greenhouse on Lab") == "Tick from Beds, in greenhouse on Lab")
        // Another pipeline's own credential isn't this one's.
        #expect(AncestorMark.text(for: ancestor("VerifiedMessage", by: "Pipeline"), in: "greenhouse on Lab") == "VerifiedMessage from the pipeline's own credential, in greenhouse on Lab")
        #expect(AncestorMark.text(for: ancestor("ConnectionProof", by: nil), in: nil) == "ConnectionProof")
    }

    @Test func whyAModuleCantBePickedOutIsSaid() {
        #expect(AncestorMark.whyNotPicked(.elsewhere(Self.elsewhere), name: "Beds") == "Beds made it in a pipeline that isn't running on a host followed here")
        #expect(AncestorMark.whyNotPicked(.elsewhere(MessageOrigin(via: "recording", pipeline: "greenhouse")), name: "Beds").contains("was recorded"))
        #expect(AncestorMark.whyNotPicked(.elsewhere(MessageOrigin()), name: "Beds").contains("didn't say which it is"))
    }

    #if os(macOS)
    /// Each ancestor has a line of its own, however long, in the width a probe has.
    @Test func aLongFamilyFitsAProbesWidth() throws {
        let continuum = Continuum()
        let office = MeepPipeline(host: "studio", name: "office"), greenhouse = MeepPipeline(host: "lab", name: "greenhouse")
        let span = GraphSpan(file: "p.meep", startLine: 1, startColumn: 1, endLine: 1, endColumn: 2)
        office.graph = PipelineGraph(name: "office", path: "office.meep", version: 1, modules: [
            GraphModule(key: "m1", number: 1, module: "Frames", verb: "Listen", role: .inlet, inflections: ["Meep"], span: span),
        ], links: [])
        let lab = continuum.add(host: "lab", title: "Lab", kind: .simulated)
        lab.identity = HostIdentity(id: "5cfb650d", names: ["lab"], addresses: [], version: "2.0.74")
        lab.pipelines = [greenhouse]
        let stage = PipelineStage(pipeline: office, host: nil)
        let message = TappedMessage(
            type: "Tick", id: "1", created: Date(timeIntervalSince1970: 1_798_000_000), emittedBy: "Frames", module: "m1", content: ["Count": 54],
            fam: [
                ancestor("Tick", by: "Beds", module: nil, from: Self.elsewhere), ancestor("VerifiedMessage", by: "Pipeline", from: MessageOrigin(daemon: "5cfb650d", pipeline: "greenhouse")),
                ancestor("ConnectionProof", by: nil), ancestor("VerifiedMessage", by: "Pipeline"),
            ]
        )
        let row = MessageRow(message: message, stage: stage, tapped: "m1", expanded: .constant(true)).padding(10).frame(width: 320).background(.background)
            .environment(\.workspace, Workspace(continuum: continuum))
        let controller = NSHostingController(rootView: row)
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.setContentSize(controller.view.fittingSize)
        controller.view.layoutSubtreeIfNeeded()
        #expect(controller.view.fittingSize.width == 320 && controller.view.fittingSize.height > 120)
        if let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"],
           let bitmap = controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds) {
            controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("message-family.png"))
        }
    }
    #endif
}
