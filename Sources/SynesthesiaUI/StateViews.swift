import ContinuumKit
import Foundation
import MeepClient
import Stage
import SwiftUI

/// A line of the State tab: something a module has saved, a state machine, or what's kept from a module taken out.
struct StateRow: Identifiable, Equatable {
    var id: String
    /// Whose it is: a module's label, or a machine's name.
    var owner: String
    var ownerHelp: String
    /// The module it belongs to, to show it on the canvas.
    var module: String?
    var symbol: String
    /// What it's called, or for a machine, the state it's in.
    var name: String
    var nameHelp: String
    var holds: String
    var bytes: Int64?
    /// When it last changed, by this Mac's clock.
    var changed: Date
    var note: String?
    var container: SavedContainer?
}

/// What a pipeline keeps between runs, as it was last read, in the order the State tab shows it.
@MainActor
struct StateRows {
    var kept: [StateRow] = []
    var machines: [StateRow] = []
    var aside: [StateRow] = []

    var isEmpty: Bool { kept.isEmpty && machines.isEmpty && aside.isEmpty }

    init(_ pipeline: MeepPipeline, on host: MeepHost) {
        kept = (pipeline.savedState.value?.containers ?? []).map { container in
            let module = pipeline.module(keeping: container)
            return Self.row(container, owner: module?.label ?? container.moduleWords, module: module?.key, on: host, note: container.mergeWords)
        }
        for group in pipeline.savedState.value?.setAside ?? [] {
            let until = host.onThisClock(group.until).formatted(date: .abbreviated, time: .shortened)
            aside += group.containers.map { container in
                var row = Self.row(container, owner: container.moduleWords, module: nil, on: host, note: "kept until \(until)")
                row.id = "aside/\(group.since.timeIntervalSince1970)/\(row.id)"
                row.ownerHelp = "Taken out of the pipeline \(host.onThisClock(group.since).formatted(date: .abbreviated, time: .shortened)). If it's put back before \(until), it carries on from this."
                row.container = nil
                return row
            }
        }
        machines = host.machines(of: pipeline).map { Self.row($0, on: host) }
    }

    static func row(_ container: SavedContainer, owner: String, module: String?, on host: MeepHost, note: String?) -> StateRow {
        StateRow(
            id: "\(container.module)/\(container.verb)/\(container.name)", owner: owner, ownerHelp: container.moduleWords, module: module,
            symbol: "tray.full", name: container.name,
            nameHelp: container.meaning + (container.shape.map { "\nStarts afresh if this changes: \($0)" } ?? ""),
            holds: container.kind == .value ? "one value" : container.count == 1 ? "1 entry" : "\(container.count.formatted()) entries",
            bytes: container.bytes, changed: host.onThisClock(container.changed), note: note, container: container
        )
    }

    static func row(_ machine: Machine, on host: MeepHost) -> StateRow {
        StateRow(
            id: "machine/\(machine.id)", owner: machine.name, ownerHelp: "The \(machine.model) machine called \(machine.name)", module: nil,
            symbol: "circle.grid.cross", name: machine.value,
            nameHelp: "Where it is now, the states it's inside of first",
            holds: machine.moves == 1 ? "1 move" : "\(machine.moves.formatted()) moves", bytes: nil, changed: host.onThisClock(machine.since),
            note: host.loader(of: machine.model).map { "\(machine.model), loaded by \($0)" } ?? machine.model, container: nil
        )
    }
}

/// Under a pipeline: what its modules have saved, the state machines it uses, and what's kept from modules taken out.
/// It's read only while it shows, since each time makes the daemon write what has changed.
struct StateDock: View {
    let pipeline: MeepPipeline
    let host: MeepHost
    let stage: PipelineStage
    @State private var selected: String?

