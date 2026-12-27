import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var windows: [NSWindow] = []

    public func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = Self.menu()
        // A folder given on the command line opens instead of the last one.
        let given = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }
        openWindow(given.map { URL(fileURLWithPath: $0) })
        NSApp.activate(ignoringOtherApps: true)
        let updater = Updater.shared
        updater.isBusy = { [unowned self] in self.windows.contains { ($0.contentViewController as? ExplorerViewController)?.busy == true } }
        updater.say = { [unowned self] text in self.windows.forEach { ($0.contentViewController as? ExplorerViewController)?.note = text } }
        // "--install-update" is the same as agreeing to the question.
        if CommandLine.arguments.contains("--install-update") { updater.check(agreed: true) } else { updater.start() }
    }
    public func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func openWindow(_ folder: URL?, tabOf parent: NSWindow? = nil) {
        let vc = ExplorerViewController(folder: folder)
        let w = NSWindow(contentViewController: vc)
        w.isReleasedWhenClosed = false; w.delegate = self; w.isRestorable = false
        w.contentMinSize = NSSize(width: 720, height: 340); w.tabbingIdentifier = "explorer"
        w.setContentSize(NSSize(width: 1020, height: 660)); w.center()
        if windows.isEmpty { w.setFrameAutosaveName("main") }
        else if parent == nil, let last = windows.last { w.setFrame(last.frame.offsetBy(dx: 24, dy: -24), display: false) }
        windows.append(w); parent?.addTabbedWindow(w, ordered: .above); w.makeKeyAndOrderFront(nil)
    }
    @objc func newWindow(_ sender: Any?) { openWindow((NSApp.keyWindow?.contentViewController as? ExplorerViewController)?.folder) }

    @objc func newTab(_ sender: Any?) {
        guard let w = NSApp.keyWindow, let vc = w.contentViewController as? ExplorerViewController else { newWindow(sender); return }
        openWindow(vc.folder, tabOf: w)
    }
    // The + button of the tab bar.
    @objc func newWindowForTab(_ sender: Any?) { newTab(sender) }

    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.check() }
    @objc func toggleAutoUpdate(_ sender: Any?) { Updater.shared.isAutomatic.toggle() }
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutoUpdate(_:)) { item.state = Updater.shared.isAutomatic ? .on : .off }
        return true
    }

    private func mayStop(_ list: [NSWindow]) -> Bool {
        guard list.contains(where: { ($0.contentViewController as? ExplorerViewController)?.busy == true }) else { return true }
        let a = NSAlert()
        a.messageText = "Files are still being copied or moved."; a.informativeText = "Stopping now can leave unfinished copies behind."
        a.addButton(withTitle: "Continue Copying"); a.addButton(withTitle: "Stop Anyway")
        return a.runModal() == .alertSecondButtonReturn
    }
    public func windowShouldClose(_ w: NSWindow) -> Bool { mayStop([w]) }
    public func windowWillClose(_ note: Notification) { windows.removeAll { $0 === note.object as? NSWindow } }
    public func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply { mayStop(windows) ? .terminateNow : .terminateCancel }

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
            ("About Simple Explorer", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", []), nil,
            ("Check for Updates…", #selector(checkForUpdates(_:)), "", []), ("Check for Updates Automatically", #selector(toggleAutoUpdate(_:)), "", []), nil,
            ("Hide Simple Explorer", #selector(NSApplication.hide(_:)), "h", .command),
            ("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), nil,
            ("Quit Simple Explorer", #selector(NSApplication.terminate(_:)), "q", .command),
        ])
        add("File", [
            ("New Window", #selector(newWindow(_:)), "n", .command), ("New Tab", #selector(newTab(_:)), "t", .command), ("New Folder", #selector(VC.newFolder(_:)), "n", [.command, .shift]),
            ("New Text Document", #selector(VC.newTextFile(_:)), "", []), nil,
            ("Open", #selector(VC.openSelection(_:)), down, .command), ("Quick Look", #selector(VC.quickLook(_:)), "y", .command), ("Rename", #selector(VC.renameItem(_:)), "", []),
            ("Delete", #selector(VC.deleteItems(_:)), "\u{8}", .command), ("Properties", #selector(VC.properties(_:)), "i", .command), nil,
            ("Eject Disk", #selector(VC.ejectDisk(_:)), "e", .command), nil,
            ("Close Window", #selector(NSWindow.performClose(_:)), "w", .command),
        ])
        add("Edit", [
            ("Undo", #selector(VC.undo(_:)), "z", .command), nil,
            ("Cut", #selector(NSText.cut(_:)), "x", .command), ("Copy", #selector(NSText.copy(_:)), "c", .command),
            ("Paste", #selector(NSText.paste(_:)), "v", .command), ("Select All", #selector(NSText.selectAll(_:)), "a", .command), nil,
            ("Search", #selector(VC.findInFolder(_:)), "f", .command),
        ])
        add("View", [
            ("Details", #selector(VC.details(_:)), "1", .command), ("Medium Icons", #selector(VC.mediumIcons(_:)), "2", .command), ("Large Icons", #selector(VC.largeIcons(_:)), "3", .command), nil,
            ("Ribbon", #selector(VC.toggleRibbon(_:)), String(UnicodeScalar(NSF1FunctionKey)!), .control), ("Navigation Pane", #selector(VC.toggleTree(_:)), "", []), ("Preview Pane", #selector(VC.togglePreview(_:)), "p", [.command, .option]), nil,
            ("Show Hidden Items", #selector(VC.toggleHidden(_:)), ".", [.command, .shift]), ("Refresh", #selector(VC.refresh(_:)), "r", .command)])
        add("Go", [
            ("Back", #selector(VC.goBack(_:)), "[", .command), ("Forward", #selector(VC.goForward(_:)), "]", .command),
            ("Up One Folder", #selector(VC.goUp(_:)), up, .command), ("Home", #selector(VC.goHome(_:)), "h", [.command, .shift]), ("This Mac", #selector(VC.goComputer(_:)), "c", [.command, .shift]), nil,
            ("Type a Path", #selector(VC.typePath(_:)), "l", .command), ("Connect to Server…", #selector(VC.connectToServer(_:)), "k", .command),
        ])
        add("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", .command), ("Zoom", #selector(NSWindow.performZoom(_:)), "", [])])
        NSApp.windowsMenu = bar.items.last?.submenu
        return bar
    }
}
