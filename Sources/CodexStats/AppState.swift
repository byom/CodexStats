import AppKit
import SwiftUI
import Observation
import StatsCore
import CryptoKit

enum Page: String, CaseIterable {
    case overview = "用量概览"
    case sessions = "会话记录"
    case projects = "项目统计"
    case models = "模型用量"
    case settings = "数据与计价"
    // Appended to preserve the original ⌘1–5 shortcuts.
    case monitor = "实时监控"
    static let sidebar: [Page] = [.overview,.monitor,.sessions,.projects,.models]

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .monitor: return "waveform.path.ecg"
        case .sessions: return "bubble.left.and.bubble.right"
        case .projects: return "folder"
        case .models: return "cpu"
        case .settings: return "slider.horizontal.3"
        }
    }
}

enum Order: String, CaseIterable {
    case recent = "最近活动"
    case turns = "轮次"
    case duration = "执行耗时"
    case tokens = "Token"
    case cost = "API 估算"
    static func forMetric(_ m: Metric) -> Order {
        switch m { case .duration: return .duration; case .tokens: return .tokens; case .cost: return .cost }
    }
    func value(_ r: SessionRow) -> Double {
        switch self {
        case .recent: return r.latest.timeIntervalSince1970
        case .turns: return Double(r.turns.count)
        case .duration: return r.metrics.timed == 0 ? -1 : Double(r.metrics.milliseconds)
        case .tokens: return r.metrics.measured == 0 ? -1 : Double(r.metrics.tokens.total)
        case .cost: return r.metrics.cost ?? -1
        }
    }
}

@Observable @MainActor
final class AppState {
    var page: Page = .overview
    var sessions: [Session] = [] {
        didSet {
            for s in sessions {
                if aliases[s.id] == nil { aliases[s.id] = aliases.count + 1 }
                if projectAliases[s.directory] == nil { projectAliases[s.directory] = projectAliases.count + 1 }
            }
        }
    }
    @ObservationIgnored private var aliases: [String:Int] = [:]
    @ObservationIgnored private var projectAliases: [String:Int] = [:]
    var dashboard = Dashboard([],query:Query())
    var query = Query() {
        didSet {
            guard query != oldValue else { return }
            if query.period != oldValue.period || query.custom != oldValue.custom { focusHour = nil }
            if !installing {
                rebuild()
                persistQuery()
            }
        }
    }
    var focusHour: Date?
    var metric: Metric = .duration
    var privacy = false {
        didSet {
            if persist { defaults.set(privacy,forKey:"maskTitles") }
            search = ""
            if privacy { labels.removeAll() }
            loadLabels()
        }
    }
    var search = ""
    var order: Order = .recent
    var descending = true
    var selected: String?
    var entire = false
    var expanded: String?
    var monitorAnchor: String?
    var labels: [String:String] = [:]
    var readingLabels = false
    var report: ScanReport?
    var busy = false
    var scanned = 0
    var count = 0
    var error: String?
    var now = Date()
    var showDate = false
    var showScope = false
    var showProject = false
    private(set) var indexer: Indexer
    private let local: Indexer
    private(set) var switching = false
    private(set) var selectionError: String?
    @ObservationIgnored private var projectNames = [String:String]()
    @ObservationIgnored private var previousQuery = Query()
    @ObservationIgnored private var labelRead: Task<Void,Never>?
    private(set) var live = LiveSnapshot()
    private(set) var automatic = true
    private(set) var foreground = false
    private(set) var pausedAt: Date?
    @ObservationIgnored private var backgroundAt: Date?
    @ObservationIgnored private var pinHashes = Set<String>()
    @ObservationIgnored private var keys = [String:String]()
    @ObservationIgnored private var events: LogEvents?
    @ObservationIgnored private var loop: Task<Void,Never>?
    @ObservationIgnored private var passiveRead: Task<Void,Never>?
    @ObservationIgnored private var probing = false
    @ObservationIgnored private var stamp: LogStamp?
    @ObservationIgnored private var lastAttempt: ContinuousClock.Instant?
    @ObservationIgnored private var lastProbe: ContinuousClock.Instant?
    @ObservationIgnored private var retryAfter: ContinuousClock.Instant?
    @ObservationIgnored private var installing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var persist: Bool
    @ObservationIgnored var rendering = false

