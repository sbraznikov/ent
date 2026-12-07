import AppKit
import Combine
import CoreText
import UniformTypeIdentifiers

/// Owns the buffer: the text view, its persistence and every command the app has.
final class EntController: NSObject, ObservableObject, NSTextViewDelegate {
    @Published private(set) var font: EntFont
    @Published private(set) var fontSize: Double
    @Published private(set) var syntaxColoring: Bool
    @Published private(set) var isEmpty = true
    @Published private(set) var canUndo = false
    @Published private(set) var viMode: Bool

    /// vi state while `viMode` is on; see `ViEngine`.
    private var vi = ViEngine()
    /// The last text vi put on the clipboard, to know whether a paste is whole lines.
    private var viRegister: ViEngine.Register?
    /// Set while a vi command changes the text or the selection.
    private var applyingVi = false

    private let store: BufferStore
    private var settings: EntSettings
    private(set) weak var textView: EntTextView?
    private weak var scrollView: NSScrollView?
    private let highlighter: Highlighter
    private var brokenBufferCopy: URL?
    /// The buffer as read at launch, until the text view takes it over.
    private var initialText: String

    /// Saving the buffer: every change gets a new revision; the newest one handed to the writer
    /// is `submittedRevision`. The writer runs off the main thread.
    private var writer: BufferWriter!
    private var revision = 0
    private var submittedRevision = 0
    private var settingsDirty = false
    private var scrollMoved = false
    private var saveErrorShown = false
    /// Cursor and scroll are recorded only after they were restored, so the empty state of a
    /// fresh window never overwrites the saved position.
    private var restored = false

    static let saveDelay: TimeInterval = 0.4
    static let topInset: CGFloat = 44
    static let textInset = NSSize(width: 18, height: 8)
    /// The text column in full screen, in columns of the current font.
    static let fullScreenColumns = 81

