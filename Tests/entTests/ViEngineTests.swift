import Foundation
import Testing

/// Applies the engine's results to a string, as the editor does to its text view.
private struct Editor {
    var engine = ViEngine()
    var text: String
    var cursor: Int
    var selection: NSRange
    var clipboard: ViEngine.Register?
    var undos = 0
    var beeps = 0

    /// `|` marks the cursor. Starts in normal mode.
    init(_ marked: String) {
        let location = (marked as NSString).range(of: "|").location
        text = marked.replacingOccurrences(of: "|", with: "")
        cursor = location
        selection = NSRange(location: location, length: 0)
        _ = engine.handle(.escape, in: "" as NSString, selection: NSRange(location: 0, length: 0), register: { nil })
    }

    /// The text with `|` at the cursor.
    var marked: String {
        (text as NSString).replacingCharacters(in: NSRange(location: selection.location, length: 0), with: "|")
    }

    /// Keys as typed; `<esc>`, `<cr>`, `<C-r>` and `<bs>` are single keys. In insert mode the text is
    /// typed into the buffer.
    mutating func keys(_ input: String) {
        var rest = Substring(input)
        while let first = rest.first {
            var key = ViKey(String(first))
            if first == "<", let close = rest.firstIndex(of: ">") {
                key = ViKey(String(rest[...close]), literal: "")
                rest = rest[rest.index(after: close)...]
            } else {
                rest = rest.dropFirst()
            }
            press(key)
        }
    }

    mutating func press(_ key: ViKey) {
        if engine.mode == .insert, key.name != "<esc>" {
            let typed = key.name == "<cr>" ? "\n" : key.literal
            text = (text as NSString).replacingCharacters(in: selection, with: typed)
            selection = NSRange(location: selection.location + (typed as NSString).length, length: 0)
            return
        }
        let clipboard = self.clipboard
        let result = engine.handle(key, in: text as NSString, selection: selection, register: { clipboard })
        if let change = result.change {
            text = (text as NSString).replacingCharacters(in: change.range, with: change.text)
        }
        selection = result.selection
        if let register = result.register { self.clipboard = register }
        undos += result.undo
        if result.beep { beeps += 1 }
        if let replay = result.replay {
            for key in replay.keys { press(key) }
            if engine.mode == .insert {
                let typed = replay.inserted ?? ""
                text = (text as NSString).replacingCharacters(in: selection, with: typed)
                selection = NSRange(location: selection.location + (typed as NSString).length, length: 0)
                press(.escape)
            }
        }
    }
}

private func run(_ marked: String, _ keys: String) -> String {
    var editor = Editor(marked)
    editor.keys(keys)
    return editor.marked
}

@Suite struct ViEngineTests {
    @Test func escapeLeavesInsertModeOneLeft() {
        var editor = Editor("|x")
        editor.keys("i")
        #expect(editor.engine.mode == .insert)
        editor.keys("abc<esc>")
        #expect(editor.marked == "ab|cx")
        #expect(editor.engine.mode == .normal)
        #expect(run("|abc", "i<esc>") == "|abc")
    }

    @Test func characterAndLineMotions() {
        #expect(run("ab|cd", "h") == "a|bcd")
        #expect(run("ab|cd", "3h") == "|abcd")
        #expect(run("ab|cd", "l") == "abc|d")
        #expect(run("ab|cd", "9l") == "abc|d")
        #expect(run("  ab|cd", "0") == "|  abcd")
        #expect(run("  ab|cd", "^") == "  |abcd")
        #expect(run("a|bcd\nef", "$") == "abc|d\nef")
        #expect(run("a|bcd\nef", "2$") == "abcd\ne|f")
        var editor = Editor("|x")
        editor.keys("h")
        #expect(editor.beeps == 1)
    }

    @Test func upAndDownKeepTheColumn() {
        #expect(run("abc|def\nab\nabcdefgh", "j") == "abcdef\na|b\nabcdefgh")
        #expect(run("abc|def\nab\nabcdefgh", "jj") == "abcdef\nab\nabc|defgh")
        #expect(run("abcdef\nab\nabc|defgh", "2k") == "abc|def\nab\nabcdefgh")
        #expect(run("a|b\nabcdef", "$j") == "ab\nabcde|f")
        #expect(run("ab\n|cd", "<cr>") == "ab\n|cd")
        #expect(run("|ab\n  cd", "<cr>") == "ab\n  |cd")
    }

    @Test func wordMotions() {
        let text = "|foo bar.baz  qux"
        #expect(run(text, "w") == "foo |bar.baz  qux")
        #expect(run(text, "2w") == "foo bar|.baz  qux")
        #expect(run(text, "W") == "foo |bar.baz  qux")
        #expect(run(text, "2W") == "foo bar.baz  |qux")
        #expect(run(text, "e") == "fo|o bar.baz  qux")
        #expect(run(text, "ee") == "foo ba|r.baz  qux")
        #expect(run(text, "wE") == "foo bar.ba|z  qux")
        #expect(run("foo bar.baz  |qux", "b") == "foo bar.|baz  qux")
        #expect(run("foo bar.baz  |qux", "B") == "foo |bar.baz  qux")
        #expect(run("|one\ntwo", "w") == "one\n|two")
        #expect(run("|one\n\ntwo", "w") == "one\n|\ntwo")
        #expect(run("один |два три", "w") == "один два |три")
    }

