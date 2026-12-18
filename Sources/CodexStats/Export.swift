import SwiftUI
import UniformTypeIdentifiers
import StatsCore

@MainActor enum Export {
    static func sessions(_ rows: [SessionRow],app: AppState) {
        let head = ["会话","项目","会话类型","归档","最近一轮","模型","轮次","已计时轮次","执行毫秒","有用量轮次","输入含缓存","缓存输入","缓存写入","输出","推理","总 Token","未计价 Token","API 估算 USD"]
        let body = rows.map { row -> [String] in
            let s = row.session
            let m = row.metrics
            return [app.title(s),app.privacy ? app.project(s.directory) : s.directory,s.kind.rawValue,s.archived ? "是" : "否",Fmt.date(row.latest,"yyyy-MM-dd HH:mm:ss"),row.models.joined(separator:" / ")] + values(m)
        }
        write([head]+body,name:"Codex-会话",app:app)
    }

    static func turns(_ row: SessionRow,app:AppState) {
        let head = ["轮次","开始时间","结束时间","状态","模型","推理强度","首 Token 毫秒","工具调用","耗时来源","轮次数","已计时轮次","执行毫秒","有用量轮次","输入含缓存","缓存输入","缓存写入","输出","推理","总 Token","未计价 Token","API 估算 USD"]
        let body = row.numbered.map { number,turn -> [String] in
            let end = turn.end.map { Fmt.date($0,"yyyy-MM-dd HH:mm:ss") } ?? ""
            let ttft = turn.firstToken.map { String($0) } ?? ""
            let how = turn.duration == nil ? "" : (turn.estimated ? "按起止时间计算" : "日志")
            let fixed = [String(number),Fmt.date(turn.start,"yyyy-MM-dd HH:mm:ss"),end,turn.status.rawValue,turn.models.joined(separator:" / "),turn.effort ?? "",ttft,String(turn.calls),how]
            return fixed + values(turn.metrics)
        }
        write([head]+body,name:"Codex-逐轮明细",app:app)
    }
    static func values(_ m: Metrics) -> [String] {
        var fields = [String(m.turns),String(m.timed),m.timed > 0 ? String(m.milliseconds) : "",String(m.measured)]
        let counts = [m.tokens.input,m.tokens.cached,m.tokens.written,m.tokens.output,m.tokens.reasoning,m.tokens.total,m.unpriced]
        fields += counts.map { m.measured > 0 ? String($0) : "" }
        fields.append(m.cost.map { String(format:"%.8f",locale:Locale(identifier:"en_US_POSIX"),$0) } ?? "")
        return fields
    }
    static func write(_ rows: [[String]],name:String,app:AppState) {
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.commaSeparatedText]
        dialog.nameFieldStringValue = name + "-" + Fmt.date(Date(),"yyyyMMdd") + ".csv"
        dialog.canCreateDirectories = true
        guard dialog.runModal() == .OK, let target = dialog.url else { return }
        do { try CSV.render(rows).write(to:target,atomically:true,encoding:.utf8) }
        catch {
            let alert = NSAlert()
            alert.messageText = "CSV 未能保存"
            alert.informativeText = app.privacy ? "请检查目标目录的写入权限和可用空间，再选择保存位置。" : error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle:"好")
            alert.runModal()
        }
    }
}
