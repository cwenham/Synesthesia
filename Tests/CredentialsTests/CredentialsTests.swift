import CryptoKit
import Foundation
import Testing
@testable import Credentials

/// The fixtures are throwaway keys made with ssh-keygen for these tests: an Ed25519 key and a P-256 key, each with a
/// credential from a test authority, an SSH signature ssh-keygen made of `message.txt`, and a key with a passphrase. None is trusted
/// anywhere.
struct CredentialsTests {
    static func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
    }

    @Test func aCredentialSaysWhoItIsAndWhatItHolds() throws {
        let credential = try Credential(contentsOf: Self.fixture("tester-cert.pub"))
        #expect(credential.keyID == "tester")
        #expect(credential.serial == 7)
        #expect(credential.isUser)
        #expect(credential.principals == ["tester"])
        #expect(Set(credential.permissions) == ["meep.daemon.observe", "meep.daemon.inject"])
        #expect(credential.fingerprint == "SHA256:TuiC6oOsgJCMBMEykBb7zigYQshJdGm5jD4agfzldZc")
        #expect(credential.authority == "SHA256:gcyB5LuMllQjSXkC3r3B5HAtd6+zft+a13h2zkejrnU")
        #expect(credential.validBefore != nil)
        #expect(credential.problem(at: Date(timeIntervalSince1970: 1_800_000_000)) == nil)
        #expect(credential.problem(at: Date(timeIntervalSince1970: 2_200_000_000))?.hasPrefix("It expired") == true)
        // The key it certifies is the .pub beside it.
        let pub = try String(contentsOf: Self.fixture("tester.pub"), encoding: .utf8).split(separator: " ")[1]
        #expect(credential.publicKey == Data(base64Encoded: String(pub)))
    }

    @Test func aP256CredentialThatNeverExpiresReads() throws {
        let credential = try Credential(contentsOf: Self.fixture("tester-p256-cert.pub"))
        #expect(credential.keyType == "ecdsa-sha2-nistp256")
        #expect(credential.validBefore == nil)
        #expect(credential.permissions == ["meep.daemon.observe"])
    }

    @Test func aPublicKeyIsntTakenForACredential() {
        #expect {
            try Credential(contentsOf: Self.fixture("tester.pub"))
        } throws: { error in
            (error as? CredentialError)?.localizedDescription.contains("not a certificate") == true
        }
    }

    /// CryptoKit's Ed25519 signatures are randomised, so the two aren't the same bytes: everything before the
    /// signature is, and each signature verifies by the same check, which ssh-keygen's passing shows is OpenSSH's.
    @Test func anEd25519SignatureIsLaidOutAsSSHKeygensAndVerifies() async throws {
        let signer = try InProcessKey(contentsOf: Self.fixture("tester"))
        let identity = ClientIdentity(credential: try Credential(contentsOf: Self.fixture("tester-cert.pub")), signer: signer)
        let message = try Data(contentsOf: Self.fixture("message.txt"))
        let armored = try String(contentsOf: Self.fixture("message.txt.sig"), encoding: .utf8)
        let theirs = try #require(Data(base64Encoded: armored.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()))
        let ours = try await identity.sshSignature(of: message, namespace: "meep-request")
        #expect(ours.count == theirs.count)
        #expect(ours.prefix(ours.count - 64) == theirs.prefix(theirs.count - 64))
        guard case .ed25519(let key) = signer.key else { Issue.record("Not an Ed25519 key"); return }
        #expect(try Self.verifies(theirs, base: message, key: key.publicKey, namespace: "meep-request"))
        #expect(try Self.verifies(ours, base: message, key: key.publicKey, namespace: "meep-request"))
        #expect(try !Self.verifies(ours, base: Data("another".utf8), key: key.publicKey, namespace: "meep-request"))
    }

    @Test func aP256SignatureVerifies() async throws {
        let signer = try InProcessKey(contentsOf: Self.fixture("tester-p256"))
        let credential = try Credential(contentsOf: Self.fixture("tester-p256-cert.pub"))
        #expect(signer.publicKey == credential.publicKey)
        let blob = try await signer.sign(Data("data".utf8), publicKey: credential.publicKey)
        var reader = SSHReader(blob)
        #expect(try reader.string() == "ecdsa-sha2-nistp256")
        var numbers = SSHReader(try reader.data())
        func scalar(_ data: Data) -> Data {
            var bytes = Data(data.drop { $0 == 0 })
            while bytes.count < 32 { bytes.insert(0, at: 0) }
            return bytes
        }
        let raw = scalar(try numbers.data()) + scalar(try numbers.data())
        guard case .p256(let key) = signer.key else { Issue.record("Not a P-256 key"); return }
        #expect(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: raw), for: Data("data".utf8)))
    }

    @Test func aKeyWithAPassphraseSendsYouToSSHAgent() {
        #expect {
            try InProcessKey(contentsOf: Self.fixture("locked"))
        } throws: { error in
            (error as? CredentialError)?.localizedDescription.contains("ssh-agent") == true
        }
    }

    @Test func aKeyFileForAnotherKeyWontSign() async throws {
        let signer = try InProcessKey(contentsOf: Self.fixture("tester-p256"))
        let other = try Credential(contentsOf: Self.fixture("tester-cert.pub"))
        await #expect(throws: CredentialError.self) { try await signer.sign(Data(), publicKey: other.publicKey) }
    }

    /// The signature base is RFC 9421's, as Meep2's `docs/clients.md` lays it out, and the signature verifies over it.
    @Test func aRequestsHeadersPresentTheCredentialAndSignTheBase() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let signer = InProcessKey(ed25519: key)
        let credential = try Credential(contentsOf: Self.fixture("tester-cert.pub"))
        // A credential for another key can't sign; a matching one is built by swapping in this key's public half.
        let identity = ClientIdentity(credential: try Self.credential(credential, withKey: signer.publicKey), signer: signer)
        let headers = try await identity.headers(
            for: SignedRequest(method: "get", authority: "LocalHost", path: "/ws"), now: Date(timeIntervalSince1970: 1_764_280_000), nonce: "9b1c2e"
        )
        let parameters = #"("@method" "@authority" "@path" "@query");created=1764280000;nonce="9b1c2e";keyid="\#(identity.credential.fingerprint)""#
        #expect(headers["Signature-Input"] == "meep=" + parameters)
        #expect(headers["Meep-Credential"]?.hasPrefix("ssh-ed25519-cert-v01@openssh.com ") == true)
        #expect(headers["Content-Digest"] == nil)
        let base = """
            "@method": GET
            "@authority": localhost
            "@path": /ws
            "@query": ?
            "@signature-params": \(parameters)
            """
        let signature = try #require(headers["Signature"].flatMap { Data(base64Encoded: String($0.dropFirst(6).dropLast())) })
        #expect(try Self.verifies(signature, base: Data(base.utf8), key: key.publicKey, namespace: "meep-request"))

        let withBody = try await identity.headers(for: SignedRequest(method: "POST", authority: "localhost", path: "/pipelines", body: Data("{}".utf8)))
        #expect(withBody["Content-Digest"] == "sha-256=:RBNvo1WzZ4oRRq0W9+hknpT7T8If536DEMBg9hyq/4o=:")
        #expect(withBody["Signature-Input"]?.contains(#""@query" "content-digest")"#) == true)
    }

    // MARK: Helpers

    /// Checks an SSHSIG made with an Ed25519 key, as OpenSSH's PROTOCOL.sshsig says.
    static func verifies(_ sshsig: Data, base: Data, key: Curve25519.Signing.PublicKey, namespace: String) throws -> Bool {
        guard sshsig.starts(with: Data("SSHSIG".utf8)) else { return false }
        var reader = SSHReader(sshsig.dropFirst(6))
        guard try reader.uint32() == 1, try reader.data() == SSHKeys.ed25519(key), try reader.string() == namespace else { return false }
        _ = try reader.data()
        guard try reader.string() == "sha512" else { return false }
        var signature = SSHReader(try reader.data())
        guard try signature.string() == "ssh-ed25519" else { return false }
        var signed = SSHWriter()
        signed.raw(Data("SSHSIG".utf8))
        signed.string(namespace)
        signed.string(Data())
        signed.string("sha512")
        signed.string(Data(SHA512.hash(data: base)))
        return key.isValidSignature(try signature.data(), for: signed.data)
    }

    /// The credential with another Ed25519 key in it, unsigned: enough to test signing, which doesn't check the
    /// authority's signature.
    static func credential(_ credential: Credential, withKey key: Data) throws -> Credential {
        var keyReader = SSHReader(key)
        _ = try keyReader.string()
        let raw = try keyReader.data()
        var reader = SSHReader(credential.blob)
        var writer = SSHWriter()
        writer.string(try reader.string())
        writer.string(try reader.data())
        _ = try reader.data()
        writer.string(raw)
        writer.raw(credential.blob.suffix(from: credential.blob.startIndex + reader.offset))
        return try Credential(blob: writer.data)
    }
}
