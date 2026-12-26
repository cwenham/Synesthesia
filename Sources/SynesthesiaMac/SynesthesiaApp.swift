import AppKit
import Assistant
import CodeEditing
import Credentials
import ContinuumKit
import LanguageClient
import MeepClient
import Observation
import Simulation
import Stage
import SwiftUI
import SynesthesiaUI
import Transport

@main
struct SynesthesiaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel.shared
    @AppStorage("showsSimulatedHost") private var showsSimulatedHost = true
    @AppStorage("showsText") private var showsText = false
    @AppStorage("showsClaude") private var showsClaude = false
    @AppStorage(SettingsTab.key) private var settingsTab = SettingsTab.canvas.rawValue
    @AppStorage(CanvasLook.starfieldKey) private var showsStarfield = true
    @AppStorage("viewStyle") private var viewStyle = ViewStyle.flat
    @AppStorage("cityTilt") private var cityTilt = ViewTilt.withZoom

    init() {
        // Writing to a tunnel or language server that has ended fails rather than ending the app.
        signal(SIGPIPE, SIG_IGN)
        // Hosts are followed and MCP is served from launch, whether or not the window is open: synesthesia-mcp may
        // start the app in the background.
        AppModel.shared.start()
        AppModel.shared.showSimulatedHost(UserDefaults.standard.object(forKey: "showsSimulatedHost") as? Bool ?? true)
        AppModel.shared.workspace.showsText = UserDefaults.standard.bool(forKey: "showsText")
        AppModel.shared.workspace.showsClaude = UserDefaults.standard.bool(forKey: "showsClaude")
        let views = AppModel.shared.workspace.views
        views.tilt = UserDefaults.standard.string(forKey: "cityTilt").flatMap(ViewTilt.init) ?? .withZoom
        views.style = UserDefaults.standard.string(forKey: "viewStyle").flatMap(ViewStyle.init) ?? .flat
        // The canvas's look, with the person's settings, and still stars and no swooping when the system asks for less motion.
        Self.followReducedMotion()
        CanvasLook.start()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.followReducedMotion() }
        }
    }

    private static func followReducedMotion() {
        let reduces = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CanvasLook.reducesMotion = reduces
        AppModel.shared.workspace.views.reducesMotion = reduces
    }

    var body: some Scene {
        // One window, whose selection the MCP server's tools can change.
        Window("Synesthesia", id: "main") {
            ContinuumView(workspace: model.workspace)
                .environment(\.canvasSurface, MacCanvas.provider)
                .environment(\.codeTextSurface, MacCodeText.provider)
                .environment(\.sourceTextSurface, MacSourceText.provider)
                .environment(\.codeEditors, MacEditors.provider)
                .environment(\.hostManaging, model)
                .environment(\.claude, model.claude)
                .frame(minWidth: 760, minHeight: 520)
                .onChange(of: showsSimulatedHost) { _, shows in model.showSimulatedHost(shows) }
                .onChange(of: model.workspace.showsText) { _, shows in showsText = shows }
                .onChange(of: model.workspace.showsClaude) { _, shows in showsClaude = shows }
                .onChange(of: model.workspace.views.style) { _, style in viewStyle = style }
                .onChange(of: model.workspace.views.tilt) { _, tilt in cityTilt = tilt }
        }
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(after: .sidebar) {
                Toggle("Show Simulated Host", isOn: $showsSimulatedHost)
                Toggle("Show Meeplang", isOn: Binding(get: { model.workspace.showsText }, set: { model.workspace.showsText = $0 }))
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Toggle("Show Claude", isOn: Binding(get: { model.workspace.showsClaude }, set: { model.workspace.showsClaude = $0 }))
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Toggle("Show Starfield", isOn: $showsStarfield)
                Divider()
                StyleCommands()
                Divider()
                ZoomCommands()
            }
            CommandGroup(replacing: .saveItem) {
                TextCommands()
            }
            CommandGroup(after: .appInfo) {
                Button("Copy Claude Code Setup Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPService.claudeCodeCommand, forType: .string)
                }
                .help("Copies the command that adds Synesthesia's MCP server to Claude Code, to paste in a terminal.")
            }
        }

        Settings {
            TabView(selection: $settingsTab) {
                CanvasSettingsView()
                    .tabItem { Label("Canvas", systemImage: "sparkle") }
                    .tag(SettingsTab.canvas.rawValue)
                CodeSettingsView(editors: MacEditors.provider)
                    .tabItem { Label("Code", systemImage: "curlybraces") }
                    .tag(SettingsTab.code.rawValue)
                ClaudeSettingsView(chat: model.claude)
                    .tabItem { Label("Claude", systemImage: "sparkles") }
                    .tag(SettingsTab.claude.rawValue)
            }
            .frame(width: 480)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The app keeps following hosts and serving MCP with its window closed; clicking its Dock icon opens it again.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Text with changes that aren't saved is saved, or not, before quitting, as the person chooses.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let edited = AppModel.shared.workspace.editedDocuments
            guard !edited.isEmpty else { return .terminateNow }
            let alert = NSAlert()
            let names = edited.map { ($0.path as NSString).lastPathComponent }.sorted()
            alert.messageText = edited.count == 1 ? "Save the changes to \(names[0])?" : "Save the changes to \(edited.count) pipelines?"
            alert.informativeText = edited.count == 1 ? "They'll be lost if you don't." : "\(names.joined(separator: ", ")) have changes that will be lost if you don't."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Don't Save")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                do {
                    for document in edited { try document.save() }
                    return .terminateNow
                } catch {
                    NSAlert(error: error).runModal()
                    return .terminateCancel
                }
            case .alertThirdButtonReturn:
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }
}

