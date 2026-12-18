import SwiftUI
import StatsCore

/// Limit once-a-second view updates to the digits. The list, charts and all
/// historical statistics are stable until a file or a turn's status changes.
struct LiveClock: View {
    let start: Date
    let frozen: Date?
    var size: Double = 15

    var body: some View {
        Group {
            if let frozen { digits(at:frozen) }
            else {
                SwiftUI.TimelineView(.periodic(from:.now,by:1)) { tick in
                    digits(at:tick.date)
                }
            }
        }
        .help("开始于 \(Fmt.date(start,"yyyy/MM/dd HH:mm:ss"))。按时钟推算，未计入历史执行耗时。")
    }
    private func digits(at now: Date) -> some View {
        Text(LiveActivity.clock(since:start,at:now)).numeric(size,weight:.semibold)
            .foregroundStyle(Color.accent)
    }
}

struct RefreshControl: View {
    let app: AppState
    var body: some View {
        Button { app.toggleRefresh() } label: {
            Label(app.automatic ? "暂停刷新" : "恢复刷新",systemImage:app.automatic ? "pause" : "play.fill")
                .fixedSize()
        }
        .buttonStyle(ControlStyle(selected:!app.automatic))
        .help(app.automatic ? "暂停前台自动刷新并冻结实时计时，可手动刷新。" : "恢复日志变更检测和实时计时。")
    }
}

struct PinButton: View {
    let app: AppState
    let id: String
    var compact = false
    var body: some View {
        let pinned = app.isPinned(id)
        let title = pinned ? "取消置顶" : "置顶到实时监控"
        let icon = Image(systemName:pinned ? "pin.fill" : "pin")
        Group {
            if compact {
                Button { app.togglePin(id) } label: {
                    icon.font(.system(size:14,weight:.medium)).frame(width:28,height:28)
                        .foregroundStyle(pinned ? Color.accent : .faint)
                        .background(pinned ? Color.accentWash : .clear,in:RoundedRectangle(cornerRadius:8))
                        .contentShape(Rectangle())
                }
            } else {
                Button { app.togglePin(id) } label: {
                    HStack { icon; Text(pinned ? "已置顶" : "置顶") }.fixedSize()
                }.buttonStyle(ControlStyle(selected:pinned,compact:true))
            }
        }
        .help(title).accessibilityLabel(title)
    }
}

struct MonitorPage: View {
    @Bindable var app: AppState

    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                LiveSummary(app:app)
                Panel(inset:0) {
                    VStack(spacing:0) {
                        HStack(spacing:10) {
                            SectionHeading(title:"最近活动",hint:"按每个会话最新一轮的日志时间排序。固定会话会保留在列表顶部。")
                            Spacer()
                            Text("最近 \(LiveSnapshot.recentLimit) 个会话，另含全部置顶和进行中会话").smallText()
                        }.padding(.horizontal,20).frame(height:54)
                        if app.live.rows.isEmpty {
                            Hairline()
                            Text("日志中还没有可显示的任务。").smallText().frame(height:82)
                        } else {
                            tableHeader
                            LazyVStack(spacing:0) {
                                ForEach(app.live.rows) { row in
                                    ActivityRow(app:app,item:row).id(row.id)
                                    if row.id != app.live.rows.last?.id { Hairline().padding(.leading,18) }
                                }
                            }.scrollTargetLayout()
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius:16))
                HStack(alignment:.top,spacing:6) {
                    Image(systemName:"info.circle")
                    Text("最近 15 分钟有日志活动且尚未结束的最新一轮显示为「进行中」。超过 15 分钟或已归档仍无结束记录时显示「缺少结束」。实时计时包含等待，历史耗时只计已结束的轮次。")
                        .fixedSize(horizontal:false,vertical:true).lineSpacing(3)
                    Spacer(minLength:0)
                }.smallText()
            }.padding(.horizontal,26).padding(.bottom,25)
        }.scrollPosition(id:$app.monitorAnchor)
    }

    private var tableHeader: some View {
        HStack(spacing:9) {
            Color.clear.frame(width:28)
            Text("会话 / 最新一轮").frame(maxWidth:.infinity,alignment:.leading)
            Text("状态").frame(width:68,alignment:.leading)
            Text("本轮耗时").frame(width:88,alignment:.trailing)
            Text("Token").frame(width:80,alignment:.trailing)
            Text("API 估算").frame(width:92,alignment:.trailing)
            Text("最后活动").frame(width:90,alignment:.trailing)
            Color.clear.frame(width:14)
        }.smallText().padding(.horizontal,18).frame(height:34).background(Color.subtle.opacity(0.68))
    }
}

