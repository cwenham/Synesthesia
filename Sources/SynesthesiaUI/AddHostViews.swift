import ContinuumKit
import Credentials
import Foundation
import MeepClient
import SwiftUI
import Transport

/// Adds a host, or edits one the person added: another daemon on this Mac, found for them; one on another machine
/// through SSH, forwarding its daemon's socket; or one over TLS to its `listen` address. Each way's fields are kept
/// while switching, the less-used ones are tucked under More Options, and the sheet is the same size on every tab.
struct AddHostForm: View {
    enum Way: String, CaseIterable, Identifiable {
        case thisComputer, ssh, tls
        var id: String { rawValue }

        var title: String {
            switch self {
            case .thisComputer: "This Computer"
            case .ssh: "Through SSH"
            case .tls: "Over TLS"
            }
        }

        static var offered: [Way] {
            #if os(macOS)
            allCases
            #else
            [.ssh, .tls]
            #endif
        }
    }

    let manager: HostManaging
    /// The host being edited, or nil to add one.
    var editing: MeepHost?
    /// The sockets of the daemons already shown, which This Computer doesn't offer again.
    var followed: Set<String> = []
    /// Whether to open on This Computer whatever is found, as on the first run.
    var startsOnThisComputer = false
    #if os(macOS)
    /// The daemons on this Mac, when they've been looked for already; nil to look.
    var found: [LocalDaemonCheck]?
    #endif

