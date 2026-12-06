import AppKit

/// Colours the buffer: basic Markdown and clickable links. Only attributes change, never the
/// characters, so the buffer stays plain Markdown. Every colour is a system colour.
///
/// Parsing and styling are separate. `MarkdownParser` turns a line into style runs; they are
/// stored in the text as `styleKey`, a small integer per run, with no copy of the text. Fonts
/// and colours are applied from those runs, so a change of font, size or colouring re-applies
/// the stored runs and never parses again.
///
/// Code blocks span lines; `FenceIndex` gives the state at any line start, so any line can be
/// styled on its own, in any order. Attributes are never read back while the storage processes
/// an edit: that makes NSTextStorage fix attributes across the whole buffer, milliseconds a time.
///
/// Small buffers (up to `syncLimit` characters) are styled at once. In larger ones, edited
/// lines are styled at once, and other work (a newly loaded file, the lines below a new fence,
/// a font change) is queued and done in slices of `sliceBudget`, visible text first.
nonisolated final class Highlighter: NSObject, NSTextStorageDelegate {
    struct Fonts {
        var regular: NSFont
        var code: NSFont
        var paragraphStyle: NSParagraphStyle
    }

    var fonts: Fonts {
        didSet { resolved = ResolvedFonts(fonts); attributeCache = [:] }
    }
    /// Off: links still work and code blocks keep their state, but everything looks like plain text.
    var coloring = true {
        didSet { attributeCache = [:] }
    }
    /// The characters on screen, so queued work starts there. Set by the owner of the text view.
    var visibleRange: (() -> NSRange?)?

    /// The `MarkdownStyle` of a run, as its raw value.
    static let styleKey = NSAttributedString.Key("entMarkdownStyle")

    /// Buffers up to this many characters are styled at once; so are edited lines up to it.
    static let syncLimit = 30_000
    /// Time for queued work in one pass of the run loop.
    static let sliceBudget: CFTimeInterval = 0.008
    /// Text around the visible part that counts as visible: a little scrolling finds it styled.
    static let visibleMargin = 8_000

    private var fences = FenceIndex()
    private weak var storage: NSTextStorage?
    /// Characters still to be parsed, and characters parsed but not yet re-applied after a change
    /// of font or colouring.
    private var toParse = IndexSet()
    private var toApply = IndexSet()
    private var sliceScheduled = false

    private var resolved: ResolvedFonts
    /// Attributes per style for the current fonts and colouring, built once.
    private var attributeCache: [UInt16: [NSAttributedString.Key: Any]] = [:]
    private let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    init(fonts: Fonts) {
        self.fonts = fonts
        resolved = ResolvedFonts(fonts)
    }

    var hasQueuedWork: Bool { !toParse.isEmpty || !toApply.isEmpty }

    /// Whether the line starting at `location` is inside a fenced code block. A binary search.
    func isInFence(lineAt location: Int) -> Bool {
        fences.isInFence(lineAt: location)
    }

    // MARK: - Edits

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        storage = textStorage
        let string: NSString = textStorage.mutableString
        let lines = string.paragraphRange(for: editedRange)
        let flipped = fences.replace(lines: lines, delta: delta, fences: FenceIndex.fences(in: lines, of: string))

        // Queued work moves with the text; the edited lines are new.
        let oldEnd = NSMaxRange(lines) - delta
        toParse = Self.moved(toParse, lines: lines, oldEnd: oldEnd, delta: delta)
        toApply = Self.moved(toApply, lines: lines, oldEnd: oldEnd, delta: delta)

        if lines.length <= Self.syncLimit {
            parse(lines, in: textStorage)
        } else {
            toParse.insert(integersIn: lines.location..<NSMaxRange(lines))
        }
        if flipped, NSMaxRange(lines) < string.length {
            // A fence came or went: every line below changes between code and text.
            toParse.insert(integersIn: NSMaxRange(lines)..<string.length)
        }
        guard hasQueuedWork else { return }
        if string.length <= Self.syncLimit {
            work(until: nil)
        } else {
            work(until: CFAbsoluteTimeGetCurrent() + Self.sliceBudget)
            scheduleSlice()
        }
    }

    private static func moved(_ queue: IndexSet, lines: NSRange, oldEnd: Int, delta: Int) -> IndexSet {
        guard !queue.isEmpty else { return queue }
        var queue = queue
        if oldEnd > lines.location { queue.remove(integersIn: lines.location..<oldEnd) }
        queue.shift(startingAt: oldEnd, by: delta)
        return queue
    }

    /// Re-applies the stored styles with the current fonts and colouring. Nothing is parsed.
    func reapplyAll(_ storage: NSTextStorage) {
        self.storage = storage
        guard storage.length > 0 else { return }
        toApply = IndexSet(integersIn: 0..<storage.length).subtracting(toParse)
        storage.beginEditing()
        work(until: storage.length <= Self.syncLimit ? nil : CFAbsoluteTimeGetCurrent() + Self.sliceBudget)
        storage.endEditing()
        scheduleSlice()
    }

    /// Finishes all queued work now. For the self-test and measurements.
    func finishQueuedWork() {
        guard let storage, hasQueuedWork else { return }
        storage.beginEditing()
        work(until: nil)
        storage.endEditing()
    }

    // MARK: - Queued work

    private func scheduleSlice() {
        guard hasQueuedWork, !sliceScheduled else { return }
        sliceScheduled = true
        perform(#selector(slice), with: nil, afterDelay: 0)
    }

    @objc private func slice() {
        sliceScheduled = false
        guard let storage, hasQueuedWork else { return }
        storage.beginEditing()
        work(until: CFAbsoluteTimeGetCurrent() + Self.sliceBudget)
        storage.endEditing()
        scheduleSlice()
    }

    /// Does queued work, visible text first, until the deadline or until nothing is left.
    private func work(until deadline: CFAbsoluteTime?) {
        guard let storage else { return }
        let string: NSString = storage.mutableString
        let length = string.length
        // Work queued past the end of the text has nothing left to do.
        toParse.remove(integersIn: length..<Int.max)
        toApply.remove(integersIn: length..<Int.max)
        let visible = visibleRange?().map { range -> Range<Int> in
            let start = max(range.location - Self.visibleMargin, 0)
            return start..<min(NSMaxRange(range) + Self.visibleMargin, length)
        }
        func next(in queue: IndexSet) -> Int? {
            if let visible, let first = queue.integerGreaterThanOrEqualTo(visible.lowerBound), first < visible.upperBound {
                return first
            }
            return queue.first
        }
        func timeLeft() -> Bool { deadline.map { CFAbsoluteTimeGetCurrent() < $0 } ?? true }

        while timeLeft(), let start = next(in: toParse) {
            var line = string.paragraphRange(for: NSRange(location: start, length: 0))
            // Consecutive queued lines, while there is time.
            while true {
                parse(line, in: storage)
                let end = NSMaxRange(line)
                guard end < length, toParse.contains(end), timeLeft() else { break }
                line = string.paragraphRange(for: NSRange(location: end, length: 0))
            }
        }
        while timeLeft(), let start = next(in: toApply) {
            let end = toApply.rangeView.first { $0.contains(start) }?.upperBound ?? start + 1
            var reached = end
            storage.enumerateAttribute(Self.styleKey, in: NSRange(location: start, length: end - start)) { value, range, stop in
                let style = MarkdownStyle(rawValue: UInt16(truncatingIfNeeded: (value as? Int) ?? 0))
                reapply(style, to: range, in: storage)
                if !timeLeft() {
                    reached = NSMaxRange(range)
                    stop.pointee = true
                }
            }
            toApply.remove(integersIn: start..<reached)
        }
    }

    // MARK: - Lines

    /// Parses and styles the whole lines in `range`.
    private func parse(_ range: NSRange, in storage: NSTextStorage) {
        let string: NSString = storage.mutableString
        var location = range.location
        var inFence = fences.isInFence(lineAt: location)
        while location < NSMaxRange(range), location < string.length {
            let line = string.paragraphRange(for: NSRange(location: location, length: 0))
            inFence = style(line: line, of: string, in: storage, inFence: inFence)
            let done = line.location..<NSMaxRange(line)
            if !toParse.isEmpty { toParse.remove(integersIn: done) }
            if !toApply.isEmpty { toApply.remove(integersIn: done) }
            location = NSMaxRange(line)
        }
    }

    /// Styles one line and returns the fence state for the next one. Each run of the line is set
    /// once with all of its attributes, rather than resetting the line and adding to it.
    private func style(line: NSRange, of string: NSString, in storage: NSTextStorage, inFence: Bool) -> Bool {
        guard line.length > 0 else { return inFence }
        let text = string.substring(with: line)
        let parsed = MarkdownParser.parse(text, inFence: inFence)

        var cursor = 0
        func set(_ style: MarkdownStyle, upTo end: Int) {
            guard end > cursor else { return }
            storage.setAttributes(attributes(for: style), range: NSRange(location: line.location + cursor, length: end - cursor))
            cursor = end
        }
        for run in parsed.runs {
            set([], upTo: run.range.location)
            set(run.style, upTo: NSMaxRange(run.range))
        }
        set([], upTo: line.length)

        // The parser skips inline Markdown on very long lines; links are skipped there too.
        if line.length <= MarkdownParser.inlineLimit, let detector {
            detector.enumerateMatches(in: text, range: NSRange(location: 0, length: line.length)) { match, _, _ in
                if let match, let url = match.url {
                    storage.addAttribute(.link, value: url, range: NSRange(location: line.location + match.range.location, length: match.range.length))
                }
            }
        }
        return parsed.endsInFence
    }

    // MARK: - Attributes

    /// The four faces of the text font and the code font, resolved once per change of font.
    private struct ResolvedFonts {
        var regular, bold, italic, boldItalic, code: NSFont

        init(_ fonts: Fonts) {
            func variant(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
                let base = fonts.regular.fontDescriptor
                return NSFont(descriptor: base.withSymbolicTraits(base.symbolicTraits.union(traits)),
                              size: fonts.regular.pointSize) ?? fonts.regular
            }
            regular = fonts.regular
            bold = variant(.bold)
            italic = variant(.italic)
            boldItalic = variant([.bold, .italic])
            code = fonts.code
        }
    }

    /// Everything a run of `style` carries, except links. Built once per style.
    private func attributes(for style: MarkdownStyle) -> [NSAttributedString.Key: Any] {
        if let cached = attributeCache[style.rawValue] { return cached }
        let shown = coloring ? style : []
        let font: NSFont
        if shown.contains(.code) || shown.contains(.block) {
            font = resolved.code
        } else if shown.contains(.bold) {
            font = shown.contains(.italic) ? resolved.boldItalic : resolved.bold
        } else {
            font = shown.contains(.italic) ? resolved.italic : resolved.regular
        }
        let color: NSColor
        if shown.contains(.marker) {
            color = .tertiaryLabelColor
        } else if shown.contains(.code) {
            color = .systemPink
        } else if shown.contains(.accent) {
            color = .controlAccentColor
        } else if shown.contains(.secondary) || shown.contains(.block) {
            color = .secondaryLabelColor
        } else {
            color = .labelColor
        }
        var result: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: fonts.paragraphStyle,
            Self.styleKey: Int(style.rawValue),
        ]
        if shown.contains(.strike) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if shown.contains(.code) { result[.backgroundColor] = NSColor.quaternarySystemFill }
        attributeCache[style.rawValue] = result
        return result
    }

    /// Re-applies a stored style. Adds rather than sets, so links stay.
    private func reapply(_ style: MarkdownStyle, to range: NSRange, in storage: NSTextStorage) {
        let attributes = attributes(for: style)
        storage.addAttributes(attributes, range: range)
        if attributes[.strikethroughStyle] == nil { storage.removeAttribute(.strikethroughStyle, range: range) }
        if attributes[.backgroundColor] == nil { storage.removeAttribute(.backgroundColor, range: range) }
    }
}
