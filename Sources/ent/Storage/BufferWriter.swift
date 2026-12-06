import Foundation

/// Writes the buffer off the main thread. Saves are numbered by revision; while a write runs,
/// newer snapshots replace each other, so at most one write is running and at most one snapshot
/// (the newest) is waiting. `waitUntilIdle()` blocks until everything submitted is on disk.
///
/// A snapshot is the raw UTF-16 of the text: copying that is a memory copy on the main thread
/// (about 4 ms for 25 MB), and nothing is shared with the text storage while it keeps changing.
/// Turning it into UTF-8 happens here, on the writer's queue.
nonisolated final class BufferWriter: @unchecked Sendable {
    struct Result: Sendable {
        var revision: Int
        /// nil when the write succeeded.
        var error: String?
    }

    private let store: BufferStore
    private let queue = DispatchQueue(label: "ent.buffer-writer", qos: .utility)
    private let lock = NSLock()
    private var pending: (units: [UInt16], revision: Int)?
    private var draining = false
    private let onResult: @Sendable (Result) -> Void

    /// `onResult` runs on the writer's queue after every write.
    init(store: BufferStore, onResult: @escaping @Sendable (Result) -> Void) {
        self.store = store
        self.onResult = onResult
    }

    /// Queues `units` (UTF-16) to be written. A snapshot still waiting is dropped for this one.
    func submit(_ units: [UInt16], revision: Int) {
        let start: Bool = lock.withLock {
            pending = (units, revision)
            if draining { return false }
            draining = true
            return true
        }
        if start {
            queue.async { self.drain() }
        }
    }

    /// Blocks until every submitted snapshot has been written. For quitting.
    func waitUntilIdle() {
        queue.sync {}
    }

    private func drain() {
        while true {
            let job: (units: [UInt16], revision: Int)? = lock.withLock {
                let job = pending
                pending = nil
                if job == nil { draining = false }
                return job
            }
            guard let job else { return }
            do {
                try store.save(text: String(decoding: job.units, as: UTF16.self))
                onResult(Result(revision: job.revision, error: nil))
            } catch {
                onResult(Result(revision: job.revision, error: error.localizedDescription))
            }
        }
    }
}
