import AppKit
import Security
import UniformTypeIdentifiers

/// A server that is reached through SSH.
struct Server: Hashable {
    var user: String?, host: String, port: Int?
    var key: String { (user.map { $0 + "@" } ?? "") + (host.contains(":") ? "[\(host)]" : host) + (port.map { ":\($0)" } ?? "") }

    init?(key: String) {
        var s = Substring(key)
        if let at = s.lastIndex(of: "@") { user = String(s[..<at]); s = s[s.index(after: at)...] }
        if s.hasPrefix("["), let end = s.firstIndex(of: "]") {
            host = String(s[s.index(after: s.startIndex)..<end]); s = s[s.index(after: end)...]
            if s.hasPrefix(":") { port = Int(s.dropFirst()) }
        } else if let c = s.lastIndex(of: ":") { host = String(s[..<c]); port = Int(s[s.index(after: c)...]); if port == nil { return nil } } else { host = String(s) }
        // A name that begins with a dash would be an option for ssh.
        guard !host.isEmpty, !host.hasPrefix("-"), user != "", user?.hasPrefix("-") != true, port.map({ (1...65535).contains($0) }) ?? true, !key.utf8.contains(47) else { return nil }
        // Some settings of ssh hand the name to a shell.
        guard !host.contains(where: { "\\".contains($0) || Server.odd.contains($0) }), user?.contains(where: Server.odd.contains) != true else { return nil }
        guard !key.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 }) else { return nil }
    }
    /// From sftp://user@host:port/folder. ssh:// and scp:// mean the same server.
    init?(_ url: URL) {
        guard Server.schemes.contains(url.scheme ?? ""), let h = url.host else { return nil }
        self.init(key: (url.user.map { ($0.removingPercentEncoding ?? $0) + "@" } ?? "") + (h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h) + (url.port.map { ":\($0)" } ?? ""))
    }
    private static let odd = Set("'\"`$;|&<>(){}!*?#~")
    static let schemes = ["sftp", "ssh", "scp"]
}

/// Files on servers. To the rest of the app they are at a location like "/sftp:me@server/home/me/file", which no Mac file can have.
/// Everything here may take as long as the network does, so it belongs on a background thread.
enum Remote {
    static let mark = "/sftp:"
    static let changed = Notification.Name("explorer.remote")
    static func isRemote(_ url: URL) -> Bool { url.path.hasPrefix(mark) }

    static func split(_ url: URL) -> (server: Server, path: String)? {
        guard isRemote(url) else { return nil }
        let s = url.path.dropFirst(mark.count), end = s.utf8.firstIndex(of: 47) ?? s.endIndex
        return Server(key: String(s[..<end])).map { ($0, end == s.endIndex ? "/" : exact($0, String(s[end...]))) }
    }

    // MARK: Names, letter by letter
    // A URL of macOS writes "ä" as "a" with two dots, but to most servers that is another name. So names go out with "ä" as one letter,
    // as Linux and Windows write it, except those that a server is known to write otherwise.
    private static var odd: [Server: [String: String]] = [:]
    private static func bytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    private static func exact(_ s: Server, _ path: String) -> String {
        if path.utf8.allSatisfy({ $0 < 128 }) { return path }
        let p = path.precomposedStringWithCanonicalMapping
        lock.lock(); let known = odd[s]; lock.unlock()
        guard let k = known else { return p }
        var key = "", out = ""
        for n in p.utf8.split(separator: 47) { key += "/" + String(decoding: n, as: UTF8.self); out += "/" + (k[key] ?? String(decoding: n, as: UTF8.self)) }
        return out
    }
    private static func note(_ s: Server, _ path: String) {
        guard !bytes(path, path.precomposedStringWithCanonicalMapping) else { return }
        var key = ""
        for n in path.utf8.split(separator: 47) {
            let name = String(decoding: n, as: UTF8.self), one = name.precomposedStringWithCanonicalMapping; key += "/" + one
            if !bytes(name, one) { lock.lock(); odd[s, default: [:]][key] = name; lock.unlock() }
        }
    }
    /// What is in a folder, with names that lead back to the same files.
    static func entries(_ s: SFTP, _ server: Server, _ path: String) throws -> [(name: String, attributes: SFTP.Attributes)] {
        let all = try s.list(path)
        if all.allSatisfy({ $0.name.utf8.allSatisfy { $0 < 128 } }) { return all }
        // Of two names that look the same only one can be reached, so the other one is not offered. Swift takes them for equal.
        var plain: Set<String> = [], seen: Set<String> = []
        for x in all where bytes(x.name, x.name.precomposedStringWithCanonicalMapping) { plain.insert(x.name) }
        return all.filter { x in
            if !bytes(x.name, x.name.precomposedStringWithCanonicalMapping) { if plain.contains(x.name) { return false }; note(server, join(path, x.name)) }
            return seen.insert(x.name).inserted
        }
    }
    static func url(_ s: Server, _ path: String = "/") -> URL { URL(fileURLWithPath: mark + s.key + (path == "/" ? "" : path), isDirectory: false) }
    /// As people write it: sftp://me@server/home/me
    static func text(_ url: URL) -> String {
        if let o = Zip.origin(url) { return text(o.origin) + url.path.dropFirst(o.local.path.count) }
        return isRemote(url) ? split(url).map { "sftp://" + $0.server.key + $0.path } ?? url.path : url.path
    }
    static func sameServer(_ a: URL, _ b: URL) -> Bool { if let x = split(a)?.server, let y = split(b)?.server { return x == y }; return false }

