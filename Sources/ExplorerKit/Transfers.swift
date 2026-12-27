import AppKit

/// All copies and moves that are running, in one window as in Windows 10.
final class Transfers: NSObject {
    static let shared = Transfers()
    static let changed = Notification.Name("ExplorerTransfers")
    /// Short ones end before the window comes up.
    var patience = 0.8
    private(set) var rows: [TransferRow] = []
    private(set) var window: NSPanel?
    private let list = NSStackView()
    private var timer: Timer?, activity: NSObjectProtocol?, whenDone: [() -> Void] = []
    var isActive: Bool { !rows.isEmpty }

    /// For the status bar.
    var words: String? {
        guard let j = rows.first?.job else { return nil }
        let s = j.state, part = s.total.map { $0 > 0 ? " \(Int(100 * min(1, Double(s.done) / Double($0))))%" : "" } ?? ""
        return rows.count > 1 ? "\(rows.count) copies running" : j.verb + "…" + part
    }

    func start(_ job: TransferJob, _ files: [URL], _ run: @escaping (TransferJob) -> Operations.Outcome, done: @escaping (Operations.Outcome) -> Void) {
        if rows.isEmpty { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files") }
        let row = TransferRow(job); rows.append(row)
        if timer == nil { let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }; timer = t; RunLoop.main.add(t, forMode: .common) }
        // Counted beside the copying, which does not wait for it.
        if !files.isEmpty { DispatchQueue.global(qos: .utility).async {
            var total: Int64 = 0
            for f in files { total += (Remote.isRemote(f) ? Sizes.total(f, stop: { job.isCancelled }) : Sizes.of(f.path, stop: { job.isCancelled })).bytes }
            job.setTotal(total)
        } }
        DispatchQueue.global(qos: .userInitiated).async {
            let out = run(job)
            DispatchQueue.main.async { self.end(row); done(out) }
        }
    }
    func cancelAll(then: @escaping () -> Void) {
        if rows.isEmpty { then(); return }
        whenDone.append(then); rows.forEach { $0.job.cancel() }
    }

