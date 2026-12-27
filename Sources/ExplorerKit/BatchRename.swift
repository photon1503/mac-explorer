import AppKit

/// New names for several files at once.
struct BatchRename {
    enum Rule: Equatable {
        case number(name: String, start: Int)
        case replace(find: String, with: String, matchCase: Bool)
        case date(before: Bool)
    }
    let items: [FileItem]
    /// Names that are taken by other files, by folder, in lower case.
    private let taken: [String: Set<String>]

    init(_ items: [FileItem]) {
        self.items = items
        let own = Set(items.map { $0.url.path })
        taken = Dictionary(uniqueKeysWithValues: Set(items.map { Files.parent($0.url).path }).map { dir in
            let all = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            return (dir, Set(all.filter { !own.contains(Files.child(URL(fileURLWithPath: dir), $0).path) }.map(Self.plain)))
        })
    }
    private static func plain(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    /// The extension always stays.
    func names(_ rule: Rule) -> [String] {
        items.enumerated().map { i, item in
            let (stem, ext) = Files.split(item.name, isFolder: item.isFolder)
            switch rule {
            case .number(let name, let start):
                let digits = max(2, String(start + items.count - 1).count), n = String(start + i)
                return (name.isEmpty ? "" : name + " ") + String(repeating: "0", count: max(0, digits - n.count)) + n + ext
            case .replace(let find, let with, let matchCase):
                return find.isEmpty ? item.name : stem.replacingOccurrences(of: find, with: with, options: matchCase ? [] : .caseInsensitive) + ext
            case .date(let before):
                guard let d = item.modified.map(Self.day.string) else { return item.name }
                return (before ? "\(d) \(stem)" : "\(stem) \(d)") + ext
            }
        }
    }
    /// What is wrong with each name, or nil.
    func problems(_ names: [String]) -> [String?] {
        var seen: [String: Int] = [:]
        let keys = zip(items, names).map { Files.parent($0.url).path + "/" + Self.plain($1) }
        keys.forEach { seen[$0, default: 0] += 1 }
        return names.enumerated().map { i, n in
            if n.trimmingCharacters(in: .whitespaces).isEmpty || n == "." || n == ".." || n.contains("/") || n.contains(":") { return "not a possible name" }
            if Files.split(n, isFolder: items[i].isFolder).stem.trimmingCharacters(in: .whitespaces).isEmpty { return "not a possible name" }
            if n.utf8.count > 255 { return "too long" }
            if seen[keys[i]]! > 1 { return "same name twice" }
            return taken[Files.parent(items[i].url).path]?.contains(Self.plain(n)) == true ? "already exists" : nil
        }
    }
}

extension Operations {
    /// Renames all or, when one fails, none. Names may change places among the files.
    static func rename(_ list: [(url: URL, name: String)]) -> Outcome {
        var out = Outcome()
        let steps = list.map { (from: $0.url, to: Files.child(Files.parent($0.url), $0.name)) }.filter { $0.from.lastPathComponent != $0.to.lastPathComponent }
        do {
            // A name that another file of the list still has: first all go aside.
            let clash = steps.contains { s in exists(s.to) && !same(s.from, s.to) }
            var second = steps
            if clash {
                guard steps.allSatisfy({ s in !exists(s.to) || steps.contains { same($0.from, s.to) } }) else { throw OperationError("One of the new names is taken by another file.") }
                second = []
                for s in steps {
                    let aside = Files.child(Files.parent(s.from), ".rename-\(UUID().uuidString)")
                    try relocate(s.from, to: aside); out.moves.append((s.from, aside)); second.append((aside, s.to))
                }
            }
            for s in second {
                if exists(s.to), !same(s.from, s.to) { throw OperationError("“\(s.to.lastPathComponent)” already exists.") }
                try relocate(s.from, to: s.to); out.moves.append(s)
            }
            out.created = steps.map(\.to)
        } catch {
            let back = undo(out.moves)
            out = Outcome(error: back.error.map { OperationError("\(error.localizedDescription)\n\nSome files could not get their old name back: \($0.localizedDescription)") } ?? error)
        }
        return out
    }
}

/// The dialog: a rule, and every old and new name before anything changes.
final class RenameSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let plan: BatchRename, done: ([(url: URL, name: String)]) -> Void
    let mode = NSSegmentedControl(labels: ["Number", "Find and replace", "Add date"], trackingMode: .selectOne, target: nil, action: nil)
    let name = NSTextField(string: ""), start = NSTextField(string: "1"), find = NSTextField(string: ""), with = NSTextField(string: "")
    let matchCase = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil), place = NSPopUpButton()
    let ok = NSButton(title: "Rename", target: nil, action: nil), message = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var rows: [NSView] = []
    private(set) var names: [String] = [], problems: [String?] = []

    init(_ items: [FileItem], done: @escaping ([(url: URL, name: String)]) -> Void) {
        plan = BatchRename(items); self.done = done
        super.init(nibName: nil, bundle: nil)
        name.stringValue = Files.split(items[0].name, isFolder: items[0].isFolder).stem
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        func row(_ views: [NSView]) -> NSStackView { let s = NSStackView(views: views); s.spacing = 8; rows.append(s); return s }
        func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
        mode.selectedSegment = 0; mode.target = self; mode.action = #selector(changed(_:))
        place.addItems(withTitles: ["before the name", "after the name"])
        for c in [matchCase, place] as [NSControl] { c.target = self; c.action = #selector(changed(_:)) }
        for f in [name, start, find, with] { f.delegate = self }
        for f in [name, find, with] { f.widthAnchor.constraint(equalToConstant: 170).isActive = true }
        start.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let options = [row([label("Name:"), name, label("Start at:"), start]), row([label("Find:"), find, label("Replace with:"), with, matchCase]), row([label("Put the date of the last change"), place])]
        for (id, title) in [("old", "Now"), ("new", "New name")] {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = 300; table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.selectionHighlightStyle = .none; table.rowHeight = 20
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.widthAnchor.constraint(equalToConstant: 640).isActive = true; scroll.heightAnchor.constraint(equalToConstant: 260).isActive = true
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(stop(_:))); cancel.keyEquivalent = "\u{1b}"
        ok.target = self; ok.action = #selector(go(_:)); ok.keyEquivalent = "\r"
        message.textColor = Theme.red
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [message, gap, cancel, ok])
        let title = label("Rename \(plan.items.count) items"); title.font = .boldSystemFont(ofSize: 14)
        let all = NSStackView(views: [title, mode] + options + [scroll, bottom])
        all.orientation = .vertical; all.alignment = .leading; all.spacing = 12; all.translatesAutoresizingMaskIntoConstraints = false
        bottom.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        let box = NSView(); box.addSubview(all)
        NSLayoutConstraint.activate([all.topAnchor.constraint(equalTo: box.topAnchor, constant: 18), all.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20), all.widthAnchor.constraint(equalTo: scroll.widthAnchor),
                                     all.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20), all.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18)])
        view = box; changed(nil)
    }
    var rule: BatchRename.Rule {
        switch mode.selectedSegment {
        case 1: return .replace(find: find.stringValue, with: with.stringValue, matchCase: matchCase.state == .on)
        case 2: return .date(before: place.indexOfSelectedItem == 0)
        default: return .number(name: name.stringValue.trimmingCharacters(in: .whitespaces), start: min(max(0, Int(start.stringValue) ?? 1), 1_000_000))
        }
    }
    @objc func changed(_ sender: Any?) {
        for (i, r) in rows.enumerated() { r.isHidden = i != mode.selectedSegment }
        names = plan.names(rule); problems = plan.problems(names)
        let bad = problems.compactMap { $0 }, different = zip(plan.items, names).contains { $0.name != $1 }
        message.stringValue = bad.isEmpty ? "" : "\(bad.count) \(bad.count == 1 ? "name does" : "names do") not work: \(bad[0])."
        ok.isEnabled = bad.isEmpty && different
        table.reloadData()
    }
    func controlTextDidChange(_ note: Notification) { changed(nil) }
    @objc func stop(_ sender: Any?) { dismiss(nil) }
    @objc func go(_ sender: Any?) {
        view.window?.makeFirstResponder(nil); changed(nil)
        guard ok.isEnabled else { return }
        dismiss(nil); done(zip(plan.items, names).map { ($0.url, $1) })
    }

    func numberOfRows(in v: NSTableView) -> Int { plan.items.count }
    func tableView(_ v: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let new = column?.identifier.rawValue == "new", t = NSTextField(labelWithString: new ? names[row] : plan.items[row].name)
        t.lineBreakMode = .byTruncatingMiddle; t.toolTip = new ? problems[row] ?? t.stringValue : t.stringValue
        t.textColor = !new ? Theme.dim : problems[row] != nil ? Theme.red : Theme.text
        return t
    }
}
