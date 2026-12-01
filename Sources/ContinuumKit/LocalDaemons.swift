#if os(macOS)
import Credentials
import MeepClient
import Darwin
import Foundation

/// A Meep daemon on this Mac that Synesthesia might follow: one that starts with the machine as a user of its own, such
/// as `meep` (`sudo meep daemon install --system --user meep`), one that starts when someone logs in, or one running by
/// hand. Found from launchd's files and the running processes, without asking the daemon anything.
public struct LocalDaemon: Sendable, Equatable, Hashable, Identifiable {
    /// The user it runs as.
    public var user: String
    /// Its Meep folder, holding `daemon/meep.sock`.
    public var meepHome: String
    /// The `meep` it was started with, if known.
    public var executable: String?
    /// The words after `daemon` it was started with: its options and files.
    public var arguments: [String]
    /// Its launchd service, `system/<label>` or `gui/<uid>/<label>`, if it's one.
    public var service: String?

    public init(user: String, meepHome: String, executable: String? = nil, arguments: [String] = [], service: String? = nil) {
        self.user = user
        self.meepHome = meepHome
        self.executable = executable
        self.arguments = arguments
        self.service = service
    }

    public var id: String { socketPath }
    public var socketPath: String { (meepHome as NSString).appendingPathComponent("daemon/meep.sock") }
    /// Whether it starts with the machine, before anyone logs in.
    public var startsWithMachine: Bool { service?.hasPrefix("system/") ?? false }
    /// Whether it runs as the person using Synesthesia.
    public var isOwn: Bool { user == NSUserName() }

    /// The group its socket is shared with, as its `--socket-group` says. One given in its settings file instead is
    /// seen on the socket itself (``LocalDaemonCheck``).
    public var socketGroup: String? {
        guard let index = arguments.firstIndex(of: "--socket-group"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// What it's called on screen.
    public var title: String {
        isOwn ? "Your daemon" : "\(user)'s daemon"
    }

    /// How to run its `meep` as its own user, for issuing credentials from its trust store.
    public var meepCommand: String { executable ?? "meep" }
}

/// Finding the Meep daemons on this Mac.
public enum LocalDaemons {
    /// The launchd label `meep daemon install` gives its service.
    public static let serviceLabel = "io.github.cwenham.meep"

    /// Every daemon found on this Mac: launchd's services, system and the person's own, then those running by hand.
    /// Each socket once.
    public static func find(
        systemFolder: URL = URL(fileURLWithPath: "/Library/LaunchDaemons"),
        agentFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"),
        processes: String? = runningProcesses(),
        ownHome: String? = defaultMeepHome
    ) -> [LocalDaemon] {
        var found: [LocalDaemon] = []
        func keep(_ daemon: LocalDaemon?) {
            guard let daemon, !found.contains(where: { $0.socketPath == daemon.socketPath }) else { return }
            found.append(daemon)
        }
        let plist = "\(serviceLabel).plist"
        if let data = try? Data(contentsOf: systemFolder.appendingPathComponent(plist)) {
            keep(daemon(launchd: data, service: "system/\(serviceLabel)"))
        }
        if let data = try? Data(contentsOf: agentFolder.appendingPathComponent(plist)) {
            keep(daemon(launchd: data, service: "gui/\(getuid())/\(serviceLabel)"))
        }
        for daemon in daemons(ps: processes ?? "") { keep(daemon) }
        // The person's own, at its usual place, once meep has made its folder there, running or not.
        if let ownHome, FileManager.default.fileExists(atPath: (ownHome as NSString).appendingPathComponent("daemon")) {
            keep(LocalDaemon(user: NSUserName(), meepHome: ownHome))
        }
        return found
    }

    /// A daemon from a launchd property list: who it runs as, its Meep folder and how it was started.
    public static func daemon(launchd data: Data, service: String) -> LocalDaemon? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = plist["ProgramArguments"] as? [String],
              let at = program.firstIndex(of: "daemon") else { return nil }
        let user = plist["UserName"] as? String ?? NSUserName()
        let environment = plist["EnvironmentVariables"] as? [String: String] ?? [:]
        let home = environment["MEEP_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? meepHome(of: user)
        guard let home else { return nil }
        return LocalDaemon(user: user, meepHome: home, executable: program.first, arguments: Array(program[(at + 1)...]), service: service)
    }

    /// Daemons from `ps -axo user=,command=`: a `meep daemon` with options or files after it, but not one of its
    /// commands, such as `meep daemon install`. Their Meep folders are taken to be the usual ones.
    public static func daemons(ps: String) -> [LocalDaemon] {
        ps.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 3, let at = words.firstIndex(of: "daemon"), at >= 2,
                  (words[at - 1] as NSString).lastPathComponent == "meep" else { return nil }
            let rest = Array(words[(at + 1)...])
            if let first = rest.first, !first.hasPrefix("-"), !first.contains("/"), !first.contains(".") { return nil }
            let user = words[0]
            guard let home = user == NSUserName() ? defaultMeepHome : meepHome(of: user) else { return nil }
            return LocalDaemon(user: user, meepHome: home, executable: words[at - 1], arguments: rest)
        }
    }

    /// What's running, as `ps` lists it, or nil if it can't be asked.
    public static func runningProcesses() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "user=,command="]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether a daemon answers at a Unix socket: false when nothing listens there, as when one stopped and left its
    /// socket behind; nil when the person can't open it to see.
    public static func isListening(_ path: String) -> Bool? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if result == 0 { return true }
        switch errno {
        case ECONNREFUSED, ENOENT: return false
        default: return nil
        }
    }

    /// `$MEEP_HOME`, or `~/.meep`: where the person's own daemon keeps its socket.
    public static var defaultMeepHome: String {
        ProcessInfo.processInfo.environment["MEEP_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(".meep")
    }

    /// `~user/.meep`.
    static func meepHome(of user: String) -> String? {
        Accounts.home(of: user).map { ($0 as NSString).appendingPathComponent(".meep") }
    }
}

