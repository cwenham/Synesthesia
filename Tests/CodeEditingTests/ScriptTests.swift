import Foundation
import LanguageClient
import MeepClient
import Testing
@testable import CodeEditing

/// Lua within Meeplang. The fixtures' tokens are `meep lsp`'s own: `scripts.meep`'s from Meep2 2.0.64, and the same
/// from 2.0.74, as are those of `machines.meep`.
@Suite("Scripts, coloured as Lua")
struct ScriptTests {
    private func lua(_ text: String) -> [String] {
        let units = Array(text.utf16)
        var lexer = LuaLexer(units, in: 0..<units.count)
        return lexer.run().map { "\(String(decoding: units[$0.range], as: UTF16.self)) \($0.style)" }
    }

    @Test func wordsAreColouredByWhatTheyDo() {
        #expect(lua("local n = meep.read(msg.path):upper()") == [
            "local keyword", "n variable", "= operator", "meep namespace", "read method", "msg builtin", "path property", "upper method",
        ])
        #expect(lua("function M.Kelvin(msg, ...) return not nil end") == [
            "function keyword", "M variable", "Kelvin method", "msg builtin", "... operator", "return keyword", "not keyword", "nil keyword", "end keyword",
        ])
        // A call can leave its brackets out before a string or a table, and a member can have a library's name.
        #expect(lua("f 'x' g{ a = t.table }") == ["f method", "'x' string", "g method", "a variable", "= operator", "t variable", "table property"])
        #expect(lua("a.b..c ::top:: goto top") == ["a variable", "b property", ".. operator", "c variable", "top variable", "goto keyword", "top variable"])
    }

    @Test func numbersStringsAndCommentsEndWhereLuaEndsThem() {
        #expect(lua("0x1F+2.5e-3-.5//1..2") == ["0x1F number", "+ operator", "2.5e-3 number", "- operator", ".5 number", "// operator", "1 number", ".. operator", "2 number"])
        #expect(lua(#""a\"b" 'it\'s' "open"# + "\nx") == [#""a\"b" string"#, #"'it\'s' string"#, "\"open string", "x variable"])
        #expect(lua("[[a\n]=] b]] [==[c]]d]==] t[1]") == ["[[a\n]=] b]] string", "[==[c]]d]==] string", "t variable", "1 number"])
        #expect(lua("a--b\n-1 --[[ c\nd ]] e --[=[ to the end") == [
            "a variable", "--b comment", "- operator", "1 number", "--[[ c\nd ]] comment", "e variable", "--[=[ to the end comment",
        ])
        #expect(lua("x = 1 ---- y") == ["x variable", "= operator", "1 number", "---- y comment"])
        #expect(lua("'a\\") == ["'a\\ string"], "a string cut off at its escape")
    }

    /// A fixture as `meep lsp` answers for it, with its scripts coloured.
    private func fixture(_ name: String = "scripts") throws -> (text: String, given: [Highlight], coloured: [Highlight]) {
        struct Tokens: Decodable {
            var legend: SemanticTokensLegend
            var data: [Int]
        }
        let text = try String(contentsOf: CodeFixtures.url("\(name).meep"), encoding: .utf8)
        let tokens = try JSONDecoder().decode(Tokens.self, from: Data(contentsOf: CodeFixtures.url("\(name)-tokens.json")))
        let lines = LineIndex(text)
        let given = Highlight.from(tokens.data, legend: tokens.legend, lines: lines)
        return (text, given, Highlight.colouringScripts(given, in: text, lines: lines))
    }

    @Test func scriptsAreFoundWhereMeepMarksThem() throws {
        let (text, given, _) = try fixture()
        let units = Array(text.utf16)
        let scripts = EmbeddedScript.find(in: units, lines: LineIndex(text), highlights: given).map { script in
            String(decoding: units[script.range], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        }
        #expect(scripts.count == 4, "the Liquid ones aren't Lua")
        #expect(scripts[0].first == "-- The first heading" && scripts[0].count == 4 && scripts[0].last?.hasSuffix(#"or "Untitled""#) == true)
        #expect(scripts[1] == ["return [[", "Meep", "]] .. msg.name"], "what's between the fences, however far left")
        #expect(scripts[2].first?.hasPrefix("if msg.Count") == true && scripts[2].last == "            return nil")
        #expect(scripts[3] == ["return msg.Count .. ''é'' -- done"])
    }

    @Test func theyAreColouredAndMeeplangIsLeftAsItWas() throws {
        let (text, given, coloured) = try fixture()
        let units = Array(text.utf16)
        let words = coloured.map { "\(String(decoding: units[$0.range], as: UTF16.self)) \($0.style)" }
        for expected in [
            "-- The first heading comment", "meep namespace", "read method", #""^#%s*(.-)\n" string"#, "```lua decorator", "``` decorator", "[[\nMeep\n]] string",
            "0x1F number", "--[[ or\n              else ]] comment", "''é'' string", "-- done comment",
        ] { #expect(words.contains(expected), "\(expected)") }
        // Nothing overlaps, they're in order, and all that's gone is the string the one-line script was.
        #expect(zip(coloured, coloured.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound })
        let kept = coloured.filter { !$0.isScript }
        let gone = given.filter { !kept.contains($0) }
        #expect(gone.map { String(decoding: units[$0.range], as: UTF16.self) } == ["'return msg.Count .. ''é'' -- done'"])
        #expect(!words.contains { $0.hasPrefix("<p>") || $0.hasPrefix("{{") }, "a Liquid template's lines stay plain")
    }

    /// A machine's states and moves can have scripts, which end where the state's own lines go on.
    @Test func aMachinesScriptsAreColouredToo() throws {
        let (text, given, coloured) = try fixture("machines")
        let units = Array(text.utf16)
        let scripts = EmbeddedScript.find(in: units, lines: LineIndex(text), highlights: given).map { script in
            String(decoding: units[script.range], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        }
        #expect(scripts.count == 2 && scripts[1] == [#"return "off""#])
        #expect(scripts[0].count == 2 && scripts[0][0] == #"-- on "push" -> off"# && scripts[0][1].hasSuffix("end"))
        let words = coloured.map { "\(String(decoding: units[$0.range], as: UTF16.self)) \($0.style)\($0.isScript ? " lua" : "")" }
        #expect(words.contains(#"-- on "push" -> off comment lua"#) && words.contains("then keyword lua"))
        // The machine's own are Meeplang's still, on the line after the script as before it.
        #expect(words.contains("machine keyword") && words.contains("remember keyword") && words.contains("to keyword"))
        #expect(zip(coloured, coloured.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound })
    }

    /// While a line under a script can't be read, it has no colours either: its indent says it isn't the script's.
    @Test(arguments: ["\n", "\r\n"]) func aScriptEndsWhereItsIndentDoes(lineEnd: String) {
        let text = ["Run", "    script = lua:", "        return 1", "", "        -- x", "    garbled", "        more"].joined(separator: lineEnd)
        let units = Array(text.utf16)
        let lines = LineIndex(text)
        let start = lines.range(ofLine: 1).lowerBound + 13
        let given = [Highlight(range: 0..<3, style: .verb), Highlight(range: start..<start + 3, style: .keyword)]
        let coloured = Highlight.colouringScripts(given, in: text, lines: lines).filter(\.isScript)
        #expect(coloured.map { String(decoding: units[$0.range], as: UTF16.self).trimmingCharacters(in: .newlines) } == ["return", "1", "-- x"])
        // With nothing under it yet, there's nothing to colour.
        let bare = String(decoding: units[..<lines.range(ofLine: 1).upperBound], as: UTF16.self)
        #expect(Highlight.colouringScripts(given, in: bare, lines: LineIndex(bare)) == given)
    }
}

/// The same against the real `meep lsp`, when `MEEP_EXECUTABLE` names one.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEEP_EXECUTABLE"] != nil))
struct LiveScriptTests {
    @Test func aPipelinesScriptsAreColouredAsTheyreTyped() async throws {
        let meep = ProcessInfo.processInfo.environment["MEEP_EXECUTABLE"]!
        let service = LanguageService {
            let process = try LanguageServerProcess(executable: meep)
            return try await MeepLanguageServer.start(over: process.stream)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("synesthesia-scripts-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("scripts.meep").path
        var text = try String(contentsOf: CodeFixtures.url("scripts.meep"), encoding: .utf8)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        let document = MeeplangDocument(path: path, text: text, service: service)
        defer { document.close() }
        func words() -> [String] {
            let units = Array(document.text.utf16)
            return document.highlights.filter(\.isScript).map { String(decoding: units[$0.range], as: UTF16.self) }
        }
        #expect(await eventually { document.highlightsVersion == document.version && words().contains("0x1F") && document.answer?.graph != nil })
        #expect(words().contains("-- The first heading") && words().contains("''é''"))
        // The module with the script under it runs to the end of the script's last line.
        let own = try #require(document.answer?.graph?.modules.first { $0.name == "Own" }?.key)
        let range = try #require(document.range(of: own))
        #expect(String(decoding: Array(text.utf16)[range], as: UTF16.self).hasSuffix("            return nil"))

        text = text.replacingOccurrences(of: "            return nil\n", with: "            return nil\n            -- typed\n")
        document.edit(text)
        #expect(await eventually { document.highlightsVersion == document.version && words().contains("-- typed") })
        await service.stop()
    }
}
