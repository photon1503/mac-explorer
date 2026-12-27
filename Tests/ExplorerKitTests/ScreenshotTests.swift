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
        let tabs = TabsController(vc), w = TabsController.window(tabs)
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
        try shoot("details-light", .aqua); try shoot("details-dark", .darkAqua)
        vc.togglePair(nil); vc.second?.open(Files.child(home, "Pictures")); settle(1); vc.focusList(); try shoot("two-folders", .aqua); vc.togglePair(nil); settle(0.5)
        vc.open(Files.computer); settle(1); try shoot("this-mac", .aqua)
        vc.open(Files.child(home, "Pictures")); settle(1)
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