    // MARK: Connections
    private static let lock = NSLock()
    private static var all: [Server: Connection] = [:]
    static func connection(_ s: Server) -> Connection { lock.lock(); defer { lock.unlock() }; if let c = all[s] { return c }; let c = Connection(s); all[s] = c; return c }
    /// The servers to show, in order of their names.
    static var servers: [Server] { lock.lock(); defer { lock.unlock() }; return all.values.filter(\.wasOpen).map(\.server).sorted { $0.key < $1.key } }
    static func disconnect(_ s: Server) {
        lock.lock(); let c = all.removeValue(forKey: s); lock.unlock()
        c?.close(); DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: s.key) }
    }
    static func disconnectAll() { lock.lock(); let l = all.values; all = [:]; lock.unlock(); l.forEach { $0.close() } }

    /// The main thread must not wait for a network. Tests allow it.
    static var mainMayWait = false
    /// Runs `body` with a free session. What only looks is tried again with a new connection when the old one was gone.
    static func with<T>(_ url: URL, again: Bool = false, _ body: (SFTP, String) throws -> T) throws -> T {
        guard let (server, path) = split(url) else { throw OperationError("“\(url.path)” is not on a server.") }
        if Thread.isMainThread, !mainMayWait { assertionFailure("waiting for a server"); throw SFTP.Lost(message: "Not connected.") }
        // Within another use of the same server its session serves both, so that no two copies wait for each other.
        let mine = Thread.current.threadDictionary, name = "sftp " + server.key
        if let s = mine[name] as? SFTP { return try body(s, path) }
        return try connection(server).use(again: again) { s in mine[name] = s; defer { mine.removeObject(forKey: name) }; return try body(s, path) }
    }
    static func isOpen(_ url: URL) -> Bool { guard let s = split(url)?.server else { return false }; lock.lock(); defer { lock.unlock() }; return all[s]?.wasOpen == true }

    static func real(_ url: URL) throws -> String { try with(url, again: true) { let p = try $0.realPath($1); note(split(url)!.server, p); return p } }
    static func same(_ a: URL, _ b: URL) -> Bool {
        guard sameServer(a, b) else { return false }
        if a.path == b.path { return true }
        guard a.lastPathComponent == b.lastPathComponent, let x = try? real(Files.parent(a)), let y = try? real(Files.parent(b)) else { return false }
        return x == y
    }
    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        guard sameServer(url, folder) else { return false }
        if url.path == folder.path || url.path.hasPrefix(folder.path + "/") { return true }
        guard let x = try? real(url), let y = try? real(folder) else { return false }
        return x == y || x.hasPrefix(y + "/")
    }

    // MARK: Looking
    static func attributes(_ url: URL, followLinks: Bool = false) throws -> SFTP.Attributes? {
        do { return try with(url, again: true) { try $0.attributes($1, followLinks: followLinks) } }
        catch let e as SFTP.Refused where e.code == SFTP.Refused.missing { return nil }
    }
    static func list(_ dir: URL) throws -> [FileItem] {
        try with(dir, again: true) { s, path in
            let all = try entries(s, split(dir)!.server, path)
            // Where links lead, all asked at once.
            let links = try all.map { x in x.attributes.isLink ? try s.ask(attributes: join(path, x.name), followLinks: true) : nil }
            return try zip(all, links).map { x, l in
                var target: SFTP.Attributes?
                if let l = l { do { var a = try l.expect(105); target = try a.attributes() } catch is SFTP.Refused {} }
                return item(child(dir, x.name), x.attributes, target)
            }
        }
    }
    static func item(_ url: URL) throws -> FileItem? {
        guard let a = try attributes(url) else { return nil }
        return item(url, a, a.isLink ? try attributes(url, followLinks: true) : nil)
    }
    private static func item(_ url: URL, _ a: SFTP.Attributes, _ target: SFTP.Attributes?) -> FileItem {
        let t = target ?? a, name = url.lastPathComponent, folder = t.isFolder
        return FileItem(url: url, name: name, isFolder: folder, isPackage: false, isLink: a.isLink, isHidden: name.hasPrefix("."),
                        size: folder ? nil : t.size.map { Int64(clamping: $0) }, modified: t.modified.map { Date(timeIntervalSince1970: Double($0)) },
                        type: folder ? "File folder" : Kinds.description((name as NSString).pathExtension))
    }
    static func join(_ dir: String, _ name: String) -> String { dir.hasSuffix("/") ? dir + name : dir + "/" + name }
    private static func child(_ dir: URL, _ name: String) -> URL { URL(fileURLWithPath: dir.path + "/" + name, isDirectory: false) }

    // MARK: Changing
    static func makeFolder(_ url: URL) throws { try with(url) { try $0.makeFolder($1) } }
    static func makeFile(_ url: URL) throws { try with(url) { s, p in try s.close(s.open(p, [.write, .create, .new])) } }
    /// Within one server, at once.
    static func move(_ a: URL, to b: URL) throws {
        guard let to = split(b), sameServer(a, b) else { throw OperationError("These are different servers.") }
        try with(a) { s, from in
            // Servers other than OpenSSH may replace what is there without a word.
            if (try? s.attributes(to.path)) != nil, from.lowercased() != to.path.lowercased() { throw OperationError("“\(b.lastPathComponent)” already exists.") }
            try s.rename(from, to: to.path)
        }
    }
    static func remove(_ url: URL, stop: () -> Bool = { false }) throws {
        try with(url) { s, p in try remove(s, p, stop) }
    }
    /// Never follows a link.
    private static func remove(_ s: SFTP, _ p: String, _ stop: () -> Bool) throws {
        guard try s.attributes(p).isFolder else { try s.remove(p, folder: false); return }
        guard p != "/" else { throw OperationError("The whole server cannot be deleted.") }
        let all = try s.list(p)
        for x in all where x.attributes.isFolder { if stop() { throw TransferJob.Cancelled() }; try remove(s, join(p, x.name), stop) }
        var under: [SFTP.Pending] = []
        for x in all where !x.attributes.isFolder { under.append(try s.ask(remove: join(p, x.name), folder: false)); if under.count > 128 { try under.removeFirst().done() } }
        try under.forEach { try $0.done() }
        try s.remove(p, folder: true)
    }
    static func sizes(_ url: URL, stop: () -> Bool = { false }, child: (String, Sizes.Sum) -> Void = { _, _ in }) -> Sizes.Sum {
        (try? with(url) { s, p -> Sizes.Sum in
            let a = try s.attributes(p)
            guard a.isFolder else { let n = Int64(clamping: a.size ?? 0); return Sizes.Sum(bytes: n, disk: n, files: 1) }
            return walk(s, p, stop, child)
        }) ?? Sizes.Sum(partial: true)
    }
    private static func walk(_ s: SFTP, _ p: String, _ stop: () -> Bool, _ child: (String, Sizes.Sum) -> Void) -> Sizes.Sum {
        var sum = Sizes.Sum()
        guard let all = try? s.list(p) else { return Sizes.Sum(partial: true) }
        for x in all where !stop() {
            var one = Sizes.Sum()
            if x.attributes.isFolder { one = walk(s, join(p, x.name), stop) { _, _ in }; one.folders += 1 }
            else { let n = Int64(clamping: x.attributes.size ?? 0); one = Sizes.Sum(bytes: n, disk: n, files: 1) }
            child(join(p, x.name), one); sum = sum + one
        }
        return sum
    }
    /// Everything below a folder, one folder after the other. Folders that cannot be read are passed over.
    static func search(_ dir: URL, hidden: Bool, stop: () -> Bool, _ found: (FileItem) -> Void) {
        var left = [dir]
        while !left.isEmpty, !stop() {
            let d = left.removeFirst()
            for i in (try? Files.list(d)) ?? [] where hidden || !i.isHidden { found(i); if i.isFolder, !i.isLink { left.append(i.url) } }
        }
    }

    // MARK: Copying
    /// To, from and between servers. What was begun is removed again when it fails or is cancelled.
    @discardableResult static func copy(_ src: URL, to dst: URL, job: TransferJob) throws -> Copied {
        if Operations.exists(dst) { throw OperationError("“\(dst.lastPathComponent)” already exists.") }
        let a: SFTP.Attributes
        if isRemote(src) { guard let x = try attributes(src) else { throw OperationError("“\(src.lastPathComponent)” does not exist any more.") }; a = x } else { a = try local(src) }
        let pool = Pool(job, isRemote(src) && isRemote(dst) ? 2 : 4)
        do {
            try tree(src, a, dst, pool); try pool.finish()
            for (u, x) in pool.folders.reversed() { finish(u, x) }
            return pool.copied
        } catch {
            // Only what was made here: in the meantime someone else may have put something of that name there.
            pool.wait(); if pool.began { try? Operations.remove(dst) }; throw error
        }
    }
    /// Several files at once: with small ones most of the time goes into waiting for answers.
    private final class Pool {
        let job: TransferJob
        var folders: [(URL, SFTP.Attributes)] = [], copied = Copied(), began = false
        private let room: DispatchSemaphore, group = DispatchGroup(), lock = NSLock()
        private var first: Error?
        init(_ job: TransferJob, _ n: Int) { self.job = job; room = DispatchSemaphore(value: n) }
        func check() throws { try job.check(); lock.lock(); let e = first; lock.unlock(); if let e = e { throw e } }
        func add(_ work: @escaping () throws -> Void) throws {
            room.wait()
            do { try check() } catch { room.signal(); throw error }
            DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
                defer { room.signal() }
                do { try check(); try work() } catch { lock.lock(); if first == nil { first = error }; lock.unlock() }
            }
        }
        func wait() { group.wait() }
        func finish() throws { wait(); try check() }
    }
    static func local(_ url: URL) throws -> SFTP.Attributes {
        var i = stat(); guard lstat(url.path, &i) == 0 else { throw OperationError("“\(url.lastPathComponent)”: \(String(cString: strerror(errno))).") }
        return SFTP.Attributes(size: UInt64(i.st_size), mode: UInt32(i.st_mode), modified: UInt32(clamping: i.st_mtimespec.tv_sec))
    }
    private static func tree(_ src: URL, _ a: SFTP.Attributes, _ dst: URL, _ pool: Pool) throws {
        try pool.check()
        if a.isFolder {
            if isRemote(dst) { try makeFolder(dst) } else if mkdir(dst.path, 0o700) != 0 { throw OperationError("“\(dst.lastPathComponent)”: \(String(cString: strerror(errno))).") }
            pool.began = true; pool.folders.append((dst, a)); pool.copied.add(src, a)
            if isRemote(src) {
                for x in try with(src, again: true, { try entries($0, split(src)!.server, $1) }) { try tree(child(src, x.name), x.attributes, child(dst, x.name), pool) }
            } else {
                for n in try FileManager.default.contentsOfDirectory(atPath: src.path) { try tree(child(src, n), try local(child(src, n)), child(dst, n.precomposedStringWithCanonicalMapping), pool) }
            }
        } else if a.isLink {
            let target = isRemote(src) ? try with(src) { try $0.readLink($1) } : try FileManager.default.destinationOfSymbolicLink(atPath: src.path)
            if isRemote(dst) { try with(dst) { try $0.link($1, to: target) } } else { try FileManager.default.createSymbolicLink(atPath: dst.path, withDestinationPath: target) }
            pool.began = true; pool.copied.add(src, a)
            pool.job.advance(Int64(clamping: a.size ?? 0))
        } else if a.isFile { pool.copied.add(src, a); try pool.add { try file(src, a, dst, pool) } } else { throw OperationError("“\(src.lastPathComponent)” is not a file that can be copied.") }
    }
    /// Date and permissions; a server that does not take them is no reason to fail.
    private static func finish(_ dst: URL, _ a: SFTP.Attributes) {
        let x = SFTP.Attributes(mode: a.mode.map { $0 & 0o777 }, modified: a.modified)
        if isRemote(dst) { try? with(dst) { try $0.set(x, $1) } } else {
            if let m = x.mode { chmod(dst.path, mode_t(m)) }
            if let t = x.modified { let v = [timeval(tv_sec: Int(t), tv_usec: 0), timeval(tv_sec: Int(t), tv_usec: 0)]; utimes(dst.path, v) }
        }
    }

    /// One file. When the connection breaks, a new one goes on where the old one stopped.
    private static func file(_ src: URL, _ a: SFTP.Attributes, _ dst: URL, _ pool: Pool) throws {
        pool.job.file(src.lastPathComponent)
        var a = a, done: UInt64 = 0, tries = 0, made = false, resumed = false
        defer { if made { pool.began = true } }
        while true {
            let before = done
            do {
                try pump(src, a, dst, &done, &made, pool)
                if !resumed { break }; if try !changed(src, &a) { break }
                tries += 1; if tries > 4 { throw OperationError("“\(src.lastPathComponent)” keeps changing while it is copied.") }
            } catch let e as SFTP.Lost {
                if done > before { tries = 0 }
                tries += 1; if tries > 4 { throw e }
                for _ in 0..<(tries * 5) { try pool.check(); usleep(200_000) }
                resumed = true
                // Two halves of different versions make no file.
                do { if try !changed(src, &a) { continue } } catch is SFTP.Lost { continue }
            }
            pool.job.advance(-Int64(done)); done = 0
        }
        if !isRemote(dst) { finish(dst, a) }
    }
    private static func changed(_ src: URL, _ a: inout SFTP.Attributes) throws -> Bool {
        let now: SFTP.Attributes
        if isRemote(src) { guard let x = try attributes(src) else { throw OperationError("“\(src.lastPathComponent)” does not exist any more.") }; now = x } else { now = try local(src) }
        if now.size == a.size, now.modified == a.modified { return false }
        a = now; return true
    }
    private static func pump(_ src: URL, _ a: SFTP.Attributes, _ dst: URL, _ done: inout UInt64, _ made: inout Bool, _ pool: Pool) throws {
        let size = a.size ?? 0
        // One order for all, so that copies in both directions between two servers do not wait for each other.
        if isRemote(src), isRemote(dst), !sameServer(src, dst), split(src)!.server.key < split(dst)!.server.key, Thread.current.threadDictionary["sftp " + split(src)!.server.key] == nil {
            try with(src) { _, _ in try pump(src, a, dst, &done, &made, pool) }; return
        }
        func from(_ start: UInt64, _ body: (() throws -> Data?) throws -> Void) throws {
            if isRemote(src) {
                try with(src) { s, p in
                    let h = try s.open(p, .read), r = SFTP.Reader(s, h, from: start, size: size)
                    defer { s.drop(h) }
                    try body(r.next)
                }
            } else {
                let f = try FileHandle(forReadingFrom: src); defer { try? f.close() }
                try f.seek(toOffset: start)
                try body { try autoreleasepool { let d = try f.read(upToCount: 1 << 20); return d?.isEmpty == true ? nil : d } }
            }
        }
        if isRemote(dst) {
            try with(dst) { s, p in
                // "new" the first time only: later the unfinished file is our own.
                let h = try s.open(p, !made ? [.write, .create, .new] : done == 0 ? [.write, .create, .empty] : .write, mode: 0o600); made = true
                if sameServer(src, dst), s.canCopy {
                    // The server copies by itself; in parts, so that it can be stopped.
                    let r = try s.open(split(src)!.path, .read); defer { s.drop(r) }
                    while done < size { try pool.check(); let n = min(size - done, 32 << 20); try s.copy(r, h, at: done, count: n); done += n; pool.job.advance(Int64(n)) }
                } else {
                    let w = SFTP.Writer(s, h, from: done)
                    var told = done
                    func tell() { done = w.done; if done > told { pool.job.advance(Int64(done - told)); told = done } }
                    defer { tell() }
                    try from(done) { next in while let d = try next() { try pool.check(); try w.write(d); tell() } }
                    try w.finish()
                }
                try s.set(h, SFTP.Attributes(mode: a.mode.map { $0 & 0o777 }, modified: a.modified))
                try s.close(h)
                // A full disk may show only now.
                if let n = try s.attributes(p).size, n != done { throw OperationError("“\(dst.lastPathComponent)” did not arrive completely.") }
            }
        } else {
            if !made { let fd = open(dst.path, O_WRONLY | O_CREAT | O_EXCL, 0o600); guard fd >= 0 else { throw OperationError("“\(dst.lastPathComponent)”: \(String(cString: strerror(errno))).") }; close(fd); made = true }
            let f = try FileHandle(forWritingTo: dst)
            do {
                try f.truncate(atOffset: done); try f.seek(toOffset: done)
                try from(done) { next in while let d = try next() { try pool.check(); try f.write(contentsOf: d); done += UInt64(d.count); pool.job.advance(Int64(d.count)) } }
                try f.close()
            } catch { try? f.close(); throw error }
        }
        if done < size { throw OperationError("“\(src.lastPathComponent)” became shorter while it was copied.") }
    }
    /// Puts new contents in place of a file on a server in one step, so that it is never half written.
    static func replace(_ dst: URL, with local: URL, job: TransferJob = TransferJob()) throws {
        let old = try attributes(dst, followLinks: true)
        let real = old == nil ? dst : url(split(dst)!.server, try real(dst))
        let new = URL(fileURLWithPath: Files.parent(real).path + "/.\(real.lastPathComponent).\(UUID().uuidString.prefix(8))", isDirectory: false)
        do {
            try copy(local, to: new, job: job)
            try with(real) { s, p in
                // The owner first: changing it can take permissions away.
                if let o = old, o.uid != nil { try? s.set(SFTP.Attributes(uid: o.uid, gid: o.gid), split(new)!.path) }
                if let m = old?.mode { try? s.set(SFTP.Attributes(mode: m & 0o7777), split(new)!.path) }
                if s.canReplace { try s.rename(split(new)!.path, to: p, over: true) } else if old == nil { try s.rename(split(new)!.path, to: p) } else {
                    let away = split(new)!.path + ".old"
                    try s.rename(p, to: away)
                    do { try s.rename(split(new)!.path, to: p) } catch { try? s.rename(away, to: p); throw error }
                    try? s.remove(away, folder: false)
                }
            }
        } catch { if (try? attributes(new)) != nil, !(error is SFTP.Lost) { try? remove(new) }; throw error }
    }
}

