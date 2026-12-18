import Foundation
import SQLite3
import CryptoKit
import Darwin

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class SQLite {
    private var db: OpaquePointer?
    init(_ file: URL, readOnly: Bool, immutable: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let address = immutable ? file.absoluteString + "?mode=ro&immutable=1" : file.path
        let mode = flags | SQLITE_OPEN_FULLMUTEX | (immutable ? SQLITE_OPEN_URI : 0)
        let code = sqlite3_open_v2(address, &db, mode, nil)
        guard code == SQLITE_OK else {
            let reason = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开文件"
            sqlite3_close(db); db = nil
            throw LogError.database(reason, code:code)
        }
        sqlite3_busy_timeout(db, 2000)
        try run("PRAGMA trusted_schema = OFF")
        if readOnly { try run("PRAGMA query_only = ON") }
    }
    deinit { sqlite3_close(db) }
    func run(_ sql: String, _ args: [Any] = [], row: ((OpaquePointer) -> Void)? = nil) throws {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw failure }
        defer { sqlite3_finalize(query) }
        for (i, arg) in args.enumerated() {
            let j = Int32(i+1)
            let result: Int32
            switch arg {
            case let n as Int64: result = sqlite3_bind_int64(query,j,n)
            case let d as Double: result = sqlite3_bind_double(query,j,d)
            case let d as Data: result = d.withUnsafeBytes { sqlite3_bind_blob(query,j,$0.baseAddress,Int32(d.count),transient) }
            case let s as String: result = sqlite3_bind_text(query,j,s,-1,transient)
            default: result = sqlite3_bind_null(query,j)
            }
            if result != SQLITE_OK { throw failure }
        }
        while true {
            let rc = sqlite3_step(query)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw failure }
            row?(query)
        }
    }
    var failure: LogError { .database(String(cString: sqlite3_errmsg(db)), code:sqlite3_errcode(db)) }
    static func text(_ q: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(q,i).map { String(cString:$0) } ?? ""
    }
}

struct DirectoryEntry {
    var title: String = ""
    var archived: Bool?
    var source: SourceKind?
    var directory: String = ""
}

enum CodexDirectory {
    private static func ordinary(_ url: URL) -> Bool {
        guard let rv = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { return false }
        return rv.isRegularFile == true && rv.isSymbolicLink != true
    }

    static func names(_ root: URL, imported: Bool = false) -> [String:DirectoryEntry] {
        var map: [String:DirectoryEntry] = [:]
        let fm = FileManager.default
        let index = root.appendingPathComponent("session_index.jsonl")
        // Names are resolved in memory, separately from the stats index.
        if ordinary(index), let data = try? Data(contentsOf:index, options:.mappedIfSafe) {
            for line in data.split(separator:10) {
                if let j = try? JSONSerialization.jsonObject(with:line) as? JSON, let id = j.string("id"),
                   let title = j.string("thread_name"), !title.isEmpty {
                    map[id] = DirectoryEntry(title: clean(title))
                }
            }
        }
        let files = (try? fm.contentsOfDirectory(atPath:root.path)) ?? []
        let states = files.filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
            .sorted { $0.compare($1, options:.numeric) == .orderedDescending }
        guard let name = states.first else { return map }
        let original = root.appendingPathComponent(name)
        guard ordinary(original) else { return map }
        let wal = URL(fileURLWithPath: original.path + "-wal")
        var scratch: URL?
        defer { if let scratch { try? fm.removeItem(at:scratch) } }
        var database = original
        // A read-only SQLite connection can still create a shared memory sidecar.
        // Never let SQLite create anything next to a database in a selected folder.
        if imported && ordinary(wal) {
            let folder = fm.temporaryDirectory.appendingPathComponent("codex-stats-import-" + UUID().uuidString)
            do {
                try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                scratch = folder
                database = folder.appendingPathComponent("state.sqlite")
                try fm.copyItem(at:original,to:database)
                try fm.copyItem(at:wal,to:folder.appendingPathComponent("state.sqlite-wal"))
            } catch { return map }
        }
        guard let db = try? SQLite(database,readOnly:true,immutable:imported && scratch == nil) else { return map }
        var columns = Set<String>()
        try? db.run("PRAGMA table_info(threads)") { columns.insert(SQLite.text($0,1)) }
        let fields = ["id","name","title","cwd","thread_source","archived"].map { columns.contains($0) ? $0 : "NULL" }.joined(separator:",")
        try? db.run("SELECT \(fields) FROM threads") { q in
            let id = SQLite.text(q,0)
            if id.isEmpty { return }
            let title = [SQLite.text(q,1), map[id]?.title ?? "", SQLite.text(q,2)].first { !$0.isEmpty } ?? ""
            let kind = SQLite.text(q,4)
            map[id] = DirectoryEntry(title: clean(title),
                                     archived: sqlite3_column_type(q,5) == SQLITE_NULL ? nil : sqlite3_column_int(q,5) != 0,
                                     source: kind.isEmpty ? nil : .parse(kind), directory: SQLite.text(q,3))
        }
        return map
    }
    static func clean(_ s: String) -> String {
        String(s.prefix(300)).split(whereSeparator: \.isWhitespace).joined(separator:" ")
    }
}

