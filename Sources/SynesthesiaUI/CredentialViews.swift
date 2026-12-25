import ContinuumKit
import Credentials
import Foundation
import MeepClient
import SwiftUI
import Transport
import UniformTypeIdentifiers

// Choosing the credential Synesthesia presents to each daemon (Meep2 phase 7), and seeing what the daemon made of it.

/// A credential choice as it's being edited: every field kept while the person switches between kinds of key, so
/// switching back loses nothing.
struct CredentialDraft: Equatable {
    enum KeyKind: String, CaseIterable, Identifiable {
        case file, agent, enclave
        var id: String { rawValue }

        var title: String {
            switch self {
            case .file: "Key file"
            case .agent: "ssh-agent"
            case .enclave: "Secure Enclave"
            }
        }
    }

    var presents = false
    var certificate = ""
    var kind = KeyKind.file
    var keyFile = ""
    var agentSocket = ""
    var enclaveFile = ""

    init(_ choice: CredentialChoice? = nil, presents: Bool? = nil) {
        self.presents = presents ?? (choice != nil)
        guard let choice else { return }
        certificate = choice.certificate
        switch choice.key {
        case .file(let path):
            kind = .file
            keyFile = path
        case .agent(let socket):
            kind = .agent
            agentSocket = socket ?? ""
        case .enclave(let path):
            kind = .enclave
            enclaveFile = path
        }
    }

    /// The same draft, presenting its credential, as when a host needs one.
    init(draftPresenting draft: CredentialDraft) {
        self = draft
        presents = true
    }

    /// What's kept: nil when no credential is presented.
    var choice: CredentialChoice? {
        guard presents, !certificate.trimmed.isEmpty else { return nil }
        let key: CredentialChoice.Key = switch kind {
        case .file: .file(keyFile.trimmed.isEmpty ? CredentialChoice.keyFile(besides: certificate.trimmed) ?? "" : keyFile.trimmed)
        case .agent: .agent(socket: agentSocket.trimmed.isEmpty ? nil : agentSocket.trimmed)
        case .enclave: .enclave(enclaveFile.trimmed.isEmpty ? HostStore.enclaveKey.path : enclaveFile.trimmed)
        }
        return CredentialChoice(certificate: certificate.trimmed, key: key)
    }

