import SwiftUI
import StatsCore

struct StatsView: View {
    @Bindable var app: AppState
    var body: some View {
        HStack(spacing:0) {
            NavigationRail(app:app).frame(width:198)
            Hairline(vertical:true)
            VStack(spacing:0) {
                if let row = app.detail {
                    DetailPage(app:app,row:row).id(row.id)
                } else {
                    PageHeader(app:app)
                    if let error = app.error, app.report != nil || app.page == .settings {
                        WarningStrip(message:error + (app.report == nil ? "" : " 当前显示上次成功读取的快照。"))
                    } else if let r = app.report, r.failures+r.skipped > 0 && app.page != .settings {
                        WarningStrip(message:"\(r.failures) 份日志读取失败，\(r.skipped) 条记录未解析。" +
                                     (r.failures > 0 && app.automatic ? "前台会自动重试。" : "详情见「数据与计价」。"))
                    }
                    pageContent
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }
        .background(Color.canvas).foregroundStyle(Color.ink)
        .font(.system(size:14)).tint(Color.accent)
        .environment(\.locale,Locale(identifier:"zh_CN"))
        .buttonStyle(.plain)
        .ignoresSafeArea()
    }

    @ViewBuilder private var pageContent: some View {
        if app.page == .settings {
            SettingsPage(app:app)
        } else if app.report == nil {
            if let error = app.error {
                BlankState(icon:"exclamationmark.triangle",title:"未能载入日志",message:error,action:"选择日志来源") { app.go(.settings) }
            } else {
                VStack(spacing:14) {
                    BrandMark(size:50)
                    Text("正在建立本地索引").font(.title2.weight(.semibold))
                    ProgressView(value:Double(app.scanned),total:Double(max(1,app.count))).frame(width:285)
                    Text(app.count == 0 ? "正在查找 Codex 日志…" : "已读取 \(app.scanned) / \(app.count) 份日志").smallText()
                    Text("首次导入需要一点时间。所有数据都在这台 Mac 上处理。").smallText()
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        } else if app.page == .monitor {
            MonitorPage(app:app)
        } else if app.dashboard.rows.isEmpty {
            if let model = app.query.model {
                BlankState(icon:"cpu",title:"这个范围内没有 \(model) 的任务",
                           message:"清除模型筛选即可查看同一时间和项目的其他会话。",action:"查看全部模型") { app.query.model = nil }
            } else {
                BlankState(icon:"calendar.badge.minus",title:"这个范围内没有任务",
                           message:"可以切换日期、项目或会话类型，查看其他时间的记录。",action:"查看全部记录") { app.resetFilters() }
            }
        } else {
            switch app.page {
            case .overview: OverviewPage(app:app)
            case .sessions: SessionsPage(app:app)
            case .projects: BreakdownPage(app:app,models:false)
            case .models: BreakdownPage(app:app,models:true)
            case .settings, .monitor: EmptyView()
            }
        }
    }
}

struct BrandMark: View {
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:size*0.26,style:.continuous)
                .fill(LinearGradient(colors:[Color(0x768AFF),Color(0x4357E4)],startPoint:.topLeading,endPoint:.bottomTrailing))
            HStack(alignment:.bottom,spacing:size*0.068) {
                ForEach([0.25,0.54,0.39],id:\.self) { h in
                    Capsule().fill(.white).frame(width:size*0.135,height:size*h)
                }
            }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

struct NavigationRail: View {
    @Bindable var app: AppState
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                BrandMark(size:31)
                Text("Codex Stats").font(.system(size:18,weight:.bold,design:.rounded))
            }.padding(.horizontal,10).padding(.top,46).padding(.bottom,34)
            VStack(spacing:5) {
                ForEach(Page.sidebar,id:\.self) { page in
                    navButton(page)
                }
            }
            Spacer(minLength:24)
            if app.page == .monitor {
                VStack(alignment:.leading,spacing:9) {
                    Label("监控范围",systemImage:"dot.radiowaves.left.and.right")
                        .font(.system(size:13,weight:.semibold)).foregroundStyle(Color.muted)
                    Text("显示当前来源的全部类型，独立于历史统计筛选。")
                        .smallText().lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                }.padding(.horizontal,11).padding(.bottom,25)
            } else {
                VStack(alignment:.leading,spacing:12) {
                    Text("统计范围").font(.system(size:11,weight:.medium)).foregroundStyle(Color.faint)
                    Button { app.showScope.toggle() } label: {
                        HStack(spacing:9) {
                            Image(systemName:"square.stack").font(.system(size:13)).foregroundStyle(Color.muted)
                            Text(app.query.scope.rawValue).font(.system(size:13,weight:.medium))
                            Spacer()
                            Image(systemName:"chevron.up.chevron.down").smallText()
                        }.padding(.horizontal,11).frame(height:35)
                            .background(Color.panel.opacity(0.82),in:RoundedRectangle(cornerRadius:9))
                            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.rule))
                            .contentShape(Rectangle())
                    }.popover(isPresented:$app.showScope,arrowEdge:.trailing) { ScopePicker(app:app) }
                    Button {
                        if app.selected != nil { app.back() }
                        app.query.includeArchived.toggle()
                    } label: {
                        HStack(spacing:8) {
                            Image(systemName:app.query.includeArchived ? "checkmark.square.fill" : "square")
                                .foregroundStyle(app.query.includeArchived ? Color.accent : .faint).font(.system(size:14))
                            Text("包含已归档会话").smallText()
                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.accessibilityValue(app.query.includeArchived ? "已开启" : "已关闭")
                }.padding(.horizontal,10).padding(.bottom,24)
            }
            Hairline().padding(.horizontal,6).padding(.bottom,12)
            navButton(.settings)
            HStack(spacing:7) {
                Circle().fill(app.error != nil ? Color.orangeBar : app.busy ? Color.accent : app.automatic ? Color.good : Color.muted).frame(width:7,height:7)
                Text(status).font(.system(size:11)).foregroundStyle(Color.muted).monospacedDigit()
                Spacer()
            }.padding(.horizontal,12).padding(.top,13).padding(.bottom,21)
        }.padding(.horizontal,13).frame(maxHeight:.infinity)
            .background(Color.sidebar)
    }
    var status: String {
        if app.error != nil { return app.indexer.imported ? "备份读取异常" : "读取异常" }
        if app.busy { return app.count > 0 ? "同步中  \(app.scanned)/\(app.count)" : "正在读取" }
        if !app.automatic, app.report != nil { return "自动刷新已暂停" }
        return app.report.map { "\(app.indexer.imported ? "备份" : "本机")  ·  \(Fmt.date($0.finished,"HH:mm:ss")) 更新" } ?? "等待导入"
    }
    func navButton(_ page: Page) -> some View {
        let active = app.page == page
        return Button { app.go(page) } label: {
            HStack(spacing:10) {
                Image(systemName:page.icon).font(.system(size:15,weight:.medium)).frame(width:21)
                Text(page.rawValue).font(.system(size:14,weight:active ? .semibold : .medium))
                Spacer()
                if page == .monitor, app.live.active.turns > 0 {
                    Text("\(app.live.active.turns)").numeric(11,weight:.semibold)
                        .padding(.horizontal,7).padding(.vertical,2)
                        .foregroundStyle(Color.good).background(Color.good.opacity(0.12),in:Capsule())
                        .accessibilityLabel("进行中 \(app.live.active.turns) 轮")
                }
            }.foregroundStyle(active ? Color.accent : Color.ink.opacity(0.84))
            .padding(.horizontal,12).frame(height:40)
            .background(active ? Color.accent.opacity(0.11) : .clear,in:RoundedRectangle(cornerRadius:10))
            .modifier(HoverRow()).clipShape(RoundedRectangle(cornerRadius:10))
        }.accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct PageHeader: View {
    @Bindable var app: AppState
    private var subtitle: String {
        if app.page == .settings { return "日志来源与统计规则" }
        guard app.page == .monitor else { return Fmt.range(app.dashboard.days) }
        if app.error != nil { return "读取异常，显示上次成功读取的快照" }
        if let stop = app.pausedAt { return "已暂停 · \(Fmt.date(stop,"HH:mm:ss")) 快照" }
        return "全部会话类型 · 前台每 5 秒检查日志变化"
    }
    var body: some View {
        HStack(spacing:9) {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:8) {
                    Text(app.page.rawValue).font(.system(size:25,weight:.bold))
                    if app.indexer.imported {
                        Button { app.go(.settings) } label: { Pill(text:"备份",tint:.accent) }
                            .help("正在查看其他目录，点击切换数据源")
                    }
                }
                Text(subtitle)
                    .smallText().lineLimit(1).minimumScaleFactor(0.8)
            }.frame(minWidth:160,alignment:.leading)
            Spacer(minLength:6)
            if app.page == .monitor {
                RefreshControl(app:app)
            } else if app.page != .settings {
                Button { app.showProject.toggle() } label: {
                    HStack(spacing:7) {
                        Image(systemName:"folder")
                        Text(app.query.project.map { app.project($0) } ?? "全部项目")
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth:112)
                            .fixedSize(horizontal:app.query.project == nil,vertical:true)
                        Image(systemName:"chevron.down").font(.system(size:10,weight:.medium)).foregroundStyle(Color.muted)
                    }
                }.buttonStyle(ControlStyle(selected:app.query.project != nil))
                    .popover(isPresented:$app.showProject,arrowEdge:.bottom) { ProjectPicker(app:app) }
                Button { app.showDate.toggle() } label: {
                    HStack(spacing:7) {
                        Image(systemName:"calendar")
                        Text(app.query.period.rawValue).fixedSize()
                        Image(systemName:"chevron.down").font(.system(size:10,weight:.medium)).foregroundStyle(Color.muted)
                    }
                }.buttonStyle(ControlStyle()).popover(isPresented:$app.showDate,arrowEdge:.bottom) { DatePickerPanel(app:app) }
            }
            Button { app.privacy.toggle() } label: {
                Image(systemName:app.privacy ? "eye.slash" : "eye").frame(width:14)
            }.buttonStyle(ControlStyle(selected:app.privacy)).help(app.privacy ? "显示标题与项目" : "隐藏标题、项目及提问摘要")
                .accessibilityLabel("隐私模式")
            Button { Task { await app.refresh() } } label: {
                if app.busy { ProgressView().controlSize(.small).frame(width:14) }
                else { Image(systemName:"arrow.clockwise").frame(width:14) }
            }.buttonStyle(ControlStyle()).disabled(app.busy).help("刷新数据  ⌘R").accessibilityLabel("刷新数据")
        }.padding(.horizontal,26).padding(.top,31).padding(.bottom,19)
    }
}

