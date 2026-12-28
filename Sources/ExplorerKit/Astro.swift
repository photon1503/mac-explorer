import Compression
import Foundation

/// Images of astronomy: FITS, also packed as .fz, and the XISF of PixInsight. Reads the header alone, or the pixels row by row.
final class AstroFile {
    struct Keyword: Equatable { var name: String, value: String, comment = "" }
    enum Format: Int { case u8 = 1, i16, u16, i32, u32, f32, i64, u64, f64; var bytes: Int { self == .u8 ? 1 : rawValue <= 3 ? 2 : rawValue <= 6 ? 4 : 8 }; var isFloat: Bool { self == .f32 || self == .f64 } }
    typealias Fetch = (_ at: Int64, _ count: Int) throws -> Data

    private(set) var keywords: [Keyword] = []
    private(set) var width = 0, height = 0, channels = 1
    private(set) var format = Format.u16
    private var index: [String: String] = [:]
    // Where the pixels are, and how to read them.
    private var at: Int64 = 0, length: Int64 = 0, isBig = true, scale = 1.0, zero = 0.0, isMixed = false, flips = false
    private var range: (Double, Double)?
    private var packed: (kind: String, shuffle: Int, blocks: [(from: Int, to: Int)])?, inline: Data?, tiles: Tiles?
    private let name: String

    static func isOne(_ name: String) -> Bool { let n = name.lowercased(); return [".fits", ".fit", ".fts", ".xisf", ".fits.fz", ".fit.fz"].contains { n.hasSuffix($0) } }
    static func isOne(_ i: FileItem) -> Bool { !i.isFolder && !i.isPackage && isOne(i.name) }
    static func kind(_ name: String) -> String? { isOne(name) ? name.lowercased().hasSuffix(".xisf") ? "XISF image" : "FITS image" : nil }

    subscript(_ key: String) -> String? { index[key.uppercased()] }
    private func bad(_ why: String = "is damaged or no image that can be shown") -> OperationError { OperationError("“\(name)” \(why).") }

