import Foundation
import Network
import Security
import Testing
@testable import ContinuumKit
@testable import Transport

/// Trusting a daemon's certificate when a host is set up (Meep2's prompt 10): against what its own meep says it is, over
/// a stand-in for ssh, and a TLS server here. Nothing touches a keychain or `~/.meep`.
struct DaemonListenerTests {
    private func listener(_ json: String) throws -> DaemonListener {
        try JSONDecoder().decode(DaemonListener.self, from: Data(json.utf8))
    }

    @Test func addressesAreTriedLikeliestFirst() throws {
        let said = try listener(#"{"id":"4218","from":"daemon","listen":"https://0.0.0.0:7380","addresses":["https://studio.example.net","https://pi.local:7380","https://10.0.0.5:7380"],"names":["studio.example.net"],"clientCertificate":"required","fingerprint":"4E45","expires":"2027-10-21T21:57:27+00:00"}"#)
        #expect(said.isServing && !said.needsNoClientCertificate && said.has("4e45") && !said.has("4e46"))
        func tried(_ ssh: String) -> [String] { said.candidates(reachedBy: ssh).map(\.absoluteString) }
        #expect(tried("me@Pi.local") == ["https://pi.local:7380", "https://studio.example.net", "https://10.0.0.5:7380"])
        // A name only ~/.ssh/config knows is a last resort: the daemon doesn't answer to it.
        #expect(tried("lab").last == "https://lab:7380" && tried("lab").count == 4)
        // On Linux it lists its bare name, and answers to that with .local, which is what works from another machine.
        let pi = try listener(#"{"listen":"https://0.0.0.0:7380","addresses":["https://workshop:7380","https://10.0.0.7:7380"]}"#)
        #expect(pi.candidates(reachedBy: "workshop.local").first?.absoluteString == "https://workshop.local:7380")
        #expect(try listener(#"{"id":"4218","from":"daemon"}"#).candidates(reachedBy: "pi").isEmpty)
    }

    #if os(macOS)
    /// Runs a setup through a stand-in for ssh, whose machine's meep prints `version` and says `listener`.
    private func setup(version: String = "2.0.74", listener: String, in folder: URL) throws -> HostSetup {
        try listener.write(to: folder.appendingPathComponent("listener.json"), atomically: true, encoding: .utf8)
        let ssh = folder.appendingPathComponent("ssh").path
        // The command's the last argument. What it was asked is kept, to check what it wasn't.
        try """
            #!/bin/sh
            for command; do :; done
            echo "$command" >> '\(folder.path)/asked'
            case "$command" in
                *--version) echo "meep \(version) on .NET 11.0.0" ;;
                *"daemon listener --json") cat '\(folder.path)/listener.json' ;;
                *) echo "not expected: $command" >&2; exit 1 ;;
            esac

            """.write(toFile: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh)
        return HostSetup(
            hostName: "pi", ssh: SSHTarget(destination: "pi.example"), permissions: [.observe], keys: folder,
            tunnels: SSHTunnelProvider(ssh: ssh, folder: folder.path)
        )
    }

    /// Does what setting up a host does about its certificate, and says how it went.
    private func trust(_ address: String, version: String = "2.0.74", listener said: String, in folder: URL) async throws -> (https: HTTPSTarget, lines: [String]) {
        let setup = try setup(version: version, listener: said, in: folder)
        let lines = Lines()
        var https = HTTPSTarget(address: address)
        let listener = try await setup.listener { lines.add($0) }
        try await setup.trustDaemon(&https, as: listener) { lines.add($0) }
        return (https, lines.all)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("syn-tls-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func json(_ server: TLSServer, fingerprint: String? = nil, from: String = "daemon", addresses: [String]? = nil) -> String {
        let addresses = addresses ?? ["https://localhost:\(server.port)"]
        return #"{"id":"4218","from":"\#(from)","listen":"https://0.0.0.0:\#(server.port)","addresses":\#(addresses),"fingerprint":"\#((fingerprint ?? server.fingerprint).uppercased())"}"#
    }

    @Test func theCertificateItsMeepNamesIsTrustedAndItsAddressFound() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await TLSServer.start(in: folder)
        defer { server.stop() }
        // 127.0.0.1 answers, but its certificate is only for localhost.
        let said = json(server, addresses: ["https://127.0.0.1:\(server.port)", "https://localhost:\(server.port)"])
        let (https, lines) = try await trust("", listener: said, in: folder)
        #expect(https.address == "https://localhost:\(server.port)")
        let kept = try Certificates.read(URL(fileURLWithPath: try #require(https.daemonCertificate)))
        #expect(kept.map { Certificates.fingerprint(SecCertificateCopyData($0) as Data) } == [server.fingerprint])
        #expect(lines.last?.contains("it's the one meep there says is its daemon's") == true)
    }

    @Test func anotherCertificateIsRefusedAndNothingIsKept() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await TLSServer.start(in: folder)
        defer { server.stop() }
        let other = String(repeating: "ab", count: 32)
        let address = "https://localhost:\(server.port)"
        let refused = await #expect(throws: TransportError.self) { try await trust(address, listener: json(server, fingerprint: other), in: folder) }
        #expect(refused?.localizedDescription.contains("isn't the daemon's, so nothing was trusted") == true)
        // From its settings alone, the daemon may have started before they changed.
        let settings = await #expect(throws: TransportError.self) { try await trust(address, listener: json(server, fingerprint: other, from: "settings"), in: folder) }
        #expect(settings?.localizedDescription.contains("may have started before its certificate was changed") == true)
        // Nor is it found by itself.
        let unfound = await #expect(throws: TransportError.self) { try await trust("", listener: json(server, fingerprint: other), in: folder) }
        #expect(unfound?.localizedDescription.contains("shows another certificate") == true)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("pi-daemon.pem").path))
    }

    @Test func anOlderMeepIsntAskedAndItsCertificateIsTrustedAsShown() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await TLSServer.start(in: folder)
        defer { server.stop() }
        let (https, lines) = try await trust("https://localhost:\(server.port)", version: "2.0.60", listener: "", in: folder)
        #expect(https.daemonCertificate != nil && lines.last?.hasPrefix("Trusting it as first shown, since the meep there is too old") == true)
        #expect(try String(contentsOf: folder.appendingPathComponent("asked"), encoding: .utf8) == "meep --version\n", "it would start a daemon")
        let lost = await #expect(throws: TransportError.self) { try await trust("", version: "2.0.60", listener: "", in: folder) }
        #expect(lost?.localizedDescription.contains("too old to say where its daemon listens") == true)
    }

    @Test func aDaemonThatTakesNoClientsSaysWhatToDo() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refused = await #expect(throws: TransportError.self) { try await trust("https://localhost:1", listener: #"{"id":"4218","from":"daemon"}"#, in: folder) }
        #expect(refused?.localizedDescription.contains("doesn't take clients over TLS") == true)
    }
    #endif
}

#if os(macOS)
/// A TLS server on this Mac, on a port of its own, that shows a self-signed certificate for `localhost` made by openssl.
final class TLSServer: @unchecked Sendable {
    let port: Int
    /// The SHA-256 of its certificate, in lower-case hex.
    let fingerprint: String
    private let listener: NWListener