/// What a copy has read, so that a move removes just that: a file that came or changed in the meantime stays.
struct Copied {
    private var files: [(URL, SFTP.Attributes)] = [], folders: [URL] = []
    mutating func add(_ u: URL, _ a: SFTP.Attributes) { if a.isFolder { folders.append(u) } else { files.append((u, a)) } }
    func removeOriginals() throws {
        var kept: String?
        func same(_ x: SFTP.Attributes, _ a: SFTP.Attributes) -> Bool { x.size == a.size && x.modified == a.modified && x.isLink == a.isLink }
        guard let first = folders.first ?? files.first?.0 else { return }
        if Remote.isRemote(first) {
            try Remote.with(first) { s, _ in
                func path(_ u: URL) -> String { Remote.split(u)!.path }
                for from in stride(from: 0, to: files.count, by: 100) {
                    let part = files[from..<min(files.count, from + 100)], now = try part.map { try s.ask(attributes: path($0.0)) }
                    var gone: [SFTP.Pending] = []
                    for ((u, a), n) in zip(part, now) { var x = try n.expect(105); if same(try x.attributes(), a) { gone.append(try s.ask(remove: path(u), folder: false)) } else { kept = kept ?? u.lastPathComponent } }
                    try gone.forEach { try $0.done() }
                }
                if let k = kept { throw OperationError("“\(k)” was changed in the meantime.") }
                for u in folders.reversed() { do { try s.remove(path(u), folder: true) } catch is SFTP.Refused { throw OperationError("Something new is in “\(u.lastPathComponent)”, or it is protected.") } }
            }
            return
        }
        func say(_ u: URL) -> Error { OperationError("“\(u.lastPathComponent)”: \(String(cString: strerror(errno))).") }
        for (u, a) in files { if same(try Remote.local(u), a) { if unlink(u.path) != 0 { throw say(u) } } else { kept = kept ?? u.lastPathComponent } }
        if let k = kept { throw OperationError("“\(k)” was changed in the meantime.") }
        // Finder leaves its notes in every folder that it shows.
        for u in folders.reversed() where rmdir(u.path) != 0 { if errno == ENOTEMPTY { unlink(u.path + "/.DS_Store") }; if rmdir(u.path) != 0 { throw say(u) } }
    }
}

