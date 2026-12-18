import SwiftUI
import StatsCore
import Charts

struct BreakdownPage: View {
    @Bindable var app: AppState
    let models: Bool
    var groups: [GroupRow] {
        (models ? app.dashboard.models : app.dashboard.projects).sorted {
            let a = app.metric.value($0.metrics), b = app.metric.value($1.metrics)
            return a == b ? $0.id < $1.id : a > b
        }
    }
    func display(_ key: String) -> String { models ? key : app.project(key) }
    func choose(_ key: String) {
        app.seeSessions(order:.forMetric(app.metric),project:models ? nil : key,model:models ? key : nil)
    }
    var body: some View {
        let rows = groups
        let total = rows.reduce(0.0) { $0+app.metric.value($1.metrics) }
        let high = rows.first.map { app.metric.value($0.metrics) } ?? 0
        ScrollView {
            VStack(spacing:16) {
                Panel {
                    VStack(alignment:.leading,spacing:16) {
                        HStack {
                            SectionHeading(title:(models ? "模型" : "项目") + app.metric.heading + "分布")
                            Spacer()
                            MetricSwitch(pick:$app.metric)
                        }
                        if high > 0 {
                            let top = Array(rows.prefix(5))
                            let remainder = rows.dropFirst(5).reduce(Metrics()) { $0+$1.metrics }
                            let rest = app.metric.value(remainder)
                            HStack(spacing:25) {
                                ZStack {
                                    ChartDonut(parts:top.map { app.metric.value($0.metrics) } + [rest])
                                    VStack(spacing:3) {
                                        Text(app.metric.tick(total)).numeric(21,weight:.semibold)
                                            .frame(maxWidth:110)
                                        Text("合计" + app.metric.heading).font(.system(size:11)).foregroundStyle(Color.muted)
                                    }
                                }.frame(width:176,height:176).padding(.horizontal,18)
                                VStack(spacing:12) {
                                    ForEach(Array(top.enumerated()),id:\.element.id) { i,row in
                                        Button { choose(row.id) } label: {
                                            slice(i,display(row.id),value:app.metric.label(row.metrics),fraction:app.metric.value(row.metrics)/total)
                                        }.help((!models && !app.privacy ? row.id : display(row.id)) + (app.metric == .tokens ? "\n" + Fmt.tokenHint(row.metrics) : ""))
                                    }
                                    if rest > 0.000001 {
                                        slice(5,"其他",value:app.metric.label(remainder),fraction:rest/total)
                                    }
                                }
                            }
                        } else {
                            Text("当前范围没有可用的\(app.metric.heading)记录。").smallText().padding(.vertical,20)
                        }
                    }
                }
                if models && rows.contains(where:{ $0.mixedTurns>0 }) {
                    Text("同一轮使用多个模型时，用量归到各自的模型，耗时按整轮展示，可能重叠。").smallText(.amber)
                }
                Panel(inset:0) {
                    LazyVStack(spacing:0) {
                        HStack(spacing:10) {
                            SectionHeading(title:models ? "模型明细" : "项目明细")
                            Pill(text:"\(rows.count)")
                            Spacer()
                            Text("选择一行查看对应会话").smallText()
                        }.padding(.horizontal,20).frame(height:54)
                        HStack(spacing:12) {
                            Text(models ? "模型" : "项目").frame(maxWidth:.infinity,alignment:.leading)
                            Text("会话").frame(width:45,alignment:.trailing)
                            Text("轮次").frame(width:46,alignment:.trailing)
                            Text("执行耗时").frame(width:101,alignment:.trailing)
                            Text("Token").frame(width:98,alignment:.trailing)
                            Text("API 估算").frame(width:112,alignment:.trailing)
                            Color.clear.frame(width:13)
                        }.smallText().padding(.horizontal,20).frame(height:35).background(Color.subtle.opacity(0.68))
                        ForEach(rows) { r in
                            Button { choose(r.id) } label: {
                                HStack(spacing:12) {
                                    HStack(spacing:11) {
                                        Glyph(name:models ? "cpu" : "folder",color:app.metric.tint,size:31)
                                        VStack(alignment:.leading,spacing:7) {
                                            Text(display(r.id)).font(.system(size:14,weight:.medium)).lineLimit(1).truncationMode(.middle)
                                            MiniBar(fraction:high > 0 ? app.metric.value(r.metrics)/high : 0,tint:app.metric.tint,height:4)
                                                .frame(maxWidth:162)
                                        }
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                    Text("\(r.sessions.count)").numeric().frame(width:45,alignment:.trailing)
                                    Text("\(r.metrics.turns)").numeric().frame(width:46,alignment:.trailing)
                                    Text(Fmt.time(r.metrics)).numeric().frame(width:101,alignment:.trailing)
                                    Text(Fmt.tokens(r.metrics)).numeric().frame(width:98,alignment:.trailing)
                                    Text(Fmt.money(r.metrics)).numeric().frame(width:112,alignment:.trailing)
                                    Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(Color.muted).frame(width:13)
                                }.padding(.horizontal,20).frame(height:60).modifier(HoverRow())
                            }.help((!models && !app.privacy ? r.id : display(r.id)) + "\n" + Fmt.tokenHint(r.metrics))
                            if r.id != rows.last?.id { Hairline().padding(.leading,20) }
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius:16))
                AccuracyNote(stats:app.dashboard.totals,scope:app.query.scope)
            }.padding(.horizontal,26).padding(.bottom,22)
        }
    }
    func slice(_ i: Int,_ title: String,value: String,fraction: Double) -> some View {
        HStack(spacing:9) {
            Circle().fill(Color.category[i]).frame(width:9,height:9)
            Text(title).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth:.infinity,alignment:.leading)
            MiniBar(fraction:fraction,tint:Color.category[i],height:7).frame(maxWidth:150)
            Text(value).numeric().frame(width:110,alignment:.trailing)
            Text(Fmt.percent(fraction)).numeric(12,weight:.regular).foregroundStyle(Color.muted).frame(width:56,alignment:.trailing)
        }.frame(height:21).contentShape(Rectangle())
    }
}

struct ChartDonut: View {
    let parts: [Double]
    var body: some View {
        Chart(parts.indices,id:\.self) { idx in
            if parts[idx] > 0 {
                SectorMark(angle:.value("占比",parts[idx]),innerRadius:.ratio(0.76),angularInset:1.3)
                    .cornerRadius(4).foregroundStyle(Color.category[idx])
            }
        }.chartLegend(.hidden).accessibilityHidden(true)
    }
}
