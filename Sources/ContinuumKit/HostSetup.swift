#if os(macOS)
import Credentials
import Foundation
import MeepClient
import Transport

/// Sets a host up for Synesthesia on the person's behalf, through SSH (the settings' Auto tab): asks the host's `meep`
/// to issue a credential for Synesthesia's key in this Mac's Secure Enclave, and for a daemon reached over TLS, trusts
/// its certificate, checked against the one its own `meep` says it serves, and makes the daemon trust Synesthesia's client
/// certificate. What it can't do without the host's own `meep`, it doesn't.
public struct HostSetup: Sendable {
    /// The host's name in its addresses, for naming what's kept for it.
    public var hostName: String
    /// How to reach the host's machine with ssh, and run its `meep`.
    public var ssh: SSHTarget
    /// What the credential holds: observe, and inject, control or saved state if asked.
    public var permissions: CredentialGrant
    /// The daemon's TLS address, when it's reached that way, to trust its certificate and show it a client certificate. With
    /// an empty address, the daemon is asked for one.
    public var tls: HTTPSTarget?
    /// Where keys, credentials and certificates are kept.
    public var keys: URL
    public var tunnels: SSHTunnelProvider

    public init(
        hostName: String, ssh: SSHTarget, permissions: CredentialGrant, tls: HTTPSTarget? = nil,
        keys: URL = HostStore.keysFolder, tunnels: SSHTunnelProvider = SSHTunnelProvider()
    ) {
        self.hostName = hostName
        self.ssh = ssh
        self.permissions = permissions
        self.tls = tls
        self.keys = keys
        self.tunnels = tunnels
    }

    /// What setting it up gave: the credential to present, and for TLS, how to make the connection.
    public struct Outcome: Sendable, Equatable {
        public var credential: CredentialChoice
        public var https: HTTPSTarget?
    }

    /// Does each step, saying what it's doing through `progress`, and stops at the first that fails, saying why.
    public func run(progress: @escaping @Sendable (String) -> Void) async throws -> Outcome {
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        // First, since it can turn out there's nowhere to connect, before anything is changed there.
        var https = tls
        var listener: DaemonListener?
        if var target = tls {
            listener = try await self.listener(progress: progress)
            try await trustDaemon(&target, as: listener, progress: progress)
            https = target
        }
        let key = try synesthesiasKey(progress: progress)
        progress("Asking meep on \(ssh.description) to issue a credential for it, holding \(permissions.words)…")
        let text = try await tunnels.run(issueCommand, on: ssh, input: Data(SSHKeys.publicKeyLine(try key.publicKey(), comment: Self.keyID).utf8))
        let credential = try Credential(text: text)
        guard credential.publicKey == (try key.publicKey()) else {
            throw CredentialError.unreadable("\(ssh.description) issued a credential for another key.")
        }
        let file = keys.appendingPathComponent("\(hostName).credential")
        try text.write(to: file, atomically: true, encoding: .utf8)
        progress("Issued \(credential.keyID) a credential, serial \(credential.serial).")
        let choice = CredentialChoice(certificate: file.path, key: .enclave(enclaveKey.path))
        guard var target = https else { return Outcome(credential: choice, https: nil) }
        if listener?.needsNoClientCertificate != true { try await showClientCertificate(&target, progress: progress) }
        return Outcome(credential: choice, https: target)
    }

    /// Where Synesthesia's one key's handle is kept.
    var enclaveKey: URL { keys.appendingPathComponent(HostStore.enclaveKey.lastPathComponent) }

    /// Synesthesia's one key in the Secure Enclave, made the first time it's needed.
    func synesthesiasKey(progress: @Sendable (String) -> Void) throws -> EnclaveKey {
        let url = enclaveKey
        if FileManager.default.fileExists(atPath: url.path) { return try EnclaveKey(contentsOf: url) }
        progress("Making Synesthesia's key in this Mac's Secure Enclave…")
        let key = try EnclaveKey.make()
        try key.save(to: url, comment: Self.keyID)
        return key
    }

