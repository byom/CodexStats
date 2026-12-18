import Foundation

public enum Metric: String, CaseIterable, Identifiable, Sendable {
    case duration = "耗时"
    case tokens = "Token"
    case cost = "费用"
    public var id: String { rawValue }
    public func value(_ m: Metrics) -> Double {
        switch self {
        case .duration: return Double(m.milliseconds)/1000
        case .tokens: return Double(m.tokens.total)
        case .cost: return m.dollars
        }
    }
}

public enum Period: String, CaseIterable, Sendable {
    case today = "今天"
    case yesterday = "昨天"
    case week = "最近 7 天"
    case month = "最近 30 天"
    case all = "全部时间"
    case custom = "自定义日期"
}

public enum Scope: String, CaseIterable, Sendable {
    case main = "主会话"
    case agents = "子任务与审查"
    case all = "全部类型"
    public func includes(_ kind: SourceKind) -> Bool {
        self == .all || (self == .main) == kind.main
    }
}

public struct Days: Equatable, Sendable {
    public var start: Date
    public var until: Date
    public var calendar: Calendar
    public var last: Date { calendar.startOfDay(for:until.addingTimeInterval(-1)) }
    public var count: Int {
        // Noon on each civil day remains on the intended date when a zone
        // skips local midnight. Measuring between the two starts can lose a day.
        let firstNoon = calendar.date(bySettingHour:12,minute:0,second:0,of:start) ?? start
        let lastNoon = calendar.date(bySettingHour:12,minute:0,second:0,of:last) ?? last
        return max(1,(calendar.dateComponents([.day],from:firstNoon,to:lastNoon).day ?? 0) + 1)
    }
    public var previous: Days {
        let n = count
        var days = self
        days.until = start
        days.start = calendar.startOfDay(for:calendar.date(byAdding:.day,value:-n,to:start) ?? start)
        return days
    }
    public init(start: Date, last: Date, calendar: Calendar = .current) {
        self.calendar = calendar
        self.start = calendar.startOfDay(for:min(start,last))
        let maxDate = calendar.startOfDay(for:max(start,last))
        self.until = calendar.dateInterval(of:.day,for:maxDate)?.end ?? maxDate
    }
    /// Preserve the date picker values when moving between time zones.
    func translated(to target: Calendar) -> Days {
        guard calendar.timeZone != target.timeZone else { return self }
        func translatedDate(_ original: Date) -> Date {
            var parts = calendar.dateComponents([.year,.month,.day],from:original)
            parts.hour = 12
            return target.date(from:parts) ?? original
        }
        return Days(start:translatedDate(start),last:translatedDate(last),calendar:target)
    }
    public func contains(_ date: Date) -> Bool { date >= start && date < until }
}

public struct Query: Equatable, Sendable {
    public var period: Period = .week
    public var custom: Days
    public var project: String?
    public var scope: Scope = .main
    public var includeArchived = true
    public var model: String?
    public init(now: Date = Date()) { custom = Days(start:now,last:now) }

    public func interval(now: Date, calendar: Calendar, earliest: Date?) -> Days {
        func ago(_ d: Int) -> Date { calendar.date(byAdding:.day,value:-d,to:now) ?? now }
        switch period {
        case .today: return Days(start:now,last:now,calendar:calendar)
        case .yesterday: return Days(start:ago(1),last:ago(1),calendar:calendar)
        case .week: return Days(start:ago(6),last:now,calendar:calendar)
        case .month: return Days(start:ago(29),last:now,calendar:calendar)
        case .all: return Days(start:min(earliest ?? now,now),last:now,calendar:calendar)
        case .custom: return custom.translated(to:calendar)
        }
    }
}

