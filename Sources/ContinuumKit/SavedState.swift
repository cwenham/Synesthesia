import Foundation
import MeepClient
import Observation

/// Something a host is asked for only while it's shown, as it was when it was last read, and what went wrong if the
/// last try failed.
@MainActor @Observable
public final class LastRead<Value: Sendable> {
    public private(set) var value: Value?
    public private(set) var readAt: Date?
    /// Why the last try failed; the value, if there is one, is from before.
    public private(set) var problem: String?
    /// Whether the host said it isn't Synesthesia's to read, so asking again soon won't help.
    public private(set) var isForbidden = false
    public private(set) var isReading = false

    public init() {}

    /// Asks for it again, unless it's being asked for already.
    public func read(_ ask: () async throws -> Value) async {
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        do {
            value = try await ask()
            readAt = Date()
            problem = nil
            isForbidden = false
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
            isForbidden = if case HostError.refused(403, _, _) = error { true } else { false }
        }
    }
}

extension MeepHost {
    /// Asks what a pipeline has saved, with every entry when `contents` is true: nothing, for one that has saved nothing.
    public func savedState(of pipeline: MeepPipeline, contents: Bool = false) async throws -> SavedState {
        guard let link else { throw HostError.disconnected("\(title) can't be reached.") }
        do {
            return try await link.savedState(of: pipeline.name, contents: contents)
        } catch HostError.refused(404, let message, _) where message.hasPrefix("There's no saved state") {
            return SavedState(pipeline: pipeline.name, running: false)
        }
    }

    /// Reads every entry a pipeline has saved, into ``MeepPipeline/savedContents``.
    public func readSavedContents(of pipeline: MeepPipeline) async {
        await pipeline.savedContents.read { try await self.savedState(of: pipeline, contents: true) }
    }

    /// Reads where its state machines are, every so often, until it's cancelled or the host says they aren't
    /// Synesthesia's to read.
    public func followMachines(every interval: Duration = .seconds(10)) async {
        while !Task.isCancelled, let link {
            await machines.read { try await link.machines() }
            guard !machines.isForbidden else { return }
            try? await Task.sleep(for: interval)
        }
    }

    /// Reads how much a pipeline has saved, and where any machines it uses are, every so often, until it's cancelled or
    /// neither is Synesthesia's to read. Each time makes the daemon write what has changed, so not often.
    public func followSavedState(of pipeline: MeepPipeline, every interval: Duration = .seconds(10)) async {
        var readsState = true, readsMachines = true
        while !Task.isCancelled, let link, readsState || readsMachines {
            if readsState {
                await pipeline.savedState.read { try await self.savedState(of: pipeline) }
                readsState = !pipeline.savedState.isForbidden
            }
            if readsMachines, pipeline.usesMachines {
                await machines.read { try await link.machines() }
                readsMachines = !machines.isForbidden
            } else if !readsState, !pipeline.usesMachines {
                return
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// The machines a pipeline moves or checks: those of the models its Changes and Checks name, and of any it loaded.
    public func machines(of pipeline: MeepPipeline) -> [Machine] {
        guard let list = machines.value else { return [] }
        let loaded = list.models.filter { $0.loadedBy.pipeline == pipeline.name && isHere($0.loadedBy.daemon) }.map(\.name)
        let models = Set(loaded + pipeline.machineModels)
        return list.machines.filter { models.contains($0.model) }
    }

    /// Who loaded a machine's model last, by the names on screen: `lamps on Ash`.
    public func loader(of model: String) -> String? {
        guard let by = machines.value?.models.first(where: { $0.name == model })?.loadedBy else { return nil }
        guard let daemon = by.daemon, !isHere(daemon) else { return "\(by.pipeline) on \(title)" }
        let host = continuum?.hosts.first { $0.identity?.id == daemon || $0.identity?.names.contains(daemon) == true }
        return "\(by.pipeline) on \(host?.title ?? daemon)"
    }

    private func isHere(_ daemon: String?) -> Bool {
        daemon == nil || daemon == identity?.id || identity?.names.contains(daemon ?? "") == true
    }

    /// A time by the host's clock, by this Mac's.
    public func onThisClock(_ date: Date) -> Date {
        date.addingTimeInterval(-(clockOffset ?? 0))
    }
}

extension MeepPipeline {
    /// The models its Change and Check modules name, where they name one rather than work it out for each message.
    public var machineModels: [String] {
        (graph?.modules ?? []).filter { $0.usesMachines }.compactMap { module in
            let model = module.parameters.first { $0.name == nil || $0.name == "model" }.map { $0.value ?? $0.text }
            return model.flatMap { $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" } ? $0 : nil }
        }
    }

    /// Whether any of its modules moves or checks a state machine.
    public var usesMachines: Bool { graph?.modules.contains(where: \.usesMachines) ?? false }

    /// The module a container belongs to: the state names modules by number, which is this one's only while its verb
    /// agrees.
    public func module(keeping container: SavedContainer) -> MeepModule? {
        modules.first { $0.number == container.module && $0.verb == container.verb }
    }
}

extension GraphModule {
    var usesMachines: Bool { plugin == nil && (verb == "Change" || verb == "Check") }
}

extension SavedContainer {
    /// What it is, in a sentence: what Meep's own verbs keep in it, or else what kind it is.
    public var meaning: String {
        switch (verb, name) {
        case ("Interval", "tick"): "Which tick it's up to, and when that was due, so a restart carries on the same count."
        case ("Interval", "anchor"): "When its schedule started counting from."
        case ("Changed", "values"): "A hash of the last value that went through for each key, to compare the next with."
        case ("Expect", "keys"): "Each key it's watching for, with the last message for it and when that came."
        case ("Batch", "held"): "The messages it's holding until its batch is complete."
        case ("Zip", "waiting"): "The messages waiting for their match from its other inputs."
        case ("Watch", "files"), ("Watch", "added"): "The files it has seen, to tell what's new or changed."
        default:
            switch kind {
            case .value?: "One value."
            case .counters?: "Counts, which each daemon of the group adds to."
            case .latest?: "The latest value for each key, from any daemon of the group."
            default: "Entries, by key."
            }
        }
    }

    /// Where it's shared, for one that merges with the group's others.
    public var mergeWords: String? {
        guard let kind, kind.merges else { return nil }
        var parts = ["merges with the group's"]
        if let writers { parts.append(writers == 1 ? "1 daemon has written to it" : "\(writers) daemons have written to it") }
        if let ownedHere { parts.append("this one answers for \(ownedHere.formatted()) of its keys") }
        if let tombstones, tombstones > 0 { parts.append("\(tombstones.formatted()) removed") }
        return parts.joined(separator: "; ")
    }

    /// The module as it was called, for one that isn't in the pipeline now.
    public var moduleWords: String {
        "\(verb)\(inflection.map { $0 == verb ? "" : ".\($0)" } ?? "") #\(module)"
    }
}

extension SavedEntry {
    /// What it holds, in a line: a message as its type and content, anything else as its JSON.
    public var summary: String {
        let type = value["type"]?.string, content = value["content"]
        let words = if let type, let content { "\(type) \(content.text())" } else { value.text() }
        let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 120 ? line.prefix(119) + "…" : line
    }
}
