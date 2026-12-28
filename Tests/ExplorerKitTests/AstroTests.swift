import XCTest
@testable import ExplorerKit

/// The files in Fixtures were written with astropy and the Python package xisf, not by this app.
func fixture(_ n: String) -> URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/" + n) }

enum Sky {
    /// A made-up night sky as a camera sees it: faint cloud, stars and noise, all of it very dark.
    static func fits(_ w: Int, _ h: Int, colours: Bool, seed: UInt64, _ cards: [(String, String)]) -> Data {
        var s = seed &* 0x9E37_79B9_7F4A_7C15 | 1; func random() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s >> 11) / Double(1 << 53) }
        let n = colours ? 3 : 1; var p = [[Float]](repeating: [Float](repeating: 0, count: w * h), count: n)
        let blobs = (0..<14).map { _ in (x: (0.25 + 0.5 * random()) * Double(w), y: (0.2 + 0.6 * random()) * Double(h), r: (0.06 + 0.16 * random()) * Double(w), a: 60 + 240 * random(), c: random()) }
        for c in 0..<n { for y in 0..<h { for x in 0..<w {
            var v = 620.0 + [0, 40, 90][c]
            for b in blobs { let d = (pow(Double(x) - b.x, 2) + pow(Double(y) - b.y, 2)) / (b.r * b.r); if d < 9 { v += b.a * exp(-d) * (colours ? [1.0, 0.25 + 0.3 * b.c, 0.35 + 0.65 * b.c][c] : 1) } }
            v += 34 * (random() + random() + random() - 1.5); p[c][y * w + x] = Float(v)
        } } }
        for _ in 0..<(w * h / 1500) {
            let x = random() * Double(w), y = random() * Double(h), a = 300 / pow(random() + 0.004, 1.35), r = 1.0 + 0.5 * random() + min(1.4, a / 60000), tint = [0.75 + 0.5 * random(), 1, 0.75 + 0.5 * random()], reach = Int(r * 5)
            for j in -reach...reach { for i in -reach...reach { let px = Int(x) + i, py = Int(y) + j; guard px >= 0, py >= 0, px < w, py < h else { continue }; let d = pow(Double(px) - x, 2) + pow(Double(py) - y, 2); for c in 0..<n { p[c][py * w + px] += Float(a * (colours ? tint[c] : 1) * exp(-d / (r * r))) } } }
        }
        var head = ""; func card(_ k: String, _ v: String) { head += (k.padding(toLength: 8, withPad: " ", startingAt: 0) + "= " + v).padding(toLength: 80, withPad: " ", startingAt: 0) }
        card("SIMPLE", "T"); card("BITPIX", "16"); card("NAXIS", colours ? "3" : "2"); card("NAXIS1", "\(w)"); card("NAXIS2", "\(h)"); if colours { card("NAXIS3", "3") }; card("BZERO", "32768"); card("BSCALE", "1"); cards.forEach { card($0.0, $0.1) }
        head += "END"; var d = Data(head.padding(toLength: (head.count + 2879) / 2880 * 2880, withPad: " ", startingAt: 0).utf8), b = [UInt8](); b.reserveCapacity(w * h * n * 2)
        for c in 0..<n { for v in p[c] { let u = UInt16(max(0, min(65535, v))) ^ 0x8000; b.append(UInt8(u >> 8)); b.append(UInt8(u & 255)) } }
        d.append(contentsOf: b); d.append(Data(count: (2880 - d.count % 2880) % 2880)); return d
    }
    static func light(_ object: String, _ filter: String, _ seconds: Int, _ temp: Double, _ gain: Int, _ day: String) -> [(String, String)] {
        [("OBJECT", "'\(object)'"), ("FILTER", "'\(filter)'"), ("EXPTIME", "\(seconds).0"), ("GAIN", "\(gain)"), ("OFFSET", "50"), ("CCD-TEMP", "\(temp)"), ("XBINNING", "1"), ("YBINNING", "1"), ("IMAGETYP", "'LIGHT'"), ("DATE-OBS", "'\(day)T22:14:05.120'"), ("INSTRUME", "'ZWO ASI2600MM Pro'"), ("TELESCOP", "'Newton 8 f/4'"), ("FOCALLEN", "800.0"), ("XPIXSZ", "3.76")]
    }
}

