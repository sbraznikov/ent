import Foundation

/// A key for vi: `name` is what the command means (ASCII, or `<esc>`, `<C-r>`, `<cr>`, `<bs>`), and
/// `literal` is the character actually typed, for the argument of `f`, `t` and `r`.
nonisolated struct ViKey: Equatable, Sendable {
    var name: String
    var literal: String

    init(_ name: String, literal: String? = nil) {
        self.name = name
        self.literal = literal ?? name
    }

    static let escape = ViKey("<esc>", literal: "")
    static let redo = ViKey("<C-r>", literal: "")

    /// One key per character, for tests and repeats.
    static func keys(_ string: String) -> [ViKey] { string.map { ViKey(String($0)) } }
}

/// vi editing as in `set -o vi`: typing as usual in insert mode; after Esc, keys are commands.
/// Knows nothing of AppKit: it is given the text and the selection, and says what to change.
/// Every motion looks only at the lines it crosses, so no key costs time in the size of the buffer
/// (except `NG`/`Ngg`, which count lines from the top, and `%`, which looks at most 1 M characters).
nonisolated struct ViEngine: Sendable {
    enum Mode: Equatable, Sendable {
        case insert, normal
        case visual(linewise: Bool)
    }

    /// The system clipboard as vi sees it: text, and whether it holds whole lines.
    struct Register: Equatable, Sendable {
        var text: String
        var linewise: Bool
    }

    struct Change: Equatable, Sendable {
        var range: NSRange
        var text: String
    }

    /// What a key does. The owner applies `change` as one undo step, then selects `selection`.
    struct Result: Equatable, Sendable {
        var change: Change?
        var selection: NSRange
        /// Text to put on the clipboard.
        var register: Register?
        /// Undo steps to take back (negative) or redo (positive).
        var undo = 0
        var beep = false
        /// Undo action name.
        var name = ""
        /// `.`: the keys to run again one by one, then the text that was typed after them.
        var replay: Replay?
    }

    struct Replay: Equatable, Sendable {
        var keys: [ViKey]
        var inserted: String?
    }

    private(set) var mode: Mode = .insert
    /// Keys of a command not finished yet, such as `d2` or `f`.
    private(set) var pending: [ViKey] = []
    private var anchor = 0
    private var visualCursor = 0
    /// The column `j` and `k` keep to; `Int.max` after `$`.
    private var column: Int?
    private var lastFind: (name: String, literal: String)?
    private var lastChange: [ViKey]?
    private var lastInserted: String?
    /// While in insert mode after a change: where typing started and the change's keys.
    private var insertStart: Int?
    private var changeBeingTyped: [ViKey]?

    init() {}

    var isVisual: Bool { if case .visual = mode { true } else { false } }

    /// Back to plain typing, as when the mode is switched off.
    mutating func reset() {
        mode = .insert
        pending.removeAll()
        insertStart = nil
        changeBeingTyped = nil
    }

    /// A selection made with the mouse or the menus ends visual mode.
    mutating func leaveVisual() {
        if isVisual { mode = .normal }
    }

    /// The visual cursor, for drawing it.
    var cursorInVisual: Int { visualCursor }

    // MARK: Keys

    mutating func handle(_ key: ViKey, in text: NSString, selection: NSRange,
                         register: () -> Register?) -> Result {
        var result = Result(selection: selection)
        if mode == .insert {
            guard key.name == "<esc>" else { return result }
            let cursor = selection.location
            if let start = insertStart, let keys = changeBeingTyped, cursor >= start, start <= text.length {
                lastChange = keys
                lastInserted = text.substring(with: NSRange(location: start, length: cursor - start))
            }
            insertStart = nil
            changeBeingTyped = nil
            mode = .normal
            column = nil
            let start = Self.lineStart(text, cursor)
            result.selection = NSRange(location: cursor > start ? cursor - 1 : cursor, length: 0)
            return result
        }
        if key.name == "<esc>" {
            if !pending.isEmpty {
                pending.removeAll()
            } else if isVisual {
                mode = .normal
                result.selection = NSRange(location: visualCursor, length: 0)
            } else {
                result.beep = true
            }
            return result
        }
        pending.append(key)
        switch parse(pending) {
        case .incomplete:
            return result
        case .invalid:
            pending.removeAll()
            result.beep = true
            return result
        case .command(let command):
            let keys = pending
            pending.removeAll()
            return execute(command, keys: keys, text: text, selection: selection, register: register)
        }
    }

    /// Called by the owner once an edit made by a command that starts typing is in place.
    private mutating func startInsert(at location: Int, keys: [ViKey]?) {
        mode = .insert
        insertStart = location
        changeBeingTyped = keys
        column = nil
    }

    // MARK: Parsing

    private enum Motion: Equatable {
        case left, right, down, up, wordStart(big: Bool), wordBack(big: Bool), wordEnd(big: Bool)
        case lineStart, firstNonBlank, lineEnd, lastLine, firstLine, matchingBracket, nextLine
        case find(String, String)
        case repeatFind(reverse: Bool)
    }

    private enum Command: Equatable {
        case move(Motion, count: Int, given: Bool)
        /// `d`, `c` or `y` with a motion, or doubled (`dd`) when the motion is nil.
        case operate(String, Motion?, count: Int, given: Bool)
        case simple(String, count: Int, literal: String)
    }

    private enum Parsed: Equatable {
        case incomplete, invalid
        case command(Command)
    }

    private static let simpleCommands: Set<String> = [
        "x", "X", "D", "C", "s", "S", "p", "P", "J", "~", "u", ".", "i", "a", "I", "A", "o", "O", "v", "V", "<C-r>",
    ]
    private static let visualCommands: Set<String> = ["d", "x", "c", "s", "y", "~", "J", "o", "v", "V", "D", "X", "C", "S", "Y"]

    private func parse(_ keys: [ViKey]) -> Parsed {
        var index = 0
        func count() -> Int? {
            var value = 0
            var any = false
            while index < keys.count, let digit = Int(keys[index].name), keys[index].name.count == 1,
                  any || digit != 0 {
                value = value * 10 + digit
                any = true
                index += 1
            }
            return any ? min(value, 100_000) : nil
        }
        let first = count()
        guard index < keys.count else { return .incomplete }
        let name = keys[index].name
        index += 1

        if isVisual, Self.visualCommands.contains(name) {
            return index == keys.count ? .command(.simple(name, count: first ?? 1, literal: "")) : .invalid
        }
        if !isVisual, name == "d" || name == "c" || name == "y" {
            let second = count()
            guard index < keys.count else { return .incomplete }
            let total = (first ?? 1) * (second ?? 1)
            let given = first != nil || second != nil
            if keys[index].name == name {
                return index + 1 == keys.count ? .command(.operate(name, nil, count: total, given: given)) : .invalid
            }
            switch motion(keys, &index) {
            case .incomplete: return .incomplete
            case .invalid: return .invalid
            case .motion(let motion):
                return index == keys.count ? .command(.operate(name, motion, count: total, given: given)) : .invalid
            }
        }
        if name == "r" {
            guard index < keys.count else { return .incomplete }
            let literal = keys[index].name == "<cr>" ? "\n" : keys[index].literal
            guard index + 1 == keys.count, !literal.isEmpty, !keys[index].name.hasPrefix("<") || literal == "\n" else { return .invalid }
            return .command(.simple("r", count: first ?? 1, literal: literal))
        }
        if Self.simpleCommands.contains(name) {
            return index == keys.count ? .command(.simple(name, count: first ?? 1, literal: "")) : .invalid
        }
        index -= 1
        switch motion(keys, &index) {
        case .incomplete: return .incomplete
        case .invalid: return .invalid
        case .motion(let motion):
            return index == keys.count ? .command(.move(motion, count: first ?? 1, given: first != nil)) : .invalid
        }
    }

    private enum ParsedMotion { case incomplete, invalid, motion(Motion) }

    private func motion(_ keys: [ViKey], _ index: inout Int) -> ParsedMotion {
        guard index < keys.count else { return .incomplete }
        let name = keys[index].name
        index += 1
        switch name {
        case "h", "<bs>": return .motion(.left)
        case "l", " ": return .motion(.right)
        case "j": return .motion(.down)
        case "k": return .motion(.up)
        case "w", "W": return .motion(.wordStart(big: name == "W"))
        case "b", "B": return .motion(.wordBack(big: name == "B"))
        case "e", "E": return .motion(.wordEnd(big: name == "E"))
        case "0": return .motion(.lineStart)
        case "^": return .motion(.firstNonBlank)
        case "$": return .motion(.lineEnd)
        case "G": return .motion(.lastLine)
        case "%": return .motion(.matchingBracket)
        case "<cr>", "+": return .motion(.nextLine)
        case ";": return .motion(.repeatFind(reverse: false))
        case ",": return .motion(.repeatFind(reverse: true))
        case "g":
            guard index < keys.count else { return .incomplete }
            index += 1
            return keys[index - 1].name == "g" ? .motion(.firstLine) : .invalid
        case "f", "F", "t", "T":
            guard index < keys.count else { return .incomplete }
            let literal = keys[index].literal
            index += 1
            return literal.isEmpty || keys[index - 1].name.hasPrefix("<") ? .invalid : .motion(.find(name, literal))
        default:
            return .invalid
        }
    }

    // MARK: Running commands

    private enum Reach { case exclusive, inclusive, linewise }

    private mutating func execute(_ command: Command, keys: [ViKey], text: NSString, selection: NSRange,
                                  register: () -> Register?) -> Result {
        var result = Result(selection: selection)
        let cursor = isVisual ? visualCursor : min(selection.location, text.length)

        switch command {
        case .move(let motion, let count, let given):
            guard let target = self.target(of: motion, count: count, given: given, from: cursor, in: text,
                                           forOperator: false) else {
                result.beep = true
                return result
            }
            if case .visual = mode {
                visualCursor = target.position
                result.selection = visualSelection(text)
            } else {
                result.selection = NSRange(location: Self.normalCursor(text, target.position), length: 0)
            }

        case .operate(let op, let motion, let count, let given):
            let range: NSRange
            let reach: Reach
            if let motion {
                var motion = motion
                // `cw` on a word changes to its end, like `ce`.
                if op == "c", case .wordStart(let big) = motion, cursor < text.length, !Self.isSpace(text.character(at: cursor)) {
                    motion = .wordEnd(big: big)
                }
                guard let target = self.target(of: motion, count: count, given: given, from: cursor, in: text,
                                               forOperator: true) else {
                    result.beep = true
                    return result
                }
                reach = target.reach
                range = Self.range(from: cursor, to: target.position, reach: reach, in: text)
            } else {
                reach = .linewise
                guard let lines = Self.lines(from: cursor, count: count, in: text) else {
                    result.beep = true
                    return result
                }
                range = lines
            }
            result = operate(op, range: range, linewise: reach == .linewise, cursor: cursor, keys: keys,
                             text: text, selection: selection)

        case .simple(let name, let count, let literal):
            if isVisual {
                result = visualCommand(name, text: text, selection: selection, keys: keys)
            } else {
                result = simple(name, count: count, literal: literal, cursor: cursor, keys: keys, text: text,
                                selection: selection, register: register)
            }
        }
        return result
    }

    private struct Target { var position: Int; var reach: Reach }

    private mutating func target(of motion: Motion, count: Int, given: Bool, from cursor: Int, in text: NSString,
                                 forOperator: Bool) -> Target? {
        let length = text.length
        let start = Self.lineStart(text, cursor)
        let end = Self.lineEnd(text, cursor)
        if motion != .down, motion != .up, motion != .lineEnd { column = nil }

        switch motion {
        case .left:
            guard cursor > start else { return nil }
            return Target(position: max(start, cursor - count), reach: .exclusive)
        case .right:
            let limit = forOperator ? end : Self.lastCharacter(text, cursor)
            guard cursor < limit else { return nil }
            return Target(position: min(limit, cursor + count), reach: .exclusive)
        case .down, .up:
            let wanted = column ?? (cursor - start)
            column = wanted
            var line = start
            var moved = 0
            for _ in 0..<count {
                if motion == .down {
                    let lineEnd = Self.lineEnd(text, line)
                    guard lineEnd < length else { break }
                    line = lineEnd + 1
                } else {
                    guard line > 0 else { break }
                    line = Self.lineStart(text, line - 1)
                }
                moved += 1
            }
            guard moved > 0 else { return nil }
            let last = Self.lastCharacter(text, line)
            let position = wanted == Int.max ? last : min(line + wanted, last)
            return Target(position: position, reach: .linewise)
        case .nextLine:
            column = nil
            var line = start
            for _ in 0..<count {
                let lineEnd = Self.lineEnd(text, line)
                guard lineEnd < length else { return nil }
                line = lineEnd + 1
            }
            return Target(position: Self.firstNonBlank(text, line), reach: .linewise)
        case .lineStart:
            return Target(position: start, reach: .exclusive)
        case .firstNonBlank:
            return Target(position: Self.firstNonBlank(text, start), reach: .exclusive)
        case .lineEnd:
            column = Int.max
            var line = start
            for _ in 1..<max(count, 1) {
                let lineEnd = Self.lineEnd(text, line)
                guard lineEnd < length else { break }
                line = lineEnd + 1
            }
            let lineEnd = Self.lineEnd(text, line)
            if forOperator { return Target(position: max(lineEnd - 1, line), reach: lineEnd > line ? .inclusive : .exclusive) }
            return Target(position: Self.lastCharacter(text, line), reach: .inclusive)
        case .lastLine, .firstLine:
            let line: Int
            if given {
                line = Self.startOfLine(number: count, in: text)
            } else {
                line = motion == .firstLine ? 0 : Self.lineStart(text, length)
            }
            return Target(position: Self.firstNonBlank(text, line), reach: .linewise)
        case .wordStart(let big):
            var position = cursor
            for _ in 0..<count { position = Self.nextWordStart(text, position, big: big) }
            guard position != cursor else { return nil }
            // An operator stops at the end of the line, not at the next line's first word.
            if forOperator, end > cursor, position > end { position = end }
            return Target(position: position, reach: .exclusive)
        case .wordBack(let big):
            var position = cursor
            for _ in 0..<count { position = Self.previousWordStart(text, position, big: big) }
            guard position != cursor else { return nil }
            return Target(position: position, reach: .exclusive)
        case .wordEnd(let big):
            var position = cursor
            for _ in 0..<count { position = Self.nextWordEnd(text, position, big: big) }
            guard position != cursor, position < length else { return nil }
            return Target(position: position, reach: .inclusive)
        case .matchingBracket:
            guard let position = Self.matchingBracket(text, cursor) else { return nil }
            return Target(position: position, reach: .inclusive)
        case .find(let name, let literal):
            lastFind = (name, literal)
            return find(name, literal, count: count, from: cursor, in: text, repeating: false)
        case .repeatFind(let reverse):
            guard let last = lastFind else { return nil }
            var name = last.name
            if reverse {
                name = ["f": "F", "F": "f", "t": "T", "T": "t"][name] ?? name
            }
            return find(name, last.literal, count: count, from: cursor, in: text, repeating: true)
        }
    }

    private func find(_ name: String, _ literal: String, count: Int, from cursor: Int, in text: NSString,
                      repeating: Bool) -> Target? {
        let start = Self.lineStart(text, cursor)
        let end = Self.lineEnd(text, cursor)
        let width = (literal as NSString).length
        var position = cursor
        let forward = name == "f" || name == "t"
        for index in 0..<count {
            // `;` after `t` must not stop at the same place again.
            let skip = repeating && index == 0 && (name == "t" || name == "T") ? 1 : 0
            let range: NSRange
            if forward {
                let from = position + 1 + skip
                guard from < end else { return nil }
                range = NSRange(location: from, length: end - from)
            } else {
                let to = position - skip
                guard to > start else { return nil }
                range = NSRange(location: start, length: to - start)
            }
            let found = text.range(of: literal, options: forward ? [.literal] : [.literal, .backwards], range: range)
            guard found.location != NSNotFound else { return nil }
            position = found.location
        }
        switch name {
        case "f": return Target(position: position, reach: .inclusive)
        case "t": return Target(position: position - 1, reach: .inclusive)
        case "F": return Target(position: position, reach: .exclusive)
        default: return Target(position: position + width, reach: .exclusive)
        }
    }

    private static func range(from cursor: Int, to target: Int, reach: Reach, in text: NSString) -> NSRange {
        let low = min(cursor, target)
        let high = max(cursor, target)
        switch reach {
        case .exclusive:
            return NSRange(location: low, length: high - low)
        case .inclusive:
            let end = min(high + 1, text.length)
            return NSRange(location: low, length: end - low)
        case .linewise:
            let start = lineStart(text, low)
            let end = lineEnd(text, high)
            return NSRange(location: start, length: min(end + 1, text.length) - start)
        }
    }

    /// `count` whole lines from the cursor's, with their line breaks.
    private static func lines(from cursor: Int, count: Int, in text: NSString) -> NSRange? {
        let start = lineStart(text, cursor)
        var end = lineEnd(text, cursor)
        for _ in 1..<max(count, 1) {
            guard end < text.length else { break }
            end = lineEnd(text, end + 1)
        }
        return NSRange(location: start, length: min(end + 1, text.length) - start)
    }

    /// `d`, `c` and `y` on `range`. Whole lines when `linewise`; `range` then ends after a line break,
    /// or at the end of the text.
    private mutating func operate(_ op: String, range: NSRange, linewise: Bool, cursor: Int, keys: [ViKey],
                                  text: NSString, selection: NSRange) -> Result {
        var result = Result(selection: selection)
        var copied = text.substring(with: range)
        if linewise, !copied.hasSuffix("\n") { copied += "\n" }
        result.register = Register(text: copied, linewise: linewise)

        switch op {
        case "y":
            // `yy` and `yj` leave the cursor; `yk` and backward motions move it to the start.
            let location = linewise && range.location == Self.lineStart(text, cursor) ? cursor : range.location
            result.selection = NSRange(location: Self.normalCursor(text, location), length: 0)
        case "d":
            var deleted = range
            // The last line has no line break after it: take the one before it instead.
            if linewise, NSMaxRange(range) == text.length, range.location > 0,
               range.length == 0 || text.character(at: NSMaxRange(range) - 1) != 0x0A {
                deleted = NSRange(location: range.location - 1, length: range.length + 1)
            }
            guard deleted.length > 0 else { result.beep = true; return result }
            result.change = Change(range: deleted, text: "")
            result.name = "Delete"
            let after = text.replacingCharacters(in: deleted, with: "") as NSString
            var location = min(deleted.location, after.length)
            if linewise {
                location = Self.firstNonBlank(after, Self.lineStart(after, min(range.location, after.length)))
            }
            result.selection = NSRange(location: Self.normalCursor(after, location), length: 0)
            remember(keys)
        default:  // "c"
            var changed = range
            if linewise, NSMaxRange(range) > range.location, text.character(at: NSMaxRange(range) - 1) == 0x0A {
                changed.length -= 1  // keep the last line break: the lines become one empty line
            }
            result.change = Change(range: changed, text: "")
            result.name = "Change"
            result.selection = NSRange(location: changed.location, length: 0)
            startInsert(at: changed.location, keys: keys)
        }
        return result
    }

    private mutating func simple(_ name: String, count: Int, literal: String, cursor: Int, keys: [ViKey],
                                 text: NSString, selection: NSRange, register: () -> Register?) -> Result {
        var result = Result(selection: selection)
        let start = Self.lineStart(text, cursor)
        let end = Self.lineEnd(text, cursor)
        column = nil
        func change(_ range: NSRange, _ replacement: String, cursor: Int, name: String) {
            result.change = Change(range: range, text: replacement)
            result.name = name
            let after = text.replacingCharacters(in: range, with: replacement) as NSString
            result.selection = NSRange(location: Self.normalCursor(after, cursor), length: 0)
        }

        switch name {
        case "x", "X", "D", "s", "C", "S":
            let range: NSRange
            switch name {
            case "x", "s": range = NSRange(location: cursor, length: min(cursor + count, end) - cursor)
            case "X": range = NSRange(location: max(start, cursor - count), length: cursor - max(start, cursor - count))
            case "D", "C":
                var lineEnd = end
                for _ in 1..<max(count, 1) where lineEnd < text.length { lineEnd = Self.lineEnd(text, lineEnd + 1) }
                range = NSRange(location: cursor, length: lineEnd - cursor)
            default:  // S
                let lines = Self.lines(from: cursor, count: count, in: text)!
                return operate("c", range: lines, linewise: true, cursor: cursor, keys: keys, text: text, selection: selection)
            }
            if name == "s" || name == "C" {
                return operate("c", range: range, linewise: false, cursor: cursor, keys: keys, text: text, selection: selection)
            }
            guard range.length > 0 else { result.beep = true; return result }
            result.register = Register(text: text.substring(with: range), linewise: false)
            change(range, "", cursor: range.location, name: "Delete")
            remember(keys)

        case "r":
            let width = (literal as NSString).length
            guard cursor + count <= end else { result.beep = true; return result }
            if literal == "\n" {
                change(NSRange(location: cursor, length: count), "\n", cursor: cursor + 1, name: "Replace")
            } else {
                change(NSRange(location: cursor, length: count), String(repeating: literal, count: count),
                       cursor: cursor + (count - 1) * width, name: "Replace")
            }
            remember(keys)

        case "~":
            guard cursor < end else { result.beep = true; return result }
            let range = NSRange(location: cursor, length: min(cursor + count, end) - cursor)
            let toggled = Self.toggleCase(text.substring(with: range))
            change(range, toggled, cursor: range.location + (toggled as NSString).length, name: "Change Case")
            remember(keys)

        case "J":
            guard let joined = Self.join(text, from: cursor, lines: max(count, 2)) else { result.beep = true; return result }
            result.change = joined.change
            result.name = "Join Lines"
            result.selection = NSRange(location: joined.cursor, length: 0)
            remember(keys)

        case "p", "P":
            guard let copied = register(), !copied.text.isEmpty else { result.beep = true; return result }
            let repeated = String(repeating: copied.text, count: count)
            if copied.linewise {
                var insertion = name == "p" ? end + 1 : start
                var inserted = repeated
                if name == "p", end >= text.length {
                    insertion = text.length
                    inserted = "\n" + String(repeated.dropLast())
                }
                result.change = Change(range: NSRange(location: insertion, length: 0), text: inserted)
                let after = text.replacingCharacters(in: NSRange(location: insertion, length: 0), with: inserted) as NSString
                let line = name == "p" && end >= text.length ? insertion + 1 : insertion
                result.selection = NSRange(location: Self.firstNonBlank(after, line), length: 0)
            } else {
                let insertion = name == "p" && cursor < end ? cursor + 1 : cursor
                result.change = Change(range: NSRange(location: insertion, length: 0), text: repeated)
                let after = text.replacingCharacters(in: NSRange(location: insertion, length: 0), with: repeated) as NSString
                let last = insertion + (repeated as NSString).length - 1
                result.selection = NSRange(location: Self.normalCursor(after, max(last, insertion)), length: 0)
            }
            result.name = "Paste"
            remember(keys)

        case "u":
            result.undo = -count
        case "<C-r>":
            result.undo = count
        case ".":
            guard let keys = lastChange else { result.beep = true; return result }
            result.replay = Replay(keys: keys, inserted: lastInserted)

        case "i", "a", "I", "A":
            let location: Int
            switch name {
            case "i": location = cursor
            case "a": location = cursor < end ? cursor + 1 : cursor
            case "I": location = Self.firstNonBlank(text, start)
            default: location = end
            }
            result.selection = NSRange(location: location, length: 0)
            startInsert(at: location, keys: keys)
        case "o":
            result.change = Change(range: NSRange(location: end, length: 0), text: "\n")
            result.name = "Open Line"
            result.selection = NSRange(location: end + 1, length: 0)
            startInsert(at: end + 1, keys: keys)
        case "O":
            result.change = Change(range: NSRange(location: start, length: 0), text: "\n")
            result.name = "Open Line"
            result.selection = NSRange(location: start, length: 0)
            startInsert(at: start, keys: keys)

        case "v", "V":
            mode = .visual(linewise: name == "V")
            anchor = cursor
            visualCursor = cursor
            result.selection = visualSelection(text)
        default:
            result.beep = true
        }
        return result
    }

    private mutating func visualCommand(_ name: String, text: NSString, selection: NSRange, keys: [ViKey]) -> Result {
        guard case .visual(let linewise) = mode else { return Result(selection: selection) }
        var result = Result(selection: selection)
        switch name {
        case "v", "V":
            let wanted = name == "V"
            if wanted == linewise {
                mode = .normal
                result.selection = NSRange(location: visualCursor, length: 0)
            } else {
                mode = .visual(linewise: wanted)
                result.selection = visualSelection(text)
            }
            return result
        case "o":
            swap(&anchor, &visualCursor)
            result.selection = visualSelection(text)
            return result
        default:
            break
        }
        let lines = linewise || ["D", "X", "C", "S", "Y"].contains(name)
        let range = Self.range(from: anchor, to: visualCursor, reach: lines ? .linewise : .inclusive, in: text)
        let cursor = min(anchor, visualCursor)
        mode = .normal
        switch name {
        case "d", "x", "D", "X":
            return operate("d", range: range, linewise: lines, cursor: cursor, keys: [], text: text, selection: selection)
        case "c", "s", "C", "S":
            return operate("c", range: range, linewise: lines, cursor: cursor, keys: [], text: text, selection: selection)
        case "y", "Y":
            result = operate("y", range: range, linewise: lines, cursor: cursor, keys: [], text: text, selection: selection)
            result.selection = NSRange(location: Self.normalCursor(text, lines ? range.location : cursor), length: 0)
            return result
        case "~":
            let toggled = Self.toggleCase(text.substring(with: range))
            result.change = Change(range: range, text: toggled)
            result.name = "Change Case"
            result.selection = NSRange(location: range.location, length: 0)
        case "J":
            let high = max(anchor, visualCursor)
            var count = 1
            var lineEnd = Self.lineEnd(text, cursor)
            while lineEnd < high {
                count += 1
                lineEnd = Self.lineEnd(text, lineEnd + 1)
            }
            guard let joined = Self.join(text, from: cursor, lines: max(count, 2)) else { result.beep = true; return result }
            result.change = joined.change
            result.name = "Join Lines"
            result.selection = NSRange(location: joined.cursor, length: 0)
        default:
            result.beep = true
        }
        return result
    }

    private mutating func remember(_ keys: [ViKey]) {
        guard !keys.isEmpty else { return }
        lastChange = keys
        lastInserted = nil
    }

    private func visualSelection(_ text: NSString) -> NSRange {
        guard case .visual(let linewise) = mode else { return NSRange(location: visualCursor, length: 0) }
        return Self.range(from: anchor, to: visualCursor, reach: linewise ? .linewise : .inclusive, in: text)
    }

    // MARK: Text

    static func lineStart(_ text: NSString, _ location: Int) -> Int {
        var index = min(location, text.length)
        while index > 0, text.character(at: index - 1) != 0x0A { index -= 1 }
        return index
    }

    /// Where the line's line break is, or the end of the text.
    static func lineEnd(_ text: NSString, _ location: Int) -> Int {
        var index = min(location, text.length)
        while index < text.length, text.character(at: index) != 0x0A { index += 1 }
        return index
    }

    /// The last character of the line, where the normal-mode cursor may go; the line start if empty.
    static func lastCharacter(_ text: NSString, _ location: Int) -> Int {
        let start = lineStart(text, location)
        let end = lineEnd(text, location)
        return end > start ? end - 1 : start
    }

    /// The normal-mode cursor sits on a character, never on a line break after text.
    static func normalCursor(_ text: NSString, _ location: Int) -> Int {
        let location = min(max(location, 0), text.length)
        return min(location, lastCharacter(text, location))
    }

    static func firstNonBlank(_ text: NSString, _ lineStart: Int) -> Int {
        var index = lineStart
        let end = lineEnd(text, lineStart)
        while index < end, isBlank(text.character(at: index)) { index += 1 }
        return index < end ? index : lastCharacter(text, lineStart)
    }

    private static func startOfLine(number: Int, in text: NSString) -> Int {
        var line = 0
        for _ in 1..<max(number, 1) {
            let end = lineEnd(text, line)
            guard end < text.length else { break }
            line = end + 1
        }
        return line
    }

    private static func isBlank(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }
    private static func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D }

    /// 0 for space, 1 for word characters, 2 for other punctuation; big words have only 0 and 1.
    private static func kind(_ unit: unichar, big: Bool) -> Int {
        if isSpace(unit) { return 0 }
        if big { return 1 }
        if unit == 0x5F { return 1 }  // _
        if let scalar = Unicode.Scalar(unit), CharacterSet.alphanumerics.contains(scalar) { return 1 }
        if unit >= 0xD800 && unit < 0xE000 { return 1 }  // surrogate halves: emoji and rare letters
        return 2
    }

    private static func isEmptyLine(_ text: NSString, _ index: Int) -> Bool {
        index < text.length && text.character(at: index) == 0x0A && (index == 0 || text.character(at: index - 1) == 0x0A)
    }

    static func nextWordStart(_ text: NSString, _ from: Int, big: Bool) -> Int {
        let length = text.length
        var index = from
        guard index < length else { return length }
        let current = kind(text.character(at: index), big: big)
        if current != 0 {
            while index < length, kind(text.character(at: index), big: big) == current { index += 1 }
        } else if isEmptyLine(text, index) {
            index += 1
        }
        while index < length, kind(text.character(at: index), big: big) == 0 {
            if index != from, isEmptyLine(text, index) { return index }
            index += 1
        }
        return index
    }

    static func previousWordStart(_ text: NSString, _ from: Int, big: Bool) -> Int {
        var index = from
        guard index > 0 else { return 0 }
        index -= 1
        while index > 0, kind(text.character(at: index), big: big) == 0 {
            if isEmptyLine(text, index) { return index }
            index -= 1
        }
        let current = kind(text.character(at: index), big: big)
        while index > 0, kind(text.character(at: index - 1), big: big) == current, current != 0 { index -= 1 }
        return index
    }

    static func nextWordEnd(_ text: NSString, _ from: Int, big: Bool) -> Int {
        let length = text.length
        var index = from + 1
        while index < length, kind(text.character(at: index), big: big) == 0 { index += 1 }
        guard index < length else { return length }
        let current = kind(text.character(at: index), big: big)
        while index + 1 < length, kind(text.character(at: index + 1), big: big) == current { index += 1 }
        return index
    }

    static let bracketSearchLimit = 1_000_000

    static func matchingBracket(_ text: NSString, _ from: Int) -> Int? {
        let pairs: [unichar: (unichar, Bool)] = [
            0x28: (0x29, true), 0x5B: (0x5D, true), 0x7B: (0x7D, true),
            0x29: (0x28, false), 0x5D: (0x5B, false), 0x7D: (0x7B, false),
        ]
        var start = from
        let end = lineEnd(text, from)
        while start < end, pairs[text.character(at: start)] == nil { start += 1 }
        guard start < end, let (match, forward) = pairs[text.character(at: start)] else { return nil }
        let open = text.character(at: start)
        var depth = 0
        var index = start
        var steps = 0
        while index >= 0, index < text.length, steps < bracketSearchLimit {
            let unit = text.character(at: index)
            if unit == open { depth += 1 } else if unit == match {
                depth -= 1
                if depth == 0 { return index }
            }
            index += forward ? 1 : -1
            steps += 1
        }
        return nil
    }

    private static func toggleCase(_ string: String) -> String {
        var result = ""
        for character in string {
            let lower = character.lowercased()
            result += lower == String(character) ? character.uppercased() : lower
        }
        return result
    }

    /// Joins `lines` lines from the cursor's with single spaces, as `J` does.
    private static func join(_ text: NSString, from cursor: Int, lines: Int) -> (change: Change, cursor: Int)? {
        let first = lineEnd(text, cursor)
        guard first < text.length else { return nil }
        var joined = ""
        var end = first
        var joinPoint = first
        let start = first
        for _ in 1..<lines {
            guard end < text.length else { break }
            var next = end + 1
            while next < text.length, isBlank(text.character(at: next)) { next += 1 }
            let nextEnd = lineEnd(text, next)
            let content = text.substring(with: NSRange(location: next, length: nextEnd - next))
            let before = start + (joined as NSString).length
            let previous: unichar? = joined.isEmpty
                ? (first > lineStart(text, cursor) ? text.character(at: first - 1) : nil)
                : (joined as NSString).character(at: (joined as NSString).length - 1)
            let space = content.isEmpty || content.hasPrefix(")") || previous.map(isBlank) == true || previous == nil ? "" : " "
            joinPoint = before
            joined += space + content
            end = nextEnd
        }
        guard end > first else { return nil }
        return (Change(range: NSRange(location: start, length: end - start), text: joined), joinPoint)
    }
}
