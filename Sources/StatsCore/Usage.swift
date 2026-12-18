import Foundation

public struct Tokens: Codable, Equatable, Sendable {
    public var input: Int64
    public var cached: Int64
    public var written: Int64
    public var output: Int64
    public var reasoning: Int64
    public var total: Int64
    public var plain: Int64 { max(0, input - cached) }
    /// Exclusive of both cache reads and cache writes. `plain` also includes writes.
    public var ordinaryInput: Int64 { max(0, plain - written) }
    public var itemized: Int64 { input + output }
    public var discrepancy: Int64 { total - itemized }
    public var cacheRate: Double { input > 0 ? Double(cached) / Double(input) : 0 }

    public init(input: Int64 = 0, cached: Int64 = 0, written: Int64 = 0,
                output: Int64 = 0, reasoning: Int64 = 0, total: Int64? = nil) {
        self.input = max(0, input)
        self.cached = max(0, min(cached, self.input))
        self.written = max(0, min(written, self.input-self.cached))
        self.output = max(0, output)
        self.reasoning = max(0, reasoning)
        self.total = max(0, total ?? (self.input + self.output))
    }

    public static func + (l: Self, r: Self) -> Self {
        Self(input: l.input + r.input, cached: l.cached + r.cached, written: l.written + r.written,
             output: l.output + r.output, reasoning: l.reasoning + r.reasoning, total: l.total + r.total)
    }

    func since(_ prev: Self) -> Self {
        Self(input: input-prev.input, cached: cached-prev.cached, written: written-prev.written,
             output: output-prev.output, reasoning: reasoning-prev.reasoning, total: total-prev.total)
    }
}

public struct UsageBucket: Codable, Equatable, Sendable {
    public let model: String
    public let tier: String
    public let long: Bool
    public var tokens: Tokens
    public var requests: Int
    public init(model: String, tier: String = "default", tokens: Tokens, requests: Int = 1,
                long: Bool? = nil) {
        self.model = model; self.tier = tier
        self.long = long ?? (tokens.input > Pricing.longInputThreshold); self.tokens = tokens; self.requests = requests
    }
}

public struct Metrics: Equatable, Sendable {
    public var milliseconds: Int64 = 0
    public var turns = 0
    public var timed = 0
    public var measured = 0
    public var tokens = Tokens()
    public var dollars: Double = 0
    public var unpriced: Int64 = 0
    public var requests = 0
    public var snapshots = 0
    public var calls = 0
    public var estimatedTimes = 0
    // Price availability is independent of the log's total_tokens: a model may
    // have known line items even if the reported total is zero or inconsistent.
    private var hasPrice = false
    public private(set) var missingPrice = false
    public var cost: Double? { measured > 0 && hasPrice ? dollars : nil }
    public var tokenCoverage: Double { tokens.total > 0 ? Double(tokens.total-unpriced) / Double(tokens.total) : 0 }
    public init() {}
    public mutating func add(_ b: UsageBucket) {
        tokens = tokens + b.tokens
        requests += b.requests
        if let d = Pricing.usd(b) { dollars += d; hasPrice = true }
        else { unpriced += b.tokens.total; missingPrice = true }
    }
    public static func + (l: Self, r: Self) -> Self {
        var v = l
        v.milliseconds += r.milliseconds; v.turns += r.turns; v.timed += r.timed
        v.measured += r.measured; v.tokens = v.tokens + r.tokens; v.dollars += r.dollars
        v.unpriced += r.unpriced; v.calls += r.calls; v.requests += r.requests; v.snapshots += r.snapshots
        v.hasPrice = l.hasPrice || r.hasPrice
        v.missingPrice = l.missingPrice || r.missingPrice
        v.estimatedTimes += r.estimatedTimes
        return v
    }
}

public enum TurnStatus: String, Codable, Sendable {
    case completed = "已完成"
    case interrupted = "已中断"
    case open = "未结束"
}

public struct Turn: Identifiable, Codable, Sendable {
    public var id: String
    public var start: Date
    /// Last event belonging to this turn. Never used to infer a duration.
    public var lastActivity: Date?
    /// The event is available for an on-demand label read. Does not contain text.
    public var hasUserMessage = false
    public var end: Date?
    public var duration: Int64?
    public var estimated = false
    public var status: TurnStatus = .open
    public var firstToken: Int64?
    public var model: String
    public var effort: String?
    public var tier = "default"
    public var calls = 0
    public var buckets: [UsageBucket] = []
    public var isFallback = false
    public var root: String?
    public init(id: String, start: Date, model: String = "未知模型") {
        self.id = id; self.start = start; self.model = model
    }
    public var models: [String] {
        let names = Set(buckets.map(\.model))
        return names.isEmpty ? [model] : names.sorted()
    }
    public var modelLabel: String { models.count > 1 ? "\(models.count) 个模型" : models[0] }
    public var metrics: Metrics {
        var m = Metrics()
        m.turns = 1; m.calls = calls
        if let duration { m.timed = 1; m.milliseconds = duration; m.estimatedTimes = estimated ? 1 : 0 }
        if !buckets.isEmpty { m.measured = 1 }
        for b in buckets { m.add(b) }
        if isFallback { m.snapshots = m.requests; m.requests = 0 }
        return m
    }
    mutating func append(_ b: UsageBucket) {
        if let index = buckets.firstIndex(where: { $0.model == b.model && $0.tier == b.tier && $0.long == b.long }) {
            buckets[index].tokens = buckets[index].tokens + b.tokens
            buckets[index].requests += b.requests
        } else { buckets.append(b) }
    }
}

public enum SourceKind: String, Codable, CaseIterable, Sendable {
    case user = "用户会话"
    case delegated = "委派会话"
    case child = "子任务"
    case review = "自动审查"
    public var main: Bool { self == .user || self == .delegated }
    static func parse(_ name: String) -> Self {
        switch name {
        case "subagent", "child": return .child
        case "guardian_review", "review": return .review
        case "agent_created_thread", "delegated": return .delegated
        default: return .user
        }
    }
}

public struct Session: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var directory: String
    public var kind: SourceKind
    public var archived: Bool
    public var turns: [Turn]
    public var files: [URL]
    public var project: String { ProjectPath.labels(for:[directory])[directory] ?? "未指定项目" }
    public init(id: String, title: String, directory: String, kind: SourceKind = .user, archived: Bool = false,
                turns: [Turn], files: [URL] = []) {
        self.id = id; self.title = title; self.directory = directory; self.kind = kind
        self.archived = archived; self.turns = turns; self.files = files
    }
}
