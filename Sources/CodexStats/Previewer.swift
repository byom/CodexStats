#if DEBUG
import AppKit
import SwiftUI
import StatsCore

@MainActor enum Previewer {
    // Real-data diagnostics must not migrate or overwrite the installed app's index.
    static let diagnosticIndex = Indexer(root:Indexer.local.root,
        cache:URL(fileURLWithPath:".build/check/temp-index/usage-v1.sqlite"))

    static func snapshot(_ state: AppState,name:String,width:CGFloat=1260,height:CGFloat=930,dark:Bool=false) async throws {
        try await draw(StatsView(app:state),name:name,width:width,height:height,dark:dark)
    }
    static func draw<V:View>(_ view:V,name:String,width:CGFloat,height:CGFloat,dark:Bool=false) async throws {
        let appearance = NSAppearance(named:dark ? .darkAqua : .aqua)!
        NSApplication.shared.appearance = appearance
        let size = NSSize(width:width,height:height)
        let rect = NSRect(origin:.zero,size:size)
        let container = NSHostingView(rootView:view
            .environment(\.colorScheme,dark ? .dark : .light)
            .frame(width:width,height:height))
        container.sizingOptions = []
        container.appearance = appearance
        container.frame = rect
        let window = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.layoutIfNeeded()
        container.layoutSubtreeIfNeeded()
        container.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(130))
        container.layoutSubtreeIfNeeded()
        guard let bitmap = container.bitmapImageRepForCachingDisplay(in:rect) else { throw CocoaError(.coderReadCorrupt) }
        container.cacheDisplay(in:rect,to:bitmap)
        let data = bitmap.representation(using:.png,properties:[:])!
        let url = URL(fileURLWithPath:".build/check/\(name).png")
        try data.write(to:url)
        window.contentView = nil
        window.close()
    }

    static func render() async throws {
        let state = AppState(persist:false,local:diagnosticIndex)
        state.privacy = true
        await state.refresh()
        state.rendering = true
        guard state.error == nil, !state.sessions.isEmpty else { throw CocoaError(.fileReadUnknown) }
        print("Scanned", state.sessions.count,"sessions", state.report!)
        try await snapshot(state,name:"overview")
        try await draw(TimelineView(app:state),name:"timeline",width:880,height:600)
        try await snapshot(state,name:"small",width:990,height:650)
        try await snapshot(state,name:"dark",width:1280,height:850,dark:true)
        state.go(.sessions)
        try await snapshot(state,name:"list")
        if let row = state.dashboard.rows.first(where:{ $0.turns.count >= 5 }) ?? state.dashboard.rows.first {
            state.open(row)
            state.expanded = row.turns.first?.id
            try await snapshot(state,name:"detail",height:1050)
            try await snapshot(state,name:"detail-small",width:990,height:770,dark:true)
        }
        state.go(.projects)
        try await snapshot(state,name:"projects")
        state.go(.models)
        try await snapshot(state,name:"models",width:990,height:720)
        state.go(.settings)
        try await snapshot(state,name:"settings")
        state.go(.overview)
        state.query.period = .today
        try await snapshot(state,name:"today",width:1090,height:805)
        state.query.period = .all
        state.metric = .cost
        try await snapshot(state,name:"all",width:1190,height:870,dark:true)
    }

    static func verify() async throws {
        let app = AppState(persist:false,local:diagnosticIndex)
        app.privacy = true
        await app.refresh()
        guard !app.sessions.isEmpty,app.error == nil else { throw CocoaError(.fileReadUnknown) }
        app.rendering = true
        print(app.report!)
        let first = app.dashboard.rows[0]
        let title = app.title(first.session)
        let project = app.project(first.session.directory)
        let hour = Calendar.current.dateInterval(of:.hour,for:first.latest)!.start
        var q = app.query
        q.period = .custom
        q.custom = Days(start:hour,last:hour)
        app.query = q
        app.seeSessions()
        app.focusHour = hour
        app.query.project = first.session.directory
        app.query.model = first.turns.last!.models.first
        app.query.includeArchived.toggle()
        app.query.includeArchived.toggle()
        precondition(app.focusHour == hour)
        precondition(!app.filteredRows.isEmpty)
        precondition(app.filteredRows.flatMap(\.turns).allSatisfy { $0.start >= hour && $0.start < hour.addingTimeInterval(3600) })
        app.sessions.reverse()
        precondition(app.title(first.session) == title && app.project(first.session.directory) == project)
        app.query = Query()
        precondition(app.focusHour == nil)
        for period in Period.allCases {
            app.query.period = period
            let d = app.dashboard
            precondition(d.totals.tokens.total == d.buckets.reduce(Int64(0)) { $0+$1.metrics.tokens.total })
            precondition(d.totals.milliseconds == d.projects.reduce(Int64(0)) { $0+$1.metrics.milliseconds })
            precondition(d.totals.tokens.total == d.models.reduce(Int64(0)) { $0+$1.metrics.tokens.total })
            if let row = d.rows.first {
                app.open(row)
                precondition(app.detail?.id == row.id)
                app.entire = true
                precondition(app.detail?.turns.count == row.session.turns.count)
                app.back()
                precondition(app.selected == nil)
            }
        }
        for scope in Scope.allCases {
            app.setScope(scope); app.query.period = .all
            let rows = app.dashboard.rows
            precondition(rows.allSatisfy { scope.includes($0.session.kind) })
            for m in Metric.allCases {
                app.metric = m
                let ranking = app.top
                precondition(m.value(ranking.first!.metrics) >= m.value(ranking.last!.metrics))
            }
            app.seeSessions(order:.tokens)
            app.search = app.title(rows.first!.session)
            precondition(!app.filteredRows.isEmpty)
            app.search = "___no matching session___"
            precondition(app.filteredRows.isEmpty)
            app.search = ""
            app.query.includeArchived = false
            precondition(app.dashboard.archivedCount == 0)
            app.query.includeArchived = true
            for group in app.dashboard.projects {
                app.seeSessions(project:group.id)
                precondition(app.dashboard.rows.count == group.sessions.count)
                precondition(app.dashboard.totals.tokens.total == group.metrics.tokens.total)
            }
            app.query.project = nil
            for model in app.dashboard.models {
                app.seeSessions(model:model.id)
                precondition(app.dashboard.totals.tokens.total == model.metrics.tokens.total)
            }
            app.query.model = nil
        }
        app.setScope(.all)
        let records = Dictionary(uniqueKeysWithValues:app.sessions.map { s in
            let m = s.turns.map(\.metrics).reduce(Metrics(),+)
            return (s.id,["tokens":m.tokens.total,"turns":Int64(s.turns.count),"duration":m.milliseconds])
        })
        let json = try JSONEncoder().encode(records)
        try json.write(to:URL(fileURLWithPath:".build/check/ours.json"))
        print("UI state transitions, ranking, search, project and model filtering passed")
    }
}
#endif