private struct LiveSummary: View {
    let app: AppState
    var body: some View {
        let stats = app.live.active
        Panel {
            VStack(alignment:.leading,spacing:16) {
                HStack(spacing:8) {
                    SectionHeading(title:"进行中的任务",hint:"根据本地日志推断，无法识别 Codex 窗口当前选中的会话。")
                    Pill(text:stats.turns == 0 ? "暂无进行中" : "\(stats.turns) 轮",tint:stats.turns == 0 ? .muted : .good)
                    Spacer()
                    Text("仅合计进行中轮次的已记录用量").smallText()
                }
                if let earliest = app.live.earliest {
                    HStack(spacing:16) {
                        VStack(alignment:.leading,spacing:6) {
                            Text("最长进行时间").smallText()
                            LiveClock(start:earliest,frozen:app.frozenTime,size:26)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Hairline(vertical:true).frame(height:41)
                        figure("已记录 Token",Fmt.tokens(stats)).help(Fmt.tokenHint(stats))
                        Hairline(vertical:true).frame(height:41)
                        figure("缓存命中率",stats.tokens.input == 0 ? "—" : Fmt.percent(stats.tokens.cacheRate))
                            .help("缓存读取量占全部输入的比例")
                        Hairline(vertical:true).frame(height:41)
                        figure("API 估算",Fmt.money(stats),.amber).help(Fmt.priceHint(stats))
                    }
                    if stats.tokens.itemized > 0 { TokenStrip(tokens:stats.tokens) }
                    if stats.measured < stats.turns || stats.missingPrice {
                        let missing = stats.missingPrice ? "  ·  \(Fmt.short(stats.unpriced)) Token 未计价" : ""
                        Text("已记录用量 \(stats.measured) / \(stats.turns) 轮" + missing).smallText(.amber)
                            .help(Fmt.priceHint(stats))
                    }
                } else {
                    HStack(spacing:12) {
                        Glyph(name:"waveform.path.ecg",color:.accent,size:40)
                        VStack(alignment:.leading,spacing:5) {
                            Text("当前没有检测到进行中的任务").font(.system(size:15,weight:.semibold))
                            Text("可在下方或会话详情中置顶任务，下一轮活动会显示在这里。").smallText()
                        }
                    }
                }
            }
        }
    }
    private func figure(_ name: String,_ value: String,_ color: Color = .ink) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(name).smallText()
            Text(value).numeric(25,weight:.semibold).foregroundStyle(color).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

extension Tokens {
    var pieces: [(String,Int64,Color)] {
        [("缓存读取",cached,.teal),("普通输入",ordinaryInput,.accent),
         ("缓存写入",written,.violet),("模型输出",output,.orangeBar)]
    }
}

private struct TokenStrip: View {
    let tokens: Tokens
    var body: some View {
        let slices = tokens.pieces.filter { $0.1 > 0 }
        let total = Double(max(1,tokens.itemized))
        VStack(spacing:10) {
            GeometryReader { geo in
                HStack(spacing:0) {
                    ForEach(slices,id:\.0) { name,value,tint in
                        tint.frame(width:geo.size.width * Double(value)/total)
                            .help("\(name) · \(Fmt.comma(value)) Token · \(Fmt.percent(Double(value)/total))")
                    }
                }.clipShape(Capsule())
            }.frame(height:9)
            HStack(spacing:20) {
                ForEach(slices,id:\.0) { name,value,tint in
                    HStack(spacing:6) {
                        Circle().fill(tint).frame(width:8,height:8)
                        Text(name).smallText()
                        Text(Fmt.short(value)).numeric(13)
                    }.help("\(name) · \(Fmt.comma(value)) Token · \(Fmt.percent(Double(value)/total))")
                }
                Spacer(minLength:0)
            }
        }
    }
}

private struct ActivityRow: View {
    let app: AppState
    let item: LiveActivity
    private var tint: Color {
        if item.running { return .good }
        return item.turn.status == .completed ? .muted : .amber
    }
    var body: some View {
        let m = item.metrics
        let session = item.session
        let archived = session.archived ? "  ·  已归档" : ""
        let heading = app.title(session)
        let subtitle = "第 \(session.turns.count) 轮  ·  \(session.kind.rawValue)  ·  \(app.project(session.directory))" + archived
        HStack(spacing:9) {
            PinButton(app:app,id:item.id,compact:true)
            Button { app.openLive(item) } label: {
                HStack(spacing:9) {
                    VStack(alignment:.leading,spacing:5) {
                        Text(heading).font(.system(size:14,weight:.medium)).lineLimit(1)
                        Text(subtitle).font(.system(size:11)).foregroundStyle(Color.muted).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading).help(heading + "\n" + subtitle)
                    Pill(text:item.status,tint:tint).frame(width:68,alignment:.leading)
                        .help(item.running ? "按最新活动推断，可能包含等待。" : item.turn.status == .open ? "缺少结束事件，已停止推算时间。" : item.status)
                    Group {
                        if item.running {
                            LiveClock(start:item.turn.start,frozen:app.frozenTime)
                        } else {
                            Text((item.turn.estimated ? "≈ " : "") + Fmt.time(m)).numeric()
                                .help(Fmt.ms(item.turn.duration))
                        }
                    }.frame(width:88,alignment:.trailing)
                    Text(Fmt.tokens(m)).numeric().frame(width:80,alignment:.trailing).help(Fmt.tokenHint(m))
                    Text(Fmt.money(m)).numeric().frame(width:92,alignment:.trailing).help(Fmt.priceHint(m))
                    Text(Fmt.date(item.observed,Calendar.current.isDate(item.observed,inSameDayAs:app.now) ? "HH:mm:ss" : "M/d HH:mm"))
                        .numeric(12,weight:.regular).foregroundStyle(Color.muted).frame(width:90,alignment:.trailing)
                        .help(Fmt.date(item.observed,"yyyy/MM/dd HH:mm:ss"))
                    Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
                        .frame(width:14).foregroundStyle(Color.faint)
                }.frame(height:63).contentShape(Rectangle())
            }.accessibilityHint("查看最新一轮")
        }.padding(.horizontal,18).modifier(HoverRow())
    }
}