final class AstroTests: TempCase {
    private func want(_ x: Int, _ y: Int) -> Float { x >= 30 && x < 33 && y >= 20 && y < 23 ? 60000 : Float(1000 + x * 3 + y * 7 + (x * 7919 + y * 104_729) % 50) }
    private func check(_ n: String, within: Float = 0.6, _ value: (Float) -> Float) throws {
        let u = fixture(n), f = try AstroFile(u); XCTAssertEqual([f.width, f.height], [120, 90], n); let r = try f.rows(u); var row = [Float](repeating: 0, count: 120)
        for c in 0..<f.channels { for y in 0..<90 { try r.read(y, c, &row); for x in 0..<120 { let v = c == 0 ? want(x, y) : (want(x, y) / Float(1 << c)); if abs(row[x] - value(v)) > within { XCTFail("\(n): channel \(c), \(x), \(y) is \(row[x]) and not \(value(v))"); return } } } }
    }
    func testPixelsOfEveryKind() throws {
        for n in ["u16.fits", "i32.fits", "up.fits", "ext.fits", "rice16.fits.fz", "rice32.fits.fz", "gzip1.fits.fz", "gzip2.fits.fz", "plain.xisf", "zlib.xisf", "zlibsh.xisf", "lz4.xisf"] { try check(n, within: 0) { $0 } }
        for n in ["rgb.fits.fz", "lz4hcsh.xisf"] { try check(n) { $0 }; XCTAssertEqual(try AstroFile(fixture(n)).channels, 3, n) }
        try check("i16.fits", within: 0) { floor($0 / 4) }; for n in ["u8.fits", "rice8.fits.fz"] { try check(n, within: 0) { floor($0 / 256) } }
        for n in ["f32.fits", "f64.fits", "rgb.fits", "f32.xisf", "lossless.fits.fz"] { try check(n, within: 2e-5) { $0 / 65535 } }
        try check("float.fits.fz", within: 3e-3) { $0 / 65535 }
        let z = try AstroFile(fixture("zstd.xisf")); XCTAssertEqual(z["OBJECT"], "M 31"); XCTAssertThrowsError(try z.rows(fixture("zstd.xisf"))) { XCTAssertTrue($0.localizedDescription.contains("zstd"), $0.localizedDescription) }
    }
    func testHeaders() throws {
        for n in ["u16.fits", "rice16.fits.fz", "lz4.xisf"] {
            let u = put("x", ""); try FileManager.default.removeItem(at: u); try FileManager.default.copyItem(at: fixture(n), to: at(n)); let i = Files.item(at(n)), d = AstroIndex.read(i)
            XCTAssertEqual(["OBJECT", "FILTER", "EXPTIME", "GAIN", "SIZE", "BITS"].map { AstroIndex.text($0, d) }, ["M 31", "Ha", "300 s", "100", "120 × 90", "16-bit"], n); XCTAssertEqual(i.type, n.hasSuffix("xisf") ? "XISF image" : "FITS image")
        }
        let f = try AstroFile(fixture("u16.fits")); XCTAssertEqual(f["TELESCOP"], "Newton 8'' f/4"); XCTAssertEqual(f["ESO DET EXP NO"], "77"); XCTAssertEqual(f["LONG"], String(repeating: "a long value ", count: 9) + "end")
        let d = AstroIndex.read(Files.item(at("u16.fits"))); XCTAssertEqual(AstroIndex.text("CCD-TEMP", d), "-10 °C"); XCTAssertEqual(AstroIndex.text("XBINNING", d), "1×1"); XCTAssertEqual(AstroIndex.text("DATE-OBS", d), "2026-10-03 21:14:05"); XCTAssertTrue(AstroIndex.header(f).contains("made for a test"))
        XCTAssertEqual(try AstroFile(fixture("ext.fits"))["OBJECT"], "NGC 7000", "from the main header")
        // Inside a zip file, without unpacking all of it.
        try Operations.run("/usr/bin/zip", ["-q", "a.zip", "u16.fits"], in: dir); XCTAssertEqual(AstroIndex.text("OBJECT", AstroIndex.read(try XCTUnwrap(Files.list(at("a.zip")).first))), "M 31")
    }
    func testStretch() throws {
        // Middle 0.01, deviation 0.001: worked out by hand from the formulas of PixInsight.
        let s = Stretch.auto([[0.008, 0.009, 0.01, 0.011, 0.012]], linked: true)[0]; XCTAssertEqual(s.low, 0.01 - 2.8 * 1.4826 * 0.001, accuracy: 1e-6); XCTAssertEqual(s(0.01), 0.25, accuracy: 0.002); XCTAssertEqual(s(1), 1); XCTAssertEqual(s(0), 0)
        let pair: [[Float]] = [[0.01, 0.02, 0.03], [0.03, 0.04, 0.05]], one = Stretch.auto(pair, linked: true), each = Stretch.auto(pair, linked: false); XCTAssertEqual(one[0], one[1]); XCTAssertNotEqual(each[0], each[1]); XCTAssertEqual(each[1](0.04), 0.25, accuracy: 0.002)
        XCTAssertEqual(Stretch.auto([[0.97, 0.98, 0.99]], linked: false)[0].low, 0, "a negative")
        XCTAssertEqual([Float(1).nextUp, 1, 0.5, 0, -1, .nan, .infinity].map(AstroPicture.level), [255, 255, 128, 0, 0, 0, 255], "the middle of a bright star is white")
        // The background of a dark sky becomes a quarter of the brightness, and without it stays black.
        try Sky.fits(600, 400, colours: false, seed: 5, []).write(to: at("s.fits")); var o = AstroPicture.Options(stretch: true, linked: true)
        func middle(_ i: CGImage) -> Int { let d = i.dataProvider!.data! as Data; return Int(d.sorted()[d.count / 2]) }
        let a = try AstroPicture.draw(at("s.fits"), most: 300, o).image; XCTAssertEqual([a.width, a.height], [300, 200]); XCTAssertEqual(middle(a), 70, accuracy: 14); o.stretch = false; XCTAssertLessThan(middle(try AstroPicture.draw(at("s.fits"), most: 300, o).image), 4)
    }
    func testDamagedImages() throws {
        for n in ["u16.fits", "rice16.fits.fz", "gzip1.fits.fz", "float.fits.fz", "lz4.xisf", "zlibsh.xisf", "f32.xisf"] {
            let whole = [UInt8](try Data(contentsOf: fixture(n))), u = at("bad-" + n)
            for i in 0..<120 {
                var b = whole; if i % 4 == 0 { b = Array(b.prefix(b.count * i / 120)) } else { for k in 0..<6 { b[(i * 7919 + k * 104_729) % (i % 2 == 0 ? b.count : min(b.count, 6000))] = UInt8(truncatingIfNeeded: i &* 37 &+ k &* 11) } }
                try Data(b).write(to: u); _ = try? AstroPicture.draw(u, most: 64, .init())
            }
        }
        put("no.fits", "nothing of the kind"); XCTAssertThrowsError(try AstroFile(at("no.fits"))); put("empty.xisf", ""); XCTAssertThrowsError(try AstroFile(at("empty.xisf")))
    }
    func testLargeImageIsFast() throws {
        #if DEBUG
        throw XCTSkip("Only an optimised build tells how fast it is: swift test -c release -Xswiftc -enable-testing --filter AstroTests")
        #else
        // As from a camera with 26 megapixels.
        var d = Sky.fits(6248 / 8, 4176 / 8, colours: false, seed: 9, []); let small = d.dropFirst(2880).prefix(781 * 522 * 2), head = String(decoding: d.prefix(2880), as: UTF8.self).replacingOccurrences(of: "= 781 ", with: "= 6248").replacingOccurrences(of: "= 522 ", with: "= 4176")
        d = Data(head.padding(toLength: 2880, withPad: " ", startingAt: 0).utf8); while d.count < 2880 + 6248 * 4176 * 2 { d.append(small) }; try d.write(to: at("big.fits"))
        for (n, most, quick) in [("icon", 192, true), ("preview", 2400, false), ("whole", 12000, false)] { let t = Date(); _ = try AstroPicture.draw(at("big.fits"), most: most, .init(), quick: quick); print("REAL 26 megapixels as \(n) in", Date().timeIntervalSince(t)); XCTAssertLessThan(Date().timeIntervalSince(t), 3) }
        #endif
    }
}

