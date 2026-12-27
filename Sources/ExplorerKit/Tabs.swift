import AppKit
import Quartz

/// A window with tabs in its title bar, as in the Explorer of Windows 11.
final class TabsController: NSViewController {
    let strip = TabStrip()
    private let body = NSView()
    private(set) var tabs: [ExplorerViewController] = []
    private(set) var current: ExplorerViewController?
    var make: (URL?) -> ExplorerViewController = { ExplorerViewController(folder: $0) }
    /// Whether these tabs may go: asks when one is still copying.
    var mayClose: ([ExplorerViewController]) -> Bool = { _ in true }
    var moveOut: (ExplorerViewController) -> Void = { _ in }

    /// Tabs, folders or their order have changed.
    var onChange: () -> Void = {}

    convenience init(_ first: ExplorerViewController) { self.init([first], current: 0) }
    /// Tabs load their folder only once they are looked at.
    init(_ list: [ExplorerViewController], current i: Int) {
        super.init(nibName: nil, bundle: nil)
        strip.owner = self
        _ = view
        list.forEach { insert($0, at: tabs.count) }
        select(list[i])
    }
    required init?(coder: NSCoder) { fatalError() }

    static func window(_ tabs: TabsController) -> NSWindow {
        let w = NSWindow(contentViewController: tabs)
        w.styleMask.insert(.fullSizeContentView); w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.tabbingMode = .disallowed; w.isReleasedWhenClosed = false
        return w
    }
    override func loadView() {
        view = FillView(Theme.window)
        for v in [strip, body] {
            v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v)
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true; v.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: view.topAnchor), strip.heightAnchor.constraint(equalToConstant: TabStrip.height),
            body.topAnchor.constraint(equalTo: strip.bottomAnchor), body.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
    override func viewDidAppear() { super.viewDidAppear(); strip.needsLayout = true }

    func add(_ vc: ExplorerViewController) {
        insert(vc, at: current.flatMap(index).map { $0 + 1 } ?? tabs.count)
        select(vc)
    }
    private func insert(_ vc: ExplorerViewController, at i: Int) {
        tabs.insert(vc, at: i); addChild(vc)
        vc.onTitle = { [weak self] in self?.changed() }
        vc.showTitle()
    }
    private func changed() { strip.reload(); onChange() }
    func open(_ folder: URL?) { add(make(folder)) }
    func index(_ vc: ExplorerViewController) -> Int? { tabs.firstIndex { $0 === vc } }

