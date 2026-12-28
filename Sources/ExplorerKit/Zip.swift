import Compression
import Foundation
import UniformTypeIdentifiers

/// The table of contents of a zip file, and its files one by one. Reads only the parts that are asked for.
final class ZipArchive {
    struct Entry {
        var name: String, isFolder: Bool, isLink = false
        var size: Int64 = 0, packed: Int64 = 0, offset: Int64 = 0
        var crc: UInt32 = 0, method = 0, isLocked = false
        var modified: Date?, mode: UInt16 = 0
    }
    let url: URL
    /// What is in each folder, by the path of the folder and then by name. The top one is "".
    private(set) var folders: [String: [String: Entry]] = ["": [:]]
    private var damaged: OperationError { OperationError("“\(url.lastPathComponent)” is not a zip file, or it is damaged.") }

    init(_ url: URL) throws {
        self.url = url
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "“\(url.lastPathComponent)”: \(String(cString: strerror(errno)))."]) }
        defer { close(fd) }
        var i = stat(); guard fstat(fd, &i) == 0 else { throw damaged }
        try readContents(fd, Int64(i.st_size))
    }

    private func bytes(_ fd: Int32, _ at: Int64, _ count: Int) throws -> [UInt8] {
        guard at >= 0, count >= 0 else { throw damaged }
        var b = [UInt8](repeating: 0, count: count), done = 0
        while done < count {
            let n = b.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, count - done, off_t(at) + off_t(done)) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw damaged }
            done += n
        }
        return b
    }
    private static func number(_ b: [UInt8], _ at: Int, _ count: Int) -> Int64 {
        var n: UInt64 = 0
        for i in 0..<count { n |= UInt64(b[at + i]) << UInt64(8 * i) }
        return Int64(clamping: n)
    }

    private func readContents(_ fd: Int32, _ length: Int64) throws {
        let n = Self.number
        // The end tells where the table is; a remark of up to 64 KB may follow it.
        let tail = try bytes(fd, max(0, length - 65_557), Int(min(length, 65_557)))
        var end = tail.count - 22
        while end >= 0 {
            if tail[end] == 0x50, n(tail, end, 4) == 0x0605_4b50 { let remark = Int(n(tail, end + 20, 2)); if end + 22 + remark <= tail.count { break } }
            end -= 1
        }
        guard end >= 0 else { throw damaged }
        let endAt = length - Int64(tail.count - end)
        var count = n(tail, end + 10, 2), size = n(tail, end + 12, 4), start = n(tail, end + 16, 4), stop = endAt
        // Large ones have a second end with longer numbers before it.
        if count == 0xFFFF || size == 0xFFFF_FFFF || start == 0xFFFF_FFFF, endAt >= 20 {
            let where_ = try bytes(fd, endAt - 20, 20)
            if n(where_, 0, 4) == 0x0706_4b50 {
                var at = n(where_, 8, 8), more = at <= length - 56 ? try bytes(fd, at, 56) : []
                if more.isEmpty || n(more, 0, 4) != 0x0606_4b50, endAt >= 76 { at = endAt - 76; more = try bytes(fd, at, 56) }
                guard !more.isEmpty, n(more, 0, 4) == 0x0606_4b50 else { throw damaged }
                count = n(more, 32, 8); size = n(more, 40, 8); start = n(more, 48, 8); stop = at
            }
        }
        guard size <= stop, size < 2 << 30, start <= stop - size else { throw damaged }
        // Something may stand before the zip, such as the program of one that unpacks itself.
        let shift = stop - size - start, table = try bytes(fd, stop - size, Int(size))
        var at = 0, lastParent = ""
        for _ in 0..<count {
            guard at + 46 <= table.count, n(table, at, 4) == 0x0201_4b50 else { throw damaged }
            let flags = n(table, at + 8, 2), nameEnd = at + 46 + Int(n(table, at + 28, 2)), extraEnd = nameEnd + Int(n(table, at + 30, 2)), next = extraEnd + Int(n(table, at + 32, 2))
            guard next <= table.count else { throw damaged }
            let raw = table[(at + 46)..<nameEnd], outside = n(table, at + 38, 4), maker = table[at + 5]
            var e = Entry(name: "", isFolder: raw.last == 47, size: n(table, at + 24, 4), packed: n(table, at + 20, 4), offset: n(table, at + 42, 4), crc: UInt32(truncatingIfNeeded: n(table, at + 16, 4)), method: Int(n(table, at + 10, 2)), isLocked: flags & 1 != 0)
            if maker == 3 || maker == 19 { e.mode = UInt16(truncatingIfNeeded: outside >> 16); e.isLink = e.mode & S_IFMT == S_IFLNK; if e.mode & S_IFMT == S_IFDIR { e.isFolder = true } } else if outside & 0x10 != 0 { e.isFolder = true }
            e.modified = Self.date(n(table, at + 12, 2), n(table, at + 14, 2))
            var x = nameEnd
            while x + 4 <= extraEnd {
                let kind = n(table, x, 2), xEnd = x + 4 + Int(n(table, x + 2, 2)); var p = x + 4
                guard xEnd <= extraEnd else { break }
                func long(_ v: inout Int64) { if v == 0xFFFF_FFFF, p + 8 <= xEnd { v = n(table, p, 8); p += 8 } }
                if kind == 1 { long(&e.size); long(&e.packed); long(&e.offset) }
                // The time without a time zone in doubt.
                if kind == 0x5455, xEnd - p >= 5, table[p] & 1 != 0 { e.modified = Date(timeIntervalSince1970: Double(Int32(truncatingIfNeeded: n(table, p + 1, 4)))) }
                x = xEnd
            }
            e.offset += shift; at = next
            guard e.size >= 0, e.packed >= 0, e.offset >= 0 else { throw damaged }
            add(e, raw, isUTF8: flags & 0x800 != 0, &lastParent)
        }
        tidy()
    }
    /// What macOS puts beside a file or folder in "._name": its attributes, not a file of its own.
    private(set) var notes: [String: Entry] = [:]
    private func tidy() {
        let own = "__MACOSX"; var rest = false
        for (dir, all) in folders {
            let apart = dir == own || dir.hasPrefix(own + "/"), real = apart ? String(dir.dropFirst(own.count + 1)) : dir
            for (name, e) in all where !e.isFolder {
                let of = String(name.dropFirst(2))
                if name.hasPrefix("._"), folders[real]?[of] != nil { notes[Self.join(real, of)] = e; if !apart { folders[dir]?[name] = nil } } else if apart { rest = true }
            }
        }
        if !rest, folders[own] != nil { folders[""]?[own] = nil; folders = folders.filter { $0.key != own && !$0.key.hasPrefix(own + "/") } }
    }
    private static let old = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
    private func add(_ e: Entry, _ raw: ArraySlice<UInt8>, isUTF8: Bool, _ lastParent: inout String) {
        // macOS writes UTF-8 without saying so.
        var name = String(bytes: raw, encoding: .utf8) ?? (isUTF8 ? nil : String(bytes: raw, encoding: Self.old)) ?? String(decoding: raw, as: UTF8.self)
        if name.contains("\\"), !name.contains("/") { name = name.replacingOccurrences(of: "\\", with: "/") }
        // Nothing may lead out of the folder that it is unpacked to.
        let parts = name.split(separator: "/").filter { $0 != "." && $0 != ".." && !$0.contains("\0") }
        guard let last = parts.last else { return }
        var e = e; e.name = String(last)
        if name.hasSuffix("/") { e.isFolder = true }
        if e.isFolder { e.isLink = false; e.size = 0 }
        let parent = parts.dropLast().joined(separator: "/")
        if parent != lastParent || folders[parent] == nil {
            var above = ""
            for p in parts.dropLast() {
                let n = String(p), path = above.isEmpty ? n : above + "/" + n
                // Many zip files name only the files. What has something inside is a folder, whatever else it is called.
                if folders[above]?[n]?.isFolder != true { folders[above]?[n] = Entry(name: n, isFolder: true) }
                if folders[path] == nil { folders[path] = [:] }
                above = path
            }
            lastParent = parent
        }
        let path = parent.isEmpty ? e.name : parent + "/" + e.name
        if e.isFolder { if folders[path] == nil { folders[path] = [:] } } else if folders[path] != nil { return }
        folders[parent]?[e.name] = e
    }
    private static func date(_ time: Int64, _ day: Int64) -> Date? {
        guard day != 0 else { return nil }
        var t = tm(); t.tm_year = Int32(day >> 9) + 80; t.tm_mon = Int32(day >> 5 & 15) - 1; t.tm_mday = Int32(day & 31)
        t.tm_hour = Int32(time >> 11); t.tm_min = Int32(time >> 5 & 63); t.tm_sec = Int32(time & 31) * 2; t.tm_isdst = -1
        let s = mktime(&t); return s == -1 ? nil : Date(timeIntervalSince1970: Double(s))
    }

    static func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }
    func entry(_ path: String) -> Entry? {
        let cut = path.lastIndex(of: "/")
        return folders[cut.map { String(path[..<$0]) } ?? ""]?[cut.map { String(path[path.index(after: $0)...]) } ?? path]
    }
    /// The file that a link inside the zip leads to.
    func follow(_ path: String) throws -> (path: String, entry: Entry)? {
        var path = path
        for _ in 0..<8 {
            guard let e = entry(path) else { return nil }
            if !e.isLink { return (path, e) }
            guard let to = try target(e), !to.hasPrefix("/") else { return nil }
            var parts = path.split(separator: "/").dropLast().map(String.init)
            for p in to.split(separator: "/") where p != "." { if p == ".." { if parts.popLast() == nil { return nil } } else { parts.append(String(p)) } }
            path = parts.joined(separator: "/")
        }
        return nil
    }
    func target(_ e: Entry) throws -> String? {
        guard e.size < 4096 else { return nil }
        var d = Data(); try open { fd in try read(e, fd) { d.append(contentsOf: $0) } }
        return String(data: d, encoding: .utf8)
    }
    func open<T>(_ body: (Int32) throws -> T) throws -> T {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw OperationError("“\(url.lastPathComponent)”: \(String(cString: strerror(errno))).") }
        defer { close(fd) }
        return try body(fd)
    }

    /// Hands over the contents of a file piece by piece, and fails when they are not what was put in.
    func read(_ e: Entry, _ fd: Int32, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        let broken = OperationError("“\(e.name)” is damaged in the zip file.")
        if e.isLocked { throw OperationError("“\(e.name)” is protected with a password. Simple Explorer cannot open such files yet.") }
        guard e.method == 0 || e.method == 8 else { throw OperationError("“\(e.name)” is packed in a way that Simple Explorer cannot read.") }
        let head = try bytes(fd, e.offset, 30)
        guard Self.number(head, 0, 4) == 0x0403_4b50 else { throw broken }
        var at = off_t(e.offset) + 30 + off_t(Self.number(head, 26, 2) + Self.number(head, 28, 2)), left = e.packed
        if e.size == 0 { return }
        let room = 256 << 10, input = UnsafeMutableRawPointer.allocate(byteCount: room, alignment: 16)
        defer { input.deallocate() }
        var sum: UInt32 = 0, done: Int64 = 0
        func fill() throws -> Int {
            while true {
                let n = pread(fd, input, Int(min(Int64(room), left)), at)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw broken }
                at += off_t(n); left -= Int64(n); return n
            }
        }
        func hand(_ p: UnsafeRawPointer, _ n: Int) throws {
            done += Int64(n)
            // Never more than announced, so that a small file cannot fill the disk.
            guard done <= e.size else { throw broken }
            sum = CRC.add(sum, p, n); try body(UnsafeRawBufferPointer(start: p, count: n))
        }
        if e.method == 0 {
            guard e.packed == e.size else { throw broken }
            while left > 0 { let n = try fill(); try hand(input, n) }
        } else {
            let s = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1), output = UnsafeMutableRawPointer.allocate(byteCount: room, alignment: 16)
            defer { s.deallocate(); output.deallocate() }
            guard compression_stream_init(s, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else { throw broken }
            defer { compression_stream_destroy(s) }
            let from = UnsafePointer(input.assumingMemoryBound(to: UInt8.self)), to = output.assumingMemoryBound(to: UInt8.self)
            s.pointee.src_ptr = from; s.pointee.src_size = 0; s.pointee.dst_ptr = to; s.pointee.dst_size = room
            while true {
                if s.pointee.src_size == 0, left > 0 { s.pointee.src_size = try fill(); s.pointee.src_ptr = from }
                let before = s.pointee.src_size, status = compression_stream_process(s, left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                guard status != COMPRESSION_STATUS_ERROR else { throw broken }
                let got = room - s.pointee.dst_size
                if got > 0 { try hand(output, got); s.pointee.dst_ptr = to; s.pointee.dst_size = room }
                if status == COMPRESSION_STATUS_END { break }
                if got == 0, s.pointee.src_size == before, before > 0 || left == 0 { throw broken }
            }
        }
        guard done == e.size, sum == e.crc else { throw broken }
    }
}

