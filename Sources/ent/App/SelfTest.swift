#if SELFTEST
import AppKit

/// Checks that drive the running app from inside: real key events, real menu shortcuts, real
/// files. Started by `Scripts/selftest.sh` (Debug) and `Scripts/profile.sh` (an optimised copy),
/// which point the app at a throwaway data folder with ENT_DATA_DIR. Compiled only with the
/// SELFTEST condition, never into Release.
///
///     ent -EntSelfTest <phase> -EntSelfTestReport <path>
@MainActor
final class SelfTest: NSObject {
    private let controller: EntController
    private let phase: String
    private let reportURL: URL
    private var lines: [String] = []
    private var failures = 0

    private static var current: SelfTest?

    static func startIfRequested(controller: EntController) {
        let defaults = UserDefaults.standard
        guard let phase = defaults.string(forKey: "EntSelfTest"),
              let report = defaults.string(forKey: "EntSelfTestReport") else { return }
        let test = SelfTest(controller: controller, phase: phase, reportURL: URL(fileURLWithPath: report))
        // Pauses spin the main run loop, so timers, sheets and undo grouping run as usual.
        current = test
        test.perform(#selector(SelfTest.run), with: nil, afterDelay: 0)
    }

    private init(controller: EntController, phase: String, reportURL: URL) {
        self.controller = controller
        self.phase = phase
        self.reportURL = reportURL
        super.init()
    }

    private var textView: EntTextView { controller.textView! }
    private var window: NSWindow { textView.window! }
    private var text: String { textView.string }

    private func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { failures += 1 }
        let extra = detail()
        lines.append("\(ok ? "PASS" : "FAIL") \(name)\(extra.isEmpty ? "" : " — \(extra)")")
        // Written as it goes, so a phase that ends early still leaves its trail.
        try? lines.joined(separator: "\n").appending("\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }

    private func note(_ line: String) {
        lines.append("INFO \(line)")
    }

    /// Lets the app run for a while: events, timers, sheets, spelling.
    private func wait(_ seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: deadline)
        }
    }

