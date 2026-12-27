import AppKit
import UniformTypeIdentifiers

/// What a file is, for the colours of the map.
enum FileKind: Int, CaseIterable {
    case pictures, films, music, archives, documents, programs, other
    var title: String { ["Pictures", "Films", "Music", "Archives", "Documents", "Programs", "Other"][rawValue] }
    var color: NSColor { Self.colors[rawValue] }
    private static let colors = [NSColor.pair(0x257DE0, 0x338CED), .pair(0xF47230, 0xE76624), .pair(0x00B894, 0x00A888), .pair(0xF2A600, 0xD28E05), .pair(0xEE7FAC, 0xE24D8B), .pair(0x008A17, 0x0AAC23), .pair(0x9A9A9A, 0x7A7A7A)]
    private static var known: [String: FileKind] = [:]
    static func of(_ name: String) -> FileKind {
        let e = (name as NSString).pathExtension.lowercased()
        if let k = known[e] { return k }
        var k = FileKind.other
        if e == "bin" { known[e] = k; return k } // to macOS an archive of the nineties
        if ["dmg", "iso", "zip", "gz", "xz", "7z", "rar", "tar", "tgz", "bz2", "pkg", "sparseimage"].contains(e) { k = .archives }
        else if ["fit", "fits", "xisf", "ser"].contains(e) { k = .pictures }
        else if ["dylib", "so", "a", "o", "jar", "dll", "exe", "class", "pyc"].contains(e) { k = .programs }
        else if let t = UTType(filenameExtension: e) {
            for (kind, types) in [(FileKind.pictures, [UTType.image]), (.films, [.movie, .video]), (.music, [.audio]), (.archives, [.archive, .diskImage]), (.programs, [.sourceCode, .executable, .application, .bundle, .framework]), (.documents, [.text, .compositeContent, .presentation, .spreadsheet, .database])] where types.contains(where: t.conforms) { k = kind; break }
        }
        known[e] = k; return k
    }
}

/// Every folder and file as an area as large as what it takes on the disk.
final class TreeMap: NSView {
    struct Tile { let rect: NSRect, folder: DiskFolder, file: String?, disk: Int64, depth: Int, kind: FileKind }
    private(set) var tiles: [Tile] = []
    private var scan: DiskScan?, folder: DiskFolder?
    var onOver: (Tile?) -> Void = { _ in }, onPick: (Tile) -> Void = { _ in }, onOpen: (Tile) -> Void = { _ in }
    /// The entry of the list that is marked there.
    var marked: String? { didSet { if marked != oldValue { needsDisplay = true } } }
    private var over: Int? { didSet { if over != oldValue { needsDisplay = true; onOver(over.map { tiles[$0] }) } } }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func show(_ s: DiskScan, _ f: DiskFolder) { scan = s; folder = f; layOut() }
    override func setFrameSize(_ s: NSSize) { let old = frame.size; super.setFrameSize(s); if s != old { layOut() } }
    private func layOut() {
        over = nil; tiles = []
        if let s = scan, let f = folder, bounds.width > 20, bounds.height > 20 { s.look { place(f, bounds.insetBy(dx: 1, dy: 1), 0) } }
        needsDisplay = true; setAccessibilityLabel("Map of the sizes, \(tiles.count) areas")
    }

    /// Fills a rectangle row by row, so that the areas stay close to squares.
    static func squares(_ sizes: [Double], _ box: NSRect) -> [NSRect] {
        var out: [NSRect] = [], left = box, i = 0, rest = sizes.reduce(0, +)
        while i < sizes.count, rest > 0, left.width > 0, left.height > 0 {
            let scale = Double(left.width * left.height) / rest, side = Double(min(left.width, left.height))
            var row = 0.0, worst = Double.infinity, n = 0
            while i + n < sizes.count {
                let next = row + sizes[i + n] * scale, thick = next / side
                let w = [sizes[i], sizes[i + n]].map { s -> Double in let long = s * scale / thick; return long > 0 ? max(long / thick, thick / long) : .infinity }.max()!
                if n > 0, w > worst { break }
                worst = w; row = next; n += 1
            }
            let thick = CGFloat(row / side); var at: CGFloat = 0
            for s in sizes[i..<i + n] {
                let long = CGFloat(s * scale) / max(thick, 1e-9)
                out.append(left.width >= left.height ? NSRect(x: left.minX, y: left.minY + at, width: thick, height: long) : NSRect(x: left.minX + at, y: left.minY, width: long, height: thick))
                at += long; rest -= s
            }
            if left.width >= left.height { left = NSRect(x: left.minX + thick, y: left.minY, width: max(0, left.width - thick), height: left.height) } else { left = NSRect(x: left.minX, y: left.minY + thick, width: left.width, height: max(0, left.height - thick)) }
            i += n
        }
        return out
    }
    static let header: CGFloat = 16
    private func place(_ f: DiskFolder, _ box: NSRect, _ depth: Int) {
        guard f.sum.disk > 0, tiles.count < 30_000 else { return }
        // Areas below about three points are not drawn one by one.
        let least = Int64(Double(f.sum.disk) * 9 / Double(box.width * box.height))
        var parts: [(disk: Int64, folder: DiskFolder?, file: String?)] = []
        for d in f.folders where d.sum.disk > least { parts.append((d.sum.disk, d, nil)) }
        for x in f.files where x.disk > least { parts.append((x.disk, nil, x.name)) }
        parts.sort { $0.disk > $1.disk }
        let rest = f.sum.disk - parts.reduce(0) { $0 + $1.disk }; if rest > 0 { parts.append((rest, nil, nil)) }
        for (p, r) in zip(parts, Self.squares(parts.map { Double($0.disk) }, box)) {
            guard let d = p.folder else { tiles.append(Tile(rect: r, folder: f, file: p.file, disk: p.disk, depth: depth, kind: p.file.map(FileKind.of) ?? .other)); continue }
            tiles.append(Tile(rect: r, folder: d, file: nil, disk: p.disk, depth: depth, kind: .other))
            var inner = r.insetBy(dx: r.width > 12 ? 2 : 0.5, dy: r.height > 12 ? 2 : 0.5)
            if Self.hasHeader(r) { inner.origin.y += Self.header - 2; inner.size.height -= Self.header - 2 }
            if inner.width > 3, inner.height > 3 { place(d, inner, depth + 1) }
        }
    }
    private static func hasHeader(_ r: NSRect) -> Bool { r.width > 56 && r.height > 40 }
    private func isGroup(_ i: Int) -> Bool { tiles[i].file == nil && i + 1 < tiles.count && tiles[i + 1].depth > tiles[i].depth }