public struct SessionRow: Identifiable, Sendable {
    public let session: Session
    public let turns: [Turn]
    public let metrics: Metrics
    public let models: [String]
    public var id: String { session.id }
    public var latest: Date { turns.last?.start ?? .distantPast }
    public var numbered: [(number: Int, turn: Turn)] {
        let numbers = Dictionary(session.turns.enumerated().map { ($0.element.id,$0.offset + 1) },
                                 uniquingKeysWith:{ first,_ in first })
        return turns.map { (numbers[$0.id] ?? 1,$0) }
    }
    public var span: TimeInterval {
        guard let start = turns.first?.start else { return 0 }
        return max(0, (turns.map { $0.end ?? $0.start }.max() ?? start).timeIntervalSince(start))
    }
    public var gap: TimeInterval? {
        guard !turns.isEmpty, turns.allSatisfy({ $0.end != nil }) else { return nil }
        var end = turns[0].start, gap: TimeInterval = 0
        for t in turns {
            gap += max(0,t.start.timeIntervalSince(end))
            end = max(end,t.end ?? end)
        }
        return gap
    }
    fileprivate init(_ s: Session, turns: [Turn], metrics: Metrics, models: Set<String>) {
        self.session = s; self.turns = turns; self.metrics = metrics; self.models = models.sorted()
    }
    public init(_ s: Session, turns: [Turn]? = nil) {
        session = s
        let visible = turns ?? s.turns
        self.turns = visible
        metrics = visible.reduce(Metrics()) { $0 + $1.metrics }
        models = Set(visible.flatMap(\.models)).sorted()
    }
}

public struct GroupRow: Identifiable, Sendable {
    public var id: String
    public var metrics = Metrics()
    public var sessions: Set<String> = []
    public var latest = Date.distantPast
    public var mixedTurns = 0
    public init(_ id: String) { self.id = id }
    mutating func record(_ m: Metrics, id: String, date: Date) {
        metrics = metrics + m
        sessions.insert(id); latest = max(date,latest)
    }
}

public struct Bucket: Identifiable, Sendable {
    public let start: Date
    public var id: Date { start }
    public var end: Date
    public var metrics = Metrics()
    public var sessions = Set<String>()
}

