import Foundation

/// How far a copy or move has come. Written by the thread that copies and read by the window.
final class TransferJob {
    struct State { var total: Int64?, done: Int64 = 0, index = 0, name = "" }
    struct Cancelled: Error {}

    let title: String, verb: String, count: Int, started = Date()
    /// Copies on the same disk share their data and take no time; tests turn that off.
    var clones = true
    var onProgress: () -> Void = {}
    private let lock = NSLock()
    private var now = State(), finished: Int64 = 0, stopped = false
    fileprivate var failure: Int32?

    init(_ title: String = "", verb: String = "", count: Int = 0) { self.title = title; self.verb = verb; self.count = count }
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var state: State { locked { now } }
    var isCancelled: Bool { locked { stopped } }
    func cancel() { locked { stopped = true } }
    func check() throws { if isCancelled { throw Cancelled() } }
    func setTotal(_ n: Int64) { locked { now.total = n } }
    func begin(_ index: Int, _ name: String) { locked { now.index = index; now.name = name } }
    func file(_ name: String) { locked { now.name = name } }
    func partly(_ bytes: Int64) { locked { now.done = finished &+ bytes }; onProgress() }
    /// For several files at once.
    func advance(_ bytes: Int64) { locked { finished = finished &+ bytes; now.done = finished }; onProgress() }
    func finish(_ bytes: Int64) { locked { finished = finished &+ bytes; now.done = finished }; onProgress() }
}

/// Copies as the system does, with attributes, dates and links, but can say how far it is and can be stopped.
enum Copier {
    private static func failure(_ code: Int32, _ path: String) -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "“\((path as NSString).lastPathComponent)”: \(String(cString: strerror(code)))."])
    }

    /// The target must not exist. What was begun is removed again when this fails or is cancelled.
    @discardableResult static func copy(_ src: URL, to dst: URL, job: TransferJob) throws -> Copied {
        if Zip.isInside(src) { if Remote.isRemote(dst) { try Zip.copy(src, toServer: dst, job: job) } else { try Zip.copy(src, to: dst, job: job) }; return Copied() }
        if Remote.isRemote(src) || Remote.isRemote(dst) { return try Remote.copy(src, to: dst, job: job) }
        if Operations.exists(dst) { throw failure(EEXIST, dst.path) }
        var copied = Copied()
        do { try item(src.path, dst.path, job, &copied); return copied } catch {
            if (error as NSError).code != Int(EEXIST) { discard(dst) }
            throw error
        }
    }

    private static func item(_ a: String, _ b: String, _ job: TransferJob, _ copied: inout Copied) throws {
        try job.check()
        var info = stat()
        guard lstat(a, &info) == 0 else { throw failure(errno, a) }
        let url = URL(fileURLWithPath: a, isDirectory: false); copied.add(url, try Remote.local(url))
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            guard mkdir(b, 0o700) == 0 else { throw failure(errno, b) }
            for name in try FileManager.default.contentsOfDirectory(atPath: a) { try autoreleasepool { try item(a + "/" + name, b + "/" + name, job, &copied) } }
            // Last, so that a read-only folder can be filled and keeps its date.
            if copyfile(a, b, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_ACL | COPYFILE_XATTR | COPYFILE_NOFOLLOW)) != 0 { chmod(b, info.st_mode & 0o7777) }
        case S_IFREG, S_IFLNK: try file(a, b, Int64(info.st_size), job)
        default: throw OperationError("“\((a as NSString).lastPathComponent)” is not a file that can be copied.")
        }
    }

    private static func file(_ a: String, _ b: String, _ size: Int64, _ job: TransferJob) throws {
        job.file((a as NSString).lastPathComponent); job.failure = nil
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let report: copyfile_callback_t = { what, stage, state, _, _, context in
            let code = errno
            guard let context = context else { return COPYFILE_QUIT }
            let job = Unmanaged<TransferJob>.fromOpaque(context).takeUnretainedValue()
            if job.isCancelled { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR {
                // An attribute that the other disk cannot keep is no reason to stop. Anything else is:
                // going on after a failed write would leave a damaged copy that looks complete.
                if what == COPYFILE_COPY_XATTR { return COPYFILE_CONTINUE }
                job.failure = code; return COPYFILE_QUIT
            }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var n: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n) == 0 { job.partly(Int64(n)) }
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(report, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(job).toOpaque())
        let plain = COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC
        if copyfile(a, b, state, copyfile_flags_t(job.clones ? COPYFILE_CLONE : plain)) != 0 {
            let code = job.failure ?? errno
            try job.check()
            // Some disks refuse a detail such as the owner; the system knows more ways around that.
            guard [ENOTSUP, EPERM, EACCES, EINVAL].contains(code) else { throw failure(code, b) }
            unlink(b)
            try FileManager.default.copyItem(atPath: a, toPath: b)
        }
        try job.check()
        job.finish(size)
    }

    /// Removes an unfinished copy, also where it already has read-only folders.
    private static func discard(_ url: URL) {
        guard Operations.exists(url), (try? FileManager.default.removeItem(at: url)) == nil else { return }
        lchflags(url.path, 0); if Operations.isRealFolder(url) { chmod(url.path, 0o700) }
        let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let u = all?.nextObject() as? URL { lchflags(u.path, 0); if Operations.isRealFolder(u) { chmod(u.path, 0o700) } }
        try? FileManager.default.removeItem(at: url)
    }

    /// Moves at once on the same disk, else copies and then removes the original.
    static func move(_ src: URL, to dst: URL, job: TransferJob) throws {
        try job.check()
        if Remote.isRemote(src) || Remote.isRemote(dst) {
            // Between two disks of a server a move is a copy, too.
            if Remote.sameServer(src, dst) { do { try Remote.move(src, to: dst); return } catch let e as SFTP.Refused where e.code == 4 {} }
            let copied = try copy(src, to: dst, job: job); try job.check()
            do { try copied.removeOriginals() } catch { throw OperationError("“\(src.lastPathComponent)” was copied, but the original could not be removed completely. \(error.localizedDescription)") }
            return
        }
        if renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == EXDEV else { try FileManager.default.moveItem(at: src, to: dst); return }
        let copied = try copy(src, to: dst, job: job)
        do { try copied.removeOriginals() } catch {
            throw OperationError("“\(src.lastPathComponent)” was copied, but the original could not be removed completely. \(error.localizedDescription)")
        }
    }
}