    /// Whether it can be kept: no credential, or one with its file and key named.
    var isComplete: Bool {
        guard presents else { return true }
        guard !certificate.trimmed.isEmpty else { return false }
        return kind != .enclave || FileManager.default.fileExists(atPath: enclaveFile.trimmed.isEmpty ? HostStore.enclaveKey.path : enclaveFile.trimmed)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The fields for a credential and its key, with what the credential says and whether its key is there: shared by
/// Add Host and a host's Credential settings. Every row is always there, so the form doesn't change height as it's
/// filled in.
struct CredentialFields: View {
    @Binding var draft: CredentialDraft
    /// Whether the host can't be reached without one, as over TLS.
    let required: Bool
    @State private var check = CredentialCheck.nothing
    @State private var picking: PickedFile?

    enum PickedFile: Identifiable {
        case certificate, keyFile
        var id: Self { self }
    }

    var body: some View {
        if !required {
            Picker("Connect as", selection: $draft.presents) {
                Text("The daemon's own user").tag(false)
                Text("A credential").tag(true)
            }
            .help("Over the daemon's socket as the user it runs as, which an SSH tunnel is too, no credential is needed and everything is allowed. Anyone else presents a credential.")
        }
        Group {
            HStack {
                TextField("Credential", text: $draft.certificate, prompt: Text("Its -cert.pub or .credential file"))
                Button("Choose…") { picking = .certificate }
            }
            Picker("Its key", selection: $draft.kind) {
                ForEach(CredentialDraft.KeyKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Where the credential's private key is: a file without a passphrase, ssh-agent (for one with a passphrase, or an agent that keeps keys in the Secure Enclave or on a security key), or a key Synesthesia made in this Mac's Secure Enclave.")
            keyRow
        }
        .disabled(!draft.presents && !required)
        .onChange(of: draft.certificate) { old, new in
            // A key file beside the old credential, as `meep daemon client` puts it, follows the credential.
            let besideOld = CredentialChoice.keyFile(besides: old.trimmed)
            if draft.keyFile.trimmed.isEmpty || draft.keyFile.trimmed == besideOld, let besideNew = CredentialChoice.keyFile(besides: new.trimmed) {
                draft.keyFile = besideNew
            }
        }
        CredentialSummary(check: draft.presents || required ? check : .ownUser)
            .task(id: draft) { check = await CredentialCheck.of(draft) }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), allowedContentTypes: [.item]) { result in
                guard case .success(let url) = result else { return }
                switch picking {
                case .certificate?:
                    draft.certificate = url.path
                    if draft.kind == .file, draft.keyFile.trimmed.isEmpty, let key = CredentialChoice.keyFile(besides: url.path) { draft.keyFile = key }
                case .keyFile?: draft.keyFile = url.path
                case nil: break
                }
                picking = nil
            }
            .fileDialogBrowserOptions([.includeHiddenFiles])
    }

    @ViewBuilder private var keyRow: some View {
        switch draft.kind {
        case .file:
            HStack {
                TextField("Key file", text: $draft.keyFile, prompt: Text("Beside the credential, unless given"))
                Button("Choose…") { picking = .keyFile }
            }
        case .agent:
            TextField("Agent's socket", text: $draft.agentSocket, prompt: Text("SSH_AUTH_SOCK, unless given"))
                .help("The socket of the agent holding the key. Agents that keep keys in the Secure Enclave or on a security key have sockets of their own, as their IdentityAgent in ~/.ssh/config says.")
        case .enclave:
            HStack {
                Text(hasKey ? "Synesthesia's key" : "No key made yet")
                    .foregroundStyle(.secondary).lineLimit(1).help(HostStore.enclaveKey.path)
                Spacer()
                if !hasKey {
                    Button("Make Synesthesia's Key") { makeEnclaveKey() }
                        .help("Makes Synesthesia's one key in this Mac's Secure Enclave, which never leaves it, and a .pub file of its public half for each daemon's owner to issue a credential for.")
                }
            }
        }
    }

    /// Whether Synesthesia's key has been made.
    private var hasKey: Bool { FileManager.default.fileExists(atPath: HostStore.enclaveKey.path) }

    private func makeEnclaveKey() {
        do {
            try EnclaveKey.make().save(to: HostStore.enclaveKey, comment: "synesthesia")
            draft.enclaveFile = HostStore.enclaveKey.path
        } catch {
            check = .problem(error.localizedDescription)
        }
    }
}

/// What a credential says, and whether its key is where the person said: worked out off the main actor whenever the
/// fields change.
enum CredentialCheck: Equatable, Sendable {
    case nothing
    /// No credential: the daemon's own user.
    case ownUser
    /// A key in the Secure Enclave without a credential for it yet: what to send the daemon's owner.
    case awaitingCredential(publicKey: String)
    case problem(String)
    case read(Summary)

    struct Summary: Equatable, Sendable {
        var keyID: String
        var permissions: [String]
        var validBefore: Date?
        var authority: String
        var fingerprint: String
        /// The credential's own problem, such as having expired.
        var problem: String?
        /// Whether its key is there and matches, and if not, why.
        var key: String?
        var keyFound: Bool
    }

    static func of(_ draft: CredentialDraft) async -> CredentialCheck {
        let enclaveFile = draft.enclaveFile.isEmpty ? HostStore.enclaveKey.path : draft.enclaveFile
        if draft.kind == .enclave, FileManager.default.fileExists(atPath: enclaveFile), draft.certificate.trimmed.isEmpty {
            guard let key = try? EnclaveKey(contentsOf: URL(fileURLWithPath: enclaveFile)), let pub = try? key.publicKey() else {
                return .problem("The Secure Enclave key can't be read.")
            }
            return .awaitingCredential(publicKey: URL(fileURLWithPath: enclaveFile).deletingPathExtension().appendingPathExtension("pub").path
                .replacingOccurrences(of: NSHomeDirectory(), with: "~") + "\n" + Credential.fingerprint(of: pub))
        }
        guard let choice = CredentialDraft(draftPresenting: draft).choice else { return .nothing }
        let credential: Credential
        do {
            credential = try choice.credential()
        } catch {
            return .problem(error.localizedDescription)
        }
        var summary = Summary(
            keyID: credential.keyID, permissions: credential.permissions, validBefore: credential.validBefore,
            authority: credential.authority, fingerprint: credential.fingerprint, problem: credential.problem(), keyFound: false
        )
        do {
            switch choice.key {
            case .agent(let socket):
                let held = try await AgentKey(socketPath: socket).keys().contains { $0.key == credential.publicKey }
                summary.keyFound = held
                summary.key = held ? "ssh-agent holds its key." : "ssh-agent doesn't hold its key. Add it with ssh-add."
            case .file, .enclave:
                let identity = try choice.identity()
                _ = try await identity.signer.sign(Data("check".utf8), publicKey: credential.publicKey)
                summary.keyFound = true
                summary.key = "Its key is there, and signs."
            }
        } catch {
            summary.key = error.localizedDescription
        }
        return .read(summary)
    }
}

/// What a credential says, in a box of fixed height, so the form's height doesn't change with what's chosen.
struct CredentialSummary: View {
    let check: CredentialCheck

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                switch check {
                case .nothing:
                    Text("Choose a credential: the -cert.pub file a daemon's owner made with meep daemon client, or the .credential file meep trust issue made.")
                        .foregroundStyle(.secondary)
                case .ownUser:
                    Text("No credential. The daemon takes Synesthesia as its own user over its socket, or through an SSH tunnel to it, and allows everything; anyone else it refuses.")
                        .foregroundStyle(.secondary)
                case .awaitingCredential(let publicKey):
                    let lines = publicKey.split(separator: "\n").map(String.init)
                    Text("The key is in this Mac's Secure Enclave. Copy its public half, \(lines.first ?? ""), to the daemon's machine, and there issue it a credential:")
                    Text("meep trust issue \((lines.first ?? "") as String) --permission meep.daemon.observe")
                        .font(.callout.monospaced()).textSelection(.enabled)
                    Text("Add --permission meep.daemon.inject or meep.daemon.control for more, then choose the .credential file it makes here.")
                        .foregroundStyle(.secondary)
                case .problem(let reason):
                    Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                case .read(let summary):
                    Text("\(summary.keyID)'s credential").fontWeight(.medium)
                    PermissionList(held: summary.permissions)
                    Text(summary.validBefore.map { "Valid until \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Valid until revoked")
                        .foregroundStyle(.secondary)
                    Text("Issued by \(summary.authority)").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help("The fingerprint of the authority that signed it, which the daemon's trust store must trust.\nIts key: \(summary.fingerprint)")
                    if let problem = summary.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if let key = summary.key {
                        Label(key, systemImage: summary.keyFound ? "key" : "exclamationmark.triangle").foregroundStyle(summary.keyFound ? Color.secondary : .orange)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.callout)
            .padding(8)
        }
        .frame(height: 132)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }
}

/// The three `meep.daemon.*` permissions, those held shown and those not dimmed, with what each allows on hover, and
/// saved state when it's held: a daemon doesn't say whether it is, though a credential does.
struct PermissionList: View {
    let held: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(DaemonPermission.allCases, id: \.self) { permission in
                let holds = held.contains(permission.rawValue)
                Label(permission.shortName, systemImage: holds ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(holds ? .primary : .tertiary)
                    .help("\(permission.rawValue): \(holds ? "may" : "may not") \(permission.meaning)")
            }
            let state = held.filter { $0 == StatePermission.read || $0.hasPrefix(StatePermission.read + ":") }
            if !state.isEmpty {
                Label("saved state", systemImage: "checkmark.circle.fill")
                    .help("\(state.joined(separator: ", ")): may \(StatePermission.meaning)")
            }
            let others = held.filter { name in !DaemonPermission.allCases.contains { $0.rawValue == name } && !state.contains(name) }
            if !others.isEmpty {
                Text("and \(others.joined(separator: ", "))").foregroundStyle(.secondary).lineLimit(1)
                    .help("Permissions for pipelines' gates, which the daemon itself doesn't look at: \(others.joined(separator: ", "))")
            }
        }
    }
}

/// A host's credential settings: which credential Synesthesia presents to it, and for a host reached over TLS, how
/// it makes the connection. Connect applies them and stays open, to show what the daemon made of it.
struct HostCredentialSheet: View {
    let host: MeepHost
    let manager: HostManaging
    @Environment(\.dismiss) private var dismiss
    @State private var mode = SetupMode.auto
    @State private var draft = CredentialDraft()
    @State private var tls = HTTPSDraft()
    @State private var auto = AutoDraft()
    @State private var setup = SetupRun()
    @State private var problem: String?

