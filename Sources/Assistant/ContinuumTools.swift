import CodeEditing
import ContinuumKit
import CoreGraphics
import FlowKit
import Foundation
import ImageIO
import LanguageClient
import MeepClient
import Stage
import UniformTypeIdentifiers

/// What the tools need from the app: the Continuum, what's selected, and the canvas. The Mac app supplies it; the
/// iPad's will too.
@MainActor
public protocol Viewer: AnyObject {
    var continuum: Continuum { get }
    /// What's selected in the sidebar: a host or a pipeline.
    var selection: MeepAddress? { get }
    /// The stage of the pipeline the canvas is about, if it's at the pipeline level.
    var stage: PipelineStage? { get }
    /// The visualisations the canvas can show, which it does, and how it's seen.
    var views: VisualizationHost { get }
    /// Selects a host or pipeline in the sidebar, which moves the canvas to it; nil shows the whole mesh.
    func select(_ address: MeepAddress?)
    /// Opens the window if it's closed, without taking the person's focus.
    func reveal()
    /// The canvas as it's drawn now, if a pipeline is showing.
    func canvasImage() async -> CGImage?
    /// A pipeline's text, if it's open beside the canvas or has changes that aren't saved.
    func document(for pipeline: MeepPipeline) -> MeeplangDocument?
    /// Whether the text shows beside the canvas.
    var showsText: Bool { get }
    /// The language server, for the verb catalogue.
    var language: LanguageService? { get }
    /// Shows edits to a pipeline's text as a proposal (ghost tiles and a diff) and waits for the person to accept or
    /// reject them, for at most `timeout`. Throws why if they can't be proposed, such as an edit that can't be made.
    func propose(_ edits: [MeepEdit], summary: String, to pipeline: MeepPipeline, on host: MeepHost, timeout: Duration) async throws -> ProposalResult
    /// Shows a message in the composer, ready to send into a module, and waits for the person to send it or not, for
    /// at most `timeout`.
    func inject(_ body: InjectBody, into key: String, of pipeline: MeepPipeline, on host: MeepHost, timeout: Duration) async -> InjectionResult
    /// The probes open on a pipeline.
    func probes(for pipeline: MeepPipeline) -> [Probe]
    /// The C# showing in place of the Meeplang, if it is (design, section 2, level 1).
    var code: CodeLevel? { get }
    /// Where C# is read from: files on this Mac, or SourceLink addresses over HTTPS, kept in a cache.
    var sources: SourceLibrary? { get }
    /// Shows the C# of a module's inflection beside the canvas, or `inflection` of its verb if it's named.
    func showCode(of pipeline: MeepPipeline, host: MeepHost, at key: String, inflection: String?) -> CodeLevel?
}

extension Viewer {
    /// The whole Continuum as the canvas draws it, while that's the visualisation it shows: for what only the Continuum
    /// has, such as its levels, its flows and its boundary.
    var canvas: ContinuumStage? { views.showing as? ContinuumStage }
    public var code: CodeLevel? { nil }
    public var sources: SourceLibrary? { nil }
    public func showCode(of pipeline: MeepPipeline, host: MeepHost, at key: String, inflection: String?) -> CodeLevel? { nil }
}

/// What became of a message offered to the person to send.
public enum InjectionResult: Equatable, Sendable {
    case sent(Injected)
    /// The person closed the composer without sending it.
    case notSent
    /// No decision in time; the composer is still open.
    case undecided
}

/// What became of edits proposed to the person.
public enum ProposalResult: Equatable, Sendable {
    /// Accepted and made in the text, with the keys of the modules they added. The text isn't saved yet.
    case accepted(added: [String])
    case rejected
    /// Replaced by another proposal, or the text closed, before the person decided.
    case withdrawn
    /// No decision in time; the proposal is still showing.
    case undecided
}

/// The tools for looking at the Continuum and showing things in it (design, section 8): step 3's set.
@MainActor
public enum ContinuumTools {
    public static let instructions = """
        Synesthesia shows Meep pipelines live: the hosts it follows (Meep daemons), their pipelines, and each \
        pipeline's modules and the links between them, with counts of the messages that go through. Everything \
        has an address: meep://<host>/<pipeline>/<module>, such as meep://local/orders/m3. A module is named by \
        its key (m1, m2, …, which lasts through reloads), its name or its number. "local" is the person's own \
        daemon on this Mac, when Synesthesia follows it; list_continuum names every host followed.

        Start with list_continuum. describe_pipeline gives a pipeline's modules, links and counts; watch_counts \
        measures them over a few seconds; read_pipeline_text gives its Meeplang, as the person is editing it if \
        they are; describe_verbs says what each verb does and takes; read_inflection_source gives the C# behind \
        one, with the handling times of the modules that run it. describe_view says what the canvas and the text \
        or C# beside it show, which is cheaper and more exact than capture_view's image. show points the app at an \
        address so the person can see what you mean, can open a module's C#, and can change how the canvas is seen: \
        the Flat view, from straight above, or the City view, where tiles stand as tall as their queues and the view \
        tilts and turns. propose_edits shows changes to a pipeline's text for the \
        person to accept or reject; nothing changes unless they accept. sample_tap shows real messages a module \
        emits or passes on; read_saved_state says how much a pipeline's modules keep between runs, and where its state \
        machines are, and read_saved_contents gives the entries themselves; inject_message offers a message for the person to send into a module.
        """

    public static func registry(for viewer: Viewer) -> ToolRegistry {
        ToolRegistry([
            listContinuum(viewer),
            describePipeline(viewer),
            readPipelineText(viewer),
            describeVerbs(viewer),
            readInflectionSource(viewer),
            watchCounts(viewer),
            describeView(viewer),
            captureView(viewer),
            show(viewer),
            proposeEdits(viewer),
            sampleTap(viewer),
            readSavedState(viewer),
            readSavedContents(viewer),
            injectMessage(viewer),
        ])
    }

    static let addressSchema: JSONValue = [
        "type": "string",
        "description": "An address, such as meep://local/orders or meep://local/orders/m3. The host can be left out when only one host has a pipeline of that name.",
    ]

    // MARK: Looking

    static func listContinuum(_ viewer: Viewer) -> Tool {
        Tool(
            name: "list_continuum", title: "List the Continuum",
            description: "Lists the hosts Synesthesia follows, whether each can be reached and how (this Mac's daemon, SSH, simulated), each host's ID, roll-up (messages a second in, processor cores busy and spare, clock offset) and connection (bytes a second against its budget), and their pipelines with their state, rates and cores. pipelinesMCPServers are the MCP servers a host's pipelines run themselves, whose tools the pipelines answer: they're separate from Synesthesia's own tools, and an MCP client reaches them through meep-mcp pipelines, run on that host. Also lists the flows between pipelines (a Fetch or Send reaching a Listen, on one host or across hosts: declared from addresses, observed from messages that crossed, with rates) and the boundary: endpoints outside Meep that Listens hear from and Fetches and Sends reach, grouped by domain, with rates in and out, failures and rejections. Groups are Raft groups of daemons: who leads, how each member is in touch, and which pipelines they share, on standby (the leader runs it and the others can take over) or merged (each runs it). Says what's selected in the app and the canvas's zoom level (boundary, mesh, host or pipeline).",
            inputSchema: ["type": "object", "properties": [:]]
        ) { _ in
            let map = viewer.continuum.flowMap()
            return .json([
                "selected": viewer.selection.map { .string($0.description) } ?? .null,
                "zoomLevel": viewer.canvas.map { .string($0.level.rawValue) } ?? .null,
                "flows": .array(map.flows.map(describe)),
                "boundary": .array(map.boundary.map(describe)),
                "groups": .array(viewer.continuum.groups.map(describe)),
                "hosts": .array(viewer.continuum.hosts.map { host in
                    var entry: [String: JSONValue] = [
                        "address": .string(host.address.description), "title": .string(host.title),
                        "status": .string(host.statusDescription),
                        "pipelines": .array(host.pipelines.map { pipeline in
                            var item: [String: JSONValue] = [
                                "address": .string(pipeline.address.description), "state": .string(pipeline.state.rawValue),
                                "modules": .number(pipeline.modules.count),
                            ]
                            if host.isReachable, pipeline.state.isLive {
                                item["messagesPerSecond"] = .rounded(pipeline.throughput, places: 1)
                                item["inPerSecond"] = .rounded(pipeline.intake, places: 1)
                                item["coresHandling"] = .rounded(pipeline.load, places: 3)
                            }
                            if pipeline.restarts > 0 { item["restarts"] = .number(pipeline.restarts) }
                            if let reason = pipeline.reason { item["reason"] = .string(reason) }
                            return .object(item)
                        }),
                    ]
                    if let info = host.info {
                        entry["meepVersion"] = .string(info.build?.inFull ?? info.version)
                        if let client = info.client { entry["connectedAs"] = .string(client) }
                        entry["mayDo"] = .array(DaemonPermission.allCases.filter(info.holds).map { .string($0.shortName) })
                    }
                    let servers = host.listeners.filter(\.isMCP)
                    if !servers.isEmpty { entry["pipelinesMCPServers"] = .array(servers.map(describe)) }
                    entry["reachedBy"] = .string(host.route.map { "\(host.kind.summary), \($0)" } ?? host.kind.summary)
                    if let identity = host.identity {
                        entry["id"] = .string(identity.id)
                        if !identity.names.isEmpty { entry["names"] = .array(identity.names.map { .string($0) }) }
                    }
                    if host.isReachable {
                        var rollUp: [String: JSONValue] = [
                            "inPerSecond": .rounded(host.intake, places: 1), "coresHandling": .rounded(host.load, places: 3),
                        ]
                        if let headroom = host.headroom {
                            rollUp["cores"] = .number(headroom.cores)
                            rollUp["spareShare"] = .rounded(headroom.spare)
                            if let daemon = headroom.daemon { rollUp["daemonCores"] = .rounded(daemon, places: 3) }
                        }
                        if let offset = host.clockOffset { rollUp["clockAheadSeconds"] = .rounded(offset, places: 3) }
                        entry["rollUp"] = .object(rollUp)
                        var connection: [String: JSONValue] = ["subscribed": .bool(host.traffic.subscribed)]
                        connection["budgetBytesPerSecond"] = host.budget.map { .rounded($0, places: 0) } ?? .null
                        if host.traffic.subscribed {
                            connection["bytesPerSecond"] = .rounded(host.traffic.bandwidth, places: 0)
                            if host.traffic.slowdown > 1 { connection["slowedDown"] = .rounded(host.traffic.slowdown, places: 1) }
                        }
                        entry["connection"] = .object(connection)
                    }
                    return .object(entry)
                }),
            ])
        }
    }

