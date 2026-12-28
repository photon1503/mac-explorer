import AppKit

/// A starting point of the tree: a folder or disk of this Mac, or a cloud drive.
struct Place {
    let title: String
    let url: URL
    let symbol: String
    var color = Theme.blue
    /// Shown below This Mac, as Windows does with This PC. Cloud drives stand beside it.
    var inComputer = true
    var isDisk = false, isShare = false, canEject = false
    /// Of a server that was used before and is not connected now.
    var address: URL?

    var icon: NSImage? { Theme.symbol(symbol, 12, color, canvas: NSSize(width: 18, height: 16)) }
    func picture(_ side: CGFloat) -> NSImage? { Theme.symbol(symbol, side * 0.62, color, canvas: NSSize(width: side, height: side)) }
    static let computer = Place(title: Files.computer.lastPathComponent, url: Files.computer, symbol: "desktopcomputer", inComputer: false)

    /// The row on the page of This Mac.
    var item: FileItem {
        let v = try? url.resourceValues(forKeys: isDisk ? [.volumeTotalCapacityKey, .volumeAvailableCapacityKey] : [.contentModificationDateKey])
        let type = isShare ? "Network share" : isDisk ? "Disk" : "File folder"
        var used: Double?, space: String?
        if isDisk, let all = v?.volumeTotalCapacity, all > 0, let free = v?.volumeAvailableCapacity {
            used = 1 - Double(free) / Double(all)
            space = "\(ExplorerViewController.size(Int64(free))) free of \(ExplorerViewController.size(Int64(all)))"
        }
        if let a = address { return FileItem(url: url, name: title, isFolder: true, isPackage: false, isLink: false, isHidden: false, size: nil, modified: nil, type: a == Self.other.address ? "Shared folder or SSH server" : a.absoluteString, space: a == Self.other.address ? "Shared folder or SSH" : "Not connected") }
        if Remote.isRemote(url) { return FileItem(url: url, name: title, isFolder: true, isPackage: false, isLink: false, isHidden: false, size: nil, modified: nil, type: "SSH server", space: "Connected") }
        return FileItem(url: url, name: title, isFolder: true, isPackage: false, isLink: false, isHidden: false, size: nil, modified: isDisk ? nil : v?.contentModificationDate, type: type + (space.map { ", " + $0 } ?? ""), used: used, space: space)
    }

