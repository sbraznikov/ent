import SwiftUI

/// The menu bar. Everything the app does is here, each with a keyboard shortcut.
/// Undo, Redo, Cut, Copy, Paste, Select All, Close and Quit come from the system as they are.
struct EntCommands: Commands {
    @ObservedObject var controller: EntController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { controller.pageSetup() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Print…") { controller.printBuffer() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(controller.isEmpty)
        }

        // Before the system group, which holds Close (⌘W).
        CommandGroup(before: .saveItem) {
            Button("Open…") { controller.openFile() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Save…") { controller.saveToFile() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(controller.isEmpty)
            Button("Share…") { controller.share() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(controller.isEmpty)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            // ⇧⌘⌫, not ⌘⌫: that one deletes to the start of the line in every macOS text field.
            Button("Clear") { controller.clear() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(controller.isEmpty)
            Button("Open Link") { controller.openLink() }
                .keyboardShortcut(.return, modifiers: .command)
            Divider()
            Toggle("vi Mode", isOn: Binding(
                get: { controller.viMode },
                set: { controller.setViMode($0) }))
                .keyboardShortcut("v", modifiers: [.command, .control])
        }

        // Find, Spelling and Grammar, Substitutions, Transformations, Speech.
        TextEditingCommands()

        CommandMenu("Format") {
            ForEach(Array(EntFont.allCases.enumerated()), id: \.element) { index, choice in
                Toggle(choice.title, isOn: Binding(
                    get: { controller.font == choice },
                    set: { _ in controller.setFont(choice) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Divider()
            // Always enabled: at a limit they beep, like other size commands in macOS.
            Button("Bigger") { controller.biggerFont() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Smaller") { controller.smallerFont() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Default Font Size") { controller.resetFontSize() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Toggle("Syntax Coloring", isOn: Binding(
                get: { controller.syntaxColoring },
                set: { controller.setSyntaxColoring($0) }))
                .keyboardShortcut("h", modifiers: [.command, .shift])
        }

        CommandMenu("Markdown") {
            Button("Bold") { controller.toggleBold() }
                .keyboardShortcut("b", modifiers: .command)
            Button("Code") { controller.toggleCode() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Link") { controller.insertLink() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Toggle Task") { controller.toggleTask() }
                .keyboardShortcut("t", modifiers: .command)
            Divider()
            Button("Sort Lines") { controller.run(.sort, named: "Sort Lines") }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button("Remove Duplicate Lines") { controller.run(.removeDuplicates, named: "Remove Duplicate Lines") }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Button("Trim Whitespace") { controller.run(.trimWhitespace, named: "Trim Whitespace") }
                .keyboardShortcut("t", modifiers: [.command, .option])
        }

        CommandGroup(after: .windowSize) {
            Button("Default Window Size") { controller.resizeWindowToDefault() }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
    }
}
