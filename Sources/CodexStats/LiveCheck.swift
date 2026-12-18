#if DEBUG
import Foundation
import StatsCore
import AppKit

/// An isolated source, preferences suite, cache, timers and synthetic screenshots.
/// Never reads the current user's Codex profile.
extension Previewer {
    @MainActor static func verifyLive() async throws {
        let fm = FileManager.default
        let testID = UUID().uuidString
        let suite = "local.codexstats.tests." + testID
        let defaults = UserDefaults(suiteName:suite)!
        let base = fm.temporaryDirectory.appendingPathComponent("Codex 监控测试 " + testID)
        defer {
            defaults.removePersistentDomain(forName:suite)
            try? fm.removeItem(at:base)
        }
        try fm.createDirectory(at:URL(fileURLWithPath:".build/check"),withIntermediateDirectories:true)
        let root = base.appendingPathComponent("本机")
        let local = Indexer(root:root,cache:base.appendingPathComponent("cache/usage-v1.sqlite"))
        let folder = root.appendingPathComponent("sessions/2026/12/18")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let index = root.appendingPathComponent("session_index.jsonl")
        let formatter = ISO8601DateFormatter()
        let now = Date()
        func line(_ type: String,_ seconds: Double,_ payload: [String:Any]) throws -> Data {
            let object: [String:Any] = ["timestamp":formatter.string(from:now.addingTimeInterval(seconds)),
                                        "type":type,"payload":payload]
            return try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]) + Data([10])
        }
        func append(_ file: URL, _ bytes: Data) throws {
            let handle = try FileHandle(forWritingTo:file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf:bytes)
        }
        func usage(_ turn: String,_ total: Int,_ seconds: Double) throws -> Data {
            let output = total/20
            return try line("token_usage_record",seconds,["turn_id":turn,"model":"gpt-6.2-sol",
                     "usage":["input_tokens":total-output,"cached_input_tokens":total*7/10,
                              "cache_write_input_tokens":total/10,"output_tokens":output,"total_tokens":total]])
        }
        func end(_ id: String, _ seconds: Double,_ ms: Int,_ aborted: Bool = false) throws -> Data {
            try line("event_msg",seconds,["turn_id":id,"type":aborted ? "turn_aborted" : "task_complete","duration_ms":ms])
        }
        let samples: [(title:String,project:String,kind:String,lag:Double,duration:Int?,tokens:Int)] = [
            ("核对月度结算与退单明细","Northwind","user",3,nil,123_456_789),
            ("为日历组件补充时区测试","工作台","child",7,nil,12_000_000),
            ("替换部署脚本中的平台参数","工具箱","delegated",1020,nil,1_238_900),
            ("修复离线模式下的同步冲突","共享移动端","user",1200,25_000,100_000_000),
            ("优化首屏列表加载速度","Northwind","user",2100,392_000,1_340_000),
            ("整理项目文档与变更记录","团队笔记","delegated",3600,253_000,275_121),
            ("核对分页与筛选结果","报表中心","user",3900,384_000,188_710),
            ("更新系统通知偏好","工作台","user",5200,126_000,160_770)
        ]
        var names = Data()
        for (i,sample) in samples.enumerated() {
            let id = "example-\(i)", turn = "turn-\(i)"
            let start = -sample.lag - (sample.duration.map { Double($0)/1000 } ?? (i == 0 ? 5320 : 625))
            var log = try line("session_meta",start-1,["id":id,"cwd":"/workspace/" + sample.project,"thread_source":sample.kind])
            log += try line("event_msg",start,["turn_id":turn,"type":"task_started"])
            log += try line("turn_context",start,["turn_id":turn,"model":"gpt-6.2-sol"])
            log += try line("event_msg",start,["type":"user_message","message":"合成样例，不含真实对话"])
            log += try usage(turn,sample.tokens,-sample.lag)
            if let duration = sample.duration { log += try end(turn,-sample.lag,duration,i == 5) }
            try log.write(to:folder.appendingPathComponent("\(i).jsonl"))
            names += try JSONSerialization.data(withJSONObject:["id":id,"thread_name":sample.title]) + Data([10])
        }
        try names.write(to:index)
        let file = folder.appendingPathComponent("0.jsonl")
        let app = AppState(local:local,defaults:defaults)
        defer { app.setForeground(false) }
        await app.refresh()
        precondition(app.error == nil && app.live.active.turns == 2 && app.sessions.count == samples.count)
        precondition(app.live.active.tokens.total == 135_456_789 && app.live.active.milliseconds == 0)
        precondition(app.live.rows[2].status == "缺少结束")
        let cases: [(Int64,String)] = [
            (0,"0"),(1500,"1.5K"),(99_900_000,"99.9M"),(99_999_999,"<1亿"),
            (100_000_000,"1亿"),(100_499_999,"1亿"),(100_500_000,"1.01亿"),
            (110_000_000,"1.1亿"),(123_456_789,"1.23亿"),(1_000_000_000,"10亿"),
            (12_345_678_999,"123.46亿"),(.max,"92233720368.55亿")
        ]
        for (value,expected) in cases {
            precondition(Fmt.short(value) == expected,"\(value) displayed as \(Fmt.short(value))")
            if value >= 100_000_000 { precondition(Fmt.count(value) == expected) }
        }
        precondition(Metric.tokens.tick(123_456_789) == "1.23亿" && Metric.tokens.tick(1_000_000_000) == "10亿")
        let active = app.live.rows[0]
        let csv = Export.values(active.metrics)
        precondition(csv[2].isEmpty && csv[9] == "123456789" && !csv.joined().contains("亿"))
        precondition(Pricing.rates.count == 22 && app.dashboard.totals.cost != nil)
        app.query.period = .all
        let original = app.dashboard.totals
        app.go(.monitor)
        app.togglePin(active.id)
        precondition(app.isPinned(active.id))
        let persisted = defaults.stringArray(forKey:"pinnedSessionHashes") ?? []
        precondition(persisted.count == 1 && !persisted[0].contains(active.id) && !persisted[0].contains(root.path))
        try await snapshot(app,name:"monitor-mac",width:1260,height:940)
        try await snapshot(app,name:"monitor-small",width:990,height:640,dark:true)
        app.openLive(active)
        precondition(app.entire && app.expanded == "turn-0")
        try await snapshot(app,name:"monitor-detail",width:1120,height:1010)
        app.back()
        app.go(.overview); app.metric = .tokens
        try await snapshot(app,name:"overview-large",width:1060,height:810)
        app.go(.sessions)
        app.search = "结算"; app.order = .tokens; app.descending = false
        let before = app.report!.finished
        await app.checkForChanges()
        precondition(app.report!.finished == before,"An idle probe must not trigger another scan")
        try append(file,usage("turn-0",100,0))
        await app.checkForChanges()
        precondition(app.report?.resumed == 1 && app.report?.cached == samples.count-1)
        precondition(app.search == "结算" && app.filteredRows.count == 1 && !app.descending && app.order == .tokens)
        precondition(app.dashboard.totals.tokens.total == original.tokens.total+100)
        precondition(app.dashboard.totals.milliseconds == original.milliseconds)
        app.query.scope = .agents
        app.go(.monitor)
        app.openLive(app.live.rows[0])
        precondition(app.detail?.id == active.id && app.expanded == "turn-0")
        app.privacy = true
        precondition(app.labels.isEmpty && !app.title(active.session).contains("月度") && !app.project(active.session.directory).contains("Northwind"))
        try append(file,usage("turn-0",35,0))
        await app.checkForChanges()
        precondition(app.selected == active.id && app.expanded == "turn-0" && app.entire && app.query.scope == .agents)
        app.back()
        precondition(app.page == .monitor && app.query.scope == .agents)
        try await snapshot(app,name:"monitor-private",width:1150,height:760,dark:true)
        app.query.scope = .main
        app.toggleRefresh()
        let freeze = app.displayTime
        precondition(!app.automatic && app.pausedAt != nil)
        let second = AppState(local:local,defaults:defaults)
        await second.refresh()
        precondition(!second.automatic && second.privacy && second.isPinned(active.id))
        let copy = base.appendingPathComponent("另一来源")
        try fm.copyItem(at:root,to:copy)
        await second.useFolder(copy)
        precondition(second.indexer.imported && !second.isPinned(active.id))
        await second.useLocal()
        precondition(!second.indexer.imported && second.isPinned(active.id))
        try append(file,end("turn-0",0,5_323_000))
        await app.checkForChanges()
        precondition(app.displayTime == freeze && app.live.active.turns == 2)
        await app.refresh()
        precondition(app.displayTime >= freeze && app.live.active.turns == 1)
        precondition(app.dashboard.totals.milliseconds == original.milliseconds+5_323_000)
        precondition(app.dashboard.totals.tokens.total == original.tokens.total+135)
        app.toggleRefresh()
        try append(folder.appendingPathComponent("1.jsonl"),end("turn-1",0,632_000,true))
        await app.checkForChanges()
        precondition(app.live.active.turns == 0)
        try await snapshot(app,name:"monitor-idle",width:990,height:640)
        app.setForeground(true)
        try await Task.sleep(for:.milliseconds(200))
        let watcher = LogEvents(root:root)
        let extra = try line("event_msg",0,["turn_id":"followup","type":"task_started"])
        try append(file,extra)
        var notified = false
        for _ in 0..<85 {
            try await Task.sleep(for:.milliseconds(100))
            if watcher.changed { notified = true }
            if app.live.active.turns == 1 { break }
        }
        precondition(app.live.active.turns == 1 && app.live.rows.first?.turn.id == "followup")
        precondition(app.dashboard.totals.milliseconds == original.milliseconds+5_323_000)
        app.setForeground(false)
        let bgTime = app.displayTime
        let bgReport = app.report!.finished
        try append(file,end("followup",1,1000))
        try await Task.sleep(for:.milliseconds(5300))
        precondition(app.displayTime == bgTime && app.report!.finished == bgReport && app.live.active.turns == 1)
        app.setForeground(true)
        for _ in 0..<70 {
            try await Task.sleep(for:.milliseconds(100))
            if app.live.active.turns == 0 { break }
        }
        precondition(app.live.active.turns == 0 && app.dashboard.totals.milliseconds == original.milliseconds+5_324_000)
        app.setForeground(false)
        precondition(app.live.rows[0].pinned)

        // Late arrival of a prompt without a timestamp must refresh a selected
        // conversation even if the turn and its previous activity time are unchanged.
        let startLate = try line("event_msg",2,["type":"task_started","turn_id":"late"])
        try append(file,startLate)
        await app.checkForChanges()
        app.privacy = false
        app.openLive(app.live.rows[0])
        for _ in 0..<60 where app.readingLabels { try await Task.sleep(for:.milliseconds(30)) }
        precondition(app.labels["late"] == nil && app.expanded == "late")
        let late = try JSONSerialization.data(withJSONObject:["type":"event_msg",
                          "payload":["type":"user_message","turn_id":"late","message":"分批写入的提问"]]) + Data([10])
        try append(file,late)
        await app.checkForChanges()
        for _ in 0..<60 where app.readingLabels { try await Task.sleep(for:.milliseconds(30)) }
        precondition(app.labels["late"] == "分批写入的提问" && app.expanded == "late")
        app.back()
        let privateRoot = base.appendingPathComponent("故障模拟")
        let privateFolder = privateRoot.appendingPathComponent("sessions")
        try fm.createDirectory(at:privateFolder,withIntermediateDirectories:true)
        let broken = privateFolder.appendingPathComponent("sample.jsonl")
        try fm.copyItem(at:file,to:broken)
        let fault = AppState(persist:false,local:Indexer(root:privateRoot,cache:base.appendingPathComponent("fault/usage-v1.sqlite")))
        await fault.refresh()
        let current = fault.dashboard.totals
        let successful = fault.report!.finished
        try append(broken,usage("late",200,3))
        try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:broken.path)
        if !fm.isReadableFile(atPath:broken.path) {
            await fault.checkForChanges()
            precondition(fault.error != nil && fault.dashboard.totals == current && fault.displayTime == successful)
            fault.privacy = true
            precondition(fault.error?.contains("故障模拟") != true)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:broken.path)
            await fault.checkForChanges()
            precondition(fault.report?.finished == successful)
            await fault.checkForChanges(at:.now.advanced(by:.seconds(31)))
            precondition(fault.error == nil && fault.dashboard.totals.tokens.total == current.tokens.total+200)
            let another = privateFolder.appendingPathComponent("other.jsonl")
            try fm.copyItem(at:folder.appendingPathComponent("1.jsonl"),to:another)
            try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:another.path)
            await fault.checkForChanges()
            precondition(fault.report?.failures == 1 && fault.sessions.count == 1)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:another.path)
            await fault.checkForChanges(at:.now.advanced(by:.seconds(31)))
            precondition(fault.report?.failures == 0 && fault.sessions.count == 2)
            print("Transient file failures, retry delay, prior snapshot and unchanged-stamp recovery passed")
        }
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:broken.path)
        print("Native monitor, \(notified ? "FSEvents + " : "")polling, frozen background, hot append, privacy, pin persistence, source isolation, exact export and 亿 boundaries passed")
    }
}
#endif