public struct Dashboard: Sendable {
    public var rows: [SessionRow] = []
    public var projects: [GroupRow] = []
    public var models: [GroupRow] = []
    public var availableProjects: [String] = []
    public var totals = Metrics()
    public var prior = Metrics()
    public var priorCount = 0
    public var days: Days
    public var buckets: [Bucket] = []
    public var missingSessions = 0
    public var archivedCount = 0
    public var modelFilters: [String] = []
    public var overlappingModels = false
    public var occupied: TimeInterval = 0
    public var concurrencyPeak = 0
    public init(_ sessions: [Session], query: Query, now: Date = Date(), calendar: Calendar = .current) {
        let base = sessions.filter { query.scope.includes($0.kind) && (query.includeArchived || !$0.archived) }
        availableProjects = Set(base.map(\.directory)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let filtered = base.filter { query.project == nil || $0.directory == query.project }
        let earliest = filtered.compactMap { $0.turns.first?.start }.min()
        let range = query.interval(now:now,calendar:calendar,earliest:earliest)
        days = range
        let priorDays = range.previous
        let count = range.count
        let granularity: Calendar.Component = count == 1 ? .hour : count <= 62 ? .day : count <= 280 ? .weekOfYear : .month
        var cursor = range.start
        while cursor < range.until {
            let next: Date
            if granularity == .month, let month = calendar.dateInterval(of:.month,for:cursor) {
                next = min(range.until,month.end)
            } else if granularity == .hour {
                next = min(range.until,cursor.addingTimeInterval(3600))
            } else {
                let boundary = calendar.date(byAdding:granularity,value:1,to:cursor) ?? range.until
                next = min(range.until,calendar.startOfDay(for:boundary))
            }
            if next <= cursor { break }
            buckets.append(Bucket(start:cursor,end:next)); cursor = next
        }
        var byProject: [String:GroupRow] = [:]
        var byModel: [String:GroupRow] = [:]
        var names = Set<String>()
        // Most turns have just one model. Compute its price and statistics once,
        // then reuse them in the session, model, chart and project aggregations.
        for s in filtered {
            if s.turns.isEmpty { missingSessions += 1; continue }
            var currentTurns: [Turn] = [], hasPrior = false
            var sessionModels = Set<String>(), sessionTotals = Metrics()
            var bucket = 0
            for original in s.turns {
                let active = range.contains(original.start)
                if !active && !priorDays.contains(original.start) { continue }
                let modelNames = original.buckets.count <= 1 ? [original.buckets.first?.model ?? original.model] : original.models
                if active { names.formUnion(modelNames) }
                var t = original
                if let wanted = query.model {
                    if !modelNames.contains(wanted) { continue }
                    if modelNames.count > 1 {
                        t.buckets.removeAll { $0.model != wanted }
                        overlappingModels = true
                    }
                }
                let m = t.metrics
                if !active { hasPrior = true; prior = prior + m; continue }
                currentTurns.append(t)
                sessionTotals = sessionTotals + m
                // Calendar boundaries, including repeated DST hours, are already
                // known. Reuse the last hit or binary-search for the next one.
                if !buckets.isEmpty {
                    if t.start < buckets[bucket].start || t.start >= buckets[bucket].end {
                        var lo = 0, hi = buckets.count - 1
                        while lo < hi {
                            let mid = (lo + hi) / 2
                            if buckets[mid].end <= t.start { lo = mid + 1 } else { hi = mid }
                        }
                        bucket = lo
                    }
                    buckets[bucket].metrics = buckets[bucket].metrics + m
                    buckets[bucket].sessions.insert(s.id)
                }
                if let single = query.model ?? (modelNames.count == 1 ? modelNames.first : nil) {
                    sessionModels.insert(single)
                    byModel[single,default:GroupRow(single)].record(m,id:s.id,date:t.start)
                } else {
                    sessionModels.formUnion(modelNames)
                    for model in modelNames {
                        var partial = t
                        partial.buckets.removeAll { $0.model != model }
                        byModel[model,default:GroupRow(model)].record(partial.metrics,id:s.id,date:t.start)
                        byModel[model]?.mixedTurns += 1
                    }
                }
            }
            if hasPrior { priorCount += 1 }
            guard !currentTurns.isEmpty else { continue }
            let row = SessionRow(s,turns:currentTurns,metrics:sessionTotals,models:sessionModels)
            rows.append(row)
            totals = totals + row.metrics
            if s.archived { archivedCount += 1 }
            byProject[s.directory,default:GroupRow(s.directory)].record(row.metrics,id:s.id,date:row.latest)
        }
        let elapsed = Self.mergedTime(rows.flatMap(\.turns))
        occupied = elapsed.elapsed
        concurrencyPeak = elapsed.peak
        modelFilters = names.sorted()
        projects = Array(byProject.values)
        models = Array(byModel.values)
        rows.sort { $0.latest == $1.latest ? $0.id < $1.id : $0.latest > $1.latest }
    }

    /// Union of measured turn intervals for the selected cohort. A turn is
    /// included in full even when its end is on a later calendar day.
    public static func mergedTime(_ turns: [Turn]) -> (elapsed: TimeInterval, peak: Int) {
        var edges: [(date: Date, delta: Int)] = []
        edges.reserveCapacity(turns.count * 2)
        for t in turns {
            guard let duration = t.duration, duration > 0 else { continue }
            edges.append((t.start,1))
            edges.append((t.start.addingTimeInterval(Double(duration)/1000),-1))
        }
        edges.sort { a,b in a.date == b.date ? a.delta < b.delta : a.date < b.date }
        guard let first = edges.first else { return (0,0) }
        var last = first.date, active = 0, peak = 0, elapsed: TimeInterval = 0
        for edge in edges {
            if active > 0 { elapsed += edge.date.timeIntervalSince(last) }
            active += edge.delta
            peak = max(active,peak); last = edge.date
        }
        return (elapsed,peak)
    }
}