    static func describePipeline(_ viewer: Viewer) -> Tool {
        Tool(
            name: "describe_pipeline", title: "Describe a pipeline",
            description: "A pipeline's modules (verb, role, parameters, where each is written) and links, with every count that isn't zero and current rates per second. For Listens, Fetches and Sends, where messages come from and go: each place (a client's address and name, another Meep's origin, or host:port, with whether it's Meep) with its rates, failures and rejections; and the pipeline's flows to and from other pipelines and its boundary. designAdvice, when there is any, is what the canvas says about its shape. Rates are smoothed over about two seconds; use watch_counts to measure over a period.",
            inputSchema: ["type": "object", "properties": ["address": addressSchema], "required": ["address"]]
        ) { arguments in
            let (host, pipeline, _) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            let current = host.isReachable && pipeline!.state.isLive
            if current { await freshen(pipeline!, on: host) }
            let names = Dictionary(viewer.continuum.hosts.compactMap { host in host.identity.map { ($0.id, host.name) } }, uniquingKeysWith: { first, _ in first })
            return .json(describe(pipeline!, host: host, current: current, flows: viewer.continuum.flowMap(), hostNames: names))
        }
    }

    static func readPipelineText(_ viewer: Viewer) -> Tool {
        Tool(
            name: "read_pipeline_text", title: "Read a pipeline's Meeplang",
            description: "A pipeline's Meeplang, with line numbers, and which module is written on which line. If the person has it open with changes they haven't saved, it's their text as it is now, and says so; otherwise it's what the daemon runs.",
            inputSchema: ["type": "object", "properties": ["address": addressSchema], "required": ["address"]]
        ) { arguments in
            let (host, found, _) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            let pipeline = found!
            var note: String?
            let path: String
            let text: String
            var modules = pipeline.graph?.modules ?? []
            if let document = viewer.document(for: pipeline) {
                (path, text) = (document.path, document.text)
                if document.isEdited { note = "This is the text as the person is editing it, with changes they haven't saved; the pipeline runs the saved file." }
                if let graph = document.answer?.graph { modules = graph.modules }
            } else if let link = host.link, let source = try? await link.source(pipeline.name) {
                (path, text) = (source.path, source.text)
                if source.edited { note = "The daemon runs edits made through its API that aren't in the file." }
            } else if case .local = host.kind, let file = try? String(contentsOfFile: pipeline.path, encoding: .utf8) {
                (path, text) = (pipeline.path, file)
            } else {
                throw ToolError("Couldn't read \(pipeline.name)'s text: \(host.title) can't be reached, or has none for it.")
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let numbered = lines.prefix(2000).enumerated().map { String(format: "%4d  ", $0 + 1) + $1 }.joined(separator: "\n")
            let where_ = modules.map { "\($0.key) \($0.module): line \($0.span.startLine)\($0.span.file == path ? "" : " of \($0.span.file)")" }
            var result = "\(path)\n\n\(numbered)"
            if let note { result = "\(note)\n\n" + result }
            if lines.count > 2000 { result += "\n… \(lines.count - 2000) more lines" }
            if !where_.isEmpty { result += "\n\nModules:\n" + where_.joined(separator: "\n") }
            return ToolResult([.text(result)])
        }
    }

    static func describeVerbs(_ viewer: Viewer) -> Tool {
        Tool(
            name: "describe_verbs", title: "Describe Meeplang's verbs",
            description: "What each verb and inflection does, from Meep's catalogue: its role, its parameters with their types, defaults and descriptions, the message types it takes and emits, and where its C# is. Give a verb, such as Fetch or Fetch.HTTP, for one; leave it out for a list of all. With a pipeline's address, it includes the verbs its plugins add, and they're those of the Meep its host runs, when that isn't this Mac's and its daemon says.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "verb": ["type": "string", "description": "A verb, such as Fetch, or a verb and inflection, such as Fetch.HTTP."],
                    "address": addressSchema,
                ],
            ]
        ) { arguments in
            guard let language = viewer.language else { throw ToolError("This app has no language server to ask.") }
            var uri: String?
            var host: MeepHost?
            var pipeline: MeepPipeline?
            if arguments["address"] != nil {
                (host, pipeline, _) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
                uri = viewer.document(for: pipeline!)?.uri ?? MeepLanguageServer.uri(forPath: pipeline!.path)
            }
            let here = await language.learnBuild()
            let own = await host?.verbs(for: pipeline, unlessThoseOf: here)
            let verbs: [VerbEntry]
            if let own { verbs = own } else {
                do {
                    verbs = try await language.verbs(for: uri)
                } catch {
                    throw ToolError("meep lsp couldn't be asked: \(error.localizedDescription)")
                }
            }
            guard let asked = arguments["verb"]?.string?.trimmingCharacters(in: .whitespaces), !asked.isEmpty else {
                // All of them, briefly.
                return .json(.array(verbs.map { verb in
                    .object([
                        "verb": .string(verb.inflection == verb.verb ? verb.verb : "\(verb.verb).\(verb.inflection)"),
                        "role": .string(verb.role),
                        "summary": .string(String((verb.description ?? "").prefix(160))),
                    ])
                }))
            }
            let parts = asked.split(separator: ".", maxSplits: 1).map { String($0).lowercased() }
            let matches = verbs.filter { $0.verb.lowercased() == parts[0] && (parts.count == 1 || $0.inflection.lowercased() == parts[1]) }
            guard !matches.isEmpty else {
                throw ToolError("There's no verb called \(asked). There are: \(Set(verbs.map(\.verb)).sorted().joined(separator: ", ")).")
            }
            let answer = ToolResult.json(.array(matches.map(describe)))
            // Say whose Meep it is when there are two, and that they may differ when the host didn't say what it has.
            guard let host, let there = host.info?.build else { return answer }
            if own != nil { return ToolResult(answer.content + [.text("This is from the Meep \(host.title) runs, \(there.inFull).")]) }
            guard let here, MeepBuild.compare(there, here) == .different else { return answer }
            return ToolResult(answer.content + [.text("This is from this Mac's Meep, \(here.inFull). \(host.title) runs \(there.inFull), where these may differ.")])
        }
    }

    static func describe(_ verb: VerbEntry) -> JSONValue {
        var entry: [String: JSONValue] = [
            "verb": .string(verb.verb), "inflection": .string(verb.inflection), "role": .string(verb.role),
            "parameters": .array(verb.parameters.map { parameter in
                var item: [String: JSONValue] = ["name": .string(parameter.name), "type": .string(parameter.type)]
                if parameter.positional { item["afterTheVerb"] = true }
                if parameter.required { item["required"] = true }
                if parameter.perMessage { item["perMessage"] = true }
                if let value = parameter.default { item["default"] = .string(value) }
                if let choices = parameter.choices { item["choices"] = .array(choices.map { .string($0) }) }
                if let description = parameter.description { item["description"] = .string(description) }
                return .object(item)
            }),
            "takes": .array(verb.takes.map { .string($0) }),
            "emits": .array(verb.emits.map { emitted in .string(emitted.when.map { "\(emitted.type), when \($0) is true" } ?? emitted.type) }),
        ]
        if let description = verb.description { entry["description"] = .string(description) }
        if let needs = verb.permissionNote { entry["permissions"] = .string(needs) }
        if let trust = verb.trustNote { entry["trust"] = .string(trust) }
        if let file = verb.source?.file ?? verb.source?.path { entry["source"] = .string(verb.source?.line.map { "\(file):\($0)" } ?? file) }
        return .object(entry)
    }

    static func watchCounts(_ viewer: Viewer) -> Tool {
        Tool(
            name: "watch_counts", title: "Watch counts over a period",
            description: "Measures a pipeline's counts, or one module's, over a few seconds: how much each count rose, and the rate per second over that time, for each module and link. The pipeline's counts come several times a second while it's watched.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "address": addressSchema,
                    "seconds": ["type": "number", "minimum": 1, "maximum": 60, "default": 5, "description": "How long to watch, from 1 to 60 seconds."],
                ],
                "required": ["address"],
            ]
        ) { arguments in
            let (host, pipeline, module) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            guard let pipeline else { throw ToolError("No pipeline.") }
            guard host.isReachable, pipeline.state.isLive else {
                throw ToolError("\(pipeline.address) isn't running on a host that can be reached, so its counts aren't changing.")
            }
            let seconds = min(max(arguments["seconds"]?.number ?? 5, 1), 60)
            // A pipeline not shown in detail has only its totals followed: its modules' counts are asked for, and
            // waited for, before the period starts.
            let followed = pipeline.detail >= .modules
            pipeline.watchers += 1
            defer { pipeline.watchers -= 1 }
            if !followed { await waitForModuleCounts(pipeline) }
            let before = Counts(pipeline)
            let start = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .seconds(seconds))
            let after = Counts(pipeline)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let keys = module.map { key in Set([key.key]) } ?? Set(pipeline.modules.map(\.key))
            var modules: [JSONValue] = []
            for model in pipeline.modules where keys.contains(model.key) {
                let rises = after.modules[model.key, default: [:]].compactMap { kind, value -> (String, Int64)? in
                    // What's held back is worked out, and means something only for a filter.
                    guard kind != .heldBack || model.role == .filter else { return nil }
                    let rise = value - (before.modules[model.key]?[kind] ?? 0)
                    return rise > 0 ? (kind.rawValue, rise) : nil
                }.sorted { $0.0 < $1.0 }
                var entry: [String: JSONValue] = [
                    "address": .string(pipeline.address.module(model.key).description), "label": .string(model.label),
                    "rose": .object(Dictionary(uniqueKeysWithValues: rises.map { ($0.0, .number($0.1)) })),
                    "perSecond": .object(Dictionary(uniqueKeysWithValues: rises.map { ($0.0, .rounded(Double($0.1) / elapsed)) })),
                ]
                if model.counts.queued > 0 { entry["queuedNow"] = .number(model.counts.queued) }
                modules.append(.object(entry))
            }
            var links: [JSONValue] = []
            for link in pipeline.links where keys.contains(link.from) || keys.contains(link.to) {
                let carried = (after.links[link.key]?.0 ?? 0) - (before.links[link.key]?.0 ?? 0)
                let errors = (after.links[link.key]?.1 ?? 0) - (before.links[link.key]?.1 ?? 0)
                links.append([
                    "key": .string(link.key), "carried": .number(carried), "errors": .number(errors),
                    "perSecond": .rounded(Double(carried) / elapsed), "errorsPerSecond": .rounded(Double(errors) / elapsed),
                ])
            }
            return .json([
                "address": .string((module.map { pipeline.address.module($0.key) } ?? pipeline.address).description),
                "seconds": .rounded(elapsed, places: 1),
                "modules": .array(modules), "links": .array(links),
                "note": "Counts arrive a few times a second, so the period's ends are each up to a fifth of a second late.",
            ])
        }
    }

    // MARK: The canvas

    static func describeView(_ viewer: Viewer) -> Tool {
        Tool(
            name: "describe_view", title: "Describe what the canvas shows",
            description: "What the app's canvas is showing, as structure. The canvas zooms continuously from the mesh of hosts, to a host's pipelines drawn as districts, to one pipeline's tiles: it says the level, what's in focus, and each host and pipeline on screen with its place and roll-up, and how much detail each is asked for. At the pipeline level it also gives each tile's place and label, and on each wire whether particles show single messages or a rate. When the Meeplang is open beside it, says whether it's saved, whether it loads, and its problems; the canvas then draws the text as typed, with modules not running yet marked. When the C# of a module's verb shows there instead (the code level), says which inflection, where its C# came from, the lines on screen, and the handling times in its gutter. Also says which view it's drawn in, Flat or City, and the City view's tilt and heading, both in degrees. Cheaper and more exact than capture_view.",
            inputSchema: ["type": "object", "properties": [:]]
        ) { _ in
            var result: [String: JSONValue] = [
                "selected": viewer.selection.map { .string($0.description) } ?? .null, "view": describe(viewer.views),
            ]
            if let canvas = viewer.canvas, canvas.currentViewSize.width > 0 {
                result["zoom"] = describe(canvas)
            }
            guard let stage = viewer.stage, stage.currentViewSize.width > 0 else {
                result["canvas"] = .null
                if viewer.views.showing.currentViewSize.width == 0 { result["note"] = "The canvas isn't showing. Use show with an address." }
                return .json(.object(result))
            }
            result["canvas"] = describe(stage)
            if viewer.showsText, let code = viewer.code, code.pipelineID == stage.pipeline.id {
                result["code"] = describe(code)
            } else if viewer.showsText, let document = viewer.document(for: stage.pipeline) {
                result["text"] = describe(document)
            }
            let probes = viewer.probes(for: stage.pipeline)
            if !probes.isEmpty {
                result["probes"] = .array(probes.map { probe in
                    var entry: [String: JSONValue] = ["on": .string(probe.title), "seen": .number(Double(probe.seen)), "state": .string(String(describing: probe.state))]
                    if !probe.condition.isEmpty { entry["where"] = .string(probe.condition) }
                    if probe.notShown > 0 { entry["notShown"] = .number(Double(probe.notShown)) }
                    return .object(entry)
                })
            }
            return .json(.object(result))
        }
    }

    static func captureView(_ viewer: Viewer) -> Tool {
        Tool(
            name: "capture_view", title: "Capture the canvas",
            description: "An image of the canvas as it's drawn now. describe_view is cheaper and gives exact numbers; use this to see how things look.",
            inputSchema: ["type": "object", "properties": [:]]
        ) { _ in
            guard let image = await viewer.canvasImage(), let png = png(image) else {
                throw ToolError("The canvas isn't showing. Use show with an address to open the window.")
            }
            return ToolResult([.png(png), .text("The canvas at \(image.width)×\(image.height) pixels.")])
        }
    }

    // MARK: Showing

    static func show(_ viewer: Viewer) -> Tool {
        var properties: [String: JSONValue] = [
            "address": addressSchema,
            "code": ["type": "boolean", "default": false, "description": "With a module's address, also opens the C# of the inflection it runs beside the canvas, in place of the Meeplang."],
        ]
        properties.merge(AskedLook.properties(of: viewer.views)) { own, _ in own }
        return Tool(
            name: "show", title: "Show something in the app",
            description: "Points the app at an address so the person can see what you mean: the canvas zooms to it and it's selected in the sidebar. A host is shown with its pipelines as districts; a pipeline whole, with its tiles; a module close up, selected, and with code set, the C# of its inflection beside it. meep:// alone, with no host, shows the whole mesh of hosts; boundary draws back to the edge of the Continuum, with every host a node and the endpoints outside Meep round them. view, tilt and heading change how the canvas is seen, and can be given without an address to leave it where it is. The app keeps the view and tilt until they're changed, so change them only when the person asks or it helps them see something, such as which queues are longest.",
            inputSchema: ["type": "object", "properties": .object(properties)],
            readOnly: false
        ) { arguments in
            let look = try AskedLook(arguments, for: viewer.views)
            guard arguments["address"] != nil || !look.isEmpty else {
                throw ToolError("Give an address to show, such as meep://local/orders, or a view, tilt or heading to see it in.")
            }
            var result: [String: JSONValue] = [:]
            if arguments["address"] != nil { result = try await move(arguments, in: viewer) } else { viewer.reveal() }
            if !look.isEmpty {
                try await look.take(in: viewer.views)
                result["view"] = describe(viewer.views)
            }
            return .json(.object(result))
        }
    }

    /// Moves the canvas to an address, and says what it shows now.
    private static func move(_ arguments: JSONValue, in viewer: Viewer) async throws -> [String: JSONValue] {
        if let text = arguments["address"]?.string?.trimmingCharacters(in: .whitespaces), ["meep://", "meep:///", "mesh"].contains(text) {
            viewer.reveal()
            viewer.select(nil)
            // With nothing selected already, selecting nothing changes nothing: the canvas is told itself, as from
            // the boundary.
            viewer.views.showing.show(ViewFocus(), animated: true)
            return ["shown": "the whole mesh"]
        }
        if let text = arguments["address"]?.string?.trimmingCharacters(in: .whitespaces).lowercased(), ["boundary", "meep://boundary"].contains(text),
           viewer.continuum.host("boundary") == nil {
            viewer.reveal()
            viewer.select(nil)
            // Once the selection has moved the view to the mesh, draw back to the boundary.
            try await Task.sleep(for: .milliseconds(50))
            viewer.canvas?.showBoundary()
            let count = viewer.continuum.flowMap().boundary.count
            return ["shown": "the boundary", "endpoints": .number(count)]
        }
        let (host, pipeline, module) = try resolve(arguments["address"], in: viewer, needsPipeline: false)
        viewer.reveal()
        guard let pipeline else {
            viewer.select(host.address)
            return ["shown": .string(host.address.description)]
        }
        viewer.select(pipeline.address)
        guard let module else { return ["shown": .string(pipeline.address.description)] }
        // The canvas opens its stage once SwiftUI has shown the pipeline, and lays it out on its first frame.
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !(viewer.stage?.pipeline === pipeline && viewer.stage?.isLaidOut == true) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw ToolError("\(pipeline.address) is selected, but its canvas didn't open. Is the window showing?")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        viewer.stage?.show(module.key)
        var shown: [String: JSONValue] = ["shown": .string(pipeline.address.module(module.key).description), "label": .string(module.label)]
        if arguments["code"]?.bool == true {
            guard let code = viewer.showCode(of: pipeline, host: host, at: module.key, inflection: nil) else {
                throw ToolError("\(module.label)'s C# can't be shown here.")
            }
            shown["code"] = .string(code.subject.name)
        }
        return shown
    }

    // MARK: Debugging

    static func sampleTap(_ viewer: Viewer) -> Tool {
        Tool(
            name: "sample_tap", title: "Sample a module's messages",
            description: "Opens a debug tap on a module for a few seconds and returns the real messages it emits or passes on: each one's type, time, the module that made it, its content (long text cut short) and its nearest ancestors (fam), with the address of the module that made each when it's known, which may be in another pipeline or on another host. A tap never slows the pipeline; if it falls behind it leaves messages out and says how many. These are real message contents, which may be sensitive: quote only what you need. To see what goes to an @errors module, use the condition msg is ErrorMessage.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "address": addressSchema,
                    "where": ["type": "string", "description": "A Meeplang condition on msg, as Where takes, such as msg.Count > 2 or msg is ErrorMessage."],
                    "sample": ["type": "number", "exclusiveMinimum": 0, "maximum": 1, "description": "The share of messages to take, such as 0.1."],
                    "seconds": ["type": "number", "minimum": 1, "maximum": 30, "default": 5, "description": "How long to listen."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 20, "description": "Stop after this many messages."],
                ],
                "required": ["address"],
            ],
            asks: .sendsMessages
        ) { arguments in
            let (host, pipeline, module) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            guard let module else { throw ToolError("Give a module's address, such as meep://local/orders/m3: a tap is on one module's output.") }
            guard let link = host.link else { throw ToolError("\(host.title) can't be reached.") }
            let seconds = min(max(arguments["seconds"]?.number ?? 5, 1), 30)
            let limit = Int(min(max(arguments["limit"]?.number ?? 20, 1), 100))
            let condition = arguments["where"]?.string
            let sample = arguments["sample"]?.number
            var messages: [TappedMessage] = []
            var dropped: Int64 = 0
            let stream = link.tap(pipeline!.name, module: "\(module.number)", where: condition, sample: sample)
            let collecting = Task {
                var found: [TapEvent] = []
                for try await event in stream {
                    found.append(event)
                    if found.count >= limit { break }
                }
                return found
            }
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                collecting.cancel()
            }
            do {
                let events = try await collecting.value
                messages = events.map(\.message)
                dropped = (events.last?.dropped ?? 0) - (events.first?.dropped ?? 0)
            } catch is CancellationError {
            } catch {
                timer.cancel()
                throw ToolError(error.localizedDescription)
            }
            timer.cancel()
            return .json([
                "module": .string(pipeline!.address.module(module.key).description),
                "messages": .array(messages.map { describe($0, tappedAt: module.key, of: pipeline!, in: viewer.continuum) }),
                "leftOut": .number(Double(max(dropped, 0))),
                "note": .string(messages.isEmpty ? "No messages in \(Int(seconds)) seconds\(condition == nil ? "" : " that met the condition")."
                    : "Newest last. These are real message contents."
                        + (messages.contains { $0.module == nil && $0.from == nil } && pipeline!.graph?.carriesOthersMessages(outOf: module.key) == true
                            ? " Some may have come here whole from another pipeline or a recording, so emittedBy and fam can name that one's modules rather than this one's." : "")),
            ])
        }
    }

    // MARK: Saved state

    static func readSavedState(_ viewer: Viewer) -> Tool {
        Tool(
            name: "read_saved_state", title: "Read what's saved",
            description: "What a pipeline keeps between runs, so a restart carries on: for each module that saves state, what it keeps, how many entries and bytes, and when it last changed; what's kept from modules taken out of it lately, in case they're put back, and until when; and the state machines it uses, with the state each is in (radio:station2 is station2 inside radio), how many times it has moved and when. With a host's address, all its state machines, which its pipelines share. It gives no contents: read_saved_contents does. Each call makes a running pipeline write its state, so don't repeat it often.",
            inputSchema: ["type": "object", "properties": ["address": addressSchema], "required": ["address"]]
        ) { arguments in
            let (host, pipeline, _) = try resolve(arguments["address"], in: viewer, needsPipeline: false)
            guard let link = host.link else { throw ToolError("\(host.title) can't be reached.") }
            guard let pipeline else {
                await host.machines.read { try await link.machines() }
                if let problem = host.machines.problem { throw ToolError(problem) }
                return .json([
                    "keptBy": .string(host.machines.value?.isShared == true ? "\(host.title)'s group, the same on every member" : host.title),
                    "machines": .array((host.machines.value?.machines ?? []).map { describe($0, on: host) }),
                ])
            }
            await pipeline.savedState.read { try await host.savedState(of: pipeline) }
            guard let state = pipeline.savedState.value, pipeline.savedState.problem == nil else {
                throw ToolError(pipeline.savedState.problem ?? "\(host.title) didn't say what \(pipeline.name) has saved.")
            }
            var result: [String: JSONValue] = [
                "saved": .array(state.containers.map { describe($0, of: pipeline, on: host) }), "bytes": .number(state.bytes),
            ]
            if !state.setAside.isEmpty {
                result["keptFromModulesTakenOut"] = .array(state.setAside.map { group in
                    [
                        "takenOut": .string(host.onThisClock(group.since).formatted(.iso8601)),
                        "forgotten": .string(host.onThisClock(group.until).formatted(.iso8601)),
                        "saved": .array(group.containers.map { describe($0, of: nil, on: host) }),
                    ]
                })
            }
            if !state.notices.isEmpty { result["notices"] = .array(state.notices.map { .string($0) }) }
            // Its machines too, unless they aren't Synesthesia's to read, which is a permission of their own.
            await host.machines.read { try await link.machines() }
            if let problem = host.machines.problem {
                if pipeline.usesMachines { result["machinesProblem"] = .string(problem) }
            } else {
                let machines = host.machines(of: pipeline)
                if !machines.isEmpty { result["machines"] = .array(machines.map { describe($0, on: host) }) }
            }
            return .json(.object(result))
        }
    }

    static func readSavedContents(_ viewer: Viewer) -> Tool {
        Tool(
            name: "read_saved_contents", title: "Read saved contents",
            description: "The entries a pipeline's modules, or one module, have saved: each one's key, value and when it was written. These are real values, whole messages among them, and may be sensitive: quote only what you need. A record of a verb's own is a list of its fields. Use read_saved_state first, to see what there is and how much.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "address": addressSchema,
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "default": 20, "description": "Entries to give of each container, at most."],
                ],
                "required": ["address"],
            ],
            asks: .sendsMessages
        ) { arguments in
            let (host, pipeline, module) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            let limit = Int(min(max(arguments["limit"]?.number ?? 20, 1), 200))
            let state: SavedState
            do { state = try await host.savedState(of: pipeline!, contents: true) } catch { throw ToolError(error.localizedDescription) }
            let containers = state.containers.filter { module == nil || pipeline!.module(keeping: $0) === module }
            return .json([
                "saved": .array(containers.map { container in
                    guard case .object(var entry) = describe(container, of: pipeline, on: host) else { return .null }
                    let entries = container.entries ?? []
                    entry["contents"] = .array(entries.prefix(limit).map { item in
                        ["key": .string(item.key), "value": item.value, "written": .string(Self.preciseTime.string(from: host.onThisClock(item.written)))]
                    })
                    if entries.count > limit { entry["leftOut"] = .number(entries.count - limit) }
                    return .object(entry)
                }),
                "note": .string(containers.isEmpty ? "Nothing is saved there." : "These are real contents."),
            ])
        }
    }

    static func describe(_ container: SavedContainer, of pipeline: MeepPipeline?, on host: MeepHost) -> JSONValue {
        let module = pipeline?.module(keeping: container)
        var entry: [String: JSONValue] = [
            "module": .string(module?.label ?? container.moduleWords), "keeps": .string(container.name), "meaning": .string(container.meaning),
            "entries": .number(container.count), "bytes": .number(container.bytes),
            "changed": .string(host.onThisClock(container.changed).formatted(.iso8601)),
        ]
        if let pipeline, let module { entry["address"] = .string(pipeline.address.module(module.key).description) }
        if let shape = container.shape { entry["startsAfreshIfThisChanges"] = .string(shape) }
        if let words = container.mergeWords { entry["shared"] = .string(words) }
        return .object(entry)
    }

    static func describe(_ machine: Machine, on host: MeepHost) -> JSONValue {
        var entry: [String: JSONValue] = [
            "name": .string(machine.name), "model": .string(machine.model), "state": .string(machine.value), "moves": .number(machine.moves),
            "lastMoved": .string(host.onThisClock(machine.since).formatted(.iso8601)),
        ]
        if let loader = host.loader(of: machine.model) { entry["modelLoadedBy"] = .string(loader) }
        return .object(entry)
    }

    /// Where a pipeline listens. A secret goes by its name; its value never leaves the host.
    static func describe(_ listener: Listener) -> JSONValue {
        var entry: [String: JSONValue] = [
            "module": .string(listener.address.description), "label": .string(listener.bound.label), "at": .string(listener.bound.address),
        ]
        switch listener.reach {
        case .itsMachine?: entry["reachableFrom"] = "its own machine only"
        case .itsNetworks?: entry["reachableFrom"] = "any network its machine is on"
        case .one(let address)?: entry["reachableFrom"] = .string("whatever can reach \(address)")
        case nil: break
        }
        entry["openedBySecretNamed"] = listener.bound.token.map { .string($0) } ?? .null
        return .object(entry)
    }

    /// A message a tap on `key`'s module saw, with the address of the module that made it and each ancestor, when that's
    /// known.
    static func describe(_ message: TappedMessage, tappedAt key: String, of pipeline: MeepPipeline, in continuum: Continuum) -> JSONValue {
        func maker(_ made: some MadeMessage, called name: String?) -> String? {
            guard let name else { return nil }
            switch pipeline.graph?.maker(of: made, tappedAt: key) {
            case .module(let key)?:
                return "\(name) (\(pipeline.address.module(key)))"
            case .elsewhere(let origin)?:
                return "\(name), in \(continuum.place(of: origin))\(continuum.address(of: origin).map { " (\($0))" } ?? "")"
            default:
                return name
            }
        }
        var entry: [String: JSONValue] = [
            "type": .string(message.typeName), "id": .string(message.id),
            "created": .string(Self.preciseTime.string(from: message.created)),
        ]
        if let from = maker(message, called: message.emittedBy) { entry["emittedBy"] = .string(from) }
        if let content = message.content { entry["content"] = content }
        if let fam = message.fam, !fam.isEmpty {
            entry["fam"] = .array(fam.map { ancestor in .string("\(ancestor.type)\(maker(ancestor, called: ancestor.maker).map { " from " + $0 } ?? "")") })
        }
        return .object(entry)
    }

    /// Times to the millisecond, as messages a few apart need.
    nonisolated(unsafe) static let preciseTime: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func injectMessage(_ viewer: Viewer) -> Tool {
        Tool(
            name: "inject_message", title: "Offer a message to send into a module",
            description: "Opens the app's composer with a message to send into a module, as text or JSON, with the path it would take lit on the canvas and any modules that send outside the pipeline named. Nothing is sent unless the person sends it; waits for them, up to the timeout. A message sent into a module goes on as if it came from upstream (into a source, as if it had made it). JSON becomes a JsonMessage. Needs meep.daemon.inject; the message holds what Synesthesia's credential holds (as the daemon's own user, what the pipeline holds), so a gated module on its way may refuse it.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "address": addressSchema,
                    "text": ["type": "string", "description": "The message as text."],
                    "json": ["description": "The message as JSON, instead of text."],
                    "timeoutSeconds": ["type": "number", "minimum": 10, "maximum": 1800, "default": 300],
                ],
                "required": ["address"],
            ],
            readOnly: false,
            asks: .change
        ) { arguments in
            let (host, pipeline, module) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            guard let module else { throw ToolError("Give a module's address, such as meep://local/orders/m3.") }
            let body: InjectBody
            if let json = arguments["json"] {
                body = .json(json)
            } else if let text = arguments["text"]?.string {
                body = .text(text)
            } else {
                throw ToolError("Give the message as text or json.")
            }
            let seconds = min(max(arguments["timeoutSeconds"]?.number ?? 300, 10), 1800)
            switch await viewer.inject(body, into: module.key, of: pipeline!, on: host, timeout: .seconds(seconds)) {
            case .sent(let injected):
                return .json(["outcome": "sent", "id": .string(injected.id), "type": .string(injected.type), "module": .string(injected.module)])
            case .notSent:
                return .json(["outcome": "notSent", "note": "The person closed the composer without sending it."])
            case .undecided:
                return .json(["outcome": "undecided", "note": "The person hasn't sent it yet; the composer is still open."])
            }
        }
    }

    // MARK: Changing

    static func proposeEdits(_ viewer: Viewer) -> Tool {
        let edit: JSONValue = [
            "type": "object",
            "properties": [
                "module": ["type": "string", "description": "The module: its key (m3), its name, its number, or +N for the module edit N of this list added (counting from 0). Leave it out for edits to the defaults, constants and plugins."],
                "kind": ["type": "string", "enum": ["set", "unset", "set-modifier", "remove-modifier", "rename", "add", "insert", "remove", "remove-branch", "set-default", "unset-default", "set-const", "unset-const", "add-plugin", "remove-plugin"]],
                "name": ["type": "string", "description": "The parameter, modifier, setting, constant or plugin. Leave it out of set and unset for the value written after the verb."],
                "value": ["type": "string", "description": "The value as Meeplang text (5s, \"text\", msg.Count > 2), the new name for rename, or the new module's line for add and insert, such as Where msg.Count > 2 as Gate."],
            ],
            "required": ["kind"],
        ]
        return Tool(
            name: "propose_edits", title: "Propose edits to a pipeline",
            description: "Proposes changes to a pipeline's Meeplang as Meep2's own edits, which keep comments and layout. The app shows them to the person as ghost tiles on the canvas and a diff beside the text, and nothing changes unless they accept. Waits for their decision, up to the timeout, and says whether they accepted (with the keys of any modules added), rejected it, or haven't decided. add puts a module under another as a new branch; insert puts one between a module and those under it; remove takes one out, moving those under it up; remove-branch takes everything under it too. Name modules by the keys describe_pipeline gives. An accepted proposal is in the text but not saved: the person saves it, and a daemon watching the file then runs it. Only for pipelines on this Mac.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "address": addressSchema,
                    "summary": ["type": "string", "description": "What the edits are for, in a short sentence the person reads before deciding."],
                    "edits": ["type": "array", "items": edit, "minItems": 1],
                    "timeoutSeconds": ["type": "number", "minimum": 10, "maximum": 1800, "default": 300, "description": "How long to wait for the person to decide."],
                ],
                "required": ["address", "summary", "edits"],
            ],
            readOnly: false,
            asks: .change
        ) { arguments in
            let (host, pipeline, _) = try resolve(arguments["address"], in: viewer, needsPipeline: true)
            guard let summary = arguments["summary"]?.string?.trimmingCharacters(in: .whitespaces), !summary.isEmpty else {
                throw ToolError("Give a summary: what the edits are for, for the person to read.")
            }
            guard let list = arguments["edits"]?.array, !list.isEmpty else { throw ToolError("Give at least one edit.") }
            let edits = try list.enumerated().map { index, item -> MeepEdit in
                guard let kind = item["kind"]?.string else { throw ToolError("Edit \(index) has no kind.") }
                return MeepEdit(module: item["module"]?.string, kind: kind, name: item["name"]?.string, value: item["value"]?.string)
            }
            let seconds = min(max(arguments["timeoutSeconds"]?.number ?? 300, 10), 1800)
            let result = try await viewer.propose(edits, summary: summary, to: pipeline!, on: host, timeout: .seconds(seconds))
            switch result {
            case .accepted(let added):
                return .json([
                    "outcome": "accepted",
                    "added": .array(added.map { .string(pipeline!.address.module($0).description) }),
                    "note": "The edits are in the text, not saved. The person saves it; a daemon watching the file then runs it.",
                ])
            case .rejected:
                return .json(["outcome": "rejected", "note": "The person rejected the proposal; nothing changed."])
            case .withdrawn:
                return .json(["outcome": "withdrawn", "note": "Another proposal took its place, or the text closed, before the person decided; nothing changed."])
            case .undecided:
                return .json(["outcome": "undecided", "note": "The person hasn't decided yet. The proposal is still showing in the app; nothing has changed."])
            }
        }
    }

    // MARK: Descriptions

    static func describe(_ pipeline: MeepPipeline, host: MeepHost, current: Bool, flows map: FlowMap? = nil, hostNames: [String: String] = [:]) -> JSONValue {
        var result: [String: JSONValue] = [
            "address": .string(pipeline.address.description), "host": .string(host.title),
            "state": .string(pipeline.state.rawValue), "file": .string(pipeline.path),
            "countsAreCurrent": .bool(current),
        ]
        if host.isReachable, let standing = host.standing(of: pipeline.name) {
            result["group"] = .string(standing.sentences)
        }
        if host.isReachable, pipeline.state == .standby {
            result["note"] = "On standby: another member of its Raft group runs it, so nothing is started here and its counts stay at 0. It isn't a fault."
        } else if !current {
            result["note"] = "The host can't be reached or the pipeline isn't running, so these counts are as last seen, and there are no rates."
        }
        if let started = pipeline.started { result["started"] = .string(started.formatted(.iso8601)) }
        if let ended = pipeline.ended { result["ended"] = .string(ended.formatted(.iso8601)) }
        if let reason = pipeline.reason { result["reason"] = .string(reason) }
        if pipeline.restarts > 0 { result["restarts"] = .number(pipeline.restarts) }
        if !pipeline.warnings.isEmpty { result["warnings"] = .array(pipeline.warnings.map { .string($0) }) }
        if current { result["rollUp"] = rollUp(pipeline) }
        let graph = pipeline.graph
        result["modules"] = .array(pipeline.modules.map { module in
            let written = graph?.modules.first { $0.key == module.key }
            var entry: [String: JSONValue] = [
                "address": .string(pipeline.address.module(module.key).description), "key": .string(module.key),
                "label": .string(module.label), "verb": .string(module.verb), "number": .number(module.number),
            ]
            if let name = module.name { entry["name"] = .string(name) }
            if let role = module.role { entry["role"] = .string(role.rawValue) }
            if let needs = module.permissions, !needs.isEmpty {
                // What a message must hold to reach it; what it refuses is counted as denied, each a PermissionDenied it emits.
                entry["needs"] = .array(needs.map { .string($0) })
            }
            // What the messages it makes are trusted with; none for text from outside, which can't pass a gate unverified.
            if let trust = module.trust { entry["trustedWith"] = trust.isEmpty ? "nothing: text from outside" : .array(trust.map { .string($0) }) }
            for listen in host.listens where listen.pipeline == pipeline.name && listen.module == module.key {
                entry["listeningAt"] = .string(listen.address)
                if let serves = listen.protocol { entry["serves"] = .string(serves) }
                if let token = listen.token { entry["openedBySecretNamed"] = .string(token) }
            }
            if module.inflections != [module.verb], !module.inflections.isEmpty { entry["inflections"] = .array(module.inflections.map { .string($0) }) }
            if let written {
                if !written.parameters.isEmpty { entry["parameters"] = .array(written.parameters.map { .string($0.written) }) }
                if let summary = written.summary { entry["means"] = .string(summary) }
                if let original = written.copyOf { entry["copyOf"] = .string(original) }
                if !written.modifiers.isEmpty { entry["modifiers"] = .array(written.modifiers.map { .string("@" + $0.name) }) }
                entry["line"] = .number(written.span.startLine)
                if written.span.file != pipeline.path { entry["file"] = .string(written.span.file) }
            }
            entry["counts"] = counts(module.counts, role: module.role)
            if current, module.load > 0.0005 { entry["busy"] = .rounded(module.load, places: 3) }
            if let timing = module.timing, let median = timing.quantile(0.5) {
                entry["handlingSeconds"] = ["p50": .number(median), "p99": .number(timing.quantile(0.99) ?? median)]
            }
            if let traffic = module.traffic, !traffic.isEmpty {
                entry["bytes"] = ["received": .number(traffic["received"]), "sent": .number(traffic["sent"])]
            }
            if let kind = module.placeKind, !module.places.isEmpty {
                entry[kind == .arrivals ? "arrivals" : "destinations"] = .array(module.places.sorted { $0.key < $1.key }.map { place, counts in
                    var item: [String: JSONValue] = ["place": .string(place)]
                    if let name = pipeline.clients[place] { item["name"] = .string(name) }
                    if let peer = pipeline.peers[place] { item["meepHost"] = .string(hostNames[peer] ?? peer) }
                    if let origin = MeepOrigin(place) { item["fromMeep"] = .string(hostNames[origin.daemon] ?? "another Meep (\(origin.daemon))") }
                    item["received"] = .number(counts["received"])
                    item["sent"] = .number(counts["sent"])
                    if counts["failed"] > 0 { item["failed"] = .number(counts["failed"]) }
                    if counts["rejected"] > 0 { item["rejected"] = .number(counts["rejected"]) }
                    if current {
                        item["perSecond"] = [
                            "received": .rounded(counts.rate("received")), "sent": .rounded(counts.rate("sent")),
                            "failed": .rounded(counts.rate("failed")), "rejected": .rounded(counts.rate("rejected")),
                        ]
                    }
                    return .object(item)
                })
            }
            if current {
                let rates = CountKind.allCases.compactMap { kind -> (String, JSONValue)? in
                    let rate = module.rates[kind]
                    return rate >= 0.005 ? (kind.rawValue, .rounded(rate)) : nil
                }
                if !rates.isEmpty { entry["perSecond"] = .object(Dictionary(uniqueKeysWithValues: rates)) }
            }
            return .object(entry)
        })
        if let map {
            let flows = map.flows(touching: pipeline.address)
            if !flows.isEmpty { result["flows"] = .array(flows.map(describe)) }
            let boundary = map.boundaryLinks(touching: pipeline.address)
            if !boundary.isEmpty {
                result["boundary"] = .array(boundary.map { endpoint, link in
                    var entry = linkEntry(link)
                    entry["endpoint"] = .string(endpoint.name)
                    entry["endpointKind"] = .string(endpoint.kind.rawValue)
                    return .object(entry)
                })
            }
        }
        // What the canvas says beside the drawing, so Claude and the person hear the same.
        let advice = (graph?.tapGroups ?? []).compactMap { taps in taps.advice(for: pipeline.module(taps.tapped)?.label.nilIfEmpty ?? taps.tapped) }
        if !advice.isEmpty { result["designAdvice"] = .array(advice.map { .string($0) }) }
        result["links"] = .array(pipeline.links.map { link in
            var entry: [String: JSONValue] = [
                "key": .string(link.key), "from": .string(link.from), "to": .string(link.to), "port": .string(link.port.rawValue),
            ]
            // As the canvas names its ends, for telling a person which link this is.
            let ends = [link.from, link.to].map { pipeline.module($0)?.label.nilIfEmpty ?? $0 }
            entry["named"] = .string(ends.joined(separator: " → "))
            if link.input > 1 { entry["input"] = .number(link.input) }
            if !link.types.isEmpty { entry["types"] = .array(link.types.map { .string($0) }) }
            if link.isCounted {
                entry["carried"] = .number(link.carried)
                if link.errors > 0 { entry["errors"] = .number(link.errors) }
                if current {
                    entry["perSecond"] = .rounded(link.rate)
                    if link.errorRate >= 0.005 { entry["errorsPerSecond"] = .rounded(link.errorRate) }
                }
            }
            return .object(entry)
        })
        return .object(result)
    }

    /// A flow between pipelines, as Claude reads it.
    /// A Raft group, its members by what they're called on screen, and the pipelines they share.
    static func describe(_ group: DaemonGroup) -> JSONValue {
        [
            "leader": group.leader.map { .string($0.label) } ?? .null, "term": .number(Double(group.term)),
            "members": .array(group.members.map { member in
                var entry: [String: JSONValue] = [
                    "name": .string(member.label), "role": .string(member.role), "leads": .bool(member.leads), "reachedAt": .string(member.place),
                    "address": member.host.map { .string(MeepAddress(host: $0).description) } ?? .null,
                ]
                if member.host == nil { entry["note"] = "Synesthesia doesn't follow this host, so it's known only from the others." }
                if let contact = member.contact {
                    entry["withLeader"] = .string(contact.words)
                    if let ahead = contact.clockAhead { entry["clockAheadOfLeaderSeconds"] = .rounded(ahead, places: 3) }
                }
                return .object(entry)
            }),
            "sharedPipelines": .array(group.pipelines.map { pipeline in
                var entry: [String: JSONValue] = ["name": .string(pipeline.name), "way": .string(pipeline.way.rawValue)]
                if pipeline.way == .standby { entry["runsOn"] = pipeline.runner.map { .string($0.label) } ?? .null }
                entry["ties"] = .array(pipeline.ties.map { .string($0.sentences) })
                return .object(entry)
            }),
        ]
    }

    static func describe(_ flow: MeshFlow) -> JSONValue {
        var entry: [String: JSONValue] = [
            "from": .string(flow.from.description), "to": .string(flow.to.description), "fromLabel": .string(flow.fromLabel),
            "toLabel": .string(flow.toLabel), "declared": .bool(flow.declared), "observed": .bool(flow.observed), "known": .string(flow.evidence),
        ]
        if flow.byAddress { entry["seenByAddressOnly"] = true }
        if flow.observed {
            entry["messagesPerSecond"] = .rounded(flow.rate)
            entry["repliesPerSecond"] = .rounded(flow.replies)
            if flow.failed >= 0.005 { entry["failingPerSecond"] = .rounded(flow.failed) }
            if flow.rejected >= 0.005 { entry["rejectedPerSecond"] = .rounded(flow.rejected) }
            entry["bytesPerSecond"] = ["there": .rounded(flow.bytesOut, places: 0), "back": .rounded(flow.bytesBack, places: 0)]
            entry["messagesSoFar"] = .number(flow.count)
        }
        return .object(entry)
    }

    /// An endpoint on the boundary, with each module that talks to it.
    static func describe(_ endpoint: BoundaryEndpoint) -> JSONValue {
        var entry: [String: JSONValue] = [
            "id": .string(endpoint.id), "name": .string(endpoint.name), "kind": .string(endpoint.kind.rawValue),
            "knownAs": .array(endpoint.places.map { .string($0) }),
        ]
        if !endpoint.domain.isEmpty { entry["group"] = .string(endpoint.domain) }
        if endpoint.isDeclaredOnly {
            entry["declaredOnly"] = true
        } else {
            entry["inPerSecond"] = .rounded(endpoint.rateIn)
            entry["outPerSecond"] = .rounded(endpoint.rateOut)
            if endpoint.failed >= 0.005 { entry["failingPerSecond"] = .rounded(endpoint.failed) }
            if endpoint.rejected >= 0.005 { entry["rejectedPerSecond"] = .rounded(endpoint.rejected) }
            entry["bytesPerSecond"] = ["in": .rounded(endpoint.bytesIn, places: 0), "out": .rounded(endpoint.bytesOut, places: 0)]
        }
        entry["links"] = .array(endpoint.links.map(describe))
        return .object(entry)
    }

    /// One module's traffic with the boundary.
    static func describe(_ link: BoundaryLink) -> JSONValue {
        .object(linkEntry(link))
    }

    static func linkEntry(_ link: BoundaryLink) -> [String: JSONValue] {
        var entry: [String: JSONValue] = [
            "module": .string(link.module.description), "label": .string(link.moduleLabel), "place": .string(link.place),
            "direction": .string(link.direction == .inbound ? "in, to a Listen" : "out, from a Fetch or Send"), "observed": .bool(link.observed),
        ]
        if link.observed {
            entry["inPerSecond"] = .rounded(link.rateIn)
            entry["outPerSecond"] = .rounded(link.rateOut)
            if link.failed >= 0.005 { entry["failingPerSecond"] = .rounded(link.failed) }
            if link.rejected >= 0.005 { entry["rejectedPerSecond"] = .rounded(link.rejected) }
        }
        return entry
    }

    /// A pipeline the canvas shows only as a plate, or not at all, has only its totals followed (design, section 4):
    /// asks for its modules' counts for a moment, and waits for them, so what's described is current.
    static func freshen(_ pipeline: MeepPipeline, on host: MeepHost? = nil) async {
        // Its Listens, Fetches and Sends, whose places come only while their flows are shown or it's watched.
        var network: Set<String> = []
        for listen in host?.listens ?? [] where listen.pipeline == pipeline.name { network.insert(listen.module) }
        for send in host?.sends ?? [] where send.pipeline == pipeline.name { network.insert(send.module) }
        guard pipeline.detail < .modules || !network.isEmpty && pipeline.flowDetail < .close else { return }
        pipeline.watchers += 1
        defer { pipeline.watchers -= 1 }
        let placesBefore = Dictionary(uniqueKeysWithValues: network.map { ($0, pipeline.module($0)?.placesRead) })
        await waitForModuleCounts(pipeline)
        guard !network.isEmpty else { return }
        // Wait until each has been read twice since it was watched, for rates, or a few seconds at most: one with
        // nothing counted yet has no places to read.
        var readings: [String: Int] = [:]
        var last = placesBefore
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < deadline {
            for key in network {
                let read = pipeline.module(key)?.placesRead
                if read != nil, read != last[key] ?? nil {
                    readings[key, default: 0] += 1
                    last[key] = read
                }
            }
            let counted = network.filter { pipeline.module($0)?.places.isEmpty == false }
            if !counted.isEmpty, counted.allSatisfy({ readings[$0, default: 0] >= 2 }), readings.count >= counted.count { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Waits a moment for every module's counts to come again, and once more, for rates.
    static func waitForModuleCounts(_ pipeline: MeepPipeline) async {
        let before = pipeline.modules.map(\.lastRead)
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        while ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            let now = pipeline.modules.map(\.lastRead)
            if !now.isEmpty, now.count == before.count, zip(now, before).allSatisfy({ $0 != nil && $0 != $1 }) {
                // Two readings make a rate.
                try? await Task.sleep(for: .milliseconds(400))
                return
            }
        }
    }

    /// A pipeline's roll-up: what comes in, how busy it is, and its handling times, as Claude reads them.
    static func rollUp(_ pipeline: MeepPipeline) -> JSONValue {
        var entry: [String: JSONValue] = [
            "inPerSecond": .rounded(pipeline.intake, places: 1), "messagesPerSecond": .rounded(pipeline.throughput, places: 1),
            "coresHandling": .rounded(pipeline.load, places: 3),
        ]
        if pipeline.errorRate > 0 { entry["failingPerSecond"] = .rounded(pipeline.errorRate) }
        if pipeline.queued > 0 { entry["queued"] = .number(pipeline.queued) }
        let bandwidth = pipeline.bandwidth
        if bandwidth.received + bandwidth.sent > 0 {
            entry["bytesPerSecond"] = ["received": .rounded(bandwidth.received, places: 0), "sent": .rounded(bandwidth.sent, places: 0)]
        }
        let timing = pipeline.timing
        if let median = timing.quantile(0.5), let tail = timing.quantile(0.99) {
            entry["handlingSeconds"] = ["p50": .number(median), "p99": .number(tail), "messages": .number(timing.count)]
        }
        if let busiest = pipeline.modules.max(by: { $0.load < $1.load }), busiest.load > 0.001 {
            entry["busiest"] = ["address": .string(pipeline.address.module(busiest.key).description), "busy": .rounded(busiest.load, places: 3)]
        }
        return .object(entry)
    }

    static func counts(_ stats: ModuleStats, role: VerbRole?) -> JSONValue {
        var counts: [String: JSONValue] = [:]
        for (kind, value) in stats.byKind where value != 0 && kind != .heldBack {
            counts[kind.rawValue] = .number(value)
        }
        // Worked out, as Meep2 doesn't count it: what a filter took and neither passed on nor made errors of.
        if role == .filter, stats.heldBack > 0 { counts["heldBack"] = .number(stats.heldBack) }
        if stats.queued > 0 { counts["queuedNow"] = .number(stats.queued) }
        if stats.restarts > 0 { counts["restarts"] = .number(stats.restarts) }
        return .object(counts)
    }

    static func describe(_ stage: PipelineStage) -> JSONValue {
        let size = stage.currentViewSize
        let snapshot = stage.frame(at: ProcessInfo.processInfo.systemUptime, viewSize: size)
        let camera = snapshot.camera
        let screen = CGRect(origin: .zero, size: size)
        let pipeline = stage.pipeline
        func rect(_ r: CGRect) -> JSONValue {
            [.rounded(r.minX, places: 0), .rounded(r.minY, places: 0), .rounded(r.width, places: 0), .rounded(r.height, places: 0)]
        }
        let tiles: [JSONValue] = snapshot.tiles.map { tile in
            let shown = camera.viewRect(tile.frame, standing: tile.height, in: size)
            var entry: [String: JSONValue] = [
                "address": .string(pipeline.address.module(tile.id).description),
                "shape": .string(String(describing: tile.shape)),
                "frame": rect(shown),
                "onScreen": .bool(screen.intersects(shown)),
                "label": .array(snapshot.texts.filter { $0.tile == tile.id }.map { .string($0.string) }),
            ]
            if tile.isSelected { entry["selected"] = true }
            if tile.isHovered { entry["hovered"] = true }
            if let module = stage.module(tile.id) {
                if module.isNew { entry["notRunningYet"] = true }
                if module.isBeingEdited { entry["beingEdited"] = true }
            }
            if tile.flash > 0 { entry["flashingRed"] = true }
            let queued = snapshot.overParticles.filter { $0.owner == "\(tile.id).queued" }.count
            if queued > 0 { entry["queueDots"] = .number(queued) }
            for (flow, name) in [("held", "heldBackParticles"), ("dropped", "droppedParticles"), ("expired", "expiredParticles")] {
                let id = "\(tile.id).\(flow)"
                if snapshot.overStreams.contains(where: { $0.path.id == id }) {
                    entry[name] = "rate"
                } else if case let count = snapshot.overParticles.filter({ $0.owner == id }).count, count > 0 {
                    entry[name] = .number(count)
                }
            }
            return .object(entry)
        }
        let wires: [JSONValue] = snapshot.wires.map { wire in
            let box = wire.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            var entry: [String: JSONValue] = [
                "key": .string(wire.id), "kind": .string(String(describing: wire.kind)),
                "onScreen": .bool(screen.intersects(camera.viewRect(box, in: size))),
            ]
            let streams = snapshot.streams.filter { $0.path.id == wire.id }
            let singles = snapshot.particles.filter { $0.owner == wire.id }
            let error = snapshot.theme.colors.error
            let messageStream = streams.contains { $0.color != error }
            let errorStream = streams.contains { $0.color == error }
            let messages = singles.filter { $0.color != error }.count
            let errors = singles.filter { $0.color == error }.count
            entry["messages"] = messageStream ? "rate streaks" : (messages > 0 ? .string("\(messages) single messages") : "none now")
            if errorStream || errors > 0 { entry["errors"] = errorStream ? "rate streaks" : .string("\(errors) single errors") }
            if wire.isHovered { entry["hovered"] = true }
            return .object(entry)
        }
        var result: [String: JSONValue] = [
            "pipeline": .string(pipeline.address.description),
            "viewSize": [.rounded(size.width, places: 0), .rounded(size.height, places: 0)],
            "zoom": .rounded(camera.scale),
            "countsAreCurrent": .bool(stage.isCurrent),
            "tiles": .array(tiles), "wires": .array(wires),
            "particles": "Below 5 messages a second a wire shows single messages, one dot each; above that, streaks whose density follows the log of the rate.",
        ]
        if !stage.selection.isEmpty { result["selected"] = .array(stage.selection.sorted().map { .string(pipeline.address.module($0).description) }) }
        if let hovered = stage.hovered {
            switch hovered {
            case .tile(let key): result["hovered"] = .string(pipeline.address.module(key).description)
            case .wire(let key): result["hovered"] = .string("wire \(key)")
            }
        }
        return .object(result)
    }

    /// The zoom: its level, its focus, and each host and pipeline on screen with where it's drawn.
    static func describe(_ canvas: ContinuumStage) -> JSONValue {
        let size = canvas.currentViewSize
        let camera = canvas.currentCamera
        let screen = CGRect(origin: .zero, size: size)
        func rect(_ r: CGRect) -> JSONValue {
            [.rounded(r.minX, places: 0), .rounded(r.minY, places: 0), .rounded(r.width, places: 0), .rounded(r.height, places: 0)]
        }
        var hosts: [JSONValue] = []
        for host in canvas.continuum.hosts {
            guard let frame = canvas.frame(of: host.address) else { continue }
            let shown = camera.viewRect(frame, in: size)
            guard shown.intersects(screen) else { continue }
            let asNode = canvas.drawsNodes
            var entry: [String: JSONValue] = [
                "address": .string(host.address.description), "frame": rect(shown), "drawnAs": .string(asNode ? "node" : "plate"),
                "line": .string(HostSummary(host, in: canvas.group(of: host)).line),
            ]
            if !asNode {
                entry["pipelines"] = .array(host.pipelines.compactMap { pipeline in
                    guard let district = canvas.frame(of: pipeline.address) else { return nil }
                    let drawn = camera.viewRect(district, in: size)
                    guard drawn.intersects(screen) else { return nil }
                    return [
                        "address": .string(pipeline.address.description), "frame": rect(drawn),
                        "drawnAs": .string(canvas.showsTiles(pipeline) ? "tiles" : "district"),
                        "detailAskedFor": .string(String(describing: pipeline.detail)),
                        "line": .string(PipelineSummaryLine(pipeline, current: host.isReachable && pipeline.state.isLive, standing: canvas.standing(of: pipeline)).line),
                    ]
                })
            }
            hosts.append(.object(entry))
        }
        var result: [String: JSONValue] = [
            "level": .string(canvas.level.rawValue), "scale": .rounded(camera.scale, places: 3),
            "viewSize": [.rounded(size.width, places: 0), .rounded(size.height, places: 0)], "hostsOnScreen": .array(hosts),
        ]
        result["focus"] = canvas.focus.map { .string($0.description) } ?? .null
        if let hovered = canvas.hovered { result["hovered"] = .string(hovered.description) }
        // Flows drawn now: between pipelines, or added up between hosts drawn as nodes.
        var flows: [JSONValue] = []
        var seen: Set<String> = []
        for id in canvas.flowsOnScreen where !seen.contains(id) {
            seen.insert(id)
            if let pair = canvas.hostFlow(id) {
                flows.append([
                    "betweenHosts": .array([.string(pair.from), .string(pair.to)]), "flows": .number(pair.flows.count),
                    "messagesPerSecond": .rounded(pair.flows.reduce(0) { $0 + $1.rate }),
                    "observed": .bool(pair.flows.contains(where: \.observed)),
                ])
            } else if let flow = canvas.flowMap.flows.first(where: { $0.id == id }), case .object(var entry) = describe(flow) {
                entry["drawn"] = .string(flow.observed ? "solid, with particles" : "dashed")
                flows.append(.object(entry))
            }
        }
        if !flows.isEmpty { result["flowsOnScreen"] = .array(flows) }
        let lines = canvas.groupLinesOnScreen
        if !lines.isEmpty {
            result["groupLinesOnScreen"] = .array(lines.map { line in
                ["joins": .string(line.title), "says": .string(line.sentences),
                 "drawn": .string(!line.isGood ? "dashed, in red" : line.kind == .standby ? "dashed, in lilac" : "solid, in lilac")]
            })
        }
        let endpoints = canvas.endpointsOnScreen.filter { $0.frame.intersects(screen) }
        if !endpoints.isEmpty {
            result["boundaryOnScreen"] = .array(endpoints.compactMap { id, frame in
                guard let endpoint = canvas.flowMap.boundary.first(where: { $0.id == id }) else { return nil }
                var entry: [String: JSONValue] = [
                    "name": .string(endpoint.name), "kind": .string(endpoint.kind.rawValue), "frame": rect(frame),
                    "line": .string(ContinuumStage.ratesLine(endpoint)), "modules": .number(Set(endpoint.links.map(\.module)).count),
                ]
                if !endpoint.domain.isEmpty { entry["group"] = .string(endpoint.domain) }
                return .object(entry)
            })
        }
        return .object(result)
    }

    /// The text beside the canvas: its file, whether it's saved and loads, and its problems.
    static func describe(_ document: MeeplangDocument) -> JSONValue {
        var entry: [String: JSONValue] = [
            "file": .string(document.path),
            "unsavedChanges": .bool(document.isEdited),
            "status": .string(String(describing: document.status)),
            "lines": .number(document.lines.lineCount),
        ]
        if let answer = document.answer {
            entry["loads"] = .bool(answer.current)
            if !answer.current, let changed = answer.changed {
                entry["linesBeingMended"] = .string("\(changed.start.line + 1) to \(max(changed.start.line + 1, changed.end.line))")
            }
        }
        if !document.diagnostics.isEmpty { entry["problems"] = .array(document.problemLines.map { .string($0) }) }
        if document.isReadOnly { entry["readOnly"] = true }
        if let problem = document.baseProblem { entry["keysNote"] = .string(problem) }
        return .object(entry)
    }

    // MARK: Helpers

    /// The host, pipeline and module an address names. The host may be left out when only one host has a pipeline
    /// of that name; a module may be named by its key, name, label or number.
    static func resolve(_ argument: JSONValue?, in viewer: Viewer, needsPipeline: Bool) throws -> (MeepHost, MeepPipeline?, MeepModule?) {
        guard let text = argument?.string?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
            throw ToolError("Give an address, such as meep://local/orders.")
        }
        let continuum = viewer.continuum
        var address = MeepAddress(text.hasPrefix("meep://") ? text : "meep://" + text)
        if address.map({ continuum.host($0.host) == nil }) ?? true, !text.hasPrefix("meep://") {
            // Perhaps a pipeline's name, with or without a module, on whichever host has it.
            let parts = text.split(separator: "/").map(String.init)
            let hosts = continuum.hosts.filter { $0.pipeline(parts[0]) != nil }
            if hosts.count == 1, parts.count <= 2 {
                address = MeepAddress(host: hosts[0].name, pipeline: parts[0], module: parts.count > 1 ? parts[1] : nil)
            } else if hosts.count > 1 {
                throw ToolError("More than one host has a pipeline called \(parts[0]): \(hosts.map { $0.address.pipeline(parts[0]).description }.joined(separator: ", ")).")
            }
        }
        guard let address else { throw ToolError("\(text) isn't an address. Addresses look like meep://local/orders/m3.") }
        guard let host = continuum.host(address.host) else {
            throw ToolError("There's no host called \(address.host). The hosts are \(continuum.hosts.map(\.name).joined(separator: ", ")).")
        }
        guard let name = address.pipeline else {
            if needsPipeline { throw ToolError("\(address) is a host; give a pipeline's address.") }
            return (host, nil, nil)
        }
        guard let pipeline = host.pipeline(name) else {
            throw ToolError("\(host.title) has no pipeline called \(name). It has \(host.pipelines.map(\.name).joined(separator: ", ")).")
        }
        guard let moduleName = address.module else { return (host, pipeline, nil) }
        // Names aren't unique: the copies Distribute makes of a named module share its name.
        let named = pipeline.modules.filter { $0.name == moduleName || $0.label == moduleName }
        if pipeline.module(moduleName) == nil, named.count > 1 {
            throw ToolError("\(pipeline.address) has more than one module called \(moduleName): say which by key, one of \(named.map(\.key).joined(separator: ", ")).")
        }
        let module = pipeline.module(moduleName)
            ?? named.first
            ?? Int(moduleName.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).flatMap { number in pipeline.modules.first { $0.number == number } }
        guard let module else {
            throw ToolError("\(pipeline.address) has no module called \(moduleName). Its modules are \(pipeline.modules.map { "\($0.key) (\($0.label))" }.joined(separator: ", ")).")
        }
        return (host, pipeline, module)
    }

    struct Counts {
        var modules: [String: [CountKind: Int64]]
        var links: [String: (Int64, Int64)]

        @MainActor init(_ pipeline: MeepPipeline) {
            modules = Dictionary(uniqueKeysWithValues: pipeline.modules.map { ($0.key, $0.counts.byKind) })
            links = Dictionary(uniqueKeysWithValues: pipeline.links.map { ($0.key, ($0.carried, $0.errors)) })
        }
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

extension MeepHost {
    /// Its status in words, for tools.
    var statusDescription: String {
        switch status {
        case .connecting: "connecting"
        case .connected: "connected"
        case .unreachable(let reason): "can't be reached: \(reason)"
        case .refused(let reason): "refused Synesthesia: \(reason)"
        }
    }
}