/// Saving and reverting the text showing in the focused window.
struct TextCommands: View {
    @FocusedValue(\.meeplangDocument) private var document

    var body: some View {
        Button("Save") {
            do { try document?.save() } catch { NSAlert(error: error).runModal() }
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(document == nil || document?.isReadOnly == true || document?.isEdited == false)
        Button("Revert to Saved") { document?.revert() }
            .disabled(document?.isEdited != true)
    }
}

/// Flat or City in the focused window, and how the City tilts and turns.
struct StyleCommands: View {
    @FocusedValue(\.views) private var views

    var body: some View {
        ForEach(ViewStyle.allCases, id: \.self) { style in
            Toggle(style.title, isOn: Binding(get: { views?.style == style }, set: { _ in views?.style = style }))
                .keyboardShortcut(style == .flat ? "1" : "2", modifiers: .command)
                .disabled(views == nil)
        }
        if let views {
            Group {
                TiltPicker(views: views)
                Button("Turn Left") { views.turn(clockwise: false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Turn Right") { views.turn(clockwise: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Face Up the Page") { views.faceUp() }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            }
            .disabled(views.style != .city)
        }
    }
}

/// Zooming the canvas in the focused window.
struct ZoomCommands: View {
    @FocusedValue(\.views) private var views
    private var canvas: (any Visualization)? { views?.showing }

    var body: some View {
        Button("Zoom In") { canvas?.step(zoomingIn: true) }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(canvas == nil)
        Button("Zoom Out") { canvas?.step(zoomingIn: false) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(canvas == nil)
        Button("Zoom to Fit") { canvas?.fit() }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(canvas == nil)
        Button("Show Every Host") { canvas?.show(ViewFocus(), animated: true) }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            .disabled(canvas == nil)
    }
}

/// The Continuum this Mac starts with, and the sessions keeping its hosts up to date.
@MainActor @Observable
final class AppModel: HostManaging {
    /// The app's one model, made at launch.
    static let shared = AppModel()

    let continuum: Continuum
    let workspace: Workspace
    /// The Claude sidebar's conversation, with the same tools the MCP server offers.
    let claude: ClaudeChat
    @ObservationIgnored private let viewer: AppViewer
    @ObservationIgnored private let tools: ToolRegistry
    @ObservationIgnored private var sessions: [String: HostSession] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private let mcp = MCPService()
    /// The `meep lsp` the text uses, once started.
    @ObservationIgnored private let languageProcess = ProcessBox()
    /// The hosts the person added, and budgets they set, kept between runs.
    @ObservationIgnored private var store = HostStore.load()
    @ObservationIgnored private let tunnels = SSHTunnelProvider()