struct ScopePicker: View {
    @Bindable var app: AppState
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            ForEach(Scope.allCases,id:\.self) { s in
                Button { app.showScope = false; app.setScope(s) } label: {
                    HStack {
                        VStack(alignment:.leading,spacing:5) {
                            Text(s.rawValue).font(.system(size:14,weight:.semibold))
                            Text(s == .main ? "用户发起和独立委派的会话" : s == .agents ? "并行子任务和后台自动审查" : "所有线程分别累加，可能并行").smallText()
                        }
                        Spacer()
                        if app.query.scope == s { Image(systemName:"checkmark").foregroundStyle(Color.accent) }
                    }.padding(9).modifier(HoverRow()).clipShape(RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain)
            }
        }.padding(9).frame(width:260)
    }
}

struct DatePickerPanel: View {
    @Bindable var app: AppState
    @State private var from = Date()
    @State private var to = Date()
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(Period.allCases.filter { $0 != .custom },id:\.self) { p in
                Button { app.showDate = false; app.query.period = p } label: {
                    HStack {
                        Text(p.rawValue)
                        Spacer()
                        if app.query.period == p { Image(systemName:"checkmark").foregroundStyle(Color.accent) }
                    }.padding(.vertical,6).padding(.horizontal,7).modifier(HoverRow())
                }.buttonStyle(.plain)
            }
            Divider()
            Text("自定义日期").smallText()
            DatePicker("从",selection:$from,in:...app.now,displayedComponents:.date).datePickerStyle(.field)
            DatePicker("至",selection:$to,in:...app.now,displayedComponents:.date).datePickerStyle(.field)
            HStack {
                if Calendar.current.startOfDay(for:from) > Calendar.current.startOfDay(for:to) {
                    Text("起始日期较晚").smallText(.amber)
                }
                Spacer()
                Button("应用") {
                    app.showDate = false
                    var q = app.query; q.custom = Days(start:from,last:to); q.period = .custom; app.query = q
                }.buttonStyle(.borderedProminent).disabled(Calendar.current.startOfDay(for:from) > Calendar.current.startOfDay(for:to))
            }
        }.padding(15).frame(width:236).onAppear { from = app.dashboard.days.start; to = app.dashboard.days.last }
    }
}

