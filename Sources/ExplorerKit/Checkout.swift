import AppKit
import UniformTypeIdentifiers

/// Files of servers that are open on this Mac. They are copied here to be shown or opened, and go back when an app saves them.
final class Checkout {
    static let shared = Checkout()
    private final class Entry {
        let item: FileItem, local: URL
        /// As it was when it came or last went back.
        var size: Int64?, modified: Date?, stamp: String, seen: String
        var isOpen = false, isSending = false
        /// Changed here and not on the server yet.
        var unsent = false
        init(_ i: FileItem, _ u: URL) { item = i; local = u; size = i.size; modified = i.modified; stamp = Checkout.stamp(u); seen = stamp }
    }
    private var all: [String: Entry] = [:], older: [Entry] = [], waiting: [() -> Void] = [], coming: [String: [(Result<URL, Error>) -> Void]] = [:], timer: Timer?, number = 0
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q }()
    private lazy var root: URL = {
        // What is left of earlier days goes; nothing newer, which may still be open somewhere.
        let base = Files.clean(FileManager.default.temporaryDirectory).appendingPathComponent("Simple Explorer Servers", isDirectory: true), fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d < Date().addingTimeInterval(-7 * 86400) { try? fm.removeItem(at: u) }
        }
        let mine = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: mine, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return mine
    }()
    /// Asks what to do when the file on the server changed, too: true to replace it. Tests replace it.
    var ask: (String) -> Bool = { name in
        let a = NSAlert(); a.messageText = "“\(name)” was changed on the server, too."
        a.informativeText = "If you replace it, the version on the server is lost. Otherwise your changes stay in the copy that is open here; use Save As in your app to keep them."
        a.addButton(withTitle: "Do Not Replace"); a.addButton(withTitle: "Replace"); return a.runModal() == .alertSecondButtonReturn
    }
    var fail: (String, Error, URL) -> Void = { name, error, local in
        let a = NSAlert(); a.messageText = "“\(name)” could not be saved to the server."
        a.informativeText = error.localizedDescription + "\n\nYour version is still here. Save it once more to try again."
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Show My Version")
        if a.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([local]) }
    }
    static let sent = Notification.Name("explorer.sent")

    private static func stamp(_ u: URL) -> String {
        var i = stat(); return stat(u.path, &i) == 0 ? "\(i.st_mtimespec.tv_sec).\(i.st_mtimespec.tv_nsec) \(i.st_size)" : ""
    }
    /// The copy of just this version, if it is here.
    func ready(_ i: FileItem) -> URL? {
        guard let e = all[i.url.path], Operations.exists(e.local) else { return nil }
        if e.size == i.size, e.modified == i.modified { return e.local }
        // Another version is on the server. What was changed here, is open in a window, or is newer than the list stays.
        let newer = e.modified.map { m in i.modified.map { $0 < m } ?? false } ?? false
        return e.unsent || e.isSending || newer || Self.stamp(e.local) != e.stamp || FileWindow.all.contains { $0.item.url.path == i.url.path } ? e.local : nil
    }
    /// Copies the file here. `quiet` is for a glance: without a window, and after what was asked for before.
    func get(_ i: FileItem, quiet: Bool = false, _ done: @escaping (Result<URL, Error>) -> Void) {
        if let u = ready(i) { done(.success(u)); return }
        let key = i.url.path
        if coming[key] != nil { coming[key]!.append(done); return }
        coming[key] = [done]; number += 1
        let dir = root.appendingPathComponent(String(number), isDirectory: true), local = Files.child(dir, i.name.isEmpty ? "file" : i.name)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func finish(_ error: Error?) {
            let list = coming.removeValue(forKey: key) ?? []
            if error == nil {
                // An app may still have the earlier copy open, and what it saves must not get lost.
                if let e = all[key], e.isOpen { older.append(e) }
                all[key] = Entry(i, local)
                if Zip.isInside(i.url) {
                    // What is saved there would not get into the zip file, so apps are told that it cannot be changed.
                    var s = stat(); if !i.isPackage, stat(local.path, &s) == 0 { chmod(local.path, s.st_mode & 0o555) }
                    all[key]?.stamp = Self.stamp(local)
                    list.forEach { $0(.success(local)) }; return
                }
                // As for any download, so that macOS asks before it runs a program that comes from there.
                let mark = "0082;\(String(Int(Date().timeIntervalSince1970), radix: 16));Simple Explorer;"; setxattr(local.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0)
            }
            list.forEach { $0(error.map { .failure($0) } ?? .success(local)) }
        }
        // Through the link: what counts is the file.
        func run(_ job: TransferJob) throws {
            if Zip.isInside(i.url) { try Zip.copy(i.url, to: local, job: job, follow: true); return }
            let real = i.isLink ? Remote.url(Remote.split(i.url)!.server, try Remote.real(i.url)) : i.url
            try Remote.copy(real, to: local, job: job)
        }
        if quiet {
            queue.addOperation { let r = Result { try run(TransferJob()) }; DispatchQueue.main.async { if case .failure(let e) = r { finish(e) } else { finish(nil) } } }
        } else {
            let job = TransferJob("Opening “\(i.name)”", verb: "Opening", count: 1); i.size.map(job.setTotal)
            Transfers.shared.start(job, [], { j in
                var out = Operations.Outcome(); do { try run(j) } catch { out.error = error }; return out
            }, done: { finish($0.error) })
        }
    }

    /// From now on what an app saves there goes to the server.
    func watch(_ i: FileItem) {
        guard let e = all[i.url.path] else { return }
        e.isOpen = true
        if timer == nil { let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.look() }; timer = t; RunLoop.main.add(t, forMode: .common) }
    }
    /// Sends what was saved. Waits until the file looks the same twice, because an app may still be writing.
    func look(now: Bool = false) {
        for e in Array(all.values) + older where e.isOpen && !e.isSending {
            let s = Self.stamp(e.local)
            defer { e.seen = s }
            if !s.isEmpty, s != e.stamp, now || s == e.seen { send(e, s) }
        }
    }
    private var entries: [Entry] { Array(all.values) + older }
    var isSending: Bool { entries.contains(where: \.isSending) }
    /// Names of the files whose changes are only here.
    var unsent: [String] { entries.filter { $0.unsent && !$0.isSending }.map(\.item.name).sorted() }
    func sendAgain(_ i: FileItem) { for e in entries where e.item.url.path == i.url.path && e.unsent && !e.isSending { send(e, Self.stamp(e.local)) } }
    func whenSent(_ body: @escaping () -> Void) { if isSending { waiting.append(body) } else { body() } }
    /// Before quitting: true when nothing gets lost, or the person does not mind.
    func mayQuit() -> Bool { let l = unsent; return l.isEmpty || leave(l) }
    var leave: ([String]) -> Bool = { names in
        let a = NSAlert(); a.messageText = names.count == 1 ? "Your changes to “\(names[0])” are not on the server." : "Your changes to \(names.count) files are not on the server."
        a.informativeText = (names.count == 1 ? "" : names.prefix(10).joined(separator: "\n") + "\n\n") + "If you quit now, they are lost."
        a.addButton(withTitle: "Do Not Quit"); a.addButton(withTitle: "Quit Anyway"); return a.runModal() == .alertSecondButtonReturn
    }
    private func send(_ e: Entry, _ stamp: String, replace: Bool = false) {
        e.isSending = true; e.unsent = true
        let job = TransferJob("Saving “\(e.item.name)” to the server", verb: "Saving", count: 1), url = e.item.url, old = (e.size, e.modified)
        var clash = false, new: SFTP.Attributes?
        Transfers.shared.start(job, [e.local], { j in
            var out = Operations.Outcome()
            do {
                if !replace, let a = try Remote.attributes(url, followLinks: true), a.size.map({ Int64(clamping: $0) }) != old.0 || a.modified.map({ Date(timeIntervalSince1970: Double($0)) }) != old.1 { clash = true; return out }
                try Remote.replace(url, with: e.local, job: j); new = try Remote.attributes(url, followLinks: true)
            } catch { out.error = error }
            return out
        }, done: { [self] out in
            e.isSending = false
            defer { if !isSending { let w = waiting; waiting = []; w.forEach { $0() } } }
            if clash { if ask(e.item.name) { send(e, stamp, replace: true) } else { e.stamp = stamp }; return }
            e.stamp = stamp // asked once for each time it is saved
            if let error = out.error { if !job.isCancelled { fail(e.item.name, error, e.local) }; return }
            e.unsent = false; e.size = new?.size.map { Int64(clamping: $0) }; e.modified = new?.modified.map { Date(timeIntervalSince1970: Double($0)) }
            NotificationCenter.default.post(name: Self.sent, object: Files.parent(url).path)
        })
    }
}

