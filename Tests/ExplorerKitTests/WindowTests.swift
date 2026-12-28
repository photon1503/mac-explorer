import NetFS
import Quartz
import XCTest
@testable import ExplorerKit

/// Stands in for a drag from this or another app.
final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("explorer-test-drag"))
    var draggingSourceOperationMask: NSDragOperation
    init(_ urls: [URL], _ mask: NSDragOperation) {
        draggingSourceOperationMask = mask
        super.init()
        draggingPasteboard.clearContents(); draggingPasteboard.writeObjects(urls as [NSURL])
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

class WindowCase: TempCase {
    var vc: ExplorerViewController!, window: NSWindow!
    var answers: [Int] = [], asked: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = NSApplication.shared
        put("Documents/Letters/a.txt", "AAA"); put("Documents/Taxes/2025.pdf"); put("Documents/report 2.docx"); put("Documents/report 10.docx")
        put("Documents/photo.jpg", String(repeating: "p", count: 840_000)); put("Documents/notes.txt"); put("Documents/.hidden"); put("Downloads/a.txt", "BBB")
        ExplorerViewController.cut = nil; ExplorerViewController.undoLog = []
        let d = UserDefaults(suiteName: "explorer-tests")!; d.removePersistentDomain(forName: "explorer-tests")
        vc = ExplorerViewController(folder: at("Documents"), defaults: d)
        vc.ask = { [unowned self] title, text, _, _ in self.asked.append(title + " " + text); return (self.answers.isEmpty ? 99 : self.answers.removeFirst(), false) }
        window = NSWindow(contentViewController: vc); window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1020, height: 600)); window.makeKeyAndOrderFront(nil)
        wait { self.vc.items.count == 6 }
    }
    override func tearDownWithError() throws { window.close(); vc = nil; window = nil; try super.tearDownWithError() }

    func wait(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(8)
        while !done() { if Date() > end { XCTFail("timed out \(what)", file: file, line: line); return }; RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
    func settle(_ s: Double = 0.5) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func select(_ names: String...) { vc.table.selectRowIndexes(IndexSet(vc.items.indices.filter { names.contains(vc.items[$0].name) }), byExtendingSelection: false) }
    func openFolder(_ path: String) { vc.open(at(path)); settle() }
    func picture(_ name: String) {
        guard let out = ProcessInfo.processInfo.environment["PICTURES"] else { return }
        let v = window.contentView!; v.layoutSubtreeIfNeeded()
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
    }
}

final class WindowTests: WindowCase {
    func testLook() {
        XCTAssertEqual(vc.items.map(\.name), ["Letters", "Taxes", "notes.txt", "photo.jpg", "report 2.docx", "report 10.docx"])
        select("photo.jpg"); window.makeFirstResponder(vc.table); settle()
        XCTAssertEqual(vc.tree.outline.tableColumns[0].width, vc.tree.scroll.contentSize.width, accuracy: 1)
        window.appearance = NSAppearance(named: .aqua); settle(0.2); picture("light")
        window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("dark")
        window.appearance = NSAppearance(named: .aqua)
        vc.ribbon.tabs[1].performClick(nil); settle(0.2); picture("share")
        vc.ribbon.tabs[2].performClick(nil); vc.togglePreview(nil); vc.largeIcons(nil); settle(1); picture("icons")
    }
    func testOnlyTheRowUnderThePointerIsLit() {
        for i in 0..<200 { put("long/d\(i)/x", "") }
        openFolder("long"); wait { self.vc.items.count == 200 }
        let was = HoverScrollView.pointer; defer { HoverScrollView.pointer = was }
        let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        func check(_ list: NSView, _ name: String) {
            func lit() -> [NSView] { list.subviews.filter { ($0 as? Hovers)?.isOver == true } }
            var at = NSPoint.zero
            HoverScrollView.pointer = { _ in at }
            at = list.convert(NSPoint(x: list.visibleRect.midX, y: list.visibleRect.minY + 70), to: nil)
            for _ in 0..<8 {
                list.subviews.first { $0 is Hovers && $0.frame.contains(list.convert(at, from: nil)) }?.mouseEntered(with: enter)
                list.scroll(NSPoint(x: 0, y: list.visibleRect.minY + 90)); settle(0.05)
                XCTAssertLessThanOrEqual(lit().count, 1, name)
                XCTAssertTrue(lit().allSatisfy { $0.frame.contains(list.convert(at, from: nil)) }, name)
            }
            HoverScrollView.pointer = { _ in nil }; list.scroll(.zero); XCTAssertEqual(lit().count, 0, name)
        }
        check(vc.table, "list"); XCTAssertTrue(vc.selection.isEmpty)
        let disk = vc.tree.tops.first { $0.url.path == "/" }!; vc.tree.outline.expandItem(disk); wait { disk.children != nil }; window.setContentSize(NSSize(width: 1020, height: 340)); settle()
        XCTAssertGreaterThan(vc.tree.outline.frame.height, vc.tree.scroll.contentSize.height + 90); check(vc.tree.outline, "tree")
        vc.mediumIcons(nil); settle(); check(vc.icons, "icons")
    }
    func testThisMac() throws {
        XCTAssertEqual(vc.tree.roots.first?.title, "This Mac"); XCTAssertEqual(vc.pathBar.crumbs.first?.title, "This Mac")
        vc.pathBar.crumbs[0].performClick(nil); wait { self.vc.isComputer && !self.vc.items.isEmpty }; settle(); picture("this-mac")
        XCTAssertEqual(window.title, "This Mac — Simple Explorer"); XCTAssertTrue(vc.tree.outline.item(atRow: vc.tree.outline.selectedRow) as? TreeNode === vc.tree.computer)
        let disk = try XCTUnwrap(vc.items.firstIndex { $0.url.path == "/" }); XCTAssertTrue(vc.items[disk].type.contains("free of"), vc.items[disk].type)
        XCTAssertEqual(vc.page.groups.first?.title, "Folders"); XCTAssertEqual(vc.page.groups.flatMap(\.rows).sorted(), Array(vc.items.indices)); XCTAssertTrue(window.firstResponder === vc.page.grid)
        XCTAssertEqual(vc.page.groups.map(\.title), ["Folders", "Devices and drives", "Network locations"]); let tile = try XCTUnwrap(vc.page.path(disk))
        vc.page.grid.selectionIndexPaths = [tile]; vc.iconsPicked(); XCTAssertEqual(vc.selection.map(\.url.path), ["/"]); XCTAssertNotNil(vc.selection[0].used)
        // Nothing here may touch the places themselves.
        vc.table.selectRowIndexes([0], byExtendingSelection: false); let first = vc.items[0].url
        vc.deleteItems(nil); vc.renameItem(nil); vc.cut(nil); vc.newFolder(nil); vc.zipItems(nil); let to = NSMenuItem(); to.representedObject = at("Downloads"); vc.moveToFolder(to); settle()
        XCTAssertEqual(asked, []); XCTAssertNil(vc.renaming); XCTAssertNil(ExplorerViewController.cut); XCTAssertTrue(Operations.exists(first)); XCTAssertFalse(vc.canPaste)
        XCTAssertNil(vc.tableView(vc.table, pasteboardWriterForRow: 0)); XCTAssertEqual(vc.dropOperation(FakeDrag([at("Downloads/a.txt")], .copy), to: Files.computer), [])
        vc.table.selectRowIndexes([disk], byExtendingSelection: false); vc.openSelection(nil); wait { self.vc.folder.path == "/" && !self.vc.items.isEmpty }
        vc.goUp(nil); wait { self.vc.isComputer && self.vc.selection.first?.url.path == "/" }
        vc.goUp(nil); XCTAssertTrue(vc.isComputer); vc.typed("~"); vc.typed("this mac"); XCTAssertTrue(vc.isComputer)
        window.appearance = NSAppearance(named: .darkAqua); settle(); picture("this-mac-dark")
        vc.open(at("Documents")); wait { self.vc.items.count == 6 }; settle(0.2); XCTAssertTrue(window.firstResponder === vc.table); XCTAssertFalse(vc.table.isHiddenOrHasHiddenAncestor)
    }
    func testDeleteInTheTree() throws {
        func titles(_ n: TreeNode) -> [String] { let m = NSMenu(); vc.fillTreeMenu(m, n); return m.items.map(\.title) }
        for n in vc.tree.tops + [vc.tree.computer, vc.tree.network] { XCTAssertFalse(titles(n).contains("Delete"), n.title) }
        let above = TreeNode("Users", URL(fileURLWithPath: "/Users"), nil); XCTAssertFalse(titles(above).contains("Delete"), "holds the home folder")
        vc.moveToTrash = { try FileManager.default.moveItem(at: $0, to: self.at("trash-" + $0.lastPathComponent)) }
        openFolder("Documents/Letters")
        let n = TreeNode("Letters", at("Documents/Letters"), nil), m = NSMenu(); vc.fillTreeMenu(m, n)
        let i = try XCTUnwrap(m.items.first { $0.title == "Delete" })
        answers = [1]; vc.deleteItem(i); settle(); XCTAssertTrue(Operations.exists(n.url), "not without a yes"); XCTAssertEqual(asked.count, 1)
        answers = [0]; vc.deleteItem(i); wait { !Operations.exists(n.url) && !self.vc.busy }; settle()
        XCTAssertEqual(vc.folder.path, at("Documents").path); XCTAssertEqual(text("trash-Letters/a.txt"), "AAA"); XCTAssertFalse(vc.items.contains { $0.name == "Letters" }); XCTAssertEqual(asked.count, 2)
    }
    func testTheTreeIsThereFromTheStart() {
        window.close(); let d = UserDefaults(suiteName: "explorer-tests")!, first = ExplorerViewController(folder: at("Documents"), defaults: d)
        let t = TabsController(first); window = TabsController.window(t); t.make = { ExplorerViewController(folder: $0, defaults: d) }
        t.open(at("Downloads")); t.select(first); window.setContentSize(NSSize(width: 1016, height: 596)); window.makeKeyAndOrderFront(nil); settle(1)
        XCTAssertGreaterThan(first.tree.scroll.frame.width, 150); t.select(t.tabs[1]); settle(); XCTAssertGreaterThan(t.tabs[1].tree.scroll.frame.width, 150)
    }
    func testDraggingTabs() throws {
        window.close(); let d = UserDefaults(suiteName: "explorer-tests")!
        func make(_ folder: String, _ x: CGFloat) -> (TabsController, NSWindow) {
            let t = TabsController(ExplorerViewController(folder: at(folder), defaults: d)); t.make = { ExplorerViewController(folder: $0, defaults: d) }
            let w = TabsController.window(t); w.setFrame(NSRect(x: x, y: 100, width: 500, height: 400), display: true); w.makeKeyAndOrderFront(nil); return (t, w)
        }
        let (a, one) = make("Documents", 20), (b, two) = make("Downloads", 530); window = one; defer { two.close() }
        a.open(at("Documents/Letters")); settle(); let moved = a.tabs[0], stays = a.tabs[1]
        func mouse(_ type: NSEvent.EventType, _ w: NSWindow, _ screen: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: type, location: w.convertPoint(fromScreen: screen), modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        func middle(_ v: NSView) -> NSPoint { v.window!.convertPoint(toScreen: v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)) }
        func drag(_ v: TabView, _ stops: [NSPoint]) { let w = v.window!; v.mouseDown(with: mouse(.leftMouseDown, w, middle(v))); stops.forEach { v.mouseDragged(with: mouse(.leftMouseDragged, w, $0)) }; v.mouseUp(with: mouse(.leftMouseUp, w, stops.last!)) }
        var out: [(ExplorerViewController, NSRect?)] = []; a.moveOut = { out.append(($0, $1)) }
        // Along the row, also past its end; a little beside it is still the row.
        var p = middle(a.strip.tabs[0]); p.x = one.frame.maxX - 5; p.y -= 25; drag(a.strip.tabs[0], [p]); XCTAssertTrue(a.tabs.last === moved); XCTAssertEqual(out.count, 0)
        // Out and back again changes nothing.
        let far = NSPoint(x: one.frame.midX, y: one.frame.midY); drag(a.strip.tabs[1], [far, middle(a.strip.tabs[1])]); XCTAssertEqual(out.count, 0); XCTAssertEqual(a.tabs.count, 2)
        // Onto the tabs of the other window.
        var q = middle(b.strip.tabs[0]); q.x = b.strip.tabs[0].window!.frame.maxX - 20; let v = a.strip.tabs[1]
        v.mouseDown(with: mouse(.leftMouseDown, one, middle(v))); v.mouseDragged(with: mouse(.leftMouseDragged, one, q)); XCTAssertEqual(b.strip.mark, 1); v.mouseUp(with: mouse(.leftMouseUp, one, q))
        XCTAssertEqual(out.count, 0); XCTAssertTrue(b.tabs.last === moved && b.current === moved); XCTAssertTrue(a.tabs.count == 1 && a.current === stays); XCTAssertNil(b.strip.mark); XCTAssertTrue(moved.view.window === two); settle(); XCTAssertGreaterThan(moved.items.count, 0); for v in [moved, stays] { XCTAssertGreaterThan(v.tree.scroll.frame.width, 150, "the tree came along") }
        // Anywhere else it becomes a window of the same size, there.
        b.moveOut = { out.append(($0, $1)) }; let there = NSPoint(x: 700, y: 300); drag(b.strip.tabs[1], [there]); XCTAssertEqual(out.count, 1); XCTAssertTrue(out[0].0 === moved); let f = try XCTUnwrap(out[0].1); XCTAssertEqual(f.size, two.frame.size); XCTAssertTrue(f.contains(there)); XCTAssertEqual(b.tabs.count, 1)
        // The only tab moves its window, and on other tabs it joins them and the window is gone.
        let was = TabView.pointer; defer { TabView.pointer = was }; var spot = middle(a.strip.tabs[0]); TabView.pointer = { spot }
        let only = a.strip.tabs[0], start = one.frame.origin; only.mouseDown(with: mouse(.leftMouseDown, one, spot)); spot.x += 30; spot.y -= 40; only.mouseDragged(with: mouse(.leftMouseDragged, one, spot))
        XCTAssertEqual(one.frame.origin.x, start.x + 30, accuracy: 1); only.mouseUp(with: mouse(.leftMouseUp, one, spot)); XCTAssertTrue(one.isVisible); XCTAssertEqual(out.count, 1)
        only.mouseDown(with: mouse(.leftMouseDown, one, spot)); spot = NSPoint(x: middle(b.strip.tabs[0]).x - 30, y: middle(b.strip.tabs[0]).y); only.mouseDragged(with: mouse(.leftMouseDragged, one, spot)); only.mouseUp(with: mouse(.leftMouseUp, one, spot))
        XCTAssertFalse(one.isVisible); XCTAssertTrue(b.tabs.first === stays); XCTAssertEqual(b.tabs.count, 2); XCTAssertTrue(b.current === stays); XCTAssertTrue(two.isVisible)
    }
    func testTabs() throws {
        window.close(); let d = UserDefaults(suiteName: "explorer-tests")!
        let t = TabsController(vc); t.make = { ExplorerViewController(folder: $0, defaults: d) }
        window = TabsController.window(t); window.setContentSize(NSSize(width: 1020, height: 640)); window.makeKeyAndOrderFront(nil)
        t.newTab(nil); let two = try XCTUnwrap(t.current); XCTAssertEqual(two.folder.path, at("Documents").path)
        two.open(at("Documents/Letters")); t.open(Files.computer); settle()
        XCTAssertEqual(t.strip.tabs.map(\.label.stringValue), [at("Documents").path, at("Documents/Letters").path, "This Mac"])
        window.appearance = NSAppearance(named: .aqua); settle(0.2); picture("tabs"); window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("tabs-dark")
        // The title bar lies over the tabs and must let clicks through.
        let frame = try XCTUnwrap(window.contentView?.superview)
        for v in t.strip.tabs { XCTAssertTrue(frame.hitTest(v.convert(NSPoint(x: 40, y: 10), to: nil)) === v) }
        XCTAssertTrue(frame.hitTest(t.strip.plus.convert(NSPoint(x: 10, y: 10), to: nil)) === t.strip.plus)
        let lights = try XCTUnwrap(window.standardWindowButton(.zoomButton)); XCTAssertGreaterThan(t.strip.tabs[0].convert(NSPoint.zero, to: nil).x, lights.convert(lights.bounds, to: nil).maxX)
        func mouse(_ type: NSEvent.EventType, _ v: NSView) -> NSEvent { NSEvent.mouseEvent(with: type, location: v.convert(NSPoint(x: 40, y: 10), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        t.strip.tabs[0].mouseDown(with: mouse(.leftMouseDown, t.strip.tabs[0])); XCTAssertTrue(t.current === vc); XCTAssertNotNil(vc.view.window); XCTAssertNil(two.view.window)
        XCTAssertEqual(window.title, "Documents — Simple Explorer"); XCTAssertTrue(window.firstResponder === vc.table)
        t.strip.tabs[0].mouseDragged(with: mouse(.leftMouseDragged, t.strip.tabs[2])); XCTAssertTrue(t.tabs.last === vc && t.tabs.first === two); XCTAssertTrue(t.strip.tabs.last?.vc === vc)
        t.nextTab(nil); XCTAssertTrue(t.current === two); t.previousTab(nil); XCTAssertTrue(t.current === vc)
        // A drop on a tab goes to its folder.
        let drag = FakeDrag([at("Downloads/a.txt")], .copy), target = t.strip.tabs[0]; XCTAssertEqual(target.draggingEntered(drag), .copy); put("Downloads/b.txt", "B")
        let drop = FakeDrag([at("Downloads/b.txt")], .copy); XCTAssertTrue(target.performDragOperation(drop)); wait { self.text("Documents/Letters/b.txt") == "B" && !two.busy }
        var asked = 0; t.mayClose = { _ in asked += 1; return false }; t.close(two); XCTAssertEqual(t.tabs.count, 3, "still copying"); t.mayClose = { _ in asked += 1; return true }
        var out: ExplorerViewController?; t.moveOut = { v, _ in out = v }; let m = t.menu(two); t.moveItem(try XCTUnwrap(m.items.first { $0.title == "Move Tab to New Window" })); XCTAssertTrue(out === two); XCTAssertEqual(t.tabs.count, 2)
        t.close(vc); XCTAssertEqual(t.tabs.count, 1); XCTAssertEqual(t.current?.isComputer, true); XCTAssertEqual(asked, 2); XCTAssertEqual(t.strip.tabs.count, 1)
        for _ in 0..<15 { t.newTab(nil) }; window.setContentSize(NSSize(width: 760, height: 400)); settle(0.3); picture("tabs-many")
        XCTAssertLessThan(try XCTUnwrap(t.strip.tabs.last).frame.maxX, t.strip.bounds.width)
    }
    func testRestoredTabsLoadWhenOpened() {
        window.close(); let d = UserDefaults(suiteName: "explorer-tests")!, list = [at("Downloads"), at("Documents"), at("Documents/Letters")].map { ExplorerViewController(folder: $0, defaults: d) }
        let t = TabsController(list, current: 1); var changes = 0; t.onChange = { changes += 1 }
        window = TabsController.window(t); window.makeKeyAndOrderFront(nil); wait { list[1].items.count == 6 }
        XCTAssertEqual(list.map(\.isViewLoaded), [false, true, false]); XCTAssertEqual(t.strip.tabs.map(\.label.stringValue), list.map(\.folder.path))
        list.forEach { $0.note = "Downloading…"; $0.note = nil }; XCTAssertFalse(list[0].isViewLoaded)
        XCTAssertTrue(t.strip.tabs[0].performDragOperation(FakeDrag([at("Documents/notes.txt")], .copy))); wait { Operations.exists(self.at("Downloads/notes.txt")) && !list[0].busy }
        changes = 0; t.select(list[2]); wait { list[2].items.count == 1 }; list[2].open(at("Documents")); XCTAssertGreaterThan(changes, 1)
    }
    func testClosedTabsAreFreed() {
        let d = UserDefaults(suiteName: "explorer-tests")!; weak var gone: ExplorerViewController?, tabs: TabsController?
        autoreleasepool {
            let a = ExplorerViewController(folder: at("Documents"), defaults: d); gone = a
            let t = TabsController(a), w = TabsController.window(t); tabs = t
            w.makeKeyAndOrderFront(nil); wait { a.items.count == 6 }; a.open(Files.computer); settle(0.6); w.close()
        }
        let end = Date().addingTimeInterval(5); while (gone != nil || tabs != nil), Date() < end { autoreleasepool { settle(0.1) } }
        XCTAssertNil(tabs); XCTAssertNil(gone, "the app now runs on after its last window")
    }
    func testQuitNeedsHoldingOrTwoPresses() {
        func event(_ t: NSEvent.EventType, _ code: UInt16 = 12, again: Bool = false) -> NSEvent { NSEvent.keyEvent(with: t, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: again, keyCode: code)! }
        let g = QuitGuard(); var quits = 0; g.quit = { quits += 1 }; g.holdTime = 0.3; g.lingers = 0.3
        g.ask(event(.keyDown)); XCTAssertNotNil(g.panel); g.ask(event(.keyDown, again: true)); g.released(event(.keyUp, 13)); g.released(event(.keyUp)); XCTAssertNotNil(g.panel, "still said after a short press")
        wait { g.panel == nil }; XCTAssertEqual(quits, 0, "one press")
        g.ask(event(.keyDown)); g.released(event(.keyUp)); g.ask(event(.keyDown)); XCTAssertEqual(quits, 1, "two presses"); XCTAssertNil(g.panel)
        g.ask(event(.keyDown)); wait { g.held }; settle(0.1); XCTAssertEqual(quits, 1, "not before the keys are up"); g.released(event(.keyUp)); XCTAssertEqual(quits, 2, "held")
        g.ask(nil); XCTAssertEqual(quits, 3, "from the menu")
    }
    func testAbout() throws {
        vc.ribbon.about.performClick(nil); let w = try XCTUnwrap(About.window); settle(0.3); XCTAssertTrue(w.isVisible); if let v = w.contentView?.subviews.first { XCTAssertGreaterThanOrEqual(w.frame.width, v.fittingSize.width) }
        let old = window; window = w; picture("about"); window = old; w.close()
        // Every shortcut of the window stands in the menu with the same action.
        let menu = AppDelegate.menu().items.flatMap { $0.submenu?.items ?? [] }
        for (key, title) in [("t", "New Tab"), ("w", "Close Tab"), ("\t", "Next Tab"), ("k", "Connect to Server…"), ("p", "Preview Pane")] { XCTAssertEqual(menu.first { $0.title == title }?.keyEquivalent, key) }
    }
    func testQuickLook() throws {
        func press(_ code: UInt16, _ s: String) -> NSEvent { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)! }
        NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); settle()
        vc.table.deselectAll(nil); vc.focusList(); vc.table.keyDown(with: press(49, " ")); settle(0.3)
        XCTAssertFalse(QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible, "nothing selected")
        select("notes.txt"); vc.table.keyDown(with: press(49, " ")); let p = try XCTUnwrap(QLPreviewPanel.shared()); settle(0.3)
        // The panel finds its controller through the key window, which a test on a server does not have. CI checks that part in the real app.
        if NSApp.keyWindow == nil { vc.beginPreviewPanelControl(p); p.reloadData() }
        wait { p.isVisible && p.dataSource === self.vc }
        XCTAssertEqual(vc.numberOfPreviewItems(in: p), 1); wait("notes.txt") { (p.currentPreviewItem as? NSURL)?.lastPathComponent == "notes.txt" }
        XCTAssertTrue(vc.previewPanel(p, handle: press(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)))); settle(0.3)
        XCTAssertEqual((p.currentPreviewItem as? NSURL)?.lastPathComponent, "photo.jpg", "arrow keys go on")
        vc.quickLook(nil); wait { !p.isVisible }
    }
    func testTreeFollowsAndKeepsItsPlace() {
        let o = vc.tree.outline
        func marked() -> String? { (o.item(atRow: o.selectedRow) as? TreeNode)?.url.path }
        vc.toggleHidden(nil) // the temporary folder is below a hidden one
        wait("marks") { marked() == self.at("Documents").path }
        vc.open(at("Documents/Letters")); wait("follows") { marked() == self.at("Documents/Letters").path }
        o.scroll(.zero); settle(0.2); let y = o.visibleRect.minY
        put("Documents/Letters/new.txt"); wait { self.vc.items.count == 2 }; settle(0.5)
        XCTAssertEqual(o.visibleRect.minY, y, "stays where it was scrolled to"); XCTAssertEqual(marked(), at("Documents/Letters").path)
    }
    func testNetwork() throws {
        var asked: [URL] = []
        vc.mount = { asked.append($0); return .mounted([self.at("Downloads")]) }
        vc.askAddress = { _ in "smb://me:secret@saturn/data" }
        vc.connectToServer(nil); wait { self.vc.folder.path == self.at("Downloads").path }
        XCTAssertEqual(asked.map(\.absoluteString), ["smb://me:secret@saturn/data"])
        XCTAssertEqual(vc.defaults.stringArray(forKey: "servers"), ["smb://me@saturn/data"], "no password is kept")
        Network.save(URL(string: "sftp://me@web.example.com/www")!, vc.defaults); settle(0.3)
        let net = vc.tree.network; vc.tree.outline.expandItem(net); settle(1)
        let saved = try XCTUnwrap(vc.tree.roots.first { $0.title == "data on saturn" }, "a server keeps its icon"); XCTAssertNotNil(saved.icon); XCTAssertTrue(vc.tree.roots.contains { $0.title == "www on web.example.com" })
        let menu = NSMenu(); vc.fillTreeMenu(menu, saved); XCTAssertEqual(menu.items.map(\.title), ["Connect", "Remove from List"])
        vc.tree.outline.scrollRowToVisible(vc.tree.outline.row(forItem: net.children!.last!)); settle(0.2); picture("network")
        vc.mount = { _ in .failed(OperationError("no")) }; vc.typed("\\\\saturn\\data"); wait { self.asked.count == 1 }
        vc.mount = { _ in .cancelled }; vc.connect(URL(string: "smb://x/y")!); settle(); XCTAssertEqual(self.asked.count, 1); XCTAssertNil(vc.note)
        Network.forget(URL(string: "smb://me@saturn/data")!, vc.defaults); XCTAssertFalse(net.children!.contains { $0.title == "data on saturn" })
    }
    func testServersOnThisMac() throws {
        var went: [URL] = []; vc.mount = { went.append($0); return .cancelled }
        Network.save(URL(string: "sftp://me@web.example.com")!, vc.defaults); Network.save(URL(string: "smb://saturn/data")!, vc.defaults)
        vc.open(Files.computer); wait { self.vc.items.contains { $0.name == "data on saturn" } }; settle(); picture("this-mac-servers")
        window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("this-mac-servers-dark"); window.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(vc.page.groups.last?.rows.map { vc.items[$0].name }, ["data on saturn", "web.example.com", "Connect to server…"])
        // One click marks, but there is nothing yet to work with.
        let i = try XCTUnwrap(vc.items.firstIndex { $0.name == "data on saturn" }); vc.table.selectRowIndexes([i], byExtendingSelection: false); XCTAssertTrue(vc.selection.isEmpty); XCTAssertEqual(vc.picked.count, 1)
        let menu = NSMenu(); vc.menuNeedsUpdate(vc.table.menu!); vc.table.menu!.items.forEach { i in vc.table.menu!.removeItem(i); menu.addItem(i) }; XCTAssertEqual(menu.items.map(\.title), ["Connect", "Remove from List"])
        vc.openSelection(nil); wait { went.count == 1 }; XCTAssertEqual(went.first?.absoluteString, "smb://saturn/data"); XCTAssertTrue(vc.isComputer)
        var asks = 0; vc.askAddress = { _ in asks += 1; return nil }; vc.openRow(vc.items.count - 1); XCTAssertEqual(asks, 1)
        XCTAssertEqual(vc.serverMenu().items.filter { !$0.isSeparatorItem }.map(\.title).first, "data on saturn"); XCTAssertEqual(vc.serverMenu().items.last?.title, "Other Server…")
        vc.forgetItem(menu.items[1]); wait { !self.vc.items.contains { $0.name == "data on saturn" } }; XCTAssertFalse(vc.tree.roots.contains { $0.title == "data on saturn" })
        XCTAssertTrue(vc.tree.roots.contains { $0.title == "Connect to server…" }, "always in view")
        let form = AddressForm(["sftp://nas"]); XCTAssertEqual(form.kind.selectedSegment, 1); form.box.stringValue = "nas:/music"; XCTAssertEqual(form.address, "sftp://nas/music")
    }
    func testLookIntoAZip() throws {
        put("Documents/pack/Letters/deep/a.txt", "inside"); put("Documents/pack/Größe.txt", "umlaut"); put("Documents/pack/photo.jpg", String(repeating: "p", count: 300_000)); put("Documents/pack/inner/x.txt", "nested")
        XCTAssertNil(Operations.zip([at("Documents/pack/inner")], in: at("Documents/pack")).error); XCTAssertNil(Operations.zip([at("Documents/pack")], in: at("Documents")).error)
        vc.toggleHidden(nil) // the temporary folder is below a hidden one
        vc.refresh(nil); wait { self.vc.items.contains { $0.name == "pack.zip" } }; select("pack.zip"); vc.openSelection(nil); wait { self.vc.items.map(\.name) == ["pack"] }
        XCTAssertTrue(vc.isZip); XCTAssertEqual(vc.pathBar.crumbs.last?.title, "pack.zip"); vc.openRow(0); wait { self.vc.items.count == 5 }; settle()
        XCTAssertEqual(vc.items.map(\.name), ["inner", "Letters", "Größe.txt", "inner.zip", "photo.jpg"]); select("Größe.txt"); settle(); picture("zip")
        window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("zip-dark"); window.appearance = NSAppearance(named: .aqua)
        XCTAssertTrue(vc.status.stringValue.contains("read only"), vc.status.stringValue); XCTAssertEqual(vc.selection.first?.size, 6)
        // Nothing in there can be changed.
        XCTAssertFalse(vc.canWrite); XCTAssertFalse(vc.canPaste); vc.deleteItems(nil); vc.renameItem(nil); vc.cut(nil); vc.newFolder(nil); settle(0.2); XCTAssertEqual(asked, []); XCTAssertNil(ExplorerViewController.cut)
        XCTAssertEqual(vc.dropOperation(FakeDrag([at("Downloads/a.txt")], .every), to: vc.folder), []); XCTAssertEqual(vc.dropOperation(FakeDrag([vc.items[2].url], .every), to: at("Downloads")), .copy)
        // Viewed and previewed from a copy that says it cannot be changed.
        vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; let f = try XCTUnwrap(FileWindow.all.first); XCTAssertEqual(f.text.string, "umlaut"); XCTAssertFalse(f.canEdit); XCTAssertFalse(FileManager.default.isWritableFile(atPath: f.url.path)); f.window.close()
        // Copied out through the clipboard, a folder and a file.
        select("Letters", "photo.jpg"); vc.copy(nil); let zip = vc.folder; vc.open(at("Downloads")); wait { self.vc.items.count == 1 }; XCTAssertTrue(vc.canPaste); vc.paste(nil); wait { self.text("Downloads/Letters/deep/a.txt") == "inside" && self.vc.items.count == 3 }
        XCTAssertEqual(try Data(contentsOf: at("Downloads/photo.jpg")).count, 300_000); XCTAssertTrue(FileManager.default.isWritableFile(atPath: at("Downloads/photo.jpg").path))
        // Search goes through all folders.
        vc.open(zip); wait { self.vc.items.count == 5 }; vc.filter.stringValue = "a.txt"; vc.filterChanged(nil); wait { self.vc.items.map(\.name) == ["a.txt"] && !self.vc.searching }; vc.clearSearch(); vc.arrange()
        // A zip in the zip, and the way back.
        select("inner.zip"); vc.openSelection(nil); wait { self.vc.items.map(\.name) == ["inner"] && self.vc.tabTitle.hasSuffix("pack.zip/pack/inner.zip") }; XCTAssertEqual(vc.pathBar.crumbs.map(\.title), ["inner.zip"]); XCTAssertEqual(Zip.lasting(vc.folder).path, at("Documents").path)
        vc.goUp(nil); wait { self.vc.selection.first?.name == "inner.zip" }; XCTAssertEqual(vc.folder.path, zip.path)
        // The tree still marks the folder that the zip is in, and a click there leads out.
        wait("tree") { (self.vc.tree.outline.item(atRow: self.vc.tree.outline.selectedRow) as? TreeNode)?.url.path == self.at("Documents").path }; XCTAssertFalse(vc.tree.isOpen(at("Documents")))
        vc.goUp(nil); vc.goUp(nil); wait { self.vc.selection.first?.name == "pack.zip" }; XCTAssertFalse(vc.isZip); vc.typed(zip.path + "/photo.jpg"); wait { self.vc.selection.first?.name == "photo.jpg" }
        // All of it, beside the zip.
        vc.unzipItems(nil); wait { self.vc.folder.path == self.at("Documents/pack (2)").path || self.vc.folder.lastPathComponent.hasPrefix("pack") && !self.vc.isZip }; XCTAssertEqual(text("Documents/\(vc.folder.lastPathComponent)/pack/Letters/deep/a.txt"), "inside")
        put("Documents/not.zip", "just text"); vc.open(at("Documents/not.zip")); settle(); XCTAssertTrue(vc.items.isEmpty)
        XCTAssertEqual(SavedWindow(tabs: [zip.path], current: 0, frame: "").folders.urls.map(\.path), [zip.path])
    }
    func testDeleteWithoutTrash() {
        vc.moveToTrash = { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError) }
        select("notes.txt"); answers = [0, 1]; vc.deleteItems(nil); wait { self.asked.count == 2 }; settle()
        XCTAssertTrue(Operations.exists(at("Documents/notes.txt")), "not without a yes")
        select("notes.txt"); answers = [0, 0]; vc.deleteItems(nil); wait { !Operations.exists(self.at("Documents/notes.txt")) }
    }
    func testDiskImageIsShownAndEjected() throws {
        guard ProcessInfo.processInfo.environment["PICTURES"] != nil else { throw XCTSkip("mounts a disk image") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["create", "-quiet", "-size", "10m", "-fs", "HFS+", "-volname", "ExplorerTest", "-attach", at("disk.dmg").path]
        try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
        wait("shown") { self.vc.tree.places.contains { $0.title == "ExplorerTest" && $0.canEject } }
        XCTAssertFalse(vc.tree.places.first { $0.url.path == "/" }!.canEject)
        let v = vc.tree.places.first { $0.title == "ExplorerTest" }!.url
        vc.open(v); settle(); XCTAssertEqual(vc.ejectable, v); picture("disk")
        let t = Date(); vc.ejectDisk(nil); while vc.note != nil, Date().timeIntervalSince(t) < 40 { settle(0.5) }; print("EJECTING", Date().timeIntervalSince(t)); wait("ejected") { !self.vc.tree.places.contains { $0.title == "ExplorerTest" } }
        XCTAssertFalse(Files.isFolder(v)); XCTAssertEqual(asked, []); XCTAssertNotEqual(vc.folder.path, v.path)
    }
    /// Needs a file server: SMB_TEST=smb://name:password@localhost/share
    func testRealServer() throws {
        guard let s = ProcessInfo.processInfo.environment["SMB_TEST"] else { throw XCTSkip("no file server given") }
        vc.mount = { Network.mount($0, open: [kNAUIOptionKey: kNAUIOptionNoUI, kNetFSAllowLoopbackKey: true]) }
        vc.askAddress = { _ in s }
        vc.connectToServer(nil); wait("connect") { self.vc.note == nil }
        XCTAssertEqual(asked, []); XCTAssertTrue(vc.folder.path.hasPrefix("/Volumes/"), vc.folder.path); let share = vc.folder
        print("SERVERS", vc.defaults.stringArray(forKey: "servers") ?? []); XCTAssertEqual(vc.ejectable, share)
        wait("list") { self.vc.items.contains { $0.name == "hello.txt" } }; picture("share-open")
        vc.transfer([at("Documents/notes.txt"), at("Documents/Letters")], to: share, move: false); wait("copy") { self.vc.items.contains { $0.name == "Letters" } }
        // Replacing on a share, and stopping a copy to it.
        put("Documents/notes.txt", "newer"); answers = [1]; vc.transfer([at("Documents/notes.txt")], to: share, move: false); wait("replace") { (try? String(contentsOf: Files.child(share, "notes.txt"))) == "newer" }
        XCTAssertNil(try FileManager.default.contentsOfDirectory(atPath: share.path).first { $0.contains("(replaced)") || $0.contains("(copying)") }); answers = []; asked = []
        try Data(count: 60_000_000).write(to: at("big")); let j = TransferJob(); var steps = 0; j.onProgress = { [unowned j] in steps += 1; if steps == 3 { j.cancel() } }
        XCTAssertThrowsError(try Copier.copy(at("big"), to: Files.child(share, "big"), job: j)); print("REAL share copy stopped at", j.state.done, "after", steps, "steps"); XCTAssertFalse(Operations.exists(Files.child(share, "big")))
        select("notes.txt"); answers = [0, 0]; vc.deleteItems(nil); wait("delete") { !self.vc.busy && !self.vc.items.contains { $0.name == "notes.txt" } }
        print("DELETE ASKED", asked); asked = []
        vc.connectToServer(nil); wait { self.vc.note == nil }; XCTAssertEqual(asked, [], "again"); XCTAssertEqual(vc.folder, share)
        let t = Date(); vc.ejectDisk(nil); while vc.note != nil, Date().timeIntervalSince(t) < 40 { settle(0.2) }; print("EJECTING share", Date().timeIntervalSince(t)); wait("eject") { self.vc.note == nil && !Files.isFolder(share) }; XCTAssertEqual(asked, [])
        ServerFinder.shared.start(); settle(4); print("FOUND", ServerFinder.shared.servers.map(\.name))
        if let me = ServerFinder.shared.servers.first { var u: URL?; ServerFinder.shared.address(of: me) { u = $0 }; settle(3); print("ADDRESS", u as Any) }
    }
    func testGoingAround() {
        openFolder("Documents/Letters"); XCTAssertEqual(vc.items.map(\.name), ["a.txt"])
        vc.goUp(nil); wait { self.vc.selection.map(\.name) == ["Letters"] }
        vc.goBack(nil); wait { self.vc.items.map(\.name) == ["a.txt"] }
        vc.pathBar.crumbs.first { $0.title == "Documents" }?.performClick(nil); wait { self.vc.items.count == 6 }
        vc.typed("../Downloads"); wait { self.vc.folder.path == self.at("Downloads").path && self.vc.items.count == 1 }
        vc.typed("/nope"); XCTAssertEqual(asked.count, 1); XCTAssertEqual(vc.folder.path, at("Downloads").path)
    }
    func testCopyPasteThroughTheMacClipboard() {
        select("notes.txt"); vc.copy(nil)
        XCTAssertEqual(DragTypes.files(.general).map(\.path), [at("Documents/notes.txt").path], "Finder sees the file")
        openFolder("Downloads"); vc.paste(nil); wait { self.vc.items.count == 2 }; XCTAssertEqual(text("Downloads/notes.txt"), "x")
        // As Finder does it: files put on the clipboard by another app.
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([at("Documents/Taxes") as NSURL])
        vc.paste(nil); wait { self.vc.items.count == 3 }; XCTAssertNotNil(text("Documents/Taxes/2025.pdf"))
    }
    func testCutPasteAndUndo() {
        openFolder("Downloads"); select("a.txt"); vc.cut(nil); openFolder("Documents/Letters")
        answers = [1]; vc.paste(nil); wait { self.text("Documents/Letters/a.txt") == "BBB" }
        settle(); XCTAssertEqual(asked.count, 1); XCTAssertFalse(Operations.exists(at("Downloads/a.txt"))); XCTAssertFalse(vc.canPaste)
        vc.undo(nil); wait { self.text("Downloads/a.txt") == "BBB" }
    }
    func testRenameInTheList() {
        select("notes.txt"); vc.renameItem(nil)
        let editor = window.firstResponder as? NSTextView
        XCTAssertEqual(editor?.selectedRange(), NSRange(location: 0, length: 5)); picture("rename")
        editor?.insertText("plan", replacementRange: editor!.selectedRange()); editor?.insertNewline(nil)
        wait { self.vc.selection.map(\.name) == ["plan.txt"] }; XCTAssertTrue(Operations.exists(at("Documents/plan.txt")))
        vc.renameItem(nil); (window.firstResponder as? NSTextView)?.insertText("zzz", replacementRange: NSRange(location: 0, length: 4))
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:))); settle()
        XCTAssertTrue(Operations.exists(at("Documents/plan.txt"))); XCTAssertNil(vc.renaming); XCTAssertTrue(window.firstResponder === vc.table)
    }
    func testNewFolderAndDelete() {
        vc.newFolder(nil); wait { self.vc.renaming != nil }
        let e = window.firstResponder as? NSTextView; e?.insertText("Neu", replacementRange: e!.selectedRange()); e?.insertNewline(nil)
        wait { self.vc.selection.map(\.name) == ["Neu"] }
        answers = [1]; vc.deleteItems(nil); settle(); XCTAssertTrue(Operations.exists(at("Documents/Neu")))
        answers = [0]; vc.deleteItems(nil); wait { !Operations.exists(self.at("Documents/Neu")) }
    }
    func testIconView() throws {
        vc.largeIcons(nil); settle()
        XCTAssertTrue(window.firstResponder === vc.icons)
        let i = try XCTUnwrap(vc.items.firstIndex { $0.name == "notes.txt" })
        vc.icons.selectionIndexPaths = [IndexPath(item: i, section: 0)]; vc.iconsPicked()
        XCTAssertEqual(vc.selection.map(\.name), ["notes.txt"])
        vc.invertSelection(nil); XCTAssertEqual(vc.icons.selectionIndexPaths.count, 5)
        select("notes.txt"); vc.renameItem(nil)
        let e = try XCTUnwrap(window.firstResponder as? NSTextView)
        e.insertText("plan", replacementRange: e.selectedRange()); e.insertNewline(nil)
        wait { self.vc.selection.map(\.name) == ["plan.txt"] }; XCTAssertTrue(Operations.exists(at("Documents/plan.txt")))
        XCTAssertTrue(vc.collectionView(vc.icons, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0)) is NSURL)
    }
    func testSearchFindsSubfoldersAndWorksOnThem() {
        vc.open(dir); wait { self.vc.items.count == 2 }
        vc.filter.stringValue = "a.t"; vc.filterChanged(nil)
        wait { !self.vc.searching }; XCTAssertEqual(vc.items.map(\.name), ["a.txt", "a.txt"]); picture("search")
        let i = vc.items.firstIndex { $0.url.path == self.at("Downloads/a.txt").path }!
        vc.table.selectRowIndexes([i], byExtendingSelection: false)
        XCTAssertEqual(vc.text(of: vc.items[i], in: "where"), "Downloads")
        answers = [0]; vc.deleteItems(nil); wait { !self.vc.busy && self.vc.items.count == 1 }
        XCTAssertFalse(Operations.exists(at("Downloads/a.txt"))); XCTAssertEqual(text("Documents/Letters/a.txt"), "AAA")
    }
    func testRibbonCommands() {
        select("notes.txt"); vc.copy(nil); vc.pasteShortcut(nil); wait { self.vc.items.contains { $0.name == "notes - Shortcut.txt" } }
        openFolder("Downloads"); openFolder("Documents"); select("photo.jpg")
        let m = vc.folderMenu(#selector(ExplorerViewController.moveToFolder(_:)))
        let d = m.items.first { $0.title == "Downloads" }!; vc.moveToFolder(d); wait { Operations.exists(self.at("Downloads/photo.jpg")) }
        settle(); let by = NSMenuItem(); by.representedObject = false; vc.sortBy(by); XCTAssertEqual(vc.items.first?.name, "Taxes")
        vc.togglePreview(nil); vc.toggleTree(nil); vc.fitColumns(nil); settle(0.2); XCTAssertTrue(vc.tree.scroll.isHidden)
    }
    func testFilterHiddenAndOutsideChanges() {
        vc.filter.stringValue = "rep"; vc.filterChanged(nil); XCTAssertEqual(vc.items.count, 2)
        vc.filter.stringValue = ""; vc.filterChanged(nil); vc.toggleHidden(nil); XCTAssertEqual(vc.items.count, 7)
        put("Documents/from another app.txt"); wait("watching") { self.vc.items.count == 8 }
    }
    func testDragging() throws {
        let row = try XCTUnwrap(vc.items.firstIndex { $0.name == "notes.txt" })
        let out = try XCTUnwrap(vc.tableView(vc.table, pasteboardWriterForRow: row) as? NSURL)
        XCTAssertTrue(out.isFileURL && out.path == at("Documents/notes.txt").path, "other apps get the file itself")
        XCTAssertTrue(out.writableTypes(for: .general).contains(.fileURL))
        let file = at("Documents/notes.txt"), any: NSDragOperation = [.copy, .move, .generic]
        XCTAssertEqual(vc.dropOperation(FakeDrag([file], any), to: at("Downloads")), .move)
        XCTAssertEqual(vc.dropOperation(FakeDrag([file], .copy), to: at("Downloads")), .copy, "Option")
        XCTAssertEqual(vc.dropOperation(FakeDrag([file], any), to: at("Documents")), [], "already there")
        XCTAssertEqual(vc.dropOperation(FakeDrag([at("Documents")], any), to: at("Documents/Letters")), [], "into itself")
        XCTAssertTrue(vc.performDrop(FakeDrag([file], any), to: at("Downloads"))); wait { Operations.exists(self.at("Downloads/notes.txt")) }
        XCTAssertFalse(Operations.exists(file)); settle()
        XCTAssertTrue(vc.performDrop(FakeDrag([at("Downloads/a.txt")], .copy), to: at("Documents"))); wait { self.vc.items.contains { $0.name == "a.txt" } }
        XCTAssertEqual(text("Downloads/a.txt"), "BBB")
    }
    func testMenus() throws {
        select("notes.txt")
        let menu = try XCTUnwrap(vc.table.menu); vc.menuNeedsUpdate(menu)
        let with = try XCTUnwrap(menu.item(withTitle: "Open With")?.submenu); vc.menuNeedsUpdate(with)
        print("OPEN WITH", with.items.map(\.title)); XCTAssertTrue(with.items.contains { $0.title.contains("TextEdit") }); XCTAssertEqual(with.items.last?.title, "Other…")
        vc.table.deselectAll(nil); vc.menuNeedsUpdate(menu); XCTAssertNotNil(menu.item(withTitle: "New Folder"))
        for m in AppDelegate.menu().items.compactMap(\.submenu) where ["File", "Edit", "View", "Go"].contains(m.title) {
            for i in m.items { if let a = i.action, !["New Window", "New Tab", "Close Tab", "Close Window"].contains(i.title) { XCTAssertNotNil(vc.table.tryToFind(a), i.title) } }
        }
    }
    func testCopyWindow() throws {
        let t = Transfers.shared, was = t.patience; t.patience = 0; defer { t.patience = was }
        let gate = DispatchSemaphore(value: 0), j = TransferJob("Copying “Holiday videos” to “Backup”", verb: "Copying", count: 3); var done = 0
        t.start(j, [], { j in j.setTotal(4_000_000_000); j.begin(2, "beach.mov"); for _ in 0..<12 { j.finish(110_000_000); usleep(200_000) }; gate.wait(); return Operations.Outcome() }, done: { _ in done += 1 })
        wait("window") { t.window?.isVisible == true && t.rows.first?.bar.part != nil }
        // Everything else goes on meanwhile, in the same tab too.
        XCTAssertTrue(vc.canWrite); vc.transfer([at("Documents/notes.txt")], to: at("Downloads"), move: false); wait { self.text("Downloads/notes.txt") == "x" }; wait { t.rows.count == 1 }
        settle(2.6); let row = try XCTUnwrap(t.rows.first); print("REAL copy window:", row.percent.stringValue, row.speed.stringValue, "|", row.name.stringValue, "|", vc.status.stringValue)
        XCTAssertTrue(row.percent.stringValue.hasSuffix("% complete")); XCTAssertEqual(row.bar.part ?? 0, 0.33, accuracy: 0.01); XCTAssertTrue(row.speed.stringValue.contains("/s")); XCTAssertTrue(row.speed.stringValue.contains("left")); XCTAssertTrue(vc.status.stringValue.contains("Copying… "))
        let old = window; window = t.window; window.appearance = NSAppearance(named: .aqua); picture("copy-window"); window = old
        row.cancel.performClick(nil); XCTAssertTrue(j.isCancelled); XCTAssertEqual(row.percent.stringValue, "Cancelling…"); gate.signal()
        wait { done == 1 && !t.isActive }; XCTAssertNil(t.window); XCTAssertFalse(vc.status.stringValue.contains("Copying"))
        var all = false; t.cancelAll { all = true }; XCTAssertTrue(all)
    }
    func testTwoFolders() throws {
        vc.togglePair(nil); let two = try XCTUnwrap(vc.second); wait { two.items.count == 6 }
        XCTAssertTrue(vc.active === two); XCTAssertTrue(window.firstResponder === two.table); XCTAssertTrue(two.tree === vc.tree); XCTAssertTrue(two.ribbon === vc.ribbon)
        two.open(at("Downloads")); wait { two.items.count == 1 }; settle(); XCTAssertEqual(window.title, "Downloads — Simple Explorer"); XCTAssertEqual(vc.tabTitle, "Documents  |  Downloads")
        func right(_ v: NSView) -> CGFloat { v.convert(v.bounds, to: nil).maxX }
        func sides() { XCTAssertEqual(right(two.view), window.contentView!.frame.width, accuracy: 1); XCTAssertEqual(right(two.table.enclosingScrollView!), right(two.view), accuracy: 1); XCTAssertGreaterThan(vc.table.enclosingScrollView!.frame.width, window.frame.width < 800 ? 150 : 200); for v in [vc!, two] { let c = v.pathBar.crumbs.last!; XCTAssertEqual(c.title, v.folder.lastPathComponent); XCTAssertGreaterThanOrEqual(v.pathBar.frame.width, window.frame.width < 800 ? 78 : 105) } }
        XCTAssertEqual(vc.table.enclosingScrollView!.frame.width, two.view.frame.width, accuracy: 4); sides()
        for w in [1400.0, 720, 1020] { window.setContentSize(NSSize(width: w, height: 600)); settle(0.2); sides() }
        // The ribbon acts on the side with the keyboard.
        let new = try XCTUnwrap(vc.ribbon.find("New folder")), copy = try XCTUnwrap(vc.ribbon.find("Copy")); XCTAssertFalse(copy.isEnabled)
        new.performClick(nil); wait { two.renaming != nil }; XCTAssertTrue(Operations.exists(at("Downloads/New folder"))); window.makeFirstResponder(two.table); settle(0.2)
        two.otherSide(nil); XCTAssertTrue(vc.active === vc); XCTAssertEqual(window.title, "Documents — Simple Explorer"); select("notes.txt"); XCTAssertTrue(copy.isEnabled); copy.performClick(nil); XCTAssertEqual(DragTypes.files(.general).map(\.lastPathComponent), ["notes.txt"])
        for (n, look) in [("two-folders", NSAppearance.Name.aqua), ("two-folders-dark", .darkAqua)] { window.appearance = NSAppearance(named: look); settle(0.3); picture(n) }
        // The tree leads the active side and does not change which one that is.
        two.focusList(); window.makeFirstResponder(vc.tree.outline); XCTAssertTrue(vc.active === two); vc.tree.onOpen(at("Documents/Letters")); wait { two.folder.path == self.at("Documents/Letters").path && two.items.count == 1 }; XCTAssertEqual(vc.folder.path, at("Documents").path)
        XCTAssertTrue(vc.performDrop(FakeDrag([at("Documents/notes.txt")], .copy), to: two.folder)); wait("both sides follow") { two.items.count == 2 }
        vc.toggleHidden(nil); XCTAssertEqual(vc.items.count, 7); XCTAssertTrue(two.showHidden)
        XCTAssertEqual(vc.otherFolder?.path, at("Documents/Letters").path)
        weak var gone: ExplorerViewController? = two; two.togglePair(nil); XCTAssertNil(vc.second); XCTAssertTrue(vc.active === vc); XCTAssertTrue(window.firstResponder === vc.table); XCTAssertEqual(vc.tabTitle, at("Documents").path); _ = gone
        settle(); XCTAssertEqual(vc.tree.scroll.superview?.superview?.frame.width ?? 0, window.contentView!.frame.width, accuracy: 1); picture("one-folder-again")
        // Kept for a tab that was not opened yet.
        let later = ExplorerViewController(folder: at("Documents"), defaults: vc.defaults); later.otherFolder = at("Downloads"); XCTAssertEqual(later.otherFolder?.path, at("Downloads").path); XCTAssertFalse(later.isViewLoaded)
        window.contentViewController = later; settle(); XCTAssertEqual(later.second?.folder.path, at("Downloads").path); XCTAssertTrue(later.active === later); window.contentViewController = vc
    }
    func testRenameSeveral() throws {
        select("report 2.docx", "report 10.docx"); let s = vc.renameSheet(vc.selection); _ = s.view
        XCTAssertEqual(s.names, ["report 2 01.docx", "report 2 02.docx"]); s.name.stringValue = "Plan"; s.changed(nil); XCTAssertEqual(s.names, ["Plan 01.docx", "Plan 02.docx"]); XCTAssertTrue(s.ok.isEnabled)
        s.mode.selectedSegment = 1; s.find.stringValue = "report"; s.with.stringValue = ""; s.changed(nil); XCTAssertEqual(s.names, [" 2.docx", " 10.docx"])
        s.with.stringValue = "x/"; s.changed(nil); XCTAssertFalse(s.ok.isEnabled); s.mode.selectedSegment = 0; s.changed(nil)
        vc.renameItem(nil); settle(0.8); let sheet = try XCTUnwrap(window.attachedSheet), old = window; window = sheet; window.appearance = NSAppearance(named: .aqua); picture("rename-several"); window = old
        let shown = try XCTUnwrap(vc.presentedViewControllers?.first as? RenameSheet); shown.name.stringValue = "Plan"; shown.go(nil)
        wait { self.text("Documents/Plan 02.docx") == "x" }; wait { self.vc.selection.map(\.name) == ["Plan 01.docx", "Plan 02.docx"] }; wait { self.window.attachedSheet == nil }
        vc.undo(nil); wait { Operations.exists(self.at("Documents/report 10.docx")) && Operations.exists(self.at("Documents/report 2.docx")) }; XCTAssertFalse(Operations.exists(at("Documents/Plan 01.docx")))
    }
    func testSearchWithFilters() {
        vc.open(dir); wait { self.vc.items.count == 2 }
        func pick(_ title: String) { let m = vc.narrow.menu(vc, #selector(ExplorerViewController.narrowPicked(_:))); vc.narrowPicked(m.items.first { $0.title == title }!) }
        pick("Documents"); wait { !self.vc.searching }; XCTAssertEqual(Set(vc.items.map(\.name)), ["2025.pdf", "report 2.docx", "report 10.docx", "notes.txt", "a.txt"]); XCTAssertTrue(vc.narrowButton.isLit); picture("search-filter")
        vc.filter.stringValue = "rep"; vc.filterChanged(nil); wait { !self.vc.searching }; XCTAssertEqual(vc.items.count, 2)
        pick("Clear Filters"); vc.filter.stringValue = ""; vc.filterChanged(nil); XCTAssertEqual(vc.items.count, 2); XCTAssertFalse(vc.narrowButton.isLit)
        pick("Pictures"); wait { !self.vc.searching }; XCTAssertEqual(vc.items.map(\.name), ["photo.jpg"]); vc.open(at("Documents")); wait { self.vc.items.count == 6 }; XCTAssertFalse(vc.narrow.isOn)
    }
    func testPropertiesOfSeveral() {
        select("Letters", "photo.jpg", "notes.txt"); var sum = Sizes.Sum(); for i in vc.selection { sum = sum + Sizes.of(i.url.path) }
        let f = Dictionary(uniqueKeysWithValues: ExplorerViewController.facts(vc.selection, sum)); print("REAL properties:", f)
        XCTAssertEqual(f["Contains"], "3 files, 1 folder"); XCTAssertEqual(f["Type"], "Several types"); XCTAssertEqual(f["Location"], at("Documents").path); XCTAssertTrue(f["Size"]!.contains(840_004.formatted())); XCTAssertNil(f["Created"])
        let one = Dictionary(uniqueKeysWithValues: ExplorerViewController.facts([vc.items[0]], nil)); XCTAssertEqual(one["Size"], "calculating…"); XCTAssertNotNil(one["Modified"])
    }
    func testFolderSizes() throws {
        put("Documents/Taxes/big.bin", String(repeating: "b", count: 3_000_000)); var shown: URL?
        let f = FolderSizes.show(at("Documents")) { shown = $0 }; wait { !f.isCounting }
        XCTAssertEqual(f.rows.prefix(2).map(\.name), ["Taxes", "photo.jpg"]); XCTAssertEqual(f.rows.count, 7, "hidden ones take space too"); XCTAssertEqual(f.total.files, 8); XCTAssertGreaterThan(f.total.disk, 3_800_000)
        let old = window; window = f.window; window.appearance = NSAppearance(named: .aqua); settle(0.3); picture("folder-sizes"); window = old
        f.table.selectRowIndexes([1], byExtendingSelection: false); f.showRow(nil); XCTAssertEqual(shown?.path, at("Documents/photo.jpg").path)
        f.table.selectRowIndexes([0], byExtendingSelection: false); f.openRow(nil); wait { !f.isCounting }; XCTAssertEqual(f.rows.map(\.name), ["big.bin", "2025.pdf"])
        f.goUp(nil); wait { !f.isCounting }; XCTAssertEqual(f.table.selectedRow, 0); f.window.close(); wait { FolderSizes.all.isEmpty }
        // The start disk is counted once, without other disks.
        XCTAssertTrue(FolderSizes.skipped(URL(fileURLWithPath: "/")).contains("/System/Volumes")); XCTAssertTrue(FolderSizes.skipped(at("Documents")).isEmpty)
    }
    func testMapAndLargestFiles() throws {
        for (n, s) in [("Pictures/one.jpg", 900_000), ("Pictures/two.png", 500_000), ("Movies/film.mov", 2_500_000), ("Movies/clip.mp4", 700_000), ("Music/song.mp3", 800_000), ("old.zip", 1_500_000), ("Work/report.pdf", 600_000), ("Work/tool.dylib", 400_000), ("disk.img2", 300_000)] { put("space/" + n, String(repeating: "z", count: s)) }
        let f = FolderSizes.show(at("space")) { _ in }; wait { !f.isCounting }; XCTAssertEqual(f.map.tiles.filter { $0.depth == 0 }.count, 6); XCTAssertEqual(f.map.tiles.first { $0.file == "film.mov" }?.kind, .films)
        let old = window; window = f.window
        for (look, n) in [(NSAppearance.Name.aqua, "map-light"), (.darkAqua, "map-dark")] { window.appearance = NSAppearance(named: look); settle(0.3); picture(n) }
        f.mode.selectedSegment = 1; f.modeChanged(nil); XCTAssertEqual(f.rows.map(\.name).prefix(2), ["film.mov", "old.zip"]); settle(0.2); picture("largest-files"); XCTAssertLessThanOrEqual(f.table.frame.width, f.table.enclosingScrollView!.contentSize.width + 1); window = old
        let area = try XCTUnwrap(f.map.tiles.firstIndex { $0.file == "film.mov" }), r = f.map.tiles[area].rect; XCTAssertEqual(f.map.tile(at: NSPoint(x: r.midX, y: r.midY)), area)
        f.map.onPick(f.map.tiles[area]); XCTAssertEqual(f.table.selectedRow, 0)
        // Going in and back reads nothing again.
        f.mode.selectedSegment = 0; f.modeChanged(nil); f.map.onPick(f.map.tiles[area]); XCTAssertEqual(f.rows[f.table.selectedRow].name, "Movies"); f.openRow(nil); XCTAssertFalse(f.isCounting); XCTAssertEqual(f.rows.map(\.name), ["film.mov", "clip.mp4"])
        f.ask = { _, _, _ in true }; f.table.selectRowIndexes([1], byExtendingSelection: false); f.deleteRow(nil); wait { f.rows.count == 1 }; XCTAssertFalse(Operations.exists(at("space/Movies/clip.mp4"))); f.goUp(nil); XCTAssertFalse(f.isCounting); XCTAssertEqual(f.total.files, 8); f.window.close()
    }
    func testViewerAndEditor() throws {
        var said: [String] = [], reply = [Int](); let ask = FileWindow.ask; FileWindow.ask = { t, _, _ in said.append(t); return reply.isEmpty ? 0 : reply.removeFirst() }; defer { FileWindow.ask = ask }
        put("Documents/notes.txt", (1...60).map { "Line \($0): some words, and a number \($0 * 7)" }.joined(separator: "\n")); let old = window!
        select("notes.txt"); vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; let w = try XCTUnwrap(FileWindow.all.first); XCTAssertEqual(w.mode, .text); XCTAssertFalse(w.text.isEditable); window = w.window; window.appearance = NSAppearance(named: .aqua); settle(0.3); picture("viewer")
        w.show(.bytes); settle(0.2); picture("hex"); XCTAssertTrue(w.pages.page()[0].text.contains("4c 69 6e 65"), w.pages.page()[0].text); w.show(.text)
        w.startEditing(nil); XCTAssertTrue(w.text.isEditable); w.text.insertText("Hello\n", replacementRange: NSRange(location: 0, length: 0)); settle(0.4); XCTAssertTrue(w.status.stringValue.hasPrefix("Line 2 of 61"), w.status.stringValue); picture("editor"); window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("editor-dark"); window = old
        reply = [1]; w.window.performClose(nil); XCTAssertEqual(FileWindow.all.count, 1, "stayed"); w.saveFile(nil); XCTAssertTrue(text("Documents/notes.txt")?.hasPrefix("Hello\nLine 1") == true); XCTAssertFalse(w.isChanged)
        // Another app was faster.
        settle(1.1); put("Documents/notes.txt", "other"); w.text.insertText("x", replacementRange: NSRange(location: 0, length: 0)); reply = [0]; XCTAssertFalse(w.store()); XCTAssertEqual(text("Documents/notes.txt"), "other")
        reply = [2]; w.window.performClose(nil); wait { FileWindow.all.isEmpty }; XCTAssertEqual(text("Documents/notes.txt"), "other")
        // Bytes are not edited, and pictures are shown.
        try Data([1, 0, 255] + (0..<5000).map { UInt8(truncatingIfNeeded: $0) }).write(to: at("Documents/data.bin")); vc.refresh(nil); wait { self.vc.items.contains { $0.name == "data.bin" } }; said = []; reply = [0]; select("data.bin"); vc.editFile(nil); wait { !FileWindow.all.isEmpty && said.count == 1 }; XCTAssertEqual(said.count, 1); XCTAssertEqual(FileWindow.all.first?.mode, .bytes); FileWindow.all.first?.window.close(); wait { FileWindow.all.isEmpty }
        select("photo.jpg"); vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; XCTAssertEqual(FileWindow.all.first?.mode, .preview); FileWindow.all.first?.window.close(); wait { FileWindow.all.isEmpty }
        // A pipe has no contents and must not stop the app.
        mkfifo(at("Documents/pipe").path, 0o600); vc.refresh(nil); wait { self.vc.items.contains { $0.name == "pipe" } }; said = []; select("pipe"); vc.viewFile(nil); wait { said.count == 1 }; XCTAssertTrue(FileWindow.all.isEmpty)
        // A large one opens at once.
        let log = String(repeating: "2026-01-01 12:00:00 something happened on the server\n", count: 400_000); try log.write(to: at("Documents/server.log"), atomically: true, encoding: .utf8); vc.refresh(nil); wait { self.vc.items.contains { $0.name == "server.log" } }
        select("server.log"); let t = Date(); vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; let l = try XCTUnwrap(FileWindow.all.first); print("REAL 21 MB log opened in", Date().timeIntervalSince(t)); XCTAssertFalse(l.pages.isHidden); l.pages.go(to: Int.max / 2); XCTAssertGreaterThan(l.pages.top, 20_000_000); window = l.window; settle(0.2); picture("large-log"); window = old; l.window.close(); wait { FileWindow.all.isEmpty }
    }
    func testFunctionKeys() throws {
        let d = UserDefaults(suiteName: "explorer-keys")!; d.removePersistentDomain(forName: "explorer-keys"); FKeys.defaults = d; defer { FKeys.defaults = .standard }
        func press(_ code: UInt16) { _ = vc.key(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!) }
        press(98); wait("F7") { self.vc.renaming != nil }; window.makeFirstResponder(vc.table); settle(0.3)
        FKeySettings.shared.show(); let w = try XCTUnwrap(FKeySettings.shared.window), old = window!; XCTAssertEqual(FKeySettings.shared.choices[2].titleOfSelectedItem, "View"); window = w; settle(0.2); picture("function-keys"); window = old
        let p = FKeySettings.shared.choices[4]; p.selectItem(withTitle: "Copy to other side"); FKeySettings.shared.choose(p); XCTAssertEqual(FKeys.actions[4], .copyOver); w.close()
        FKeys.showsBar = true; vc.togglePair(nil); vc.second?.open(at("Downloads")); wait { self.vc.second?.items.count == 1 }; vc.focusList(); select("report 2.docx"); settle(0.3); picture("key-bar"); press(96); wait("F5 copies") { self.vc.second?.items.count == 2 }
        FKeys.actions = FKeys.commander; answers = [0]; select("report 10.docx"); press(97); wait("F6 moves") { self.vc.second?.items.count == 3 && self.vc.items.contains { $0.name == "report 10.docx" } == false }
        let menu = AppDelegate.menu(); FKeys.apply(to: menu); let all = menu.items.flatMap { $0.submenu?.items ?? [] }; XCTAssertEqual(all.first { $0.title == "Edit" }?.keyEquivalent, FKeys.character(3)); XCTAssertEqual(all.first { $0.title == "Other Side" }?.keyEquivalent, ""); XCTAssertEqual(all.first { $0.title == "Refresh" }?.keyEquivalent, "r"); XCTAssertEqual(all.first { $0.title == "Ribbon" }?.keyEquivalentModifierMask, .control)
        FKeys.showsBar = false
    }
    func testCompareSides() {
        put("Downloads/notes.txt", "different"); put("Downloads/report 2.docx"); vc.togglePair(nil); vc.second?.open(at("Downloads")); wait { self.vc.second?.items.count == 3 }; vc.focusList(); vc.refresh(nil); settle(0.5)
        vc.compareSides(nil); XCTAssertTrue(vc.selection.map(\.name).contains("photo.jpg")); XCTAssertFalse(vc.selection.map(\.name).contains("report 2.docx")); XCTAssertTrue(vc.second!.selection.map(\.name).contains("a.txt")); XCTAssertEqual(asked, [])
        func f(_ n: String, _ s: Int64, _ t: Double) -> FileItem { FileItem(url: at(n), name: n, isFolder: false, isPackage: false, isLink: false, isHidden: false, size: s, modified: Date(timeIntervalSince1970: t), type: "") }
        XCTAssertEqual(ExplorerViewController.different([f("a", 1, 100), f("b", 1, 100), f("c", 1, 100), f("d", 1, 100)], from: [f("a", 1, 101), f("b", 2, 100), f("c", 5, 50), f("d", 5, 500)]), [1, 2])
    }
    /// With small apps that write down what they are given.
    func testMailAppAndWhatsApp() throws {
        func app(_ name: String) throws -> URL {
            let u = at("\(name).app"), log = at("\(name).log").path
            try Operations.run("/usr/bin/osacompile", ["-o", u.path, "-e", "on open f\nrepeat with x in f\ndo shell script \"echo \" & quoted form of (POSIX path of x) & \" >> \" & quoted form of \"\(log)\"\nend repeat\nend open", "-e", "on run\ndo shell script \"echo started >> \" & quoted form of \"\(log)\"\nend run"], in: dir); return u
        }
        func log(_ n: String) -> String { (try? String(contentsOf: at("\(n).log"), encoding: .utf8)) ?? "" }
        let post = try app("Post"), chat = try app("Chat"), real = Send.whatsApp; Send.whatsApp = { chat }; defer { Send.whatsApp = real }
        XCTAssertEqual(Send.mailApp(vc.defaults)?.lastPathComponent, "Mail.app", "as macOS"); print("REAL mail apps:", vc.makeMailAppMenu().items.map(\.title))
        let i = NSMenuItem(); i.representedObject = post; vc.mailAppPicked(i); XCTAssertEqual(Send.mailApp(vc.defaults)?.path, post.path); XCTAssertEqual(vc.makeMailAppMenu().items.filter { $0.state == .on }.map(\.title), ["Post"])
        select("notes.txt"); vc.emailItems(nil); wait("mail") { log("Post").contains("/Documents/notes.txt") }
        // A folder goes as a zip file.
        let packed = try Send.pack([at("Documents/Letters")], mail: true); XCTAssertEqual(packed.map(\.lastPathComponent), ["Letters.zip"]); XCTAssertTrue(Operations.exists(packed[0]))
        wait("the app to quit") { !NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.lastPathComponent == "Post.app" } }; settle(1)
        select("Letters"); XCTAssertEqual(vc.selection.count, 1); vc.emailItems(nil); settle(2); print("REAL post:", log("Post"), asked); wait("folder") { log("Post").contains("/Letters.zip") }; XCTAssertFalse(Operations.exists(at("Documents/Letters.zip")))
        XCTAssertTrue(Send.mustPack(at("x.eml"), mail: true)); XCTAssertFalse(Send.mustPack(at("x.eml"), mail: false))
        // In the share list, too.
        let list = vc.sharingServicePicker(NSSharingServicePicker(items: []), sharingServicesForItems: [at("Documents/notes.txt")], proposedSharingServices: []); XCTAssertEqual(list.map(\.title), ["Post", "Chat"])
        select("notes.txt"); NSPasteboard.general.clearContents(); answers = [1]; vc.whatsAppItems(nil); XCTAssertNil(NSPasteboard.general.string(forType: .fileURL), "cancelled")
        answers = [0]; vc.whatsAppItems(nil); wait("chat") { log("Chat").contains("started") }; let on = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL]; XCTAssertEqual(on?.map(\.lastPathComponent), ["notes.txt"])
        let n = asked.count; vc.whatsAppItems(nil); XCTAssertEqual(asked.count, n, "explained once")
        vc.mailAppPicked(NSMenuItem()); XCTAssertEqual(Send.mailApp(vc.defaults)?.lastPathComponent, "Mail.app")
    }
    func testManyFiles() {
        for i in 0..<3000 { put("many/f\(i).txt", "") }
        let t = Date(); vc.open(at("many")); wait { self.vc.items.count == 3000 }; print("3000 FILES", Date().timeIntervalSince(t))
        XCTAssertLessThan(Date().timeIntervalSince(t), 3)
    }
}

private extension NSResponder {
    func tryToFind(_ action: Selector) -> NSResponder? { var r: NSResponder? = self; while let x = r { if x.responds(to: action) { return x }; r = x.nextResponder }; return nil }
}
