import AppKit

/// What fills a folder or disk, largest first, with a map of it. Everything is read once; going into folders then takes no time.
final class FolderSizes: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSSplitViewDelegate, NSMenuItemValidation {
    struct Row { let name: String, isFolder: Bool; var sum: Sizes.Sum?; let folder: DiskFolder; var isSmall = false }
    /// Kept while their windows are open.
    private(set) static var all: [FolderSizes] = []

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let table = FileTable(), map = TreeMap()
    private(set) var folder: URL, rows: [Row] = [], total = Sizes.Sum(), isCounting = false
    let mode = NSSegmentedControl(labels: ["Folders", "Largest Files"], trackingMode: .selectOne, target: nil, action: nil)
    private(set) var scan: DiskScan
    private let onShow: (URL) -> Void
    private let path = NSTextField(labelWithString: ""), facts = NSTextField(labelWithString: ""), spinner = NSProgressIndicator(), split = NSSplitView()
    private var up: FlatButton!, again: FlatButton!, timer: Timer?, wanted: String?
    var ask: (String, String, String) -> Bool = { title, text, button in
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.addButton(withTitle: button); a.addButton(withTitle: "Cancel"); return a.runModal() == .alertFirstButtonReturn
    }

    @discardableResult static func show(_ url: URL, onShow: @escaping (URL) -> Void) -> FolderSizes {
        let f = FolderSizes(url, onShow); all.append(f)
        f.window.center(); f.window.makeKeyAndOrderFront(nil); f.window.makeFirstResponder(f.table); return f
    }
    /// Below the start disk: its other parts, which hold the same files again, and other disks.
    static func skipped(_ url: URL) -> Set<String> { !Remote.isRemote(url) && Files.real(url).path == "/" ? ["/System/Volumes", "/Volumes", "/dev", "/Network"] : [] }

