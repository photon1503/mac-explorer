import AppKit
import NetFS

/// Servers and shares: addresses, connecting, and what is connected.
enum Network {
    enum Answer { case mounted([URL]), cancelled, failed(Error) }

    /// Understands smb://server/share, \\server\share and, with `bare`, also server/share.
    static func address(_ text: String, bare: Bool = false) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines), scheme = "smb"
        if text.hasPrefix("\\\\") { text = String(text.dropFirst(2)).replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "%", with: "%25") }
        else if let end = text.range(of: "://") {
            scheme = text[..<end.lowerBound].lowercased(); text = String(text[end.upperBound...])
            if scheme == "cifs" { scheme = "smb" }
            guard ["smb", "afp", "nfs", "ftp", "http", "https"].contains(scheme) else { return nil }
        } else if !bare { return nil }
        guard !text.isEmpty, !text.hasPrefix("/") else { return nil }
        let allowed = CharacterSet.urlPathAllowed.union(.init(charactersIn: "%@:[]"))
        guard let url = text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap({ URL(string: "\(scheme)://\($0)") }), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Passwords belong in the keychain, never in the list of servers.
    static func withoutPassword(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.password = nil
        return c.url ?? url
    }
    static func title(_ url: URL) -> String {
        let share = url.path.split(separator: "/").joined(separator: "/"), host = url.host ?? url.absoluteString
        return share.isEmpty ? host : "\(share) on \(host)"
    }

    /// Connects, for as long as that takes. macOS itself asks for the name, the password and the share.
    static func mount(_ url: URL, open: [String: Any] = [:], options: [String: Any] = [:]) -> Answer {
        var points: Unmanaged<CFArray>?
        let status = NetFSMountURLSync(url as CFURL, nil, nil, nil, NSMutableDictionary(dictionary: open), NSMutableDictionary(dictionary: options), &points)
        let paths = points?.takeRetainedValue() as? [String] ?? []
        if status == 0 || status == EEXIST {
            let urls = paths.isEmpty ? connected(to: url) : paths.map { Files.clean(URL(fileURLWithPath: $0)) }
            if !urls.isEmpty { return .mounted(urls) }
        }
        if status == ECANCELED || status == -128 { return .cancelled }
        return .failed(OperationError(explain(status) + "\n\n(Error \(status))"))
    }
    private static func explain(_ status: Int32) -> String {
        switch status {
        case EAUTH, EACCES, EPERM: return "The name or password was not accepted, or you have no access to this share."
        case ENOENT: return "The server has no share of that name."
        case EHOSTUNREACH, EHOSTDOWN, ETIMEDOUT, ECONNREFUSED, ENETUNREACH:
            return "The server does not answer. Check its name, and that both computers are in the same network.\n\nIf macOS is blocking access, turn on Simple Explorer under System Settings > Privacy & Security > Local Network."
        case let s where s > 0: return String(cString: strerror(s)) + "."
        default: return "The server refused the connection."
        }
    }

    /// The address that a mounted share came from.
    static func source(of volume: URL) -> URL? {
        (try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]))?.volumeURLForRemounting
    }
    private static func connected(to url: URL) -> [URL] {
        let share = url.path.split(separator: "/").first?.lowercased()
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []).filter {
            guard let s = source(of: $0), s.host?.lowercased() == url.host?.lowercased() else { return false }
            return share == nil || s.path.split(separator: "/").first?.lowercased() == share
        }.map(Files.clean)
    }

    // MARK: Servers used before
    static func saved(_ d: UserDefaults) -> [URL] { (d.stringArray(forKey: "servers") ?? []).compactMap { URL(string: $0) } }
    static func save(_ url: URL, _ d: UserDefaults) {
        let new = withoutPassword(url).absoluteString
        d.set(Array(([new] + (d.stringArray(forKey: "servers") ?? []).filter { $0.lowercased() != new.lowercased() }).prefix(12)), forKey: "servers")
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static func forget(_ url: URL, _ d: UserDefaults) {
        d.set((d.stringArray(forKey: "servers") ?? []).filter { $0 != url.absoluteString }, forKey: "servers")
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static let changed = Notification.Name("explorer.network")
}

/// Finds the computers that offer files in the local network. Starts when Network is first opened,
/// because macOS then asks for permission.
final class ServerFinder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = ServerFinder()
    private(set) var services: [NetService] = []
    private(set) var isLooking = false
    private var browsers: [NetServiceBrowser] = []
    private var waiting: [(NetService, (URL?) -> Void)] = []

    func start() {
        guard browsers.isEmpty else { return }
        isLooking = true
        for type in ["_smb._tcp.", "_afpovertcp._tcp."] {
            let b = NetServiceBrowser(); b.delegate = self; browsers.append(b)
            b.searchForServices(ofType: type, inDomain: "local.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.isLooking = false; self.tell() }
    }
    private func tell() { NotificationCenter.default.post(name: Network.changed, object: nil) }

    /// One entry for each computer; SMB wins over the older AFP.
    var servers: [NetService] {
        var best: [String: NetService] = [:]
        for s in services where best[s.name] == nil || s.type.hasPrefix("_smb") { best[s.name] = s }
        return best.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func netServiceBrowser(_ b: NetServiceBrowser, didFind s: NetService, moreComing: Bool) { services.append(s); if !moreComing { tell() } }
    func netServiceBrowser(_ b: NetServiceBrowser, didRemove s: NetService, moreComing: Bool) { services.removeAll { $0 == s }; if !moreComing { tell() } }
    func netServiceBrowser(_ b: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // Refused, for example without permission: the next opening tries again.
        browsers.forEach { $0.stop() }; browsers = []; isLooking = false; tell()
    }

    func address(of s: NetService, _ done: @escaping (URL?) -> Void) {
        waiting.append((s, done)); s.delegate = self; s.resolve(withTimeout: 6)
    }
    private func finish(_ s: NetService, _ url: URL?) {
        let ready = waiting.filter { $0.0 === s }
        waiting.removeAll { $0.0 === s }
        s.stop(); ready.forEach { $0.1(url) }
    }
    func netServiceDidResolveAddress(_ s: NetService) {
        guard let host = s.hostName else { return }
        let smb = s.type.hasPrefix("_smb"), port = s.port == (smb ? 445 : 548) ? "" : ":\(s.port)"
        finish(s, URL(string: "\(smb ? "smb" : "afp")://\(host.hasSuffix(".") ? String(host.dropLast()) : host)\(port)"))
    }
    func netService(_ s: NetService, didNotResolve errorDict: [String: NSNumber]) { finish(s, nil) }
}

/// What the window does with servers and disks.
extension ExplorerViewController {
    @objc func connectToServer(_ sender: Any?) {
        guard let text = askAddress(Network.saved(defaults).map(\.absoluteString)), !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let url = Network.address(text, bare: true) else {
            _ = ask("“\(text)” is not a server address.", "Type it like smb://server/share or \\\\server\\share.", ["OK"], false); return
        }
        connect(url)
    }
    func connect(_ service: NetService) {
        note = "Looking for \(service.name)…"
        ServerFinder.shared.address(of: service) { [weak self] url in
            guard let self = self else { return }
            self.note = nil
            if let url = url { self.connect(url, title: service.name) } else { _ = self.ask("“\(service.name)” does not answer.", "The computer may be off or asleep.", ["OK"], false) }
        }
    }
    func connect(_ url: URL, title: String? = nil) {
        let title = title ?? Network.title(url), mount = self.mount
        guard connecting.insert(url).inserted else { return }
        note = "Connecting to \(title)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = mount(url)
            let sources = { () -> [URL] in if case .mounted(let v) = answer { return v.compactMap(Network.source) }; return [] }()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.connecting.remove(url); self.note = nil
                switch answer {
                case .cancelled: break
                case .failed(let e): _ = self.ask("Cannot connect to “\(title)”.", e.localizedDescription, ["OK"], false)
                case .mounted(let volumes):
                    (sources.isEmpty ? [url] : sources).reversed().forEach { Network.save($0, self.defaults) }
                    self.tree.reloadPlaces()
                    if let first = volumes.first { self.open(first) }
                }
            }
        }
    }

    func eject(_ volume: URL) {
        guard !busy, !Transfers.shared.isActive else { _ = ask("Files are still being copied or moved.", "Eject the disk when that is done.", ["OK"], false); return }
        let name = FileManager.default.displayName(atPath: volume.path)
        let local = (try? volume.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        for p in both { if Place.contains(volume, p.folder) { p.goHome(nil) }; p.preview.previewItem = nil }
        note = "Ejecting \(name)…"
        FileManager.default.unmountVolume(at: volume, options: local ? [.allPartitionsAndEjectDisk, .withoutUI] : [.withoutUI]) { error in
            DispatchQueue.main.async { [weak self] in
                self?.note = nil
                if let error = error { self?.report("“\(name)” could not be ejected.", error) }
                self?.tree.reloadPlaces()
            }
        }
    }
    /// The disk that ⌘E ejects: the one of the open folder.
    var ejectable: URL? { tree.places.first { $0.canEject && Place.contains($0.url, folder) }?.url }
    @objc func ejectDisk(_ sender: Any?) { if let v = ejectable { eject(v) } }

    static func showAddressDialog(_ saved: [String]) -> String? {
        let a = NSAlert(), box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        a.messageText = "Connect to Server"; a.informativeText = "For example smb://server/share or \\\\server\\share"
        a.icon = Theme.symbol("network", 40, Theme.blue)
        box.addItems(withObjectValues: saved); box.completes = true; box.stringValue = saved.first ?? "smb://"; box.setAccessibilityLabel("Server address")
        a.accessoryView = box; a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = box
        return a.runModal() == .alertFirstButtonReturn ? box.stringValue : nil
    }

    // MARK: Menu of the tree
    func fillTreeMenu(_ menu: NSMenu, _ node: TreeNode) {
        func add(_ title: String, _ action: Selector, _ what: Any) { let i = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self; i.representedObject = what }
        switch node.kind {
        case .folder:
            add("Open", #selector(openItem(_:)), node.url); add("Open in New Tab", #selector(openInTab(_:)), node.url); add("Open in New Window", #selector(openInWindow(_:)), node.url)
            add("Open in Terminal", #selector(terminalItem(_:)), node.url); add("Folder Sizes", #selector(sizesItem(_:)), node.url)
            menu.addItem(.separator())
            add("Copy Path", #selector(copyItemPath(_:)), node.url); add("Show in Finder", #selector(showItemInFinder(_:)), node.url); add("Properties", #selector(itemProperties(_:)), node.url)
            if canDelete(node) { menu.addItem(.separator()); add("Delete", #selector(deleteItem(_:)), node.url) }
            if node.canEject { menu.addItem(.separator()); add("Eject", #selector(ejectItem(_:)), node.url) }
        case .computer: add("Open", #selector(openItem(_:)), node.url)
        case .saved(let url): add("Connect", #selector(connectItem(_:)), url); add("Remove from List", #selector(forgetItem(_:)), url)
        case .server, .network, .connect: menu.addItem(withTitle: "Connect to Server…", action: #selector(connectToServer(_:)), keyEquivalent: "").target = self
        }
    }
    /// Everything but the starting points: no disks, shares, cloud drives, home folder, or Documents and its like.
    func canDelete(_ node: TreeNode) -> Bool { !busy && node.isFolder && !tree.places.contains { $0.url.path == node.url.path || Place.contains(node.url, $0.url) } }
    @objc func deleteItem(_ i: NSMenuItem) {
        guard let url = i.representedObject as? URL, !busy, ask("Move “\(url.lastPathComponent)” to the Trash?", "The folder and everything in it.", ["Delete", "Cancel"], false).0 == 0 else { return }
        // Out of the folder before it goes.
        for p in both where Place.contains(url, p.folder) { p.open(Files.parent(url)) }
        trash([url])
    }
    @objc private func openItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { active.open(u) } }
    @objc private func terminalItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { terminal(u) } }
    @objc private func sizesItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { sizes(u) } }
    @objc func openInTab(_ i: NSMenuItem) { if let u = target(i) { (NSApp.delegate as? AppDelegate)?.openWindow(u, tabOf: view.window) } }
    @objc func openInWindow(_ i: NSMenuItem) { if let u = target(i) { (NSApp.delegate as? AppDelegate)?.openWindow(u) } }
    private func target(_ i: NSMenuItem) -> URL? { i.representedObject as? URL ?? selection.first { $0.isFolder }?.url }
    @objc private func copyItemPath(_ i: NSMenuItem) { if let u = i.representedObject as? URL { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.path, forType: .string); update() } }
    @objc private func showItemInFinder(_ i: NSMenuItem) { if let u = i.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
    @objc private func itemProperties(_ i: NSMenuItem) { if let u = i.representedObject as? URL { showProperties([Files.item(u)]) } }
    @objc func ejectItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { eject(u) } }
    @objc private func connectItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { connect(u) } }
    @objc private func forgetItem(_ i: NSMenuItem) { if let u = i.representedObject as? URL { Network.forget(u, defaults) } }
}
