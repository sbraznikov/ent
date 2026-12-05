import SwiftUI

/// The menu bar. Everything the app does is here, each with a keyboard shortcut.
/// Undo, Redo, Cut, Copy, Paste, Select All, Close and Quit come from the system as they are.
struct NoteCommands: Commands {
    @ObservedObject var controller: NoteController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .printItem) {}

        // Before the system group, which holds Close (⌘W).
        CommandGroup(before: .saveItem) {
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
        }

        // Find, Spelling and Grammar, Substitutions, Transformations, Speech.
        TextEditingCommands()

        CommandMenu("Format") {
            ForEach(Array(NoteFont.allCases.enumerated()), id: \.element) { index, choice in
                Toggle(choice.title, isOn: Binding(
                    get: { controller.font == choice },
                    set: { _ in controller.setFont(choice) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
    }
}
