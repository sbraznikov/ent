import AppKit

/// A plain `NSTextView` that reports when the owner flips a spelling or substitution switch
/// in the Edit menu, so the choice can be kept between launches.
final class EntTextView: NSTextView {
    var onOptionChange: ((TextOption, Bool) -> Void)?
    var onMoveToWindow: (() -> Void)?
    var onClear: (() -> Void)?
    /// Return, Tab and ⇧Tab, for list editing. Return true when handled.
    var onNewline: (() -> Bool)?
    var onTab: ((_ outdent: Bool) -> Bool)?
    /// After a key or a paste that changed the text, once AppKit has scrolled to the cursor.
    var onTyped: (() -> Void)?
    /// vi mode: gets every key first. Return true when it was a vi command.
    var onViKey: ((NSEvent) -> Bool)?
    /// After the text was re-wrapped to a new width.
    var onResize: (() -> Void)?

    static let deleteKeyCode: UInt16 = 51

    /// Side margins when the text uses the full width of the view.
    var sideInset: CGFloat = 18 { didSet { updateInset() } }
    /// When set, the text keeps to a centred column this wide (used in full screen).
    var maxTextWidth: CGFloat? { didSet { updateInset() } }
    /// Space above the first line.
    var topInset: CGFloat = 8 { didSet { updateInset() } }
    /// Empty space below the last line, so the last line can be scrolled up to the middle.
    var bottomOverscroll: CGFloat = 0 { didSet { updateInset() } }

