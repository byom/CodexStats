import SwiftUI
import StatsCore

struct OverviewPage: View {
    @Bindable var app: AppState
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                SummaryStrip(board:app.dashboard,compare:app.query.period != .all)
                GeometryReader { geo in
                    HStack(spacing:16) {
                        TrendCard(app:app)
                        TokenCard(stats:app.dashboard.totals).frame(width:min(372,max(276,geo.size.width*0.325)))
                    }
                }.frame(height:293)
                Panel(inset:0) {
                    VStack(spacing:0) {
                        HStack(spacing:10) {
                            SectionHeading(title:app.metric == .duration ? "耗时最长的会话" : app.metric == .cost ? "估算费用最高的会话" : "Token 用量最高的会话")
                            Spacer()
                            Button { app.seeSessions(order:.forMetric(app.metric)) } label: {
                                HStack(spacing:5) {
                                    Text("全部 \(app.dashboard.rows.count) 个会话")
                                    Image(systemName:"arrow.right").font(.system(size:11,weight:.semibold))
                                }.foregroundStyle(Color.accent).font(.system(size:13,weight:.medium))
                            }
                        }.padding(.horizontal,20).frame(height:55)
                        SessionTable(app:app,rows:Array(app.top.prefix(5)),ranked:true)
                    }
                }.clipShape(RoundedRectangle(cornerRadius:16))
                AccuracyNote(stats:app.dashboard.totals,scope:app.query.scope)
            }.padding(.horizontal,26).padding(.bottom,25)
        }
    }
}

struct AccuracyNote: View {
    var stats: Metrics
    var scope: Scope
    var body: some View {
        let detail = stats.missingPrice ? " · * 已计价 \(Fmt.percent(stats.tokenCoverage)) 的 Token" : ""
        let time = stats.timed < stats.turns ? " · \(stats.turns-stats.timed) 轮无完整耗时" : ""
        let usage = stats.measured < stats.turns ? " · \(stats.turns-stats.measured) 轮无用量记录" : ""
        let source = scope == .main ? "主会话不含子任务" : "并行任务分别计时"
        HStack(alignment:.firstTextBaseline,spacing:6) {
            Image(systemName:"info.circle")
            Text("\(source)\(time)\(usage)\(detail) · API 估算仅供参考，实际扣费以账单为准。")
            Spacer()
        }.font(.system(size:12)).foregroundStyle(Color.muted)
            .help(Fmt.priceHint(stats) + "\n" + Fmt.timeHint(stats))
    }
}

