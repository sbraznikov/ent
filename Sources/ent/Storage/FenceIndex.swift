import Foundation

/// Where the fence lines (``` or ~~~) of the buffer start, sorted. A line is inside a code block
/// when an odd number of fence lines start before it. Kept up to date edit by edit, so the
/// highlighter never scans the text above an edit and never reads attributes back.
nonisolated struct FenceIndex: Equatable, Sendable {
    private(set) var starts: [Int] = []

    /// How many fence lines start before `location`.
    func count(before location: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < location { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Whether the line starting at `location` starts inside a code block.
    func isInFence(lineAt location: Int) -> Bool {
        count(before: location) % 2 == 1
    }

    /// The text changed. `lines` are the rewritten lines in new coordinates; the text after them
    /// moved by `delta`; `fences` are the fence lines now inside `lines`, sorted.
    /// Returns whether the lines after `lines` changed between code and text.
    @discardableResult
    mutating func replace(lines: NSRange, delta: Int, fences: [Int]) -> Bool {
        let first = count(before: lines.location)
        let afterOld = count(before: NSMaxRange(lines) - delta)
        let removed = afterOld - first
        starts = Array(starts[..<first]) + fences + starts[afterOld...].map { $0 + delta }
        return (removed - fences.count) % 2 != 0
    }

    /// The starts of fence lines in `range` of `string`, which begins and ends on line boundaries.
    static func fences(in range: NSRange, of string: NSString) -> [Int] {
        var found: [Int] = []
        for marker in ["```", "~~~"] {
            var search = range
            while search.length > 0 {
                let hit = string.range(of: marker, options: .literal, range: search)
                guard hit.location != NSNotFound else { break }
                let line = string.paragraphRange(for: NSRange(location: hit.location, length: 0))
                let head = string.substring(with: NSRange(location: line.location, length: min(line.length, 8)))
                if MarkdownParser.isFence(Array(head.utf16)) { found.append(line.location) }
                // One check per line is enough.
                let next = max(NSMaxRange(line), hit.location + 1)
                search = NSRange(location: next, length: max(NSMaxRange(range) - next, 0))
            }
        }
        return Array(Set(found)).sorted()
    }
}