/// The checksum of zip files, eight bytes at a time.
enum CRC {
    private static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 2048)
        for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }; t[i] = c }
        for i in 256..<2048 { let p = t[i - 256]; t[i] = t[Int(p & 255)] ^ (p >> 8) }
        return t
    }()
    /// `p` must be aligned to four bytes.
    static func add(_ sum: UInt32, _ p: UnsafeRawPointer, _ n: Int) -> UInt32 {
        table.withUnsafeBufferPointer { t in
            var c = ~sum, i = 0
            while i + 8 <= n {
                let a = p.load(fromByteOffset: i, as: UInt32.self) ^ c, b = p.load(fromByteOffset: i + 4, as: UInt32.self)
                let x = t[1792 + Int(a & 255)] ^ t[1536 + Int(a >> 8 & 255)] ^ t[1280 + Int(a >> 16 & 255)] ^ t[1024 + Int(a >> 24)]
                let y = t[768 + Int(b & 255)] ^ t[512 + Int(b >> 8 & 255)] ^ t[256 + Int(b >> 16 & 255)] ^ t[Int(b >> 24)]
                c = x ^ y; i += 8
            }
            while i < n { c = t[Int((c ^ UInt32(p.load(fromByteOffset: i, as: UInt8.self))) & 255)] ^ (c >> 8); i += 1 }
            return ~c
        }
    }
}