    static func all() -> [Place] {
        let home = Files.clean(FileManager.default.homeDirectoryForCurrentUser)
        var out: [Place] = []
        for (name, symbol) in [("Desktop", "menubar.dock.rectangle"), ("Documents", "doc.text.fill"), ("Downloads", "arrow.down.circle.fill"),
                               ("Movies", "film.fill"), ("Music", "music.note"), ("Pictures", "photo.fill")] {
            let url = Files.child(home, name)
            if Files.isFolder(url) { out.append(Place(title: name, url: url, symbol: symbol)) }
        }
        out.append(Place(title: home.lastPathComponent, url: home, symbol: "house.fill"))
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsLocalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []
        for disk in disks.sorted(by: { $0.path.count < $1.path.count }) {
            let v = try? disk.resourceValues(forKeys: keys), url = Files.clean(disk)
            let far = v?.volumeIsLocal == false, own = url.path == "/" || !url.path.hasPrefix("/Volumes/")
            let loose = far || v?.volumeIsEjectable == true || v?.volumeIsRemovable == true || v?.volumeIsInternal == false
            out.append(Place(title: v?.volumeLocalizedName ?? disk.lastPathComponent, url: url,
                             symbol: far ? "externaldrive.connected.to.line.below.fill" : loose ? "externaldrive.fill" : "internaldrive.fill",
                             color: far ? Theme.blue : Theme.dim, isDisk: true, isShare: far, canEject: loose && !own))
        }
        let cloud = Files.child(home, "Library/Mobile Documents/com~apple~CloudDocs")
        if Files.isFolder(cloud) { out.append(Place(title: "iCloud Drive", url: cloud, symbol: "icloud.fill", inComputer: false)) }
        // Google Drive, OneDrive, Nextcloud, Dropbox and others.
        let store = Files.child(home, "Library/CloudStorage")
        for name in clouds((try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []) {
            out.append(Place(title: name.title, url: Files.child(store, name.folder), symbol: "cloud.fill", inComputer: false))
        }
        return out + Remote.servers.map(server)
    }
    static func server(_ s: Server) -> Place { Place(title: s.key, url: Remote.url(s), symbol: "server.rack", color: Theme.blue, inComputer: false, isShare: true, canEject: true) }

    /// One look for each kind of server, connected or not.
    static func symbol(_ address: URL) -> String { Server(address) != nil ? "server.rack" : "externaldrive.connected.to.line.below.fill" }
    static let other = Place(title: "Connect to server…", url: URL(fileURLWithPath: "/saved:new", isDirectory: false), symbol: "plus.circle", isShare: true, address: URL(string: "new:")!)
    static let zipIcon = Theme.symbol("doc.zipper", 12, NSColor.pair(0xD9981A, 0xFFD86B), canvas: NSSize(width: 18, height: 16))
    /// The servers used before, without those that are connected and so among `places` already.
    static func saved(_ d: UserDefaults, _ places: [Place]) -> [Place] {
        func share(_ u: URL) -> String { (u.host ?? "").lowercased() + "/" + (u.path.split(separator: "/").first?.lowercased() ?? "") }
        let open = Set(Remote.servers), mounted = Set(places.filter { $0.isShare && $0.isDisk }.compactMap { Network.source(of: $0.url) }.map(share))
        return Network.saved(d).filter { u in
            if let s = Server(u) { return !open.contains(s) }
            return !mounted.contains(share(u)) && !(share(u).hasSuffix("/") && mounted.contains { $0.hasPrefix(share(u)) })
        }.map { u in
            Place(title: Network.title(u), url: URL(fileURLWithPath: "/saved:" + u.absoluteString.replacingOccurrences(of: "/", with: "|"), isDirectory: false), symbol: symbol(u), color: Theme.dim, inComputer: false, isShare: true, address: u)
        }
    }
    /// What the page of This Mac shows.
    static func page(_ d: UserDefaults) -> [Place] { let here = all(); return here.filter { $0.inComputer || Remote.isRemote($0.url) } + saved(d, here) + [other] }

    /// "GoogleDrive-name@example.com" is shown as "Google Drive"; the account only where there are several.
    static func clouds(_ folders: [String]) -> [(folder: String, title: String)] {
        let known = ["GoogleDrive": "Google Drive", "ProtonDrive": "Proton Drive"]
        let all = folders.filter { !$0.hasPrefix(".") }.sorted().map { f -> (String, String, String) in
            let p = f.split(separator: "-", maxSplits: 1).map(String.init)
            return (f, known[p[0]] ?? p[0], p.count > 1 ? p[1] : "")
        }
        return all.map { a in (a.0, all.filter { $0.1 == a.1 }.count > 1 && !a.2.isEmpty ? "\(a.1) (\(a.2))" : a.1) }
    }

    /// The place that a folder belongs to: the deepest one above it.
    static func root(of url: URL, in places: [Place]) -> Place {
        if Files.isComputer(url) { return computer }
        if let s = Remote.split(url)?.server { return server(s) }
        if let o = Zip.origin(url) { return Place(title: o.origin.lastPathComponent, url: o.local, symbol: "doc.zipper", color: NSColor.pair(0xD9981A, 0xFFD86B), inComputer: false) }
        return places.filter { contains($0.url, url) }.max { $0.url.path.count < $1.url.path.count }
            ?? Place(title: "/", url: URL(fileURLWithPath: "/"), symbol: "internaldrive.fill", color: Theme.dim, isDisk: true)
    }
    static func contains(_ dir: URL, _ url: URL) -> Bool {
        dir.path == "/" || url.path == dir.path || url.path.hasPrefix(dir.path + "/")
    }
}

final class TreeNode {
    enum Kind { case folder, computer, network, server(NetService), saved(URL), connect }
    let title: String, url: URL, icon: NSImage?, kind: Kind
    var canEject = false, isLoading = false
    var children: [TreeNode]?
    init(_ title: String, _ url: URL, _ icon: NSImage?, _ kind: Kind = .folder) { self.title = title; self.url = url; self.icon = icon; self.kind = kind }
    /// An entry below Network, which is no folder.
    convenience init(_ title: String, _ symbol: String, _ color: NSColor, _ kind: Kind) {
        self.init(title, URL(string: "network:")!, Theme.symbol(symbol, 12, color), kind)
    }
    var isFolder: Bool { if case .folder = kind { return true }; return false }
    var isComputer: Bool { if case .computer = kind { return true }; return false }
    var isNetwork: Bool { if case .network = kind { return true }; return false }

