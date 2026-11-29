import Foundation

/// Which credential Synesthesia presents to a daemon, and where its key is: what's kept for each host.
public struct CredentialChoice: Codable, Sendable, Equatable {
    /// Where the credential's key is.
    public enum Key: Codable, Sendable, Equatable {
        /// ssh-agent holds it, at `$SSH_AUTH_SOCK` or the socket given: a key with a passphrase, or one in an agent
        /// that keeps keys in the Secure Enclave or on a security key.
        case agent(socket: String?)
        /// An OpenSSH key file without a passphrase, as `meep daemon client` makes.
        case file(String)
        /// A key Synesthesia made in this Mac's Secure Enclave, kept as the Enclave's handle in this file.
        case enclave(String)

        /// What it's called in settings.
        public var summary: String {
            switch self {
            case .agent(let socket): socket.map { "ssh-agent at \($0)" } ?? "ssh-agent"
            case .file(let path): (path as NSString).abbreviatingWithTildeInPath
            case .enclave: "this Mac's Secure Enclave"
            }
        }
    }

    /// The credential's file: `-cert.pub`, as `meep daemon client` and `ssh-keygen` name it, or `.credential`, as
    /// `meep trust issue` does.
    public var certificate: String
    public var key: Key

    public init(certificate: String, key: Key) {
        self.certificate = certificate
        self.key = key
    }

    /// The key file beside a credential, as `meep daemon client`, `meep trust issue` and `ssh-keygen` name them:
    /// `name` beside `name-cert.pub` or `name.credential`, if it's there.
    public static func keyFile(besides certificate: String) -> String? {
        let path = (certificate as NSString).expandingTildeInPath
        guard let suffix = ["-cert.pub", ".credential"].first(where: path.hasSuffix) else { return nil }
        let key = String(path.dropLast(suffix.count))
        return FileManager.default.fileExists(atPath: key) ? key : nil
    }

    /// The credential, read from its file.
    public func credential() throws -> Credential {
        try Credential(contentsOf: URL(fileURLWithPath: (certificate as NSString).expandingTildeInPath))
    }

    /// The credential with what signs for it. Reading the key may fail on its own, as when it has a passphrase.
    public func identity() throws -> ClientIdentity {
        let credential = try credential()
        let signer: any SSHKeySigner
        switch key {
        case .agent(let socket):
            signer = AgentKey(socketPath: socket)
        case .file(let path):
            signer = try InProcessKey(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        case .enclave(let path):
            signer = try EnclaveKey(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        return ClientIdentity(credential: credential, signer: signer)
    }
}

extension EnclaveKey {
    /// Reads the Enclave's handle for a key from where ``save(to:)`` put it.
    public init(contentsOf url: URL) throws {
        do {
            self.init(dataRepresentation: try Data(contentsOf: url))
        } catch {
            throw CredentialError.cannotSign("Couldn't read the Secure Enclave key's handle at \(url.path): \(error.localizedDescription)")
        }
    }

    /// Keeps the Enclave's handle at `url`, readable only by this user, and its public half beside it as a `.pub`
    /// file, for `meep trust issue`. Returns the `.pub` file's path.
    @discardableResult
    public func save(to url: URL, comment: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try dataRepresentation.write(to: url, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let pub = url.deletingPathExtension().appendingPathExtension("pub")
        try (SSHKeys.publicKeyLine(try publicKey(), comment: comment) + "\n").write(to: pub, atomically: true, encoding: .utf8)
        return pub
    }
}
