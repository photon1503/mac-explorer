import AppKit

/// ⌘Q is close to ⌘W, so it quits only when held, or pressed twice, as in Chrome. The menu quits at once.
final class QuitGuard {
    static let shared = QuitGuard()
    var quit: () -> Void = { NSApp.terminate(nil) }
    var holdTime = 1.0, lingers = 1.2
    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "warnQuit") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "warnQuit") }
    }
    private(set) var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private(set) var held = false
    private var key: UInt16?, timer: Timer?, monitor: Any?

    /// `event` is what chose the menu item.
    func ask(_ event: NSEvent?) {
        guard isOn, let e = event, e.type == .keyDown else { quit(); return }
        if e.isARepeat { return }
        if panel != nil { finish(); quit(); return } // the second press
        key = e.keyCode; held = false; show("Hold ⌘Q to Quit")
        after(holdTime) { [weak self] in
            // Quitting while the keys are down would pass the ⌘Q on to the next app.
            self?.held = true; self?.show("Release to Quit")
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .flagsChanged]) { [weak self] e in self?.released(e); return e }
        NotificationCenter.default.addObserver(self, selector: #selector(finish), name: NSApplication.didResignActiveNotification, object: nil)
    }
    func released(_ e: NSEvent) {
        guard key != nil, e.type == .keyUp ? e.keyCode == key : !e.modifierFlags.contains(.command) else { return }
        key = nil
        if held { finish(); quit() } else { after(lingers) { [weak self] in self?.finish() } }
    }
    @objc func finish() {
        timer?.invalidate(); timer = nil; key = nil; held = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        NotificationCenter.default.removeObserver(self)
        panel?.orderOut(nil); panel = nil
    }
    private func after(_ s: Double, _ run: @escaping () -> Void) {
        timer?.invalidate(); let t = Timer(timeInterval: s, repeats: false) { _ in run() }
        timer = t; RunLoop.main.add(t, forMode: .common)
    }
    private func show(_ text: String) {
        label.stringValue = text; label.font = .systemFont(ofSize: 26, weight: .semibold); label.textColor = .white; label.alignment = .center
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 84), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let back = QuitBack(); back.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: back.centerXAnchor), label.centerYAnchor.constraint(equalTo: back.centerYAnchor)])
            p.contentView = back; p.isOpaque = false; p.backgroundColor = .clear; p.level = .floating; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false
            let around = (NSApp.mainWindow ?? NSApp.keyWindow)?.frame ?? NSScreen.main?.visibleFrame ?? .zero
            p.setFrameOrigin(NSPoint(x: around.midX - 160, y: around.midY - 42))
            panel = p; p.orderFrontRegardless()
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private final class QuitBack: NSView {
    override func draw(_ dirtyRect: NSRect) { NSColor(white: 0, alpha: 0.75).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill() }
}
