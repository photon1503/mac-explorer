import AppKit

/// Turns the faint numbers of an astronomical image into a picture, as the automatic stretch of PixInsight does (Ctrl+A there).
struct Stretch: Equatable {
    var low: Float = 0, mid: Float = 0.5, high: Float = 1
    /// The background gets this brightness, and black begins 2.8 deviations below it.
    static let background: Float = 0.25, clip: Float = -2.8
    /// The midtones transfer function.
    static func mtf(_ m: Float, _ x: Float) -> Float { x <= 0 ? 0 : x >= 1 ? 1 : (m - 1) * x / ((2 * m - 1) * x - m) }
    func callAsFunction(_ v: Float) -> Float { Self.mtf(mid, min(1, max(0, (v - low) / (high - low)))) }

    /// One for each channel; with `linked` the same for all, so that the colours stay as they are in the file.
    static func auto(_ samples: [[Float]], linked: Bool) -> [Stretch] {
        func middle(_ a: inout [Float]) -> Float { guard !a.isEmpty else { return 0 }; a.sort(); return a[a.count / 2] }
        let each = samples.map { s -> (Float, Float) in
            var a = s; let m = middle(&a); var d = a.map { abs($0 - m) }
            return (m, 1.4826 * middle(&d))
        }
        func make(_ m: Float, _ d: Float, _ inverted: Bool) -> Stretch {
            if inverted { let h = d == 0 ? 1 : min(1, max(0, m - clip * d)); return Stretch(low: 0, mid: mtf(h - m, background), high: max(h, 0.0001)) }
            let l = d == 0 ? 0 : min(1, max(0, m + clip * d)); return Stretch(low: min(l, 0.9999), mid: mtf(background, m - l), high: 1)
        }
        guard linked, each.count > 1 else { return each.map { make($0.0, $0.1, $0.0 > 0.5) } }
        let inverted = each.filter { $0.0 > 0.5 }.count * 2 > each.count, all = each.map { make($0.0, $0.1, inverted) }, n = Float(each.count), m = each.map(\.0).reduce(0, +) / n
        let low = all.map(\.low).reduce(0, +) / n, high = all.map(\.high).reduce(0, +) / n
        return each.map { _ in inverted ? Stretch(low: 0, mid: mtf(high - m, background), high: high) : Stretch(low: low, mid: mtf(background, m - low), high: 1) }
    }
}

