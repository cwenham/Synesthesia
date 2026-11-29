import CryptoKit
import Foundation

/// A Meep credential: an OpenSSH user certificate whose `name@meep` extensions are the permissions it holds
/// (Meep2's `docs/clients.md`), as its `-cert.pub` file has it.
public struct Credential: Sendable, Equatable {
    /// The certificate's type, such as `ssh-ed25519-cert-v01@openssh.com`.
    public let type: String
    /// The certificate, as the `Meep-Credential` header carries it after its type.
    public let blob: Data
    /// The key it certifies, in SSH's wire form: what signs, and what ssh-agent knows it by.
    public let publicKey: Data
    /// The key's type, such as `ssh-ed25519`.
    public let keyType: String
    public let serial: UInt64
    /// Who it says it is, as `meep daemon client` and `meep trust issue` set it: the name the daemon calls the client.
    public let keyID: String
    public let principals: [String]
    public let validAfter: Date
    /// Nil when it never expires.
    public let validBefore: Date?
    /// The permissions it carries, from its `name@meep` extensions, such as `meep.daemon.observe`.
    public let permissions: [String]
    /// The fingerprint of the authority that signed it, as `ssh-keygen -l` prints one.
    public let authority: String
    /// Whether it's a user's certificate; a host's can't be a credential.
    public let isUser: Bool

    /// The fingerprint of its key, as `ssh-keygen -l` prints one, and as a signature's `keyid` gives it.
    public var fingerprint: String { Self.fingerprint(of: publicKey) }

    /// The `Meep-Credential` header: its type and the certificate in base64, as its file has them.
    public var header: String { "\(type) \(blob.base64EncodedString())" }

    /// Reads a credential from a `-cert.pub` file's text: its type, its base64, and perhaps a comment.
    public init(text: String) throws {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard let encoded = parts.first(where: { $0.count > 40 }), let blob = Data(base64Encoded: String(encoded)) else {
            throw CredentialError.unreadable("It isn't an OpenSSH certificate: a credential's file has its type, then the certificate in base64.")
        }
        try self.init(blob: blob)
    }

    /// Reads a credential from its `-cert.pub` file.
    public init(contentsOf url: URL) throws {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw CredentialError.unreadable("Couldn't read \(url.path): \(error.localizedDescription)")
        }
        do {
            try self.init(text: text)
        } catch CredentialError.unreadable(let reason) {
            throw CredentialError.unreadable("\(url.lastPathComponent): \(reason)")
        }
    }

    /// Reads a credential from the certificate in SSH's wire form.
    public init(blob: Data) throws {
        var reader = SSHReader(blob)
        let type = try reader.string()
        guard let keyType = Self.keyTypes[type] else {
            if type.hasPrefix("ssh-") || type.hasPrefix("ecdsa-") || type.hasPrefix("sk-") {
                throw CredentialError.unreadable("It's a \(type) key, not a certificate. A credential is a key signed by an authority, as meep trust issue makes: the -cert.pub file beside the .pub.")
            }
            throw CredentialError.unreadable("It's a \(type), which isn't a certificate Synesthesia knows.")
        }
        _ = try reader.data()  // nonce
        let keyStart = reader.offset
        switch keyType {
        case "ssh-ed25519":
            _ = try reader.data()
        case "sk-ssh-ed25519@openssh.com":
            _ = try reader.data()
            _ = try reader.data()
        case "ssh-rsa":
            _ = try reader.data()
            _ = try reader.data()
        case "sk-ecdsa-sha2-nistp256@openssh.com":
            _ = try reader.data()
            _ = try reader.data()
            _ = try reader.data()
        default:  // ecdsa-sha2-nistp…
            _ = try reader.data()
            _ = try reader.data()
        }
        let keyFields = Data(Array(blob)[keyStart..<reader.offset])
        var key = SSHWriter()
        key.string(keyType)
        key.raw(keyFields)
        let serial = try reader.uint64()
        let certificateType = try reader.uint32()
        let keyID = try reader.string()
        var principalReader = SSHReader(try reader.data())
        var principals: [String] = []
        while !principalReader.atEnd { principals.append(try principalReader.string()) }
        let after = try reader.uint64()
        let before = try reader.uint64()
        _ = try reader.data()  // critical options
        var extensionReader = SSHReader(try reader.data())
        var permissions: [String] = []
        while !extensionReader.atEnd {
            let name = try extensionReader.string()
            _ = try extensionReader.data()
            if name.hasSuffix("@meep") { permissions.append(String(name.dropLast(5))) }
        }
        _ = try reader.data()  // reserved
        let signatureKey = try reader.data()

        self.type = type
        self.blob = blob
        publicKey = key.data
        self.keyType = keyType
        self.serial = serial
        isUser = certificateType == 1
        self.keyID = keyID
        self.principals = principals
        validAfter = Date(timeIntervalSince1970: TimeInterval(min(after, UInt64(Int64.max))))
        validBefore = before == UInt64.max ? nil : Date(timeIntervalSince1970: TimeInterval(before))
        self.permissions = permissions
        authority = Self.fingerprint(of: signatureKey)
    }

    /// The SHA-256 fingerprint of a key in SSH's wire form: `SHA256:` and base64 without padding.
    public static func fingerprint(of key: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// Whether it's in date at `now`, and if not, why, for people.
    public func problem(at now: Date = Date()) -> String? {
        if !isUser { return "It's a host's certificate, and a credential must be a user's." }
        if now < validAfter { return "It isn't valid until \(validAfter.formatted(date: .abbreviated, time: .shortened))." }
        if let validBefore, now >= validBefore { return "It expired on \(validBefore.formatted(date: .abbreviated, time: .shortened))." }
        return nil
    }

    /// Each certificate type Synesthesia reads, with the type of the key it certifies.
    static let keyTypes = [
        "ssh-ed25519-cert-v01@openssh.com": "ssh-ed25519",
        "sk-ssh-ed25519-cert-v01@openssh.com": "sk-ssh-ed25519@openssh.com",
        "ecdsa-sha2-nistp256-cert-v01@openssh.com": "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp384-cert-v01@openssh.com": "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp521-cert-v01@openssh.com": "ecdsa-sha2-nistp521",
        "sk-ecdsa-sha2-nistp256-cert-v01@openssh.com": "sk-ecdsa-sha2-nistp256@openssh.com",
        "ssh-rsa-cert-v01@openssh.com": "ssh-rsa",
    ]
}