struct DiskFile: Sendable {
    var url: URL
    var key: String
    var size: Int64
    var modified: Double
    var node: Int64
    var archived: Bool
    var compressed: Bool { url.pathExtension.lowercased() == "zst" }
    var filenameID: String? {
        let name = url.lastPathComponent
        guard name.hasPrefix("rollout-"), name.count >= 64 else { return nil }
        let k = String(name.dropFirst(28).prefix(36))
        return UUID(uuidString:k) == nil ? nil : k
    }
    static func discover(_ root: URL, imported: Bool = false) throws -> [DiskFile] {
        let fm = FileManager.default
        var results: [DiskFile] = [], located = false
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
        for dir in ["sessions","archived_sessions"] {
            let base = root.appendingPathComponent(dir)
            guard fm.fileExists(atPath:base.path) else { continue }
            if imported {
                let rv = try base.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard rv.isDirectory == true, rv.isSymbolicLink != true else { continue }
            }
            located = true
            var aborted = false
            guard let entries = fm.enumerator(at: base, includingPropertiesForKeys:Array(keys), options:[.skipsHiddenFiles],
                                              errorHandler:{ _,_ in aborted = true; return true }) else { throw LogError.read }
            for case let url as URL in entries {
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") else { continue }
                let rv = try url.resourceValues(forKeys:keys)
                guard rv.isRegularFile == true, rv.isSymbolicLink != true else { continue }
                let attrs = try fm.attributesOfItem(atPath:url.path)
                let inode = (attrs[.systemFileNumber] as? NSNumber)?.int64Value ?? 0
                let key = String(url.path.dropFirst(root.path.count))
                results.append(DiskFile(url:url, key:key, size:Int64(rv.fileSize ?? 0),
                                        modified:rv.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                        node:inode, archived:dir=="archived_sessions"))
            }
            if aborted { throw LogError.read }
        }
        if !located && imported { throw Indexer.SourceFailure.notCodex }
        guard located else { throw LogError.missingFolder }
        return results.sorted { $0.modified > $1.modified }
    }

    // Check both ends of the indexed prefix before resuming from a saved line boundary.
    func fingerprint(at end: Int64) -> Data? {
        guard !compressed, end > 0, let handle = try? FileHandle(forReadingFrom:url) else { return nil }
        defer { try? handle.close() }
        do {
            let n = Int(min(2048,end))
            var data = try handle.read(upToCount:n) ?? Data()
            try handle.seek(toOffset:UInt64(end-Int64(n)))
            data += try handle.read(upToCount:n) ?? Data()
            guard data.count == n*2 else { return nil }
            return Data(SHA256.hash(data:data))
        } catch { return nil }
    }
}

struct Saved: Sendable {
    var size: Int64
    var modified: Double
    var node: Int64
    var cursor: Int64
    var signature: Data
    var fragment: Fragment
}