    private var isTLS: Bool { if case .https = host.kind { true } else { false } }
    private var sshTarget: SSHTarget? { if case .remote(let target) = host.kind { target } else { nil } }
    private var isLocal: Bool { if case .local = host.kind { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How Synesthesia connects to \(host.title)").font(.headline)
            Picker("Setting up", selection: $mode) {
                Text("Auto").tag(SetupMode.auto)
                Text("Manual").tag(SetupMode.manual)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Auto: Synesthesia sets it up through SSH. Manual: choose the credential, its key and the certificates yourself.")
            // Both tabs in the same space, sized for the taller, so switching doesn't move the rest.
            ScrollView {
                Form {
                    if mode == .auto { autoPane } else { manualPane }
                }
            }
            .frame(height: 330)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            DaemonAnswer(host: host)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if mode == .auto {
                    Button(setup.running ? "Setting Up…" : "Set Up") { setUp() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isLocal || setup.running || setUpTarget == nil || (isTLS && tls.target == nil))
                        .help("Sets the host up through SSH, as described above, and connects")
                } else {
                    Button("Connect") { apply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.isComplete || (isTLS && (draft.choice == nil || tls.target == nil)))
                        .help("Keeps these settings and connects again with them")
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            let kept = manager.credential(for: host)
            draft = CredentialDraft(kept, presents: isTLS ? true : nil)
            if case .https(let target) = host.kind {
                tls = HTTPSDraft(target)
                auto.destination = target.url?.host() ?? ""
            }
            if let sshTarget { auto = AutoDraft(sshTarget) }
            // A host set up by hand opens on Manual, to show what it was given.
            mode = isLocal || kept != nil ? .manual : .auto
        }
    }

    @ViewBuilder private var autoPane: some View {
        if isLocal {
            Text(host.name != HostStore.localName
                ? "To set \(host.title) up again for you, choose Edit in its menu in the sidebar. To choose its credential yourself, use Manual."
                : "This Mac's daemon takes Synesthesia as its own user, so nothing needs setting up. To reach another user's daemon here, add it with Add Host's This Computer tab.")
                .foregroundStyle(.secondary)
        } else {
            if isTLS { HTTPSFields(draft: $tls, addressOnly: true) }
            AutoFields(draft: $auto, sshGiven: sshTarget != nil)
            if sshTarget != nil {
                Toggle("The SSH user isn't the daemon's own", isOn: $auto.needsCredential)
                    .help("Through SSH as the user the daemon runs as, no credential is needed. As anyone else, Synesthesia needs one.")
            }
            SetupLog(lines: setup.lines, problem: setup.problem, explanation: SetupLog.explanation(tls: isTLS, host: host.title), running: setup.running)
        }
    }

    @ViewBuilder private var manualPane: some View {
        if isTLS { HTTPSFields(draft: $tls) }
        CredentialFields(draft: $draft, required: isTLS)
    }

    /// Where Auto logs in: the host's own SSH target, or the one typed for a TLS host.
    private var setUpTarget: SSHTarget? {
        if let sshTarget { return auto.needsCredential ? sshTarget : nil }
        return auto.target()
    }

    private func setUp() {
        #if os(macOS)
        guard let target = setUpTarget else { return }
        let job = HostSetup(hostName: host.name, ssh: target, permissions: auto.permissions, tls: isTLS ? tls.target : nil)
        Task {
            guard let outcome = await setup.run(job) else { return }
            draft = CredentialDraft(outcome.credential)
            if let https = outcome.https { tls = HTTPSDraft(https) }
            manager.setConnection(of: host, credential: outcome.credential, https: outcome.https)
        }
        #endif
    }

    private func apply() {
        do {
            try tls.keepPassphrase()
            problem = nil
        } catch {
            problem = error.localizedDescription
            return
        }
        manager.setConnection(of: host, credential: draft.choice, https: isTLS ? tls.target : nil)
    }
}

/// What the daemon last said to Synesthesia: who it took it to be and what it may do, or why it refused. Always
/// three lines high, so the sheet doesn't jump when the answer comes.
struct DaemonAnswer: View {
    let host: MeepHost

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch host.status {
            case .connected:
                if let info = host.info {
                    Label("Connected as \(info.client ?? "a client")", systemImage: "checkmark.seal").foregroundStyle(.green)
                    PermissionList(held: info.permissions)
                } else {
                    Label("Connected", systemImage: "checkmark.seal").foregroundStyle(.green)
                }
            case .connecting:
                Label("Connecting…", systemImage: "ellipsis.circle").foregroundStyle(.secondary)
            case .refused(let reason):
                RefusalText(reason: reason)
            case .unreachable(let reason):
                Label(reason, systemImage: "bolt.horizontal.circle").foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62, alignment: .topLeading)
        .help(host.statusText)
    }
}

/// A daemon's refusal: its first line, then its reasons one to a line, in a scroll view so a long list can't push the
/// rest of the window away.
struct RefusalText: View {
    let reason: String