/// Zip files as folders: "/Users/me/Photos.zip/2024/a.jpg" is a file inside. They can be read but not changed.
enum Zip {
    /// The zip file on the way to `url`, and the path inside it. The zip file itself has the path "".
    static func split(_ url: URL) -> (archive: URL, path: String)? {
        let b = Array(url.path.utf8), n = b.count
        guard n > 4, !Remote.isRemote(url) else { return nil }
        func low(_ i: Int) -> UInt8 { b[i] | 32 }
        for i in 1..<(n - 3) where b[i] == 46 {
            guard low(i + 1) == 122, low(i + 2) == 105, low(i + 3) == 112, i + 4 == n || b[i + 4] == 47 else { continue }
            let p = String(decoding: b[..<(i + 4)], as: UTF8.self); var s = stat()
            if stat(p, &s) == 0, s.st_mode & S_IFMT == S_IFREG { return (URL(fileURLWithPath: p, isDirectory: false), i + 5 < n ? String(decoding: b[(i + 5)...], as: UTF8.self) : "") }
        }
        return nil
    }
    static func isInside(_ url: URL) -> Bool { split(url)?.path.isEmpty == false }
    static func isArchive(_ i: FileItem) -> Bool { !i.isFolder && !i.isPackage && i.name.lowercased().hasSuffix(".zip") }