// NSCache is thread-safe. Boxes hold only immutable value snapshots. Keying on
// the exact bytes from SQLite keeps rebuilds and concurrent updates coherent.
final class DecodedSummaries: @unchecked Sendable {
    private final class Box {
        let part: Fragment
        init(_ part: Fragment) { self.part = part }
    }
    private let entries = NSCache<NSData,Box>()
    init() {
        entries.totalCostLimit = 24 * 1024 * 1024
        entries.countLimit = 8_192
    }
    private func key(_ bytes: Data) -> NSData { Data(SHA256.hash(data:bytes)) as NSData }
    func decode(_ bytes: Data, decoder: PropertyListDecoder) -> Fragment? {
        let hash = key(bytes)
        if let hit = entries.object(forKey:hash) { return hit.part }
        guard let part = try? decoder.decode(Fragment.self,from:bytes) else { return nil }
        entries.setObject(Box(part),forKey:hash,cost:bytes.count)
        return part
    }
    func insert(_ part: Fragment, for bytes: Data) {
        entries.setObject(Box(part),forKey:key(bytes),cost:bytes.count)
    }
}

final class StatsCache {
    private let decoded: DecodedSummaries
    private let db: SQLite
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
    private static let schema: Int32 = 5 // per-turn activity, label availability, numeric milliseconds
    private static let suffixes = ["", "-wal", "-shm", "-journal"]

    static func validate(_ url: URL, outside root: URL) throws {
        let source = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map { $0.lowercased() }
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .pathComponents.map { $0.lowercased() }
        if !url.isFileURL || (parent.starts(with:source) &&
            (parent.count == source.count || ["sessions","archived_sessions"].contains(parent[source.count]))) {
            throw LogError.database("统计索引不能放在会话或元数据目录内。")
        }
    }