    var body: some View {
        let lines = reason.split(separator: "\n").map(String.init)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Label(lines.first ?? reason, systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.red)
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(line).foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }
}

/// A TLS target as it's being edited, with a PKCS #12 file's passphrase until it's kept in the Keychain.
struct HTTPSDraft: Equatable {
    var address = ""
    var daemonCertificate = ""
    /// A Keychain identity's fingerprint, or ``fromFile``, or nil for none.
    var clientCertificate: String?
    var clientCertificateName: String?
    var clientCertificateFile = ""
    var passphrase = ""

    /// The client certificate picker's choice for a PKCS #12 file.
    static let fromFile = "pkcs12-file"

    init(_ target: HTTPSTarget? = nil) {
        guard let target else { return }
        address = target.address
        daemonCertificate = target.daemonCertificate ?? ""
        clientCertificate = target.clientCertificateFile == nil ? target.clientCertificate : Self.fromFile
        clientCertificateName = target.clientCertificateName
        clientCertificateFile = target.clientCertificateFile ?? ""
    }

    var usesFile: Bool { clientCertificate == Self.fromFile }

    /// The target to set up automatically, whose address may be left for the daemon to give.
    var autoTarget: HTTPSTarget? {
        address.trimmed.isEmpty ? HTTPSTarget(address: "") : target
    }