enum AstroPicture {
    struct Options: Hashable {
        var stretch = true, linked = true
        static var saved: Options {
            get { let d = UserDefaults.standard; return Options(stretch: !d.bool(forKey: "astroLinear"), linked: !d.bool(forKey: "astroUnlinked")) }
            set { let d = UserDefaults.standard; d.set(!newValue.stretch, forKey: "astroLinear"); d.set(!newValue.linked, forKey: "astroUnlinked"); cache.removeAllObjects() }
        }
    }
    /// Rounding can give a little more than 1, which is white; what is no number is black.
    static func level(_ t: Float) -> UInt8 { t > 0 ? UInt8(min(t, 1) * 255 + 0.5) : 0 }
    /// A picture of at most `most` pixels on its longer side. Reads the file twice: a part of the rows to measure, then what is shown.
    static func draw(_ url: URL, most: Int, _ o: Options, quick: Bool = false, stop: () -> Bool = { false }) throws -> (image: CGImage, file: AstroFile) {
        let f = try AstroFile(url), r = try f.rows(url), w = f.width, h = f.height, n = f.channels
        let k = max(1, (max(w, h) + most - 1) / most), ow = (w + k - 1) / k, oh = (h + k - 1) / k
        var row = [Float](repeating: 0, count: w)
        // Measure: some hundred thousand numbers tell the middle and the spread as well as all of them.
        let ys = max(1, h / 300), xs = max(1, w / 1000); var samples = [[Float]](repeating: [], count: n), least = Float.infinity, top = -Float.infinity
        for c in 0..<n {
            samples[c].reserveCapacity((h / ys + 1) * (w / xs + 1))
            for y in stride(from: 0, to: h, by: ys) {
                if stop() { throw TransferJob.Cancelled() }
                try r.read(y, c, &row)
                for x in 0..<w where row[x].isFinite { if row[x] < least { least = row[x] }; if row[x] > top { top = row[x] } }
                for x in stride(from: (y / ys) % xs, to: w, by: xs) where row[x].isFinite { samples[c].append(row[x]) }
            }
        }
        if least > top { least = 0; top = 1 }
        // Fractions are from 0 to 1 as a rule; anything else is spread over what is there.
        var low = Float(f.known?.0 ?? 0), high = Float(f.known?.1 ?? 1)
        if f.known == nil, !(f.format.isFloat && least >= 0 && top <= 1) { if !f.format.isFloat, least >= 0, top <= 65535 { high = 65535 } else { low = least; high = top } }
        if high <= low { high = low + 1 }
        let span = high - low
        for c in 0..<n { for i in samples[c].indices { samples[c][i] = (samples[c][i] - low) / span } }
        let curves = o.stretch ? Stretch.auto(samples, linked: o.linked) : [Stretch](repeating: Stretch(), count: n)
        // Draw: each point is the mean of the pixels below it.
        let per = n == 3 ? 4 : 1; guard ow * oh * per > 0, var bytes = Optional([UInt8](repeating: 255, count: ow * oh * per)) else { throw OperationError("The image is too large.") }
        var sum = [Float](repeating: 0, count: ow), count = [Float](repeating: 0, count: ow)
        let some = quick ? max(1, k / 4) : 1
        for c in 0..<n {
            let s = curves[c], m = s.mid, a = 1 / (span * (s.high - s.low)), b = -(low + s.low * span) * a
            for oy in 0..<oh {
                if stop() { throw TransferJob.Cancelled() }
                for i in 0..<ow { sum[i] = 0; count[i] = 0 }
                for y in stride(from: oy * k, to: min(h, (oy + 1) * k), by: some) {
                    try r.read(y, c, &row)
                    row.withUnsafeBufferPointer { row in sum.withUnsafeMutableBufferPointer { sum in count.withUnsafeMutableBufferPointer { count in
                        var i = 0, x = 0
                        while i < ow { let end = min(w, x + k); var t: Float = 0, q: Float = 0; while x < end { let v = row[x]; if v.isFinite { t += v; q += 1 }; x += 1 }; sum[i] += t; count[i] += q; i += 1 }
                    } } }
                }
                bytes.withUnsafeMutableBufferPointer { p in
                    var at = oy * ow * per + c
                    for i in 0..<ow { let v = count[i] > 0 ? sum[i] / count[i] * a + b : 0; p[at] = level(Stretch.mtf(m, v)); at += per }
                }
            }
        }
        let space = n == 3 ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
        guard let p = CGDataProvider(data: Data(bytes) as CFData), let image = CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: per * 8, bytesPerRow: ow * per, space: space, bitmapInfo: CGBitmapInfo(rawValue: n == 3 ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw OperationError("The image is too large.") }
        return (image, f)
    }

    // MARK: Icons
    final class Ticket { var isOff = false }
    static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 600; return c }()
    private static let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated; return q }()
    static func icon(_ i: FileItem, _ side: CGFloat, _ done: @escaping (NSImage) -> Void) -> Ticket {
        let t = Ticket(), o = Options.saved, most = Int(side * 2), key = "\(i.url.path) \(i.size ?? 0) \(i.modified?.timeIntervalSince1970 ?? 0) \(most)" as NSString
        if let p = cache.object(forKey: key) { done(p); return t }
        queue.addOperation {
            guard !t.isOff, let d = try? draw(i.url, most: most, o, quick: true, stop: { t.isOff }) else { return }
            let scale = side / CGFloat(max(d.image.width, d.image.height)), p = NSImage(cgImage: d.image, size: NSSize(width: CGFloat(d.image.width) * scale, height: CGFloat(d.image.height) * scale))
            DispatchQueue.main.async { cache.setObject(p, forKey: key); if !t.isOff { done(p) } }
        }
        return t
    }
    /// For Quick Look, which cannot read these files: a picture in the temporary folder.
    private static var glances: [String: URL] = [:], coming: Set<String> = []
    static func glance(_ url: URL, _ done: @escaping () -> Void) -> URL? {
        let o = Options.saved, m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, key = "\(url.path) \(m?.timeIntervalSince1970 ?? 0) \(o)"
        if let u = glances[key], Operations.exists(u) { return u }
        if coming.insert(key).inserted {
            queue.addOperation {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Simple Explorer pictures/\(UUID().uuidString)"), to = Files.child(dir, url.lastPathComponent + ".jpg")
                if let d = try? draw(url, most: 3000, o), let j = NSBitmapImageRep(cgImage: d.image).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try? j.write(to: to)
                    DispatchQueue.main.async { glances[key] = to; done() } // one that fails is not tried again and again
                }
            }
        }
        return nil
    }
    static func forget() { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("Simple Explorer pictures")); glances = [:]; coming = [] }
}