    /// The inset is the same above and below, so it is made tall enough for the space below
    /// and the text is moved back up to `topInset`.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: super.textContainerOrigin.x, y: topInset)
    }

    /// Counts edits, to tell keys that changed the text from keys that only moved the cursor.
    private var edits = 0

    override func didChangeText() {
        super.didChangeText()
        edits += 1
    }

    override func keyDown(with event: NSEvent) {
        let before = edits
        if onViKey?(event) != true { super.keyDown(with: event) }
        if edits != before { onTyped?() }
    }

    // MARK: vi block cursor

    /// A block over the character under the cursor, for vi's command mode. The system insertion
    /// point is hidden meanwhile. A plain layer: no timers, nothing drawn while idle.
    private lazy var block: BlockCursorView = BlockCursorView()
    private var savedInsertionColor: NSColor?

    /// Puts the block over the character at `location` (a text-layout location), or removes it.
    /// `onCharacter` is false on a line break or at the end, where the block is one space wide.
    func showBlock(at location: NSTextLocation?, onCharacter: Bool) {
        guard let location, let layout = textLayoutManager, let content = layout.textContentManager else {
            if block.superview != nil { block.removeFromSuperview() }
            if let savedInsertionColor {
                insertionPointColor = savedInsertionColor
                self.savedInsertionColor = nil
            }
            return
        }
        if savedInsertionColor == nil {
            savedInsertionColor = insertionPointColor
            insertionPointColor = .clear
        }
        var range = NSTextRange(location: location)
        if onCharacter, let next = content.location(location, offsetBy: 1), let whole = NSTextRange(location: location, end: next) {
            range = whole
        }
        var rect: CGRect?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, segment, _, _ in
            rect = rect.map { $0.union(segment) } ?? segment
            return true
        }
        guard var rect else { return }
        if !onCharacter || rect.width < 1 {
            let font = self.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            rect.size.width = max((" " as NSString).size(withAttributes: [.font: font]).width.rounded(.up), 4)
        }
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        block.frame = rect.integral
        if block.superview !== self { addSubview(block) }
    }


    override func paste(_ sender: Any?) {
        let before = edits
        super.paste(sender)
        if edits != before { onTyped?() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        updateInset()
        if widthChanged { onResize?() }
    }

    private func updateInset() {
        let padding = (textContainer?.lineFragmentPadding ?? 0) * 2
        var side = sideInset
        if let maxTextWidth {
            side = max(sideInset, ((frame.width - maxTextWidth - padding) / 2).rounded(.down))
        }
        let height = ((topInset * 2 + bottomOverscroll) / 2).rounded(.up)
        guard textContainerInset.width != side || textContainerInset.height != height else { return }
        textContainerInset = NSSize(width: side, height: height)
    }

    /// ⇧⌘⌫ is Clear. The menu item shows it, but menus store the Delete key as 0x08 while the
    /// key sends 0x7F, so it is caught here by key code before the menu bar is asked.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, event.keyCode == Self.deleteKeyCode, modifiers == [.command, .shift],
           window?.firstResponder === self, let onClear {
            onClear()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // While an input method composes text, its keys are its own.
    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() || onNewline?() != true { super.insertNewline(sender) }
    }

    override func insertTab(_ sender: Any?) {
        if hasMarkedText() || onTab?(false) != true { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if hasMarkedText() || onTab?(true) != true { super.insertBacktab(sender) }
    }

    // The Edit menu switches. Only the menu actions are overridden: AppKit reads the
    // properties themselves constantly while it checks spelling.
    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        report(.continuousSpellChecking)
    }

    override func toggleGrammarChecking(_ sender: Any?) {
        super.toggleGrammarChecking(sender)
        report(.grammarChecking)
    }

    override func toggleAutomaticSpellingCorrection(_ sender: Any?) {
        super.toggleAutomaticSpellingCorrection(sender)
        report(.spellingCorrection)
    }

    override func toggleAutomaticQuoteSubstitution(_ sender: Any?) {
        super.toggleAutomaticQuoteSubstitution(sender)
        report(.quoteSubstitution)
    }

    override func toggleAutomaticDashSubstitution(_ sender: Any?) {
        super.toggleAutomaticDashSubstitution(sender)
        report(.dashSubstitution)
    }

    override func toggleAutomaticTextReplacement(_ sender: Any?) {
        super.toggleAutomaticTextReplacement(sender)
        report(.textReplacement)
    }

    override func toggleSmartInsertDelete(_ sender: Any?) {
        super.toggleSmartInsertDelete(sender)
        report(.smartInsertDelete)
    }

    private func report(_ option: TextOption) {
        onOptionChange?(option, value(of: option))
    }

    func value(of option: TextOption) -> Bool {
        switch option {
        case .continuousSpellChecking: isContinuousSpellCheckingEnabled
        case .grammarChecking: isGrammarCheckingEnabled
        case .spellingCorrection: isAutomaticSpellingCorrectionEnabled
        case .quoteSubstitution: isAutomaticQuoteSubstitutionEnabled
        case .dashSubstitution: isAutomaticDashSubstitutionEnabled
        case .textReplacement: isAutomaticTextReplacementEnabled
        case .smartInsertDelete: smartInsertDeleteEnabled
        }
    }

    func set(_ option: TextOption, _ value: Bool) {
        switch option {
        case .continuousSpellChecking: isContinuousSpellCheckingEnabled = value
        case .grammarChecking: isGrammarCheckingEnabled = value
        case .spellingCorrection: isAutomaticSpellingCorrectionEnabled = value
        case .quoteSubstitution: isAutomaticQuoteSubstitutionEnabled = value
        case .dashSubstitution: isAutomaticDashSubstitutionEnabled = value
        case .textReplacement: isAutomaticTextReplacementEnabled = value
        case .smartInsertDelete: smartInsertDeleteEnabled = value
        }
    }

    /// What a switch is when the owner never touched it: spell checking on, the rest as the
    /// system keyboard settings say.
    static func defaultValue(of option: TextOption) -> Bool {
        switch option {
        case .continuousSpellChecking: true
        case .grammarChecking: false
        case .spellingCorrection: NSSpellChecker.isAutomaticSpellingCorrectionEnabled
        case .quoteSubstitution: NSSpellChecker.isAutomaticQuoteSubstitutionEnabled
        case .dashSubstitution: NSSpellChecker.isAutomaticDashSubstitutionEnabled
        case .textReplacement: NSSpellChecker.isAutomaticTextReplacementEnabled
        case .smartInsertDelete: true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onMoveToWindow?() }
    }
}

/// The vi block cursor: the accent colour, see-through, so the character stays readable.
final class BlockCursorView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.textInsertionPointColor.withAlphaComponent(0.4).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
