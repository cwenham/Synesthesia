import ContinuumKit
import FlowKit
import Foundation
import LanguageClient
import MeepClient
import Observation

/// Level 1 of the zoom ladder (design, section 2): the C# of every inflection a module's verb has, the one the module
/// resolves to first, each with the handling times of the modules that run it. It shows where the Meeplang does, beside
/// the canvas, read-only; editing and rebuilding come later.
///
/// Where each inflection's C# is comes from a verb catalogue: the module's host's own, when it may run another build than
/// this Mac's and says what it has (Meep2 4cde60b), and otherwise `meep lsp`'s. The text comes from ``SourceLibrary``.
/// This Mac's copy stands in for a host's that can't be read, and the note says so. While
/// it's shown (``startAskingForTimes()``), it asks the hosts of the modules that run its inflections for their handling
/// times, through each host's planner, within its budget.
@MainActor @Observable
public final class CodeLevel {
    public let subject: CodeSubject
    @ObservationIgnored public let continuum: Continuum
    /// Every inflection of the verb: those the module resolves to first, then the rest in the catalogue's order.
    public private(set) var inflections: [InflectionCode] = []
    /// The inflection shown, by name (`Fetch.HTTP`).
    public var shown: String?
    /// Whether the catalogue is still being read, and why it couldn't be.
    public private(set) var state: State = .loading
    /// What the view has on screen, from 0, for tools to describe.
    public var visibleLines: ClosedRange<Int>?
    /// The build of this Mac's Meep, once known.
    public var build: MeepBuild?
    /// A number that's new each time the view should bring part of the shown inflection into view, and which part.
    public private(set) var revealRequest = 0
    public private(set) var revealed: Part = .declaration

    /// A part of an inflection's class worth going straight to.
    public enum Part: Sendable, Equatable {
        case declaration
        /// The method that handles each message, or that runs a source.
        case handler
    }

    @ObservationIgnored private var library: SourceLibrary?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private let asker = "code-\(UUID().uuidString)"
    @ObservationIgnored private var analysed: [String: CSharpText] = [:]

    public enum State: Sendable, Equatable {
        case loading
        case ready
        case failed(SourceProblem)
    }

    public init(subject: CodeSubject, continuum: Continuum) {
        self.subject = subject
        self.continuum = continuum
    }

    /// The pipeline it was opened from, as `MeepPipeline.id` names it.
    public var pipelineID: String? { subject.pipeline.map { "\($0.host)/\($0.pipeline ?? "")" } }

    /// The inflection shown, once the catalogue is read.
    public var shownCode: InflectionCode? {
        inflections.first { $0.name == shown } ?? inflections.first
    }

    /// Shows an inflection, revealing its declaration.
    public func show(_ name: String) {
        shown = name
        reveal(.declaration)
    }

    /// Brings part of the shown inflection into view.
    public func reveal(_ part: Part) {
        revealed = part
        revealRequest += 1
    }

    // MARK: Reading

    /// Reads the verb catalogue for the module's pipeline (`uri`, so its plugins' verbs are in it), and its host's own if
    /// that may differ, then each inflection's C#, the shown one first.
    public func load(using service: LanguageService, uri: String?, library: SourceLibrary) async {
        self.library = library
        state = .loading
        var here: [VerbEntry] = []
        var problem: SourceProblem?
        do {
            here = try await service.verbs(for: uri)
        } catch {
            // A pipeline whose file isn't on this Mac can't be opened by the server; Meep's own verbs still can.
            if uri != nil, let plain = try? await service.verbs(for: nil) { here = plain } else {
                problem = .noCatalogue(reason: error.localizedDescription)
            }
        }
        build = await service.learnBuild()
        let hosts = await hostsCatalogue()
        if let problem, hosts == nil {
            state = .failed(problem)
            return
        }
        await load(catalogue: here, hosts: hosts, library: library)
    }