struct SessionsPage: View {
    @Bindable var app: AppState
    @FocusState private var focused: Bool
    var body: some View {
        let visible = app.filteredRows
        let stats = visible.reduce(Metrics()) { $0 + $1.metrics }
        VStack(spacing:14) {
            HStack(spacing:10) {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").foregroundStyle(Color.muted)
                    TextField("搜索会话、项目或模型",text:$app.search).textFieldStyle(.plain).focused($focused)
                    if !app.search.isEmpty {
                        Button { app.search = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(Color.faint) }
                            .accessibilityLabel("清除搜索")
                    }
                }.font(.system(size:13)).padding(.horizontal,11).frame(height:36)
                    .background(Color.panel,in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(focused ? Color.accent : .rule))
                    .frame(maxWidth:350)
                if let hour = app.focusHour {
                    Button { app.focusHour = nil } label: {
                        let repeated = app.dashboard.days.until.timeIntervalSince(app.dashboard.days.start) > 86400
                        let label = repeated ? Fmt.date(hour,"HH:mm Z") : Fmt.date(hour,"HH:mm") + " – " + Fmt.date(min(hour.addingTimeInterval(3600),app.dashboard.days.until),"HH:mm")
                        HStack { Text(label); Image(systemName:"xmark") }
                    }.buttonStyle(ControlStyle(selected:true,compact:true))
                }
                Spacer()
                Menu {
                    Button("全部模型") { app.query.model = nil }
                    Divider()
                    ForEach(app.dashboard.modelFilters,id:\.self) { model in
                        Button { app.query.model = model } label: {
                            if app.query.model == model { Label(model,systemImage:"checkmark") } else { Text(model) }
                        }
                    }
                } label: {
                    Label(app.query.model ?? "全部模型",systemImage:"cpu")
                }.menuStyle(.borderlessButton).fixedSize().font(.system(size:13))
                if app.query.model != nil {
                    Button { app.query.model = nil } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(Color.faint) }.help("移除模型筛选")
                }
                Button {
                    Export.sessions(visible,app:app)
                } label: { Label("导出 CSV",systemImage:"square.and.arrow.up") }
                    .buttonStyle(ControlStyle()).disabled(visible.isEmpty)
            }
            if visible.isEmpty {
                BlankState(icon:"magnifyingglass",title:"没有匹配的会话",message:"尝试其他关键词或取消筛选。",action:"清除筛选") {
                    app.search = ""; app.focusHour = nil; app.query.model = nil
                }
            } else {
                HStack(spacing:16) {
                    Text("\(visible.count) 个会话").fontWeight(.semibold)
                    Text("\(stats.turns) 轮")
                    Label(Fmt.time(stats),systemImage:"clock").help(Fmt.timeHint(stats))
                    Text("\(Fmt.tokens(stats)) Token").help(Fmt.tokenHint(stats))
                    Text(Fmt.money(stats)).help(Fmt.priceHint(stats))
                    Spacer()
                    Text("点击表头排序").smallText(.faint)
                }.font(.system(size:13).monospacedDigit()).foregroundStyle(Color.muted).lineLimit(1)
                if app.dashboard.overlappingModels {
                    WarningStrip(message:"包含多模型轮次。用量按模型拆分，耗时显示整轮时间。")
                }
                Panel(inset:0) {
                    VStack(spacing:0) {
                        TableHead(app:app,ranked:false)
                        Hairline()
                        ScrollView {
                            SessionTable(app:app,rows:visible,ranked:false)
                        }.id("\(app.order.rawValue)-\(app.descending)-\(app.search)-\(app.query.period.rawValue)")
                    }
                }.clipShape(RoundedRectangle(cornerRadius:16))
                AccuracyNote(stats:stats,scope:app.query.scope)
            }
        }.padding(.horizontal,26).padding(.bottom,18)
        .background(Button("") { focused = true }.keyboardShortcut("f",modifiers:.command).opacity(0).frame(width:0,height:0))
    }
}

