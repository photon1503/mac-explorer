import Foundation

struct OperationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Everything that changes files. Nothing here overwrites or erases an existing
/// item without being told to: replaced ones go to the Trash, or on disks without
/// one are deleted after the new one is complete. Safe to call off the main thread.
enum Operations {
    enum Clash { case keepBoth, replace, skip, cancel }

    struct Outcome {
        var created: [URL] = []
        var moves: [(from: URL, to: URL)] = []
        var error: Error?
    }

    /// True for anything at this path, broken links included.
    static func exists(_ url: URL) -> Bool {
        if Remote.isRemote(url) { return (try? Remote.attributes(url)) != nil }
        var info = stat()
        return lstat(url.path, &info) == 0 || Zip.isInside(url) && Zip.entry(url) != nil
    }

    /// As `exists`, but a lost connection is an error and not a no.
    private static func there(_ url: URL) throws -> Bool { Remote.isRemote(url) ? try Remote.attributes(url) != nil : exists(url) }

    static func remove(_ url: URL) throws { if Remote.isRemote(url) { try Remote.remove(url) } else { try FileManager.default.removeItem(at: url) } }
    /// Within one disk or server.
    private static func moveItem(_ a: URL, _ b: URL) throws {
        if Remote.isRemote(a) || Remote.isRemote(b) { try Remote.move(a, to: b) } else { try FileManager.default.moveItem(at: a, to: b) }
    }

    private static func info(_ url: URL, followLink: Bool = false) -> stat? {
        var info = stat()
        return (followLink ? stat(url.path, &info) : lstat(url.path, &info)) == 0 ? info : nil
    }

    static func same(_ a: URL, _ b: URL, followLinks: Bool = false) -> Bool {
        if Remote.isRemote(a) || Remote.isRemote(b) { return Remote.same(a, b) }
        guard let x = info(a, followLink: followLinks), let y = info(b, followLink: followLinks) else { return false }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    static func isRealFolder(_ url: URL) -> Bool { Remote.isRemote(url) ? (try? Remote.attributes(url))?.isFolder ?? false : info(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? (Zip.isInside(url) && Zip.entry(url)?.isFolder == true) }

    /// Whether `url` is `folder` or lies somewhere below it, with links resolved.
    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        if Remote.isRemote(url) || Remote.isRemote(folder) { return Remote.isInside(url, folder) }
        guard isRealFolder(folder) else { return false }
        var at = Files.real(url)
        while true {
            if same(at, folder) { return true }
            if at.path == "/" || at.path.isEmpty { return false }
            at = Files.parent(at)
        }
    }

    static func freeName(_ name: String, in dir: URL, isFolder: Bool, copy: Bool = false) -> String {
        if !copy && !exists(Files.child(dir, name)) { return name }
        let (stem, ext) = Files.split(name, isFolder: isFolder)
        for i in 1... {
            let try_ = copy ? "\(stem) - Copy\(i > 1 ? " (\(i))" : "")\(ext)" : "\(stem) (\(i + 1))\(ext)"
            if !exists(Files.child(dir, try_)) { return try_ }
        }
        return name
    }

    static func trash(_ url: URL) throws {
        if Remote.isRemote(url) { throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError) }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Network shares often have no Trash.
    static func hasNoTrash(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == NSCocoaErrorDomain && e.code == NSFeatureUnsupportedError
    }

    static func transfer(_ sources: [URL], to dest: URL, move: Bool,
                         trash: (URL) throws -> Void = Operations.trash,
                         job: TransferJob = TransferJob(),
                         clash: (_ name: String, _ more: Bool) -> (Clash, all: Bool)) -> Outcome {
        var out = Outcome(), rule: Clash?
        do {
            if Zip.split(dest) != nil { throw OperationError("Nothing can be put into a zip file that is already there. Extract it first.") }
            if move, sources.contains(where: Zip.isInside) { throw OperationError("Files can only be copied out of a zip file, not moved.") }
            for (i, src) in sources.enumerated() {
                var name = src.lastPathComponent, old: URL?
                try job.check(); job.begin(i + 1, name)
                guard try there(src) else { throw OperationError("“\(name)” does not exist any more.") }
                // Linux keeps "ä" as one letter, the Mac may have it as two.
                if Remote.isRemote(dest) { name = name.precomposedStringWithCanonicalMapping }
                let folder = isRealFolder(src)
                if isInside(dest, src) { throw OperationError("“\(name)” cannot be put inside itself.") }
                let target = Files.child(dest, name)
                if try there(target) {
                    if same(src, target), same(Files.parent(src), dest, followLinks: true) {
                        if move { continue }
                        name = freeName(name, in: dest, isFolder: folder, copy: true)
                    } else {
                        if isInside(Files.parent(src), target) { throw OperationError("“\(name)” is inside the folder it would replace.") }
                        var choice = rule
                        if choice == nil {
                            let answer = clash(name, i + 1 < sources.count)
                            choice = answer.0
                            if answer.all { rule = answer.0 }
                        }
                        switch choice! {
                        case .cancel: return out
                        case .skip: continue
                        case .replace: old = target
                        case .keepBoth: name = freeName(name, in: dest, isFolder: folder)
                        }
                    }
                }
                let final = Files.child(dest, name)
                try put(src, final, over: old, move: move, trash: trash, job: job)
                if move { out.moves.append((src, final)) }
                out.created.append(final)
            }
        } catch is TransferJob.Cancelled {
        } catch { out.error = error }
        return out
    }

    /// Copies or moves one item. The one that it replaces goes only when the new one is complete.
    private static func put(_ src: URL, _ final: URL, over old: URL?, move: Bool, trash: (URL) throws -> Void, job: TransferJob) throws {
        guard let old = old else {
            if move { try Copier.move(src, to: final, job: job) } else { try Copier.copy(src, to: final, job: job) }
            return
        }
        let dir = Files.parent(final), far = Remote.isRemote(src) || Remote.isRemote(final)
        let quick = move && (far ? Remote.sameServer(src, final) : info(src)?.st_dev == info(dir, followLink: true)?.st_dev)
        let ready = quick ? src : Files.child(dir, freeName("\(final.lastPathComponent) (copying)", in: dir, isFolder: true))
        let copied: Copied? = try quick ? nil : Copier.copy(src, to: ready, job: job)
        var aside: URL?
        do {
            do { try trash(old) } catch where hasNoTrash(error) {
                let away = Files.child(dir, freeName("\(final.lastPathComponent) (replaced)", in: dir, isFolder: true))
                try moveItem(old, away); aside = away
            }
            try moveItem(ready, final)
        } catch {
            if let a = aside, !exists(final) { try? moveItem(a, final) }
            if !quick { try? remove(ready) } // only the copy made above
            throw error
        }
        if let a = aside { try remove(a) }
        if move { try copied?.removeOriginals() }
    }

    /// Links to the files, as "Paste shortcut" makes them.
    static func link(_ sources: [URL], in dir: URL) -> Outcome {
        var out = Outcome()
        do {
            for src in sources {
                let (stem, ext) = Files.split(src.lastPathComponent, isFolder: isRealFolder(src))
                let url = Files.child(dir, freeName("\(stem) - Shortcut\(ext)", in: dir, isFolder: false))
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: src)
                out.created.append(url)
            }
        } catch { out.error = error }
        return out
    }

