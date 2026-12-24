#if os(macOS)
import AppKit
import MeepClient
import Simulation
import Stage
import SwiftUI
import Testing
import TestSupport
@testable import ContinuumKit
@testable import SynesthesiaUI

/// A host's Listeners tab. With `SYNESTHESIA_SNAPSHOTS` set to a folder, it's saved there as a PNG.
@MainActor
@Suite(.simulatedHosts)
struct ListenerViewsTests {
    private func draw(_ view: some View, name: String) async throws {
        let controller = NSHostingController(rootView: view.frame(width: 1000, height: 300).background(.background))
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(CGSize(width: 1000, height: 300))
        window.orderFrontRegardless()
        controller.view.layoutSubtreeIfNeeded()
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(20)) }
        controller.view.layoutSubtreeIfNeeded()
        if let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"],
           let bitmap = controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds) {
            controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        window.close()
    }

    @Test func theTabIsDrawnWithMCPServersFirst() async throws {
        let continuum = Continuum()
        let host = continuum.add(host: "sim", title: "Sim", kind: .simulated)
        var open = PipelineSpec.notes
        open.name = "scratch"
        open.modules[0].token = nil
        open.modules[0].address = "http://127.0.0.1:7302/mcp/"
        open.modules[2].address = "meep://10.0.0.5:7380/notes"
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: [.notes, open], version: "2.0.64")
        let session = HostSession(host: host, settings: .init(replanEvery: .milliseconds(50), rateScale: 0.1)) { link }
        session.start()
        defer { session.stop() }
        try await waitUntil { host.pipelines.count == 2 }
        for pipeline in host.pipelines { pipeline.shownAs = .modules }
        try await waitUntil { host.listeners.count == 4 && host.listeners.allSatisfy { ($0.rate ?? 0) > 0 } }
        let dock = HostDock(host: host, canvas: ContinuumStage(continuum: continuum), selection: .constant(nil))
        try await draw(dock.defaultAppStorage(Self.defaults(["hostDockTab": "listeners"])), name: "listeners-tab")
        try await draw(HostsTable(continuum: continuum, selection: .constant(nil)), name: "hosts-table")
    }

    @Test func aHostWithNoneSaysWhatWouldShow() async throws {
        let host = Continuum().add(host: "sim", title: "Sim", kind: .simulated)
        try await draw(ListenersTable(host: host, selection: .constant(nil)), name: "listeners-none")
    }

    /// Settings of the test's own, so it neither reads nor changes the app's.
    private static func defaults(_ values: [String: String]) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "synesthesia-tests-listeners")!
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }
}
#endif