/// The viewer: zoom with the wheel, a pinch or a double click, and move by dragging.
final class AstroView: NSView {
    private final class Page: NSView { override var isFlipped: Bool { true }; override var wantsUpdateLayer: Bool { true }; override func updateLayer() {} }
    private final class Middle: NSClipView {
        override func constrainBoundsRect(_ r: NSRect) -> NSRect {
            var r = super.constrainBoundsRect(r); guard let d = documentView?.frame else { return r }
            if r.width > d.width { r.origin.x = (d.width - r.width) / 2 }; if r.height > d.height { r.origin.y = (d.height - r.height) / 2 }
            return r
        }
    }
    let scroll = NSScrollView(), message = NSTextField(labelWithString: "")
    private let page = Page(), bar = NSStackView(), auto = NSButton(checkboxWithTitle: "Auto stretch", target: nil, action: nil), link = NSButton(checkboxWithTitle: "Link RGB", target: nil, action: nil), words = NSTextField(labelWithString: "")
    private(set) var url: URL?, picture: CGImage?, file: AstroFile?
    private var ticket = AstroPicture.Ticket(), size = NSSize.zero, isFit = true
    /// Larger ones are shown at half the size or less.
    var most = 12000
    var onShow: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        page.wantsLayer = true; page.layer?.contentsGravity = .resize; page.layer?.minificationFilter = .trilinear; page.layer?.magnificationFilter = .nearest
        scroll.contentView = Middle(); scroll.documentView = page; scroll.allowsMagnification = true; scroll.minMagnification = 0.005; scroll.maxMagnification = 16; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = true; scroll.backgroundColor = NSColor(white: 0.08, alpha: 1); scroll.contentView.drawsBackground = true; scroll.contentView.backgroundColor = NSColor(white: 0.08, alpha: 1); scroll.borderType = .noBorder
        for b in [auto, link] { b.controlSize = .small; b.font = .systemFont(ofSize: 11); b.target = self; b.action = #selector(picked(_:)); b.refusesFirstResponder = true }
        auto.toolTip = "Brightens the faint parts for viewing, as Ctrl+A in PixInsight (A). The file stays as it is"; link.toolTip = "Off: each colour is stretched by itself, which removes a colour cast (L)"
        words.font = .systemFont(ofSize: 11); words.textColor = Theme.dim; words.lineBreakMode = .byTruncatingTail; words.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        message.textColor = NSColor(white: 0.7, alpha: 1); message.font = Theme.font; message.alignment = .center; message.lineBreakMode = .byWordWrapping; message.maximumNumberOfLines = 4
        let back = FillView(Theme.ribbon); [auto, link, words].forEach(bar.addArrangedSubview); bar.spacing = 12; bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for v in [scroll, back, bar, message] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let low = NSLayoutConstraint.Priority(990)
        for c in [scroll.topAnchor.constraint(equalTo: topAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
                  bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor), bar.bottomAnchor.constraint(equalTo: bottomAnchor), bar.heightAnchor.constraint(equalToConstant: 26),
                  back.leadingAnchor.constraint(equalTo: leadingAnchor), back.trailingAnchor.constraint(equalTo: trailingAnchor), back.topAnchor.constraint(equalTo: bar.topAnchor), back.bottomAnchor.constraint(equalTo: bottomAnchor),
                  message.centerXAnchor.constraint(equalTo: centerXAnchor), message.centerYAnchor.constraint(equalTo: scroll.centerYAnchor), message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24)] { c.priority = low; c.isActive = true }
        setAccessibilityLabel("Image")
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged(_:)), name: Self.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(zoomedByHand), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    static let changed = Notification.Name("AstroOptions")
    override var acceptsFirstResponder: Bool { true }

    func show(_ u: URL?) {
        guard u != url else { return }
        url = u; ticket.isOff = true; picture = nil; file = nil; page.layer?.contents = nil; size = .zero; isFit = true; words.stringValue = ""; message.stringValue = ""; link.isHidden = true
        if u != nil { load() }
    }
    private func load() {
        guard let u = url else { return }
        let o = AstroPicture.Options.saved, most = self.most, t = AstroPicture.Ticket(); ticket.isOff = true; ticket = t
        auto.state = o.stretch ? .on : .off; link.state = o.linked ? .on : .off; if picture == nil { message.stringValue = "Reading…" }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // First a small one that is there at once, then the whole.
            for m in most > 1600 ? [1000, most] : [most] {
                if t.isOff { return }
                let r = Result { try AstroPicture.draw(u, most: m, o, quick: m != most, stop: { t.isOff }) }
                var isLast = m == most; if case .success(let d) = r, max(d.file.width, d.file.height) <= m { isLast = true }; if case .failure = r { isLast = true }
                DispatchQueue.main.async {
                    guard let s = self, !t.isOff else { return }
                    switch r {
                    case .success(let d): s.put(d.image, d.file)
                    case .failure(let e): s.message.stringValue = e.localizedDescription
                    }
                    s.onShow()
                }
                if isLast { return }
            }
        }
    }
    private func put(_ i: CGImage, _ f: AstroFile) {
        picture = i; file = f; message.stringValue = ""; link.isHidden = f.channels == 1; link.isEnabled = auto.state == .on
        let s = NSSize(width: f.width, height: f.height)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        page.layer?.contents = i; if size != s { size = s; page.setFrameSize(s); isFit = true }
        CATransaction.commit()
        if isFit { fit() }; showWords()
    }
    private func showWords() { words.stringValue = size == .zero ? "" : "\(Int(size.width)) × \(Int(size.height))  \(Int((scroll.magnification * (window?.backingScaleFactor ?? 1) * 100).rounded()))%" }
    override func layout() { super.layout(); if isFit { fit() } }
    private var fitting: CGFloat { let v = scroll.frame.size; return size.width > 0 && v.width > 1 && v.height > 1 ? min(v.width / size.width, v.height / size.height, 1) : 1 }
    func fit() { guard size != .zero else { return }; isFit = true; scroll.magnification = fitting; scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(scroll.contentView.bounds).origin); showWords() }
    @objc private func zoomedByHand() { isFit = false; showWords() }
    func zoom(_ by: CGFloat, at p: NSPoint? = nil) {
        guard size != .zero else { return }
        let to = min(16, max(fitting * 0.5, scroll.magnification * by)), b = scroll.contentView.bounds
        isFit = false; scroll.setMagnification(to, centeredAt: p ?? NSPoint(x: b.midX, y: b.midY)); showWords()
    }
    @objc private func picked(_ b: NSButton) { AstroPicture.Options.saved = .init(stretch: auto.state == .on, linked: link.state == .on); NotificationCenter.default.post(name: Self.changed, object: nil) }
    @objc private func optionsChanged(_ n: Notification) { if url != nil { load() } }
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v is NSButton || v is NSScroller || v == nil ? v : self }
    private var grabbed: NSPoint?
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); grabbed = e.locationInWindow
        if e.clickCount == 2 { let one = 1 / (window?.backingScaleFactor ?? 1); if isFit, fitting < one { zoom(one / scroll.magnification, at: page.convert(e.locationInWindow, from: nil)) } else { fit() } }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grabbed, size != .zero else { return }
        let m = scroll.magnification, o = scroll.contentView.bounds.origin, p = e.locationInWindow; grabbed = p
        var b = scroll.contentView.bounds; b.origin = NSPoint(x: o.x - (p.x - g.x) / m, y: o.y + (p.y - g.y) / m)
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(b).origin); scroll.reflectScrolledClipView(scroll.contentView)
    }
    override func scrollWheel(with e: NSEvent) {
        // Two fingers move a picture that is larger than the view; a mouse wheel zooms.
        if e.hasPreciseScrollingDeltas, !e.modifierFlags.contains(.command) { scroll.scrollWheel(with: e); return }
        if e.scrollingDeltaY != 0 { zoom(pow(1.15, max(-3, min(3, e.scrollingDeltaY))), at: page.convert(e.locationInWindow, from: nil)) }
    }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, at: page.convert(e.locationInWindow, from: nil)) }
    /// Whether the key was for the picture.
    func key(_ e: NSEvent) -> Bool {
        switch e.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "a": auto.performClick(nil)
        case "l": if link.isHidden { return false }; link.performClick(nil)
        case "+", "=": zoom(1.4)
        case "-": zoom(1 / 1.4)
        case "0": fit()
        case "1": zoom(1 / (window?.backingScaleFactor ?? 1) / scroll.magnification)
        default: return false
        }
        return true
    }
    override func keyDown(with e: NSEvent) { if !key(e) { super.keyDown(with: e) } }
}
