#if os(macOS)
import Credentials
import Darwin
import Foundation
import MeepClient
import Testing
@testable import ContinuumKit

/// Finding the Meep daemons on this Mac, and setting one up for Synesthesia (Add Host's This Computer tab), without
/// touching any real daemon, group or trust store: the shell is a recording.
struct LocalDaemonTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("CredentialsTests/Fixtures")

    /// What `sudo meep daemon install --system --user meep --socket-group meep` writes.
    static let systemPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>io.github.cwenham.meep</string>
            <key>ProgramArguments</key>
            <array><string>/usr/local/lib/meep/meep</string><string>daemon</string><string>--socket-group</string><string>meep</string></array>
            <key>UserName</key><string>meep</string>
            <key>EnvironmentVariables</key>
            <dict><key>HOME</key><string>/Users/meep</string><key>MEEP_HOME</key><string>/Users/meep/.meep</string></dict>
        </dict>
        </plist>
        """

    /// A daemon of another user's, such as `meep`.
    static let meeps = LocalDaemon(user: "someone-else", meepHome: "/Users/someone-else/.meep", executable: "/usr/local/lib/meep/meep",
                                   arguments: ["--socket-group", "meep", "busy.meep"], service: "system/io.github.cwenham.meep")

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("local-daemons-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aSystemServiceSaysWhoItRunsAsAndWhereItsSocketIs() throws {
        let daemon = try #require(LocalDaemons.daemon(launchd: Data(Self.systemPlist.utf8), service: "system/io.github.cwenham.meep"))
        #expect(daemon.user == "meep")
        #expect(daemon.socketPath == "/Users/meep/.meep/daemon/meep.sock")
        #expect(daemon.socketGroup == "meep")
        #expect(daemon.startsWithMachine)
        #expect(daemon.executable == "/usr/local/lib/meep/meep")
        #expect(daemon.title == "meep's daemon")
    }

    @Test func launchdsFilesAreReadAndEachSocketFoundOnce() throws {
        let system = try folder()
        let agents = try folder()
        try Data(Self.systemPlist.utf8).write(to: system.appendingPathComponent("io.github.cwenham.meep.plist"))
        let ps = """
            meep /usr/local/lib/meep/meep daemon --socket-group meep
            \(NSUserName()) /usr/local/bin/meep daemon install --system --user meep
            \(NSUserName()) /usr/local/bin/meep lsp
            \(NSUserName()) /usr/local/bin/meep daemon pipelines/busy.meep
            """
        let found = LocalDaemons.find(systemFolder: system, agentFolder: agents, processes: ps, ownHome: nil)
        // meep's twice (its service and its process) is one daemon; `daemon install` and `lsp` aren't daemons.
        #expect(found.map(\.user) == ["meep", NSUserName()])
        #expect(found.first?.service == "system/io.github.cwenham.meep")
        #expect(found.last?.socketPath == (LocalDaemons.defaultMeepHome as NSString).appendingPathComponent("daemon/meep.sock"))
        #expect(found.last?.arguments == ["pipelines/busy.meep"])
    }

    @Test func theirOwnDaemonIsOfferedOnceMeepHasMadeItsFolderRunningOrNot() throws {
        let home = try folder().appendingPathComponent(".meep")
        let none = try folder()
        #expect(LocalDaemons.find(systemFolder: none, agentFolder: none, processes: "", ownHome: home.path).isEmpty)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("daemon"), withIntermediateDirectories: true)
        let found = LocalDaemons.find(systemFolder: none, agentFolder: none, processes: "", ownHome: home.path)
        #expect(found.map(\.socketPath) == [home.appendingPathComponent("daemon/meep.sock").path])
        // Not running, and not a service Synesthesia can start: it's followed as it is, and connected to once it starts.
        let check = LocalDaemonCheck.of(try #require(found.first), clients: none, keys: none)
        #expect(check.socket == .notRunning)
        #expect(check.steps.isEmpty)
    }

    @Test func aSocketLeftBehindIsntListening() throws {
        // A short folder, since a socket's path can be at most 104 bytes.
        let short = FileManager.default.temporaryDirectory.appendingPathComponent("ld-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: short, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: short) }
        let path = short.appendingPathComponent("s.sock").path
        #expect(LocalDaemons.isListening(path) == false)
        // A socket file with nothing listening, as a stopped daemon leaves.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: Array(path.utf8))
            buffer[path.utf8.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0)
        #expect(LocalDaemons.isListening(path) == false)
        #expect(listen(fd, 1) == 0)
        #expect(LocalDaemons.isListening(path) == true)
        close(fd)
    }

    @Test func aSocketIsTheirOwnSharedOrClosed() {
        let staff = getgid()
        let other = uid_t(getuid() + 1)
        #expect(LocalDaemonCheck.classify(Self.meeps, owner: getuid(), group: staff, mode: 0o600) == .own)
        let group = Accounts.groupName(staff) ?? "?"
        #expect(LocalDaemonCheck.classify(Self.meeps, owner: other, group: staff, mode: 0o140660) == .shared(group: group))
        guard case .closed = LocalDaemonCheck.classify(Self.meeps, owner: other, group: staff, mode: 0o140600) else {
            Issue.record("A socket only its owner can open is closed.")
            return
        }
        // One not shared yet is shared with its --socket-group, or a group named after its user.
        #expect(LocalDaemonCheck.group(of: Self.meeps, socket: .closed(owner: "x")) == "meep")
        #expect(LocalDaemonCheck.group(of: LocalDaemon(user: "lab", meepHome: "/x"), socket: .hidden) == "lab")
        #expect(LocalDaemonCheck.group(of: LocalDaemon(user: NSUserName(), meepHome: "/x"), socket: .notRunning) == nil)
    }

    @Test func whatsLeftToDoFollowsWhereItStands() {
        var check = LocalDaemonCheck(daemon: Self.meeps, socket: .shared(group: "meep"), group: "meep", isMember: true, credentials: [])
        #expect(check.steps == [.credential])
        check.isMember = false
        #expect(check.steps == [.join(group: "meep"), .credential])
        check.socket = .closed(owner: "meep")
        #expect(check.steps == [.share, .join(group: "meep"), .credential])
        check.socket = .notRunning
        check.isMember = true
        #expect(check.steps == [.start, .credential])
        let own = LocalDaemonCheck(daemon: LocalDaemon(user: NSUserName(), meepHome: "/x"), socket: .own, group: nil, isMember: false, credentials: [])
        #expect(own.steps.isEmpty)
        var stopped = own
        stopped.socket = .notRunning
        // Started only when it's a service; otherwise followed as it is.
        #expect(stopped.steps.isEmpty)
        stopped.daemon.service = "gui/501/io.github.cwenham.meep"
        #expect(stopped.steps == [.start])
    }

    @Test func theCredentialsFoundNameTheDaemonsUserFirst() throws {
        let clients = try folder()
        let keys = try folder()
        for (name, file) in [("lab", "me"), ("someone-else-daemon", "me")] {
            let at = clients.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            try "cert".write(to: at.appendingPathComponent("\(file)-cert.pub"), atomically: true, encoding: .utf8)
            try "key".write(to: at.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        // A credential without its key beside it can't be used, so it isn't offered.
        try "cert".write(to: clients.appendingPathComponent("lab/lost-cert.pub"), atomically: true, encoding: .utf8)
        // Synesthesia's own, issued before, comes first of all.
        try "cert".write(to: keys.appendingPathComponent("someone-else-daemon.credential"), atomically: true, encoding: .utf8)
        let found = LocalDaemonCheck.credentials(for: Self.meeps, clients: clients, keys: keys)
        #expect(found.map { URL(fileURLWithPath: $0.certificate).deletingLastPathComponent().lastPathComponent } == [keys.lastPathComponent, "someone-else-daemon", "lab"])
        #expect(found.first?.key == .enclave(keys.appendingPathComponent("synesthesia.enclave").path))
        guard case .file(let key)? = found.last?.key else {
            Issue.record("A credential from meep daemon client is presented with the key beside it.")
            return
        }
        #expect(key.hasSuffix("/lab/me"))
    }

    /// Records what it's asked to run, answering each in turn.
    final class RecordingShell: ShellRunning, @unchecked Sendable {
        struct Run: Equatable {
            var script: String
            var asAdministrator: Bool
        }

        private let lock = NSLock()
        private var _runs: [Run] = []
        var runs: [Run] { lock.withLock { _runs } }

        func run(_ script: String, asAdministrator: Bool, prompt: String) async throws -> String {
            lock.withLock { _runs.append(Run(script: script, asAdministrator: asAdministrator)) }
            return ""
        }
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _lines: [String] = []
        var lines: [String] { lock.withLock { _lines } }
        func append(_ line: String) { lock.withLock { _lines.append(line) } }
    }

    @Test func joiningTheGroupAsksForThePasswordOnceAndTheirCredentialIsTriedFirst() async throws {
        let theirs = CredentialChoice(certificate: Self.fixtures.appendingPathComponent("tester-cert.pub").path, key: .file(Self.fixtures.appendingPathComponent("tester").path))
        let check = LocalDaemonCheck(daemon: Self.meeps, socket: .shared(group: "meep"), group: "meep", isMember: false, credentials: [theirs])
        let shell = RecordingShell()
        let lines = Lines()
        let setup = LocalSetup(check: check, permissions: [.observe], keys: try folder(), shell: shell) { path, choice in
            #expect(path == Self.meeps.socketPath)
            #expect(choice == theirs)
        }
        let chosen = try await setup.run { lines.append($0) }
        #expect(chosen == theirs)
        #expect(shell.runs.count == 1)
        #expect(shell.runs.first?.asAdministrator == true)
        #expect(shell.runs.first?.script.contains("dseditgroup -o edit -a '\(NSUserName())' -t user 'meep'") == true)
        // Nothing is issued while they have a credential the daemon accepts.
        #expect(shell.runs.first?.script.contains("trust issue") == false)
        #expect(lines.lines.contains { $0.contains("Trying") })
    }

    @Test func issuingRunsTheDaemonsMeepAsItsUserFromItsOwnFolder() throws {
        let check = LocalDaemonCheck(daemon: Self.meeps, socket: .shared(group: "meep"), group: "meep", isMember: true, credentials: [])
        let setup = LocalSetup(check: check, permissions: [.observe, .inject], shell: RecordingShell()) { _, _ in }
        let script = setup.issueScript(publicKey: "ecdsa-sha2-nistp256 AAAA synesthesia@mac")
        #expect(script.contains("'sudo' '-u' 'someone-else' '-H' 'env' 'MEEP_HOME=/Users/someone-else/.meep' '/usr/local/lib/meep/meep' 'trust' 'issue' \"$d/synesthesia.pub\""))
        #expect(script.contains("'--permission' 'meep.daemon.observe' '--permission' 'meep.daemon.inject' '--out' \"$d/credential\""))
        #expect(script.contains("chown -R 'someone-else' \"$d\""))
        #expect(script.hasSuffix("rm -rf \"$d\""))
        // Its credential is kept beside Synesthesia's key, for the Secure Enclave key to present.
        let keys = try folder()
        let kept = try LocalSetup(check: check, permissions: [.observe], keys: keys, shell: RecordingShell()) { _, _ in }
            .keep(issuedFrom: "Issued it.\n" + (try String(contentsOf: Self.fixtures.appendingPathComponent("tester-cert.pub"), encoding: .utf8)))
        #expect(kept.certificate == keys.appendingPathComponent("someone-else-daemon.credential").path)
        #expect(kept.key == .enclave(keys.appendingPathComponent("synesthesia.enclave").path))
    }

    @Test func sharingInstallsItAgainWithTheGroupKeepingItsOtherWords() {
        let check = LocalDaemonCheck(daemon: Self.meeps, socket: .closed(owner: "someone-else"), group: "staff", isMember: true, credentials: [])
        let script = LocalSetup(check: check, permissions: [.observe], shell: RecordingShell()) { _, _ in }.shareScript(group: "staff")
        #expect(script.contains("dseditgroup -o edit -a 'someone-else' -t user 'staff'"))
        #expect(script.contains("'/usr/local/lib/meep/meep' 'daemon' 'install' '--system' '--user' 'someone-else' '--socket-group' 'staff' 'busy.meep'"))
        // staff is there already, so it isn't made.
        #expect(!script.contains("-o create"))
    }

    @Test func aShellWordWithAQuoteStaysOneWord() {
        #expect(LocalSetup.quoted("it's") == #"'it'\''s'"#)
        #expect(SystemShell.quoted(#"say "hi" \ there"#) == #""say \"hi\" \\ there""#)
    }
}
#endif