    private init() {
        continuum = Continuum()
        let box = languageProcess
        let language = LanguageService {
            // meep, wherever it's installed, started as `meep lsp`; a server that stopped is replaced.
            guard let meep = LanguageServerProcess.findMeep() else {
                throw LanguageServerError.stopped("Couldn't find meep. Put it on your PATH, or set MEEP_EXECUTABLE to it.")
            }
            let process = try LanguageServerProcess(executable: meep)
            box.replace(with: process)
            return try await MeepLanguageServer.start(over: process.stream)
        } version: {
            guard let meep = box.executable else { return nil }
            return await LanguageServerProcess.version(of: meep)
        }
        workspace = Workspace(continuum: continuum, language: language)
        let viewer = AppViewer(workspace: workspace)
        self.viewer = viewer
        // One set of tools, two ways in (design, section 8): MCP and the sidebar.
        tools = ContinuumTools.registry(for: viewer)
        claude = ClaudeChat(registry: tools, key: ClaudeKey(store: KeychainStore())) { SidebarPrompt.context(viewer) }
        if let saved = UserDefaults.standard.string(forKey: ClaudeSettingsView.effortKey), let effort = Effort(rawValue: saved) {
            claude.effort = effort
        }
    }

    /// Starts following the hosts kept, this Mac's own daemon among them if the person chose it, and serving MCP.
    func start() {
        guard !started else { return }
        started = true
        mcp.start(registry: tools)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [mcp, languageProcess] _ in
            MainActor.assumeIsolated { mcp.stop() }
            languageProcess.replace(with: nil)
        }
        if store.followsLocal { followLocal() }
        for remote in store.remotes { followRemote(remote) }
    }

    var hasHosts: Bool { !store.isEmpty }

    /// Follows the person's own daemon on this Mac, at `$MEEP_HOME/daemon/meep.sock` or `~/.meep/daemon/meep.sock`, as
    /// `local`, presenting the credential kept for it if there is one: none is needed as the daemon's own user.
    private func followLocal() {
        let socket = DaemonConnection.defaultSocketPath
        let local = continuum.add(host: HostStore.localName, title: store.localTitle ?? "This Mac", kind: .local(socketPath: socket))
        local.title = store.localTitle ?? "This Mac"
        let credential = store.credentials[local.name]
        follow(local) { try await DaemonConnection.connect(socketPath: socket, as: credential?.identity()) }
    }

    /// Adds or removes the pretend host, which shows what the views do with busier pipelines than you may have.
    func showSimulatedHost(_ shows: Bool) {
        if shows, sessions["simulated"] == nil {
            let host = continuum.add(host: "simulated", title: "Simulated", kind: .simulated)
            follow(host) { SimulatedHost(name: "simulated", clockSkew: .milliseconds(1200)) }
        } else if !shows, let session = sessions.removeValue(forKey: "simulated") {
            session.stop()
            continuum.remove(host: "simulated")
        }
    }

    private func follow(_ host: MeepHost, budget: Double?? = nil, connect: @escaping @Sendable () async throws -> any HostLink) {
        if let budget {
            host.budget = budget
        } else if let saved = store.budgets[host.name] {
            host.budget = saved > 0 ? saved : nil
        }
        let session = HostSession(host: host, connect: connect)
        sessions[host.name] = session
        session.start()
    }

    // MARK: Hosts on other machines

    /// Follows a host on another machine, as it's reached, presenting the credential kept for it if there is one.
    private func followRemote(_ remote: HostStore.Remote) {
        let credential = store.credentials[remote.name]
        switch remote.reach {
        case .ssh(let target):
            let host = place(remote, kind: .remote(target))
            follow(host, budget: remote.budget, connect: tunnelled(to: target, host: host, credential: credential))
        case .socket(let path):
            let host = place(remote, kind: .local(socketPath: path))
            follow(host, budget: remote.budget) { try await DaemonConnection.connect(socketPath: path, as: credential?.identity()) }
        case .https(let target):
            let host = place(remote, kind: .https(target))
            follow(host, budget: remote.budget) {
                guard let url = target.url else { throw HostError.unreadable("\(target.address) isn't an https:// address.") }
                guard let identity = try credential?.identity() else {
                    throw HostError.refused(status: 401, message: "A daemon on another machine needs a credential from Synesthesia. Choose one in \(remote.title)'s credential settings.", details: [])
                }
                return try await DaemonConnection.connect(to: url, tls: try target.tls(), as: identity)
            }
        }
    }

    /// The host for what's kept, made or, when it's been edited, brought up to date in its place.
    private func place(_ remote: HostStore.Remote, kind: MeepHost.Kind) -> MeepHost {
        let host = continuum.add(host: remote.name, title: remote.title, kind: kind)
        host.title = remote.title
        host.kind = kind
        host.budget = remote.budget
        return host
    }