    @Test func findInLine() {
        #expect(run("|a,b,c,d", "f,") == "a|,b,c,d")
        #expect(run("|a,b,c,d", "2f,") == "a,b|,c,d")
        #expect(run("|a,b,c,d", "f,;") == "a,b|,c,d")
        #expect(run("|a,b,c,d", "f,;,") == "a|,b,c,d")
        #expect(run("|a,b,c,d", "t,") == "|a,b,c,d")
        #expect(run("|a,b,c,d", "lt,") == "a,|b,c,d")
        #expect(run("|a,b,c,d", "lt,;") == "a,b,|c,d")
        #expect(run("a,b,c,|d", "F,") == "a,b,c|,d")
        #expect(run("a,b,c,|d", "T,") == "a,b,c,|d")
        #expect(run("a,b,c,|d", "hT,") == "a,b,|c,d")
        #expect(run("|abc\nx", "fx") == "|abc\nx")
        var editor = Editor("|привет мир")
        editor.press(ViKey("f"))
        editor.press(ViKey("m", literal: "м"))
        #expect(editor.marked == "привет |мир")
    }

    @Test func fileMotions() {
        let text = "one\n  two\nthree|"
        #expect(run(text, "gg") == "|one\n  two\nthree")
        #expect(run(text, "2gg") == "one\n  |two\nthree")
        #expect(run("|one\n  two\nthree", "G") == "one\n  two\n|three")
        #expect(run("|one\n  two\nthree", "2G") == "one\n  |two\nthree")
        #expect(run("|f(a[b]{c})", "%") == "f(a[b]{c}|)")
        #expect(run("f(a[b]{c}|)", "%") == "f|(a[b]{c})")
        #expect(run("|x [y] z", "%") == "x [y|] z")
    }

    @Test func deleteWithMotions() {
        #expect(run("|foo bar baz", "dw") == "|bar baz")
        #expect(run("|foo bar baz", "2dw") == "|baz")
        #expect(run("|foo bar baz", "d2w") == "|baz")
        #expect(run("foo |bar\nbaz", "dw") == "foo| \nbaz")
        #expect(run("|foo bar", "de") == "| bar")
        #expect(run("foo |bar", "db") == "|bar")
        #expect(run("foo |bar", "d0") == "|bar")
        #expect(run("foo |bar baz", "d$") == "foo| ")
        #expect(run("foo |bar baz", "D") == "foo| ")
        #expect(run("|a,b,c", "df,") == "|b,c")
        #expect(run("|a,b,c", "dt,") == "|,b,c")
        #expect(run("|abc", "dl") == "|bc")
        #expect(run("ab|c", "dl") == "a|b")
    }

    @Test func deleteLines() {
        #expect(run("one\nt|wo\nthree", "dd") == "one\n|three")
        #expect(run("one\ntwo\nthr|ee", "dd") == "one\n|two")
        #expect(run("|one\ntwo\nthree", "2dd") == "|three")
        #expect(run("|one\ntwo\nthree", "dj") == "|three")
        #expect(run("one\ntwo\nthr|ee", "dk") == "|one")
        #expect(run("|only", "dd") == "|")
        #expect(run("|a\n  b\nc", "dd") == "  |b\nc")
        #expect(run("|one\ntwo", "dG") == "|")
    }

    @Test func characterCommands() {
        #expect(run("|abcd", "x") == "|bcd")
        #expect(run("|abcd", "3x") == "|d")
        #expect(run("ab|cd", "9x") == "a|b")
        #expect(run("ab|cd", "X") == "a|cd")
        #expect(run("ab|cd", "5X") == "|cd")
        #expect(run("|abcd", "rx") == "|xbcd")
        #expect(run("|abcd", "3rx") == "xx|xd")
        #expect(run("|ab cd", "r<cr>") == "\n|b cd")
        #expect(run("|aBc d", "4~") == "AbC |d")
        #expect(run("|ёж", "~") == "Ё|ж")
    }

    @Test func joinLines() {
        #expect(run("|one\n  two\nthree", "J") == "one| two\nthree")
        #expect(run("|one\n  two\nthree", "3J") == "one two| three")
        #expect(run("|one \ntwo", "J") == "one |two")
        #expect(run("|one\n\ntwo", "J") == "one|\ntwo")
        var editor = Editor("|last")
        editor.keys("J")
        #expect(editor.beeps == 1)
    }

