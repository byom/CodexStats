import Foundation

/// Read-only change detection. Take the stamp *before* a scan so an append
/// racing the scan is picked up on the next poll even if a notification is lost.
public struct LogStamp: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        let bytes: Int64
        let modified: Double
        let node: Int64
    }
    private var files = [String:Entry]()

    public static func read(_ source: Indexer) async -> Self? {
        do {
            var stamp = Self()
            let logs = try DiskFile.discover(source.root,imported:source.imported)
            stamp.files.reserveCapacity(logs.count + 3)
            for file in logs {
                try Task.checkCancellation()
                stamp.files[file.key] = Entry(bytes:file.size,modified:file.modified,node:file.node)
            }
            let fm = FileManager.default
            for name in try fm.contentsOfDirectory(atPath:source.root.path) {
                guard name == "session_index.jsonl" || (name.hasPrefix("state_") &&
                    (name.hasSuffix(".sqlite") || name.hasSuffix(".sqlite-wal"))) else { continue }
                let path = source.root.appendingPathComponent(name).path
                guard let attrs = try? fm.attributesOfItem(atPath:path),
                      attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                stamp.files[name] = Entry(bytes:(attrs[.size] as? NSNumber)?.int64Value ?? 0,
                                          modified:(attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                                          node:(attrs[.systemFileNumber] as? NSNumber)?.int64Value ?? 0)
            }
            return stamp
        } catch { return nil }
    }
}
