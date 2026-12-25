/// One verb and inflection, from `meep lsp`'s `meep/verbs` or a daemon's `GET /verbs`: what it does, its parameters, and
/// where its C# is.
public struct VerbEntry: Codable, Sendable, Equatable {
    public struct Parameter: Codable, Sendable, Equatable {
        /// In kebab case, as Meeplang writes it.
        public var name: String
        /// In Meeplang's words: text, number, duration, duration or schedule, time zone, module or condition, bool, time,
        /// choice, list of …, and so on, or a C# type's name, such as `TableName`. One that isn't known is written as
        /// Meeplang.
        public var type: String
        /// Whether it's the value written straight after the verb.
        public var positional: Bool
        public var required: Bool
        /// Whether it can be an expression worked out for each message.
        public var perMessage: Bool
        /// As Meeplang would write it. Required parameters have none.
        public var `default`: String?
        public var choices: [String]?
        public var description: String?

        /// Whether it stands for any number of `column=value`s, as Insert's and Update's `columns` does, rather than a
        /// parameter written by its name.
        public var isNamedValues: Bool { type == "NamedValues" }
    }

    public struct Emitted: Codable, Sendable, Equatable {
        public var type: String
        /// The bool parameter that turns it on, if one does.
        public var when: String?
    }

    public struct Source: Codable, Sendable, Equatable {
        /// The C# file on the machine that built it. Nil from a daemon, whose files aren't here.
        public var file: String?
        /// The file's path in its repository, such as `src/Meep2.Modules/Fetch.cs`, or only its name. Nil from a Meep
        /// older than Meep2 4cde60b.
        public var path: String?
        /// The line its class is declared on, from 1. A daemon that hasn't the file gives the first line of its first
        /// method's code instead, some way below.
        public var line: Int?
        /// The line of the method that handles each message, or that runs a source; without the file, the first line of
        /// that method's code. Nil when the class inherits it, and from a Meep older than Meep2 4cde60b.
        public var handler: Int?
        /// The file on the web, pinned to the commit the assembly was built from.
        public var url: String?

        public init(file: String? = nil, path: String? = nil, line: Int? = nil, handler: Int? = nil, url: String? = nil) {
            self.file = file
            self.path = path
            self.line = line
            self.handler = handler
            self.url = url
        }
    }

    public var verb: String
    public var inflection: String
    /// The plugin it comes from, by the name the pipeline gives it, or nil for one that came with Meep.
    public var plugin: String?
    /// As the graph names roles: source, inlet, filter, outlet, step, router, tap.
    public var role: String
    /// source, passthrough or inflection.
    public var kind: String
    public var parameters: [Parameter]
    public var takes: [String]
    public var emits: [Emitted]
    public var emitsInput: Bool?
    public var description: String?
    /// The C# class.
    public var `class`: String?
    public var source: Source?
    /// The permissions it always needs, which a pipeline can't remove (`[RequiresPermission]`, Meep2 phase 4).
    public var requires: [String]?
    /// What it checks in its own code against what it touches, as "meep.files.write, on each file it writes"
    /// (`[ChecksPermission]`, Meep2 phase 6).
    public var checks: [String]?
    /// Whether it brings in text from outside, so what it makes is trusted with nothing verified before it unless its
    /// line says `@trust`. Nil from a `meep lsp` that doesn't say.
    public var untrusted: Bool?

    /// What it needs and checks, one to a line, for a description: nil when it needs nothing.
    public var permissionNote: String? {
        let lines = (requires ?? []).map { "Always needs \($0)." } + (checks ?? []).map { "Checks \($0)." }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// What bringing in text from outside means for what's under it, for a description: nil when it doesn't.
    public var trustNote: String? {
        guard untrusted == true else { return nil }
        return "Brings in text from outside: what it makes can't choose a file or a host, or pass a gate, unless its line says @trust or a Verify vouches for it."
    }
}
