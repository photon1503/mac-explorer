import AppKit

extension NSColor {
    static func pair(_ light: Int, _ dark: Int) -> NSColor {
        func rgb(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }
}

/// The colours of the Windows 10 Explorer.
enum Theme {
    static let window = NSColor.pair(0xFFFFFF, 0x191919)
    static let ribbon = NSColor.pair(0xF5F6F7, 0x202020)
    static let line = NSColor.pair(0xDADBDC, 0x3A3A3A)
    static let box = NSColor.pair(0xD9D9D9, 0x535353)
    static let text = NSColor.pair(0x000000, 0xFFFFFF)
    static let dim = NSColor.pair(0x6D6D6D, 0xA6A6A6)
    static let hover = NSColor.pair(0xE5F3FF, 0x3A3A3A)
    static let selected = NSColor.pair(0xCCE8FF, 0x5A5A5A)
    static let selectedEdge = NSColor.pair(0x99D1FF, 0x8A8A8A)
    static let idle = NSColor.pair(0xD9D9D9, 0x444444)
    static let accent = NSColor.pair(0x0078D7, 0x4CA6EE)
    static let blue = NSColor.pair(0x1E6FB8, 0x6CB8F5)
    static let red = NSColor.pair(0xD1342F, 0xFF6B66)
    static let font = NSFont.systemFont(ofSize: 13)

    static let folder = folder(16)
    static func folder(_ side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let grow = NSAffineTransform(); grow.scale(by: side / 16); grow.concat()
            NSColor.pair(0xE8A723, 0xE8A723).setFill()
            let tab = NSBezierPath()
            tab.move(to: NSPoint(x: 1, y: 3)); tab.line(to: NSPoint(x: 1, y: 13.5)); tab.line(to: NSPoint(x: 6, y: 13.5))
            tab.line(to: NSPoint(x: 7.2, y: 12)); tab.line(to: NSPoint(x: 15, y: 12)); tab.line(to: NSPoint(x: 15, y: 3)); tab.close(); tab.fill()
            NSColor.pair(0xFFD86B, 0xFFD86B).setFill()
            NSRect(x: 1, y: 2.5, width: 14, height: 8.3).fill()
            return true
        }
    }

    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, canvas: NSSize? = nil) -> NSImage? {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        guard let base = base else { return nil }
        // Drawn on demand, so that the colour follows light and dark mode.
        // One canvas size for a row of buttons keeps their titles level.
        let image = NSImage(size: canvas ?? base.size, flipped: false) { rect in
            base.draw(in: NSRect(x: rect.midX - base.size.width / 2, y: rect.midY - base.size.height / 2, width: base.size.width, height: base.size.height))
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return image
    }
}

/// A plain coloured background that follows light and dark mode.
final class FillView: NSView {
    var fill: NSColor
    var edge: NSColor?
    init(_ fill: NSColor, edge: NSColor? = nil) { self.fill = fill; self.edge = edge; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill(); bounds.fill()
        if let edge = edge { edge.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke() }
    }
}

/// A flat button that lights up under the pointer.
class FlatButton: NSButton {
    var padding = NSSize(width: 8, height: 4)
    var isLit = false { didSet { needsDisplay = true } }
    private var isOver = false { didSet { needsDisplay = true } }

    convenience init(_ title: String, image: NSImage?, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title; self.image = image; self.target = target; self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        font = Theme.font
        contentTintColor = Theme.text
        imagePosition = title.isEmpty ? .imageOnly : image == nil ? .noImage : .imageAbove
        focusRingType = .default
    }
    override var intrinsicContentSize: NSSize {
        let s = super.intrinsicContentSize
        return NSSize(width: s.width + padding.width * 2, height: s.height + padding.height * 2)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isOver = true }
    override func mouseExited(with event: NSEvent) { isOver = false }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isOver || isLit) {
            (isLit ? Theme.selected : Theme.hover).setFill(); bounds.fill()
        }
        super.draw(dirtyRect)
    }
}

/// A row or icon that lights up under the pointer.
protocol Hovers: NSView { var isOver: Bool { get set } }
extension Hovers {
    /// Only one of a list is lit: macOS does not always report that the pointer left the one before.
    func pointerCame() { superview?.subviews.forEach { ($0 as? Hovers)?.isOver = $0 === self } }
}

/// Scrolling moves rows away below a resting pointer without a message to them, so this looks again.
final class HoverScrollView: NSScrollView {
    static var pointer: (NSWindow) -> NSPoint? = { $0.isKeyWindow ? $0.mouseLocationOutsideOfEventStream : nil }
    override func reflectScrolledClipView(_ v: NSClipView) {
        super.reflectScrolledClipView(v)
        guard let list = documentView, let w = window else { return }
        let at = Self.pointer(w).map { list.convert($0, from: nil) }.flatMap { list.visibleRect.contains($0) ? $0 : nil }
        for row in list.subviews { (row as? Hovers)?.isOver = at.map(row.frame.contains) ?? false }
    }
}

/// Rows in the light blue of Windows 10, for the list and the tree.
final class HoverRow: NSTableRowView, Hovers {
    var isOver = false { didSet { if isOver != oldValue { needsDisplay = true } } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { pointerCame() }
    override func mouseExited(with event: NSEvent) { isOver = false }
    override func prepareForReuse() { super.prepareForReuse(); isOver = false }
    override func drawBackground(in dirtyRect: NSRect) {
        Theme.window.setFill(); bounds.fill()
        if isOver && !isSelected { Theme.hover.setFill(); bounds.fill() }
    }
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? Theme.selected : Theme.idle).setFill(); bounds.fill()
        if isEmphasized { Theme.selectedEdge.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke() }
    }
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        Theme.selected.setFill(); bounds.fill()
        Theme.accent.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}

/// Icon and name; the name turns into a text field while renaming.
final class NameCell: NSTableCellView {
    /// Shown for disks that can be ejected.
    let eject = FlatButton("", image: Theme.symbol("eject.fill", 10, Theme.dim), target: nil, action: nil)
    private var end: NSLayoutConstraint!
    var canEject = false { didSet { eject.isHidden = !canEject; end.constant = canEject ? -30 : -2 } }
    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        let icon = NSImageView(), label = NSTextField(labelWithString: "")
        icon.imageScaling = .scaleProportionallyDown
        label.font = Theme.font; label.textColor = Theme.text; label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        eject.isHidden = true; eject.refusesFirstResponder = true; eject.toolTip = "Eject"; eject.setAccessibilityLabel("Eject")
        end = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        for v in [icon, label, eject] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        imageView = icon; textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), label.centerYAnchor.constraint(equalTo: centerYAnchor),
            end, eject.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), eject.centerYAnchor.constraint(equalTo: centerYAnchor),
            eject.widthAnchor.constraint(equalToConstant: 24), eject.heightAnchor.constraint(equalToConstant: 20),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
