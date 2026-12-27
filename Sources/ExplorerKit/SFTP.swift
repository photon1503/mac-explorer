import Foundation

/// The file transfer protocol of SSH, version 3, spoken with the "sftp" part of a server.
/// The connection itself is made by the ssh of macOS, so keys, agents, known hosts and ~/.ssh/config work as in Terminal.
/// Many requests are under way at once, which is what makes it fast over a long line. Safe to use from any thread.
final class SFTP {
    /// The connection is gone; a new one may work.
    struct Lost: LocalizedError { let message: String; var errorDescription: String? { message } }
    /// The server said no.
    struct Refused: LocalizedError {
        let code: UInt32, message: String
        var errorDescription: String? {
            switch code {
            case 2: return "The file or folder does not exist on the server."
            case 3: return "The server does not allow this (permission denied)."
            case 8: return "The server does not support this."
            default: return "The server could not do this" + (message.isEmpty || message == "Failure" ? "." : ": \(message)")
            }
        }
        static let end: UInt32 = 1, missing: UInt32 = 2
    }
    struct Attributes {
        var size: UInt64?, uid: UInt32?, gid: UInt32?, mode: UInt32?, modified: UInt32?
        var isFolder: Bool { mode.map { $0 & 0o170000 == 0o040000 } ?? false }
        var isLink: Bool { mode.map { $0 & 0o170000 == 0o120000 } ?? false }
        var isFile: Bool { mode.map { $0 & 0o170000 == 0o100000 } ?? true }
    }