    init(store: BufferStore = BufferStore()) {
        self.store = store
        settings = store.loadSettings()
        font = settings.font
        fontSize = settings.fontSize
        syntaxColoring = settings.syntaxColoring
        viMode = settings.viMode
        highlighter = Highlighter(fonts: .init(
            regular: Self.nsFont(for: settings.font, size: settings.fontSize),
            code: Self.codeFont(for: settings.font, size: settings.fontSize),
            paragraphStyle: Self.paragraphStyle))
        highlighter.coloring = settings.syntaxColoring
        // Read before any view exists: SwiftUI ignores state published while it builds views,
        // and the menu bar would keep a stale "empty".
        let loaded = store.loadBuffer()
        initialText = loaded.text
        brokenBufferCopy = loaded.brokenCopy
        isEmpty = loaded.text.isEmpty
        super.init()
        writer = BufferWriter(store: store) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.writeFinished(result) }
            }
        }
    }

    // MARK: - Text view

    func makeEditor() -> NSScrollView {
        let textView = EntTextView(usingTextLayoutManager: true)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.insertionPointColor = .textInsertionPointColor
        textView.textContainerInset = Self.textInset
        textView.sideInset = Self.textInset.width
        textView.topInset = Self.textInset.height
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.setAccessibilityLabel("ent")

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.automaticallyAdjustsContentInsets = false
        // Room for the window buttons and the "…" button above the first line.
        scrollView.contentInsets = NSEdgeInsets(top: Self.topInset, left: 0, bottom: 0, right: 0)
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true

        attach(textView, in: scrollView)
        return scrollView
    }

    private func attach(_ textView: EntTextView, in scrollView: NSScrollView) {
        self.textView = textView
        self.scrollView = scrollView

        for option in TextOption.allCases {
            textView.set(option, settings.textOptions[option] ?? EntTextView.defaultValue(of: option))
        }
        textView.onOptionChange = { [weak self] option, value in
            self?.recordOption(option, value)
        }
        textView.onClear = { [weak self] in self?.clear() }
        textView.onNewline = { [weak self] in self?.newline() ?? false }
        textView.onTab = { [weak self] outdent in self?.tab(outdent: outdent) ?? false }
        textView.onTyped = { [weak self] in self?.keepCursorOffBottom() }
        textView.onViKey = { [weak self] event in self?.viKey(event) ?? false }
        textView.onResize = { [weak self] in self?.updateViCursor() }

        textView.textStorage?.delegate = highlighter
        highlighter.visibleRange = { [weak self] in
            MainActor.assumeIsolated { self?.visibleCharacters() }
        }
        applyFont()

        textView.string = initialText
        initialText = ""
        textView.delegate = self

        textView.onMoveToWindow = { [weak self] in
            guard let self else { return }
            // Next run loop pass, once the window has its final frame.
            self.perform(#selector(self.restoreViewState), with: nil, afterDelay: 0)
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(recordScroll),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateOverscroll),
            name: NSView.frameDidChangeNotification, object: scrollView)
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fullScreenChanged(_:)), name: name, object: nil)
        }
    }

    private var paragraphStyle: NSParagraphStyle { Self.paragraphStyle }

    private static var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return style
    }

    private func applyFont() {
        guard let textView else { return }
        let nsFont = Self.nsFont(for: font, size: fontSize)
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: nsFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]
        highlighter.fonts = .init(regular: nsFont, code: Self.codeFont(for: font, size: fontSize),
                                  paragraphStyle: paragraphStyle)
        highlighter.coloring = syntaxColoring
        // Only fonts and colours change: the stored Markdown styles are re-applied, not re-parsed.
        if let storage = textView.textStorage {
            highlighter.reapplyAll(storage)
        }
        // The full-screen column is counted in columns, so it follows the font.
        if textView.maxTextWidth != nil {
            updateTextColumn()
        }
        updateViCursor()
    }

    static func nsFont(for choice: EntFont, size: Double) -> NSFont {
        let size = CGFloat(size)
        let system = NSFont.systemFont(ofSize: size)
        switch choice {
        case .system:
            return system
        case .serif:
            if let descriptor = system.fontDescriptor.withDesign(.serif),
               let serif = NSFont(descriptor: descriptor, size: size) {
                return serif
            }
            return NSFont(name: "Times New Roman", size: size) ?? system
        case .mono:
            registerBundledFonts
            return NSFont(name: monoFontName, size: size)
                ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    static let monoFontName = "JetBrainsMono-Regular"

    /// Code spans and blocks: JetBrains Mono, a point smaller next to the proportional fonts.
    static func codeFont(for choice: EntFont, size: Double) -> NSFont {
        choice == .mono ? nsFont(for: .mono, size: size) : nsFont(for: .mono, size: max(size - 1, 9))
    }

    /// JetBrains Mono ships inside the app (SIL Open Font License), so it works without being
    /// installed. Registered for this process only, once.
    private static let registerBundledFonts: Void = {
        for style in ["Regular", "Bold", "Italic", "BoldItalic"] {
            guard let url = Bundle.main.url(forResource: "JetBrainsMono-\(style)", withExtension: "ttf") else {
                NSLog("ent: JetBrains Mono \(style) is missing from the app bundle")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                // Already registered, for example because it is installed: the font is there either way.
                NSLog("ent: JetBrains Mono \(style): \(String(describing: error?.takeRetainedValue()))")
            }
        }
    }()

    // MARK: - Window size

    static let defaultColumns = 90
    static let defaultLines = 40

    /// The width of one column: "0" in the current font, exact for the mono font.
    var columnWidth: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: Self.nsFont(for: font, size: fontSize)]).width
    }

    /// `fullScreenColumns` of the current font, without the line padding.
    var fullScreenTextWidth: CGFloat {
        (columnWidth * CGFloat(Self.fullScreenColumns)).rounded(.up)
    }

    /// A window that shows `defaultColumns` × `defaultLines` of text in the current font.
    /// Columns are measured with the width of "0", which is exact for the mono font.
    var defaultWindowSize: CGSize {
        let nsFont = Self.nsFont(for: font, size: fontSize)
        let column = ("0" as NSString).size(withAttributes: [.font: nsFont]).width
        let line = NSLayoutManager().defaultLineHeight(for: nsFont) + paragraphStyle.lineSpacing
        let padding = (textView?.textContainer?.lineFragmentPadding ?? 5) * 2
        let width = ceil(column * CGFloat(Self.defaultColumns) + Self.textInset.width * 2 + padding) + 2
        let height = ceil(line * CGFloat(Self.defaultLines) + Self.textInset.height * 2 + Self.topInset) + 2
        return CGSize(width: width, height: height)
    }

    /// Sets the window to the default size, keeping its top left corner where it is.
    func resizeWindowToDefault() {
        defer { focus() }
        guard let window = textView?.window else { return }
        let size = defaultWindowSize
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if let visible = window.screen?.visibleFrame {
            frame.origin.y = max(frame.origin.y, visible.minY)
        }
        window.setFrame(frame, display: true, animate: false)
    }

    /// In full screen the text keeps to a centred column; in a window it uses the whole width.
    @objc private func fullScreenChanged(_ notification: Notification) {
        guard let textView, let window = textView.window, notification.object as? NSWindow === window else { return }
        let entering = notification.name == NSWindow.willEnterFullScreenNotification
            || notification.name == NSWindow.didEnterFullScreenNotification
        updateTextColumn(fullScreen: entering)
    }

    /// How close to the bottom edge, in lines, typing moves the cursor line up to the middle.
    static let bottomMarginLines: CGFloat = 3

    /// Half a window of empty space below the last line, so the last line can come to the middle.
    @objc private func updateOverscroll() {
        guard let textView, let scrollView else { return }
        let half = (scrollView.contentView.bounds.height / 2).rounded()
        if textView.bottomOverscroll != half { textView.bottomOverscroll = half }
    }

    /// When typing brings the cursor into the last lines of the window, the cursor line jumps to
    /// the middle, so the text is written in the middle of the window rather than at its edge.
    /// Looks at the cursor's line only.
    func keepCursorOffBottom() {
        guard let textView, let scrollView, let caret = cursorRect() else { return }
        let clip = scrollView.contentView
        let visible = clip.bounds
        let top = visible.minY + Self.topInset
        guard caret.minY >= top, caret.maxY > visible.maxY - Self.bottomMarginLines * caret.height else { return }
        if textView.bottomOverscroll == 0 { updateOverscroll() }
        let middle = top + (visible.maxY - top) / 2
        let maxY = textView.frame.height - visible.height
        let y = min((visible.minY + caret.midY - middle).rounded(), maxY)
        guard y > visible.minY else { return }
        clip.scroll(to: NSPoint(x: visible.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The cursor line's rectangle in the text view, from the layout TextKit already has.
    func cursorRect() -> CGRect? {
        guard let textView, let layout = textView.textLayoutManager,
              let cursor = layout.textSelections.last?.textRanges.last?.endLocation else { return nil }
        var caret: CGRect?
        layout.enumerateTextSegments(in: NSTextRange(location: cursor), type: .standard, options: []) { _, rect, _, _ in
            caret = rect
            return false
        }
        guard var caret, caret.height > 0 else { return nil }
        caret.origin.y += textView.textContainerOrigin.y
        return caret
    }

    func updateTextColumn(fullScreen: Bool? = nil) {
        guard let textView else { return }
        let isFullScreen = fullScreen ?? textView.window?.styleMask.contains(.fullScreen) ?? false
        textView.maxTextWidth = isFullScreen ? fullScreenTextWidth : nil
    }

    /// Puts the cursor and the scroll position back where they were when the app closed.
    @objc private func restoreViewState() {
        guard !restored, let textView else { return }
        let length = (textView.string as NSString).length
        let cursor = min(max(settings.cursor ?? length, 0), length)
        textView.setSelectedRange(NSRange(location: cursor, length: 0))

        if let anchor = settings.scrollAnchor, restoreScroll(anchor: anchor, offset: settings.scrollOffset ?? 0) {
            // Restored around the anchor line only.
        } else {
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        restored = true
        updateTextColumn()
        updateOverscroll()
        focus()
        #if SELFTEST
        Self.firstInteractiveAt = Date()
        #endif
        reportBrokenBuffer()
        if let url = pendingOpen {
            pendingOpen = nil
            read(url)
        }
    }

    /// Scrolls so that the line starting at UTF-16 offset `anchor` is at the top again, `offset`
    /// points past it. Lays out only that line; the rest keeps TextKit's estimates.
    private func restoreScroll(anchor: Int, offset: Double) -> Bool {
        guard let textView, let scrollView, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return false }
        let length = (textView.string as NSString).length
        guard anchor > 0, anchor <= length,
              let location = content.location(content.documentRange.location, offsetBy: anchor) else { return false }
        let clip = scrollView.contentView
        // Laying out the viewport refines TextKit's estimates and can move the line a little,
        // so measure again after each pass until it stays put.
        for _ in 0..<4 {
            layout.ensureLayout(for: NSTextRange(location: location))
            guard let fragment = layout.textLayoutFragment(for: location) else { return false }
            let top = fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y + CGFloat(offset)
            let y = max(top - Self.topInset, -Self.topInset)
            if abs(clip.bounds.minY - y) < 0.5 { break }
            // The view may still be sized from estimates; make room so the scroll is not clamped.
            let needed = y + clip.bounds.height
            if textView.frame.height < needed {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: needed))
            }
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            layout.textViewportLayoutController.layoutViewport()
        }
        return true
    }

    /// The anchor of the current scroll position: see `EntSettings.scrollAnchor`.
    private func currentScrollAnchor() -> (anchor: Int, offset: Double)? {
        guard let textView, let scrollView, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return nil }
        let top = scrollView.contentView.bounds.minY + Self.topInset
        let origin = textView.textContainerOrigin
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(top - origin.y, 0))) else { return nil }
        let anchor = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return (anchor, Double(top - (fragment.layoutFragmentFrame.minY + origin.y)))
    }

    /// The characters TextKit lays out for the screen, so the highlighter starts there.
    private func visibleCharacters() -> NSRange? {
        guard let layout = textView?.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        return NSRange(location: start, length: max(end - start, 0))
    }

    func focus() {
        guard let textView, let window = textView.window, window.attachedSheet == nil else { return }
        if window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
    }

    private func refreshState() {
        let empty = textView?.string.isEmpty ?? true
        if empty != isEmpty { isEmpty = empty }
        let undo = textView?.undoManager?.canUndo ?? false
        if undo != canUndo { canUndo = undo }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        refreshState()
        revision += 1
        scheduleBufferSave()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if viMode { viSelectionChanged() }
        guard restored, let textView else { return }
        let cursor = textView.selectedRange().location
        guard settings.cursor != cursor else { return }
        settings.cursor = cursor
        markSettingsDirty()
    }

    // MARK: - Recording settings

    /// Only noted here; the anchor is worked out when the settings are written.
    @objc private func recordScroll() {
        guard restored else { return }
        scrollMoved = true
        markSettingsDirty()
    }

    private func recordOption(_ option: TextOption, _ value: Bool) {
        guard settings.textOptions[option] != value else { return }
        settings.textOptions[option] = value
        markSettingsDirty()
    }

    // MARK: - Saving the buffer

    private func scheduleBufferSave() {
        Self.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveBuffer), object: nil)
        perform(#selector(saveBuffer), with: nil, afterDelay: Self.saveDelay)
    }

    private func markSettingsDirty() {
        settingsDirty = true
        Self.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveSettings), object: nil)
        perform(#selector(saveSettings), with: nil, afterDelay: Self.saveDelay)
    }

    /// Hands everything not yet saved to be written. Called on deactivation and quit; on quit
    /// `waitForDisk` holds the app until the last write is done.
    func flush(waitForDisk: Bool = false) {
        Self.cancelPreviousPerformRequests(withTarget: self)
        saveBuffer()
        saveSettings()
        if waitForDisk {
            writer.waitUntilIdle()
        }
    }

    /// Hands a snapshot of the buffer to the writer: a copy of its UTF-16, all the main thread
    /// does. Encoding and writing happen on the writer's queue.
    /// The raw UTF-16 of `range`: a memory copy (about 4 ms for 25 MB), nothing shared with
    /// the text storage, straight into uninitialised memory with no zero-filling first.
    static func snapshot(of string: NSString, range: NSRange) -> [UInt16] {
        [UInt16](unsafeUninitializedCapacity: range.length) { buffer, count in
            if let base = buffer.baseAddress, range.length > 0 {
                string.getCharacters(base, range: range)
            }
            count = range.length
        }
    }

    @objc private func saveBuffer() {
        guard revision != submittedRevision, let string = textView?.textStorage?.mutableString else { return }
        let units = Self.snapshot(of: string, range: NSRange(location: 0, length: string.length))
        writer.submit(units, revision: revision)
        submittedRevision = revision
    }

    private func writeFinished(_ result: BufferWriter.Result) {
        guard let error = result.error else {
            saveErrorShown = false
            return
        }
        NSLog("ent: could not save the buffer: \(error)")
        // Try again with the next change.
        if result.revision == submittedRevision { submittedRevision = -1 }
        guard !saveErrorShown else { return }
        saveErrorShown = true
        showAlert(
            message: "ent could not save the buffer",
            info: "\(error)\n\nYour text is still here. ent will try again on the next change.")
    }

    @objc private func saveSettings() {
        guard settingsDirty else { return }
        if scrollMoved, let position = currentScrollAnchor() {
            settings.scrollAnchor = position.anchor
            settings.scrollOffset = position.offset
            scrollMoved = false
        }
        do {
            try store.save(settings: settings)
            settingsDirty = false
        } catch {
            NSLog("ent: could not save the settings: \(error)")
        }
    }

    private func reportBrokenBuffer() {
        guard let copy = brokenBufferCopy else { return }
        brokenBufferCopy = nil
        showAlert(
            message: "The saved buffer could not be read",
            info: "ent started with an empty buffer. The old file was kept as:\n\(copy.path(percentEncoded: false))")
    }

    private func showAlert(message: String, info: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = info
        if let window = textView?.window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { [weak self] _ in self?.focus() }
        } else {
            alert.runModal()
        }
    }

    // MARK: - Commands

    func setFont(_ choice: EntFont) {
        defer { focus() }
        guard choice != font else { return }
        font = choice
        settings.font = choice
        applyFont()
        markSettingsDirty()
    }

    /// Steps through the usual sizes, like the font size buttons elsewhere in macOS.
    static let sizeSteps: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 22, 24, 28, 32, 36, 42, 48]

    func setFontSize(_ size: Double) {
        defer { focus() }
        let size = min(max(size, EntSettings.fontSizes.lowerBound), EntSettings.fontSizes.upperBound)
        guard size != fontSize else { NSSound.beep(); return }
        fontSize = size
        settings.fontSize = size
        applyFont()
        markSettingsDirty()
    }

    func setSyntaxColoring(_ on: Bool) {
        defer { focus() }
        guard on != syntaxColoring else { return }
        syntaxColoring = on
        settings.syntaxColoring = on
        applyFont()
        markSettingsDirty()
    }

    func biggerFont() {
        setFontSize(Self.sizeSteps.first { $0 > fontSize } ?? EntSettings.fontSizes.upperBound)
    }

    func smallerFont() {
        setFontSize(Self.sizeSteps.last { $0 < fontSize } ?? EntSettings.fontSizes.lowerBound)
    }

    func resetFontSize() {
        setFontSize(EntSettings.defaultFontSize)
    }

    /// The window's history, the same one Edit → Undo uses.
    private var undoManager: UndoManager? { textView?.undoManager }

    func undo() {
        undoManager?.undo()
        refreshState()
        focus()
    }

    #if SELFTEST
    /// When the window first took typing, for the launch measurement.
    static var firstInteractiveAt: Date?

    var hasQueuedHighlighting: Bool { highlighter.hasQueuedWork }

    /// What the main thread spent putting the last background line operation in.
    static var lastLineOperationApply: TimeInterval = 0
    static var lastLineOperationLength = 0
    var isLineOperationRunning: Bool { lineOperationRunning }

    /// Finishes queued highlighting at once. For the self-test.
    func highlighterFinish() {
        highlighter.finishQueuedWork()
    }
    #endif

    /// The undo history keeps the text an Open or Clear replaces. Above this size (UTF-16, as
    /// the text is held in memory) only the latest such step is kept.
    static let largeUndoBytes = 10 * 1024 * 1024
    #if SELFTEST
    /// Lets the self-test measure the same steps without the budget.
    static var undoBudget = true
    #else
    static let undoBudget = true
    #endif

    /// Before an Open or Clear that replaces more than `largeUndoBytes`: drop the history, so
    /// this step stays undoable and earlier large texts are freed. Older small steps go too:
    /// they were recorded against text that only the dropped steps could bring back.
    private func limitUndoHistory(replacing length: Int) {
        guard Self.undoBudget, length * 2 > Self.largeUndoBytes, let undoManager else { return }
        undoManager.removeAllActions()
    }

    /// Empties the buffer at once. It goes through the text view, so Undo brings the text back.
    func clear() {
        defer { focus() }
        guard let textView else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        guard full.length > 0 else { NSSound.beep(); return }
        limitUndoHistory(replacing: full.length)
        replace(full, with: "", selection: NSRange(location: 0, length: 0), named: "Clear")
    }

    /// Lets the owner pick a text file and loads it into the buffer in place of what is there.
    /// The buffer stays the buffer: the file is not linked to it, and ⌘Z brings the old text back.
    func openFile() {
        guard let textView, let window = textView.window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer { self.focus() }
            guard response == .OK, let url = panel.url else { return }
            self.read(url)
        }
    }

    /// Opens files handed over by Finder or the `ent` command. Only the last one goes into the
    /// buffer; there is one buffer. At launch it waits until the saved buffer and view are back,
    /// so the opened file wins over the restored cursor and scroll.
    func open(_ urls: [URL]) {
        // Earlier files of the same request are never read; standard input copies go now.
        for url in urls.dropLast() where Self.isCommandLineCopy(url) {
            try? FileManager.default.removeItem(at: url)
        }
        guard let url = urls.last else { return }
        if restored {
            read(url)
        } else {
            if let waiting = pendingOpen, Self.isCommandLineCopy(waiting) {
                try? FileManager.default.removeItem(at: waiting)
            }
            pendingOpen = url
        }
    }

    private var pendingOpen: URL?

    /// Where `ent` puts what it reads from standard input (the per-user temporary folder, the
    /// same one this app gets). Such copies are deleted once read.
    nonisolated static let commandLineFolder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("ent-cli", isDirectory: true)

    nonisolated static func isCommandLineCopy(_ url: URL) -> Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
            == commandLineFolder.resolvingSymlinksInPath().path
    }

    /// Reads `url` off the main thread and puts it in the buffer.
    private func read(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let read = Swift.Result { try BufferStore.readTextFile(at: url) }
            if Self.isCommandLineCopy(url) {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    switch read {
                    case .success(let text):
                        self.replaceBuffer(with: text)
                    case .failure(let error):
                        let name = Self.isCommandLineCopy(url) ? "Standard input" : url.lastPathComponent
                        self.showAlert(message: "\(name) could not be opened",
                                       info: error.localizedDescription)
                    }
                    self.focus()
                }
            }
        }
    }

    /// Reads `url` and replaces the buffer with it, on the main thread. For the self-test.
    func load(from url: URL) throws {
        replaceBuffer(with: try BufferStore.readTextFile(at: url))
    }

    /// Replaces the buffer with `text` as one undo step named Open.
    private func replaceBuffer(with text: String) {
        guard let textView else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        limitUndoHistory(replacing: full.length)
        replace(full, with: text, selection: NSRange(location: 0, length: 0), named: "Open")
        if let scrollView {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: -Self.topInset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        refreshState()
    }

    // MARK: - Markdown editing

    /// Return in a list: continues it, or ends it in an empty item. Looks at one line's prefix.
    private func newline() -> Bool {
        guard let textView, let string = textView.textStorage?.mutableString else { return false }
        let selection = textView.selectedRange()
        let line = MarkdownEditing.line(at: selection.location, in: string)
        guard let edit = MarkdownEditing.newline(in: string, selection: selection,
                                                 inFence: highlighter.isInFence(lineAt: line.start)) else { return false }
        if edit.replacement.isEmpty {
            perform(edit, named: "End List")
        } else {
            // As typed text: undo groups it with the typing around it, as with a plain Return.
            textView.insertText(edit.replacement, replacementRange: edit.range)
            textView.setSelectedRange(edit.selection)
        }
        return true
    }

    /// Tab and ⇧Tab on list items. Anywhere else, Tab types a tab.
    private func tab(outdent: Bool) -> Bool {
        guard let textView, let string = textView.textStorage?.mutableString else { return false }
        guard let edit = MarkdownEditing.indent(in: string, selection: textView.selectedRange(), outdent: outdent) else {
            return false
        }
        if MarkdownEditing.isNoChange(edit) {
            NSSound.beep()
        } else {
            perform(edit, named: outdent ? "Outdent" : "Indent")
        }
        return true
    }

    func toggleBold() {
        markdownEdit("Bold") { MarkdownEditing.toggleBold(in: $0, selection: $1) }
    }

    func toggleCode() {
        markdownEdit("Code") { MarkdownEditing.toggleCode(in: $0, selection: $1) }
    }

    /// A link from the selection; an address on the clipboard becomes its target.
    func insertLink() {
        let clipboard = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = clipboard.flatMap { MarkdownEditing.isAddress($0) ? $0 : nil }
        markdownEdit("Link") { MarkdownEditing.link(in: $0, selection: $1, url: url) }
    }

    func toggleTask() {
        markdownEdit("Toggle Task") { MarkdownEditing.toggleTasks(in: $0, selection: $1) }
    }

    private func markdownEdit(_ name: String, _ make: (NSString, NSRange) -> MarkdownEditing.Edit?) {
        defer { focus() }
        guard let textView, let string = textView.textStorage?.mutableString,
              let edit = make(string, textView.selectedRange()) else { NSSound.beep(); return }
        perform(edit, named: name)
    }

    /// Makes `edit` as one undo step called `name` and selects what it says.
    private func perform(_ edit: MarkdownEditing.Edit, named name: String) {
        replace(edit.range, with: edit.replacement, selection: edit.selection, named: name)
        // To the start only: making a whole-buffer selection visible would lay out all of it.
        textView?.scrollRangeToVisible(NSRange(location: edit.selection.location, length: 0))
    }

    /// Replaces `range` with `text` as one undo step called `name`, then selects `selection`.
    ///
    /// Undo keeps the replaced text as plain characters. NSTextView's own undo (registered in
    /// `shouldChangeText`) copies it with all its attributes: for a fully coloured 13 MB buffer
    /// that took 4.7 s on the main thread, and it held every colour run in memory. The colours
    /// come from the text, so the highlighter puts them back after an undo.
    private func replace(_ range: NSRange, with text: String, selection: NSRange, named name: String) {
        guard let textView, let string = textView.textStorage?.mutableString else { return }
        let old = string.substring(with: range)
        let oldSelection = textView.selectedRange()
        textView.breakUndoCoalescing()
        textView.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        let inserted = NSRange(location: range.location, length: (text as NSString).length)
        // Undoing registers the opposite replacement, which is the redo.
        undoManager?.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                controller.replace(inserted, with: old, selection: oldSelection, named: name)
            }
        }
        undoManager?.setActionName(name)
        textView.breakUndoCoalescing()
        textView.setSelectedRange(selection)
        refreshState()
    }

    /// Line operations on more text than this run off the main thread.
    static let lineOperationSyncLimit = Highlighter.syncLimit
    private var lineOperationRunning = false

    /// Sort Lines, Remove Duplicate Lines, Trim Whitespace: on the selected lines, or on the
    /// whole buffer with nothing selected. One undo step that covers only the lines that change.
    /// A large block is worked out in the background (sorting 200 000 lines takes about half a
    /// second); if the text changes meanwhile, the result is dropped.
    func run(_ operation: MarkdownEditing.LineOperation, named name: String) {
        defer { focus() }
        guard let textView, let string = textView.textStorage?.mutableString, !lineOperationRunning else {
            NSSound.beep()
            return
        }
        let selection = textView.selectedRange()
        let block = MarkdownEditing.lineBlock(in: string, selection: selection)
        let inFence = highlighter.isInFence(lineAt: block.location)
        let units = Self.snapshot(of: string, range: block)
        let work: @Sendable () -> MarkdownEditing.Edit? = {
            guard let result = MarkdownEditing.apply(operation, to: units, inFence: inFence) else { return nil }
            return MarkdownEditing.replace(block, old: units, with: result, selection: selection)
        }
        if block.length <= Self.lineOperationSyncLimit {
            guard let edit = work() else { NSSound.beep(); return }
            perform(edit, named: name)
            return
        }
        lineOperationRunning = true
        let started = revision
        DispatchQueue.global(qos: .userInitiated).async {
            let edit = work()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.lineOperationRunning = false
                    guard let edit, self.revision == started else { NSSound.beep(); return }
                    #if SELFTEST
                    let applying = Date()
                    defer {
                        Self.lastLineOperationApply = Date().timeIntervalSince(applying)
                        Self.lastLineOperationLength = edit.range.length
                    }
                    #endif
                    self.limitUndoHistory(replacing: edit.range.length)
                    self.perform(edit, named: name)
                    self.focus()
                }
            }
        }
    }

    /// Opens the link the cursor is in.
    func openLink() {
        defer { focus() }
        guard let textView, let storage = textView.textStorage, storage.length > 0 else { NSSound.beep(); return }
        let location = textView.selectedRange().location
        for index in [location, location - 1] where index >= 0 && index < storage.length {
            let value = storage.attribute(.link, at: index, effectiveRange: nil)
            let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
            if let url {
                NSWorkspace.shared.open(url)
                return
            }
        }
        NSSound.beep()
    }

    /// The selected text, or the whole buffer when nothing is selected.
    private var textToShare: String {
        guard let textView else { return "" }
        let whole = textView.string as NSString
        let selection = textView.selectedRange()
        return selection.length > 0 ? whole.substring(with: selection) : whole as String
    }

    func share() {
        guard let textView, let content = textView.window?.contentView else { return }
        let text = textToShare
        guard !text.isEmpty else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: [text])
        picker.show(relativeTo: menuButtonRect(in: content), of: content, preferredEdge: .minY)
    }

    /// Prints the selection, or the whole buffer without one, with the system print panel.
    /// Markdown is typeset like a book in Charter, other text in the editor's font. The text is laid out for the page off the main thread; the panel opens when that is done.
    func printBuffer() {
        guard let textView, let window = textView.window, window.attachedSheet == nil,
              printing == nil, !printPreparing else { return }
        let text = textToShare
        guard !text.isEmpty else { NSSound.beep(); return }
        let book = MarkdownDetector.isMarkdown(text)  // the first 32 KB only
        let info = PrintView.printInfo(book: book)
        let input = PrintInput(text: text, book: book, info: info, font: Self.nsFont(for: font, size: fontSize),
                               paragraphStyle: Self.paragraphStyle, width: PrintLayout.width(for: info))
        printPreparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let layout = input.makeLayout()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { layout.close(); return }
                    self.printPreparing = false
                    self.showPrintPanel(layout, info: input.info)
                }
            }
        }
    }

    private func showPrintPanel(_ layout: PrintLayout, info: NSPrintInfo) {
        guard let window = textView?.window, window.attachedSheet == nil else { layout.close(); return }
        #if SELFTEST
        let start = Date()
        defer { Self.lastPrintPanelMain = Date().timeIntervalSince(start) }
        #endif
        let operation = printOperation(layout, info: info)
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
        printing = operation
        operation.runModal(for: window, delegate: self,
                           didRun: #selector(printDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    #if SELFTEST
    /// Main-thread time to put the laid-out text into the print panel.
    static var lastPrintPanelMain: TimeInterval = 0
    #endif

    /// The print job while its panel is open.
    private(set) var printing: NSPrintOperation?
    private(set) var printPreparing = false

    @objc private func printDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        (operation.view as? PrintView)?.layout.close()
        printing = nil
        focus()
    }

    func printOperation(_ layout: PrintLayout, info: NSPrintInfo) -> NSPrintOperation {
        let operation = NSPrintOperation(view: PrintView(layout: layout, title: "ent"), printInfo: info)
        operation.jobTitle = "ent"
        return operation
    }

    /// Lays out `text` for printing with `info` on the calling thread.
    func printLayout(for text: String, info: NSPrintInfo) -> PrintLayout {
        PrintLayout.make(text: text, book: MarkdownDetector.isMarkdown(text), font: Self.nsFont(for: font, size: fontSize),
                         paragraphStyle: Self.paragraphStyle, width: PrintLayout.width(for: info))
    }

    /// Paper size and orientation for every later print, in the system page setup sheet.
    func pageSetup() {
        guard let window = textView?.window, window.attachedSheet == nil else { return }
        NSPageLayout().beginSheet(using: .shared, on: window) { [weak self] _ in self?.focus() }
    }

    /// Writes a copy of the buffer to a file the owner picks. The buffer stays as it is.
    func saveToFile() {
        guard let textView, let window = textView.window, window.attachedSheet == nil else { return }
        guard !textView.string.isEmpty else { NSSound.beep(); return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = BufferStore.randomFileName()
        panel.allowedContentTypes = [Self.markdownType]
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer { self.focus() }
            guard response == .OK, let url = panel.url else { return }
            let text = textView.string
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try Self.write(text, to: url)
                } catch {
                    let message = error.localizedDescription
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { [weak self] in
                            self?.showAlert(message: "The file could not be saved", info: message)
                        }
                    }
                }
            }
        }
    }

    /// Writes the whole buffer to `url` as UTF-8, exactly as it is, on the calling thread.
    func export(to url: URL) throws {
        try Self.write(textView?.string ?? "", to: url)
    }

    nonisolated static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    static let markdownType: UTType =
        UTType("net.daringfireball.markdown")
        ?? UTType(filenameExtension: "md", conformingTo: .plainText)
        ?? .plainText

    // MARK: - The "…" button

    static let menuButtonSize: CGFloat = 34
    static let menuButtonInset = CGSize(width: 14, height: 10)

    private func menuButtonRect(in view: NSView) -> NSRect {
        let size = Self.menuButtonSize
        let x = view.bounds.maxX - Self.menuButtonInset.width - size
        let y = view.isFlipped
            ? Self.menuButtonInset.height
            : view.bounds.maxY - Self.menuButtonInset.height - size
        return NSRect(x: x, y: y, width: size, height: size)
    }

    func showActionMenu() {
        guard let content = textView?.window?.contentView else { return }
        let rect = menuButtonRect(in: content)
        let point = NSPoint(
            x: rect.maxX - 230,
            y: content.isFlipped ? rect.maxY + 6 : rect.minY - 6)
        let menu = buildActionMenu()
        menu.popUp(positioning: nil, at: point, in: content)
        focus()
    }

    func buildActionMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let empty = textView?.string.isEmpty ?? true

        menu.addItem(ActionMenuItem.make("Open…", symbol: "doc", key: "o", modifiers: .command,
                                    enabled: true) { [weak self] in self?.openFile() })
        menu.addItem(ActionMenuItem.make("Share", symbol: "square.and.arrow.up", key: "e", modifiers: [.command, .shift],
                                    enabled: !empty) { [weak self] in self?.share() })
        menu.addItem(ActionMenuItem.make("Save…", symbol: "square.and.arrow.down", key: "s", modifiers: .command,
                                    enabled: !empty) { [weak self] in self?.saveToFile() })
        menu.addItem(ActionMenuItem.make("Print…", symbol: "printer", key: "p", modifiers: .command,
                                    enabled: !empty) { [weak self] in self?.printBuffer() })
        menu.addItem(.separator())

        let fontItem = NSMenuItem(title: "Font", action: nil, keyEquivalent: "")
        fontItem.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: nil)
        let fontMenu = NSMenu()
        fontMenu.autoenablesItems = false
        for (index, choice) in EntFont.allCases.enumerated() {
            let item = ActionMenuItem.make(choice.title, symbol: nil, key: "\(index + 1)", modifiers: .command,
                                      enabled: true) { [weak self] in self?.setFont(choice) }
            item.state = choice == font ? .on : .off
            fontMenu.addItem(item)
        }
        fontMenu.addItem(.separator())
        fontMenu.addItem(ActionMenuItem.make("Bigger", symbol: nil, key: "+", modifiers: .command,
                                        enabled: fontSize < EntSettings.fontSizes.upperBound) { [weak self] in self?.biggerFont() })
        fontMenu.addItem(ActionMenuItem.make("Smaller", symbol: nil, key: "-", modifiers: .command,
                                        enabled: fontSize > EntSettings.fontSizes.lowerBound) { [weak self] in self?.smallerFont() })
        fontMenu.addItem(ActionMenuItem.make("Default Size", symbol: nil, key: "0", modifiers: .command,
                                        enabled: fontSize != EntSettings.defaultFontSize) { [weak self] in self?.resetFontSize() })
        fontItem.submenu = fontMenu
        menu.addItem(fontItem)
        menu.addItem(.separator())

        menu.addItem(ActionMenuItem.make("Undo", symbol: "arrow.uturn.backward", key: "z", modifiers: .command,
                                    enabled: undoManager?.canUndo ?? false) { [weak self] in self?.undo() })
        let clear = ActionMenuItem.make("Clear", symbol: "trash", key: "\u{8}", modifiers: [.command, .shift],
                                   enabled: !empty) { [weak self] in self?.clear() }
        clear.attributedTitle = NSAttributedString(
            string: "Clear", attributes: [.foregroundColor: empty ? NSColor.disabledControlTextColor : NSColor.systemRed])
        if !empty {
            clear.image = clear.image?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        }
        menu.addItem(clear)
        return menu
    }
}

