import AppKit
import Combine
import UniformTypeIdentifiers

/// Owns the buffer: the text view, its persistence and every command the app has.
final class NoteController: NSObject, ObservableObject, NSTextViewDelegate {
    @Published private(set) var font: NoteFont
    @Published private(set) var isEmpty = true
    @Published private(set) var canUndo = false

    private let store: BufferStore
    private var settings: NoteSettings
    private(set) weak var textView: NoteTextView?
    private weak var scrollView: NSScrollView?
    private let linkHighlighter = LinkHighlighter()
    private var brokenBufferCopy: URL?
    /// The buffer as read at launch, until the text view takes it over.
    private var initialText: String

    private var bufferDirty = false
    private var settingsDirty = false
    private var saveErrorShown = false
    /// Cursor and scroll are recorded only after they were restored, so the empty state of a
    /// fresh window never overwrites the saved position.
    private var restored = false

    static let fontSize: CGFloat = 17
    static let saveDelay: TimeInterval = 0.4
    static let topInset: CGFloat = 44

    init(store: BufferStore = BufferStore()) {
        self.store = store
        settings = store.loadSettings()
        font = settings.font
        // Read before any view exists: SwiftUI ignores state published while it builds views,
        // and the menu bar would keep a stale "empty".
        let loaded = store.loadBuffer()
        initialText = loaded.text
        brokenBufferCopy = loaded.brokenCopy
        isEmpty = loaded.text.isEmpty
        super.init()
    }

    // MARK: - Text view

    func makeEditor() -> NSScrollView {
        let textView = NoteTextView(usingTextLayoutManager: true)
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
        textView.textContainerInset = NSSize(width: 18, height: 8)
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
        textView.setAccessibilityLabel("Note")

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

    private func attach(_ textView: NoteTextView, in scrollView: NSScrollView) {
        self.textView = textView
        self.scrollView = scrollView

        for option in TextOption.allCases {
            textView.set(option, settings.textOptions[option] ?? NoteTextView.defaultValue(of: option))
        }
        textView.onOptionChange = { [weak self] option, value in
            self?.recordOption(option, value)
        }
        textView.onClear = { [weak self] in self?.clear() }

        textView.textStorage?.delegate = linkHighlighter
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
    }

    private var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return style
    }

