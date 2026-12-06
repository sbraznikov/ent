import AppKit

/// Colours the buffer: basic Markdown and clickable links. Only attributes change, never the
/// characters, so the buffer stays plain Markdown. Every colour is a system colour.
///
/// Work is done per paragraph (line). Fenced code blocks span lines, so each line carries the
/// fence state it starts in (`fenceKey`); after an edit, restyling goes on past the edited lines
/// only while that stored state is out of date.
nonisolated final class Highlighter: NSObject, NSTextStorageDelegate {
    struct Fonts {
        var regular: NSFont
        var code: NSFont
        var paragraphStyle: NSParagraphStyle
    }

    var fonts: Fonts
    /// Off: links still work and code blocks keep their state, but everything looks like plain text.
    var coloring = true

    /// Whether the line starts inside a fenced code block.
    static let fenceKey = NSAttributedString.Key("entFenceState")

    private let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private let fence = try! NSRegularExpression(pattern: #"^ {0,3}(```|~~~)"#, options: .anchorsMatchLines)
    private let heading = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?=[ \t]|$)"#)
    private let quote = try! NSRegularExpression(pattern: #"^ {0,3}(>)"#)
    private let listItem = try! NSRegularExpression(pattern: #"^[ \t]*([-*+]|\d{1,9}[.)])[ \t]+(\[[ xX]\](?=[ \t]|$))?"#)
    private let codeSpan = try! NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private let strong = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private let emphasis = try! NSRegularExpression(
        pattern: #"(?<![*\w])(\*)(?=[^\s*])([^*\n]+?)(?<=[^\s*])\*(?![*\w])|(?<![_\w])(_)(?=[^\s_])([^_\n]+?)(?<=[^\s_])_(?![_\w])"#)

    init(fonts: Fonts) {
        self.fonts = fonts
    }

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        restyle(textStorage, around: editedRange)
    }

    /// Styles the whole buffer, after a change of font, size or colouring.
    func restyleAll(_ storage: NSTextStorage) {
        storage.beginEditing()
        defer { storage.endEditing() }
        let string = storage.string as NSString
        var location = 0
        var inFence = false
        while location < string.length {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            inFence = style(line: line, of: string, in: storage, inFence: inFence)
            location = NSMaxRange(line)
        }
    }

    private func restyle(_ storage: NSTextStorage, around editedRange: NSRange) {
        let string = storage.string as NSString
        let range = string.paragraphRange(for: editedRange)
        var inFence = fenceState(at: range.location, in: string)
        var location = range.location
        // The edited lines.
        while location < NSMaxRange(range) {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            inFence = style(line: line, of: string, in: storage, inFence: inFence)
            location = NSMaxRange(line)
        }
        // Lines after them, while an opened or closed fence changes what they are.
        while location < string.length {
            let stored = storage.attribute(Self.fenceKey, at: location, effectiveRange: nil) as? Bool
            if stored == inFence { break }
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            inFence = style(line: line, of: string, in: storage, inFence: inFence)
            location = NSMaxRange(line)
        }
    }

    /// Inside a code block at `location`: an odd number of fence lines before it.
    private func fenceState(at location: Int, in string: NSString) -> Bool {
        guard location > 0 else { return false }
        let before = NSRange(location: 0, length: location)
        // Most buffers have no code blocks; skip the line scan for them.
        guard string.range(of: "```", range: before).location != NSNotFound
                || string.range(of: "~~~", range: before).location != NSNotFound else { return false }
        return fence.numberOfMatches(in: string as String, range: before) % 2 == 1
    }

    // MARK: - One line

    /// Styles one line and returns the fence state for the next one.
    private func style(line: NSRange, of string: NSString, in storage: NSTextStorage, inFence: Bool) -> Bool {
        guard line.length > 0 else { return inFence }
        let text = string.substring(with: line)
        let local = NSRange(location: 0, length: (text as NSString).length)
        func global(_ range: NSRange) -> NSRange { NSRange(location: line.location + range.location, length: range.length) }

        storage.setAttributes([
            .font: fonts.regular,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: fonts.paragraphStyle,
            Self.fenceKey: inFence,
        ], range: line)
        addLinks(in: text, at: line.location, to: storage)

        let isFence = fence.firstMatch(in: text, range: local) != nil
        if isFence || inFence {
            if coloring {
                storage.addAttributes([
                    .font: fonts.code,
                    .foregroundColor: isFence ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
                ], range: line)
            }
            return isFence ? !inFence : inFence
        }
        guard coloring else { return false }

        var markers: [NSRange] = []

        if let match = heading.firstMatch(in: text, range: local) {
            add(trait: .bold, to: line, in: storage)
            markers.append(match.range(at: 1))
        } else if let match = quote.firstMatch(in: text, range: local) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line)
            markers.append(match.range(at: 1))
        } else if let match = listItem.firstMatch(in: text, range: local) {
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: global(match.range(at: 1)))
            let box = match.range(at: 2)
            if box.location != NSNotFound {
                markers.append(box)
                let mark = (text as NSString).substring(with: NSRange(location: box.location + 1, length: 1))
                if mark != " " {
                    let rest = NSRange(location: NSMaxRange(box), length: local.length - NSMaxRange(box))
                    storage.addAttributes([
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    ], range: global(rest))
                }
            }
        }

        // Code spans first: nothing inside them is Markdown.
        var code: [NSRange] = []
        for match in codeSpan.matches(in: text, range: local) {
            code.append(match.range)
            storage.addAttributes([
                .font: fonts.code,
                .foregroundColor: NSColor.systemPink,
                .backgroundColor: NSColor.quaternarySystemFill,
            ], range: global(match.range))
        }
        func outsideCode(_ range: NSRange) -> Bool {
            !code.contains { NSIntersectionRange($0, range).length > 0 }
        }

        for match in strong.matches(in: text, range: local) where outsideCode(match.range) {
            add(trait: .bold, to: global(match.range(at: 2)), in: storage)
            let marker = match.range(at: 1)
            markers.append(marker)
            markers.append(NSRange(location: NSMaxRange(match.range) - marker.length, length: marker.length))
        }
        for match in emphasis.matches(in: text, range: local) where outsideCode(match.range) {
            let star = match.range(at: 2).location != NSNotFound
            add(trait: .italic, to: global(match.range(at: star ? 2 : 4)), in: storage)
            markers.append(NSRange(location: match.range.location, length: 1))
            markers.append(NSRange(location: NSMaxRange(match.range) - 1, length: 1))
        }

        for marker in markers where marker.location != NSNotFound {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: global(marker))
        }
        return false
    }

    private func addLinks(in text: String, at offset: Int, to storage: NSTextStorage) {
        guard let detector else { return }
        detector.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, _ in
            if let match, let url = match.url {
                storage.addAttribute(.link, value: url, range: NSRange(location: offset + match.range.location, length: match.range.length))
            }
        }
    }

    /// Adds bold or italic to whatever font each part of the range already has.
    private func add(trait: NSFontDescriptor.SymbolicTraits, to range: NSRange, in storage: NSTextStorage) {
        guard range.length > 0 else { return }
        storage.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let font = value as? NSFont else { return }
            let traits = font.fontDescriptor.symbolicTraits.union(trait)
            if let changed = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) {
                storage.addAttribute(.font, value: changed, range: part)
            }
        }
    }
}