/// One server: up to six sessions over one SSH connection, so that looking around stays quick while files are copied.
final class Connection {
    struct Cancelled: LocalizedError { var errorDescription: String? { "Not connected. Press ⌘R to try again." } }
    let server: Server
    private(set) var wasOpen = false
    private let state = NSCondition(), opening = NSLock()
    private var free: [SFTP] = [], used = 0, closed = false, folder: String?, master: SFTP?
    /// Answers given during this run, so that a new session need not ask again.
    private var known: [String: String] = [:]
    static let most = 6
    private var gaveUpAt: Date?

    init(_ s: Server) { server = s }

    /// With `again`, one that was idle and turns out to be dead is replaced.
    func use<T>(again: Bool = false, _ body: (SFTP) throws -> T) throws -> T {
        while true {
            let (s, isNew) = try take()
            do { let x = try body(s); give(s); return x } catch { give(s); if again, !isNew, error is SFTP.Lost { continue }; throw error }
        }
    }
    private func give(_ s: SFTP) { state.lock(); used -= 1; if s.isAlive, !closed { free.append(s) } else if s === master { master = nil }; state.signal(); state.unlock() }
    private func take() throws -> (SFTP, isNew: Bool) {
        state.lock()
        while true {
            if closed { state.unlock(); throw SFTP.Lost(message: "The server was disconnected.") }
            while let s = free.popLast() { if s.isAlive { used += 1; state.unlock(); return (s, false) } }
            if used < Self.most { used += 1; state.unlock(); break }
            state.wait()
        }
        do { return (try open(), true) } catch { state.lock(); used -= 1; state.signal(); state.unlock(); throw error }
    }
    func close() {
        state.lock(); closed = true; let l = free, f = folder, m = master; free = []; master = nil; state.broadcast(); state.unlock()
        l.forEach { $0.close() }; m?.close(); if let f = f { try? FileManager.default.removeItem(atPath: f) }
    }

