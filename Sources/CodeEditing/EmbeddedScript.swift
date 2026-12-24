import Foundation

/// A Lua script written in Meeplang: the lines under `script Name lua` or `script = lua:`, or a one-line `lua'…'`.
///
/// `meep lsp` marks `lua` as a keyword wherever it reads a script, and gives the lines under it no tokens, for the editor
/// to colour (Meep2's hand-over). So where scripts are comes from its answer, not from reading Meeplang here.
struct EmbeddedScript: Equatable {
    /// Its own text, without a one-line script's quotes or a fence's lines.
    var range: Range<Int>
    /// The string token holding it, quotes included, when it's on one line.
    var string: Range<Int>?
    /// The ``` that open and close it, when it's fenced.
    var fences: [Range<Int>] = []

    /// Every script among `highlights`, which are `meep lsp`'s for `units`, in order.
    static func find(in units: [UInt16], lines: LineIndex, highlights: [Highlight]) -> [EmbeddedScript] {
        let coloured = Set(highlights.map { lines.line(at: $0.range.lowerBound) })
        return highlights.indices.compactMap { index in
            let token = highlights[index]
            guard token.style == .keyword, token.range.upperBound <= units.count, units[token.range].elementsEqual("lua".utf16) else { return nil }
            if index + 1 < highlights.count, highlights[index + 1].style == .string, highlights[index + 1].range.lowerBound == token.range.upperBound {
                let string = highlights[index + 1].range
                guard string.count >= 2 else { return nil }
                return EmbeddedScript(range: string.lowerBound + 1..<string.upperBound - 1, string: string)
            }
            return LineReader(units: units, lines: lines, coloured: coloured).script(under: lines.line(at: token.range.lowerBound))
        }
    }

    /// Reads the lines under a header that `meep lsp` left without colours.
    private struct LineReader {
        let units: [UInt16]
        let lines: LineIndex
        let coloured: Set<Int>

        func script(under header: Int) -> EmbeddedScript? {
            let first = header + 1
            guard isLeft(first) else { return nil }
            if let fence = fence(on: first) {
                var last = first + 1
                while isLeft(last), self.fence(on: last).map({ $0.count == 3 && indent(of: last) == indent(of: first) }) != true { last += 1 }
                let range = lines.range(ofLine: first).upperBound..<lines.range(ofLine: last - 1).upperBound
                return EmbeddedScript(range: range, fences: [fence] + (isLeft(last) ? self.fence(on: last).map { [$0] } ?? [] : []))
            }
            // A line that isn't deeper than the header isn't the script's, even when nothing on it could be read.
            var last = first
            while isLeft(last), isBlank(last) || indent(of: last) > indent(of: header) { last += 1 }
            guard last > first else { return nil }
            return EmbeddedScript(range: lines.range(ofLine: first).lowerBound..<lines.range(ofLine: last - 1).upperBound)
        }

        private func isLeft(_ line: Int) -> Bool {
            line < lines.lineCount && !coloured.contains(line)
        }

        private func indent(of line: Int) -> Int {
            units[lines.range(ofLine: line)].prefix { $0 == 0x20 || $0 == 0x09 }.count
        }

        private func isBlank(_ line: Int) -> Bool {
            units[lines.range(ofLine: line)].allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        }

        /// The ``` on a line that has nothing before it, with the language after it if it names one.
        private func fence(on line: Int) -> Range<Int>? {
            let range = lines.range(ofLine: line)
            let start = range.lowerBound + indent(of: line)
            guard units[start..<range.upperBound].starts(with: [0x60, 0x60, 0x60]) else { return nil }
            let end = units[start..<range.upperBound].lastIndex { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D } ?? start
            return start..<end + 1
        }
    }
}

extension Highlight {
    /// `highlights`, which are `meep lsp`'s for `text`, with the Lua in it coloured too.
    static func colouringScripts(_ highlights: [Highlight], in text: String, lines: LineIndex) -> [Highlight] {
        let units = Array(text.utf16)
        let scripts = EmbeddedScript.find(in: units, lines: lines, highlights: highlights)
        guard !scripts.isEmpty else { return highlights }
        // A one-line script's string gives way to its quotes and what's between them.
        let strings = Set(scripts.compactMap(\.string))
        var coloured = highlights.filter { !strings.contains($0.range) }
        for script in scripts {
            if let string = script.string {
                coloured.append(Highlight(range: string.lowerBound..<string.lowerBound + 1, style: .string))
                coloured.append(Highlight(range: string.upperBound - 1..<string.upperBound, style: .string))
            }
            coloured += script.fences.map { Highlight(range: $0, style: .decorator) }
            var lexer = LuaLexer(units, in: script.range, quotesAreDoubled: script.string != nil)
            coloured += lexer.run()
        }
        return coloured.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