struct SessionTable: View {
    @Bindable var app: AppState
    let rows: [SessionRow]
    var ranked: Bool
    var body: some View {
        let sort = ranked ? Order.forMetric(app.metric) : app.order
        let maxDuration = Double(max(1, rows.map { $0.metrics.milliseconds }.max() ?? 0))
        let maxValue = rows.map { sort.value($0) }.max() ?? 0
        LazyVStack(spacing:0) {
            if ranked { TableHead(app:app,ranked:true); Hairline() }
            ForEach(rows) { row in
                let fraction = maxValue > 0 ? max(0,sort.value(row)/maxValue) : 0
                Button { app.open(row) } label: {
                    HStack(spacing:12) {
                        HStack(spacing:10) {
                            if ranked {
                                let rank = (rows.firstIndex(where:{ $0.id == row.id }) ?? 0)+1
                                Text(String(format:"%02d",rank)).numeric(12,weight:.semibold)
                                    .foregroundStyle(rank == 1 ? Color.accent : Color.muted).frame(width:23)
                            } else {
                                Glyph(name:row.session.archived ? "archivebox" : row.session.kind.main ? "bubble.left" : "arrow.triangle.branch",
                                      color:row.session.archived ? .muted : .accent,size:30)
                            }
                            VStack(alignment:.leading,spacing:4) {
                                HStack(spacing:5) {
                                    Text(app.title(row.session)).font(.system(size:14,weight:.medium)).lineLimit(1)
                                    if row.session.archived && ranked {
                                        Image(systemName:"archivebox").foregroundStyle(Color.faint).font(.system(size:11))
                                    }
                                }
                                HStack(spacing:5) {
                                    Text(app.project(row.session.directory)).lineLimit(1).truncationMode(.middle)
                                    Text("·")
                                    Text(Fmt.date(row.latest)).fixedSize()
                                    if !ranked && !row.session.kind.main { Text("· \(row.session.kind.rawValue)").lineLimit(1) }
                                    if !ranked && row.session.archived { Text("· 已归档").lineLimit(1) }
                                }.font(.system(size:11)).foregroundStyle(Color.muted)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).help(app.title(row.session))
                        Text("\(row.turns.count)").numeric().frame(width:45,alignment:.trailing)
                        HStack(spacing:11) {
                            if sort == .duration {
                                MiniBar(fraction:fraction).frame(width:64)
                            } else {
                                MiniBar(fraction:Double(row.metrics.milliseconds)/maxDuration,tint:sort == .recent ? .accent : .muted).frame(width:64)
                            }
                            Text(Fmt.time(row.metrics)).numeric().frame(width:84,alignment:.trailing)
                        }.frame(width:160,alignment:.trailing).help(Fmt.timeHint(row.metrics))
                        tableNumber(Fmt.tokens(row.metrics),highlight:sort == .tokens,fraction:fraction,color:.teal)
                            .help(Fmt.tokenHint(row.metrics))
                        tableNumber(Fmt.money(row.metrics),highlight:sort == .cost,fraction:fraction,color:.amber)
                            .help(Fmt.priceHint(row.metrics))
                        Image(systemName:"chevron.right").font(.system(size:10,weight:.medium)).frame(width:13).foregroundStyle(Color.faint)
                    }.padding(.horizontal,19).frame(height:ranked ? 57 : 63).modifier(HoverRow())
                }.buttonStyle(.plain)
                if row.id != rows.last?.id { Hairline().padding(.leading,20) }
            }
        }
    }
    func tableNumber(_ text: String,highlight: Bool,fraction: Double,color:Color) -> some View {
        VStack(alignment:.trailing,spacing:4) {
            Text(text).numeric()
            if highlight { MiniBar(fraction:fraction,tint:color,height:3.5).frame(width:62) }
        }.frame(width:92,alignment:.trailing)
    }
}

struct TableHead: View {
    @Bindable var app: AppState
    var ranked: Bool
    var body: some View {
        HStack(spacing:12) {
            heading(.recent,label:ranked ? "会话 / 项目" : "会话 / 最近活动")
                .frame(maxWidth:.infinity,alignment:.leading)
            heading(.turns).frame(width:45,alignment:.trailing)
            heading(.duration).frame(width:160,alignment:.trailing)
            heading(.tokens).frame(width:92,alignment:.trailing)
            heading(.cost).frame(width:92,alignment:.trailing)
            Color.clear.frame(width:13)
        }.padding(.horizontal,19).frame(height:ranked ? 33 : 42)
            .background(Color.subtle.opacity(0.62))
    }
    func heading(_ order: Order,label: String? = nil) -> some View {
        let selected = ranked ? Order.forMetric(app.metric) == order : app.order == order
        return Button {
            if ranked { app.seeSessions(order:order) }
            else { app.sort(by:order) }
        } label: {
            HStack(spacing:3) {
                Text(label ?? order.rawValue)
                if selected {
                    Image(systemName:ranked || app.descending ? "arrow.down" : "arrow.up").font(.system(size:10,weight:.semibold))
                }
            }.font(.system(size:12,weight:.medium)).foregroundStyle(selected ? Color.accent : .muted).fixedSize()
        }.buttonStyle(.plain)
    }
}