    var body: some View {
        let rows = StateRows(pipeline, on: host)
        VStack(alignment: .leading, spacing: 0) {
            ReadLine(of: pipeline.savedState, says: summary(rows), notices: pipeline.savedState.value?.notices ?? [])
            HStack(spacing: 0) {
                Group {
                    if rows.isEmpty { empty } else { StateTable(rows: rows, stage: stage, selected: $selected) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if let row = rows.kept.first(where: { $0.id == selected }), let container = row.container {
                    Divider()
                    SavedContents(owner: row.owner, container: container, pipeline: pipeline, host: host)
                        .frame(width: 340)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: host.isReachable) { await host.followSavedState(of: pipeline) }
    }

    private func summary(_ rows: StateRows) -> String? {
        guard let state = pipeline.savedState.value, !rows.kept.isEmpty else { return nil }
        return "\(StageFormat.bytes(Double(state.bytes))) saved on \(host.title)"
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(pipeline.savedState.isForbidden ? "Not Synesthesia's to read" : pipeline.savedState.value == nil ? "Not read yet" : "Nothing saved",
                  systemImage: pipeline.savedState.isForbidden ? "lock" : "tray")
        } description: {
            Text(pipeline.savedState.isForbidden
                 ? "\(pipeline.savedState.problem ?? "") Setting \(host.title)'s credential up again with \u{201C}saved state\u{201D} ticked lets it."
                 : pipeline.savedState.value == nil
                 ? (host.isReachable ? "Asking \(host.title) what \(pipeline.name) has saved." : "\(host.title) can't be reached.")
                 : "None of \(pipeline.name)'s modules keeps anything between runs. Those that do include Interval, Expect, Batch, Changed and Zip.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// When something was read, what it came to, and why the last try failed.
struct ReadLine<Value: Sendable>: View {
    let last: LastRead<Value>
    let says: String?
    let notices: [String]

    init(of last: LastRead<Value>, says: String? = nil, notices: [String] = []) {
        self.last = last
        self.says = says
        self.notices = notices
    }

    var body: some View {
        HStack(spacing: 12) {
            if let readAt = last.readAt {
                Text([says, "read \(readAt.formatted(date: .omitted, time: .standard))"].compactMap { $0 }.joined(separator: ", "))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            if let problem = last.problem, last.value != nil || !last.isForbidden {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(1).help(problem)
            }
            if let first = notices.first {
                Label(first, systemImage: "exclamationmark.bubble").foregroundStyle(.orange).lineLimit(1).help(notices.joined(separator: "\n"))
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .frame(height: 18, alignment: .leading)
    }
}

/// How long ago something was, kept right between reads, with the whole time on hover.
struct AgoText: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Format.ago(date, now: context.date)).monospacedDigit()
        }
        .help(date.formatted(date: .complete, time: .standard))
    }
}

struct StateTable: View {
    let rows: StateRows
    let stage: PipelineStage
    @Binding var selected: String?

    var body: some View {
        Table(of: StateRow.self, selection: $selected) {
            TableColumn("Kept by") { row in
                HStack(spacing: 6) {
                    Image(systemName: row.symbol).frame(width: 16).foregroundStyle(.tint)
                    if let module = row.module {
                        Button(row.owner) { stage.select([module]) }.buttonStyle(.link)
                    } else {
                        Text(row.owner)
                    }
                }
                .help(row.ownerHelp)
            }
            .width(min: 110, ideal: 160)
            TableColumn("State") { row in Text(row.name).help(row.nameHelp) }
                .width(min: 70, ideal: 120)
            TableColumn("Holds") { row in Text(row.holds).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }
                .width(min: 70, ideal: 100)
            TableColumn("Size") { row in
                Text(row.bytes.map { StageFormat.bytes(Double($0)) } ?? "").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .help("What its entries take to write")
            }
            .width(min: 50, ideal: 64)
            TableColumn("Changed") { row in
                AgoText(date: row.changed)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Notes") { row in Text(row.note ?? "").foregroundStyle(.secondary).help(row.note ?? "") }
                .width(min: 120, ideal: 340)
        } rows: {
            if !rows.kept.isEmpty {
                Section("Saved by its modules") { ForEach(rows.kept) { TableRow($0) } }
            }
            if !rows.machines.isEmpty {
                Section("State machines") { ForEach(rows.machines) { TableRow($0) } }
            }
            if !rows.aside.isEmpty {
                Section("Kept from modules taken out") { ForEach(rows.aside) { TableRow($0) } }
            }
        }
    }
}

/// What a container holds, read only when asked for, since it's real content and all of the pipeline's comes at once.
struct SavedContents: View {
    let owner: String
    let container: SavedContainer
    let pipeline: MeepPipeline
    let host: MeepHost
    /// Entries shown at most, so a big container doesn't hold the window up.
    static let most = 200

    var body: some View {
        let contents = pipeline.savedContents
        let entries = contents.value?.containers.first { $0.module == container.module && $0.verb == container.verb && $0.name == container.name }?.entries
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(owner): \(container.name)").fontWeight(.semibold)
                Text(container.meaning).foregroundStyle(.secondary)
                if let entries, let readAt = contents.readAt {
                    HStack {
                        Text("As it was at \(readAt.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
                        Spacer()
                        readButton("Read Again")
                    }
                    ForEach(Array(entries.prefix(Self.most).enumerated()), id: \.offset) { _, entry in
                        Divider()
                        JSONTree(value: entry.value, label: entry.key.isEmpty ? "value" : entry.key, summary: entry.summary)
                            .help("Written \(host.onThisClock(entry.written).formatted(date: .abbreviated, time: .standard))")
                    }
                    if entries.count > Self.most {
                        Text("and \((entries.count - Self.most).formatted()) more").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Its contents are real values, and can include whole messages. Reading them gets everything \(pipeline.name) has saved, \(StageFormat.bytes(Double(pipeline.savedState.value?.bytes ?? 0))).")
                        .foregroundStyle(.secondary)
                    readButton("Read Contents")
                }
                if let problem = contents.problem { Text(problem).foregroundStyle(.orange) }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func readButton(_ title: String) -> some View {
        Button(title) { Task { await host.readSavedContents(of: pipeline) } }
            .controlSize(.small)
            .disabled(pipeline.savedContents.isReading || !host.isReachable)
    }
}

/// A host's state machines, or its group's: every pipeline there shares them.
struct MachinesTable: View {
    let host: MeepHost

    var body: some View {
        let list = host.machines
        VStack(alignment: .leading, spacing: 0) {
            ReadLine(of: list, says: list.value.map { $0.isShared ? "Kept by the group, the same on every member" : "Kept by \(host.title)" })
            if let machines = list.value?.machines, !machines.isEmpty {
                Table(machines) {
                    TableColumn("Machine") { machine in Text(machine.name) }
                    TableColumn("Model") { machine in Text(machine.model) }
                    TableColumn("State") { machine in Text(machine.value).help("Where it is now, the states it's inside of first") }
                    TableColumn("Moves") { machine in
                        Text(machine.moves.formatted()).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 50, ideal: 64)
                    TableColumn("Last moved") { machine in
                        AgoText(date: host.onThisClock(machine.since))
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Model loaded by") { machine in
                        Text(host.loader(of: machine.model) ?? "").foregroundStyle(.secondary)
                            .help("The last pipeline to load the model: when two load different ones by the same name, the last is the one in use")
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(list.isForbidden ? "Not Synesthesia's to read" : list.value == nil ? "Not read yet" : "No state machines",
                          systemImage: list.isForbidden ? "lock" : "circle.grid.cross")
                } description: {
                    Text(list.isForbidden
                         ? "\(list.problem ?? "") Setting \(host.title)'s credential up again with \u{201C}saved state\u{201D} ticked lets it."
                         : list.value == nil
                         ? (host.isReachable ? "Asking \(host.title) where its machines are." : "\(host.title) can't be reached.")
                         : "A Change in a pipeline with a machine block makes them, one for each name.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: host.isReachable) { await host.followMachines() }
    }
}
