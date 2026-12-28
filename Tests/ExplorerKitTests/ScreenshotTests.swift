import XCTest
@testable import ExplorerKit

/// Takes the pictures of the README. Runs only when DEMO names a new folder to use as the home folder:
/// CFFIXED_USER_HOME=/tmp/alex DEMO=/tmp/alex PICTURES=docs swift test --filter ScreenshotTests
final class ScreenshotTests: XCTestCase {
    func testPictures() throws {
        let env = ProcessInfo.processInfo.environment
        guard let demo = env["DEMO"], let out = env["PICTURES"] else { throw XCTSkip("only for the README") }
        let home = URL(fileURLWithPath: demo, isDirectory: false), fm = FileManager.default
        func put(_ path: String, _ size: Int, days: Double) throws {
            let u = Files.child(home, path)
            try fm.createDirectory(at: Files.parent(u), withIntermediateDirectories: true)
            if path.hasSuffix(".jpg") { try photo(size).write(to: u) } else { try Data(count: size).write(to: u) }
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: u.path)
        }
        for d in ["Desktop", "Downloads", "Movies", "Music", "Documents/Invoices", "Documents/Letters", "Documents/Projects"] {
            try fm.createDirectory(at: Files.child(home, d), withIntermediateDirectories: true)
        }
        try put("Documents/Budget 2026.xlsx", 48_200, days: 2); try put("Documents/Holiday plan.docx", 121_000, days: 5)
        try put("Documents/Manual.pdf", 3_420_000, days: 40); try put("Documents/Notes.txt", 2_300, days: 1); try put("Documents/Website backup.zip", 18_700_000, days: 12)
        for (i, n) in ["Beach", "Forest", "Harbour", "Lake", "Mountains", "Sunset"].enumerated() { try put("Pictures/\(n).jpg", i, days: Double(i * 3 + 1)) }

