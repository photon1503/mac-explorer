import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum Layout: String {
    case details, medium, large
    var iconSize: CGFloat { self == .large ? 96 : 48 }
}

/// The files as icons. The table behind it stays the owner of the selection.
final class IconGrid: NSCollectionView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onOpen: (Int) -> Void = { _ in }
    var onMenu: (Int?) -> NSMenu? = { _ in nil }
    var rowOf: (IndexPath) -> Int? = { $0.item }
    private func index(_ e: NSEvent) -> Int? { indexPathForItem(at: convert(e.locationInWindow, from: nil)).flatMap(rowOf) }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let i = index(event) { onOpen(i) } else { super.mouseDown(with: event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { window?.makeFirstResponder(self); return onMenu(index(event)) }
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : [.copy, .move, .link, .generic, .delete]
    }
}

final class IconBack: NSView, Hovers {
    var isSelected = false { didSet { needsDisplay = true } }
    var isTarget = false { didSet { needsDisplay = true } }
    var isOver = false { didSet { if isOver != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { pointerCame() }
    override func mouseExited(with event: NSEvent) { isOver = false }
    override func draw(_ dirtyRect: NSRect) {
        guard isSelected || isTarget || isOver else { return }
        (isSelected || isTarget ? Theme.selected : Theme.hover).setFill(); bounds.fill()
        if isSelected || isTarget { (isTarget ? Theme.accent : Theme.selectedEdge).setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke() }
    }
}

final class IconItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("icon")
    private var url: URL?, size: NSLayoutConstraint!, request: QLThumbnailGenerator.Request?, ticket: AstroPicture.Ticket?

    override func loadView() {
        let back = IconBack(), icon = NSImageView(), label = NSTextField(wrappingLabelWithString: "")
        icon.imageScaling = .scaleProportionallyUpOrDown; icon.unregisterDraggedTypes()
        label.font = .systemFont(ofSize: 12); label.textColor = Theme.text; label.alignment = .center
        label.isSelectable = false; label.maximumNumberOfLines = 2; label.lineBreakMode = .byCharWrapping; label.cell?.truncatesLastVisibleLine = true
        for v in [icon, label] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        size = icon.heightAnchor.constraint(equalToConstant: 48)
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: back.topAnchor, constant: 6), icon.centerXAnchor.constraint(equalTo: back.centerXAnchor),
            size, icon.widthAnchor.constraint(equalTo: icon.heightAnchor),
            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 4), label.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -4), label.bottomAnchor.constraint(lessThanOrEqualTo: back.bottomAnchor, constant: -2),
        ])
        view = back; imageView = icon; textField = label
    }
    override var isSelected: Bool { didSet { (view as? IconBack)?.isSelected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { (view as? IconBack)?.isTarget = highlightState == .asDropTarget } }
    override func prepareForReuse() { super.prepareForReuse(); stop(); (view as? IconBack)?.isOver = false }
    private func stop() { if let r = request { QLThumbnailGenerator.shared.cancel(r) }; request = nil; url = nil; ticket?.isOff = true; ticket = nil }

    func show(_ item: FileItem, size side: CGFloat, dimmed: Bool, picture: NSImage? = nil) {
        stop(); url = item.url; size.constant = side
        textField?.stringValue = item.name; textField?.isEditable = false; view.toolTip = item.name
        imageView?.alphaValue = dimmed ? 0.4 : item.isHidden ? 0.6 : 1
        if item.isFolder { imageView?.image = picture ?? Theme.folder(side); return }
        let icon = Kinds.icon(item.url).copy() as! NSImage; icon.size = NSSize(width: side, height: side)
        imageView?.image = icon
        if AstroFile.isOne(item), !Files.isAway(item.url) { ticket = AstroPicture.icon(item, side) { [weak self] p in if self?.url == item.url { self?.imageView?.image = p } }; return }
        // Pictures, films and PDFs show themselves; a page of text would be blank at this size.
        guard !Files.isAway(item.url), let type = UTType(filenameExtension: item.url.pathExtension), [UTType.image, .movie, .pdf].contains(where: type.conforms) else { return }
        let r = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: side, height: side), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        request = r
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async { if self?.url == item.url { self?.imageView?.image = image } }
        }
    }
}

extension ExplorerViewController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    public func collectionView(_ v: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    public func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = v.makeItem(withIdentifier: IconItem.id, for: path)
        if items.indices.contains(path.item) { (cell as? IconItem)?.show(items[path.item], size: layout.iconSize, dimmed: isCut.contains(items[path.item].url.path), picture: place(items[path.item])?.picture(layout.iconSize)) }
        return cell
    }
    public func collectionView(_ v: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { iconsPicked() }
    public func collectionView(_ v: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { iconsPicked() }

    public func collectionView(_ v: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool { renaming == nil && !isComputer }
    public func collectionView(_ v: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? { dragged(items[path.item]) }
    public func collectionView(_ v: NSCollectionView, draggingSession session: NSDraggingSession, endedAt point: NSPoint, dragOperation op: NSDragOperation) {
        if op == .delete, !isZip { trash(DragTypes.files(session.draggingPasteboard)) } else { reloadSoon() }
    }
    public func collectionView(_ v: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        if let over = v.indexPathForItem(at: v.convert(info.draggingLocation, from: nil)), items.indices.contains(over.item), items[over.item].isFolder {
            let op = self.dropOperation(info, to: items[over.item].url)
            if !op.isEmpty { proposedIndexPath.pointee = over as NSIndexPath; dropOperation.pointee = .on; return op }
        }
        dropOperation.pointee = .before
        return self.dropOperation(info, to: folder)
    }
    public func collectionView(_ v: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        performDrop(info, to: dropOperation == .on && items.indices.contains(indexPath.item) && items[indexPath.item].isFolder ? items[indexPath.item].url : folder)
    }
}
