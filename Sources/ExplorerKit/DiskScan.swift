import Foundation

/// A folder of a scanned disk, with the sum of everything below it.
final class DiskFolder {
    struct File { let name: String; var bytes: Int64, disk: Int64 }
    let name: String
    /// The scan keeps the top one, and each folder those below it.
    unowned(unsafe) let parent: DiskFolder?
    var files: [File] = [], folders: [DiskFolder] = [], sum = Sizes.Sum()
    /// In a folder with many files the small ones are only counted: millions of names would fill the memory.
    var small = Sizes.Sum()
    init(_ name: String, _ parent: DiskFolder?) { self.name = name; self.parent = parent }
}

/// Reads all sizes below a folder: with several threads, and for each folder all details with one call, which is what makes it fast.
final class DiskScan {
    struct Found {
        var files: [(file: DiskFolder.File, link: UInt64?)] = [], folders: [String] = [], partial = false
    }
    let root: URL, top: DiskFolder
    private let skip: Set<String>, state = NSCondition()
    private var waiting: [(DiskFolder, String)], working = 0, stopped = false, links: Set<UInt64> = []
    private(set) var isDone = false
    static let smallest: Int64 = 65_536, many = 64

    init(_ url: URL) {
        root = Remote.isRemote(url) ? url : Files.real(url); top = DiskFolder(root.lastPathComponent, nil); skip = FolderSizes.skipped(url); waiting = [(top, root.path)]
    }
    func stop() { state.lock(); stopped = true; state.broadcast(); state.unlock() }
    /// Looks at the result, also while it is still growing.
    func look<T>(_ body: () -> T) -> T { state.lock(); defer { state.unlock() }; return body() }

