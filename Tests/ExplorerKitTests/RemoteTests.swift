import XCTest
@testable import ExplorerKit

/// A real SSH server of this Mac on a port of its own, for this user only, with keys made for the test.
final class TestServer {
    let dir: URL, port: Int, process = Process()
    static let key = "id"
    init(_ dir: URL, options: String = "") throws {
        self.dir = dir; port = Int.random(in: 20_000..<50_000)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func make(_ name: String, _ secret: String) throws { try Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", secret, "-f", dir.path + "/" + name]) }
        try make("host", ""); try make(Self.key, "open sesame"); try make("plain", "")
        let keys = try [Self.key, "plain"].map { try String(contentsOfFile: dir.path + "/\($0).pub", encoding: .utf8) }.joined()
        try keys.write(toFile: dir.path + "/allowed", atomically: true, encoding: .utf8)
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(dir.path)/host
        AuthorizedKeysFile \(dir.path)/allowed
        PidFile none
        StrictModes no
        UsePAM no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        Subsystem sftp internal-sftp
        \(options)
        """.write(toFile: dir.path + "/config", atomically: true, encoding: .utf8)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd"); process.arguments = ["-D", "-f", dir.path + "/config", "-E", dir.path + "/log"]
        try process.run()
        for _ in 0..<50 { if (try? Self.run("/usr/bin/nc", ["-z", "127.0.0.1", String(port)])) != nil { return }; usleep(100_000) }
        throw OperationError("no server: " + log)
    }
    var log: String { (try? String(contentsOfFile: dir.path + "/log", encoding: .utf8)) ?? "" }
    func stop() { process.terminate(); process.waitUntilExit() }
    func options(_ key: String) -> [String] { ["-F", "/dev/null", "-o", "IdentityFile=\(dir.path)/\(key)", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-o", "UserKnownHostsFile=\(dir.path)/known", "-o", "PreferredAuthentications=publickey"] }
    var server: Server { Server(key: "\(NSUserName())@127.0.0.1:\(port)")! }
    /// Ends all sessions, as when the network is gone.
    func cut() { _ = try? Self.run("/usr/bin/pkill", ["-f", "sshd-session: \(NSUserName())@notty"]); _ = try? Self.run("/usr/bin/pkill", ["-f", "sshd: \(NSUserName())@notty"]); _ = try? Self.run("/usr/bin/pkill", ["-f", "ssh .*-p \(port) "]) }
    @discardableResult static func run(_ tool: String, _ a: [String]) throws -> String {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = a; p.standardOutput = o; p.standardError = o; p.standardInput = FileHandle.nullDevice; try p.run()
        let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        if p.terminationStatus != 0 { throw OperationError("\(tool): \(s)") }; return s
    }
}

class RemoteCase: WindowCase {
    var ssh: TestServer!, prompts: [String] = [], replies: [String?] = []
    let old = Connection.ask
    override func setUpWithError() throws {
        try super.setUpWithError()
        ssh = try TestServer(at("ssh")); Connection.options = ssh.options("plain"); Connection.Keys.isOn = false; Remote.mainMayWait = true
        Connection.ask = { [unowned self] _, p, _ in self.prompts.append(p); let r = self.replies.isEmpty ? "yes" : self.replies.removeFirst(); return r.map { ($0, false) } }
    }
    override func tearDownWithError() throws {
        Remote.disconnectAll(); ssh?.stop(); Connection.options = []; Connection.ask = old; Remote.mainMayWait = false; Connection.Keys.isOn = true
        try super.tearDownWithError()
    }
    func far(_ path: String) -> URL { Remote.url(ssh.server, at(path).path) }
}

final class RemoteTests: RemoteCase {
    func testAsksForTheServerAndThePassphrase() throws {
        Connection.options = ssh.options(TestServer.key); replies = ["yes", "wrong", "open sesame"]
        XCTAssertEqual(try Remote.list(far("Documents/Letters")).map(\.name), ["a.txt"])
        XCTAssertEqual(prompts.count, 3, "\(prompts)"); XCTAssertTrue(prompts[0].contains("fingerprint"), prompts[0]); XCTAssertTrue(prompts[1].contains("passphrase"), prompts[1])
        // Later sessions ask nothing.
        DispatchQueue.concurrentPerform(iterations: 6) { _ in XCTAssertEqual((try? Remote.list(self.far("Documents")))?.isEmpty, false) }
        XCTAssertEqual(prompts.count, 3)
        // Giving up is no error to report, and nothing goes on asking.
        Remote.disconnectAll(); prompts = []; replies = [nil]
        XCTAssertThrowsError(try Remote.list(far("Documents"))) { XCTAssertTrue($0 is Connection.Cancelled, "\($0)") }; XCTAssertEqual(prompts.count, 1)
        // Also when several wait for the same answer.
        prompts = []; replies = Array(repeating: nil, count: 9); let ask = Connection.ask; Connection.ask = { a, b, c in usleep(500_000); return ask(a, b, c) }
        DispatchQueue.concurrentPerform(iterations: 2) { _ in XCTAssertNil(try? Remote.list(self.far("Documents"))) }; XCTAssertEqual(prompts.count, 1)
    }
    func testErrorsInWords() throws {
        Connection.options = ssh.options("plain") + ["-o", "ConnectTimeout=3"]
        func say(_ key: String) -> String { do { _ = try Remote.list(Remote.url(Server(key: key)!)); return "" } catch { return error.localizedDescription } }
        XCTAssertTrue(say("me@127.0.0.1:1").contains("does not offer SSH"), say("me@127.0.0.1:1"))
        XCTAssertTrue(say("me@nowhere.invalid").contains("no server of that name"), say("me@nowhere.invalid"))
        XCTAssertTrue(say("nobody-here@127.0.0.1:\(ssh.port)").contains("not accepted"), say("nobody-here@127.0.0.1:\(ssh.port)"))
        XCTAssertThrowsError(try Remote.list(far("nope"))) { XCTAssertTrue($0.localizedDescription.contains("does not exist"), $0.localizedDescription) }
        // Another server behind the same name.
        _ = try Remote.list(far("Documents")); Remote.disconnectAll(); try "[127.0.0.1]:\(ssh.port) \(String(contentsOfFile: at("ssh/plain.pub").path, encoding: .utf8))".write(to: at("ssh/known"), atomically: true, encoding: .utf8)
        XCTAssertTrue(say(ssh.server.key).contains("another identity"), say(ssh.server.key))
    }
    func testListShowsWhatTheMacShows() throws {
        put("Documents/Größe & Co ‘x’ $HOME.txt", "12345"); try FileManager.default.createSymbolicLink(at: at("Documents/link"), withDestinationURL: at("Documents/Letters")); try FileManager.default.createSymbolicLink(at: at("Documents/broken"), withDestinationURL: at("nope"))
        let a = Files.arrange(try Files.list(far("Documents")), by: Sorting(), showHidden: true, filter: ""), b = Files.arrange(try Files.list(at("Documents")), by: Sorting(), showHidden: true, filter: "")
        XCTAssertEqual(a.map { "\($0.name.precomposedStringWithCanonicalMapping) \($0.isFolder) \($0.isLink) \($0.isHidden)" }, b.map { "\($0.name.precomposedStringWithCanonicalMapping) \($0.isFolder) \($0.isLink) \($0.isHidden)" })
        XCTAssertEqual(a.filter { !$0.isLink }.map(\.size), b.filter { !$0.isLink }.map(\.size)); XCTAssertEqual(a[0].modified!.timeIntervalSince1970, b[0].modified!.timeIntervalSince1970, accuracy: 1)
    }
    private func move(_ list: [URL], _ dir: URL, move: Bool = false, _ c: Operations.Clash = .cancel, job: TransferJob = TransferJob()) -> Operations.Outcome { Operations.transfer(list, to: dir, move: move, job: job) { _, _ in (c, false) } }

    func testCopyThereAndBack() throws {
        let data = Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }); try data.write(to: at("Documents/Letters/large.bin")); put("Documents/Letters/sub/empty.txt", "")
        for i in 0..<300 { put("Documents/Letters/many/ä\(i).txt", "number \(i)") }
        chmod(at("Documents/Letters/a.txt").path, 0o755); try FileManager.default.createSymbolicLink(atPath: at("Documents/Letters/link").path, withDestinationPath: "a.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: at("Documents/Letters/a.txt").path)
        for d in ["srv", "back", "srv2"] { try FileManager.default.createDirectory(at: at(d), withIntermediateDirectories: true) }
        func check(_ dir: String) throws {
            XCTAssertEqual(try Data(contentsOf: at(dir + "/large.bin")), data); XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at(dir + "/many").path).count, 300); XCTAssertEqual(try String(contentsOf: at(dir + "/many/ä7.txt"), encoding: .utf8), "number 7")
            let a = try FileManager.default.attributesOfItem(atPath: at(dir + "/a.txt").path); XCTAssertEqual(a[.posixPermissions] as? Int, 0o755); XCTAssertEqual((a[.modificationDate] as? Date)?.timeIntervalSince1970, 1_000_000_000)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: at(dir + "/link").path), "a.txt"); XCTAssertTrue(Operations.exists(at(dir + "/sub/empty.txt")))
        }
        let job = TransferJob(), up = move([at("Documents/Letters")], far("srv"), job: job); XCTAssertNil(up.error); try check("srv/Letters"); XCTAssertEqual(job.state.done, Sizes.of(at("Documents/Letters").path).bytes)
        let down = move([far("srv/Letters")], at("back")); XCTAssertNil(down.error); try check("back/Letters")
        let across = move([far("srv/Letters")], far("srv2")); XCTAssertNil(across.error); try check("srv2/Letters")
        XCTAssertEqual(Sizes.total(far("srv2/Letters")).bytes, Sizes.of(at("Documents/Letters").path).bytes)
        // Again into the same folder, and moves.
        XCTAssertEqual(move([far("srv/Letters/a.txt")], far("srv/Letters")).created.map(\.lastPathComponent), ["a - Copy.txt"])
        XCTAssertNil(move([far("srv/Letters/a.txt")], far("srv"), move: true).error); XCTAssertFalse(Operations.exists(at("srv/Letters/a.txt"))); XCTAssertTrue(Operations.exists(at("srv/a.txt")))
        XCTAssertNil(move([far("srv/a.txt")], at("back"), move: true).error); XCTAssertFalse(Operations.exists(at("srv/a.txt"))); XCTAssertEqual(try String(contentsOf: at("back/a.txt"), encoding: .utf8), "AAA")
        XCTAssertNotNil(move([far("srv")], far("srv/Letters")).error, "into itself")
        try Operations.remove(far("srv2/Letters")); XCTAssertFalse(Operations.exists(at("srv2/Letters")))
    }
    func testClashesOnTheServer() throws {
        put("srv/a.txt", "old"); put("a.txt", "new"); put("srv/dir/x", "keep")
        XCTAssertEqual(move([at("a.txt")], far("srv"), .skip).created, []); XCTAssertEqual(try String(contentsOf: at("srv/a.txt"), encoding: .utf8), "old")
        XCTAssertEqual(move([at("a.txt")], far("srv"), .keepBoth).created.map(\.lastPathComponent), ["a (2).txt"])
        XCTAssertNil(move([at("a.txt")], far("srv"), .replace).error); XCTAssertEqual(try String(contentsOf: at("srv/a.txt"), encoding: .utf8), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("srv").path).sorted(), ["a (2).txt", "a.txt", "dir"])
        XCTAssertThrowsError(try Operations.rename(far("srv/a.txt"), to: "dir")); XCTAssertThrowsError(try Remote.move(far("srv/a.txt"), to: far("srv/a (2).txt")))
        XCTAssertEqual(try Operations.rename(far("srv/a.txt"), to: "b.txt").lastPathComponent, "b.txt"); XCTAssertEqual(try String(contentsOf: at("srv/b.txt"), encoding: .utf8), "new")
        XCTAssertNil(Operations.rename([(far("srv/b.txt"), "a (2).txt"), (far("srv/a (2).txt"), "b.txt")]).error)
    }
    func testCancelAndRefusalLeaveNothing() throws {
        try Data(count: 80_000_000).write(to: at("big")); put("srv/x", ""); put("locked/y", ""); chmod(at("locked").path, 0o500); defer { chmod(at("locked").path, 0o700) }
        let j = TransferJob(); var n = 0; j.onProgress = { [unowned j] in n += 1; if n == 5 { j.cancel() } }
        XCTAssertEqual(move([at("big")], far("srv"), job: j).created, []); XCTAssertFalse(Operations.exists(at("srv/big"))); XCTAssertLessThan(j.state.done, 79_000_000)
        XCTAssertTrue(move([at("big")], far("locked")).error?.localizedDescription.contains("does not allow") == true)
    }
    func testUmlautsArriveAsOneLetter() throws {
        // The Mac takes both ways of writing for the same, Linux does not: so what counts is what is sent and stored.
        let one = Array("Größe.txt".utf8), two = Array("Gro\u{308}ße.txt".utf8); put("in/Gro\u{308}ße.txt", "x"); try FileManager.default.createDirectory(at: at("srv/U\u{308}"), withIntermediateDirectories: true)
        func names(_ d: String) -> [[UInt8]] { let p = opendir(at(d).path); defer { closedir(p) }; var out: [[UInt8]] = []; while let e = readdir(p) { let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: UInt8.self, capacity: 1024) { Array(UnsafeBufferPointer(start: $0, count: strlen(UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)))) } }; if n[0] != 46 { out.append(n) } }; return out }
        XCTAssertNil(move([at("in/Größe.txt")], far("srv")).error); XCTAssertTrue(names("srv").contains(one), "\(names("srv"))")
        XCTAssertEqual(rename(at("srv/Größe.txt").path, at("srv/tmp").path), 0); let raw = Array(at("srv").path.utf8) + [47] + two + [0]; raw.withUnsafeBufferPointer { p in p.withMemoryRebound(to: CChar.self) { _ = rename(at("srv/tmp").path, $0.baseAddress!) } }
        guard names("srv").contains(two) else { throw XCTSkip("this disk changes names") }
        let i = try XCTUnwrap(Remote.list(far("srv")).first { $0.name == "Größe.txt" }); XCTAssertEqual(Array(Remote.split(i.url)!.path.utf8.suffix(two.count)), two, "keeps the way the server writes it"); XCTAssertEqual(try Remote.item(i.url)?.size, 1)
    }
    func testMoveKeepsWhatCameMeanwhile() throws {
        for (src, dst, dir) in [(at("logs"), far("srv"), "logs"), (far("logs2"), at("back"), "logs2")] {
            for i in 0..<20 { put("\(dir)/\(i).log", "log \(i)") }; put("srv/x"); put("back/x")
            let j = TransferJob(); var done = false; let lock = NSLock(); j.onProgress = { lock.lock(); if !done { done = true; self.put("\(dir)/late.log", "late") }; lock.unlock() }
            // Whether the late one was still copied or not: it must be on one side.
            _ = move([src], dst, move: true, job: j); let there = Remote.isRemote(src) ? "back/logs2" : "srv/logs"
            XCTAssertTrue(Operations.exists(at("\(dir)/late.log")) || Operations.exists(at("\(there)/late.log"))); XCTAssertEqual(text("\(there)/7.log"), "log 7"); XCTAssertFalse(Operations.exists(at("\(dir)/7.log")))
        }
        // Someone else made the folder first: it is not ours to remove.
        put("srv/logs/theirs", "keep"); put("logs/new"); XCTAssertThrowsError(try Remote.copy(at("logs"), to: far("srv/logs"), job: TransferJob())); XCTAssertEqual(text("srv/logs/theirs"), "keep")
    }
    func testNewVersionAfterABreak() throws {
        let old = Data(repeating: 1, count: 100_000_000), new = Data(repeating: 2, count: 100_000_000); try old.write(to: at("big")); try FileManager.default.createDirectory(at: at("back"), withIntermediateDirectories: true)
        let j = TransferJob(); var cut = false; j.onProgress = { if !cut, j.state.done > 20_000_000 { cut = true; try! new.write(to: self.at("big")); utimes(self.at("big").path, [timeval(tv_sec: 1_500_000_000, tv_usec: 0), timeval(tv_sec: 1_500_000_000, tv_usec: 0)]); self.ssh.cut() } }
        XCTAssertNil(move([far("big")], at("back"), job: j).error); XCTAssertTrue(cut); XCTAssertEqual(try Data(contentsOf: at("back/big")), new); XCTAssertEqual(j.state.done, 100_000_000)
    }
    func testAStoppedServerIsGivenUp() throws {
        // Greets, and then takes nothing more.
        let tool = at("stopped.sh"); try "#!/bin/sh\nprintf '\\000\\000\\000\\005\\002\\000\\000\\000\\003'\nexec sleep 60\n".write(to: tool, atomically: true, encoding: .utf8); chmod(tool.path, 0o755)
        let s = try SFTP(tool: tool.path, arguments: [], environment: [:]); s.patience = 2; let t = Date(), w = SFTP.Writer(s, Data([1]))
        XCTAssertThrowsError(try w.write(Data(count: 4_000_000))) { XCTAssertTrue($0 is SFTP.Lost) }; XCTAssertLessThan(Date().timeIntervalSince(t), 10)
    }
    func testGoesOnAfterTheConnectionBreaks() throws {
        let data = Data((0..<120_000_000).map { UInt8(truncatingIfNeeded: $0 >> 7) }); try data.write(to: at("big")); try FileManager.default.createDirectory(at: at("srv"), withIntermediateDirectories: true)
        for (from, to, dir) in [(at("big"), "srv/big", far("srv")), (far("srv/big"), "back/big", at("back"))] {
            try FileManager.default.createDirectory(at: at("back"), withIntermediateDirectories: true)
            let j = TransferJob(); var cuts = 0; let lock = NSLock()
            j.onProgress = { lock.lock(); let go = cuts == 0 && j.state.done > 20_000_000; if go { cuts = 1 }; lock.unlock(); if go { self.ssh.cut() } }
            let out = move([from], dir, job: j); XCTAssertNil(out.error, out.error?.localizedDescription ?? ""); XCTAssertEqual(cuts, 1); XCTAssertEqual(try Data(contentsOf: at(to)), data); XCTAssertEqual(j.state.done, 120_000_000)
        }
        // And looking around connects again by itself.
        ssh.cut(); usleep(300_000); XCTAssertEqual(try Remote.list(far("srv")).map(\.name), ["big"])
    }
    func testAnswersThatMakeNoSense() throws {
        // A login script that talks, and a program that ends.
        for (script, word) in [("echo Welcome to this server; sleep 5", "login script"), ("exit 3", "ended")] {
            let tool = at("fake.sh"); try "#!/bin/sh\n\(script)\n".write(to: tool, atomically: true, encoding: .utf8); chmod(tool.path, 0o755)
            XCTAssertThrowsError(try SFTP(tool: tool.path, arguments: [], environment: [:])) { XCTAssertTrue($0.localizedDescription.contains(word), $0.localizedDescription) }
        }
        var a = SFTP.Answer(Data([104, 0, 0, 0, 1, 0, 0, 0, 9])); XCTAssertThrowsError(try a.blob()); var e = SFTP.Answer(Data()); XCTAssertThrowsError(try e.int())
    }
    func testManySmallFilesAreFast() throws {
        for i in 0..<1000 { put("small/f\(i).txt", "x\(i)") }
        try FileManager.default.createDirectory(at: at("srv"), withIntermediateDirectories: true); _ = try Remote.list(far("srv"))
        var t = Date(); XCTAssertNil(move([at("small")], far("srv")).error); print("REAL sftp 1000 small files up", Date().timeIntervalSince(t))
        t = Date(); XCTAssertEqual(try Remote.list(far("srv/small")).count, 1000); print("REAL sftp list of 1000", Date().timeIntervalSince(t))
        t = Date(); try Operations.remove(far("srv/small")); print("REAL sftp 1000 deleted", Date().timeIntervalSince(t))
        try Data(count: 400_000_000).write(to: at("big")); t = Date(); XCTAssertNil(move([at("big")], far("srv")).error); print("REAL sftp 400 MB up", Date().timeIntervalSince(t))
        t = Date(); XCTAssertNil(move([far("srv/big")], at("small")).error); print("REAL sftp 400 MB down", Date().timeIntervalSince(t))
        t = Date(); try TestServer.run("/usr/bin/scp", ["-q", "-P", String(ssh.port)] + ssh.options("plain") + [at("big").path, "\(NSUserName())@127.0.0.1:\(at("srv/scp").path)"]); print("REAL scp 400 MB up", Date().timeIntervalSince(t))
    }

    // MARK: In the window
    func testWindow() throws {
        vc.defaults.removeObject(forKey: "servers"); vc.askAddress = { [unowned self] _ in "sftp://\(self.ssh.server.key)\(self.at("Documents").path)" }
        vc.connectToServer(nil); wait("connect") { self.vc.isRemote && self.vc.items.count == 6 }; XCTAssertEqual(asked, [])
        XCTAssertEqual(vc.folder.path, far("Documents").path); XCTAssertEqual(vc.pathBar.crumbs.last?.title, "Documents"); XCTAssertEqual(vc.defaults.stringArray(forKey: "servers")?.count, 1)
        wait("tree") { (self.vc.tree.outline.item(atRow: self.vc.tree.outline.selectedRow) as? TreeNode)?.url.path == self.far("Documents").path }; picture("sftp"); vc.open(Remote.url(ssh.server)); wait { self.vc.items.contains { $0.name == "Users" } }; settle(1); picture("sftp-top"); vc.open(far("Documents")); wait { self.vc.items.count == 6 }
        // Copy here, paste on the Mac, and the other way.
        select("notes.txt"); vc.copy(nil); XCTAssertTrue(NSPasteboard.general.string(forType: .string)?.hasPrefix("sftp://") == true); openFolder("Downloads"); vc.paste(nil); wait("paste") { self.vc.items.contains { $0.name == "notes.txt" } }
        select("a.txt"); vc.copy(nil); vc.open(far("Documents")); wait { self.vc.items.count == 6 }; vc.paste(nil); wait("paste there") { self.vc.items.contains { $0.name == "a.txt" } }; XCTAssertEqual(try String(contentsOf: at("Documents/a.txt"), encoding: .utf8), "BBB")
        // Dragged in and out.
        vc.transfer([at("Downloads")], to: vc.folder, move: false); wait("folder") { self.vc.items.contains { $0.name == "Downloads" } }
        let writer = try XCTUnwrap(vc.tableView(vc.table, pasteboardWriterForRow: 0)), p = NSPasteboard(name: .init("explorer-test-far")); p.clearContents(); p.writeObjects([writer]); XCTAssertEqual(DragTypes.files(p), [vc.items[0].url]); XCTAssertTrue(DragTypes.files(p).allSatisfy(Remote.isRemote))
        // New folder, rename, undo, delete.
        vc.newFolder(nil); wait("rename field") { self.vc.renaming != nil }; vc.renaming!.field.stringValue = "Neu ä"; window.makeFirstResponder(vc.table); wait("renamed") { self.vc.items.contains { $0.name == "Neu ä" } && !self.vc.busy }
        vc.undo(nil); wait("undone") { self.vc.items.contains { $0.name == "New folder" } && !self.vc.busy }
        select("New folder", "Downloads"); answers = [0]; vc.deleteItems(nil); wait("deleted") { !self.vc.busy && !self.vc.items.contains { $0.name == "New folder" || $0.name == "Downloads" } }; XCTAssertTrue(asked.last?.contains("cannot be undone") == true, "\(asked)"); asked = []
        // Search below the folder.
        vc.filter.stringValue = "a.txt"; vc.filterChanged(nil); wait("search") { !self.vc.searching && self.vc.items.count == 2 }; vc.clearSearch(); vc.arrange()
        // Up to the top of the server, then to This Mac.
        vc.open(Remote.url(ssh.server)); wait { self.vc.items.contains { $0.name == "Users" } }; vc.goUp(nil); XCTAssertTrue(vc.isComputer); vc.goBack(nil); wait { self.vc.isRemote }
        vc.typed("sftp://\(ssh.server.key)\(at("Documents/Letters").path)"); wait("typed") { self.vc.folder.path == self.far("Documents/Letters").path && self.vc.items.count == 1 }
        XCTAssertFalse(vc.validateMenuItem(NSMenuItem(title: "", action: #selector(ExplorerViewController.zipItems(_:)), keyEquivalent: "")))
        vc.eject(Remote.url(ssh.server)); wait("disconnected") { !self.vc.isRemote }; XCTAssertTrue(Remote.servers.isEmpty); XCTAssertEqual(asked, [])
    }
    func testEditOnTheServer() throws {
        vc.open(far("Documents")); wait { self.vc.items.count == 6 }
        put("Documents/config.ini", "a=1\r\nb=2\r\n"); vc.refresh(nil); wait { self.vc.items.count == 7 }; chmod(at("Documents/config.ini").path, 0o640)
        select("config.ini"); vc.editFile(nil); wait("editor") { FileWindow.all.count == 1 && FileWindow.all[0].isEditing }
        let w = FileWindow.all[0]; w.text.insertText("c=ü\n", replacementRange: NSRange(location: 8, length: 0)); XCTAssertTrue(w.isChanged); XCTAssertTrue(w.store())
        wait("sent") { (try? String(contentsOf: self.at("Documents/config.ini"), encoding: .utf8)) == "a=1\r\nb=2\r\nc=ü\r\n" }; wait { !Transfers.shared.isActive }
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: at("Documents/config.ini").path))[.posixPermissions] as? Int, 0o640); XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("Documents").path).filter { $0.contains("config") }, ["config.ini"])
        // Changed on the server meanwhile: asks before it replaces.
        put("Documents/config.ini", "someone else was here"); var clash = 0; let ask = Checkout.shared.ask; Checkout.shared.ask = { _ in clash += 1; return false }; defer { Checkout.shared.ask = ask }
        w.text.insertText("d", replacementRange: NSRange(location: 0, length: 0)); XCTAssertTrue(w.store()); wait("clash") { clash == 1 }; settle(1.5); XCTAssertEqual(clash, 1); XCTAssertEqual(try String(contentsOf: at("Documents/config.ini"), encoding: .utf8), "someone else was here")
        // It is still unsent, so quitting asks, and saving once more offers it again.
        let leave = Checkout.shared.leave; var left: [String] = []; Checkout.shared.leave = { left = $0; return false }; defer { Checkout.shared.leave = leave }
        XCTAssertFalse(Checkout.shared.mayQuit()); XCTAssertEqual(left, ["config.ini"])
        Checkout.shared.ask = { _ in true }; w.saveFile(nil); wait("sent at last") { self.text("Documents/config.ini")?.hasPrefix("da=1") == true }; wait { !Transfers.shared.isActive && Checkout.shared.unsent.isEmpty }; XCTAssertTrue(Checkout.shared.mayQuit())
        w.window.close(); wait { FileWindow.all.isEmpty }
        // Changed there after it was closed here: the new version comes.
        put("Documents/config.ini", "a colleague's longer version"); vc.refresh(nil); wait { self.vc.items.first { $0.name == "config.ini" }?.size == 28 }; select("config.ini"); vc.viewFile(nil); wait { !FileWindow.all.isEmpty }; XCTAssertEqual(FileWindow.all.first?.text.string, "a colleague's longer version"); FileWindow.all.first?.window.close(); wait { FileWindow.all.isEmpty }
    }
    func testZipOnTheServer() throws {
        put("Documents/pack/Letters/a.txt", "inside"); XCTAssertNil(Operations.zip([at("Documents/pack")], in: at("Documents")).error)
        vc.open(far("Documents")); wait { self.vc.items.contains { $0.name == "pack.zip" } }; select("pack.zip"); vc.openSelection(nil); wait { self.vc.items.map(\.name) == ["pack"] }
        XCTAssertTrue(vc.isZip); XCTAssertEqual(vc.tabTitle, Remote.text(far("Documents/pack.zip"))); XCTAssertFalse(vc.canExtract)
        vc.openRow(0); wait { self.vc.items.map(\.name) == ["Letters"] }
        // From a zip straight to the server.
        XCTAssertNil(Operations.transfer([vc.items[0].url], to: far("Downloads"), move: false, clash: { _, _ in (.cancel, false) }).error); XCTAssertEqual(text("Downloads/Letters/a.txt"), "inside")
        vc.goUp(nil); vc.goUp(nil); wait { self.vc.selection.first?.name == "pack.zip" }; XCTAssertEqual(vc.folder.path, far("Documents").path)
    }
    func testPreviewComesFromTheServer() throws {
        vc.open(far("Documents")); wait { self.vc.items.count == 6 }; vc.togglePreview(nil); select("notes.txt")
        wait("preview") { (self.vc.preview.previewItem as? NSURL)?.lastPathComponent == "notes.txt" }; vc.togglePreview(nil)
    }
    func testImagesOfTheSkyOnTheServer() throws {
        try FileManager.default.createDirectory(at: at("Astro"), withIntermediateDirectories: true)
        for n in ["ext.fits", "rice16.fits.fz", "lz4.xisf"] { try FileManager.default.copyItem(at: fixture(n), to: at("Astro/" + n)) }
        vc.open(far("Astro")); wait { self.vc.items.count == 3 }
        wait("headers") { self.vc.items.map { self.vc.text(of: $0, in: "fits:OBJECT") } == ["NGC 7000", "M 31", "M 31"] }; XCTAssertEqual(vc.items.map { vc.text(of: $0, in: "fits:SIZE") }, ["120 × 90", "120 × 90", "120 × 90"])
        vc.togglePreview(nil); select("lz4.xisf"); wait("preview") { self.vc.astroView.picture?.width == 120 }; vc.togglePreview(nil)
    }
    func testNoSecondQuestionAfterGivingUp() {
        replies = [nil, nil, nil, nil]
        // The window becomes active again when the question closes.
        let ask = Connection.ask, w = window!; Connection.ask = { a, b, c in let r = ask(a, b, c); DispatchQueue.main.sync { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w) }; return r }
        vc.open(far("Documents")); wait { self.prompts.count == 1 }; settle(0.5)
        for _ in 0..<3 { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window); settle(0.5) }; XCTAssertEqual(prompts.count, 1); XCTAssertEqual(vc.items.count, 0)
        replies = []; vc.refresh(nil); wait { self.vc.items.count == 6 }
    }
    func testPasswordOfARealAccount() throws {
        guard let s = ProcessInfo.processInfo.environment["SSH_TEST"], let u = URLComponents(string: s), let pw = u.password else { throw XCTSkip("no account given") }
        Connection.options = ["-F", "/dev/null", "-o", "UserKnownHostsFile=\(at("ssh/known2").path)", "-o", "IdentityAgent=none", "-o", "PubkeyAuthentication=no"]; replies = ["yes", "wrong", pw]
        let top = Remote.url(Server(key: "\(u.user!)@\(u.host!)")!, "/Users/Shared/Exchange"); let names = try Remote.list(top).map(\.name); XCTAssertTrue(names.contains("hello.txt")); XCTAssertEqual(prompts.count, 3, "\(prompts.map { $0.prefix(40) })")
        XCTAssertNoThrow(try Remote.copy(at("Documents/photo.jpg"), to: Files.child(top, "photo.jpg"), job: TransferJob())); XCTAssertThrowsError(try Remote.list(Remote.url(Server(key: "\(u.user!)@\(u.host!)")!, "/private/var/root"))) { print("REAL ssh password: refused", $0.localizedDescription) }
        print("REAL ssh password login works", names)
    }
}
