import AppKit
import Quartz
import UniformTypeIdentifiers

/// Shows one file as preview, text or bytes, and edits text.
final class FileWindow: NSObject, NSWindowDelegate, NSTextViewDelegate {
    enum Mode: Int { case preview, text, bytes }
    final class Window: NSWindow {
        var onKey: (NSEvent) -> Bool = { _ in false }
        override func performKeyEquivalent(with e: NSEvent) -> Bool { onKey(e) || super.performKeyEquivalent(with: e) }
        override func keyDown(with e: NSEvent) { if !onKey(e) { super.keyDown(with: e) } }
        override func cancelOperation(_ sender: Any?) { performClose(sender) }
    }
    private(set) static var all: [FileWindow] = []
    /// Larger texts are shown page by page and cannot be edited.
    static let mostToShow = 8 << 20, mostToEdit = 64 << 20

    let window = Window(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let item: FileItem, url: URL
    let text = NSTextView(usingTextLayoutManager: false), pages = PageView(), preview = QLPreviewView(frame: .zero, style: .normal)!
    let modes = NSSegmentedControl(labels: ["Preview", "Text", "Hex"], trackingMode: .selectOne, target: nil, action: nil)
    let wrap = NSButton(checkboxWithTitle: "Wrap lines", target: nil, action: nil), edit = NSButton(title: "Edit", target: nil, action: nil), save = NSButton(title: "Save", target: nil, action: nil)
    let status = NSTextField(labelWithString: "")
    private let scroll = NSScrollView(), hold = NSView()
    /// For FITS and XISF, with the header in place of the text.
    private(set) var sky: AstroView?
    private(set) var mode = Mode.text, isEditing = false
    private(set) var isChanged = false { didSet { window.isDocumentEdited = isChanged; save.isEnabled = isChanged || isEditing && Remote.isRemote(item.url) } }
    private(set) var file: TextFile?
    private var early: TextFile?, size = 0, stamp: Date?, statusDue = false, starts: [Int] = []
    static var ask: (_ title: String, _ text: String, _ buttons: [String]) -> Int = { title, text, buttons in
        let a = NSAlert(); a.messageText = title; a.informativeText = text; buttons.forEach { a.addButton(withTitle: $0) }
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// Reads the file first, in the background: it may be on a slow share.
    static func open(_ item: FileItem, _ url: URL, edit: Bool) {
        if all.contains(where: { $0.item.url.path == item.url.path }) { show(item, url, edit: edit); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var f: TextFile?
            if let r = try? FileReader(url), r.size <= (edit ? mostToEdit : mostToShow), !TextFile.looksBinary(Data(r.read(0, 8192))) { f = (try? Data(contentsOf: url)).flatMap(TextFile.decode) }
            DispatchQueue.main.async { show(item, url, edit: edit, f) }
        }
    }
    /// `url` is the copy on this Mac when the item is on a server.
    @discardableResult static func show(_ item: FileItem, _ url: URL, edit: Bool, _ read: TextFile? = nil) -> FileWindow? {
        if let w = all.first(where: { $0.item.url.path == item.url.path }) { w.window.makeKeyAndOrderFront(nil); if edit { w.startEditing(nil) }; return w }
        do {
            let w = try FileWindow(item, url, read); all.append(w)
            if edit, !w.canEdit {
                if ask("“\(item.name)” is not a text that can be edited here.", Zip.isInside(item.url) ? "It is inside a zip file. Extract it first." : w.size > mostToEdit ? "It is larger than \(ExplorerViewController.size(Int64(mostToEdit)))." : "", ["View", "Cancel"]) != 0 { all.removeAll { $0 === w }; return nil }
            }
            if let last = all.dropLast().last { w.window.setFrameOrigin(NSPoint(x: last.window.frame.minX + 24, y: last.window.frame.minY - 24)) } else { w.window.center() }
            w.window.makeKeyAndOrderFront(nil); if edit, w.canEdit { w.startEditing(nil) } else { w.focus() }
            return w
        } catch { _ = ask("“\(item.name)” could not be opened.", ExplorerViewController.explain(error), ["OK"]); return nil }
    }

    private init(_ item: FileItem, _ url: URL, _ read: TextFile?) throws {
        self.item = item; self.url = url
        let reader = try FileReader(url); size = reader.size
        super.init()
        stamp = Self.date(url); pages.reader = reader; early = read
        let start = Data(reader.read(0, 8192)), binary = TextFile.looksBinary(start), type = UTType(filenameExtension: url.pathExtension)
        // What macOS can show as a picture, film or document, and what is no text anyway.
        let looks = type.map { t in [UTType.image, .audiovisualContent, .pdf, .presentation, .spreadsheet, .rtf, .rtfd, .font].contains(where: t.conforms) || binary && t.conforms(to: .compositeContent) } ?? false
        if AstroFile.isOne(item), let f = try? AstroFile(url) { sky = AstroView(frame: .zero); early = TextFile(text: AstroIndex.header(f)) }
        mode = looks && !(type?.conforms(to: .svg) ?? false) ? .preview : binary ? .bytes : .text
        build()
        if sky != nil { modes.setLabel("Header", forSegment: Mode.text.rawValue); mode = .preview }
        modes.setEnabled(!binary || sky != nil, forSegment: Mode.text.rawValue); show(mode)
    }
    private static func date(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: Files.real(u).path))?[.modificationDate] as? Date }
    var canEdit: Bool { sky == nil && modes.isEnabled(forSegment: Mode.text.rawValue) && size <= Self.mostToEdit && !Zip.isInside(item.url) }