    private func end(_ row: TransferRow) {
        rows.removeAll { $0 === row }; row.removeFromSuperview()
        if rows.isEmpty {
            timer?.invalidate(); timer = nil; window?.orderOut(nil); window = nil
            activity.map(ProcessInfo.processInfo.endActivity); activity = nil
            let next = whenDone; whenDone = []; next.forEach { $0() }
        } else { fit() }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    private func tick() {
        for r in rows {
            r.show()
            if r.superview == nil, Date().timeIntervalSince(r.job.started) >= patience { appear(r) }
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    private func appear(_ row: TransferRow) {
        let new = window == nil
        if new {
            let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 120), styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
            w.title = "File Operations"; w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false; w.isFloatingPanel = false; w.becomesKeyOnlyIfNeeded = true
            let back = FillView(Theme.window)
            list.orientation = .vertical; list.spacing = 0; list.alignment = .leading; list.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(list)
            NSLayoutConstraint.activate([list.topAnchor.constraint(equalTo: back.topAnchor), list.leadingAnchor.constraint(equalTo: back.leadingAnchor), list.trailingAnchor.constraint(equalTo: back.trailingAnchor), list.bottomAnchor.constraint(equalTo: back.bottomAnchor)])
            w.contentView = back; window = w
        }
        list.addArrangedSubview(row); fit()
        if new, let w = window {
            if let m = NSApp.mainWindow?.frame { w.setFrameOrigin(NSPoint(x: m.midX - w.frame.width / 2, y: m.midY - w.frame.height / 2)) } else { w.center() }
            w.orderFront(nil) // without taking the keyboard away
        }
    }
    private func fit() {
        guard let w = window, let v = w.contentView else { return }
        v.layoutSubtreeIfNeeded()
        let top = w.frame.maxY; w.setContentSize(NSSize(width: 440, height: max(60, list.fittingSize.height))); w.setFrameOrigin(NSPoint(x: w.frame.minX, y: top - w.frame.height))
    }
}

/// One copy: what, how far, how fast, and Cancel.
final class TransferRow: NSView {
    let job: TransferJob
    let title = NSTextField(labelWithString: ""), percent = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: ""), speed = NSTextField(labelWithString: "")
    let bar = CopyBar(), cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private var last: (at: Date, done: Int64)?, rate = 0.0

    init(_ job: TransferJob) {
        self.job = job
        super.init(frame: .zero)
        title.stringValue = job.title; title.font = .systemFont(ofSize: 13); title.lineBreakMode = .byTruncatingMiddle
        percent.font = .systemFont(ofSize: 18); percent.stringValue = "Calculating…"
        for l in [name, speed] { l.font = .systemFont(ofSize: 11); l.textColor = Theme.dim; l.lineBreakMode = .byTruncatingMiddle }
        cancel.target = self; cancel.action = #selector(stop); cancel.controlSize = .small; cancel.font = .systemFont(ofSize: 11)
        bar.setAccessibilityLabel(job.title)
        for v in [title, percent, bar, cancel, name, speed] {
            v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v)
            v.setContentCompressionResistancePriority(.init(v === cancel || v === percent ? 750 : 200), for: .horizontal)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 440),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12), title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            percent.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2), percent.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            cancel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18), cancel.centerYAnchor.constraint(equalTo: percent.centerYAnchor), percent.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -8),
            bar.heightAnchor.constraint(equalToConstant: 14), bar.topAnchor.constraint(equalTo: percent.bottomAnchor, constant: 6), bar.leadingAnchor.constraint(equalTo: title.leadingAnchor), bar.trailingAnchor.constraint(equalTo: cancel.trailingAnchor),
            name.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6), name.leadingAnchor.constraint(equalTo: title.leadingAnchor), name.trailingAnchor.constraint(lessThanOrEqualTo: cancel.trailingAnchor),
            speed.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2), speed.leadingAnchor.constraint(equalTo: title.leadingAnchor), speed.trailingAnchor.constraint(lessThanOrEqualTo: cancel.trailingAnchor),
            speed.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func stop() { job.cancel(); show() }

    func show(now: Date = Date()) {
        let s = job.state
        if let l = last {
            let t = now.timeIntervalSince(l.at)
            if t >= 0.2 { let v = Double(s.done - l.done) / t; rate = rate == 0 ? v : rate * 0.85 + v * 0.15; last = (now, s.done) }
        } else { last = (now, s.done) }
        name.stringValue = s.name.isEmpty ? " " : "Name: \(s.name)" + (job.count > 1 ? "  (item \(s.index) of \(job.count))" : "")
        if job.isCancelled { percent.stringValue = "Cancelling…"; cancel.isEnabled = false; return }
        var words = [Self.size(s.done) + (s.total.map { " of " + Self.size(max($0, s.done)) } ?? "")]
        if rate > 1000 { words.append(Self.size(Int64(rate)) + "/s") }
        if let total = s.total, total > 0 {
            let part = min(1, Double(s.done) / Double(total))
            bar.part = part; percent.stringValue = "\(Int(part * 100))% complete"
            if rate > 1000, now.timeIntervalSince(job.started) > 2, total > s.done { words.append(Self.left(Double(total - s.done) / rate)) }
        }
        speed.stringValue = words.joined(separator: "  ·  ")
    }
    private static func size(_ n: Int64) -> String { ExplorerViewController.size(n) }
    static func left(_ seconds: Double) -> String {
        if seconds < 60 { let s = max(5, Int((seconds / 5).rounded(.up)) * 5); return "about \(s) seconds left" }
        let m = Int((seconds / 60).rounded())
        return m < 60 ? "about \(m) minute\(m == 1 ? "" : "s") left" : "about \(m / 60) h \(m % 60) min left"
    }
    override func draw(_ dirtyRect: NSRect) { Theme.line.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
}

/// The green bar of Windows 10. Empty until the size is known.
final class CopyBar: NSView {
    var part: Double? { didSet { needsDisplay = true; setAccessibilityValue(part) } }
    override init(frame: NSRect) { super.init(frame: frame); setAccessibilityElement(true); setAccessibilityRole(.progressIndicator); setAccessibilityMinValue(0); setAccessibilityMaxValue(1) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.pair(0xE6E6E6, 0x333333).setFill(); bounds.fill()
        NSColor.pair(0x06B025, 0x26A641).setFill(); NSRect(x: 0, y: 0, width: bounds.width * CGFloat(part ?? 0), height: bounds.height).fill()
        Theme.box.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
