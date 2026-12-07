import Foundation

/// Decides whether text is Markdown worth typesetting, from its first lines only: the answer
/// costs microseconds whatever the size of the buffer.
nonisolated enum MarkdownDetector {
    /// How much of the text is looked at, in UTF-16 units.
    static let sampleLength = 32_768

    /// True for text with a heading, fence, link, table, strong emphasis or several list or quote
    /// lines. Plain notes with a stray dash or star stay plain.
    static func isMarkdown(_ text: String) -> Bool {
        let units = sample(text)
        var score = 0
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count, units[end] != newline { end += 1 }
            score += lineScore(units[start..<end])
            if score >= 3 { return true }
            start = end + 1
        }
        return false
    }

    /// The first `sampleLength` UTF-16 units. A loop, not `prefix`: offsetting a UTF-16 index in a
    /// native string with non-ASCII text walks the whole string.
    static func sample(_ text: String) -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(sampleLength)
        for unit in text.utf16 {
            if units.count == sampleLength { break }
            units.append(unit)
        }
        return units
    }

    private static let newline = UInt16(UInt8(ascii: "\n"))
    private static let space = UInt16(UInt8(ascii: " "))

    /// 3 for a sure sign, 1 for a line that is often Markdown but also plain text.
    private static func lineScore(_ line: ArraySlice<UInt16>) -> Int {
        var index = line.startIndex
        var indent = 0
        while index < line.endIndex, line[index] == space, indent < 4 { index += 1; indent += 1 }
        guard index < line.endIndex else { return 0 }
        let rest = line[index...]
        let first = rest.first!

        func starts(_ prefix: String) -> Bool { rest.starts(with: prefix.utf16) }

        if first == UInt16(UInt8(ascii: "#")) {
            var hashes = 0
            for unit in rest { if unit == UInt16(UInt8(ascii: "#")) { hashes += 1 } else { break } }
            if hashes <= 6, rest.count > hashes, rest[rest.startIndex + hashes] == space { return 3 }
        }
        if starts("```") || starts("~~~") { return 3 }
        if first == UInt16(UInt8(ascii: "|")), rest.dropFirst().contains(UInt16(UInt8(ascii: "|"))) { return 3 }
        if contains(rest, "](") || contains(rest, "**") || contains(rest, "__") { return 3 }
        if starts("> ") || starts("- ") || starts("* ") || starts("+ ") { return 1 }
        // "1. " and "1) "
        var digits = 0
        for unit in rest { if unit >= 48 && unit <= 57 { digits += 1 } else { break } }
        if digits > 0, digits < 10, rest.count > digits + 1 {
            let mark = rest[rest.startIndex + digits], after = rest[rest.startIndex + digits + 1]
            if (mark == UInt16(UInt8(ascii: ".")) || mark == UInt16(UInt8(ascii: ")"))) && after == space { return 1 }
        }
        return 0
    }

    private static func contains(_ line: ArraySlice<UInt16>, _ needle: String) -> Bool {
        let pattern = Array(needle.utf16)
        guard line.count >= pattern.count else { return false }
        var index = line.startIndex
        while index + pattern.count <= line.endIndex {
            if line[index] == pattern[0], line[index..<index + pattern.count].elementsEqual(pattern) { return true }
            index += 1
        }
        return false
    }
}