    @Test func changeEntersInsertMode() {
        #expect(run("|foo bar", "cwnew<esc>") == "ne|w bar")
        #expect(run("|foo bar", "cenew<esc>") == "ne|w bar")
        #expect(run("|foo  bar", "lcwX<esc>") == "f|X  bar")
        #expect(run("one\n  t|wo\nthree", "ccX<esc>") == "one\n|X\nthree")
        #expect(run("foo |bar baz", "CX<esc>") == "foo |X")
        #expect(run("|abc", "2sX<esc>") == "|Xc")
        #expect(run("one\nt|wo", "SX<esc>") == "one\n|X")
    }

    @Test func insertCommands() {
        #expect(run("  a|bc", "iX<esc>") == "  a|Xbc")
        #expect(run("  a|bc", "aX<esc>") == "  ab|Xc")
        #expect(run("  a|bc", "IX<esc>") == "  |Xabc")
        #expect(run("  a|bc", "AX<esc>") == "  abc|X")
        #expect(run("a|b\nc", "oX<esc>") == "ab\n|X\nc")
        #expect(run("a|b\nc", "OX<esc>") == "|X\nab\nc")
        #expect(run("a|b", "oX<cr>Y<esc>") == "ab\nX\n|Y")
    }

    @Test func yankAndPut() {
        var editor = Editor("|foo bar")
        editor.keys("yw")
        #expect(editor.clipboard == .init(text: "foo ", linewise: false))
        #expect(editor.marked == "|foo bar")
        editor.keys("$p")
        #expect(editor.marked == "foo barfoo| ")

        #expect(run("|one\ntwo", "yyp") == "one\n|one\ntwo")
        #expect(run("|one\ntwo", "yyjp") == "one\ntwo\n|one")
        #expect(run("one\n|two", "yyP") == "one\n|two\ntwo")
        #expect(run("|one\ntwo", "yy2p") == "one\n|one\none\ntwo")
        #expect(run("|ab", "xp") == "b|a")
        #expect(run("|one\ntwo", "ddp") == "two\n|one")
        #expect(run("one\n|two", "yk") == "|one\ntwo")
        var empty = Editor("|x")
        empty.keys("p")
        #expect(empty.beeps == 1)
    }

    @Test func undoAndRedoAreForTheOwner() {
        var editor = Editor("|x")
        editor.keys("u3u<C-r>")
        #expect(editor.undos == -3)
    }

    @Test func dotRepeatsTheLastChange() {
        #expect(run("|a b c d", "dw.") == "|c d")
        #expect(run("|aaaa", "x..") == "|a")
        #expect(run("|foo bar", "cwX<esc>w.") == "X |X")
        #expect(run("|a\nb\nc", "AX<esc>j.") == "aX\nb|X\nc")
        #expect(run("|a,b,c", "f,r;;.") == "a;b|;c")
        var editor = Editor("|x")
        editor.keys(".")
        #expect(editor.beeps == 1)
    }

    @Test func visualMode() {
        var editor = Editor("|abc def")
        editor.keys("vl")
        #expect(editor.engine.mode == .visual(linewise: false))
        #expect(editor.selection == NSRange(location: 0, length: 2))
        editor.keys("e")
        #expect(editor.selection == NSRange(location: 0, length: 3))
        editor.keys("d")
        #expect(editor.marked == "| def")
        #expect(editor.engine.mode == .normal)

        #expect(run("|abc def", "wvhd") == "abc|ef")
        #expect(run("|abc def", "vey$p") == "abc defab|c")
        #expect(run("one\n|two\nthree", "Vjd") == "|one")
        #expect(run("|one\ntwo\nthree", "Vjy") == "|one\ntwo\nthree")
        #expect(run("|one\ntwo", "VjJ") == "one| two")
        #expect(run("|abc", "vl~") == "|ABc")
        #expect(run("|abc def", "vecX<esc>") == "|X def")
        #expect(run("ab|cd", "vhol<esc>") == "abc|d")
        var linewise = Editor("|one\ntwo")
        linewise.keys("V")
        #expect(linewise.selection == NSRange(location: 0, length: 4))
        linewise.keys("v")
        #expect(linewise.engine.mode == .visual(linewise: false))
        linewise.keys("<esc>")
        #expect(linewise.engine.mode == .normal && linewise.selection.length == 0)
    }

    @Test func countsAndPendingKeys() {
        var editor = Editor("|a b c d e f g h i j k l")
        editor.keys("1")
        #expect(editor.engine.pending.count == 1)
        editor.keys("0w")
        #expect(editor.marked == "a b c d e f g h i j |k l")
        editor.keys("d<esc>")
        #expect(editor.engine.pending.isEmpty && editor.beeps == 0)
        editor.keys("q")
        #expect(editor.beeps == 1)
        editor.keys("dq")
        #expect(editor.beeps == 2 && editor.engine.pending.isEmpty)
    }

    @Test func normalCursorStaysOnCharacters() {
        #expect(ViEngine.normalCursor("ab\ncd" as NSString, 2) == 1)
        #expect(ViEngine.normalCursor("ab\n\ncd" as NSString, 3) == 3)
        #expect(ViEngine.normalCursor("ab" as NSString, 2) == 1)
        #expect(ViEngine.normalCursor("" as NSString, 0) == 0)
    }
}
