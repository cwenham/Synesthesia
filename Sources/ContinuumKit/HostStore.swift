import Credentials
import Foundation
import Transport

/// The hosts the person has added, the budget each host's connection keeps to, and the credential Synesthesia
/// presents to each, kept in Application Support (design, section 9, "Storage") as JSON.
public struct HostStore: Codable, Sendable, Equatable {
    /// A host the person added: on another machine, or another daemon on this one.
    public struct Remote: Codable, Sendable, Equatable {
        /// The name in its addresses: `meep://<name>/…`.
        public var name: String
        public var title: String
        public var reach: Reach
        /// Bytes a second; nil for no limit.
        public var budget: Double?

        public init(name: String, title: String, reach: Reach, budget: Double?) {
            self.name = name
            self.title = title
            self.reach = reach
            self.budget = budget
        }

        enum CodingKeys: String, CodingKey {
            case name, title, reach, budget, target
        }

        /// Reads a host kept before it could be reached over TLS, whose SSH target was kept as `target`.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            title = try c.decode(String.self, forKey: .title)
            budget = try c.decodeIfPresent(Double.self, forKey: .budget)
            if let reach = try c.decodeIfPresent(Reach.self, forKey: .reach) {
                self.reach = reach
            } else {
                reach = .ssh(try c.decode(SSHTarget.self, forKey: .target))
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(title, forKey: .title)
            try c.encode(reach, forKey: .reach)
            try c.encodeIfPresent(budget, forKey: .budget)
        }
    }

    /// How a host on another machine is reached.
    public enum Reach: Codable, Sendable, Equatable {
        /// Its daemon's socket, forwarded over SSH: the daemon sees the SSH user, its own user needing no credential.
        case ssh(SSHTarget)
        /// Its daemon's `listen` address, over TLS, which always needs a credential.
        case https(HTTPSTarget)
        /// Another daemon on this Mac, at its socket: one shared with a group the person is in, which needs a
        /// credential, or the person's own at another Meep folder.
        case socket(path: String)
    }

    public var remotes: [Remote] = []
    /// Budgets the person set for the hosts that aren't added, such as `local`, by name. A budget of 0 is none.
    public var budgets: [String: Double] = [:]
    /// The credential to present to each host, by name, `local` included. A host without one is reached as the
    /// daemon's own user, which only works over its socket.
    public var credentials: [String: CredentialChoice] = [:]
    /// Whether to follow the person's own daemon on this Mac, at `$MEEP_HOME/daemon/meep.sock` or
    /// `~/.meep/daemon/meep.sock`, as the host `local`. A new store doesn't, so the first run asks; one kept before this
    /// could be chosen did.
    public var followsLocal: Bool
    /// What `local` is called on screen, if the person named it.
    public var localTitle: String?

    public init(
        remotes: [Remote] = [], budgets: [String: Double] = [:], credentials: [String: CredentialChoice] = [:], followsLocal: Bool = false,
        localTitle: String? = nil
    ) {
        self.remotes = remotes
        self.budgets = budgets
        self.credentials = credentials
        self.followsLocal = followsLocal
        self.localTitle = localTitle
    }

    enum CodingKeys: String, CodingKey {
        case remotes, budgets, credentials, followsLocal, localTitle
    }