final class AstroWindowTests: WindowCase {
    func testColumnsPreviewAndIcons() throws {
        let u = UserDefaults.standard; for k in ["astroLinear", "astroUnlinked"] { u.removeObject(forKey: k) }
        try FileManager.default.createDirectory(at: at("Astro"), withIntermediateDirectories: true)
        for (i, l) in [("M 31", "L", 120, -10.0, 100), ("NGC 7000", "Ha", 300, -10.0, 100), ("M 42", "OIII", 30, -9.8, 0)].enumerated() { try Sky.fits(480, 320, colours: i == 1, seed: UInt64(i + 3), Sky.light(l.0, l.1, l.2, l.3, l.4, "2026-10-0\(i + 1)")).write(to: at("Astro/Light \(i + 1).fits")) }
        try FileManager.default.copyItem(at: fixture("lz4.xisf"), to: at("Astro/Master.xisf")); put("Astro/notes.txt", "clear sky")
        func column(_ id: String) -> NSTableColumn? { vc.table.tableColumn(withIdentifier: .init("fits:" + id)) }
        func values(_ id: String) -> [String] { vc.items.map { vc.text(of: $0, in: "fits:" + id) } }
        XCTAssertNil(column("OBJECT"), "only where there are such files"); vc.open(at("Astro")); wait { self.vc.items.count == 5 }
        wait("headers") { values("OBJECT") == ["M 31", "NGC 7000", "M 42", "M 31", ""] }; XCTAssertEqual(values("EXPTIME"), ["120 s", "300 s", "30 s", "300 s", ""]); XCTAssertEqual(values("SIZE")[1], "480 × 320 RGB"); XCTAssertEqual(column("OBJECT")?.isHidden, false); XCTAssertNil(column("TELESCOP"))
        settle(0.4); picture("fits-columns")
        // Sorted by a value in the header; what has none comes last.
        vc.table.sortDescriptors = [NSSortDescriptor(key: "fits:EXPTIME", ascending: true)]; XCTAssertEqual(vc.items.map(\.name), ["Light 3.fits", "Light 1.fits", "Light 2.fits", "Master.xisf", "notes.txt"]); XCTAssertEqual(vc.defaults.string(forKey: "sortKey"), "fits:EXPTIME")
        vc.table.sortDescriptors = [NSSortDescriptor(key: "fits:EXPTIME", ascending: false)]; XCTAssertEqual(vc.items.last?.name, "notes.txt"); vc.table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        // Chosen in the menu of the header, also for keywords that are not in the list.
        func pick(_ t: String) throws { vc.columnPicked(try XCTUnwrap(vc.makeColumnsMenu().items.first { $0.title == t })) }
        try pick("Telescope"); XCTAssertEqual(column("TELESCOP")?.isHidden, false); XCTAssertEqual(values("TELESCOP")[0], "Newton 8 f/4"); try pick("Gain"); XCTAssertEqual(column("GAIN")?.isHidden, true)
        vc.addColumn("bzero"); XCTAssertEqual(values("BZERO")[0], "32768"); try pick("Type"); XCTAssertEqual(vc.table.tableColumn(withIdentifier: .init("type"))?.isHidden, true); vc.resetColumns(nil); XCTAssertEqual(vc.table.tableColumn(withIdentifier: .init("type"))?.isHidden, false); XCTAssertEqual(column("BZERO")?.isHidden, true)
        vc.open(at("Documents")); wait { self.vc.items.count == 6 }; XCTAssertEqual(column("OBJECT")?.isHidden, true); vc.open(at("Astro")); wait { self.vc.items.count == 5 }
        // The preview, and the icons.
        vc.togglePreview(nil); select("Light 2.fits"); wait("preview") { self.vc.astroView.picture != nil }; XCTAssertFalse(vc.astroView.isHidden); XCTAssertEqual(vc.astroView.file?.channels, 3); vc.largeIcons(nil); settle(1.5); picture("fits-icons")
        window.appearance = NSAppearance(named: .darkAqua); settle(0.2); picture("fits-icons-dark"); window.appearance = NSAppearance(named: .aqua)
        let cell = try XCTUnwrap(vc.icons.item(at: IndexPath(item: 0, section: 0)) as? IconItem); XCTAssertEqual(try XCTUnwrap(cell.imageView?.image).size.width, 96, accuracy: 1); XCTAssertEqual(try XCTUnwrap(cell.imageView?.image).size.height, 64, accuracy: 1, "the picture and not the usual icon")
        select("notes.txt"); XCTAssertTrue(vc.astroView.isHidden); XCTAssertNil(vc.astroView.url)
        // Quick Look gets a picture of it.
        select("Light 1.fits"); wait("quick look") { (self.vc.previewPanel(nil, previewItemAt: 0) as? NSURL)?.pathExtension == "jpg" }
        // The viewer: header, zoom and stretch.
        vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; let f = try XCTUnwrap(FileWindow.all.first), v = try XCTUnwrap(f.sky); wait("viewer") { v.picture?.width == 480 }; XCTAssertEqual(f.mode, .preview); XCTAssertFalse(f.canEdit)
        settle(0.3); let was = v.scroll.magnification; v.zoom(2); XCTAssertEqual(v.scroll.magnification, was * 2, accuracy: 0.01); v.fit(); XCTAssertEqual(v.scroll.magnification, was, accuracy: 0.01)
        f.show(.text); XCTAssertTrue(f.text.string.contains("ZWO ASI2600MM Pro")); f.show(.preview); XCTAssertFalse(v.isHidden); f.window.close(); XCTAssertTrue(ExplorerViewController.facts([vc.selection[0]], nil).contains { $0.0 == "Filter" && $0.1 == "L" })
        AstroPicture.forget()
    }
}