    var target: HTTPSTarget? {
        let candidate = HTTPSTarget(
            address: address.trimmed, daemonCertificate: daemonCertificate.trimmed.isEmpty ? nil : daemonCertificate.trimmed,
            clientCertificate: usesFile ? nil : clientCertificate, clientCertificateName: usesFile ? nil : clientCertificateName,
            clientCertificateFile: usesFile && !clientCertificateFile.trimmed.isEmpty ? clientCertificateFile.trimmed : nil
        )
        return candidate.url == nil ? nil : candidate
    }

    /// Keeps a PKCS #12 file's passphrase in the Keychain, when one was typed, and checks it opens the file.
    func keepPassphrase() throws {
        guard usesFile, !passphrase.isEmpty else { return }
        let path = (clientCertificateFile.trimmed as NSString).expandingTildeInPath
        _ = try Certificates.identity(pkcs12: URL(fileURLWithPath: path), password: passphrase)
        try Passphrases.keep(passphrase, for: path)
    }
}

/// The fields for reaching a daemon over TLS: its address, the certificate to trust it by, and the client certificate
/// to show it, from the Keychain or a PKCS #12 file.
struct HTTPSFields: View {
    @Binding var draft: HTTPSDraft
    /// Whether to show only the address, as when setting up automatically fills in the rest.
    var addressOnly = false
    /// Whether to show the address, or only the rest, as when it's asked for above.
    var showsAddress = true
    /// Whether the address can be left empty, for the daemon to be asked for it.
    var findsAddress = false
    @State private var identities: [Certificates.Identity] = []
    @State private var picking: Picked?

    enum Picked: Identifiable {
        case daemonCertificate, pkcs12
        var id: Self { self }
    }

