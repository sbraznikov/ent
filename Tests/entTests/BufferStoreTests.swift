import Foundation
import Testing

@Suite struct BufferStoreTests {
    let directory: URL
    let store: BufferStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "entTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = BufferStore(directory: directory)
    }

    private func contents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
    }

    @Test func missingBufferIsEmpty() {
        #expect(store.loadBuffer() == .init(text: ""))
    }

    @Test func bufferRoundTripsExactly() throws {
        let text = "Привет, мир\nGrüße: ä ö ü ß\nemoji 👩‍💻🇩🇪\n\n  trailing spaces  \n"
        try store.save(text: text)
        #expect(store.loadBuffer() == .init(text: text))
        #expect(try Data(contentsOf: store.bufferURL) == Data(text.utf8))
    }

    @Test func emptyBufferRoundTrips() throws {
        try store.save(text: "something")
        try store.save(text: "")
        #expect(store.loadBuffer() == .init(text: ""))
    }

    @Test func unreadableBufferIsMovedAsideNotOverwritten() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let garbage = Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])
        try garbage.write(to: store.bufferURL)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let loaded = store.loadBuffer(now: now)

        #expect(loaded.text == "")
        let copy = try #require(loaded.brokenCopy)
        #expect(copy.lastPathComponent.hasPrefix("buffer.md.broken-"))
        #expect(try Data(contentsOf: copy) == garbage)
        #expect(!FileManager.default.fileExists(atPath: store.bufferURL.path(percentEncoded: false)))

        // A second broken file in the same second gets its own name.
        try garbage.write(to: store.bufferURL)
        let second = try #require(store.loadBuffer(now: now).brokenCopy)
        #expect(second != copy)
        #expect(try contents().filter { $0.hasPrefix("buffer.md.broken-") }.count == 2)
    }

    @Test func missingSettingsGiveDefaults() {
        #expect(store.loadSettings() == EntSettings())
    }

    @Test func brokenSettingsGiveDefaults() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.settingsURL)
        #expect(store.loadSettings() == EntSettings())
    }

    @Test func partlyValidSettingsKeepTheValidParts() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = #"{"font":"comic","cursor":12,"textOptions":{"grammarChecking":true,"unknown":false}}"#
        try Data(json.utf8).write(to: store.settingsURL)
        let settings = store.loadSettings()
        #expect(settings.font == .system)
        #expect(settings.cursor == 12)
        #expect(settings.scroll == nil)
        #expect(settings.textOptions == [.grammarChecking: true])
    }

    @Test func settingsRoundTrip() throws {
        var settings = EntSettings()
        settings.font = .mono
        settings.fontSize = 21
        settings.syntaxColoring = false
        settings.cursor = 128
        settings.scroll = 412.5
        settings.textOptions = [.continuousSpellChecking: false, .quoteSubstitution: true]
        try store.save(settings: settings)
        #expect(store.loadSettings() == settings)
    }

    @Test func randomFileNameIsEightHexCharsAndMarkdown() {
        let names = (0..<200).map { _ in BufferStore.randomFileName() }
        for name in names {
            #expect(name.wholeMatch(of: /[0-9a-f]{8}\.md/) != nil, "\(name)")
        }
        #expect(Set(names).count > 190)
    }

    @Test func fontSizeDefaultsAndIsClamped() throws {
        #expect(store.loadSettings().fontSize == EntSettings.defaultFontSize)
        #expect(store.loadSettings().syntaxColoring)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"fontSize":500}"#.utf8).write(to: store.settingsURL)
        #expect(store.loadSettings().fontSize == EntSettings.fontSizes.upperBound)
        try Data(#"{"fontSize":"big","font":"serif"}"#.utf8).write(to: store.settingsURL)
        #expect(store.loadSettings().fontSize == EntSettings.defaultFontSize)
        #expect(store.loadSettings().font == .serif)
    }

    private func writeFile(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "opened-\(UUID().uuidString).txt")
        try data.write(to: url)
        return url
    }

    @Test func readsUTF8TextFiles() throws {
        let text = "# Заметка\nGrüße 👋\n"
        #expect(try BufferStore.readTextFile(at: writeFile(Data(text.utf8))) == text)
        #expect(try BufferStore.readTextFile(at: writeFile(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8))) == text)
        #expect(try BufferStore.readTextFile(at: writeFile(Data())) == "")
    }

    @Test func readsUTF16WithByteOrderMark() throws {
        let text = "Привет, Grüße"
        let data = try #require(text.data(using: .utf16))  // starts with a byte order mark
        #expect(try BufferStore.readTextFile(at: writeFile(data)) == text)
    }

    @Test func refusesBinaryFiles() throws {
        #expect(throws: BufferStore.ReadError.self) {
            try BufferStore.readTextFile(at: writeFile(Data([0xC3, 0x28, 0x00, 0x01])))
        }
        #expect(throws: BufferStore.ReadError.self) {
            try BufferStore.readTextFile(at: writeFile(Data("abc\u{0}def".utf8)))
        }
    }
}
