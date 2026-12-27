import AppKit

protocol DropHandler: AnyObject {
    func dropOperation(_ info: NSDraggingInfo, to dir: URL) -> NSDragOperation
    func performDrop(_ info: NSDraggingInfo, to dir: URL) -> Bool
}

/// One folder of the address bar. Files can be dropped on it.
final class CrumbButton: FlatButton {
    var url = URL(fileURLWithPath: "/")
    weak var drops: DropHandler?
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let op = drops?.dropOperation(info, to: url) ?? []
        isLit = !op.isEmpty
        return op
    }
    override func draggingExited(_ info: NSDraggingInfo?) { isLit = false }
    override func draggingEnded(_ info: NSDraggingInfo) { isLit = false }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool { drops?.performDrop(info, to: url) ?? false }
}

/// The address bar: folders to click, or a path to type after a click beside them.
final class PathBar: NSView, NSTextFieldDelegate {
    var onOpen: (URL) -> Void = { _ in }
    var onTyped: (String) -> Void = { _ in }
    weak var drops: DropHandler?
    let field = NSTextField()
    private(set) var crumbs: [CrumbButton] = []
    private let stack = NSStackView(), icon = NSImageView()
    private var url = URL(fileURLWithPath: "/")

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = Theme.font; field.textColor = Theme.text; field.isHidden = true; field.delegate = self
        field.cell?.isScrollable = true; field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel("Address")
        stack.spacing = 0
        for v in [icon, stack, field] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let fit = stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        fit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 2), stack.centerYAnchor.constraint(equalTo: centerYAnchor), fit,
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7), field.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.window.setFill(); bounds.fill()
        (field.isHidden ? Theme.box : Theme.accent).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
    override func mouseDown(with event: NSEvent) { edit() }

    /// Only the open folder and "…" for the one above it, where there is little room.
    var isShort = false { didSet { if isShort != oldValue, let r = root { show(url, root: r) } } }
    private var root: Place?

    /// Starts at the disk or home folder that the tree shows.
    func show(_ url: URL, root: Place) {
        self.url = url; self.root = root; icon.image = root.icon
        crumbs = []
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ title: String, _ at: URL) {
            let b = CrumbButton(title, image: nil, target: self, action: #selector(open(_:)))
            b.url = at; b.drops = drops; b.padding = NSSize(width: 2, height: 3)
            b.cell?.lineBreakMode = .byTruncatingMiddle
            b.registerForDraggedTypes(DragTypes.all)
            b.setContentCompressionResistancePriority(.init(200 + Float(crumbs.count)), for: .horizontal)
            crumbs.append(b); stack.addArrangedSubview(b)
        }
        func arrow() { let a = NSTextField(labelWithString: "›"); a.textColor = Theme.dim; stack.addArrangedSubview(a) }
        if isShort, url.path != root.url.path {
            add("…", Files.parent(url)); arrow(); add(url.lastPathComponent, url)
            if field.currentEditor() == nil { finish() }
            return
        }
        if root.inComputer { add(Place.computer.title, Files.computer); arrow() }
        add(root.title, root.url)
        var at = root.url
        let parts = url.path.dropFirst(root.url.path.count).split(separator: "/").map(String.init)
        for (i, part) in parts.enumerated() {
            at = Files.child(at, part)
            // A deep path keeps its last four folders.
            let left = parts.count - i
            if left > 5 { continue }
            arrow(); add(left == 5 && parts.count > 5 ? "…" : part, at)
        }
        if field.currentEditor() == nil { finish() }
    }
    @objc private func open(_ sender: CrumbButton) { onOpen(sender.url) }

    func edit(text: String? = nil) {
        field.stringValue = text ?? (Files.isComputer(url) ? url.lastPathComponent : Remote.text(url))
        field.isHidden = false; stack.isHidden = true; needsDisplay = true
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }
    private func finish() { field.isHidden = true; stack.isHidden = false; needsDisplay = true }

    func controlTextDidEndEditing(_ note: Notification) {
        let entered = note.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue
        let text = field.stringValue
        finish()
        if entered { DispatchQueue.main.async { self.onTyped(text) } }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)) else { return false }
        field.stringValue = url.path; onTyped(""); return true
    }
}
