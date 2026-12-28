import AppKit

/// Files to other people: a new mail in the app of choice, and WhatsApp, which has no entry of its own in the share list of macOS.
enum Send {
    static let key = "mailApp"
    static var workspace: NSWorkspace { .shared }
    private static func title(_ app: URL) -> String { let n = FileManager.default.displayName(atPath: app.path); return n.hasSuffix(".app") ? String(n.dropLast(4)) : n }
    static func name(_ app: URL) -> String { title(app) }

    /// Apps that write mail. Browsers offer themselves for mail links, too, but cannot take files.
    static func mailApps() -> [URL] {
        let web = Set(workspace.urlsForApplications(toOpen: URL(string: "https://example.com")!).map(\.path)); var seen: Set<String> = []
        return workspace.urlsForApplications(toOpen: URL(string: "mailto:")!).filter { !web.contains($0.path) && seen.insert(Bundle(url: $0)?.bundleIdentifier ?? $0.path).inserted }.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }
    /// The one that macOS uses for mail links, or Apple Mail where that is a browser.
    static func usual() -> URL? {
        let apps = mailApps(); if let u = workspace.urlForApplication(toOpen: URL(string: "mailto:")!), apps.contains(where: { $0.path == u.path }) { return u }
        return workspace.urlForApplication(withBundleIdentifier: "com.apple.mail") ?? apps.first
    }
    static func chosen(_ d: UserDefaults) -> URL? { d.string(forKey: key).map { URL(fileURLWithPath: $0) }.flatMap { Operations.exists($0) ? $0 : nil } }
    static func mailApp(_ d: UserDefaults) -> URL? { chosen(d) ?? usual() }
    static var whatsApp: () -> URL? = { ["net.whatsapp.WhatsApp", "WhatsApp", "desktop.WhatsApp"].lazy.compactMap { workspace.urlForApplication(withBundleIdentifier: $0) }.first }

    /// Folders cannot be sent as they are, and a mail app would open a message or an appointment instead of attaching it.
    static func mustPack(_ u: URL, mail: Bool) -> Bool { Operations.isRealFolder(u) || mail && ["eml", "emlx", "msg", "olm", "mbox", "ics", "vcf"].contains(u.pathExtension.lowercased()) }
    static func pack(_ files: [URL], mail: Bool) throws -> [URL] {
        try files.map { u in
            guard mustPack(u, mail: mail) else { return u }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Simple Explorer sending/\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = Operations.zip([u], in: dir); if let e = out.error { throw e }
            return out.created.first ?? u
        }
    }
}

extension ExplorerViewController: NSSharingServicePickerDelegate {
    private func ready(_ files: [URL], mail: Bool, _ then: @escaping ([URL]) -> Void) {
        guard !files.isEmpty else { return }
        guard files.contains(where: { Send.mustPack($0, mail: mail) }) else { then(files); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = Result { try Send.pack(files, mail: mail) }
            DispatchQueue.main.async { switch r { case .success(let u): then(u); case .failure(let e): self?.report("The files could not be packed for sending.", e) } }
        }
    }
    @objc func emailItems(_ sender: Any?) { mail(selection.map(\.url)) }
    func mail(_ files: [URL]) {
        guard let app = Send.mailApp(defaults) else { _ = ask("No app for mail was found.", "Choose one with Mail app on the Share tab.", ["OK"], false); return }
        ready(files, mail: true) { [weak self] u in
            // The service of macOS adds files in Apple Mail only. Other apps start a new mail with the files they are given.
            if Bundle(url: app)?.bundleIdentifier == "com.apple.mail", Send.usual()?.path == app.path, let s = NSSharingService(named: .composeEmail), s.canPerform(withItems: u) { s.perform(withItems: u); return }
            NSWorkspace.shared.open(u, withApplicationAt: app, configuration: .init()) { _, e in if let e = e { DispatchQueue.main.async { self?.report("“\(Send.name(app))” could not be opened.", e) } } }
        }
    }
    @objc func whatsAppItems(_ sender: Any?) { sendToWhatsApp(selection.map(\.url)) }
    func sendToWhatsApp(_ files: [URL]) {
        guard let app = Send.whatsApp() else { _ = ask("WhatsApp is not installed.", "", ["OK"], false); return }
        ready(files, mail: false) { [weak self] u in
            guard let s = self else { return }
            // WhatsApp takes files from the clipboard, but offers no way to hand them over.
            if !s.defaults.bool(forKey: "whatsAppKnown") {
                let a = s.ask("Paste the files in WhatsApp", "They are copied now. WhatsApp opens: choose a chat there and press ⌘V.", ["Open WhatsApp", "Cancel"], false); guard a.0 == 0 else { return }
                s.defaults.set(true, forKey: "whatsAppKnown")
            }
            let p = NSPasteboard.general; p.clearContents(); p.writeObjects(u.map { $0 as NSURL })
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, e in if let e = e { DispatchQueue.main.async { self?.report("WhatsApp could not be opened.", e) } } }
        }
    }

    @objc func mailAppMenu(_ sender: Any?) { drop(makeMailAppMenu(), below: sender) }
    func makeMailAppMenu() -> NSMenu {
        let m = NSMenu(), now = Send.chosen(defaults); m.autoenablesItems = false
        func add(_ title: String, _ app: URL?, _ on: Bool) {
            let i = m.addItem(withTitle: title, action: #selector(mailAppPicked(_:)), keyEquivalent: ""); i.target = self; i.representedObject = app; i.state = on ? .on : .off
            if let a = app ?? Send.usual() { let c = NSWorkspace.shared.icon(forFile: a.path); c.size = NSSize(width: 16, height: 16); i.image = c }
        }
        add("Same as macOS" + (Send.usual().map { " (\(Send.name($0)))" } ?? ""), nil, now == nil); m.addItem(.separator())
        var apps = Send.mailApps(); if let n = now, !apps.contains(where: { $0.path == n.path }) { apps.append(n) }
        for a in apps { add(Send.name(a), a, a.path == now?.path) }
        m.addItem(.separator()); m.addItem(withTitle: "Other…", action: #selector(otherMailApp(_:)), keyEquivalent: "").target = self
        return m
    }
    @objc func mailAppPicked(_ i: NSMenuItem) { if let u = i.representedObject as? URL { defaults.set(u.path, forKey: Send.key) } else { defaults.removeObject(forKey: Send.key) } }
    @objc func otherMailApp(_ sender: Any?) {
        let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]; p.prompt = "Choose"; p.message = "Choose the app for new mail."
        if p.runModal() == .OK, let u = p.url { defaults.set(u.path, forKey: Send.key) }
    }

    /// Adds what macOS leaves out of its list.
    public func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any], proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        let files = items.compactMap { $0 as? URL }; var more: [NSSharingService] = []
        func add(_ app: URL, _ go: @escaping () -> Void) { more.append(NSSharingService(title: Send.name(app), image: NSWorkspace.shared.icon(forFile: app.path), alternateImage: nil, handler: go)) }
        if let m = Send.mailApp(defaults), Bundle(url: m)?.bundleIdentifier != "com.apple.mail" { add(m) { [weak self] in self?.mail(files) } }
        if let w = Send.whatsApp() { add(w) { [weak self] in self?.sendToWhatsApp(files) } }
        return more + proposed
    }
}
