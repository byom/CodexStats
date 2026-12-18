import SwiftUI
import StatsCore

struct DetailPage: View {
    @Bindable var app: AppState
    let row: SessionRow
    @State private var metric: Metric = .duration
    var body: some View {
        let parts = row.numbered
        let maxDuration = row.turns.compactMap(\.duration).max() ?? 0
        VStack(spacing:0) {
            HStack(spacing:10) {
                Button { app.back() } label: {
                    HStack(spacing:5) { Image(systemName:"chevron.left").font(.system(size:11,weight:.semibold)); Text(app.page.rawValue) }
                }.buttonStyle(ControlStyle(compact:true)).keyboardShortcut("[",modifiers:.command)
                Text("/").foregroundStyle(Color.faint)
                Text(app.project(row.session.directory)).foregroundStyle(Color.muted).lineLimit(1)
                if row.session.archived { Pill(text:"已归档") }
                Spacer()
                PinButton(app:app,id:row.id)
                Button { app.privacy.toggle() } label: {
                    Image(systemName:app.privacy ? "eye.slash" : "eye")
                }.buttonStyle(ControlStyle(selected:app.privacy,compact:true)).help("隐私模式")
                Button { Export.turns(row,app:app) } label: { Label("导出明细",systemImage:"square.and.arrow.up") }
                    .buttonStyle(ControlStyle(compact:true))
            }.padding(.top,33).font(.system(size:13)).padding(.bottom,15)
            HStack(spacing:12) {
                Text(app.title(row.session)).font(.system(size:22,weight:.semibold)).lineLimit(1).textSelection(.enabled)
                    .help(app.title(row.session))
                Spacer(minLength:5)
                if app.page != .monitor && (row.session.turns.count != app.detailWindowCount || app.query.model != nil) {
                    HStack(spacing:0) {
                        ForEach([false,true],id:\.self) { full in
                            Button { app.entire = full; app.expanded = nil } label: {
                                Text(full ? "完整会话" : "筛选范围").font(.system(size:12,weight:.medium))
                                    .padding(.horizontal,10).frame(height:27)
                                    .foregroundStyle(app.entire == full ? Color.accent : Color.muted)
                                    .background(app.entire == full ? Color.accentWash : .clear,in:RoundedRectangle(cornerRadius:7))
                            }
                        }
                    }.padding(3).background(Color.panel,in:RoundedRectangle(cornerRadius:9)).fixedSize()
                }
            }.padding(.bottom,13)
            if let issue = app.error {
                WarningStrip(message:issue + " 当前显示上次成功读取的快照。")
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing:15) {
                        detailStats
                        GeometryReader { geo in
                            HStack(spacing:16) {
                                Panel {
                                    VStack(alignment:.leading,spacing:14) {
                                        HStack(spacing:8) {
                                            SectionHeading(title:"各轮用量",hint:"点击柱形定位到该轮明细。横轴沿用该会话原始轮次。")
                                            Spacer()
                                            MetricSwitch(pick:$metric)
                                        }
                                        UsagePlot(data:parts.map {
                                            PlotDatum(id:$0.turn.id,name:"#\($0.number)",caption:"第 \($0.number) 轮 · \(Fmt.date($0.turn.start,"HH:mm"))",metrics:$0.turn.metrics)
                                        },metric:metric,selected:parts.firstIndex { $0.turn.id == app.expanded }) { index in
                                            let id = parts[index].turn.id
                                            app.expanded = id
                                            Task { @MainActor in
                                                await Task.yield()
                                                withAnimation(.easeOut(duration:0.22)) { reader.scrollTo(id,anchor:.top) }
                                            }
                                        }.padding(.horizontal,3).padding(.bottom,3)
                                    }
                                }
                                TokenCard(stats:row.metrics).frame(width:min(364,max(275,geo.size.width*0.33)))
                            }
                        }.frame(height:290)
                        Panel(inset:0) {
                            LazyVStack(spacing:0) {
                                HStack(spacing:9) {
                                    SectionHeading(title:"逐轮明细")
                                    Text("\(parts.count) 轮").smallText()
                                    Spacer()
                                    if app.readingLabels { ProgressView().controlSize(.small); Text("正在读取摘要").smallText() }
                                    if app.privacy { Label("摘要已隐藏",systemImage:"eye.slash").smallText() }
                                }.padding(.horizontal,20).frame(height:51)
                                turnHead
                                ForEach(parts,id:\.turn.id) { item in
                                    TurnRow(app:app,turn:item.turn,number:item.number,
                                            maxDuration:maxDuration,session:row.session)
                                        .id(item.turn.id)
                                    if item.turn.id != parts.last?.turn.id { Hairline().padding(.leading,20) }
                                }
                            }
                        }.clipShape(RoundedRectangle(cornerRadius:16))
                        AccuracyNote(stats:row.metrics,scope:app.page == .monitor ? .all : app.query.scope)
                    }.padding(.bottom,24)
                }.onAppear {
                    if let id = app.expanded, !app.rendering {
                        Task { @MainActor in
                            try? await Task.sleep(for:.milliseconds(120))
                            reader.scrollTo(id,anchor:.top)
                        }
                    }
                }
            }
        }.padding(.horizontal,26)
        .background(Button("") { app.back() }.keyboardShortcut(.escape,modifiers:[]).opacity(0).frame(width:0,height:0))
        .onAppear {
            if app.page == .monitor && row.metrics.measured > 0 { metric = .tokens }
            else if app.page != .sessions { metric = app.metric }
        }
    }

    var turnHead: some View {
        HStack(spacing:12) {
            Text("轮次 / 提问摘要").frame(maxWidth:.infinity,alignment:.leading)
            Text("状态").frame(width:64,alignment:.leading)
            Text("执行耗时").frame(width:144,alignment:.trailing)
            Text("Token").frame(width:80,alignment:.trailing)
            Text("API 估算").frame(width:85,alignment:.trailing)
            Color.clear.frame(width:13)
        }.smallText().padding(.horizontal,19).frame(height:33).background(Color.subtle.opacity(0.65))
    }

    var detailStats: some View {
        Panel(inset:17) {
            let m = row.metrics
            VStack(alignment:.leading,spacing:15) {
                HStack(spacing:17) {
                    DetailFigure(label:"执行耗时",value:Fmt.time(m),icon:"clock",tint:.accent)
                        .help(Fmt.timeHint(m))
                    Hairline(vertical:true).frame(height:42)
                    DetailFigure(label:"任务轮次",value:"\(m.turns)",icon:"bubble.left.and.bubble.right",tint:.violet)
                    Hairline(vertical:true).frame(height:42)
                    DetailFigure(label:"总 Token",value:Fmt.tokens(m),icon:"square.stack.3d.up",tint:.teal)
                        .help(Fmt.tokenHint(m))
                    Hairline(vertical:true).frame(height:42)
                    DetailFigure(label:"API 估算",value:Fmt.money(m),icon:"dollarsign.circle",tint:.amber)
                        .help(Fmt.priceHint(m))
                }
                Hairline()
                HStack(spacing:14) {
                    if let s = row.turns.first {
                        Label(Fmt.date(s.start,"yyyy/MM/dd HH:mm"),systemImage:"calendar")
                    }
                    if let gap = row.gap, (app.query.model == nil || app.entire) {
                        Text("跨度 \(Fmt.span(row.span))")
                        Text("轮间空闲 \(Fmt.span(gap))").help("相邻两轮之间没有任务执行的时间。重叠区间只计算一次。")
                    } else { Text("已计时 \(m.timed) / \(m.turns) 轮") }
                    Spacer()
                    Text("\(m.calls) 次工具调用")
                    Pill(text:row.session.kind.rawValue,tint:.accent)
                }.smallText().lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }
}

extension AppState {
    var detailWindowCount: Int { rowsByHour.first(where:{ $0.id == selected })?.turns.count ?? 0 }
}

private struct DetailFigure: View {
    var label: String
    var value: String
    var icon: String
    var tint: Color
    var body: some View {
        HStack(spacing:11) {
            Glyph(name:icon,color:tint,size:36)
            VStack(alignment:.leading,spacing:4) {
                Text(label).smallText()
                Text(value).numeric(21,weight:.semibold).textSelection(.enabled)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct TurnRow: View {
    @Bindable var app: AppState
    let turn: Turn
    let number: Int
    let maxDuration: Int64
    let session: Session
    var running: Bool {
        guard turn.status == .open, session.turns.last?.id == turn.id else { return false }
        return app.live.rows.contains { $0.id == session.id && $0.running && $0.turn.id == turn.id }
    }
    var active: Bool { app.expanded == turn.id }
    var tint: Color {
        if running { return .good }
        switch turn.status { case .completed: return .good; case .interrupted: return .amber; case .open: return .muted }
    }
    var body: some View {
        let m = turn.metrics
        let title = app.labels[turn.id] ?? "第 \(number) 轮任务"
        VStack(spacing:0) {
            Button {
                withAnimation(.easeOut(duration:0.14)) { app.expanded = active ? nil : turn.id }
            } label: {
                HStack(spacing:12) {
                    HStack(spacing:11) {
                        Text("#\(number)").numeric(12,weight:.semibold).frame(width:32,alignment:.leading).foregroundStyle(Color.accent)
                        VStack(alignment:.leading,spacing:4) {
                            Text(title).font(.system(size:14,weight:.medium)).lineLimit(1).help(title)
                            Text("\(Fmt.date(turn.start,"MM/dd HH:mm:ss"))   ·   \(turn.modelLabel)")
                                .smallText().lineLimit(1)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Pill(text:running ? "进行中" : turn.status == .open ? "缺少结束" : turn.status.rawValue,tint:tint).frame(width:64,alignment:.leading)
                    HStack(spacing:7) {
                        if running {
                            LiveClock(start:turn.start,frozen:app.frozenTime,size:14)
                        } else {
                            MiniBar(fraction:maxDuration > 0 ? Double(turn.duration ?? 0)/Double(maxDuration) : 0).frame(width:50)
                            Text((turn.estimated ? "≈ " : "") + Fmt.time(m)).numeric().frame(width:86,alignment:.trailing)
                        }
                    }.frame(width:144,alignment:.trailing)
                    Text(Fmt.tokens(m)).numeric().frame(width:80,alignment:.trailing).help(Fmt.tokenHint(m))
                    Text(Fmt.money(m)).numeric().frame(width:85,alignment:.trailing).help(Fmt.priceHint(m))
                    Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(Color.faint)
                        .rotationEffect(.degrees(active ? 90 : 0)).frame(width:13)
                }.padding(.horizontal,19).frame(height:64).modifier(HoverRow(selected:active))
            }
            if active {
                VStack(alignment:.leading,spacing:14) {
                    if let text = app.labels[turn.id] {
                        Text(text).font(.system(size:13)).textSelection(.enabled).lineSpacing(4).lineLimit(4)
                    }
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:4),alignment:.leading,spacing:14) {
                        field("模型",turn.models.joined(separator:" / "))
                        field("推理强度",turn.effort ?? "—")
                        field("首 Token 等待",Fmt.ms(turn.firstToken))
                        field("工具调用","\(turn.calls) 次")
                        tokenField("普通输入",m.tokens.ordinaryInput,measured:m.measured > 0)
                        tokenField("缓存读取",m.tokens.cached,measured:m.measured > 0)
                        tokenField("缓存写入",m.tokens.written,measured:m.measured > 0)
                        tokenField("模型输出",m.tokens.output,measured:m.measured > 0)
                        tokenField("推理 Token（明细）",m.tokens.reasoning,measured:m.measured > 0)
                        tokenField("输入合计",m.tokens.input,measured:m.measured > 0)
                        field("开始时间",Fmt.date(turn.start,"MM/dd HH:mm:ss"))
                        field("结束时间",turn.end.map { Fmt.date($0,"MM/dd HH:mm:ss") } ?? "—")
                        field("最后活动",turn.lastActivity.map { Fmt.date($0,"MM/dd HH:mm:ss") } ?? "—")
                        field(turn.estimated ? "推算耗时" : "记录耗时",Fmt.ms(turn.duration))
                        tokenField("总 Token",m.tokens.total,measured:m.measured > 0)
                        field("API 估算（USD）",m.cost.map { Fmt.preciseCash($0) + (m.missingPrice ? "*" : "") } ?? "—",
                              exact:m.cost.map { "$" + Fmt.decimal($0,digits:8) + (m.missingPrice ? "*" : "") })
                    }
                    if m.measured > 0 {
                        let tiers = Set(turn.buckets.map { $0.tier == "priority" ? "Fast" : $0.tier == "default" ? "Standard" : $0.tier }).sorted().joined(separator:" / ")
                        Text("\(tiers)  ·  \(turn.isFallback ? "累计快照差值" : "\(m.requests) 次模型请求")  ·  长上下文 \(turn.buckets.filter(\.long).reduce(0){$0+$1.requests}) 次")
                            .smallText()
                    }
                    if m.tokens.discrepancy != 0 {
                        Text("日志总数为 \(Fmt.count(m.tokens.total))，输入与输出合计 \(Fmt.count(m.tokens.itemized))。构成图和估算费用使用分项数据。").smallText(.amber)
                    }
                    if m.missingPrice || m.measured == 0 || m.timed == 0 {
                        let message = m.measured == 0 ? "本轮缺少独立用量记录。" : m.missingPrice ? "有 \(Fmt.count(m.unpriced)) Token 缺少对应价格。" : ""
                        Text(message + (m.timed == 0 ? "尚无完整结束记录，耗时未计入合计。" : "")).smallText(.amber)
                    }
                }.padding(.horizontal,26).padding(.vertical,18).background(Color.subtle.opacity(0.7))
            }
        }
    }
    func tokenField(_ key: String, _ n: Int64, measured: Bool) -> some View {
        field(key,measured ? Fmt.count(n) : "—",exact:measured ? Fmt.comma(n) : nil)
    }
    func field(_ key: String, _ val: String, exact: String? = nil) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(key).smallText()
            Text(val).numeric(13).textSelection(.enabled).help(exact ?? val)
        }
    }
}