    // Never follow links for an application-owned cache, including its sidecars.
    private static func regular(_ path: String, directory: Bool = false) throws -> stat? {
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT { return nil }
            throw LogError.database("无法检查本地索引，请检查目录权限。")
        }
        guard directory ? (st.st_mode & S_IFMT == S_IFDIR) :
            (st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1) else {
            throw LogError.database("统计索引不能指向链接或特殊文件。")
        }
        return st
    }

    private static func check(_ url: URL, verify: Bool) throws {
        _ = try regular(url.deletingLastPathComponent().path,directory:true)
        for suffix in suffixes.dropFirst() { _ = try regular(url.path + suffix) }
        guard try regular(url.path) != nil else { return }
        // A writer may discard damaged WAL files on open. Inspect with a reader first.
        // A leftover rollback journal can make even SELECT try to write. Probe the
        // main file without recovery first and leave any necessary replay to SQLite
        // when opening the validated cache for writing.
        let journal = try regular(url.path + "-journal") != nil
        let probe = try SQLite(url,readOnly:true,immutable:journal)
        var unexpected = false
        try probe.run("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'") {
            if SQLite.text($0,0) != "log_index" { unexpected = true }
        }
        guard !unexpected else { throw LogError.database("目标文件不属于 Codex Stats。") }
        if verify {
            var invalid = false
            try probe.run("PRAGMA quick_check(1)") { if SQLite.text($0,0) != "ok" { invalid = true } }
            if invalid { throw LogError.database("索引完整性检查失败。",code:SQLITE_CORRUPT) }
        }
    }

    init(_ url: URL, verify: Bool = false, decoded: DecodedSummaries) throws {
        self.decoded = decoded
        let fm = FileManager.default, parent = url.deletingLastPathComponent()
        try Self.check(url,verify:verify)
        try fm.createDirectory(at:parent, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        db = try SQLite(url,readOnly:false)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        try db.run("PRAGMA journal_mode=WAL")
        try db.run("PRAGMA synchronous=NORMAL")
        var version: Int32 = 0
        try db.run("PRAGMA user_version") { version = sqlite3_column_int($0,0) }
        if version != Self.schema {
            try db.run("BEGIN IMMEDIATE")
            try db.run("DROP TABLE IF EXISTS log_index")
            try db.run("PRAGMA user_version = \(Self.schema)")
        }
        try db.run(Self.createIndex)
        if version != Self.schema { try db.run("COMMIT") }
        encoder.outputFormat = .binary
    }

    private static let createIndex = """
        CREATE TABLE IF NOT EXISTS log_index (
          file TEXT PRIMARY KEY, size INTEGER, modified REAL, inode INTEGER, cursor INTEGER, signature BLOB, summary BLOB)
        """

    // Only a manual rebuild may isolate a damaged DB. Parsing finishes before this
    // transaction, so cancellation or a failed source scan cannot move the index.
    static func rebuild(_ url: URL, decoded: DecodedSummaries, populate: (StatsCache) throws -> Void) throws {
        func write() throws {
            let store = try StatsCache(url,verify:true,decoded:decoded)
            try store.db.run("BEGIN IMMEDIATE")
            do {
                try store.db.run("DROP TABLE IF EXISTS log_index")
                try store.db.run(createIndex)
                try populate(store)
                try Task.checkCancellation()
                try store.db.run("COMMIT")
            } catch {
                try? store.db.run("ROLLBACK")
                throw error
            }
        }
        let original = try regular(url.path)
        do { try write() }
        catch LogError.database(_, let code) where original != nil && (code == SQLITE_NOTADB || code == SQLITE_CORRUPT) {
            try Task.checkCancellation()
            try quarantine(url,original:original!)
            try write()
        }
    }

    private static func quarantine(_ url: URL, original: stat) throws {
        let fm = FileManager.default, path = url.path
        _ = try regular(url.deletingLastPathComponent().path,directory:true)
        let backup = path + ".corrupt-" + UUID().uuidString
        let busy = LogError.database("索引正被使用或已经变更，请稍后再试。",code:SQLITE_BUSY)
        var handles = [String:Int32]()
        defer { for fd in handles.values { close(fd) } }
        for suffix in suffixes {
            guard let before = try regular(path+suffix) else { continue }
            // On Darwin O_EXLOCK conflicts with SQLite's byte-range locks too.
            let fd = open(path+suffix,O_RDWR | O_EXLOCK | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { throw busy }
            handles[suffix] = fd
            var current = stat()
            guard fstat(fd,&current) == 0, current.st_nlink == 1,
                  current.st_ino == before.st_ino, current.st_dev == before.st_dev else { throw busy }
            if suffix.isEmpty {
                guard current.st_ino == original.st_ino, current.st_dev == original.st_dev,
                      current.st_size == original.st_size,
                      current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
                      current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec else { throw busy }
            }
        }
        guard handles[""] != nil else { throw busy }
        var moved = [String]()
        do {
            for suffix in suffixes where handles[suffix] != nil {
                try fm.moveItem(atPath:path+suffix,toPath:backup+suffix)
                moved.append(suffix)
            }
        } catch {
            for suffix in moved.reversed() where !fm.fileExists(atPath:path+suffix) {
                try? fm.moveItem(atPath:backup+suffix,toPath:path+suffix)
            }
            throw error
        }
    }
    func load() throws -> [String:Saved] {
        var all: [String:Saved] = [:]
        try db.run("SELECT file,size,modified,inode,cursor,signature,summary FROM log_index") { q in
            func blob(_ col: Int32) -> Data {
                guard let bytes = sqlite3_column_blob(q,col) else { return Data() }
                return Data(bytes:bytes,count:Int(sqlite3_column_bytes(q,col)))
            }
            guard let f = self.decoded.decode(blob(6),decoder:self.decoder) else { return }
            all[SQLite.text(q,0)] = Saved(size:sqlite3_column_int64(q,1),modified:sqlite3_column_double(q,2),
                                         node:sqlite3_column_int64(q,3),cursor:sqlite3_column_int64(q,4),signature:blob(5),fragment:f)
        }
        return all
    }
    func save(_ f: DiskFile, _ part: Fragment, cursor: Int64) throws {
        let data = try encoder.encode(part)
        let signature = f.fingerprint(at:cursor) ?? Data()
        try db.run("INSERT OR REPLACE INTO log_index VALUES(?,?,?,?,?,?,?)",
                   [f.key,f.size,f.modified,f.node,cursor,signature,data])
        decoded.insert(part,for:data)
    }
    func prune(keys: Set<String>) throws {
        var obsolete: [String] = []
        try db.run("SELECT file FROM log_index") { q in
            let k = SQLite.text(q,0)
            if !keys.contains(k) { obsolete.append(k) }
        }
        for key in obsolete { try db.run("DELETE FROM log_index WHERE file=?", [key]) }
    }
}
