import AppKit

/// What F1 to F12 do. Everyone can choose; without a choice they do what Windows and the old Commanders have in common.
enum FKeys {
    enum Action: String, CaseIterable {
        case none, help, rename, view, edit, refresh, otherSide, newFolder, delete, copyOver, moveOver, search, address, properties, quickLook, twoFolders, compare, sizes, terminal, newTab, hidden, preview
        var title: String {
            switch self {
            case .none: return "Nothing"
            case .help: return "Help"
            case .rename: return "Rename"
            case .view: return "View"
            case .edit: return "Edit"
            case .refresh: return "Refresh"
            case .otherSide: return "Other side"
            case .newFolder: return "New folder"
            case .delete: return "Delete"
            case .copyOver: return "Copy to other side"
            case .moveOver: return "Move to other side"
            case .search: return "Search"
            case .address: return "Address bar"
            case .properties: return "Properties"
            case .quickLook: return "Quick Look"
            case .twoFolders: return "Two folders"
            case .compare: return "Compare both sides"
            case .sizes: return "Folder sizes"
            case .terminal: return "Terminal"
            case .newTab: return "New tab"
            case .hidden: return "Hidden items"
            case .preview: return "Preview pane"
            }
        }
        /// For the bar at the bottom, where there is little room.
        var short: String { self == .copyOver ? "Copy" : self == .moveOver ? "Move" : self == .compare ? "Compare" : self == .address ? "Address" : title }
        var selector: Selector? {
            typealias VC = ExplorerViewController
            switch self {
            case .none: return nil
            case .help: return #selector(AppDelegate.showAbout(_:))
            case .rename: return #selector(VC.renameItem(_:))
            case .view: return #selector(VC.viewFile(_:))
            case .edit: return #selector(VC.editFile(_:))
            case .refresh: return #selector(VC.refresh(_:))
            case .otherSide: return #selector(VC.otherSide(_:))
            case .newFolder: return #selector(VC.newFolder(_:))
            case .delete: return #selector(VC.deleteItems(_:))
            case .copyOver: return #selector(VC.copyOver(_:))
            case .moveOver: return #selector(VC.moveOver(_:))
            case .search: return #selector(VC.findInFolder(_:))
            case .address: return #selector(VC.typePath(_:))
            case .properties: return #selector(VC.properties(_:))
            case .quickLook: return #selector(VC.quickLook(_:))
            case .twoFolders: return #selector(VC.togglePair(_:))
            case .compare: return #selector(VC.compareSides(_:))
            case .sizes: return #selector(VC.folderSizes(_:))
            case .terminal: return #selector(VC.openTerminal(_:))
            case .newTab: return #selector(AppDelegate.newTab(_:))
            case .hidden: return #selector(VC.toggleHidden(_:))
            case .preview: return #selector(VC.togglePreview(_:))
            }
        }
    }
    static let usual: [Action] = [.help, .rename, .view, .edit, .refresh, .otherSide, .newFolder, .delete, .twoFolders, .properties, .none, .none]
    static let windows: [Action] = [.help, .rename, .search, .address, .refresh, .otherSide, .none, .none, .none, .none, .none, .none]
    static let commander: [Action] = [.help, .rename, .view, .edit, .copyOver, .moveOver, .newFolder, .delete, .twoFolders, .properties, .none, .none]
    static let presets: [(String, [Action])] = [("Standard", usual), ("Windows Explorer", windows), ("Commander", commander)]

    static var defaults = UserDefaults.standard
    static let changed = Notification.Name("explorer.fkeys")
    /// For F1 first.
    static var actions: [Action] {
        get {
            guard let s = defaults.stringArray(forKey: "functionKeys"), s.count == 12 else { return usual }
            return s.map { Action(rawValue: $0) ?? .none }
        }
        set { defaults.set(newValue.map(\.rawValue), forKey: "functionKeys"); tell() }
    }
    static var showsBar: Bool { get { defaults.bool(forKey: "functionKeyBar") } set { defaults.set(newValue, forKey: "functionKeyBar"); tell() } }
    private static func tell() { if let m = NSApp.mainMenu { apply(to: m) }; NotificationCenter.default.post(name: changed, object: nil) }

    private static let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    static func number(_ e: NSEvent) -> Int? { codes.firstIndex(of: e.keyCode) }
    static func action(_ e: NSEvent) -> Action? {
        guard e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        return number(e).map { actions[$0] }
    }
    static func character(_ i: Int) -> String { String(UnicodeScalar(NSF1FunctionKey + i)!) }
    /// The key that does this, for menus.
    static func key(_ a: Action) -> String { actions.firstIndex(of: a).map(character) ?? "" }
    static func name(_ a: Action) -> String? { actions.firstIndex(of: a).map { "F\($0 + 1)" } }