/// Builds menu items that run a closure. Used only in the "…" menu, which is not part of the
/// menu bar, so its key equivalents are shown as hints and never fire twice.
enum ActionMenuItem {
    static func make(_ title: String, symbol: String?, key: String, modifiers: NSEvent.ModifierFlags,
                     enabled: Bool, handler: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: key)
        item.target = action
        // The item holds its target weakly; this keeps the handler alive as long as the item.
        item.representedObject = action
        item.keyEquivalentModifierMask = modifiers
        item.isEnabled = enabled
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }
}

final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() {
        handler()
    }
}

/// What the background print layout needs, handed to another thread once and not touched again.
nonisolated private struct PrintInput: @unchecked Sendable {
    let text: String
    let book: Bool
    let info: NSPrintInfo
    let font: NSFont
    let paragraphStyle: NSParagraphStyle
    let width: CGFloat

    nonisolated func makeLayout() -> PrintLayout {
        PrintLayout.make(text: text, book: book, font: font, paragraphStyle: paragraphStyle, width: width)
    }
}

// MARK: - vi mode

extension EntController {
    /// vi editing on or off, like `set -o vi` and `set -o emacs`. Starts in insert mode.
    func setViMode(_ on: Bool) {
        defer { focus() }
        guard on != viMode else { return }
        viMode = on
        settings.viMode = on
        markSettingsDirty()
        vi.reset()
        updateViCursor()
    }

