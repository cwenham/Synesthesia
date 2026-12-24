import Foundation

/// Colours Lua (5.4, as Meep2 runs it) in a stretch of Meeplang. It's a lexer, not a parser: a name is a function when
/// it's called, a member after a `.` or `:`, and otherwise a variable. Offsets are UTF-16, as ``Highlight``'s are.
struct LuaLexer {
    private let units: [UInt16]
    /// Where each unit is in the whole text, and where the last one ends: a quote doubled in `lua'…'` is one unit here
    /// and two there.
    private let offsets: [Int]
    private var at = 0
    private var highlights: [Highlight] = []

    /// Reads `range` of `text`. Between the quotes of a one-line script, `''` is a quote.
    init(_ text: [UInt16], in range: Range<Int>, quotesAreDoubled: Bool = false) {
        var units: [UInt16] = []
        var offsets: [Int] = []
        units.reserveCapacity(range.count)
        offsets.reserveCapacity(range.count + 1)
        var index = range.lowerBound
        while index < range.upperBound {
            units.append(text[index])
            offsets.append(index)
            let isDoubled = quotesAreDoubled && text[index] == .apostrophe && index + 1 < range.upperBound && text[index + 1] == .apostrophe
            index += isDoubled ? 2 : 1
        }
        offsets.append(range.upperBound)
        self.units = units
        self.offsets = offsets
    }

    static let keywords: Set<String> = [
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil", "not",
        "or", "repeat", "return", "then", "true", "until", "while",
    ]

    /// The libraries a script is given: Lua's own that are safe, and Meep's (Meep2's `docs/verbs.md`, Run).
    static let libraries: Set<String> = ["string", "table", "math", "utf8", "coroutine", "meep"]

    mutating func run() -> [Highlight] {
        while at < units.count {
            let start = at
            switch units[at] {
            case .space, .tab, .carriageReturn, .newline:
                at += 1
            case .minus where peek(1) == .minus:
                at += 2
                if !skipLongBracket() { skipToLineEnd() }
                add(start, .comment)
            case .quote, .apostrophe:
                skipString()
                add(start, .string)
            case .openBracket:
                if skipLongBracket() { add(start, .string) } else { at += 1 }
            case .digit0 ... .digit9:
                skipNumber()
                add(start, .number)
            case .dot where peek(1).map { (.digit0 ... .digit9).contains($0) } ?? false:
                skipNumber()
                add(start, .number)
            case .dot:
                while at < units.count, units[at] == .dot { at += 1 }
                // One dot joins a member to its table; two join strings, and three are a function's other arguments.
                if at - start > 1 { add(start, .operator) }
            case let unit where Self.isWordPart(unit):
                readWord(start)
            case let unit where Self.operators.contains(unit):
                while at < units.count, Self.operators.contains(units[at]), !(at > start && startsComment) { at += 1 }
                add(start, .operator)
            default:
                at += 1
            }
        }
        return highlights
    }

    private static let operators = Set("+-*/%^#&~|<>=".utf16)

    private var startsComment: Bool { units[at] == .minus && peek(1) == .minus }

    // MARK: Words

    private mutating func readWord(_ start: Int) {
        while at < units.count, Self.isWordPart(units[at]) { at += 1 }
        let word = String(decoding: units[start..<at], as: UTF16.self)
        let isMember = followsMemberMark(start)
        if Self.keywords.contains(word), !isMember {
            add(start, .keyword)
        } else if isCalled {
            add(start, .method)
        } else if isMember {
            add(start, .property)
        } else if word == "msg" {
            add(start, .builtin)
        } else if Self.libraries.contains(word) {
            add(start, .namespace)
        } else {
            add(start, .variable)
        }
    }

    /// Whether the word at `start` comes after `.` or `:`, but not `..` or a label's `::`.
    private func followsMemberMark(_ start: Int) -> Bool {
        var index = start - 1
        while index >= 0, units[index] == .space || units[index] == .tab { index -= 1 }
        guard index >= 0, units[index] == .dot || units[index] == .colon else { return false }
        return index == 0 || units[index - 1] != units[index]
    }

