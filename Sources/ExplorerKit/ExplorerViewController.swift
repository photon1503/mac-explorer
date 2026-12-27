import AppKit

/// The file list. Keys that Windows users expect are handled here.
final class FileTable: NSTableView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        // Right-click selects what is under the pointer, or nothing.
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0 { deselectAll(nil) } else if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        return menu
    }
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : [.copy, .move, .link, .generic, .delete]
    }
    override func drawGrid(inClipRect clipRect: NSRect) {}
}

/// One Explorer window: ribbon, address bar, tree, list and status bar.
public final class ExplorerViewController: NSViewController {
    // Shared by all windows.
    static var cut: (change: Int, urls: [URL])?
    static var undoLog: [[(from: URL, to: URL)]] = []

    let table = FileTable(), tree = TreeController(), pathBar = PathBar()
    let filter = NSSearchField(), status = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var buttons: [(FlatButton, () -> Bool)] = []
    let defaults: UserDefaults

    private(set) var folder: URL
    private var all: [FileItem] = []
    private(set) var items: [FileItem] = []
    private var back: [URL] = [], forward: [URL] = []
    private var loadId = 0, watcher: DispatchSourceFileSystemObject?, reloadTimer: Timer?
    var renaming: (field: NSTextField, url: URL, cancelled: Bool)?
    private(set) var busy = false
    var showHidden: Bool { didSet { defaults.set(showHidden, forKey: "hidden") } }
    var sort: Sorting
    let promiseQueue = OperationQueue()

    /// Shows a question and returns the index of the button; tests replace it.
    var ask: (_ title: String, _ text: String, _ buttons: [String], _ all: Bool) -> (Int, all: Bool) = { title, text, buttons, all in
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        if buttons.count > 1, let last = a.buttons.last { last.keyEquivalent = "\u{1b}" }
        a.showsSuppressionButton = all
        a.suppressionButton?.title = "Do this for all remaining items"
        let i = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return (i, a.suppressionButton?.state == .on)
    }

    public init(folder: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let last = defaults.string(forKey: "folder").map { URL(fileURLWithPath: $0, isDirectory: false) }
        self.folder = Files.clean(folder ?? last.flatMap { Files.isFolder($0) ? $0 : nil } ?? FileManager.default.homeDirectoryForCurrentUser)
        showHidden = defaults.bool(forKey: "hidden")
        sort = Sorting(key: defaults.string(forKey: "sortKey").flatMap(Sorting.Key.init) ?? .name,
                       ascending: defaults.object(forKey: "sortUp") as? Bool ?? true)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { watcher?.cancel(); NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self) }

