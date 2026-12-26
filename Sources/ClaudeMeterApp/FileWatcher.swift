import Foundation
import CoreServices

/// FSEvents-based watcher. Coalesces events (latency) and delivers changed paths
/// on a private utility queue. No polling; the kernel wakes us only on writes.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let paths: [String]
    private let latency: CFTimeInterval
    private let queue = DispatchQueue(label: "ClaudeMeter.fsevents", qos: .utility)
    let callback: @Sendable ([String]) -> Void

    init(paths: [String], latency: CFTimeInterval, callback: @escaping @Sendable ([String]) -> Void) {
        self.paths = paths
        self.latency = latency
        self.callback = callback
    }

    deinit { stop() }

    func start() {
        guard stream == nil, !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
            var changed: [String] = []
            changed.reserveCapacity(count)
            for item in array { if let s = item as? String { changed.append(s) } }
            if !changed.isEmpty { watcher.callback(changed) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, cb, &context, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}