    /// Returns when everything is read or it was stopped.
    func run() {
        let far = Remote.isRemote(root), group = DispatchGroup()
        for _ in 0..<(far ? 3 : max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))) {
            group.enter()
            // Threads of its own: those that wait would else keep the app's other work from starting.
            let t = Thread { [self] in work(far); group.leave() }
            t.qualityOfService = .userInitiated; t.start()
        }
        group.wait(); look { isDone = !stopped }
    }
    private func work(_ far: Bool) {
        let size = 1 << 17, room = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16); defer { room.deallocate() }
        state.lock()
        while true {
            while waiting.isEmpty, working > 0, !stopped { state.wait() }
            guard !stopped, let (folder, path) = waiting.popLast() else { break }
            working += 1; state.unlock()
            let found = autoreleasepool { far ? Self.remote(path) : Self.read(path, room, size) }
            state.lock(); working -= 1; add(found, to: folder, path)
            if waiting.count > 0 || working == 0 { state.broadcast() }
        }
        state.broadcast(); state.unlock()
    }
    private func add(_ found: Found, to folder: DiskFolder, _ path: String) {
        var sum = Sizes.Sum(partial: found.partial), keep: [DiskFolder.File] = []
        let few = found.files.count <= Self.many
        for (f, link) in found.files {
            // A file with two names takes its room once.
            let again = link.map { !links.insert($0).inserted } ?? false
            let f = again ? DiskFolder.File(name: f.name, bytes: 0, disk: 0) : f
            sum.files += 1; sum.bytes = sum.bytes &+ f.bytes; sum.disk = sum.disk &+ f.disk
            if few || f.disk >= Self.smallest { keep.append(f) } else { folder.small.files += 1; folder.small.bytes = folder.small.bytes &+ f.bytes; folder.small.disk = folder.small.disk &+ f.disk }
        }
        folder.files = keep
        let base = path == "/" ? "/" : path + "/"
        for n in found.folders where skip.isEmpty || !skip.contains(base + n) {
            let d = DiskFolder(n, folder); folder.folders.append(d); waiting.append((d, base + n)); sum.folders += 1
        }
        Self.change(folder) { $0 = $0 + sum }
    }
    private static func change(_ folder: DiskFolder, _ body: (inout Sizes.Sum) -> Void) { var at: DiskFolder? = folder; while let f = at { body(&f.sum); at = f.parent } }

    // MARK: Using the result
    func url(_ f: DiskFolder) -> URL {
        var names: [String] = [], at = f
        while let p = at.parent { names.append(at.name); at = p }
        return names.isEmpty ? root : URL(fileURLWithPath: (root.path == "/" ? "" : root.path) + "/" + names.reversed().joined(separator: "/"), isDirectory: false)
    }
    /// The folder at this place, if the scan has it.
    func folder(_ url: URL) -> DiskFolder? {
        let base = root.path == "/" ? "" : root.path
        guard url.path == root.path || url.path.hasPrefix(base + "/") else { return nil }
        var at = top
        for n in url.path.dropFirst(base.count).split(separator: "/") { guard let next = at.folders.first(where: { $0.name == n }) else { return nil }; at = next }
        return at
    }
    /// The largest files below a folder.
    static func largest(_ folder: DiskFolder, _ count: Int = 300) -> [(folder: DiskFolder, file: DiskFolder.File)] {
        var out: [(folder: DiskFolder, file: DiskFolder.File)] = [], least: Int64 = 1, left = [folder]
        func cut() { out.sort { $0.file.disk > $1.file.disk }; if out.count > count { out.removeLast(out.count - count); least = max(1, out.last!.file.disk) } }
        while let f = left.popLast() {
            left += f.folders
            for x in f.files where x.disk >= least { out.append((f, x)) }
            if out.count > count * 8 { cut() }
        }
        cut(); return out
    }
    /// After something was deleted.
    func remove(_ name: String, from folder: DiskFolder) {
        look {
            var gone = Sizes.Sum()
            if let i = folder.folders.firstIndex(where: { $0.name == name }) { gone = folder.folders[i].sum; gone.folders += 1; folder.folders.remove(at: i) }
            else if let i = folder.files.firstIndex(where: { $0.name == name }) { gone = Sizes.Sum(bytes: folder.files[i].bytes, disk: folder.files[i].disk, files: 1); folder.files.remove(at: i) }
            Self.change(folder) { $0.bytes = $0.bytes &- gone.bytes; $0.disk = $0.disk &- gone.disk; $0.files -= gone.files; $0.folders -= gone.folders }
        }
    }

    // MARK: Reading one folder
    private static func remote(_ path: String) -> Found {
        var out = Found()
        let url = URL(fileURLWithPath: path, isDirectory: false)
        guard let all = try? Remote.with(url, again: true, { try Remote.entries($0, Remote.split(url)!.server, $1) }) else { out.partial = true; return out }
        for x in all { if x.attributes.isFolder { out.folders.append(x.name) } else { let n = Int64(clamping: x.attributes.size ?? 0); out.files.append((.init(name: x.name, bytes: n, disk: n), nil)) } }
        return out
    }

    static func read(_ path: String, _ room: UnsafeMutableRawPointer, _ size: Int) -> Found {
        var out = Found()
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { out.partial = true; return out }
        defer { close(fd) }
        let returned: UInt32 = 0x8000_0000, name: UInt32 = 1, device: UInt32 = 2, kind: UInt32 = 8, flags: UInt32 = 0x4_0000, id: UInt32 = 0x200_0000, failed: UInt32 = 0x2000_0000
        let links: UInt32 = 1, onDisk: UInt32 = 4, length: UInt32 = 0x200
        var want = attrlist(); want.bitmapcount = 5
        want.commonattr = returned | name | device | kind | flags | id | failed; want.fileattr = links | onDisk | length
        while true {
            let n = getattrlistbulk(fd, &want, room, size, 0)
            if n == 0 { return out }
            if n < 0 { if errno == EINTR { continue }; return out.files.isEmpty && out.folders.isEmpty ? slowly(path) : { var o = out; o.partial = true; return o }() }
            var at = room
            for _ in 0..<n {
                // Each value follows the one before, in the order of its bit; only those that are marked are there.
                let entry = at; at += Int(entry.loadUnaligned(as: UInt32.self))
                let common = (entry + 4).loadUnaligned(as: UInt32.self), file = (entry + 16).loadUnaligned(as: UInt32.self)
                var p = entry + 24
                func next<T>(_ t: T.Type) -> T { let v = p.loadUnaligned(as: t); p += MemoryLayout<T>.size; return v }
                if common & failed != 0, next(UInt32.self) != 0 { out.partial = true; continue }
                guard common & name != 0 else { continue }
                let offset = Int(p.loadUnaligned(as: Int32.self)), text = String(cString: (p + offset).assumingMemoryBound(to: CChar.self)); p += 8
                let dev = common & device != 0 ? next(UInt32.self) : 0, type = common & kind != 0 ? next(UInt32.self) : 0
                let flag = common & flags != 0 ? next(UInt32.self) : 0, inode = common & id != 0 ? next(UInt64.self) : 0
                if type == 2 {
                    // A folder that is only in the cloud would be fetched by looking into it. It takes no room here.
                    if flag & 0x4000_0000 == 0 { out.folders.append(text) }
                    continue
                }
                let names = file & links != 0 ? next(UInt32.self) : 1, disk = file & onDisk != 0 ? next(Int64.self) : 0, bytes = file & length != 0 ? next(Int64.self) : 0
                out.files.append((.init(name: text, bytes: bytes, disk: disk), names > 1 ? inode ^ UInt64(dev) << 48 : nil))
            }
        }
    }
    /// For disks that do not know the fast way.
    private static func slowly(_ path: String) -> Found {
        var out = Found()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { out.partial = true; return out }
        for n in names {
            var i = stat(); guard lstat(path + "/" + n, &i) == 0 else { out.partial = true; continue }
            if i.st_mode & S_IFMT == S_IFDIR { out.folders.append(n) } else { out.files.append((.init(name: n, bytes: Int64(i.st_size), disk: Int64(i.st_blocks) * 512), i.st_nlink > 1 ? UInt64(i.st_ino) : nil)) }
        }
        return out
    }
}
