#if DEBUG
import AppKit
import SwiftUI
import StatsCore

private struct InteractionError: Error, CustomStringConvertible {
    var description: String
    init(_ name: String) { description = name }
}

// Inject events only into this test process's own invisible window.
// The checks don't read the user's desktop, use Apple Events or require accessibility access.
extension Previewer {
    @MainActor static func exercise() async throws {
        let state = AppState(persist:false,local:diagnosticIndex)
        state.privacy = true
        await state.refresh()
        state.rendering = true
        let frame = CGRect(x:0,y:0,width:1260,height:850)
        let host = NSHostingView(rootView:StatsView(app:state))
        host.sizingOptions = []
        host.frame = frame
        let win = NSWindow(contentRect:frame,styleMask:[.titled,.closable,.resizable,.fullSizeContentView],
                           backing:.buffered,defer:false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.contentView = host
        win.orderFrontRegardless()
        defer { win.orderOut(nil); win.close() }
        func settle() async throws {
            try await Task.sleep(for:.milliseconds(170))
            win.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        try await settle()
        guard host.bounds.width == frame.width, host.bounds.height == frame.height else { throw InteractionError("Unexpected window size \(host.bounds) expected \(frame) screen \(String(describing:NSScreen.main?.visibleFrame))") }
        func tap(_ x:Double,_ y:Double, _ label:String, in target: NSWindow? = nil, _ predicate:()->Bool) async throws {
            let local = target ?? win
            let whereAt = NSPoint(x:x,y:local.frame.height-y)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with:type,location:whereAt,modifierFlags:[],
                              timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:local.windowNumber,
                              context:nil,eventNumber:1,clickCount:1,pressure:1) else { throw InteractionError("Cannot make pointer event") }
                local.sendEvent(event)
            }
            try await settle()
            guard predicate() else {
                if let bmp = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                    host.cacheDisplay(in:host.bounds,to:bmp)
                    try bmp.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:".build/check/click.png"))
                }
                throw InteractionError("\(label) failed at \(x),\(y) on \(state.page.rawValue). Hit: \(String(describing:host.hitTest(whereAt).map { type(of:$0) }))")
            }
            print("OK",label)
        }
        guard !state.dashboard.rows.isEmpty else { throw InteractionError("No rows") }
        try await tap(838,503,"open timeline") { win.attachedSheet != nil }
        try await Task.sleep(for:.milliseconds(240))
        guard let sheet = win.attachedSheet else { throw InteractionError("Missing sheet") }
        print("Timeline size",sheet.frame.size)
        try await tap(70,209,"timeline to details",in:sheet) { state.selected != nil }
        try await Task.sleep(for:.milliseconds(280))
        try await tap(276,46,"timeline detail return") { state.selected == nil }
        try await tap(837,272,"metric switch") { state.metric == .cost }
        try await tap(632,662,"rank to session") { state.selected != nil }
        try await tap(540,673,"expand a turn") { state.expanded != nil }
        try await tap(540,673,"close a turn") { state.expanded == nil }
        try await tap(430,420,"detail chart to turn") { state.expanded != nil }
        try await tap(276,46,"return to overview") { state.selected == nil }
        try await tap(68,180,"monitor navigation") { state.page == .monitor }
        let first = state.live.rows[0]
        let rowY: Double = state.live.active.turns > 0 ? 413 : 340
        try await tap(1076,55,"pause refresh") { !state.automatic }
        try await tap(1076,55,"resume refresh") { state.automatic }
        try await tap(255,rowY,"pin conversation") { state.isPinned(first.id) }
        try await tap(440,rowY,"monitor to turn") { state.selected == first.id && state.expanded == first.turn.id && state.entire }
        try await tap(277,47,"return to monitor") { state.selected == nil && state.page == .monitor }
        try await tap(255,rowY,"unpin conversation") { !state.isPinned(first.id) }
        try await tap(68,225,"session navigation") { state.page == .sessions }
        try await tap(1062,202,"Token sort") { state.order == .tokens }
        try await tap(1062,202,"reverse sort") { !state.descending }
        try await tap(520,251,"drill into details") { state.selected != nil }
        try await tap(75,269,"project navigation") { state.page == .projects && state.selected == nil }
        try await tap(411,480,"project filter") { state.page == .sessions && state.query.project != nil }
        state.query.project = nil; try await settle()
        try await tap(82,310,"model navigation") { state.page == .models }
        try await tap(439,478,"model filter") { state.page == .sessions && state.query.model != nil }
        try await tap(72,132,"overview navigation") { state.page == .overview }
        try await tap(84,718,"archive toggle") { !state.query.includeArchived }
        try await tap(31,718,"restore archive") { state.query.includeArchived }
        try await tap(70,779,"settings navigation") { state.page == .settings }
        try await tap(65,132,"return") { state.page == .overview }
        try await tap(742,378,"trend drill-down") { state.query.period == .custom && state.page == .sessions }
        print("Native SwiftUI click checks passed")
    }
}
#endif
