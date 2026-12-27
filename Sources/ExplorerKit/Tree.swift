import AppKit

/// A starting point of the tree: the home folder, iCloud Drive or a disk.
struct Place {
    let title: String
    let url: URL
    let icon: NSImage?

    static func all() -> [Place] {
        let home = Files.clean(FileManager.default.homeDirectoryForCurrentUser)
        var out = [Place(title: home.lastPathComponent, url: home, icon: Theme.symbol("house.fill", 13, Theme.blue))]
        let cloud = Files.child(home, "Library/Mobile Documents/com~apple~CloudDocs")
        if Files.isFolder(cloud) { out.append(Place(title: "iCloud Drive", url: cloud, icon: Theme.symbol("icloud.fill", 12, Theme.blue))) }
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: .skipHiddenVolumes) ?? []
        for disk in disks.sorted(by: { $0.path.count < $1.path.count }) {
            let name = (try? disk.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? disk.lastPathComponent
            out.append(Place(title: name, url: Files.clean(disk), icon: Theme.symbol("internaldrive.fill", 12, Theme.dim)))
        }
        return out
    }

    /// The place that a folder belongs to: the deepest one above it.
    static func root(of url: URL, in places: [Place]) -> Place {
        places.filter { contains($0.url, url) }.max { $0.url.path.count < $1.url.path.count }
            ?? Place(title: "/", url: URL(fileURLWithPath: "/"), icon: Theme.symbol("internaldrive.fill", 12, Theme.dim))
    }
    static func contains(_ dir: URL, _ url: URL) -> Bool {
        dir.path == "/" || url.path == dir.path || url.path.hasPrefix(dir.path + "/")
    }
}

final class TreeNode {
    let title: String, url: URL, icon: NSImage?
    var children: [TreeNode]?
    init(_ title: String, _ url: URL, _ icon: NSImage?) { self.title = title; self.url = url; self.icon = icon }

    /// Reads the folders below, keeping the nodes that are still there so that they stay open.
    func load(showHidden: Bool) {
        let old = Dictionary((children ?? []).map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        let items = (try? Files.list(url)) ?? []
        children = Files.arrange(items.filter(\.isFolder), by: Sorting(), showHidden: showHidden, filter: "")
            .map { old[$0.url.path] ?? TreeNode($0.name, $0.url, Theme.folder) }
    }
}

final class TreeController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outline = NSOutlineView(), scroll = NSScrollView()
    var onOpen: (URL) -> Void = { _ in }
    weak var drops: DropHandler?
    var showHidden = false
    private(set) var places: [Place] = []
    private(set) var roots: [TreeNode] = []
    private var quiet = false

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("tree"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column); outline.outlineTableColumn = column
        outline.headerView = nil; outline.rowHeight = 24; outline.intercellSpacing = .zero
        outline.indentationPerLevel = 14; outline.style = .plain; outline.backgroundColor = Theme.window
        outline.dataSource = self; outline.delegate = self
        outline.registerForDraggedTypes(DragTypes.all)
        outline.setAccessibilityLabel("Folders")
        scroll.documentView = outline; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = true; scroll.backgroundColor = Theme.window; scroll.borderType = .noBorder
        reloadPlaces()
        if let home = roots.first { quietly { outline.expandItem(home) } }
    }

    private func quietly(_ body: () -> Void) { let was = quiet; quiet = true; body(); quiet = was }

    func reloadPlaces() {
        places = Place.all()
        let old = Dictionary(roots.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        roots = places.map { old[$0.url.path] ?? TreeNode($0.title, $0.url, $0.icon) }
        quietly { outline.reloadData() }
    }

    /// Reads the open folders again, after files changed.
    func refresh(current: URL) {
        func visit(_ n: TreeNode) {
            guard n.children != nil else { return }
            if outline.isItemExpanded(n) { n.load(showHidden: showHidden); n.children?.forEach(visit) } else { n.children = nil }
        }
        roots.forEach(visit)
        quietly { outline.reloadData() }
        reveal(current)
    }

    func reveal(_ url: URL) {
        let root = Place.root(of: url, in: places)
        guard var node = roots.first(where: { $0.url.path == root.url.path }) else { return }
        quietly {
            while node.url.path != url.path {
                if node.children == nil { node.load(showHidden: showHidden) }
                guard let next = node.children?.first(where: { Place.contains($0.url, url) }) else { break }
                outline.expandItem(node); node = next
            }
            // A folder that the tree does not show, such as a hidden one, marks nothing.
            guard node.url.path == url.path else { outline.deselectAll(nil); return }
            let row = outline.row(forItem: node)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
        }
    }

    // MARK: Outline view
    func outlineView(_ v: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? TreeNode else { return roots.count }
        if n.children == nil { n.load(showHidden: showHidden) }
        return n.children!.count
    }
    func outlineView(_ v: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { (item as? TreeNode)?.children?[i] ?? roots[i] }
    // Not read ahead: that would make macOS ask for access to folders nobody opened.
    func outlineView(_ v: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? TreeNode)?.children?.isEmpty != true }
    func outlineView(_ v: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { HoverRow() }
    func outlineView(_ v: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? TreeNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("node")
        let cell = v.makeView(withIdentifier: id, owner: nil) as? NameCell ?? NameCell(id: id)
        cell.textField?.stringValue = n.title; cell.imageView?.image = n.icon
        return cell
    }
    func outlineViewSelectionDidChange(_ note: Notification) {
        guard !quiet, let n = outline.item(atRow: outline.selectedRow) as? TreeNode else { return }
        onOpen(n.url)
    }
    func outlineView(_ v: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex i: Int) -> NSDragOperation {
        guard let n = item as? TreeNode else { return [] }
        v.setDropItem(n, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return drops?.dropOperation(info, to: n.url) ?? []
    }
    func outlineView(_ v: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex: Int) -> Bool {
        guard let n = item as? TreeNode else { return false }
        return drops?.performDrop(info, to: n.url) ?? false
    }
}
