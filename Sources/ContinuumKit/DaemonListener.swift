import Foundation
import MeepClient

/// Where a daemon takes clients from other machines, and the certificate it shows them, as `meep daemon listener --json`
/// says on its own machine (Meep2 bdef38a): so over SSH, a certificate can be checked rather than trusted as first shown.
struct DaemonListener: Decodable, Sendable, Equatable {
    /// The daemon's lasting ID.
    var id: String?
    /// `daemon` when the running daemon said, so it's what it's serving; `settings` when none is running, or an older one,
    /// so it's what its settings file has now.
    var from: String?
    /// Its `listen` setting, such as `https://0.0.0.0:7380`; nil when it takes none.
    var listen: String?
    /// The addresses it may be reached at: its `meep-names`, then its machine's names and addresses.
    var addresses: [String]?
    /// `none`, `optional` or `required`.
    var clientCertificate: String?
    /// The SHA-256 of its certificate, in upper-case hex.
    var fingerprint: String?

    /// The first version of Meep with the command. One before 2.0.70 takes `listener` for a pipeline's file and starts a
    /// daemon that doesn't end, so it mustn't be asked.
    static let since = "2.0.74"

    /// Whether the running daemon said it, rather than its settings.
    var isServing: Bool { from == "daemon" }

    /// Whether it never asks for a client certificate.
    var needsNoClientCertificate: Bool { clientCertificate == "none" }

    /// Whether a certificate is the one it says the daemon has.
    func has(_ fingerprint: String) -> Bool {
        self.fingerprint?.caseInsensitiveCompare(fingerprint) == .orderedSame
    }

    /// The addresses to try, the likeliest first: the name used for ssh, when it's one the daemon answers to, then the
    /// others it gave. A daemon takes requests only for its own names, so the ssh name comes last when it isn't one. It
    /// answers to its machine's name with `.local` too, which on Linux it doesn't list.
    func candidates(reachedBy ssh: String) -> [URL] {
        guard let port = listen.flatMap({ URL(string: $0) })?.port else { return [] }
        let name = ssh.split(separator: "@").last.map { $0.lowercased() } ?? ""
        let given = (addresses ?? []).compactMap { URL(string: $0) }
        func host(_ url: URL) -> String { url.host()?.lowercased() ?? "" }
        let named = given.filter { host($0) == name }, others = given.filter { host($0) != name }
        guard named.isEmpty, let guessed = URL(string: "https://\(name):\(port)") else { return named + others }
        return given.contains { host($0) + ".local" == name } ? [guessed] + others : others + [guessed]
    }
}