    private init(listener: NWListener, port: Int, fingerprint: String) {
        self.listener = listener
        self.port = port
        self.fingerprint = fingerprint
    }

    static func start(in folder: URL) async throws -> TLSServer {
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        try """
            [req]
            distinguished_name = name
            x509_extensions = extensions
            prompt = no
            [name]
            CN = Synesthesia test daemon
            [extensions]
            subjectAltName = DNS:localhost
            extendedKeyUsage = serverAuth
            basicConstraints = critical,CA:TRUE

            """.write(toFile: path("server.cnf"), atomically: true, encoding: .utf8)
        try openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "300", "-config", path("server.cnf"), "-keyout", path("server.key"), "-out", path("server.pem"))
        try openssl("pkcs12", "-export", "-inkey", path("server.key"), "-in", path("server.pem"), "-out", path("server.p12"), "-passout", "pass:test")
        let identity = try Certificates.identity(pkcs12: folder.appendingPathComponent("server.p12"), password: "test")
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try #require(sec_identity_create(identity)))
        let listener = try NWListener(using: NWParameters(tls: tls), on: .any)
        listener.newConnectionHandler = { $0.start(queue: .global()) }
        let port = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        let certificate = try #require(try Certificates.read(folder.appendingPathComponent("server.pem")).first)
        return TLSServer(listener: listener, port: port, fingerprint: Certificates.fingerprint(SecCertificateCopyData(certificate) as Data))
    }

    func stop() { listener.cancel() }

    private static func openssl(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw TransportError.failed("openssl \(arguments[0]) failed.") }
    }
}
#endif
