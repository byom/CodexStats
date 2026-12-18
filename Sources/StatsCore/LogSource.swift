import Foundation
import CryptoKit

/// Imported backups stay in place. Only derived statistics belong to this app.
extension Indexer {
    public enum SourceFailure: LocalizedError {
        case notCodex, unreadable, noFiles, noTurns, allFailed
        public var errorDescription: String? {
            switch self {
            case .notCodex: return "未找到 sessions 或 archived_sessions。请选择含有上述文件夹的备份目录。"
            case .unreadable: return "日志目录不可用，请检查磁盘连接和读取权限。"
            case .noFiles: return "该目录没有 .jsonl 或 .jsonl.zst 日志文件。"
            case .noTurns: return "日志中尚未找到任务记录。请检查是否选择了完整的会话备份。"
            case .allFailed: return "日志均未能解析，请检查文件是否复制完整。"
            }
        }
    }

    /// Resolve .codex, its parent, or a direct active/archive directory selection.
    public static func source(at selected: URL, local: Indexer = .local) throws -> Indexer {
        let fm = FileManager.default
        guard selected.isFileURL else { throw SourceFailure.notCodex }
        let directory = selected.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath:directory.path,isDirectory:&isDirectory),
              isDirectory.boolValue, fm.isReadableFile(atPath:directory.path) else { throw SourceFailure.unreadable }
        let folders = ["sessions","archived_sessions"]
        func containsLogs(_ candidate: URL) -> Bool {
            folders.contains { name in
                let path = candidate.appendingPathComponent(name)
                guard let rv = try? path.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else { return false }
                return rv.isDirectory == true && rv.isSymbolicLink != true
            }
        }
        let root: URL
        if containsLogs(directory) { root = directory }
        else if folders.contains(directory.lastPathComponent), containsLogs(directory.deletingLastPathComponent()) {
            root = directory.deletingLastPathComponent()
        } else {
            let hidden = directory.appendingPathComponent(".codex",isDirectory:true)
            guard (try? hidden.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true,
                  containsLogs(hidden) else { throw SourceFailure.notCodex }
            root = hidden
        }
        return source(root:root,local:local)
    }

    /// Restoring a disconnected volume must still let the user switch back to this Mac.
    public static func source(root: URL, local: Indexer = .local) -> Indexer {
        let directory = root.standardizedFileURL.resolvingSymlinksInPath()
        if local.root.standardizedFileURL.resolvingSymlinksInPath().path == directory.path { return local }
        let digest = SHA256.hash(data:Data(directory.path.utf8)).map { String(format:"%02x",$0) }.joined()
        let cache = local.cache.deletingLastPathComponent()
            .appendingPathComponent("imports",isDirectory:true)
            .appendingPathComponent(digest,isDirectory:true)
            .appendingPathComponent("usage-v1.sqlite")
        return Indexer(root:directory,cache:cache,imported:true)
    }
}

extension ScanResult {
    public func checkSource() throws {
        if report.files == 0 { throw Indexer.SourceFailure.noFiles }
        if report.failures == report.files { throw Indexer.SourceFailure.allFailed }
        if !sessions.contains(where:{ !$0.turns.isEmpty }) { throw Indexer.SourceFailure.noTurns }
    }
}

/// Paths from other operating systems are labels. They never resolve against this Mac.
public enum ProjectPath {
    public static func normalized(_ path: String) -> String {
        guard isWindows(path) else { return path }
        var raw = path.replacingOccurrences(of:"/",with:"\\")
        if raw.hasPrefix("\\\\?\\") || raw.hasPrefix("\\\\.\\") || raw.hasPrefix("\\??\\") {
            raw.removeFirst(4)
            if raw.prefix(4).lowercased() == "unc\\" { raw = "\\\\" + raw.dropFirst(4) }
        }
        let network = raw.hasPrefix("\\\\")
        let pieces = raw.split(separator:"\\",omittingEmptySubsequences:true).map(String.init)
        guard !pieces.isEmpty else { return path }
        var output = [String]()
        for item in pieces {
            if item == "." { continue }
            if item == ".." {
                if output.count > (network ? 2 : 1) { output.removeLast() }
                continue
            }
            output.append(item)
        }
        if !network, let first = output.first, first.hasSuffix(":") {
            output[0] = first.uppercased()
        }
        let prefix = network ? "\\\\" : ""
        let suffix = !network && output.count == 1 && output[0].hasSuffix(":") ? "\\" : ""
        return prefix + output.joined(separator:"\\") + suffix
    }

    static func isWindows(_ path:String) -> Bool {
        if path.hasPrefix("\\\\") || path.hasPrefix("//") || path.hasPrefix("\\??\\") { return true }
        let chars = Array(path.prefix(3))
        return chars.count == 3 && chars[0].isASCII && chars[0].isLetter &&
            chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
    }

    static func unify(_ sessions: inout [Session]) {
        // Windows normally resolves drive and UNC paths without regard for case.
        // Keep one readable spelling. Never fold macOS and WSL Linux paths.
        var paths = [String:String]()
        for i in sessions.indices where isWindows(sessions[i].directory) {
            let original = normalized(sessions[i].directory)
            let lower = original.lowercased()
            let key = lower.hasPrefix("\\\\wsl.localhost\\") || lower.hasPrefix("\\\\wsl$\\") ? original : lower
            if paths[key].map({ original < $0 }) ?? true { paths[key] = original }
            sessions[i].directory = key
        }
        for i in sessions.indices where isWindows(sessions[i].directory) {
            if let original = paths[sessions[i].directory] { sessions[i].directory = original }
        }
    }

    private static func components(_ path:String) -> [String] {
        let pieces = normalized(path).split(separator:isWindows(path) ? "\\" : "/").map(String.init)
        return pieces.isEmpty ? [path] : pieces
    }

    /// Use only as much parent context as needed to distinguish same-name projects.
    public static func labels(for paths:[String]) -> [String:String] {
        let all = Set(paths).map { (path:$0, parts:components($0)) }
            .sorted { $0.parts.reversed().lexicographicallyPrecedes($1.parts.reversed()) }
        var names = [String:String]()
        for (i, entry) in all.enumerated() {
            guard !entry.path.isEmpty else { names[entry.path] = "未指定项目"; continue }
            // Sorted leaf-first, the longest shared suffix is always next to us.
            var depth = 1
            for neighbor in [i-1,i+1] where all.indices.contains(neighbor) {
                var shared = 0
                for (a,b) in zip(entry.parts.reversed(), all[neighbor].parts.reversed()) {
                    if a != b { break }
                    shared += 1
                }
                depth = max(depth,shared+1)
            }
            let windows = isWindows(entry.path)
            if depth > entry.parts.count || (windows && depth == entry.parts.count) {
                names[entry.path] = normalized(entry.path)
            } else {
                names[entry.path] = entry.parts.suffix(depth).joined(separator:windows ? "\\" : "/")
            }
        }
        return names
    }
}
