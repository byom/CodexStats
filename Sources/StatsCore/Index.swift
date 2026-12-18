import Foundation

public struct ScanReport: Sendable {
    public var files = 0, compressed = 0, cached = 0, resumed = 0, failures = 0
    public var bytes: Int64 = 0
    public var skipped = 0, orphanEnds = 0, duplicates = 0, detailedRecords = 0
    public var inherited = 0
    public var finished = Date()
    public var firstError: String?
    public init() {}
}
public struct ScanResult: Sendable {
    public var sessions: [Session]
    public var report: ScanReport
    public init(sessions: [Session], report: ScanReport) { self.sessions = sessions; self.report = report }
}

private extension Turn {
    var hasRequestUsage: Bool { !buckets.isEmpty && !isFallback }
}

public struct Indexer: Sendable {
    public let root: URL
    public let cache: URL
    public let imported: Bool
    private let decoded = DecodedSummaries()
    public init(root: URL, cache: URL, imported: Bool = false) {
        self.imported = imported
        self.root = root.standardizedFileURL; self.cache = cache
    }
    public static var local: Indexer {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath:$0) }
                ?? home.appendingPathComponent(".codex")
        let support = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        let dir = support.appendingPathComponent("Codex Stats")
        return Indexer(root:root,cache:dir.appendingPathComponent("usage-v1.sqlite"))
    }

    private struct Job: Sendable {
        var file: DiskFile
        var seed: Saved?
        func run() -> Output {
            let canResume: Bool
            if let s = seed, !file.compressed, s.node == file.node, s.size < file.size, s.cursor > 0,
               s.cursor == s.size, !s.signature.isEmpty, file.fingerprint(at:s.cursor) == s.signature {
                canResume = true
            } else { canResume = false }
            let parser = LogParser(seed: canResume ? seed!.fragment : Fragment(), expectedID:file.filenameID)
            do {
                try parser.read(file.url, from:canResume ? seed!.cursor : 0, through:file.size)
                return Output(file:file,fragment:parser.part,cursor:parser.offset,resumed:canResume,error:nil)
            } catch {
                let retained = seed.flatMap { old in
                    old.node == file.node && file.size >= old.size && canResume ? old.fragment : nil
                }
                return Output(file:file,fragment:retained,cursor:0,resumed:false,error:error.localizedDescription)
            }
        }
    }
    private struct Output: Sendable {
        var file: DiskFile
        var fragment: Fragment?
        var cursor: Int64
        var resumed: Bool
        var error: String?
    }

    public func scan(force: Bool = false, progress: @escaping @Sendable (Int,Int)->Void = {_,_ in}) async throws -> ScanResult {
        if imported, !FileManager.default.isReadableFile(atPath:root.path) {
            throw SourceFailure.unreadable
        }
        try StatsCache.validate(cache,outside:root)
        let files = try DiskFile.discover(root, imported:imported)
        if imported && files.isEmpty { throw SourceFailure.noFiles }
        let names = CodexDirectory.names(root, imported:imported)
        let store = force ? nil : try StatsCache(cache,decoded:decoded)
        let old = try store?.load() ?? [:]
        var rebuild = [Output]()
        var report = ScanReport()
        report.files = files.count
        report.compressed = files.filter(\.compressed).count
        report.bytes = files.reduce(0) { $0 + $1.size }
        var groups: [String:[(DiskFile,Fragment)]] = [:], work: [Job] = []
        for f in files {
            if let v = old[f.key], f.size == v.size && f.modified == v.modified && f.node == v.node && (f.compressed || v.cursor <= f.size) {
                groups[v.fragment.id,default:[]].append((f,v.fragment))
                report.cached += 1
            } else { work.append(Job(file:f,seed:old[f.key])) }
        }
        progress(report.cached,files.count)
        var done = report.cached
        try await withThrowingTaskGroup(of:Output.self) { group in
            var jobs = work.makeIterator()
            for _ in 0..<3 {
                if let job = jobs.next() { group.addTask(priority:.utility) { job.run() } }
            }
            while let result = try await group.next() {
                try Task.checkCancellation()
                if let job = jobs.next() { group.addTask(priority:.utility) { job.run() } }
                if let error = result.error {
                    report.failures += 1
                    if report.firstError == nil { report.firstError = error }
                }
                if let part = result.fragment {
                    if result.error == nil {
                        if let store { try store.save(result.file,part,cursor:result.cursor) }
                        else { rebuild.append(result) }
                        if result.resumed { report.resumed += 1 }
                    }
                    groups[part.id,default:[]].append((result.file,part))
                }
                done += 1
                if done % 3 == 0 || done == files.count { progress(done,files.count) }
            }
        }
        try Task.checkCancellation()
        if let store {
            try store.prune(keys:Set(files.map(\.key)))
        } else if !rebuild.isEmpty || files.isEmpty {
            try StatsCache.rebuild(cache,decoded:decoded) { fresh in
                for record in rebuild {
                    try Task.checkCancellation()
                    if let part = record.fragment {
                        try fresh.save(record.file,part,cursor:record.cursor)
                    }
                }
            }
        }
        var sessions: [Session] = []
        for (id, group) in groups {
            let fragments = group.sorted { a,b in a.0.modified == b.0.modified ? a.0.key > b.0.key : a.0.modified > b.0.modified }
            guard let (file, recent) = fragments.first else { continue }
            let meta = names[id]
            var turns: [String:Turn] = [:]
            for (_, part) in fragments {
                report.skipped += part.malformed; report.orphanEnds += part.skippedEnds
                report.detailedRecords += part.recordCount
                let firstRecord = part.turns.firstIndex { $0.hasRequestUsage }
                for (position, original) in part.turns.enumerated() {
                    var t = original
                    // In request-level logs a turn with only a token_count is often a
                    // cancelled fork echoing the parent's last usage, not a new request.
                    let completedLegacy = t.status == .completed && position < (firstRecord ?? 0)
                    if part.recordCount > 0 && t.isFallback && !completedLegacy {
                        t.buckets.removeAll()
                        t.isFallback = false
                    }
                    if let old = turns[t.id] {
                        // Copies can remain while Codex compresses, rotates, or archives a log.
                        // An old snapshot can include inherited usage and exceed the real request total.
                        let preferNew = t.hasRequestUsage != old.hasRequestUsage
                            ? t.hasRequestUsage : t.metrics.tokens.total > old.metrics.tokens.total
                        var best = preferNew ? t : old
                        let other = preferNew ? old : t
                        best.hasUserMessage = best.hasUserMessage || other.hasUserMessage
                        if let activity = other.lastActivity, activity > (best.lastActivity ?? best.start) {
                            best.lastActivity = activity
                        }
                        if best.duration == nil, other.duration != nil || (best.status == .open && other.status != .open) {
                            best.duration = other.duration; best.end = other.end
                            best.status = other.status; best.firstToken = other.firstToken
                            best.estimated = other.estimated
                        }
                        turns[t.id] = best; report.duplicates += 1
                    } else { turns[t.id] = t }
                }
            }
            let kind = meta?.source ?? recent.source
            let title = meta?.title ?? ""
            let fallback = "\(kind.rawValue) · \(id.suffix(6))"
            let directory = meta?.directory ?? ""
            sessions.append(Session(id:id,title:title.isEmpty ? fallback : title,
                                    directory: directory.isEmpty ? recent.directory : directory,
                                    kind:kind, archived:meta?.archived ?? file.archived,
                                    turns:turns.values.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start },
                                    files:fragments.map { $0.0.url }))
        }
        // Forks can replay complete parent turns including token_count snapshots.
        // A thread's own request records survive even if another thread shares the ID.
        let owners = Dictionary(grouping:sessions.indices.flatMap { index in
            sessions[index].turns.map { (id:$0.id, session:index, request:$0.hasRequestUsage, snapshot:$0.isFallback) }
        }, by:{ $0.id })
        var inherited: [Int:Set<String>] = [:]
        for (id, copies) in owners where copies.count > 1 {
            // LogParser's legacy-* keys are timestamp + local ordinal, never global identifiers.
            guard !id.isEmpty, !id.hasPrefix("legacy-") else { continue }
            let scored = copies.sorted { a,b in
                if a.request != b.request { return a.request }
                let left = sessions[a.session], right = sessions[b.session]
                if left.kind.main != right.kind.main { return left.kind.main }
                if a.snapshot != b.snapshot { return a.snapshot }
                let l = groups[left.id]?.compactMap { $0.1.firstDate }.min() ?? .distantFuture
                let r = groups[right.id]?.compactMap { $0.1.firstDate }.min() ?? .distantFuture
                if l != r { return l < r }
                return left.id < right.id
            }
            for copy in scored.dropFirst() where !copy.request && sessions[copy.session].kind == .child {
                inherited[copy.session,default:[]].insert(id)
            }
        }
        for (index, ids) in inherited {
            sessions[index].turns.removeAll { ids.contains($0.id) }
            report.inherited += ids.count
        }
        sessions.sort {
            let lhs = $0.turns.last?.start ?? .distantPast, rhs = $1.turns.last?.start ?? .distantPast
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        ProjectPath.unify(&sessions)
        report.finished = Date()
        return ScanResult(sessions:sessions,report:report)
    }

    // Deliberately outside the persistent index. This data is thrown away on leaving the detail page.
    public static func labels(for session: Session) -> [String:String] {
        var result = [String:String]()
        let allowed = Set(session.turns.map(\.id))
        for url in session.files {
            if Task.isCancelled { break }
            let reader = LogParser(labels:true,expectedID:session.id)
            // A log may have been replaced or rotated since discovery.
            guard (try? reader.read(url)) != nil, reader.part.id == session.id else { continue }
            for (turn,text) in reader.labels where allowed.contains(turn) && result[turn] == nil {
                result[turn] = text
            }
        }
        return result
    }
}
