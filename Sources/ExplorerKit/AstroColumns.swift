import AppKit

/// What the headers of images say, read once for each version of a file.
enum AstroIndex {
    struct Field { var id: String, title: String, keys: [String], unit = "", width: CGFloat = 80 }
    static let fields: [Field] = [
        Field(id: "OBJECT", title: "Object", keys: ["OBJECT"], width: 110), Field(id: "FILTER", title: "Filter", keys: ["FILTER"], width: 60),
        Field(id: "EXPTIME", title: "Exposure", keys: ["EXPTIME", "EXPOSURE"], unit: " s", width: 72), Field(id: "GAIN", title: "Gain", keys: ["GAIN"], width: 48), Field(id: "OFFSET", title: "Offset", keys: ["OFFSET", "BLKLEVEL"], width: 54),
        Field(id: "CCD-TEMP", title: "Temperature", keys: ["CCD-TEMP", "SENSOR-TEMP"], unit: " °C", width: 88), Field(id: "SET-TEMP", title: "Set temperature", keys: ["SET-TEMP"], unit: " °C", width: 104),
        Field(id: "SIZE", title: "Dimensions", keys: ["·SIZE"], width: 104), Field(id: "BITS", title: "Bits", keys: ["·BITS"], width: 70),
        Field(id: "IMAGETYP", title: "Frame", keys: ["IMAGETYP", "FRAME"], width: 80), Field(id: "DATE-OBS", title: "Date taken (UTC)", keys: ["DATE-OBS", "DATE-LOC"], width: 140),
        Field(id: "XBINNING", title: "Binning", keys: ["XBINNING"], width: 56), Field(id: "BAYERPAT", title: "Bayer pattern", keys: ["BAYERPAT", "COLORTYP"], width: 90), Field(id: "INSTRUME", title: "Camera", keys: ["INSTRUME"], width: 140), Field(id: "TELESCOP", title: "Telescope", keys: ["TELESCOP"], width: 130),
        Field(id: "FOCALLEN", title: "Focal length", keys: ["FOCALLEN"], unit: " mm", width: 84), Field(id: "XPIXSZ", title: "Pixel size", keys: ["XPIXSZ", "PIXSIZE1"], unit: " µm", width: 70),
        Field(id: "RA", title: "RA", keys: ["OBJCTRA", "RA"], width: 90), Field(id: "DEC", title: "Dec", keys: ["OBJCTDEC", "DEC"], width: 90),
        Field(id: "FOCUSPOS", title: "Focuser", keys: ["FOCUSPOS", "FOCPOS"], width: 64), Field(id: "ROTATANG", title: "Rotation", keys: ["ROTATANG", "ROTATOR", "OBJCTROT"], unit: "°", width: 66), Field(id: "AIRMASS", title: "Airmass", keys: ["AIRMASS"], width: 64),
        Field(id: "OBSERVER", title: "Observer", keys: ["OBSERVER"], width: 100), Field(id: "SWCREATE", title: "Software", keys: ["SWCREATE", "CREATOR", "PROGRAM"], width: 130),
    ]
    static func field(_ id: String) -> Field { fields.first { $0.id == id } ?? Field(id: id, title: id, keys: [id], width: 90) }
    static let usual = ["OBJECT", "FILTER", "EXPTIME", "GAIN", "CCD-TEMP", "SIZE"]

