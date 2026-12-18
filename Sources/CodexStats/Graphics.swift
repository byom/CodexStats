import SwiftUI
import Charts
import StatsCore

struct MetricSwitch: View {
    @Binding var pick: Metric
    var body: some View {
        HStack(spacing:2) {
            ForEach(Metric.allCases) { m in
                Button { pick = m } label: {
                    Text(m.rawValue).font(.system(size:12,weight:.medium)).lineLimit(1)
                        .foregroundStyle(pick == m ? Color.ink : Color.muted)
                        .padding(.horizontal,11).frame(height:25)
                        .background(pick == m ? Color.panel : .clear,in:RoundedRectangle(cornerRadius:6))
                        .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(pick == m ? Color.rule : .clear))
                        .contentShape(Rectangle())
                }.accessibilityAddTraits(pick == m ? .isSelected : [])
            }
        }.padding(3).background(Color.subtle,in:RoundedRectangle(cornerRadius:9))
    }
}

struct SummaryStrip: View {
    let board: Dashboard
    var compare: Bool
    var body: some View {
        let cur = board.totals, prev = board.prior
        Panel(inset:0) {
            HStack(spacing:0) {
                Stat(index:0,label:"累计执行",icon:"clock",color:.accent,value:Fmt.time(cur),
                     points:board.buckets.map { Metric.duration.value($0.metrics) },
                     now:Double(cur.milliseconds),then:Double(prev.milliseconds),
                     detail:cur.timed < cur.turns ? "\(cur.timed) 轮已计时" : "共 \(cur.turns) 轮任务",compare:compare && cur.timed > 0 && prev.timed > 0)
                    .help(Fmt.timeHint(cur))
                Hairline(vertical:true).frame(height:74)
                Stat(index:1,label:"会话数",icon:"bubble.left.and.bubble.right",color:.violet,
                     value:String(board.rows.count),points:board.buckets.map { Double($0.sessions.count) },
                     now:Double(board.rows.count),then:Double(board.priorCount),
                     detail:"共 \(cur.turns) 轮任务",compare:compare)
                    .help("按会话去重。同一个会话即使跨越多天也只统计一次。")
                Hairline(vertical:true).frame(height:74)
                Stat(index:2,label:"总 Token",icon:"square.stack.3d.up",color:.teal,value:Fmt.tokens(cur),
                     points:board.buckets.map { Metric.tokens.value($0.metrics) },
                     now:Double(cur.tokens.total),then:Double(prev.tokens.total),
                     detail:cur.tokens.input == 0 ? "缓存命中 —" : "缓存命中 \(Fmt.percent(cur.tokens.cacheRate))",compare:compare && cur.measured > 0 && prev.measured > 0)
                    .help("已记录 \(Fmt.comma(cur.tokens.total)) Token。输入含缓存，推理不重复累加。")
                Hairline(vertical:true).frame(height:74)
                Stat(index:3,label:"API 估算",icon:"dollarsign.circle",color:.amber,value:Fmt.money(cur),
                     points:board.buckets.map { $0.metrics.dollars },now:cur.dollars,then:prev.dollars,
                     detail:cur.measured == 0 ? "无用量记录" : cur.missingPrice ? "计价覆盖 \(Fmt.percent(cur.tokenCoverage))" : "按美元估算",
                     compare:compare && cur.cost != nil && prev.cost != nil && !cur.missingPrice && !prev.missingPrice)
                    .help(Fmt.priceHint(cur))
            }.padding(.vertical,17)
        }
    }
}

