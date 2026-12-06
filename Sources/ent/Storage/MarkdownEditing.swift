import Foundation

/// Markdown-aware edits: list continuation, list indentation, task boxes, wrapping the
/// selection, and line operations. Each function looks at the text and returns the edit to
/// make, or nil when it has nothing to do; the caller applies it as one undoable change.
/// Nothing here knows AppKit, so all of it is unit-tested.
///
/// Speed: Return, Tab and the toggles look only at the lines involved, and of a line only at
/// its prefix (indentation, list marker, task box), never at the whole buffer or the whole of a
/// long line. Line operations touch the selected lines, or the whole buffer when nothing is
/// selected, and return the smallest range that actually changes.
nonisolated enum MarkdownEditing {
    /// Replace `range` (in the text before the edit) with `replacement`, then select `selection`
    /// (in the text after it).
    struct Edit: Equatable, Sendable {
        var range: NSRange
        var replacement: String
        var selection: NSRange
    }

    // MARK: - Lines and list items

    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let newline: unichar = 0x0A

    private static func isBlank(_ unit: unichar) -> Bool { unit == space || unit == tab }

    /// A line: its whole range including the line end, and where its content ends.
    struct Line: Equatable {
        var range: NSRange
        var contentsEnd: Int
        var start: Int { range.location }
    }

    static func line(at location: Int, in string: NSString) -> Line {
        var start = 0, end = 0, contentsEnd = 0
        string.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd,
                                 for: NSRange(location: min(location, string.length), length: 0))
        return Line(range: NSRange(location: start, length: end - start), contentsEnd: contentsEnd)
    }

    /// The lines a selection covers. A selection that ends right at the start of a line does not
    /// take that line in, as in every Mac editor.
    static func lines(in selection: NSRange, of string: NSString) -> [Line] {
        var end = NSMaxRange(selection)
        if selection.length > 0, isLineEnd(string.character(at: end - 1)) { end -= 1 }
        var result: [Line] = []
        var location = selection.location
        repeat {
            let current = line(at: location, in: string)
            result.append(current)
            location = NSMaxRange(current.range)
        } while location < end && location < string.length
        return result
    }

    private static func isLineEnd(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 || unit == 0x85
    }

    /// A list item's prefix. Positions are absolute offsets in the text.
    struct ListItem: Equatable {
        var line: Line
        /// The marker: `-`, `*`, `+`, `1.` or `1)`, after the indentation.
        var marker: Range<Int>
        /// After the blanks that follow the marker; where a task box would start.
        var afterMarker: Int
        /// Position of `[` of a task box, if there is one.
        var box: Int?
        var checked = false
        /// Where the text of the item starts, after the marker and the box.
        var content: Int
        var number: Int?

        var indent: Int { marker.lowerBound - line.start }
        /// Indentation that nests a line under this item.
        var width: Int { afterMarker - marker.lowerBound }
        var isEmpty: Bool { content >= line.contentsEnd }
    }

    /// The list item on `line`, reading its prefix only. A marker needs a blank after it, so
    /// `**bold**`, `---` and `-1` are not items.
    static func listItem(on line: Line, in string: NSString) -> ListItem? {
        let end = line.contentsEnd
        var index = line.start
        while index < end, isBlank(string.character(at: index)) { index += 1 }
        guard index < end else { return nil }
        let start = index
        let first = string.character(at: index)
        var number: Int?
        if first == 0x2D || first == 0x2A || first == 0x2B {  // - * +
            index += 1
        } else {
            var value = 0, digits = 0
            while index < end, digits < 9 {
                let unit = string.character(at: index)
                guard (0x30...0x39).contains(unit) else { break }
                value = value * 10 + Int(unit - 0x30)
                index += 1
                digits += 1
            }
            guard digits > 0, index < end else { return nil }
            let delimiter = string.character(at: index)
            guard delimiter == 0x2E || delimiter == 0x29 else { return nil }  // . )
            index += 1
            number = value
        }
        let marker = start..<index
        guard index < end, isBlank(string.character(at: index)) else { return nil }
        while index < end, isBlank(string.character(at: index)) { index += 1 }
        var item = ListItem(line: line, marker: marker, afterMarker: index, content: index, number: number)
        // [ ], [x] or [X], then a blank or the end of the line.
        if index + 3 <= end, string.character(at: index) == 0x5B, string.character(at: index + 2) == 0x5D {
            let mark = string.character(at: index + 1)
            if mark == space || mark == 0x78 || mark == 0x58,
               index + 3 == end || isBlank(string.character(at: index + 3)) {
                item.box = index
                item.checked = mark != space
                var content = index + 3
                while content < end, isBlank(string.character(at: content)) { content += 1 }
                item.content = content
            }
        }
        return item
    }

    private static func isBlankLine(_ line: Line, in string: NSString) -> Bool {
        var index = line.start
        while index < line.contentsEnd {
            if !isBlank(string.character(at: index)) { return false }
            index += 1
        }
        return true
    }

    private static func firstNonBlank(_ line: Line, in string: NSString) -> Int {
        var index = line.start
        while index < line.contentsEnd, isBlank(string.character(at: index)) { index += 1 }
        return index
    }

    // MARK: - Splices

    /// One change in the text: `removed` units at `at` become `inserted`.
    struct Splice: Equatable {
        var at: Int
        var removed: Int
        var inserted: String
    }

    /// Turns sorted, separate splices into one edit over the range they span. The selection
    /// moves with the text around it.
    static func edit(_ splices: [Splice], in string: NSString, selection: NSRange) -> Edit? {
        let splices = splices.filter { $0.removed > 0 || !$0.inserted.isEmpty }
        guard let first = splices.first, let last = splices.last else { return nil }
        let range = NSRange(location: first.at, length: last.at + last.removed - first.at)
        var replacement = ""
        var cursor = first.at
        for splice in splices {
            if splice.at > cursor {
                replacement += string.substring(with: NSRange(location: cursor, length: splice.at - cursor))
            }
            replacement += splice.inserted
            cursor = splice.at + splice.removed
        }
        // A cursor moves past text inserted where it is; a selection keeps text inserted at its
        // start inside it.
        func map(_ location: Int, keepInserts: Bool = false) -> Int {
            var shift = 0
            for splice in splices {
                let inserted = splice.inserted.utf16.count
                let before = splice.removed == 0
                    ? (keepInserts ? splice.at < location : splice.at <= location)
                    : splice.at + splice.removed <= location
                if before {
                    shift += inserted - splice.removed
                } else if splice.at < location {
                    return splice.at + shift + inserted
                } else {
                    break
                }
            }
            return location + shift
        }
        let start = map(selection.location, keepInserts: selection.length > 0)
        let end = selection.length > 0 ? map(NSMaxRange(selection)) : start
        return Edit(range: range, replacement: replacement, selection: NSRange(location: start, length: max(end - start, 0)))
    }

    // MARK: - Return

    /// Return in a list item: a new item with the same indentation and marker (the next number,
    /// an empty box). Return in an empty item ends the list: the marker goes, the line stays.
    /// Nil outside lists, in code blocks, and with the cursor inside the marker.
    static func newline(in string: NSString, selection: NSRange, inFence: Bool) -> Edit? {
        guard !inFence else { return nil }
        let current = line(at: selection.location, in: string)
        guard NSMaxRange(selection) <= current.contentsEnd,
              let item = listItem(on: current, in: string),
              selection.location >= item.content else { return nil }
        if item.isEmpty {
            let range = NSRange(location: current.start, length: current.contentsEnd - current.start)
            return Edit(range: range, replacement: "", selection: NSRange(location: current.start, length: 0))
        }
        var prefix = string.substring(with: NSRange(location: current.start, length: item.indent))
        if let number = item.number {
            let delimiter = string.substring(with: NSRange(location: item.marker.upperBound - 1, length: 1))
            prefix += "\(number + 1)\(delimiter)"
        } else {
            prefix += string.substring(with: NSRange(location: item.marker.lowerBound, length: 1))
        }
        prefix += string.substring(with: NSRange(location: item.marker.upperBound, length: item.afterMarker - item.marker.upperBound))
        if item.box != nil { prefix += "[ ] " }
        let inserted = "\n" + prefix
        return Edit(range: selection, replacement: inserted,
                    selection: NSRange(location: selection.location + inserted.utf16.count, length: 0))
    }

    // MARK: - Tab

    /// How far back Tab looks for the item it nests under.
    private static let lookBack = 200

    /// Tab and ⇧Tab on list items: the lines move one level in or out, keeping their nesting.
    /// One level in is the marker width of the item above at the same level (so the line nests
    /// under it); one level out is the indentation of the item it is nested in.
    /// Nil when a non-blank line in the selection is not a list item: Tab then types a tab.
    static func indent(in string: NSString, selection: NSRange, outdent: Bool) -> Edit? {
        let covered = lines(in: selection, of: string)
        var items: [ListItem] = []
        for line in covered where !isBlankLine(line, in: string) {
            guard let item = listItem(on: line, in: string) else { return nil }
            items.append(item)
        }
        guard let first = items.first else { return nil }

        var delta: Int
        if outdent {
            delta = -first.indent
            if let parent = itemAbove(first, in: string, where: { $0.indent < first.indent }) {
                delta = parent.indent - first.indent
            }
        } else {
            let sibling = itemAbove(first, in: string, where: { $0.indent == first.indent })
            delta = (sibling ?? first).width
        }
        guard delta != 0 else { return Edit(range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection) }

        var splices: [Splice] = []
        for item in items {
            if delta > 0 {
                splices.append(Splice(at: item.line.start, removed: 0, inserted: String(repeating: " ", count: delta)))
            } else {
                let removed = min(-delta, item.indent)
                if removed > 0 { splices.append(Splice(at: item.line.start, removed: removed, inserted: "")) }
            }
        }
        return edit(splices, in: string, selection: selection)
            ?? Edit(range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection)
    }

    /// The nearest item above `item` that matches, within `lookBack` lines; stops at a line that
    /// is neither blank nor an item, and at an item less indented than any match could be.
    private static func itemAbove(_ item: ListItem, in string: NSString, where matches: (ListItem) -> Bool) -> ListItem? {
        var location = item.line.start
        for _ in 0..<lookBack {
            guard location > 0 else { return nil }
            let above = line(at: location - 1, in: string)
            location = above.start
            if isBlankLine(above, in: string) { continue }
            guard let candidate = listItem(on: above, in: string) else { return nil }
            if matches(candidate) { return candidate }
            // An item less indented is the parent: nothing before it is a sibling.
            if candidate.indent < item.indent { return nil }
        }
        return nil
    }

    /// Whether Tab on this selection is a list indent, even one that changes nothing.
    static func isNoChange(_ edit: Edit) -> Bool { edit.range.length == 0 && edit.replacement.isEmpty }

    // MARK: - Tasks

    /// `- [ ]` ↔ `- [x]` on the lines of the selection. If some boxes are open, all get ticked;
    /// if all are ticked, all open again. Lines without a box get an open one: list items after
    /// their marker, other lines as a new `- [ ]` item. Blank lines stay as they are.
    static func toggleTasks(in string: NSString, selection: NSRange) -> Edit? {
        let covered = lines(in: selection, of: string).filter { !isBlankLine($0, in: string) }
        let items = covered.map { listItem(on: $0, in: string) }
        let boxes = items.compactMap { $0?.box != nil ? $0 : nil }
        var splices: [Splice] = []
        if !boxes.isEmpty {
            let tick = boxes.contains { !$0.checked }
            for item in boxes where item.checked != tick {
                splices.append(Splice(at: item.box! + 1, removed: 1, inserted: tick ? "x" : " "))
            }
        } else {
            for (line, item) in zip(covered, items) {
                if let item {
                    splices.append(Splice(at: item.afterMarker, removed: 0, inserted: "[ ] "))
                } else {
                    splices.append(Splice(at: firstNonBlank(line, in: string), removed: 0, inserted: "- [ ] "))
                }
            }
        }
        return edit(splices, in: string, selection: selection)
    }

    // MARK: - Wrapping

    /// `**bold**` on the selection, or off if it is bold already (markers inside or just around
    /// it). Across lines, each line's text is wrapped on its own, after its list marker. With no
    /// selection, a pair of markers goes in with the cursor between them.
    static func toggleBold(in string: NSString, selection: NSRange) -> Edit? {
        toggle("**", in: string, selection: selection)
    }

    /// Inline code on a selection within a line; a fenced block around the lines of a selection
    /// across lines. Either comes off again the same way.
    static func toggleCode(in string: NSString, selection: NSRange) -> Edit? {
        let selected = string.substring(with: selection)
        if selected.contains("\n") { return toggleFence(in: string, selection: selection) }
        if selection.length == 0 { return toggle("`", in: string, selection: selection) }
        // A span that itself holds backticks needs a longer run of them around it.
        let units = Array(selected.utf16)
        var longest = 0, run = 0
        for unit in units {
            run = unit == 0x60 ? run + 1 : 0
            longest = max(longest, run)
        }
        if longest > 0, let unwrapped = unwrapCode(selected) {
            return Edit(range: selection, replacement: unwrapped,
                        selection: NSRange(location: selection.location, length: unwrapped.utf16.count))
        }
        if longest == 0 { return toggle("`", in: string, selection: selection) }
        let fence = String(repeating: "`", count: longest + 1)
        let pad = units.first == 0x60 || units.last == 0x60 ? " " : ""
        let replacement = fence + pad + selected + pad + fence
        let offset = fence.utf16.count + pad.utf16.count
        return Edit(range: selection, replacement: replacement,
                    selection: NSRange(location: selection.location + offset, length: selection.length))
    }

    /// `` ``a ` b`` `` and the like back to their content: the same run of backticks at both
    /// ends, one space of padding dropped from each side.
    private static func unwrapCode(_ text: String) -> String? {
        let units = Array(text.utf16)
        var open = 0
        while open < units.count, units[open] == 0x60 { open += 1 }
        var close = 0
        while close < units.count - open, units[units.count - 1 - close] == 0x60 { close += 1 }
        guard open > 0, open == close, units.count > 2 * open else { return nil }
        var inner = Array(units[open..<(units.count - close)])
        if inner.count >= 2, inner.first == space, inner.last == space {
            inner = Array(inner[1..<(inner.count - 1)])
        }
        return String(decoding: inner, as: UTF16.self)
    }

    private static func toggle(_ marker: String, in string: NSString, selection: NSRange) -> Edit? {
        let size = marker.utf16.count
        if selection.length == 0 {
            return Edit(range: selection, replacement: marker + marker,
                        selection: NSRange(location: selection.location + size, length: 0))
        }
        let selected = string.substring(with: selection)
        if selected.contains("\n") { return toggleLines(marker, in: string, selection: selection) }

        // Already wrapped, with the markers selected.
        if selection.length > 2 * size, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = string.substring(with: NSRange(location: selection.location + size, length: selection.length - 2 * size))
            return Edit(range: selection, replacement: inner,
                        selection: NSRange(location: selection.location, length: inner.utf16.count))
        }
        // Already wrapped, with the markers just outside the selection.
        let before = NSRange(location: selection.location - size, length: size)
        let after = NSRange(location: NSMaxRange(selection), length: size)
        if before.location >= 0, NSMaxRange(after) <= string.length,
           string.substring(with: before) == marker, string.substring(with: after) == marker {
            return Edit(range: NSRange(location: before.location, length: selection.length + 2 * size),
                        replacement: selected, selection: NSRange(location: before.location, length: selection.length))
        }
        // Blanks at the ends stay outside: `** word**` is not bold.
        let units = Array(selected.utf16)
        var lead = 0
        while lead < units.count, isBlank(units[lead]) { lead += 1 }
        var trail = 0
        while trail < units.count - lead, isBlank(units[units.count - 1 - trail]) { trail += 1 }
        guard lead + trail < units.count else { return nil }
        let start = selection.location + lead
        let length = units.count - lead - trail
        let core = string.substring(with: NSRange(location: start, length: length))
        return Edit(range: NSRange(location: start, length: length), replacement: marker + core + marker,
                    selection: NSRange(location: start + size, length: length))
    }

    /// Wraps the text of each covered line, or unwraps it when every line is wrapped already.
    private static func toggleLines(_ marker: String, in string: NSString, selection: NSRange) -> Edit? {
        let size = marker.utf16.count
        var spans: [NSRange] = []
        for line in lines(in: selection, of: string) where !isBlankLine(line, in: string) {
            let start = listItem(on: line, in: string)?.content ?? firstNonBlank(line, in: string)
            var end = line.contentsEnd
            while end > start, isBlank(string.character(at: end - 1)) { end -= 1 }
            if end > start { spans.append(NSRange(location: start, length: end - start)) }
        }
        guard !spans.isEmpty else { return nil }
        let wrapped = spans.allSatisfy { span in
            let text = string.substring(with: span)
            return span.length > 2 * size && text.hasPrefix(marker) && text.hasSuffix(marker)
        }
        var splices: [Splice] = []
        for span in spans {
            if wrapped {
                splices.append(Splice(at: span.location, removed: size, inserted: ""))
                splices.append(Splice(at: NSMaxRange(span) - size, removed: size, inserted: ""))
            } else {
                splices.append(Splice(at: span.location, removed: 0, inserted: marker))
                splices.append(Splice(at: NSMaxRange(span), removed: 0, inserted: marker))
            }
        }
        guard var result = edit(splices, in: string, selection: selection) else { return nil }
        // The covered lines stay selected.
        let first = line(at: spans[0].location, in: string).start
        let last = line(at: NSMaxRange(spans[spans.count - 1]), in: string).contentsEnd
        let delta = result.replacement.utf16.count - result.range.length
        result.selection = NSRange(location: first, length: last + delta - first)
        return result
    }

    private static func toggleFence(in string: NSString, selection: NSRange) -> Edit? {
        let covered = lines(in: selection, of: string)
        guard let first = covered.first, let last = covered.last else { return nil }
        let block = NSRange(location: first.start, length: last.contentsEnd - first.start)
        let firstText = string.substring(with: NSRange(location: first.start, length: first.contentsEnd - first.start))
        let lastText = string.substring(with: NSRange(location: last.start, length: last.contentsEnd - last.start))
        if covered.count >= 2, MarkdownParser.isFence(Array(firstText.utf16)), MarkdownParser.isFence(Array(lastText.utf16)) {
            // Remove the fence lines, keep what is between them.
            let innerStart = NSMaxRange(first.range)
            let innerEnd = last.start
            let inner = innerEnd > innerStart
                ? string.substring(with: NSRange(location: innerStart, length: innerEnd - innerStart)) : ""
            let body = inner.hasSuffix("\n") ? String(inner.dropLast()) : inner
            return Edit(range: block, replacement: body, selection: NSRange(location: block.location, length: body.utf16.count))
        }
        let body = string.substring(with: block)
        return Edit(range: block, replacement: "```\n" + body + "\n```",
                    selection: NSRange(location: block.location + 4, length: body.utf16.count))
    }

    // MARK: - Links

    /// A Markdown link from the selection. A selected address becomes the target, with the
    /// cursor in the brackets for the title; selected text becomes the title, with `url` (an
    /// address on the clipboard) as the target, or the cursor in the parentheses to type one.
    static func link(in string: NSString, selection: NSRange, url: String?) -> Edit? {
        let selected = string.substring(with: selection)
        guard !selected.contains("\n") else { return nil }
        if isAddress(selected) {
            return Edit(range: selection, replacement: "[](\(selected))",
                        selection: NSRange(location: selection.location + 1, length: 0))
        }
        let target = url ?? ""
        let replacement = "[\(selected)](\(target))"
        let caret: Int
        if selected.isEmpty {
            caret = selection.location + 1
        } else if target.isEmpty {
            caret = selection.location + selection.length + 3
        } else {
            caret = selection.location + replacement.utf16.count
        }
        return Edit(range: selection, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }

    /// A web or mail address with nothing else around it.
    static func isAddress(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return false }
        let lower = text.lowercased()
        if lower.hasPrefix("www.") { return true }
        for scheme in ["http://", "https://", "mailto:", "ftp://", "file://"] where lower.hasPrefix(scheme) {
            return lower.count > scheme.count
        }
        return false
    }

    // MARK: - Line operations

    enum LineOperation: Sendable {
        /// Finder's order for names: "item 2" before "item 10", case ignored, by the language.
        case sort
        /// Later copies of a line go; blank lines all stay, so paragraphs keep their spacing.
        case removeDuplicates
        /// Blanks at the ends of lines go, and runs of spaces inside a line become one.
        /// Indentation stays; in code blocks only the line ends are trimmed.
        case trimWhitespace
    }

    /// Where a line operation works: the selected lines, or the whole text with no selection.
    /// Looks at the first and last line only, however much is selected.
    static func lineBlock(in string: NSString, selection: NSRange) -> NSRange {
        guard selection.length > 0 else { return NSRange(location: 0, length: string.length) }
        var end = NSMaxRange(selection)
        if isLineEnd(string.character(at: end - 1)) { end -= 1 }
        let start = line(at: selection.location, in: string).start
        let last = line(at: max(end, selection.location), in: string)
        return NSRange(location: start, length: max(last.contentsEnd, start) - start)
    }

    /// Runs `operation` on the UTF-16 of a block of lines (see `lineBlock`) and returns the new
    /// block, or nil when nothing changes. `inFence`: whether the block starts in a code block.
    /// Works on UTF-16 throughout: no String per line, no transcoding of the block.
    static func apply(_ operation: LineOperation, to units: [UInt16], inFence: Bool) -> [UInt16]? {
        var count = units.count
        let endsWithNewline = count > 0 && units[count - 1] == newline
        if endsWithNewline { count -= 1 }
        // Line ranges, split on \n only; a \r of CRLF text stays with its line.
        var lines: [Range<Int>] = []
        var start = 0
        for index in 0..<count where units[index] == newline {
            lines.append(start..<index)
            start = index + 1
        }
        lines.append(start..<count)

        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        func emit(_ ordered: [Range<Int>]) {
            for (number, line) in ordered.enumerated() {
                if number > 0 { out.append(newline) }
                out.append(contentsOf: units[line])
            }
        }
        switch operation {
        case .sort:
            // NSString comparison straight from UTF-16; equal lines keep their order.
            let keys: [NSString] = units.withUnsafeBufferPointer { buffer in
                lines.map { NSString(characters: buffer.baseAddress! + $0.lowerBound, length: $0.count) }
            }
            let order = keys.indices.sorted { left, right in
                switch keys[left].localizedStandardCompare(keys[right] as String) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: left < right
                }
            }
            emit(order.map { lines[$0] })
        case .removeDuplicates:
            var seen = Set<ArraySlice<UInt16>>()
            emit(lines.filter { line in
                units[line].allSatisfy(isBlank) || seen.insert(units[line]).inserted
            })
        case .trimWhitespace:
            var fenced = inFence
            for (number, line) in lines.enumerated() {
                if number > 0 { out.append(newline) }
                let isFence = isFenceLine(units, line)
                trim(units, line, collapse: !fenced && !isFence, into: &out)
                if isFence { fenced.toggle() }
            }
        }
        if endsWithNewline { out.append(newline) }
        return out == units ? nil : out
    }

    /// The same for a String, for tests.
    static func apply(_ operation: LineOperation, to text: String, inFence: Bool) -> String? {
        apply(operation, to: Array(text.utf16), inFence: inFence).map { String(decoding: $0, as: UTF16.self) }
    }

    /// ``` or ~~~ after at most three spaces.
    private static func isFenceLine(_ units: [UInt16], _ line: Range<Int>) -> Bool {
        var index = line.lowerBound
        while index < line.upperBound, index - line.lowerBound < 4, units[index] == space { index += 1 }
        guard index - line.lowerBound <= 3, index + 3 <= line.upperBound else { return false }
        let first = units[index]
        return (first == 0x60 || first == 0x7E) && units[index + 1] == first && units[index + 2] == first
    }

    /// Appends `line` with blanks at its end removed and, with `collapse`, runs of spaces after
    /// the indentation made single. A \r line end is kept.
    private static func trim(_ units: [UInt16], _ line: Range<Int>, collapse: Bool, into out: inout [UInt16]) {
        var end = line.upperBound
        let carriage = end > line.lowerBound && units[end - 1] == 0x0D
        if carriage { end -= 1 }
        while end > line.lowerBound, isBlank(units[end - 1]) { end -= 1 }
        var index = line.lowerBound
        while index < end, isBlank(units[index]) { out.append(units[index]); index += 1 }
        while index < end {
            let unit = units[index]
            out.append(unit)
            index += 1
            if collapse, unit == space {
                while index < end, units[index] == space { index += 1 }
            }
        }
        if carriage { out.append(0x0D) }
    }

    /// The edit that turns `block`, holding `old`, into `new`, narrowed to the part that
    /// differs, so undo and restyling cover only what changed. `selection` is the one before.
    static func replace(_ block: NSRange, old: [UInt16], with new: [UInt16], selection: NSRange) -> Edit {
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let range = NSRange(location: block.location + prefix, length: old.count - prefix - suffix)
        let replacement = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        let newSelection: NSRange
        if selection.length > 0 {
            newSelection = NSRange(location: block.location, length: new.count)
        } else {
            let caret = selection.location
            let changedEnd = NSMaxRange(range)
            let location = caret <= range.location ? caret
                : caret >= changedEnd ? caret + new.count - old.count
                : range.location + replacement.utf16.count
            newSelection = NSRange(location: location, length: 0)
        }
        return Edit(range: range, replacement: replacement, selection: newSelection)
    }
}