    /// The vi mode as the tests see it.
    var viState: ViEngine.Mode { vi.mode }

    /// Takes a key for vi: in insert mode only Esc, in the other modes every key that is not a
    /// menu shortcut or a page key. Returns false to let the text view have the key.
    func viKey(_ event: NSEvent) -> Bool {
        guard viMode, let textView, !textView.hasMarkedText() else { return false }
        guard let key = Self.viKey(for: event) else { return false }
        if vi.mode == .insert {
            guard key.name == "<esc>" else { return false }
            textView.breakUndoCoalescing()
        }
        runVi(key)
        return true
    }

    /// Runs one vi key: applies its change as one undo step, its selection, clipboard and undo.
    func runVi(_ key: ViKey) {
        guard let textView, let string = textView.textStorage?.mutableString else { return }
        let wasApplying = applyingVi
        applyingVi = true
        defer { applyingVi = wasApplying }
        let result = vi.handle(key, in: string, selection: textView.selectedRange()) { [weak self] in
            self?.readViRegister()
        }
        if let change = result.change {
            replace(change.range, with: change.text, selection: result.selection, named: result.name)
        } else if result.selection != textView.selectedRange() {
            textView.setSelectedRange(result.selection)
        }
        if let register = result.register { writeViRegister(register) }
        if result.undo != 0, let manager = textView.undoManager {
            for _ in 0..<abs(result.undo) {
                let possible = result.undo < 0 ? manager.canUndo : manager.canRedo
                guard possible else { NSSound.beep(); break }
                if result.undo < 0 { manager.undo() } else { manager.redo() }
            }
            refreshState()
            fixNormalCursor()
        }
        if result.beep { NSSound.beep() }
        if let replay = result.replay {
            for key in replay.keys { runVi(key) }
            if vi.mode == .insert {
                let selection = textView.selectedRange()
                if let typed = replay.inserted, !typed.isEmpty {
                    replace(selection, with: typed, selection: NSRange(location: selection.location + (typed as NSString).length, length: 0),
                            named: "Typing")
                }
                runVi(.escape)
            }
        }
        if !wasApplying {
            let cursor = vi.isVisual ? vi.cursorInVisual : textView.selectedRange().location
            textView.scrollRangeToVisible(NSRange(location: min(cursor, string.length), length: 0))
            updateViCursor()
        }
    }

