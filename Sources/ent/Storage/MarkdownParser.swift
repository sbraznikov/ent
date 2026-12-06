import Foundation

/// What a piece of a line is. The highlighter turns these into fonts and colours; the parser
/// knows nothing about either, so it can be tested without AppKit.
nonisolated struct MarkdownStyle: OptionSet, Hashable, Sendable {
    let rawValue: UInt16

    static let bold = MarkdownStyle(rawValue: 1 << 0)
    static let italic = MarkdownStyle(rawValue: 1 << 1)
    /// Inline code: `like this`.
    static let code = MarkdownStyle(rawValue: 1 << 2)
    /// A line of a fenced code block, fences included.
    static let block = MarkdownStyle(rawValue: 1 << 3)
    /// Markdown punctuation: #, **, *, _, >, [ ], fences.
    static let marker = MarkdownStyle(rawValue: 1 << 4)
    static let secondary = MarkdownStyle(rawValue: 1 << 5)
    /// List markers.
    static let accent = MarkdownStyle(rawValue: 1 << 6)
    static let strike = MarkdownStyle(rawValue: 1 << 7)
}

/// Basic Markdown, one line at a time, in time linear in the length of the line.
/// Ranges are in UTF-16 units of the line, like NSRange.
nonisolated enum MarkdownParser {
    /// Longer lines get line-level styling only (code blocks, headings, quotes, lists): inline
    /// Markdown and links are skipped so a pasted megabyte line never stalls typing.
    static let inlineLimit = 10_000

    struct Run: Equatable, Sendable {
        var range: NSRange
        var style: MarkdownStyle
    }

    struct Line: Equatable, Sendable {
        /// Styled runs in order, without gaps of plain text.
        var runs: [Run]
        /// Whether the next line starts inside a fenced code block.
        var endsInFence: Bool
    }

    static func parse(_ text: String, inFence: Bool) -> Line {
        parse(Array(text.utf16), inFence: inFence)
    }

    static func parse(_ units: [UInt16], inFence: Bool) -> Line {
        let length = contentLength(units)
        guard length > 0 else { return Line(runs: [], endsInFence: inFence) }
        let whole = NSRange(location: 0, length: length)

        if isFence(units) {
            return Line(runs: [Run(range: whole, style: [.block, .marker])], endsInFence: !inFence)
        }
        if inFence {
            return Line(runs: [Run(range: whole, style: .block)], endsInFence: true)
        }

        var styles = [MarkdownStyle](repeating: [], count: length)
        func mark(_ range: Range<Int>, _ style: MarkdownStyle) {
            for index in range where index < length { styles[index].formUnion(style) }
        }

        // Line level.
        if let hashes = headingMarker(units, length) {
            mark(0..<length, .bold)
            mark(hashes, .marker)
        } else if let quote = quoteMarker(units, length) {
            mark(0..<length, .secondary)
            mark(quote, .marker)
        } else if let item = listMarker(units, length) {
            mark(item.marker, .accent)
            if let box = item.box {
                mark(box, .marker)
                if units[box.lowerBound + 1] != space {
                    mark(box.upperBound..<length, [.secondary, .strike])
                }
            }
        }

        // Inline.
        if length <= inlineLimit {
            var inCode = [Bool](repeating: false, count: length)
            for span in codeSpans(units, length) {
                mark(span, .code)
                for index in span { inCode[index] = true }
            }
            for delimiter in [star, underscore] {
                for pair in strongPairs(units, length, delimiter, inCode) {
                    mark(pair.open, .marker)
                    mark(pair.content, .bold)
                    mark(pair.close, .marker)
                }
            }
            for delimiter in [star, underscore] {
                for pair in emphasisPairs(units, length, delimiter, inCode) {
                    mark(pair.open, .marker)
                    mark(pair.content, .italic)
                    mark(pair.close, .marker)
                }
            }
        }

        // Run-length encode.
        var runs: [Run] = []
        var start = 0
        while start < length {
            var end = start + 1
            while end < length, styles[end] == styles[start] { end += 1 }
            if !styles[start].isEmpty {
                runs.append(Run(range: NSRange(location: start, length: end - start), style: styles[start]))
            }
            start = end
        }
        return Line(runs: runs, endsInFence: false)
    }

    // MARK: - Characters

    private static let space: UInt16 = 0x20
    private static let tab: UInt16 = 0x09
    private static let star: UInt16 = 0x2A
    private static let underscore: UInt16 = 0x5F
    private static let backtick: UInt16 = 0x60
    private static let tilde: UInt16 = 0x7E
    private static let hash: UInt16 = 0x23
    private static let greater: UInt16 = 0x3E

    private static func isLineEnd(_ unit: UInt16) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 || unit == 0x85
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == space || unit == tab || isLineEnd(unit) || unit == 0x0B || unit == 0x0C || unit == 0xA0
    }

    /// Letters, digits and _, as \w in the regular expressions this replaces.
    private static func isWord(_ unit: UInt16) -> Bool {
        if unit == underscore { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }  // half of a surrogate pair
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func contentLength(_ units: [UInt16]) -> Int {
        var length = units.count
        while length > 0, isLineEnd(units[length - 1]) { length -= 1 }
        return length
    }

    /// Up to three spaces of indentation, as in CommonMark.
    private static func indent(_ units: [UInt16], _ length: Int) -> Int? {
        var index = 0
        while index < length, units[index] == space { index += 1 }
        return index <= 3 ? index : nil
    }

    // MARK: - Line level

    /// ``` or ~~~ after at most three spaces.
    static func isFence(_ units: [UInt16]) -> Bool {
        let length = contentLength(units)
        guard let start = indent(units, length), start + 3 <= length else { return false }
        let first = units[start]
        return (first == backtick || first == tilde) && units[start + 1] == first && units[start + 2] == first
    }

    private static func headingMarker(_ units: [UInt16], _ length: Int) -> Range<Int>? {
        guard let start = indent(units, length) else { return nil }
        var end = start
        while end < length, units[end] == hash { end += 1 }
        let count = end - start
        guard (1...6).contains(count), end == length || units[end] == space || units[end] == tab else { return nil }
        return start..<end
    }

    private static func quoteMarker(_ units: [UInt16], _ length: Int) -> Range<Int>? {
        guard let start = indent(units, length), start < length, units[start] == greater else { return nil }
        return start..<(start + 1)
    }

    private static func listMarker(_ units: [UInt16], _ length: Int) -> (marker: Range<Int>, box: Range<Int>?)? {
        var index = 0
        while index < length, units[index] == space || units[index] == tab { index += 1 }
        let start = index
        guard index < length else { return nil }
        let first = units[index]
        if first == 0x2D || first == star || first == 0x2B {  // - * +
            index += 1
        } else {
            var digits = 0
            while index < length, (0x30...0x39).contains(units[index]), digits < 9 { index += 1; digits += 1 }
            guard digits > 0, index < length, units[index] == 0x2E || units[index] == 0x29 else { return nil }  // . )
            index += 1
        }
        let marker = start..<index
        guard index < length, units[index] == space || units[index] == tab else { return nil }
        while index < length, units[index] == space || units[index] == tab { index += 1 }
        // [ ], [x] or [X], then a space or the end of the line.
        if index + 3 <= length, units[index] == 0x5B, units[index + 2] == 0x5D,
           [space, 0x78, 0x58].contains(units[index + 1]),
           index + 3 == length || units[index + 3] == space || units[index + 3] == tab {
            return (marker, index..<(index + 3))
        }
        return (marker, nil)
    }

    // MARK: - Inline

    /// Backtick strings closed by the next backtick string of the same length, as in CommonMark.
    /// One pass over the runs: each length keeps a cursor that only moves forward.
    static func codeSpans(_ units: [UInt16], _ length: Int) -> [Range<Int>] {
        var runs: [(start: Int, count: Int)] = []
        var index = 0
        while index < length {
            if units[index] == backtick {
                let start = index
                while index < length, units[index] == backtick { index += 1 }
                runs.append((start, index - start))
            } else {
                index += 1
            }
        }
        guard runs.count > 1 else { return [] }

        var byCount: [Int: [Int]] = [:]
        for (number, run) in runs.enumerated() { byCount[run.count, default: []].append(number) }
        var cursor: [Int: Int] = [:]

        var spans: [Range<Int>] = []
        var number = 0
        while number < runs.count {
            let count = runs[number].count
            let same = byCount[count]!
            var position = cursor[count] ?? 0
            while position < same.count, same[position] <= number { position += 1 }
            cursor[count] = position
            if position < same.count {
                let closer = same[position]
                spans.append(runs[number].start..<(runs[closer].start + count))
                number = closer + 1
            } else {
                number += 1
            }
        }
        return spans
    }

    struct Pair {
        var open: Range<Int>
        var content: Range<Int>
        var close: Range<Int>
    }

    /// **strong** and __strong__: a pair of double delimiters with no space just inside.
    private static func strongPairs(_ units: [UInt16], _ length: Int, _ delimiter: UInt16, _ inCode: [Bool]) -> [Pair] {
        var tokens: [Int] = []
        var index = 0
        while index + 1 < length {
            if units[index] == delimiter, units[index + 1] == delimiter, !inCode[index], !inCode[index + 1] {
                tokens.append(index)
                index += 2
            } else {
                index += 1
            }
        }
        guard tokens.count > 1 else { return [] }
        func opens(_ position: Int) -> Bool { position + 2 < length && !isSpace(units[position + 2]) }
        func closes(_ position: Int) -> Bool { position > 0 && !isSpace(units[position - 1]) }

        // nextCloser[k]: the first token at k or later that can close.
        var nextCloser = [Int](repeating: -1, count: tokens.count + 1)
        for k in stride(from: tokens.count - 1, through: 0, by: -1) {
            nextCloser[k] = closes(tokens[k]) ? k : nextCloser[k + 1]
        }

        var pairs: [Pair] = []
        var k = 0
        while k < tokens.count {
            let open = tokens[k]
            guard opens(open) else { k += 1; continue }
            var close = nextCloser[k + 1]
            // At least one character between the delimiters.
            if close >= 0, tokens[close] < open + 3 { close = nextCloser[close + 1] }
            guard close >= 0 else { break }  // no closer anywhere further on
            let end = tokens[close]
            pairs.append(Pair(open: open..<(open + 2), content: (open + 2)..<end, close: end..<(end + 2)))
            k = close + 1
        }
        return pairs
    }

    /// *emphasis* and _emphasis_: single delimiters, not inside a word, no delimiter in between.
    private static func emphasisPairs(_ units: [UInt16], _ length: Int, _ delimiter: UInt16, _ inCode: [Bool]) -> [Pair] {
        func single(_ position: Int) -> Bool {
            units[position] == delimiter && !inCode[position]
                && (position == 0 || units[position - 1] != delimiter)
                && (position + 1 == length || units[position + 1] != delimiter)
        }
        func opens(_ position: Int) -> Bool {
            position + 1 < length && !isSpace(units[position + 1])
                && (position == 0 || !isWord(units[position - 1]))
        }
        func closes(_ position: Int) -> Bool {
            position > 0 && !isSpace(units[position - 1])
                && (position + 1 == length || !isWord(units[position + 1]))
        }

        var pairs: [Pair] = []
        var index = 0
        while index < length {
            guard single(index), opens(index) else { index += 1; continue }
            // The content holds no delimiter at all, so the closer is the next delimiter.
            var next = index + 1
            while next < length, units[next] != delimiter { next += 1 }
            if next < length, next > index + 1, single(next), closes(next) {
                pairs.append(Pair(open: index..<(index + 1), content: (index + 1)..<next, close: next..<(next + 1)))
                index = next + 1
            } else {
                index = next
            }
        }
        return pairs
    }
}
