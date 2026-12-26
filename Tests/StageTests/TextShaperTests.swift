import CoreGraphics
import Foundation
import Testing
@testable import Stage

@MainActor
struct TextShaperTests {
    private let font = Theme.standard.labels.titleFont

    @Test func cutsTextAtTheLastCharacterThatFits() {
        let shaper = TextShaper(), text = "Orders waiting for the warehouse to pick them"
        #expect(shaper.truncated(text, font: font, width: 10_000) == text)
        #expect(shaper.truncated(text, font: font, width: 1) == "…")
        for width in stride(from: CGFloat(20), through: 280, by: 13) {
            let cut = shaper.truncated(text, font: font, width: width)
            guard cut != text else { continue }
            #expect(cut.hasSuffix("…") && shaper.width(of: cut, font: font) <= width)
            // One more character, as the way it was done before would have found, doesn't fit.
            let longer = (1...text.count).map { String(text.prefix($0)).trimmingCharacters(in: .whitespaces) + "…" }
                .last { shaper.width(of: $0, font: font) <= width }
            #expect(cut == longer ?? "…")
        }
    }

    @Test func aFullCacheKeepsWhatIsStillAskedFor() {
        var cache = RecentCache<Int, Int>(10), made: [Int] = []
        func ask(_ key: Int) -> Int { cache.value(for: key) { made.append(key); return key * 2 } }
        for key in 1...100 {
            #expect(ask(0) == 0)
            #expect(ask(key) == key * 2)
        }
        #expect(made.filter { $0 == 0 }.count == 1, "asked for all along")
        made = []
        _ = ask(100)
        #expect(made.isEmpty)
        _ = ask(1)
        #expect(made == [1], "long since forgotten")
    }
}
