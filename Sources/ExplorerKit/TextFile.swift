import Foundation

/// A text with what is needed to write it back just as it was: encoding, mark at the start and line ends.
struct TextFile: Equatable {
    var text: String
    var encoding: String.Encoding = .utf8, mark: [UInt8] = []
    /// nil when the file mixes them; then they stay as they are.
    var lineEnd: String? = "\n"

    static func looksBinary(_ start: Data) -> Bool {
        if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) { return false }
        return start.prefix(8192).contains(0)
    }
    /// nil for what is no text.
    static func decode(_ data: Data) -> TextFile? {
        if looksBinary(data) { return nil }
        var f = TextFile(text: ""), body = data
        for (mark, e) in [([0xEF, 0xBB, 0xBF] as [UInt8], String.Encoding.utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)] where data.starts(with: mark) { f.mark = mark; f.encoding = e; body = data.dropFirst(mark.count); break }
        if let s = String(data: body, encoding: f.encoding) { f.text = s } else {
            // Older files from Windows. ISO Latin 1 knows every byte, so nothing is lost.
            guard f.mark.isEmpty else { return nil }
            if let s = String(data: body, encoding: .windowsCP1252), s.data(using: .windowsCP1252) == Data(body) { f.text = s; f.encoding = .windowsCP1252 } else if let s = String(data: body, encoding: .isoLatin1) { f.text = s; f.encoding = .isoLatin1 } else { return nil }
        }
        let all = f.text.utf8.reduce(into: (cr: 0, lf: 0, both: 0, last: UInt8(0))) { n, c in
            if c == 10 { if n.last == 13 { n.both += 1 } else { n.lf += 1 } } else if c == 13 { n.cr += 1 }
            n.last = c
        }
        let crOnly = all.cr - all.both
        switch (all.lf > 0, all.both > 0, crOnly > 0) {
        case (_, false, false): f.lineEnd = "\n"
        case (false, true, false): f.lineEnd = "\r\n"
        case (false, false, true): f.lineEnd = "\r"
        default: f.lineEnd = nil
        }
        if let e = f.lineEnd, e != "\n" { f.text = f.text.replacingOccurrences(of: e, with: "\n", options: .literal) }
        return f
    }
    /// nil when the encoding has no sign for something in the text.
    func encode() -> Data? {
        let s = lineEnd == nil || lineEnd == "\n" ? text : text.replacingOccurrences(of: "\n", with: lineEnd!, options: .literal)
        return s.data(using: encoding).map { Data(mark) + $0 }
    }
    var words: String {
        let e = encoding == .utf8 ? "UTF-8" : encoding == .utf16LittleEndian || encoding == .utf16BigEndian ? "UTF-16" : encoding == .windowsCP1252 ? "Windows-1252" : "Latin-1"
        return e + "     " + (lineEnd == "\n" ? "Unix line ends (LF)" : lineEnd == "\r\n" ? "Windows line ends (CRLF)" : lineEnd == "\r" ? "Old Mac line ends (CR)" : "Mixed line ends")
    }

    /// Replaces the contents in one step, so that a failure or a power cut leaves either the old or the new file. Keeps permissions, tags and links.
    static func write(_ data: Data, to url: URL) throws {
        let to = Files.real(url), new = Files.child(Files.parent(to), ".\(to.lastPathComponent).\(UUID().uuidString.prefix(8))")
        guard access(to.path, F_OK) != 0 || access(to.path, W_OK) == 0 else { throw OperationError("You may not change this file.") }
        let fd = open(new.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            let code = errno
            guard code == EACCES || code == EPERM else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            // A file that may be changed in a folder that may not. When that fails halfway, the old text comes back.
            let old = try Data(contentsOf: to), f = try FileHandle(forWritingTo: to); defer { try? f.close() }
            func put(_ d: Data) throws { try f.seek(toOffset: 0); try f.write(contentsOf: d); try f.truncate(atOffset: UInt64(d.count)); try f.synchronize() }
            do { try put(data) } catch { try? put(old); throw error }
            return
        }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            try f.write(contentsOf: data); try f.synchronize(); try f.close()
            if Operations.exists(to) {
                copyfile(to.path, new.path, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_ACL | COPYFILE_XATTR)); utimes(new.path, nil)
            } else { chmod(new.path, 0o644) }
            guard Darwin.rename(new.path, to.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        } catch { try? f.close(); unlink(new.path); throw error }
    }
}

/// Reads any part of a file of any size. Not mapped into memory: a file that gets shorter meanwhile would end the app.
final class FileReader {
    private let fd: Int32
    init(_ url: URL) throws { fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK); guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        // A pipe would let us wait for good.
        var i = stat(); guard fstat(fd, &i) == 0, i.st_mode & S_IFMT == S_IFREG else { throw OperationError("This is not a file with contents.") }
    }
    deinit { close(fd) }
    var size: Int { var i = stat(); return fstat(fd, &i) == 0 ? Int(i.st_size) : 0 }
    func read(_ at: Int, _ count: Int) -> [UInt8] {
        guard at >= 0, count > 0 else { return [] }
        var b = [UInt8](repeating: 0, count: count), n = 0
        while n < count { let r = pread(fd, &b[n], count - n, off_t(at + n)); if r > 0 { n += r } else if r == 0 || errno != EINTR { break } }
        b.removeLast(count - n); return b
    }

    // MARK: Lines. A very long one counts as several.
    static let longest = 400, block = 1 << 16
    /// Where the lines begin in `bytes`, which start at a line.
    static func starts(_ bytes: [UInt8]) -> [Int] {
        var out = [0], last = 0
        for (i, c) in bytes.enumerated() where c == 10 || i - last >= longest - 1 { if i + 1 < bytes.count { out.append(i + 1) }; last = i + 1 }
        return out
    }
    /// The start of the line that this place belongs to.
    func line(_ at: Int) -> Int {
        let from = max(0, at - Self.block), b = read(from, at - from)
        guard let n = b.lastIndex(of: 10) else { return from == 0 && b.count < Self.longest ? 0 : at - at % Self.longest }
        let begin = from + n + 1; return at - (at - begin) % Self.longest
    }
    func down(_ at: Int, _ lines: Int) -> Int {
        let s = Self.starts(read(at, Self.block)); return at + s[min(lines, s.count - 1)]
    }
    func up(_ at: Int, _ lines: Int) -> Int {
        guard at > 0 else { return 0 }
        let from = max(0, at - Self.block); var b = read(from, at - from), skipped = 0
        if from > 0, let n = b.firstIndex(of: 10), n + 1 < b.count { b.removeFirst(n + 1); skipped = n + 1 }
        let s = Self.starts(b); return from + skipped + s[max(0, s.count - lines)]
    }
    /// The next place of these bytes, or nil. Upper and lower case of plain letters are the same.
    func find(_ what: String, from: Int, stop: () -> Bool = { false }) -> Int? {
        func low(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
        let want = what.utf8.map(low), step = 1 << 20
        guard let first = want.first else { return nil }
        var at = from
        while !stop() {
            let b = read(at, step + want.count - 1)
            if b.count < want.count { return nil }
            let hit: Int? = b.withUnsafeBufferPointer { p in
                var i = 0; let end = p.count - want.count
                while i <= end { if low(p[i]) == first { var k = 1; while k < want.count, low(p[i + k]) == want[k] { k += 1 }; if k == want.count { return i } }; i += 1 }
                return nil
            }
            if let h = hit { return at + h }
            at += step
        }
        return nil
    }
}