    private func build() {
        window.title = item.name; window.isReleasedWhenClosed = false; window.isRestorable = false; window.tabbingMode = .disallowed; window.delegate = self; window.contentMinSize = NSSize(width: 480, height: 240)
        if item.url.path == url.path { window.representedURL = url }
        window.onKey = { [unowned self] in self.key($0) }
        modes.target = self; modes.action = #selector(modePicked(_:)); modes.controlSize = .small
        wrap.target = self; wrap.action = #selector(wrapPicked(_:)); wrap.controlSize = .small; wrap.state = UserDefaults.standard.object(forKey: "viewerWrap") as? Bool ?? true ? .on : .off
        for (b, a, tip) in [(edit, #selector(startEditing(_:)), "Edit this text (\(FKeys.name(.edit) ?? "⌘E"))"), (save, #selector(saveFile(_:)), "Save (⌘S)")] { b.target = self; b.action = a; b.bezelStyle = .rounded; b.controlSize = .small; b.toolTip = tip }
        save.isHidden = true; save.isEnabled = false; edit.isEnabled = canEdit
        status.font = .systemFont(ofSize: 12); status.textColor = Theme.dim; status.lineBreakMode = .byTruncatingTail; status.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular); text.textColor = Theme.text; text.backgroundColor = Theme.window; text.insertionPointColor = Theme.text
        text.isRichText = false; text.importsGraphics = false; text.isEditable = false; text.allowsUndo = true; text.usesFindBar = true; text.isIncrementalSearchingEnabled = true; text.delegate = self
        // A text file keeps every sign as it was typed.
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false; text.isAutomaticTextReplacementEnabled = false; text.isAutomaticSpellingCorrectionEnabled = false; text.isAutomaticLinkDetectionEnabled = false; text.isAutomaticDataDetectionEnabled = false; text.smartInsertDeleteEnabled = false; text.isContinuousSpellCheckingEnabled = false
        text.textContainerInset = NSSize(width: 6, height: 8); text.isVerticallyResizable = true; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude); text.autoresizingMask = [.width]
        text.layoutManager?.allowsNonContiguousLayout = true // long texts show at once
        text.setAccessibilityLabel("Text")
        scroll.documentView = text; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .noBorder; scroll.backgroundColor = Theme.window
        preview.shouldCloseWithWindow = false; preview.autostarts = false
        pages.onMove = { [unowned self] in self.showStatus() }
        let space = NSView(), top = NSStackView(views: [modes, wrap, space, edit, save]), back = FillView(Theme.window), line = FillView(Theme.line)
        space.setContentHuggingPriority(.init(1), for: .horizontal); top.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for v in [top, line, hold, status] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: back.topAnchor), top.heightAnchor.constraint(equalToConstant: 34), top.leadingAnchor.constraint(equalTo: back.leadingAnchor), top.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            line.topAnchor.constraint(equalTo: top.bottomAnchor), line.heightAnchor.constraint(equalToConstant: 1), line.leadingAnchor.constraint(equalTo: back.leadingAnchor), line.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            hold.topAnchor.constraint(equalTo: line.bottomAnchor), hold.leadingAnchor.constraint(equalTo: back.leadingAnchor), hold.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            status.topAnchor.constraint(equalTo: hold.bottomAnchor, constant: 5), status.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 10), status.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -10), status.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -5),
        ])
        sky?.onShow = { [unowned self] in self.showStatus() }
        for v in [scroll, pages, preview, sky].compactMap({ $0 }) as [NSView] { v.frame = hold.bounds; v.autoresizingMask = [.width, .height]; hold.addSubview(v) }
        window.contentView = back; applyWrap()
        if sky != nil { window.setContentSize(NSSize(width: 980, height: 720)) }
    }

    // MARK: Showing
    @objc func modePicked(_ sender: Any?) { show(Mode(rawValue: modes.selectedSegment) ?? .text) }
    func show(_ m: Mode) {
        // While editing, the other views would show the old state on the disk.
        if isEditing, m != .text { modes.selectedSegment = Mode.text.rawValue; NSSound.beep(); return }
        mode = m; modes.selectedSegment = m.rawValue
        let paged = m == .bytes || m == .text && sky == nil && file == nil && size > Self.mostToShow
        if m == .text, !paged { load() }
        pages.isText = m == .text; pages.isHidden = !paged; scroll.isHidden = m != .text || paged; preview.isHidden = m != .preview || sky != nil; sky?.isHidden = m != .preview
        preview.previewItem = m == .preview && sky == nil ? url as NSURL : nil; if m == .preview { sky?.show(url) }
        wrap.isHidden = m != .text || paged; if paged { pages.go(to: 0) }
        focus(); showStatus()
    }
    private func load() {
        guard file == nil else { return }
        guard let f = early ?? (try? Data(contentsOf: url)).flatMap(TextFile.decode) else { modes.setEnabled(false, forSegment: Mode.text.rawValue); edit.isEnabled = false; if mode == .text { DispatchQueue.main.async { self.show(.bytes) } }; return }
        early = nil; file = f; text.string = f.text; text.setSelectedRange(NSRange(location: 0, length: 0)); text.scrollToBeginningOfDocument(nil); countLines()
    }
    func focus() { window.makeFirstResponder(!pages.isHidden ? pages : !scroll.isHidden ? text : sky) }
    @objc private func wrapPicked(_ sender: Any?) { UserDefaults.standard.set(wrap.state == .on, forKey: "viewerWrap"); applyWrap() }
    private func applyWrap() {
        let on = wrap.state == .on, huge = CGFloat.greatestFiniteMagnitude
        text.isHorizontallyResizable = !on; text.textContainer?.widthTracksTextView = on
        text.textContainer?.containerSize = NSSize(width: on ? scroll.contentSize.width : huge, height: huge)
        if on { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) }
        text.needsDisplay = true
    }
    private func countLines() {
        let s = text.string as NSString; starts = [0]; var at = 0
        while at < s.length { var end = 0; s.getLineStart(nil, end: &end, contentsEnd: nil, for: NSRange(location: at, length: 0)); if end <= at { break }; at = end; if at < s.length || s.character(at: at - 1) == 10 { starts.append(at) } }
    }
    func showStatus() {
        let whole = ExplorerViewController.size(Int64(size))
        if !pages.isHidden { status.stringValue = "\(whole)     " + pages.words; return }
        guard mode == .text, let f = file else { status.stringValue = whole + "     " + item.type; return }
        let at = text.selectedRange().location; var low = 0, high = starts.count
        while high - low > 1 { let m = (low + high) / 2; if starts[m] <= at { low = m } else { high = m } }
        status.stringValue = "Line \(low + 1) of \(starts.count), column \(at - starts[low] + 1)     \(f.words)     \(whole)"
    }
    func textViewDidChangeSelection(_ n: Notification) { statusSoon() }
    private func statusSoon() { guard !statusDue else { return }; statusDue = true; DispatchQueue.main.async { self.statusDue = false; self.showStatus() } }

    // MARK: Editing
    @objc func startEditing(_ sender: Any?) {
        guard canEdit, !isEditing else { return }
        load(); guard file != nil else { return }
        show(.text); isEditing = true; text.isEditable = true; edit.isHidden = true; save.isHidden = false
        for i in [Mode.preview, .bytes] { modes.setEnabled(false, forSegment: i.rawValue) }
        window.title = item.name + " — Edit"; focus()
    }
    private var recount: Timer?
    func textDidChange(_ n: Notification) {
        if !isChanged { isChanged = true }
        // Counted when typing pauses, so that a long text stays quick.
        recount?.invalidate(); recount = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in self?.countLines(); self?.showStatus() }
    }
    @objc func saveFile(_ sender: Any?) { _ = store() }
    @discardableResult func store() -> Bool {
        if !isChanged, item.url.path != url.path { Checkout.shared.sendAgain(item) }
        guard isEditing, isChanged, var f = file else { return true }
        if let now = Self.date(url), now != stamp, Self.ask("“\(item.name)” was changed by another app.", "If you save, those changes are lost.", ["Cancel", "Save Anyway"]) != 1 { return false }
        f.text = text.string
        var data = f.encode()
        if data == nil {
            guard Self.ask("Some characters do not fit the encoding of this file.", "It can be saved as UTF-8 instead, which knows all of them.", ["Save as UTF-8", "Cancel"]) == 0 else { return false }
            f.encoding = .utf8; f.mark = []; data = f.encode()
        }
        do { try TextFile.write(data!, to: url) } catch { _ = Self.ask("“\(item.name)” could not be saved.", ExplorerViewController.explain(error), ["OK"]); return false }
        file = f; size = data!.count; stamp = Self.date(url); isChanged = false; text.breakUndoCoalescing(); showStatus()
        if item.url.path != url.path { Checkout.shared.watch(item); Checkout.shared.look(now: true) }
        NotificationCenter.default.post(name: Checkout.sent, object: Files.parent(item.url).path)
        return true
    }
    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard isChanged else { return true }
        switch Self.ask("Save the changes to “\(item.name)”?", "They are lost if you do not save them.", ["Save", "Cancel", "Do Not Save"]) { case 0: return store(); case 2: isChanged = false; return true; default: return false }
    }
    func windowWillClose(_ n: Notification) { recount?.invalidate(); preview.previewItem = nil; preview.close(); DispatchQueue.main.async { Self.all.removeAll { $0 === self } } }
    /// Before quitting: false when the person wants to stay.
    static func mayQuit() -> Bool { for w in all where w.isChanged { w.window.makeKeyAndOrderFront(nil); if !w.windowShouldClose(w.window) { return false } }; return true }

    // MARK: Keys
    private func key(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown else { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift]), c = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods.isEmpty {
            if e.keyCode == 53, text.window?.firstResponder === text || !pages.isHidden || mode == .preview { window.performClose(nil); return true }
            if mode == .preview, let s = sky, s.key(e) { return true }
            switch FKeys.action(e) { case .edit?: startEditing(nil); return true; case .view?: window.performClose(nil); return true; case .some: return true; default: return false }
        }
        if mode == .preview, let s = sky, mods == .command, "a+-=01".contains(c), !c.isEmpty { return s.key(e) }
        switch (mods, c) {
        case (.command, "s"): saveFile(nil)
        case (.command, "e"): startEditing(nil)
        case (.command, "f"): pages.isHidden ? find(.showFindInterface) : pages.askFind()
        case ([.command, .option], "f"): if isEditing { find(.showReplaceInterface) }
        case (.command, "g"): pages.isHidden ? find(.nextMatch) : pages.findNext()
        case ([.command, .shift], "g"): find(.previousMatch)
        case ([.command, .shift], "z"): text.undoManager?.redo()
        case (.command, "+"), (.command, "="), ([.command, .shift], "+"), ([.command, .shift], "="): zoom(1)
        case (.command, "-"): zoom(-1)
        default: return false
        }
        return true
    }
    private func zoom(_ by: CGFloat) { let s = min(40, max(8, (text.font?.pointSize ?? 12) + by)); text.font = .monospacedSystemFont(ofSize: s, weight: .regular); pages.fontSize = s }
    private func find(_ a: NSTextFinder.Action) {
        guard mode == .text else { return }
        let i = NSMenuItem(); i.tag = a.rawValue; text.performTextFinderAction(i)
    }
}

