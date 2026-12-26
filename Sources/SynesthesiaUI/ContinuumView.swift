import ContinuumKit
import Credentials
import FlowKit
import MeepClient
import Stage
import SwiftUI
import Transport

/// What the app does to the list of hosts: adding one reached over SSH, TLS or another socket on this Mac, editing or
/// removing one, keeping a budget, and
/// choosing the credential each is shown. The platform supplies it, since it knows how to start tunnels and where to
/// keep hosts.
@MainActor
public protocol HostManaging: AnyObject {
    /// Adds a host on another machine, presenting `credential` if one is given.
    func addRemoteHost(title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?)
    /// Stops following a host added with ``addRemoteHost(title:reach:credential:budget:)``.
    func removeHost(_ host: MeepHost)
    /// What's kept for a host the person added, to edit it.
    func remote(for host: MeepHost) -> HostStore.Remote?
    /// Changes what a host the person added is called, how it's reached, its credential and its budget, keeping its
    /// name, so its addresses stay the same, and connects again.
    func updateHost(_ host: MeepHost, title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?)
    /// Whether any host is kept: none on the first run, when Add Host opens by itself.
    var hasHosts: Bool { get }
    /// Keeps a host's byte budget for next time.
    func budgetChanged(_ host: MeepHost)
    /// The credential Synesthesia presents to a host, if any.
    func credential(for host: MeepHost) -> CredentialChoice?
    /// Keeps the credential to present to a host, and for one reached over TLS how to reach it, and connects again
    /// with them.
    func setConnection(of host: MeepHost, credential: CredentialChoice?, https: HTTPSTarget?)
}

extension EnvironmentValues {
    @Entry public var hostManaging: HostManaging?
}

/// The Continuum: hosts and their pipelines on the left; on the right, one canvas that zooms continuously from the mesh
/// of hosts to one host's pipelines and into one pipeline (design, section 2), with what's above and below it following
/// the level: a pipeline's counts and probes, a host's pipelines, or the hosts.
public struct ContinuumView: View {
    @Bindable var workspace: Workspace
    @State private var addingHost = false
    @State private var editingHost: MeepHost?
    @State private var deletingHost: MeepHost?
    /// Whether Add Host opens on This Computer, as on the first run.
    @State private var startsOnThisComputer = false
    @State private var askedForFirstHost = false
    #if os(macOS)
    /// Daemons on this Mac that aren't shown yet, offered under the hosts.
    @State private var unfollowed: [LocalDaemonCheck] = []
    #endif
    @Environment(\.hostManaging) private var hostManaging
    @Environment(\.claude) private var claude
    private var continuum: Continuum { workspace.continuum }

