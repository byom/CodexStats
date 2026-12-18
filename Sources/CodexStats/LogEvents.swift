import CoreServices
import Foundation

/// Coalesce file events into a single bit on the main queue. Filesystem
/// notifications can be dropped, so the caller also polls metadata every 5s.
@MainActor
final class LogEvents {
    private let signal: Signal
    private var stream: FSEventStreamRef?

    private final class Signal {
        var dirty = false
    }

    init(root: URL) {
        signal = Signal()
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(signal).toOpaque(),
            retain:{ ptr in
                _ = Unmanaged<Signal>.fromOpaque(ptr!).retain()
                return ptr
            },release:{ ptr in Unmanaged<Signal>.fromOpaque(ptr!).release() },copyDescription:nil)
        let folders = ["sessions","archived_sessions","session_index.jsonl"].map {
            root.appendingPathComponent($0).path
        }
        // No recursive subscription to the rest of CODEX_HOME or its credentials.
        guard let created = FSEventStreamCreate(nil,{ _,ptr,_,_,_,_ in
            guard let ptr else { return }
            Unmanaged<Signal>.fromOpaque(ptr).takeUnretainedValue().dirty = true
        },&context,folders as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.35,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(created,.main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created); FSEventStreamRelease(created); return
        }
        stream = created
    }

    var changed: Bool { signal.dirty }
    func reset() { signal.dirty = false }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
