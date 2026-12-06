import XCTest


/// Texts are written with the selection in them: `|` is the cursor, `«…»` a selection.
final class MarkdownEditingTests: XCTestCase {
    private typealias E = MarkdownEditing

    private func parse(_ marked: String) -> (NSString, NSRange) {
        var text = marked
        if let caret = text.range(of: "|") {
            let location = text.utf16.distance(from: text.utf16.startIndex, to: caret.lowerBound.samePosition(in: text.utf16)!)
            text.removeSubrange(caret)
            return (text as NSString, NSRange(location: location, length: 0))
        }
        let open = text.range(of: "«")!
        let start = text.utf16.distance(from: text.utf16.startIndex, to: open.lowerBound.samePosition(in: text.utf16)!)
        text.removeSubrange(open)
        let close = text.range(of: "»")!
        let end = text.utf16.distance(from: text.utf16.startIndex, to: close.lowerBound.samePosition(in: text.utf16)!)
        text.removeSubrange(close)
        return (text as NSString, NSRange(location: start, length: end - start))
    }

    private func render(_ string: NSString, _ selection: NSRange) -> String {
        let mutable = NSMutableString(string: string)
        if selection.length == 0 {
            mutable.insert("|", at: selection.location)
        } else {
            mutable.insert("»", at: NSMaxRange(selection))
            mutable.insert("«", at: selection.location)
        }
        return mutable as String
    }

    private func run(_ marked: String, _ make: (NSString, NSRange) -> E.Edit?) -> String? {
        let (string, selection) = parse(marked)
        guard let edit = make(string, selection) else { return nil }
        let result = NSMutableString(string: string)
        result.replaceCharacters(in: edit.range, with: edit.replacement)
        return render(result, edit.selection)
    }

    // MARK: Return

    private func enter(_ marked: String, inFence: Bool = false) -> String? {
        run(marked) { E.newline(in: $0, selection: $1, inFence: inFence) }
    }

    func testReturnContinuesLists() {
        XCTAssertEqual(enter("- one|"), "- one\n- |")
        XCTAssertEqual(enter("  * one|\nnext"), "  * one\n  * |\nnext")
        XCTAssertEqual(enter("9. nine|"), "9. nine\n10. |")
        XCTAssertEqual(enter("3) three|"), "3) three\n4) |")
        XCTAssertEqual(enter("- [x] done|"), "- [x] done\n- [ ] |")
        XCTAssertEqual(enter("- [ ] to|do"), "- [ ] to\n- [ ] |do")
        XCTAssertEqual(enter("-\tone|"), "-\tone\n-\t|")
    }

    func testReturnInEmptyItemEndsTheList() {
        XCTAssertEqual(enter("- one\n- |"), "- one\n|")
        XCTAssertEqual(enter("- one\n    - [ ] |\nafter"), "- one\n|\nafter")
    }

    func testReturnElsewhereIsPlain() {
        XCTAssertNil(enter("plain|"))
        XCTAssertNil(enter("**bold**|"))
        XCTAssertNil(enter("---|"))
        XCTAssertNil(enter("-|"))
        XCTAssertNil(enter("- one|", inFence: true))
        XCTAssertNil(enter("-| one"))
        XCTAssertNil(enter("- «one\ntwo»"))
    }

    // MARK: Tab

    private func tab(_ marked: String, outdent: Bool = false) -> String? {
        run(marked) { E.indent(in: $0, selection: $1, outdent: outdent) }
    }

    func testTabNestsUnderTheItemAbove() {
        XCTAssertEqual(tab("- one\n- tw|o"), "- one\n  - tw|o")
        XCTAssertEqual(tab("1. one\n2. tw|o"), "1. one\n   2. tw|o")
        XCTAssertEqual(tab("- one\n- «two\n- three»"), "- one\n  - «two\n  - three»")
        XCTAssertEqual(tab("- one\n\n- tw|o"), "- one\n\n  - tw|o")
    }

    func testShiftTabGoesBackToTheParent() {
        XCTAssertEqual(tab("- one\n  - tw|o", outdent: true), "- one\n- tw|o")
        XCTAssertEqual(tab("1. one\n   - a\n     - b|", outdent: true), "1. one\n   - a\n   - b|")
        XCTAssertEqual(tab("    - lo|st", outdent: true), "- lo|st")
    }

    func testTabOutsideListsIsPlain() {
        XCTAssertNil(tab("plain|"))
        XCTAssertNil(tab("- «one\nplain»"))
        // A list item already at the left edge: handled, but nothing changes.
        XCTAssertEqual(tab("- on|e", outdent: true), "- on|e")
    }

    // MARK: Tasks

    private func task(_ marked: String) -> String? {
        run(marked) { E.toggleTasks(in: $0, selection: $1) }
    }

    func testToggleTask() {
        XCTAssertEqual(task("- [ ] bu|y"), "- [x] bu|y")
        XCTAssertEqual(task("- [X] bu|y"), "- [ ] bu|y")
        XCTAssertEqual(task("- bu|y"), "- [ ] bu|y")
        XCTAssertEqual(task("  bu|y"), "  - [ ] bu|y")
        XCTAssertEqual(task("1. bu|y"), "1. [ ] bu|y")
    }

    func testToggleTasksAcrossLines() {
        // Some open: all ticked. All ticked: all open.
        XCTAssertEqual(task("«- [x] a\n- [ ] b\n\n- [ ] c»"), "«- [x] a\n- [x] b\n\n- [x] c»")
        XCTAssertEqual(task("«- [x] a\n- [x] b»"), "«- [ ] a\n- [ ] b»")
        XCTAssertEqual(task("«a\n- b»"), "«- [ ] a\n- [ ] b»")
        XCTAssertNil(task("|"))
    }