    public init(workspace: Workspace) {
        self.workspace = workspace
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $workspace.selection) {
                ForEach(continuum.hosts) { host in
                    Section {
                        HostRow(host: host)
                            .tag(host.address)
                            .contextMenu {
                                if hostManaging != nil, host.kind != .simulated {
                                    Button("Edit \(host.title)…") { editingHost = host }
                                    if host.isAdded {
                                        Divider()
                                        Button("Delete \(host.title)…", role: .destructive) { deletingHost = host }
                                    }
                                }
                            }
                        ForEach(host.pipelines) { pipeline in
                            PipelineRow(pipeline: pipeline, host: host)
                                .tag(pipeline.address)
                                .padding(.leading, 12)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .safeAreaInset(edge: .bottom) {
                if hostManaging != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        #if os(macOS)
                        // Another's daemon, whether it's running or not; the person's own only once it's running, so
                        // deleting This Mac doesn't bring it back as a hint.
                        if let found = unfollowed.first(where: { !$0.daemon.isOwn || $0.socket != .notRunning }) {
                            Button { addingHost = true } label: {
                                Label("\(found.daemon.title) is on this Mac", systemImage: "sparkle.magnifyingglass")
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .buttonStyle(.borderless)
                            .help("A Meep daemon on this Mac that isn't shown here: \(found.summary) Click to add it.")
                        }
                        #endif
                        Button { addingHost = true } label: { Label("Add Host…", systemImage: "plus") }
                            .buttonStyle(.borderless)
                            .help("Follow another Meep daemon: on this Mac, on another machine through SSH, or over TLS")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
            #if os(macOS)
            .task(id: followedSockets) { await lookForDaemons() }
            #endif
        } detail: {
            ContinuumDetail(workspace: workspace)
                .inspector(isPresented: claude == nil ? .constant(false) : $workspace.showsClaude) {
                    if let claude {
                        ClaudeSidebar(chat: claude)
                            .inspectorColumnWidth(min: 300, ideal: 380, max: 680)
                    }
                }
                .toolbar {
                    if claude != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                workspace.showsClaude.toggle()
                            } label: {
                                Label("Claude", systemImage: "sparkles")
                            }
                            .help(workspace.showsClaude ? "Hide Claude" : "Ask Claude about what's on screen")
                        }
                    }
                }
                // A tool waiting for the person is shown, even if the sidebar was closed while Claude worked.
                .onChange(of: claude?.approval?.id) { _, waiting in
                    if waiting != nil { workspace.showsClaude = true }
                }
        }
        .sheet(isPresented: $addingHost, onDismiss: { startsOnThisComputer = false }) {
            if let hostManaging { addHostForm(manager: hostManaging) }
        }
        // With no hosts, as on the first run, Add Host opens by itself on This Computer, having looked for daemons here.
        .task {
            guard let hostManaging, !hostManaging.hasHosts, !askedForFirstHost else { return }
            askedForFirstHost = true
            #if os(macOS)
            await lookForDaemons()
            startsOnThisComputer = true
            #endif
            addingHost = true
        }
        .sheet(item: $editingHost) { host in
            if let hostManaging {
                // This Mac's own daemon has nothing to edit but its credential.
                if hostManaging.remote(for: host) != nil {
                    AddHostForm(manager: hostManaging, editing: host, followed: followedSockets)
                } else {
                    HostCredentialSheet(host: host, manager: hostManaging)
                }
            }
        }
        .confirmationDialog(
            "Delete \(deletingHost?.title ?? "the host")?",
            isPresented: Binding(get: { deletingHost != nil }, set: { if !$0 { deletingHost = nil } }),
            presenting: deletingHost
        ) { host in
            Button("Delete", role: .destructive) { hostManaging?.removeHost(host) }
        } message: { _ in
            Text("Synesthesia stops showing it, and forgets how it's reached and the credential it presents. The daemon and its pipelines aren't touched, and you can add it again.")
        }
        .environment(\.workspace, workspace)
    }

    /// The sockets of the daemons on this Mac already shown.
    private var followedSockets: Set<String> {
        Set(continuum.hosts.compactMap { host in
            if case .local(let path) = host.kind { path } else { nil }
        })
    }

    private func addHostForm(manager: HostManaging) -> AddHostForm {
        #if os(macOS)
        AddHostForm(manager: manager, followed: followedSockets, startsOnThisComputer: startsOnThisComputer, found: unfollowed)
        #else
        AddHostForm(manager: manager, followed: followedSockets)
        #endif
    }

    #if os(macOS)
    private func lookForDaemons() async {
        let followed = followedSockets
        unfollowed = await Task.detached {
            LocalDaemons.find().filter { !followed.contains($0.socketPath) }.map { LocalDaemonCheck.of($0) }
        }.value
    }
    #endif
}

struct HostRow: View {
    let host: MeepHost

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(status: host.status)
            Text(host.title).fontWeight(.semibold)
            if host.isReachable, let group = host.daemonGroup, group.leader?.host == host.name {
                Image(systemName: "crown").font(.caption).foregroundStyle(.secondary)
                    .help("Leads its group of \(group.members.count), so it runs the group's standby pipelines")
            }
            if case .remote = host.kind {
                Image(systemName: "network").font(.caption).foregroundStyle(.secondary).help("Reached through SSH")
            } else if case .https = host.kind {
                Image(systemName: "lock.shield").font(.caption).foregroundStyle(.secondary).help("Reached over TLS")
            }
            Spacer()
            if host.status == .connected {
                Text(Format.rate(host.throughput)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .help(host.statusText)
    }
}

struct PipelineRow: View {
    let pipeline: MeepPipeline
    let host: MeepHost

