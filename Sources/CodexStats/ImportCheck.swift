#if DEBUG
import Foundation
import StatsCore

extension Previewer {
    /// Exercise switching on disposable data without touching preferences or the user's index.
    @MainActor static func verifyImport() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("codex-stats-check-" + UUID().uuidString)
        let local = Indexer(root:base.appendingPathComponent("mac"),cache:base.appendingPathComponent("cache/test.sqlite"))
        let backup = base.appendingPathComponent("Windows 备份/.codex")
        let invalid = base.appendingPathComponent("empty/sessions")
        try fm.createDirectory(at:invalid,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:base) }
        try fm.createDirectory(at:URL(fileURLWithPath:".build/check"),withIntermediateDirectories:true)
        func fixture(_ folder:URL, windows:Bool) throws {
            let logs = folder.appendingPathComponent(windows ? "archived_sessions" : "sessions")
            try fm.createDirectory(at:logs,withIntermediateDirectories:true)
            let stamp = ISO8601DateFormatter().string(from:Date().addingTimeInterval(windows ? -86400*90 : 0))
            let events: [[String:Any]] = [
                ["type":"session_meta","payload":["id":"thread","cwd":windows ? #"\\?\c:\Code\流量分析"# : "/work/local"]],
                ["type":"event_msg","payload":["type":"task_started","turn_id":"task"]],
                ["type":"turn_context","payload":["model":"gpt-5.4","turn_id":"task"]],
                ["type":"event_msg","payload":["type":"user_message","message":"测试内容"]],
                ["type":"token_usage_record","payload":["turn_id":"task","usage":["total_tokens":windows ? 230 : 110,
                    "input_tokens":windows ? 200 : 80,"cached_input_tokens":50,"output_tokens":30]]],
                ["type":"event_msg","payload":["type":"task_complete","turn_id":"task","duration_ms":5000]]
            ]
            var data = Data()
            for var e in events {
                e["timestamp"] = stamp
                data += try JSONSerialization.data(withJSONObject:e)
                data += Data("\r\n".utf8)
            }
            try data.write(to:logs.appendingPathComponent("test.JSONL"))
            let index = ["id":"thread","thread_name":windows ? "统计项目进度" : "本机测试"]
            try JSONSerialization.data(withJSONObject:index).write(to:folder.appendingPathComponent("session_index.jsonl"))
        }
        try fixture(local.root,windows:false)
        try fixture(backup,windows:true)
        let app = AppState(persist:false,local:local)
        await app.refresh()
        precondition(app.dashboard.totals.tokens.total == 110)
        app.query.period = .month
        app.query.includeArchived = false
        app.seeSessions(project:"/work/local")
        app.search = "本机"
        app.privacy = true
        app.search = "001"
        await app.useFolder(invalid)
        precondition(!app.indexer.imported && app.selectionError != nil && app.search == "001")
        precondition(app.dashboard.totals.tokens.total == 110)
        await app.useFolder(backup.deletingLastPathComponent())
        precondition(app.indexer.imported && app.page == .overview && app.selectionError == nil)
        precondition(app.search.isEmpty && app.query.project == nil && app.query.period == .all)
        precondition(app.dashboard.totals.tokens.total == 230 && app.dashboard.archivedCount == 1)
        let row = app.dashboard.rows[0]
        precondition(app.title(row.session) != "统计项目进度" && !app.project(row.session.directory).contains("流量分析"))
        app.open(row)
        precondition(app.labels.isEmpty && !app.readingLabels)
        app.go(.settings)
        try await snapshot(app,name:"import-settings",width:990,height:640)
        app.privacy = false
        precondition(app.project(row.session.directory) == "流量分析")
        precondition(app.title(row.session) == "统计项目进度")
        app.go(.overview)
        try await snapshot(app,name:"import-overview",width:990,height:690,dark:true)
        await app.refresh()
        precondition(app.report?.cached == 1)
        try fm.removeItem(at:backup)
        await app.refresh()
        precondition(app.error != nil && app.indexer.imported && app.dashboard.totals.tokens.total == 230)
        await app.useLocal()
        precondition(!app.indexer.imported && app.error == nil && app.dashboard.totals.tokens.total == 110)
        precondition(app.query.project == "/work/local" && app.query.period == .month && !app.query.includeArchived)
        try fixture(backup,windows:true)
        await app.useFolder(backup)
        try fm.removeItem(at:local.root)
        await app.useLocal()
        precondition(!app.indexer.imported && app.error != nil && app.sessions.isEmpty && app.report == nil)
        print("Windows import, privacy, offline recovery and local filter restoration passed")
    }
}
#endif
