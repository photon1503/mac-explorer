import AppKit

/// The ribbon: tabs on top, and below them groups of large and small buttons.
final class Ribbon: NSView {
    struct Button {
        let title: String, symbol: String, color: NSColor, tip: String, action: Selector
        var menu = false
        var lit: () -> Bool = { false }
        var on: () -> Bool = { true }
    }
    enum Part { case large(Button), small([Button]) }
    struct Group { let title: String, parts: [Part] }

    private(set) var tabs: [FlatButton] = []
    private(set) var current = 0
    private let pages: [NSView], body = NSScrollView(), fold = FlatButton("", image: nil, target: nil, action: nil)
    let about = FlatButton("About", image: nil, target: nil, action: nil)
    private var buttons: [(FlatButton, Button)] = []
    private var height: NSLayoutConstraint!
    var isFolded = false { didSet { showFold() } }
    var onFold: (Bool) -> Void = { _ in }

    init(file: Selector, target: AnyObject, tabs list: [(String, [Group])]) {
        var made: [(FlatButton, Button)] = []
        pages = list.map { Self.page($0.1, target: target, made: &made) }
        super.init(frame: .zero)
        buttons = made
        let row = NSStackView(), line = FillView(Theme.line), top = FillView(Theme.line)
        row.spacing = 0
        let fileTab = FileTab("File", image: nil, target: target, action: file)
        fileTab.contentTintColor = .white
        tabs = list.enumerated().map { i, t in
            let b = RibbonTab(t.0, image: nil, target: self, action: #selector(pick(_:))); b.tag = i; return b
        }
        for b in [fileTab] + tabs {
            b.refusesFirstResponder = true; row.addArrangedSubview(b)
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
        }
        fold.target = self; fold.action = #selector(toggleFold(_:)); fold.imagePosition = .imageOnly; fold.refusesFirstResponder = true
        fold.toolTip = "Show or hide the ribbon (⌃F1)"; fold.setAccessibilityLabel("Show or hide the ribbon")
        about.target = self; about.action = #selector(showAbout); about.refusesFirstResponder = true; about.toolTip = "Version, license and keyboard shortcuts"
        body.drawsBackground = true; body.backgroundColor = Theme.ribbon; body.borderType = .noBorder
        body.hasHorizontalScroller = false; body.hasVerticalScroller = false; body.verticalScrollElasticity = .none
        for v in [row, about, fold, top, body, line] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        height = body.heightAnchor.constraint(equalToConstant: 88)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.leadingAnchor.constraint(equalTo: leadingAnchor), row.heightAnchor.constraint(equalToConstant: 26),
            fold.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), fold.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            about.trailingAnchor.constraint(equalTo: fold.leadingAnchor, constant: -4), about.topAnchor.constraint(equalTo: topAnchor), about.heightAnchor.constraint(equalToConstant: 26),
            fold.widthAnchor.constraint(equalToConstant: 26), fold.heightAnchor.constraint(equalToConstant: 22),
            top.topAnchor.constraint(equalTo: row.bottomAnchor), top.leadingAnchor.constraint(equalTo: leadingAnchor), top.trailingAnchor.constraint(equalTo: trailingAnchor), top.heightAnchor.constraint(equalToConstant: 1),
            body.topAnchor.constraint(equalTo: top.bottomAnchor), body.leadingAnchor.constraint(equalTo: leadingAnchor), body.trailingAnchor.constraint(equalTo: trailingAnchor), height,
            line.topAnchor.constraint(equalTo: body.bottomAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1), line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        show(0); showFold()
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func page(_ groups: [Group], target: AnyObject, made: inout [(FlatButton, Button)]) -> NSView {
        let page = NSStackView()
        page.spacing = 4; page.alignment = .top; page.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 0, right: 6)
        for g in groups {
            let row = NSStackView(); row.spacing = 1; row.alignment = .top
            for part in g.parts {
                switch part {
                case .large(let b):
                    let v = FlatButton(b.title + (b.menu ? " ▾" : ""), image: Theme.symbol(b.symbol, 19, b.color, canvas: NSSize(width: 32, height: 28)), target: target, action: b.action)
                    v.padding = NSSize(width: 5, height: 2)
                    v.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
                    v.heightAnchor.constraint(equalToConstant: 62).isActive = true
                    made.append((v, b)); row.addArrangedSubview(v)
                case .small(let list):
                    let column = NSStackView(); column.orientation = .vertical; column.alignment = .leading; column.spacing = 0
                    for b in list {
                        let v = FlatButton(b.title + (b.menu ? " ▾" : ""), image: Theme.symbol(b.symbol, 11, b.color, canvas: NSSize(width: 18, height: 16)), target: target, action: b.action)
                        v.imagePosition = .imageLeading; v.alignment = .left; v.font = .systemFont(ofSize: 12); v.padding = NSSize(width: 3, height: 0)
                        v.heightAnchor.constraint(equalToConstant: 20.5).isActive = true
                        made.append((v, b)); column.addArrangedSubview(v)
                    }
                    row.addArrangedSubview(column)
                }
            }
            let caption = NSTextField(labelWithString: g.title)
            caption.font = .systemFont(ofSize: 11); caption.textColor = Theme.dim
            let group = NSStackView(views: [row, caption]); group.orientation = .vertical; group.spacing = 3
            row.heightAnchor.constraint(equalToConstant: 62).isActive = true
            page.addArrangedSubview(group)
            let line = FillView(Theme.line); page.addArrangedSubview(line)
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true; line.heightAnchor.constraint(equalToConstant: 78).isActive = true
        }
        for (v, b) in made { v.toolTip = b.tip; v.refusesFirstResponder = true; v.setAccessibilityLabel(b.title) }
        return page
    }

    override func draw(_ dirtyRect: NSRect) { Theme.window.setFill(); bounds.fill() }

    @objc private func pick(_ sender: NSButton) {
        if isFolded { isFolded = false; onFold(false) }
        show(sender.tag)
    }
    @objc private func showAbout() { About.show() }
    @objc func toggleFold(_ sender: Any?) { isFolded.toggle(); onFold(isFolded) }
    private func showFold() {
        height.constant = isFolded ? 0 : 88
        fold.image = Theme.symbol(isFolded ? "chevron.down" : "chevron.up", 11, Theme.dim, canvas: NSSize(width: 16, height: 14))
        for (i, t) in tabs.enumerated() { t.isLit = i == current && !isFolded }
    }
    func show(_ i: Int) {
        current = i
        let page = pages[i]
        page.setFrameSize(NSSize(width: page.fittingSize.width, height: 88))
        body.documentView = page; page.scroll(.zero)
        showFold(); update()
    }
    func find(_ title: String) -> FlatButton? { buttons.first { $0.1.title == title }?.0 }
    func update() { for (v, b) in buttons { v.isEnabled = b.on(); v.isLit = b.lit() } }
}

/// The open tab joins the ribbon below it.
private final class RibbonTab: FlatButton {
    override func draw(_ dirtyRect: NSRect) {
        if isLit {
            Theme.ribbon.setFill(); bounds.fill()
            Theme.line.setFill()
            NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill(); NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        }
        cell?.drawInterior(withFrame: bounds, in: self)
    }
}
/// The blue File tab, which opens a menu.
private final class FileTab: FlatButton {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.pair(0x0078D7, 0x0F6CBD).setFill(); bounds.fill()
        cell?.drawInterior(withFrame: bounds, in: self)
    }
}