    var body: some View {
        // Whether its host can be reached, so what's shown is current.
        let current = host.isReachable
        HStack(spacing: 6) {
            Image(systemName: pipeline.state.symbol)
                .foregroundStyle(current ? pipeline.state.tint : .secondary)
                .help(current ? pipeline.stateHelp(on: host) : "\(pipeline.state.rawValue) when last seen")
            Text(pipeline.name)
                .foregroundStyle(current ? .primary : .secondary)
            Spacer()
            if current, pipeline.state.isLive {
                Text(Format.rate(pipeline.throughput)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

struct StatusDot: View {
    let status: MeepHost.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }

    private var color: Color {
        switch status {
        case .connecting: .yellow
        case .connected: .green
        case .unreachable: .gray
        case .refused: .red
        }
    }
}

/// The right side: a header and a dock for what's selected, round the one canvas.
struct ContinuumDetail: View {
    @Bindable var workspace: Workspace
    @AppStorage("textPaneWidth") private var textWidth = ContinuumDetail.usualTextWidth

    static let usualTextWidth = 440.0
    static let minimumCanvasWidth = 320.0
    static let minimumTextWidth = 260.0

    private var continuum: Continuum { workspace.continuum }
    private var pipeline: MeepPipeline? { workspace.selection.flatMap { continuum.pipeline(at: $0) } }
    private var host: MeepHost? { workspace.selection.flatMap { continuum.host($0.host) } }

    var body: some View {
        let pipeline = pipeline
        let host = host
        let editor = pipeline.map { workspace.editor(for: $0, host: host) }
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let pipeline, let editor {
                    PipelineHeader(pipeline: pipeline, host: host, stage: editor.stage)
                } else if let host {
                    HostHeader(host: host)
                } else {
                    MeshHeader(continuum: continuum, canvas: workspace.canvas)
                }
            }
            .padding([.horizontal, .top])
            .padding(.bottom, 10)
            #if os(macOS)
            VSplitView {
                canvasAndText(pipeline: pipeline, host: host, editor: editor)
                    .frame(minHeight: 240, idealHeight: 480, maxHeight: .infinity)
                dock(pipeline: pipeline, host: host, editor: editor)
                    .frame(minHeight: 90, idealHeight: 200, maxHeight: .infinity)
            }
            #else
            canvasAndText(pipeline: pipeline, host: host, editor: editor)
            #endif
        }
        .background {
            // What a pipeline in focus needs while it is: its probes running, the text's requests followed.
            if let pipeline, let editor {
                PipelineFocus(pipeline: pipeline, host: host, stage: editor.stage, editor: editor).id(pipeline.id)
            }
        }
        .environment(\.pipelineEditor, editor)
    }

    /// The canvas, with the text beside it when a pipeline's is showing: levels 1 and 2 open beside level 3 rather than
    /// replacing it (design, section 2).
    private func canvasAndText(pipeline: MeepPipeline?, host: MeepHost?, editor: PipelineEditor?) -> some View {
        GeometryReader { geometry in
            let widest = max(Self.minimumTextWidth, geometry.size.width - Self.minimumCanvasWidth)
            HStack(spacing: 0) {
                ContinuumCanvas(views: workspace.views, canvas: workspace.canvas)
                    .frame(minWidth: Self.minimumCanvasWidth)
                if workspace.showsText, let pipeline, let editor {
                    PaneEdge(width: $textWidth, range: Self.minimumTextWidth...widest, usual: Self.usualTextWidth)
                    TextPane(pipeline: pipeline, host: host, stage: editor.stage)
                        .frame(width: min(max(textWidth, Self.minimumTextWidth), widest))
                        .id(pipeline.id)
                }
            }
        }
    }

    /// Under the canvas: a pipeline's modules or probes, a host's pipelines, or the hosts.
    @ViewBuilder private func dock(pipeline: MeepPipeline?, host: MeepHost?, editor: PipelineEditor?) -> some View {
        if let pipeline, let editor {
            PipelineDock(pipeline: pipeline, host: host, editor: editor)
                .id(pipeline.id)
        } else if let host {
            HostDock(host: host, canvas: workspace.canvas, selection: $workspace.selection)
        } else {
            MeshDock(continuum: continuum, canvas: workspace.canvas, selection: $workspace.selection)
        }
    }
}

/// Keeps what a pipeline in focus needs: its saved probes opened and running while it's in focus, the canvas's asks to
/// open the text followed, and the workspace told which stage is in focus.
private struct PipelineFocus: View {
    let pipeline: MeepPipeline
    let host: MeepHost?
    let stage: PipelineStage
    let editor: PipelineEditor
    @Environment(\.workspace) private var workspace
    @State private var previousProbes: Int?

    var body: some View {
        Color.clear
            .onAppear {
                guard let workspace else { return }
                workspace.showing(stage)
                if let host { workspace.openSavedProbes(for: pipeline, host: host) }
                workspace.setProbesRunning(true, for: pipeline)
                stage.probes = workspace.probes(for: pipeline)
            }
            .onDisappear {
                workspace?.setProbesRunning(false, for: pipeline)
                workspace?.hidden(stage)
            }
            .onChange(of: stage.textRequest) { _, request in
                if let request { workspace?.showText(of: pipeline, at: request.key) }
            }
            .onChange(of: stage.codeRequest) { _, request in
                if let key = request?.key { workspace?.showCode(of: pipeline, host: host, at: key) }
            }
            .onChange(of: workspace?.probes(for: pipeline).map(\.id) ?? []) { _, _ in
                stage.probes = workspace?.probes(for: pipeline) ?? []
                if !stage.probes.isEmpty, stage.probes.count > (previousProbes ?? 0) { editor.dockTab = .probes }
                previousProbes = stage.probes.count
            }
            .onChange(of: stage.openedMessage) { _, opened in if opened != nil { editor.dockTab = .probes } }
            .sheet(item: Binding(get: { editor.pendingModule }, set: { editor.pendingModule = $0 })) { pending in
                NewModuleForm(pending: pending, editor: editor)
            }
    }
}

/// Where you are, and the whole mesh's roll-up.
struct MeshHeader: View {
    let continuum: Continuum
    let canvas: ContinuumStage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Breadcrumb(parts: canvas.level == .boundary ? ["Continuum", "Boundary"] : ["Continuum"])
            HStack(spacing: 16) {
                let reachable = continuum.hosts.filter(\.isReachable)
                Text("\(continuum.hosts.count) host\(continuum.hosts.count == 1 ? "" : "s"), \(reachable.count) reachable")
                Text("\(continuum.hosts.reduce(0) { $0 + $1.pipelines.count }) pipelines").foregroundStyle(.secondary)
                Text("\(Format.rate(continuum.hosts.reduce(0) { $0 + $1.intake })) messages/s in").monospacedDigit().foregroundStyle(.secondary)
                    .help("Messages a second coming into every pipeline on every host from their sources")
                Text("\(Format.cores(continuum.hosts.reduce(0) { $0 + $1.load })) cores handling").monospacedDigit().foregroundStyle(.secondary)
                    .help("Processor cores the pipelines on every host keep busy handling messages")
                ForEach(canvas.groups) { group in
                    Text(group.summary).foregroundStyle(.secondary).help(group.memberLines)
                }
                let map = canvas.flowMap
                if !map.flows.isEmpty {
                    let seen = map.flows.filter(\.observed).count
                    Text("\(map.flows.count) flow\(map.flows.count == 1 ? "" : "s"), \(seen) seen").foregroundStyle(.secondary)
                        .help("Flows between pipelines: seen ones are drawn solid, those only declared by a Fetch's or Send's address dashed")
                }
                if !map.boundary.isEmpty {
                    Text("\(map.boundary.count) outside").foregroundStyle(.secondary)
                        .help("Endpoints outside Meep that the pipelines talk to, drawn round the edge of the mesh")
                }
                Spacer()
                Text("Zoom into a host or a pipeline, or choose one on the left.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Where you are, and a host's identity, roll-up and budget.
struct HostHeader: View {
    let host: MeepHost
    @Environment(\.hostManaging) private var hostManaging

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Breadcrumb(parts: ["Continuum", host.title])
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    StatusDot(status: host.status)
                    if case .refused = host.status {
                        Text(host.statusText).foregroundStyle(.red).lineLimit(2).help(host.statusText)
                    } else {
                        Text(host.statusText).foregroundStyle(.secondary).lineLimit(2).help(host.statusText)
                    }
                }
                HostAccess(host: host)
                Text(host.kind.summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(host.route.map { "\(host.kind.summary): \($0)" } ?? host.kind.summary)
                if let route = host.route, route.contains("relayed") {
                    Image(systemName: "arrow.triangle.swap").foregroundStyle(.secondary).help(route)
                }
                Spacer()
                BudgetField(host: host) { hostManaging?.budgetChanged(host) }
            }
            HStack(spacing: 16) {
                if let identity = host.identity {
                    Text(identity.names.first ?? identity.id).help("The daemon's ID: \(identity.id)\nNames: \(identity.names.joined(separator: ", "))\nAddresses: \(identity.addresses.joined(separator: ", "))")
                }
                if host.isReachable {
                    if let group = host.daemonGroup, let place = host.place(in: group) {
                        Text(place.prefix(1).uppercased() + place.dropFirst())
                            .foregroundStyle(group.leader == nil || group.member(onHost: host.name)?.contact?.isGood == false ? .orange : .secondary)
                            .help(group.memberLines)
                    } else if let problem = host.group?.problem {
                        Text("Its group has stopped here").foregroundStyle(.orange).help(problem)
                    }
                    Text("\(Format.rate(host.intake)) messages/s in").monospacedDigit()
                        .help("Messages a second coming into its pipelines from their sources")
                    if let headroom = host.headroom {
                        HeadroomMeter(headroom: headroom)
                    } else if host.load > 0 {
                        Text("\(Format.cores(host.load)) cores handling").monospacedDigit()
                    }
                    if let median = host.timing.quantile(0.5), let tail = host.timing.quantile(0.99) {
                        Text("handling p50 \(StageFormat.duration(median)), p99 \(StageFormat.duration(tail))").monospacedDigit()
                            .help("Handling times over every module whose times have come, since their pipelines started")
                    }
                    if let offset = host.clockOffset, abs(offset) >= 0.05 {
                        Text("clock \(String(format: "%+.2f", offset)) s").monospacedDigit().foregroundStyle(abs(offset) > 2 ? .orange : .secondary)
                            .help("How far its clock is ahead of this Mac's, from when its updates arrive")
                    }
                }
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

/// A host's processor cores: the share its pipelines and daemon use, and what's spare.
struct HeadroomMeter: View {
    let headroom: Headroom

    var body: some View {
        HStack(spacing: 6) {
            ProgressView(value: 1 - headroom.spare)
                .progressViewStyle(.linear)
                .frame(width: 70)
                .tint(headroom.spare < 0.2 ? .red : headroom.spare < 0.5 ? .orange : .green)
            Text("\(Int((headroom.spare * 100).rounded()))% of \(headroom.cores) cores spare").monospacedDigit()
        }
        .help(help)
    }

    private var help: String {
        var lines = ["Its pipelines keep \(Format.cores(headroom.pipelines)) cores busy handling messages."]
        if let daemon = headroom.daemon { lines.append("The daemon uses \(Format.cores(daemon)) cores in all.") }
        if let load = headroom.machineLoad { lines.append("The machine's load over the last minute is \(String(format: "%.1f", load)), which counts other programs.") }
        return lines.joined(separator: "\n")
    }
}

/// A host's byte budget, and what its connection carries against it.
struct BudgetField: View {
    @Bindable var host: MeepHost
    let changed: () -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: 6) {
            if host.traffic.subscribed {
                ProgressView(value: min(host.traffic.bandwidth / max(host.budget ?? .infinity, 1), 1))
                    .progressViewStyle(.linear)
                    .frame(width: 60)
                    .tint(held ? .orange : .accentColor)
                Text("\(StageFormat.bytes(host.traffic.bandwidth))/s of").monospacedDigit().foregroundStyle(.secondary)
            }
            TextField("No limit", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 60, idealWidth: 70, maxWidth: 110)
                .fixedSize()
                .multilineTextAlignment(.trailing)
                .onSubmit(apply)
            Text("KB/s").foregroundStyle(.secondary)
        }
        .font(.callout)
        .help(help)
        .onAppear { text = host.budget.map { Self.kilobytes($0) } ?? "" }
        .onChange(of: host.budget) { _, budget in text = budget.map { Self.kilobytes($0) } ?? "" }
    }

    private var held: Bool { host.traffic.slowdown > 1 }

    private func apply() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            host.budget = nil
        } else if let value = Double(trimmed), value > 0 {
            host.budget = value * 1000
        }
        text = host.budget.map { Self.kilobytes($0) } ?? ""
        changed()
    }

    static func kilobytes(_ bytes: Double) -> String {
        let value = bytes / 1000
        return value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private var help: String {
        guard host.traffic.subscribed else {
            return "The byte budget for this host's connection. This daemon is older than Meep2 0c83a49, so it can't be kept to: its counts come as stats streams."
        }
        var text = "The byte budget for this host's connection: the most it may carry a second. Synesthesia asks only for what's on screen, and slows everything down together to stay under it."
        if held { text += String(format: "\nNow asking for things %.1f times less often than usual, to stay under it.", host.traffic.slowdown) }
        if host.traffic.gaps > 0 { text += "\n\(host.traffic.gaps) updates went missing and were asked for again." }
        if let problem = host.traffic.problem { text += "\nThe host refused the last change: \(problem)" }
        return text
    }
}

/// A pipeline's header: where you are, its state, its roll-up and its file.
struct PipelineHeader: View {
    let pipeline: MeepPipeline
    let host: MeepHost?
    let stage: PipelineStage
    @Environment(\.workspace) private var workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Breadcrumb(parts: ["Continuum", host?.title ?? pipeline.host, pipeline.name] + codeParts)
            if let host, !host.isReachable {
                Label(host.status.isRefusal
                      ? "\(host.title) refused Synesthesia's credential, so these are the counts from when it last let it in. \(host.statusText)"
                      : "\(host.title) can't be reached, so these are the counts from when it last could. \(host.statusText)",
                      systemImage: host.status.isRefusal ? "lock.trianglebadge.exclamationmark" : "wifi.exclamationmark")
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 16) {
                Label(pipeline.state.rawValue, systemImage: pipeline.state.symbol).foregroundStyle(pipeline.state.tint)
                    .help(pipeline.stateHelp(on: host))
                if let started = pipeline.started {
                    Text("Started \(started.formatted(date: .abbreviated, time: .standard))").foregroundStyle(.secondary)
                }
                if pipeline.restarts > 0 {
                    Text("Restarted \(pipeline.restarts)×").foregroundStyle(.orange)
                }
                if host?.isReachable == true, let standing = host?.standing(of: pipeline.name) {
                    Text(standing.short.prefix(1).uppercased() + standing.short.dropFirst())
                        .foregroundStyle(standing.isTroubled ? .orange : .secondary).lineLimit(2).help(standing.sentences)
                } else if let reason = pipeline.reason {
                    Text(reason).foregroundStyle(.secondary).lineLimit(2).help(reason)
                }
                if host?.isReachable == true, pipeline.state.isLive {
                    Text(PipelineSummaryLine(pipeline, current: true, standing: nil).line).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).help("Messages a second in from its sources, its busiest module, failures, messages waiting and its median handling time")
                }
                Spacer()
                Text(pipeline.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    .help(pipeline.path).textSelection(.enabled)
                if let workspace {
                    Toggle(isOn: Binding(get: { workspace.showsText }, set: { workspace.showsText = $0 })) {
                        Label("Meeplang", systemImage: "doc.text")
                    }
                    .toggleStyle(.button)
                    .help("Show the pipeline's Meeplang beside the canvas (⌥⌘T). Zooming in past the closest zoom over a tile, or double-clicking it, opens it at that module.")
                }
            }
        }
    }
}

extension PipelineHeader {
    /// With the C# showing, where it is below the pipeline: Fetch › Fetch.HTTP (design, section 2).
    var codeParts: [String] {
        guard let code = workspace?.code, code.pipelineID == pipeline.id else { return [] }
        let module = code.subject.key == nil ? [] : [code.subject.label]
        return module + [code.shownCode?.name ?? code.subject.verb]
    }
}

/// Under a pipeline: its modules' counts, what they've saved, or its probes' messages.
struct PipelineDock: View {
    let pipeline: MeepPipeline
    let host: MeepHost?
    @Bindable var editor: PipelineEditor
    @Environment(\.workspace) private var workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Show", selection: $editor.dockTab) {
                    Text("Modules").tag(PipelineEditor.DockTab.modules)
                    if host != nil { Text("State").tag(PipelineEditor.DockTab.state) }
                    Text(probeCount == 0 ? "Probes" : "Probes (\(probeCount))").tag(PipelineEditor.DockTab.probes)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            switch editor.dockTab {
            case .probes:
                ProbeDock(probes: workspace?.probes(for: pipeline) ?? [], stage: editor.stage)
            case .state where host != nil:
                if let host { StateDock(pipeline: pipeline, host: host, stage: editor.stage) }
            case .modules, .state:
                ModuleTable(modules: pipeline.modules, current: host?.isReachable ?? false)
            }
        }
        // The tabs stay at the top whichever is showing, though the probes' view may not fill the height.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: Binding(
            get: { workspace?.injection.flatMap { $0.pipeline == pipeline.id ? $0 : nil } },
            set: { if $0 == nil, let request = workspace?.injection { workspace?.finishInjection(request, .notSent) } }
        )) { request in
            InjectComposer(request: request, pipeline: pipeline, host: host, stage: editor.stage)
        }
    }

    private var probeCount: Int { workspace?.probes(for: pipeline).count ?? 0 }
}

