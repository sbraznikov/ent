import AppKit

/// A plain `NSTextView` that reports when the owner flips a spelling or substitution switch
/// in the Edit menu, so the choice can be kept between launches.
final class NoteTextView: NSTextView {
    var onOptionChange: ((TextOption, Bool) -> Void)?
    var onMoveToWindow: (() -> Void)?
    var onClear: (() -> Void)?

    static let deleteKeyCode: UInt16 = 51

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

/// Marks web and mail addresses as links. Only the paragraphs that changed are looked at, and
/// only the link attribute is touched, so spelling marks and the font stay as they are.
nonisolated final class LinkHighlighter: NSObject, NSTextStorageDelegate {
    private let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters), let detector else { return }
        let string = textStorage.string
        let range = (string as NSString).paragraphRange(for: editedRange)
        guard range.length > 0 else { return }
        textStorage.removeAttribute(.link, range: range)
        detector.enumerateMatches(in: string, options: [], range: range) { match, _, _ in
            if let match, let url = match.url {
                textStorage.addAttribute(.link, value: url, range: match.range)
            }
        }
    }
}
