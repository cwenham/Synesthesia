import CoreGraphics
import CoreText
import Foundation

/// One glyph of shaped text: which font and glyph, and where its origin is from the text's origin, in points at the
/// font's size, y down.
public struct ShapedGlyph {
    public var font: CTFont
    public var glyph: CGGlyph
    public var position: CGPoint
}

/// A line of text shaped by Core Text, with fallback fonts for characters the system font lacks.
public struct ShapedText {
    public var width: CGFloat
    public var ascent: CGFloat
    public var descent: CGFloat
    public var glyphs: [ShapedGlyph]
}

/// Shapes and measures the stage's text, so layout measures labels exactly as the renderer will draw them.
@MainActor
public final class TextShaper {
    public static let shared = TextShaper()

    private var fonts: [StageFont: CTFont] = [:]
    private var shaped = RecentCache<ShapeKey, ShapedText>(4000)
    private var cut = RecentCache<CutKey, String>(4000)

    private struct ShapeKey: Hashable {
        var string: String
        var font: StageFont
    }

    private struct CutKey: Hashable {
        var string: String
        var font: StageFont
        var width: CGFloat
    }

    public init() {}

    /// The system font at a size and weight.
    public func font(_ font: StageFont) -> CTFont {
        if let existing = fonts[font] { return existing }
        let base = CTFontCreateUIFontForLanguage(.system, font.size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, font.size, nil)
        let weight: CGFloat = switch font.weight {
        case .regular: 0
        case .medium: 0.23
        case .semibold: 0.3
        }
        var attributes: [CFString: Any] = [kCTFontTraitsAttribute: [kCTFontWeightTrait: weight]]
        if font.monospacedDigits {
            attributes[kCTFontFeatureSettingsAttribute] = [[
                kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
                kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector,
            ]]
        }
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), attributes as CFDictionary)
        let made = CTFontCreateWithFontDescriptor(descriptor, font.size, nil)
        fonts[font] = made
        return made
    }

    public func shape(_ string: String, font: StageFont) -> ShapedText {
        shaped.value(for: ShapeKey(string: string, font: font)) { shapeAnew(string, font: font) }
    }

    private func shapeAnew(_ string: String, font: StageFont) -> ShapedText {
        let ctFont = self.font(font)
        let attributed = NSAttributedString(string: string, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): ctFont])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        var glyphs: [ShapedGlyph] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? ctFont
            var ids = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for index in 0..<count {
                glyphs.append(ShapedGlyph(font: runFont, glyph: ids[index], position: CGPoint(x: positions[index].x, y: -positions[index].y)))
            }
        }
        return ShapedText(width: width, ascent: ascent, descent: descent, glyphs: glyphs)
    }

    public func width(of string: String, font: StageFont) -> CGFloat {
        shape(string, font: font).width
    }

    /// `string`, cut short with an ellipsis to fit `width`.
    public func truncated(_ string: String, font: StageFont, width: CGFloat) -> String {
        guard self.width(of: string, font: font) > width else { return string }
        return cut.value(for: CutKey(string: string, font: font, width: width)) {
            let characters = Array(string)
            func attempt(_ count: Int) -> String { String(characters.prefix(count)).trimmingCharacters(in: .whitespaces) + "…" }
            // The most characters that fit, halving what's left to choose from: nothing's narrower for having more of them.
            var fits = 0, tooMany = characters.count
            while tooMany - fits > 1 {
                let middle = (fits + tooMany) / 2
                if shapeAnew(attempt(middle), font: font).width <= width { fits = middle } else { tooMany = middle }
            }
            return attempt(fits)
        }
    }
}

/// What was worked out lately. Rates change all the time, so it doesn't keep every string ever drawn; but it forgets only what
/// hasn't been asked for in a while, since forgetting everything at once would have it all worked out again in one frame.
struct RecentCache<Key: Hashable, Value> {
    private let size: Int
    private var recent: [Key: Value] = [:]
    private var older: [Key: Value] = [:]

    /// Keeps at least the last `size` things asked for, and at most twice as many.
    init(_ size: Int) { self.size = size }

    mutating func value(for key: Key, _ make: () -> Value) -> Value {
        if let value = recent[key] { return value }
        let value = older[key] ?? make()
        if recent.count >= size { (older, recent) = (recent, [:]) }
        recent[key] = value
        return value
    }
}