    /// Connects through a tunnel: ssh forwards the daemon's socket to one here, and the connection closes the tunnel
    /// when it closes. A new tunnel is made each time the host is tried again.
    private func tunnelled(to target: SSHTarget, host: MeepHost, credential: CredentialChoice?) -> @Sendable () async throws -> any HostLink {
        let tunnels = tunnels
        return {
            let identity = try credential?.identity()
            let tunnel = try await tunnels.open(target)
            do {
                let connection = try await DaemonConnection.open(over: tunnel.connect(), as: identity)
                await connection.onClose { tunnel.close() }
                await MainActor.run { host.route = tunnel.route }
                if let expected = tunnel.expectedID, let id = try await connection.info().id, id != expected {
                    // Another daemon answered than the one meep daemon socket named, as when one has just restarted
                    // with a new ID; it's still the host's daemon, so follow it, but say so.
                    await MainActor.run { host.route = (host.route ?? "") + "; its daemon's ID changed to \(id)" }
                }
                return connection
            } catch {
                tunnel.close()
                throw error
            }
        }
    }

    func addRemoteHost(title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?) {
        // The person's own daemon, at its usual socket, is `local`, whose addresses the tools and links know.
        if reach == .socket(path: DaemonConnection.defaultSocketPath) {
            store.followsLocal = true
            store.localTitle = title == "This Mac" || title.isEmpty ? nil : title
            store.credentials[HostStore.localName] = credential
            try? store.save()
            sessions.removeValue(forKey: HostStore.localName)?.stop()
            followLocal()
            workspace.selection = MeepAddress(host: HostStore.localName)
            return
        }
        // `local` is kept for this Mac's own daemon, followed or not.
        let taken = Set(continuum.hosts.map(\.name)).union([HostStore.localName])
        let remote = HostStore.Remote(name: HostStore.name(for: title, taken: taken), title: title, reach: reach, budget: budget)
        store.remotes.append(remote)
        store.credentials[remote.name] = credential
        try? store.save()
        followRemote(remote)
        workspace.selection = MeepAddress(host: remote.name)
    }

    func removeHost(_ host: MeepHost) {
        sessions.removeValue(forKey: host.name)?.stop()
        continuum.remove(host: host.name)
        store.remotes.removeAll { $0.name == host.name }
        store.credentials.removeValue(forKey: host.name)
        if host.name == HostStore.localName {
            store.followsLocal = false
            store.localTitle = nil
            store.budgets.removeValue(forKey: host.name)
        }
        try? store.save()
        if workspace.selection?.host == host.name { workspace.selection = nil }
    }

    func remote(for host: MeepHost) -> HostStore.Remote? {
        store.remotes.first { $0.name == host.name }
    }

    func updateHost(_ host: MeepHost, title: String, reach: HostStore.Reach, credential: CredentialChoice?, budget: Double?) {
        guard let index = store.remotes.firstIndex(where: { $0.name == host.name }) else { return }
        store.remotes[index].title = title
        store.remotes[index].reach = reach
        store.remotes[index].budget = budget
        store.credentials[host.name] = credential
        try? store.save()
        sessions.removeValue(forKey: host.name)?.stop()
        followRemote(store.remotes[index])
    }

    func credential(for host: MeepHost) -> CredentialChoice? {
        store.credentials[host.name]
    }

    func setConnection(of host: MeepHost, credential: CredentialChoice?, https: HTTPSTarget?) {
        store.credentials[host.name] = credential
        let index = store.remotes.firstIndex { $0.name == host.name }
        if let index, let https { store.remotes[index].reach = .https(https) }
        try? store.save()
        // A new session with the new settings; the host keeps its place, and is made again if how it's reached changed.
        sessions.removeValue(forKey: host.name)?.stop()
        if let index {
            followRemote(store.remotes[index])
        } else if host.name == HostStore.localName {
            followLocal()
        }
    }

    func budgetChanged(_ host: MeepHost) {
        if let index = store.remotes.firstIndex(where: { $0.name == host.name }) {
            store.remotes[index].budget = host.budget
        } else {
            store.budgets[host.name] = host.budget ?? 0
        }
        try? store.save()
    }
}

/// Holds the running `meep lsp`, stopping the one it replaces.
final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: LanguageServerProcess?

    /// The `meep` it was started from.
    var executable: String? { lock.withLock { process?.executable } }

    func replace(with new: LanguageServerProcess?) {
        let old = lock.withLock {
            defer { process = new }
            return process
        }
        old?.terminate()
    }
}
