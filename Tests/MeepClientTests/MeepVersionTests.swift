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
}