    // MARK: Wrapping

    private func bold(_ marked: String) -> String? { run(marked) { E.toggleBold(in: $0, selection: $1) } }
    private func code(_ marked: String) -> String? { run(marked) { E.toggleCode(in: $0, selection: $1) } }

    func testBold() {
        XCTAssertEqual(bold("a «word» b"), "a **«word»** b")
        XCTAssertEqual(bold("a **«word»** b"), "a «word» b")
        XCTAssertEqual(bold("a «**word**» b"), "a «word» b")
        XCTAssertEqual(bold("a« word »b"), "a **«word»** b")
        XCTAssertEqual(bold("a|b"), "a**|**b")
        XCTAssertNil(bold("a«  »b"))
    }

    func testBoldAcrossLines() {
        XCTAssertEqual(bold("«- one\n\ntwo»"), "«- **one**\n\n**two**»")
        XCTAssertEqual(bold("«- **one**\n**two**»"), "«- one\ntwo»")
    }

    func testCode() {
        XCTAssertEqual(code("run «make» now"), "run `«make»` now")
        XCTAssertEqual(code("run `«make»` now"), "run «make» now")
        XCTAssertEqual(code("«a ` b»"), "``«a ` b»``")
        XCTAssertEqual(code("«`tick`»"), "«tick»")
        XCTAssertEqual(code("«``a ` b``»"), "«a ` b»")
        XCTAssertEqual(code("|"), "`|`")
    }

    func testCodeBlock() {
        XCTAssertEqual(code("«one\ntwo»\nrest"), "```\n«one\ntwo»\n```\nrest")
        XCTAssertEqual(code("«```\none\ntwo\n```»"), "«one\ntwo»")
    }

    // MARK: Links

    private func link(_ marked: String, url: String? = nil) -> String? {
        run(marked) { E.link(in: $0, selection: $1, url: url) }
    }

    func testLink() {
        XCTAssertEqual(link("see «docs»"), "see [docs](|)")
        XCTAssertEqual(link("see «docs»", url: "https://a.b"), "see [docs](https://a.b)|")
        XCTAssertEqual(link("see «https://a.b»"), "see [|](https://a.b)")
        XCTAssertEqual(link("see |"), "see [|]()")
        XCTAssertNil(link("«a\nb»"))
        XCTAssertTrue(E.isAddress("www.example.com"))
        XCTAssertFalse(E.isAddress("https://"))
        XCTAssertFalse(E.isAddress("two words"))
    }

    // MARK: Line operations

    private func lines(_ operation: E.LineOperation, _ marked: String, inFence: Bool = false) -> String? {
        run(marked) { string, selection in
            let block = E.lineBlock(in: string, selection: selection)
            guard let result = E.apply(operation, to: string.substring(with: block), inFence: inFence) else { return nil }
            return E.replace(block, old: Array(string.substring(with: block).utf16), with: Array(result.utf16), selection: selection)
        }
    }

    func testSort() {
        XCTAssertEqual(lines(.sort, "item 10\nItem 2\napple\n|"), "apple\nItem 2\nitem 10\n|")
        XCTAssertEqual(lines(.sort, "z\n«b\na»\nc"), "z\n«a\nb»\nc")
        XCTAssertNil(lines(.sort, "a\nb|"))
    }

    func testRemoveDuplicates() {
        XCTAssertEqual(lines(.removeDuplicates, "a\nb\na\n\n\nb\nc|"), "a\nb\n\n\nc|")
    }

    func testTrimWhitespace() {
        XCTAssertEqual(lines(.trimWhitespace, "  a   b  \nc\t\n```\nx   y  \n```\nd  e|"),
                       "  a b\nc\n```\nx   y\n```\nd e|")
        XCTAssertEqual(lines(.trimWhitespace, "a  \r\nb|"), "a\r\nb|")
        XCTAssertNil(lines(.trimWhitespace, "clean\ntext|"))
    }

    func testSelectedLinesAreTheBlock() {
        let string = "a\nbc\nd\n" as NSString
        XCTAssertEqual(E.lineBlock(in: string, selection: NSRange(location: 3, length: 3)), NSRange(location: 2, length: 4))
        // Ending at the start of a line does not take that line.
        XCTAssertEqual(E.lineBlock(in: string, selection: NSRange(location: 0, length: 2)), NSRange(location: 0, length: 1))
        XCTAssertEqual(E.lineBlock(in: string, selection: NSRange(location: 0, length: 0)), NSRange(location: 0, length: 7))
    }

    func testLineEditIsNarrowed() {
        let string = "keep\nx  y\nkeep" as NSString
        let block = NSRange(location: 0, length: string.length)
        let result = E.apply(.trimWhitespace, to: string as String, inFence: false)!
        let edit = E.replace(block, old: Array((string as String).utf16), with: Array(result.utf16), selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(edit.range, NSRange(location: 7, length: 1))
        XCTAssertEqual(edit.replacement, "")
    }

    func testSortOfManyLinesIsQuick() {
        let text = Array((0..<200_000).map { "line \(($0 * 7919) % 200_000) with some words" }.joined(separator: "\n").utf16)
        let start = Date()
        _ = E.apply(.sort, to: text, inFence: false)
        let trimStart = Date()
        _ = E.apply(.trimWhitespace, to: text, inFence: false)
        print("trim of 200 000 lines: \(Int(Date().timeIntervalSince(trimStart) * 1000)) ms")
        let sortTime = Date().timeIntervalSince(start)
        print("sort of 200 000 lines: \(Int(sortTime * 1000)) ms")
        // Runs off the main thread in the app; this guards against the 10× slower bridged compare.
        XCTAssertLessThan(sortTime, 3)
    }
}