    var body: some View {
        if showsAddress {
            TextField("Address", text: $draft.address, prompt: Text(findsAddress
                ? "Found through SSH, unless given" : "https://host:7380, as the daemon's listen setting has it"))
                .help("The daemon's listen address, with the name it's reached by, which must be one of its machine's names or in its meep-names setting.")
        }
        if !addressOnly {
            HStack {
                TextField("Trust its certificate by", text: $draft.daemonCertificate, prompt: Text("A PEM file; empty for this Mac's roots"))
                    .help("The certificate of the authority that issued the daemon's, or the daemon's own.")
                Button("Choose…") { picking = .daemonCertificate }
            }
            Picker("Client certificate", selection: $draft.clientCertificate) {
                Text("None").tag(String?.none)
                ForEach(identities) { Text($0.name).tag(Optional($0.fingerprint)) }
                if let chosen = draft.clientCertificate, chosen != HTTPSDraft.fromFile, !identities.contains(where: { $0.fingerprint == chosen }) {
                    Text("\(draft.clientCertificateName ?? "A certificate") (not in the Keychain)").tag(Optional(chosen))
                }
                Divider()
                Text("A PKCS #12 File…").tag(Optional(HTTPSDraft.fromFile))
            }
            .help("For a daemon with client-certificate = \"required\": a certificate with its key, from an authority in the daemon's trust store's roots.")
            .onChange(of: draft.clientCertificate) { _, chosen in
                draft.clientCertificateName = identities.first { $0.fingerprint == chosen }?.name ?? (chosen == nil ? nil : draft.clientCertificateName)
            }
            if draft.usesFile {
                HStack {
                    TextField("PKCS #12 file", text: $draft.clientCertificateFile, prompt: Text("A .p12 or .pfx file"))
                    Button("Choose…") { picking = .pkcs12 }
                }
                SecureField("Its passphrase", text: $draft.passphrase, prompt: Text("Kept in your Keychain"))
                Text("Or double-click the .p12 file to add it to your Keychain, and choose it in the list above.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        EmptyView()
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), allowedContentTypes: [.item]) { result in
                guard case .success(let url) = result else { return }
                switch picking {
                case .daemonCertificate?: draft.daemonCertificate = url.path
                case .pkcs12?: draft.clientCertificateFile = url.path
                case nil: break
                }
                picking = nil
            }
            .fileDialogBrowserOptions([.includeHiddenFiles])
            .task { identities = await Task.detached { Certificates.identities() }.value }
    }
}

/// How the settings are filled in: Synesthesia doing it through SSH, or the person choosing each file.
enum SetupMode: String, CaseIterable, Identifiable {
    case auto, manual
    var id: String { rawValue }
}

/// What Auto asks for: how to reach the host's machine with ssh, and what the credential should hold.
struct AutoDraft: Equatable {
    var destination = ""
    var command = "meep"
    var inject = false
    var control = false
    /// To read what pipelines have saved, which can hold whole messages.
    var state = false
    /// For a host reached through SSH as some other user than the daemon's: a credential is needed then.
    var needsCredential = false

    init(_ target: SSHTarget? = nil) {
        guard let target else { return }
        destination = target.destination
        command = target.meepCommand
    }

    var permissions: CredentialGrant {
        CredentialGrant([.observe] + (inject ? [.inject] : []) + (control ? [.control] : []), readsState: state)
    }

    func target(port: Int? = nil, options: [String] = []) -> SSHTarget? {
        guard !destination.trimmed.isEmpty else { return nil }
        return SSHTarget(destination: destination.trimmed, port: port, meepCommand: command.trimmed.isEmpty ? "meep" : command.trimmed, options: options)
    }
}

/// The Auto tab's fields: the host's machine through SSH, unless it's already reached that way, and what Synesthesia
/// may do there.
struct AutoFields: View {
    @Binding var draft: AutoDraft
    /// Whether the SSH destination is given elsewhere, as when the host is reached through SSH.
    var sshGiven = false

