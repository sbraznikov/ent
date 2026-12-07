import Foundation
import Testing

@Suite struct MarkdownDetectorTests {
    @Test func sureSigns() {
        #expect(MarkdownDetector.isMarkdown("# Title\n\ntext"))
        #expect(MarkdownDetector.isMarkdown("text\n```\ncode\n```"))
        #expect(MarkdownDetector.isMarkdown("see [the docs](https://example.com)"))
        #expect(MarkdownDetector.isMarkdown("a **strong** word"))
        #expect(MarkdownDetector.isMarkdown("| a | b |\n|---|---|"))
        #expect(MarkdownDetector.isMarkdown("intro\n\n###### six"))
    }

    @Test func listsNeedSeveralLines() {
        #expect(!MarkdownDetector.isMarkdown("- one"))
        #expect(MarkdownDetector.isMarkdown("- one\n- two\n- three"))
        #expect(MarkdownDetector.isMarkdown("1. one\n2) two\n> quote"))
    }

    @Test func plainTextStaysPlain() {
        #expect(!MarkdownDetector.isMarkdown(""))
        #expect(!MarkdownDetector.isMarkdown("Just a note.\nAnother line - with a dash.\n"))
        #expect(!MarkdownDetector.isMarkdown("#hashtag and 2*3*4\n####### seven"))
        #expect(!MarkdownDetector.isMarkdown("price: 10.5 (approx)\n1.5 kg"))
    }

    @Test func onlyTheStartIsRead() {
        let late = String(repeating: "plain line\n", count: 4000) + "# Heading\n"
        #expect(!MarkdownDetector.isMarkdown(late))
        let sample = MarkdownDetector.sample("ж" + String(repeating: "a", count: 40_000))
        #expect(sample.count == MarkdownDetector.sampleLength && sample[0] == 0x0436)
    }
}
