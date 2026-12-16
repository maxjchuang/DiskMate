import SwiftUI
import UserNotifications

final class Delegate:NSObject,NSApplicationDelegate,NSWindowDelegate,UNUserNotificationCenterDelegate {
    let model=Model()
    let monitor=SpaceMonitor()
    let updates=Updates()
    let trees=Worktrees()
    var window:NSWindow!
    var item:NSStatusItem!
    var timer:Timer?
    let reading=NSMenuItem()
    let alertLine=NSMenuItem()
    func applicationDidFinishLaunching(_ notification:Notification) {
        if let id=Bundle.main.bundleIdentifier,
           let other=NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{$0.processIdentifier != getpid()}) {
            if let url=other.bundleURL { NSWorkspace.shared.openApplication(at:url,configuration:.init()) }
            NSApp.terminate(nil)
            return
        }
        // Only the interactive instance joins the Dock and application switcher.
        NSApp.setActivationPolicy(.regular)
        installMenu()
        let center=UNUserNotificationCenter.current()
        center.delegate=self
        center.requestAuthorization(options:[.alert,.sound]) { _,_ in }
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        let menu=NSMenu()
        menu.addItem(reading)
        menu.addItem(alertLine)
        menu.addItem(.separator())
        menu.addItem(withTitle:"打开 \(appTitle)",action:#selector(show),keyEquivalent:"o").target=self
        menu.addItem(withTitle:"重新体检",action:#selector(rescan),keyEquivalent:"r").target=self
        menu.addItem(.separator())
        menu.addItem(withTitle:"空间动态",action:#selector(trends),keyEquivalent:"t").target=self
        updates.attach(to:menu)
        menu.addItem(.separator())
        menu.addItem(withTitle:"退出 \(appTitle)",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        item.menu=menu
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:975,height:740),styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.delegate=self
        window.isReleasedWhenClosed=false
        window.title=appTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent=true
        window.contentView=NSHostingView(rootView:Dashboard(model:model,trees:trees,monitor:monitor))
        window.center()
        window.setFrameAutosaveName("YuLiangMain")
        model.statusChanged={ [weak self] in self?.refresh() }
        monitor.sample()
        model.scan()
        timer=Timer.scheduledTimer(withTimeInterval:60,repeats:true){[weak self] _ in
            guard let self else {return}
            self.model.tick()
            self.monitor.sample()
            self.updates.checkIfDue()
            self.trees.runIfDue(self.model)
        }
        timer?.tolerance=4
        show()
    }
    private func installMenu() {
        let bar=NSMenu()
        func section(_ name:String) -> NSMenu {
            let item=bar.addItem(withTitle:name,action:nil,keyEquivalent:"")
            let menu=NSMenu(title:name)
            item.submenu=menu
            return menu
        }
        let appMenu=section(appTitle)
        appMenu.addItem(withTitle:"关于 DiskMate",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"隐藏 DiskMate",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        appMenu.addItem(withTitle:"退出 DiskMate",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit=section("编辑")
        for (label,key,selector) in [("剪切","x","cut:"),("复制","c","copy:"),("粘贴","v","paste:"),("全选","a","selectAll:")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let windows=section("窗口")
        windows.addItem(withTitle:"显示主窗口",action:#selector(show),keyEquivalent:"o").target=self
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"关闭",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.windowsMenu=windows
        NSApp.mainMenu=bar
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool {false}
    func windowWillClose(_ notification:Notification) {
        if NSApp.isActive { NSApp.hide(nil) }
    }
    func applicationDidBecomeActive(_ notification:Notification) {
        guard let window, NSApp.modalWindow==nil,window.attachedSheet==nil,
              !window.isVisible || window.isMiniaturized else {return}
        presentWindow()
    }
    private func presentWindow() {
        guard let window else {return}
        if window.isMiniaturized {window.deminiaturize(nil)}
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKey()
    }
    func refresh() {
        let free=model.disk.map{String(format:"%.1f GB",Double($0.free)/1e9)} ?? "—"
        let warning=model.warningText
        item.button?.title=" "+free
        item.button?.font=NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium)
        item.button?.image=NSImage(systemSymbolName:warning == nil ? "externaldrive" : "exclamationmark.triangle.fill",accessibilityDescription:"可用空间")
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip=warning ?? "\(appTitle) · 磁盘监控中"
        reading.title="Macintosh HD · "+free+" 可用"
        alertLine.title=warning ?? "磁盘水位正常"
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if model.cleaning && !trees.scanning { show(); NSSound.beep(); return .terminateCancel }
        trees.stopScan()
        return .terminateNow
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool { show(); return true }
    @objc func show() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps:true)
        presentWindow()
    }
    @objc func trends() {
        show()
        NotificationCenter.default.post(name:.showTrends,object:nil)
    }
    @objc func rescan() { show(); model.scan() }
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {completionHandler([.banner,.list])}
    func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,withCompletionHandler completionHandler:@escaping ()->Void) {
        DispatchQueue.main.async {
            if response.notification.request.identifier == "release" {
                NSWorkspace.shared.open(Updates.page)
            } else if response.notification.request.identifier.hasPrefix("trend-") {
                self.show()
                NotificationCenter.default.post(name:.showTrends,object:"alerts")
            } else { self.show() }
        }
        completionHandler()
    }
}
// Route headless requests before AppKit, menu setup, scans or timers.
if CommandLine.arguments.dropFirst().first == "--agent" {
    exit(AgentTransport.start(Array(CommandLine.arguments.dropFirst(2))))
}
let app=NSApplication.shared
let delegate=Delegate()
app.delegate=delegate
app.run()