/// A host's pipelines, with their roll-ups.
struct HostPipelinesTable: View {
    let host: MeepHost
    @Binding var selection: MeepAddress?

    var body: some View {
        Table(host.pipelines) {
            TableColumn("Pipeline") { pipeline in
                Button(pipeline.name) { selection = pipeline.address }
                    .buttonStyle(.link)
            }
            TableColumn("State") { pipeline in
                Label(pipeline.state.rawValue, systemImage: pipeline.state.symbol)
                    .foregroundStyle(host.isReachable ? pipeline.state.tint : .secondary)
                    .help(pipeline.stateHelp(on: host))
            }
            TableColumn("In/s") { pipeline in Rate(value: host.isReachable ? pipeline.intake : nil) }
                .width(min: 50, ideal: 64)
            TableColumn("Messages/s") { pipeline in Rate(value: host.isReachable ? pipeline.throughput : nil) }
                .width(min: 60, ideal: 80)
            TableColumn("Cores") { pipeline in
                Text(host.isReachable ? Format.cores(pipeline.load) : "—").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .help("Processor cores it keeps busy handling messages")
            }
            .width(min: 44, ideal: 54)
            TableColumn("Failing/s") { pipeline in Rate(value: host.isReachable ? pipeline.errorRate : nil) }
                .width(min: 50, ideal: 64)
            TableColumn("p50") { pipeline in
                Text(pipeline.timing.quantile(0.5).map(StageFormat.duration) ?? "—").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                    .help("Its median handling time, when its modules' times have come: they do while it's shown in detail")
            }
            .width(min: 50, ideal: 64)
            TableColumn("Restarts") { pipeline in
                Text("\(pipeline.restarts)").monospacedDigit()
            }
            .width(min: 40, ideal: 56)
            TableColumn("File") { pipeline in
                Text(pipeline.path).foregroundStyle(.secondary).help(pipeline.path)
            }
        }
    }
}