    /// What the daemon takes clients at over TLS and the certificate it shows them, as its own `meep` says. Nil when that's
    /// too old to say.
    func listener(progress: @Sendable (String) -> Void) async throws -> DaemonListener? {
        progress("Asking meep on \(ssh.description) where its daemon listens…")
        let said = try await tunnels.run("\(ssh.meepCommand) --version", on: ssh)
        guard MeepVersion(printed: said)?.isAtLeast(DaemonListener.since) == true else { return nil }
        let json = try await tunnels.run("\(ssh.meepCommand) daemon listener --json", on: ssh)
        do {
            return try JSONDecoder().decode(DaemonListener.self, from: Data(json.utf8))
        } catch {
            throw TransportError.failed("What meep daemon listener on \(ssh.description) said couldn't be read: \(json.prefix(200))")
        }
    }

    /// Trusts the daemon's certificate, keeping it beside the credential: when `listener` says which it is, only that one,
    /// and otherwise as it's first shown. Finds the daemon's address, if there's none yet.
    func trustDaemon(_ https: inout HTTPSTarget, as listener: DaemonListener? = nil, progress: @Sendable (String) -> Void) async throws {
        if let listener, listener.listen == nil, listener.isServing || https.address.isEmpty {
            throw TransportError.failed("The daemon on \(ssh.description) doesn't take clients over TLS. Give it listen, certificate and key in its daemon.meep and start it again, or add it through SSH instead.")
        }
        // Settings that have no listen may not be those the daemon was started with.
        let known = listener?.fingerprint == nil ? nil : listener
        if https.address.isEmpty {
            guard let known else {
                throw TransportError.failed("The meep on \(ssh.description) is too old to say where its daemon listens. Give its address, such as https://host:7380.")
            }
            https.address = try await address(of: known, progress: progress)
        }
        guard let url = https.url, let host = url.host() else { throw TransportError.failed("\(https.address) isn't an https:// address.") }
        let port = url.port ?? 443
        progress("Reading the certificate \(host):\(port) shows…")
        let shown = try await Certificates.shown(by: host, port: port)
        let fingerprint = Certificates.fingerprint(shown[0])
        if let known, !known.has(fingerprint) {
            throw TransportError.failed(
                "\(host):\(port) shows a certificate that isn't the daemon's, so nothing was trusted. It shows SHA-256 \(fingerprint.prefix(16))…, and meep on \(ssh.description) says the daemon's is \((known.fingerprint ?? "").lowercased().prefix(16))…. "
                    + (known.isServing ? "Something else may be answering there: check the address."
                        : "Something else may be answering there, or the daemon may have started before its certificate was changed: start it again, or check the address."))
        }
        let file = keys.appendingPathComponent("\(hostName)-daemon.pem")
        // With the rest of its chain, if it sends it, so another certificate from the same authority will do.
        try shown.map(Certificates.pem).joined().write(to: file, atomically: true, encoding: .utf8)
        https.daemonCertificate = file.path
        progress(known == nil ? "Trusting it as first shown, since the meep there is too old to say which it should be: SHA-256 \(fingerprint.prefix(16))…"
            : "Trusting it: it's the one meep there says is its daemon's, SHA-256 \(fingerprint.prefix(16))….")
    }

    /// The first of the daemon's addresses that answers here with its certificate, by a name the certificate is for.
    private func address(of listener: DaemonListener, progress: @Sendable (String) -> Void) async throws -> String {
        var tried: [String] = []
        for url in listener.candidates(reachedBy: ssh.destination) {
            guard let host = url.host(), let port = url.port else { continue }
            progress("Trying \(url.absoluteString)…")
            do {
                let shown = try await Certificates.shown(by: host, port: port, within: 5)
                if !listener.has(Certificates.fingerprint(shown[0])) {
                    tried.append("\(url.absoluteString) shows another certificate.")
                } else if let problem = Certificates.problem(with: shown, for: host) {
                    tried.append("\(url.absoluteString) shows the daemon's certificate, but it can't be used by that name: \(problem)")
                } else {
                    return url.absoluteString
                }
            } catch {
                tried.append("\(url.absoluteString) didn't answer: \(error.localizedDescription)")
            }
        }
        throw TransportError.failed((["None of the addresses the daemon gave can be used from here. Give one that can, or add it through SSH instead."] + tried).joined(separator: "\n"))
    }

