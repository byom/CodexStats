import Foundation
import SwiftUI
import StatsCore

/// The distributed executable can validate its resources and use an isolated
/// log without creating preferences, reading the user's profile, or showing a window.
@MainActor enum ReleaseCheck {
    private enum Failure: Error { case resources, data, monitor, view }
    static func run() async throws {
        let fm = FileManager.default
        #if CODEXSTATS_STANDALONE
        guard let url = Bundle.main.url(forResource:"UserGuide",withExtension:"html"),
              let html = try? String(contentsOf:url,encoding:.utf8),
              html.contains("view-monitor"), html.contains("Codex Stats 1.2") else { throw Failure.resources }
        #endif
        guard Pricing.rates["gpt-6.2-sol"] != nil else { throw Failure.resources }
        let base = fm.temporaryDirectory.appendingPathComponent("Codex Stats 自检 " + UUID().uuidString)
        let logs = base.appendingPathComponent("local/sessions")
        try fm.createDirectory(at:logs,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:base) }
        let source = Indexer(root:logs.deletingLastPathComponent(),cache:base.appendingPathComponent("cache/test.sqlite"))
        let file = logs.appendingPathComponent("sample.jsonl")
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let data = """
        {"type":"session_meta","payload":{"id":"demo","cwd":"C:\\\\work\\\\测试"}}
        {"timestamp":\(now-5000),"type":"event_msg","payload":{"type":"task_started","turn_id":"first"}}
        {"timestamp":\(now-1000),"type":"token_usage_record","payload":{"turn_id":"first","model":"gpt-6.2-sol","service_tier":"priority","usage":{"input_tokens":2000,"cached_input_tokens":900,"cache_write_input_tokens":100,"output_tokens":300,"total_tokens":2300}}}

        """
        try Data(data.utf8).write(to:file)
        let state = AppState(persist:false,local:source)
        state.privacy = true
        await state.refresh()
        state.go(.monitor)
        guard state.live.active.turns == 1, let row = state.live.rows.first, row.running,
              row.metrics.tokens.ordinaryInput == 1000, row.metrics.tokens.total == 2300,
              let known = row.metrics.cost, abs(known-0.01068) < 1e-10, row.metrics.timed == 0,
              Fmt.short(123_456_789) == "1.23亿" else { throw Failure.data }
        state.togglePin(row.id)
        state.openLive(row)
        let handle = try FileHandle(forWritingTo:file)
        try handle.seekToEnd()
        try handle.write(contentsOf:Data("""
        {"timestamp":\(now),"type":"event_msg","payload":{"type":"task_complete","turn_id":"first","duration_ms":5000}}

        """.utf8))
        try handle.close()
        await state.checkForChanges()
        guard state.report?.resumed == 1, state.isPinned(row.id), state.expanded == "first",
              state.live.active.turns == 0, state.detail?.metrics.milliseconds == 5000,
              state.detail?.metrics.tokens.total == 2300, state.labels.isEmpty else { throw Failure.monitor }
        state.back()
        let view = StatsView(app:state).frame(width:1080,height:720)
        let renderer = ImageRenderer(content:view)
        guard let image = renderer.cgImage, image.width == 1080, image.height == 720 else { throw Failure.view }
    }
}
