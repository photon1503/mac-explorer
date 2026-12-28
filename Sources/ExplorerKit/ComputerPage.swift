import AppKit

/// The page of This Mac: folders, disks with a bar for the space used, and connected shares.
final class ComputerPage: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let grid = IconGrid()
    private unowned let owner: ExplorerViewController
    /// Title of each group, and the rows of the list that belong to it.
    private(set) var groups: [(title: String, rows: [Int])] = []

    init(_ owner: ExplorerViewController) {
        self.owner = owner
        super.init()
        let flow = NSCollectionViewFlowLayout()
        flow.itemSize = NSSize(width: 238, height: 60); flow.headerReferenceSize = NSSize(width: 100, height: 34)
        flow.sectionInset = NSEdgeInsets(top: 2, left: 16, bottom: 8, right: 12); flow.minimumInteritemSpacing = 4; flow.minimumLineSpacing = 4
        grid.collectionViewLayout = flow; grid.dataSource = self; grid.delegate = self
        grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.allowsEmptySelection = true; grid.backgroundColors = [Theme.window]
        grid.register(TileItem.self, forItemWithIdentifier: TileItem.id)
        grid.register(GroupHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: GroupHeader.id)
        grid.registerForDraggedTypes(DragTypes.all); grid.setAccessibilityLabel("This Mac")
        grid.rowOf = { [unowned self] in self.row($0) }
    }
    func reload() {
        func rows(_ belongs: (Place?) -> Bool) -> [Int] { owner.items.indices.filter { belongs(owner.place(owner.items[$0])) } }
        groups = !owner.isComputer ? [] : [
            ("Folders", rows { $0?.isDisk != true && $0?.isShare != true }), ("Devices and drives", rows { $0?.isDisk == true && $0?.isShare == false }), ("Network locations", rows { $0?.isShare == true }),
        ].filter { !$0.1.isEmpty }
        grid.reloadData()
    }
    func row(_ p: IndexPath) -> Int? { groups.indices.contains(p.section) && groups[p.section].rows.indices.contains(p.item) ? groups[p.section].rows[p.item] : nil }
    func path(_ row: Int) -> IndexPath? {
        for (s, g) in groups.enumerated() { if let i = g.rows.firstIndex(of: row) { return IndexPath(item: i, section: s) } }
        return nil
    }

    func numberOfSections(in v: NSCollectionView) -> Int { groups.count }
    func collectionView(_ v: NSCollectionView, numberOfItemsInSection s: Int) -> Int { groups[s].rows.count }
    func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt p: IndexPath) -> NSCollectionViewItem {
        let cell = v.makeItem(withIdentifier: TileItem.id, for: p)
        if let r = row(p), owner.items.indices.contains(r) { (cell as? TileItem)?.show(owner.items[r], owner.place(owner.items[r])?.picture(44)) }
        return cell
    }
    func collectionView(_ v: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at p: IndexPath) -> NSView {
        let h = v.makeSupplementaryView(ofKind: kind, withIdentifier: GroupHeader.id, for: p)
        (h as? GroupHeader)?.label.stringValue = "\(groups[p.section].title) (\(groups[p.section].rows.count))"
        return h
    }
    func collectionView(_ v: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { owner.iconsPicked() }
    func collectionView(_ v: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { owner.iconsPicked() }
    func collectionView(_ v: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool { false }

    // Files can be dropped on a folder or disk, but not on the page.
    private func target(_ p: IndexPath?) -> URL? { p.flatMap(row).flatMap { owner.items.indices.contains($0) ? owner.items[$0].url : nil } }
    func collectionView(_ v: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let p = v.indexPathForItem(at: v.convert(info.draggingLocation, from: nil)), let url = target(p) else { return [] }
        proposedIndexPath.pointee = p as NSIndexPath; dropOperation.pointee = .on
        return owner.dropOperation(info, to: url)
    }
    func collectionView(_ v: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        target(indexPath).map { owner.performDrop(info, to: $0) } ?? false
    }
}

private final class GroupHeader: NSView {
    static let id = NSUserInterfaceItemIdentifier("group")
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        let line = FillView(Theme.line)
        label.font = .systemFont(ofSize: 14); label.textColor = NSColor.pair(0x1E3287, 0x8FB8FF)
        for v in [label, line] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            line.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            line.centerYAnchor.constraint(equalTo: label.centerYAnchor), line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// How full a disk is; red when less than a tenth is free.
final class SpaceBar: NSView {
    var used = 0.0 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.pair(0xE6E6E6, 0x333333).setFill(); bounds.fill()
        (used > 0.9 ? NSColor.pair(0xDA2626, 0xE5484D) : NSColor.pair(0x26A0DA, 0x3AA0DD)).setFill()
        NSRect(x: 0, y: 0, width: bounds.width * min(max(used, 0), 1), height: bounds.height).fill()
        NSColor.pair(0xBCBCBC, 0x5A5A5A).setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}

private final class TileItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    private let bar = SpaceBar(), detail = NSTextField(labelWithString: "")
    override func loadView() {
        let back = IconBack(), icon = NSImageView(), name = NSTextField(labelWithString: "")
        icon.imageScaling = .scaleProportionallyDown; icon.unregisterDraggedTypes()
        name.font = Theme.font; name.textColor = Theme.text; name.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 11); detail.textColor = Theme.dim; detail.lineBreakMode = .byTruncatingTail
        bar.heightAnchor.constraint(equalToConstant: 13).isActive = true
        let text = NSStackView(views: [name, bar, detail]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
        for v in [icon, text] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        for v in [name, detail] { v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 6), icon.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 48), icon.heightAnchor.constraint(equalToConstant: 48),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), text.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -8),
            text.centerYAnchor.constraint(equalTo: back.centerYAnchor), bar.widthAnchor.constraint(equalTo: text.widthAnchor),
        ])
        view = back; imageView = icon; textField = name
    }
    override var isSelected: Bool { didSet { (view as? IconBack)?.isSelected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { (view as? IconBack)?.isTarget = highlightState == .asDropTarget } }
    override func prepareForReuse() { super.prepareForReuse(); (view as? IconBack)?.isOver = false }
    func show(_ item: FileItem, _ picture: NSImage?) {
        imageView?.image = picture; textField?.stringValue = item.name; view.toolTip = item.space == nil || item.used != nil ? Remote.text(item.url) : item.type
        bar.isHidden = item.used == nil; bar.used = item.used ?? 0
        detail.isHidden = item.space == nil; detail.stringValue = item.space ?? ""
        view.setAccessibilityLabel(item.name + (item.space.map { ", " + $0 } ?? ""))
    }
}