    /// Bytes of a request.
    struct Body {
        var bytes: [UInt8] = []
        mutating func put(_ n: UInt32) { for s in [24, 16, 8, 0] as [UInt32] { bytes.append(UInt8(truncatingIfNeeded: n >> s)) } }
        mutating func put(_ n: UInt64) { put(UInt32(truncatingIfNeeded: n >> 32)); put(UInt32(truncatingIfNeeded: n)) }
        mutating func put(_ s: String) { put(UInt32(s.utf8.count)); bytes.append(contentsOf: s.utf8) }
        mutating func put(_ d: Data) { put(UInt32(d.count)); bytes.append(contentsOf: d) }
        mutating func put(_ a: Attributes) {
            var flags: UInt32 = 0
            if a.size != nil { flags |= 1 }; if a.uid != nil, a.gid != nil { flags |= 2 }; if a.mode != nil { flags |= 4 }; if a.modified != nil { flags |= 8 }
            put(flags)
            if let s = a.size { put(s) }; if let u = a.uid, let g = a.gid { put(u); put(g) }
            if let m = a.mode { put(m & 0o7777) }; if let t = a.modified { put(t); put(t) }
        }
    }
    /// Reads an answer. Anything that does not fit is an error, never a crash.
    struct Answer {
        let kind: UInt8
        private let data: Data
        private var at: Int
        init(_ packet: Data) { data = packet; kind = packet.first ?? 0; at = packet.startIndex + (packet.isEmpty ? 0 : 5) }
        private mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, at <= data.endIndex, data.endIndex - at >= n else { throw Lost(message: "The server sent something that could not be understood.") }
            defer { at += n }
            return data[at..<at + n]
        }
        mutating func int() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func long() throws -> UInt64 { try UInt64(int()) << 32 | UInt64(int()) }
        mutating func blob() throws -> Data { try take(Int(int())) }
        mutating func text() throws -> String { try String(decoding: blob(), as: UTF8.self) }
        mutating func attributes() throws -> Attributes {
            let f = try int(); var a = Attributes()
            if f & 1 != 0 { a.size = try min(long(), 1 << 50) } // more than any disk has; sums must not overflow
            if f & 2 != 0 { a.uid = try int(); a.gid = try int() }
            if f & 4 != 0 { a.mode = try int() }
            if f & 8 != 0 { _ = try int(); a.modified = try int() }
            if f & 0x8000_0000 != 0 { for _ in 0..<min(try int(), 1000) { _ = try blob(); _ = try blob() } }
            return a
        }
    }
    /// An answer that is still under way.
    final class Pending {
        fileprivate let ready = DispatchSemaphore(value: 0), owner: SFTP
        fileprivate var result: Result<Data, Error>?
        fileprivate init(_ owner: SFTP) { self.owner = owner }
        /// A server that says nothing for a minute, on a line that is alive, will not answer any more.
        func wait() throws -> Answer {
            if ready.wait(timeout: .now() + owner.patience) == .timedOut { owner.fail("The server does not answer any more."); ready.wait() }
            ready.signal()
            return Answer(try result!.get())
        }
        /// For requests that are answered with a yes or no.
        func done() throws {
            var a = try wait()
            guard a.kind == 101 else { throw Lost(message: "The server sent something that could not be understood.") }
            let code = try a.int()
            if code != 0 { throw Refused(code: code, message: (try? a.text()) ?? "") }
        }
        func expect(_ kind: UInt8) throws -> Answer {
            var a = try wait()
            if a.kind == kind { return a }
            guard a.kind == 101 else { throw Lost(message: "The server sent something that could not be understood.") }
            throw Refused(code: try a.int(), message: (try? a.text()) ?? "")
        }
    }

    var patience: TimeInterval = 60
    private(set) var extensions: Set<String> = []
    /// The most that one request may carry. More is allowed by newer servers, which say so.
    private(set) var readSize = 32_768, writeSize = 32_768
    private let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock(), writing = NSLock()
    private var waiting: [UInt32: Pending] = [:], next: UInt32 = 1, lost: Lost?, said = ""
    private let greeted = DispatchSemaphore(value: 0), quiet = DispatchSemaphore(value: 0)
    var isAlive: Bool { lock.lock(); defer { lock.unlock() }; return lost == nil }

    /// Starts `tool` and greets the server. Returns once it has answered.
    /// `asking` tells that a person is just being asked something, which may take any time.
    init(tool: String, arguments: [String], environment: [String: String], asking: () -> Bool = { false }) throws {
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments; process.environment = environment
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        // A server that hangs up must not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // Writing never waits for good: see send.
        let to = input.fileHandleForWriting.fileDescriptor; _ = fcntl(to, F_SETFL, fcntl(to, F_GETFL) | O_NONBLOCK)
        try process.run()
        try? input.fileHandleForReading.close(); try? output.fileHandleForWriting.close(); try? errors.fileHandleForWriting.close()
        Thread.detachNewThread { [self] in listen() }
        Thread.detachNewThread { [self] in hear() }
        do {
            try send(raw: [0, 0, 0, 5, 1, 0, 0, 0, 3])
            var silent = 0; while greeted.wait(timeout: .now() + 1) == .timedOut { silent = asking() ? 0 : silent + 1; if silent > 90 { fail("The server does not answer.") } }
            if let l = why { throw l }
            if extensions.contains("limits@openssh.com") {
                var b = Body(); b.put("limits@openssh.com"); var a = try request(200, b).expect(201)
                _ = try a.long(); let r = try a.long(), w = try a.long()
                if r > 0 { readSize = Int(min(r, 255 * 1024)) }; if w > 0 { writeSize = Int(min(w, 255 * 1024)) }
            }
        } catch { close(); throw why ?? error }
    }
    private var why: Lost? { lock.lock(); defer { lock.unlock() }; return lost }
    func close() { fail("The connection was closed."); if process.isRunning { process.terminate() } }
    /// Everything that waits gets this answer.
    fileprivate func fail(_ message: String) {
        lock.lock()
        if lost == nil { lost = Lost(message: message) }
        let all = waiting; waiting = [:]; let l = lost!
        lock.unlock()
        for p in all.values { p.result = .failure(l); p.ready.signal() }
        greeted.signal()
        if process.isRunning { process.terminate() }
    }

    // MARK: Sending
    private func send(raw: [UInt8]) throws {
        writing.lock(); defer { writing.unlock() }
        let fd = input.fileHandleForWriting.fileDescriptor
        try raw.withUnsafeBytes { p in
            var at = 0, since = Date()
            while at < p.count {
                let n = write(fd, p.baseAddress! + at, p.count - at)
                if n > 0 { at += n; since = Date() } else if errno == EAGAIN {
                    // The line is full. A server that takes nothing for a minute has stopped.
                    if let l = why { throw l }
                    if Date().timeIntervalSince(since) > patience { fail("The server does not answer any more."); throw why! }
                    var w = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0); _ = poll(&w, 1, 500)
                } else if errno != EINTR {
                    // What ssh said about it comes a moment later.
                    _ = quiet.wait(timeout: .now() + 2); quiet.signal(); fail(reason); throw why!
                }
            }
        }
    }
    @discardableResult func request(_ kind: UInt8, _ body: Body) throws -> Pending {
        let p = Pending(self)
        lock.lock()
        if let l = lost { lock.unlock(); throw l }
        let id = next; next &+= 1; waiting[id] = p
        lock.unlock()
        var head = Body(); head.bytes.reserveCapacity(body.bytes.count + 9)
        head.put(UInt32(body.bytes.count + 5)); head.bytes.append(kind); head.put(id); head.bytes.append(contentsOf: body.bytes)
        try send(raw: head.bytes)
        return p
    }

    // MARK: Listening
    private func listen() {
        let fd = output.fileHandleForReading.fileDescriptor
        func read(_ n: Int) -> Data? {
            var d = Data(count: n)
            let ok: Bool = d.withUnsafeMutableBytes { p in
                var at = 0
                while at < n { let r = Darwin.read(fd, p.baseAddress! + at, n - at); if r > 0 { at += r } else if r == 0 || errno != EINTR { return false } }
                return true
            }
            return ok ? d : nil
        }
        while let h = read(4) {
            let n = Int(h.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            // A login script that prints something breaks the protocol; its text would look like a huge number.
            guard n >= 5, n <= 1 << 24 else { fail("The server answered with something else than files. A login script there may print text."); break }
            guard let packet = read(n) else { break }
            if packet[0] == 2 {
                var a = Answer(packet) // skips the kind and the version
                while let name = try? a.text(), (try? a.blob()) != nil { extensions.insert(name) }
                greeted.signal(); continue
            }
            let id = packet[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            lock.lock(); let p = waiting.removeValue(forKey: id); lock.unlock()
            p?.result = .success(packet); p?.ready.signal()
        }
        _ = quiet.wait(timeout: .now() + 2); quiet.signal()
        fail(reason)
        try? output.fileHandleForReading.close(); process.waitUntilExit()
    }
    private func hear() {
        while true {
            let d = errors.fileHandleForReading.availableData
            if d.isEmpty { break }
            lock.lock(); said = String((said + String(decoding: d, as: UTF8.self)).suffix(4000)); lock.unlock()
        }
        quiet.signal()
    }
    /// What ssh said, in words that help.
    private var reason: String {
        lock.lock(); let s = said; lock.unlock()
        if s.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return "The server shows another identity than last time. That happens after it was set up anew, but also when someone stands between you and the server. If you know the reason, remove the old identity in Terminal with ssh-keygen -R and the name of the server, then connect again."
        }
        if s.contains("Permission denied") { return "The name, the password or the key was not accepted." }
        if s.contains("Could not resolve hostname") { return "There is no server of that name." }
        if s.contains("Connection refused") { return "The computer answers, but does not offer SSH there. On a Mac, turn on Remote Login; elsewhere, check the port." }
        if s.contains("timed out") || s.contains("No route to host") || s.contains("Network is unreachable") { return "The server does not answer. Check its name and the network." }
        if s.contains("subsystem request failed") { return "The server allows SSH, but no file transfer (SFTP)." }
        if s.contains("Host key verification failed") { return "The identity of the server was not confirmed." }
        let last = s.split(whereSeparator: \.isNewline).map(String.init).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return "The connection to the server ended." + (last.map { "\n\n" + $0 } ?? "")
    }

    // MARK: Files and folders
    private func path(_ kind: UInt8, _ p: String, _ a: Attributes? = nil) throws -> Pending { var b = Body(); b.put(p); if let a = a { b.put(a) }; return try request(kind, b) }
    func ask(attributes p: String, followLinks: Bool = false) throws -> Pending { try path(followLinks ? 17 : 7, p) }
    func attributes(_ p: String, followLinks: Bool = false) throws -> Attributes { var a = try ask(attributes: p, followLinks: followLinks).expect(105); return try a.attributes() }
    func set(_ a: Attributes, _ p: String) throws { try path(9, p, a).done() }
    func makeFolder(_ p: String, mode: UInt32? = nil) throws { try path(14, p, Attributes(mode: mode)).done() }
    func ask(remove p: String, folder: Bool) throws -> Pending { try path(folder ? 15 : 13, p) }
    func remove(_ p: String, folder: Bool) throws { try ask(remove: p, folder: folder).done() }
    private func name(_ kind: UInt8, _ p: String) throws -> String {
        var a = try path(kind, p).expect(104); _ = try a.int(); return try a.text()
    }
    func realPath(_ p: String) throws -> String { try name(16, p) }
    func readLink(_ p: String) throws -> String { try name(19, p) }
    /// OpenSSH takes the target first, against the standard; everyone else follows it.
    func link(_ at: String, to target: String) throws { var b = Body(); b.put(target); b.put(at); try request(20, b).done() }
    /// Fails when `to` exists, unless `over`, which replaces it in one step.
    func rename(_ from: String, to: String, over: Bool = false) throws {
        var b = Body()
        if over { b.put("posix-rename@openssh.com") }
        b.put(from); b.put(to); try request(over ? 200 : 18, b).done()
    }
    /// Lets the server copy between two of its open files.
    func copy(_ from: Data, _ to: Data, at: UInt64, count: UInt64) throws {
        var b = Body(); b.put("copy-data"); b.put(from); b.put(at); b.put(count); b.put(to); b.put(at); try request(200, b).done()
    }
    var canCopy: Bool { extensions.contains("copy-data") }
    var canReplace: Bool { extensions.contains("posix-rename@openssh.com") }
    /// Free and total bytes of the disk, where the server tells.
    func space(_ p: String) throws -> (free: UInt64, all: UInt64)? {
        guard extensions.contains("statvfs@openssh.com") else { return nil }
        var b = Body(); b.put("statvfs@openssh.com"); b.put(p); var a = try request(200, b).expect(201)
        _ = try a.long(); let unit = try a.long(), blocks = try a.long(); _ = try a.long(); let free = try a.long()
        return (unit.multipliedReportingOverflow(by: free).partialValue, unit.multipliedReportingOverflow(by: blocks).partialValue)
    }

    func list(_ p: String) throws -> [(name: String, attributes: Attributes)] {
        var o = try path(11, p).expect(102); let handle = try o.blob()
        defer { var b = Body(); b.put(handle); _ = try? request(4, b) }
        var out: [(String, Attributes)] = [], under: [Pending] = [], more = true
        var b = Body(); b.put(handle)
        while more || !under.isEmpty {
            // Asked ahead: each question would else cost the whole way there and back.
            while more, under.count < 4 { under.append(try request(12, b)) }
            do {
                var a = try under.removeFirst().expect(104)
                for _ in 0..<(try a.int()) {
                    let n = try a.text(); _ = try a.blob(); let x = try a.attributes()
                    if n != ".", n != "..", !n.utf8.contains(47), !n.utf8.contains(0) { out.append((n, x)) }
                }
            } catch let e as Refused where e.code == Refused.end { more = false }
        }
        return out
    }

    // MARK: Contents
    struct Opening: OptionSet { let rawValue: UInt32; static let read = Opening(rawValue: 1), write = Opening(rawValue: 2), create = Opening(rawValue: 8), empty = Opening(rawValue: 16), new = Opening(rawValue: 32) }
    func open(_ p: String, _ how: Opening, mode: UInt32? = nil) throws -> Data {
        var b = Body(); b.put(p); b.put(how.rawValue); b.put(Attributes(mode: mode)); var a = try request(3, b).expect(102); return try a.blob()
    }
    func close(_ handle: Data) throws { var b = Body(); b.put(handle); try request(4, b).done() }

    /// Closes without waiting for the answer.
    func drop(_ handle: Data) { var b = Body(); b.put(handle); _ = try? request(4, b) }
    /// Date and permissions of an open file; a server that refuses is no reason to fail.
    func set(_ handle: Data, _ a: Attributes) throws { var b = Body(); b.put(handle); b.put(a); do { try request(10, b).done() } catch is Refused {} }

    /// The contents in order, asked for well ahead.
    final class Reader {
        private let s: SFTP, handle: Data, size: UInt64
        private var asked: UInt64, under: [(at: UInt64, count: Int, answer: Pending)] = [], ended = false
        init(_ s: SFTP, _ handle: Data, from: UInt64 = 0, size: UInt64) { self.s = s; self.handle = handle; asked = from; self.size = size }
        private func ask(_ at: UInt64, _ n: Int) throws -> Pending { var b = Body(); b.put(handle); b.put(at); b.put(UInt32(n)); return try s.request(5, b) }
        /// nil at the end.
        func next() throws -> Data? {
            // Up to the size that was told, then one at a time: a file can have grown, or tell no size, as in /proc.
            while !ended, under.isEmpty || (asked < size && under.count * s.readSize < 8 << 20) { under.append((asked, s.readSize, try ask(asked, s.readSize))); asked += UInt64(s.readSize) }
            guard !under.isEmpty else { return nil }
            let u = under.removeFirst()
            do {
                var a = try u.answer.expect(103), d = Data(try a.blob())
                guard !d.isEmpty, d.count <= u.count else { throw Lost(message: "The server sent something that could not be understood.") }
                // A server may give less than was asked for.
                while d.count < u.count {
                    do { var m = try ask(u.at + UInt64(d.count), u.count - d.count).expect(103); let x = try m.blob(); if x.isEmpty { break }; d.append(x) }
                    catch let e as Refused where e.code == Refused.end { ended = true; break }
                }
                return d
            } catch let e as Refused where e.code == Refused.end { ended = true; under = []; return nil }
        }
    }
    /// Writes without waiting for each answer. `done` counts what the server has confirmed.
    final class Writer {
        private let s: SFTP, handle: Data
        private var at: UInt64, under: [(count: Int, answer: Pending)] = [], flying = 0
        private(set) var done: UInt64
        init(_ s: SFTP, _ handle: Data, from: UInt64 = 0) { self.s = s; self.handle = handle; at = from; done = from }
        func write(_ d: Data) throws {
            var i = d.startIndex
            while i < d.endIndex {
                let j = min(d.endIndex, i + s.writeSize)
                var b = Body(); b.bytes.reserveCapacity(j - i + handle.count + 16); b.put(handle); b.put(at); b.put(d[i..<j])
                under.append((j - i, try s.request(6, b))); at += UInt64(j - i); flying += j - i; i = j
                while flying > 8 << 20 { try settle() }
            }
        }
        private func settle() throws { let u = under.removeFirst(); try u.answer.done(); flying -= u.count; done += UInt64(u.count) }
        func finish() throws { while !under.isEmpty { try settle() } }
    }
}
