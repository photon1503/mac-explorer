import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var windows: [NSWindow] = []
    private var explorers: [ExplorerViewController] { windows.flatMap { tabs($0)?.tabs.flatMap(\.both) ?? [] } }

    public func applicationDidFinishLaunching(_ note: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false // the tabs are our own
        NSApp.mainMenu = Self.menu(); FKeys.apply(to: NSApp.mainMenu!)
        // A folder given on the command line opens instead of the last one.
        let given = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }
        if let given = given { openWindow(URL(fileURLWithPath: given)) } else if !LoginItem.startedUs { restore() }
        if !windows.isEmpty { NSApp.activate(ignoringOtherApps: true) }
        HotKey.shared.onPress = { [unowned self] in self.comeForward() }
        HotKey.shared.update()
        let updater = Updater.shared
        updater.isBusy = { [unowned self] in Transfers.shared.isActive || self.explorers.contains(where: \.busy) }
        updater.say = { [unowned self] text in self.explorers.forEach { $0.note = text } }
        // "--install-update" is the same as agreeing to the question.
        if CommandLine.arguments.contains("--install-update") { updater.check(agreed: true) } else { updater.start() }
    }
    public func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false } // the shortcut needs the app
    public func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows some: Bool) -> Bool {
        if !some { comeForward() }
        return some
    }
    public func applicationWillTerminate(_ note: Notification) { if !windows.isEmpty { save() }; Remote.disconnectAll(); AstroPicture.forget() }
    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func tabs(_ w: NSWindow?) -> TabsController? { w?.contentViewController as? TabsController }
    private var front: TabsController? { tabs(NSApp.keyWindow) ?? tabs(NSApp.mainWindow) }

    func openWindow(_ folder: URL?, tabOf parent: NSWindow? = nil) {
        if let t = tabs(parent) { t.open(folder) } else { openWindow(ExplorerViewController(folder: folder)) }
    }
    private func openWindow(_ vc: ExplorerViewController) { openWindow(TabsController(vc)) }
    private func openWindow(_ t: TabsController, frame: String? = nil) {
        let w = TabsController.window(t)
        t.mayClose = { [unowned self] in self.mayStop($0) }
        t.moveOut = { [unowned self] vc, frame in self.openWindow(TabsController(vc), frame: frame.map(NSStringFromRect)) }
        t.onChange = { [weak self] in self?.saveSoon() }
        w.isRestorable = false
        w.contentMinSize = NSSize(width: 720, height: 380)
        w.setContentSize(NSSize(width: 1020, height: 700)); w.center()
        let old = NSRectFromString(frame ?? SavedWindow.load(defaults).first?.frame ?? "")
        if frame == nil, let last = windows.last { w.setFrame(last.frame.offsetBy(dx: 24, dy: -24), display: false) }
        else if old.width > 0, NSScreen.screens.contains(where: { $0.visibleFrame.intersection(old).width > 100 }) { w.setFrame(old, display: false) }
        else { w.setFrameUsingName("main") } // as version 1.2 kept it
        w.delegate = self
        windows.append(w); w.makeKeyAndOrderFront(nil); t.current?.showTitle(); t.current?.focusList()
    }

    // MARK: Windows and tabs of the last time
    let defaults = UserDefaults.standard
    private var saveTimer: Timer?
    private func restore() {
        for s in SavedWindow.load(defaults) {
            let f = s.folders
            if !f.urls.isEmpty { 
                let list = zip(f.urls, f.others).map { url, other -> ExplorerViewController in let v = ExplorerViewController(folder: url); v.otherFolder = other; return v }
                openWindow(TabsController(list, current: f.current), frame: s.frame)
            }
        }
        if windows.isEmpty { openWindow(nil) }
    }
    private func saveSoon() {
        guard saveTimer == nil else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.saveTimer = nil
            if !self.windows.isEmpty { self.save() }
        }
    }
    private func save() {
        SavedWindow.save(windows.compactMap { w in tabs(w).map { SavedWindow(tabs: $0.tabs.map { Zip.lasting($0.folder).path }, current: $0.current.flatMap($0.index) ?? 0, frame: NSStringFromRect(w.frame), others: $0.tabs.map { $0.otherFolder.map { Zip.lasting($0).path } ?? "" }) } }, defaults)
    }
    public func windowDidMove(_ note: Notification) { saveSoon() }
    public func windowDidResize(_ note: Notification) { saveSoon() }

    /// Shows the app; without a window it opens the tabs of the last one.
    private func comeForward() {
        if windows.isEmpty { restore() }
        else if !windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) { NSApp.unhide(nil); if windows.allSatisfy(\.isMiniaturized) { windows.last?.deminiaturize(nil) } }
        NSApp.activate(ignoringOtherApps: true)
        if tabs(NSApp.keyWindow) == nil { (windows.first { $0.isMainWindow } ?? windows.last)?.makeKeyAndOrderFront(nil) }
    }

    @objc func newWindow(_ sender: Any?) { openWindow(front?.current?.active.folder) }
    @objc func newTab(_ sender: Any?) { if let t = front { t.newTab(sender) } else { newWindow(sender) } }
    /// Closes the tab, or a window without tabs such as About.
    @objc func closeTab(_ sender: Any?) { if let t = tabs(NSApp.keyWindow) { t.closeTab(sender) } else { NSApp.keyWindow?.performClose(sender) } }
    @objc func showKeys(_ sender: Any?) { FKeySettings.shared.show() }
    @objc func showAbout(_ sender: Any?) { About.show() }

    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.check() }
    @objc func toggleAutoUpdate(_ sender: Any?) { Updater.shared.isAutomatic.toggle() }
    @objc func quit(_ sender: Any?) { QuitGuard.shared.ask(NSApp.currentEvent) }
    @objc func toggleQuitWarning(_ sender: Any?) { QuitGuard.shared.isOn.toggle() }
    @objc func toggleHotKey(_ sender: Any?) { HotKey.shared.isOn.toggle() }
    @objc func toggleLogin(_ sender: Any?) {
        do { try LoginItem.toggle() } catch { NSAlert(error: error).runModal() }
    }
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutoUpdate(_:)) { item.state = Updater.shared.isAutomatic ? .on : .off }
        if item.action == #selector(toggleQuitWarning(_:)) { item.state = QuitGuard.shared.isOn ? .on : .off }
        if item.action == #selector(toggleHotKey(_:)) { item.state = HotKey.shared.isOn ? .on : .off }
        if item.action == #selector(toggleLogin(_:)) { item.state = LoginItem.isOn ? .on : .off; return LoginItem.isAvailable }
        return true
    }

    private func mayStop(_ list: [ExplorerViewController]) -> Bool {
        guard list.flatMap(\.both).contains(where: \.busy) else { return true }
        let a = NSAlert()
        a.messageText = "Work on files is still going on."; a.informativeText = "Stopping now can leave unfinished files behind."
        a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Stop Anyway")
        return a.runModal() == .alertSecondButtonReturn
    }
    public func windowShouldClose(_ w: NSWindow) -> Bool { mayStop(tabs(w)?.tabs ?? []) }
    public func windowWillClose(_ note: Notification) {
        if windows.count == 1 { save() } // the last window comes back at the next start
        windows.removeAll { $0 === note.object as? NSWindow }
        if !windows.isEmpty { save() }
    }
    public func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard mayStop(explorers), FileWindow.mayQuit() else { return .terminateCancel }
        Checkout.shared.look(now: true) // saved a moment ago, and not on the server yet
        if Checkout.shared.isSending, Transfers.shared.rows.count == 1 || Transfers.shared.rows.allSatisfy({ $0.job.verb == "Saving" }) {
            // What was just saved goes to the server first. Its window has a Cancel button.
            Checkout.shared.whenSent { RunLoop.main.perform(inModes: [.common, .modalPanel]) { NSApp.reply(toApplicationShouldTerminate: Checkout.shared.mayQuit()) } }
            return .terminateLater
        }
        guard Transfers.shared.isActive else { return Checkout.shared.mayQuit() ? .terminateNow : .terminateCancel }
        // Copies belong to no window, so only quitting stops them.
        let a = NSAlert()
        a.messageText = "Files are still being copied or moved."; a.informativeText = "If you quit now, what is complete stays, and the unfinished rest is removed."
        a.addButton(withTitle: "Continue Copying"); a.addButton(withTitle: "Cancel and Quit")
        guard a.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Transfers.shared.cancelAll { DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: Checkout.shared.mayQuit()) } }
        return .terminateLater
    }

    static func menu() -> NSMenu {
        typealias VC = ExplorerViewController
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)?]) {
            let m = NSMenu(title: title)
            for i in items {
                guard let i = i else { m.addItem(.separator()); continue }
                m.addItem(withTitle: i.0, action: i.1, keyEquivalent: i.2).keyEquivalentModifierMask = i.3
            }
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = m
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        add("Simple Explorer", [
            ("About Simple Explorer", #selector(showAbout(_:)), "", []), nil,
            ("Check for Updates…", #selector(checkForUpdates(_:)), "", []), ("Check for Updates Automatically", #selector(toggleAutoUpdate(_:)), "", []), nil,
            ("Open from Any App with ⌃⌘E", #selector(toggleHotKey(_:)), "", []), ("Start at Login", #selector(toggleLogin(_:)), "", []), nil,
            ("Function Keys…", #selector(showKeys(_:)), "", []), nil,
            ("Hide Simple Explorer", #selector(NSApplication.hide(_:)), "h", .command),
            ("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), nil,
            ("Warn Before Quitting (⌘Q)", #selector(toggleQuitWarning(_:)), "", []), ("Quit Simple Explorer", #selector(quit(_:)), "q", .command),
        ])
        add("File", [
            ("New Window", #selector(newWindow(_:)), "n", .command), ("New Tab", #selector(newTab(_:)), "t", .command), ("New Folder", #selector(VC.newFolder(_:)), "n", [.command, .shift]),
            ("New Text Document", #selector(VC.newTextFile(_:)), "", []), nil,
            ("Open", #selector(VC.openSelection(_:)), down, .command), ("Quick Look", #selector(VC.quickLook(_:)), "y", .command), ("View", #selector(VC.viewFile(_:)), "", []), ("Edit", #selector(VC.editFile(_:)), "", []), ("Rename", #selector(VC.renameItem(_:)), "", []),
            ("Delete", #selector(VC.deleteItems(_:)), "\u{8}", .command), ("Properties", #selector(VC.properties(_:)), "i", .command), nil,
            ("Eject Disk", #selector(VC.ejectDisk(_:)), "e", .command), nil,
            ("Close Tab", #selector(closeTab(_:)), "w", .command), ("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ])
        add("Edit", [
            ("Undo", #selector(VC.undo(_:)), "z", .command), nil,
            ("Cut", #selector(NSText.cut(_:)), "x", .command), ("Copy", #selector(NSText.copy(_:)), "c", .command),
            ("Paste", #selector(NSText.paste(_:)), "v", .command), ("Select All", #selector(NSText.selectAll(_:)), "a", .command), nil,
            ("Search", #selector(VC.findInFolder(_:)), "f", .command),
        ])
        add("View", [
            ("Details", #selector(VC.details(_:)), "1", .command), ("Medium Icons", #selector(VC.mediumIcons(_:)), "2", .command), ("Large Icons", #selector(VC.largeIcons(_:)), "3", .command), nil,
            ("Ribbon", #selector(VC.toggleRibbon(_:)), String(UnicodeScalar(NSF1FunctionKey)!), .control), ("Navigation Pane", #selector(VC.toggleTree(_:)), "", []), ("Preview Pane", #selector(VC.togglePreview(_:)), "p", [.command, .option]),
            ("Two Folders Side by Side", #selector(VC.togglePair(_:)), "d", [.command, .shift]), ("Other Side", #selector(VC.otherSide(_:)), "", []), ("Compare Both Sides", #selector(VC.compareSides(_:)), "", []), nil,
            ("Folder Sizes", #selector(VC.folderSizes(_:)), "", []), ("Function Key Bar", #selector(VC.toggleKeyBar(_:)), "", []), nil,
            ("Show Hidden Items", #selector(VC.toggleHidden(_:)), ".", [.command, .shift]), ("Refresh", #selector(VC.refresh(_:)), "r", .command)])
        add("Go", [
            ("Back", #selector(VC.goBack(_:)), "[", .command), ("Forward", #selector(VC.goForward(_:)), "]", .command),
            ("Up One Folder", #selector(VC.goUp(_:)), up, .command), ("Home", #selector(VC.goHome(_:)), "h", [.command, .shift]), ("This Mac", #selector(VC.goComputer(_:)), "c", [.command, .shift]), nil,
            ("Type a Path", #selector(VC.typePath(_:)), "l", .command), ("Connect to Server…", #selector(VC.connectToServer(_:)), "k", .command),
        ])
        add("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", .command), ("Zoom", #selector(NSWindow.performZoom(_:)), "", []), nil,
            ("Next Tab", #selector(TabsController.nextTab(_:)), "\t", .control), ("Previous Tab", #selector(TabsController.previousTab(_:)), "\t", [.control, .shift])])
        NSApp.windowsMenu = bar.items.last?.submenu
        return bar
    }
}