struct ProjectPicker: View {
    @Bindable var app: AppState
    @State private var term = ""
    var body: some View {
        let dirs = app.dashboard.availableProjects.filter { term.isEmpty || app.project($0).localizedCaseInsensitiveContains(term) || (!app.privacy && $0.localizedCaseInsensitiveContains(term)) }
        VStack(spacing:10) {
            TextField("搜索项目",text:$term).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:2) {
                    option(nil)
                    ForEach(dirs,id:\.self) { path in option(path) }
                }
            }.frame(height:min(320,CGFloat(dirs.count*52+38)))
        }.padding(12).frame(width:318)
    }
    func option(_ path: String?) -> some View {
        Button {
            app.showProject = false
            app.query.project = path
        } label: {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(path.map { app.project($0) } ?? "全部项目").lineLimit(1)
                    if let path, !app.privacy { Text((path as NSString).abbreviatingWithTildeInPath).smallText().lineLimit(1).truncationMode(.middle) }
                }
                Spacer()
                if app.query.project == path { Image(systemName:"checkmark").foregroundStyle(Color.accent) }
            }.padding(7).modifier(HoverRow()).clipShape(RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain)
    }
}

struct WarningStrip: View {
    let message: String
    var body: some View {
        HStack(spacing:7) {
            Image(systemName:"exclamationmark.circle")
            Text(message).font(.system(size:12))
            Spacer()
        }.foregroundStyle(Color.amber).padding(.horizontal,27).padding(.bottom,9)
    }
}

struct BlankState: View {
    var icon: String
    var title: String
    var message: String
    var action: String
    var perform: () -> Void
    var body: some View {
        VStack(spacing:13) {
            Glyph(name:icon,size:48)
            Text(title).font(.system(size:19,weight:.semibold))
            Text(message).font(.system(size:13)).foregroundStyle(Color.muted).multilineTextAlignment(.center)
            Button(action,action:perform).buttonStyle(.borderedProminent).controlSize(.large).padding(.top,4)
        }.padding(32).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