    // MARK: Contents, kept for the last few
    private static let lock = NSLock()
    private static var kept: [(path: String, stamp: String, archive: ZipArchive)] = []
    static func archive(_ url: URL) throws -> ZipArchive {
        var i = stat(); _ = stat(url.path, &i)
        let stamp = "\(i.st_dev) \(i.st_ino) \(i.st_size) \(i.st_mtimespec.tv_sec) \(i.st_mtimespec.tv_nsec)"
        lock.lock(); let old = kept.first { $0.path == url.path && $0.stamp == stamp }?.archive; lock.unlock()
        if let a = old { return a }
        let a = try ZipArchive(url)
        lock.lock(); kept.removeAll { $0.path == url.path }; kept.insert((url.path, stamp, a), at: 0); if kept.count > 3 { kept.removeLast() }; lock.unlock()
        return a
    }
    static func entry(_ url: URL) -> ZipArchive.Entry? { split(url).flatMap { z in (try? archive(z.archive))?.entry(z.path) } }

    // MARK: Looking
    static func list(_ dir: URL, _ z: (archive: URL, path: String)) throws -> [FileItem] {
        guard let all = try archive(z.archive).folders[z.path] else { throw OperationError("“\(dir.lastPathComponent)” is not in the zip file any more.") }
        return all.values.map { item(Files.child(dir, $0.name), $0) }
    }
    static func item(_ url: URL, _ e: ZipArchive.Entry) -> FileItem {
        let ext = (e.name as NSString).pathExtension
        let isPackage = e.isFolder && !ext.isEmpty && UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) == true
        return FileItem(url: url, name: e.name, isFolder: e.isFolder && !isPackage, isPackage: isPackage, isLink: e.isLink,
                        // macOS adds a folder of that name with its own notes.
                        isHidden: e.name.hasPrefix(".") || e.name == "__MACOSX", size: e.isFolder ? nil : e.size, modified: e.modified,
                        type: e.isFolder && !isPackage ? "File folder" : Kinds.description(ext))
    }
    static func sizes(_ url: URL, stop: () -> Bool = { false }) -> Sizes.Sum {
        guard let z = split(url), let a = try? archive(z.archive), let e = a.entry(z.path) else { return Sizes.Sum(partial: true) }
        func add(_ e: ZipArchive.Entry, _ path: String) -> Sizes.Sum {
            guard e.isFolder else { return Sizes.Sum(bytes: e.size, disk: e.packed, files: 1) }
            var s = Sizes.Sum()
            for c in (a.folders[path] ?? [:]).values where !stop() { s = s + add(c, ZipArchive.join(path, c.name)); if c.isFolder { s.folders += 1 } }
            return s
        }
        return add(e, z.path)
    }

    // MARK: Taking out
    /// Copies a file or folder out of a zip file. What was begun is removed again when it fails or is cancelled.
    static func copy(_ src: URL, to dst: URL, job: TransferJob, follow: Bool = false) throws {
        guard let z = split(src) else { throw OperationError("“\(src.lastPathComponent)” does not exist any more.") }
        let a = try archive(z.archive); var path = z.path
        guard var e = a.entry(path) else { throw OperationError("“\(src.lastPathComponent)” is not in the zip file any more.") }
        if follow, e.isLink {
            guard let t = try a.follow(path), !t.entry.isFolder else { throw OperationError("“\(e.name)” is a link to something that cannot be opened inside the zip file.") }
            (path, e) = t
        }
        if Operations.exists(dst) { throw OperationError("“\(dst.lastPathComponent)” already exists.") }
        // What came from the internet stays marked, so that macOS checks programs before they run.
        var mark = [UInt8](repeating: 0, count: 1024); let marked = getxattr(z.archive.path, "com.apple.quarantine", &mark, mark.count, 0, 0)
        var began = false
        func fail(_ n: String) -> Error { OperationError("“\(n)”: \(String(cString: strerror(errno))).") }
        func times(_ e: ZipArchive.Entry) -> [timeval]? { e.modified.map { let t = timeval(tv_sec: Int($0.timeIntervalSince1970), tv_usec: 0); return [t, t] } }
        /// Tags, icons and the like. Without them the file is still whole.
        func attributes(_ path: String, _ to: String, _ fd: Int32) {
            guard let n = a.notes[path], n.size < 64 << 20 else { return }
            var d = Data(); let t = NSTemporaryDirectory() + "._" + UUID().uuidString; defer { unlink(t) }
            guard (try? a.read(n, fd) { d.append(contentsOf: $0) }) != nil, (try? d.write(to: URL(fileURLWithPath: t))) != nil else { return }
            copyfile(t, to, nil, copyfile_flags_t(COPYFILE_UNPACK | COPYFILE_XATTR | COPYFILE_NOFOLLOW))
        }
        func take(_ e: ZipArchive.Entry, _ path: String, _ to: String, _ fd: Int32) throws {
            try job.check(); job.file(e.name)
            if e.isFolder {
                guard mkdir(to, 0o700) == 0 else { throw fail(e.name) }
                began = true
                for c in (a.folders[path] ?? [:]).values {
                    var name = c.name
                    // The zip may know "a" and "A", which are the same to most Mac disks.
                    if access(to + "/" + name, F_OK) == 0 { name = Operations.freeName(name, in: URL(fileURLWithPath: to), isFolder: c.isFolder) }
                    try autoreleasepool { try take(c, ZipArchive.join(path, c.name), to + "/" + name, fd) }
                }
                attributes(path, to, fd)
                if marked > 0 { setxattr(to, "com.apple.quarantine", mark, marked, 0, 0) }
                if let t = times(e) { utimes(to, t) }
                chmod(to, e.mode & 0o777 == 0 ? 0o755 : mode_t(e.mode & 0o777) | 0o700); return
            }
            if e.isLink {
                var d = Data(); guard e.size < 4096 else { throw fail(e.name) }
                try a.read(e, fd) { d.append(contentsOf: $0) }
                guard symlink(String(decoding: d, as: UTF8.self), to) == 0 else { throw fail(e.name) }
                began = true; job.advance(e.size); return
            }
            let out = Darwin.open(to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw fail(e.name) }
            began = true; defer { close(out) }
            try a.read(e, fd) { b in
                try job.check()
                var at = 0
                while at < b.count { let n = write(out, b.baseAddress! + at, b.count - at); if n < 0 { if errno == EINTR { continue }; throw fail(e.name) }; at += n }
                job.advance(Int64(b.count))
            }
            attributes(path, to, fd)
            if marked > 0 { fsetxattr(out, "com.apple.quarantine", mark, marked, 0, 0) }
            if let t = times(e) { futimes(out, t) }
            fchmod(out, e.mode & 0o777 == 0 ? 0o644 : mode_t(e.mode & 0o777) | 0o400)
        }
        do { try a.open { try take(e, path, dst.path, $0) } } catch { if began { try? FileManager.default.removeItem(at: dst) }; throw error }
    }
    /// To a server it goes by way of this Mac.
    static func copy(_ src: URL, toServer dst: URL, job: TransferJob) throws {
        let dir = Files.child(Files.clean(FileManager.default.temporaryDirectory), "Simple Explorer " + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let here = Files.child(dir, src.lastPathComponent)
        let before = job.state.done; try copy(src, to: here, job: job)
        // The way to the server counts, not the one here.
        job.advance(before - job.state.done); try Remote.copy(here, to: dst, job: job)
    }

    // MARK: Zip files on servers or in other zip files. They are copied here to be looked into.
    private static var origins: [String: URL] = [:]
    static func note(_ local: URL, from origin: URL) { lock.lock(); origins[local.path] = origin; lock.unlock() }
    static func origin(_ url: URL) -> (local: URL, origin: URL)? {
        lock.lock(); defer { lock.unlock() }
        guard !origins.isEmpty else { return nil }
        let p = url.path
        return origins.first { p == $0.key || p.hasPrefix($0.key + "/") }.map { (URL(fileURLWithPath: $0.key, isDirectory: false), $0.value) }
    }
    /// The nearest folder that is no zip file and no copy: for the tree, Terminal and the next start.
    static func outside(_ url: URL) -> URL {
        if let o = origin(url) { return outside(Files.parent(o.origin)) }
        return split(url).map { Files.parent($0.archive) } ?? url
    }
    /// What can be opened again after the app was closed.
    static func lasting(_ url: URL) -> URL { origin(url) == nil ? url : outside(url) }
}