/// Users and groups, from the directory.
public enum Accounts {
    public static func home(of user: String) -> String? {
        guard let entry = getpwnam(user), let dir = entry.pointee.pw_dir else { return nil }
        return String(cString: dir)
    }

    public static func groupName(_ id: gid_t) -> String? {
        guard let entry = getgrgid(id), let name = entry.pointee.gr_name else { return nil }
        return String(cString: name)
    }

    public static func userName(_ id: uid_t) -> String? {
        guard let entry = getpwuid(id), let name = entry.pointee.pw_name else { return nil }
        return String(cString: name)
    }

    public static func groupExists(_ name: String) -> Bool { getgrnam(name) != nil }

    /// Whether `user` is in `group`, as the directory has it now: a group just joined counts, though processes
    /// started before may not see it yet.
    public static func isMember(_ user: String = NSUserName(), of group: String) -> Bool {
        guard let entry = getgrnam(group) else { return false }
        let wanted = entry.pointee.gr_gid
        guard let account = getpwnam(user) else { return false }
        var count: Int32 = 64
        var groups = [Int32](repeating: 0, count: Int(count))
        while getgrouplist(user, Int32(bitPattern: account.pointee.pw_gid), &groups, &count) == -1 {
            count *= 2
            groups = [Int32](repeating: 0, count: Int(count))
        }
        return groups.prefix(Int(count)).contains(Int32(bitPattern: wanted))
    }
}

/// Where a daemon on this Mac stands for the person: whether it's running, whether they can open its socket, and the
/// credentials they have that might be for it. Read from the file system, without asking the daemon.
public struct LocalDaemonCheck: Sendable, Equatable {
    public enum Socket: Sendable, Equatable {
        /// It's the person's own: they need no credential.
        case own
        /// It's shared with a group, so its members can open it with a credential.
        case shared(group: String)
        /// It's there, but only the daemon's user can open it.
        case closed(owner: String)
        /// Its folder is there but its socket isn't: the daemon isn't running.
        case notRunning
        /// Its folder is closed to the person: not shared, or shared with a group they aren't in yet.
        case hidden
    }