    /// Reads a store from before credentials were kept, or before following this Mac's own daemon was a choice, when
    /// it always was.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remotes = try c.decodeIfPresent([Remote].self, forKey: .remotes) ?? []
        budgets = try c.decodeIfPresent([String: Double].self, forKey: .budgets) ?? [:]
        credentials = try c.decodeIfPresent([String: CredentialChoice].self, forKey: .credentials) ?? [:]
        followsLocal = try c.decodeIfPresent(Bool.self, forKey: .followsLocal) ?? true
        localTitle = try c.decodeIfPresent(String.self, forKey: .localTitle)
    }

    /// Whether any host is followed: none on the first run, or after the person has deleted them all.
    public var isEmpty: Bool { remotes.isEmpty && !followsLocal }

    /// The name of the host `local`, the person's own daemon on this Mac.
    public static let localName = "local"

    /// Where Synesthesia keeps its key's handle, the credentials it was issued and the certificates it trusts: a `keys`
    /// folder beside the hosts file.
    public static var keysFolder: URL {
        defaultURL.deletingLastPathComponent().appendingPathComponent("keys", isDirectory: true)
    }

    /// Synesthesia's one key in this Mac's Secure Enclave, made once and presented to every host that issues it a
    /// credential; and its `.pub` beside it.
    public static var enclaveKey: URL { keysFolder.appendingPathComponent("synesthesia.enclave") }

    /// `$SYNESTHESIA_HOSTS`, or `~/Library/Application Support/Synesthesia/hosts.json`.
    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["SYNESTHESIA_HOSTS"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Synesthesia/hosts.json")
    }

    /// What's kept at `url`, or nothing if there's nothing there yet or it can't be read.
    public static func load(from url: URL = defaultURL) -> HostStore {
        guard let data = try? Data(contentsOf: url), let store = try? JSONDecoder().decode(HostStore.self, from: data) else { return HostStore() }
        return store
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// A name for a new host's addresses, from what it's called: lower case, with dashes, not one already taken.
    public static func name(for title: String, taken: Set<String>) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        var base = String(title.lowercased().map { allowed.contains($0) ? $0 : "-" })
        while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "host" }
        var name = base
        var number = 2
        while taken.contains(name) {
            name = "\(base)-\(number)"
            number += 1
        }
        return name
    }
}

/// A daemon's `listen` address, and how to make the TLS connection to it (Meep2's `docs/clients.md`, "Another
/// machine").
public struct HTTPSTarget: Codable, Sendable, Equatable, Hashable, CustomStringConvertible {
    /// `https://host:port`.
    public var address: String
    /// A PEM or DER file of the certificate to trust the daemon's by: its authority's, or its own. Nil for the
    /// system's roots.
    public var daemonCertificate: String?
    /// The client certificate to show, for a daemon with `client-certificate = "required"`: an identity in the
    /// person's Keychain, by its certificate's SHA-256.
    public var clientCertificate: String?
    /// What that certificate is called, as Keychain Access shows it.
    public var clientCertificateName: String?
    /// Or a PKCS #12 file holding the client certificate and its key, whose passphrase is kept in the Keychain
    /// (``Passphrases``).
    public var clientCertificateFile: String?

    public init(
        address: String, daemonCertificate: String? = nil, clientCertificate: String? = nil, clientCertificateName: String? = nil,
        clientCertificateFile: String? = nil
    ) {
        self.address = address
        self.daemonCertificate = daemonCertificate
        self.clientCertificate = clientCertificate
        self.clientCertificateName = clientCertificateName
        self.clientCertificateFile = clientCertificateFile
    }

    public var description: String { address }

    /// The address as a URL, if it's an `https://` one with a host.
    public var url: URL? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
        return url
    }

    /// The TLS settings it says: the certificate to trust the daemon's by, and the client certificate from the
    /// Keychain.
    public func tls() throws -> TLSSettings {
        var settings = TLSSettings()
        if let daemonCertificate, !daemonCertificate.isEmpty {
            settings.anchors = try Certificates.read(URL(fileURLWithPath: (daemonCertificate as NSString).expandingTildeInPath))
        }
        if let file = clientCertificateFile, !file.isEmpty {
            let path = (file as NSString).expandingTildeInPath
            guard let passphrase = Passphrases.passphrase(for: path) else {
                throw TransportError.failed("There's no passphrase kept for \((file as NSString).lastPathComponent). Enter it in the host's credential settings.")
            }
            settings.identity = try Certificates.identity(pkcs12: URL(fileURLWithPath: path), password: passphrase)
        } else if let clientCertificate {
            guard let identity = Certificates.identity(clientCertificate) else {
                throw TransportError.failed("The client certificate \(clientCertificateName ?? clientCertificate) isn't in the Keychain any more. Choose another.")
            }
            settings.identity = identity
        }
        return settings
    }
}
