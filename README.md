<img src="docs/icon.png" width="128" alt="Note icon: a gold text cursor on British racing green">

# Note for macOS

An attempt to port the iPhone app [Note – Widget](https://apps.apple.com/us/app/note-widget/id6736500150)
by Internet Friends LLC to the Mac. The
[original repository](https://github.com/internetfriendsllc/note) holds only an empty Xcode template,
so there was no code to port: this is a rewrite from scratch that follows the app's look and
behaviour. It is an unofficial personal project and is not affiliated with Internet Friends LLC.

Note is one page of text that is always there. Close the app, reopen it, and your text is
where you left it — like a buffer in Emacs. It disappears only when you delete it yourself or
choose Clear.

## Features

- **One persistent buffer.** Saved 0.4 s after you stop typing, when you switch apps and when you
  quit. The cursor and scroll position come back too.
- **System spell checking.** On by default, with the language detected automatically, so
  several languages in one buffer are each checked. Choices made in Edit → Spelling and Grammar and
  Edit → Substitutions are remembered.
- **Full keyboard control.** Every command is in the menu bar with a shortcut, and the standard
  macOS Emacs-style text bindings work.
- **⌘S saves a copy of the buffer** to a file through the system save panel, with a random name
  such as `3fa9c1e7.md` already filled in. The buffer stays as it is.
- **Three fonts:** System, Serif (New York) and Mono (SF Mono).
- **Clickable links** for web and mail addresses.
- **System look:** light and dark mode, accent colour and contrast settings, no colours of its own.
- **Offline.** No network, no accounts, no dependencies.

The iPhone app's widget and its Insert Above / Below setting are not part of the Mac version.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Save a copy to a file | ⌘S |
| Share the selection, or the whole buffer | ⇧⌘E |
| Clear the buffer (no confirmation; ⌘Z brings it back) | ⇧⌘⌫ |
| Open the link at the cursor | ⌘↩ |
| Font: System / Serif / Mono | ⌘1 / ⌘2 / ⌘3 |
| Undo / Redo | ⌘Z / ⇧⌘Z |
| Find / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Show spelling / next misspelling | ⌘: / ⌘; |
| Close / Quit | ⌘W / ⌘Q |

The standard text bindings work as in any macOS text field: ⌃A, ⌃E, ⌃F, ⌃B, ⌃N, ⌃P, ⌃D, ⌃H, ⌃K,
⌃Y, ⌃T, ⌃O, ⌃L, ⌃V, plus your own `~/Library/KeyBindings/DefaultKeyBinding.dict`. ⌘⌫ deletes to
the start of the line, as everywhere on macOS.

The round "…" button in the top right corner offers Share, Save, Font, Undo and Clear for the mouse.

## Requirements

- macOS 26 or later, Apple silicon
- Xcode 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and install

```sh
git clone https://github.com/sbraznikov/note-mac.git
cd note-mac
./build.sh install    # build, copy to /Applications and open
```

Other commands:

```sh
./build.sh            # build Release into build/Note.app
./build.sh test       # unit tests
./build.sh icon       # redraw the app icon
Scripts/selftest.sh   # drive the running app and check it (see below)
```

The app is signed to run locally, so no developer account is needed. If the active developer
directory is the Command Line Tools, the scripts use `/Applications/Xcode.app` on their own.

## Where the text lives

| File | Contents |
|---|---|
| `~/Library/Application Support/Note/buffer.md` | The buffer, UTF-8 |
| `~/Library/Application Support/Note/settings.json` | Font, cursor, scroll position, Edit menu switches |

A `buffer.md` that cannot be read is never overwritten: it is renamed to
`buffer.md.broken-<date>` and the app tells you.

## Project layout

| Path | What it does |
|---|---|
| `project.yml` | XcodeGen project definition |
| `Sources/Note/Storage/BufferStore.swift` | Reads and writes the buffer and settings; no UI, unit-tested |
| `Sources/Note/Editor/NoteController.swift` | The text view, saving, every command, the "…" menu |
| `Sources/Note/Editor/NoteTextView.swift` | `NSTextView` subclass and link highlighting |
| `Sources/Note/App/NoteApp.swift` | Window and the "…" button |
| `Sources/Note/App/NoteCommands.swift` | Menu bar |
| `Sources/Note/App/SelfTest.swift` | In-app self-test, Debug builds only |
| `Tests/NoteTests` | Unit tests for storage |
| `SPEC.md` | The specification the app was built from (in Russian) |

## Self-test

`Scripts/selftest.sh` builds the Debug app and launches it several times against a throwaway data
folder (`NOTE_DATA_DIR`, honoured only in Debug), so your real buffer is never touched. From
inside the app it presses keys, runs menu commands and checks the results: persistence across quit
and relaunch, `kill -9` one second after typing, an unreadable buffer, spell checking in English,
German and Russian, Emacs-style keys, Clear and Undo, the save panel, fonts, links, plain-text
paste and a 5000-line buffer.

It cannot confirm the out-of-process save panel, open the Share menu or judge how the window
looks; those need a person.

## License

[MIT](LICENSE)