/// Adds up what is in files and folders, without following links.
enum Sizes {
    struct Sum: Equatable {
        /// As the files say, and as they take on the disk; files that are only in the cloud take nothing.
        var bytes: Int64 = 0, disk: Int64 = 0
        var files = 0, folders = 0
        /// Something inside could not be read.
        var partial = false
        static func + (a: Sum, b: Sum) -> Sum { Sum(bytes: a.bytes &+ b.bytes, disk: a.disk &+ b.disk, files: a.files + b.files, folders: a.folders + b.folders, partial: a.partial || b.partial) }
    }

    /// Of a file or folder, on this Mac or a server.
    static func total(_ url: URL, stop: () -> Bool = { false }) -> Sum {
        Remote.isRemote(url) ? Remote.sizes(url, stop: stop) : Zip.isInside(url) ? Zip.sizes(url, stop: stop) : of(Files.real(url).path, skip: FolderSizes.skipped(url), stop: stop)
    }

    /// `child` hears the sum of each item directly inside. Folders in `skip` are left out.
    static func of(_ path: String, skip: Set<String> = [], stop: () -> Bool = { false }, child: (String, Sum) -> Void = { _, _ in }) -> Sum {
        var sum = Sum(), sub = Sum()
        var paths: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { free(paths[0]) }
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return Sum(partial: true) }
        defer { fts_close(walk) }
        while !stop(), let e = fts_read(walk) {
            let level = Int(e.pointee.fts_level), kind = Int32(e.pointee.fts_info)
            var one = Sum()
            switch kind {
            case FTS_D:
                if !skip.isEmpty, skip.contains(String(cString: e.pointee.fts_path)) { fts_set(walk, e, FTS_SKIP); if level == 1 { sub = Sum() }; continue }
                if level == 1 { sub = Sum() }
                one.folders = level > 0 ? 1 : 0; one.disk = Int64(e.pointee.fts_statp.pointee.st_blocks) * 512
            case FTS_DP:
                if level == 1 { child(String(cString: e.pointee.fts_path), sub) }
                continue
            case FTS_DNR, FTS_ERR, FTS_NS: one.partial = true
            case FTS_DC, FTS_DOT: continue
            default:
                one.files = 1; one.bytes = Int64(e.pointee.fts_statp.pointee.st_size); one.disk = Int64(e.pointee.fts_statp.pointee.st_blocks) * 512
                if level == 1 { child(String(cString: e.pointee.fts_path), one) }
            }
            sum = sum + one
            if level > 0 { sub = sub + one }
        }
        return sum
    }
}