    func select(_ vc: ExplorerViewController) {
        guard vc !== current, index(vc) != nil else { return }
        current?.view.removeFromSuperview()
        current = vc
        let v = vc.view
        v.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: body.topAnchor), v.bottomAnchor.constraint(equalTo: body.bottomAnchor),
                                     v.leadingAnchor.constraint(equalTo: body.leadingAnchor), v.trailingAnchor.constraint(equalTo: body.trailingAnchor)])
        vc.showTitle(); vc.active.focusList(); vc.both.forEach { $0.reloadSoon() }
        if QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible { p.updateController() }
        changed()
    }
    func move(_ vc: ExplorerViewController, to i: Int) {
        guard let from = index(vc), tabs.indices.contains(i), from != i else { return }
        tabs.remove(at: from); tabs.insert(vc, at: i); changed()
    }
    /// The last tab closes the window.
    func close(_ vc: ExplorerViewController) {
        guard tabs.count > 1 else { view.window?.performClose(nil); return }
        if mayClose([vc]) { remove(vc) }
    }
    private func remove(_ vc: ExplorerViewController) {
        guard let i = index(vc), tabs.count > 1 else { return }
        if vc === current { select(tabs[i + 1 < tabs.count ? i + 1 : i - 1]) }
        tabs.remove(at: i); vc.onTitle = {}; vc.removeFromParent(); changed()
    }

    @objc func newTab(_ sender: Any?) { open(current?.active.folder) }
    @objc func closeTab(_ sender: Any?) { if let c = current { close(c) } }
    @objc func nextTab(_ sender: Any?) { step(1) }
    @objc func previousTab(_ sender: Any?) { step(-1) }
    private func step(_ by: Int) {
        guard let c = current, let i = index(c) else { return }
        select(tabs[(i + by + tabs.count) % tabs.count])
    }

    func menu(_ vc: ExplorerViewController) -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        func add(_ title: String, _ action: Selector, _ on: Bool = true) { let i = m.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self; i.representedObject = vc; i.isEnabled = on }
        add("Close Tab", #selector(closeItem(_:))); add("Close Other Tabs", #selector(closeOthers(_:)), tabs.count > 1)
        add("Close Tabs to the Right", #selector(closeRight(_:)), tabs.last !== vc)
        m.addItem(.separator()); add("Duplicate Tab", #selector(duplicate(_:))); add("Move Tab to New Window", #selector(moveItem(_:)), tabs.count > 1)
        return m
    }
    private func tab(_ i: NSMenuItem) -> ExplorerViewController? { i.representedObject as? ExplorerViewController }
    @objc func closeItem(_ i: NSMenuItem) { tab(i).map(close) }
    @objc func closeOthers(_ i: NSMenuItem) { if let t = tab(i) { closeAll(tabs.filter { $0 !== t }, keep: t) } }
    @objc func closeRight(_ i: NSMenuItem) { if let t = tab(i), let n = index(t) { closeAll(Array(tabs[(n + 1)...]), keep: t) } }
    private func closeAll(_ list: [ExplorerViewController], keep: ExplorerViewController) {
        guard mayClose(list) else { return }
        if list.contains(where: { $0 === current }) { select(keep) }
        list.forEach(remove)
    }
    @objc func duplicate(_ i: NSMenuItem) { if let t = tab(i) { select(t); open(t.folder) } }
    @objc func moveItem(_ i: NSMenuItem) { if let t = tab(i), tabs.count > 1 { remove(t); t.view.removeFromSuperview(); moveOut(t) } }
}

/// The row of tabs beside the window buttons.
final class TabStrip: NSView {
    static let height: CGFloat = 36, widest: CGFloat = 260
    weak var owner: TabsController?
    private(set) var tabs: [TabView] = []
    let plus = FlatButton("", image: Theme.symbol("plus", 12, Theme.text), target: nil, action: #selector(TabsController.newTab(_:)))
    let app = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        plus.toolTip = "New tab (⌘T)"; plus.setAccessibilityLabel("New tab"); plus.refusesFirstResponder = true
        app.font = .systemFont(ofSize: 12); app.textColor = Theme.dim
        addSubview(plus); addSubview(app)
        setAccessibilityElement(true); setAccessibilityRole(.tabGroup); setAccessibilityLabel("Tabs")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func reload() {
        guard let owner = owner else { return }
        plus.target = owner
        app.stringValue = "Simple Explorer" + (Updater.version.isEmpty ? "" : " " + Updater.version); app.sizeToFit()
        tabs.filter { t in !owner.tabs.contains { $0 === t.vc } }.forEach { $0.removeFromSuperview() }
        tabs = owner.tabs.map { vc in
            if let t = tabs.first(where: { $0.vc === vc }) { return t }
            let t = TabView(vc, self); addSubview(t); return t
        }
        tabs.forEach { $0.show(vcIsCurrent: $0.vc === owner.current) }
        needsLayout = true; needsDisplay = true
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 10
        if let w = window, !w.styleMask.contains(.fullScreen), let b = w.standardWindowButton(.zoomButton), let s = b.superview { x = convert(b.frame, from: s).maxX + 14 }
        let room = bounds.width - x - 36, name = app.frame.width + 24
        app.isHidden = room - name < CGFloat(tabs.count) * 110
        let each = min(Self.widest, max(34, (room - (app.isHidden ? 0 : name)) / CGFloat(max(tabs.count, 1))))
        for t in tabs { t.frame = NSRect(x: x, y: 4, width: each, height: bounds.height - 4); x += each }
        plus.frame = NSRect(x: x + 4, y: 7, width: 28, height: 24)
        app.setFrameOrigin(NSPoint(x: bounds.width - app.frame.width - 12, y: (bounds.height - app.frame.height) / 2))
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.pair(0xDCE1E7, 0x070707).setFill(); bounds.fill()
        // A line between two tabs, unless one of them is lit.
        NSColor.pair(0xB4BAC2, 0x4A4A4A).setFill()
        for (a, b) in zip(tabs, tabs.dropFirst()) where !a.isLit && !b.isLit && !a.isOver && !b.isOver { NSRect(x: a.frame.maxX, y: 12, width: 1, height: 16).fill() }
        // The open tab widens into the window below it.
        guard let t = tabs.first(where: \.isLit)?.frame else { return }
        let y = bounds.height, r: CGFloat = 8, p = NSBezierPath()
        p.move(to: NSPoint(x: t.minX - r, y: y))
        p.curve(to: NSPoint(x: t.minX, y: y - r), controlPoint1: NSPoint(x: t.minX - r / 2, y: y), controlPoint2: NSPoint(x: t.minX, y: y - r / 2))
        p.line(to: NSPoint(x: t.minX, y: t.minY + r))
        p.curve(to: NSPoint(x: t.minX + r, y: t.minY), controlPoint1: NSPoint(x: t.minX, y: t.minY + r / 2), controlPoint2: NSPoint(x: t.minX + r / 2, y: t.minY))
        p.line(to: NSPoint(x: t.maxX - r, y: t.minY))
        p.curve(to: NSPoint(x: t.maxX, y: t.minY + r), controlPoint1: NSPoint(x: t.maxX - r / 2, y: t.minY), controlPoint2: NSPoint(x: t.maxX, y: t.minY + r / 2))
        p.line(to: NSPoint(x: t.maxX, y: y - r))
        p.curve(to: NSPoint(x: t.maxX + r, y: y), controlPoint1: NSPoint(x: t.maxX, y: y - r / 2), controlPoint2: NSPoint(x: t.maxX + r / 2, y: y))
        p.close(); Theme.window.setFill(); p.fill()
    }
    // The empty part moves the window, as any title bar.
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) } }
}

