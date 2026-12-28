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
    /// Opens a window for a tab, at the place where it was dropped.
    var moveOut: (ExplorerViewController, NSRect?) -> Void = { _, _ in }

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
        let w = TabWindow(contentViewController: tabs)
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
    @objc func moveItem(_ i: NSMenuItem) { if let t = tab(i) { tearOff(t, nil) } }
    func tearOff(_ vc: ExplorerViewController, _ frame: NSRect?) {
        guard tabs.count > 1 else { return }
        remove(vc); vc.view.removeFromSuperview(); moveOut(vc, frame)
    }
    /// To the tabs of another window. A window that has none left closes; the work in the tab goes on.
    func give(_ vc: ExplorerViewController, to other: TabsController, at i: Int) {
        guard other !== self, index(vc) != nil else { return }
        let w = view.window
        if tabs.count > 1 { remove(vc); vc.view.removeFromSuperview() } else {
            vc.view.removeFromSuperview(); tabs = []; current = nil; vc.onTitle = {}; vc.removeFromParent(); strip.reload()
        }
        other.insert(vc, at: max(0, min(i, other.tabs.count))); other.select(vc)
        other.view.window?.makeKeyAndOrderFront(nil); vc.showTitle(); vc.active.focusList()
        if tabs.isEmpty { w?.close() }
    }
    /// The window whose row of tabs is at a place on the screen, unless something lies over it.
    static func at(_ p: NSPoint, without own: NSWindow?) -> TabsController? {
        let top = NSApp.orderedWindows.first { $0 !== own && $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(p) }
        guard let t = top?.contentViewController as? TabsController, t.strip.contains(p) else { return nil }
        return t
    }
}

