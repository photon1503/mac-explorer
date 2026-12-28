import AppKit
import Quartz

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

/// One tab of an Explorer window: ribbon, address bar, tree, list and status bar.
public final class ExplorerViewController: NSViewController {
    // Shared by all windows.
    static var cut: (change: Int, urls: [URL])?
    static var undoLog: [[(from: URL, to: URL)]] = []

    let table = FileTable(), tree: TreeController, pathBar = PathBar()
    let filter = NSSearchField(), status = NSTextField(labelWithString: ""), spinner = NSProgressIndicator()
    private(set) lazy var astroView = AstroView(frame: .zero)
    let icons = IconGrid(), preview = QLPreviewView(frame: .zero, style: .compact)!
    private var ownRibbon: Ribbon!
    var ribbon: Ribbon! { lead?.ribbon ?? ownRibbon }
    private lazy var relay = Relay(self)
    // Two folders side by side: the second has its own list, but shares ribbon and tree of the first.
    weak var lead: ExplorerViewController?
    private(set) var second: ExplorerViewController?
    private(set) var pending: URL?
    private let pair = NSSplitView(), main = FillView(Theme.window), stripe = FillView(Theme.accent)
    private var pairReady = false, focusWatch: NSKeyValueObservation?, filterWidth: NSLayoutConstraint!
    private(set) var secondActive = false { didSet { if secondActive != oldValue { activeChanged() } } }
    private var spare: [NSView] = []
    let narrowButton = FlatButton("", image: Theme.symbol("line.3.horizontal.decrease.circle", 15, Theme.text), target: nil, action: nil)
    var narrow = SearchFilter()
    private let split = NSSplitView(), listScroll = HoverScrollView(), iconScroll = HoverScrollView(), pageScroll = HoverScrollView()
    private(set) lazy var page = ComputerPage(self)
    private var splitReady = false, syncing = false
    private var found: [FileItem]?, searchId = 0, searchTimer: Timer?
    private(set) var searching = false
    var layout: Layout { didSet { defaults.set(layout.rawValue, forKey: "layout"); showLayout() } }
    static var recent: [URL] = []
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
    /// The page of This Mac lists places. They can be opened, but not moved, renamed or deleted from there.
    var isComputer: Bool { Files.isComputer(folder) }
    var canWrite: Bool { canTake && !isZip }
    /// Whether files can be copied from here.
    var canTake: Bool { !busy && !isComputer }
    /// Inside a zip file, which can be read but not changed.
    private(set) var isZip = false
    var isRemote: Bool { Remote.isRemote(folder) }
    /// For what works with files on this Mac only.
    var hasLocal: Bool { !isRemote && !isZip && !selection.isEmpty && !selection.contains { Remote.isRemote($0.url) } }
    /// For things that need a folder that exists.
    var realFolder: URL { isComputer ? URL(fileURLWithPath: "/", isDirectory: false) : folder }
    func place(_ item: FileItem) -> Place? { isComputer ? (tree.places + tree.saved + [Place.other]).first { $0.url.path == item.url.path } : nil }
    var showHidden: Bool { didSet { defaults.set(showHidden, forKey: "hidden") } }
    var sort: Sorting
    let promiseQueue = OperationQueue()
    /// Said in the status bar while a server or disk takes its time.
    var note: String? { didSet { guard isViewLoaded else { return }; note == nil ? (busy || searching ? () : spinner.stopAnimation(nil)) : spinner.startAnimation(nil); update() } }
    var connecting: Set<URL> = []
    var moveToTrash: (URL) throws -> Void = Operations.trash
    // Tests replace these.
    var mount: (URL) -> Network.Answer = { Network.mount($0) }
    var askAddress: (_ saved: [String]) -> String? = ExplorerViewController.showAddressDialog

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

    public convenience init(folder: URL? = nil, defaults: UserDefaults = .standard) { self.init(folder: folder, defaults: defaults, lead: nil) }
    init(folder: URL?, defaults: UserDefaults, lead: ExplorerViewController?) {
        self.defaults = defaults; self.lead = lead; tree = lead?.tree ?? TreeController(defaults: defaults)
        let last = defaults.string(forKey: "folder").map { URL(fileURLWithPath: $0, isDirectory: false) }
        self.folder = Files.clean(folder ?? last.flatMap { Files.isFolder($0) ? $0 : nil } ?? FileManager.default.homeDirectoryForCurrentUser)
        showHidden = defaults.bool(forKey: "hidden")
        layout = defaults.string(forKey: "layout").flatMap(Layout.init) ?? .details
        sort = Sorting(defaults.string(forKey: "sortKey") ?? "name", ascending: defaults.object(forKey: "sortUp") as? Bool ?? true) ?? Sorting()
        super.init(nibName: nil, bundle: nil)
        isZip = Zip.split(self.folder) != nil
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { watcher?.cancel(); NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self) }