/// Every host, with its roll-up, budget and how it's reached.
struct HostsTable: View {
    let continuum: Continuum
    @Binding var selection: MeepAddress?

    var body: some View {
        Table(continuum.hosts) {
            TableColumn("Host") { host in
                HStack(spacing: 6) {
                    StatusDot(status: host.status)
                    Button(host.title) { selection = host.address }.buttonStyle(.link)
                }
                .help(host.statusText)
            }
            .width(min: 100, ideal: 140)
            TableColumn("Reached by") { host in
                Text(host.kind.summary).foregroundStyle(.secondary).help(host.kind.summary)
            }
            .width(min: 100, ideal: 160)
            TableColumn("Group") { host in
                let group = host.daemonGroup
                Text(host.place(in: group) ?? "—").foregroundStyle(.secondary).help(group?.memberLines ?? "It isn't in a group of daemons")
            }
            .width(min: 60, ideal: 100)
            TableColumn("Meep") { host in
                Text(host.info?.build?.description ?? "—").monospacedDigit().foregroundStyle(.secondary)
                    .help((host.info?.build).map { "Meep \($0.inFull). Hosts with different versions, or the same one at different commits, run different builds." }
                        ?? "The version of Meep it runs, which it hasn't said")
            }
            .width(min: 50, ideal: 60)
            TableColumn("Pipelines") { host in Text("\(host.pipelines.count)").monospacedDigit() }
                .width(min: 50, ideal: 64)
            TableColumn("In/s") { host in Rate(value: host.isReachable ? host.intake : nil) }
                .width(min: 50, ideal: 64)
            TableColumn("Cores spare") { host in
                Text(host.headroom.map { "\(Int(($0.spare * 100).rounded()))% of \($0.cores)" } ?? "—").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Carrying") { host in
                Text(host.traffic.subscribed ? "\(StageFormat.bytes(host.traffic.bandwidth))/s" : "—").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help("Bytes a second its connection carries")
            }
            .width(min: 60, ideal: 80)
            TableColumn("Budget") { host in
                Text(host.budget.map { "\(StageFormat.bytes($0))/s" } ?? "none").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(host.traffic.slowdown > 1 ? .orange : .primary)
                    .help(host.traffic.slowdown > 1 ? String(format: "Asking for things %.1f times less often than usual, to stay under it", host.traffic.slowdown) : "Within it")
            }
            .width(min: 60, ideal: 80)
            TableColumn("Clock") { host in
                Text(host.clockOffset.map { abs($0) < 0.005 ? "0.00 s" : String(format: "%+.2f s", $0) } ?? "—").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help("How far its clock is ahead of this Mac's")
            }
            .width(min: 50, ideal: 64)
        }
    }
}