    init(persist: Bool = true, local: Indexer = .local, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.persist = persist
        self.local = local
        indexer = local
        if persist {
            automatic = !defaults.bool(forKey:"pauseAutomaticRefresh")
            if !automatic { pausedAt = now }
            pinHashes = Set(defaults.stringArray(forKey:"pinnedSessionHashes") ?? [])
            privacy = defaults.bool(forKey:"maskTitles")
            var q = Query()
            q.includeArchived = !defaults.bool(forKey:"hideArchive")
            q.scope = Scope(rawValue:defaults.string(forKey:"scope") ?? "") ?? .main
            if let p = Period(rawValue:defaults.string(forKey:"range") ?? ""), p != .custom { q.period = p }
            previousQuery = q
            if let folder = defaults.string(forKey:"importedLogRoot"), folder.hasPrefix("/") {
                indexer = Indexer.source(root:URL(fileURLWithPath:folder),local:local)
                q = Query()
                q.period = .all
            }
            query = q
        }
    }

    var detail: SessionRow? {
        guard let id = selected else { return nil }
        if entire {
            guard let s = sessions.first(where:{ $0.id == id }), !s.turns.isEmpty else { return nil }
            return SessionRow(s)
        }
        return rowsByHour.first(where:{ $0.id == id })
    }

    func rebuild(_ prepared: Dashboard? = nil) {
        if dashboard.days.calendar.timeZone != Calendar.current.timeZone { focusHour = nil }
        dashboard = prepared ?? Dashboard(sessions,query:query,now:now)
        if let hour = focusHour, !dashboard.days.contains(hour) { focusHour = nil }
        if selected != nil {
            if let row = detail {
                if let expanded, !row.turns.contains(where:{ $0.id == expanded }) { self.expanded = nil }
            } else { back() }
        }
        projectNames = ProjectPath.labels(for: dashboard.availableProjects)
    }

    private func persistQuery() {
        if persist && !indexer.imported {
            defaults.set(!query.includeArchived,forKey:"hideArchive")
            defaults.set(query.scope.rawValue,forKey:"scope")
            defaults.set(query.period.rawValue,forKey:"range")
        }
    }

