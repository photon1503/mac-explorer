import AppKit

/// Name, version, copyright, license and keyboard shortcuts.
enum About {
    static var keys: [[(String, String)]] { [
        [("Return", "Open"), ("Space", "Quick Look"), ("⌘X  ⌘C  ⌘V", "Cut, copy, paste"), ("⌘Z", "Undo a move or rename"), ("⌘⌫  or  ⌦", "Delete"),
         ("⇧⌘N", "New folder"), ("⌘I", "Properties"), ("⌘F", "Search"), ("⌘L", "Type a path"), ("⇧⌘.", "Show hidden items"), ("⌘E", "Eject the open disk"), ("Hold ⌘Q", "Quit")],
        [("⌃⌘E", "Open from any app"), ("⌘T", "New tab"), ("⌘W", "Close tab"), ("⌃⇥  ⌃⇧⇥", "Next, previous tab"), ("⌘N", "New window"), ("⌫  or  ⌘↑", "Up one folder"), ("⌘[  ⌘]", "Back, forward"),
         ("⇧⌘C", "This Mac"), ("⌘K", "Connect to a server"), ("⌘1  ⌘2  ⌘3", "Details, medium, large icons"), ("⌥⌘P", "Preview pane"), ("⇧⌘D", "Two folders side by side"), ("⌃F1", "Show or hide the ribbon"), ("⇧⌘W", "Close window")],
        FKeys.actions.enumerated().filter { $0.element != .none }.map { ("F\($0.offset + 1)", $0.element.title) },
    ] }
    private(set) static var window: NSWindow?

    static func show() {
        // Made anew each time: the function keys may have changed.
        if window?.isVisible != true { window = make() }
        let w = window!
        if !w.isVisible { w.center() }
        w.makeKeyAndOrderFront(nil)
    }
    private static func label(_ s: String, _ size: CGFloat = 13, _ color: NSColor = Theme.text, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s); l.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular); l.textColor = color; return l
    }
    private static func make() -> NSWindow {
        let icon = NSImageView(image: NSApp.applicationIconImage); icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true; icon.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let links = NSStackView(views: [NSButton(title: "MIT License", target: Links.shared, action: #selector(Links.license)), NSButton(title: "GitHub", target: Links.shared, action: #selector(Links.github))])
        let facts = NSStackView(views: [label("Simple Explorer", 20, bold: true), label("Release " + (Updater.version.isEmpty ? "–" : Updater.version)), label("© 2026 Gerald Hitz", 12, Theme.dim), links])
        facts.orientation = .vertical; facts.alignment = .leading; facts.spacing = 3; facts.setCustomSpacing(8, after: facts.views[2])
        let top = NSStackView(views: [icon, facts]); top.spacing = 16
        // One grid, so that no list gets stretched to the height of another.
        let columns = keys, lists = NSGridView(views: (0..<(columns.map(\.count).max() ?? 0)).map { row in
            columns.flatMap { list -> [NSView] in (row < list.count ? [label(list[row].0, 12, Theme.dim), label(list[row].1, 12)] : [NSGridCell.emptyContentView, NSGridCell.emptyContentView]) + [NSGridCell.emptyContentView] }
        })
        lists.rowSpacing = 5; lists.columnSpacing = 12
        // Room between the lists. The padding of a column would not count when the window is measured.
        for i in 0..<columns.count { lists.column(at: i * 3 + 2).width = i + 1 < columns.count ? 10 : 20 }
        let notice = label("Not affiliated with or endorsed by Microsoft.\nMicrosoft and Windows are trademarks of the Microsoft group of companies.", 11, Theme.dim)
        let all = NSStackView(views: [top, label("Keyboard shortcuts", 14, NSColor.pair(0x1E3287, 0x8FB8FF)), lists, notice])
        all.setCustomSpacing(20, after: lists)
        all.orientation = .vertical; all.alignment = .leading; all.spacing = 12; all.setCustomSpacing(20, after: top)
        all.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24); all.translatesAutoresizingMaskIntoConstraints = false
        let back = FillView(Theme.window); back.addSubview(all)
        NSLayoutConstraint.activate([all.topAnchor.constraint(equalTo: back.topAnchor), all.leadingAnchor.constraint(equalTo: back.leadingAnchor),
                                     all.trailingAnchor.constraint(equalTo: back.trailingAnchor), all.bottomAnchor.constraint(equalTo: back.bottomAnchor)])
        back.layoutSubtreeIfNeeded()
        // A panel, so that the Explorer window stays the one that menus act on, and Esc closes it.
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: all.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "About Simple Explorer"; w.contentView = back; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false
        return w
    }

    private final class Links: NSObject {
        static let shared = Links()
        @objc func license() {
            if let u = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") { NSWorkspace.shared.open(u) } else { github() }
        }
        @objc func github() { NSWorkspace.shared.open(URL(string: "https://github.com/photon1503/mac-explorer")!) }
    }
}