    /// What the module's host says it has, when that may not be what this Mac's Meep has.
    private func hostsCatalogue() async -> [VerbEntry]? {
        guard subject.key != nil, let address = subject.pipeline, let host = continuum.host(address.host) else { return nil }
        // Meep's own verbs are the same for every pipeline, so they're asked for once.
        return await host.verbs(for: subject.plugin == nil ? nil : continuum.pipeline(at: address), unlessThoseOf: build)
    }

    /// Reads each inflection's C#, from catalogues already in hand: this Mac's and, if it gave one, the host's.
    public func load(catalogue: [VerbEntry], hosts: [VerbEntry]? = nil, library: SourceLibrary) async {
        self.library = library
        func verbs(_ entries: [VerbEntry]) -> [VerbEntry] {
            entries.filter { $0.verb.caseInsensitiveCompare(subject.verb) == .orderedSame && $0.plugin == subject.plugin }
        }
        let copies = verbs(catalogue), theirs = verbs(hosts ?? [])
        // A verb in the open text needn't be one the host has yet.
        let entries = theirs.isEmpty ? copies : theirs
        guard !entries.isEmpty else {
            if let plugin = subject.plugin, !subject.isHere {
                state = .failed(.pluginNotHere(plugin: plugin, host: subject.hostTitle))
            } else {
                state = .failed(.unknownVerb(verb: subject.verb, host: subject.isHere ? nil : subject.hostTitle))
            }
            return
        }
        let resolved = subject.resolved.compactMap { name in entries.first { $0.inflection == name } }
        let rest = entries.filter { entry in !resolved.contains { $0.inflection == entry.inflection } }
        inflections = (resolved + rest).map { entry in
            InflectionCode(
                entry: entry, runsHere: subject.resolved.contains(entry.inflection), isHosts: !theirs.isEmpty,
                copy: theirs.isEmpty ? nil : copies.first { $0.inflection == entry.inflection }
            )
        }
        if shown == nil || !inflections.contains(where: { $0.name == shown }) {
            let named = subject.inflection.flatMap { name in inflections.first { $0.entry.inflection == name } }
            shown = (named ?? inflections.first)?.name
        }
        state = .ready
        reveal(.declaration)
        // The shown one first, then the others together.
        if let first = shownCode { await read(first, from: library) }
        await withTaskGroup(of: Void.self) { group in
            for code in inflections where code.outcome == nil {
                group.addTask { await self.read(code, from: library) }
            }
        }
    }

    /// Tries again to read an inflection whose C# couldn't be read, such as when GitHub couldn't be reached.
    public func retry(_ code: InflectionCode) async {
        guard let library else { return }
        code.outcome = nil
        await read(code, from: library)
        if code.name == shownCode?.name { reveal(.declaration) }
    }

    private func read(_ code: InflectionCode, from library: SourceLibrary) async {
        var outcome = await library.source(of: code.entry.source, plugin: code.entry.plugin)
        var source = code.entry.source
        code.hostsProblem = nil
        code.localTwin = nil
        if let copy = code.copy {
            if let text = outcome.file?.text {
                // The same text here can be opened in an editor.
                if let path = copy.source?.file, await library.file(path, holds: text) { code.localTwin = path }
            } else if case .unavailable(let problem) = outcome {
                let ours = await library.source(of: copy.source, plugin: copy.plugin)
                if ours.file != nil {
                    code.hostsProblem = problem
                    outcome = ours
                    source = copy.source
                }
            }
        }
        if let file = outcome.file {
            let text: CSharpText
            if let known = analysed[file.identity], known.text == file.text {
                text = known
            } else {
                let plain = file.text
                text = await Task.detached(priority: .userInitiated) { CSharpText(plain) }.value
                analysed[file.identity] = text
            }
            code.text = text
            let span = text.span(ofClass: code.entry.class ?? code.entry.inflection, near: source?.line.map { $0 - 1 })
            code.span = span
            code.handlerLine = source?.handler.flatMap { line in span.flatMap { text.memberLine(holding: line - 1, in: $0) } }.map { $0 + 1 }
        }
        code.outcome = outcome
    }