    private func readViRegister() -> ViEngine.Register? {
        guard let text = NSPasteboard.general.string(forType: .string) else { return nil }
        return ViEngine.Register(text: text, linewise: viRegister?.text == text && viRegister?.linewise == true)
    }

    private func writeViRegister(_ register: ViEngine.Register) {
        viRegister = register
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(register.text, forType: .string)
    }

    /// The selection moved by the mouse, the menus or the system keys.
    private func viSelectionChanged() {
        guard !applyingVi else { return }
        vi.leaveVisual()
        fixNormalCursor()
        updateViCursor()
    }

    /// In command mode the cursor sits on a character, not after the last one of a line.
    /// Looks at the two characters around it only.
    private func fixNormalCursor() {
        guard vi.mode == .normal, let textView, let string = textView.textStorage?.mutableString else { return }
        let selection = textView.selectedRange()
        let location = selection.location
        guard selection.length == 0, location > 0, string.character(at: location - 1) != 0x0A,
              location == string.length || string.character(at: location) == 0x0A else { return }
        let wasApplying = applyingVi
        applyingVi = true
        textView.setSelectedRange(NSRange(location: location - 1, length: 0))
        applyingVi = wasApplying
    }

    /// The block cursor in command and visual mode; the usual insertion point otherwise.
    func updateViCursor() {
        guard let textView else { return }
        guard viMode, vi.mode != .insert, let layout = textView.textLayoutManager,
              let content = layout.textContentManager, let range = layout.textSelections.last?.textRanges.last,
              let string = textView.textStorage?.mutableString else {
            textView.showBlock(at: nil, onCharacter: false)
            return
        }
        let selection = textView.selectedRange()
        var cursor = selection.location
        var location: NSTextLocation? = range.location
        if vi.isVisual, vi.cursorInVisual != selection.location {
            cursor = vi.cursorInVisual
            location = content.location(range.location, offsetBy: cursor - selection.location)
        }
        let onCharacter = cursor < string.length && string.character(at: cursor) != 0x0A
        textView.showBlock(at: location, onCharacter: onCharacter)
    }