    // MARK: Opening
    static var tool = "/usr/bin/ssh"
    /// More options for ssh; tests use their own files instead of those in ~/.ssh.
    static var options: [String] = []
    /// Asks for a password, or whether a server is known. nil when the user gives up. Tests replace it.
    static var ask: (Server, _ prompt: String, _ secret: Bool) -> (answer: String, keep: Bool)? = Connection.dialog

    private func open() throws -> SFTP {
        // One after the other, so that the first asks for the password and the others use its connection.
        let since = Date(); opening.lock(); defer { opening.unlock() }
        // Cancelled while this one waited: that answer counts for both.
        if let g = gaveUpAt, g > since { throw Cancelled() }
        let dir = try place(), desk = try Desk(dir)
        defer { desk.close() }
        var args = Self.options + ["-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-o", "NumberOfPasswordPrompts=3",
                    "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none", "-o", "RequestTTY=no",
                    "-o", "ControlPath=\(dir)/c", "-o", "ControlPersist=no"]
        let first = master?.isAlive != true
        if first { unlink(dir + "/c") }
        args += ["-o", "ControlMaster=\(first ? "yes" : "no")"]
        if let u = server.user { args += ["-l", u] }; if let p = server.port { args += ["-p", String(p)] }
        args += ["-s", "--", server.host, "sftp"]
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = dir + "/ask"; env["SSH_ASKPASS_REQUIRE"] = "force"; env["DISPLAY"] = env["DISPLAY"] ?? ":0"; env["LC_ALL"] = "C"
        var keep: [String: String] = [:], tried: Set<String> = [], refused: Set<String> = [], gaveUp = false
        desk.onPrompt = { [self] prompt in
            let secret = !prompt.contains("yes/no"), id = Self.id(prompt)
            if secret, tried.insert(id).inserted, let k = known[id] ?? Keys.read(server, id) { known[id] = k; return k }
            let again = secret && refused.contains(id)
            if secret { refused.insert(id) }
            guard let a = Self.ask(server, (again ? "That was not accepted. Try again.\n\n" : "") + prompt, secret) else { gaveUp = true; return nil }
            if secret { known[id] = a.answer; keep[id] = a.keep ? a.answer : nil }
            return a.answer
        }
        do {
            let s = try SFTP(tool: Self.tool, arguments: args, environment: env, asking: { desk.isAsking })
            for (id, a) in keep { Keys.write(server, id, a) }
            if first { master = s }
            state.lock(); let late = closed; state.unlock(); if late { s.close(); throw SFTP.Lost(message: "The server was disconnected.") }
            if !wasOpen { wasOpen = true; DispatchQueue.main.async { NotificationCenter.default.post(name: Remote.changed, object: nil) } }
            return s
        } catch {
            if gaveUp { gaveUpAt = Date(); throw Cancelled() }
            if error.localizedDescription.contains("not accepted") { known = [:] }
            throw error
        }
    }
    /// The server chooses the words, so one-time codes are not mixed up with passwords.
    private static func id(_ prompt: String) -> String {
        let p = prompt.lowercased()
        // The words name the account. That matters with a jump host, which must not get the password of the server behind it.
        return p.contains("passphrase for key") || p.contains("password") && p.contains("@") && !p.contains("one-time") && !p.contains("otp") ? prompt : UUID().uuidString
    }
    /// A folder that only this user can open. Its path is short: a socket allows about 100 letters.
    private func place() throws -> String {
        state.lock(); defer { state.unlock() }
        if let f = folder { return f }
        var t = Array("/tmp/sexp.XXXXXX".utf8CString)
        guard mkdtemp(&t) != nil else { throw OperationError("No temporary folder: \(String(cString: strerror(errno)))") }
        folder = String(cString: t); return folder!
    }