    // MARK: Layout
    public override func loadView() {
        let root = FillView(Theme.window)
        let ribbon = makeRibbon(), nav = makeNav(), split = NSSplitView(), bottom = NSStackView(views: [status, spinner])
        split.isVertical = true; split.dividerStyle = .thin
        split.addArrangedSubview(tree.scroll); split.addArrangedSubview(makeList())
        split.setHoldingPriority(.init(260), forSubviewAt: 0)
        tree.scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        let width = tree.scroll.widthAnchor.constraint(equalToConstant: 230); width.priority = .init(200); width.isActive = true
        split.autosaveName = "tree"
        status.font = .systemFont(ofSize: 12); status.textColor = Theme.dim; status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        bottom.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for v in [ribbon, nav, split, bottom] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([ribbon, nav, split, bottom].flatMap {
            [$0.leadingAnchor.constraint(equalTo: root.leadingAnchor), $0.trailingAnchor.constraint(equalTo: root.trailingAnchor)]
        } + [
            ribbon.topAnchor.constraint(equalTo: root.topAnchor), ribbon.heightAnchor.constraint(equalToConstant: 70),
            nav.topAnchor.constraint(equalTo: ribbon.bottomAnchor), nav.heightAnchor.constraint(equalToConstant: 40),
            split.topAnchor.constraint(equalTo: nav.bottomAnchor), split.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor), bottom.heightAnchor.constraint(equalToConstant: 24),
        ])
        root.setFrameSize(NSSize(width: 1020, height: 660))
        view = root
    }

    private func makeRibbon() -> NSView {
        let bar = FillView(Theme.ribbon), stack = NSStackView(), line = FillView(Theme.line)
        stack.spacing = 2
        func add(_ title: String, _ symbol: String, _ color: NSColor, _ tip: String, _ action: Selector, _ on: @escaping () -> Bool) {
            let b = FlatButton(title, image: Theme.symbol(symbol, 20, color), target: self, action: action)
            b.toolTip = tip; b.refusesFirstResponder = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 62).isActive = true
            b.heightAnchor.constraint(equalToConstant: 60).isActive = true
            buttons.append((b, on)); stack.addArrangedSubview(b)
        }
        func gap() {
            let v = FillView(Theme.line); stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true; v.heightAnchor.constraint(equalToConstant: 54).isActive = true
        }
        let some = { [unowned self] in !self.selection.isEmpty }, free = { [unowned self] in !self.selection.isEmpty && !self.busy }
        add("Copy", "doc.on.doc", Theme.blue, "Copy (⌘C)", #selector(copy(_:)), some)
        add("Paste", "doc.on.clipboard", Theme.blue, "Paste (⌘V)", #selector(paste(_:))) { [unowned self] in self.canPaste }
        add("Cut", "scissors", Theme.blue, "Cut (⌘X)", #selector(cut(_:)), free)
        gap()
        add("Delete", "xmark", Theme.red, "Move to Trash (⌘⌫)", #selector(deleteItems(_:)), free)
        add("Rename", "character.cursor.ibeam", Theme.blue, "Rename (F2)", #selector(renameItem(_:)), free)
        add("Undo", "arrow.uturn.backward", Theme.blue, "Undo the last move or rename (⌘Z)", #selector(undo(_:))) { [unowned self] in !Self.undoLog.isEmpty && !self.busy }
        gap()
        add("New folder", "folder.badge.plus", .pair(0xD9981A, 0xFFD86B), "New folder (⇧⌘N)", #selector(newFolder(_:))) { [unowned self] in !self.busy }
        add("Properties", "info.circle", Theme.dim, "Properties (⌘I)", #selector(properties(_:))) { true }
        add("Hidden items", "eye", Theme.blue, "Show or hide hidden items (⇧⌘.)", #selector(toggleHidden(_:))) { true }
        for v in [stack, line] { v.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(v) }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 6), stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor), line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bar.bottomAnchor), line.heightAnchor.constraint(equalToConstant: 1),
        ])
        return bar
    }

    private func makeNav() -> NSView {
        func arrow(_ symbol: String, _ name: String, _ tip: String, _ action: Selector, _ on: @escaping () -> Bool) -> NSView {
            let b = FlatButton("", image: Theme.symbol(symbol, 14, Theme.text), target: self, action: action)
            b.toolTip = tip; b.setAccessibilityLabel(name); b.refusesFirstResponder = true
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            buttons.append((b, on)); return b
        }
        pathBar.drops = self
        pathBar.onOpen = { [unowned self] in self.open($0) }
        pathBar.onTyped = { [unowned self] in self.typed($0) }
        filter.placeholderString = "Filter this folder"; filter.font = Theme.font
        filter.target = self; filter.action = #selector(filterChanged(_:)); filter.sendsSearchStringImmediately = true; filter.delegate = self
        let bar = NSStackView(views: [
            arrow("arrow.left", "Back", "Back (⌥←)", #selector(goBack(_:))) { [unowned self] in !self.back.isEmpty },
            arrow("arrow.right", "Forward", "Forward (⌥→)", #selector(goForward(_:))) { [unowned self] in !self.forward.isEmpty },
            arrow("arrow.up", "Up", "Up one folder (Backspace)", #selector(goUp(_:))) { [unowned self] in self.folder.path != "/" },
            pathBar,
            arrow("arrow.clockwise", "Refresh", "Refresh (F5)", #selector(refresh(_:))) { true },
            filter,
        ])
        bar.spacing = 2; bar.setCustomSpacing(8, after: bar.arrangedSubviews[2])
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        pathBar.heightAnchor.constraint(equalToConstant: 28).isActive = true
        filter.widthAnchor.constraint(equalToConstant: 200).isActive = true
        return bar
    }

    private func makeList() -> NSView {
        for (key, title, width) in [("name", "Name", 320.0), ("date", "Date modified", 150), ("type", "Type", 170), ("size", "Size", 85)] {
            let c = NSTableColumn(identifier: .init(key))
            c.title = title; c.width = width; c.minWidth = 50; c.maxWidth = 2000
            c.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            if key == "size" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.style = .plain; table.rowHeight = 24; table.intercellSpacing = NSSize(width: 8, height: 0)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.backgroundColor = Theme.window; table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false; table.verticalMotionCanBeginDrag = true
        table.sortDescriptors = [NSSortDescriptor(key: sort.key.rawValue, ascending: sort.ascending)]
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(doubleClick(_:))
        table.registerForDraggedTypes(DragTypes.all)
        table.onKey = { [unowned self] in self.key($0) }
        table.setAccessibilityLabel("Files")
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; table.menu = menu
        if defaults === UserDefaults.standard { table.autosaveName = "files"; table.autosaveTableColumns = true }
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.window; scroll.borderType = .noBorder
        message.textColor = Theme.dim; message.font = Theme.font; message.isHidden = true; message.isSelectable = false
        message.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(message)
        NSLayoutConstraint.activate([
            message.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 46), message.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 18),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 460), message.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -18),
        ])
        return scroll
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        tree.drops = self; tree.showHidden = showHidden
        tree.onOpen = { [unowned self] in self.open($0, focusList: false) }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            ws.addObserver(self, selector: #selector(disksChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowActive(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        load(select: nil, keep: false)
    }
    public override func viewDidAppear() { super.viewDidAppear(); view.window?.makeFirstResponder(table) }

    @objc private func disksChanged() {
        tree.reloadPlaces()
        if !Files.isFolder(folder) { open(FileManager.default.homeDirectoryForCurrentUser) } else { tree.reveal(folder) }
    }
    @objc private func windowActive(_ note: Notification) { if note.object as? NSWindow === view.window { reloadSoon() } }

    // MARK: Going to folders
    var selection: [FileItem] { table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil } }

    func open(_ url: URL, select: [String]? = nil, focusList: Bool = true) {
        let url = Files.clean(url)
        if url.path != folder.path { back.append(folder); forward = [] }
        show(url, select: select, focusList: focusList)
    }
    private func show(_ url: URL, select: [String]? = nil, focusList: Bool = true) {
        let same = url.path == folder.path
        folder = url
        if !same { filter.stringValue = "" }
        defaults.set(url.path, forKey: "folder")
        load(select: select, keep: same)
        if focusList { view.window?.makeFirstResponder(table) }
    }
    @objc func goBack(_ sender: Any?) { if let u = back.popLast() { forward.append(folder); show(u) } }
    @objc func goForward(_ sender: Any?) { if let u = forward.popLast() { back.append(folder); show(u) } }
    @objc func goUp(_ sender: Any?) { if folder.path != "/" { open(Files.parent(folder), select: [folder.lastPathComponent]) } }
    @objc func goHome(_ sender: Any?) { open(FileManager.default.homeDirectoryForCurrentUser) }
    @objc func typePath(_ sender: Any?) { pathBar.edit() }
    @objc func findInFolder(_ sender: Any?) { view.window?.makeFirstResponder(filter) }

    func typed(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { view.window?.makeFirstResponder(table); return }
        let url = Files.typed(text, in: folder)
        if Files.isFolder(url), !NSWorkspace.shared.isFilePackage(atPath: url.path) { open(url) }
        else if Operations.exists(url) { open(Files.parent(url), select: [url.lastPathComponent]) }
        else { _ = ask("Cannot find “\(text)”.", "Check the spelling and try again.", ["OK"], false); pathBar.edit(text: text) }
    }

    /// Reads the folder in the background; `select` names what to select once it is there.
    private func load(select: [String]?, keep: Bool) {
        loadId += 1
        let id = loadId, dir = folder
        if !keep { all = []; items = []; table.reloadData(); message.isHidden = true; table.scroll(.zero) }
        pathBar.show(dir, root: Place.root(of: dir, in: tree.places))
        watch(dir); update()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Files.list(dir) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, id == self.loadId else { return }
                if self.renaming != nil { self.reloadSoon(); return }
                switch result {
                case .success(let list): self.all = list; self.message.stringValue = ""
                case .failure(let error): self.all = []; self.message.stringValue = Self.explain(error)
                }
                self.arrange(select: select)
                keep ? self.tree.refresh(current: dir) : self.tree.reveal(dir)
            }
        }
    }
    func arrange(select: [String]? = nil) {
        let names = Set(select ?? selection.map(\.name))
        items = Files.arrange(all, by: sort, showHidden: showHidden, filter: filter.stringValue)
        table.reloadData()
        let rows = IndexSet(items.indices.filter { names.contains(items[$0].name) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        if select != nil, let first = rows.first { table.scrollRowToVisible(first) }
        let failed = !message.stringValue.isEmpty && message.tag == 0 && all.isEmpty && message.stringValue != Self.empty
        if !failed { message.stringValue = filter.stringValue.isEmpty ? Self.empty : "No items match your filter." }
        message.isHidden = !items.isEmpty
        update()
    }
    private static let empty = "This folder is empty."

    static func explain(_ error: Error) -> String {
        let e = error as NSError, under = e.userInfo[NSUnderlyingErrorKey] as? NSError
        let denied = [e, under].compactMap { $0 }.contains {
            $0.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains($0.code)
                || $0.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains($0.code)
        }
        return e.localizedDescription + (denied ? "\n\nIf macOS is blocking access, open System Settings > Privacy & Security > Full Disk Access and turn on Simple Explorer." : "")
    }

    @objc func refresh(_ sender: Any?) { load(select: nil, keep: true) }
    @objc func filterChanged(_ sender: Any?) { arrange() }
    @objc func toggleHidden(_ sender: Any?) { showHidden.toggle(); tree.showHidden = showHidden; arrange(); tree.refresh(current: folder) }

    /// Follows changes that other apps make in the open folder.
    private func watch(_ dir: URL) {
        watcher?.cancel(); watcher = nil
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        w.setEventHandler { [weak self] in self?.reloadSoon() }
        w.setCancelHandler { close(fd) }
        w.resume(); watcher = w
    }
    func reloadSoon() {
        guard reloadTimer == nil else { return }
        reloadTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.reloadTimer = nil
            // Renaming would lose what was typed, and work reloads when it ends.
            if self.renaming == nil && !self.busy { self.load(select: nil, keep: true) }
        }
    }

    // MARK: Status
    func setBusy(_ on: Bool) { busy = on; on ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); update() }

    func update() {
        for (b, on) in buttons { b.isEnabled = on(); if b.action == #selector(toggleHidden(_:)) { b.isLit = showHidden } }
        guard !busy else { return }
        let s = selection, away = all.count - items.count
        func count(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
        var text = count(items.count) + (away > 0 ? " (\(away) not shown)" : "")
        if !s.isEmpty {
            text += "     \(count(s.count)) selected"
            let size = s.compactMap(\.size).reduce(0, +)
            if size > 0 { text += "     " + Self.size(size) }
        }
        status.stringValue = text
    }
    static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static let date: DateFormatter = { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f }()

    var isCut: Set<String> {
        guard let c = Self.cut, c.change == NSPasteboard.general.changeCount else { return [] }
        return Set(c.urls.map(\.path))
    }
}

// MARK: - List
extension ExplorerViewController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    public func tableView(_ v: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRow() }
    public func tableView(_ v: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, items.indices.contains(row) else { return nil }
        let item = items[row]
        if id.rawValue == "name" {
            let cell = v.makeView(withIdentifier: id, owner: nil) as? NameCell ?? NameCell(id: id)
            cell.textField?.stringValue = item.name
            cell.textField?.isEditable = false
            cell.imageView?.image = item.isFolder ? Theme.folder : NSWorkspace.shared.icon(forFile: item.url.path)
            cell.imageView?.alphaValue = isCut.contains(item.url.path) ? 0.4 : item.isHidden ? 0.6 : 1
            cell.toolTip = item.name
            return cell
        }
        let label = v.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView(), t = NSTextField(labelWithString: "")
            c.identifier = id; c.textField = t; t.font = Theme.font; t.textColor = Theme.dim; t.lineBreakMode = .byTruncatingTail
            t.alignment = id.rawValue == "size" ? .right : .left
            t.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: c.leadingAnchor), t.trailingAnchor.constraint(equalTo: c.trailingAnchor), t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
        switch id.rawValue {
        case "date": label.textField?.stringValue = item.modified.map(Self.date.string) ?? ""
        case "type": label.textField?.stringValue = item.type + (item.isLink ? " (link)" : "")
        default: label.textField?.stringValue = item.size.map(Self.size) ?? ""
        }
        return label
    }
    public func tableView(_ v: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let d = v.sortDescriptors.first, let key = d.key.flatMap(Sorting.Key.init) else { return }
        sort = Sorting(key: key, ascending: d.ascending)
        defaults.set(key.rawValue, forKey: "sortKey"); defaults.set(d.ascending, forKey: "sortUp")
        arrange()
    }
    public func tableViewSelectionDidChange(_ note: Notification) { update() }
    public func tableView(_ v: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        column?.identifier.rawValue == "name" ? items[row].name : nil
    }

    // Dragging out hands over real files, so Finder, Mail and other apps accept them.
    public func tableView(_ v: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        renaming == nil ? items[row].url as NSURL : nil
    }
    public func tableView(_ v: NSTableView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        // Dropped on the Trash in the Dock.
        if operation == .delete { trash(DragTypes.files(session.draggingPasteboard)) } else { reloadSoon() }
    }
    public func tableView(_ v: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let over = v.row(at: v.convert(info.draggingLocation, from: nil))
        if items.indices.contains(over), items[over].isFolder {
            let op = dropOperation(info, to: items[over].url)
            if !op.isEmpty { v.setDropRow(over, dropOperation: .on); return op }
        }
        v.setDropRow(-1, dropOperation: .on)
        return dropOperation(info, to: folder)
    }
    public func tableView(_ v: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        performDrop(info, to: items.indices.contains(row) ? items[row].url : folder)
    }
}

// MARK: - Drag and drop
enum DragTypes {
    static let all: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
    static func files(_ p: NSPasteboard) -> [URL] {
        (p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map { Files.clean(($0 as NSURL).filePathURL ?? $0) }
    }
    static func promises(_ p: NSPasteboard) -> [NSFilePromiseReceiver] {
        p.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
    }
}

extension ExplorerViewController: DropHandler {
    /// Moves on the same disk and copies to another one. Option always copies, Command always moves.
    func dropOperation(_ info: NSDraggingInfo, to dir: URL) -> NSDragOperation {
        guard !busy else { return [] }
        let files = DragTypes.files(info.draggingPasteboard), mask = info.draggingSourceOperationMask
        guard let first = files.first else { return DragTypes.promises(info.draggingPasteboard).isEmpty || !mask.contains(.copy) ? [] : .copy }
        if files.contains(where: { $0.path == dir.path || Place.contains($0, dir) }) { return [] }
        let here = files.allSatisfy { Files.parent($0).path == dir.path }
        let canCopy = mask.contains(.copy), canMove = mask.contains(.move) || mask.contains(.generic)
        if canMove && (!canCopy || Files.sameVolume(first, dir)) { return here ? [] : .move }
        return canCopy ? .copy : []
    }
    func performDrop(_ info: NSDraggingInfo, to dir: URL) -> Bool {
        let op = dropOperation(info, to: dir)
        guard !op.isEmpty else { return false }
        let files = DragTypes.files(info.draggingPasteboard)
        if !files.isEmpty { transfer(files, to: dir, move: op == .move); return true }
        // Mail attachments and photos: the other app writes the files itself.
        for p in DragTypes.promises(info.draggingPasteboard) {
            p.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: promiseQueue) { [weak self] _, error in
                DispatchQueue.main.async { if let error = error { self?.report("The file could not be copied.", error) }; self?.reloadSoon() }
            }
        }
        return true
    }
}