package struct ModuleTable: View {
    let modules: [MeepModule]
    /// Whether the counts are current; rates are only shown while they are.
    let current: Bool

    package init(modules: [MeepModule], current: Bool) {
        self.modules = modules
        self.current = current
    }

    package var body: some View {
        Table(modules) {
            TableColumn("Module") { module in
                HStack(spacing: 6) {
                    Image(systemName: module.role.symbol)
                        .frame(width: 16)
                        .foregroundStyle(.tint)
                        .help(module.role.map { "\($0.rawValue.capitalized): \($0.meaning.lowercased())" } ?? "role not known yet")
                    Text(module.label)
                    if let needs = module.permissions, !needs.isEmpty {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            .help("Gated: needs \(needs.joined(separator: ", "))")
                    }
                }
                .help(module.inflections.isEmpty ? module.verb : "\(module.verb): \(module.inflections.joined(separator: ", "))")
            }
            .width(min: 140, ideal: 180)
            TableColumn("In/s") { module in Rate(value: current ? module.rates[.received] : nil) }
                .width(min: 50, ideal: 60)
            TableColumn("Out/s") { module in Rate(value: current ? module.rates[.emitted] : nil) }
                .width(min: 50, ideal: 60)
            TableColumn("Busy") { module in
                Text(current && module.role != .source ? "\(Int((module.load * 100).rounded()))%" : "—").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(module.load > 0.8 ? .red : module.load > 0.5 ? .orange : .primary)
                    .help("How busy it is: its handling time a second. Near 100% it's the bottleneck, and its queue will grow.")
            }
            .width(min: 40, ideal: 50)
            TableColumn("p50") { module in
                Text(module.timing?.quantile(0.5).map(StageFormat.duration) ?? "—").monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(module.timing.flatMap { timing in timing.quantile(0.99).map { "Median handling time; p99 \(StageFormat.duration($0)), over \(timing.count.formatted()) messages" } } ?? "Its handling time, once it comes")
            }
            .width(min: 50, ideal: 60)
            Group {
                TableColumn("Received") { (module: MeepModule) in Count(value: module.counts.received) }
                    .width(min: 50, ideal: 72)
                TableColumn("Emitted") { (module: MeepModule) in Count(value: module.counts.emitted) }
                    .width(min: 50, ideal: 72)
                TableColumn("Filtered") { (module: MeepModule) in Count(value: module.counts.filtered) }
                    .width(min: 50, ideal: 72)
                TableColumn("Failed") { (module: MeepModule) in Count(value: module.counts.failed, alert: true) }
                    .width(min: 50, ideal: 72)
                TableColumn("Dropped") { (module: MeepModule) in Count(value: module.counts.dropped, alert: true) }
                    .width(min: 50, ideal: 72)
                TableColumn("Denied") { (module: MeepModule) in
                    Count(value: module.counts.denied, alert: true)
                        .help(module.counts.denied > 0 ? "Refused at its gate for want of \((module.permissions ?? []).joined(separator: ", ")); add a probe to read each refusal's reasons" : "Refused at its gate: none")
                }
                    .width(min: 50, ideal: 72)
                TableColumn("Queued") { (module: MeepModule) in Count(value: module.counts.queued) }
                    .width(min: 50, ideal: 72)
            }
        }
    }
}