    /// Where ssh asks. It starts a small script, which hands the question over through one pipe and gets the answer through another; no password touches the disk.
    private final class Desk {
        var onPrompt: (String) -> String? = { _ in nil }
        private let questions: Int32, answers: Int32
        private var stop = false
        private(set) var isAsking = false
        private let ended = DispatchSemaphore(value: 0)
        init(_ dir: String) throws {
            for n in ["q", "a"] { unlink("\(dir)/\(n)"); guard mkfifo("\(dir)/\(n)", 0o600) == 0 else { throw OperationError("No pipe: \(String(cString: strerror(errno)))") } }
            let script = "#!/bin/sh\nprintf '%s\\001' \"$1\" > '\(dir)/q'\nIFS= read -r x < '\(dir)/a' || exit 1\ncase \"$x\" in +*) printf '%s\\n' \"${x#+}\";; *) exit 1;; esac\n"
            try script.write(toFile: dir + "/ask", atomically: true, encoding: .utf8); chmod(dir + "/ask", 0o700)
            questions = Darwin.open(dir + "/q", O_RDWR | O_NONBLOCK | O_CLOEXEC); answers = Darwin.open(dir + "/a", O_RDWR | O_CLOEXEC)
            guard questions >= 0, answers >= 0 else { throw OperationError("No pipe: \(String(cString: strerror(errno)))") }
            Thread.detachNewThread { [self] in serve() }
        }
        private func serve() {
            var text: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 4096)
            while !stop {
                var p = pollfd(fd: questions, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 20) > 0 else { continue }
                let n = read(questions, &buffer, buffer.count)
                if n <= 0 { continue }
                text += buffer[..<n]
                while let end = text.firstIndex(of: 1) {
                    let q = String(decoding: text[..<end], as: UTF8.self); text.removeSubrange(...end)
                    isAsking = true; defer { isAsking = false }
                    let a = Array(((onPrompt(q).map { "+" + $0.replacingOccurrences(of: "\n", with: "") } ?? "-") + "\n").utf8)
                    _ = write(answers, a, a.count)
                }
            }
            Darwin.close(questions); Darwin.close(answers); ended.signal()
        }
        func close() { stop = true; ended.wait() }
    }

    private static func dialog(_ s: Server, _ prompt: String, _ secret: Bool) -> (answer: String, keep: Bool)? {
        func show() -> (String, Bool)? {
            let a = NSAlert(); a.icon = Theme.symbol("network.badge.shield.half.filled", 40, Theme.blue) ?? Theme.symbol("network", 40, Theme.blue)
            if !secret {
                a.messageText = "Connect to “\(s.host)” for the first time?"
                a.informativeText = "Compare this with what the owner of the server tells you:\n\n" + prompt.replacingOccurrences(of: "Are you sure you want to continue connecting (yes/no/[fingerprint])?", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
                return a.runModal() == .alertFirstButtonReturn ? ("yes", false) : nil
            }
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 28, width: 300, height: 24)), keep = NSButton(checkboxWithTitle: "Remember in my keychain", target: nil, action: nil), box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
            keep.frame = NSRect(x: 0, y: 0, width: 300, height: 20); box.addSubview(field); box.addSubview(keep); field.setAccessibilityLabel("Password")
            a.messageText = "Connect to “\(s.key)”"; a.informativeText = prompt.trimmingCharacters(in: .whitespacesAndNewlines); a.accessoryView = box
            a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel"); a.layout(); a.window.initialFirstResponder = field
            // The alert takes the keyboard for itself while it opens.
            RunLoop.main.perform(inModes: [.modalPanel]) { a.window.makeFirstResponder(field) }
            keep.isHidden = Self.id(prompt).count == 36
            return a.runModal() == .alertFirstButtonReturn ? (field.stringValue, keep.state == .on) : nil
        }
        return Thread.isMainThread ? show() : DispatchQueue.main.sync(execute: show)
    }

    /// Passwords in the keychain of the user.
    enum Keys {
        static var isOn = true
        private static func query(_ s: Server, _ id: String) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Simple Explorer: " + s.key, kSecAttrAccount as String: id]
        }
        static func read(_ s: Server, _ id: String) -> String? {
            guard isOn else { return nil }
            var q = query(s, id), out: CFTypeRef?; q[kSecReturnData as String] = true
            return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? (out as? Data).map { String(decoding: $0, as: UTF8.self) } : nil
        }
        static func write(_ s: Server, _ id: String, _ secret: String) {
            guard isOn else { return }
            var q = query(s, id); SecItemDelete(q as CFDictionary)
            q[kSecValueData as String] = Data(secret.utf8); q[kSecAttrLabel as String] = "Simple Explorer: " + s.key; SecItemAdd(q as CFDictionary, nil)
        }
        static func forget(_ s: Server) { if isOn { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Simple Explorer: " + s.key] as CFDictionary) } }
    }
}

/// What a kind of file is called and how it looks, by its extension: asked once for each.
enum Kinds {
    private static let lock = NSLock()
    private static var names: [String: String] = [:]
    static func description(_ ext: String) -> String {
        let e = ext.lowercased(); if let k = AstroFile.kind("." + e) { return k }; lock.lock(); defer { lock.unlock() }
        if let n = names[e] { return n }
        let n = e.isEmpty ? "File" : UTType(filenameExtension: e).flatMap { $0.isDynamic ? nil : $0.localizedDescription } ?? "\(e.uppercased()) file"
        names[e] = n; return n
    }
    static func icon(_ url: URL) -> NSImage {
        guard Files.isAway(url) else { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
    }
}
