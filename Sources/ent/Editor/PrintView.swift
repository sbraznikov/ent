import AppKit

/// The text laid out for paper: Markdown typeset like a book page (`BookTypesetter`), any other
/// text black on white in the editor's font, wrapped to the printable width. TextKit 1 objects that belong to no view, so the layout
/// (seconds for a large buffer) runs off the main thread; only one thread uses them at a time.
nonisolated final class PrintLayout: @unchecked Sendable {
    let storage: NSTextStorage
    let layoutManager: NSLayoutManager
    let container: NSTextContainer

    /// Markdown (`book`, from `MarkdownDetector`) is typeset as a book; other text keeps the editor's font.
    static func make(text: String, book: Bool, font: NSFont, paragraphStyle: NSParagraphStyle, width: CGFloat) -> PrintLayout {
        if book, let book = BookTypesetter.typeset(text, codeFont: font) {
            return PrintLayout(storage: book, width: width, isBook: true)
        }
        return PrintLayout(storage: NSTextStorage(string: text, attributes: [
            .font: paperFont(font),
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraphStyle,
        ]), width: width, isBook: false)
    }

    /// Whether the text is typeset Markdown.
    let isBook: Bool

    init(storage: NSTextStorage, width: CGFloat, isBook: Bool) {
        self.storage = storage
        self.isBook = isBook
        layoutManager = NSLayoutManager()
        // Laid out once, here; nothing is left for idle time on the main thread.
        layoutManager.backgroundLayoutEnabled = false
        storage.addLayoutManager(layoutManager)
        container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        #if SELFTEST
        let start = Date()
        defer { Self.lastLayoutTime = Date().timeIntervalSince(start) }
        #endif
        layoutManager.ensureLayout(for: container)
    }

    #if SELFTEST
    /// Background layout time of the last print, for the profile.
    nonisolated(unsafe) static var lastLayoutTime: TimeInterval = 0
    #endif

    var height: CGFloat { max(ceil(layoutManager.usedRect(for: container).height), 1) }

    /// Rewraps to a new width, on the calling thread. Returns false if nothing changed.
    func fit(width: CGFloat) -> Bool {
        guard abs(container.size.width - width) > 0.5 else { return false }
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        return true
    }

    /// Frees the text and its layout as soon as the job ends, even if the print system keeps
    /// the job around for a while.
    func close() {
        storage.setAttributedString(NSAttributedString())
    }

    /// Ligatures and contextual alternates off: on paper every character is printed as typed,
    /// and JetBrains Mono lays out about 2.5 times faster without them.
    static func paperFont(_ font: NSFont) -> NSFont {
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
            [NSFontDescriptor.FeatureKey.typeIdentifier: kLigaturesType,
             NSFontDescriptor.FeatureKey.selectorIdentifier: kCommonLigaturesOffSelector],
            [NSFontDescriptor.FeatureKey.typeIdentifier: kContextualAlternatesType,
             NSFontDescriptor.FeatureKey.selectorIdentifier: kContextualAlternatesOffSelector],
        ]])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    /// The width of the text on the page, before scaling.
    static func width(for info: NSPrintInfo) -> CGFloat {
        let scale = (info.dictionary()[NSPrintInfo.AttributeKey.scalingFactor] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 1
        return max((info.paperSize.width - info.leftMargin - info.rightMargin) / scale, 72)
    }
}

/// Shows a `PrintLayout` to the print system: draws the laid-out lines and moves each page
/// break up to the top of the line it would cut. A plain view, not a text view: creating it costs
/// nothing, and it forms no reference cycle with the layout.
final class PrintView: NSView {
    let layout: PrintLayout
    private let title: String

    init(layout: PrintLayout, title: String) {
        self.layout = layout
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: layout.container.size.width, height: layout.height))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var printJobTitle: String { title }

    override func draw(_ dirtyRect: NSRect) {
        let manager = layout.layoutManager
        let glyphs = manager.glyphRange(forBoundingRect: dirtyRect, in: layout.container)
        if layout.isBook { manager.drawBackground(forGlyphRange: glyphs, at: .zero) }  // table rules
        manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }

    /// Called again when paper, orientation or scale change in the print panel.
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo, layout.fit(width: PrintLayout.width(for: info)) {
            setFrameSize(NSSize(width: layout.container.size.width, height: layout.height))
        }
        return false
    }

    /// Ends the page above a line that would be cut in two, and in a book above a heading that
    /// would be left at the foot of the page. A few lookups per page.
    override func adjustPageHeightNew(_ newBottom: UnsafeMutablePointer<CGFloat>, top: CGFloat, bottom: CGFloat, limit: CGFloat) {
        newBottom.pointee = bottom
        let manager = layout.layoutManager
        guard bottom < bounds.height, manager.numberOfGlyphs > 0 else { return }
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: bottom), in: layout.container)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        if line.minY < bottom, line.maxY > bottom, line.minY > top, line.minY >= limit {
            newBottom.pointee = line.minY
        }
        guard layout.isBook else { return }
        for _ in 0..<3 {
            let end = newBottom.pointee
            let last = manager.glyphIndex(for: NSPoint(x: 0, y: end - 1), in: layout.container)
            let above = manager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
            let character = manager.characterIndexForGlyph(at: last)
            guard above.maxY <= end + 0.5, above.minY > top, above.minY >= limit,
                  character < layout.storage.length,
                  layout.storage.attribute(BookTypesetter.headingKey, at: character, effectiveRange: nil) != nil
            else { return }
            newBottom.pointee = above.minY
        }
    }

    /// The print settings for a job: the page setup the owner chose, page numbers and date in the
    /// header and footer, and the text cut into pages top to bottom.
    /// A book page gets wider side margins, for a comfortable line length.
    static func printInfo(base: NSPrintInfo = .shared, book: Bool = false) -> NSPrintInfo {
        let info = base.copy() as! NSPrintInfo
        if book {
            info.leftMargin = max(info.leftMargin, BookTypesetter.sideMargin)
            info.rightMargin = max(info.rightMargin, BookTypesetter.sideMargin)
        }
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        return info
    }
}
