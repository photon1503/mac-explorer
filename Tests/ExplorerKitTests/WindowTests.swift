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

final class WindowTests: TempCase {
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

    func testLook() {
        XCTAssertEqual(vc.items.map(\.name), ["Letters", "Taxes", "notes.txt", "photo.jpg", "report 2.docx", "report 10.docx"])
        select("photo.jpg"); window.makeFirstResponder(vc.table); settle()
        window.appearance = NSAppearance(named: .aqua); settle(0.2); picture("light")
        window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("dark")
        window.appearance = NSAppearance(named: .aqua)
        vc.ribbon.tabs[1].performClick(nil); settle(0.2); picture("share")
        vc.ribbon.tabs[2].performClick(nil); vc.togglePreview(nil); vc.largeIcons(nil); settle(1); picture("icons")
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
            for i in m.items { if let a = i.action, i.title != "New Window", i.title != "New Tab", i.title != "Close Window" { XCTAssertNotNil(vc.table.tryToFind(a), i.title) } }
        }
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