    private static let lock = NSLock()
    private static var all: [String: [String: String]] = [:]
    private static func key(_ i: FileItem) -> String { "\(i.url.path)\u{0}\(i.size ?? 0)\u{0}\(i.modified?.timeIntervalSince1970 ?? 0)" }
    static func known(_ i: FileItem) -> [String: String]? { lock.lock(); defer { lock.unlock() }; return all[key(i)] }
    /// Not on the main thread: the file may be on a server. Empty when it cannot be read.
    @discardableResult static func read(_ i: FileItem) -> [String: String] {
        if let k = known(i) { return k }
        var d: [String: String] = [:]
        if let f = try? open(i) {
            for k in f.keywords.reversed() where !k.value.isEmpty { d[k.name.uppercased()] = String(k.value.prefix(300)) }
            d["·SIZE"] = "\(f.width) × \(f.height)" + (f.channels == 3 ? " RGB" : ""); d["·BITS"] = "\(f.format.bytes * 8)-bit" + (f.format.isFloat ? " float" : "")
        }
        lock.lock(); if all.count > 20000 { all = [:] }; all[key(i)] = d; lock.unlock()
        return d
    }
    private struct Enough: Error {}
    static func open(_ i: FileItem) throws -> AstroFile {
        if let z = Zip.split(i.url), !z.path.isEmpty {
            // The start of the packed file is enough for the header.
            let a = try Zip.archive(z.archive); guard let e = a.entry(z.path) else { throw OperationError("“\(i.name)” does not exist any more.") }
            var d = Data(); do { try a.open { fd in try a.read(e, fd) { d.append(contentsOf: $0); if d.count > 2 << 20 { throw Enough() } } } } catch is Enough {}
            return try AstroFile(i.name) { at, n in at < 0 || at >= d.count ? Data() : Data(d[Int(at)..<min(d.count, Int(at) + n)]) }
        }
        guard Remote.isRemote(i.url) else { return try AstroFile(i.url) }
        return try Remote.with(i.url) { s, p in
            let h = try s.open(p, .read); defer { s.drop(h) }
            var have = Data(), from: Int64 = 0
            return try AstroFile(i.name) { at, n in
                guard at >= 0, at < 1 << 50 else { throw OperationError("“\(i.name)” is damaged.") }
                if at < from || at + Int64(n) > from + Int64(have.count) {
                    // One question for many small pieces.
                    let r = SFTP.Reader(s, h, from: UInt64(at), size: UInt64(at) + 1); from = at; have = Data()
                    while have.count < max(n, 30_000), let d = try r.next() { have.append(d) }
                }
                let a = Int(at - from); return a >= have.count ? Data() : Data(have[a..<min(have.count, a + n)])
            }
        }
    }

    /// As a person reads it: "300 s", "-10 °C".
    static func text(_ id: String, _ d: [String: String]) -> String {
        let f = field(id); guard var v = f.keys.lazy.compactMap({ d[$0] }).first else { return "" }
        if let n = Double(v) { v = short(n) }
        if id == "XBINNING", let y = d["YBINNING"].flatMap(Double.init) { v += "×" + short(y) }
        if id == "DATE-OBS", v.count >= 19 { v = String(v.prefix(19)).replacingOccurrences(of: "T", with: " ") }
        return f.unit.isEmpty || Double(v) == nil ? v : v + f.unit
    }
    private static func short(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e12 { return String(Int(n)) }
        var s = String(format: abs(n) < 0.001 ? "%.6g" : "%.4f", n); if s.contains("."), !s.contains("e") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
        return s
    }
    static func facts(_ i: FileItem) -> [(String, String)] { guard let d = known(i) else { return [] }; return fields.compactMap { f in let t = text(f.id, d); return t.isEmpty ? nil : (f.title, t) } }
    /// The whole header, for reading.
    static func header(_ f: AstroFile) -> String {
        let wide = min(32, f.keywords.map(\.name.count).max() ?? 8)
        return "\(f.width) × \(f.height), \(f.channels == 3 ? "3 colours" : "1 channel"), \(f.format.bytes * 8)-bit\(f.format.isFloat ? " float" : "")\n\n" + f.keywords.map { k in
            k.name.padding(toLength: max(wide, k.name.count), withPad: " ", startingAt: 0) + (k.value.isEmpty ? "  " : "  " + k.value) + (k.comment.isEmpty ? "" : (k.value.isEmpty ? "" : "   / ") + k.comment)
        }.joined(separator: "\n") + "\n"
    }
}

final class ColumnHeader: NSTableHeaderView {
    var make: () -> NSMenu = { NSMenu() }
    override func menu(for e: NSEvent) -> NSMenu? { make() }
}

/// The columns to show, and those that only appear in folders with FITS or XISF images.
extension ExplorerViewController {
    static let columnsChanged = Notification.Name("ColumnsChanged")
    static let astro = "fits:"
    var chosenFields: [String] { get { defaults.stringArray(forKey: "fitsColumns") ?? AstroIndex.usual } }
    private var otherFields: [String] { defaults.stringArray(forKey: "fitsOther") ?? [] }