struct Rate: View {
    /// The rate, or nil when it isn't known now.
    let value: Double?

    var body: some View {
        Text(value.map(Format.rate) ?? "—").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct Count: View {
    let value: Int64
    var alert = false

    var body: some View {
        Text(value.formatted())
            .monospacedDigit()
            .foregroundStyle(alert && value > 0 ? .red : .primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Where you are: Continuum › local › ticker.
struct Breadcrumb: View {
    let parts: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                Text(part).foregroundStyle(index == parts.count - 1 ? .primary : .secondary)
            }
        }
        .font(.headline)
    }
}

enum Format {
    /// How long ago something was, in the largest unit that says it: 4 s ago, 12 min ago, then the date.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        return switch seconds {
        case ..<1.5: "just now"
        case ..<60: "\(Int(seconds)) s ago"
        case ..<3600: "\(Int(seconds / 60)) min ago"
        case ..<86_400: "\(Int(seconds / 3600)) h ago"
        default: date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    /// Processor cores, to two places when there are few.
    static func cores(_ value: Double) -> String {
        value < 0.1 ? value.formatted(.number.precision(.fractionLength(2))) : value.formatted(.number.precision(.fractionLength(1)))
    }

    /// A rate per second: one decimal place below 10, whole numbers above, thousands as k.
    static func rate(_ value: Double) -> String {
        switch value {
        case ..<0.05: "0"
        case ..<10: value.formatted(.number.precision(.fractionLength(1)))
        case ..<10_000: value.formatted(.number.precision(.fractionLength(0)))
        default: (value / 1000).formatted(.number.precision(.fractionLength(1))) + "k"
        }
    }
}

extension MeepHost {
    var statusText: String {
        switch status {
        case .connecting: "Connecting…"
        case .connected: info.map { "Connected to Meep \($0.version)" } ?? "Connected"
        case .unreachable(let reason): reason
        case .refused(let reason): reason
        }
    }

    /// Whether the person added it, so it can be deleted: anything but the simulated host, which View › Show
    /// Simulated Host turns off.
    var isAdded: Bool { kind != .simulated }
}

extension MeepPipeline {
    /// Its state in a sentence, with where its group's other copies are, or else what the daemon says of it. A reason isn't
    /// always a problem: a merged pipeline's says whom it merges with, and one on standby whom it follows.
    func stateHelp(on host: MeepHost?) -> String {
        if host?.isReachable == true, let standing = host?.standing(of: name) {
            return state == .standby ? standing.sentences : "\(state.rawValue.capitalized)\n\(standing.sentences)"
        }
        let meaning = state == .standby
            ? "On standby: another member of its group runs it, and this host is ready to take over. Its counts stay at 0 here."
            : state.rawValue.capitalized
        return [meaning, reason].compactMap { $0 }.joined(separator: "\n")
    }
}

extension DaemonGroup {
    /// The group in a few words: `Group of 3, Ash leads`.
    var summary: String {
        "Group of \(members.count), " + (leader.map { "\($0.label) leads" } ?? "choosing a leader")
    }

    /// Each member on a line, with what it is and how it's in touch.
    var memberLines: String {
        members.map { "\($0.label)\($0.host == nil ? " (\($0.place), not followed here)" : ""): \($0.words)" }.joined(separator: "\n")
    }
}

extension PipelineState {
    var symbol: String {
        switch self {
        case .starting: "hourglass"
        case .running: "play.circle.fill"
        case .restarting: "arrow.clockwise.circle"
        case .stopping: "stop.circle"
        case .finished: "checkmark.circle"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "stop.circle.fill"
        case .standby: "moon.circle"
        case .unknown: "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .running: .green
        case .restarting, .stopping, .starting: .orange
        case .failed: .red
        default: .secondary
        }
    }
}

extension Optional where Wrapped == VerbRole {
    /// The shape the canvas will draw for the role, as an SF Symbol.
    var symbol: String {
        switch self {
        case .source: "circle"
        case .inlet: "arrowtriangle.left"
        case .filter: "arrowtriangle.down"
        case .outlet: "arrowtriangle.right"
        case .tap: "arrow.turn.down.right"
        case .router: "arrow.triangle.branch"
        case .step: "rectangle"
        case nil: "square.dashed"
        }
    }
}