    func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Codex 日志目录"
        panel.message = "选择 Windows 备份目录、.codex、sessions 或 archived_sessions。会话只读，原文件留在原处。"
        panel.prompt = "读取日志"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let folder = panel.url {
            Task { await useFolder(folder) }
        }
    }

    func useFolder(_ folder:URL) async {
        guard !busy else { return }
        do {
            let candidate = try Indexer.source(at:folder,local:local)
            await load(candidate,force:false,selecting:true)
        } catch {
            selectionError = (error as? Indexer.SourceFailure)?.errorDescription ?? "日志目录不可用，请检查文件访问权限。"
        }
    }

    func useLocal() async { await load(local,force:false,selecting:true) }
    func refresh(force: Bool = false) async { await load(indexer,force:force,selecting:false) }

    private func changeSource(_ source: Indexer) {
        if !indexer.imported { previousQuery = query }
        back()
        aliases = [:]; projectAliases = [:]; search = ""; focusHour = nil
        order = .recent; descending = true
        indexer = source
        keys.removeAll()
        monitorAnchor = nil
        stamp = nil; retryAfter = nil
        restartMonitoring()
        if persist {
            if source.imported { defaults.set(source.root.path,forKey:"importedLogRoot") }
            else { defaults.removeObject(forKey:"importedLogRoot") }
        }
    }

    private func load(_ source:Indexer,force:Bool,selecting:Bool,passive:Bool = false,probe:LogStamp? = nil) async {
        if busy || rendering { return }
        let different = source.cache != indexer.cache || source.root != indexer.root
        if !passive {
            busy = true
            if let pending = passiveRead { pending.cancel(); await pending.value }
            scanned = 0; count = 0; switching = selecting
            selectionError = nil
            if !selecting && report == nil { error = nil }
        }
        defer { if !passive { busy = false; switching = false } }
        let mark: LogStamp?
        if passive { mark = probe } else { mark = await LogStamp.read(source) }
        do {
            try Task.checkCancellation()
            lastAttempt = .now
            let result = try await source.scan(force:force) { [weak self] done, total in
                guard !passive else { return }
                Task { @MainActor in
                    guard let self, self.busy else { return }
                    self.count = total; self.scanned = max(self.scanned,done)
                }
            }
            try Task.checkCancellation()
            if result.report.files > 0 && result.report.failures == result.report.files {
                throw Indexer.SourceFailure.allFailed
            }
            if source.imported { try result.checkSource() }
            let firstRead = report == nil || different
            let timestamp = result.report.finished
            let previous = query
            var q = different && !source.imported ? previousQuery : query
            if source.imported && firstRead {
                q = Query(now:timestamp); q.period = .all
                if !result.sessions.contains(where:{ $0.kind.main && !$0.turns.isEmpty }) { q.scope = .all }
            }
            if let path = q.project, !result.sessions.contains(where:{ $0.directory == path && q.scope.includes($0.kind) && (q.includeArchived || !$0.archived) }) {
                q.project = nil
            }
            let filters = q
            let prepared = await Task.detached(priority:.utility) {
                Dashboard(result.sessions,query:filters,now:timestamp)
            }.value
            try Task.checkCancellation()
            if passive && (busy || !automatic || source.root != indexer.root) { return }
            // A filter may have changed on the UI thread during aggregation.
            let reuse = different || previous == query
            if !reuse { q = query }
            let oldMessages = selected.flatMap { id in
                sessions.first(where:{ $0.id == id })?.turns.filter(\.hasUserMessage).map(\.id)
            }
            if different { changeSource(source) }
            error = nil
            sessions = result.sessions; now = timestamp
            report = result.report
            stamp = mark
            retryAfter = result.report.failures > 0 ? .now.advanced(by:.seconds(30)) : nil
            if !automatic { pausedAt = timestamp }
            if query != q {
                installing = true; query = q; installing = false
                persistQuery()
            }
            rebuild(reuse ? prepared : nil)
            rebuildLive(at:timestamp)
            if let selected {
                let messages = sessions.first(where:{ $0.id == selected })?.turns.filter(\.hasUserMessage).map(\.id)
                // The input may be flushed after task_started. Read it once on
                // arrival, not for every new token in the same large transcript.
                if !passive || oldMessages != messages {
                    loadLabels()
                }
            }
            if selecting { go(.overview) }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            // Keep arbitrary filesystem paths and OS details out of warnings,
            // including when the privacy toggle is changed after a failed read.
            let message = (error as? Indexer.SourceFailure)?.errorDescription ??
                "未能读取统计数据。请检查日志目录和索引权限，或在「数据与计价」重新建立索引。"
            if selecting && different && !source.imported {
                changeSource(local)
                sessions = []; report = nil
                query = previousQuery
                rebuild()
                self.error = message
                go(.settings)
            } else if selecting { selectionError = message }
            else { self.error = message }
            if !selecting || (different && !source.imported) {
                stamp = mark
                retryAfter = .now.advanced(by:.seconds(30))
            }
            rebuildLive(at:displayTime)
        }
    }

    // Store only a digest. Reusing a thread ID in a backup must not pin its local copy.
    private func pinKey(_ id: String) -> String {
        if let existing = keys[id] { return existing }
        let data = Data((indexer.root.path + "\0" + id).utf8)
        let hash = Data(SHA256.hash(data:data)).base64EncodedString()
        keys[id] = hash
        return hash
    }
    private func rebuildLive(at time: Date) {
        let pinned = pinHashes.isEmpty ? [] : Set(sessions.compactMap { pinHashes.contains(pinKey($0.id)) ? $0.id : nil })
        live = LiveSnapshot(sessions,pinned:pinned,at:time)
    }
    func isPinned(_ id: String) -> Bool {
        live.rows.contains { $0.id == id && $0.pinned }
    }
    func togglePin(_ id: String) {
        let key = pinKey(id)
        if !pinHashes.insert(key).inserted { pinHashes.remove(key) }
        if persist { defaults.set(pinHashes.sorted(),forKey:"pinnedSessionHashes") }
        rebuildLive(at:displayTime)
    }
    func openLive(_ item: LiveActivity) {
        selected = item.id; entire = true; expanded = item.turn.id
        loadLabels()
    }

    var frozenTime: Date? {
        if error != nil { return report?.finished ?? now }
        if let pausedAt { return pausedAt }
        if rendering { return now }
        if !foreground { return backgroundAt ?? now }
        return nil
    }
    var displayTime: Date { frozenTime ?? Date() }

    func toggleRefresh() {
        automatic.toggle()
        pausedAt = automatic ? nil : Date()
        if persist { defaults.set(!automatic,forKey:"pauseAutomaticRefresh") }
        rebuildLive(at:displayTime)
        restartMonitoring()
    }

    func setForeground(_ enabled: Bool) {
        guard foreground != enabled else { return }
        backgroundAt = enabled ? nil : Date()
        foreground = enabled
        restartMonitoring()
    }

    private func restartMonitoring() {
        loop?.cancel(); loop = nil; events = nil
        passiveRead?.cancel()
        guard foreground, automatic, !rendering else { return }
        events = LogEvents(root:indexer.root)
        lastProbe = nil
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.pulse()
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
    }

    private func pulse() async {
        guard foreground, automatic, !rendering, !busy else { return }
        if let change = live.nextTransition, displayTime > change { rebuildLive(at:displayTime) }
        if NSApp.modalWindow != nil || showDate || showProject || showScope { return }
        let event = events?.changed == true && (lastAttempt?.duration(to:.now) ?? .seconds(5)) >= .milliseconds(4900)
        if !event, let lastProbe, lastProbe.duration(to:.now) < .milliseconds(4900) { return }
        await checkForChanges()
    }

    // Poll even when no filesystem events arrive (network shares, missing directories, dropped events).
    func checkForChanges(at instant: ContinuousClock.Instant = .now) async {
        guard !busy, !probing, automatic, !rendering else { return }
        probing = true
        defer { probing = false }
        lastProbe = .now
        events?.reset()
        let source = indexer
        let candidate = await LogStamp.read(source)
        guard !Task.isCancelled, !busy, automatic, source.root == indexer.root else { return }
        if candidate == stamp {
            if let retryAfter {
                if instant < retryAfter { return }
            } else if candidate != nil && error == nil {
                let today = Date()
                let newZone = dashboard.days.calendar.timeZone != Calendar.current.timeZone
                if newZone || !Calendar.current.isDate(now,inSameDayAs:today) {
                    if newZone { focusHour = nil }
                    now = today; rebuild()
                }
                return
            }
        }
        let request = Task { [weak self] in
            guard let self else { return }
            await self.load(source,force:false,selecting:false,passive:true,probe:candidate)
        }
        passiveRead = request
        await request.value
        passiveRead = nil
    }

    func go(_ page: Page, keepProject: Bool = true) {
        back()
        let fromMonitor = self.page == .monitor
        self.page = page
        if page == .monitor || (fromMonitor && page == .sessions) { return }
        focusHour = nil
        search = ""
        if self.page != .sessions, query.model != nil { query.model = nil }
        if !keepProject { query.project = nil }
    }
    func seeSessions(order: Order = .recent, project: String? = nil, model: String? = nil) {
        go(.sessions)
        self.order = order; descending = true
        var q = query
        if let project { q.project = project }
        q.model = model; query = q
    }
    func sort(by next: Order) {
        if order == next { descending.toggle() } else { order = next; descending = true }
    }
    func open(_ item: SessionRow) {
        selected = item.id; entire = false; expanded = nil
        loadLabels()
    }
    func back() {
        labelRead?.cancel(); labelRead = nil
        selected = nil; labels = [:]; readingLabels = false; expanded = nil; entire = false
    }
    func loadLabels() {
        labelRead?.cancel()
        guard !rendering, !privacy, let session = detail?.session else { readingLabels = false; return }
        readingLabels = true
        labelRead = Task { [weak self] in
            let reader = Task.detached(priority:.utility) { Indexer.labels(for:session) }
            let names = await withTaskCancellationHandler(operation:{ await reader.value },onCancel:{ reader.cancel() })
            guard !Task.isCancelled, self?.selected == session.id, self?.privacy == false else { return }
            self?.labels = names; self?.readingLabels = false
        }
    }

    func setScope(_ scope: Scope) {
        back()
        var q = query; q.scope = scope; q.project = nil; q.model = nil; query = q
    }
    func resetFilters() {
        back(); search = ""; focusHour = nil
        var q = Query(now:now); q.period = .all; q.scope = .all; query = q
    }
    func title(_ session: Session) -> String {
        if privacy {
            return "\(session.kind.rawValue) \(String(format:"%03d",aliases[session.id] ?? 0))"
        }
        return session.title
    }
    func project(_ path: String) -> String {
        if path.isEmpty { return "未指定项目" }
        if privacy {
            return "项目 \(String(format:"%02d",projectAliases[path] ?? 0))"
        }
        return projectNames[path] ?? ProjectPath.labels(for:[path])[path] ?? path
    }
    var rowsByHour: [SessionRow] {
        guard let hour = focusHour else { return dashboard.rows }
        return dashboard.rows.compactMap { row in
            let turns = row.turns.filter { $0.start >= hour && $0.start < hour.addingTimeInterval(3600) }
            return turns.isEmpty ? nil : SessionRow(row.session,turns:turns)
        }
    }
    var filteredRows: [SessionRow] {
        let term = search.trimmingCharacters(in:.whitespacesAndNewlines)
        let rows = rowsByHour.filter { r in
            term.isEmpty || title(r.session).localizedCaseInsensitiveContains(term) ||
            project(r.session.directory).localizedCaseInsensitiveContains(term) ||
            r.models.contains(where:{ $0.localizedCaseInsensitiveContains(term) })
        }
        return rows.sorted { a,b in
            let l = order.value(a), r = order.value(b)
            if l == r { return a.latest > b.latest }
            if l < 0 || r < 0 { return l > r }
            return descending ? l > r : l < r
        }
    }
    var top: [SessionRow] {
        dashboard.rows.sorted {
            let a = Order.forMetric(metric).value($0), b = Order.forMetric(metric).value($1)
            return a == b ? $0.latest > $1.latest : a > b
        }
    }
}
