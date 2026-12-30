import CoreServices
import Foundation

private func prismGitFSEventCallback(_ stream: ConstFSEventStreamRef,
                                     _ info: UnsafeMutableRawPointer?,
                                     _ count: Int,
                                     _ paths: UnsafeMutableRawPointer,
                                     _ flags: UnsafePointer<FSEventStreamEventFlags>,
                                     _ ids: UnsafePointer<FSEventStreamEventId>) {
    guard let info else { return }
    let watcher = Unmanaged<PrismGitWatcher>.fromOpaque(info).takeUnretainedValue()
    watcher.receiveEvents()
}

// One recursive file-system watcher for the worktree and Git metadata. Events
// are coalesced before asking the panel to refresh, avoiding work for every
// individual file write an agent makes.
final class PrismGitWatcher {
    private var stream: FSEventStreamRef?
    private var paths = [String]()
    private var pending: DispatchWorkItem?
    private let latency: TimeInterval
    private let onChange: () -> Void

    init(latency: TimeInterval = 0.18, onChange: @escaping () -> Void) {
        self.latency = latency
        self.onChange = onChange
    }

    deinit {
        pending?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func update(paths: [String]) {
        let unique = Array(Set(paths)).sorted()
        if unique == self.paths, stream != nil { return }
        stop()
        guard !unique.isEmpty else { return }
        self.paths = unique
        var context = FSEventStreamContext(version: 0,
                                           info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let createFlags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents |
                                                   kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(kCFAllocatorDefault,
                                                prismGitFSEventCallback,
                                                &context,
                                                unique as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                latency,
                                                createFlags) else {
            self.paths = []
            return
        }
        stream = created
        FSEventStreamSetDispatchQueue(created, DispatchQueue.main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            self.stream = nil
            self.paths = []
            return
        }
    }

    func stop() {
        pending?.cancel()
        pending = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        paths = []
    }

    fileprivate func receiveEvents() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.onChange()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + latency, execute: work)
    }
}
