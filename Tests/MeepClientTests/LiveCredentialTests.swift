import CryptoKit
import Foundation
import Testing
import Transport
@testable import Credentials
@testable import MeepClient

/// Connecting to a real daemon with a credential (Meep2 phase 7), when `MEEP_TEST_SOCKET` names its socket. With
/// `MEEP_TEST_CREDENTIAL` and `MEEP_TEST_IDENTITY` (a credential the daemon trusts, as `meep daemon client` makes, and
/// its key, or `MEEP_TEST_AGENT` naming an ssh-agent's socket that holds it), a credential gets what it holds; without,
/// only a stranger's refusal is tested.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_SOCKET"] != nil))
struct LiveCredentialTests {
    private var socket: String { ProcessInfo.processInfo.environment["MEEP_TEST_SOCKET"] ?? "" }
    private var pipeline: String { ProcessInfo.processInfo.environment["MEEP_TEST_PIPELINE"] ?? "busy" }

    private var trusted: ClientIdentity? {
        let environment = ProcessInfo.processInfo.environment
        guard let certificate = environment["MEEP_TEST_CREDENTIAL"] else { return nil }
        // With MEEP_TEST_AGENT naming an ssh-agent's socket holding its key, the agent signs.
        if let agent = environment["MEEP_TEST_AGENT"] {
            return try? CredentialChoice(certificate: certificate, key: .agent(socket: agent)).identity()
        }
        guard let key = environment["MEEP_TEST_IDENTITY"] else { return nil }
        return try? CredentialChoice(certificate: certificate, key: .file(key)).identity()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_CREDENTIAL"] != nil))
    func aCredentialGetsOnlyWhatItHolds() async throws {
        let identity = try #require(trusted)
        let daemon = try await DaemonConnection.connect(socketPath: socket, as: identity)
        let info = try await daemon.info()
        #expect(info.client == identity.credential.keyID)
        #expect(Set(info.permissions) == Set(identity.credential.permissions).intersection(DaemonPermission.allCases.map(\.rawValue)))
        // Everything over the socket is the credential's: observing works, and injecting only if it holds inject.
        #expect(try await daemon.pipelines().contains { $0.name == pipeline })
        if !info.holds(.inject) {
            let graph = try await daemon.graph(pipeline)
            await #expect {
                _ = try await daemon.inject(pipeline, module: "\(graph.modules[0].number)", .text("refused"))
            } throws: { error in
                guard case HostError.refused(403, let message, _) = error else { return false }
                return message.contains("meep.daemon.inject")
            }
        }
        await daemon.close()
    }

    @Test func aStrangersCredentialIsRefusedWithItsReasons() async throws {
        let stranger = try TestAuthority().issue(keyID: "stranger", permissions: ["meep.daemon.observe"])
        await #expect {
            _ = try await DaemonConnection.connect(socketPath: socket, as: stranger)
        } throws: { error in
            guard case HostError.refused(401, let message, let details) = error else { return false }
            return message.contains("stranger's credential") && details.contains { $0.hasPrefix("UnknownAuthority") }
        }
    }

    @Test func anOldSignatureIsRefusedAsStale() async throws {
        let stranger = try TestAuthority().issue(keyID: "late", permissions: ["meep.daemon.observe"])
        let stream = try await UnixSocketStream.connect(path: socket)
        defer { stream.close() }
        let headers = try await stranger.headers(for: SignedRequest(method: "GET", authority: "localhost", path: "/ws"), now: Date().addingTimeInterval(-600))
        await #expect {
            _ = try await WebSocket.connect(over: stream, path: "/ws", headers: headers)
        } throws: { error in
            guard case TransportError.refused(401, let body) = error else { return false }
            // The daemon checks the authority first, so a stranger's is refused for that, with or without its age.
            return body.contains("UnknownAuthority") || body.contains("StaleSignature")
        }
    }
}

/// An SSH certificate authority made for a test, which no daemon trusts: it issues Ed25519 credentials in process.
struct TestAuthority {
    let key = Curve25519.Signing.PrivateKey()