        NSApplication.shared.setActivationPolicy(.regular)
        let d = UserDefaults(suiteName: "explorer-shots")!; d.removePersistentDomain(forName: "explorer-shots")
        Updater.version = NSDictionary(contentsOfFile: "Resources/Info.plist")?["CFBundleShortVersionString"] as? String ?? ""
        let vc = ExplorerViewController(folder: Files.child(home, "Documents"), defaults: d)
        let tabs = TabsController(vc); var w = TabsController.window(tabs)
        tabs.make = { ExplorerViewController(folder: $0, defaults: d) }; tabs.open(Files.child(home, "Pictures")); tabs.select(vc)
        w.setContentSize(NSSize(width: 1016, height: 596)); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        func settle(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func shoot(_ name: String, _ look: NSAppearance.Name) throws {
            w.appearance = NSAppearance(named: look); settle(0.5)
            let v = try XCTUnwrap(w.contentView?.superview), size = v.bounds.size
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }
        let end = Date().addingTimeInterval(20); while vc.items.count < 8, Date() < end { settle(0.1) } // a busy Mac takes its time
        settle(1)
        vc.table.selectRowIndexes([try XCTUnwrap(vc.items.firstIndex { $0.name == "Holiday plan.docx" })], byExtendingSelection: false)
        XCTAssertGreaterThan(vc.tree.scroll.frame.width, 150, "the tree is there from the start")
        try shoot("details-light", .aqua); try shoot("details-dark", .darkAqua)
        vc.togglePair(nil); vc.second?.open(Files.child(home, "Pictures")); settle(1); vc.focusList(); try shoot("two-folders", .aqua); vc.togglePair(nil); settle(0.5)
        for u in ["sftp://web.example.com", "smb://nas/Photos"] { Network.save(URL(string: u)!, d) }
        w.setContentSize(NSSize(width: 1016, height: 690)); vc.open(Files.computer); settle(1); try shoot("this-mac", .aqua); w.setContentSize(NSSize(width: 1016, height: 596)); d.removeObject(forKey: "servers"); vc.tree.reloadPlaces()
        for n in ["Website/css/style.css", "Website/images/logo.svg", "Website/index.html", "Website/about.html", "Website/Read me.txt"] { try put(n, n.count * 731, days: Double(n.count)) }
        try fm.removeItem(at: Files.child(home, "Documents/Website backup.zip")); try Operations.run("/usr/bin/zip", ["-qr", "Documents/Website backup.zip", "Website"], in: home); try fm.removeItem(at: Files.child(home, "Website"))
        vc.open(Files.child(home, "Documents/Website backup.zip/Website")); settle(1); vc.table.selectRowIndexes([2], byExtendingSelection: false); try shoot("zip", .aqua)
        // A server, by the name it has in the SSH settings.
        for (p, n) in [("css/style.css", 14_200), ("images/logo.svg", 8_100), ("scripts/app.js", 48_000), ("index.html", 5_300), ("about.html", 3_900), ("robots.txt", 120), ("backup.tar.gz", 84_000_000)] { try put("../../../Users/Shared/website/" + p, n, days: Double(n % 60)) }
        let ssh = try TestServer(URL(fileURLWithPath: "/tmp/s\(UUID().uuidString.prefix(6))")); defer { Remote.disconnectAll(); ssh.stop(); try? fm.removeItem(at: ssh.dir) }
        try "Host nas\n HostName 127.0.0.1\n Port \(ssh.port)\n User \(NSUserName())\n IdentityFile \(ssh.dir.path)/plain\n IdentitiesOnly yes\n IdentityAgent none\n StrictHostKeyChecking no\n UserKnownHostsFile /dev/null\n LogLevel ERROR\n".write(toFile: ssh.dir.path + "/client", atomically: true, encoding: .utf8)
        Connection.options = ["-F", ssh.dir.path + "/client"]; Connection.Keys.isOn = false
        vc.ribbon.tabs[0].performClick(nil); vc.open(Remote.url(Server(key: "nas")!, "/Users/Shared/website")); let late = Date().addingTimeInterval(20); while vc.items.count < 7, Date() < late { settle(0.1) }; XCTAssertEqual(vc.items.count, 7)
        vc.table.selectRowIndexes([3], byExtendingSelection: false); settle(1); try shoot("server", .aqua)
        // Images of the night sky.
        for (i, l) in [("M 42", "L", 60, -10.0, 100), ("M 42", "Ha", 300, -10.0, 100), ("NGC 7000", "Ha", 300, -10.1, 100), ("NGC 7000", "OIII", 300, -9.9, 100), ("M 31", "RGB", 120, -10.0, 0)].enumerated() {
            let u = Files.child(home, "Astronomy/\(l.0) \(l.1) \(l.2)s.fits"); try fm.createDirectory(at: Files.parent(u), withIntermediateDirectories: true); try Sky.fits(1200, 800, colours: i == 4, seed: UInt64(i * 5 + 11), Sky.light(l.0, l.1, l.2, l.3, l.4, "2026-11-1\(i)")).write(to: u)
        }
        Remote.disconnectAll(); vc.tree.reloadPlaces(); vc.open(Files.child(home, "Astronomy")); settle(2); vc.tree.outline.scroll(.zero); vc.toggleTree(nil); vc.togglePreview(nil)
        vc.table.selectRowIndexes([try XCTUnwrap(vc.items.firstIndex { $0.name.hasPrefix("M 31") })], byExtendingSelection: false); for _ in 0..<60 where vc.astroView.picture == nil { settle(0.5) }; settle(1); try shoot("fits-columns", .aqua); vc.largeIcons(nil); settle(12); try shoot("fits-icons", .aqua); vc.details(nil); vc.togglePreview(nil); vc.toggleTree(nil)
        let sky = try XCTUnwrap(vc.selection.first), wide = w; let fw = try XCTUnwrap(FileWindow.show(sky, sky.url, edit: false)); for _ in 0..<60 where fw.sky?.picture == nil { settle(0.5) }; settle(1); w = fw.window; try shoot("fits-viewer", .aqua); fw.show(.text); settle(0.5); try shoot("fits-header", .aqua); w.close(); w = wide
        // The map of the disk, and the editor.
        let whole = w; for (n, s) in [("Movies/Summer.mov", 64), ("Movies/Garden.mp4", 22), ("Music/Album/One.mp3", 9), ("Music/Album/Two.mp3", 7), ("Music/Live.wav", 15), ("Downloads/Installer.dmg", 38), ("Downloads/Photos.zip", 26), ("Documents/Projects/House.pdf", 12), ("Documents/Projects/Plan.pptx", 8), ("Pictures/Panorama.tif", 18), ("Pictures/Raw.dng", 21)] { let u = Files.child(home, n); try fm.createDirectory(at: Files.parent(u), withIntermediateDirectories: true); try Data(repeating: 1, count: s << 20).write(to: u) }
        let f = FolderSizes.show(home) { _ in }; settle(2); w = f.window; try shoot("disk-map", .aqua); w.close()
        try "[Server]\nname = Website\nport = 8080\n\n[Pages]\nstart = index.html\nlanguage = en\n\n# Keep the last ten copies\n[Backup]\ntime = 02:30\nkeep = 10\n".write(to: Files.child(home, "Documents/settings.ini"), atomically: true, encoding: .utf8)
        let u = Files.child(home, "Documents/settings.ini"), e = try XCTUnwrap(FileWindow.show(try Files.item(u), u, edit: true)); e.window.setContentSize(NSSize(width: 640, height: 340)); w = e.window; try shoot("editor", .aqua); w.close(); w = whole
        Remote.disconnectAll(); vc.tree.reloadPlaces(); vc.open(Files.child(home, "Pictures")); settle(1); vc.tree.outline.scroll(.zero)
        vc.ribbon.tabs[2].performClick(nil); vc.togglePreview(nil); vc.largeIcons(nil); settle(1)
        vc.table.selectRowIndexes([3], byExtendingSelection: false); settle(3)
        // Quick Look draws the preview in another process, which only a picture of the screen contains.
        w.appearance = NSAppearance(named: .aqua); w.orderFrontRegardless(); settle(1)
        let shot = Process(); shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l", String(w.windowNumber), URL(fileURLWithPath: out).appendingPathComponent("icons-light.png").path]
        try shot.run(); shot.waitUntilExit(); XCTAssertEqual(shot.terminationStatus, 0)
        w.close()
    }

    /// A drawn landscape, different for each number.
    private func photo(_ i: Int) throws -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let hue = [0.55, 0.33, 0.58, 0.52, 0.62, 0.05][i % 6]
        NSGradient(starting: NSColor(hue: hue, saturation: 0.35, brightness: 1, alpha: 1), ending: NSColor(hue: hue, saturation: 0.7, brightness: 0.85, alpha: 1))!.draw(in: NSRect(x: 0, y: 0, width: 900, height: 600), angle: 90)
        NSColor(hue: 0.13, saturation: 0.5, brightness: 1, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: 120 + i * 100, y: 380, width: 110, height: 110)).fill()
        for layer in 0..<3 {
            let p = NSBezierPath(); p.move(to: .zero)
            for x in stride(from: 0, through: 900, by: 10) { p.line(to: NSPoint(x: Double(x), y: 260 - Double(layer) * 80 + 60 * sin(Double(x) / (110 + Double(i) * 14) + Double(layer * 2 + i)))) }
            p.line(to: NSPoint(x: 900, y: 0)); p.close()
            NSColor(hue: hue + 0.03 * Double(layer), saturation: 0.6, brightness: 0.65 - 0.17 * Double(layer), alpha: 1).setFill(); p.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
    }
}
