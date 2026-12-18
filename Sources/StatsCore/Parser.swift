import Foundation
import CLogStream

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func number(_ key: String) -> Int64? {
        guard let n = self[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue == Double(n.int64Value) else { return nil }
        return n.int64Value
    }
    func string(_ key: String) -> String? { self[key] as? String }
    func object(_ key: String) -> JSON? { self[key] as? JSON }
}

extension Tokens {
    init(json j: JSON) {
        // Defensive limits on individual counters also prevent malformed logs from overflowing aggregates.
        func value(_ key: String) -> Int64? {
            guard let v = j.number(key), v >= 0, v < 1_000_000_000_000 else { return nil }
            return v
        }
        self.init(input: value("input_tokens") ?? 0, cached: value("cached_input_tokens") ?? 0,
                  written: value("cache_write_input_tokens") ?? 0, output: value("output_tokens") ?? 0,
                  reasoning: value("reasoning_output_tokens") ?? 0, total: value("total_tokens"))
    }
}

// Persisted per-file state. No user message, title, response, or command body enters this type.
struct Fragment: Codable, Sendable {
    var id: String = ""
    var source: SourceKind = .user
    var directory: String = ""
    var turns: [Turn] = []
    var active: String?
    var previous: Tokens?
    var lastMark: Int64?
    var model = "未知模型"
    var tier = "default"
    var malformed = 0
    var skippedEnds = 0
    var recordCount = 0
    var firstDate: Date?
}

enum LogError: Error, LocalizedError {
    case read, compressed, memory, empty, database(String, code: Int32 = 0), missingFolder
    var errorDescription: String? {
        switch self {
        case .read: return "无法读取日志文件。"
        case .compressed: return "压缩日志未写完或格式不受支持。"
        case .memory: return "可用内存不足。"
        case .empty: return "文件中还没有会话标识。"
        case .database(let message, _): return "本地索引异常，\(message)"
        case .missingFolder: return "没有找到 Codex 日志目录，请先在 Codex 中完成一个任务。"
        }
    }
}

final class LogParser {
    var part: Fragment
    private var positions: [String:Int]
    private let labelMode: Bool
    private let expectedID: String?
    private(set) var labels: [String:String] = [:]
    private(set) var offset: Int64 = 0
    private let iso = Date.ISO8601FormatStyle(includingFractionalSeconds:true)
    private let plainISO = Date.ISO8601FormatStyle()
    private let decoder = JSONDecoder()

    init(seed: Fragment = Fragment(), labels: Bool = false, expectedID: String? = nil) {
        part = seed; labelMode = labels; self.expectedID = expectedID
        positions = Dictionary(seed.turns.enumerated().map { ($0.element.id,$0.offset) }, uniquingKeysWith: { _,b in b })
    }