/// Shows a file of any size page by page, as text or as bytes, and reads only what is on the page.
final class PageView: NSView {
    var reader: FileReader?
    var isText = false
    var fontSize: CGFloat = 12 { didSet { needsDisplay = true } }
    var onMove: () -> Void = {}
    private(set) var top = 0
    private var hit: Int?, wanted = "", searchId = 0, isSearching = false, wheel: CGFloat = 0
    private let bar = NSScroller()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        bar.scrollerStyle = .legacy; bar.target = self; bar.action = #selector(scrolled(_:)); bar.isEnabled = true; addSubview(bar); setAccessibilityLabel("File contents")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); let w = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy); bar.frame = NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height) }
    private var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    private var line: CGFloat { ceil(fontSize * 1.35) }
    var rows: Int { max(1, Int((bounds.height - 8) / line)) }
    var words: String {
        let n = reader?.size ?? 0, part = n > 0 ? Int(Double(top) / Double(n) * 100) : 0
        return isSearching ? "Searching for “\(wanted)”…" : "Position \(top.formatted()) of \(n.formatted()) (\(part)%)"
    }

    func go(to at: Int) {
        guard let r = reader else { return }
        // The last page stays full.
        let n = r.size, last = isText ? r.up(n, rows) : max(0, (n + 15) / 16 - rows) * 16
        let to = min(max(0, at), last); top = isText ? (to == last ? last : r.line(to)) : to / 16 * 16
        bar.doubleValue = last > 0 ? Double(top) / Double(last) : 0; bar.knobProportion = CGFloat(max(0.03, min(1, Double(rows * (isText ? 80 : 16)) / Double(max(n, 1)))))
        needsDisplay = true; onMove()
    }
    func move(_ lines: Int) {
        guard let r = reader, lines != 0 else { return }
        go(to: isText ? (lines > 0 ? r.down(top, lines) : r.up(top, -lines)) : top + lines * 16)
    }
    @objc private func scrolled(_ s: NSScroller) {
        switch s.hitPart {
        case .decrementPage: move(-rows)
        case .incrementPage: move(rows)
        default: go(to: Int(s.doubleValue * Double(reader?.size ?? 0)))
        }
    }
    override func scrollWheel(with e: NSEvent) {
        wheel -= e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * line * 3
        let n = Int(wheel / line); if n != 0 { wheel -= CGFloat(n) * line; move(n) }
    }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self) }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 121, 49: move(rows - 1)
        case 116: move(1 - rows)
        case 115: go(to: 0)
        case 119: go(to: Int.max / 2)
        default: super.keyDown(with: e)
        }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); if reader != nil { needsDisplay = true } }

    /// The lines on the page, and where each begins.
    func page() -> [(at: Int, text: String)] {
        guard let r = reader else { return [] }
        if isText {
            let b = r.read(top, FileReader.block), s = FileReader.starts(b)
            return s.prefix(rows + 1).enumerated().map { i, from in
                var end = i + 1 < s.count ? s[i + 1] : b.count
                while end > from, b[end - 1] == 10 || b[end - 1] == 13 { end -= 1 }
                return (top + from, String(decoding: b[from..<end], as: UTF8.self).replacingOccurrences(of: "\t", with: "    "))
            }
        }
        let b = r.read(top, (rows + 1) * 16)
        return stride(from: 0, to: b.count, by: 16).map { from in
            let part = b[from..<min(b.count, from + 16)]
            var hex = part.enumerated().map { String(format: "%02x", $1) + ($0 == 7 ? "  " : " ") }.joined(); hex += String(repeating: " ", count: max(0, 49 - hex.count))
            return (top + from, String(format: "%010llx  ", UInt64(top + from)) + hex + " " + String(part.map { $0 > 31 && $0 < 127 ? Character(UnicodeScalar($0)) : "·" }))
        }
    }
    override func draw(_ dirty: NSRect) {
        Theme.window.setFill(); bounds.fill()
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.text], all = page()
        for (i, l) in all.enumerated() {
            let y = 4 + CGFloat(i) * line
            if let h = hit, h >= l.at, i + 1 < all.count ? h < all[i + 1].at : true { Theme.selected.setFill(); NSRect(x: 0, y: y, width: bounds.width, height: line).fill() }
            (l.text as NSString).draw(at: NSPoint(x: 10, y: y), withAttributes: a)
        }
    }

    // MARK: Search
    func askFind() {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); f.stringValue = wanted
        a.messageText = "Find in this file"; a.accessoryView = f; a.addButton(withTitle: "Find"); a.addButton(withTitle: "Cancel"); a.layout(); a.window.initialFirstResponder = f
        RunLoop.main.perform(inModes: [.modalPanel]) { a.window.makeFirstResponder(f) }
        if a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty { find(f.stringValue) }
    }
    func find(_ s: String) { wanted = s; hit = nil; findNext(from: top) }
    func findNext() { if wanted.isEmpty { askFind() } else { findNext(from: hit.map { $0 + 1 } ?? top) } }
    private func findNext(from: Int) {
        guard let r = reader else { return }
        searchId += 1; let id = searchId, what = wanted; isSearching = true; onMove()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let at = r.find(what, from: from, stop: { self == nil || self!.searchId != id })
            DispatchQueue.main.async {
                guard let s = self, id == s.searchId else { return }
                s.isSearching = false; s.hit = at ?? s.hit
                if let at = at { s.go(to: s.isText ? r.up(r.line(at), s.rows / 3) : at - s.rows / 3 * 16) } else { NSSound.beep(); s.onMove() }
            }
        }
    }
}
