import CryptoKit
import Foundation

/// Something that holds a key and signs with it, giving SSH's signature blob (`string type, string signature`).
public protocol SSHKeySigner: Sendable {
    /// Signs `data` with the key whose public half is `publicKey`, in SSH's wire form.
    func sign(_ data: Data, publicKey: Data) async throws -> Data
}

/// A credential and the key that proves it's the holder's: what a client presents to a daemon.
public struct ClientIdentity: Sendable {
    public let credential: Credential
    public let signer: any SSHKeySigner

    public init(credential: Credential, signer: any SSHKeySigner) {
        self.credential = credential
        self.signer = signer
    }

    /// An SSH signature (SSHSIG, OpenSSH's `PROTOCOL.sshsig`) of `message` in `namespace`, in its binary form.
    public func sshSignature(of message: Data, namespace: String) async throws -> Data {
        let hash = Data(SHA512.hash(data: message))
        var signed = SSHWriter()
        signed.raw(Data("SSHSIG".utf8))
        signed.string(namespace)
        signed.string(Data())
        signed.string("sha512")
        signed.string(hash)
        let signature = try await signer.sign(signed.data, publicKey: credential.publicKey)
        var whole = SSHWriter()
        whole.raw(Data("SSHSIG".utf8))
        whole.uint32(1)
        whole.string(credential.publicKey)
        whole.string(namespace)
        whole.string(Data())
        whole.string("sha512")
        whole.string(signature)
        return whole.data
    }