    func read(_ url: URL, from start: Int64 = 0, through limit: Int64 = -1) throws {
        var cursor = start
        let code = cs_read(url.path, url.pathExtension.lowercased() == "zst" ? 1 : 0, start, limit, labelMode ? 1 : 0,
            { ctx, line, count, kind in
                guard let ctx else { return 1 }
                let parser = Unmanaged<LogParser>.fromOpaque(ctx).takeUnretainedValue()
                if Task.isCancelled { return 1 }
                if kind == CS_OVERSIZED {
                    parser.part.malformed += 1
                } else if let line {
                    autoreleasepool {
                        let bytes = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: line), count: count, deallocator: .none)
                        if kind == CS_ACTIVITY || kind == CS_ACTIVITY_TAIL {
                            if !parser.compactActivity(bytes) && kind != CS_ACTIVITY_TAIL { parser.part.malformed += 1 }
                        } else if let obj = try? JSONSerialization.jsonObject(with: bytes) as? JSON {
                            parser.consume(obj)
                        } else if kind != CS_TAIL { parser.part.malformed += 1 }
                    }
                }
                return 0
            }, Unmanaged.passUnretained(self).toOpaque(), &cursor)
        offset = cursor
        switch Int(code) {
        case CS_OK: break
        case CS_ZSTD: throw LogError.compressed
        case CS_MEMORY: throw LogError.memory
        case CS_CANCEL: throw CancellationError()
        default: throw LogError.read
        }
        if part.id.isEmpty { part.id = expectedID ?? "" }
        if part.id.isEmpty { throw LogError.empty }
    }

    private func unix(_ value: Int64?) -> Date? {
        guard let value, value > 0, value < 100_000_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: Double(value) / (value >= 100_000_000_000 ? 1000 : 1))
    }

    private func isoDate(_ raw: String) -> Date? {
        (try? iso.parse(raw)) ?? (try? plainISO.parse(raw))
    }

    private func when(_ e: JSON, epoch: Int64? = nil) -> Date? {
        let stamp = e.string("timestamp").flatMap(isoDate) ?? unix(e.number("timestamp"))
        guard let instant = unix(epoch) else { return stamp }
        if let stamp, abs(stamp.timeIntervalSince(instant)) < 1 { return stamp }
        return instant
    }

    private func target(_ id: String?) -> Int? {
        (id ?? part.active).flatMap { positions[$0] }
    }

    private func owns(_ thread: String?) -> Bool {
        guard let thread else { return true }
        let id = part.id.isEmpty ? expectedID ?? "" : part.id
        return id.isEmpty || id == thread
    }

    private func touch(_ index: Int, _ date: Date?) {
        guard let date, date > (part.turns[index].lastActivity ?? part.turns[index].start) else { return }
        part.turns[index].lastActivity = date
    }

    // Decode just the envelope. In particular, nested content and tool output may
    // contain their own thread or turn IDs; they never identify the parent event.
    private struct Activity: Decodable {
        struct Payload: Decodable {
            struct Item: Decodable { let type: String? }
            let type: String?
            let turn_id: String?
            let thread_id: String?
            let item: Item?
        }
        let type: String
        let payload: Payload
        let timestamp: String?
        let epoch: Int64?
        enum CodingKeys: CodingKey { case type, payload, timestamp }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy:CodingKeys.self)
            type = try c.decode(String.self,forKey:.type)
            payload = try c.decode(Payload.self,forKey:.payload)
            timestamp = try? c.decode(String.self,forKey:.timestamp)
            epoch = timestamp == nil ? try? c.decode(Int64.self,forKey:.timestamp) : nil
        }
    }

    private func compactActivity(_ bytes: Data) -> Bool {
        guard !part.turns.isEmpty else { return true }
        guard let event = try? decoder.decode(Activity.self,from:bytes) else { return false }
        guard owns(event.payload.thread_id), let i = target(event.payload.turn_id) else { return true }
        if event.type == "response_item", let type = event.payload.type, Self.isTool(type) {
            part.turns[i].calls += 1
        }
        if event.type == "event_msg", event.payload.type == "user_message" ||
            (event.payload.type == "item_completed" && event.payload.item?.type == "UserMessage") {
            part.turns[i].hasUserMessage = true
        }
        touch(i, event.timestamp.flatMap(isoDate) ?? unix(event.epoch))
        return true
    }

    private static func isTool(_ type: String) -> Bool {
        switch type {
        case "function_call", "custom_tool_call", "web_search_call", "local_shell_call": return true
        default: return false
        }
    }

    private func setMeta(_ p: JSON, _ e: JSON) {
        // A subagent can carry copied parent metadata later in the same log.
        guard part.id.isEmpty else { return }
        guard let id = p.string("id") ?? p.string("thread_id") ?? p.string("session_id") else { return }
        part.id = id
        part.directory = p.string("cwd") ?? ""
        part.firstDate = when(e)
        let sub = p.object("source")?["subagent"]
        let name = p.string("thread_source") ?? p.string("source") ?? (sub != nil && !(sub is NSNull) ? "subagent" : "user")
        part.source = .parse(name)
    }

    private func readLabel(_ p: JSON, _ type: String, _ event: JSON) {
        if type == "task_started" || type == "turn_started" { begin(p,event); return }
        guard let key = p.string("turn_id") ?? part.active, labels[key] == nil else { return }
        var text = ""
        if type == "item_completed", let item = p.object("item"), item.string("type") == "UserMessage" {
            text = (item["content"] as? [JSON] ?? []).compactMap { $0.string("text") }.joined(separator: " ")
        } else if type == "user_message" { text = p.string("message") ?? "" }
        let trimmed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !trimmed.isEmpty && !trimmed.hasPrefix("<environment_context>") && !trimmed.hasPrefix("<permissions") {
            labels[key] = String(trimmed.prefix(120))
        }
    }

    func consume(_ event: JSON) {
        guard let outer = event.string("type"), let p = event.object("payload") else { return }
        let type = p.string("type") ?? outer
        if outer == "session_meta" { setMeta(p, event); return }
        guard owns(p.string("thread_id")) else { return }
        if labelMode { if outer == "event_msg" { readLabel(p, type, event) }; return }
        let index = target(p.string("turn_id"))
        // A named event is never attributed to a different active turn.
        if let index, outer == "turn_context" || outer == "token_usage_record" || outer == "response_item"
            || (outer == "event_msg" && type != "task_started" && type != "turn_started") {
            touch(index, when(event))
        }

        switch outer {
        case "turn_context":
            if let model = p.string("model") { part.model = model }
            if let tier = p.string("service_tier") { part.tier = tier }
            if part.directory.isEmpty { part.directory = p.string("cwd") ?? "" }
            if let i = index {
                part.turns[i].model = part.model
                part.turns[i].effort = p.string("effort") ?? part.turns[i].effort
                part.turns[i].tier = part.tier
            }
        case "token_usage_record":
            detailedUsage(p, event)
        case "response_item":
            if Self.isTool(type), let i = index {
                part.turns[i].calls += 1
            }
        case "event_msg":
            switch type {
            case "task_started", "turn_started": begin(p, event)
            case "task_complete","turn_completed","turn_aborted","task_aborted": finish(p, event, type)
            case "token_count": fallbackUsage(p, event)
            case "user_message", "item_completed":
                if let index, type == "user_message" || p.object("item")?.string("type") == "UserMessage" {
                    part.turns[index].hasUserMessage = true
                }
            case "thread_settings_applied":
                if let settings = p.object("thread_settings") {
                    if let model = settings.string("model") { part.model = model }
                    part.tier = settings.string("service_tier") ?? "default"
                    if let i = index {
                        part.turns[i].tier = part.tier
                        part.turns[i].model = part.model
                        if let effort = settings.string("reasoning_effort") { part.turns[i].effort = effort }
                    }
                }
            default: break
            }
        default: break
        }
    }

    private func begin(_ p: JSON, _ e: JSON) {
        guard let start = when(e, epoch: p.number("started_at")) ?? part.firstDate else {
            part.malformed += 1; return
        }
        let key = p.string("turn_id") ?? "legacy-\(start.timeIntervalSince1970)-\(part.turns.count)"
        part.active = key
        if let i = positions[key] { touch(i, start); return }
        var turn = Turn(id: key, start: start, model: part.model)
        turn.lastActivity = start
        turn.root = p.string("root_turn_id")
        turn.tier = part.tier
        positions[key] = part.turns.count
        part.turns.append(turn)
    }

    private func finish(_ p: JSON, _ e: JSON, _ type: String) {
        guard let key = p.string("turn_id") ?? part.active, let i = positions[key] else {
            part.skippedEnds += 1; return
        }
        if part.turns[i].status != .open && part.turns[i].duration != nil { return }
        let end = when(e, epoch: p.number("completed_at"))
        touch(i, end)
        let began = part.turns[i].start
        let measured = p.number("duration_ms")
        var duration: Int64?
        if let value = measured, value >= 0 && value < 31_536_000_000 {
            duration = value
        } else if let end, end >= began && end.timeIntervalSince(began) < 31_536_000 {
            duration = Int64((end.timeIntervalSince(began)*1000).rounded())
            part.turns[i].estimated = true
        }
        part.turns[i].duration = duration
        part.turns[i].status = type.contains("abort") ? .interrupted : .completed
        part.turns[i].firstToken = p.number("time_to_first_token_ms").flatMap { $0 >= 0 ? $0 : nil }
        part.turns[i].end = duration.map { began.addingTimeInterval(Double($0)/1000) } ?? end
        if part.active == key { part.active = nil }
    }

    private func detailedUsage(_ p: JSON, _ e: JSON) {
        guard let u = p.object("usage") else { return }
        let mark = p.object("thread_token_usage")?.number("total_tokens")
        if let mark, mark == part.lastMark && mark > 0 { return }
        part.lastMark = mark
        let key = p.string("turn_id") ?? part.active
        if let key, positions[key] == nil { begin(["turn_id":key],e) }
        guard let i = target(key) else { return }
        let b = UsageBucket(model: p.string("model") ?? part.turns[i].model,
                            tier: p.string("service_tier") ?? part.turns[i].tier, tokens: Tokens(json: u))
        // A request-level record owns this turn. Never add the token_count mirror.
        if part.turns[i].isFallback {
            part.turns[i].buckets = []; part.turns[i].isFallback = false
        }
        part.turns[i].append(b)
        part.recordCount += 1
    }

    private func fallbackUsage(_ p: JSON, _ e: JSON) {
        guard let info = p.object("info"), let total = info.object("total_token_usage") else { return }
        let current = Tokens(json: total), previous = part.previous
        let last = info.object("last_token_usage").map(Tokens.init(json:))
        if previous?.total == current.total { return }
        part.previous = current
        if part.turns.isEmpty { begin(p,e) }
        guard let i = target(p.string("turn_id")), part.turns[i].buckets.isEmpty || part.turns[i].isFallback else { return }
        let u: Tokens
        if let previous, current.total > previous.total { u = current.since(previous) }
        else { u = last ?? current } // first snapshot can carry history from a fork
        guard u.total > 0 else { return }
        let b = UsageBucket(model: part.turns[i].model, tier: part.turns[i].tier, tokens: u)
        part.turns[i].append(b)
        part.turns[i].isFallback = true
    }
}
