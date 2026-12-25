import Testing
@testable import MeepClient

/// What two versions of Meep say about whether they're the same build.
struct MeepVersionTests {
    @Test func aVersionIsReadFromADaemonOrFromWhatMeepPrints() {
        #expect(MeepVersion("2.0.60")?.description == "2.0.60")
        #expect(MeepVersion("2.0.60+ac0c7d2")?.description == "2.0.60")
        #expect(MeepVersion(printed: "meep 2.0.44 on .NET 11.0.0\n")?.description == "2.0.44")
        #expect(MeepVersion("simulated") == nil && MeepVersion("?") == nil && MeepVersion("") == nil)
        #expect(MeepVersion(printed: "command not found") == nil)
    }

    @Test func onlyNumberedBuildsCanBeToldApart() {
        func compare(_ one: String, _ other: String) -> MeepVersion.Comparison { MeepVersion.compare(MeepVersion(one), MeepVersion(other)) }
        #expect(compare("2.0.60", "2.0.60") == .same)
        #expect(compare("2.0.60", "2.0.44") == .different)
        // Every build before Meep2 fa6b467 said 1.0.0, so two of them may differ, but neither is a later one.
        #expect(compare("1.0.0", "1.0.0") == .unknown)
        #expect(compare("1.0.0", "2.0.60") == .different && compare("2.0.0", "1.0.0") == .different)
        // One built without git doesn't know its number.
        #expect(compare("2.0.0", "2.0.60") == .unknown && compare("2.0.0", "2.0.0") == .unknown)
        #expect(compare("simulated", "2.0.60") == .unknown)
    }

    @Test func aVersionIsAtLeastAnotherByItsNumbers() {
        #expect(MeepVersion("2.0.74")?.isAtLeast("2.0.74") == true && MeepVersion("2.0.100")?.isAtLeast("2.0.74") == true)
        #expect(MeepVersion("2.0.9")?.isAtLeast("2.0.74") == false && MeepVersion("1.0.0")?.isAtLeast("2.0.74") == false)
        #expect(MeepVersion("2.1.0-beta")?.isAtLeast("2.0.74") == false, "one that isn't all numbers doesn't tell")
    }

    @Test func buildsWithOneVersionAreToldApartByTheirCommits() throws {
        func build(_ version: String, _ commit: String? = nil, uncommitted: Bool = false) throws -> MeepBuild {
            try #require(MeepBuild(version: version, commit: commit, uncommitted: uncommitted))
        }
        let (one, other) = (try build("2.0.74", "bdef38aad95954b2"), try build("2.0.74", "edd74d4c0ffee000"))
        #expect(MeepBuild.compare(one, one) == .same && one.isExactly(one))
        #expect(MeepBuild.compare(one, other) == .different)
        // The same commit under two numbers, as on a branch and on main, is still one build.
        #expect(MeepBuild.compare(one, try build("2.0.75", "bdef38aad95954b2")) == .same)
        // One that doesn't give its commit is compared by version, and isn't certain.
        let older = try build("2.0.74")
        #expect(MeepBuild.compare(one, older) == .same && !one.isExactly(older))
        // Two with changes from the same commit may have different ones.
        let changed = try build("2.0.74", "bdef38aad95954b2", uncommitted: true)
        #expect(MeepBuild.compare(changed, changed) == .unknown && MeepBuild.compare(changed, one) == .different)
        #expect(one.inFull == "2.0.74 at bdef38a" && changed.inFull == "2.0.74 at bdef38a with uncommitted changes" && older.inFull == "2.0.74")
        #expect(MeepBuild(version: "simulated", commit: "bdef38a", uncommitted: false) == nil)
        #expect(MeepBuild.compare(nil, one) == .unknown)
    }
}