    /// Takes over the folders found, keeping the nodes that are still there so that they stay open.
    func fill(_ items: [FileItem], showHidden: Bool) {
        let old = Dictionary((children ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        children = Files.arrange(items.filter(\.isFolder), by: Sorting(), showHidden: showHidden, filter: "")
            .map { old[$0.url.path] ?? TreeNode($0.name, $0.url, Theme.folder) }
    }
}

final class TreeController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let outline = NSOutlineView(), scroll = HoverScrollView()
    var onOpen: (URL) -> Void = { _ in }, onNode: (TreeNode) -> Void = { _ in }, onEject: (URL) -> Void = { _ in }
    var onMenu: (NSMenu, TreeNode) -> Void = { _, _ in }
    weak var drops: DropHandler?
    var showHidden = false
    private let defaults: UserDefaults
    private(set) var places: [Place] = [], saved: [Place] = []
    /// Whether this is the folder that the list shows.
    var isOpen: (URL) -> Bool = { _ in true }
    private(set) var roots: [TreeNode] = []
    let computer = TreeNode(Place.computer.title, Files.computer, Place.computer.icon, .computer)
    let network = TreeNode("Network", "network", Theme.blue, .network)
    private var quiet = false, revealId = 0, shown: URL?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
        let column = NSTableColumn(identifier: .init("tree"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column); outline.outlineTableColumn = column
        outline.autoresizesOutlineColumn = false; outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.headerView = nil; outline.rowHeight = 24; outline.intercellSpacing = .zero
        outline.indentationPerLevel = 14; outline.style = .plain; outline.backgroundColor = Theme.window
        outline.dataSource = self; outline.delegate = self
        outline.target = self; outline.action = #selector(clicked(_:))
        outline.registerForDraggedTypes(DragTypes.all)
        outline.setAccessibilityLabel("Folders")
        let menu = NSMenu(); menu.delegate = self; outline.menu = menu
        scroll.documentView = outline; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = true; scroll.backgroundColor = Theme.window; scroll.borderType = .noBorder
        reloadPlaces()
        NotificationCenter.default.addObserver(self, selector: #selector(networkChanged), name: Network.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serversChanged), name: Remote.changed, object: nil)
        quietly { outline.expandItem(computer) }
    }
    deinit { NotificationCenter.default.removeObserver(self) }

    /// The one column is always as wide as the pane.
    func fit() { let c = outline.tableColumns[0], w = scroll.contentSize.width; if w > 40, abs(c.width - w) > 0.5 { c.width = w } }

    private func quietly(_ body: () -> Void) { let was = quiet; quiet = true; body(); quiet = was }

    func reloadPlaces() {
        places = Place.all(); saved = Place.saved(defaults, places)
        let old = Dictionary(tops.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        let nodes = places.map { p -> (Place, TreeNode) in
            let n = old[p.url.path].flatMap { $0.title == p.title ? $0 : nil } ?? TreeNode(p.title, p.url, p.icon)
            n.canEject = p.canEject
            return (p, n)
        }
        computer.children = nodes.filter(\.0.inComputer).map(\.1)
        roots = [computer] + nodes.filter { !$0.0.inComputer }.map(\.1) + saved.map { TreeNode($0.title, $0.url, $0.icon, .saved($0.address!)) } + [TreeNode(Place.other.title, "plus.circle", Theme.blue, .connect), network]
        fillNetwork()
        quietly { outline.reloadData() }
        if let shown = shown { reveal(shown, scroll: false) }
    }

    @objc private func serversChanged() { reloadPlaces() }

    /// The places, below This Mac and beside it.
    var tops: [TreeNode] { (computer.children ?? []) + roots.filter(\.isFolder) }

    // MARK: Network
    private func fillNetwork() {
        let finder = ServerFinder.shared
        network.children = finder.servers.map { TreeNode($0.name, "desktopcomputer", Theme.blue, .server($0)) }
        if network.children!.isEmpty { network.children = [finder.isLooking ? TreeNode("Searching…", "magnifyingglass", Theme.dim, .connect) : TreeNode("No servers found", "questionmark.circle", Theme.dim, .connect)] }
    }
    @objc private func networkChanged() {
        if Place.saved(defaults, places).map(\.address) != saved.map(\.address) { reloadPlaces(); return }
        fillNetwork(); quietly { outline.reloadItem(network, reloadChildren: true) }
    }
    func outlineViewItemWillExpand(_ note: Notification) {
        if (note.userInfo?["NSObject"] as? TreeNode)?.isNetwork == true { ServerFinder.shared.start(); fillNetwork() }
    }
    /// Network entries act on a click only: moving over them with the arrow keys must not connect.
    @objc private func clicked(_ sender: Any?) {
        guard let n = outline.item(atRow: outline.clickedRow) as? TreeNode, !n.isComputer else { return }
        // Inside a zip file the folder that it is in stays marked, and a click on it leads out.
        if n.isFolder { if !isOpen(n.url) { onOpen(n.url) }; return }
        if n.isNetwork { outline.isItemExpanded(n) ? outline.collapseItem(n) : outline.expandItem(n) } else { onNode(n) }
    }
    func outlineView(_ v: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let n = item as? TreeNode else { return false }
        return n.isFolder || n.isComputer
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let n = outline.item(atRow: outline.clickedRow) as? TreeNode { onMenu(menu, n) }
    }
    @objc private func ejectClicked(_ sender: NSView) { if let n = outline.item(atRow: outline.row(for: sender)) as? TreeNode { onEject(n.url) } }

    // MARK: Reading folders, always in the background: a share can take its time
    private func read(_ urls: [URL], _ done: @escaping ([String: [FileItem]]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Dictionary(urls.compactMap { u in Remote.isRemote(u) && !Remote.isOpen(u) ? nil : (try? Files.list(u)).map { (u.path, $0) } }, uniquingKeysWith: { a, _ in a })
            DispatchQueue.main.async { done(found) }
        }
    }
    private func load(_ n: TreeNode) {
        guard !n.isLoading else { return }
        n.isLoading = true
        read([n.url]) { [weak self] found in
            n.isLoading = false
            guard let self = self, n.children == nil else { return }
            n.fill(found[n.url.path] ?? [], showHidden: self.showHidden)
            self.quietly { self.outline.reloadItem(n, reloadChildren: true) }
            if let shown = self.shown, Place.contains(n.url, shown) { self.reveal(shown, scroll: false) }
        }
    }

    /// Reads the open folders again, after files changed.
    func refresh(current: URL) {
        var open: [TreeNode] = []
        func visit(_ n: TreeNode) {
            guard n.isFolder, n.children != nil else { return }
            if outline.isItemExpanded(n) { open.append(n); n.children?.forEach(visit) } else { n.children = nil }
        }
        tops.forEach(visit)
        read(open.map(\.url)) { [weak self] found in
            guard let self = self else { return }
            for n in open { if let items = found[n.url.path] { n.fill(items, showHidden: self.showHidden) } }
            self.quietly { self.outline.reloadData() }
            // The folder stays marked, but the tree stays where it was scrolled to.
            self.reveal(self.shown ?? current, scroll: false)
        }
    }

    func reveal(_ url: URL, scroll: Bool = true) {
        revealId += 1; shown = url
        if Files.isComputer(url) {
            quietly { outline.selectRowIndexes([outline.row(forItem: computer)], byExtendingSelection: false) }
            return
        }
        let id = revealId, root = Place.root(of: url, in: places)
        guard let top = tops.first(where: { $0.url.path == root.url.path }) else { return }
        // Folders on the way that were not read yet.
        var node: TreeNode? = top, at = top.url, unread: [URL] = []
        for part in url.path.dropFirst(top.url.path.count).split(separator: "/") {
            if node?.children == nil { unread.append(at) }
            at = Files.child(at, String(part)); node = node?.children?.first { $0.url.path == at.path }
        }
        if unread.isEmpty { mark(url, below: top, [:], scroll); return }
        read(unread) { [weak self] found in if let self = self, id == self.revealId { self.mark(url, below: top, found, scroll) } }
    }
    private func mark(_ url: URL, below top: TreeNode, _ found: [String: [FileItem]], _ scroll: Bool) {
        var node = top
        quietly {
            if scroll, outline.parent(forItem: top) != nil || computer.children?.contains(where: { $0 === top }) == true { outline.expandItem(computer) }
            while node.url.path != url.path {
                if node.children == nil {
                    guard let items = found[node.url.path] else { break }
                    node.fill(items, showHidden: showHidden); outline.reloadItem(node, reloadChildren: true)
                }
                guard let next = node.children?.first(where: { Place.contains($0.url, url) }) else { break }
                // A folder that was closed by hand stays closed when files change.
                if scroll { outline.expandItem(node) }
                node = next
            }
            // A folder that the tree does not show, such as a hidden one, marks nothing.
            let row = node.url.path == url.path ? outline.row(forItem: node) : -1
            guard row >= 0 else { outline.deselectAll(nil); return }
            outline.selectRowIndexes([row], byExtendingSelection: false)
            if scroll { outline.scrollRowToVisible(row) }
        }
    }

    // MARK: Outline view
    func outlineView(_ v: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? TreeNode else { return roots.count }
        if n.children == nil, n.isFolder { load(n) }
        return n.children?.count ?? 0
    }
    func outlineView(_ v: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { (item as? TreeNode)?.children?[i] ?? roots[i] }
    // Not read ahead: that would make macOS ask for access to folders nobody opened.
    func outlineView(_ v: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? TreeNode else { return false }
        return (n.isFolder || n.isNetwork || n.isComputer) && n.children?.isEmpty != true
    }
    func outlineView(_ v: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { HoverRow() }
    func outlineView(_ v: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? TreeNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("node")
        let cell = v.makeView(withIdentifier: id, owner: nil) as? NameCell ?? NameCell(id: id)
        cell.textField?.stringValue = n.title; cell.imageView?.image = n.icon; cell.canEject = n.canEject; cell.eject.toolTip = Remote.isRemote(n.url) ? "Disconnect" : "Eject"
        cell.eject.target = self; cell.eject.action = #selector(ejectClicked(_:))
        if case .saved(let url) = n.kind { cell.toolTip = url.absoluteString } else { cell.toolTip = n.isFolder ? Remote.text(n.url) : nil }
        return cell
    }
    func outlineViewSelectionDidChange(_ note: Notification) {
        guard !quiet, let n = outline.item(atRow: outline.selectedRow) as? TreeNode, n.isFolder || n.isComputer else { return }
        onOpen(n.url)
    }
    func outlineView(_ v: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex i: Int) -> NSDragOperation {
        guard let n = item as? TreeNode, n.isFolder else { return [] }
        v.setDropItem(n, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return drops?.dropOperation(info, to: n.url) ?? []
    }
    func outlineView(_ v: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex: Int) -> Bool {
        guard let n = item as? TreeNode, n.isFolder else { return false }
        return drops?.performDrop(info, to: n.url) ?? false
    }
}
