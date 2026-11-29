import CryptoKit
import Foundation
import Network
import Security

/// How to make a TLS connection to a daemon's `listen` address (Meep2's `docs/clients.md`, "Another machine"): which
/// certificate to trust its own by, and which certificate, if any, to show it.
public struct TLSSettings: @unchecked Sendable {
    /// Certificates to trust the daemon's by: its authority's, or its own. Empty for the system's roots.
    public var anchors: [SecCertificate]
    /// The client certificate and its key, for a daemon with `client-certificate = "required"`.
    public var identity: SecIdentity?

    public init(anchors: [SecCertificate] = [], identity: SecIdentity? = nil) {
        self.anchors = anchors
        self.identity = identity
    }
}

/// A TLS connection over TCP, as to a remote daemon's `https://` address.
public enum TLSStream {
    /// Connects to `host` on `port`, checking its certificate as `settings` say. Network.framework tries a name's
    /// addresses together, so a `.local` name whose IPv6 link-local address doesn't answer isn't a wait.
    public static func connect(host: String, port: Int, settings: TLSSettings) async throws -> NetworkStream {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(options, host)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        if let identity = settings.identity, let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(options, secIdentity)
        }
        let anchors = settings.anchors
        if !anchors.isEmpty {
            sec_protocol_options_set_verify_block(options, { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetAnchorCertificates(secTrust, anchors as CFArray)
                SecTrustSetAnchorCertificatesOnly(secTrust, true)
                complete(SecTrustEvaluateWithError(secTrust, nil))
            }, .global(qos: .userInitiated))
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw TransportError.failed("\(port) isn't a port.") }
        let address = "\(host):\(port)"
        let hasIdentity = settings.identity != nil
        let hasAnchors = !anchors.isEmpty
        return try await NetworkStream.connect(
            to: .hostPort(host: NWEndpoint.Host(host), port: nwPort), using: NWParameters(tls: tls), describedAs: address
        ) { error in
            explain(error, address: address, hasIdentity: hasIdentity, hasAnchors: hasAnchors)
        }
    }

    /// What a failed connection most likely means, for people.
    static func explain(_ error: NWError, address: String, hasIdentity: Bool, hasAnchors: Bool) -> String {
        guard case .tls(let status) = error else {
            if case .dns = error { return "Couldn't find \(address): its name doesn't resolve." }
            return "Couldn't reach \(address): \(error.localizedDescription)"
        }
        switch status {
        case errSSLXCertChainInvalid, errSSLUnknownRootCert, errSSLNoRootCert, errSSLBadCert, errSSLHostNameMismatch:
            return hasAnchors
                ? "\(address)'s certificate isn't one the daemon's certificate setting trusts, or isn't for that name (\(status))."
                : "\(address)'s certificate isn't trusted by this Mac (\(status)). Give the certificate to trust it by: the daemon's own, or its authority's."
        case errSSLPeerCertUnknown, errSSLPeerBadCert, errSSLPeerHandshakeFail, errSSLPeerCertRevoked, errSSLPeerCertExpired, errSSLClosedAbort:
            return hasIdentity
                ? "\(address) refused the TLS handshake: it doesn't accept the client certificate (\(status)). Its trust store's roots/ must hold the certificate's authority."
                : "\(address) refused the TLS handshake (\(status)). It likely needs a client certificate: choose one."
        default:
            return "The TLS handshake with \(address) failed (\(status)): \(error.localizedDescription)"
        }
    }
}

/// Certificates read from files, and client identities from the Keychain.
public enum Certificates {
    /// Every certificate in a PEM file, or the one in a DER file.
    public static func read(_ url: URL) throws -> [SecCertificate] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TransportError.failed("Couldn't read \(url.path): \(error.localizedDescription)")
        }
        let text = String(decoding: data, as: UTF8.self)
        var ders: [Data] = []
        if text.contains("-----BEGIN CERTIFICATE-----") {
            for block in text.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst() {
                let body = block.components(separatedBy: "-----END CERTIFICATE-----").first ?? ""
                if let der = Data(base64Encoded: body.filter { !$0.isWhitespace }) { ders.append(der) }
            }
        } else {
            ders = [data]
        }
        let certificates = ders.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certificates.isEmpty else { throw TransportError.failed("\(url.lastPathComponent) holds no certificate, as PEM or DER.") }
        return certificates
    }

    /// A client certificate in the Keychain, with its key: what's shown, and how it's found again.
    public struct Identity: Sendable, Equatable, Identifiable {
        /// The certificate's subject, as Keychain Access shows it.
        public var name: String
        /// The SHA-256 of the certificate, in lower-case hex, which finds it again.
        public var fingerprint: String
        public var id: String { fingerprint }
    }

    /// The identity in a PKCS #12 file, held in memory only, not added to any keychain: for tests, and for a
    /// certificate kept as a file.
    public static func identity(pkcs12 url: URL, password: String) throws -> SecIdentity {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TransportError.failed("Couldn't read \(url.path): \(error.localizedDescription)")
        }
        let options: [CFString: Any] = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[CFString: Any]])?.first, let identity = first[kSecImportItemIdentity] else {
            throw TransportError.failed("\(url.lastPathComponent) didn't open as PKCS #12 (\(status)).")
        }
        return identity as! SecIdentity
    }

    /// Every identity (a certificate with its private key) in the person's Keychain.
    public static func identities() -> [Identity] {
        allIdentities().map(\.identity)
    }

    /// The identity with that fingerprint, if the Keychain still has it.
    public static func identity(_ fingerprint: String) -> SecIdentity? {
        allIdentities().first { $0.identity.fingerprint == fingerprint }?.reference
    }

    private static func allIdentities() -> [(identity: Identity, reference: SecIdentity)] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let found = result as? [SecIdentity] else { return [] }
        return found.compactMap { identity in
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { return nil }
            let der = SecCertificateCopyData(certificate) as Data
            let name = SecCertificateCopySubjectSummary(certificate) as String? ?? "Unnamed"
            return (Identity(name: name, fingerprint: SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()), identity)
        }
        .sorted { $0.identity.name.localizedCaseInsensitiveCompare($1.identity.name) == .orderedAscending }
    }
}