    @Environment(\.dismiss) private var dismiss
    @State private var way = Way.ssh
    @State private var title = ""
    @State private var destination = ""
    @State private var port = ""
    @State private var socket = ""
    @State private var command = "meep"
    @State private var options = ""
    @State private var budget = "64"
    @State private var showsMore = false
    @State private var https = HTTPSDraft()
    @State private var credential = CredentialDraft(presents: true)
    @State private var mode = SetupMode.auto
    @State private var auto = AutoDraft()
    @State private var setup = SetupRun()
    @State private var problem: String?
    @State private var prepared = false
    #if os(macOS)
    /// The daemons found on this Mac that aren't shown yet; nil while looking.
    @State private var locals: [LocalDaemonCheck]?
    @State private var chosenSocket: String?
    @State private var looked = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editing.map { "Edit \($0.title)" } ?? "Add a Host").font(.headline)
            if editing == nil {
                Picker("Reached", selection: $way) {
                    ForEach(Way.offered) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Text(explanation)
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                Form {
                    switch way {
                    case .thisComputer: thisComputerFields
                    case .ssh: sshFields
                    case .tls: tlsFields
                    }
                }
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(setup.running ? "Setting Up…" : editing == nil ? "Add" : "Save") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd || setup.running)
                    .help(usesSetup ? "Does the steps described above, then \(editing == nil ? "adds the host" : "saves it")" : "")
            }
        }
        .padding(20)
        // Tall enough for TLS's fields without scrolling, but never taller than a small window: a sheet that is hides
        // its buttons, so the fields scroll instead.
        .frame(width: 540)
        .frame(minHeight: 360, idealHeight: 640, maxHeight: 640)
        .onAppear(perform: prepare)
        #if os(macOS)
        .task { if locals == nil { await look() } }
        #endif
    }

    private var explanation: String {
        switch way {
        case .thisComputer:
            "Another Meep daemon on this Mac, such as one that starts with the machine as a user of its own. Synesthesia reaches it at its socket, which it shares with a group you're in."
        case .ssh:
            "A daemon on another machine, its socket forwarded over SSH. Synesthesia can't type a password: the machine needs a key that logs in without one."
        case .tls:
            "A daemon on another machine at its listen address, over TLS, which always needs a credential."
        }
    }

    // MARK: Through SSH and over TLS

    @ViewBuilder private var sshFields: some View {
        TextField("SSH destination", text: $destination, prompt: Text("user@host, or a name from ~/.ssh/config"))
        nameField(placeholder: shortName)
        Toggle("Log in as someone other than the daemon's user", isOn: $auto.needsCredential)
            .help("Through SSH as the user the daemon runs as, no credential is needed. As anyone else, Synesthesia presents one.")
        moreOptions {
            TextField("Port", text: $port, prompt: Text("22, or as ~/.ssh/config says"))
            TextField("Daemon's socket", text: $socket, prompt: Text("Asked for with meep daemon socket"))
                .help("The daemon's socket on the host, in full. Left empty, Synesthesia runs meep daemon socket there to find it.")
            TextField("meep there", text: $command)
                .help("How to run meep on the host: its full path if a non-interactive shell there can't find it, with MEEP_HOME=… before it if the daemon has its own.")
            TextField("Other ssh options", text: $options, prompt: Text("Such as -i ~/.ssh/lab -J gateway"))
                .help("Options for ssh that ~/.ssh/config doesn't give, such as a key or a jump host.")
            budgetField
        }
        if auto.needsCredential { credentialSection }
    }

    @ViewBuilder private var tlsFields: some View {
        HTTPSFields(draft: $https, addressOnly: true, findsAddress: mode == .auto)
        nameField(placeholder: shortName)
        moreOptions { budgetField }
        credentialSection
    }

    /// The credential: set up through SSH (Auto), or each file chosen (Manual), in one space.
    @ViewBuilder private var credentialSection: some View {
        Section("Credential") {
            setupModePicker
            if mode == .auto {
                AutoFields(draft: $auto, sshGiven: way == .ssh)
                SetupLog(lines: setup.lines, problem: setup.problem, explanation: SetupLog.explanation(tls: way == .tls, host: hostTitle.isEmpty ? "the host" : hostTitle), running: setup.running)
            } else {
                if way == .tls { HTTPSFields(draft: $https, showsAddress: false) }
                CredentialFields(draft: $credential, required: true)
            }
        }
    }

    private var setupModePicker: some View {
        Picker("Setting up", selection: $mode) {
            Text("Auto").tag(SetupMode.auto)
            Text("Manual").tag(SetupMode.manual)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Auto: Synesthesia sets it up for you. Manual: choose the credential, its key and the certificates yourself.")
    }

    private func nameField(placeholder: String) -> some View {
        TextField("Name", text: $title, prompt: Text(placeholder.isEmpty ? "As it's shown" : placeholder))
    }

    private var budgetField: some View {
        TextField("Budget, KB/s", text: $budget, prompt: Text("No limit"))
            .help("The most the connection may carry a second. Synesthesia asks only for what's on screen, and slows down to stay under it.")
    }

    /// Fields most hosts don't need, behind a button.
    @ViewBuilder private func moreOptions(@ViewBuilder _ fields: () -> some View) -> some View {
        Button {
            showsMore.toggle()
        } label: {
            Label(showsMore ? "Fewer Options" : "More Options", systemImage: showsMore ? "chevron.down" : "chevron.right")
        }
        .buttonStyle(.borderless)
        if showsMore { fields() }
    }

    // MARK: This computer

    @ViewBuilder private var thisComputerFields: some View {
        #if os(macOS)
        if let locals {
            if locals.isEmpty {
                Text("No other Meep daemon was found on this Mac. Yours, if you run one, is shown as This Mac. One that starts with the machine is installed with sudo meep daemon install --system --user meep --socket-group meep.")
                    .foregroundStyle(.secondary)
                Button("Look Again") { Task { await look() } }
            } else {
                Picker("Daemon", selection: $chosenSocket) {
                    ForEach(locals, id: \.daemon.socketPath) { check in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.daemon.title + (check.daemon.startsWithMachine ? ", which starts with this Mac" : ""))
                            Text(check.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        .help(check.daemon.socketPath)
                        .tag(Optional(check.daemon.socketPath))
                    }
                }
                .pickerStyle(.radioGroup)
                .disabled(editing != nil)
                if let chosen { localSetup(chosen) }
            }
        } else {
            HStack {
                ProgressView().controlSize(.small)
                Text("Looking for daemons on this Mac…").foregroundStyle(.secondary)
            }
        }
        #endif
    }

    #if os(macOS)
    private var chosen: LocalDaemonCheck? {
        locals?.first { $0.daemon.socketPath == chosenSocket }
    }

    @ViewBuilder private func localSetup(_ check: LocalDaemonCheck) -> some View {
        nameField(placeholder: Self.suggestedName(check.daemon))
        if check.daemon.isOwn {
            SetupLog(lines: setup.lines, problem: setup.problem, explanation: Self.plan(check), running: setup.running)
        } else {
            Section {
                setupModePicker
                if mode == .auto {
                    AutoFields(draft: $auto, sshGiven: true)
                    SetupLog(lines: setup.lines, problem: setup.problem, explanation: Self.plan(check), running: setup.running)
                } else {
                    CredentialFields(draft: $credential, required: true)
                }
            }
        }
    }

    /// What a daemon on this Mac is called unless the person names it: "This Mac" for their own at its usual place.
    static func suggestedName(_ daemon: LocalDaemon) -> String {
        daemon.isOwn && daemon.meepHome == LocalDaemons.defaultMeepHome ? "This Mac" : daemon.title
    }

    /// What Add will do for a daemon on this Mac, a line a step.
    static func plan(_ check: LocalDaemonCheck) -> String {
        let daemon = check.daemon
        let steps = check.steps
        guard !steps.isEmpty else {
            let own = "\(daemon.title) runs as you, so Synesthesia connects as its own user, with no credential."
            guard check.socket == .notRunning else { return own }
            return own + " It isn't running: start it with meep daemon, or have it start when you log in with meep daemon install, and Synesthesia connects once it's up."
        }
        let password = "macOS asks for an administrator's password"
        let lines: [String] = steps.map { step in
            switch step {
            case .start:
                daemon.startsWithMachine ? "Start it (\(password))." : "Start it."
            case .share:
                "Share its socket with the group \(check.group ?? daemon.user), installing it again (\(password))."
            case .join(let group):
                "Put you in the group \(group), so you can reach its socket (\(password))."
            case .credential:
                if let first = check.credentials.first {
                    "Try your credential \((first.certificate as NSString).abbreviatingWithTildeInPath)\(check.credentials.count > 1 ? " and \(check.credentials.count - 1) more" : ""); if it accepts none, issue Synesthesia's key one of its own (\(password))."
                } else {
                    "Issue Synesthesia's key, kept in this Mac's Secure Enclave, a credential from \(daemon.user)'s trust store, holding what's ticked above (\(password))."
                }
            }
        }
        return (["Add will:"] + lines.map { "•  " + $0 }).joined(separator: "\n")
    }

    /// Looks for daemons on this Mac, offering those not already shown and the one being edited.
    private func look() async {
        let checks: [LocalDaemonCheck]
        if let found {
            checks = found
        } else {
            checks = await Task.detached { LocalDaemons.find().map { LocalDaemonCheck.of($0) } }.value
        }
        var offered = checks.filter { !followed.contains($0.daemon.socketPath) || $0.daemon.socketPath == editedSocket }
        if let editedSocket, !offered.contains(where: { $0.daemon.socketPath == editedSocket }) {
            offered.insert(LocalDaemonCheck.of(LocalDaemon(socketPath: editedSocket)), at: 0)
        }
        locals = offered
        if chosenSocket == nil || !offered.contains(where: { $0.daemon.socketPath == chosenSocket }) { chosenSocket = offered.first?.daemon.socketPath }
        // A daemon here that isn't shown yet is the likeliest to be wanted, unless the person has started on another way.
        if !looked, editing == nil, !offered.isEmpty, destination.isEmpty, https.address.isEmpty { way = .thisComputer }
        looked = true
    }
    #endif

    /// The socket of the host being edited, if it's one on this Mac.
    private var editedSocket: String? {
        guard let editing, case .local(let path) = editing.kind else { return nil }
        return path
    }

    // MARK: Adding

    /// Whether Add runs a setup first, rather than adding at once.
    private var usesSetup: Bool {
        switch way {
        #if os(macOS)
        case .thisComputer:
            guard let chosen else { return false }
            return (chosen.daemon.isOwn || mode == .auto) && !chosen.steps.isEmpty
        #else
        case .thisComputer: return false
        #endif
        case .ssh: return auto.needsCredential && mode == .auto
        case .tls: return mode == .auto
        }
    }

    private var canAdd: Bool {
        let presented = CredentialDraft(draftPresenting: credential).choice
        switch way {
        case .thisComputer:
            #if os(macOS)
            guard let chosen else { return false }
            return chosen.daemon.isOwn || mode == .auto || presented != nil
            #else
            return false
            #endif
        case .ssh:
            return !destination.trimmed.isEmpty && (!auto.needsCredential || mode == .auto || presented != nil)
        case .tls:
            return mode == .auto ? https.autoTarget != nil && auto.target() != nil : https.target != nil && presented != nil
        }
    }

    private var sshTarget: SSHTarget {
        SSHTarget(
            destination: destination.trimmed, port: Int(port), remoteSocket: socket.trimmed.isEmpty ? nil : socket.trimmed,
            meepCommand: command.trimmed.isEmpty ? "meep" : command.trimmed, options: options.split(separator: " ").map(String.init)
        )
    }

    private func add() {
        problem = nil
        let presented = CredentialDraft(draftPresenting: credential).choice
        switch way {
        case .thisComputer:
            #if os(macOS)
            guard let check = chosen else { return }
            let reach = HostStore.Reach.socket(path: check.daemon.socketPath)
            if !check.daemon.isOwn, mode == .manual { return commit(reach, credential: presented) }
            if check.steps.isEmpty { return commit(reach, credential: nil) }
            let job = LocalSetup(check: check, permissions: auto.permissions)
            Task {
                guard let outcome = await setup.run(job) else {
                    // Some steps may have been done: show where it stands now.
                    await look()
                    return
                }
                commit(reach, credential: outcome)
            }
            #endif
        case .ssh:
            guard auto.needsCredential else { return commit(.ssh(sshTarget), credential: nil) }
            guard mode == .auto else { return commit(.ssh(sshTarget), credential: presented) }
            #if os(macOS)
            let job = HostSetup(hostName: settingUpName, ssh: sshTarget, permissions: auto.permissions)
            let target = sshTarget
            Task {
                guard let outcome = await setup.run(job) else { return }
                commit(.ssh(target), credential: outcome.credential)
            }
            #endif
        case .tls:
            guard mode == .auto else {
                guard let target = https.target else { return }
                do {
                    try https.keepPassphrase()
                } catch {
                    problem = error.localizedDescription
                    return
                }
                return commit(.https(target), credential: presented)
            }
            #if os(macOS)
            guard let target = https.autoTarget, let through = auto.target() else { return }
            let job = HostSetup(hostName: settingUpName, ssh: through, permissions: auto.permissions, tls: target)
            Task {
                guard let outcome = await setup.run(job) else { return }
                commit(outcome.https.map { .https($0) } ?? .https(target), credential: outcome.credential)
            }
            #endif
        }
    }

    /// Adds the host, or saves the one being edited, and closes.
    private func commit(_ reach: HostStore.Reach, credential: CredentialChoice?) {
        if let editing {
            manager.updateHost(editing, title: hostTitle, reach: reach, credential: credential, budget: kilobytes)
        } else {
            manager.addRemoteHost(title: hostTitle, reach: reach, credential: credential, budget: kilobytes)
        }
        dismiss()
    }

    /// The name what's set up is kept under: the edited host's, or the one a new host will get.
    private var settingUpName: String {
        editing?.name ?? HostStore.name(for: hostTitle, taken: [])
    }

    /// The budget, in bytes a second: none for a daemon on this Mac, unless one was set in its header.
    private var kilobytes: Double? {
        if way == .thisComputer { return editing.flatMap { manager.remote(for: $0)?.budget } }
        return Double(budget.trimmed).map { $0 * 1000 }
    }

    private var hostTitle: String {
        if !title.trimmed.isEmpty { return title.trimmed }
        #if os(macOS)
        if way == .thisComputer, let chosen { return Self.suggestedName(chosen.daemon) }
        #endif
        return shortName
    }

    private var shortName: String {
        let host: String
        switch way {
        case .thisComputer: return ""
        case .ssh: host = destination.split(separator: "@").last.map(String.init) ?? destination
        case .tls:
            // Until its address is found, the machine Auto logs in to.
            let through = mode == .auto ? auto.destination.split(separator: "@").last.map(String.init) ?? "" : ""
            host = https.target?.url?.host() ?? through
        }
        return host.split(separator: ".").first.map(String.init) ?? host
    }

    /// Fills the fields from the host being edited, or for a new one, opens on This Computer when a daemon here isn't
    /// shown yet.
    private func prepare() {
        guard !prepared else { return }
        defer { prepared = true }
        guard let editing else {
            #if os(macOS)
            if startsOnThisComputer {
                way = .thisComputer
                looked = true
            }
            if let found {
                let offered = found.filter { !followed.contains($0.daemon.socketPath) }
                if !offered.isEmpty {
                    way = .thisComputer
                    locals = offered
                    chosenSocket = offered.first?.daemon.socketPath
                    looked = true
                }
            }
            #endif
            return
        }
        guard let kept = manager.remote(for: editing) else { return }
        title = kept.title
        budget = kept.budget.map { String(format: "%g", $0 / 1000) } ?? ""
        let keptCredential = manager.credential(for: editing)
        credential = CredentialDraft(keptCredential, presents: true)
        mode = keptCredential == nil ? .auto : .manual
        switch kept.reach {
        case .ssh(let target):
            way = .ssh
            destination = target.destination
            port = target.port.map(String.init) ?? ""
            socket = target.remoteSocket ?? ""
            command = target.meepCommand
            options = target.options.joined(separator: " ")
            auto = AutoDraft(target)
            auto.needsCredential = keptCredential != nil
            showsMore = !port.isEmpty || !socket.isEmpty || !options.isEmpty || command != "meep"
        case .https(let target):
            way = .tls
            https = HTTPSDraft(target)
            auto.destination = target.url?.host() ?? ""
        case .socket(let path):
            way = .thisComputer
            #if os(macOS)
            chosenSocket = path
            #endif
        }
    }
}

#if os(macOS)
extension LocalDaemon {
    /// A daemon known only by its socket, as when one being edited isn't found running: its user is the socket's
    /// folder's owner.
    init(socketPath: String) {
        let home = ((socketPath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let owner = (try? FileManager.default.attributesOfItem(atPath: home)[.ownerAccountName] as? String) ?? nil
        self.init(user: owner ?? "Another user", meepHome: home)
    }
}
#endif
