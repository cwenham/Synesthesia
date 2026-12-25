import CryptoKit
import Foundation
import Network
import Security

/// A self-signed X.509 certificate for TLS client authentication, with its P-256 key: what Synesthesia makes so a
/// daemon with `client-certificate = "required"` can admit it, once the daemon's trust store holds it as a root. Meep
/// takes only a CA's certificate as a root, so it's a CA of its own, with a path length of 0.
public struct SelfSignedCertificate: Sendable {
    /// The certificate, as DER.
    public let der: Data
    /// Its private key, in this process until it's added to the Keychain.
    public let key: P256.Signing.PrivateKey

    /// Makes one for `commonName`, valid from now for `years`, allowed only for client authentication.
    public static func make(commonName: String, years: Int = 10, now: Date = Date()) throws -> SelfSignedCertificate {
        let key = P256.Signing.PrivateKey()
        var serial = (0..<16).map { _ in UInt8.random(in: 0...255) }
        serial[0] &= 0x7F
        let name = DER.sequence([DER.set([DER.sequence([DER.oid([2, 5, 4, 3]), DER.utf8(commonName)])])])
        let algorithm = DER.sequence([DER.oid([1, 2, 840, 10045, 4, 3, 2])])
        let until = Calendar(identifier: .gregorian).date(byAdding: .year, value: years, to: now) ?? now
        let publicKey = DER.sequence([
            DER.sequence([DER.oid([1, 2, 840, 10045, 2, 1]), DER.oid([1, 2, 840, 10045, 3, 1, 7])]),
            DER.bitString(key.publicKey.x963Representation),
        ])
        let extensions = DER.explicit(3, DER.sequence([
            // A CA of its own, signing nothing else (path length 0): Meep takes only a CA's certificate as a root, and
            // a self-signed certificate is its own root.
            DER.sequence([DER.oid([2, 5, 29, 19]), DER.boolean(true), DER.octetString(DER.sequence([DER.boolean(true), DER.integer([0])]))]),
            // Key usage, critical: digital signature, and signing certificates, as a CA's must.
            DER.sequence([DER.oid([2, 5, 29, 15]), DER.boolean(true), DER.octetString(DER.raw(0x03, [0x02, 0x84]))]),
            // Extended key usage: TLS client authentication.
            DER.sequence([DER.oid([2, 5, 29, 37]), DER.octetString(DER.sequence([DER.oid([1, 3, 6, 1, 5, 5, 7, 3, 2])]))]),
        ]))
        let toBeSigned = DER.sequence([
            DER.explicit(0, DER.integer([2])), DER.integer(serial), algorithm, name,
            DER.sequence([DER.utcTime(now.addingTimeInterval(-300)), DER.utcTime(until)]), name, publicKey, extensions,
        ])
        let signature = try key.signature(for: Data(toBeSigned)).derRepresentation
        let der = Data(DER.sequence([toBeSigned, algorithm, DER.bitString(signature)]))
        return SelfSignedCertificate(der: der, key: key)
    }

    /// The certificate as PEM, for a daemon's `meep trust add-root`.
    public var pem: String { Certificates.pem(der) }

    /// Adds the certificate and its key to the person's Keychain, labelled `label`, so TLS can show it, and returns
    /// the identity as ``Certificates/identities()`` lists it.
    public func addToKeychain(label: String) throws -> Certificates.Identity {
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecAttrKeySizeInBits: 256]
        guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, &error),
              let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw TransportError.failed("The client certificate couldn't be made into Keychain items: \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        let addedKey = SecItemAdd([kSecValueRef: secKey, kSecAttrLabel: label, kSecAttrIsPermanent: true] as CFDictionary, nil)
        guard addedKey == errSecSuccess || addedKey == errSecDuplicateItem else {
            throw TransportError.failed("The Keychain wouldn't keep the client certificate's key (\(addedKey)).")
        }
        let addedCertificate = SecItemAdd([kSecValueRef: certificate, kSecAttrLabel: label] as CFDictionary, nil)
        guard addedCertificate == errSecSuccess || addedCertificate == errSecDuplicateItem else {
            throw TransportError.failed("The Keychain wouldn't keep the client certificate (\(addedCertificate)).")
        }
        return Certificates.Identity(name: SecCertificateCopySubjectSummary(certificate) as String? ?? label, fingerprint: Certificates.fingerprint(der))
    }
}

