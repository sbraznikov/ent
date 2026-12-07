<img src="docs/icon.png" width="128" alt="ent icon: a gold text cursor on British racing green">

# ent

An attempt to port the iPhone app [Note – Widget](https://apps.apple.com/us/app/note-widget/id6736500150)
by Internet Friends LLC to the Mac. The
[original repository](https://github.com/internetfriendsllc/note) holds only an empty Xcode template,
so there was no code to port: this is a rewrite from scratch that follows the app's look and
behaviour. It is an unofficial personal project and is not affiliated with Internet Friends LLC.

ent is one page of text that is always there. Close the app, reopen it, and your text is
where you left it — like a buffer in Emacs. It disappears only when you delete it yourself or
choose Clear.

## Features

- **One persistent buffer.** Saved 0.4 s after you stop typing, when you switch apps and when you
  quit. Writing happens off the main thread, so typing never waits for the disk. The cursor and
  scroll position come back too.
- **vi mode (Edit → vi Mode, ⌃⌘V).** Like `set -o vi` in a shell. You type as usual until Esc;
  then keys are vi commands and the cursor becomes a block:
  - **Motions:** `h j k l` and the arrows, `w b e W B E`, `0 ^ $`, `f F t T` with `; ,`, `gg G`, `%`,
    all with counts.
  - **Edits:** `x X r s S D C J ~ p P . u ⌃R`, and the operators `d c y` with any motion or
    doubled (`dd`, `cw`, `y2w`).
  - **Back to typing:** `i a I A o O`.
  - **Selection:** `v` and `V`, for characters or whole lines.

  Copied and deleted text goes to the system clipboard. Each command is one Undo step. Letters
  typed in another keyboard layout count as the US letter on the same key, so the Russian layout
  works too; `f`, `t` and `r` still take the character actually typed.
- **Writing stays in the middle of the window.** When typing brings the cursor into the last three
  lines of the window, the text scrolls at once so the cursor line is in the middle. Arrow keys,
  clicks and search scroll as usual. Below the last line there is half a window of empty space, so
  the end of the text can come to the middle too.
- **System spell checking.** On by default, with the language detected automatically, so
  several languages in one buffer are each checked. Choices made in Edit → Spelling and Grammar and
  Edit → Substitutions are remembered.
- **Full keyboard control.** Every command is in the menu bar with a shortcut, and the standard
  macOS Emacs-style text bindings work.
- **⌘O opens a text file into the buffer.** The file's text replaces the buffer (⌘Z brings the old
  text back); the buffer is not tied to the file afterwards. UTF-8 and UTF-16 text is accepted,
  binary files are refused.
- **⌘S saves a copy of the buffer** to a file through the system save panel, with a name
  made of today's date and a random hash, such as `2026-12-06_3fa9c1e7.md`, already filled in.
  The buffer stays as it is.
- **Three fonts:** System, Serif (New York) and Mono
  ([JetBrains Mono](https://www.jetbrains.com/lp/mono/), bundled under the SIL Open Font License).
  Mono at 14 pt is the default. Font size from 9 to 48 pt with ⌘+ / ⌘- / ⌘0.
- **Centred column in full screen.** The text keeps to a column of 81 characters in the middle of
  the screen; it follows the font size. In a window it uses the whole width.
- **Opens at 90 columns × 40 lines** of the current font; Window → Default Window Size (⌥⌘0)
  returns to that size.
- **Basic Markdown colouring.** Headings and `**bold**` in bold, `*italic*` in italics, list markers
  in the accent colour, `` `code` `` and fenced blocks in JetBrains Mono, quotes and done tasks
  (`- [x]`) greyed out, Markdown marks faint. The text itself stays plain Markdown: nothing is
  hidden or replaced. Format → Syntax Coloring (⇧⌘H) turns it off.
- **Markdown typing.** Return continues a list or task list (next number, empty box); Return
  in an empty item ends the list. Tab and ⇧Tab move list items one level in or out. The markup
  always stays visible.
- **Markdown menu.** Bold, code and link wrap the selection (and unwrap it again); ⌘K uses an
  address on the clipboard as the target. Sort, Remove Duplicate Lines and Trim Whitespace work
  on the selected lines, or on the whole buffer with nothing selected; each is one undo step.
- **Clickable links** for web and mail addresses.
- **System look:** light and dark mode, accent colour and contrast settings; every colour is a
  system colour.
- **Offline.** No network, no accounts, no dependencies.

The iPhone app's widget and its Insert Above / Below setting are not part of the Mac version.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Open a file into the buffer | ⌘O |
| Save a copy to a file | ⌘S |
| Share the selection, or the whole buffer | ⇧⌘E |
| Print the selection, or the whole buffer / page setup | ⌘P / ⇧⌘P |
| Clear the buffer (no confirmation; ⌘Z brings it back) | ⇧⌘⌫ |
| Open the link at the cursor | ⌘↩ |
| Font: System / Serif / Mono | ⌘1 / ⌘2 / ⌘3 |
| Font size: bigger / smaller / default | ⌘+ / ⌘- / ⌘0 |
| Syntax colouring on / off | ⇧⌘H |
| Bold / inline code (a code block across lines) / link | ⌘B / ⇧⌘C / ⌘K |
| Toggle task `- [ ]` ↔ `- [x]` on the current or selected lines | ⌘T |
| Sort lines / remove duplicate lines / trim whitespace | ⌥⌘S / ⌥⌘U / ⌥⌘T |
| Window to 90 × 40 | ⌥⌘0 |
| Undo / Redo | ⌘Z / ⇧⌘Z |
| Find / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Show spelling / next misspelling | ⌘: / ⌘; |
| Close / Quit | ⌘W / ⌘Q |

The standard text bindings work as in any macOS text field: ⌃A, ⌃E, ⌃F, ⌃B, ⌃N, ⌃P, ⌃D, ⌃H, ⌃K,
⌃Y, ⌃T, ⌃O, ⌃L, ⌃V, plus your own `~/Library/KeyBindings/DefaultKeyBinding.dict`. ⌘⌫ deletes to
the start of the line, as everywhere on macOS.

The round "…" button in the top right corner offers Open, Share, Save, Print, Font, Undo and
Clear for the mouse.

Printing uses the system print panel (printer, PDF, paper, orientation, scale, preview). The text
goes on paper black on white in the current font, without syntax colours, wrapped to the page,
with the date and page numbers in the header and footer. Ligatures are off on paper, so every
character prints as typed. The copy is laid out for the page in the background (about 0.2 s for
100 000 characters, 5 s for 13 MB) and the panel opens when it is ready; the editor stays responsive,
and the copy is freed when the panel closes.

Markdown is printed as a book page instead. If the start of the text looks like Markdown (a
heading, code fence, link, table, strong emphasis or several list lines), the system Markdown parser
reads it and the page is set in Charter 11.5 pt:
- **Paragraphs:** justified and hyphenated in the language of each word (Russian, English, the
  document's own language). The first paragraph after a heading or block starts flush; the ones
  after it start with an indent.
- **Headings:** real sizes, and a heading never ends a page.
- **Lists, quotes and tables:** lists with hanging markers and ☐/☑ for tasks, quotes in italic,
  tables with rules.
- **Code:** in the editor's monospaced font, as typed.
- **Punctuation:** «ёлочки» around Russian, “curly” quotes, apostrophes, dashes and ellipses.
- **Margins:** wider side margins for a book-like line length.

Large text is parsed in 256 K pieces cut between blocks. Times: 0.3 s for 100 000 characters,
about 19 s for 13 MB, all in the background.

## Command line

`./build.sh install` links the `ent` command into `~/.local/bin` (add it to `PATH` if it is not
there). It is a small shell script inside the app, so it always matches the installed version.

```sh
ent                 # open ent
ent notes.md        # put a file into the buffer, like ⌘O (⌘Z brings the old text back)
git log | ent       # put standard input into the buffer
ent -               # the same, explicitly
```

Opening goes through `open`, so ent starts if it is not running. Standard input is copied to a
file in your temporary folder, which ent deletes once it has read it.

## Requirements

- macOS 26 or later, Apple silicon
- Xcode 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and install

```sh
git clone https://github.com/sbraznikov/ent.git
cd ent
./build.sh install    # build, copy to /Applications, link the ent command and open
```

Other commands:

```sh
./build.sh            # build Release into build/ent.app
./build.sh test       # unit tests
./build.sh icon       # redraw the app icon
Scripts/selftest.sh   # drive the running app and check it (see below)
Scripts/profile.sh    # measure typing latency, launch, memory, CPU and autosave on 200 000 lines
```

The app is signed to run locally, so no developer account is needed. If the active developer
directory is the Command Line Tools, the scripts use `/Applications/Xcode.app` on their own.

## Where the text lives

| File | Contents |
|---|---|
| `~/Library/Application Support/ent/buffer.md` | The buffer, UTF-8 |
| `~/Library/Application Support/ent/settings.json` | Font, font size, colouring, cursor, scroll position, Edit menu switches |

A `buffer.md` that cannot be read is never overwritten: it is renamed to
`buffer.md.broken-<date>` and the app tells you.

## Project layout

| Path | What it does |
|---|---|
| `project.yml` | XcodeGen project definition |
| `Sources/ent/Storage/BufferStore.swift` | Reads and writes the buffer and settings; no UI, unit-tested |
| `Sources/ent/Storage/BufferWriter.swift` | Writes the buffer in the background, newest snapshot only |
| `Sources/ent/Storage/MarkdownParser.swift` | Linear-time Markdown parsing of one line; unit-tested |
| `Sources/ent/Storage/MarkdownEditing.swift` | List continuation, indentation, tasks, wrapping, line operations; unit-tested |
| `Sources/ent/Storage/FenceIndex.swift` | Where code blocks start, updated edit by edit; unit-tested |
| `Sources/ent/Editor/EntController.swift` | The text view, saving, every command, the "…" menu |
| `Sources/ent/Editor/EntTextView.swift` | `NSTextView` subclass |
| `Sources/ent/Editor/PrintView.swift` | The text as it goes on paper: a separate black-on-white copy for the print panel |
| `Sources/ent/Editor/BookTypesetter.swift` | Markdown typeset for paper like a book page, in Charter |
| `Sources/ent/Storage/MarkdownDetector.swift` | Whether text is Markdown, from its first 32 KB; unit-tested |
| `Sources/ent/Storage/ViEngine.swift` | vi commands on the text, without AppKit; unit-tested |
| `Sources/ent/Editor/Highlighter.swift` | Applies the parsed styles and links to the text, in time-boxed slices |
| `Sources/ent/App/EntApp.swift` | Window and the "…" button |
| `Sources/ent/App/EntCommands.swift` | Menu bar |
| `Sources/ent/App/SelfTest.swift` | In-app self-test, Debug builds only |
| `Sources/ent/Fonts` | JetBrains Mono and its license |
| `Sources/CLI/ent` | The `ent` command, copied into the app |
| `Tests/entTests` | Unit tests for storage |
| `SPEC.md` | The specification the app was built from (in Russian) |

## Self-test

`Scripts/selftest.sh` builds the Debug app and launches it several times against a throwaway data
folder (`ENT_DATA_DIR`, honoured only in builds with the `SELFTEST` condition), so your real buffer
is never touched. From
inside the app it presses keys, runs menu commands and checks the results: persistence across quit
and relaunch, `kill -9` one second after typing, an unreadable buffer, spell checking in English,
German and Russian, Emacs-style keys, Clear and Undo, the save and open panels, opening files,
fonts and font sizes, Markdown colouring, the 90 × 40 window, the full-screen column, links,
plain-text paste, a 5000-line buffer (scroll anchor, typing speed, 20 000 unmatched backticks),
background saving of a 5.8 MB buffer and the memory the undo history keeps.

It cannot confirm the out-of-process save and open panels, open the Share menu or judge how the window
looks; those need a person.

## Profile

`Scripts/profile.sh` builds an optimised copy with the self-test compiled in (the Release build
never has it) and runs it on a 13 MB, 200 000-line Markdown buffer. It reports typing latency
(p50/p95/p99, key down to drawn) at the end, in the middle, inside a 10 000-character paragraph and
in Markdown-heavy text; the time from launch to the first keystroke the window takes; memory over
Open → Clear → Undo; CPU at rest and while scrolling; and what each autosave costs the main thread.

Large buffers stay responsive: lines are styled visible-first in slices of about 8 ms, text is
written to disk off the main thread, and an Open or Clear that replaces more than 10 MB keeps only
itself in the undo history.

## License

[MIT](LICENSE). JetBrains Mono is © The JetBrains Mono Project Authors, under the
[SIL Open Font License 1.1](Sources/ent/Fonts/JetBrainsMono-OFL.txt).