    /// Whether what's next calls the word just read: `(`, or the one string or table Lua lets a call take without them.
    private var isCalled: Bool {
        var index = at
        while index < units.count, units[index] == .space || units[index] == .tab { index += 1 }
        guard index < units.count else { return false }
        switch units[index] {
        case .openParen, .openBrace, .quote, .apostrophe: return true
        case .openBracket: return index + 1 < units.count && (units[index + 1] == .openBracket || units[index + 1] == .equals)
        default: return false
        }
    }

    private static func isWordPart(_ unit: UInt16) -> Bool {
        unit == .underscore || (.digit0 ... .digit9).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
    }

    // MARK: Literals

    /// `"…"` or `'…'`: it ends at its quote, or at its line's end unless a `\` carries it on.
    private mutating func skipString() {
        let quote = units[at]
        at += 1
        while at < units.count, units[at] != .newline {
            if units[at] == quote {
                at += 1
                return
            }
            guard units[at] == .backslash else {
                at += 1
                continue
            }
            // `\z` passes over all the space after it, line breaks included.
            let skipsSpace = peek(1) == .z
            at = min(at + (peek(1) == .carriageReturn && peek(2) == .newline ? 3 : 2), units.count)
            while skipsSpace, at < units.count, [.space, .tab, .carriageReturn, .newline].contains(units[at]) { at += 1 }
        }
    }

    /// `[[…]]`, or `[==[…]==]` with as many `=` at each end, over as many lines as it takes. False, moving nowhere, when
    /// there isn't one here.
    private mutating func skipLongBracket() -> Bool {
        guard at < units.count, units[at] == .openBracket else { return false }
        var level = 0
        while peek(1 + level) == .equals { level += 1 }
        guard peek(1 + level) == .openBracket else { return false }
        at += level + 2
        while at < units.count {
            if units[at] == .closeBracket, peek(level + 1) == .closeBracket, (0..<level).allSatisfy({ peek(1 + $0) == .equals }) {
                at += level + 2
                return true
            }
            at += 1
        }
        return true
    }

    /// `3`, `0x1F`, `2.5e-3`: the sign belongs to it only after an exponent's letter.
    private mutating func skipNumber() {
        let isHex = units[at] == .digit0 && (peek(1) == .x || peek(1) == .capitalX)
        while at < units.count {
            let unit = units[at]
            if Self.isWordPart(unit) || unit == .dot && peek(1) != .dot {
                at += 1
                let isExponent = isHex ? unit == .p || unit == .capitalP : unit == .e || unit == .capitalE
                if isExponent, at < units.count, units[at] == .plus || units[at] == .minus { at += 1 }
            } else {
                return
            }
        }
    }

    private mutating func skipToLineEnd() {
        while at < units.count, units[at] != .newline { at += 1 }
    }

    // MARK: Helpers

    private func peek(_ ahead: Int) -> UInt16? {
        at + ahead < units.count ? units[at + ahead] : nil
    }

    private mutating func add(_ start: Int, _ style: TokenStyle) {
        highlights.append(Highlight(range: offsets[start]..<offsets[at], style: style, isScript: true))
    }
}

/// The characters Lua's lexer looks for.
private extension UInt16 {
    static let tab: UInt16 = 0x09
    static let newline: UInt16 = 0x0A
    static let carriageReturn: UInt16 = 0x0D
    static let space: UInt16 = 0x20
    static let quote: UInt16 = 0x22
    static let apostrophe: UInt16 = 0x27
    static let openParen: UInt16 = 0x28
    static let plus: UInt16 = 0x2B
    static let minus: UInt16 = 0x2D
    static let dot: UInt16 = 0x2E
    static let digit0: UInt16 = 0x30
    static let digit9: UInt16 = 0x39
    static let colon: UInt16 = 0x3A
    static let equals: UInt16 = 0x3D
    static let capitalE: UInt16 = 0x45
    static let capitalP: UInt16 = 0x50
    static let capitalX: UInt16 = 0x58
    static let openBracket: UInt16 = 0x5B
    static let backslash: UInt16 = 0x5C
    static let closeBracket: UInt16 = 0x5D
    static let underscore: UInt16 = 0x5F
    static let e: UInt16 = 0x65
    static let p: UInt16 = 0x70
    static let x: UInt16 = 0x78
    static let z: UInt16 = 0x7A
    static let openBrace: UInt16 = 0x7B
}