    /// Writes the keys beside the commands of the menu that have no other key.
    static func apply(to menu: NSMenu) {
        for i in menu.items {
            if let s = i.submenu { apply(to: s) }
            let isKey = i.keyEquivalent.unicodeScalars.first.map { (NSF1FunctionKey...NSF12FunctionKey).contains(Int($0.value)) } ?? true
            guard let a = i.action, isKey, i.keyEquivalentModifierMask.isEmpty || i.keyEquivalent.isEmpty, let mine = Action.allCases.first(where: { $0.selector == a }) else { continue }
            i.keyEquivalent = key(mine); i.keyEquivalentModifierMask = []
        }
    }
}

/// F1 to F12 as buttons along the bottom of the window.
final class FKeyBar: NSView {
    private(set) var buttons: [FlatButton] = []
    private let row = NSStackView(), onPress: (FKeys.Action) -> Void
    init(_ onPress: @escaping (FKeys.Action) -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        row.distribution = .fillEqually; row.spacing = 1; row.translatesAutoresizingMaskIntoConstraints = false; addSubview(row)
        NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: topAnchor, constant: 1), row.bottomAnchor.constraint(equalTo: bottomAnchor), row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor)])
        fill()
        NotificationCenter.default.addObserver(self, selector: #selector(fill), name: FKeys.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func fill() {
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }; buttons = []
        for (i, a) in FKeys.actions.enumerated() where a != .none {
            let b = FlatButton("", image: nil, target: self, action: #selector(press(_:))), t = NSMutableAttributedString(string: "F\(i + 1) ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.dim])
            t.append(NSAttributedString(string: a.short, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.text]))
            b.imagePosition = .noImage; b.attributedTitle = t; b.tag = i; b.padding = NSSize(width: 2, height: 2); b.refusesFirstResponder = true; b.toolTip = a.title; b.setAccessibilityLabel(a.title)
            b.cell?.lineBreakMode = .byTruncatingTail; b.setContentCompressionResistancePriority(.init(100), for: .horizontal)
            row.addArrangedSubview(b); buttons.append(b)
        }
    }
    @objc private func press(_ b: NSButton) { onPress(FKeys.actions[b.tag]) }
    override func draw(_ dirtyRect: NSRect) { Theme.ribbon.setFill(); bounds.fill(); Theme.line.setFill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
}

/// The window where the keys are chosen. Every change counts at once.
final class FKeySettings: NSObject {
    static let shared = FKeySettings()
    private(set) var window: NSWindow?
    private(set) var choices: [NSPopUpButton] = []
    let bar = NSButton(checkboxWithTitle: "Show the keys along the bottom of the window", target: nil, action: nil)

    @objc func show(_ sender: Any? = nil) {
        let w = window ?? make(); window = w; fill()
        if !w.isVisible { w.center() }
        w.makeKeyAndOrderFront(nil)
    }
    private func make() -> NSWindow {
        choices = (0..<12).map { i in
            let p = NSPopUpButton(); p.addItems(withTitles: FKeys.Action.allCases.map(\.title)); p.tag = i; p.target = self; p.action = #selector(choose(_:)); p.setAccessibilityLabel("F\(i + 1)"); return p
        }
        let columns = NSStackView(views: [0, 6].map { from in
            let g = NSGridView(views: (from..<from + 6).map { [NSTextField(labelWithString: "F\($0 + 1)"), choices[$0]] }); g.rowSpacing = 6; g.columnSpacing = 8; g.rowAlignment = .firstBaseline; g.column(at: 0).xPlacement = .trailing; return g
        }); columns.spacing = 24
        let sets = NSStackView(views: [NSTextField(labelWithString: "Set all like:")] + FKeys.presets.enumerated().map { i, p in let b = NSButton(title: p.0, target: self, action: #selector(preset(_:))); b.tag = i; return b })
        let hint = NSTextField(wrappingLabelWithString: "On most Mac keyboards, hold fn to use these keys, or turn on “Use F1, F2, etc. keys as standard function keys” under System Settings > Keyboard. macOS itself uses F11 to show the desktop.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.widthAnchor.constraint(equalToConstant: 440).isActive = true
        bar.target = self; bar.action = #selector(toggleBar(_:))
        let all = NSStackView(views: [columns, sets, bar, hint]); all.orientation = .vertical; all.alignment = .leading; all.spacing = 16; all.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: all.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Function Keys"; w.contentView = all; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false; w.setContentSize(all.fittingSize); return w
    }
    private func fill() { for (p, a) in zip(choices, FKeys.actions) { p.selectItem(withTitle: a.title) }; bar.state = FKeys.showsBar ? .on : .off }
    @objc func choose(_ p: NSPopUpButton) { var a = FKeys.actions; a[p.tag] = FKeys.Action.allCases[p.indexOfSelectedItem]; FKeys.actions = a }
    @objc func preset(_ b: NSButton) { FKeys.actions = FKeys.presets[b.tag].1; fill() }
    @objc func toggleBar(_ b: NSButton) { FKeys.showsBar = b.state == .on }
}