    // MARK: Layout
    public override func loadView() {
        if lead == nil { ownRibbon = makeRibbon() }
        let nav = makeNav(), bottom = NSStackView(views: [status, spinner])
        split.isVertical = true; split.dividerStyle = .thin; split.delegate = self
        preview.isHidden = lead != nil || !defaults.bool(forKey: "preview")
        var parts: [(NSView, Float)] = [(makeList(), 200), (preview, 260)]
        if lead == nil { tree.scroll.isHidden = defaults.bool(forKey: "noTree"); parts.insert((tree.scroll, 260), at: 0) }
        for (i, p) in parts.enumerated() { split.addArrangedSubview(p.0); split.setHoldingPriority(.init(p.1), forSubviewAt: i) }
        status.font = .systemFont(ofSize: 12); status.textColor = Theme.dim; status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        bottom.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        func stack(_ bars: [NSView], in box: NSView) {
            var above = box.topAnchor
            for v in bars {
                v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v)
                NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor), v.topAnchor.constraint(equalTo: above)])
                above = v.bottomAnchor
            }
            above.constraint(equalTo: box.bottomAnchor).isActive = true
        }
        stack([nav, split, bottom], in: main)
        stripe.translatesAutoresizingMaskIntoConstraints = false; stripe.isHidden = true; main.addSubview(stripe)
        NSLayoutConstraint.activate([
            nav.heightAnchor.constraint(equalToConstant: 40), bottom.heightAnchor.constraint(equalToConstant: 24),
            stripe.topAnchor.constraint(equalTo: main.topAnchor), stripe.leadingAnchor.constraint(equalTo: main.leadingAnchor), stripe.trailingAnchor.constraint(equalTo: main.trailingAnchor), stripe.heightAnchor.constraint(equalToConstant: 2),
        ])
        guard lead == nil else { main.setFrameSize(NSSize(width: 420, height: 500)); view = main; return }
        pair.isVertical = true; pair.dividerStyle = .thin; pair.delegate = self; pair.addArrangedSubview(main)
        let root = FillView(Theme.window)
        stack([ribbon, pair, keyBar], in: root)
        keyHeight = keyBar.heightAnchor.constraint(equalToConstant: 0); keyHeight.isActive = true; showKeyBar()
        root.setFrameSize(NSSize(width: 1020, height: 660))
        view = root
    }

    private lazy var keyBar = FKeyBar { [unowned self] in self.active.run($0) }
    private var keyHeight: NSLayoutConstraint!
    @objc private func showKeyBar() { guard lead == nil, keyHeight != nil else { return }; keyHeight.constant = FKeys.showsBar ? 26 : 0; keyBar.isHidden = !FKeys.showsBar; ownRibbon.update() }
    @objc func toggleKeyBar(_ sender: Any?) { FKeys.showsBar.toggle() }
    @objc func chooseKeys(_ sender: Any?) { FKeySettings.shared.show() }

    private func makeRibbon() -> Ribbon {
        typealias B = Ribbon.Button
        let some = { [unowned self] in !self.active.selection.isEmpty }, free = { [unowned self] in !self.active.selection.isEmpty && self.active.canWrite }, here = { [unowned self] in self.active.hasLocal }
        let file = { [unowned self] in self.active.selection.first.map { !$0.isFolder && !$0.isPackage } ?? false && !self.active.isZip }
        let idle = { [unowned self] in self.active.canWrite }, paste = { [unowned self] in self.active.canPaste }
        let gold = NSColor.pair(0xD9981A, 0xFFD86B), blue = Theme.blue, dim = Theme.dim
        let home: [Ribbon.Group] = [
            .init(title: "Clipboard", parts: [
                .large(B(title: "Copy", symbol: "doc.on.doc", color: blue, tip: "Copy (⌘C)", action: #selector(copy(_:)), on: some)),
                .large(B(title: "Paste", symbol: "doc.on.clipboard", color: blue, tip: "Paste (⌘V)", action: #selector(self.paste(_:)), on: paste)),
                .small([B(title: "Cut", symbol: "scissors", color: blue, tip: "Cut (⌘X)", action: #selector(cut(_:)), on: free),
                        B(title: "Copy path", symbol: "text.quote", color: dim, tip: "Copy the path as text", action: #selector(copyPath(_:))),
                        B(title: "Paste shortcut", symbol: "arrowshape.turn.up.right", color: blue, tip: "Paste a link to the copied files", action: #selector(pasteShortcut(_:)), on: { [unowned self] in self.active.canPaste && !self.active.isRemote })]),
            ]),
            .init(title: "Organize", parts: [
                .large(B(title: "Move to", symbol: "folder.badge.gearshape", color: gold, tip: "Move to another folder", action: #selector(moveTo(_:)), menu: true, on: free)),
                .large(B(title: "Copy to", symbol: "folder.badge.person.crop", color: gold, tip: "Copy to another folder", action: #selector(copyTo(_:)), menu: true, on: { [unowned self] in !self.active.selection.isEmpty && self.active.canTake })),
                .large(B(title: "Delete", symbol: "xmark", color: Theme.red, tip: "Move to Trash (⌘⌫)", action: #selector(deleteItems(_:)), on: free)),
                .large(B(title: "Rename", symbol: "character.cursor.ibeam", color: blue, tip: "Rename", action: #selector(renameItem(_:)), on: free)),
                .large(B(title: "Undo", symbol: "arrow.uturn.backward", color: blue, tip: "Undo the last move or rename (⌘Z)", action: #selector(undo(_:)), on: { [unowned self] in !Self.undoLog.isEmpty && !self.active.busy })),
            ]),
            .init(title: "New", parts: [
                .large(B(title: "New folder", symbol: "folder.badge.plus", color: gold, tip: "New folder (⇧⌘N)", action: #selector(newFolder(_:)), on: idle)),
                .small([B(title: "Text file", symbol: "doc.badge.plus", color: dim, tip: "New text document", action: #selector(newTextFile(_:)), on: idle),
                        B(title: "Connect", symbol: "network", color: blue, tip: "Servers and network shares (⌘K for a new one)", action: #selector(connectMenu(_:)), menu: true)]),
            ]),
            .init(title: "Open", parts: [
                .large(B(title: "Properties", symbol: "info.circle", color: dim, tip: "Properties (⌘I)", action: #selector(properties(_:)))),
                .small([B(title: "Open", symbol: "arrow.up.forward.square", color: blue, tip: "Open (Return)", action: #selector(openSelection(_:)), on: some),
                        B(title: "Open with", symbol: "app.badge", color: blue, tip: "Choose an app", action: #selector(openWithMenu(_:)), menu: true, on: some),
                        B(title: "Edit", symbol: "square.and.pencil", color: blue, tip: "Edit a text file", action: #selector(editFile(_:)), on: file)]),
            ]),
            .init(title: "Select", parts: [
                .small([B(title: "Select all", symbol: "checklist", color: blue, tip: "Select all (⌘A)", action: #selector(selectAllItems(_:))),
                        B(title: "Select none", symbol: "square.dashed", color: blue, tip: "Select none", action: #selector(selectNone(_:))),
                        B(title: "Invert", symbol: "square.on.square.dashed", color: blue, tip: "Invert the selection", action: #selector(invertSelection(_:)))]),
            ]),
        ]
        let share: [Ribbon.Group] = [
            .init(title: "Send", parts: [
                .large(B(title: "Share", symbol: "square.and.arrow.up", color: blue, tip: "Share with an app", action: #selector(shareItems(_:)), on: here)),
                .large(B(title: "Email", symbol: "envelope", color: blue, tip: "New mail with these files", action: #selector(emailItems(_:)), on: here)),
                .large(B(title: "AirDrop", symbol: "dot.radiowaves.left.and.right", color: blue, tip: "Send with AirDrop", action: #selector(airDropItems(_:)), on: here)),
                .small((Send.whatsApp() == nil ? [] : [B(title: "WhatsApp", symbol: "bubble.left", color: blue, tip: "Copy these files and open WhatsApp, to paste them into a chat", action: #selector(whatsAppItems(_:)), on: here)])
                    + [B(title: "Mail app", symbol: "envelope.badge", color: dim, tip: "Choose the app that Email opens", action: #selector(mailAppMenu(_:)), menu: true)]),
            ]),
            .init(title: "Compress", parts: [
                .large(B(title: "Zip", symbol: "doc.zipper", color: gold, tip: "Put into a zip file", action: #selector(zipItems(_:)), on: { [unowned self] in self.active.hasLocal && self.active.canWrite })),
                .large(B(title: "Extract", symbol: "shippingbox", color: gold, tip: "Unpack into a new folder", action: #selector(unzipItems(_:)), on: { [unowned self] in self.active.canExtract })),
            ]),
        ]
        func view(_ l: Layout, _ title: String, _ symbol: String, _ a: Selector) -> Ribbon.Part {
            .large(B(title: title, symbol: symbol, color: blue, tip: title, action: a, lit: { [unowned self] in self.active.layout == l }))
        }
        let look: [Ribbon.Group] = [
            .init(title: "Panes", parts: [
                .large(B(title: "Navigation", symbol: "sidebar.left", color: blue, tip: "Show or hide the folder tree", action: #selector(toggleTree(_:)), lit: { [unowned self] in !self.tree.scroll.isHidden })),
                .large(B(title: "Preview", symbol: "sidebar.right", color: blue, tip: "Show or hide the preview", action: #selector(togglePreview(_:)), lit: { [unowned self] in !self.active.preview.isHidden })),
                .large(B(title: "Two folders", symbol: "rectangle.split.2x1", color: blue, tip: "Two folders side by side (⇧⌘D)", action: #selector(togglePair(_:)), lit: { [unowned self] in self.second != nil })),
                .small([B(title: "Compare sides", symbol: "arrow.left.arrow.right", color: blue, tip: "Mark what is new or different on each side", action: #selector(compareSides(_:)), on: { [unowned self] in self.second != nil }),
                        B(title: "Key bar", symbol: "keyboard", color: dim, tip: "Show F1 to F12 along the bottom", action: #selector(toggleKeyBar(_:)), lit: { FKeys.showsBar }),
                        B(title: "Set keys…", symbol: "slider.horizontal.3", color: dim, tip: "Choose what F1 to F12 do", action: #selector(chooseKeys(_:)))]),
            ]),
            .init(title: "Layout", parts: [
                view(.large, "Large icons", "square.grid.2x2", #selector(largeIcons(_:))), view(.medium, "Medium icons", "square.grid.3x3", #selector(mediumIcons(_:))),
                view(.details, "Details", "list.bullet", #selector(details(_:))),
            ]),
            .init(title: "Current view", parts: [
                .large(B(title: "Sort by", symbol: "arrow.up.arrow.down", color: blue, tip: "Sort by", action: #selector(sortMenu(_:)), menu: true)),
                .small([B(title: "Fit columns", symbol: "arrow.left.and.right", color: dim, tip: "Make all columns fit their contents", action: #selector(fitColumns(_:)), on: { [unowned self] in self.active.layout == .details }),
                        B(title: "Columns", symbol: "tablecells", color: dim, tip: "Choose the columns, also for the headers of FITS and XISF images", action: #selector(columnsMenu(_:)), menu: true, on: { [unowned self] in self.active.layout == .details && !self.active.isComputer }),
                        B(title: "Refresh", symbol: "arrow.clockwise", color: dim, tip: "Refresh (⌘R)", action: #selector(refresh(_:)))]),
            ]),
            .init(title: "Disk", parts: [
                .large(B(title: "Folder sizes", symbol: "chart.bar.xaxis", color: blue, tip: "What takes the space in this folder, largest first", action: #selector(folderSizes(_:)))),
            ]),
            .init(title: "Show/hide", parts: [
                .large(B(title: "Hidden items", symbol: "eye", color: blue, tip: "Show or hide hidden items (⇧⌘.)", action: #selector(toggleHidden(_:)), lit: { [unowned self] in self.active.showHidden })),
            ]),
        ]
        let r = Ribbon(file: #selector(fileMenu(_:)), target: relay, tabs: [("Home", home), ("Share", share), ("View", look)])
        r.isFolded = defaults.bool(forKey: "folded")
        r.onFold = { [unowned self] in self.defaults.set($0, forKey: "folded") }
        return r
    }

    private func makeNav() -> NSView {
        func arrow(_ symbol: String, _ name: String, _ tip: String, _ action: Selector, _ on: @escaping () -> Bool) -> NSView {
            let b = FlatButton("", image: Theme.symbol(symbol, symbol == "chevron.down" ? 9 : 14, Theme.text, canvas: NSSize(width: 18, height: 18)), target: self, action: action)
            b.toolTip = tip; b.setAccessibilityLabel(name); b.refusesFirstResponder = true
            b.widthAnchor.constraint(equalToConstant: symbol == "chevron.down" ? 18 : 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            buttons.append((b, on)); return b
        }
        pathBar.drops = self
        pathBar.onOpen = { [unowned self] in self.open($0) }
        pathBar.onTyped = { [unowned self] in self.typed($0) }
        filter.font = Theme.font
        filter.target = self; filter.action = #selector(filterChanged(_:)); filter.sendsSearchStringImmediately = true; filter.delegate = self
        // Left out side by side, where there is little room: the keyboard and the ribbon do the same.
        spare = [arrow("chevron.down", "Recent locations", "Recent locations", #selector(historyMenu(_:))) { !Self.recent.isEmpty }, arrow("arrow.clockwise", "Refresh", "Refresh (F5)", #selector(refresh(_:))) { true }]
        spare.forEach { $0.isHidden = lead != nil }
        let views: [NSView?] = [
            arrow("arrow.left", "Back", "Back (⌥←)", #selector(goBack(_:))) { [unowned self] in !self.back.isEmpty },
            arrow("arrow.right", "Forward", "Forward (⌥→)", #selector(goForward(_:))) { [unowned self] in !self.forward.isEmpty },
            spare[0],
            arrow("arrow.up", "Up", "Up one folder (Backspace)", #selector(goUp(_:))) { [unowned self] in !self.isComputer },
            pathBar,
            spare[1],
            filter, narrowButton,
            lead == nil ? nil : arrow("xmark", "Close this side", "Close this side (⇧⌘D)", #selector(togglePair(_:))) { true },
        ]
        let bar = NSStackView(views: views.compactMap { $0 })
        bar.spacing = 2; bar.setCustomSpacing(8, after: bar.arrangedSubviews[3])
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        pathBar.heightAnchor.constraint(equalToConstant: 28).isActive = true
        filterWidth = filter.widthAnchor.constraint(equalToConstant: lead == nil ? 200 : 84); filterWidth.priority = .init(700); filterWidth.isActive = true
        // In a narrow window the search field gives way before the address bar does.
        let address = pathBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 80); address.priority = .init(720); address.isActive = true
        filter.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true; filter.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        narrowButton.target = self; narrowButton.action = #selector(narrowMenu(_:)); narrowButton.refusesFirstResponder = true; narrowButton.setAccessibilityLabel("Search filters")
        narrowButton.widthAnchor.constraint(equalToConstant: 28).isActive = true; narrowButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        buttons.append((narrowButton, { [unowned self] in !self.isComputer }))
        return bar
    }

    private func makeList() -> NSView {
        for (key, title, width) in [("name", "Name", 320.0), ("where", "Folder", 200), ("date", "Date modified", 150), ("type", "Type", 170), ("size", "Size", 85)] {
            let c = NSTableColumn(identifier: .init(key))
            c.title = title; c.width = width; c.minWidth = 50; c.maxWidth = 2000
            if key == "where" { c.isHidden = true } else { c.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true) }
            if key == "size" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.style = .plain; table.rowHeight = 24; table.intercellSpacing = NSSize(width: 8, height: 0)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.backgroundColor = Theme.window; table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false; table.verticalMotionCanBeginDrag = true
        table.sortDescriptors = [NSSortDescriptor(key: sort.name, ascending: sort.ascending)]
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(doubleClick(_:))
        table.registerForDraggedTypes(DragTypes.all)
        table.onKey = { [unowned self] in self.key($0) }
        table.setAccessibilityLabel("Files")
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; table.menu = menu
        if defaults === UserDefaults.standard { table.autosaveName = "files"; table.autosaveTableColumns = true }
        let header = ColumnHeader(frame: table.headerView?.frame ?? NSRect(x: 0, y: 0, width: 100, height: 28)); header.make = { [unowned self] in self.makeColumnsMenu() }; table.headerView = header
        NotificationCenter.default.addObserver(self, selector: #selector(showColumns), name: Self.columnsChanged, object: nil)
        let scroll = listScroll
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.window; scroll.borderType = .noBorder
        message.textColor = Theme.dim; message.font = Theme.font; message.isHidden = true; message.isSelectable = false
        message.translatesAutoresizingMaskIntoConstraints = false
        let flow = NSCollectionViewFlowLayout()
        flow.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8); flow.minimumInteritemSpacing = 4; flow.minimumLineSpacing = 6
        icons.collectionViewLayout = flow; icons.dataSource = self; icons.delegate = self
        icons.isSelectable = true; icons.allowsMultipleSelection = true; icons.allowsEmptySelection = true; icons.backgroundColors = [Theme.window]
        icons.register(IconItem.self, forItemWithIdentifier: IconItem.id); icons.registerForDraggedTypes(DragTypes.all)
        icons.setAccessibilityLabel("Files")
        for grid in [icons, page.grid] {
        grid.onKey = { [unowned self] in self.key($0) }
        grid.onOpen = { [unowned self] in self.openRow($0) }
        grid.onMenu = { [unowned self] i in
            if let i = i { if !self.table.selectedRowIndexes.contains(i) { self.table.selectRowIndexes([i], byExtendingSelection: false) } } else { self.table.deselectAll(nil) }
            return self.table.menu
        }
        }
        pageScroll.documentView = page.grid; pageScroll.hasVerticalScroller = true; pageScroll.autohidesScrollers = true
        pageScroll.backgroundColor = Theme.window; pageScroll.borderType = .noBorder
        iconScroll.documentView = icons; iconScroll.hasVerticalScroller = true; iconScroll.autohidesScrollers = true
        iconScroll.backgroundColor = Theme.window; iconScroll.borderType = .noBorder
        let box = NSView()
        for v in [scroll, iconScroll, pageScroll] {
            v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v)
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: box.topAnchor), v.bottomAnchor.constraint(equalTo: box.bottomAnchor), v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor)])
        }
        box.addSubview(message)
        NSLayoutConstraint.activate([
            message.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 46), message.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 18),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 460), message.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -18),
        ])
        return box
    }

    // MARK: Layout of files, and the panes beside them
    var listView: NSView { isComputer ? page.grid : layout == .details ? table : icons }
    func focusList() { view.window?.makeFirstResponder(listView) }
    private func showLayout() {
        listScroll.isHidden = isComputer || layout != .details; iconScroll.isHidden = isComputer || layout == .details; pageScroll.isHidden = !isComputer
        if layout != .details { (icons.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize = NSSize(width: layout.iconSize + (layout == .large ? 30 : 52), height: layout.iconSize + 46) }
        icons.reloadData(); page.reload(); syncIcons(); focusList(); ribbon?.update()
    }
    private func syncIcons() {
        guard !syncing else { return }
        if isComputer { syncing = true; page.grid.selectionIndexPaths = Set(table.selectedRowIndexes.compactMap(page.path)); syncing = false; return }
        guard layout != .details else { return }
        syncing = true; icons.selectionIndexPaths = Set(table.selectedRowIndexes.map { IndexPath(item: $0, section: 0) }); syncing = false
    }
    func iconsPicked() {
        guard !syncing else { return }
        syncing = true; table.selectRowIndexes(IndexSet(isComputer ? page.grid.selectionIndexPaths.compactMap(page.row) : icons.selectionIndexPaths.map(\.item)), byExtendingSelection: false); syncing = false
        update()
    }
    @objc func details(_ sender: Any?) { layout = .details }
    @objc func mediumIcons(_ sender: Any?) { layout = .medium }
    @objc func largeIcons(_ sender: Any?) { layout = .large }
    @objc func toggleTree(_ sender: Any?) {
        if let l = lead { l.toggleTree(sender); return }
        tree.scroll.isHidden.toggle(); defaults.set(tree.scroll.isHidden, forKey: "noTree")
        placeDividers(); ribbon?.update()
    }
    @objc func togglePreview(_ sender: Any?) {
        preview.isHidden.toggle(); if lead == nil { defaults.set(!preview.isHidden, forKey: "preview") }
        placeDividers(); update()
    }
    @objc func fitColumns(_ sender: Any?) {
        for (i, c) in table.tableColumns.enumerated() where !c.isHidden {
            let texts = items.prefix(2000).map { text(of: $0, in: c.identifier.rawValue) } + [c.title + "  "]
            let widest = texts.map { ($0 as NSString).size(withAttributes: [.font: Theme.font]).width }.max() ?? 80
            table.tableColumns[i].width = min(900, widest + (i == 0 ? 40 : 14))
        }
    }
    /// The tree has no width yet, or lost it while the view was in no window. By hand it cannot get that narrow.
    private var needsDividers: Bool { !placing && split.bounds.width > 300 && (!splitReady || lead == nil && !tree.scroll.isHidden && tree.scroll.frame.width < 100) }
    private var placing = false
    private func placeDividers() {
        placing = true; defer { placing = false }
        splitReady = false; split.adjustSubviews()
        let tree_ = defaults.double(forKey: "treeWidth"), side = defaults.double(forKey: "previewWidth")
        if lead == nil, !tree.scroll.isHidden { split.setPosition(tree_ > 0 ? tree_ : 230, ofDividerAt: 0) }
        if !preview.isHidden { split.setPosition(split.bounds.width - (side > 0 ? side : 280), ofDividerAt: lead == nil ? 1 : 0) }
        splitReady = true
    }
    public override func viewDidLayout() {
        super.viewDidLayout()
        if needsDividers { placeDividers() }
        placeSides()
        tree.fit()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        if lead == nil { wireTree() }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            ws.addObserver(self, selector: #selector(disksChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowActive(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(transfersChanged), name: Transfers.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serverGone(_:)), name: Remote.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serversListed), name: Network.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serverFile(_:)), name: Checkout.sent, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showKeyBar), name: FKeys.changed, object: nil)
        showLayout(); load(select: nil, keep: false)
        if let u = pending { pending = nil; addSecond(u) }
    }
    private func wireTree() {
        tree.drops = self; tree.showHidden = showHidden
        tree.onOpen = { [unowned self] in self.active.open($0, focusList: false) }
        tree.isOpen = { [unowned self] in self.active.folder.path == $0.path }
        tree.onEject = { [unowned self] in self.eject($0) }
        tree.onMenu = { [unowned self] in self.fillTreeMenu($0, $1) }
        tree.onNode = { [unowned self] in
            switch $0.kind {
            case .server(let s): self.connect(s)
            case .saved(let url): self.connect(url)
            case .connect: self.connectToServer(nil)
            default: break
            }
        }
    }
    public override func viewDidAppear() {
        super.viewDidAppear()
        guard lead == nil else { return }
        // Whichever side has the keyboard is the one that ribbon, tree and menus act on.
        focusWatch = view.window?.observe(\.firstResponder) { [weak self] w, _ in self?.focusMoved(w.firstResponder) }
        showTitle(); active.focusList()
    }
    public override func viewWillDisappear() { super.viewWillDisappear(); focusWatch = nil }

    // MARK: Two folders side by side
    var active: ExplorerViewController { if let l = lead { return l.active }; return secondActive ? second ?? self : self }
    var isActive: Bool { active === self }
    var partner: ExplorerViewController? { lead ?? second }
    var both: [ExplorerViewController] { let l = lead ?? self; return [l] + (l.second.map { [$0] } ?? []) }
    /// The folder of the other side, also while this tab was not looked at yet.
    var otherFolder: URL? { get { second?.folder ?? pending } set { if isViewLoaded { newValue.map(addSecond) } else { pending = newValue } } }

    @objc func togglePair(_ sender: Any?) {
        if let l = lead { l.togglePair(sender); return }
        if second != nil { removeSecond() } else { addSecond(folder); secondActive = true }
        active.focusList()
    }
    @objc func otherSide(_ sender: Any?) { partner?.focusList() }
    private func addSecond(_ url: URL) {
        guard second == nil else { return }
        let v = ExplorerViewController(folder: url, defaults: defaults, lead: self)
        v.ask = ask; v.moveToTrash = moveToTrash; v.mount = mount; v.askAddress = askAddress
        second = v; addChild(v); pairReady = false; filterWidth.constant = 84; spare.forEach { $0.isHidden = true }; pathBar.isShort = true; v.pathBar.isShort = true; showPlaceholder()
        pair.addArrangedSubview(v.view); placeSides(); view.needsLayout = true; markSide(); showTitle()
    }
    private func placeSides() {
        guard let s = second, pair.bounds.width > 300 else { return }
        // The limits of a split view count only for its divider, not when the window gets smaller.
        if pairReady, s.view.frame.width < 334, pair.bounds.width >= 665 { pair.setPosition(pair.bounds.width - 335 - pair.dividerThickness, ofDividerAt: 0) }
        guard !pairReady else { return }
        pairReady = true
        // The tree belongs to the left side, so both lists get the same room.
        let all = pair.bounds.size, t = tree.scroll.isHidden ? 0 : tree.scroll.frame.width, left = min(all.width - 335, max(330, t + (all.width - t) / 2)).rounded()
        main.frame = NSRect(x: 0, y: 0, width: left, height: all.height)
        s.view.frame = NSRect(x: left + pair.dividerThickness, y: 0, width: all.width - left - pair.dividerThickness, height: all.height)
        pair.adjustSubviews(); pair.setPosition(left, ofDividerAt: 0)
    }
    private func removeSecond() {
        guard let v = second else { return }
        if v.renaming != nil { view.window?.makeFirstResponder(nil) }
        secondActive = false; second = nil; v.lead = nil
        v.view.removeFromSuperview(); v.removeFromParent()
        filterWidth.constant = 200; spare.forEach { $0.isHidden = false }; pathBar.isShort = false; showPlaceholder(); pair.adjustSubviews(); markSide(); showTitle(); ribbon?.update()
    }
    private func focusMoved(_ r: NSResponder?) {
        guard let s = second, let v = r as? NSView else { return }
        if v.isDescendant(of: s.view) { secondActive = true } else if v.isDescendant(of: main), !v.isDescendant(of: tree.scroll) { secondActive = false }
    }
    private func activeChanged() {
        guard isViewLoaded else { return }
        markSide(); tree.reveal(Zip.outside(active.folder)); showTitle(); ribbon?.update()
        if QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible { p.updateController() }
    }
    private func markSide() { for v in both { v.stripe.isHidden = second == nil || !v.isActive } }

    @objc private func disksChanged() {
        if lead == nil { tree.reloadPlaces() }
        if !Files.isFolder(folder) { open(FileManager.default.homeDirectoryForCurrentUser) } else if isComputer { reloadSoon() }
    }
    @objc private func serverGone(_ note: Notification) { if let k = note.object as? String, Remote.split(folder)?.server.key == k { goHome(nil) } else if isComputer { reloadSoon() } }
    @objc private func serversListed() { if isComputer { reloadSoon() } }
    @objc private func serverFile(_ note: Notification) { if note.object as? String == folder.path { reloadSoon() } }
    @objc private func windowActive(_ note: Notification) { if note.object as? NSWindow === view.window { reloadSoon() } }

    // MARK: Going to folders
    /// Without the servers that are not connected: there is nothing there yet to work with.
    var selection: [FileItem] { isComputer ? picked.filter { place($0)?.address == nil } : picked }
    var picked: [FileItem] { table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil } }

    func open(_ url: URL, select: [String]? = nil, focusList: Bool = true) {
        let url = Files.clean(url)
        if url.path != folder.path { back.append(folder); forward = [] }
        show(url, select: select, focusList: focusList)
    }
    private func show(_ url: URL, select: [String]? = nil, focusList: Bool = true) {
        let same = url.path == folder.path, wasComputer = isComputer
        folder = url; isZip = Zip.split(url) != nil
        if wasComputer != isComputer { showLayout() }
        if !same { clearSearch() } else if isSearching { search(after: 0) }
        if !isComputer { Self.recent.removeAll { $0.path == url.path }; Self.recent.insert(url, at: 0) }; Self.recent = Array(Self.recent.prefix(12))
        defaults.set(Zip.lasting(url).path, forKey: "folder")
        load(select: select, keep: same)
        if focusList { self.focusList() }
    }
    @objc func goBack(_ sender: Any?) { if let u = back.popLast() { forward.append(folder); show(u) } }
    @objc func goForward(_ sender: Any?) { if let u = forward.popLast() { back.append(folder); show(u) } }
    @objc func goUp(_ sender: Any?) {
        if isComputer { return }
        let root = Place.root(of: folder, in: tree.places)
        if root.inComputer, root.url.path == folder.path { open(Files.computer, select: [root.title]); return }
        if isRemote, root.url.path == folder.path { open(Files.computer); return }
        if let o = Zip.origin(folder), o.local.path == folder.path { open(Files.parent(o.origin), select: [o.origin.lastPathComponent]); return }
        if folder.path != "/" { open(Files.parent(folder), select: [folder.lastPathComponent]) }
    }
    @objc func goHome(_ sender: Any?) { open(FileManager.default.homeDirectoryForCurrentUser) }
    @objc func goComputer(_ sender: Any?) { open(Files.computer) }
    @objc func typePath(_ sender: Any?) { pathBar.edit() }
    @objc func findInFolder(_ sender: Any?) { view.window?.makeFirstResponder(filter) }

    func typed(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { focusList(); return }
        if let server = Network.address(text) { connect(server); return }
        let url = Files.typed(text, in: folder)
        if Remote.isRemote(url) {
            let ask = self.ask; note = "Looking…"
            DispatchQueue.global(qos: .userInitiated).async {
                let found = Result { try Remote.item(url) }
                DispatchQueue.main.async { [weak self] in
                    self?.note = nil
                    switch found {
                    case .success(let i?): i.isFolder ? self?.open(url) : self?.open(Files.parent(url), select: [url.lastPathComponent])
                    case .success(nil): _ = ask("Cannot find “\(text)”.", "Check the spelling and try again.", ["OK"], false); self?.pathBar.edit(text: text)
                    case .failure(let e): self?.report("Cannot open “\(text)”.", e)
                    }
                }
            }
            return
        }
        if Files.isFolder(url), !NSWorkspace.shared.isFilePackage(atPath: url.path) { open(url) }
        else if Operations.exists(url) { open(Files.parent(url), select: [url.lastPathComponent]) }
        else { _ = ask("Cannot find “\(text)”.", "Check the spelling and try again.", ["OK"], false); pathBar.edit(text: text) }
    }

    /// Reads the folder in the background; `select` names what to select once it is there.
    private func load(select: [String]?, keep: Bool) {
        loadId += 1
        let id = loadId, dir = folder, saved = defaults; isLoading = !keep
        if !keep { forgetHeaders(); all = []; items = []; table.reloadData(); icons.reloadData(); page.reload(); message.isHidden = true; table.scroll(.zero) }
        showPlaceholder()
        showTitle()
        pathBar.show(dir, root: Place.root(of: dir, in: tree.places))
        watch(dir); update()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Files.isComputer(dir) ? Place.page(saved).map(\.item) : Files.list(dir) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, id == self.loadId else { return }
                self.isLoading = false
                if self.renaming != nil { self.reloadSoon(); return }
                switch result {
                case .success(let list): self.all = list; self.failedToRead = false; self.message.stringValue = ""
                case .failure(let error): self.all = []; self.failedToRead = true; self.message.stringValue = Self.explain(error)
                }
                self.arrange(select: select)
                if keep { self.tree.refresh(current: Zip.outside(self.active.folder)) } else if self.isActive, !(self.failedToRead && Remote.isRemote(dir)) { self.tree.reveal(Zip.outside(dir)) }
            }
        }
    }
    private func showPlaceholder() { filter.placeholderString = pathBar.isShort ? "Find" : "Search \(folder.path == "/" ? "this disk" : Files.title(folder))" }
    /// The whole path, and what stands before it.
    private(set) var tabTitle = "", tabIcon: NSImage?
    var onTitle: () -> Void = {}
    func showTitle() {
        if let l = lead { l.showTitle(); return }
        func root(_ u: URL) -> Place { Place.root(of: u, in: tree.places) }
        func short(_ u: URL) -> String { let r = root(u); return r.url.path == u.path ? Remote.isRemote(u) ? Files.title(u) : r.title : u.lastPathComponent }
        if let other = otherFolder {
            tabTitle = "\(short(folder))  |  \(short(other))"; tabIcon = Theme.symbol("rectangle.split.2x1", 13, Theme.blue)
        } else {
            tabTitle = isComputer ? short(folder) : Remote.text(folder); tabIcon = root(folder).url.path == folder.path ? root(folder).icon : Zip.split(folder)?.path == "" ? Place.zipIcon : Theme.folder
        }
        onTitle()
        guard isViewLoaded, let w = view.window else { return }
        w.title = "\(short(active.folder)) — Simple Explorer" + (Updater.version.isEmpty ? "" : " " + Updater.version)
    }
    func arrange(select: [String]? = nil) {
        let paths = Set(select?.map { Files.child(folder, $0).path } ?? picked.map(\.url.path))
        if !isRemote { found = found?.filter { Operations.exists($0.url) } }
        table.tableColumn(withIdentifier: .init("where"))?.isHidden = found == nil
        let text = filter.stringValue.trimmingCharacters(in: .whitespaces)
        items = isComputer ? all.filter { text.isEmpty || $0.name.localizedStandardContains(text) } // in the order of the tree
            : Files.arrange(found ?? all, by: sort, showHidden: showHidden, filter: text, narrow: narrow)
        showColumns(); table.reloadData(); icons.reloadData(); page.reload()
        let rows = IndexSet(items.indices.filter { paths.contains(items[$0].url.path) || isComputer && select?.contains(items[$0].name) == true })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        syncIcons()
        if select != nil, let first = rows.first {
            table.scrollRowToVisible(first)
            if layout != .details, !isComputer { icons.layoutSubtreeIfNeeded(); icons.scrollToItems(at: [IndexPath(item: first, section: 0)], scrollPosition: .nearestHorizontalEdge) }
        }
        let failed = !message.stringValue.isEmpty && message.tag == 0 && all.isEmpty && message.stringValue.isEmpty == false && failedToRead
        if !failed { message.stringValue = !isSearching ? Self.empty : searching ? "Searching…" : "No items match your search." }
        message.isHidden = !items.isEmpty
        update()
    }
    let headers: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 4; q.qualityOfService = .userInitiated; return q }()
    var headersAsked: Set<String> = [], headerTimer: Timer?
    private var failedToRead = false, isLoading = false, glance: Timer?, refused: Set<String> = []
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

    // MARK: Search. The open folder answers at once, the folders below it follow.
    // Relative paths keep results below the folder as it was opened, also through a link.
    @objc func filterChanged(_ sender: Any?) { stopSearch(); arrange(); if isSearching { search(after: 0.3) } }
    var isSearching: Bool { narrow.isOn || !filter.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }
    @objc func narrowMenu(_ sender: Any?) { drop(narrow.menu(self, #selector(narrowPicked(_:))), below: sender) }
    @objc func narrowPicked(_ i: NSMenuItem) { if let f = i.representedObject as? SearchFilter { narrow = f; showNarrow(); filterChanged(nil) } }
    private func showNarrow() {
        narrowButton.isLit = narrow.isOn; narrowButton.toolTip = narrow.isOn ? "Only: " + narrow.words : "Search by kind, date or size"
    }
    private func stopSearch() { searchId += 1; searchTimer?.invalidate(); found = nil; if searching { searching = false; spinner.stopAnimation(nil) } }
    func clearSearch() { filter.stringValue = ""; narrow = SearchFilter(); showNarrow(); stopSearch() }
    private func search(after delay: TimeInterval) {
        guard !isComputer else { return }
        searchId += 1; searchTimer?.invalidate()
        let id = searchId, dir = folder, narrow = self.narrow, isZip = self.isZip, hidden = showHidden, text = filter.stringValue.trimmingCharacters(in: .whitespaces)
        searching = true; spinner.startAnimation(nil); update()
        searchTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            DispatchQueue.global(qos: .userInitiated).async {
                var hits: [FileItem] = [], shown = Date(), stop = false
                func send(_ done: Bool) {
                    let list = hits
                    DispatchQueue.main.sync {
                        guard let self = self, id == self.searchId else { stop = true; return }
                        if done { self.searching = false; if !self.busy { self.spinner.stopAnimation(nil) } }
                        if self.renaming == nil { self.found = list; self.arrange() }
                    }
                }
                func full() -> Bool { stop || hits.count >= 5000 }
                if Remote.isRemote(dir) || isZip {
                    Remote.search(dir, hidden: hidden, stop: full) { i in
                        if text.isEmpty || i.name.localizedStandardContains(text), narrow.matches(i) { hits.append(i) }
                        if Date().timeIntervalSince(shown) > 0.4 { shown = Date(); send(false) }
                    }
                    if !stop { send(true) }
                    return
                }
                var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants, .producesRelativePathURLs]
                if !hidden { options.insert(.skipsHiddenFiles) }
                let walk = FileManager.default.enumerator(at: Files.real(dir), includingPropertiesForKeys: nil, options: options)
                while !full() {
                    guard let url = autoreleasepool(invoking: { walk?.nextObject() as? URL }) else { break }
                    if text.isEmpty || url.lastPathComponent.localizedStandardContains(text) {
                        let i = Files.item(Files.child(dir, url.relativePath)); if narrow.matches(i) { hits.append(i) }
                    }
                    if Date().timeIntervalSince(shown) > 0.4 { shown = Date(); send(false) }
                }
                if !stop { send(true) }
            }
        }
    }
    @objc func toggleHidden(_ sender: Any?) {
        let on = !showHidden
        for v in both { v.showHidden = on; if v.isViewLoaded { v.arrange() } }
        tree.showHidden = on; tree.refresh(current: Zip.outside(active.folder))
    }

    /// Follows changes that other apps make in the open folder.
    private func watch(_ dir: URL) {
        watcher?.cancel(); watcher = nil
        if Remote.isRemote(dir) { return }
        let fd = Darwin.open(Zip.split(dir)?.archive.path ?? dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        w.setEventHandler { [weak self] in self?.reloadSoon() }
        w.setCancelHandler { close(fd) }
        w.resume(); watcher = w
    }
    func reloadSoon() {
        // A server that did not answer is asked again only by hand: each time it may ask for the password.
        // While that question is open, its window coming and going must not lead to the next one.
        let waits = { [unowned self] in self.isRemote && (self.failedToRead || self.isLoading) }
        guard reloadTimer == nil, !waits() else { return }
        reloadTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.reloadTimer = nil
            // Renaming would lose what was typed, and work reloads when it ends.
            if self.renaming == nil && !self.busy && !waits() { self.load(select: nil, keep: true) }
        }
    }

    // MARK: Status
    func setBusy(_ on: Bool) { busy = on; on || note != nil ? spinner.startAnimation(nil) : spinner.stopAnimation(nil); update() }

    func update() {
        for (b, on) in buttons { b.isEnabled = on() }
        ribbon?.update()
        if !preview.isHidden {
            let one = selection.count == 1 ? local(selection[0]) : nil
            let sky = one != nil && selection.count == 1 && AstroFile.isOne(selection[0])
            if sky, astroView.superview == nil { astroView.most = 2400; astroView.frame = preview.bounds; astroView.autoresizingMask = [.width, .height]; preview.addSubview(astroView) }
            astroView.isHidden = !sky; astroView.show(sky ? one : nil)
            let other = sky ? nil : one
            if (preview.previewItem as? NSURL) as URL? != other { preview.previewItem = other.map { $0 as NSURL } }
        }
        updateQuickLook(); showStatus()
    }
    /// The file as it can be shown on this Mac; from a server it is fetched first, unless it is large.
    func local(_ i: FileItem) -> URL? {
        guard Files.isAway(i.url) else { return i.url }
        if let u = Checkout.shared.ready(i) { return u }
        glance?.invalidate(); glance = nil
        guard !i.isFolder, let n = i.size, n < (AstroFile.isOne(i) ? 150_000_000 : 30_000_000), !refused.contains(i.url.path) else { return nil }
        // Not for each file that the arrow keys pass by.
        glance = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            Checkout.shared.get(i, quiet: true) { r in if case .failure = r { self?.refused.insert(i.url.path) }; if self?.selection.contains(i) == true { self?.update() } }
        }
        return nil
    }
    @objc private func transfersChanged() { showStatus() }
    private func showStatus() {
        guard !busy else { return }
        let s = selection, away = found == nil ? all.count - items.count : 0
        func count(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
        var text = count(items.count) + (away > 0 ? " (\(away) not shown)" : "")
        if !s.isEmpty {
            text += "     \(count(s.count)) selected"
            let size = s.compactMap(\.size).reduce(0, &+)
            if size > 0 { text += "     " + Self.size(size) }
        }
        if isZip { text += "     Zip file, read only" }
        if searching { text += "     Searching…" }
        if let w = Transfers.shared.words { text += "     " + w }
        if isLoading, let s = Remote.split(folder)?.server { text = Remote.isOpen(folder) ? "Reading…" : "Connecting to \(s.host)…" }
        status.stringValue = note ?? text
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
            cell.imageView?.image = item.isFolder ? place(item)?.icon ?? Theme.folder : Kinds.icon(item.url)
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
        label.textField?.stringValue = text(of: item, in: id.rawValue)
        return label
    }
    func text(of item: FileItem, in column: String) -> String {
        switch column {
        case "name": return item.name
        case "date": return item.modified.map(Self.date.string) ?? ""
        case "type": return item.type + (item.isLink ? " (link)" : "")
        case "size": return item.size.map(Self.size) ?? ""
        case _ where column.hasPrefix(Self.astro): return AstroFile.isOne(item) ? AstroIndex.known(item).map { AstroIndex.text(String(column.dropFirst(Self.astro.count)), $0) } ?? "" : ""
        default:
            let dir = Files.parent(item.url).path
            return dir == folder.path ? "" : String(dir.dropFirst(folder.path == "/" ? 1 : folder.path.count + 1))
        }
    }
    public func tableView(_ v: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let d = v.sortDescriptors.first, let new = d.key.flatMap({ Sorting($0, ascending: d.ascending) }) else { return }
        sort = new
        defaults.set(new.name, forKey: "sortKey"); defaults.set(d.ascending, forKey: "sortUp")
        arrange()
    }
    public func tableViewSelectionDidChange(_ note: Notification) { if !syncing { syncIcons(); update() } }
    public func tableView(_ v: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        column?.identifier.rawValue == "name" ? items[row].name : nil
    }

    func dragged(_ i: FileItem) -> NSPasteboardWriting { if Files.isAway(i.url) { return RemotePromise.make(i) }; return i.url as NSURL }
    // Dragging out hands over real files, so Finder, Mail and other apps accept them.
    public func tableView(_ v: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard renaming == nil, !isComputer else { return nil }
        return dragged(items[row])
    }
    public func tableView(_ v: NSTableView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        // Dropped on the Trash in the Dock.
        if operation == .delete, !isZip { trash(DragTypes.files(session.draggingPasteboard)) } else { reloadSoon() }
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
    static let all: [NSPasteboard.PasteboardType] = [.fileURL, RemotePromise.kind] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
    static func files(_ p: NSPasteboard) -> [URL] {
        RemotePromise.read(p) + (p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map { Files.clean(($0 as NSURL).filePathURL ?? $0) }
    }
    static func promises(_ p: NSPasteboard) -> [NSFilePromiseReceiver] {
        p.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
    }
}

extension ExplorerViewController: DropHandler {
    /// Moves on the same disk and copies to another one. Option always copies, Command always moves.
    func dropOperation(_ info: NSDraggingInfo, to dir: URL) -> NSDragOperation {
        guard !busy, !Files.isComputer(dir), Zip.split(dir) == nil else { return [] }
        let files = DragTypes.files(info.draggingPasteboard), mask = info.draggingSourceOperationMask
        guard let first = files.first else { return DragTypes.promises(info.draggingPasteboard).isEmpty || !mask.contains(.copy) ? [] : .copy }
        if files.contains(where: { $0.path == dir.path || Place.contains($0, dir) }) { return [] }
        let here = files.allSatisfy { Files.parent($0).path == dir.path }
        let canCopy = mask.contains(.copy), canMove = (mask.contains(.move) || mask.contains(.generic)) && !files.contains(where: Zip.isInside)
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

extension ExplorerViewController: NSSplitViewDelegate {
    public func splitView(_ v: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { v === pair ? 330 : lead == nil && i == 0 ? 110 : p + 200 }
    public func splitView(_ v: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { v === pair ? p - 335 : p - (lead == nil && i == 0 ? 200 : 120) }
    public func splitView(_ v: NSSplitView, shouldAdjustSizeOfSubview sub: NSView) -> Bool { sub !== tree.scroll && sub !== preview }
    public func splitViewDidResizeSubviews(_ note: Notification) {
        tree.fit()
        // Only a drag of the divider carries its index.
        // The view may get its size after viewDidLayout, and then the tree would stay without a width.
        if needsDividers, note.object as? NSSplitView === split { DispatchQueue.main.async { [weak self] in if let s = self, s.needsDividers { s.placeDividers(); s.tree.fit() } } }
        guard lead == nil, note.object as? NSSplitView === split, note.userInfo?["NSSplitViewDividerIndex"] != nil, NSApp.currentEvent?.type == .leftMouseDragged else { return }
        if !tree.scroll.isHidden { defaults.set(Double(tree.scroll.frame.width), forKey: "treeWidth") }
        if !preview.isHidden { defaults.set(Double(preview.frame.width), forKey: "previewWidth") }
    }
}

/// Passes what the ribbon does to the side that is active.
final class Relay: NSObject {
    private unowned let owner: ExplorerViewController
    init(_ owner: ExplorerViewController) { self.owner = owner }
    override func responds(to s: Selector!) -> Bool { super.responds(to: s) || owner.responds(to: s) }
    override func forwardingTarget(for s: Selector!) -> Any? { owner.active }
}
