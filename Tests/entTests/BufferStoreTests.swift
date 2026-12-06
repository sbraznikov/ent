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
        #expect(settings.font == .mono)
        #expect(settings.cursor == 12)
        #expect(settings.scrollAnchor == nil)
        #expect(settings.textOptions == [.grammarChecking: true])
    }

    @Test func settingsRoundTrip() throws {
        var settings = EntSettings()
        settings.font = .mono
        settings.fontSize = 21
        settings.syntaxColoring = false
        settings.cursor = 128
        settings.scrollAnchor = 4120
        settings.scrollOffset = 12.5
        settings.textOptions = [.continuousSpellChecking: false, .quoteSubstitution: true]
        try store.save(settings: settings)
        #expect(store.loadSettings() == settings)
    }

    @Test func fileNameIsDateThenHashThenMarkdown() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)  // 2026-11-30 00:53 UTC
        let utc = TimeZone(identifier: "UTC")!
        let names = (0..<200).map { _ in BufferStore.randomFileName(now: now, timeZone: utc) }
        for name in names {
            #expect(name.wholeMatch(of: /2026-11-30_[0-9a-f]{8}\.md/) != nil, "\(name)")
        }
        #expect(Set(names).count > 190)
    }

    @Test func fileNameUsesTheLocalDate() {
        let now = Date(timeIntervalSince1970: 1_796_054_000)  // 2026-11-30 15:53 UTC
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!       // already 1 December there
        #expect(BufferStore.randomFileName(now: now, timeZone: tokyo).hasPrefix("2026-12-01_"))
        #expect(BufferStore.randomFileName(now: now, timeZone: TimeZone(identifier: "UTC")!).hasPrefix("2026-11-30_"))
    }
}