    private init(_ url: URL, _ onShow: @escaping (URL) -> Void) {
        folder = url; self.onShow = onShow; scan = DiskScan(url)
        super.init()
        for (id, title, width) in [("name", "Name", 380.0), ("place", "Folder", 240), ("bar", "Share", 200), ("size", "Size on disk", 100), ("files", "Files", 80)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = width; c.minWidth = 50; c.isHidden = id == "place"
            if id == "size" || id == "files" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.style = .plain; table.rowHeight = 22; table.backgroundColor = Theme.window; table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(openRow(_:)); table.setAccessibilityLabel("Sizes")
        table.onKey = { [unowned self] e in
            switch e.keyCode {
            case 36, 76: self.openRow(nil)
            case 51: self.goUp(nil)
            case 53: self.window.performClose(nil)
            case 96: self.rescan(nil)
            case 117: self.deleteRow(nil)
            default: return false
            }
            return true
        }
        let menu = NSMenu()
        for (title, action) in [("Show in Simple Explorer", #selector(showRow(_:))), ("Copy Path", #selector(copyRow(_:))), ("Delete", #selector(deleteRow(_:)))] { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        table.menu = menu; map.menu = menu
        map.onOver = { [unowned self] t in self.say(t) }
        map.onPick = { [unowned self] t in self.pick(t) }
        map.onOpen = { [unowned self] t in self.open(self.scan.url(t.folder)) }
        up = FlatButton("", image: Theme.symbol("arrow.up", 14, Theme.text), target: self, action: #selector(goUp(_:)))
        up.toolTip = "Up one folder (Backspace)"; up.setAccessibilityLabel("Up"); up.refusesFirstResponder = true
        again = FlatButton("", image: Theme.symbol("arrow.clockwise", 13, Theme.text), target: self, action: #selector(rescan(_:)))
        again.toolTip = "Read again (F5)"; again.setAccessibilityLabel("Read again"); again.refusesFirstResponder = true
        mode.selectedSegment = 0; mode.target = self; mode.action = #selector(modeChanged(_:)); mode.controlSize = .small
        path.lineBreakMode = .byTruncatingMiddle; path.font = Theme.font; path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); path.setContentHuggingPriority(.init(1), for: .horizontal)
        facts.font = .systemFont(ofSize: 12); facts.textColor = Theme.dim; facts.lineBreakMode = .byTruncatingMiddle; facts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        let top = NSStackView(views: [up, path, spinner, mode, again]), scroll = NSScrollView(), back = FillView(Theme.window), legend = MapLegend()
        top.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .noBorder; scroll.backgroundColor = Theme.window
        split.isVertical = false; split.dividerStyle = .thin; split.delegate = self
        split.addArrangedSubview(scroll); split.addArrangedSubview(map)
        for v in [top, split, legend, facts] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: back.topAnchor), top.heightAnchor.constraint(equalToConstant: 38), top.leadingAnchor.constraint(equalTo: back.leadingAnchor), top.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            split.topAnchor.constraint(equalTo: top.bottomAnchor), split.leadingAnchor.constraint(equalTo: back.leadingAnchor), split.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            legend.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 6), legend.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 12),
            facts.topAnchor.constraint(equalTo: legend.bottomAnchor, constant: 5), facts.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 12), facts.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -12), facts.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -6),
        ])
        window.contentView = back; window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed; window.delegate = self; window.contentMinSize = NSSize(width: 600, height: 380); window.isRestorable = false
        back.layoutSubtreeIfNeeded(); split.setPosition(230, ofDividerAt: 0)
        read()
    }

    /// Reads everything below the top folder once more.
    @objc func rescan(_ sender: Any?) { scan.stop(); scan = DiskScan(scan.root); read() }
    private var real: URL { Remote.isRemote(folder) ? folder : Files.real(folder) }
    private func read() {
        isCounting = true; spinner.startAnimation(nil); show()
        let scan = self.scan
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.show() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            scan.run()
            DispatchQueue.main.async {
                guard let s = self, s.scan === scan else { return }
                s.timer?.invalidate(); s.timer = nil; s.isCounting = false; s.spinner.stopAnimation(nil); s.show()
            }
        }
    }

    func open(_ url: URL, select: String? = nil) {
        folder = url; wanted = select; rows = []; table.deselectAll(nil)
        if mode.selectedSegment == 1, select != nil { mode.selectedSegment = 0 }
        // Above what was read: that has to be read, too.
        if scan.look({ scan.folder(real) }) == nil { scan.stop(); scan = DiskScan(url); read() } else { show() }
    }
    @objc func modeChanged(_ sender: Any?) { rows = []; show(); window.makeFirstResponder(table) }

    private func show() {
        path.stringValue = Remote.text(folder); window.title = "Folder Sizes — " + (folder.path == "/" ? FileManager.default.displayName(atPath: "/") : Files.title(folder))
        up.isEnabled = parent != nil
        guard let f = scan.look({ scan.folder(real) }) else { table.reloadData(); return }
        let old = picked, marked = old?.name ?? wanted, files = mode.selectedSegment == 1
        (rows, total) = scan.look {
            if files { return (DiskScan.largest(f).map { Row(name: $0.file.name, isFolder: false, sum: Sizes.Sum(bytes: $0.file.bytes, disk: $0.file.disk, files: 1), folder: $0.folder) }, f.sum) }
            var r = f.folders.map { Row(name: $0.name, isFolder: true, sum: $0.sum, folder: f) } + f.files.map { Row(name: $0.name, isFolder: false, sum: Sizes.Sum(bytes: $0.bytes, disk: $0.disk, files: 1), folder: f) }
            r.sort { a, b in let x = a.sum!.disk, y = b.sum!.disk; return x == y ? a.name.localizedStandardCompare(b.name) == .orderedAscending : x > y }
            if f.small.files > 0 { r.append(Row(name: "\(f.small.files.formatted()) small files", isFolder: false, sum: f.small, folder: f, isSmall: true)) }
            return (r, f.sum)
        }
        if let c = table.tableColumn(withIdentifier: .init("place")), c.isHidden == files { c.isHidden = !files; table.tableColumn(withIdentifier: .init("files"))?.isHidden = files; table.sizeToFit() }
        table.reloadData(); map.show(scan, f)
        if let i = rows.firstIndex(where: { $0.name == marked && (old == nil || $0.folder === old!.folder) }) { table.selectRowIndexes([i], byExtendingSelection: false); if wanted != nil, !isCounting { table.scrollRowToVisible(i); wanted = nil } }
        say(nil)
    }
    private func say(_ t: TreeMap.Tile?) {
        if let t = t {
            let u = scan.url(t.folder); facts.stringValue = "\(ExplorerViewController.size(t.disk))     " + (t.file.map { Remote.text(Files.child(u, $0)) } ?? Remote.text(u) + (t.disk == t.folder.sum.disk ? "" : "  (smaller files)")); return
        }
        var s = "\(ExplorerViewController.size(total.disk)) in \(total.files.formatted()) \(total.files == 1 ? "file" : "files")"
        if isCounting { s += "     Reading…" } else if total.partial { s += "     Some folders could not be read." + (Remote.isRemote(folder) ? "" : " Full Disk Access in System Settings allows it.") }
        facts.stringValue = s; facts.toolTip = s
    }
    /// A click in the map marks the entry of the list that it belongs to.
    private func pick(_ t: TreeMap.Tile) {
        guard let f = scan.look({ scan.folder(real) }) else { return }
        var name = t.file ?? t.folder.name
        if mode.selectedSegment == 0 {
            var at: DiskFolder? = t.file == nil ? t.folder.parent : t.folder, below = t.folder
            if t.file != nil, t.folder !== f { name = t.folder.name; at = t.folder.parent }
            while let a = at, a !== f { below = a; at = a.parent; name = below.name }
        }
        // Many files may have the same name.
        if let i = rows.firstIndex(where: { $0.name == name && (mode.selectedSegment == 0 || $0.folder === t.folder) }) { table.selectRowIndexes([i], byExtendingSelection: false); table.scrollRowToVisible(i) }
        window.makeFirstResponder(table)
    }

    private var parent: URL? { folder.path == "/" || Remote.split(folder)?.path == "/" ? nil : Files.parent(folder) }
    private var picked: Row? { let i = table.selectedRow; return rows.indices.contains(i) ? rows[i] : nil }
    private func url(_ r: Row) -> URL { r.isSmall ? scan.url(r.folder) : mode.selectedSegment == 0 ? Files.child(folder, r.name) : Files.child(scan.url(r.folder), r.name) }
    @objc func openRow(_ sender: Any?) { if let r = picked { r.isFolder ? open(Files.child(folder, r.name)) : r.isSmall ? () : onShow(url(r)) } }
    @objc func goUp(_ sender: Any?) { if let p = parent { open(p, select: folder.lastPathComponent) } }
    @objc func showRow(_ sender: Any?) { if let r = picked { onShow(url(r)) } }
    @objc func copyRow(_ sender: Any?) { if let r = picked { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Remote.text(url(r)), forType: .string) } }
    @objc func deleteRow(_ sender: Any?) {
        guard let r = picked, !r.isSmall, !isCounting else { return }
        let u = url(r), far = Remote.isRemote(u), scan = self.scan
        guard ask(far ? "Delete “\(r.name)” from the server?" : "Move “\(r.name)” to the Trash?", far ? Remote.text(u) + "\n\nServers have no Trash. This cannot be undone." : Files.parent(u).path + "\n\nThe space is free once you empty the Trash.", far ? "Delete Permanently" : "Delete") else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let done = Result { far ? try Operations.remove(u) : try Operations.trash(u) }
            DispatchQueue.main.async { [weak self] in
                guard let s = self else { return }
                if case .failure(let e) = done { _ = s.ask("“\(r.name)” could not be deleted.", ExplorerViewController.explain(e), "OK"); return }
                scan.remove(r.name, from: r.folder); s.show()
            }
        }
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { picked != nil && (i.action != #selector(deleteRow(_:)) || !isCounting && picked?.isSmall == false) }
    func windowWillClose(_ note: Notification) { scan.stop(); timer?.invalidate(); timer = nil; DispatchQueue.main.async { Self.all.removeAll { $0 === self } } }
    func splitView(_ v: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 90 }
    func splitView(_ v: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { v.bounds.height - 60 }

    func numberOfRows(in v: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ note: Notification) { map.marked = mode.selectedSegment == 0 ? picked?.name : nil }
    func tableView(_ v: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRow() }
    func tableView(_ v: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, rows.indices.contains(row) else { return nil }
        let r = rows[row]
        if id.rawValue == "name" {
            let c = v.makeView(withIdentifier: id, owner: nil) as? NameCell ?? NameCell(id: id)
            c.textField?.stringValue = r.name; c.toolTip = Remote.text(url(r))
            c.imageView?.image = r.isFolder ? Theme.folder : r.isSmall ? Theme.symbol("doc.on.doc", 11, Theme.dim) : Kinds.icon(url(r))
            return c
        }
        if id.rawValue == "bar" {
            let b = v.makeView(withIdentifier: id, owner: nil) as? ShareBar ?? ShareBar(id)
            b.part = r.sum.map { total.disk > 0 ? Double($0.disk) / Double(total.disk) : 0 }; return b
        }
        let c = v.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView(), t = NSTextField(labelWithString: "")
            c.identifier = id; c.textField = t; t.font = Theme.font; t.textColor = Theme.dim; t.alignment = .right
            t.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: c.leadingAnchor), t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: id.rawValue == "place" ? -8 : 0), t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
        if id.rawValue == "place" {
            // From the open folder on.
            let base = (folder.path == scan.root.path ? scan.root : real).path, p = scan.url(r.folder).path
            c.textField?.alignment = .left; c.textField?.lineBreakMode = .byTruncatingHead; c.textField?.stringValue = p == base ? "" : String(p.dropFirst(base == "/" ? 1 : base.count + 1)); c.toolTip = p; return c
        }
        c.textField?.stringValue = id.rawValue == "size" ? r.sum.map { ExplorerViewController.size($0.disk) } ?? "…" : r.isFolder ? r.sum.map { $0.files.formatted() } ?? "" : ""
        return c
    }
}

/// A bar for the part of the whole, with the percentage behind it.
private final class ShareBar: NSView {
    var part: Double? { didSet { needsDisplay = true } }
    init(_ id: NSUserInterfaceItemIdentifier) { super.init(frame: .zero); identifier = id }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        guard let p = part else { return }
        let box = NSRect(x: 0, y: (bounds.height - 10) / 2, width: max(0, bounds.width - 52), height: 10)
        Theme.line.setFill(); box.fill()
        Theme.accent.setFill(); NSRect(x: 0, y: box.minY, width: box.width * CGFloat(min(1, p)), height: 10).fill()
        let text = NSAttributedString(string: p > 0 && p < 0.01 ? "< 1%" : "\(Int((p * 100).rounded()))%", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.dim]), s = text.size()
        text.draw(at: NSPoint(x: bounds.width - s.width - 6, y: (bounds.height - s.height) / 2))
    }
}
