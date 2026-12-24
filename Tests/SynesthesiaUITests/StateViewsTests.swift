#if os(macOS)
import AppKit
import Foundation
import MeepClient
import Simulation
import Stage
import SwiftUI
import Testing
import TestSupport
@testable import ContinuumKit
@testable import SynesthesiaUI

/// The State tab and a host's Machines tab. With `SYNESTHESIA_SNAPSHOTS` set to a folder, each is saved there as a PNG.
@MainActor
@Suite(.simulatedHosts)
struct StateViewsTests {
    private func following(readsState: Bool = true) async throws -> (MeepHost, HostSession) {
        let host = Continuum().add(host: "sim", title: "Sim", kind: .simulated)
        let link = SimulatedHost(name: "sim", latency: .milliseconds(1), pipelines: [.lamps], readsState: readsState)
        let session = HostSession(host: host, settings: .init(statsEvery: .milliseconds(50), listEvery: .milliseconds(50))) { link }
        session.start()
        try await waitUntil { host.pipeline("lamps")?.graph != nil && host.pipeline("lamps")?.modules.isEmpty == false && host.identity != nil }
        return (host, session)
    }

    /// Draws a view in a window off screen, once what it asks for has come.
    private func draw(_ view: some View, name: String, until ready: () -> Bool) async throws {
        let controller = NSHostingController(rootView: view.frame(width: 1000, height: 300).background(.background))
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(CGSize(width: 1000, height: 300))
        window.orderFrontRegardless()
        controller.view.layoutSubtreeIfNeeded()
        try await waitUntil { ready() }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(20)) }
        controller.view.layoutSubtreeIfNeeded()
        if let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_SNAPSHOTS"],
           let bitmap = controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds) {
            controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        window.close()
    }

    @Test func theRowsSayWhoKeepsWhat() async throws {
        let (host, session) = try await following()
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        #expect(StateRows(lamps, on: host).isEmpty)
        let task = Task { await host.followSavedState(of: lamps) }
        defer { task.cancel() }
        try await waitUntil { lamps.savedState.value != nil && host.machines.value != nil }
        let rows = StateRows(lamps, on: host)
        #expect(rows.kept.map(\.owner) == ["Ticks", "Heartbeats", "Batch #5", "Habits"])
        #expect(rows.kept.map(\.holds) == ["one value", "4 entries", "32 entries", "1,204 entries"])
        #expect(rows.kept[1].module == "m4" && rows.kept[1].nameHelp.contains("by=msg.Count % 4"))
        #expect(rows.machines.map(\.name) == ["on:bright", "off"])
        #expect(rows.machines[0].note == "Lamp, loaded by lamps on Sim")
        #expect(rows.aside.map(\.owner) == ["Zip #7"])
        #expect(rows.aside[0].note?.hasPrefix("kept until ") == true && rows.aside[0].container == nil)
        #expect(Set((rows.kept + rows.machines + rows.aside).map(\.id)).count == 7)
    }

    @Test func theStateTabIsDrawn() async throws {
        let (host, session) = try await following()
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        let stage = PipelineStage(pipeline: lamps, host: host)
        try await draw(StateDock(pipeline: lamps, host: host, stage: stage), name: "state-tab") { lamps.savedState.value != nil && host.machines.value != nil }
        let held = try #require(lamps.savedState.value?.containers[2])
        let pane = HStack(alignment: .top, spacing: 0) {
            SavedContents(owner: "Batch #5", container: held, pipeline: lamps, host: host).frame(width: 340)
            Spacer()
        }
        try await draw(pane, name: "state-contents-unread") { true }
        await host.readSavedContents(of: lamps)
        try await draw(pane, name: "state-contents") { lamps.savedContents.value != nil }
        try await draw(MachinesTable(host: host), name: "machines-tab") { host.machines.value != nil }
    }

    @Test func aRefusalSaysWhatWouldLetItRead() async throws {
        let (host, session) = try await following(readsState: false)
        defer { session.stop() }
        let lamps = try #require(host.pipeline("lamps"))
        try await draw(StateDock(pipeline: lamps, host: host, stage: PipelineStage(pipeline: lamps, host: host)), name: "state-refused") { lamps.savedState.isForbidden }
        #expect(StateRows(lamps, on: host).isEmpty)
    }

    @Test func timesAreToldInTheLargestUnitThatSaysThem() {
        let now = Date()
        #expect(Format.ago(now, now: now) == "just now")
        #expect(Format.ago(now.addingTimeInterval(-12), now: now) == "12 s ago")
        #expect(Format.ago(now.addingTimeInterval(-600), now: now) == "10 min ago")
        #expect(Format.ago(now.addingTimeInterval(-7300), now: now) == "2 h ago")
    }
}
#endif
