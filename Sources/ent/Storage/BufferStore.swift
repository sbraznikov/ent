import Foundation

/// The three fonts the buffer can be shown in.
nonisolated enum EntFont: String, CaseIterable, Codable, Sendable {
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

nonisolated struct EntSettings: Codable, Equatable, Sendable {
    var font: EntFont = .mono
    /// Point size of the text, the same for every font.
    var fontSize: Double = EntSettings.defaultFontSize
    /// Basic Markdown colouring of the buffer.
    var syntaxColoring = true
    /// Cursor position in UTF-16 units.
    var cursor: Int?
    /// The top of the visible text: the UTF-16 offset where the first visible line starts, and
    /// how far that line is scrolled past the top. Characters, not points, so restoring it needs
    /// layout only around that line and survives a change of font or window width.
    var scrollAnchor: Int?
    var scrollOffset: Double?
    /// Only the switches the owner changed. A missing one follows the system default.
    var textOptions: [TextOption: Bool] = [:]
    /// vi editing, as `set -o vi` in a shell.
    var viMode = false

    static let defaultFontSize: Double = 14
    static let fontSizes: ClosedRange<Double> = 9 ... 48

    init() {}

    private enum CodingKeys: String, CodingKey {
        case font, fontSize, syntaxColoring, cursor, scrollAnchor, scrollOffset, textOptions, viMode
    }

    /// Reads whatever is valid and falls back to the default for the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        font = (try? container.decodeIfPresent(EntFont.self, forKey: .font)) ?? .mono
        let size = (try? container.decodeIfPresent(Double.self, forKey: .fontSize)) ?? Self.defaultFontSize
        fontSize = min(max(size, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        syntaxColoring = (try? container.decodeIfPresent(Bool.self, forKey: .syntaxColoring)) ?? true
        cursor = try? container.decodeIfPresent(Int.self, forKey: .cursor)
        scrollAnchor = try? container.decodeIfPresent(Int.self, forKey: .scrollAnchor)
        scrollOffset = try? container.decodeIfPresent(Double.self, forKey: .scrollOffset)
        viMode = (try? container.decodeIfPresent(Bool.self, forKey: .viMode)) ?? false
        let raw = (try? container.decodeIfPresent([String: Bool].self, forKey: .textOptions)) ?? [:]
        for (key, value) in raw {
            if let option = TextOption(rawValue: key) { textOptions[option] = value }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(font, forKey: .font)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(syntaxColoring, forKey: .syntaxColoring)
        try container.encodeIfPresent(cursor, forKey: .cursor)
        try container.encodeIfPresent(scrollAnchor, forKey: .scrollAnchor)
        try container.encodeIfPresent(scrollOffset, forKey: .scrollOffset)
        let raw = Dictionary(uniqueKeysWithValues: textOptions.map { ($0.key.rawValue, $0.value) })
        try container.encode(raw, forKey: .textOptions)
        try container.encode(viMode, forKey: .viMode)
    }
}

/// Reads and writes the buffer and the settings. Knows nothing about the interface.
nonisolated struct BufferStore: Sendable {
    let directory: URL

    static var defaultDirectory: URL {
        #if SELFTEST
        // Lets the self-test run against its own folder instead of the real buffer.
        if let override = ProcessInfo.processInfo.environment["ENT_DATA_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/ent", directoryHint: .isDirectory)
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
            NSLog("ent: could not move the unreadable buffer aside: \(error)")
            return nil
        }
    }

    func save(text: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: bufferURL, options: .atomic)
    }

    /// Returns the saved settings, or the defaults when the file is missing or broken.
    func loadSettings() -> EntSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(EntSettings.self, from: data)
        else { return EntSettings() }
        return settings
    }

    func save(settings: EntSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: settingsURL, options: .atomic)
    }

    enum ReadError: LocalizedError {
        case notText

        var errorDescription: String? {
            "The file is not UTF-8 or UTF-16 text."
        }
    }

    /// Reads a text file the owner opened: UTF-8 (with or without a byte order mark) or UTF-16
    /// with a byte order mark. Anything else is refused rather than shown garbled.
    static func readTextFile(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let text = String(validating: data.dropFirst(3), as: UTF8.self) {
            return text
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) {
            return text
        }
        guard let text = String(validating: data, as: UTF8.self), !text.contains("\0") else {
            throw ReadError.notText
        }
        return text
    }

    /// The name suggested in the save dialog: today's local date, then 8 random lowercase hex
    /// characters, then `.md`, for example `2026-12-06_3fa9c1e7.md`.
    static func randomFileName(now: Date = .now, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d_%08x.md", day.year ?? 0, day.month ?? 0, day.day ?? 0,
                      UInt32.random(in: .min ... .max))
    }
}
