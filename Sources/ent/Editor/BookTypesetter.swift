import AppKit
import NaturalLanguage

/// Markdown set for paper like a book page: Charter, justified and hyphenated paragraphs with
/// first-line indents, real headings, lists with hanging markers, quotes, tables and typographic
/// quotes and dashes. The Markdown is parsed by Foundation; this runs off the main thread, once per
/// print, in time linear in the text.
nonisolated enum BookTypesetter {
    /// The body size. Headings, quotes, code and tables are sized from it.
    static let bodySize: CGFloat = 11.5
    /// Side margins of a book page at least this wide, for about 75 characters a line.
    static let sideMargin: CGFloat = 90
    /// Marks heading text, so a page never ends right after a heading.
    static let headingKey = NSAttributedString.Key("entBookHeading")

    /// Markdown is parsed in pieces about this long (UTF-16 units), so Foundation's parse result,
    /// several times the size of the text, never exists for a whole large buffer at once.
    static let chunkLength = 262_144

    /// The typeset text, or nil if Foundation cannot parse it.
    static func typeset(_ markdown: String, codeFont: NSFont) -> NSTextStorage? {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        let setter = Setter(codeFont: codeFont, languages: languages(of: markdown))
        let whole = markdown as NSString
        for chunk in chunks(whole) {
            let parsed: Bool = autoreleasepool {
                guard let parsed = try? NSAttributedString(markdown: whole.substring(with: chunk), options: options,
                                                           baseURL: nil) else { return false }
                let source = parsed.string as NSString
                parsed.enumerateAttributes(in: NSRange(location: 0, length: parsed.length)) { attributes, range, _ in
                    setter.add(source.substring(with: range), attributes)
                }
                setter.endChunk()
                return true
            }
            if !parsed { return nil }
        }
        return setter.finish()
    }

    /// Cuts the text where nothing open can continue: before an unindented line that starts with a
    /// letter or `#`, after a blank line, outside code fences.
    static func chunks(_ text: NSString) -> [NSRange] {
        let length = text.length
        var result: [NSRange] = []
        var start = 0
        var position = 0
        var inFence = false
        var previousBlank = false
        while position < length {
            let line = text.lineRange(for: NSRange(location: position, length: 0))
            var first = position
            while first < NSMaxRange(line), text.character(at: first) == 32 || text.character(at: first) == 9 { first += 1 }
            let unit: UInt16? = first < NSMaxRange(line) && text.character(at: first) != 10 && text.character(at: first) != 13
                ? text.character(at: first) : nil
            if let unit, !inFence, previousBlank, first == position, position - start >= chunkLength,
               unit == 35 || (unit < 0xD800 && Character(Unicode.Scalar(unit)!).isLetter) {
                result.append(NSRange(location: start, length: position - start))
                start = position
            }
            if let unit, unit == 96 || unit == 126, first + 2 < NSMaxRange(line),
               text.character(at: first + 1) == unit, text.character(at: first + 2) == unit {
                inFence.toggle()
            }
            previousBlank = unit == nil
            position = NSMaxRange(line)
        }
        result.append(NSRange(location: start, length: length - start))
        return result
    }

    /// Hyphenation follows the language of the text: the document's own language for its script,
    /// and Russian or English for text in the other script. Judged from the first part only.
    private static func languages(of text: String) -> (cyrillic: String, latin: String) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(decoding: MarkdownDetector.sample(text), as: UTF16.self))
        let language = recognizer.dominantLanguage?.rawValue ?? Locale.current.language.languageCode?.identifier ?? "en"
        let cyrillic = ["ru", "uk", "be", "bg", "sr", "mk", "kk"].contains(language)
        return cyrillic ? (language, "en") : ("ru", language)
    }

    /// The face for body text; system serif if Charter is ever missing.
    static func serif(size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        let name = bold ? (italic ? "Charter-BoldItalic" : "Charter-Bold") : (italic ? "Charter-Italic" : "Charter-Roman")
        if let font = NSFont(name: name, size: size) { return font }
        let base = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif) ?? NSFont.systemFont(ofSize: size).fontDescriptor
        return NSFont(descriptor: styled(base, bold: bold, italic: italic), size: size) ?? .systemFont(ofSize: size)
    }

    fileprivate static func styled(_ descriptor: NSFontDescriptor, bold: Bool, italic: Bool) -> NSFontDescriptor {
        var traits = descriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return descriptor.withSymbolicTraits(traits)
    }
}

