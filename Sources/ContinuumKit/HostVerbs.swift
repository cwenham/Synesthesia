import MeepClient

// What a host's own Meep has, rather than this Mac's: its verbs, with where the C# it runs is (Meep2's prompt 9).

/// A host's verbs, being read or read, and what they were read from: while that's the same, so are they.
struct KeptVerbs {
    var from: String
    var reading: Task<[VerbEntry]?, Never>
}

extension MeepHost {
    /// Whether it's another machine, whose files aren't here.
    public var isElsewhere: Bool {
        switch kind {
        case .remote, .https: true
        case .local, .simulated: false
        }
    }

    /// Every verb and inflection its own Meep has, or with `pipeline`, those that one can use, its plugins' included.
    /// Asked for once, until its daemon restarts or the pipeline's graph changes. Nil when it can't be reached, or won't
    /// say, as a daemon from before Meep2 4cde60b doesn't.
    public func verbs(for pipeline: MeepPipeline? = nil) async -> [VerbEntry]? {
        guard isReachable, let link, let info else { return nil }
        let name = pipeline?.name ?? ""
        let from = "\(info.processId) \(info.build?.inFull ?? "") \(pipeline?.graph?.version ?? 0)"
        if let kept = verbsKept[name], kept.from == from { return await kept.reading.value }
        let reading = Task { () -> [VerbEntry]? in
            do {
                return try await link.verbs(for: pipeline?.name)
            } catch HostError.refused {
                return nil
            } catch {
                // It may answer next time.
                if self.verbsKept[name]?.from == from { self.verbsKept[name] = nil }
                return nil
            }
        }
        verbsKept[name] = KeptVerbs(from: from, reading: reading)
        return await reading.value
    }

    /// The verbs of its own Meep when they may not be those of `here`, this Mac's: when it's another machine, or its
    /// daemon here runs another build. Nil when this Mac's are the same, or it won't say.
    public func verbs(for pipeline: MeepPipeline? = nil, unlessThoseOf here: MeepBuild?) async -> [VerbEntry]? {
        guard isElsewhere || MeepBuild.compare(info?.build, here) == .different else { return nil }
        return await verbs(for: pipeline)
    }
}

extension Continuum {
    /// The host whose daemon has the lasting ID `id`, if it's followed.
    public func hostOfDaemon(_ id: String) -> MeepHost? {
        hosts.first { $0.identity?.id == id }
    }

    /// The module a message from another pipeline came from, when its daemon is followed and still has it; or only its
    /// pipeline, when the message doesn't say which module or it has gone. Nil for a recording's: its pipeline may have
    /// changed since, and its keys with it.
    public func address(of origin: MessageOrigin) -> MeepAddress? {
        guard !origin.isRecorded, let daemon = origin.daemon, let name = origin.pipeline,
              let pipeline = hostOfDaemon(daemon)?.pipeline(name) else { return nil }
        guard let key = origin.module, pipeline.module(key) != nil else { return pipeline.address }
        return pipeline.address.module(key)
    }

    /// Where a message came from, for people: its pipeline, and the host it's on by its title if it's followed.
    public func place(of origin: MessageOrigin) -> String {
        let host = origin.daemon.flatMap { hostOfDaemon($0)?.title }
        let pipeline = origin.pipeline ?? "another pipeline"
        if origin.isRecorded { return "a recording\(origin.pipeline.map { " of \($0)" } ?? "")\(host.map { " on \($0)" } ?? "")" }
        return "\(pipeline) on \(host ?? (origin.daemon == nil ? "another host" : "a host not followed here"))"
    }
}