    /// The headers that present the credential with a request and sign it, as Meep2's `docs/clients.md` says: an HTTP
    /// Message Signature (RFC 9421) labelled `meep`, an SSHSIG in the `meep-request` namespace.
    public func headers(for request: SignedRequest, now: Date = Date(), nonce: String = SignedRequest.nonce()) async throws -> [String: String] {
        var components = [#""@method""#, #""@authority""#, #""@path""#, #""@query""#]
        var lines = [
            #""@method": \#(request.method.uppercased())"#,
            #""@authority": \#(request.authority.lowercased())"#,
            #""@path": \#(request.path)"#,
            #""@query": \#(request.query.isEmpty ? "?" : "?" + request.query)"#,
        ]
        var headers = ["Meep-Credential": credential.header]
        if let body = request.body {
            let digest = "sha-256=:\(Data(SHA256.hash(data: body)).base64EncodedString()):"
            headers["Content-Digest"] = digest
            components.append(#""content-digest""#)
            lines.append(#""content-digest": \#(digest)"#)
        }
        let parameters = "(\(components.joined(separator: " ")));created=\(Int(now.timeIntervalSince1970));nonce=\"\(nonce)\";keyid=\"\(credential.fingerprint)\""
        lines.append(#""@signature-params": \#(parameters)"#)
        let signature = try await sshSignature(of: Data(lines.joined(separator: "\n").utf8), namespace: "meep-request")
        headers["Signature-Input"] = "meep=" + parameters
        headers["Signature"] = "meep=:\(signature.base64EncodedString()):"
        return headers
    }
}

/// What a request's signature covers.
public struct SignedRequest: Sendable, Equatable {
    public var method: String
    /// The `Host` it's sent with: `localhost` over a daemon's socket, or `host:port` (the port left off when it's the
    /// scheme's own).
    public var authority: String
    public var path: String
    /// Without its `?`; empty for none.
    public var query: String
    public var body: Data?

    public init(method: String, authority: String, path: String, query: String = "", body: Data? = nil) {
        self.method = method
        self.authority = authority
        self.path = path
        self.query = query
        self.body = body
    }

    /// A nonce used once: 16 random bytes in hex.
    public static func nonce() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

// MARK: Signing with a key

/// A key whose private half is in this process: from an unencrypted OpenSSH key file, or made for a test.
public struct InProcessKey: SSHKeySigner {
    enum Key: @unchecked Sendable {
        case ed25519(Curve25519.Signing.PrivateKey)
        case p256(P256.Signing.PrivateKey)
    }

    let key: Key

    public init(ed25519 key: Curve25519.Signing.PrivateKey) {
        self.key = .ed25519(key)
    }

    public init(p256 key: P256.Signing.PrivateKey) {
        self.key = .p256(key)
    }

    /// Reads an OpenSSH private key file (`-----BEGIN OPENSSH PRIVATE KEY-----`) without a passphrase: Ed25519 or
    /// ECDSA on P-256. One with a passphrase is for ssh-agent.
    public init(contentsOf url: URL) throws {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw CredentialError.unreadable("Couldn't read \(url.path): \(error.localizedDescription)")
        }
        try self.init(text: text, named: url.lastPathComponent)
    }

    init(text: String, named name: String) throws {
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard text.contains("BEGIN OPENSSH PRIVATE KEY"), let data = Data(base64Encoded: body) else {
            throw CredentialError.unreadable("\(name) isn't an OpenSSH private key. A credential's key is the file without .pub beside its -cert.pub.")
        }
        let magic = Data("openssh-key-v1\0".utf8)
        guard data.starts(with: magic) else { throw CredentialError.unreadable("\(name) isn't an OpenSSH private key.") }
        var reader = SSHReader(data.dropFirst(magic.count))
        let cipher = try reader.string()
        guard cipher == "none" else {
            throw CredentialError.cannotSign("\(name) has a passphrase, which Synesthesia doesn't ask for. Add it to ssh-agent with ssh-add, and choose ssh-agent for the key.")
        }
        _ = try reader.string()  // kdf
        _ = try reader.data()  // kdf options
        guard try reader.uint32() == 1 else { throw CredentialError.unreadable("\(name) holds more than one key.") }
        _ = try reader.data()  // public key
        var secret = SSHReader(try reader.data())
        let check = try secret.uint32()
        guard try secret.uint32() == check else { throw CredentialError.unreadable("\(name) is damaged: its check numbers differ.") }
        let type = try secret.string()
        switch type {
        case "ssh-ed25519":
            _ = try secret.data()
            let both = try secret.data()
            key = .ed25519(try Curve25519.Signing.PrivateKey(rawRepresentation: both.prefix(32)))
        case "ecdsa-sha2-nistp256":
            _ = try secret.string()
            _ = try secret.data()
            let scalar = try secret.data()
            var padded = Data(scalar.drop { $0 == 0 })
            while padded.count < 32 { padded.insert(0, at: 0) }
            key = .p256(try P256.Signing.PrivateKey(rawRepresentation: padded))
        default:
            throw CredentialError.cannotSign("\(name) is a \(type) key, which Synesthesia can't sign with itself. Add it to ssh-agent with ssh-add, and choose ssh-agent for the key.")
        }
    }

    /// The key's public half in SSH's wire form.
    public var publicKey: Data {
        switch key {
        case .ed25519(let key): SSHKeys.ed25519(key.publicKey)
        case .p256(let key): SSHKeys.p256(key.publicKey)
        }
    }

    public func sign(_ data: Data, publicKey wanted: Data) async throws -> Data {
        guard wanted == publicKey else {
            throw CredentialError.cannotSign("The key file holds another key than the credential's: \(Credential.fingerprint(of: publicKey).prefix(20))…, not \(Credential.fingerprint(of: wanted).prefix(20))….")
        }
        switch key {
        case .ed25519(let key): return SSHKeys.ed25519Signature(try key.signature(for: data))
        case .p256(let key): return SSHKeys.p256Signature(try key.signature(for: data))
        }
    }
}

/// A key made in this Mac's Secure Enclave, which never leaves it: signing asks the Enclave.
public struct EnclaveKey: SSHKeySigner {
    /// What the Enclave gave for the key: only this Mac's Enclave can use it.
    public let dataRepresentation: Data

    public init(dataRepresentation: Data) {
        self.dataRepresentation = dataRepresentation
    }

    /// Makes a new key in the Secure Enclave.
    public static func make() throws -> EnclaveKey {
        guard SecureEnclave.isAvailable else { throw CredentialError.cannotSign("This Mac has no Secure Enclave.") }
        return EnclaveKey(dataRepresentation: try SecureEnclave.P256.Signing.PrivateKey().dataRepresentation)
    }

    private func key() throws -> SecureEnclave.P256.Signing.PrivateKey {
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation)
        } catch {
            throw CredentialError.cannotSign("The Secure Enclave wouldn't use the key: \(error.localizedDescription). A key made on another Mac, or before this Mac was erased, can't be used here.")
        }
    }

    /// Its public half in SSH's wire form, as `ecdsa-sha2-nistp256`.
    public func publicKey() throws -> Data {
        SSHKeys.p256(try key().publicKey)
    }

    public func sign(_ data: Data, publicKey wanted: Data) async throws -> Data {
        let key = try key()
        guard SSHKeys.p256(key.publicKey) == wanted else {
            throw CredentialError.cannotSign("The credential is for another key than Synesthesia's in the Secure Enclave.")
        }
        return SSHKeys.p256Signature(try key.signature(for: data))
    }
}

/// Keys and signatures in SSH's wire form.
public enum SSHKeys {
    public static func ed25519(_ key: Curve25519.Signing.PublicKey) -> Data {
        var writer = SSHWriter()
        writer.string("ssh-ed25519")
        writer.string(key.rawRepresentation)
        return writer.data
    }

    public static func p256(_ key: P256.Signing.PublicKey) -> Data {
        var writer = SSHWriter()
        writer.string("ecdsa-sha2-nistp256")
        writer.string("nistp256")
        writer.string(key.x963Representation)
        return writer.data
    }

    static func ed25519Signature(_ signature: Data) -> Data {
        var writer = SSHWriter()
        writer.string("ssh-ed25519")
        writer.string(signature)
        return writer.data
    }

    static func p256Signature(_ signature: P256.Signing.ECDSASignature) -> Data {
        let raw = signature.rawRepresentation
        var numbers = SSHWriter()
        numbers.mpint(raw.prefix(32))
        numbers.mpint(raw.suffix(32))
        var writer = SSHWriter()
        writer.string("ecdsa-sha2-nistp256")
        writer.string(numbers.data)
        return writer.data
    }

    /// A public key as a `.pub` file has it: its type, its base64 and a comment.
    public static func publicKeyLine(_ key: Data, comment: String) -> String {
        var reader = SSHReader(key)
        let type = (try? reader.string()) ?? "ssh-ed25519"
        return "\(type) \(key.base64EncodedString()) \(comment)"
    }
}
