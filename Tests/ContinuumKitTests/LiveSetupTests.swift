import Credentials
import Foundation
import MeepClient
import Testing
import Transport
@testable import ContinuumKit

/// Setting a host up through SSH (the settings' Auto tab), when `MEEP_TEST_SETUP_SSH` names the daemon's machine,
/// `MEEP_TEST_SETUP_MEEP` how to run its meep (with `MEEP_HOME=…` for a test copy), and its daemon listens over TLS,
/// with `client-certificate = "required"`. `MEEP_TEST_TLS_ADDRESS` gives its address when its meep is older than 2.0.74,
/// which can't say. It changes the host's trust store: use a test copy. It never
/// touches this Mac's Keychain: the client certificate is shown from memory, made into PKCS #12 with openssl.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_TEST_SETUP_SSH"] != nil))
struct LiveSetupTests {
    private let environment = ProcessInfo.processInfo.environment

    @Test func aHostIsSetUpThroughSSHAndTakesWhatItMade() async throws {
        let keys = FileManager.default.temporaryDirectory.appendingPathComponent("syn-setup-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: keys) }
        let ssh = SSHTarget(destination: environment["MEEP_TEST_SETUP_SSH"] ?? "", meepCommand: environment["MEEP_TEST_SETUP_MEEP"] ?? "meep")
        let setup = HostSetup(hostName: "pi", ssh: ssh, permissions: [.observe, .inject], keys: keys)
        let lines = Lines()
        // The credential, for Synesthesia's key in the Secure Enclave, issued by the host's meep.
        let outcome = try await setup.run { lines.add($0) }
        let identity = try outcome.credential.identity()
        #expect(identity.credential.keyID == HostSetup.keyID)
        #expect(Set(identity.credential.permissions) == ["meep.daemon.observe", "meep.daemon.inject"])
        // The daemon's address, unless it was given, and its certificate, checked against what its meep says.
        let listener = try await setup.listener { lines.add($0) }
        var https = HTTPSTarget(address: environment["MEEP_TEST_TLS_ADDRESS"] ?? "")
        try await setup.trustDaemon(&https, as: listener) { lines.add($0) }
        let address = try #require(https.url)
        if listener != nil { #expect(lines.all.last?.contains("it's the one meep there says") == true) }
        // One that says it has another is refused.
        if var other = listener {
            other.fingerprint = String(repeating: "AB", count: 32)
            var refused = HTTPSTarget(address: https.address)
            await #expect(throws: TransportError.self) { try await setup.trustDaemon(&refused, as: other) { _ in } }
            #expect(refused.daemonCertificate == nil)
        }
        // Synesthesia's client certificate, added to the host's roots, shown from memory rather than the Keychain.
        let made = try SelfSignedCertificate.make(commonName: "Synesthesia test \(UUID().uuidString.prefix(6))")
        let root = HostSetup.rootName(Certificates.fingerprint(made.der))
        try await setup.addRoot(made.pem, named: root)
        // Again, as when a host is set up a second time: the root's there already, and that's fine.
        try await setup.addRoot(made.pem, named: root)
        var tls = try https.tls()
        tls.identity = try Self.identity(made, in: keys)
        let daemon = try await DaemonConnection.connect(to: address, tls: tls, as: identity)
        let info = try await daemon.info()
        #expect(info.client == HostSetup.keyID)
        #expect(info.holds(.inject))
        await daemon.close()
        #expect(lines.all.contains { $0.hasPrefix("Issued") })
        print(lines.all.joined(separator: "\n"))
    }

    /// The certificate and key as PKCS #12, by openssl, opened in memory.
    static func identity(_ made: SelfSignedCertificate, in folder: URL) throws -> SecIdentity {
        let pem = folder.appendingPathComponent("client.pem"), key = folder.appendingPathComponent("client.key"), p12 = folder.appendingPathComponent("client.p12")
        try made.pem.write(to: pem, atomically: true, encoding: .utf8)
        try made.key.pemRepresentation.write(to: key, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["pkcs12", "-export", "-inkey", key.path, "-in", pem.path, "-out", p12.path, "-passout", "pass:test"]
        try process.run()
        process.waitUntilExit()
        return try Certificates.identity(pkcs12: p12, password: "test")
    }
}

final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