/// Just enough DER (X.690) to write a certificate.
enum DER {
    static func raw(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        var bytes = [tag]
        if content.count < 0x80 {
            bytes.append(UInt8(content.count))
        } else {
            let length = withUnsafeBytes(of: UInt32(content.count).bigEndian, Array.init).drop { $0 == 0 }
            bytes.append(0x80 | UInt8(length.count))
            bytes += length
        }
        return bytes + content
    }

    static func sequence(_ items: [[UInt8]]) -> [UInt8] { raw(0x30, items.flatMap { $0 }) }
    static func set(_ items: [[UInt8]]) -> [UInt8] { raw(0x31, items.flatMap { $0 }) }
    static func explicit(_ number: UInt8, _ content: [UInt8]) -> [UInt8] { raw(0xA0 | number, content) }
    static func boolean(_ value: Bool) -> [UInt8] { raw(0x01, [value ? 0xFF : 0x00]) }
    static func utf8(_ text: String) -> [UInt8] { raw(0x0C, Array(text.utf8)) }
    static func octetString(_ content: [UInt8]) -> [UInt8] { raw(0x04, content) }
    static func bitString(_ data: Data) -> [UInt8] { raw(0x03, [0] + Array(data)) }

    /// A positive integer from its big-endian bytes.
    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var trimmed = Array(bytes.drop { $0 == 0 })
        if trimmed.isEmpty { trimmed = [0] }
        if trimmed[0] & 0x80 != 0 { trimmed.insert(0, at: 0) }
        return raw(0x02, trimmed)
    }

    static func oid(_ arcs: [UInt]) -> [UInt8] {
        var bytes = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var chunk = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                chunk.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            bytes += chunk
        }
        return raw(0x06, bytes)
    }

    static func utcTime(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return raw(0x17, Array(formatter.string(from: date).utf8))
    }
}

extension Certificates {
    /// DER as PEM.
    public static func pem(_ der: Data) -> String {
        let base64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(base64)\n-----END CERTIFICATE-----\n"
    }

    /// A certificate's SHA-256, in lower-case hex, as ``Identity`` keeps it.
    public static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// The certificates a TLS server shows, accepting whatever they are: for trusting a daemon's certificate on first
    /// use, when the person sets a host up. Its own first, as the server sent them. It gives up on connecting after
    /// `seconds`, if that's given.
    public static func shown(by host: String, port: Int, within seconds: Int? = nil) async throws -> [Data] {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
        let seen = Seen()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            let chain = (SecTrustCopyCertificateChain(secTrust) as? [SecCertificate]) ?? []
            seen.set(chain.map { SecCertificateCopyData($0) as Data })
            complete(true)
        }, .global(qos: .userInitiated))
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw TransportError.failed("\(port) isn't a port.") }
        let tcp = NWProtocolTCP.Options()
        if let seconds { tcp.connectionTimeout = seconds }
        let stream = try await NetworkStream.connect(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort), using: NWParameters(tls: tls, tcp: tcp), describedAs: "\(host):\(port)")
        stream.close()
        let certificates = seen.certificates
        guard !certificates.isEmpty else { throw TransportError.failed("\(host):\(port) showed no certificate.") }
        return certificates
    }
}

extension Certificates {
    /// Why a connection to `host` would refuse the server's certificate, the first of `chain`, even with the chain kept as
    /// what to trust: it isn't for that name, say, or it's out of date. Nil when it wouldn't.
    public static func problem(with chain: [Data], for host: String) -> String? {
        let certificates = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        var trust: SecTrust?
        guard !certificates.isEmpty,
              SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust else { return "it couldn't be read" }
        SecTrustSetAnchorCertificates(trust, certificates as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error) ? nil : error?.localizedDescription ?? "it isn't trusted"
    }
}

/// What a TLS server showed, written from Network.framework's queue.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [Data] = []

    func set(_ certificates: [Data]) { lock.withLock { shown = certificates } }
    var certificates: [Data] { lock.withLock { shown } }
}

/// Passphrases for PKCS #12 files, kept in the person's Keychain by the file's path, never in Synesthesia's files.
public enum Passphrases {
    static let service = "Synesthesia client certificate"

    public static func keep(_ passphrase: String, for path: String) throws {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: path]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = Data(passphrase.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw TransportError.failed("The Keychain wouldn't keep the passphrase (\(status)).") }
    }

    public static func passphrase(for path: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: path, kSecReturnData: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
