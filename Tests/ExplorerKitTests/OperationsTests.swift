import CryptoKit
import AppKit
import XCTest
@testable import ExplorerKit

class TempCase: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = Files.clean(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("explorer-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }
    @discardableResult func put(_ path: String, _ text: String = "x") -> URL {
        let u = Files.child(dir, path)
        try! FileManager.default.createDirectory(at: Files.parent(u), withIntermediateDirectories: true)
        try! text.write(to: u, atomically: false, encoding: .utf8)
        return u
    }
    func at(_ path: String) -> URL { Files.child(dir, path) }
    func text(_ path: String) -> String? { try? String(contentsOf: at(path), encoding: .utf8) }
}

final class OperationsTests: TempCase {
    private func go(_ src: [String], _ dest: String, move: Bool = false, _ answer: Operations.Clash = .cancel) -> Operations.Outcome {
        Operations.transfer(src.map(at), to: at(dest), move: move,
                            trash: { try FileManager.default.moveItem(at: $0, to: self.at("trash-" + $0.lastPathComponent)) },
                            clash: { _, _ in (answer, false) })
    }
    override func setUpWithError() throws {
        try super.setUpWithError()
        put("a/one.txt", "ONE"); put("b/one.txt", "OLD"); put("a/deep/x.txt", "deep")
    }

    func testCopyAndMove() {
        put("a/it's $(odd) \"é\".txt", "odd")
        XCTAssertNil(go(["a/it's $(odd) \"é\".txt", "a/deep"], "b").error)
        XCTAssertEqual(text("b/it's $(odd) \"é\".txt"), "odd"); XCTAssertEqual(text("b/deep/x.txt"), "deep"); XCTAssertEqual(text("a/deep/x.txt"), "deep")
        put("c/here", "")
        let out = go(["a/deep"], "c", move: true)
        XCTAssertNil(out.error); XCTAssertEqual(text("c/deep/x.txt"), "deep"); XCTAssertFalse(Operations.exists(at("a/deep")))
        XCTAssertNil(Operations.undo(out.moves).error)
        XCTAssertEqual(text("a/deep/x.txt"), "deep"); XCTAssertFalse(Operations.exists(at("c/deep")))
    }
    func testClashNeverLosesTheOldFile() {
        XCTAssertTrue(go(["a/one.txt"], "b", .cancel).created.isEmpty); XCTAssertEqual(text("b/one.txt"), "OLD")
        XCTAssertTrue(go(["a/one.txt"], "b", .skip).created.isEmpty); XCTAssertEqual(text("b/one.txt"), "OLD")
        XCTAssertNil(go(["a/one.txt"], "b", .keepBoth).error); XCTAssertEqual(text("b/one (2).txt"), "ONE"); XCTAssertEqual(text("b/one.txt"), "OLD")
        XCTAssertNil(go(["a/one.txt"], "b", .replace).error); XCTAssertEqual(text("b/one.txt"), "ONE"); XCTAssertEqual(text("trash-one.txt"), "OLD")
    }
    func testAnswerForAll() {
        put("a/two.txt", "2"); put("b/two.txt", "old2"); var asked = 0
        let out = Operations.transfer([at("a/one.txt"), at("a/two.txt")], to: at("b"), move: false, clash: { _, _ in asked += 1; return (.keepBoth, true) })
        XCTAssertNil(out.error); XCTAssertEqual(asked, 1); XCTAssertEqual(text("b/two (2).txt"), "2")
    }
    func testSameFolder() {
        XCTAssertNil(go(["a/one.txt"], "a").error); XCTAssertEqual(text("a/one - Copy.txt"), "ONE")
        XCTAssertNil(go(["a/one.txt"], "a").error); XCTAssertEqual(text("a/one - Copy (2).txt"), "ONE")
        let out = go(["a/one.txt"], "a", move: true)
        XCTAssertNil(out.error); XCTAssertTrue(out.moves.isEmpty); XCTAssertEqual(text("a/one.txt"), "ONE")
    }
    func testFolderIntoItselfIsRefused() throws {
        XCTAssertNotNil(go(["a"], "a/deep").error); XCTAssertNotNil(go(["a"], "a", move: true).error)
        try FileManager.default.createSymbolicLink(at: at("link"), withDestinationURL: at("a/deep"))
        XCTAssertNotNil(go(["a"], "link").error, "also through a link")
        put("p/p/f", "keep")
        XCTAssertNotNil(go(["p/p"], ".", move: true, .replace).error); XCTAssertEqual(text("p/p/f"), "keep")
    }
    func testReplaceWithoutTrash() {
        let none: (URL) throws -> Void = { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError) }
        let out = Operations.transfer([at("a/one.txt")], to: at("b"), move: false, trash: none, clash: { _, _ in (.replace, false) })
        XCTAssertNil(out.error); XCTAssertEqual(text("b/one.txt"), "ONE")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("b").path), ["one.txt"])
    }
    /// Copies byte by byte, as to another disk.
    private func slow(_ stop: @escaping (TransferJob) -> Bool = { _ in false }) -> TransferJob {
        let j = TransferJob(); j.clones = false; j.onProgress = { [unowned j] in if stop(j) { j.cancel() } }; return j
    }
    func testCopyKeepsEverythingAndCounts() throws {
        for clones in [true, false] {
            let to = clones ? "c1" : "c2", fm = FileManager.default, old = Date(timeIntervalSince1970: 1_000_000_000)
            put(to + "/x"); put("src/sub/run.sh", "#!/bin/sh"); put("src/two.txt", "22"); try? fm.createSymbolicLink(atPath: at("src/link").path, withDestinationPath: "gone")
            XCTAssertEqual(chmod(at("src/sub/run.sh").path, 0o755), 0); setxattr(at("src/two.txt").path, "user.tag", "T", 1, 0, 0)
            chmod(at("src/sub").path, 0o755)
            for p in ["src/two.txt", "src/sub"] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: at(p).path) }
            chmod(at("src/sub").path, 0o555)
            let j = slow(); j.clones = clones
            let out = Operations.transfer([at("src")], to: at(to), move: false, job: j, clash: { _, _ in (.cancel, false) }); XCTAssertNil(out.error)
            XCTAssertEqual(text(to + "/src/sub/run.sh"), "#!/bin/sh"); XCTAssertEqual(text(to + "/src/two.txt"), "22"); XCTAssertTrue(fm.isExecutableFile(atPath: at(to + "/src/sub/run.sh").path))
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: at(to + "/src/link").path), "gone"); XCTAssertEqual(getxattr(at(to + "/src/two.txt").path, "user.tag", nil, 0, 0, 0), 1)
            for p in ["/src/two.txt", "/src/sub"] { XCTAssertEqual(try fm.attributesOfItem(atPath: at(to + p).path)[.modificationDate] as? Date, old, p) }
            XCTAssertEqual(try fm.attributesOfItem(atPath: at(to + "/src/sub").path)[.posixPermissions] as? Int, 0o555)
            XCTAssertEqual(j.state.done, Sizes.of(at("src").path).bytes)
            for p in ["src/sub", to + "/src/sub"] { chmod(at(p).path, 0o755) }
        }
    }
    func testCancelLeavesNothingBehindAndKeepsTheOldFile() throws {
        try Data(count: 40_000_000).write(to: at("a/big")); put("b/big", "OLD"); put("a/more/x")
        let half: (TransferJob) -> Bool = { $0.state.done > 0 }
        for answer in [Operations.Clash.replace, .keepBoth] {
            let out = Operations.transfer([at("a/more"), at("a/big"), at("a/one.txt")], to: at("b"), move: false,
                trash: { _ in XCTFail("the old one goes only when the new one is complete") }, job: slow { $0.state.name == "big" && $0.state.done > 1 }, clash: { _, _ in (answer, false) })
            XCTAssertNil(out.error); XCTAssertEqual(out.created.map { $0.lastPathComponent }, ["more"], "what was complete stays")
            XCTAssertEqual(text("b/big"), "OLD"); XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: at("a/big").path)[.size] as? Int, 40_000_000)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("b").path).sorted(), ["big", "more", "one.txt"])
            try FileManager.default.removeItem(at: at("b/more"))
        }
        let j = slow(half); XCTAssertThrowsError(try Copier.copy(at("a"), to: at("b/a"), job: j)) { XCTAssertTrue($0 is TransferJob.Cancelled) }; XCTAssertFalse(Operations.exists(at("b/a")), "half a folder")
    }
    func testFailedCopyIsRemoved() throws {
        put("src/ok.txt"); put("src/secret.txt"); chmod(at("src/secret.txt").path, 0)
        let out = go(["src"], "b"); XCTAssertNotNil(out.error); XCTAssertFalse(Operations.exists(at("b/src")), out.error?.localizedDescription ?? ""); chmod(at("src/secret.txt").path, 0o644)
        XCTAssertEqual(text("src/ok.txt"), "x")
    }
    func testMoveAndReplaceBetweenDisks() throws {
        guard ProcessInfo.processInfo.environment["PICTURES"] != nil else { throw XCTSkip("mounts a disk image") }
        let image = at("d.dmg").path, disk = URL(fileURLWithPath: "/Volumes/ExplorerMove", isDirectory: false)
        try Operations.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "60m", "-fs", "HFS+", "-volname", "ExplorerMove", "-attach", image], in: dir); defer { try? Operations.run("/usr/bin/hdiutil", ["detach", "-force", disk.path], in: dir) }
        let j = TransferJob(), out = Operations.transfer([at("a/deep"), at("a/one.txt")], to: disk, move: true, job: j, clash: { _, _ in (.cancel, false) })
        XCTAssertNil(out.error); XCTAssertFalse(Operations.exists(at("a/deep"))); XCTAssertEqual(try String(contentsOf: Files.child(disk, "deep/x.txt")), "deep"); XCTAssertEqual(j.state.done, 7)
        put("a/one.txt", "NEW"); var trashed = 0
        let two = Operations.transfer([at("a/one.txt")], to: disk, move: true, trash: { try FileManager.default.removeItem(at: $0); trashed += 1 }, clash: { _, _ in (.replace, false) })
        XCTAssertNil(two.error); XCTAssertEqual(trashed, 1); XCTAssertEqual(try String(contentsOf: Files.child(disk, "one.txt")), "NEW"); XCTAssertFalse(Operations.exists(at("a/one.txt")))
        // Too large for the disk.
        var random = Data(count: 80_000_000); random[1] = 1; try random.write(to: at("a/huge"))
        let full = Operations.transfer([at("a/huge")], to: disk, move: true, clash: { _, _ in (.cancel, false) }); XCTAssertNotNil(full.error); print("ADDRESS full disk:", full.error?.localizedDescription ?? "")
        XCTAssertTrue(Operations.exists(at("a/huge"))); XCTAssertFalse(Operations.exists(Files.child(disk, "huge")))
        XCTAssertNil(Operations.undo(out.moves).error); XCTAssertEqual(text("a/deep/x.txt"), "deep")
    }
    func testSizes() throws {
        put("s/one", "12345"); put("s/d/two", "123"); put("s/d/e/three", "1"); try FileManager.default.createSymbolicLink(atPath: at("s/d/l").path, withDestinationPath: "/")
        var each: [String: Int64] = [:]; let sum = Sizes.of(at("s").path) { each[($0 as NSString).lastPathComponent] = $1.bytes }
        XCTAssertEqual(sum.bytes, 10); XCTAssertEqual(sum.files, 4); XCTAssertEqual(sum.folders, 2); XCTAssertEqual(each, ["one": 5, "d": 5]); XCTAssertFalse(sum.partial); XCTAssertGreaterThan(sum.disk, 0)
        XCTAssertEqual(Sizes.of(at("s").path, skip: [at("s/d").path]).bytes, 5); XCTAssertTrue(Sizes.of(at("nope").path).partial)
        XCTAssertEqual(Sizes.of(at("s/one").path).files, 1)
    }
    func testBatchNames() throws {
        for (n, d) in [("IMG 1.jpg", 0.0), ("img 2.JPG", 86400), ("note.txt", 0)] { put("r/" + n, n); try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + d)], ofItemAtPath: at("r/" + n).path) }
        put("r/Trip 02.jpg", "other")
        let items = ["IMG 1.jpg", "img 2.JPG", "note.txt"].map { Files.item(at("r/" + $0)) }, b = BatchRename(items)
        XCTAssertEqual(b.names(.number(name: "Trip", start: 9)), ["Trip 09.jpg", "Trip 10.JPG", "Trip 11.txt"])
        let bad = b.names(.number(name: "TRIP", start: 1)); XCTAssertEqual(b.problems(bad), [nil, "already exists", nil])
        XCTAssertEqual(b.names(.replace(find: "img", with: "Photo", matchCase: false)), ["Photo 1.jpg", "Photo 2.JPG", "note.txt"]); XCTAssertEqual(b.names(.replace(find: "img", with: "", matchCase: true)), ["IMG 1.jpg", " 2.JPG", "note.txt"])
        XCTAssertEqual(b.names(.replace(find: "jpg", with: "png", matchCase: false))[0], "IMG 1.jpg", "never the extension")
        XCTAssertEqual(b.names(.date(before: true)).map { $0.hasPrefix("2023-11-1") }, [true, true, true])
        XCTAssertEqual(b.problems(["a/b", "same", "SAME"]).map { $0 != nil }, [true, true, true]); XCTAssertNotNil(b.problems([".jpg", "b", ""])[2])
        // Names that change places, and a failure that changes nothing.
        let out = Operations.rename([(at("r/IMG 1.jpg"), "img 2.JPG"), (at("r/img 2.JPG"), "IMG 1.jpg")]); XCTAssertNil(out.error); XCTAssertEqual(text("r/IMG 1.jpg"), "img 2.JPG"); XCTAssertEqual(text("r/img 2.JPG"), "IMG 1.jpg")
        XCTAssertNil(Operations.undo(out.moves).error); XCTAssertEqual(text("r/IMG 1.jpg"), "IMG 1.jpg")
        XCTAssertNotNil(Operations.rename([(at("r/IMG 1.jpg"), "new.jpg"), (at("r/note.txt"), "Trip 02.jpg")]).error)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("r").path).sorted(), ["IMG 1.jpg", "Trip 02.jpg", "img 2.JPG", "note.txt"]); XCTAssertEqual(text("r/Trip 02.jpg"), "other")
    }
    func testSearchFilters() {
        let now = Date()
        func item(_ n: String, _ size: Int64? = 10, days: Double = 0, folder: Bool = false) -> FileItem { FileItem(url: at(n), name: n, isFolder: folder, isPackage: false, isLink: false, isHidden: false, size: size, modified: now.addingTimeInterval(-days * 86400), type: "") }
        func kinds(_ i: FileItem) -> [String] { SearchFilter.Kind.allCases.filter { $0 != .any && SearchFilter(kind: $0).matches(i) }.map(\.rawValue) }
        XCTAssertEqual(["a.JPG", "b.heic", "c.pdf", "d.mp3", "e.mp4", "f.zip", "g.app", "h"].map { kinds(item($0)) }, [["Pictures"], ["Pictures"], ["Documents"], ["Music"], ["Videos"], ["Archives"], ["Applications"], []])
        XCTAssertEqual(kinds(item("x.pdf", nil, folder: true)), ["Folders"])
        func ages(_ d: Double) -> [String] { SearchFilter.Age.allCases.filter { $0 != .any && SearchFilter(age: $0).matches(item("x", days: d), now: now) }.map(\.rawValue) }
        XCTAssertEqual(ages(0), ["Today", "Last 7 days", "Last 30 days", "Last 12 months"]); XCTAssertEqual(ages(20), ["Last 30 days", "Last 12 months"]); XCTAssertEqual(ages(500), ["Older than a year"])
        for (n, s) in [(5, SearchFilter.Size.small), (2_000_000, .medium), (200_000_000, .large), (3_000_000_000, .huge)] as [(Int64, SearchFilter.Size)] { XCTAssertEqual(SearchFilter.Size.allCases.filter { $0 != .any && SearchFilter(size: $0).matches(item("x", n)) }, [s]) }
        XCTAssertFalse(SearchFilter(size: .small).matches(item("x", nil, folder: true)))
    }
    func testTimeLeft() {
        XCTAssertEqual(TransferRow.left(3), "about 5 seconds left"); XCTAssertEqual(TransferRow.left(42), "about 45 seconds left"); XCTAssertEqual(TransferRow.left(70), "about 1 minute left"); XCTAssertEqual(TransferRow.left(7500), "about 2 h 5 min left")
    }
    func testSSHAddresses() {
        for (text, bare, want) in [("sftp://me@nas/home/me", false, "sftp://me@nas/home/me"), ("ssh://nas:2222", false, "sftp://nas:2222"), ("me@nas:/var/www", false, "sftp://me@nas/var/www"), ("me@nas:2222/x", false, "sftp://me@nas:2222/x"), ("me@nas", true, "sftp://me@nas"), ("me@nas", false, nil)] as [(String, Bool, String?)] {
            XCTAssertEqual(Network.address(text, bare: bare)?.absoluteString, want, text)
        }
        XCTAssertEqual(Server(key: "me@nas:22"), Server(URL(string: "sftp://me@nas:22/x")!)); XCTAssertEqual(Server(key: "me@[fe80::1]:22")?.host, "fe80::1"); XCTAssertEqual(Server(key: "me@[fe80::1]:22")?.key, "me@[fe80::1]:22")
        for bad in ["-oProxyCommand=x", "me@-x", "", "@x", "a b", "$(x)", "a;b", "me`x`@h", "x:99999", "x:y", "a/b"] { XCTAssertNil(Server(key: bad), bad) }
        let u = Remote.url(Server(key: "me@nas")!, "/home/me"); XCTAssertEqual(Remote.split(u)?.path, "/home/me"); XCTAssertEqual(Remote.text(u), "sftp://me@nas/home/me"); XCTAssertEqual(Files.parent(Files.parent(u)).path, Remote.url(Server(key: "me@nas")!).path)
        XCTAssertEqual(SSHConfig.hosts("Host nas  pi\n  HostName 1.2.3.4\nhost *\nHost !x *.lan\nHost=web\n"), ["nas", "pi", "web"])
    }
    func testNamesStayAsTheServerGivesThem() {
        // A Linux server knows ä as one letter and as two, and these are different files there.
        for n in ["ä", "Größe ñ é", "../\u{301}x"] { let u = Remote.url(Server(key: "me@nas")!, "/home/" + n); XCTAssertEqual(Array(Remote.split(u)!.path.utf8), Array(("/home/" + n).utf8), "\(Array(n.utf8))") }
        XCTAssertEqual(Array(Remote.split(Files.child(Remote.url(Server(key: "me@nas")!, "/home"), "ä"))!.path.utf8.suffix(2)), Array("ä".utf8)); XCTAssertEqual(Array(Remote.split(Files.parent(Remote.url(Server(key: "me@nas")!, "/ä/x")))!.path.utf8.suffix(2)), Array("ä".utf8))
        XCTAssertEqual(Sizes.Sum(bytes: .max) + Sizes.Sum(bytes: 5), Sizes.Sum(bytes: .max &+ 5))
    }
    func testMoveRemovesOnlyWhatWasCopied() throws {
        put("m/a.txt"); put("m/sub/b.txt"); let job = TransferJob(), copied = try Copier.copy(at("m"), to: at("n"), job: job)
        put("m/sub/late.txt", "new"); XCTAssertThrowsError(try copied.removeOriginals()); XCTAssertEqual(text("m/sub/late.txt"), "new"); XCTAssertNil(text("m/a.txt"))
        put("k/a.txt"); let c = try Copier.copy(at("k"), to: at("l"), job: job); put("k/a.txt", "changed"); XCTAssertThrowsError(try c.removeOriginals()); XCTAssertEqual(text("k/a.txt"), "changed")
        put("q/a.txt"); let d = try Copier.copy(at("q"), to: at("r"), job: job); put("q/.DS_Store"); try d.removeOriginals(); XCTAssertFalse(Operations.exists(at("q")))
    }
    func testTextFilesStayAsTheyAre() throws {
        for d in [Data("a\nb\n".utf8), Data("a\r\nb".utf8), Data("a\rb\r".utf8), Data("a\r\nb\nc".utf8), Data([0xEF, 0xBB, 0xBF] + "ü\r\n".utf8), Data([0xFF, 0xFE, 0x61, 0, 13, 0, 10, 0]), Data([0x4D, 0xFC, 0x6C, 0x6C, 0x65, 0x72, 10]), Data([0x81, 0x8D, 0xFC]), Data(), Data("e\u{301} 👩‍👩‍👧".utf8)] {
            let f = try XCTUnwrap(TextFile.decode(d)); XCTAssertEqual(f.encode(), d, f.words)
        }
        XCTAssertNil(TextFile.decode(Data([1, 0, 2]))); XCTAssertEqual(TextFile.decode(Data("a\r\nb".utf8))?.text, "a\nb")
        var latin = TextFile.decode(Data([0xFC]))!; XCTAssertEqual(latin.text, "ü"); latin.text += "漢"; XCTAssertNil(latin.encode())
        // In one step, with permissions, tags and through a link.
        put("t.txt", "old"); chmod(at("t.txt").path, 0o700); setxattr(at("t.txt").path, "test.tag", "x", 1, 0, 0); try FileManager.default.createSymbolicLink(at: at("l"), withDestinationURL: at("t.txt"))
        try TextFile.write(Data("new".utf8), to: at("l")); XCTAssertEqual(text("t.txt"), "new"); XCTAssertEqual(getxattr(at("t.txt").path, "test.tag", nil, 0, 0, 0), 1); XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: at("t.txt").path))[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: at("l").path), at("t.txt").path); chmod(at("t.txt").path, 0o400); XCTAssertThrowsError(try TextFile.write(Data(), to: at("t.txt"))); XCTAssertEqual(text("t.txt"), "new")
    }
    func testPagesOfALargeFile() throws {
        let lines = (0..<200_000).map { "line \($0) of a log that is long enough" }; try lines.joined(separator: "\n").write(to: at("log"), atomically: true, encoding: .utf8)
        let r = try FileReader(at("log")), at7 = try XCTUnwrap(r.find("LINE 70000 ", from: 0)); XCTAssertEqual(r.line(at7), at7); XCTAssertEqual(r.line(at7 + 9), at7)
        XCTAssertEqual(r.up(r.down(at7, 40), 40), at7); XCTAssertEqual(String(decoding: r.read(r.up(at7, 1), 10), as: UTF8.self), "line 69999"); XCTAssertEqual(r.up(3, 10), 0); XCTAssertNil(r.find("not there", from: 0))
        try Data(repeating: 65, count: 300_000).write(to: at("one")); let o = try FileReader(at("one")); var p = 0; for _ in 0..<50 { p = o.down(p, 7) }; XCTAssertEqual(p, 350 * FileReader.longest); XCTAssertLessThan(o.up(p, 7), p); XCTAssertEqual(try FileReader(at("log")).down(r.size, 5), r.size)
    }
    func testScanCountsWhatTheDiskHas() throws {
        for i in 0..<120 { put("s/many/\(i)", String(repeating: "x", count: i)) }
        put("s/a/b/c/deep.bin", String(repeating: "d", count: 500_000)); put("s/two", String(repeating: "t", count: 100_000)); try FileManager.default.linkItem(at: at("s/two"), to: at("s/again")); try FileManager.default.createSymbolicLink(atPath: at("s/loop").path, withDestinationPath: ".")
        let scan = DiskScan(at("s")); scan.run(); let all = Sizes.of(at("s").path); XCTAssertTrue(scan.isDone)
        XCTAssertEqual(scan.top.sum.files, all.files); XCTAssertEqual(scan.top.sum.folders, all.folders); XCTAssertEqual(scan.top.sum.bytes, all.bytes - 100_000, "a file with two names counts once"); XCTAssertFalse(scan.top.sum.partial)
        XCTAssertEqual(scan.folder(Files.real(at("s/a/b/c")))?.files.map(\.name), ["deep.bin"]); XCTAssertEqual(scan.folder(Files.real(at("s/many")))?.small.files, 120); XCTAssertNil(scan.folder(at("elsewhere")))
        let big = DiskScan.largest(scan.top); XCTAssertEqual(big.first?.file.name, "deep.bin"); XCTAssertEqual(scan.url(big[0].folder).path, Files.real(at("s/a/b/c")).path)
        let before = scan.top.sum.bytes; scan.remove("b", from: scan.top.folders.first { $0.name == "a" }!); XCTAssertEqual(scan.top.sum.bytes, before - 500_000)
        let boxes = TreeMap.squares([6, 6, 4, 3, 2, 2, 1], NSRect(x: 0, y: 0, width: 600, height: 400)); XCTAssertEqual(boxes.count, 7); XCTAssertEqual(boxes.reduce(0) { $0 + $1.width * $1.height }, 240_000, accuracy: 1); XCTAssertTrue(boxes.allSatisfy { max($0.width / $0.height, $0.height / $0.width) < 4 })
        for (i, a) in boxes.enumerated() { for b in boxes[(i + 1)...] { XCTAssertTrue(a.insetBy(dx: 0.01, dy: 0.01).intersection(b.insetBy(dx: 0.01, dy: 0.01)).isEmpty) } }
    }
    func testScanIsFast() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SCAN"] ?? "/System/Library"); var t = Date(); let s = DiskScan(dir); s.run(); let fast = Date().timeIntervalSince(t)
        t = Date(); DiskScan(dir).run(); print("REAL scan again", Date().timeIntervalSince(t))
        t = Date(); let sum = Sizes.of(dir.path); print("REAL scan of \(dir.path): \(s.top.sum.files) files in \(fast) s; one by one \(sum.files) in \(Date().timeIntervalSince(t)) s")
        XCTAssertGreaterThan(s.top.sum.files, 1000)
    }
    func testServerAddresses() {
        func a(_ s: String, _ bare: Bool = false) -> String? { Network.address(s, bare: bare)?.absoluteString }
        XCTAssertEqual(a("\\\\Saturn\\My Files\\100%"), "smb://Saturn/My%20Files/100%25")
        XCTAssertEqual(a("SMB://saturn.local/Data"), "smb://saturn.local/Data"); XCTAssertEqual(a("cifs://x/y"), "smb://x/y")
        XCTAssertEqual(a("saturn/data", true), "smb://saturn/data"); XCTAssertEqual(a("smb://me@saturn:446/a b"), "smb://me@saturn:446/a%20b")
        for s in ["saturn/data", "/tmp", "~", "file:///tmp", "smb://", "\\\\"] { XCTAssertNil(a(s), s) }
        XCTAssertEqual(Network.withoutPassword(URL(string: "smb://me:secret@x/y")!).absoluteString, "smb://me@x/y")
        XCTAssertEqual(Network.title(URL(string: "smb://me@x/my%20y")!), "my y on x")
    }
    func testUpdateVersions() {
        XCTAssertTrue(Updater.isNewer("1.10", than: "1.9")); XCTAssertFalse(Updater.isNewer("1.2", than: "1.2")); XCTAssertFalse(Updater.isNewer("1.1", than: "1.2"))
        XCTAssertEqual(Updater.version(in: URL(string: Updater.releases + "/tag/v1.2.3")!), "1.2.3")
        for s in ["/latest", "/tag/v1.2-beta", "/tag/v", "/tag/v1/../x"] { XCTAssertNil(Updater.version(in: URL(string: Updater.releases + s)!), s) }
        XCTAssertNil(Updater.version(in: URL(string: "https://example.com/releases/tag/v9")!))
    }
    func testUpdateSignature() throws {
        // Made with openssl, as the release workflow does it.
        func sh(_ s: String) throws { try Operations.run("/bin/sh", ["-c", s], in: dir) }
        put("app.zip", "new app")
        try sh("openssl ecparam -name prime256v1 -genkey -noout > key; openssl ecparam -name prime256v1 -genkey -noout > other; openssl pkey -in key -pubout -outform DER > pub; openssl dgst -sha256 -sign key -out sig app.zip; openssl dgst -sha256 -sign other -out wrong app.zip")
        func data(_ s: String) throws -> Data { try Data(contentsOf: at(s)) }
        XCTAssertTrue(Updater.isSigned(try data("app.zip"), try data("sig"), key: try data("pub")))
        XCTAssertFalse(Updater.isSigned(Data("changed".utf8), try data("sig"), key: try data("pub"))); XCTAssertFalse(Updater.isSigned(try data("app.zip"), try data("wrong"), key: try data("pub")))
        XCTAssertFalse(Updater.isSigned(try data("app.zip"), Data(), key: try data("pub"))); XCTAssertFalse(Updater.isSigned(try data("app.zip"), try data("sig"), key: Data()))
    }
    func testSavedWindows() {
        put("a/x"); put("b/x"); let d = UserDefaults(suiteName: "explorer-saved")!; d.removePersistentDomain(forName: "explorer-saved")
        XCTAssertEqual(SavedWindow.load(d), [])
        let s = SavedWindow(tabs: [at("gone").path, at("a").path, "/This Mac", at("b").path], current: 3, frame: "{{1, 2}, {800, 600}}", others: ["", at("b").path, at("gone").path, ""]); SavedWindow.save([s], d); XCTAssertEqual(SavedWindow.load(d), [s])
        XCTAssertEqual(s.folders.urls.map(\.path), [at("a").path, "/This Mac", at("b").path]); XCTAssertEqual(s.folders.current, 2); XCTAssertEqual(s.folders.others.map { $0?.path }, [at("b").path, nil, nil])
        d.set([["tabs": []], ["x": 1], ["tabs": ["/"]]], forKey: "windows"); XCTAssertEqual(SavedWindow.load(d).map(\.tabs), [["/"]])
        d.set("nonsense", forKey: "windows"); XCTAssertEqual(SavedWindow.load(d), [])
    }
    func testUpdateReplacesTheApp() throws {
        func app(_ path: String, _ version: String, id: String = "test.app") throws -> URL {
            let u = at(path + "/Explorer.app"), bin = u.appendingPathComponent("Contents/MacOS")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin.appendingPathComponent("x"))
            NSDictionary(dictionary: ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "x", "CFBundlePackageType": "APPL"]).write(to: u.appendingPathComponent("Contents/Info.plist"), atomically: true)
            try Operations.run("/usr/bin/codesign", ["--force", "--sign", "-", u.path], in: dir)
            return u
        }
        func pack(_ u: URL, _ name: String) throws -> URL { try Operations.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", u.path, at(name).path], in: dir); return at(name) }
        func version(_ u: URL) -> String? { NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
        let old = try app("Applications", "1"), new = try app("new", "2"), good = try pack(new, "good.zip"), other = try pack(try app("other", "2", id: "evil"), "other.zip")
        try Data("changed".utf8).write(to: new.appendingPathComponent("Contents/MacOS/x")); let broken = try pack(new, "broken.zip")
        XCTAssertThrowsError(try Updater.replace(old, with: other, version: "2", id: "test.app")); XCTAssertThrowsError(try Updater.replace(old, with: broken, version: "2", id: "test.app"))
        XCTAssertThrowsError(try Updater.replace(old, with: good, version: "3", id: "test.app")); XCTAssertEqual(version(old), "1", "nothing changed so far")
        try Updater.replace(old, with: good, version: "2", id: "test.app"); XCTAssertEqual(version(old), "2")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("Applications").path), ["Explorer.app"])
    }
    func testCloudNames() {
        XCTAssertEqual(Place.clouds(["OneDrive-Personal", "GoogleDrive-a@b.c", "Nextcloud", ".DS_Store"]).map(\.title), ["Google Drive", "Nextcloud", "OneDrive"])
        XCTAssertEqual(Place.clouds(["OneDrive-Personal", "OneDrive-Work"]).map(\.title), ["OneDrive (Personal)", "OneDrive (Work)"])
    }
    func testListThroughALink() throws {
        XCTAssertTrue(Files.item(URL(fileURLWithPath: "/tmp")).isFolder); XCTAssertNoThrow(try Files.list(URL(fileURLWithPath: "/tmp")))
        try FileManager.default.createSymbolicLink(at: at("way"), withDestinationURL: at("a"))
        XCTAssertEqual(try Files.list(at("way")).map(\.url.path).sorted(), [at("way/deep").path, at("way/one.txt").path])
    }
    func testZipAndShortcut() {
        put("a/-odd name.txt", "odd")
        let z = Operations.zip([at("a/-odd name.txt"), at("a/deep")], in: at("a"))
        XCTAssertNil(z.error); XCTAssertEqual(z.created.map(\.lastPathComponent), ["a.zip"])
        XCTAssertNil(Operations.unzip(z.created, in: at("a")).error)
        XCTAssertEqual(text("a/a/-odd name.txt"), "odd"); XCTAssertEqual(text("a/a/deep/x.txt"), "deep")
        put("a/bad.zip", "no zip"); XCTAssertNotNil(Operations.unzip([at("a/bad.zip")], in: at("a")).error)
        XCTAssertNil(Operations.link([at("a/one.txt")], in: at("b")).error); XCTAssertEqual(text("b/one - Shortcut.txt"), "ONE")
    }
    /// Zip files as other programs write them.
    private func python(_ code: String) throws { try Operations.run("/usr/bin/env", ["python3", "-c", "import zipfile, struct, os\nfrom zipfile import *\n" + code], in: dir) }
    func testZipContents() throws {
        put("z/sub/a.txt", String(repeating: "abc ", count: 100_000)); put("z/ä.txt", "umlaut"); put("z/run.sh", "#!/bin/sh"); chmod(at("z/run.sh").path, 0o755); put("z/empty", "")
        try FileManager.default.createSymbolicLink(atPath: at("z/link").path, withDestinationPath: "sub/a.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: at("z/run.sh").path)
        for f in ["z/run.sh", "z/sub"] { setxattr(at(f).path, "com.example.tag", "red", 3, 0, 0) }
        try Operations.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "z", "ditto.zip"], in: dir); try Operations.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", "z", "finder.zip"], in: dir); XCTAssertNil(Operations.zip([at("z")], in: dir).error)
        XCTAssertEqual(try Files.list(at("finder.zip")).map(\.name), ["z"])
        for n in ["ditto.zip", "finder.zip", "z.zip"] {
            let all = try Files.list(at(n + "/z")); XCTAssertEqual(Set(all.map(\.name)), ["sub", "ä.txt", "run.sh", "empty", "link"], n)
            XCTAssertEqual(all.first { $0.name == "run.sh" }?.modified?.timeIntervalSince1970 ?? 0, 1_700_000_000, accuracy: 2, n)
            XCTAssertEqual(Sizes.total(at(n + "/z")).bytes, Int64(400_000 + 6 + 9 + 9)); XCTAssertEqual(Sizes.total(at(n + "/z")).files, 5)
            let out = Operations.transfer([at(n + "/z")], to: at("b"), move: false, clash: { _, _ in (.replace, false) }); XCTAssertNil(out.error, n)
            try Operations.run("/usr/bin/diff", ["-r", "z", "b/z"], in: dir); XCTAssertTrue(FileManager.default.isExecutableFile(atPath: at("b/z/run.sh").path)); XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: at("b/z/link").path), "sub/a.txt")
            if n != "z.zip" { for f in ["b/z/run.sh", "b/z/sub"] { XCTAssertEqual(getxattr(at(f).path, "com.example.tag", nil, 0, 0, 0), 3, n + f) } }
            try FileManager.default.removeItem(at: at("b/z"))
            try Zip.copy(at(n + "/z/link"), to: at("followed"), job: TransferJob(), follow: true); XCTAssertEqual(text("followed")?.count, 400_000); try FileManager.default.removeItem(at: at("followed"))
        }
        XCTAssertNotNil(Operations.transfer([at("a/one.txt")], to: at("z.zip/z"), move: false, clash: { _, _ in (.replace, false) }).error); XCTAssertNotNil(Operations.transfer([at("z.zip/z/ä.txt")], to: at("b"), move: true, clash: { _, _ in (.replace, false) }).error); XCTAssertFalse(Operations.exists(at("b/ä.txt")))
        // A folder may be called like a zip, too.
        put("folder.zip/x.txt", "plain"); XCTAssertNil(Zip.split(at("folder.zip/x.txt"))); XCTAssertEqual(try Files.list(at("folder.zip")).map(\.name), ["x.txt"])
        // What came from the internet stays marked.
        let mark = "0083;1;Test;"; setxattr(at("z.zip").path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0); try Copier.copy(at("z.zip/z"), to: at("marked"), job: TransferJob())
        XCTAssertGreaterThan(getxattr(at("marked/run.sh").path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    }
    func testOddZips() throws {
        try python("""
        z = ZipFile('big.zip', 'w', ZIP_DEFLATED)
        with z.open('big/one.txt', 'w', force_zip64=True) as f: f.write(b'one' * 1000)
        for i in range(70000): z.writestr('many/%d.txt' % i, 'x')
        z.close()
        z = ZipFile('odd.zip', 'w'); z.writestr('../../up.txt', 'up'); z.writestr('/abs/x.txt', 'abs'); z.writestr('win\\\\dir\\\\y.txt', 'win'); z.writestr('A.txt', 'big'); z.writestr('a.txt', 'small'); z.close()
        z = ZipFile('packed.zip', 'w', ZIP_BZIP2); z.writestr('b.txt', 'bz' * 100); z.close()
        d = open('odd.zip', 'rb').read(); open('program.zip', 'wb').write(b'#!/bin/sh program' * 50 + d)
        z = ZipFile('hurt.zip', 'w', ZIP_DEFLATED); z.writestr('h.txt', os.urandom(5000)); z.close(); d = bytearray(open('hurt.zip', 'rb').read()); d[2000] ^= 255; open('hurt.zip', 'wb').write(d)
        z = ZipFile('liar.zip', 'w', ZIP_DEFLATED); z.writestr('l.txt', b'0' * 1000000); z.close(); d = bytearray(open('liar.zip', 'rb').read()); i = d.rfind(b'PK\\x01\\x02'); d[i+24:i+28] = struct.pack('<I', 10); open('liar.zip', 'wb').write(d)
        z = ZipFile('old.zip', 'w'); z.writestr('XX.txt', 'dos'); z.close(); d = open('old.zip', 'rb').read().replace(b'XX.txt', b'\\x84\\x94.txt'); open('old.zip', 'wb').write(d)
        d = bytearray(open('packed.zip', 'rb').read()); i = d.rfind(b'PK\\x01\\x02'); d[i+8] |= 1; open('locked.zip', 'wb').write(d)
        open('short.zip', 'wb').write(open('big.zip', 'rb').read()[:-30000]); open('none.zip', 'wb').close()
        """.replacingOccurrences(of: "\\\\", with: "\\"))
        let t = Date(); XCTAssertEqual(try Files.list(at("big.zip/many")).count, 70_000); print("REAL zip with 70000 files listed in", Date().timeIntervalSince(t))
        try Copier.copy(at("big.zip/big/one.txt"), to: at("one"), job: TransferJob()); XCTAssertEqual(text("one")?.count, 3000)
        for z in ["odd.zip", "program.zip"] {
            XCTAssertEqual(Set(try Files.list(at(z)).map(\.name)), ["up.txt", "abs", "win", "A.txt", "a.txt"], z); try Copier.copy(at(z + "/win/dir/y.txt"), to: at("y-" + z), job: TransferJob()); XCTAssertEqual(text("y-" + z), "win")
        }
        XCTAssertEqual(try Files.list(at("old.zip")).map(\.name), ["äö.txt"])
        for (z, n, word) in [("packed", "b.txt", "packed in a way"), ("hurt", "h.txt", "damaged"), ("liar", "l.txt", "damaged"), ("locked", "b.txt", "password")] {
            XCTAssertThrowsError(try Copier.copy(at("\(z).zip/\(n)"), to: at("out-" + z), job: TransferJob()), z) { XCTAssertTrue($0.localizedDescription.contains(word), $0.localizedDescription) }
            XCTAssertFalse(Operations.exists(at("out-" + z)), "nothing half stays: " + z)
        }
        for z in ["short.zip", "none.zip"] { XCTAssertThrowsError(try Files.list(at(z)), z) }
        // Any byte may be wrong; that must never crash.
        let whole = [UInt8](try Data(contentsOf: at("odd.zip")))
        for i in 0..<600 { var b = whole; for k in 0..<3 { b[(i * 7919 + k * 104_729) % b.count] = UInt8(truncatingIfNeeded: i &* 31 &+ k) }; try Data(b).write(to: at("fuzz.zip")); if let l = try? Files.list(at("fuzz.zip")) { for f in l { try? Copier.copy(f.url, to: at("fuzz-out"), job: TransferJob()); try? FileManager.default.removeItem(at: at("fuzz-out")) } } }
    }
    func testZipIsFast() throws {
        FileManager.default.createFile(atPath: at("large").path, contents: nil); let f = try FileHandle(forWritingTo: at("large")); var x: UInt64 = 88172645463325252
        for _ in 0..<40 { var d = [UInt64](); d.reserveCapacity(1 << 20); while d.count < 1 << 20 { x ^= x << 13; x ^= x >> 7; x ^= x << 17; d.append(x & 0x0F0F_0F0F_0F0F_0F0F) }; try f.write(contentsOf: d.withUnsafeBytes { Data($0) }) }
        try f.close(); try Operations.run("/usr/bin/zip", ["-q1", "large.zip", "large"], in: dir)
        var t = Date(); try Copier.copy(at("large.zip/large"), to: at("mine"), job: TransferJob()); print("REAL 335 MB out of a zip in", Date().timeIntervalSince(t))
        t = Date(); try Operations.run("/usr/bin/ditto", ["-x", "-k", "large.zip", "theirs"], in: dir); print("REAL the same with ditto in", Date().timeIntervalSince(t)); try Operations.run("/usr/bin/cmp", ["mine", "large"], in: dir)
        let job = TransferJob(); job.onProgress = { job.cancel() }; XCTAssertThrowsError(try Copier.copy(at("large.zip/large"), to: at("stopped"), job: job)); XCTAssertFalse(Operations.exists(at("stopped")))
    }
    func testAddressesForEachKind() {
        XCTAssertEqual(Network.typed("nas/music", ssh: false), "smb://nas/music"); XCTAssertEqual(Network.typed("me@nas/music", ssh: false), "smb://me@nas/music"); XCTAssertEqual(Network.typed("\\\\nas\\music", ssh: false), "\\\\nas\\music")
        for (t, u) in [("nas", "sftp://nas"), ("nas:/www", "sftp://nas/www"), ("nas:2222", "sftp://nas:2222"), ("me@nas:/www", "sftp://me@nas/www"), ("smb://nas/x", "smb://nas/x")] { XCTAssertEqual(Network.address(Network.typed(t, ssh: true), bare: true)?.absoluteString, u) }
    }
    func testLinksStayLinks() throws {
        try FileManager.default.createSymbolicLink(at: at("a/link"), withDestinationURL: at("b"))
        XCTAssertNil(go(["a/link"], "b").error)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: at("b/link").path))
        XCTAssertTrue(Files.item(at("a/link")).isFolder)
    }
    func testRename() throws {
        put("a/two.txt", "2")
        XCTAssertThrowsError(try Operations.rename(at("a/two.txt"), to: "one.txt")); XCTAssertEqual(text("a/one.txt"), "ONE")
        for bad in ["", " ", "..", "x/y", "x:y"] { XCTAssertThrowsError(try Operations.rename(at("a/two.txt"), to: bad)) }
        let up = try Operations.rename(at("a/two.txt"), to: "TWO.txt")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: at("a").path).contains("TWO.txt"))
        XCTAssertNil(Operations.undo([(at("a/two.txt"), up)]).error)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: at("a").path).contains("two.txt"))
    }
    func testUndoDoesNotOverwrite() {
        let out = go(["a/deep"], "b", move: true)
        put("a/deep/new.txt", "new")
        XCTAssertNotNil(Operations.undo(out.moves).error); XCTAssertEqual(text("a/deep/new.txt"), "new"); XCTAssertEqual(text("b/deep/x.txt"), "deep")
    }
    func testRealTrash() throws {
        let u = put("simple-explorer-test-\(UUID().uuidString).txt")
        try Operations.trash(u); XCTAssertFalse(Operations.exists(u))
    }

    func testListAndSort() throws {
        for n in ["report 10.txt", "report 2.txt", ".secret"] { put("s/" + n) }
        put("s/zfolder/x"); put("s/Demo.app/Contents/x"); put("s/big.txt", String(repeating: "x", count: 5000))
        let all = try Files.list(at("s"))
        func names(_ s: Sorting, hidden: Bool = false, _ f: String = "") -> [String] { Files.arrange(all, by: s, showHidden: hidden, filter: f).map(\.name) }
        XCTAssertEqual(names(Sorting()), ["zfolder", "big.txt", "Demo.app", "report 2.txt", "report 10.txt"])
        XCTAssertEqual(names(Sorting(key: .size, ascending: false)).prefix(2), ["zfolder", "big.txt"])
        XCTAssertEqual(names(Sorting(), "rep"), ["report 2.txt", "report 10.txt"])
        XCTAssertTrue(names(Sorting(), hidden: true).contains(".secret"))
        XCTAssertFalse(try XCTUnwrap(all.first { $0.name == "Demo.app" }).isFolder)
    }
    func testTypedPaths() {
        XCTAssertEqual(Files.typed("~", in: dir).path, FileManager.default.homeDirectoryForCurrentUser.path)
        XCTAssertEqual(Files.typed("a/deep/..", in: dir).path, at("a").path)
        XCTAssertEqual(Files.typed("/usr/", in: dir).path, "/usr")
    }
}