    convenience init(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw OperationError("“\(url.lastPathComponent)”: \(String(cString: strerror(errno))).") }
        defer { close(fd) }
        try self.init(url.lastPathComponent) { at, n in try Self.read(fd, at, n) }
    }
    init(_ name: String, _ fetch: Fetch) throws {
        self.name = name
        let start = try fetch(0, 16)
        if start.starts(with: Array("XISF0100".utf8)) { try readXISF(start, fetch) } else if start.starts(with: Array("SIMPLE  ".utf8)) { try readFITS(fetch) } else { throw bad("is no FITS or XISF file") }
        for k in keywords where !k.value.isEmpty && index[k.name.uppercased()] == nil { index[k.name.uppercased()] = k.value }
    }
    /// Up to `n` bytes; fewer at the end of the file.
    static func read(_ fd: Int32, _ at: Int64, _ n: Int) throws -> Data {
        guard at >= 0, n >= 0 else { throw OperationError("The file is damaged.") }
        // A damaged header can ask for more than there is.
        var info = stat(); let left = fstat(fd, &info) == 0 ? max(0, Int64(info.st_size) - at) : 0, n = Int(min(Int64(n), left))
        var d = Data(count: n), done = 0
        while done < n {
            let got = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, n - done, off_t(at) + off_t(done)) }
            if got < 0, errno == EINTR { continue }
            if got <= 0 { break }
            done += got
        }
        return done == n ? d : d.prefix(done)
    }

    // MARK: FITS
    private struct Block { var cards: [Keyword] = [], end: Int64 = 0
        func text(_ k: String) -> String? { cards.first { $0.name == k }?.value }
        func int(_ k: String) -> Int? { text(k).flatMap { Double($0) }.flatMap { $0.isFinite && abs($0) < 1e15 ? Int($0) : nil } }
        func number(_ k: String) -> Double? { text(k).flatMap { Double($0.replacingOccurrences(of: "D", with: "E")) } }
    }
    private func readFITS(_ fetch: Fetch) throws {
        var from: Int64 = 0, first: Block?
        for _ in 0..<64 {
            let b = try readCards(from, fetch); let isTable = b.text("XTENSION") == "BINTABLE", z = isTable && b.text("ZIMAGE") == "T" ? "Z" : ""
            if first == nil { first = b }
            let n = b.int("NAXIS") ?? 0, dims = n > 0 && n < 100 ? (1...n).map { b.int("NAXIS\($0)") ?? 0 } : []
            guard dims.allSatisfy({ $0 >= 0 && $0 < 1 << 40 }), let bits = b.int("BITPIX") else { throw bad() }
            var size: Int64 = n == 0 ? 0 : 1
            for d in dims { let (s, over) = size.multipliedReportingOverflow(by: Int64(d)); if over { throw bad() }; size = s }
            let (all, over) = size.multipliedReportingOverflow(by: Int64(abs(bits) / 8)); if over { throw bad() }
            let extra = Int64(b.int("PCOUNT") ?? 0); guard all < 1 << 50, extra >= 0, extra < 1 << 50, z.isEmpty || n == 2 else { throw bad() }
            let data = all + extra
            let zn = z.isEmpty ? n : b.int("ZNAXIS") ?? 0
            if (z == "Z" || !isTable && b.text("XTENSION") != "TABLE"), zn >= 2, let w = b.int(z + "NAXIS1"), let h = b.int(z + "NAXIS2"), w > 0, h > 0 {
                guard w < 1 << 20, h < 1 << 20 else { throw bad() }
                width = w; height = h; channels = zn >= 3 && b.int(z + "NAXIS3") == 3 ? 3 : 1
                scale = b.number("BSCALE") ?? 1; zero = b.number("BZERO") ?? 0; at = b.end; length = data; flips = b.text("ROWORDER")?.uppercased() == "BOTTOM-UP"
                switch b.int(z + "BITPIX") { case 8?: format = .u8; case 16?: format = .i16; case 32?: format = .i32; case 64?: format = .i64; case .some(-32): format = .f32; case .some(-64): format = .f64; default: throw bad() }
                if !z.isEmpty { tiles = try Tiles(b.cards, at: b.end, rowBytes: dims[0], rows: dims.count > 1 ? dims[1] : 0, format, name) }
                keywords = b.cards
                // What the main header knows about the whole file.
                if let f = first, f.end != b.end { let known = Set(keywords.map(\.name)); keywords += f.cards.filter { !known.contains($0.name) && !["SIMPLE", "EXTEND"].contains($0.name) } }
                return
            }
            from = b.end + (data + 2879) / 2880 * 2880
        }
        throw bad("holds no image")
    }
    private func readCards(_ from: Int64, _ fetch: Fetch) throws -> Block {
        var b = Block(), at = from
        for _ in 0..<2000 {
            let d = [UInt8](try fetch(at, 2880)); guard d.count == 2880 else { throw bad(from == 0 ? "is damaged" : "holds no image") }
            at += 2880
            for i in stride(from: 0, to: 2880, by: 80) {
                let c = d[i..<(i + 80)], name = String(decoding: c.prefix(8), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if name == "END" { b.end = at; return b }
                let isValue = c[i + 8] == 61 && c[i + 9] == 32
                if isValue || name == "HIERARCH" {
                    var rest = String(decoding: c.dropFirst(isValue ? 10 : 9), as: UTF8.self), key = name
                    if !isValue { guard let eq = rest.firstIndex(of: "=") else { continue }; key = rest[..<eq].trimmingCharacters(in: .whitespaces); rest = String(rest[rest.index(after: eq)...]) }
                    let (v, note) = Self.value(rest); b.cards.append(Keyword(name: key, value: v, comment: note))
                } else if name == "CONTINUE", let l = b.cards.indices.last, b.cards[l].value.hasSuffix("&") {
                    let (v, note) = Self.value(String(decoding: c.dropFirst(8), as: UTF8.self)); b.cards[l].value = String(b.cards[l].value.dropLast()) + v; if !note.isEmpty { b.cards[l].comment = note }
                } else if name == "HISTORY" || name == "COMMENT" { b.cards.append(Keyword(name: name, value: "", comment: String(decoding: c.dropFirst(8), as: UTF8.self).trimmingCharacters(in: .whitespaces))) }
            }
        }
        throw bad()
    }
    /// The value of a card and its remark: 'It''s' / so.
    static func value(_ text: String) -> (String, String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("'") else {
            let p = t.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            return (p.first ?? "", p.count > 1 ? p[1] : "")
        }
        var v = "", i = t.index(after: t.startIndex)
        while i < t.endIndex {
            let n = t.index(after: i)
            if t[i] == "'" { if n < t.endIndex, t[n] == "'" { v += "'"; i = t.index(after: n); continue }; i = n; break }
            v.append(t[i]); i = n
        }
        let rest = t[i...].trimmingCharacters(in: .whitespaces)
        while v.hasSuffix(" ") { v.removeLast() }
        return (v, rest.hasPrefix("/") ? rest.dropFirst().trimmingCharacters(in: .whitespaces) : "")
    }

    // MARK: XISF
    private final class Header: NSObject, XMLParserDelegate {
        var image: [String: String]?, keywords: [Keyword] = [], properties: [Keyword] = [], text = "", data: [String: String] = [:]
        private var depth = 0, open: String?, isDone = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if isDone { return }
            switch e {
            case "Image": depth += 1; if image == nil { image = a; text = "" }
            case "FITSKeyword": keywords.append(Keyword(name: a["name"] ?? "", value: AstroFile.value(a["value"] ?? "").0, comment: a["comment"] ?? ""))
            case "Property": if let id = a["id"] { properties.append(Keyword(name: id, value: a["value"] ?? "", comment: a["comment"] ?? "")); open = a["value"] == nil && a["type"] == "String" && a["location"] == nil ? id : nil; text = "" }
            case "Data": if image != nil, depth == 1 { data = a; text = "" }
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if text.utf8.count < 1 << 30 { text += s } }
        var inline = ""
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if isDone { return }
            if e == "Property", open != nil, !properties.isEmpty { properties[properties.count - 1].value = text.trimmingCharacters(in: .whitespacesAndNewlines); open = nil }
            if e == "Data" { inline = text }
            // The first image is the one that is shown.
            if e == "Image" { depth -= 1; if depth == 0 { if inline.isEmpty { inline = text }; isDone = true } }
        }
    }
    /// What PixInsight keeps in properties, under the names that FITS has for it.
    private static let names = ["Observation:Object:Name": "OBJECT", "Instrument:Filter:Name": "FILTER", "Instrument:ExposureTime": "EXPTIME", "Instrument:Camera:Gain": "EGAIN", "Instrument:Camera:Name": "INSTRUME", "Instrument:Telescope:Name": "TELESCOP", "Observation:Time:Start": "DATE-OBS", "Instrument:Sensor:Temperature": "CCD-TEMP", "Instrument:Camera:XBinning": "XBINNING", "Instrument:Sensor:XPixelSize": "XPIXSZ"]
    private func readXISF(_ start: Data, _ fetch: Fetch) throws {
        let n = (0..<4).reduce(0) { $0 | Int(start[start.startIndex + 8 + $1]) << (8 * $1) }
        guard n > 0, n < 256 << 20 else { throw bad() }
        let xml = try fetch(16, n), h = Header(), p = XMLParser(data: xml); guard xml.count == n else { throw bad() }
        p.delegate = h; p.shouldResolveExternalEntities = false; _ = p.parse()
        guard let i = h.image else { throw bad("holds no image") }
        let g = (i["geometry"] ?? "").split(separator: ":").compactMap { Int($0) }
        guard g.count == 3, g.allSatisfy({ $0 > 0 && $0 < 1 << 20 }) else { throw bad("has more or less than two dimensions, which cannot be shown") }
        guard g[0] * g[1] < 1 << 36, g[2] < 1 << 12 else { throw bad() }
        width = g[0]; height = g[1]; channels = g[2] >= 3 && i["colorSpace"] != "Gray" ? 3 : 1; planes = g[2]
        isMixed = i["pixelStorage"] == "Normal"; isBig = i["byteOrder"] == "big"
        switch i["sampleFormat"] { case "UInt8": format = .u8; case "UInt16": format = .u16; case "UInt32": format = .u32; case "UInt64": format = .u64; case "Float32": format = .f32; case "Float64": format = .f64; default: throw bad("has a kind of numbers that cannot be shown") }
        if let b = i["bounds"]?.split(separator: ":").compactMap({ Double($0) }), b.count == 2, b[1] > b[0] { range = (b[0], b[1]) }
        length = Int64(width * height * planes * format.bytes)
        let where_ = (i["location"] ?? "").split(separator: ":").map(String.init)
        if where_.first == "attachment", where_.count == 3, let a = Int64(where_[1]), let l = Int64(where_[2]), a >= 0, l >= 0, a < 1 << 50, l < 1 << 50 { at = a; length = l } else if where_.first == "inline" || where_.first == "embedded" {
            let base = where_.first == "inline" ? where_.last : h.data["encoding"]
            guard base == "base64", let d = Data(base64Encoded: h.inline, options: .ignoreUnknownCharacters) else { throw bad() }
            inline = d; length = Int64(d.count)
        } else { throw bad("keeps its pixels in another file") }
        if let c = (i["compression"] ?? h.data["compression"])?.split(separator: ":").map(String.init), c.count >= 2, let whole = Int(c[1]), whole >= 0, whole < 1 << 40 {
            let kind = c[0].hasSuffix("+sh") ? String(c[0].dropLast(3)) : c[0]
            let parts = (i["subblocks"] ?? h.data["subblocks"] ?? "").split(separator: ":").compactMap { s -> (Int, Int)? in let p = s.split(separator: ",").compactMap { Int($0) }; return p.count == 2 && p[0] >= 0 && p[1] >= 0 ? (p[0], p[1]) : nil }
            packed = (kind, c[0].hasSuffix("+sh") ? (c.count > 2 ? Int(c[2]) ?? format.bytes : format.bytes) : 0, parts.isEmpty ? [(Int(length), whole)] : parts.map { (from: $0.0, to: $0.1) })
        }
        keywords = h.keywords; let known = Set(keywords.map { $0.name.uppercased() })
        for q in h.properties { if let n = Self.names[q.name], !known.contains(n), !q.value.isEmpty { keywords.append(Keyword(name: n, value: q.value, comment: q.name)) } }
        keywords += h.properties.filter { !$0.value.isEmpty }
    }
    private var planes = 1

    // MARK: Pixels
    /// Rows as numbers. Uses one buffer, so one thread at a time.
    final class Rows {
        fileprivate let f: AstroFile, fd: Int32, data: Data?, floats: [Float]?
        private var buffer: UnsafeMutableRawPointer, room: Int
        fileprivate init(_ f: AstroFile, _ url: URL) throws {
            self.f = f; fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC); room = f.width * f.format.bytes * (f.isMixed ? f.planes : 1); buffer = .allocate(byteCount: max(room, 16), alignment: 16)
            var d: Data?, t: [Float]?
            do {
                guard fd >= 0 else { throw f.bad("cannot be opened") }
                if let tiles = f.tiles { t = try tiles.unpack(fd, f) } else if f.packed != nil { d = try f.unpack(try f.inline ?? AstroFile.read(fd, f.at, Int(f.length))) } else { d = f.inline }
            } catch { buffer.deallocate(); if fd >= 0 { close(fd) }; throw error }
            data = d; floats = t
        }
        deinit { buffer.deallocate(); if fd >= 0 { close(fd) } }
        /// The row as it is shown, from the top.
        func read(_ y: Int, _ c: Int, _ out: UnsafeMutablePointer<Float>) throws {
            let w = f.width, y = f.flips ? f.height - 1 - y : y, s = Float(f.scale), z = Float(f.zero)
            if let t = floats {
                let from = (c * f.height + y) * w
                t.withUnsafeBufferPointer { p in for x in 0..<w { out[x] = p[from + x] * s + z } }
                return
            }
            let from = f.isMixed ? y * room : (c * f.height + y) * room
            if let d = data {
                guard from + room <= d.count else { throw f.bad() }
                d.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress! + from, byteCount: room) }
            } else {
                var done = 0
                while done < room { let n = pread(fd, buffer + done, room - done, off_t(f.at) + off_t(from + done)); if n < 0, errno == EINTR { continue }; guard n > 0 else { throw f.bad("is not complete") }; done += n }
            }
            let step = f.isMixed ? f.planes : 1, first = f.isMixed ? c : 0, big = f.isBig
            func each<T: FixedWidthInteger>(_ t: T.Type) { let p = buffer.assumingMemoryBound(to: T.self); for x in 0..<w { let v = p[x * step + first]; out[x] = Float(big ? T(bigEndian: v) : T(littleEndian: v)) } }
            switch f.format {
            case .u8: let p = buffer.assumingMemoryBound(to: UInt8.self); for x in 0..<w { out[x] = Float(p[x * step + first]) }
            case .i16: each(Int16.self); case .u16: each(UInt16.self); case .i32: each(Int32.self); case .u32: each(UInt32.self); case .i64: each(Int64.self); case .u64: each(UInt64.self)
            case .f32: let p = buffer.assumingMemoryBound(to: UInt32.self); for x in 0..<w { let v = p[x * step + first]; out[x] = Float(bitPattern: big ? v.byteSwapped : v) }
            case .f64: let p = buffer.assumingMemoryBound(to: UInt64.self); for x in 0..<w { let v = p[x * step + first]; out[x] = Float(Double(bitPattern: big ? v.byteSwapped : v)) }
            }
            if s != 1 || z != 0 { for x in 0..<w { out[x] = out[x] * s + z } }
        }
    }
    func rows(_ url: URL) throws -> Rows { try Rows(self, url) }
    /// The numbers that stand for black and white, when the file says so or its kind has fixed ones.
    var known: (Double, Double)? {
        if let r = range { return r }
        switch format {
        case .u8: return (0, 255)
        case .u16: return (0, 65535)
        case .i16: return zero == 32768 && scale == 1 ? (0, 65535) : nil
        case .u32: return (0, 4294967295)
        case .i32: return zero == 2147483648 && scale == 1 ? (0, 4294967295) : nil
        case .u64: return (0, 18446744073709551615)
        default: return nil
        }
    }

    /// Unpacks one block whose size is known.
    static func inflate(_ d: Data, _ size: Int, _ how: compression_algorithm) -> Data? {
        guard size > 0 else { return Data() }
        guard !d.isEmpty, size < 16 << 30 else { return nil }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        let n = d.withUnsafeBytes { compression_decode_buffer(out, size, $0.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, how) }
        guard n == size else { out.deallocate(); return nil }
        return Data(bytesNoCopy: out, count: size, deallocator: .custom { p, _ in p.deallocate() })
    }
    /// The bytes of each number were put apart, the first of all, then the second of all.
    static func gather(_ d: Data, _ size: Int) -> Data {
        let n = d.count / max(size, 1); guard size > 1, n > 0 else { return d }
        var out = Data(count: d.count)
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) -> Void in d.withUnsafeBytes { (i: UnsafeRawBufferPointer) -> Void in
            for b in 0..<size { let from = b * n; for k in 0..<n { o[k * size + b] = i[from + k] } }
            for k in (n * size)..<d.count { o[k] = i[k] }
        } }
        return out
    }
    private func unpack(_ d: Data) throws -> Data {
        guard let p = packed else { return d }
        let how: compression_algorithm
        switch p.kind { case "zlib": how = COMPRESSION_ZLIB; case "lz4", "lz4hc": how = COMPRESSION_LZ4_RAW; default: throw bad("is packed with \(p.kind), which Simple Explorer cannot read yet") }
        var out = Data(), from = d.startIndex
        for b in p.blocks {
            guard b.from <= d.endIndex - from, b.to <= width * height * planes * 8 else { throw bad() }
            // zlib has two bytes before the packed ones.
            let part = d[from..<(from + b.from)]; from += b.from
            guard let u = Self.inflate(p.kind == "zlib" ? part.dropFirst(2) : part, b.to, how) else { throw bad() }
            if p.blocks.count == 1 { out = u } else { out.append(u) }
        }
        return p.shuffle > 1 ? Self.gather(out, p.shuffle) : out
    }

    // MARK: Packed FITS (fpack)
    /// The image in pieces, each a row of a table.
    struct Tiles {
        struct Column { var at: Int, isLong = false, type: Character }
        var at: Int64, heap: Int64, rowBytes: Int, rows: Int, size: [Int], dims: [Int], kind: String, block = 32, bytes = 4, format: Format
        var data: Column?, plain: Column?, scale: Column?, zero: Column?, fixedScale: Double?, fixedZero: Double?, blank: Int?, name: String
        init(_ cards: [Keyword], at: Int64, rowBytes: Int, rows: Int, _ format: Format, _ name: String) throws {
            func text(_ k: String) -> String? { cards.first { $0.name == k }?.value }
            func int(_ k: String) -> Int? { text(k).flatMap { Double($0) }.flatMap { abs($0) < 1e15 ? Int($0) : nil } }
            self.at = at; self.rowBytes = rowBytes; self.rows = rows; self.format = format; self.name = name; heap = at + Int64(int("THEAP") ?? rowBytes * rows)
            kind = text("ZCMPTYPE") ?? ""; let n = min(int("ZNAXIS") ?? 2, 3)
            dims = (1...n).map { int("ZNAXIS\($0)") ?? 1 }; size = (1...n).map { int("ZTILE\($0)") ?? ($0 == 1 ? int("ZNAXIS1") ?? 1 : 1) }
            for i in 1...9 { if text("ZNAME\(i)") == "BLOCKSIZE" { block = int("ZVAL\(i)") ?? 32 }; if text("ZNAME\(i)") == "BYTEPIX" { bytes = int("ZVAL\(i)") ?? 4 } }
            fixedScale = text("ZSCALE").flatMap(Double.init); fixedZero = text("ZZERO").flatMap(Double.init); blank = int("ZBLANK")
            var x = 0
            for i in 1...max(1, min(int("TFIELDS") ?? 0, 999)) {
                let form = text("TFORM\(i)") ?? "", digits = form.prefix { $0.isNumber }, count = Int(digits) ?? 1, rest = form.dropFirst(digits.count); guard let t = rest.first else { continue }
                let c = Column(at: x, isLong: t == "Q", type: rest.dropFirst().first ?? "B")
                switch text("TTYPE\(i)") { case "COMPRESSED_DATA": data = c; case "GZIP_COMPRESSED_DATA", "UNCOMPRESSED_DATA": plain = c; case "ZSCALE": scale = c; case "ZZERO": zero = c; default: break }
                x += t == "X" ? (count + 7) / 8 : count * ((["L": 1, "B": 1, "A": 1, "I": 2, "J": 4, "E": 4, "K": 8, "D": 8, "C": 8, "P": 8, "M": 16, "Q": 16] as [Character: Int])[t] ?? 1)
            }
            guard x <= rowBytes, block > 0, rows >= 0, size.allSatisfy({ $0 > 0 }), dims.allSatisfy({ $0 > 0 }), data != nil else { throw OperationError("“\(name)” is damaged.") }
        }
        func unpack(_ fd: Int32, _ f: AstroFile) throws -> [Float] {
            let bad = OperationError("“\(name)” is damaged."), w = f.width, h = f.height, all = w * h * f.channels
            guard all <= 1 << 29, rowBytes > 0, Int64(rowBytes) * Int64(rows) < 1 << 31 else { throw bad }
            let table = try AstroFile.read(fd, at, rowBytes * rows); guard table.count == rowBytes * rows else { throw bad }
            func big(_ at: Int, _ n: Int) -> UInt64 { var v: UInt64 = 0; for i in 0..<n { v = v << 8 | UInt64(table[table.startIndex + at + i]) }; return v }
            func piece(_ c: Column, _ r: Int) throws -> Data {
                let p = r * rowBytes + c.at, l = c.isLong ? 8 : 4, n = big(p, l), from = big(p + l, l)
                guard n < 1 << 31, from < 1 << 50 else { throw bad }
                let d = n == 0 ? Data() : try AstroFile.read(fd, heap + Int64(from), Int(n)); guard d.count == Int(n) else { throw bad }; return d
            }
            func real(_ c: Column?, _ r: Int) -> Double? { c.map { Double(bitPattern: big(r * rowBytes + $0.at, 8)) } }
            var out = [Float](repeating: 0, count: all)
            let tx = size[0], ty = size.count > 1 ? size[1] : 1, tz = size.count > 2 ? size[2] : 1, nx = (w + tx - 1) / tx, ny = (h + ty - 1) / ty
            for r in 0..<rows {
                let x0 = (r % nx) * tx, y0 = (r / nx % ny) * ty, z0 = r / nx / ny * tz; if z0 >= f.channels { break }
                let cw = min(tx, w - x0), ch = min(ty, h - y0), cz = min(tz, (dims.count > 2 ? dims[2] : 1) - z0), n = cw * ch * cz
                let d = try piece(data!, r); var v: [Float], s = 1.0, z = 0.0
                if d.isEmpty { guard let c = plain else { throw bad }; let raw = try piece(c, r); v = try Self.numbers(Self.gunzip(raw, n * format.bytes, bad), n, format, bad) } else {
                    // Fractions are kept as whole numbers with a step and a start for each piece.
                    if let a = real(scale, r) ?? fixedScale { s = a; z = real(zero, r) ?? fixedZero ?? 0 }
                    let isScaled = format.isFloat && (scale != nil || fixedScale != nil)
                    let kindOf: Format = isScaled ? .i32 : format
                    switch kind {
                    case "RICE_1", "RICE_ONE": v = try Self.rice([UInt8](d), n, block, isScaled ? 4 : bytes, bad); if kindOf == .u8 { for i in 0..<n where v[i] < 0 { v[i] += 256 } }
                    case "GZIP_1": v = try Self.numbers(Self.gunzip(d, n * kindOf.bytes, bad), n, kindOf, bad)
                    case "GZIP_2": v = try Self.numbers(AstroFile.gather(Self.gunzip(d, n * kindOf.bytes, bad), kindOf.bytes), n, kindOf, bad)
                    case "NOCOMPRESS": v = try Self.numbers(d, n, kindOf, bad)
                    default: throw OperationError("“\(name)” is packed with \(kind), which Simple Explorer cannot read yet.")
                    }
                    if isScaled { let b = Float(blank ?? -2147483648); for i in 0..<n { v[i] = v[i] == b ? .nan : Float(Double(v[i]) * s + z) } }
                }
                var i = 0
                for zz in z0..<(z0 + cz) { for y in y0..<(y0 + ch) { if zz < f.channels { let to = (zz * h + y) * w + x0; for x in 0..<cw { out[to + x] = v[i + x] } }; i += cw } }
            }
            return out
        }
        static func numbers(_ d: Data, _ n: Int, _ f: Format, _ bad: Error) throws -> [Float] {
            guard d.count >= n * f.bytes else { throw bad }
            return d.withUnsafeBytes { b in (0..<n).map { i in
                func int<T: FixedWidthInteger>(_ t: T.Type) -> T { T(bigEndian: b.loadUnaligned(fromByteOffset: i * f.bytes, as: T.self)) }
                switch f { case .u8: return Float(b[i]); case .i16: return Float(int(Int16.self)); case .u16: return Float(int(UInt16.self)); case .i32: return Float(int(Int32.self)); case .u32: return Float(int(UInt32.self)); case .i64: return Float(int(Int64.self)); case .u64: return Float(int(UInt64.self)); case .f32: return Float(bitPattern: int(UInt32.self)); case .f64: return Float(Double(bitPattern: int(UInt64.self))) }
            } }
        }
        static func gunzip(_ d: Data, _ size: Int, _ bad: Error) throws -> Data {
            let b = [UInt8](d.prefix(1024)); guard b.count > 18, b[0] == 0x1F, b[1] == 0x8B else { throw bad }
            var at = 10
            if b[3] & 4 != 0 { at += 2 + Int(b[10]) + Int(b[11]) << 8 }
            for f in [8, 16] as [UInt8] where b[3] & f != 0 { while at < b.count, b[at] != 0 { at += 1 }; at += 1 }
            if b[3] & 2 != 0 { at += 2 }
            guard at < d.count, let u = AstroFile.inflate(d.dropFirst(at), size, COMPRESSION_ZLIB) else { throw bad }
            return u
        }
        /// The Rice code as fpack writes it: differences of neighbours, in blocks with a common width.
        static func rice(_ d: [UInt8], _ n: Int, _ block: Int, _ bytes: Int, _ bad: Error) throws -> [Float] {
            guard [1, 2, 4].contains(bytes), block > 0, d.count >= bytes + 1 else { throw bad }
            let head = bytes == 4 ? 5 : bytes == 2 ? 4 : 3, most = bytes == 4 ? 25 : bytes == 2 ? 14 : 6, wide = 1 << head
            var out = [Float](repeating: 0, count: n), last: UInt32 = 0, at = 0
            for _ in 0..<bytes { last = last << 8 | UInt32(d[at]); at += 1 }
            var bits: UInt64 = 0, have = 0
            func need(_ k: Int) throws { while have < k { guard at < d.count else { if at < d.count + 8 { bits <<= 8; have += 8; at += 1; continue }; throw bad }; bits = bits << 8 | UInt64(d[at]); at += 1; have += 8 } }
            func take(_ k: Int) throws -> UInt32 { if k == 0 { return 0 }; try need(k); have -= k; return UInt32(truncatingIfNeeded: bits >> UInt64(have) & (1 << UInt64(k) - 1)) }
            var i = 0
            while i < n {
                let fs = Int(try take(head)) - 1, end = min(n, i + block)
                while i < end {
                    var diff: UInt32 = 0
                    if fs == most { diff = try take(wide) } else if fs >= 0 {
                        var zeros: UInt32 = 0; while try take(1) == 0 { zeros += 1; if zeros > 1 << 26 { throw bad } }
                        diff = zeros << UInt32(fs) | (try take(fs))
                    }
                    last = last &+ (diff & 1 != 0 ? ~(diff >> 1) : diff >> 1)
                    out[i] = bytes == 4 ? Float(Int32(bitPattern: last)) : bytes == 2 ? Float(Int16(truncatingIfNeeded: last)) : Float(UInt8(truncatingIfNeeded: last)); i += 1
                }
            }
            return out
        }
    }
}