    /// Waits until every inflection's C# has been read, or couldn't be.
    public func loaded() async {
        while state == .loading || inflections.contains(where: { $0.outcome == nil }) {
            if case .failed = state { return }
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return }
        }
    }

    // MARK: What it says

    /// How the C# shown compares with what the module runs.
    public struct Note: Sendable, Equatable {
        public var text: String
        /// Whether what the module runs may be different.
        public var mayDiffer: Bool
    }

    /// The build of Meep the module's host runs, as its daemon says.
    public var hostBuild: MeepBuild? {
        subject.pipeline.flatMap { continuum.host($0.host)?.info?.build }
    }

    /// A note on how the C# shown compares with what the module runs: whether it's the host's own, or this Mac's copy,
    /// and then what their builds say. Nil when there's nothing to say.
    public var note: Note? {
        guard let shown = shownCode, shown.text != nil else {
            // A verb this Mac's Meep doesn't know may only be newer, or older, than it.
            guard case .failed(.unknownVerb) = state, MeepBuild.compare(hostBuild, build) == .different, let hostBuild, let build else { return nil }
            return Note(text: "\(subject.hostTitle) runs Meep \(hostBuild.inFull) and this Mac has \(build.inFull), which may be why.", mayDiffer: true)
        }
        return shown.isHosts && shown.hostsProblem == nil ? hostsNote : copysNote(insteadOf: shown.hostsProblem)
    }

    /// What to say of a host's own C#.
    private var hostsNote: Note {
        let host = subject.hostTitle
        if let plugin = subject.plugin { return Note(text: "This is the C# \(host) runs, from its plugin \(plugin).", mayDiffer: false) }
        guard let hostBuild else { return Note(text: "This is the C# \(host) runs.", mayDiffer: false) }
        if hostBuild.uncommitted {
            return Note(text: "\(host)'s Meep, \(hostBuild.inFull), was built with changes nobody else has, so what it runs may differ from this, the C# at that commit.", mayDiffer: true)
        }
        let restart = subject.isHere ? build.map { " This Mac has \($0.inFull): restarting \(host) runs that." } ?? "" : ""
        return Note(text: "This is the C# \(host) runs, from Meep \(hostBuild.inFull).\(restart)", mayDiffer: false)
    }

    /// What to say of this Mac's copy: from its host's build and this Mac's, and why the host's own isn't shown.
    private func copysNote(insteadOf problem: SourceProblem?) -> Note? {
        let host = subject.hostTitle
        let why = problem.map { " What it runs couldn't be read. \($0.message)" } ?? ""
        if let plugin = subject.plugin {
            guard !subject.isHere else { return nil }
            return Note(text: "\(host) is another machine, whose files aren't here. This is this Mac's copy of the plugin \(plugin), which may not be exactly what \(host) runs.\(why)", mayDiffer: true)
        }
        switch MeepBuild.compare(hostBuild, build) {
        case .different:
            let restart = subject.isHere ? " If Meep has been updated since \(host) started, restarting it runs the new one." : ""
            return Note(text: "\(host) runs Meep \(hostBuild!.inFull), and this is the C# of this Mac's \(build!.inFull), so what \(host) runs may be different.\(restart)\(why)", mayDiffer: true)
        case .same where !subject.isHere && build!.isExactly(hostBuild):
            return Note(text: "This is this Mac's copy. \(host) runs the same build, \(build!.inFull), so it's what it runs.", mayDiffer: false)
        case .same where !subject.isHere:
            return Note(text: "This is this Mac's copy. \(host) runs the same version, \(build!), so it's most likely what it runs.", mayDiffer: false)
        case .unknown where !subject.isHere:
            return Note(text: "\(host) is another machine, whose files aren't here. This is this Mac's copy of Meep's source, which may not be exactly what \(host) runs.\(why)", mayDiffer: true)
        case .same, .unknown:
            return nil
        }
    }

    /// The modules that run an inflection, wherever they are, with their handling times.
    public func times(of code: InflectionCode) -> InflectionTimes {
        continuum.times(ofVerb: code.entry.verb, inflection: code.entry.inflection, plugin: code.entry.plugin)
    }

    /// The inflections declared in the same file as `code`, each at its declaration's line: the gutter's marks.
    public func marks(sharingFileWith code: InflectionCode) -> [Mark] {
        guard let identity = code.outcome?.file?.identity else { return [] }
        return inflections.compactMap { other in
            guard other.outcome?.file?.identity == identity, let span = other.span else { return nil }
            return Mark(line: span.declaration, code: other)
        }
    }

    /// An inflection's class, at the line that declares it.
    public struct Mark {
        public let line: Int
        public let code: InflectionCode
    }

    // MARK: Asking for times

    /// Asks the hosts of the modules that run the verb's inflections for their handling times, once a second as
    /// modules come and go, until ``stopAskingForTimes()``.
    public func startAskingForTimes() {
        guard asking == nil else { return }
        asking = Task { [weak self] in
            while !Task.isCancelled {
                self?.askForTimes()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    public func stopAskingForTimes() {
        asking?.cancel()
        asking = nil
        for id in asked { pipeline(id)?.endTimingAsk(by: asker) }
        asked = []
    }

    private func askForTimes() {
        var wanted: [String: Set<String>] = [:]
        let entries = inflections.isEmpty ? [] : inflections
        for code in entries {
            for (address, keys) in times(of: code).keysByPipeline {
                wanted["\(address.host)/\(address.pipeline ?? "")", default: []].formUnion(keys)
            }
        }
        for (id, keys) in wanted { pipeline(id)?.askForTiming(of: keys, by: asker) }
        for id in asked.subtracting(wanted.keys) { pipeline(id)?.endTimingAsk(by: asker) }
        asked = Set(wanted.keys)
    }

    private func pipeline(_ id: String) -> MeepPipeline? {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return continuum.host(parts[0])?.pipeline(parts[1])
    }
}

/// What the code level is about: a module and its verb, or a verb on its own.
public struct CodeSubject: Sendable, Equatable {
    /// The module's pipeline, if it's about a module.
    public var pipeline: MeepAddress?
    /// The module's key.
    public var key: String?
    /// The module as the canvas labels it, or the verb.
    public var label: String
    public var verb: String
    /// Its plugin, by the name its pipeline gives it, or nil for Meep's own.
    public var plugin: String?
    /// The inflections the module resolves to.
    public var resolved: [String]
    /// An inflection asked for by name, to show first.
    public var inflection: String?
    public var hostTitle: String
    /// Whether the module's host is this Mac, whose files are here.
    public var isHere: Bool

    public init(
        pipeline: MeepAddress? = nil, key: String? = nil, label: String, verb: String, plugin: String? = nil, resolved: [String] = [],
        inflection: String? = nil, hostTitle: String = "This Mac", isHere: Bool = true
    ) {
        self.pipeline = pipeline
        self.key = key
        self.label = label
        self.verb = verb
        self.plugin = plugin
        self.resolved = resolved
        self.inflection = inflection
        self.hostTitle = hostTitle
        self.isHere = isHere
    }

    /// The module with `key` in a pipeline: as the open text has it, if it does, so a module typed but not running
    /// yet has its C# too; otherwise as it runs.
    @MainActor
    public static func module(_ key: String, in pipeline: MeepPipeline, host: MeepHost?, document: MeeplangDocument?) -> CodeSubject? {
        let isHere = host?.isElsewhere != true
        let title = host?.title ?? pipeline.host
        if let graph = document?.answer?.graph, let module = graph.modules.first(where: { $0.key == key }) {
            return CodeSubject(
                pipeline: pipeline.address, key: key, label: module.module, verb: module.verb, plugin: module.plugin,
                resolved: module.inflections, hostTitle: title, isHere: isHere
            )
        }
        guard let module = pipeline.module(key), !module.verb.isEmpty else { return nil }
        return CodeSubject(
            pipeline: pipeline.address, key: key, label: module.label, verb: module.verb, plugin: module.plugin,
            resolved: module.inflections, hostTitle: title, isHere: isHere
        )
    }

    /// What a module's C# is called: `Fetch.HTTP` for one inflection that isn't the verb's own name, otherwise `Fetch`.
    public static func name(verb: String, inflections: [String]) -> String {
        inflections.count == 1 && inflections[0] != verb ? "\(verb).\(inflections[0])" : verb
    }

    /// What its C# is called, such as `Fetch.HTTP`.
    public var name: String { Self.name(verb: verb, inflections: resolved) }

    /// The module's address, if it's about one.
    public var address: MeepAddress? {
        guard let pipeline, let key else { return nil }
        return pipeline.module(key)
    }
}

/// One inflection of the verb, and its C# once read.
@MainActor @Observable
public final class InflectionCode: Identifiable {
    public let entry: VerbEntry
    /// Whether the module the code level is about resolves to it.
    public let runsHere: Bool
    /// Whether `entry` is from the module's host's own catalogue, rather than this Mac's.
    public let isHosts: Bool
    /// This Mac's entry for it, when `entry` is the host's: its C# stands in if the host's can't be read.
    let copy: VerbEntry?
    /// Why the host's own C# couldn't be read, when this Mac's copy is shown in its place.
    public internal(set) var hostsProblem: SourceProblem?
    /// A file on this Mac that holds the same text as the host's, to open in an editor.
    public internal(set) var localTwin: String?
    /// The line, from 1, of the method that handles each message, or that runs a source; nil if the class inherits it, or
    /// its Meep doesn't say.
    public internal(set) var handlerLine: Int?
    /// What reading its C# came to; nil while it's being read.
    public internal(set) var outcome: SourceOutcome?
    /// Its file's text, coloured.
    public internal(set) var text: CSharpText?
    /// Where its class is in the file, once read.
    public internal(set) var span: CSharpText.TypeSpan?

    init(entry: VerbEntry, runsHere: Bool, isHosts: Bool = false, copy: VerbEntry? = nil) {
        self.entry = entry
        self.runsHere = runsHere
        self.isHosts = isHosts
        self.copy = copy
    }

    public nonisolated var id: String { name }

    /// `Fetch.HTTP`, or `Where` for a verb with one inflection of its own name.
    public nonisolated var name: String {
        entry.inflection == entry.verb ? entry.verb : "\(entry.verb).\(entry.inflection)"
    }

    /// The file's name, such as `Fetch.cs`.
    public var fileName: String? {
        if let file = entry.source?.file ?? entry.source?.path { return (file as NSString).lastPathComponent }
        return entry.source?.url.flatMap { URL(string: $0)?.lastPathComponent }
    }

    /// The line that declares its class, from 1, as the file has it now, or as the catalogue said.
    public var declarationLine: Int? {
        span.map { $0.declaration + 1 } ?? entry.source?.line
    }

    /// The file on this Mac, when that's where its C# came from, or one that holds the same.
    public var localPath: String? {
        if case .loaded(let file)? = outcome, case .file(let path) = file.origin { return path }
        return localTwin
    }

    /// Whether its method runs a source, rather than handling each message.
    public nonisolated var isSource: Bool { entry.kind == "source" }

    /// Where its C# came from, in a few words: `Fetch.cs on this Mac` or `GitHub, at 810c2fc (kept on this Mac)`.
    public var originText: String? {
        guard case .loaded(let file)? = outcome else { return nil }
        switch file.origin {
        case .file(let path):
            return "\((path as NSString).abbreviatingWithTildeInPath), on this Mac"
        case .sourceLink(let url, let cached):
            let commit = SourceLinkPage.commit(of: url).map { " at \($0)" } ?? ""
            return "\(SourceLinkPage.site(of: url))\(commit), from its SourceLink\(cached ? " (kept on this Mac)" : "")"
        }
    }
}