/// One pass over Foundation's runs. Text and attributes are collected first and put into the
/// storage at the end, so no attributed string is made per run.
nonisolated private final class Setter {
    private let codeFont: NSFont
    private let em = BookTypesetter.bodySize

    private let text = NSMutableString()
    private var pieces: [(length: Int, key: AttributeKey)] = []

    private struct FontKey: Hashable { var mono: Bool; var size: CGFloat; var bold: Bool; var italic: Bool }
    private var fonts: [FontKey: NSFont] = [:]
    private struct StyleKey: Hashable {
        var alignment: Int; var head: CGFloat; var first: CGFloat; var tail: CGFloat
        var before: CGFloat; var after: CGFloat; var line: CGFloat; var hyphenate: Bool; var tab: CGFloat
    }
    private var styles: [StyleKey: NSParagraphStyle] = [:]
    private var tables: [Int: NSTextTable] = [:]

    /// The block now being set.
    private enum Kind: Equatable { case body, heading(Int), code, rule, cell }
    private struct Block {
        var kind: Kind = .body
        var quoteDepth = 0
        var listDepth = 0
        var listItem: Int?
        var style: NSParagraphStyle?
        var size: CGFloat = 11
        var bold = false
        var italic = false
    }
    private var block: Block?
    private var blockID: Int?
    /// Identities restart in each parsed chunk.
    private var newChunk = false
    private var lastListItem: Int?
    private var quotes: [Bool] = []

    private let languages: (cyrillic: String, latin: String)

    init(codeFont: NSFont, languages: (cyrillic: String, latin: String)) {
        self.codeFont = codeFont
        self.languages = languages
    }

    func add(_ string: String, _ attributes: [NSAttributedString.Key: Any]) {
        let intent = attributes[.presentationIntentAttributeName] as? PresentationIntent
        let components = intent?.components ?? []
        let id = components.first?.identity
        var markerPrefix = ""
        var string = string
        if block == nil || id != blockID || newChunk {
            newChunk = false
            if !pieces.isEmpty { extendLast("\n") }
            let previous = block
            var next = describe(components, after: previous)
            blockID = id
            quotes.removeAll()
            let firstOfItem = next.listItem != nil && next.listItem != lastListItem
            if firstOfItem {
                lastListItem = next.listItem
                markerPrefix = marker(components, text: &string) + "\t"
            }
            next.style = paragraphStyle(for: next, after: previous, firstOfItem: firstOfItem, components: components)
            block = next
        }
        guard let block else { return }

        let inline = (attributes[.inlinePresentationIntent] as? NSNumber).map { InlinePresentationIntent(rawValue: $0.uintValue) } ?? []
        let isCode = block.kind == .code || inline.contains(.code)
        if block.kind == .code {
            if string.hasSuffix("\n") { string.removeLast() }
            string = string.replacingOccurrences(of: "\n", with: "\u{2028}")
        } else if block.kind == .rule {
            string = "*\u{2003}*\u{2003}*"
        } else if inline.contains(.lineBreak) {
            string = "\u{2028}"
        } else if inline.contains(.softBreak) {
            string = " "
        } else if !isCode {
            string = smart(string)
        }

        var font: NSFont
        let bold = block.bold || inline.contains(.stronglyEmphasized)
        let italic = block.italic != inline.contains(.emphasized)
        if isCode {
            let size = block.kind == .code ? (em * 0.82).rounded() : block.size * 0.88
            font = self.font(FontKey(mono: true, size: size, bold: bold && block.kind != .code, italic: false))
        } else {
            font = self.font(FontKey(mono: false, size: block.size, bold: bold, italic: italic))
        }
        let heading: Bool = { if case .heading = block.kind { true } else { false } }()
        if !markerPrefix.isEmpty {
            let plain = self.font(FontKey(mono: false, size: block.size, bold: false, italic: false))
            append(markerPrefix, AttributeKey(font: plain, style: block.style!, language: 0, strike: false, heading: heading))
        }
        let key = AttributeKey(font: font, style: block.style!, language: 0,
                               strike: inline.contains(.strikethrough), heading: heading)
        if isCode { append(string, key) } else { appendByScript(string, key) }
    }

    /// Words in Cyrillic and in Latin letters get their own language, for hyphenation; spaces and
    /// punctuation stay with the word before them.
    private func appendByScript(_ string: String, _ key: AttributeKey) {
        let units = string.utf16
        var language: UInt8 = lastKey?.language == 1 ? 1 : 2
        var start = units.startIndex
        var index = start
        for unit in units {
            let script: UInt8 = Self.isCyrillic(unit) ? 1 : Self.isLatinLetter(unit) ? 2 : 0
            if script != 0, script != language {
                if index > start { append(String(string.utf16[start..<index])!, key.with(language: language)) }
                start = index
                language = script
            }
            index = units.index(after: index)
        }
        append(String(string.utf16[start...])!, key.with(language: language))
    }

    func endChunk() {
        newChunk = true
        tables.removeAll()
        lastListItem = nil
    }

    /// Everything a run's attributes depend on. Equal keys share one dictionary, and neighbouring
    /// runs with equal keys become one range.
    private struct AttributeKey: Hashable {
        let font: NSFont; let style: NSParagraphStyle; let language: UInt8; let strike: Bool; let heading: Bool
        func with(language: UInt8) -> Self {
            Self(font: font, style: style, language: language, strike: strike, heading: heading)
        }
        static func == (a: Self, b: Self) -> Bool {
            a.font === b.font && a.style === b.style && a.language == b.language && a.strike == b.strike && a.heading == b.heading
        }
        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(font)); hasher.combine(ObjectIdentifier(style))
            hasher.combine(language); hasher.combine(strike); hasher.combine(heading)
        }
    }
    private var attributeCache: [AttributeKey: [NSAttributedString.Key: Any]] = [:]
    private var lastKey: AttributeKey?

    private func attributes(_ key: AttributeKey) -> [NSAttributedString.Key: Any] {
        if let cached = attributeCache[key] { return cached }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: key.font, .foregroundColor: NSColor.black, .paragraphStyle: key.style,
        ]
        if key.language > 0 { attributes[.languageIdentifier] = key.language == 1 ? languages.cyrillic : languages.latin }
        if key.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if key.heading { attributes[BookTypesetter.headingKey] = true }
        attributeCache[key] = attributes
        return attributes
    }

    func finish() -> NSTextStorage {
        let storage = NSTextStorage(string: text as String)
        storage.beginEditing()
        var location = 0
        for piece in pieces where piece.length > 0 {
            storage.setAttributes(attributes(piece.key), range: NSRange(location: location, length: piece.length))
            location += piece.length
        }
        storage.endEditing()
        return storage
    }

    // MARK: Text

    private func append(_ string: String, _ key: AttributeKey) {
        let length = (string as NSString).length
        guard length > 0 else { return }
        text.append(string)
        if key == lastKey {
            pieces[pieces.count - 1].length += length
        } else {
            pieces.append((length, key))
            lastKey = key
        }
    }

    /// The paragraph separator belongs to the paragraph it ends.
    private func extendLast(_ string: String) {
        text.append(string)
        pieces[pieces.count - 1].length += (string as NSString).length
    }

    private func marker(_ components: [PresentationIntent.IntentType], text string: inout String) -> String {
        if string.hasPrefix("[ ] ") { string.removeFirst(4); return "☐" }
        if string.hasPrefix("[x] ") || string.hasPrefix("[X] ") { string.removeFirst(4); return "☑" }
        var ordinal = 1
        var depth = 0
        var ordered = false
        var foundItem = false
        for component in components {
            switch component.kind {
            case .listItem(let number) where !foundItem:
                foundItem = true
                ordinal = number
            case .orderedList:
                if depth == 0 { ordered = true }
                depth += 1
            case .unorderedList:
                depth += 1
            default: break
            }
        }
        if ordered { return "\(ordinal)." }
        return ["•", "◦", "▪"][(max(depth, 1) - 1) % 3]
    }

    /// Typographic quotes, apostrophes, dashes and ellipses; Russian quotes «» around Cyrillic.
    private func smart(_ string: String) -> String {
        let units = Array(string.utf16)
        guard units.contains(where: { $0 == 34 || $0 == 39 || $0 == 45 || $0 == 46 }) else { return string }
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        // The character before this run, if it is in the same paragraph.
        var before: UInt16? = text.length > 0 ? text.character(at: text.length - 1) : nil
        if before == 10 { before = nil }
        var index = 0
        while index < units.count {
            let unit = units[index]
            let next: UInt16? = index + 1 < units.count ? units[index + 1] : nil
            let previous = out.last ?? before
            switch unit {
            case 34:  // "
                if previous.map(Self.opensQuote) ?? true {
                    let russian = next.map(Self.isCyrillic) ?? false
                    quotes.append(russian)
                    out.append(russian ? 0x00AB : 0x201C)
                } else {
                    let russian = quotes.popLast() ?? (previous.map(Self.isCyrillic) ?? false)
                    out.append(russian ? 0x00BB : 0x201D)
                }
            case 39:  // '
                out.append(previous.map(Self.opensQuote) ?? true ? 0x2018 : 0x2019)
            case 45 where next == 45:  // -- and ---
                let em = index + 2 < units.count && units[index + 2] == 45
                if out.last == 32 { out[out.count - 1] = 0x00A0 }
                out.append(em ? 0x2014 : 0x2013)
                index += em ? 3 : 2
                continue
            case 45 where previous == 32 && next == 32:  // " - " between words
                out[out.count - 1] = 0x00A0
                out.append(0x2014)
            case 46 where next == 46 && index + 2 < units.count && units[index + 2] == 46:
                out.append(0x2026)
                index += 3
                continue
            default:
                out.append(unit)
            }
            before = nil
            index += 1
        }
        return String(utf16CodeUnits: out, count: out.count)
    }

    private static func opensQuote(_ unit: UInt16) -> Bool {
        switch unit {
        case 32, 9, 10, 0x00A0, 0x2028, 40, 91, 123, 0x2014, 0x2013, 0x00AB, 0x201C, 0x2018, 47: true
        default: false
        }
    }

    private static func isCyrillic(_ unit: UInt16) -> Bool { unit >= 0x0400 && unit <= 0x04FF }
    private static func isLatinLetter(_ unit: UInt16) -> Bool {
        (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || (unit >= 0xC0 && unit <= 0x24F && unit != 0xD7 && unit != 0xF7)
    }

    // MARK: Fonts and paragraphs

    private func font(_ key: FontKey) -> NSFont {
        if let font = fonts[key] { return font }
        let font: NSFont
        if key.mono {
            let base = PrintLayout.paperFont(codeFont)
            let descriptor = BookTypesetter.styled(base.fontDescriptor, bold: key.bold, italic: key.italic)
            font = NSFont(descriptor: descriptor, size: key.size) ?? NSFont(descriptor: base.fontDescriptor, size: key.size) ?? base
        } else {
            font = BookTypesetter.serif(size: key.size, bold: key.bold, italic: key.italic)
        }
        fonts[key] = font
        return font
    }

    private func describe(_ components: [PresentationIntent.IntentType], after previous: Block?) -> Block {
        var block = Block(size: em)
        var foundItem = false
        for component in components {
            switch component.kind {
            case .header(let level):
                block.kind = .heading(level)
            case .codeBlock:
                block.kind = .code
            case .thematicBreak:
                block.kind = .rule
            case .tableCell:
                block.kind = .cell
            case .blockQuote:
                block.quoteDepth += 1
            case .orderedList, .unorderedList:
                block.listDepth += 1
            case .listItem where !foundItem:
                foundItem = true
                block.listItem = component.identity
            default: break
            }
        }
        switch block.kind {
        case .heading(let level):
            block.size = [20, 15, 12.5, em, em, em][min(max(level, 1), 6) - 1]
            block.bold = level <= 4
            block.italic = level >= 4
        case .cell:
            block.size = em * 0.9
            block.bold = components.contains { if case .tableHeaderRow = $0.kind { true } else { false } }
        default:
            if block.quoteDepth > 0 {
                block.size = em * 0.95
                block.italic = true
            }
        }
        return block
    }

    private func paragraphStyle(for block: Block, after previous: Block?, firstOfItem: Bool,
                                components: [PresentationIntent.IntentType]) -> NSParagraphStyle {
        if block.kind == .cell { return cellStyle(components, bold: block.bold) }
        let quote = CGFloat(block.quoteDepth) * em * 1.8
        let list = CGFloat(block.listDepth) * em * 1.8
        var key = StyleKey(alignment: NSTextAlignment.justified.rawValue, head: quote + list, first: quote + list,
                           tail: -quote, before: 0, after: 0, line: (block.size * 1.4).rounded(),
                           hyphenate: true, tab: 0)
        let afterHeading: Bool = { if case .heading = previous?.kind { true } else { false } }()
        switch block.kind {
        case .heading(let level):
            key.alignment = (level == 1 ? NSTextAlignment.center : .natural).rawValue
            key.before = previous == nil ? 0 : [2.4, 1.6, 1.2, 1, 1, 1][min(max(level, 1), 6) - 1] * em
            key.after = [1, 0.6, 0.4, 0.3, 0.3, 0.3][min(max(level, 1), 6) - 1] * em
            key.line = (block.size * 1.25).rounded()
            key.hyphenate = false
        case .code:
            key.alignment = NSTextAlignment.left.rawValue
            key.head += em * 1.2
            key.first = key.head
            key.before = previous == nil || afterHeading ? 0 : em * 0.6
            key.line = (em * 1.15).rounded()
            key.hyphenate = false
        case .rule:
            key.alignment = NSTextAlignment.center.rawValue
            key.before = em
            key.after = em
            key.hyphenate = false
        case .body where block.listDepth > 0:
            key.before = firstOfItem ? (previous?.listDepth ?? 0 > 0 ? em * 0.2 : (afterHeading || previous == nil ? 0 : em * 0.5)) : em * 0.3
            if firstOfItem {
                key.first = key.head - em * 1.3
                key.tab = key.head
            }
        default:
            let continues = previous.map { $0.kind == .body && $0.listDepth == 0 && $0.quoteDepth == block.quoteDepth } ?? false
            if continues {
                key.first += em * 1.5
            } else if previous != nil && !afterHeading {
                key.before = em * 0.6
            }
        }
        if let style = styles[key] { return style }
        let style = NSMutableParagraphStyle()
        style.alignment = NSTextAlignment(rawValue: key.alignment) ?? .natural
        style.headIndent = key.head
        style.firstLineHeadIndent = key.first
        style.tailIndent = key.tail
        style.paragraphSpacingBefore = key.before
        style.paragraphSpacing = key.after
        style.minimumLineHeight = key.line
        style.maximumLineHeight = key.line
        style.hyphenationFactor = key.hyphenate ? 0.9 : 0
        style.tabStops = key.tab > 0 ? [NSTextTab(textAlignment: .left, location: key.tab)] : []
        style.defaultTabInterval = em * 2
        styles[key] = style
        return style
    }

    private func cellStyle(_ components: [PresentationIntent.IntentType], bold: Bool) -> NSParagraphStyle {
        var column = 0
        var row = 0
        var table: NSTextTable?
        var alignment = NSTextAlignment.natural
        for component in components {
            switch component.kind {
            case .tableCell(let index): column = index
            case .tableRow(let index): row = index
            case .tableHeaderRow: row = 0
            case .table(let columns):
                if let existing = tables[component.identity] {
                    table = existing
                } else {
                    let made = NSTextTable()
                    made.numberOfColumns = max(columns.count, 1)
                    made.collapsesBorders = true
                    made.hidesEmptyCells = false
                    tables[component.identity] = made
                    table = made
                }
                if column < columns.count {
                    switch columns[column].alignment {
                    case .center: alignment = .center
                    case .right: alignment = .right
                    default: alignment = .natural
                    }
                }
            default: break
            }
        }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.minimumLineHeight = (em * 1.25).rounded()
        style.maximumLineHeight = style.minimumLineHeight
        guard let table else { return style }
        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cell.setWidth(3, type: .absoluteValueType, for: .padding, edge: .minY)
        cell.setWidth(3, type: .absoluteValueType, for: .padding, edge: .maxY)
        cell.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minX)
        cell.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxX)
        cell.setBorderColor(.black)
        if row == 0 {
            cell.setWidth(0.75, type: .absoluteValueType, for: .border, edge: .minY)
            cell.setWidth(0.75, type: .absoluteValueType, for: .border, edge: .maxY)
            cell.setWidth(em * 0.6, type: .absoluteValueType, for: .margin, edge: .minY)
        } else {
            cell.setBorderColor(NSColor(white: 0.6, alpha: 1), for: .maxY)
            cell.setWidth(0.4, type: .absoluteValueType, for: .border, edge: .maxY)
        }
        style.textBlocks = [cell]
        return style
    }
}
