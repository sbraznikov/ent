import Foundation
import Testing

@Suite struct FenceIndexTests {
    private func index(for text: String) -> FenceIndex {
        let string = text as NSString
        var index = FenceIndex()
        index.replace(lines: NSRange(location: 0, length: 0), delta: string.length,
                      fences: FenceIndex.fences(in: NSRange(location: 0, length: string.length), of: string))
        return index
    }

    @Test func findsFenceLines() {
        let text = "a\n```swift\ncode ``` inline\n```\n~~~\n    ```\n"
        #expect(index(for: text).starts == [2, 27, 31])
    }

    @Test func stateFollowsParity() {
        let text = "a\n```\ncode\n```\nb\n"
        let index = index(for: text)
        #expect(!index.isInFence(lineAt: 0))
        #expect(index.isInFence(lineAt: 6))   // code
        #expect(index.isInFence(lineAt: 11))  // closing fence starts inside
        #expect(!index.isInFence(lineAt: 15)) // b
    }

    @Test func editsShiftAndReplace() {
        // "a\n```\ncode\n```\nb\n" with "XY" typed into "code": the lines after move by 2.
        var index = index(for: "a\n```\ncode\n```\nb\n")
        let flipped = index.replace(lines: NSRange(location: 6, length: 7), delta: 2, fences: [])
        #expect(!flipped)
        #expect(index.starts == [2, 13])
        // Deleting the opening fence line flips everything below it.
        let flips = index.replace(lines: NSRange(location: 2, length: 0), delta: -4, fences: [])
        #expect(flips)
        #expect(index.starts == [9])
    }
}