    private func postTick() {
        if let tick = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                         timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(tick, atStart: false)
        }
    }

    private func writeReport() {
        lines.append("DONE phase=\(phase) failures=\(failures)")
        try? lines.joined(separator: "\n").appending("\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }

    // MARK: Driving the app

    private func event(_ characters: String, ignoring: String? = nil, code: UInt16,
                       modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: ignoring ?? characters,
            isARepeat: false, keyCode: code)!
    }

    /// Sends a key press the way NSApplication does: key equivalents to the window and then
    /// the menu bar, everything else to the first responder.
    private func press(_ characters: String, ignoring: String? = nil, code: UInt16,
                       modifiers: NSEvent.ModifierFlags = []) {
        // Let the run loop turn between key presses, as it does with a real keyboard: the undo
        // manager closes its group for each pass by itself.
        wait(0.03)
        let down = event(characters, ignoring: ignoring, code: code, modifiers: modifiers)
        if modifiers.contains(.command) {
            // The system Edit items are enabled only for the active app, and a test launched
            // from a background shell may not become active. Their presence and shortcuts are
            // checked in checkMenus(); here their actions go to the responder chain directly.
            if let action = Self.systemEditActions[Shortcut(key: characters.lowercased(), shift: modifiers.contains(.shift))] {
                _ = window.firstResponder?.tryToPerform(action, with: nil)
                return
            }
            if window.performKeyEquivalent(with: down) || NSApp.mainMenu?.performKeyEquivalent(with: down) == true {
                return
            }
        }
        window.sendEvent(down)
        window.sendEvent(event(characters, ignoring: ignoring, code: code, modifiers: modifiers, type: .keyUp))
    }

    /// Key presses without pauses, to measure typing speed.
    private func typeFast(_ string: String) {
        for character in string {
            window.sendEvent(event(String(character), code: 0))
            }
    }

    private struct Shortcut: Hashable {
        let key: String
        let shift: Bool
    }

    private static let systemEditActions: [Shortcut: Selector] = [
        Shortcut(key: "z", shift: false): Selector(("undo:")),
        Shortcut(key: "z", shift: true): Selector(("redo:")),
        Shortcut(key: "a", shift: false): #selector(NSText.selectAll(_:)),
        Shortcut(key: "v", shift: false): #selector(NSText.paste(_:)),
        Shortcut(key: "c", shift: false): #selector(NSText.copy(_:)),
        Shortcut(key: "x", shift: false): #selector(NSText.cut(_:)),
    ]

    private func type(_ string: String) {
        for character in string {
            let s = String(character)
            press(s, code: s == "\n" ? 36 : 0)
        }
    }

    // MARK: Phases

    @objc func run() {
        wait(1.0)
        // Launched from a background shell, macOS does not hand over focus by itself.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        wait(0.8)
        note("active: \(NSApp.isActive), key window is ours: \(NSApp.keyWindow === window)")
        if phase == "undo" {
            startUndoPhase()
            return
        }
        if phase == "profile" {
            startProfile()
            return
        }
        switch phase {
        case "main": mainPhase()
        case "relaunch": relaunchPhase()
        case "type": typePhase()
        case "broken": brokenPhase()
        case "scroll": scrollPhase()
        case "open": openPhase()
        case "cli": cliPhase()
        case "markdown": markdownPhase()
        default: check("known phase", false, phase)
        }
        writeReport()
        if phase != "type" {
            NSApp.terminate(nil)
        }
    }

    /// Expects buffer.md = "first line\nsecond line" and settings cursor = 5.
    private func mainPhase() {
        note("window is key: \(window.isKeyWindow) (not key when launched from a background shell)")
        check("text has focus at launch", window.firstResponder === textView)
        check("buffer restored", text == "first line\nsecond line", text.debugDescription)
        check("cursor restored", textView.selectedRange() == NSRange(location: 5, length: 0),
              "\(textView.selectedRange())")
        check("title bar hidden", window.titlebarAppearsTransparent || window.styleMask.contains(.fullSizeContentView))

        checkMenus()
        for path in ["Edit > Undo", "Edit > Paste", "Edit > Clear", "File > Save…"] {
            let item = menuItems()[path]
            item?.menu?.update()
            note("\(path) enabled: \(item?.isEnabled ?? false)")
        }
        checkActionMenu()
        checkPrinting()
        checkBookPrinting()
        checkSpelling()

        // Emacs-style keys from the system text bindings.
        textView.setSelectedRange(NSRange(location: 3, length: 0))
        press("\u{05}", ignoring: "e", code: 14, modifiers: .control)  // ⌃E
        check("⌃E goes to end of line", textView.selectedRange().location == 10, "\(textView.selectedRange())")
        press("\u{01}", ignoring: "a", code: 0, modifiers: .control)  // ⌃A
        check("⌃A goes to start of line", textView.selectedRange().location == 0, "\(textView.selectedRange())")
        press("\u{0E}", ignoring: "n", code: 45, modifiers: .control)  // ⌃N
        check("⌃N goes to next line", textView.selectedRange().location == 11, "\(textView.selectedRange())")
        press("\u{0B}", ignoring: "k", code: 40, modifiers: .control)  // ⌃K
        check("⌃K kills to end of line", text == "first line\n", text.debugDescription)
        press("\u{19}", ignoring: "y", code: 16, modifiers: .control)  // ⌃Y
        check("⌃Y yanks it back", text == "first line\nsecond line", text.debugDescription)

        // Typing goes through the real key path.
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        type("\nvisit https://example.com today")
        check("typing works", text.hasSuffix("visit https://example.com today"), text.debugDescription)
        wait(0.2)
        let linkRange = (text as NSString).range(of: "https://example.com")
        let link = textView.textStorage?.attribute(.link, at: linkRange.location + 3, effectiveRange: nil)
        check("web address becomes a link", (link as? URL)?.absoluteString == "https://example.com", "\(String(describing: link))")
        type(" mail me@example.org")
        let mailRange = (text as NSString).range(of: "me@example.org")
        let mail = textView.textStorage?.attribute(.link, at: mailRange.location + 2, effectiveRange: nil)
        check("mail address becomes a link", (mail as? URL)?.scheme == "mailto", "\(String(describing: mail))")
        let plainIndex = (text as NSString).range(of: "visit").location
        check("plain words are not links",
              textView.textStorage?.attribute(.link, at: plainIndex, effectiveRange: nil) == nil)

        // ⌘⌫ keeps its system meaning. The last line is short, so it does not wrap.
        type("\nshort")
        // Moving the cursor with the arrow keys ends a typing run; do the same here.
        textView.breakUndoCoalescing()
        let before = text
        press("\u{7F}", code: 51, modifiers: .command)
        check("⌘⌫ deletes to start of line, not the buffer",
              text == String(before.dropLast(5)), text.debugDescription)

        // Fonts.
        press("2", code: 19, modifiers: .command)
        check("⌘2 → Serif", controller.font == .serif && textView.font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == false
              && textView.font?.fontName.contains("NewYork") == true, "\(String(describing: textView.font))")
        press("3", code: 20, modifiers: .command)
        check("⌘3 → Mono is JetBrains Mono", controller.font == .mono && textView.font?.isFixedPitch == true
              && textView.font?.fontName == EntController.monoFontName, "\(String(describing: textView.font))")
        let fontAtStart = textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check("font applies to the whole buffer", fontAtStart?.isFixedPitch == true)
        press("1", code: 18, modifiers: .command)
        check("⌘1 → System", controller.font == .system)
        press("3", code: 20, modifiers: .command)

        // Font size: ⌘+ ⌘- ⌘0 (keys of a German layout, where + needs no Shift).
        check("default font size", controller.fontSize == EntSettings.defaultFontSize, "\(controller.fontSize)")
        press("+", code: 30, modifiers: .command)
        press("+", code: 30, modifiers: .command)
        check("⌘+ twice → 16 pt", controller.fontSize == 16 && textView.font?.pointSize == 16,
              "\(controller.fontSize) \(String(describing: textView.font))")
        let sizeAtStart = (textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
        check("size applies to the whole buffer", sizeAtStart == 16, "\(String(describing: sizeAtStart))")
        press("-", code: 44, modifiers: .command)
        check("⌘- → 15 pt", controller.fontSize == 15, "\(controller.fontSize)")
        press("0", code: 29, modifiers: .command)
        check("⌘0 → default size", controller.fontSize == EntSettings.defaultFontSize, "\(controller.fontSize)")
        for _ in 0..<30 { controller.smallerFont() }
        check("size stops at the smallest", controller.fontSize == EntSettings.fontSizes.lowerBound, "\(controller.fontSize)")
        controller.resetFontSize()
        press("+", code: 30, modifiers: .command)
        press("+", code: 30, modifiers: .command)

        // Paste drops formatting.
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        let rich = NSAttributedString(string: "BOLD", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.systemPink,
        ])
        pasteboard.clearContents()
        pasteboard.writeObjects([rich])
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        press("v", code: 9, modifiers: .command)
        let boldRange = (text as NSString).range(of: "BOLD")
        let pastedFont = boldRange.location == NSNotFound ? nil
            : textView.textStorage?.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        let pastedColor = boldRange.location == NSNotFound ? nil
            : textView.textStorage?.attribute(.foregroundColor, at: boldRange.location, effectiveRange: nil) as? NSColor
        check("⌘V pastes", boldRange.location != NSNotFound, text.debugDescription)
        check("paste is plain text", pastedFont?.pointSize == 16 && pastedFont?.isFixedPitch == true
              && pastedColor != .systemPink, "\(String(describing: pastedFont)) \(String(describing: pastedColor))")
        pasteboard.clearContents()
        if let saved { pasteboard.setString(saved, forType: .string) }

        // Clear. Undo after Clear is checked in the "undo" phase, where every step returns to
        // the main loop as real key presses do (the undo manager groups per loop pass).
        let full = text
        press("\u{7F}", code: 51, modifiers: [.command, .shift])
        check("⇧⌘⌫ clears without asking", text.isEmpty && window.attachedSheet == nil, text.debugDescription)
        check("Clear leaves focus in the text", window.firstResponder === textView)
        textView.string = full

        // ⌘S opens the save panel with a hash name.
        press("s", code: 1, modifiers: .command)
        wait(1.0)
        let panel = window.attachedSheet as? NSSavePanel
        check("⌘S opens the system save panel", panel != nil, "\(String(describing: window.attachedSheet))")
        if let panel {
            let name = panel.nameFieldStringValue
            check("file name is <date>_<8 hex>.md", name.wholeMatch(of: /\d{4}-\d{2}-\d{2}_[0-9a-f]{8}\.md/) != nil
                  && name.hasPrefix(BufferStore.randomFileName().prefix(11)), name)
            check("Markdown is the default type", panel.allowedContentTypes.first == EntController.markdownType
                  && EntController.markdownType.preferredFilenameExtension == "md",
                  "\(panel.allowedContentTypes)")
            check("other extensions allowed", panel.allowsOtherFileTypes)
            panel.cancel(nil)
            wait(0.6)
            check("Esc/Cancel closes the panel", window.attachedSheet == nil)
            check("focus back in text after the panel", window.firstResponder === textView)
            press("s", code: 1, modifiers: .command)
            wait(1.0)
            if let second = window.attachedSheet as? NSSavePanel {
                check("each ⌘S gets a new hash", second.nameFieldStringValue != name, second.nameFieldStringValue)
                second.cancel(nil)
                wait(0.6)
                // The panel runs out of process and cannot be confirmed from here; the write
                // it triggers is checked on its own.
                let target = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENT_DATA_DIR"]!)
                    .appending(path: "exported.md")
                do {
                    try controller.export(to: target)
                    let written = try Data(contentsOf: target)
                    check("saved file equals the buffer byte for byte", written == Data(text.utf8))
                } catch {
                    check("saved file equals the buffer byte for byte", false, "\(error)")
                }
                check("buffer kept after saving", text == full)
            } else {
                check("second ⌘S opens the panel", false)
            }
        }

        // Turn spell checking off through the Edit menu action; it must persist.
        textView.toggleContinuousSpellChecking(nil)
        check("spelling switch flips", !textView.isContinuousSpellCheckingEnabled)

        // Leave a known state for the relaunch phase.
        press("a", code: 0, modifiers: .command)
        type("Привет Grüße hello 👋")
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        wait(0.6)
    }

    // MARK: Undo, one step per main loop pass

    private var steps: [() -> Void] = []
    private var bigText = ""

    private func startUndoPhase() {
        var full = ""
        steps = [
            { [self] in
                textView.string = "alpha beta"
                textView.setSelectedRange(NSRange(location: 10, length: 0))
                type(" gamma")
                full = text
            },
            { [self] in
                textView.breakUndoCoalescing()  // as the arrow keys do
                press("\u{7F}", code: 51, modifiers: .command)
                check("⌘⌫ deletes the line", text.isEmpty, text.debugDescription)
            },
            { [self] in
                press("z", code: 6, modifiers: .command)
                check("⌘Z undoes ⌘⌫ only", text == full, text.debugDescription)
            },
            { [self] in
                press("\u{7F}", code: 51, modifiers: [.command, .shift])
                check("⇧⌘⌫ clears", text.isEmpty, text.debugDescription)
                check("Clear is one undo step named Clear", textView.undoManager?.undoActionName == "Clear",
                      textView.undoManager?.undoActionName ?? "nil")
            },
            { [self] in
                press("z", code: 6, modifiers: .command)
                check("⌘Z brings the whole text back", text == full, text.debugDescription)
            },
            { [self] in
                press("z", code: 6, modifiers: [.command, .shift])
                check("⇧⌘Z redoes the Clear", text.isEmpty, text.debugDescription)
            },
            { [self] in
                controller.undo()
                check("Undo from the … menu brings it back", text == full, text.debugDescription)
                check("focus stays in the text", window.firstResponder === textView)
            },
            // Undo budget: an Open or Clear replacing more than 10 MB keeps only itself.
            { [self] in
                let big = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENT_DATA_DIR"]!).appending(path: "huge.md")
                try? Data(String(repeating: "Большой текст, big text, großer Text.\n", count: 160_000).utf8).write(to: big)
                try? controller.load(from: big)
                note(String(format: "big file: %.1f MB in memory as UTF-16", Double((text as NSString).length * 2) / 1_048_576))
                check("small Open keeps the history", textView.undoManager?.canUndo == true)
            },
            { [self] in type(" typed") },
            { [self] in
                bigText = text
                press("\u{7F}", code: 51, modifiers: [.command, .shift])
                check("large Clear clears", text.isEmpty)
            },
            { [self] in
                press("z", code: 6, modifiers: .command)
                check("large Clear is still undoable", text == bigText, "\((text as NSString).length) characters")
            },
            { [self] in
                check("history before a large Clear is dropped", textView.undoManager?.canUndo == false)
                press("z", code: 6, modifiers: [.command, .shift])
                check("and Redo still works", text.isEmpty)
            },
        ]
        perform(#selector(nextStep), with: nil, afterDelay: 0.2)
    }

    @objc private func nextStep() {
        guard !steps.isEmpty else {
            writeReport()
            NSApp.terminate(nil)
            return
        }
        steps.removeFirst()()
        // An event for the main loop to process: NSApplication ends the undo group after each
        // event, exactly as after a real key press.
        postTick()
        perform(#selector(nextStep), with: nil, afterDelay: 0.2)
    }

    /// Runs after "main": everything it left must be back.
    private func relaunchPhase() {
        check("text has focus at launch", window.firstResponder === textView)
        check("buffer survived quit", text == "Привет Grüße hello 👋", text.debugDescription)
        check("cursor survived quit", textView.selectedRange().location == 7, "\(textView.selectedRange())")
        check("font survived quit", controller.font == .mono && textView.font?.fontName == EntController.monoFontName)
        check("font size survived quit", controller.fontSize == 16 && textView.font?.pointSize == 16,
              "\(controller.fontSize) \(String(describing: textView.font))")
        check("spelling switch survived quit", !textView.isContinuousSpellCheckingEnabled)
        checkSpellingMarksInBuffer()
    }

    /// Types and then waits to be killed with -9 by the script.
    private func typePhase() {
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        type(" typed before kill")
        note("typed, waiting for kill")
        writeReport()
        wait(60)
    }

    /// Expects an unreadable buffer.md.
    private func brokenPhase() {
        check("starts with an empty buffer", text.isEmpty, text.debugDescription)
        check("tells the owner", window.attachedSheet is NSPanel, "\(String(describing: window.attachedSheet))")
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
    }

    /// Expects buffer.md = "old buffer" and the mono font: opening files and the window size.
    /// Waits up to `seconds` for `condition`, handling events as the app does: Apple Events
    /// (files sent by `open`) arrive only through NSApp's event queue, not the bare run loop.
    private func wait(upTo seconds: Double, for condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= deadline { return false }
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05),
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        return true
    }

    /// The `ent` command. Launched with cli-1.txt as a file to open, over buffer.md = "old buffer".
    /// The script then sends cli-2.txt and a line on standard input, each after a READY line.
    private func cliPhase() {
        let first = "from the command line\n"
        check("file given at launch replaces the restored buffer",
              wait(upTo: 5) { text == first }, text.debugDescription)
        check("cursor at the start after a launch open", textView.selectedRange() == NSRange(location: 0, length: 0),
              "\(textView.selectedRange())")
        check("launch open is one undo step named Open", textView.undoManager?.undoActionName == "Open",
              textView.undoManager?.undoActionName ?? "nil")
        textView.undoManager?.undo()
        check("Undo brings the old buffer back", text == "old buffer", text.debugDescription)
        textView.undoManager?.redo()

        note("READY file")
        writeProgress()
        let second = "second file\n"
        check("ent FILE opens into the running app", wait(upTo: 8) { text == second }, text.debugDescription)

        func copies() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: EntController.commandLineFolder.path)) ?? [])
        }
        let before = copies()
        note("READY stdin")
        writeProgress()
        let piped = "piped Привет 👋\n"
        check("COMMAND | ent opens standard input", wait(upTo: 8) { text == piped }, text.debugDescription)
        wait(0.3)
        let left = copies().subtracting(before)
        check("the standard input copy is deleted once read", left.isEmpty, "\(left)")
    }

    /// List editing with real keys, the Markdown menu by its shortcuts, line operations.
    private func markdownPhase() {
        func reset(_ string: String, caret: Int? = nil) {
            textView.string = string
            textView.setSelectedRange(NSRange(location: caret ?? (string as NSString).length, length: 0))
            textView.undoManager?.removeAllActions()
        }
        func caret() -> Int { textView.selectedRange().location }

        reset("- one")
        press("\r", code: 36)
        check("Return continues a list", text == "- one\n- " && caret() == 8, text.debugDescription)
        type("two")
        press("\r", code: 36)
        press("\r", code: 36)
        check("Return in an empty item ends the list", text == "- one\n- two\n" && caret() == 12, text.debugDescription)
        press("\r", code: 36)
        check("Return after the list is a plain Return", text == "- one\n- two\n\n", text.debugDescription)

        reset("1. [x] done")
        press("\r", code: 36)
        check("Return after a task gives the next number and an empty box", text == "1. [x] done\n2. [ ] ", text.debugDescription)

        reset("```\n- code")
        press("\r", code: 36)
        check("Return in a code block is plain", text == "```\n- code\n", text.debugDescription)

        reset("- one\n- two")
        press("\t", code: 48)
        check("Tab nests a list item", text == "- one\n  - two" && caret() == 13, text.debugDescription)
        press("\u{19}", code: 48, modifiers: .shift)
        check("⇧Tab takes it back out", text == "- one\n- two", text.debugDescription)
        reset("plain")
        press("\t", code: 48)
        check("Tab outside a list types a tab", text == "plain\t", text.debugDescription)

        reset("- [ ] buy milk", caret: 8)
        press("t", code: 17, modifiers: .command)
        check("⌘T ticks the task", text == "- [x] buy milk" && caret() == 8, text.debugDescription)
        check("Toggle Task is one undo step", textView.undoManager?.undoActionName == "Toggle Task",
              textView.undoManager?.undoActionName ?? "nil")
        press("t", code: 17, modifiers: .command)
        check("⌘T opens it again", text == "- [ ] buy milk", text.debugDescription)

        reset("a word here")
        textView.setSelectedRange(NSRange(location: 2, length: 4))
        press("b", code: 11, modifiers: .command)
        check("⌘B wraps the selection in **", text == "a **word** here" && textView.selectedRange() == NSRange(location: 4, length: 4),
              text.debugDescription)
        press("b", code: 11, modifiers: .command)
        check("⌘B again unwraps it", text == "a word here", text.debugDescription)
        // Synthesised ⇧⌘ keys do not reach a menu item the way real ones do (see checkColoring);
        // the shortcut is checked in checkMenus, the item is used here.
        if let item = menuItems()["Markdown > Code"], let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
        check("Markdown > Code wraps it in backticks", text == "a `word` here", text.debugDescription)
        textView.undoManager?.undo()
        check("Undo takes the backticks away", text == "a word here", text.debugDescription)
        NSPasteboard.general.clearContents()
        textView.setSelectedRange(NSRange(location: 2, length: 4))
        press("k", code: 40, modifiers: .command)
        check("⌘K makes a link with the cursor in the parentheses", text == "a [word]() here" && caret() == 9, text.debugDescription)

        reset("b\nc\na\nb", caret: 0)
        press("s", code: 1, modifiers: [.command, .option])
        check("⌥⌘S sorts the buffer", text == "a\nb\nb\nc", text.debugDescription)
        press("u", code: 32, modifiers: [.command, .option])
        check("⌥⌘U removes duplicate lines", text == "a\nb\nc", text.debugDescription)
        reset("x   y  \nz ")
        press("t", code: 17, modifiers: [.command, .option])
        check("⌥⌘T trims whitespace", text == "x y\nz", text.debugDescription)

        // A block larger than the sync limit is sorted in the background.
        let count = 40_000
        let lines = (0..<count).map { "line \(($0 * 7919) % count)" }
        let big = lines.joined(separator: "\n")
        reset(big, caret: 0)
        let start = Date()
        press("s", code: 1, modifiers: [.command, .option])
        let returned = Date().timeIntervalSince(start)
        let sorted = (0..<count).map { "line \($0)" }.joined(separator: "\n")
        check("a large sort runs in the background", wait(upTo: 10) { text == sorted }, "\(text.prefix(40))")
        note("sort of \(count) lines: menu returned after \(Int(returned * 1000)) ms (incl. 30 ms key pause), done after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        check("the main thread is not held by a large sort", returned < 0.1, "\(returned) s")
        textView.undoManager?.undo()
        check("Undo brings the order back", text == big)
        checkCursorCentering()
        checkViMode()
    }

    /// vi mode with real key events: Esc, motions, operators, a Russian layout, visual mode,
    /// the clipboard and undo.
    private func checkViMode() {
        textView.string = ""
        textView.undoManager?.removeAllActions()
        if let item = menuItems()["Edit > vi Mode"], let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
        check("Edit > vi Mode turns vi on, typing as usual", controller.viMode && controller.viState == .insert)
        // In the app each key is one pass of the main loop, and the undo manager groups by pass.
        // Keys sent from here share one pass, so the test makes one group per key itself.
        let manager = textView.undoManager!
        if manager.groupingLevel > 0 { manager.endUndoGrouping() }
        manager.groupsByEvent = false
        defer { manager.groupsByEvent = true }
        func pass(_ send: () -> Void) {
            manager.beginUndoGrouping()
            send()
            manager.endUndoGrouping()
        }
        func keys(_ string: String) {
            for character in string { pass { type(String(character)) } }
        }
        func esc() { pass { press("\u{1B}", code: 53) } }
        func blockShown() -> Bool { textView.subviews.contains { $0 is BlockCursorView } }
        keys("one two three")
        check("insert mode types text", text == "one two three", text.debugDescription)
        check("no block cursor while typing", !blockShown())
        esc()
        check("Esc goes to command mode, one character left",
              controller.viState == .normal && textView.selectedRange() == NSRange(location: 12, length: 0),
              "\(controller.viState) \(textView.selectedRange())")
        check("command mode shows a block cursor", blockShown() && textView.insertionPointColor == .clear)
        keys("0dw")
        check("0dw deletes the first word", text == "two three", text.debugDescription)
        check("command keys type nothing", !text.contains("0") && !text.contains("d"))
        pass { press("в", code: 13) }  // the W key on a Russian layout
        check("keys on another layout act as the US letter", textView.selectedRange().location == 4, "\(textView.selectedRange())")
        keys("x")
        check("x deletes under the cursor", text == "two hree", text.debugDescription)
        type("u")  // outside a group, as at the start of a pass
        check("u undoes", text == "two three", text.debugDescription)
        press("\u{12}", ignoring: "r", code: 15, modifiers: .control)
        check("⌃R redoes", text == "two hree", text.debugDescription)
        keys("yy")
        check("yy copies the line to the clipboard", NSPasteboard.general.string(forType: .string) == "two hree\n")
        keys("p")
        check("p puts the line below", text == "two hree\ntwo hree" && textView.selectedRange().location == 9, text.debugDescription)
        keys("ggveld")
        check("visual mode deletes the selection", text == "hree\ntwo hree" && controller.viState == .normal, text.debugDescription)
        keys("A!")
        check("A appends in insert mode", text == "hree!\ntwo hree" && controller.viState == .insert, text.debugDescription)
        esc()
        keys("j.")
        check(". repeats the change with its text", text == "hree!\ntwo hree!", text.debugDescription)
        keys("q")
        check("an unknown key types nothing", text == "hree!\ntwo hree!")
        // The cursor never rests after the last character of a line in command mode.
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        check("the cursor moves onto the last character", textView.selectedRange().location == 4, "\(textView.selectedRange())")

        if let item = menuItems()["Edit > vi Mode"], let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
        check("vi off again: no block, keys type", !controller.viMode && !blockShown() && textView.insertionPointColor != .clear)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        keys("x")
        check("with vi off x types x", text.hasPrefix("xhree!"), text.debugDescription)
    }

    /// Typing near the bottom edge brings the cursor line to the middle; moving does not.
    private func checkCursorCentering() {
        textView.string = (0..<300).map { "line \($0)" }.joined(separator: "\n")
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.undoManager?.removeAllActions()
        let scrollView = textView.enclosingScrollView!
        let clip = scrollView.contentView
        wait(0.1)
        check("half a window of space below the last line",
              abs(textView.textContainerInset.height * 2 - EntController.textInset.height * 2 - (clip.bounds.height / 2).rounded()) <= 1
              && textView.textContainerOrigin.y == EntController.textInset.height,
              "inset \(textView.textContainerInset), clip \(clip.bounds.height)")
        // Puts the cursor at the start of line `line` and that line on the last row of the window.
        func cursorAtBottom(line: Int) -> CGRect? {
            let location = (text as NSString).range(of: "line \(line)\n").location
            textView.setSelectedRange(NSRange(location: location, length: 0))
            textView.textLayoutManager?.ensureLayout(for: textView.textLayoutManager!.documentRange)
            guard let caret = controller.cursorRect() else { return nil }
            clip.scroll(to: NSPoint(x: 0, y: caret.maxY - clip.bounds.height + 1))
            scrollView.reflectScrolledClipView(clip)
            wait(0.05)
            return controller.cursorRect()
        }
        func middleOffset() -> CGFloat {
            guard let caret = controller.cursorRect() else { return .infinity }
            let top = clip.bounds.minY + EntController.topInset
            return abs(caret.midY - (top + (clip.bounds.maxY - top) / 2))
        }

        guard let before = cursorAtBottom(line: 200) else { return check("cursor rect", false) }
        let scrolledBefore = clip.bounds.minY
        type("x")
        check("typing at the bottom edge brings the cursor line to the middle", middleOffset() <= before.height,
              "off by \(middleOffset()), line \(before.height)")
        let centred = clip.bounds.minY
        check("the text moved, not the cursor", centred > scrolledBefore + before.height * 3, "\(scrolledBefore) → \(centred)")
        type("\n")
        check("typing in the middle does not scroll", clip.bounds.minY == centred, "\(centred) → \(clip.bounds.minY)")

        _ = cursorAtBottom(line: 100)
        let still = clip.bounds.minY
        press(String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), code: 126)
        press(String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), code: 125)
        check("arrow keys do not centre", abs(clip.bounds.minY - still) < before.height * 2 && middleOffset() > before.height * 3,
              "\(still) → \(clip.bounds.minY)")

        // At the very end there is room to bring the last line to the middle.
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: length, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        wait(0.05)
        type("\nend")
        check("the last line can come to the middle", middleOffset() <= before.height, "off by \(middleOffset())")
        check("the space below is not text", text.hasSuffix("line 299\nend"))
    }

    private func writeProgress() {
        try? lines.joined(separator: "\n").appending("\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }

    private func openPhase() {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENT_DATA_DIR"]!)

        // ⌘O shows the system open panel; Cancel leaves everything as it was.
        press("o", code: 31, modifiers: .command)
        wait(1.0)
        let panel = window.attachedSheet as? NSOpenPanel
        check("⌘O opens the system open panel", panel != nil, "\(String(describing: window.attachedSheet))")
        if let panel {
            check("one file at a time, no folders", !panel.allowsMultipleSelection && !panel.canChooseDirectories)
            panel.cancel(nil)
            wait(0.6)
            check("Cancel keeps the buffer", text == "old buffer" && window.attachedSheet == nil, text.debugDescription)
            check("focus back in text after the open panel", window.firstResponder === textView)
        }

        // The panel runs out of process; what it triggers is checked directly.
        let file = folder.appending(path: "note.txt")
        let content = "# Заметка\nGrüße, hello 👋\nhttps://example.com\n"
        try? Data(content.utf8).write(to: file)
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        do {
            try controller.load(from: file)
            check("opened file replaces the buffer", text == content, text.debugDescription)
        } catch {
            check("opened file replaces the buffer", false, "\(error)")
        }
        check("cursor at the start after opening", textView.selectedRange() == NSRange(location: 0, length: 0),
              "\(textView.selectedRange())")
        check("opening is one undo step named Open", textView.undoManager?.undoActionName == "Open",
              textView.undoManager?.undoActionName ?? "nil")
        check("opened text gets the buffer font", (textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil)
              as? NSFont)?.familyName == "JetBrains Mono")
        wait(0.2)
        let linkAt = (text as NSString).range(of: "example").location
        check("links in the opened file work", textView.textStorage?.attribute(.link, at: linkAt, effectiveRange: nil) != nil)

        let binary = folder.appending(path: "binary.bin")
        try? Data([0xC3, 0x28, 0x00, 0xFF]).write(to: binary)
        let before = text
        check("binary file is refused", (try? controller.load(from: binary)) == nil)
        check("buffer untouched after a refused file", text == before)

        measureUndoMemory(folder: folder)
        checkColoring()

        // Window → Default Window Size: 90 columns × 40 lines of JetBrains Mono.
        controller.resizeWindowToDefault()
        wait(0.4)
        let expected = controller.defaultWindowSize
        check("window gets the default size", abs(window.frame.width - expected.width) < 1
              && abs(window.frame.height - expected.height) < 1, "\(window.frame.size) vs \(expected)")
        let zeros = String(repeating: "0", count: 90)
        textView.string = zeros + "\n" + zeros + "0\n" + (3...45).map { "line \($0)" }.joined(separator: "\n")
        let layout = textView.textLayoutManager!
        layout.ensureLayout(for: layout.documentRange)
        var fragments: [CGRect] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            fragments.append(fragment.layoutFragmentFrame)
            return true
        }
        let lines0 = layout.textLayoutFragment(for: layout.documentRange.location)?.textLineFragments.count ?? 0
        let lines1 = fragments.count > 1
            ? layout.textLayoutFragment(for: CGPoint(x: 1, y: fragments[1].midY))?.textLineFragments.count ?? 0 : 0
        check("90 columns fit on one line", lines0 == 1, "\(lines0) lines")
        check("91 columns wrap", lines1 == 2, "\(lines1) lines")
        controller.focus()
        textView.scroll(NSPoint(x: 0, y: 0))
        let visible = textView.enclosingScrollView!.contentView.bounds.height - EntController.topInset
            - EntController.textInset.height
        // Line 40 of the text is the 39th fragment: the first one holds two lines.
        let fullyVisible = fragments.filter { $0.maxY <= visible + 0.5 }.count + 1
        check("40 lines are visible", fullyVisible >= 40 && fullyVisible <= 41, "\(fullyVisible) lines, height \(visible)")
        textView.string = ""

        // Full screen: the text keeps to a centred column 81 columns wide.
        textView.string = String(repeating: "word ", count: 400)
        window.toggleFullScreen(nil)
        wait(2.5)
        let fullScreen = window.styleMask.contains(.fullScreen)
        note("full screen entered: \(fullScreen), window \(window.frame.size)")
        if !fullScreen {
            // Not active (launched from a background shell): check the layout part on its own.
            textView.maxTextWidth = controller.fullScreenTextWidth
            textView.setFrameSize(NSSize(width: 1600, height: textView.frame.height))
        }
        let column = textView.textContainer!.size.width - 2 * textView.textContainer!.lineFragmentPadding
        let left = textView.textContainerInset.width
        let right = textView.frame.width - left - textView.textContainer!.size.width
        check("full screen text column is 81 columns", abs(column - controller.fullScreenTextWidth) <= 1, "\(column)")
        let zeros81 = String(repeating: "0", count: 81)
        textView.string = zeros81 + "\n" + zeros81 + "0"
        let columnLayout = textView.textLayoutManager!
        columnLayout.ensureLayout(for: columnLayout.documentRange)
        var columnLines: [Int] = []
        columnLayout.enumerateTextLayoutFragments(from: columnLayout.documentRange.location, options: [.ensuresLayout]) {
            columnLines.append($0.textLineFragments.count)
            return true
        }
        check("81 columns fit, 82 wrap", columnLines == [1, 2], "\(columnLines)")
        check("full screen column is centred", abs(left - right) <= 1, "left \(left), right \(right)")
        if fullScreen {
            window.toggleFullScreen(nil)
            wait(2.5)
        } else {
            textView.maxTextWidth = nil
        }
        controller.updateTextColumn()
        check("window mode uses the full width again", textView.textContainerInset.width == EntController.textInset.width,
              "\(textView.textContainerInset)")
        textView.string = ""
    }

    /// Memory kept by the undo history when large files are opened and cleared again and again.
    /// Reported, not judged: it shows what an undo budget would have to deal with.
    private func measureUndoMemory(folder: URL) {
        let file = folder.appending(path: "big.md")
        let line = "Строка с текстом, Grüße, and some English words to fill it up.\n"
        try? Data(String(repeating: line, count: 100_000).utf8).write(to: file)  // 7.4 MB, 12 MB in memory
        // Saving a large buffer: the main thread only hands over a snapshot.
        try? controller.load(from: file)
        let started = Date()
        controller.flush()
        let mainThread = Date().timeIntervalSince(started)
        check("saving 7.4 MB takes the main thread under 20 ms", mainThread < 0.02, String(format: "%.1f ms", mainThread * 1000))
        controller.flush(waitForDisk: true)
        let saved = (try? Data(contentsOf: folder.appending(path: "buffer.md"))) ?? Data()
        check("the background write is complete after waiting", saved == Data(text.utf8), "\(saved.count) bytes")

        // Live heap bytes show what the history keeps; the footprint keeps freed pages too.
        // Each step in its own autorelease pool, as the event loop would drain it.
        func rounds() -> Double {
            autoreleasepool {
                textView.undoManager?.removeAllActions()
                textView.string = ""
            }
            wait(0.3)
            let before = Self.heapMB()
            for _ in 0..<5 {
                autoreleasepool { try? controller.load(from: file) }
                autoreleasepool { controller.clear() }
                postTick()
                autoreleasepool { wait(0.1) }
            }
            controller.highlighterFinish()
            wait(0.3)
            return Self.heapMB() - before
        }
        EntController.undoBudget = false
        let without = rounds()
        EntController.undoBudget = true
        let with = rounds()
        note(String(format: "undo memory, 5 × (Open 7.4 MB + Clear), live heap kept: +%.0f MB without the budget, +%.0f MB with it",
                    without, with))
        check("undo budget keeps one large text, not five", with < 25 && with < without / 2,
              String(format: "+%.0f MB vs +%.0f MB", with, without))
        textView.undoManager?.removeAllActions()
        textView.string = ""
        wait(0.3)
        note(String(format: "live heap after clearing the history: %.0f MB", Self.heapMB()))
    }

    static func heapMB() -> Double {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Double(stats.size_in_use) / 1_048_576
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Basic Markdown colouring, with system colours only.
    private func checkColoring() {
        let sample = [
            "# Heading", "Buy **milk** and *bread* and _rye_.", "- [x] done item", "- [ ] open `code` item",
            "1. first", "> quoted", "```sh", "**not bold** in a block", "```", "after the block",
        ].joined(separator: "\n")
        textView.string = sample
        func attribute(_ key: NSAttributedString.Key, _ needle: String, offset: Int = 0) -> Any? {
            let range = (text as NSString).range(of: needle)
            guard range.location != NSNotFound else { return nil }
            return textView.textStorage?.attribute(key, at: range.location + offset, effectiveRange: nil)
        }
        func font(_ needle: String, offset: Int = 0) -> NSFont? { attribute(.font, needle, offset: offset) as? NSFont }
        func color(_ needle: String, offset: Int = 0) -> NSColor? { attribute(.foregroundColor, needle, offset: offset) as? NSColor }
        func traits(_ needle: String, offset: Int = 0) -> NSFontDescriptor.SymbolicTraits {
            font(needle, offset: offset)?.fontDescriptor.symbolicTraits ?? []
        }

        check("heading is bold", traits("Heading").contains(.bold), "\(String(describing: font("Heading")))")
        check("# marker is faint", color("# Heading") == .tertiaryLabelColor)
        check("**bold** is bold", traits("milk").contains(.bold) && color("**milk") == .tertiaryLabelColor)
        check("*italic* is italic", traits("bread").contains(.italic), "\(String(describing: font("bread")))")
        check("_italic_ is italic", traits("rye").contains(.italic))
        check("plain text stays plain", traits("Buy").isDisjoint(with: [.bold, .italic]) && color("Buy") == .labelColor)
        check("list marker in accent colour", color("- [x]") == .controlAccentColor && color("1. first") == .controlAccentColor)
        check("done task struck through", attribute(.strikethroughStyle, "done item") != nil && color("done item") == .secondaryLabelColor)
        check("open task not struck through", attribute(.strikethroughStyle, "open") == nil)
        check("inline code is mono and pink", color("`code`", offset: 1) == .systemPink
              && font("`code`", offset: 1)?.isFixedPitch == true)
        check("quote is grey", color("quoted") == .secondaryLabelColor)
        check("code block is mono and grey, no Markdown inside", color("not bold") == .secondaryLabelColor
              && !traits("not bold").contains(.bold))
        check("text after the block is normal", color("after the block") == .labelColor)

        // Opening a fence at the top turns the following lines into code, closing it turns them back.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("```\n", replacementRange: NSRange(location: 0, length: 0))
        check("new fence recolours the lines below", color("Heading") == .secondaryLabelColor
              && color("not bold") == .labelColor && color("after the block") == .secondaryLabelColor,
              "\(String(describing: color("Heading"))) \(String(describing: color("not bold")))")
        textView.setSelectedRange(NSRange(location: 0, length: 4))
        textView.insertText("", replacementRange: NSRange(location: 0, length: 4))
        check("removed fence restores them", color("# Heading") == .tertiaryLabelColor && color("not bold") == .secondaryLabelColor)

        // Typing keeps the colouring up to date.
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        type("\nsome **new**")
        wait(0.1)
        check("typed **bold** is bold", traits("new").contains(.bold))

        // A synthesized ⇧⌘H is taken by ⌘H (Hide); the shortcut itself is checked in checkMenus().
        func toggleColoring() {
            guard let item = menuItems()["Format > Syntax Coloring"], let menu = item.menu else { return }
            menu.performActionForItem(at: menu.index(of: item))
            wait(0.2)
        }
        toggleColoring()
        check("Syntax Coloring turns colouring off", !controller.syntaxColoring && color("quoted") == .labelColor
              && !traits("Heading").contains(.bold), "\(controller.syntaxColoring)")
        toggleColoring()
        check("Syntax Coloring turns it back on", controller.syntaxColoring && traits("Heading").contains(.bold))
    }

    /// Expects a 5000-line buffer and a scroll anchor at the start of line 2500.
    private func scrollPhase() {
        let layout = textView.textLayoutManager!
        let content = layout.textContentManager!
        let clip = textView.enclosingScrollView!.contentView
        func firstVisibleLine() -> String {
            // 1 pt below the edge: exactly at it, the fragment above counts too.
            let top = clip.bounds.minY + EntController.topInset - textView.textContainerOrigin.y + 1
            guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(top, 0))) else { return "none" }
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let line = (text as NSString).paragraphRange(for: NSRange(location: start, length: 0))
            return (text as NSString).substring(with: line).trimmingCharacters(in: .newlines)
        }
        let visible = firstVisibleLine()
        check("scroll anchor restored: line 2500 at the top", visible.hasPrefix("line 2500 "), visible)
        // Far from both the cursor (line 2) and the viewport (line 2500): not laid out yet.
        let middle = (text as NSString).range(of: "line 1200 ").location
        if let location = content.location(content.documentRange.location, offsetBy: middle) {
            var state = -1
            layout.enumerateTextLayoutFragments(from: location, options: []) { fragment in
                state = Int(fragment.state.rawValue)
                return false
            }
            check("restoring the scroll does not lay out the whole buffer", state != Int(NSTextLayoutFragment.State.layoutAvailable.rawValue),
                  "state of line 1200: \(state)")
        }
        check("cursor restored in long buffer", textView.selectedRange().location == 100, "\(textView.selectedRange())")

        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        let start = Date()
        typeFast("typing at the end of a long buffer")
        let perKey = Date().timeIntervalSince(start) / 34
        check("typing at the end stays fast", perKey < 0.02, String(format: "%.1f ms per key", perKey * 1000))
        let screenRect = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        let caret = textView.convert(window.convertFromScreen(screenRect), from: nil)
        check("cursor scrolled into view", textView.visibleRect.insetBy(dx: -1, dy: -1).intersects(caret.insetBy(dx: 0, dy: -1)),
              "caret \(caret), visible \(textView.visibleRect)")

        // A line of unmatched backticks stalled the old highlighter for seconds.
        let end = (text as NSString).length
        let pathological = "\nx" + String(repeating: "`", count: 20_000)
        let started = Date()
        textView.insertText(pathological, replacementRange: NSRange(location: end, length: 0))
        typeFast("`")
        let took = Date().timeIntervalSince(started)
        check("20 000 unmatched backticks stay fast", took < 0.5, String(format: "%.0f ms", took * 1000))
        textView.insertText("\nend", replacementRange: NSRange(location: (text as NSString).length, length: 0))
        wait(0.6)
    }

    // MARK: Profile (Scripts/profile.sh, optimised build)

    /// Expects a large Markdown buffer (200 000 lines). Measures what one action costs: typing
    /// latency, launch, memory over Open → Clear → Undo, CPU idle and while scrolling, autosave.
    private func startProfile() {
        // Launch: from the process start to the first moment the window takes typing.
        if let ready = EntController.firstInteractiveAt {
            note(String(format: "launch to first input with %d lines: %.0f ms", text.components(separatedBy: "\n").count,
                        ready.timeIntervalSince(Self.processStart) * 1000))
        }
        let queuedAtStart = controller.hasQueuedHighlighting
        let started = Date()
        while controller.hasQueuedHighlighting, Date().timeIntervalSince(started) < 120 { wait(0.05) }
        note(String(format: "highlighting of the whole buffer finished in the background after %.1f s (queued at first input: %@)",
                    Date().timeIntervalSince(Self.processStart), queuedAtStart ? "yes" : "no"))
        note(String(format: "memory after launch and highlighting: footprint %.0f MB, peak %.0f MB, live heap %.0f MB",
                    Self.footprintMB(), Self.peakFootprintMB(), Self.heapMB()))

        let big = text
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENT_DATA_DIR"]!)
        let bigFile = folder.appending(path: "big-copy.md")
        try? Data(big.utf8).write(to: bigFile)

        // Typing latency: key down to drawn, per key.
        latency("end of 200 000 lines", at: (text as NSString).length, typing: "hello world ")
        note(String(format: "live heap after typing at the end: %.0f MB", Self.heapMB()))
        latency("middle of 200 000 lines", at: (text as NSString).length / 2, typing: "hello world ")
        note(String(format: "live heap after typing in the middle: %.0f MB", Self.heapMB()))
        let longLine = "\n" + String(repeating: "a long paragraph with **bold** and `code` ", count: 250) + "\n"
        textView.insertText(longLine, replacementRange: NSRange(location: (text as NSString).length, length: 0))
        latency("inside a 10 000-character paragraph", at: (text as NSString).length - 2_000, typing: "hello world ")
        latency("Markdown-heavy typing", at: (text as NSString).length, typing: "**b** `c` *i* _u_ ")
        note(String(format: "memory after the typing tests: footprint %.0f MB, live heap %.0f MB", Self.footprintMB(), Self.heapMB()))

        // Autosave: what the main thread pays per save of the large buffer.
        var pauses: [Double] = []
        var nextKey: [Double] = []
        var plainKey: [Double] = []
        var allocated: [Double] = []
        for _ in 0..<20 {
            autoreleasepool {
                type("x")
                let heapBefore = Self.heapMB()
                let start = Date()
                controller.flush()
                pauses.append(Date().timeIntervalSince(start))
                allocated.append(Self.heapMB() - heapBefore)
                // The next keystroke, while the writer is still writing.
                let key = Date()
                window.sendEvent(event("y", code: 0))
                nextKey.append(Date().timeIntervalSince(key))
            }
            wait(0.3)
            // The same keystroke with no save around it, for comparison.
            autoreleasepool {
                let key = Date()
                window.sendEvent(event("z", code: 0))
                plainKey.append(Date().timeIntervalSince(key))
            }
            wait(0.05)
        }
        controller.flush(waitForDisk: true)
        note(String(format: "autosave of %.1f MB, main thread: p50 %.2f ms, max %.2f ms, snapshot %.0f MB; keystroke right after: p50 %.2f ms, without a save: p50 %.2f ms",
                    Double(big.utf8.count) / 1_048_576, percentile(pauses, 0.5) * 1000, (pauses.max() ?? 0) * 1000,
                    percentile(allocated, 0.5), percentile(nextKey, 0.5) * 1000, percentile(plainKey, 0.5) * 1000))
        note(String(format: "memory after the autosave tests: footprint %.0f MB, live heap %.0f MB", Self.footprintMB(), Self.heapMB()))

        note(String(format: "memory after typing: footprint %.0f MB, peak %.0f MB", Self.footprintMB(), Self.peakFootprintMB()))

        // CPU idle and while scrolling.
        wait(1)
        let idle = cpuPercent { wait(3) }
        note(String(format: "CPU at rest: %.1f %%", idle))
        textView.insertText("\n- ", replacementRange: NSRange(location: (text as NSString).length, length: 0))
        latency("list typing with Return continuing it", at: (text as NSString).length, typing: "item\r")
        let clip = textView.enclosingScrollView!.contentView
        func scroll(_ name: String, from top: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: top))
            textView.enclosingScrollView!.reflectScrolledClipView(clip)
            wait(0.5)
            var frames: [Double] = []
            let scrolling = cpuPercent {
                let end = Date().addingTimeInterval(3)
                var y = clip.bounds.minY
                while Date() < end {
                    let start = Date()
                    y += 40
                    clip.scroll(to: NSPoint(x: 0, y: y))
                    textView.enclosingScrollView!.reflectScrolledClipView(clip)
                    window.displayIfNeeded()
                    frames.append(Date().timeIntervalSince(start))
                    wait(0.016)
                }
            }
            let slow = frames.enumerated().filter { $0.element > 0.05 }.map { String(format: "#%d %.0f ms", $0.offset, $0.element * 1000) }
            note(String(format: "scrolling, %@: CPU %.0f %%, frame p50 %.1f ms, p99 %.1f ms, max %.1f ms; slow frames: %@",
                        name, scrolling, percentile(frames, 0.5) * 1000, percentile(frames, 0.99) * 1000,
                        (frames.max() ?? 0) * 1000, slow.prefix(8).joined(separator: ", ")))
        }
        scroll("spelling on, from the top", from: -EntController.topInset)
        scroll("spelling on, same text again", from: -EntController.topInset)
        textView.isContinuousSpellCheckingEnabled = false
        scroll("spelling off, further down", from: 200_000)
        textView.isContinuousSpellCheckingEnabled = true
        note(String(format: "memory after scrolling: footprint %.0f MB, peak %.0f MB", Self.footprintMB(), Self.peakFootprintMB()))

        // Line operations on the whole buffer: worked out in the background; the main thread
        // pays for putting the result in.
        for (operation, name) in [(MarkdownEditing.LineOperation.trimWhitespace, "trim whitespace"), (.sort, "sort")] {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            let start = Date()
            controller.run(operation, named: name)
            let returned = Date().timeIntervalSince(start)
            let done = wait(upTo: 60) { !controller.isLineOperationRunning }
            note(String(format: "%@ of the whole buffer: done %@ after %.0f ms; main thread: %.1f ms to start, %.0f ms to put in (%d characters changed)",
                        name, done ? "yes" : "no", Date().timeIntervalSince(start) * 1000, returned * 1000,
                        EntController.lastLineOperationApply * 1000, EntController.lastLineOperationLength))
            controller.undo()
            wait(0.2)
        }

        // Print: laid out in the background, then the panel opens. A long note (the first print
        // pays for starting the system print panel), then everything.
        for (name, length) in [("100 000 characters", 100_000), ("100 000 characters again", 100_000), ("the whole buffer", 0)] {
            textView.setSelectedRange(NSRange(location: 0, length: length))
            let heapBefore = Self.heapMB()
            let start = Date()
            controller.printBuffer()
            let returned = Date().timeIntervalSince(start)
            var maxGap: TimeInterval = 0
            var last = Date()
            let shown = wait(upTo: 120) {
                let now = Date()
                maxGap = max(maxGap, now.timeIntervalSince(last))
                last = now
                return window.attachedSheet != nil
            }
            let ready = Date().timeIntervalSince(start)
            let view = controller.printing?.view as? PrintView
            let info = controller.printing?.printInfo
            let pageHeight = info.map { $0.paperSize.height - $0.topMargin - $0.bottomMargin } ?? 1
            let heapOpen = Self.heapMB()
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
                _ = wait(upTo: 10) { window.attachedSheet == nil && controller.printing == nil }
            }
            wait(0.5)
            note(String(format: "print of %@ (about %.0f pages): panel %@ after %.0f ms, layout %.0f ms in the background; main thread: %.1f ms to start, %.0f ms to open the panel; live heap %.0f → %.0f MB with the panel open → %.0f MB after",
                        name, (view?.frame.height ?? 0) / pageHeight, shown ? "open" : "NOT open", ready * 1000,
                        PrintLayout.lastLayoutTime * 1000, returned * 1000,
                        EntController.lastPrintPanelMain * 1000, heapBefore, heapOpen, Self.heapMB()))
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))

        // Memory over Open → Clear → Undo with a 9 MB file, each step in its own pass of the loop.
        var heap: [String] = []
        var mainThread: [String] = []
        let peakBefore = Self.peakFootprintMB()
        steps = [
            { [self] in autoreleasepool { textView.undoManager?.removeAllActions(); textView.string = "" } },
            { heap.append(String(format: "empty %.0f", Self.heapMB())) },
            { [self] in autoreleasepool { let t = Date(); try? controller.load(from: bigFile); mainThread.append(String(format: "Open %.0f", Date().timeIntervalSince(t) * 1000)) } },
            { heap.append(String(format: "Open %.0f", Self.heapMB())) },
            { [self] in autoreleasepool { let t = Date(); controller.clear(); mainThread.append(String(format: "Clear %.0f", Date().timeIntervalSince(t) * 1000)) } },
            { heap.append(String(format: "Clear %.0f", Self.heapMB())) },
            { [self] in autoreleasepool { let t = Date(); controller.undo(); mainThread.append(String(format: "Undo %.0f", Date().timeIntervalSince(t) * 1000)) } },
            { [self] in
                heap.append(String(format: "Undo %.0f", Self.heapMB()))
                note("Open → Clear → Undo of 9 MB, live heap in MB: " + heap.joined(separator: ", ")
                     + String(format: "; peak footprint %.0f MB (before %.0f MB)", Self.peakFootprintMB(), peakBefore)
                     + "; main thread in ms: " + mainThread.joined(separator: ", "))
                check("Undo brings the 9 MB text back", text == big)
                textView.string = ""
                controller.flush(waitForDisk: true)
            },
        ]
        perform(#selector(nextStep), with: nil, afterDelay: 0.2)
    }

    /// Key down to drawn, for each character of `typing` at `location`, repeated to 300 keys.
    private func latency(_ name: String, at location: Int, typing: String) {
        textView.setSelectedRange(NSRange(location: location, length: 0))
        wait(0.3)
        var times: [Double] = []
        let keys = Array(String(repeating: typing, count: 300 / typing.count + 1)).prefix(300)
        for character in keys {
            // One autorelease pool per key, as the event loop drains one per event.
            autoreleasepool {
                let s = String(character)
                let start = Date()
                window.sendEvent(event(s, code: 0))
                window.sendEvent(event(s, code: 0, type: .keyUp))
                window.displayIfNeeded()
                times.append(Date().timeIntervalSince(start))
                // Let timers, spelling and queued highlighting run between keys, as between real keys.
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
            }
        }
        note(String(format: "typing latency, %@: p50 %.2f ms, p95 %.2f ms, p99 %.2f ms, max %.2f ms",
                    name, percentile(times, 0.5) * 1000, percentile(times, 0.95) * 1000,
                    percentile(times, 0.99) * 1000, (times.max() ?? 0) * 1000))
    }

    private func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(Int((Double(sorted.count - 1) * p).rounded()), sorted.count - 1)]
    }

    /// CPU time of the process over the wall time of `body`, in percent of one core.
    private func cpuPercent(_ body: () -> Void) -> Double {
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        let start = Date(), cpuStart = cpu()
        body()
        return (cpu() - cpuStart) / Date().timeIntervalSince(start) * 100
    }

    static var processStart: Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    static func peakFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
    }

    // MARK: Pieces

    private func menuItems() -> [String: NSMenuItem] {
        var result: [String: NSMenuItem] = [:]
        func walk(_ menu: NSMenu, path: String) {
            for item in menu.items where !item.isSeparatorItem {
                let key = path.isEmpty ? item.title : "\(path) > \(item.title)"
                result[key] = item
                if let submenu = item.submenu { walk(submenu, path: key) }
            }
        }
        if let main = NSApp.mainMenu { walk(main, path: "") }
        return result
    }

    private func checkMenus() {
        let items = menuItems()
        func has(_ path: String, _ key: String? = nil, _ modifiers: NSEvent.ModifierFlags? = nil) {
            guard let item = items[path] else { check("menu \(path)", false, "missing"); return }
            if let key {
                let same = item.keyEquivalent.lowercased() == key
                    && (modifiers == nil || item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers)
                check("menu \(path) \(key.debugDescription)", same,
                      "has \(item.keyEquivalent.debugDescription) \(item.keyEquivalentModifierMask.rawValue)")
            } else {
                check("menu \(path)", true)
            }
        }
        has("File > Open…", "o", .command)
        has("File > Save…", "s", .command)
        has("File > Share…", "e", [.command, .shift])
        has("File > Close", "w", .command)
        has("File > Page Setup…", "p", [.command, .shift])
        has("File > Print…", "p", .command)
        check("no File > New", !items.keys.contains { $0.hasPrefix("File > New") },
              items.keys.filter { $0.hasPrefix("File >") }.sorted().joined(separator: ", "))
        has("Edit > Undo", "z", .command)
        has("Edit > Redo", "z", [.command, .shift])
        has("Edit > Cut", "x", .command)
        has("Edit > Copy", "c", .command)
        has("Edit > Paste", "v", .command)
        has("Edit > Select All", "a", .command)
        has("Edit > Clear", "\u{8}", [.command, .shift])
        has("Edit > Open Link", "\r", .command)
        has("Edit > vi Mode", "v", [.command, .control])
        has("Edit > Find > Find…", "f", .command)
        // The system remaps ⌘; to the current keyboard layout (⌘Ü on a German one).
        has("Edit > Spelling and Grammar > Check Document Now")
        has("Edit > Spelling and Grammar > Check Spelling While Typing")
        has("Edit > Substitutions > Smart Quotes")
        has("Format > System", "1", .command)
        has("Format > Serif", "2", .command)
        has("Format > Mono", "3", .command)
        has("Format > Bigger", "+", .command)
        has("Format > Smaller", "-", .command)
        has("Format > Default Font Size", "0", .command)
        has("Format > Syntax Coloring", "h", [.command, .shift])
        has("Markdown > Bold", "b", .command)
        has("Markdown > Code", "c", [.command, .shift])
        has("Markdown > Link", "k", .command)
        has("Markdown > Toggle Task", "t", .command)
        has("Markdown > Sort Lines", "s", [.command, .option])
        has("Markdown > Remove Duplicate Lines", "u", [.command, .option])
        has("Markdown > Trim Whitespace", "t", [.command, .option])
        has("Window > Default Window Size", "0", [.command, .option])
        // No shortcut is taken twice.
        var seen: [String: [String]] = [:]
        for (path, item) in items where !item.keyEquivalent.isEmpty {
            let mask = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]).rawValue
            seen["\(item.keyEquivalent.lowercased()) \(mask)", default: []].append(path)
        }
        let clashes = seen.values.filter { $0.count > 1 }.map { $0.sorted().joined(separator: " = ") }
        check("every shortcut is used once", clashes.isEmpty, clashes.joined(separator: "; "))
        has("ent > Quit ent", "q", .command)
        note("menus: " + items.keys.sorted().joined(separator: " | "))
    }

    private func checkActionMenu() {
        let menu = controller.buildActionMenu()
        let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
        check("… menu items", titles == ["Open…", "Share", "Save…", "Print…", "—", "Font", "—", "Undo", "Clear"], titles.joined(separator: ","))
        let fonts = menu.items.first { $0.title == "Font" }?.submenu?.items.map { $0.isSeparatorItem ? "—" : $0.title } ?? []
        check("… Font submenu", fonts == ["System", "Serif", "Mono", "—", "Bigger", "Smaller", "Default Size"],
              fonts.joined(separator: ","))
    }

    /// Prints to a PDF file without panels, then opens and cancels the real print panel.
    private func checkPrinting() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ent-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let info = PrintView.printInfo(base: NSPrintInfo())
        info.paperSize = NSSize(width: 595, height: 842)  // A4
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let long = String(repeating: "word ", count: 400)
        let text = (0..<300).map { "line \($0)" }.joined(separator: "\n") + "\n" + long
        let layout = controller.printLayout(for: text, info: info)
        let operation = controller.printOperation(layout, info: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        let start = Date()
        let printed = operation.run()
        defer { layout.close() }
        note(String(format: "print of %d characters to PDF: %.0f ms", (text as NSString).length, Date().timeIntervalSince(start) * 1000))
        let view = operation.view as? PrintView
        let width = 595 - info.leftMargin - info.rightMargin
        check("print view is as wide as the printable page", view.map { abs($0.frame.width - width) < 1 } ?? false,
              "\(view?.frame.width ?? 0) vs \(width)")
        let storage = view?.layout.storage
        check("print text is black", storage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .black)
        let printFont = storage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check("print font is the editor font", printFont?.familyName == EntController.nsFont(for: controller.font, size: controller.fontSize).familyName
              && printFont.map { Double($0.pointSize) } == controller.fontSize, "\(String(describing: printFont))")
        if let view {
            // A page break inside a line moves up to the top of that line.
            let manager = view.layout.layoutManager
            let line = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: 300), effectiveRange: nil)
            var bottom: CGFloat = 0
            view.adjustPageHeightNew(&bottom, top: 0, bottom: line.midY, limit: line.minY - 100)
            check("pages break between lines", bottom == line.minY, "\(bottom) vs line \(line)")
            view.adjustPageHeightNew(&bottom, top: 0, bottom: line.minY, limit: 0)
            check("a break already between lines stays", bottom == line.minY, "\(bottom)")
        }
        let document = CGPDFDocument(url as CFURL)
        let pages = document?.numberOfPages ?? 0
        check("printing writes pages", printed && pages >= 5, "printed \(printed), \(pages) pages")
        if let page = document?.page(at: 1) {
            let box = page.getBoxRect(.mediaBox)
            check("pages have the chosen paper size", abs(box.width - 595) < 1 && abs(box.height - 842) < 1, "\(box)")
        }

        // Synthesised ⌘P lands on ⇧⌘P (Page Setup); the shortcuts are checked in checkMenus,
        // the items are used here.
        func sheet(from path: String) -> NSWindow? {
            if let item = menuItems()[path], let menu = item.menu {
                menu.performActionForItem(at: menu.index(of: item))
            }
            _ = wait(upTo: 3) { window.attachedSheet != nil }
            return window.attachedSheet
        }
        func close(_ panel: NSWindow, _ name: String) {
            window.endSheet(panel, returnCode: .cancel)
            check("Cancel closes \(name)", wait(upTo: 3) { window.attachedSheet == nil })
        }

        // The selection is printed when there is one.
        textView.setSelectedRange(NSRange(location: 0, length: 5))
        let printPanel = sheet(from: "File > Print…")
        check("File > Print… opens the system print panel", printPanel != nil)
        if let printPanel {
            let preview = controller.printing?.view as? PrintView
            check("only the selection is printed", preview?.layout.storage.string == "first",
                  preview?.layout.storage.string.debugDescription ?? "no print job")
            close(printPanel, "the print panel")
            check("the print job and its text are released after the panel",
                  controller.printing == nil && preview?.layout.storage.length == 0)
        }
        let setup = sheet(from: "File > Page Setup…")
        check("File > Page Setup… opens the page setup sheet", setup != nil)
        if let setup { close(setup, "page setup") }
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        check("focus back in text after the print panel", window.firstResponder === textView)
    }

    /// Markdown is printed as a book page in Charter; the plain checks above cover other text.
    private func checkBookPrinting() {
        let markdown = """
        # Заголовок

        Первый абзац с **жирным**, *курсивом*, `кодом` и "кавычками" - и тире.
        Строка того же абзаца.

        Второй абзац, с "English quotes" and it's fine...

        - пункт
        - [x] сделано
        1. раз

        > цитата

        ```
        let x = "raw" -- as typed
        ```

        | a | b |
        |---|--:|
        | 1 | 2 |
        """
        let info = PrintView.printInfo(base: NSPrintInfo(), book: true)
        check("book pages get wider margins", info.leftMargin >= BookTypesetter.sideMargin && info.rightMargin >= BookTypesetter.sideMargin)
        let start = Date()
        let layout = controller.printLayout(for: markdown, info: info)
        defer { layout.close() }
        note(String(format: "book typesetting of the sample: %.0f ms", Date().timeIntervalSince(start) * 1000))
        let storage = layout.storage
        let string = storage.string as NSString
        check("Markdown is printed as a book", layout.isBook)
        check("Markdown markers are gone", !storage.string.contains("**") && !storage.string.contains("# ") && !storage.string.contains("```"),
              storage.string.debugDescription)
        func attribute(_ key: NSAttributedString.Key, at needle: String) -> Any? {
            let location = string.range(of: needle).location
            return location == NSNotFound ? nil : storage.attribute(key, at: location, effectiveRange: nil)
        }
        let body = attribute(.font, at: "Первый") as? NSFont
        check("book text is set in Charter", body?.familyName == "Charter" && body?.pointSize == BookTypesetter.bodySize,
              "\(String(describing: body))")
        let heading = attribute(.font, at: "Заголовок") as? NSFont
        check("headings are larger and bold", (heading?.pointSize ?? 0) > BookTypesetter.bodySize * 1.5
              && heading?.fontDescriptor.symbolicTraits.contains(.bold) == true, "\(String(describing: heading))")
        check("strong and emphasis use Charter's faces",
              (attribute(.font, at: "жирным") as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true
              && (attribute(.font, at: "курсивом") as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        let editorFamily = EntController.nsFont(for: controller.font, size: controller.fontSize).familyName
        check("code keeps the editor's monospaced font", (attribute(.font, at: "кодом") as? NSFont)?.familyName == editorFamily
              && (attribute(.font, at: "let x") as? NSFont)?.familyName == editorFamily)
        check("quotes, dashes and ellipses are typographic",
              string.contains("«кавычками»\u{00A0}— и тире") && string.contains("“English quotes”")
              && string.contains("it’s fine…"), storage.string.debugDescription)
        check("code is printed as typed", string.contains("let x = \"raw\" -- as typed"))
        check("soft line breaks join the paragraph", string.contains("тире. Строка того же"))
        check("list items get markers", string.contains("•\tпункт") && string.contains("☑\tсделано") && string.contains("1.\tраз"))
        let paragraph = attribute(.paragraphStyle, at: "Первый") as? NSParagraphStyle
        let second = attribute(.paragraphStyle, at: "Второй") as? NSParagraphStyle
        check("paragraphs are justified and hyphenated, later ones indented",
              paragraph?.alignment == .justified && (paragraph?.hyphenationFactor ?? 0) > 0
              && paragraph?.firstLineHeadIndent == 0 && (second?.firstLineHeadIndent ?? 0) > 0)
        check("hyphenation follows the language", attribute(.languageIdentifier, at: "Первый") as? String == "ru"
              && attribute(.languageIdentifier, at: "English") as? String == "en")
        let cell = (attribute(.paragraphStyle, at: "2") as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        check("tables become table cells", cell?.table.numberOfColumns == 2 && cell?.startingColumn == 1
              && (attribute(.paragraphStyle, at: "2") as? NSParagraphStyle)?.alignment == .right)

        // A page never ends right after a heading: the break moves above it.
        let view = PrintView(layout: layout, title: "ent")
        let manager = layout.layoutManager
        let headingLine = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: 0), effectiveRange: nil)
        let next = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: string.range(of: "Первый").location),
                                            effectiveRange: nil)
        var bottom: CGFloat = 0
        view.adjustPageHeightNew(&bottom, top: -1, bottom: next.midY, limit: -1)
        check("a heading moves to the next page with its text", bottom == headingLine.minY, "\(bottom) vs \(headingLine)")

        // Large Markdown is parsed in pieces cut between blocks; nothing is lost at the cuts.
        let section = "## Part\n\n" + String(repeating: "Some *text* here.\n", count: 400) + "\n- a\n\n- b\n\n```\n\nX\n```\n\n"
        let big = String(repeating: section, count: 60)
        let chunks = BookTypesetter.chunks(big as NSString)
        let bigString = big as NSString
        check("large Markdown is parsed in pieces", chunks.count > 1 && chunks.allSatisfy { $0.location == 0 || bigString.character(at: $0.location) == 35 || bigString.character(at: $0.location) == 83 },
              "\(chunks.count) pieces")
        if let book = BookTypesetter.typeset(big, codeFont: EntController.nsFont(for: controller.font, size: controller.fontSize)) {
            let text = book.string as NSString
            check("pieces typeset like the whole", text.components(separatedBy: "Part").count == 61
                  && text.components(separatedBy: "•\ta").count == 61 && !book.string.contains("```"))
        }
    }

    private func checkSpelling() {
        check("spell checking while typing is on by default", textView.isContinuousSpellCheckingEnabled)
        let checker = NSSpellChecker.shared
        check("language is detected automatically", checker.automaticallyIdentifiesLanguages)
        let languages = checker.availableLanguages
        note("spelling languages available: \(languages.joined(separator: ","))")
        for (name, sample, wrong) in Self.spellingSamples {
            // The same unified check NSTextView runs while typing, with the language detected.
            var orthography: NSOrthography?
            let results = checker.check(
                sample, range: NSRange(location: 0, length: (sample as NSString).length),
                types: NSTextCheckingResult.CheckingType.spelling.rawValue, options: nil,
                inSpellDocumentWithTag: textView.spellCheckerDocumentTag, orthography: &orthography, wordCount: nil)
            let found = results.map { (sample as NSString).substring(with: $0.range) }
            check("\(name) misspelling found", found == [wrong],
                  "found \(found), language \(orthography?.dominantLanguage ?? "?")")
        }
    }

    static let spellingSamples = [
        ("English", "This sentence has a wrogn word in it.", "wrogn"),
        ("German", "Dieser Satz hat ein falsches Wortt in der Mitte.", "Wortt"),
        ("Russian", "В этом предложении есть ошибкка посередине.", "ошибкка"),
    ]

    /// Puts all three languages into one buffer and reads back what the text view underlined.
    private func checkSpellingMarksInBuffer() {
        textView.isContinuousSpellCheckingEnabled = true
        textView.string = Self.spellingSamples.map(\.1).joined(separator: "\n")
        wait(3)
        var marked: [String] = []
        let string = text as NSString
        if let layout = textView.textLayoutManager, let content = layout.textContentManager {
            layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { _, attributes, range in
                if attributes[.spellingState] != nil {
                    let start = content.offset(from: content.documentRange.location, to: range.location)
                    let end = content.offset(from: content.documentRange.location, to: range.endLocation)
                    marked.append(string.substring(with: NSRange(location: start, length: end - start)))
                }
                return true
            }
        }
        let expected = Self.spellingSamples.map(\.2)
        check("buffer underlines ru/de/en mistakes together", Set(marked) == Set(expected), "marked \(marked)")
    }
}
#endif
