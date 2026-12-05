import Foundation

/// The three fonts the buffer can be shown in.
nonisolated enum NoteFont: String, CaseIterable, Codable, Sendable {
    case system, serif, mono

    var title: String {
        switch self {
        case .system: "System"
        case .serif: "Serif"
        case .mono: "Mono"
        }
    }
}

/// Text checking and substitution switches from the Edit menu that the owner can change.
nonisolated enum TextOption: String, CaseIterable, Codable, Sendable {
    case continuousSpellChecking
    case grammarChecking
    case spellingCorrection
    case quoteSubstitution
    case dashSubstitution
    case textReplacement
    case smartInsertDelete
}

nonisolated struct NoteSettings: Codable, Equatable, Sendable {
    var font: NoteFont = .system
    /// Cursor position in UTF-16 units.
    var cursor: Int?
    /// Vertical scroll offset of the text.
    var scroll: Double?
    /// Only the switches the owner changed. A missing one follows the system default.
    var textOptions: [TextOption: Bool] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case font, cursor, scroll, textOptions
    }

    /// Reads whatever is valid and falls back to the default for the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        font = (try? container.decodeIfPresent(NoteFont.self, forKey: .font)) ?? .system
        cursor = try? container.decodeIfPresent(Int.self, forKey: .cursor)
        scroll = try? container.decodeIfPresent(Double.self, forKey: .scroll)
        let raw = (try? container.decodeIfPresent([String: Bool].self, forKey: .textOptions)) ?? [:]
        for (key, value) in raw {
            if let option = TextOption(rawValue: key) { textOptions[option] = value }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(font, forKey: .font)
        try container.encodeIfPresent(cursor, forKey: .cursor)
        try container.encodeIfPresent(scroll, forKey: .scroll)
        let raw = Dictionary(uniqueKeysWithValues: textOptions.map { ($0.key.rawValue, $0.value) })
        try container.encode(raw, forKey: .textOptions)
    }
}

/// Reads and writes the buffer and the settings. Knows nothing about the interface.
nonisolated struct BufferStore: Sendable {
    let directory: URL

    static var defaultDirectory: URL {
        #if DEBUG
        // Lets the self-test run against its own folder instead of the real buffer.
        if let override = ProcessInfo.processInfo.environment["NOTE_DATA_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Note", directoryHint: .isDirectory)
    }

    init(directory: URL = BufferStore.defaultDirectory) {
        self.directory = directory
    }

    var bufferURL: URL { directory.appending(path: "buffer.md") }
    var settingsURL: URL { directory.appending(path: "settings.json") }

    struct LoadedBuffer: Equatable, Sendable {
        var text: String
        /// Set when the buffer file could not be read and was moved aside.
        var brokenCopy: URL?
    }

    /// Returns the saved buffer. A missing file gives an empty buffer. A file that cannot be
    /// read is never overwritten: it is renamed to `buffer.md.broken-<date>` first.
    func loadBuffer(now: Date = .now) -> LoadedBuffer {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: bufferURL.path(percentEncoded: false)) else {
            return LoadedBuffer(text: "")
        }
        if let data = try? Data(contentsOf: bufferURL),
           let text = String(validating: data, as: UTF8.self) {
            return LoadedBuffer(text: text)
        }
        return LoadedBuffer(text: "", brokenCopy: moveAside(now: now))
    }

    private func moveAside(now: Date) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let fileManager = FileManager.default
        var target = directory.appending(path: "buffer.md.broken-\(stamp)")
        var counter = 2
        while fileManager.fileExists(atPath: target.path(percentEncoded: false)) {
            target = directory.appending(path: "buffer.md.broken-\(stamp)-\(counter)")
            counter += 1
        }
        do {
            try fileManager.moveItem(at: bufferURL, to: target)
            return target
        } catch {
            NSLog("Note: could not move the unreadable buffer aside: \(error)")
            return nil
        }
    }

    func save(text: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: bufferURL, options: .atomic)
    }

    /// Returns the saved settings, or the defaults when the file is missing or broken.
    func loadSettings() -> NoteSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(NoteSettings.self, from: data)
        else { return NoteSettings() }
        return settings
    }

    func save(settings: NoteSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: settingsURL, options: .atomic)
    }

    /// The name suggested in the save dialog: 8 random lowercase hex characters and `.md`.
    static func randomFileName() -> String {
        String(format: "%08x.md", UInt32.random(in: .min ... .max))
    }
}