    private func applyFont() {
        guard let textView else { return }
        let nsFont = Self.nsFont(for: font)
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: nsFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]
        if let storage = textView.textStorage, storage.length > 0 {
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttribute(.font, value: nsFont, range: full)
            storage.addAttribute(.paragraphStyle, value: paragraphStyle, range: full)
            storage.endEditing()
        }
        textView.font = nsFont
    }

    static func nsFont(for choice: NoteFont) -> NSFont {
        let system = NSFont.systemFont(ofSize: fontSize)
        switch choice {
        case .system:
            return system
        case .serif:
            if let descriptor = system.fontDescriptor.withDesign(.serif),
               let serif = NSFont(descriptor: descriptor, size: fontSize) {
                return serif
            }
            return NSFont(name: "Times New Roman", size: fontSize) ?? system
        case .mono:
            return NSFont.monospacedSystemFont(ofSize: fontSize - 1, weight: .regular)
        }
    }

    /// Puts the cursor and the scroll position back where they were when the app closed.
    @objc private func restoreViewState() {
        guard !restored, let textView, let scrollView else { return }
        let length = (textView.string as NSString).length
        let cursor = min(max(settings.cursor ?? length, 0), length)
        textView.setSelectedRange(NSRange(location: cursor, length: 0))

        if let scroll = settings.scroll, let layout = textView.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            textView.sizeToFit()
            let clip = scrollView.contentView
            let maxY = max(textView.frame.height - clip.bounds.height, -Self.topInset)
            let y = min(max(CGFloat(scroll), -Self.topInset), maxY)
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
        } else {
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        restored = true
        focus()
        reportBrokenBuffer()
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
        bufferDirty = true
        scheduleBufferSave()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard restored, let textView else { return }
        let cursor = textView.selectedRange().location
        guard settings.cursor != cursor else { return }
        settings.cursor = cursor
        markSettingsDirty()
    }

    // MARK: - Recording settings

    @objc private func recordScroll() {
        guard restored, let scrollView else { return }
        let y = Double(scrollView.contentView.bounds.origin.y)
        guard settings.scroll != y else { return }
        settings.scroll = y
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

    /// Writes everything that has not been written yet. Called on deactivation and quit.
    func flush() {
        Self.cancelPreviousPerformRequests(withTarget: self)
        saveBuffer()
        saveSettings()
    }

    @objc private func saveBuffer() {
        guard bufferDirty, let textView else { return }
        do {
            try store.save(text: textView.string)
            bufferDirty = false
            saveErrorShown = false
        } catch {
            NSLog("Note: could not save the buffer: \(error)")
            guard !saveErrorShown else { return }
            saveErrorShown = true
            showAlert(
                message: "Note could not save the buffer",
                info: "\(error.localizedDescription)\n\nYour text is still here. Note will try again on the next change.")
        }
    }

    @objc private func saveSettings() {
        guard settingsDirty else { return }
        do {
            try store.save(settings: settings)
            settingsDirty = false
        } catch {
            NSLog("Note: could not save the settings: \(error)")
        }
    }

    private func reportBrokenBuffer() {
        guard let copy = brokenBufferCopy else { return }
        brokenBufferCopy = nil
        showAlert(
            message: "The saved buffer could not be read",
            info: "Note started with an empty buffer. The old file was kept as:\n\(copy.path(percentEncoded: false))")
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

    func setFont(_ choice: NoteFont) {
        defer { focus() }
        guard choice != font else { return }
        font = choice
        settings.font = choice
        applyFont()
        markSettingsDirty()
    }

    /// The window's history, the same one Edit → Undo uses.
    private var undoManager: UndoManager? { textView?.undoManager }

    func undo() {
        undoManager?.undo()
        refreshState()
        focus()
    }

    /// Empties the buffer at once. It goes through the text view, so Undo brings the text back.
    func clear() {
        defer { focus() }
        guard let textView else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        guard full.length > 0 else { NSSound.beep(); return }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: full, replacementString: "") else { return }
        textView.replaceCharacters(in: full, with: "")
        textView.didChangeText()
        undoManager?.setActionName("Clear")
        textView.breakUndoCoalescing()
        refreshState()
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
            do {
                try self.export(to: url)
            } catch {
                // The panel is gone by now, so the alert can go on the window.
                DispatchQueue.main.async {
                    self.showAlert(message: "The file could not be saved", info: error.localizedDescription)
                }
            }
        }
    }

    /// Writes the whole buffer to `url` as UTF-8, exactly as it is.
    func export(to url: URL) throws {
        try Data((textView?.string ?? "").utf8).write(to: url, options: .atomic)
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

        menu.addItem(ActionMenuItem.make("Share", symbol: "square.and.arrow.up", key: "e", modifiers: [.command, .shift],
                                    enabled: !empty) { [weak self] in self?.share() })
        menu.addItem(ActionMenuItem.make("Save…", symbol: "square.and.arrow.down", key: "s", modifiers: .command,
                                    enabled: !empty) { [weak self] in self?.saveToFile() })
        menu.addItem(.separator())

        let fontItem = NSMenuItem(title: "Font", action: nil, keyEquivalent: "")
        fontItem.image = NSImage(systemSymbolName: "textformat", accessibilityDescription: nil)
        let fontMenu = NSMenu()
        fontMenu.autoenablesItems = false
        for (index, choice) in NoteFont.allCases.enumerated() {
            let item = ActionMenuItem.make(choice.title, symbol: nil, key: "\(index + 1)", modifiers: .command,
                                      enabled: true) { [weak self] in self?.setFont(choice) }
            item.state = choice == font ? .on : .off
            fontMenu.addItem(item)
        }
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
