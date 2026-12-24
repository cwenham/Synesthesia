// Which module made a message or one of its ancestors, as far as the name a tap gives can say.

/// The module of a pipeline that a name in a tapped message's family stands for.
public enum MessageMaker: Sendable, Equatable {
    /// The module with this key, which can be picked out on the canvas.
    case module(String)
    /// More than one module it could be has that name, as copies `Distribute` makes of a named module do.
    case severalModules
    /// Messages reach the module whole from another pipeline or a recording, keeping the names of the modules that made
    /// them there, so the name may be one of that pipeline's.
    case maybeElsewhere
    /// No module the message could have come through has that name.
    case unknown
}

extension GraphModule {
    /// Whether messages come out of it as they were made somewhere else, with their ancestors: a `Listen` on a
    /// `meep://` address, or `Replay`.
    public var bringsMessagesWhole: Bool {
        switch verb {
        case "Replay": true
        case "Listen":
            inflections == ["Meep"] || parameters.contains { parameter in
                parameter.name == nil
                    && (parameter.value ?? parameter.text).trimmingPrefix("\"").lowercased().hasPrefix("meep://")
            }
        default: false
        }
    }
}

extension PipelineGraph {
    /// The keys of `key`'s module and every module its messages can have come through.
    public func upstream(of key: String) -> Set<String> {
        let sources = Dictionary(grouping: links, by: \.to).mapValues { $0.map(\.from) }
        var found: Set<String> = [key]
        var waiting = [key]
        while let next = waiting.popLast() {
            for from in sources[next] ?? [] where found.insert(from).inserted { waiting.append(from) }
        }
        return found
    }

    /// Whether messages out of `key`'s module can have come from another pipeline or a recording as they were made there,
    /// so the names in their families may not be this pipeline's.
    public func carriesOthersMessages(outOf key: String) -> Bool {
        let upstream = upstream(of: key)
        return modules.contains { upstream.contains($0.key) && $0.bringsMessagesWhole }
    }

    /// The module that `name`, as a message tapped at the output of `key`'s module gives it, stands for. Names aren't
    /// unique, so only modules the message can have come through are looked at.
    public func maker(called name: String, ofMessagesFrom key: String) -> MessageMaker {
        let upstream = upstream(of: key)
        let reached = modules.filter { upstream.contains($0.key) }
        if reached.contains(where: \.bringsMessagesWhole) { return .maybeElsewhere }
        let matches = reached.filter { $0.module == name || $0.name == name }
        switch matches.count {
        case 0: return .unknown
        case 1: return .module(matches[0].key)
        default: return .severalModules
        }
    }
}

extension TappedMessage {
    /// The type to call it by: its own, or for a message whose type isn't loaded on its daemon (a `RecordedMessage`, from
    /// a recording or another daemon), the type it was recorded as.
    public var typeName: String {
        recordedAs ?? type
    }

    /// The type a `RecordedMessage` was recorded as; nil for any other message.
    public var recordedAs: String? {
        guard type == "RecordedMessage" else { return nil }
        return content?["Type"]?["ShortName"]?.string
    }
}
