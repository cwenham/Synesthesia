import CryptoKit
import Foundation
import Security
import Testing
@testable import Transport

/// The client certificate Synesthesia makes: well-formed DER that Security reads, self-signed, for client
/// authentication only. With `SYNESTHESIA_CERTIFICATES` naming a folder, it's saved there as PEM, with its key, for
/// openssl or a daemon's `meep trust add-root`.
struct ClientCertificateTests {
    @Test func aSelfSignedClientCertificateReadsAndVerifiesByItself() throws {
        let made = try SelfSignedCertificate.make(commonName: "Synesthesia on a test Mac")
        let certificate = try #require(SecCertificateCreateWithData(nil, made.der as CFData))
        #expect(SecCertificateCopySubjectSummary(certificate) as String? == "Synesthesia on a test Mac")
        // Trusted as its own anchor, it verifies, as a daemon whose roots hold it will.
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
        let made_trust = try #require(trust)
        SecTrustSetAnchorCertificates(made_trust, [certificate] as CFArray)
        #expect(SecTrustEvaluateWithError(made_trust, nil))
        // Its key is the certificate's.
        let key = try #require(SecCertificateCopyKey(certificate))
        let external = SecKeyCopyExternalRepresentation(key, nil) as Data?
        #expect(external == made.key.publicKey.x963Representation)
        #expect(made.pem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        if let folder = ProcessInfo.processInfo.environment["SYNESTHESIA_CERTIFICATES"] {
            try made.pem.write(toFile: folder + "/client.pem", atomically: true, encoding: .utf8)
            try made.key.pemRepresentation.write(toFile: folder + "/client.key", atomically: true, encoding: .utf8)
        }
    }

    @Test func derLengthsAndObjectIdentifiersAreWrittenAsX690Says() {
        #expect(DER.oid([1, 2, 840, 10045, 4, 3, 2]) == [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
        #expect(DER.raw(0x04, [UInt8](repeating: 0, count: 200)).prefix(3) == [0x04, 0x81, 200])
        #expect(DER.integer([0x80]) == [0x02, 0x02, 0x00, 0x80])
    }
}