private struct Stat: View {
    let index: Int
    let label: String
    let icon: String
    let color: Color
    let value: String
    let points: [Double]
    let now: Double
    let then: Double
    let detail: String
    var compare: Bool
    var body: some View {
        let delta = then > 0 ? (now-then)/then : 0
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:7) {
                Image(systemName:icon).font(.system(size:14,weight:.semibold)).foregroundStyle(color)
                Text(label).font(.system(size:13,weight:.medium)).foregroundStyle(Color.muted)
                Spacer(minLength:0)
            }
            Text(value).numeric(27,weight:.semibold).frame(maxWidth:.infinity,alignment:.leading)
                .textSelection(.enabled)
            HStack(spacing:4) {
                if compare && then > 0 {
                    Image(systemName:delta > 0.0005 ? "arrow.up.right" : delta < -0.0005 ? "arrow.down.right" : "minus")
                        .font(.system(size:10,weight:.bold)).foregroundStyle(color)
                    Text(abs(delta) > 99.99 ? ">9999%" : Fmt.percent(abs(delta))).numeric(11,weight:.semibold).foregroundStyle(color)
                    Text("较上期").font(.system(size:11)).foregroundStyle(Color.muted).fixedSize()
                } else {
                    Text(detail).font(.system(size:11)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(Color.muted)
                }
                Spacer(minLength:3)
                if points.count > 1 {
                    Sparkline(values:points,tint:color).frame(minWidth:32,maxWidth:70).frame(height:25)
                }
            }.frame(height:18)
        }.padding(.horizontal,18).frame(maxWidth:.infinity)
        .accessibilityElement(children:.combine)
    }
}

struct Sparkline: View {
    let values: [Double]
    let tint: Color
    var body: some View {
        Chart(Array(values.indices),id:\.self) { i in
            AreaMark(x:.value("x",i),yStart:.value("base",0),yEnd:.value("v",values[i]))
                .interpolationMethod(.monotone).foregroundStyle(LinearGradient(colors:[tint.opacity(0.22),tint.opacity(0.015)],startPoint:.top,endPoint:.bottom))
            LineMark(x:.value("x",i),y:.value("v",values[i])).interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth:1.55,lineCap:.round,lineJoin:.round)).foregroundStyle(tint)
        }.chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PlotDatum: Identifiable {
    var id: String
    var name: String
    var caption: String
    var metrics: Metrics
}

