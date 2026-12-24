import ContinuumKit
import CoreGraphics
import Foundation
import LayoutKit
import MeepClient

// Raft groups on the Continuum's stage: a line from the leader to each member, and between their copies of the pipelines
// they share: dashed to one that stands by, solid between two that merge, and in the errors' colour where they've lost
// touch. They're straight and carry no particles, so they don't read as flows.

/// A line between two members of a group, or between their copies of a pipeline, with what it says when pointed at.
public struct GroupLine: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        /// Between the leader and another member.
        case member
        /// Between the copy of a pipeline that runs and one that stands by.
        case standby
        /// Between two copies of a merged pipeline.
        case merged
    }

    public let id: String
    public let kind: Kind
    /// What it joins: two hosts, or the pipeline on two hosts.
    public let from: MeepAddress
    public let to: MeepAddress
    /// Whether they're in touch.
    public let isGood: Bool
    public let title: String
    public let sentences: String

    /// The lines to draw for a group: only between members that Synesthesia follows, since the others aren't drawn.
    static func lines(of group: DaemonGroup) -> [GroupLine] {
        var lines: [GroupLine] = []
        if let leader = group.leader, let from = leader.host {
            for member in group.members where !member.leads {
                guard let to = member.host else { continue }
                var words = ["\(leader.label) leads their group of \(group.members.count), in term \(group.term)."]
                words.append("\(member.label) is a \(member.role)" + (member.contact.map { ", \($0.words)." } ?? "."))
                if let ahead = member.contact?.clockAhead, abs(ahead) >= 0.05 {
                    words.append("Its clock is \(StageFormat.duration(abs(ahead))) \(ahead > 0 ? "ahead of" : "behind") \(leader.label)'s.")
                }
                lines.append(GroupLine(
                    id: "group:\(group.id)|\(member.id)", kind: .member, from: MeepAddress(host: from), to: MeepAddress(host: to),
                    isGood: member.contact?.isGood ?? true, title: "\(leader.label) and \(member.label)", sentences: words.joined(separator: " ")
                ))
            }
        }
        for pipeline in group.pipelines {
            for tie in pipeline.ties {
                guard let from = tie.from.host, let to = tie.to.host else { continue }
                lines.append(GroupLine(
                    id: "copies:\(group.id)|\(pipeline.name)|\(tie.from.member)|\(tie.to.member)", kind: pipeline.way == .standby ? .standby : .merged,
                    from: MeepAddress(host: from, pipeline: pipeline.name), to: MeepAddress(host: to, pipeline: pipeline.name),
                    isGood: tie.isGood, title: "\(pipeline.name) on \(tie.from.label) and \(tie.to.label)", sentences: tie.sentences
                ))
            }
        }
        return lines
    }
}

extension ContinuumStage {
    /// The group a host is in, as last worked out for drawing.
    public func group(of host: MeepHost) -> DaemonGroup? {
        groups.first { $0.member(onHost: host.name) != nil }
    }

    /// Where a pipeline stands among its group's copies of it, as last worked out for drawing.
    public func standing(of pipeline: MeepPipeline) -> PipelineStanding? {
        standings[pipeline.id]
    }

    /// The line between members or copies with this ID, for hover cards and tools.
    public func groupLine(_ id: String) -> GroupLine? {
        groupLines.first { $0.id == id }
    }

    /// The pairs of hosts that are in a group together, for the mesh's force layout. Every pair, whoever leads, so the
    /// mesh doesn't move when leadership does.
    func groupEdges() -> [(String, String)] {
        groups.flatMap { group in
            let hosts = group.members.compactMap(\.host).sorted()
            return hosts.indices.flatMap { first in hosts[(first + 1)...].map { (hosts[first], $0) } }
        }
    }

    /// The groups' lines: between hosts at every distance, and between copies of a pipeline while hosts are plates.
    func addGroupLines(plate: Float, screen: CGRect, into snapshot: inout StageSnapshot) {
        let look = theme.groups
        for line in groupLines {
            if line.kind == .member {
                if plate > 0.02, let a = hostPlaces[line.from.host]?.at(time), let b = hostPlaces[line.to.host]?.at(time) {
                    add(line, between: a, and: b, color: look.member, width: look.memberWidth, opacity: plate, screen: screen, into: &snapshot)
                }
                if plate < 0.98, let a = nodeFrame(line.from.host), let b = nodeFrame(line.to.host) {
                    add(line, between: a, and: b, color: look.member, width: look.memberWidth, opacity: 1 - plate, screen: screen, into: &snapshot)
                }
            } else if plate > 0.02, let a = frame(of: line.from), let b = frame(of: line.to) {
                add(line, between: a, and: b, color: look.copies, width: look.copiesWidth, opacity: plate, screen: screen, into: &snapshot)
            }
        }
    }

    private func add(
        _ line: GroupLine, between a: CGRect, and b: CGRect, color: StageColor, width: Float, opacity: Float, screen: CGRect, into snapshot: inout StageSnapshot
    ) {
        let start = border(of: a, toward: CGPoint(x: b.midX, y: b.midY)), end = border(of: b, toward: CGPoint(x: a.midX, y: a.midY))
        let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        guard bounds.insetBy(dx: -8 / camera.scale, dy: -8 / camera.scale).intersects(screen) else { return }
        let tint = line.isGood ? color : theme.colors.error
        let isHovered = hovered == .flow(line.id)
        // A shared pipeline's lines are quiet until pointed at.
        let alpha = isHovered || !line.isGood ? max(tint.w, 0.9) : tint.w
        let wire = StageWire(
            id: line.id, kind: line.isGood && line.kind != .standby ? .flow : .declared, points: [start, end],
            color: tint.with(alpha: alpha * opacity), isHovered: isHovered, width: width
        )
        snapshot.wires.append(wire)
        drawnFlows.append((line.id, wire))
    }

    /// A ring round a leader drawn as a node.
    func addLeaderRing(_ host: MeepHost, node: CGRect, opacity: Float, into snapshot: inout StageSnapshot) {
        guard let member = group(of: host)?.leader, member.host == host.name else { return }
        let look = theme.groups
        let gap = look.ringGap / camera.scale
        let ring = node.insetBy(dx: -gap, dy: -gap)
        snapshot.regions.append(StageRegion(
            id: "leader:\(host.name)", frame: ring, cornerRadius: ring.width / 2, fill: .zero, stroke: look.member.with(alpha: look.member.w * opacity),
            strokeWidth: look.ringWidth
        ))
    }

    /// Where a host is drawn as a node, in world units.
    func nodeFrame(_ host: String) -> CGRect? {
        guard let frame = hostPlaces[host]?.at(time) else { return nil }
        let radius = theme.continuum.nodeSize / 2 / camera.scale
        return CGRect(x: frame.midX - radius, y: frame.midY - radius, width: radius * 2, height: radius * 2)
    }
}