    public var daemon: LocalDaemon
    public var socket: Socket
    /// The group the socket is, or should be, shared with.
    public var group: String?
    /// Whether the person is in ``group``.
    public var isMember: Bool
    /// Credentials the person has that might be for this daemon, likeliest first.
    public var credentials: [CredentialChoice]

    public init(daemon: LocalDaemon, socket: Socket, group: String?, isMember: Bool, credentials: [CredentialChoice]) {
        self.daemon = daemon
        self.socket = socket
        self.group = group
        self.isMember = isMember
        self.credentials = credentials
    }

    /// Looks at the daemon's socket and the person's credentials.
    public static func of(_ daemon: LocalDaemon, clients: URL = Self.clientsFolder, keys: URL = HostStore.keysFolder) -> LocalDaemonCheck {
        var info = stat()
        let socket: Socket
        if stat(daemon.socketPath, &info) == 0 {
            // A socket left behind by a daemon that stopped answers no one.
            socket = LocalDaemons.isListening(daemon.socketPath) == false
                ? .notRunning : classify(daemon, owner: info.st_uid, group: info.st_gid, mode: info.st_mode)
        } else {
            socket = errno == EACCES ? .hidden : .notRunning
        }
        let group = group(of: daemon, socket: socket)
        let member = group.map { Accounts.isMember(of: $0) } ?? false
        return LocalDaemonCheck(daemon: daemon, socket: socket, group: group, isMember: member, credentials: credentials(for: daemon, clients: clients, keys: keys))
    }

    /// What a socket that's there means for the person, from its owner, group and mode.
    static func classify(_ daemon: LocalDaemon, owner: uid_t, group: gid_t, mode: mode_t, me: uid_t = getuid()) -> Socket {
        if owner == me || daemon.isOwn { return .own }
        if mode & 0o060 == 0o060, let name = Accounts.groupName(group) { return .shared(group: name) }
        return .closed(owner: Accounts.userName(owner) ?? daemon.user)
    }

    /// The group the socket is shared with, or should be: the daemon's `--socket-group`, or for one not shared yet, a
    /// group named after its user, as Meep2's docs do. None for the person's own.
    static func group(of daemon: LocalDaemon, socket: Socket) -> String? {
        if case .shared(let group) = socket { return group }
        if daemon.isOwn { return nil }
        return daemon.socketGroup ?? daemon.user
    }

    /// `~/.meep/clients`, where `meep daemon client`'s credentials are copied to, as Meep2's docs say.
    public static var clientsFolder: URL {
        URL(fileURLWithPath: LocalDaemons.defaultMeepHome).appendingPathComponent("clients", isDirectory: true)
    }

    /// The credentials the person has: Synesthesia's own for this daemon first, then those in `~/.meep/clients` whose
    /// folder names the daemon's user, then the rest there.
    static func credentials(for daemon: LocalDaemon, clients: URL, keys: URL) -> [CredentialChoice] {
        var found: [CredentialChoice] = []
        let own = keys.appendingPathComponent("\(LocalSetup.hostName(for: daemon)).credential")
        if FileManager.default.fileExists(atPath: own.path) {
            found.append(CredentialChoice(certificate: own.path, key: .enclave(keys.appendingPathComponent(HostStore.enclaveKey.lastPathComponent).path)))
        }
        let folders = (try? FileManager.default.contentsOfDirectory(at: clients, includingPropertiesForKeys: nil)) ?? []
        let ranked = folders.sorted { a, b in
            let aNames = a.lastPathComponent.contains(daemon.user), bNames = b.lastPathComponent.contains(daemon.user)
            return aNames != bNames ? aNames : a.lastPathComponent < b.lastPathComponent
        }
        for folder in ranked {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for file in files.sorted() where file.hasSuffix("-cert.pub") || file.hasSuffix(".credential") {
                let path = folder.appendingPathComponent(file).path
                guard let key = CredentialChoice.keyFile(besides: path) else { continue }
                found.append(CredentialChoice(certificate: path, key: .file(key)))
            }
        }
        return found
    }