    @objc func columnsMenu(_ sender: Any?) { drop(makeColumnsMenu(), below: sender) }
    func makeColumnsMenu() -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        func add(_ title: String, _ id: String, _ on: Bool) { let i = m.addItem(withTitle: title, action: #selector(columnPicked(_:)), keyEquivalent: ""); i.target = self; i.representedObject = id; i.state = on ? .on : .off }
        let gone = defaults.stringArray(forKey: "hiddenColumns") ?? []
        for (id, title) in [("date", "Date modified"), ("type", "Type"), ("size", "Size")] { add(title, id, !gone.contains(id)) }
        m.addItem(.separator()); let t = m.addItem(withTitle: "In folders with FITS or XISF images:", action: nil, keyEquivalent: ""); t.isEnabled = false
        let on = chosenFields; for f in AstroIndex.fields { add(f.title, Self.astro + f.id, on.contains(f.id)) }
        for o in otherFields { add(o, Self.astro + o, on.contains(o)) }
        m.addItem(.separator()); m.addItem(withTitle: "Other Keyword…", action: #selector(otherColumn(_:)), keyEquivalent: "").target = self
        m.addItem(withTitle: "Reset Columns", action: #selector(resetColumns(_:)), keyEquivalent: "").target = self
        return m
    }
    @objc func columnPicked(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        func toggle(_ key: String, _ list: [String], _ v: String) { defaults.set(list.contains(v) ? list.filter { $0 != v } : list + [v], forKey: key) }
        if id.hasPrefix(Self.astro) { toggle("fitsColumns", chosenFields, String(id.dropFirst(Self.astro.count))) } else { toggle("hiddenColumns", defaults.stringArray(forKey: "hiddenColumns") ?? [], id) }
        NotificationCenter.default.post(name: Self.columnsChanged, object: nil)
    }
    @objc func resetColumns(_ sender: Any?) { for k in ["fitsColumns", "hiddenColumns", "fitsOther"] { defaults.removeObject(forKey: k) }; NotificationCenter.default.post(name: Self.columnsChanged, object: nil) }
    @objc func otherColumn(_ sender: Any?) {
        let a = NSAlert(), box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        a.messageText = "Show another keyword"; a.informativeText = "Its value in the FITS or XISF header gets a column."
        let some = selection.first(where: AstroFile.isOne) ?? items.first(where: AstroFile.isOne)
        box.addItems(withObjectValues: (some.flatMap(AstroIndex.known) ?? [:]).keys.filter { !$0.hasPrefix("·") }.sorted()); box.completes = true
        a.accessoryView = box; a.addButton(withTitle: "Show"); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = box
        if a.runModal() == .alertFirstButtonReturn { addColumn(box.stringValue) }
    }
    func addColumn(_ name: String) {
        let k = name.trimmingCharacters(in: .whitespaces).uppercased(); guard !k.isEmpty else { return }
        if !AstroIndex.fields.contains(where: { $0.id == k }), !otherFields.contains(k) { defaults.set(otherFields + [k], forKey: "fitsOther") }
        if !chosenFields.contains(k) { defaults.set(chosenFields + [k], forKey: "fitsColumns") }
        NotificationCenter.default.post(name: Self.columnsChanged, object: nil)
    }

    @objc func showColumns() {
        guard isViewLoaded else { return }
        let gone = defaults.stringArray(forKey: "hiddenColumns") ?? [], chosen = items.contains(where: AstroFile.isOne) ? chosenFields : []
        for c in table.tableColumns {
            let id = c.identifier.rawValue
            let hide = id.hasPrefix(Self.astro) ? !chosen.contains(String(id.dropFirst(Self.astro.count))) : ["date", "type", "size"].contains(id) ? gone.contains(id) : c.isHidden
            if c.isHidden != hide { c.isHidden = hide }
        }
        for id in chosen where table.tableColumn(withIdentifier: .init(Self.astro + id)) == nil {
            let f = AstroIndex.field(id), c = NSTableColumn(identifier: .init(Self.astro + id))
            c.title = f.title; c.width = f.width; c.minWidth = 36; c.maxWidth = 2000; c.sortDescriptorPrototype = NSSortDescriptor(key: Self.astro + id, ascending: true)
            table.addTableColumn(c)
            // After the name and the ones before it, where they are in view.
            if let to = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "date" }) { table.moveColumn(table.tableColumns.count - 1, toColumn: to) }
        }
        if !chosen.isEmpty, layout == .details { readHeaders() }
    }
    /// The headers of the files in view of the list, a few at a time; the list fills while they come.
    private func readHeaders() {
        for i in items where AstroFile.isOne(i) && AstroIndex.known(i) == nil && headersAsked.insert(i.url.path).inserted {
            headers.addOperation { [weak self] in
                guard self != nil else { return }
                AstroIndex.read(i); DispatchQueue.main.async { self?.headersCame() }
            }
        }
    }
    private func headersCame() {
        guard headerTimer == nil else { return }
        headerTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let s = self else { return }
            s.headerTimer = nil; guard s.renaming == nil else { s.headersCame(); return }
            if s.sort.field != nil { s.arrange(); return }
            let columns = IndexSet(s.table.tableColumns.indices.filter { s.table.tableColumns[$0].identifier.rawValue.hasPrefix(Self.astro) }), rows = s.table.rows(in: s.table.visibleRect)
            if rows.length > 0 { s.table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)), columnIndexes: columns) }
        }
    }
    func forgetHeaders() { headers.cancelAllOperations(); headersAsked = [] }
}