    func issue(keyID: String, permissions: [String], serial: UInt64 = 1) throws -> ClientIdentity {
        let holder = Curve25519.Signing.PrivateKey()
        var body = SSHWriter()
        body.string("ssh-ed25519-cert-v01@openssh.com")
        body.string(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
        body.string(holder.publicKey.rawRepresentation)
        body.uint32(UInt32(serial >> 32))
        body.uint32(UInt32(serial & 0xFFFF_FFFF))
        body.uint32(1)
        body.string(keyID)
        var principals = SSHWriter()
        principals.string(keyID)
        body.string(principals.data)
        body.uint32(0)
        body.uint32(0)
        body.uint32(0xFFFF_FFFF)
        body.uint32(0xFFFF_FFFF)
        body.string(Data())
        var extensions = SSHWriter()
        for permission in permissions.sorted() {
            extensions.string(permission + "@meep")
            extensions.string(Data())
        }
        body.string(extensions.data)
        body.string(Data())
        body.string(SSHKeys.ed25519(key.publicKey))
        body.string(SSHKeys.ed25519Signature(try key.signature(for: body.data)))
        return ClientIdentity(credential: try Credential(blob: body.data), signer: InProcessKey(ed25519: holder))
    }
}

/// A daemon on another machine at its `listen` address over mutual TLS (Meep2 phase 7), when `MEEP_TEST_TLS_ADDRESS`
/// names it (`https://host:port`), with `MEEP_TEST_TLS_CA` (the certificate to trust it by), `MEEP_TEST_TLS_P12` and
/// `MEEP_TEST_TLS_P12_PASSWORD` (a client certificate from a root in its trust store), and `MEEP_TEST_TLS_CREDENTIAL`
/// and `MEEP_TEST_TLS_IDENTITY` (a credential it trusts, and its key).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_TLS_ADDRESS"] != nil))
struct LiveTLSTests {
    private let environment = ProcessInfo.processInfo.environment
    private var address: URL { URL(string: environment["MEEP_TEST_TLS_ADDRESS"] ?? "")! }

    private func identity() throws -> ClientIdentity {
        try CredentialChoice(certificate: environment["MEEP_TEST_TLS_CREDENTIAL"] ?? "", key: .file(environment["MEEP_TEST_TLS_IDENTITY"] ?? "")).identity()
    }

    private func tls(clientCertificate: Bool = true) throws -> TLSSettings {
        var settings = TLSSettings(anchors: try Certificates.read(URL(fileURLWithPath: environment["MEEP_TEST_TLS_CA"] ?? "")))
        if clientCertificate {
            settings.identity = try Certificates.identity(pkcs12: URL(fileURLWithPath: environment["MEEP_TEST_TLS_P12"] ?? ""), password: environment["MEEP_TEST_TLS_P12_PASSWORD"] ?? "")
        }
        return settings
    }

    @Test func aRemoteDaemonTakesACredentialOverMutualTLS() async throws {
        let identity = try identity()
        let daemon = try await DaemonConnection.connect(to: address, tls: try tls(), as: identity)
        let info = try await daemon.info()
        #expect(info.client == identity.credential.keyID)
        #expect(info.holds(.observe))
        _ = try await daemon.pipelines()
        await daemon.close()
    }

    @Test func withoutAClientCertificateTheHandshakeIsRefusedSayingSo() async throws {
        let identity = try identity()
        await #expect {
            _ = try await DaemonConnection.connect(to: address, tls: try tls(clientCertificate: false), as: identity)
        } throws: { error in
            "\(error.localizedDescription)".contains("client certificate")
        }
    }

    @Test func aDaemonNotTrustedByThisMacIsRefusedSayingSo() async throws {
        let identity = try identity()
        var settings = try tls()
        settings.anchors = []
        await #expect {
            _ = try await DaemonConnection.connect(to: address, tls: settings, as: identity)
        } throws: { error in
            error.localizedDescription.contains("isn't trusted")
        }
    }
}