    /// What's left to do, in order, for Synesthesia to follow it.
    public var steps: [LocalSetup.Step] {
        // The person's own needs nothing but starting, if it's a service Synesthesia can start; otherwise it's followed
        // as it is, and connected to once they start it.
        if daemon.isOwn { return socket == .notRunning && daemon.service != nil ? [.start] : [] }
        var steps: [LocalSetup.Step] = []
        switch socket {
        case .own: return []
        case .notRunning: steps.append(.start)
        case .closed: steps.append(.share)
        case .shared, .hidden: break
        }
        if let group, !isMember { steps.append(.join(group: group)) }
        steps.append(.credential)
        return steps
    }

    /// One line on where it stands, for the list of daemons.
    public var summary: String {
        switch socket {
        case .own: "Runs as you, so it needs nothing set up."
        case .shared(let group): isMember ? "Its socket is shared with \(group), which you're in." : "Its socket is shared with \(group), which you aren't in."
        case .closed(let owner): "Only \(owner) can open its socket: it isn't shared with a group."
        case .notRunning: daemon.isOwn && daemon.service == nil ? "It isn't running. Synesthesia connects when you start it." : "It isn't running."
        case .hidden:
            if let group, isMember { "You're in \(group), but its socket can't be reached yet: macOS may need you to log out and in." }
            else { "Its socket is closed to you\(group.map { ": you aren't in \($0)" } ?? "")." }
        }
    }
}

/// Runs shell commands for ``LocalSetup``: as the person, or as root after macOS asks for an administrator's password
/// in its own dialog, which Synesthesia never sees.
public protocol ShellRunning: Sendable {
    /// Runs `script` with `/bin/sh`, returning what it printed, or throwing what it said went wrong.
    func run(_ script: String, asAdministrator: Bool, prompt: String) async throws -> String
}

/// The real one: `/bin/sh`, or `osascript`'s `do shell script … with administrator privileges`.
public struct SystemShell: ShellRunning {
    public init() {}

