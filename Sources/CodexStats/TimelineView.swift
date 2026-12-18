import SwiftUI
import StatsCore

struct TimelineView: View {
    @Bindable var app: AppState
    @Environment(\.dismiss) private var dismiss
    private let days: [TimelineDay]
    @State private var position: Int
    @State private var hover: TimelineDay.Slice?
    init(app:AppState) {
        self.app = app
        let items = TimelineDay.make(rows:app.dashboard.rows)
        days = items
        let busiest = items.indices.max { items[$0].total < items[$1].total } ?? 0
        _position = State(initialValue:busiest)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:9) {
                Text("执行时间线").font(.system(size:21,weight:.bold))
                Spacer()
                if days.indices.contains(position) {
                    Button { change(-1) } label: { Image(systemName:"chevron.left") }
                        .buttonStyle(ControlStyle(compact:true)).disabled(position == 0).help("上一个有任务的日期")
                    Menu {
                        ForEach(days.indices.reversed(),id:\.self) { idx in
                            Button(Fmt.date(days[idx].start,"yyyy/MM/dd EEE")) { position = idx; hover = nil }
                        }
                    } label: {
                        Text(Fmt.date(days[position].start,"yyyy年M月d日 EEE")).font(.system(size:13,weight:.medium))
                    }.menuStyle(.borderlessButton).fixedSize()
                    Button { change(1) } label: { Image(systemName:"chevron.right") }
                        .buttonStyle(ControlStyle(compact:true)).disabled(position == days.count-1).help("下一个有任务的日期")
                }
                Button("完成") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction).padding(.leading,12)
            }
            if days.indices.contains(position) {
                let day = days[position]
                HStack(spacing:16) {
                    number("当天累计执行",Fmt.span(day.total),.accent)
                    Hairline(vertical:true).frame(height:34)
                    number("去重用时",Fmt.span(day.occupied),.teal)
                    Hairline(vertical:true).frame(height:34)
                    number("重叠用时",Fmt.span(max(0,day.total-day.occupied)),.violet)
                    Hairline(vertical:true).frame(height:34)
                    number("并行峰值","\(day.peak) 轮",.ink)
                }.padding(.horizontal,16).padding(.vertical,13)
                    .background(Color.panel,in:RoundedRectangle(cornerRadius:12))
                VStack(spacing:0) {
                    HStack(spacing:13) {
                        Text("会话 · \(day.tracks.count)").frame(width:175,alignment:.leading)
                        GeometryReader { g in
                            ForEach(0...4,id:\.self) { j in
                                let time = day.start.addingTimeInterval(Double(j)*day.length/4)
                                Text(j == 4 ? "24:00" : Fmt.date(time,"HH:mm"))
                                    .font(.system(size:11).monospacedDigit())
                                    .position(x:max(17,min(g.size.width-17,g.size.width*Double(j)/4)),y:g.size.height/2)
                            }
                        }
                        Text("累计耗时").frame(width:88,alignment:.trailing)
                    }.smallText().padding(.horizontal,14).frame(height:33)
                    Hairline()
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(day.tracks) { track in
                                HStack(spacing:13) {
                                    Button { jump(track.id,nil) } label: {
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(app.title(track.session)).font(.system(size:13,weight:.medium)).lineLimit(1)
                                            Text(app.project(track.session.directory)).font(.system(size:11)).lineLimit(1).foregroundStyle(Color.muted)
                                        }.frame(width:175,alignment:.leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(app.title(track.session))
                                    trackBars(track,day)
                                    Text(Fmt.span(track.total)).numeric(12).frame(width:88,alignment:.trailing)
                                }.padding(.horizontal,14).frame(height:50).modifier(HoverRow())
                                Hairline()
                            }
                        }
                    }.id(day.start)
                    HStack(spacing:7) {
                        if let hover {
                            Text("第 \(hover.number) 轮").foregroundStyle(Color.ink).fontWeight(.medium)
                            Text("\(Fmt.date(hover.start,"HH:mm:ss")) – \(Fmt.date(hover.end,"HH:mm:ss"))  ·  \(Fmt.span(hover.seconds,precise:true))  ·  \(hover.status.rawValue)")
                                .monospacedDigit()
                        } else {
                            Circle().fill(Color.accent).frame(width:8,height:8)
                            Text("已完成")
                            Circle().fill(Color.orangeBar).frame(width:8,height:8).padding(.leading,8)
                            Text("已中断")
                            Spacer()
                            Text("悬停查看时间，点击色条打开对应轮次")
                        }
                        Spacer(minLength:0)
                    }.smallText().frame(height:35).padding(.horizontal,15).background(Color.subtle)
                }.background(Color.panel).clipShape(RoundedRectangle(cornerRadius:12))
                Text("仅显示当前筛选中有耗时的任务，跨日按午夜切分。重叠用时为累计执行减去去重用时。")
                    .font(.system(size:12)).foregroundStyle(Color.muted)
            } else {
                Text("当前范围没有可用的耗时记录。").smallText()
            }
        }.padding(22).frame(width:880,height:600,alignment:.top)
            .background(Color.canvas).foregroundStyle(Color.ink).tint(Color.accent)
    }

    private func trackBars(_ track: TimelineDay.Track,_ day: TimelineDay) -> some View {
        GeometryReader { g in
            ZStack(alignment:.leading) {
                ForEach(0...4,id:\.self) { j in
                    Rectangle().fill(Color.rule).frame(width:1,height:g.size.height)
                        .offset(x:g.size.width*Double(j)/4)
                }
                ForEach(track.slices) { slice in
                    let left = g.size.width * slice.start.timeIntervalSince(day.start)/day.length
                    let wide = max(2.5,g.size.width * slice.seconds/day.length)
                    let active = hover?.id == slice.id
                    Button { jump(track.id,slice.id) } label: {
                        RoundedRectangle(cornerRadius:3)
                            .fill(slice.status == .interrupted ? Color.orangeBar : .accent)
                            .opacity(active ? 1 : 0.84)
                            .frame(width:wide,height:active ? 21 : 16)
                            .frame(height:g.size.height)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .onHover { inBar in
                            if inBar { hover = slice }
                            else if active { hover = nil }
                        }
                        .accessibilityLabel("第 \(slice.number) 轮，\(Fmt.span(slice.seconds))")
                        .offset(x:min(left,g.size.width-wide))
                }
            }
        }
    }
    private func number(_ label: String, _ val: String, _ color:Color) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).smallText()
            Text(val).numeric(20,weight:.semibold).foregroundStyle(color)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func change(_ by: Int) {
        if days.indices.contains(position+by) { position += by; hover = nil }
    }
    private func jump(_ key: String, _ turn:String?) {
        guard let row = app.dashboard.rows.first(where:{ $0.id == key }) else { return }
        dismiss()
        app.open(row)
        app.expanded = turn
    }
}