    override func draw(_ dirty: NSRect) {
        Theme.window.setFill(); dirty.fill()
        let frame = NSColor.pair(0xECECEC, 0x2B2B2B), small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Theme.text]
        let onTile: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: NSColor.black]
        for (i, t) in tiles.enumerated() where t.rect.intersects(dirty) {
            let r = t.rect.insetBy(dx: t.rect.width > 5 ? 0.5 : 0.2, dy: t.rect.height > 5 ? 0.5 : 0.2), group = isGroup(i)
            if group { (i == over ? Theme.selected : frame).setFill(); r.fill() } else {
                let c = t.kind.color; c.setFill(); r.fill()
                if i == over { NSColor.white.withAlphaComponent(0.35).setFill(); r.fill(using: .sourceOver) }
            }
            guard let name = t.file ?? (t.depth >= 0 && (group || t.folder !== folder) && t.disk == t.folder.sum.disk ? t.folder.name : nil) else { continue }
            if group { if Self.hasHeader(t.rect) { text(name + "   " + ExplorerViewController.size(t.disk), small, NSRect(x: r.minX + 4, y: r.minY + 1, width: r.width - 8, height: 14)) } }
            else if r.width > 60, r.height > 20 {
                // Black on a light plate reads on each of the colours.
                let w = min(r.width - 6, (name as NSString).size(withAttributes: onTile).width + 6), plate = NSRect(x: r.minX + 3, y: r.minY + 3, width: w, height: 14)
                NSColor.white.withAlphaComponent(0.78).setFill(); plate.fill(using: .sourceOver); text(name, onTile, plate.insetBy(dx: 3, dy: 0))
            }
        }
        if let m = marked, let i = tiles.firstIndex(where: { $0.depth == 0 && ($0.file ?? $0.folder.name) == m }) {
            Theme.text.setStroke(); let p = NSBezierPath(rect: tiles[i].rect.insetBy(dx: 1, dy: 1)); p.lineWidth = 2; p.stroke()
        }
    }
    private func text(_ s: String, _ a: [NSAttributedString.Key: Any], _ r: NSRect) {
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
        (s as NSString).draw(with: r.offsetBy(dx: 0, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a.merging([.paragraphStyle: style]) { $1 })
    }

    // MARK: Pointer
    /// The deepest area at a point.
    func tile(at p: NSPoint) -> Int? { tiles.indices.last { tiles[$0].rect.contains(p) } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { over = tile(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { over = nil }
    override func mouseDown(with e: NSEvent) {
        guard let i = tile(at: convert(e.locationInWindow, from: nil)) else { return }
        e.clickCount == 2 ? onOpen(tiles[i]) : onPick(tiles[i])
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let i = tile(at: convert(e.locationInWindow, from: nil)) else { return nil }
        onPick(tiles[i]); return menu
    }
}

/// The colours of the map and what they stand for.
final class MapLegend: NSStackView {
    init() {
        super.init(frame: .zero); spacing = 12
        for k in FileKind.allCases {
            let chip = FillView(k.color), l = NSTextField(labelWithString: k.title); l.font = .systemFont(ofSize: 11); l.textColor = Theme.dim
            chip.widthAnchor.constraint(equalToConstant: 9).isActive = true; chip.heightAnchor.constraint(equalToConstant: 9).isActive = true
            let pair = NSStackView(views: [chip, l]); pair.spacing = 4; addArrangedSubview(pair)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}
