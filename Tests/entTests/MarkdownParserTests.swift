import Foundation
import Testing

@Suite struct MarkdownParserTests {
    /// The style of each UTF-16 unit of `text`, for compact expectations.
    private func styles(_ text: String, inFence: Bool = false) -> [MarkdownStyle] {
        let line = MarkdownParser.parse(text, inFence: inFence)
        var result = [MarkdownStyle](repeating: [], count: (text as NSString).length)
        for run in line.runs {
            for index in run.range.location..<NSMaxRange(run.range) { result[index] = run.style }
        }
        return result
    }

    private func style(_ text: String, of needle: String, inFence: Bool = false) -> MarkdownStyle {
        let location = (text as NSString).range(of: needle).location
        return styles(text, inFence: inFence)[location]
    }

    @Test func headings() {
        #expect(style("# Title", of: "#") == [.bold, .marker])
        #expect(style("### Title", of: "Title") == .bold)
        #expect(style("#hashtag", of: "hash") == [])
        #expect(style("####### seven", of: "seven") == [])
    }

    @Test func strongAndEmphasis() {
        let text = "a **bold** and *it* and _it2_ and __b2__"
        #expect(style(text, of: "bold") == .bold)
        #expect(style(text, of: "**") == .marker)
        #expect(style(text, of: "it*") == .italic)
        #expect(style(text, of: "it2") == .italic)
        #expect(style(text, of: "b2") == .bold)
        #expect(style(text, of: "and") == [])
        #expect(style("snake_case_name", of: "case") == [])
        #expect(style("2 * 3 * 4", of: "3") == [])
        #expect(style("** not bold **", of: "not") == [])
    }

    @Test func codeSpans() {
        let text = "run `make **all**` now"
        #expect(style(text, of: "make") == .code)
        #expect(style(text, of: "all") == .code)  // no Markdown inside code
        #expect(style("``a ` b``", of: "b") == .code)
        #expect(style("an ` unmatched backtick", of: "unmatched") == [])
    }

    @Test func listsTasksAndQuotes() {
        #expect(style("- item", of: "-") == .accent)
        #expect(style("12. item", of: "12.") == .accent)
        #expect(style("- [x] done", of: "[x]") == .marker)
        #expect(style("- [x] done", of: "done") == [.secondary, .strike])
        #expect(style("- [ ] open", of: "open") == [])
        #expect(style("> quote", of: ">") == [.secondary, .marker])
        #expect(style("> quote", of: "quote") == .secondary)
        #expect(style("-not a list", of: "-") == [])
    }

    @Test func fences() {
        let open = MarkdownParser.parse("```swift\n", inFence: false)
        #expect(open.endsInFence)
        #expect(open.runs == [.init(range: NSRange(location: 0, length: 8), style: [.block, .marker])])
        let inside = MarkdownParser.parse("**x**\n", inFence: true)
        #expect(inside.endsInFence)
        #expect(inside.runs.map(\.style) == [.block])
        #expect(!MarkdownParser.parse("~~~\n", inFence: true).endsInFence)
        #expect(!MarkdownParser.parse("    ```\n", inFence: false).endsInFence)  // indented four: not a fence
    }

    @Test func surrogatePairsKeepUTF16Ranges() {
        let text = "👋 **hi** 👋"
        #expect(style(text, of: "hi") == .bold)
    }

    /// The old regular expressions took seconds on these; the parser is linear.
    @Test func pathologicalLinesAreFast() {
        let lines = [
            "x" + String(repeating: "`", count: 20_000),
            String(repeating: "`a", count: 5_000),
            String(repeating: "**a", count: 3_300),
            String(repeating: "*a ", count: 3_300),
            String(repeating: "_a", count: 5_000),
            String(repeating: "`", count: 1) + String(repeating: "``", count: 4_999),
        ]
        for line in lines {
            let start = Date()
            _ = MarkdownParser.parse(line, inFence: false)
            let elapsed = Date().timeIntervalSince(start)
            #expect(elapsed < 0.1, "\(line.prefix(12))… took \(elapsed) s")
        }
    }

    @Test func veryLongLinesSkipInlineMarkdown() {
        let long = "**" + String(repeating: "a", count: MarkdownParser.inlineLimit) + "**"
        #expect(MarkdownParser.parse(long, inFence: false).runs.isEmpty)
        let heading = "# " + String(repeating: "a", count: MarkdownParser.inlineLimit)
        #expect(MarkdownParser.parse(heading, inFence: false).runs.first?.style == [.bold, .marker])
    }
}