    /// Makes Synesthesia's client certificate the first time, in the Keychain, and adds it to the daemon's trust store
    /// as a root, so a daemon with `client-certificate = "required"` admits it.
    func showClientCertificate(_ https: inout HTTPSTarget, progress: @Sendable (String) -> Void) async throws {
        let pemFile = keys.appendingPathComponent("synesthesia-client.pem")
        var pem = try? String(contentsOf: pemFile, encoding: .utf8)
        var identity = pem.flatMap { text in try? Certificates.read(text) }.flatMap { der -> Certificates.Identity? in
            let fingerprint = Certificates.fingerprint(der)
            return Certificates.identities().first { $0.fingerprint == fingerprint }
        }
        if identity == nil {
            progress("Making Synesthesia's client certificate, and keeping it in your Keychain…")
            let made = try SelfSignedCertificate.make(commonName: Self.clientName)
            identity = try made.addToKeychain(label: Self.clientName)
            pem = made.pem
            try made.pem.write(to: pemFile, atomically: true, encoding: .utf8)
        }
        guard let identity, let pem else { return }
        progress("Adding it to \(ssh.description)'s trusted roots…")
        try await addRoot(pem, named: Self.rootName(identity.fingerprint))
        https.clientCertificate = identity.fingerprint
        https.clientCertificateName = identity.name
        https.clientCertificateFile = nil
    }

    /// What issues the credential on the host: `meep trust issue` on the public key sent on standard input, printing
    /// the credential, in a folder of its own that's taken away after.
    var issueCommand: String {
        let holds = permissions.names.map { "--permission \($0)" }.joined(separator: " ")
        return #"d=$(mktemp -d) || exit 1; cat > "$d/synesthesia.pub"; "# + ssh.meepCommand
            + #" trust issue "$d/synesthesia.pub" --id \#(Self.keyID) \#(holds) --out "$d/credential" >&2; s=$?; [ $s -eq 0 ] && cat "$d/credential"; rm -rf "$d"; exit $s"#
    }

    /// Adds a certificate to the host's trusted roots, named after it, so a root already there by that name is the
    /// same certificate, as when a host is set up again.
    func addRoot(_ pem: String, named name: String) async throws {
        let command = #"d=$(mktemp -d) || exit 1; cat > "$d/synesthesia.pem"; "# + ssh.meepCommand
            + #" trust add-root "$d/synesthesia.pem" \#(name) >&2; s=$?; rm -rf "$d"; exit $s"#
        do {
            _ = try await tunnels.run(command, on: ssh, input: Data(pem.utf8))
        } catch let error as TunnelError where error.message.contains("already") {
            return
        }
    }

    /// This Mac's short name, as `scutil` and the host's names give it, in characters a shell needn't quote.
    static var macName: String {
        let name = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "mac"
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return safe.isEmpty ? "mac" : safe
    }

    /// Who the daemon will call Synesthesia: its credential's key ID.
    static var keyID: String { "synesthesia@\(macName)" }
    static var clientName: String { "Synesthesia on \(macName)" }
    /// The root's name in the host's trust store: this Mac's, and the certificate's fingerprint, so another Mac's or a
    /// new certificate doesn't clash.
    static func rootName(_ fingerprint: String) -> String { "synesthesia-\(macName.lowercased())-\(fingerprint.prefix(8))" }
}

extension Certificates {
    /// The first certificate in PEM text, as DER.
    static func read(_ pem: String) throws -> Data {
        guard let body = pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().first?
            .components(separatedBy: "-----END CERTIFICATE-----").first,
            let der = Data(base64Encoded: body.filter { !$0.isWhitespace }) else {
            throw TransportError.failed("It holds no certificate.")
        }
        return der
    }
}
#endif