/// What a dragged or copied file of a server is to this app, and to others, which get the file itself once it is dropped.
final class RemotePromise: NSFilePromiseProvider {
    static let kind = NSPasteboard.PasteboardType("com.photon1503.simple-explorer.server-file")
    private var path = ""
    static func make(_ i: FileItem) -> RemotePromise {
        let type = i.isFolder ? UTType.folder : UTType(filenameExtension: i.url.pathExtension) ?? .data
        let p = RemotePromise(fileType: type.identifier, delegate: Maker.shared); p.path = i.url.path; p.userInfo = i; return p
    }
    override func writableTypes(for p: NSPasteboard) -> [NSPasteboard.PasteboardType] { [Self.kind] + super.writableTypes(for: p) }
    override func writingOptions(forType t: NSPasteboard.PasteboardType, pasteboard p: NSPasteboard) -> NSPasteboard.WritingOptions { t == Self.kind ? [] : super.writingOptions(forType: t, pasteboard: p) }
    override func pasteboardPropertyList(forType t: NSPasteboard.PasteboardType) -> Any? { t == Self.kind ? path : super.pasteboardPropertyList(forType: t) }

    /// For the clipboard: the file for this app, its address as text for others.
    static func write(_ urls: [URL], to p: NSPasteboard) {
        p.writeObjects(urls.map { u in let i = NSPasteboardItem(); i.setString(u.path, forType: kind); i.setString(Remote.text(u), forType: .string); return i })
    }
    static func read(_ p: NSPasteboard) -> [URL] { (p.pasteboardItems ?? []).compactMap { $0.string(forType: kind) }.map { URL(fileURLWithPath: $0, isDirectory: false) } }

    private final class Maker: NSObject, NSFilePromiseProviderDelegate {
        static let shared = Maker()
        private let queue = OperationQueue()
        func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { queue }
        func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { (p.userInfo as? FileItem)?.name ?? "file" }
        func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler done: @escaping (Error?) -> Void) {
            guard let i = p.userInfo as? FileItem else { done(OperationError("The file is gone.")); return }
            DispatchQueue.main.async {
                let job = TransferJob("Copying “\(i.name)” to “\(url.deletingLastPathComponent().lastPathComponent)”", verb: "Copying", count: 1)
                Transfers.shared.start(job, [i.url], { j in
                    var out = Operations.Outcome(); do { try Copier.copy(i.url, to: Files.clean(url), job: j) } catch { out.error = error }; return out
                }, done: { done($0.error) })
            }
        }
    }
}