/// Stays where it is put, also when a part of it is then outside the screen, as after dragging it by hand.
final class TabWindow: NSWindow {
    override func constrainFrameRect(_ f: NSRect, to screen: NSScreen?) -> NSRect {
        var f = f
        if let s = screen?.visibleFrame { f.origin.y = max(s.minY + 40 - f.height, min(f.minY, s.maxY - f.height)) }
        return f
    }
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
    /// Where a tab from another window would go.
    var mark: Int? { didSet { if mark != oldValue { needsDisplay = true } } }
    func contains(_ screen: NSPoint, slack: CGFloat = 0) -> Bool {
        guard let w = window else { return false }
        return bounds.insetBy(dx: 0, dy: -slack).contains(convert(w.convertPoint(fromScreen: screen), from: nil))
    }
    func place(_ screen: NSPoint) -> Int {
        guard let w = window else { return tabs.count }
        let x = convert(w.convertPoint(fromScreen: screen), from: nil).x
        return tabs.filter { $0.frame.midX < x }.count
    }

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
        if let m = mark, let first = tabs.first {
            Theme.accent.setFill(); NSRect(x: (m < tabs.count ? tabs[m].frame.minX : tabs.last!.frame.maxX) - (m == 0 && first.frame.minX < 2 ? 0 : 1), y: 6, width: 3, height: 26).fill()
        }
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
    // macOS takes the whole row for the title bar and would move the window along with a tab.
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    private func over(_ e: NSEvent) { let p = convert(e.locationInWindow, from: nil); window?.isMovable = !tabs.contains { $0.frame.contains(p) } }
    override func mouseEntered(with e: NSEvent) { over(e) }
    override func mouseMoved(with e: NSEvent) { over(e) }
    override func mouseExited(with e: NSEvent) { window?.isMovable = true }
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
    /// The pointer on the screen, for a window that moves with it.
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private var from = NSPoint.zero, windowFrom = NSPoint.zero, ghost: NSPanel?, target: TabsController?, moves = false
    override func mouseDown(with e: NSEvent) {
        window?.isMovable = false; drop(); moves = false; from = window?.convertPoint(toScreen: e.locationInWindow) ?? .zero; windowFrom = window?.frame.origin ?? .zero
        strip.owner?.select(vc)
    }
    /// Along the row a tab changes places. Away from it, it becomes a window, or goes to another one.
    override func mouseDragged(with e: NSEvent) {
        guard let w = window, let owner = strip.owner else { return }
        if owner.tabs.count == 1 {
            // The only tab takes its window along.
            let p = Self.pointer()
            if !moves, hypot(p.x - from.x, p.y - from.y) < 4 { return }
            moves = true
            if !w.styleMask.contains(.fullScreen) { w.setFrameOrigin(NSPoint(x: windowFrom.x + p.x - from.x, y: windowFrom.y + p.y - from.y)) }
            aim(p); return
        }
        let p = w.convertPoint(toScreen: e.locationInWindow)
        if strip.contains(p, slack: 24) {
            drop()
            let x = strip.convert(e.locationInWindow, from: nil).x, last = strip.tabs.count - 1
            let i = strip.tabs.firstIndex { $0.frame.minX <= x && x < $0.frame.maxX } ?? (x < (strip.tabs.first?.frame.minX ?? 0) ? 0 : last)
            owner.move(vc, to: i); strip.layoutSubtreeIfNeeded(); return
        }
        if ghost == nil { ghost = picture(w) }
        ghost?.setFrameOrigin(NSPoint(x: p.x - 40, y: p.y - 16)); ghost?.orderFront(nil)
        aim(p)
    }
    override func mouseUp(with e: NSEvent) {
        guard let w = window, let owner = strip.owner else { drop(); return }
        let to = target, i = to?.strip.mark ?? 0, out = ghost != nil, p = w.convertPoint(toScreen: e.locationInWindow)
        drop(); moves = false
        if let to = to { owner.give(vc, to: to, at: i) } else if out { owner.tearOff(vc, Self.frame(of: w.frame.size, at: p)) }
    }
    private func aim(_ p: NSPoint) {
        let t = TabsController.at(p, without: strip.owner!.tabs.count == 1 ? window : nil), other = t === strip.owner ? nil : t
        if target !== other { target?.strip.mark = nil }
        target = other; other?.strip.mark = other?.strip.place(p)
    }
    private func drop() { ghost?.orderOut(nil); ghost = nil; target?.strip.mark = nil; target = nil }
    /// The new window has its tab under the pointer, and its title bar where it can be reached.
    static func frame(of size: NSSize, at p: NSPoint) -> NSRect {
        var f = NSRect(x: p.x - 130, y: p.y + 18 - size.height, width: size.width, height: size.height)
        if let s = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame {
            f.origin.x = max(s.minX - f.width + 240, min(f.minX, s.maxX - 240))
            f.origin.y = max(s.minY + 60 - f.height, min(f.minY, s.maxY - f.height))
        }
        return f
    }
    /// What hangs on the pointer meanwhile.
    private func picture(_ w: NSWindow) -> NSPanel {
        let g = NSPanel(contentRect: NSRect(x: 0, y: 0, width: min(bounds.width, 260), height: bounds.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        g.appearance = w.effectiveAppearance; g.isOpaque = false; g.backgroundColor = .clear; g.hasShadow = true; g.ignoresMouseEvents = true; g.level = .popUpMenu; g.alphaValue = 0.92; g.isReleasedWhenClosed = false
        let back = FillView(Theme.window); back.wantsLayer = true; back.layer?.cornerRadius = 8; back.layer?.masksToBounds = true
        let image = NSImageView(); image.image = icon.image; image.frame = NSRect(x: 9, y: (bounds.height - 16) / 2, width: 18, height: 16)
        let text = NSTextField(labelWithString: vc.tabTitle); text.font = label.font; text.textColor = Theme.text; text.lineBreakMode = .byTruncatingHead
        let h = text.intrinsicContentSize.height; text.frame = NSRect(x: 31, y: (bounds.height - h) / 2, width: max(0, g.frame.width - 42), height: h)
        g.contentView = back; back.addSubview(image); back.addSubview(text)
        return g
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
