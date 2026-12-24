import ContinuumKit
import CoreGraphics
import Foundation
import MeepClient
import Testing
import TestSupport
@testable import Stage

/// Raft groups on the canvas: lines from the leader to each member and between their copies of a pipeline, which follow
/// the leader when it changes and turn to the errors' colour where members lose touch.
@MainActor
@Suite(.simulatedHosts)
struct ContinuumGroupsTests {
    private let size = CGSize(width: 1400, height: 860)

    /// Draws a few frames, a while apart, so what's eased and what's looked at now and then is up to date.
    private func draw(_ canvas: ContinuumStage, from start: Double) -> StageSnapshot {
        for step in 0..<4 { _ = canvas.frame(at: start + Double(step) * 0.5, viewSize: size) }
        return canvas.frame(at: start + 2, viewSize: size)
    }

    @Test func aGroupIsDrawnAndFollowsItsLeader() async throws {
        let fixture = try await FollowedGroup()
        defer { fixture.stop() }
        let canvas = ContinuumStage(continuum: fixture.continuum)
        canvas.show(nil, animated: false)
        var snapshot = draw(canvas, from: 1)
        func lines(_ kind: GroupLine.Kind) -> [GroupLine] { canvas.groupLinesOnScreen.filter { $0.kind == kind } }
        #expect(Set(lines(.member).map(\.title)) == ["Ash and Elm", "Ash and Oak"], "the witness isn't followed, so it isn't drawn")
        #expect(Set(lines(.standby).map(\.title)) == ["orders on Ash and Elm", "orders on Ash and Oak"])
        #expect(lines(.merged).count == 3)
        #expect(canvas.groupLinesOnScreen.allSatisfy { $0.isGood })
        // Dashed only to the copies that stand by.
        for line in canvas.groupLinesOnScreen {
            let wire = try #require(snapshot.wires.first { $0.id == line.id })
            #expect((wire.kind == .declared) == (line.kind == .standby))
        }
        #expect(!snapshot.wires.contains { $0.id.hasPrefix("arrow:group") }, "no arrowheads: no messages go along them")
        #expect(snapshot.texts.contains { $0.string.contains("leads its group of 4") })
        #expect(canvas.flowsOnScreen.allSatisfy { canvas.groupLine($0) == nil })

        await fixture.group.lead("elm")
        try await fixture.waitUntil { $0.host("ash")?.pipeline("orders")?.state == .standby && $0.groups.first?.leader?.label == "Elm" && $0.groups.first?.pipeline("orders")?.runner?.label == "Elm" }
        snapshot = draw(canvas, from: 10)
        #expect(Set(lines(.member).map(\.title)) == ["Elm and Ash", "Elm and Oak"])
        #expect(Set(lines(.standby).map(\.title)) == ["orders on Elm and Ash", "orders on Elm and Oak"])
    }

    @Test func membersThatLoseTouchAreShown() async throws {
        let fixture = try await FollowedGroup()
        defer { fixture.stop() }
        let canvas = ContinuumStage(continuum: fixture.continuum)
        canvas.show(nil, animated: false)
        await fixture.group.cutOff("oak")
        try await fixture.waitUntil { continuum in
            continuum.groups.first?.member(onHost: "oak")?.contact?.isGood == false && continuum.host("oak")?.standing(of: "orders")?.isTroubled == true
                && continuum.host("ash")?.standing(of: "ticker")?.isTroubled == true
        }
        let snapshot = draw(canvas, from: 1)
        let broken = canvas.groupLinesOnScreen.filter { !$0.isGood }
        #expect(Set(broken.map(\.title)) == ["Ash and Oak", "orders on Ash and Oak", "ticker on Ash and Oak", "ticker on Elm and Oak"])
        for line in broken {
            let wire = try #require(snapshot.wires.first { $0.id == line.id })
            #expect(wire.kind == .declared)
            #expect(wire.color.x > wire.color.z, "in the errors' colour")
        }
    }

    @Test func theLeaderHasARingWhenHostsAreNodes() async throws {
        let fixture = try await FollowedGroup()
        defer { fixture.stop() }
        let canvas = ContinuumStage(continuum: fixture.continuum)
        canvas.show(nil, animated: false)
        _ = draw(canvas, from: 1)
        canvas.zoom(by: 0.15, at: CGPoint(x: size.width / 2, y: size.height / 2))
        let snapshot = draw(canvas, from: 10)
        #expect(canvas.drawsNodes)
        #expect(snapshot.regions.filter { $0.id.hasPrefix("leader:") }.map(\.id) == ["leader:ash"])
        #expect(canvas.groupLinesOnScreen.map(\.kind) == [.member, .member], "their copies' lines go with their plates")
    }

    /// Pointing at a line finds it, and double-clicking it shows both its ends.
    @Test func aLineCanBePointedAt() async throws {
        let fixture = try await FollowedGroup()
        defer { fixture.stop() }
        let canvas = ContinuumStage(continuum: fixture.continuum)
        canvas.show(nil, animated: false)
        _ = draw(canvas, from: 1)
        let line = try #require(canvas.groupLinesOnScreen.first { $0.kind == .member })
        let wire = try #require(canvas.drawnFlows.first { $0.id == line.id }?.wire)
        let middle = CGPoint(x: (wire.points[0].x + wire.points[1].x) / 2, y: (wire.points[0].y + wire.points[1].y) / 2)
        let point = canvas.currentCamera.viewPoint(middle, in: size)
        guard case .flow(let id)? = canvas.hit(at: point) else { Issue.record("Nothing under the line"); return }
        #expect(canvas.groupLine(id) != nil)
        canvas.doubleClick(at: point)
        _ = draw(canvas, from: 10)
        let ends = [line.from, line.to].compactMap { canvas.frame(of: $0) }.map { canvas.currentCamera.viewRect($0, in: size) }
        #expect(ends.allSatisfy { CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2).contains($0) })
    }
}