    public func run(_ script: String, asAdministrator: Bool, prompt: String) async throws -> String {
        let process = Process()
        if asAdministrator {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \(Self.quoted(script)) with prompt \(Self.quoted(prompt)) with administrator privileges without altering line endings"]
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
        }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: LocalSetupError("Couldn't start \(process.executableURL?.path ?? "the shell"): \(error.localizedDescription)"))
            }
        }
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else {
            if complaint.contains("(-128)") { throw LocalSetupError("The administrator's password was cancelled, so nothing was changed.") }
            // osascript wraps the script's own complaint: "0:12: execution error: <what it said> (1)".
            let reason = complaint.components(separatedBy: "execution error: ").last ?? complaint
            throw LocalSetupError(reason.replacingOccurrences(of: #"\s*\(\d+\)\s*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return said
    }

    /// An AppleScript string.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

public struct LocalSetupError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Sets a daemon on this Mac up for Synesthesia (Add Host's This Computer tab): starts it, shares its socket with a
/// group and puts the person in it, and finds or issues a credential, asking for an administrator's password at most
/// once for the lot, plus once more if none of the person's credentials is accepted.
public struct LocalSetup: Sendable {
    public enum Step: Sendable, Equatable, Hashable {
        case start, share, join(group: String), credential
    }

    public var check: LocalDaemonCheck
    public var permissions: [DaemonPermission]
    public var keys: URL
    public var shell: any ShellRunning
    /// Asks the daemon who it takes the holder of a credential to be, to see whether it's accepted.
    public var tryCredential: @Sendable (String, CredentialChoice) async throws -> Void
    /// How long to wait for a daemon that's just been started to make its socket.
    public var startWait: Duration

    public init(
        check: LocalDaemonCheck, permissions: [DaemonPermission], keys: URL = HostStore.keysFolder, shell: any ShellRunning = SystemShell(),
        startWait: Duration = .seconds(10), tryCredential: @escaping @Sendable (String, CredentialChoice) async throws -> Void = LocalSetup.connecting
    ) {
        self.check = check
        self.permissions = permissions
        self.keys = keys
        self.shell = shell
        self.startWait = startWait
        self.tryCredential = tryCredential
    }

    /// Tries a credential by asking the daemon who it takes its holder to be, throwing its refusal.
    public static let connecting: @Sendable (String, CredentialChoice) async throws -> Void = { path, choice in
        let connection = try await DaemonConnection.connect(socketPath: path, as: try choice.identity())
        do {
            _ = try await connection.info()
            await connection.close()
        } catch {
            await connection.close()
            throw error
        }
    }

    /// The name for a host following `daemon`: `meep-daemon` for meep's, say.
    public static func hostName(for daemon: LocalDaemon) -> String {
        HostStore.name(for: "\(daemon.user)-daemon", taken: [])
    }

    /// Does what's left, saying what it's doing through `progress`, and returns the credential to present, or nil for
    /// the person's own daemon.
    public func run(progress: @escaping @Sendable (String) -> Void) async throws -> CredentialChoice? {
        let steps = check.steps
        let daemon = check.daemon
        if daemon.isOwn {
            if steps.contains(.start) { try await start(progress: progress) }
            return nil
        }
        // What needs root, in one script, so macOS asks for the password once.
        var script: [String] = ["set -e"]
        if steps.contains(.share), let group = check.group {
            progress("Sharing \(daemon.title)'s socket with the group \(group)…")
            script.append(shareScript(group: group))
        }
        if case .join(let group)? = steps.first(where: { if case .join = $0 { true } else { false } }) {
            progress("Putting you in the group \(group)…")
            script.append(Self.joinScript(user: NSUserName(), group: group))
        }
        let issuing = check.credentials.isEmpty
        let key = issuing ? try synesthesiasKey(progress: progress) : nil
        if let key {
            progress("Issuing Synesthesia's key a credential from \(daemon.user)'s trust store, holding \(permissions.map(\.shortName).joined(separator: ", "))…")
            script.append(issueScript(publicKey: key))
        }
        if steps.contains(.start), let service = daemon.service, daemon.startsWithMachine {
            progress("Starting \(daemon.title)…")
            script.append("launchctl kickstart \(Self.quoted(service))")
        }
        var issued: CredentialChoice?
        if script.count > 1 {
            let said = try await shell.run(script.joined(separator: "\n"), asAdministrator: true, prompt: "Synesthesia is setting up \(daemon.title) for you.")
            if issuing { issued = try keep(issuedFrom: said) }
        }
        if steps.contains(.start) {
            if !daemon.startsWithMachine { try await start(progress: progress) } else { try await waitForSocket() }
        }
        if let issued {
            progress("Checking \(daemon.title) accepts it…")
            try await tryCredential(daemon.socketPath, issued)
            return issued
        }
        // The person's own credentials, likeliest first; a new one for Synesthesia's key if none is accepted.
        var info = stat()
        if stat(daemon.socketPath, &info) != 0, errno == EACCES {
            throw LocalSetupError("Synesthesia can't reach \(daemon.socketPath) yet. If you've just joined \(check.group ?? "its group"), macOS may need you to log out and in first; then try again.")
        }
        for choice in check.credentials {
            progress("Trying \((choice.certificate as NSString).abbreviatingWithTildeInPath)…")
            if (try? await tryCredential(daemon.socketPath, choice)) != nil { return choice }
        }
        progress("\(daemon.title) accepted none of them, so issuing Synesthesia's key one of its own…")
        let made = try synesthesiasKey(progress: progress)
        let said = try await shell.run(issueScript(publicKey: made), asAdministrator: true, prompt: "Synesthesia is issuing itself a credential for \(daemon.title).")
        let choice = try keep(issuedFrom: said)
        progress("Checking \(daemon.title) accepts it…")
        try await tryCredential(daemon.socketPath, choice)
        return choice
    }

    /// Synesthesia's one key in the Secure Enclave, made the first time it's needed, as its public key line.
    func synesthesiasKey(progress: @Sendable (String) -> Void) throws -> String {
        let url = keys.appendingPathComponent(HostStore.enclaveKey.lastPathComponent)
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        let key: EnclaveKey
        if FileManager.default.fileExists(atPath: url.path) {
            key = try EnclaveKey(contentsOf: url)
        } else {
            progress("Making Synesthesia's key in this Mac's Secure Enclave…")
            key = try EnclaveKey.make()
            try key.save(to: url, comment: HostSetup.keyID)
        }
        return SSHKeys.publicKeyLine(try key.publicKey(), comment: HostSetup.keyID)
    }

    /// Keeps the credential the issuing printed, beside Synesthesia's key.
    func keep(issuedFrom text: String) throws -> CredentialChoice {
        let lines = text.split(separator: "\n").map(String.init)
        guard let line = lines.last(where: { $0.contains("-cert-v01@openssh.com ") }) else {
            throw LocalSetupError("\(check.daemon.user)'s meep didn't print a credential: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        _ = try Credential(text: line)
        let file = keys.appendingPathComponent("\(Self.hostName(for: check.daemon)).credential")
        try (line + "\n").write(to: file, atomically: true, encoding: .utf8)
        return CredentialChoice(certificate: file.path, key: .enclave(keys.appendingPathComponent(HostStore.enclaveKey.lastPathComponent).path))
    }

    /// Starts the person's own daemon's service, which needs no password, and waits for its socket.
    func start(progress: @Sendable (String) -> Void) async throws {
        guard let service = check.daemon.service else {
            throw LocalSetupError("\(check.daemon.title) isn't a service Synesthesia can start. Start it with meep daemon, or install it with meep daemon install.")
        }
        progress("Starting \(check.daemon.title)…")
        _ = try await shell.run("launchctl kickstart \(Self.quoted(service))", asAdministrator: false, prompt: "")
        try await waitForSocket()
    }

    /// Waits for a daemon just started to make its socket.
    func waitForSocket() async throws {
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: startWait)
        while clock.now < until {
            var info = stat()
            if stat(check.daemon.socketPath, &info) == 0 { return }
            if errno == EACCES { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw LocalSetupError("\(check.daemon.title) didn't start. Its log is \((check.daemon.meepHome as NSString).appendingPathComponent("daemon/daemon.log")).")
    }

    /// Makes the group if there isn't one, puts the daemon's user in it, and installs the daemon again sharing its
    /// socket with it, which restarts it.
    func shareScript(group: String) -> String {
        let daemon = check.daemon
        var lines: [String] = []
        if !Accounts.groupExists(group) {
            lines.append("dseditgroup -o create -r \(Self.quoted("Meep daemon's socket")) \(Self.quoted(group))")
        }
        lines.append(Self.joinScript(user: daemon.user, group: group))
        var rest = daemon.arguments
        if let at = rest.firstIndex(of: "--socket-group") { rest.removeSubrange(at...min(at + 1, rest.count - 1)) }
        let words = [daemon.meepCommand, "daemon", "install", "--system", "--user", daemon.user, "--socket-group", group] + rest
        lines.append(words.map(Self.quoted).joined(separator: " "))
        return lines.joined(separator: "\n")
    }

    static func joinScript(user: String, group: String) -> String {
        "dseditgroup -o edit -a \(quoted(user)) -t user \(quoted(group))"
    }

    /// Issues a credential for the key, as the daemon's user from its trust store, in a folder only that user can
    /// read, printing it and taking the folder away after.
    func issueScript(publicKey: String) -> String {
        let daemon = check.daemon
        let holds = permissions.flatMap { ["--permission", $0.rawValue] }
        let issue = ["sudo", "-u", daemon.user, "-H", "env", "MEEP_HOME=\(daemon.meepHome)", daemon.meepCommand, "trust", "issue", "$d/synesthesia.pub",
                     "--id", HostSetup.keyID] + holds + ["--out", "$d/credential"]
        return [
            "d=$(mktemp -d) || exit 1",
            "printf '%s\\n' \(Self.quoted(publicKey)) > \"$d/synesthesia.pub\"",
            "chown -R \(Self.quoted(daemon.user)) \"$d\"",
            issue.map { $0.hasPrefix("$d") ? "\"\($0)\"" : Self.quoted($0) }.joined(separator: " ") + " >&2 || { s=$?; rm -rf \"$d\"; exit $s; }",
            "cat \"$d/credential\"",
            "rm -rf \"$d\"",
        ].joined(separator: "\n")
    }

    /// A word for the shell, in single quotes.
    static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
#endif