    /// The vi meaning of a key. Letters typed in another layout (Russian, say) count as the letter
    /// on the same key of a US keyboard, as vi users expect; `f`, `t` and `r` still get the
    /// character typed. Arrows are h j k l. Nil for menu shortcuts and page keys.
    static func viKey(for event: NSEvent) -> ViKey? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.contains(.command) { return nil }
        switch event.keyCode {
        case 53: return .escape
        case 36, 76: return ViKey("<cr>", literal: "\n")
        case 51: return ViKey("<bs>", literal: "")
        case 123: return ViKey("h")
        case 124: return ViKey("l")
        case 125: return ViKey("j")
        case 126: return ViKey("k")
        default: break
        }
        if modifiers.contains(.control) {
            return event.keyCode == 15 ? .redo : ViKey("<C-other>", literal: "")
        }
        // A dead key (^ on a German keyboard) types nothing until the next key.
        var characters = event.characters ?? ""
        if characters.isEmpty { characters = event.charactersIgnoringModifiers ?? "" }
        guard let scalar = characters.unicodeScalars.first else { return nil }
        if (0xF700...0xF8FF).contains(scalar.value) { return nil }  // page, home, end, function keys
        var name = characters
        if !characters.allSatisfy(\.isASCII), let keys = usKeys[event.keyCode] {
            name = modifiers.contains(.shift) ? keys.shifted : keys.plain
        }
        return ViKey(name, literal: characters)
    }

    /// A US keyboard by key code.
    private static let usKeys: [UInt16: (plain: String, shifted: String)] = {
        let table: [(UInt16, String, String)] = [
            (0, "a", "A"), (1, "s", "S"), (2, "d", "D"), (3, "f", "F"), (4, "h", "H"), (5, "g", "G"), (6, "z", "Z"),
            (7, "x", "X"), (8, "c", "C"), (9, "v", "V"), (11, "b", "B"), (12, "q", "Q"), (13, "w", "W"), (14, "e", "E"),
            (15, "r", "R"), (16, "y", "Y"), (17, "t", "T"), (18, "1", "!"), (19, "2", "@"), (20, "3", "#"), (21, "4", "$"),
            (22, "6", "^"), (23, "5", "%"), (24, "=", "+"), (25, "9", "("), (26, "7", "&"), (27, "-", "_"), (28, "8", "*"),
            (29, "0", ")"), (30, "]", "}"), (31, "o", "O"), (32, "u", "U"), (33, "[", "{"), (34, "i", "I"), (35, "p", "P"),
            (37, "l", "L"), (38, "j", "J"), (39, "'", "\""), (40, "k", "K"), (41, ";", ":"), (42, "\\", "|"), (43, ",", "<"),
            (44, "/", "?"), (45, "n", "N"), (46, "m", "M"), (47, ".", ">"), (50, "`", "~"),
        ]
        return Dictionary(uniqueKeysWithValues: table.map { ($0.0, (plain: $0.1, shifted: $0.2)) })
    }()
}
