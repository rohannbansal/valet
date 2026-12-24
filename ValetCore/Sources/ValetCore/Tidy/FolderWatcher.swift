import Foundation
import Synchronization

/// Notices new items at the top level of folders. A change inside a subfolder does not reach it: only the
/// folder's own listing changing does. Each folder is reported once after `quietPeriod` with no further change,
/// so a burst of files makes one call. `onChange` runs on a background queue.
public final class FolderWatcher: Sendable {
    /// `DispatchWorkItem` is thread-safe but not marked Sendable.
    private struct Pending: @unchecked Sendable {
        let item: DispatchWorkItem
    }

    private struct State {
        var sources: [DispatchSourceFileSystemObject] = []
        /// The call waiting out the quiet period, for each folder with one.
        var pending: [URL: Pending] = [:]
        var stopped = false
    }

    private let quietPeriod: DispatchTimeInterval
    private let onChange: @Sendable (URL) -> Void
    private let queue = DispatchQueue(label: "valet.folder-watcher")
    private let state = Mutex(State())

    /// A folder that cannot be opened is skipped.
    public init(folders: [URL], quietPeriod: Duration, onChange: @escaping @Sendable (URL) -> Void) {
        let parts = quietPeriod.components
        let nanoseconds = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
        self.quietPeriod = .nanoseconds(Int(clamping: max(0, nanoseconds)))
        self.onChange = onChange
        for folder in folders { watch(folder) }
    }

    deinit { stop() }

    /// Stops watching and drops any call still waiting. Safe to call more than once.
    public func stop() {
        let (sources, pending) = state.withLock { state -> ([DispatchSourceFileSystemObject], [Pending]) in
            state.stopped = true
            defer { state.sources = []; state.pending = [:] }
            return (state.sources, Array(state.pending.values))
        }
        for pending in pending { pending.item.cancel() }
        // Cancelling closes each file descriptor, in the cancel handler.
        for source in sources { source.cancel() }
    }

    private func watch(_ folder: URL) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: .write, queue: queue)
        // Weak, so the source's handler does not keep the watcher alive.
        source.setEventHandler { [weak self] in self?.changed(folder) }
        source.setCancelHandler { close(descriptor) }
        let added = state.withLock { state -> Bool in
            guard !state.stopped else { return false }
            state.sources.append(source)
            return true
        }
        if added { source.resume() } else { source.cancel() }
    }

    /// Runs on `queue`. Restarts the quiet period for this folder.
    private func changed(_ folder: URL) {
        let item = DispatchWorkItem { [weak self] in self?.quiet(folder) }
        // Scheduled before it is stored: `quiet` runs on this same serial queue, so never before this returns.
        queue.asyncAfter(deadline: .now() + quietPeriod, execute: item)
        state.withLock { state in
            state.pending[folder]?.item.cancel()
            state.pending[folder] = state.stopped ? nil : Pending(item: item)
            if state.stopped { item.cancel() }
        }
    }

    private func quiet(_ folder: URL) {
        let fire = state.withLock { state -> Bool in
            state.pending[folder] = nil
            return !state.stopped
        }
        if fire { onChange(folder) }
    }
}