    var body: some View {
        if !sshGiven {
            TextField("SSH to its machine", text: $draft.destination, prompt: Text("user@host, or a name from ~/.ssh/config"))
                .help("Synesthesia logs in with ssh to ask the host's meep to issue its credential and trust its client certificate. It can't type a password: the host needs a key that logs in without one.")
            TextField("meep there", text: $draft.command)
                .help("How to run meep on the host: its full path if a non-interactive shell there can't find it, with MEEP_HOME=… before it if the daemon has its own.")
        }
        LabeledContent("It may") {
            HStack(spacing: 12) {
                Toggle("observe", isOn: .constant(true)).disabled(true)
                Toggle("inject", isOn: $draft.inject)
                Toggle("control", isOn: $draft.control)
                Toggle("saved state", isOn: $draft.state)
            }
            .toggleStyle(.checkbox)
        }
        .help((DaemonPermission.allCases.map { "\($0.shortName): \($0.meaning)" } + ["saved state: \(StatePermission.meaning)"]).joined(separator: "\n"))
    }
}

/// What setting up has done so far, a line a step, in a box of fixed height.
struct SetupLog: View {
    let lines: [String]
    let problem: String?
    let explanation: String
    /// Whether the last line's step is still going.
    var running = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if lines.isEmpty && problem == nil {
                    Text(explanation).foregroundStyle(.secondary)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    // Each step is done once the next has started; the last, once it's all done.
                    let going = index == lines.count - 1 && (running || problem != nil)
                    Label(line, systemImage: going ? (problem == nil ? "ellipsis.circle" : "xmark.circle") : "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.callout)
            .padding(8)
            .textSelection(.enabled)
        }
        .frame(height: 132)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }

    static func explanation(tls: Bool, host: String) -> String {
        tls
            ? "Synesthesia logs in to \(host)'s machine with ssh and asks its meep to issue a credential for Synesthesia's key, kept in this Mac's Secure Enclave. It trusts the daemon's certificate once it matches the one its meep says it has, and if the daemon takes client certificates, makes one in your Keychain and adds it to the daemon's trusted roots."
            : "Synesthesia logs in to \(host)'s machine with ssh and asks its meep to issue a credential for Synesthesia's key, kept in this Mac's Secure Enclave. Through SSH as the daemon's own user, none is needed."
    }
}

/// Runs a ``HostSetup``, collecting what it says, for the views above.
@MainActor @Observable
final class SetupRun {
    private(set) var lines: [String] = []
    private(set) var problem: String?
    private(set) var running = false

    #if os(macOS)
    /// Sets the host up, returning what it gave, or nil when a step failed, saying why.
    func run(_ setup: HostSetup) async -> HostSetup.Outcome? {
        await run { progress in try await setup.run(progress: progress) }
    }

    /// Sets a daemon on this Mac up, returning the credential to present (none for the person's own), or nil when a
    /// step failed, saying why.
    func run(_ setup: LocalSetup) async -> CredentialChoice?? {
        await run { progress in try await setup.run(progress: progress) }
    }
    #endif

    /// Does `work`, collecting what it says it's doing, and returns what it gave, or nil when it failed, saying why.
    func run<Outcome>(_ work: (@escaping @Sendable (String) -> Void) async throws -> Outcome) async -> Outcome? {
        lines = []
        problem = nil
        running = true
        defer { running = false }
        do {
            return try await work { line in Task { @MainActor in self.lines.append(line) } }
        } catch {
            // Lets the steps said so far arrive before the problem.
            try? await Task.sleep(for: .milliseconds(50))
            problem = error.localizedDescription
            return nil
        }
    }
}

/// Beside a host's status: who the daemon takes Synesthesia to be, what it may do, and the button for its credential.
struct HostAccess: View {
    let host: MeepHost
    @Environment(\.hostManaging) private var hostManaging
    @State private var editing = false

    var body: some View {
        HStack(spacing: 6) {
            if host.status == .connected, let info = host.info, let client = info.client {
                let own = client.hasSuffix("the daemon's own user")
                Image(systemName: own ? "person.crop.circle" : "person.badge.key").foregroundStyle(.secondary)
                Text(own ? "as its own user" : "as \(client)").lineLimit(1).truncationMode(.middle)
                    .help(own ? "The daemon takes Synesthesia as the user it runs as (\(client)), so everything is allowed" : "The daemon takes Synesthesia as \(client), from its credential, and allows only what it holds")
                if !own {
                    Text(DaemonPermission.allCases.filter(info.holds).map(\.shortName).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .help(DaemonPermission.allCases.map { "\($0.rawValue): \(info.holds($0) ? "may" : "may not") \($0.meaning)" }.joined(separator: "\n"))
                }
            }
            if let hostManaging, host.kind != .simulated {
                Button { editing = true } label: { Label("Credential…", systemImage: "key") }
                    .buttonStyle(.borderless)
                    .help("Choose the credential Synesthesia presents to \(host.title)")
                    .sheet(isPresented: $editing) { HostCredentialSheet(host: host, manager: hostManaging) }
            }
        }
    }
}
