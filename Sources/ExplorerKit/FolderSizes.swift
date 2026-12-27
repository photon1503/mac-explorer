import AppKit

/// What fills a folder or disk, largest first. A folder opens to show what fills that one.
final class FolderSizes: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    struct Row { let name: String, isFolder: Bool; var sum: Sizes.Sum? }
    /// Kept while their windows are open.
    private(set) static var all: [FolderSizes] = []

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 460), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let table = FileTable()
    private(set) var folder: URL, rows: [Row] = [], total = Sizes.Sum(), isCounting = false
    private let onShow: (URL) -> Void
    private var token = TransferJob()
    private let path = NSTextField(labelWithString: ""), facts = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private var up: FlatButton!

    @discardableResult static func show(_ url: URL, onShow: @escaping (URL) -> Void) -> FolderSizes {
        let f = FolderSizes(url, onShow); all.append(f)
        f.window.center(); f.window.makeKeyAndOrderFront(nil); f.window.makeFirstResponder(f.table); return f
    }
    /// Below the start disk: its other parts, which hold the same files again, and other disks.
    static func skipped(_ url: URL) -> Set<String> { Files.real(url).path == "/" ? ["/System/Volumes", "/Volumes", "/dev", "/Network"] : [] }

    private init(_ url: URL, _ onShow: @escaping (URL) -> Void) {
        folder = url; self.onShow = onShow
        super.init()
        for (id, title, width) in [("name", "Name", 250.0), ("bar", "Share", 180), ("size", "Size on disk", 90), ("files", "Files", 70)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = width; c.minWidth = 50
            if id == "size" || id == "files" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.style = .plain; table.rowHeight = 24; table.backgroundColor = Theme.window; table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(openRow(_:)); table.setAccessibilityLabel("Sizes")
        table.onKey = { [unowned self] e in
            switch e.keyCode {
            case 36, 76: self.openRow(nil)
            case 51: self.goUp(nil)
            case 53: self.window.performClose(nil)
            default: return false
            }
            return true
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show in Simple Explorer", action: #selector(showRow(_:)), keyEquivalent: "").target = self
        table.menu = menu
        up = FlatButton("", image: Theme.symbol("arrow.up", 14, Theme.text), target: self, action: #selector(goUp(_:)))
        up.toolTip = "Up one folder (Backspace)"; up.setAccessibilityLabel("Up"); up.refusesFirstResponder = true
        path.lineBreakMode = .byTruncatingMiddle; path.font = Theme.font; path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); path.setContentHuggingPriority(.init(1), for: .horizontal)
        facts.font = .systemFont(ofSize: 12); facts.textColor = Theme.dim; facts.lineBreakMode = .byTruncatingTail; facts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        let top = NSStackView(views: [up, path, spinner]), scroll = NSScrollView(), back = FillView(Theme.window)
        top.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 12)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .noBorder; scroll.backgroundColor = Theme.window
        for v in [top, scroll, facts] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: back.topAnchor), top.heightAnchor.constraint(equalToConstant: 38), top.leadingAnchor.constraint(equalTo: back.leadingAnchor), top.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            facts.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 5), facts.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 12), facts.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -12), facts.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -6),
        ])
        window.contentView = back; window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed; window.delegate = self; window.contentMinSize = NSSize(width: 460, height: 240); window.isRestorable = false
        open(url)
    }

    func open(_ url: URL, select: String? = nil) {
        token.cancel(); token = TransferJob()
        folder = url; rows = []; total = Sizes.Sum(); isCounting = true
        path.stringValue = url.path; window.title = "Folder Sizes — " + (url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent)
        up.isEnabled = url.path != "/"; spinner.startAnimation(nil); show()
        let token = self.token, real = Files.real(url)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [String: Row] = [:], shown = Date.distantPast, sum = Sizes.Sum()
            for n in (try? FileManager.default.contentsOfDirectory(atPath: real.path)) ?? [] {
                let u = Files.child(real, n); if !Self.skipped(url).contains(u.path) { found[n] = Row(name: n, isFolder: Operations.isRealFolder(u)) }
            }
            func send(_ done: Bool) {
                let list = found.values.sorted { a, b in
                    let x = a.sum?.disk ?? -1, y = b.sum?.disk ?? -1
                    return x == y ? a.name.localizedStandardCompare(b.name) == .orderedAscending : x > y
                }, all = sum
                DispatchQueue.main.async {
                    guard let s = self, !token.isCancelled else { return }
                    let marked = s.table.selectedRowIndexes.first.flatMap { s.rows.indices.contains($0) ? s.rows[$0].name : nil } ?? select
                    s.rows = list; s.total = all; s.isCounting = !done; if done { s.spinner.stopAnimation(nil) }
                    s.show()
                    if let i = list.firstIndex(where: { $0.name == marked }) { s.table.selectRowIndexes([i], byExtendingSelection: false); if done, marked == select { s.table.scrollRowToVisible(i) } }
                }
            }
            send(false)
            let all = Sizes.of(real.path, skip: Self.skipped(url), stop: { token.isCancelled }) { p, s in
                let n = (p as NSString).lastPathComponent
                guard found[n] != nil else { return }
                found[n]?.sum = s; sum = sum + s
                if Date().timeIntervalSince(shown) > 0.25 { shown = Date(); send(false) }
            }
            sum = all; send(true)
        }
    }
    private func show() {
        table.reloadData()
        var s = "\(ExplorerViewController.size(total.disk)) in \(total.files.formatted()) \(total.files == 1 ? "file" : "files")"
        if isCounting { s += "     Counting…" } else if total.partial { s += "     Some folders could not be read. Full Disk Access in System Settings allows it." }
        facts.stringValue = s; facts.toolTip = s
    }
    private var picked: Row? { let i = table.selectedRow; return rows.indices.contains(i) ? rows[i] : nil }
    @objc func openRow(_ sender: Any?) { if let r = picked, r.isFolder { open(Files.child(folder, r.name)) } }
    @objc func goUp(_ sender: Any?) { if folder.path != "/" { open(Files.parent(folder), select: folder.lastPathComponent) } }
    @objc func showRow(_ sender: Any?) { if let r = picked { onShow(Files.child(folder, r.name)) } }
    func windowWillClose(_ note: Notification) { token.cancel(); DispatchQueue.main.async { Self.all.removeAll { $0 === self } } }

    func numberOfRows(in v: NSTableView) -> Int { rows.count }
    func tableView(_ v: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRow() }
    func tableView(_ v: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, rows.indices.contains(row) else { return nil }
        let r = rows[row]
        if id.rawValue == "name" {
            let c = v.makeView(withIdentifier: id, owner: nil) as? NameCell ?? NameCell(id: id)
            c.textField?.stringValue = r.name; c.toolTip = r.name
            c.imageView?.image = r.isFolder ? Theme.folder : NSWorkspace.shared.icon(forFile: Files.child(folder, r.name).path)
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
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: c.leadingAnchor), t.trailingAnchor.constraint(equalTo: c.trailingAnchor), t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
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