    /// Puts files of one folder into a new zip beside them.
    static func zip(_ sources: [URL], in dir: URL) -> Outcome {
        var out = Outcome()
        do {
            guard let first = sources.first else { return out }
            guard sources.allSatisfy({ same(Files.parent($0), Files.parent(first)) }) else { throw OperationError("Choose files from one folder.") }
            let stem = sources.count == 1 ? Files.split(first.lastPathComponent, isFolder: isRealFolder(first)).stem : dir.lastPathComponent
            let url = Files.child(dir, freeName(stem + ".zip", in: dir, isFolder: false))
            do { try run("/usr/bin/zip", ["-qry", url.path] + sources.map { "./" + $0.lastPathComponent }, in: Files.parent(first)) }
            catch { try? FileManager.default.removeItem(at: url); throw error } // only the unfinished zip made above
            out.created = [url]
        } catch { out.error = error }
        return out
    }

    /// Unpacks each zip into a new folder of its name.
    static func unzip(_ sources: [URL], in dir: URL) -> Outcome {
        var out = Outcome()
        do {
            for src in sources {
                let url = Files.child(dir, freeName(Files.split(src.lastPathComponent, isFolder: false).stem, in: dir, isFolder: true))
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                out.created.append(url)
                try run("/usr/bin/ditto", ["-x", "-k", src.path, url.path], in: dir)
            }
        } catch { out.error = error }
        return out
    }

    static func run(_ tool: String, _ arguments: [String], in dir: URL) throws {
        let p = Process(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments; p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice; p.standardError = errors
        try p.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw OperationError(text.isEmpty ? "The archive could not be processed." : text) }
    }

    static func rename(_ url: URL, to name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains(":") {
            throw OperationError("A name cannot be empty or contain “/” or “:”.")
        }
        let target = Files.child(Files.parent(url), name)
        if exists(target), !same(url, target) { throw OperationError("An item named “\(name)” already exists here.") }
        try relocate(url, to: target)
        return target
    }

    /// Undoes moves and renames, last one first.
    static func undo(_ moves: [(from: URL, to: URL)]) -> Outcome {
        var out = Outcome()
        do {
            for m in moves.reversed() {
                if exists(m.from), !same(m.from, m.to) { throw OperationError("Cannot undo: “\(m.from.lastPathComponent)” exists again.") }
                try relocate(m.to, to: m.from)
                out.created.append(m.from)
            }
        } catch { out.error = error }
        return out
    }

    static func relocate(_ a: URL, to b: URL) throws {
        // A change of upper and lower case only is the same file on most Mac disks, which moveItem may refuse.
        if exists(b), same(a, b) {
            guard a.path.caseInsensitiveCompare(b.path) == .orderedSame else { throw OperationError("“\(b.lastPathComponent)” already exists.") }
            if Darwin.rename(a.path, b.path) != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        } else {
            try moveItem(a, b)
        }
    }

    static func newFolder(in dir: URL) throws -> URL {
        let url = Files.child(dir, freeName("New folder", in: dir, isFolder: true))
        if Remote.isRemote(url) { try Remote.makeFolder(url) } else { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        return url
    }

    static func newTextFile(in dir: URL) throws -> URL {
        let url = Files.child(dir, freeName("New Text Document.txt", in: dir, isFolder: false))
        if Remote.isRemote(url) { try Remote.makeFile(url) } else { try Data().write(to: url, options: .withoutOverwriting) }
        return url
    }
}