/// One tab: icon, path and close button.
final class TabView: NSView, Hovers {
    let vc: ExplorerViewController
    private unowned let strip: TabStrip
    private let icon = NSImageView()
    let label = NSTextField(labelWithString: ""), close = FlatButton("", image: Theme.symbol("xmark", 9, Theme.text), target: nil, action: nil)
    private(set) var isLit = false
    var isOver = false { didSet { if isOver != oldValue { needsLayout = true; needsDisplay = true; strip.needsDisplay = true } } }
    private var spring: Timer?

    init(_ vc: ExplorerViewController, _ strip: TabStrip) {
        self.vc = vc; self.strip = strip
        super.init(frame: .zero)
        // The end of a long path says most.
        label.font = .systemFont(ofSize: 12); label.textColor = Theme.text; label.lineBreakMode = .byTruncatingHead; label.cell?.usesSingleLineMode = true
        icon.unregisterDraggedTypes()
        close.target = self; close.action = #selector(closeMe); close.toolTip = "Close tab (⌘W)"; close.setAccessibilityLabel("Close tab"); close.refusesFirstResponder = true
        for v in [icon, label, close] { addSubview(v) }
        registerForDraggedTypes(DragTypes.all)
        setAccessibilityElement(true); setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { strip.owner?.select(vc); return true }

    func show(vcIsCurrent: Bool) {
        isLit = vcIsCurrent; icon.image = vc.tabIcon; label.stringValue = vc.tabTitle; toolTip = vc.tabTitle
        setAccessibilityLabel(vc.tabTitle); setAccessibilityValue(isLit ? 1 : 0)
        needsLayout = true; needsDisplay = true
    }
    override func layout() {
        super.layout()
        let h = bounds.height, narrow = bounds.width < 80
        close.isHidden = narrow && !isLit; close.frame = NSRect(x: bounds.width - 28, y: (h - 20) / 2, width: 22, height: 20)
        icon.isHidden = narrow && isLit; icon.frame = NSRect(x: 9, y: (h - 16) / 2, width: 18, height: 16)
        let s = label.intrinsicContentSize.height
        label.isHidden = narrow; label.frame = NSRect(x: 31, y: (h - s) / 2, width: max(0, bounds.width - 62), height: s)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isOver, !isLit else { return }
        NSColor.pair(0xEAEDF1, 0x222222).setFill(); NSBezierPath(roundedRect: NSRect(x: 3, y: 2, width: bounds.width - 5, height: bounds.height - 6), xRadius: 6, yRadius: 6).fill()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { pointerCame() }
    override func mouseExited(with e: NSEvent) { isOver = false }

    override func hitTest(_ p: NSPoint) -> NSView? {
        guard let v = super.hitTest(p) else { return nil }
        return v === close ? v : self // the icon and the text belong to the tab
    }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { strip.owner?.select(vc) }
    override func mouseDragged(with e: NSEvent) {
        // Changes places once the pointer is over another tab.
        let x = strip.convert(e.locationInWindow, from: nil).x
        if let i = strip.tabs.firstIndex(where: { $0.frame.minX <= x && x < $0.frame.maxX }) { strip.owner?.move(vc, to: i); strip.layoutSubtreeIfNeeded() }
    }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2, bounds.contains(convert(e.locationInWindow, from: nil)) { closeMe() } }
    override func menu(for e: NSEvent) -> NSMenu? { strip.owner?.menu(vc) }
    @objc private func closeMe() { strip.owner?.close(vc) }

    // Files held over a tab open it; dropped on it, they go to its folder.
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        spring?.invalidate(); spring = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in if let s = self { s.strip.owner?.select(s.vc) } }
        spring.map { RunLoop.main.add($0, forMode: .common) }
        return draggingUpdated(info)
    }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { vc.dropOperation(info, to: vc.folder) }
    override func draggingExited(_ info: NSDraggingInfo?) { spring?.invalidate() }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool { spring?.invalidate(); _ = vc.view; return vc.performDrop(info, to: vc.folder) }
}