struct UsagePlot: View {
    var data: [PlotDatum]
    var metric: Metric
    var selected: Int? = nil
    var select: (Int) -> Void
    @State private var hovered: Int?
    var body: some View {
        GeometryReader { geo in
            let values = data.map { metric.value($0.metrics) }
            let maximum = values.max() ?? 0
            let step = interval(maximum)
            let top = step * 4
            let width = max(1,min(48,(geo.size.width-51)/Double(max(1,data.count)) * (data.count > 18 ? 0.72 : 0.54)))
            let active = hovered ?? selected
            let ticks = tickIndices(Int(geo.size.width))
            Chart(data.indices,id:\.self) { idx in
                BarMark(x:.value("序号",Double(idx)),y:.value(metric.heading,values[idx]),width:.fixed(width))
                    .cornerRadius(min(5,width*0.28))
                    .foregroundStyle((active == nil || idx == active) ? metric.tint : metric.tint.opacity(0.33))
                    .accessibilityLabel(data[idx].caption)
                    .accessibilityValue(metric.label(data[idx].metrics))
            }
            .chartXScale(domain:(-0.5)...max(0.5,Double(data.count)-0.5))
            .chartYScale(domain:0...top)
            .chartXAxis {
                AxisMarks(values:ticks) { axis in
                    AxisValueLabel(centered:false,anchor:.top,collisionResolution:.disabled) {
                        if let x = axis.as(Double.self),data.indices.contains(Int(x)) {
                            Text(data[Int(x)].name).font(.system(size:11)).foregroundStyle(Color.muted).fixedSize()
                        }
                    }.offset(y:5)
                }
            }
            .chartYAxis {
                AxisMarks(position:.leading,values:(0...4).map { Double($0)*step }) { value in
                    AxisGridLine(stroke:StrokeStyle(lineWidth:0.8,dash:[3,3])).foregroundStyle(Color.rule)
                    AxisValueLabel {
                        if let d = value.as(Double.self) {
                            Text(d == 0 ? "0" : metric.tick(d)).font(.system(size:11).monospacedDigit()).foregroundStyle(Color.muted)
                        }
                    }.offset(x:-4)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { plot in
                    if let frame = proxy.plotFrame {
                        let rect = plot[frame]
                        HStack(spacing:0) {
                            ForEach(data.indices,id:\.self) { i in
                                Button {
                                    hovered = nil
                                    select(i)
                                } label: {
                                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                                }
                                .buttonStyle(.plain)
                                .onHover { inside in
                                    if inside { hovered = i }
                                    else if hovered == i { hovered = nil }
                                }
                                .accessibilityLabel(data[i].caption + "，" + metric.label(data[i].metrics))
                                .accessibilityHint("查看明细")
                            }
                        }.frame(width:rect.width,height:rect.height)
                            .position(x:rect.midX,y:rect.midY)
                        if let i = hovered, data.indices.contains(i), let x = proxy.position(forX:Double(i)) {
                            let center = rect.minX + x
                            VStack(alignment:.leading,spacing:4) {
                                Text(data[i].caption).font(.system(size:11)).foregroundStyle(Color.muted).lineLimit(1)
                                Text(data[i].metrics.turns == 0 ? "无任务" : metric.label(data[i].metrics)).numeric(14,weight:.semibold)
                                if metric == .tokens && data[i].metrics.measured > 0 {
                                    Text(Fmt.comma(data[i].metrics.tokens.total)).numeric(11).foregroundStyle(Color.muted)
                                }
                            }.padding(.horizontal,11).padding(.vertical,8).frame(width:142,alignment:.leading)
                                .background(Color.panel,in:RoundedRectangle(cornerRadius:10))
                                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.rule))
                                .shadow(color:.black.opacity(0.08),radius:5,y:2)
                                .position(x:min(max(center,74),geo.size.width-74),y:rect.minY+30)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }.frame(minHeight:145)
    }
    private func interval(_ maxValue: Double) -> Double {
        guard maxValue > 0 else { return 1 }
        let scale = metric == .duration && maxValue >= 12000 ? 3600.0 : metric == .duration && maxValue >= 240 ? 60.0 : 1
        let v = maxValue/scale/4
        let base = pow(10,floor(log10(v)))
        return ([1.0,1.25,1.5,2,2.5,3,4,5,6,7.5,8,10].first { $0*base >= v } ?? 10) * base * scale
    }
    private func tickIndices(_ width: Int) -> [Double] {
        let strideSize = max(1,Int(ceil(Double(data.count)/Double(max(2,(width-48)/44)))))
        return stride(from:0,to:data.count,by:strideSize).map(Double.init)
    }
}

struct TrendCard: View {
    @Bindable var app: AppState
    @State private var showTimeline = false
    var body: some View {
        let d = app.dashboard
        let count = d.days.count
        let hourly = count == 1
        let repeatedHour = hourly && d.days.until.timeIntervalSince(d.days.start) > 86400
        let items = d.buckets.map { b -> PlotDatum in
            let label = Fmt.date(b.start,hourly ? "HH:mm" : count > 280 ? "yy/M" : "M/d")
            let caption = count > 62 ? Fmt.date(b.start,"M/d") + " – " + Fmt.date(b.end.addingTimeInterval(-1),"M/d") : Fmt.date(b.start,repeatedHour ? "M/d HH:mm Z" : hourly ? "M月d日 HH:mm" : "M月d日 EEE")
            return PlotDatum(id:String(b.start.timeIntervalSince1970),name:label,caption:caption,metrics:b.metrics)
        }
        Panel {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    SectionHeading(title:"用量趋势",hint:"悬停查看数值。点选柱形可查看对应时段的会话。跨天任务按开始时间归属。")
                    Spacer()
                    MetricSwitch(pick:$app.metric)
                }
                UsagePlot(data:items,metric:app.metric) { i in
                    let b = d.buckets[i]
                    if b.metrics.turns == 0 { return }
                    if d.days.count == 1 {
                        app.seeSessions()
                        app.focusHour = b.start
                    } else {
                        var q = app.query
                        q.custom = Days(start:b.start,last:b.end.addingTimeInterval(-1))
                        q.period = .custom; app.query = q
                        app.seeSessions(order:.forMetric(app.metric))
                    }
                }.padding(.horizontal,3).padding(.bottom,2)
                HStack(spacing:5) {
                    if app.metric == .duration {
                        Image(systemName:"rectangle.on.rectangle")
                        Text("去重用时 " + (d.totals.timed > 0 ? Fmt.span(d.occupied) : "—"))
                        Spacer(minLength:3)
                        Text("最多 \(d.concurrencyPeak) 轮并行")
                        Spacer(minLength:3)
                        Button { showTimeline = true } label: {
                            HStack(spacing:4) {
                                Image(systemName:"chart.bar.xaxis")
                                Text("时间线")
                            }.foregroundStyle(Color.accent).fontWeight(.medium)
                        }.disabled(d.totals.timed == 0)
                            .sheet(isPresented:$showTimeline) { TimelineView(app:app) }
                    } else if app.metric == .tokens {
                        Text("已记录 \(d.totals.measured) / \(d.totals.turns) 轮")
                        Spacer(minLength:3)
                        Text(d.totals.snapshots == 0 ? "\(Fmt.comma(Int64(d.totals.requests))) 次模型请求" : "含 \(d.totals.snapshots) 个历史快照")
                    } else {
                        Text(d.totals.missingPrice ? "计价覆盖 \(Fmt.percent(d.totals.tokenCoverage))" : "按公开 API 价格估算")
                        Spacer(minLength:3)
                        Text("单位 USD")
                    }
                }.smallText().lineLimit(1).minimumScaleFactor(0.8)
                .help("去重用时合并所有已计时轮次的重叠区间。跨日轮次按开始日归类，保留整轮时长。")
            }
        }
    }
}

struct TokenCard: View {
    let stats: Metrics
    var body: some View {
        let total = stats.tokens.itemized
        let pieces = stats.tokens.pieces
        Panel {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    SectionHeading(title:"Token 构成",hint:"普通输入已扣除缓存读取和写入。缓存命中率 = 缓存读取 ÷ 全部输入。推理 Token 已包含在输出时不再重复累计。扇区按输入与输出分项绘制。")
                    Spacer()
                    if stats.tokens.discrepancy != 0 {
                        Image(systemName:"exclamationmark.circle").foregroundStyle(Color.amber)
                            .help("日志总数 \(Fmt.comma(stats.tokens.total))，输入和输出分项共 \(Fmt.comma(stats.tokens.itemized))。图表和计价按分项计算。")
                    }
                    Text(Fmt.tokens(stats)).numeric(13).foregroundStyle(Color.muted).help(Fmt.tokenHint(stats))
                }.frame(height:30)
                HStack {
                    Spacer()
                    ZStack {
                        if total > 0 {
                            Chart(pieces.indices,id:\.self) { idx in
                                if pieces[idx].1 > 0 {
                                    SectorMark(angle:.value("Token",pieces[idx].1),innerRadius:.ratio(0.78),angularInset:total > 0 && Double(pieces[idx].1)/Double(total) < 0.012 ? 0 : 0.65)
                                        .cornerRadius(1.5).foregroundStyle(pieces[idx].2)
                                        .accessibilityLabel(pieces[idx].0).accessibilityValue(Fmt.comma(pieces[idx].1))
                                }
                            }.chartLegend(.hidden)
                        } else { Circle().strokeBorder(Color.rule,lineWidth:12) }
                        VStack(spacing:2) {
                            Text(stats.tokens.input > 0 ? Fmt.percent(stats.tokens.cacheRate) : "—").numeric(20,weight:.semibold)
                            Text("缓存命中率").font(.system(size:10)).foregroundStyle(Color.muted)
                        }
                    }.frame(width:116,height:116)
                    Spacer()
                }.frame(maxHeight:.infinity)
                VStack(spacing:7) {
                    ForEach(pieces.indices,id:\.self) { idx in
                        let item = pieces[idx]
                        HStack(spacing:7) {
                            Circle().fill(item.2).frame(width:8,height:8)
                            Text(item.0).smallText()
                            Spacer()
                            Text(total > 0 ? Fmt.short(item.1) : "—").numeric(12)
                            Text(total > 0 ? Fmt.percent(Double(item.1)/Double(total)) : "—")
                                .numeric(12,weight:.regular).foregroundStyle(Color.muted).frame(width:58,alignment:.trailing)
                        }.help("\(item.0)  \(Fmt.comma(item.1)) Token")
                    }
                }
            }
        }
    }
}
