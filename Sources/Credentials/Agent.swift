import Darwin
import Foundation

/// A key held by ssh-agent, or anything that speaks its protocol (draft-miller-ssh-agent), such as an agent that keeps
/// keys in the Secure Enclave or on a security key. The key never comes into Synesthesia: the agent signs.
public struct AgentKey: SSHKeySigner {
    /// The agent's socket: `$SSH_AUTH_SOCK` unless given.
    public let socketPath: String

    public init(socketPath: String? = nil) {
        self.socketPath = socketPath.flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
            ?? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? ""
    }

    private static let requestIdentities: UInt8 = 11
    private static let identitiesAnswer: UInt8 = 12
    private static let signRequest: UInt8 = 13
    private static let signResponse: UInt8 = 14
    /// Asks for an RSA key's signature with SHA-512 (`rsa-sha2-512`), as SSHSIG wants.
    private static let rsaSHA512: UInt32 = 4

    /// The keys the agent holds, in SSH's wire form, with their comments.
    public func keys() async throws -> [(key: Data, comment: String)] {
        var request = SSHWriter()
        request.raw(Data([Self.requestIdentities]))
        var reader = try await exchange(request.data)
        guard try reader.raw(1).first == Self.identitiesAnswer else { throw CredentialError.cannotSign("ssh-agent wouldn't list its keys.") }
        let count = try reader.uint32()
        return try (0..<count).map { _ in (try reader.data(), try reader.string()) }
    }

    public func sign(_ data: Data, publicKey: Data) async throws -> Data {
        var request = SSHWriter()
        request.raw(Data([Self.signRequest]))
        request.string(publicKey)
        request.string(data)
        var type = SSHReader(publicKey)
        request.uint32((try? type.string()) == "ssh-rsa" ? Self.rsaSHA512 : 0)
        var reader = try await exchange(request.data)
        guard try reader.raw(1).first == Self.signResponse else {
            let held = (try? await keys())?.contains { $0.key == publicKey } ?? false
            throw CredentialError.cannotSign(held
                ? "ssh-agent holds the credential's key (\(Credential.fingerprint(of: publicKey))) but wouldn't sign with it: it may be waiting for a touch or a confirmation that was refused."
                : "ssh-agent doesn't hold the credential's key, \(Credential.fingerprint(of: publicKey)). Add it with ssh-add, or choose the key's file.")
        }
        return try reader.data()
    }

    /// Sends one message to the agent and reads its answer, without its length.
    private func exchange(_ message: Data) async throws -> SSHReader {
        let path = socketPath
        guard !path.isEmpty else { throw CredentialError.cannotSign("There's no ssh-agent: SSH_AUTH_SOCK isn't set, and no agent's socket was given.") }
        return try await Task.detached {
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw CredentialError.cannotSign("Couldn't make a socket for ssh-agent.") }
            defer { Darwin.close(descriptor) }
            var timeout = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw CredentialError.cannotSign("ssh-agent's socket path is too long.") }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                for (index, byte) in bytes.enumerated() { raw[index] = byte }
            }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else { throw CredentialError.cannotSign("ssh-agent isn't answering at \(path).") }
            var framed = SSHWriter()
            framed.string(message)
            try Self.write(framed.data, to: descriptor)
            let length = try Self.read(4, from: descriptor).reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length < 256 * 1024 else { throw CredentialError.cannotSign("ssh-agent's answer made no sense.") }
            return SSHReader(try Self.read(length, from: descriptor))
        }.value
    }

    private static func write(_ data: Data, to descriptor: Int32) throws {
        var sent = 0
        let bytes = Array(data)
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else { throw CredentialError.cannotSign("ssh-agent closed the connection.") }
            sent += count
        }
    }

    private static func read(_ count: Int, from descriptor: Int32) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let read = buffer[got...].withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            guard read > 0 else { throw CredentialError.cannotSign("ssh-agent didn't answer: it may be waiting for a touch, or for a confirmation that didn't come.") }
            got += read
        }
        return Data(buffer)
    }
}
