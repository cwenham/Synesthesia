import ContinuumKit
import MeepClient
import SwiftUI

/// Where a host's pipelines are listening: their own MCP servers, then the rest, each with who can reach it and what
/// opens it.
struct ListenersTable: View {
    let host: MeepHost
    @Binding var selection: MeepAddress?

    var body: some View {
        let listeners = host.listeners
        let servers = listeners.filter(\.isMCP), others = listeners.filter { !$0.isMCP }
        if listeners.isEmpty {
            EmptyDockMessage(text: "None of \(host.title)'s pipelines is listening. A Listen shows here while its pipeline runs, and so does a pipeline's own MCP server.")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if !servers.isEmpty {
                    Text("Claude and other MCP clients reach the MCP servers' tools through `meep-mcp pipelines`, run on \(host.title).")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help("It finds every pipeline's MCP server on the machine it runs on, and offers their tools as one server's, each under its pipeline's name.")
                        .padding(.horizontal, 10)
                        .frame(height: 18, alignment: .leading)
                }
                table(servers: servers, others: others)
            }
        }
    }

    private func table(servers: [Listener], others: [Listener]) -> some View {
        Table(of: Listener.self) {
            TableColumn("Listener") { listener in
                Button(listener.bound.label) { selection = listener.address }.buttonStyle(.link)
                    .help("Shows \(listener.bound.label) in \(listener.bound.pipeline)")
            }
            .width(min: 90, ideal: 130)
            TableColumn("Pipeline") { listener in
                Button(listener.bound.pipeline) { selection = host.address.pipeline(listener.bound.pipeline) }.buttonStyle(.link)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Serves") { listener in Text(listener.serves) }
                .width(min: 50, ideal: 76)
            TableColumn("Address") { listener in
                Text(listener.bound.address).textSelection(.enabled).lineLimit(1).truncationMode(.middle).help(listener.bound.address)
            }
            .width(min: 140, ideal: 260)
            TableColumn("Reached from") { listener in
                Text(listener.reachWords).foregroundStyle(.secondary).help(reachHelp(listener))
            }
            .width(min: 80, ideal: 110)
            TableColumn("Opened with") { listener in
                if let secret = listener.bound.token {
                    Label(secret, systemImage: "key").foregroundStyle(.secondary)
                        .help("A client must present the secret named \(secret) in \(host.title)'s vault. Only its name is known here, never its value.")
                } else if listener.isMCP {
                    Text("nothing").foregroundStyle(.orange)
                        .help("Its daemon names no secret for it, so whatever can reach it may use its tools, as far as the pipeline's gates allow.")
                } else {
                    Text("—").foregroundStyle(.secondary).help("A daemon names a secret only for a module that says it takes one, as MCP servers do")
                }
            }
            .width(min: 70, ideal: 120)
            TableColumn("In/s") { listener in
                Rate(value: listener.rate).help("Messages a second, counted while the canvas shows its pipeline closely enough")
            }
            .width(min: 44, ideal: 60)
        } rows: {
            if !servers.isEmpty {
                Section("Pipelines' own MCP servers") { ForEach(servers) { TableRow($0) } }
            }
            if !others.isEmpty {
                Section(servers.isEmpty ? "Listeners" : "Other listeners") { ForEach(others) { TableRow($0) } }
            }
        }
    }

    private func reachHelp(_ listener: Listener) -> String {
        switch listener.reach {
        case .itsMachine?: "It's bound to the machine's loopback address, so only programs on \(host.title) reach it."
        case .itsNetworks?: "It's bound to every address \(host.title) has, so anything on its networks can reach it, unless a firewall stops it."
        case .one(let address)?: "It's bound to \(address) alone, so whatever can reach that address reaches it, unless a firewall stops it."
        case nil: "Its address doesn't say."
        }
    }
}
