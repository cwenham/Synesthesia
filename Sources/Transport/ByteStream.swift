import Foundation
import Network

/// A two-way stream of bytes: a Unix socket now; TCP with TLS, and tunnels, later. Everything above it, such as
/// ``WebSocket``, works the same over any of them, which is what makes a remote host look like the local one.
public protocol ByteStream: Sendable {
    /// Sends bytes, returning once the stream has taken them.
    func send(_ data: Data) async throws

    /// The next bytes to arrive, or nil when the other end has closed the stream.
    func receive() async throws -> Data?

    /// Closes the stream. Waiting `receive` calls end with nil or an error.
    func close()
}

/// Why a ``ByteStream`` couldn't be opened or failed.
public enum TransportError: Error, Equatable, LocalizedError {
    /// Nothing is listening at the address, as when the daemon isn't running.
    case notListening(String)
    /// The connection failed after it opened.
    case failed(String)
    /// The other end broke the protocol.
    case protocolViolation(String)
    /// The server answered a WebSocket's opening handshake with this status and body, rather than opening it, as a
    /// daemon does when it refuses a credential.
    case refused(status: Int, body: String)

    public var errorDescription: String? {
        switch self {
        case .notListening(let address): "Nothing is listening on \(address)."
        case .failed(let reason): reason
        case .protocolViolation(let reason): reason
        case .refused(let status, let body): body.isEmpty ? "The server refused the WebSocket with status \(status)." : "The server refused the WebSocket with status \(status): \(body)"
        }
    }
}

/// A ``ByteStream`` over a Unix domain socket, such as the Meep daemon's `~/.meep/daemon/meep.sock`.
public enum UnixSocketStream {
    /// Connects to the socket at `path`, throwing ``TransportError/notListening(_:)`` if nothing is there.
    public static func connect(path: String) async throws -> NetworkStream {
        guard FileManager.default.fileExists(atPath: path) else { throw TransportError.notListening(path) }
        return try await NetworkStream.connect(to: .unix(path: path), using: .tcp, describedAs: path)
    }
}

/// A ``ByteStream`` over a Network.framework connection: a Unix socket, or TCP with TLS (``TLSStream``).
public final class NetworkStream: ByteStream {
    private let connection: NWConnection
    private let address: String
    /// Says what a failure most likely means, for people: TLS refusals can come after the connection opened.
    private let explain: @Sendable (NWError) -> String

    private init(connection: NWConnection, address: String, explain: @escaping @Sendable (NWError) -> String) {
        self.connection = connection
        self.address = address
        self.explain = explain
    }

    /// Connects to `endpoint`, throwing ``TransportError/notListening(_:)`` if it refuses, and `explain`'s words for
    /// anything else that stops it.
    static func connect(
        to endpoint: NWEndpoint, using parameters: NWParameters, describedAs address: String,
        explain: @escaping @Sendable (NWError) -> String = { $0.localizedDescription }
    ) async throws -> NetworkStream {
        let stream = NetworkStream(connection: NWConnection(to: endpoint, using: parameters), address: address, explain: explain)
        try await stream.start(explain: explain)
        return stream
    }

    private func start(explain: @escaping @Sendable (NWError) -> String) async throws {
        let path = address
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .waiting(let error), .failed(let error):
                    // A connection that's refused, or whose handshake fails, doesn't get better by waiting.
                    once.run {
                        connection.cancel()
                        if case .posix(let code) = error, code == .ECONNREFUSED || code == .ENOENT {
                            continuation.resume(throwing: TransportError.notListening(path))
                        } else {
                            continuation.resume(throwing: TransportError.failed(explain(error)))
                        }
                    }
                case .cancelled:
                    once.run { continuation.resume(throwing: TransportError.failed("The connection to \(path) was cancelled.")) }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    public func send(_ data: Data) async throws {
        let connection = connection
        let explain = explain
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: TransportError.failed(explain(error)))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func receive() async throws -> Data? {
        let connection = connection
        let explain = explain
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    if case .posix(let code) = error, code == .ECANCELED {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: TransportError.failed(explain(error)))
                    }
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    public func close() {
        connection.cancel()
    }
}

/// Runs a closure the first time only, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
