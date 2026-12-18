import SwiftUI
import AppKit
import StatsCore

@main struct Entry {
    @MainActor static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--self-test") {
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                do {
                    try await ReleaseCheck.run()
                    print("Codex Stats self-test passed.")
                    exit(0)
                } catch {
                    fputs("Self-test failed. Check resources and app integrity.\n",stderr)
                    exit(1)
                }
            }
            app.run()
            return
        }
        #if DEBUG
        if !Set(CommandLine.arguments).isDisjoint(with:["--previews","--verify","--verify-live","--verify-import","--exercise"]) {
            app.setActivationPolicy(.accessory)
            Task { @MainActor in
                do {
                    if CommandLine.arguments.contains("--verify") { try await Previewer.verify() }
                    else if CommandLine.arguments.contains("--verify-live") { try await Previewer.verifyLive() }
                    else if CommandLine.arguments.contains("--verify-import") { try await Previewer.verifyImport() }
                    else if CommandLine.arguments.contains("--exercise") { try await Previewer.exercise() }
                    else { try await Previewer.render() }
                    exit(0)
                } catch {
                    fputs("Check failed: \(error)\n",stderr); exit(1)
                }
            }
            app.run()
            return
        }
        #endif
        let delegate = StatsDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class StatsDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let state = AppState()
    private var window: NSWindow?
    private var initialLoad: Task<Void,Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        let host = NSHostingView(rootView:StatsView(app:state))
        host.sizingOptions = []
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1260,height:866),
                         styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                         backing:.buffered,defer:false)
        w.title = "Codex Stats"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.minSize = NSSize(width:990,height:640)
        w.delegate = self
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            w.setContentSize(NSSize(width:min(1320,max(990,frame.width-110)),height:min(965,max(640,frame.height-70))))
        }
        w.center()
        w.setFrameAutosaveName("CodexStats.main.v1")
        self.window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        initialLoad = Task { await state.refresh() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { initialLoad?.cancel(); state.setForeground(false); state.back() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil); return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { updateActivity() }
    func applicationWillResignActive(_ notification: Notification) { state.setForeground(false) }
    func applicationDidHide(_ notification: Notification) { state.setForeground(false) }
    func applicationDidUnhide(_ notification: Notification) { updateActivity() }
    func windowDidMiniaturize(_ notification: Notification) { state.setForeground(false) }
    func windowDidDeminiaturize(_ notification: Notification) { updateActivity() }
    func windowDidChangeOcclusionState(_ notification: Notification) { updateActivity() }
    private func updateActivity() {
        state.setForeground(NSApp.isActive && !NSApp.isHidden && window?.isVisible == true &&
            window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true)
    }
    @objc private func refresh() { Task { await state.refresh() } }
    @objc private func guide() {
        if let url = Bundle.main.url(forResource:"UserGuide",withExtension:"html") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func settings() { state.go(.settings) }
    @objc private func mask() { state.privacy.toggle() }
    @objc private func goBack() { state.back() }
    @objc private func openTab(_ item:NSMenuItem) { state.go(Page.allCases[item.tag]) }
    private func buildMenus() {
        let root = NSMenu()
        func menu(_ name:String) -> NSMenu {
            let item = NSMenuItem(title:name,action:nil,keyEquivalent:"")
            let sub = NSMenu(title:name)
            item.submenu = sub; root.addItem(item)
            return sub
        }
        let primary = menu("Codex Stats")
        primary.addItem(withTitle:"关于 Codex Stats",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        primary.addItem(withTitle:"数据与计价…",action:#selector(settings),keyEquivalent:",").target = self
        primary.addItem(.separator())
        primary.addItem(withTitle:"隐藏 Codex Stats",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        primary.addItem(withTitle:"退出 Codex Stats",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = menu("文件")
        file.addItem(withTitle:"刷新数据",action:#selector(refresh),keyEquivalent:"r").target = self
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = menu("编辑")
        for (title,action,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let view = menu("显示")
        for (i,p) in Page.allCases.enumerated() {
            let item = view.addItem(withTitle:p.rawValue,action:#selector(openTab(_:)),keyEquivalent:"\(i+1)")
            item.target = self; item.tag = i
        }
        view.addItem(.separator())
        view.addItem(withTitle:"返回",action:#selector(goBack),keyEquivalent:"[").target = self
        let eye = view.addItem(withTitle:"切换隐私模式",action:#selector(mask),keyEquivalent:"p")
        eye.target = self; eye.keyEquivalentModifierMask = [.command,.shift]
        let window = menu("窗口")
        window.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        window.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu = window
        if Bundle.main.url(forResource:"UserGuide",withExtension:"html") != nil {
            let help = menu("帮助")
            help.addItem(withTitle:"Codex Stats 使用指南",action:#selector(guide),keyEquivalent:"?").target = self
            NSApp.helpMenu = help
        }
        NSApp.mainMenu = root
    }
}
