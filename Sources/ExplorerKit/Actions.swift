import AppKit
import UniformTypeIdentifiers

/// What the ribbon, the menus and the keys do.
extension ExplorerViewController: NSMenuItemValidation, NSMenuDelegate, NSSearchFieldDelegate {
    func report(_ title: String, _ error: Error) { _ = ask(title, Self.explain(error), ["OK"], false) }

    /// Runs file work in the background, then shows its result.
    private func work(_ title: String, in dir: URL?, _ job: @escaping () -> Operations.Outcome, then: ((Operations.Outcome) -> Void)? = nil) {
        guard !busy else { return }
        setBusy(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let out = job()
            DispatchQueue.main.async {
                if !out.moves.isEmpty { Self.undoLog.append(out.moves) }
                self.setBusy(false)
                if let e = out.error { self.report(title, e) }
                let here = dir?.path == self.folder.path ? out.created.map(\.lastPathComponent) : []
                self.open(self.folder, select: here.isEmpty ? nil : here)
                then?(out)
            }
        }
    }

    /// Runs beside everything else; several can go on at once.
    func transfer(_ files: [URL], to dir: URL, move: Bool, then: ((Operations.Outcome) -> Void)? = nil) {
        guard !files.isEmpty else { return }
        if Zip.split(dir) != nil { _ = ask("Nothing can be put into this zip file.", "Zip files can be looked into, but not changed. Choose Extract to get a folder with its contents.", ["OK"], false); return }
        let verb = move ? "Moving" : "Copying", far = Remote.isRemote(dir) || (try? dir.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false, begun = Date()
        let what = files.count == 1 ? "“\(files[0].lastPathComponent)”" : "\(files.count) items"
        let job = TransferJob("\(verb) \(what) to “\(Files.title(dir))”", verb: verb, count: files.count)
        Transfers.shared.start(job, files, { job in
            Operations.transfer(files, to: dir, move: move, job: job, clash: { name, more in
                DispatchQueue.main.sync {
                    if job.isCancelled { return (.cancel, false) }
                    let a = self.ask("This folder already has an item named “\(name)”.", Remote.isRemote(dir) ? "If you replace it, the existing one is deleted." : far ? "If you replace it, the existing one is deleted, or goes to the Trash if this disk has one." : "If you replace it, the existing one goes to the Trash.",
                                     ["Keep Both", "Replace", "Skip", "Cancel"], more)
                    return ([.keepBoth, .replace, .skip, .cancel][min(max(a.0, 0), 3)], a.all)
                }
            })
        }, done: { out in
            if !out.moves.isEmpty { Self.undoLog.append(out.moves) }
            if let e = out.error { self.report(move ? "Not everything was moved." : "Not everything was copied.", e) }
            // After a long one the selection and the keyboard are in use for something else.
            if Date().timeIntervalSince(begun) < 1.5, self.renaming == nil {
                let here = dir.path == self.folder.path ? out.created.map(\.lastPathComponent) : []
                self.open(self.folder, select: here.isEmpty ? nil : here, focusList: self.isActive)
                self.partner?.reloadSoon()
            } else { self.both.forEach { $0.reloadSoon() } }
            then?(out)
        })
    }

    // MARK: Clipboard, shared with Finder and other apps
    var canPaste: Bool { canWrite && (NSPasteboard.general.availableType(from: [RemotePromise.kind]) != nil || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])) }

    private func put(cut: Bool) {
        let urls = selection.map(\.url)
        guard !urls.isEmpty, !cut || canWrite else { return }
        let p = NSPasteboard.general
        p.clearContents(); if urls.contains(where: Files.isAway) { RemotePromise.write(urls, to: p) } else { p.writeObjects(urls as [NSURL]) }
        Self.cut = cut ? (p.changeCount, urls) : nil
        arrange()
    }
    @objc func copy(_ sender: Any?) { put(cut: false) }
    @objc func cut(_ sender: Any?) { put(cut: true) }
    @objc func paste(_ sender: Any?) {
        guard canPaste else { return }
        let p = NSPasteboard.general, move = Self.cut?.change == p.changeCount
        let files = DragTypes.files(p)
        // Cut files can be pasted once.
        if move { p.clearContents(); Self.cut = nil }
        transfer(files, to: folder, move: move)
        update()
    }
    @objc func copyPath(_ sender: Any?) {
        let p = NSPasteboard.general, s = selection
        p.clearContents(); p.setString(s.isEmpty ? Remote.text(realFolder) : s.map { Remote.text($0.url) }.joined(separator: "\n"), forType: .string)
        update()
    }

    @objc func undo(_ sender: Any?) {
        guard !busy, let last = Self.undoLog.popLast() else { return }
        work("Undo did not finish.", in: last.first.map { Files.parent($0.from) }, { Operations.undo(last) })
    }

    @objc func pasteShortcut(_ sender: Any?) {
        guard canPaste, !isRemote else { return }
        let files = DragTypes.files(.general).filter { !Files.isAway($0) }, dir = folder
        work("Not every shortcut was made.", in: dir, { Operations.link(files, in: dir) })
    }

    // MARK: Ribbon menus
    /// Opens a menu below the button that was pressed.
    func drop(_ menu: NSMenu, below sender: Any?) {
        guard let v = sender as? NSView else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: v.isFlipped ? v.bounds.height + 2 : -2), in: v)
    }
    func folderMenu(_ action: Selector) -> NSMenu {
        let m = NSMenu()
        for u in Self.recent where u.path != folder.path {
            let i = m.addItem(withTitle: Files.title(u), action: action, keyEquivalent: "")
            i.target = self; i.representedObject = u; i.toolTip = Remote.text(u); i.image = Theme.folder
        }
        return m
    }
    @objc func historyMenu(_ sender: Any?) { drop(folderMenu(#selector(openRecent(_:))), below: sender) }
    @objc private func openRecent(_ sender: NSMenuItem) { if let u = sender.representedObject as? URL { open(u) } }
    @objc func moveTo(_ sender: Any?) { sendMenu(#selector(moveToFolder(_:)), sender) }
    @objc func copyTo(_ sender: Any?) { sendMenu(#selector(copyToFolder(_:)), sender) }
    private func sendMenu(_ action: Selector, _ sender: Any?) {
        let m = folderMenu(action); m.items.filter { ($0.representedObject as? URL).map { Zip.split($0) != nil } == true }.forEach(m.removeItem)
        if let p = partner, !p.isComputer, !p.isZip, p.folder.path != folder.path {
            let i = NSMenuItem(title: "Other Side: \(Files.title(p.folder))", action: action, keyEquivalent: "")
            i.target = self; i.representedObject = p.folder; i.toolTip = Remote.text(p.folder); i.image = Theme.symbol("rectangle.split.2x1", 13, Theme.blue)
            m.insertItem(i, at: 0); if m.items.count > 1 { m.insertItem(.separator(), at: 1) }
        }
        if !m.items.isEmpty { m.addItem(.separator()) }
        m.addItem(withTitle: "Choose location…", action: action, keyEquivalent: "").target = self
        drop(m, below: sender)
    }
    @objc func moveToFolder(_ sender: NSMenuItem) { send(to: sender.representedObject as? URL, move: true) }
    @objc func copyToFolder(_ sender: NSMenuItem) { send(to: sender.representedObject as? URL, move: false) }
    private func send(to dir: URL?, move: Bool) {
        guard move ? canWrite : canTake else { return }
        let files = selection.map(\.url)
        if let dir = dir { transfer(files, to: dir, move: move); return }
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = move ? "Move" : "Copy"; p.message = "Choose a folder."; p.directoryURL = isRemote ? nil : Zip.outside(realFolder)
        if p.runModal() == .OK, let u = p.url { transfer(files, to: Files.clean(u), move: move) }
    }
    @objc func fileMenu(_ sender: Any?) {
        let m = NSMenu()
        m.addItem(withTitle: "Open New Window", action: #selector(AppDelegate.newWindow(_:)), keyEquivalent: "n")
        m.addItem(withTitle: "Open New Tab", action: #selector(AppDelegate.newTab(_:)), keyEquivalent: "t")
        m.addItem(withTitle: "Open in Terminal", action: #selector(openTerminal(_:)), keyEquivalent: "").target = self
        m.addItem(withTitle: "Show in Finder", action: #selector(showInFinder(_:)), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Check for Updates…", action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Close", action: #selector(AppDelegate.closeTab(_:)), keyEquivalent: "w")
        drop(m, below: sender)
    }
    @objc func openWithMenu(_ sender: Any?) { let m = NSMenu(); m.autoenablesItems = false; fillOpenWith(m); drop(m, below: sender) }
    @objc func sortMenu(_ sender: Any?) {
        let m = NSMenu()
        for (key, title) in [(Sorting.Key.name, "Name"), (.date, "Date modified"), (.type, "Type"), (.size, "Size")] {
            let i = m.addItem(withTitle: title, action: #selector(sortBy(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = key.rawValue; i.state = sort.key == key ? .on : .off
        }
        for f in table.tableColumns where !f.isHidden && f.identifier.rawValue.hasPrefix(Self.astro) {
            let i = m.addItem(withTitle: f.title, action: #selector(sortBy(_:)), keyEquivalent: ""); i.target = self; i.representedObject = f.identifier.rawValue; i.state = sort.name == f.identifier.rawValue ? .on : .off
        }
        m.addItem(.separator())
        for (up, title) in [(true, "Ascending"), (false, "Descending")] {
            let i = m.addItem(withTitle: title, action: #selector(sortBy(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = up; i.state = sort.ascending == up ? .on : .off
        }
        drop(m, below: sender)
    }
    @objc func sortBy(_ sender: NSMenuItem) {
        // The table reports the change, which sorts and saves it.
        table.sortDescriptors = [NSSortDescriptor(key: sender.representedObject as? String ?? sort.name, ascending: sender.representedObject as? Bool ?? sort.ascending)]
        ribbon.update()
    }

    @objc func toggleRibbon(_ sender: Any?) { ribbon.toggleFold(sender) }
    @objc func selectAllItems(_ sender: Any?) { table.selectAll(nil); focusList() }
    @objc func selectNone(_ sender: Any?) { table.deselectAll(nil); focusList() }
    @objc func invertSelection(_ sender: Any?) {
        table.selectRowIndexes(IndexSet(items.indices).subtracting(table.selectedRowIndexes), byExtendingSelection: false); focusList()
    }

    // MARK: Sharing
    @objc func shareItems(_ sender: Any?) {
        let v = sender as? NSView ?? listView
        NSSharingServicePicker(items: selection.map(\.url)).show(relativeTo: v.bounds, of: v, preferredEdge: .minY)
    }
    private func share(_ name: NSSharingService.Name, _ what: String) {
        let files = selection.map(\.url)
        guard let s = NSSharingService(named: name), s.canPerform(withItems: files) else { _ = ask("\(what) is not available for these items.", "", ["OK"], false); return }
        s.perform(withItems: files)
    }
    @objc func emailItems(_ sender: Any?) { share(.composeEmail, "Email") }
    @objc func airDropItems(_ sender: Any?) { share(.sendViaAirDrop, "AirDrop") }
    var zips: [URL] { selection.filter { $0.name.lowercased().hasSuffix(".zip") }.map(\.url) }
    @objc func zipItems(_ sender: Any?) {
        guard canWrite, hasLocal else { return }
        let files = selection.map(\.url), dir = folder
        work("The zip file could not be made.", in: dir, { Operations.zip(files, in: dir) })
        if busy { status.stringValue = "Compressing…" }
    }
    /// The zip file that is open, or those that are selected.
    var canExtract: Bool { !busy && (isZip ? Zip.origin(folder) == nil : !isRemote && !zips.isEmpty) }
    @objc func unzipItems(_ sender: Any?) {
        guard canExtract else { return }
        let whole = Zip.split(folder)?.archive, files = whole.map { [$0] } ?? zips, dir = whole.map(Files.parent) ?? folder
        work("The zip file could not be unpacked.", in: dir, { Operations.unzip(files, in: dir) }, then: { out in
            if whole != nil, out.error == nil, let u = out.created.first { self.open(u) }
        })
        if busy { status.stringValue = "Extracting…" }
    }
    // MARK: Viewer, editor and the other side
    @objc func viewFile(_ sender: Any?) { showFile(edit: false) }
    @objc func editFile(_ sender: Any?) { showFile(edit: true) }
    private func showFile(edit: Bool) {
        guard let i = selection.first else { return }
        if i.isFolder { if !edit { isZip ? properties(nil) : sizes(i.url) }; return }
        if i.isPackage { quickLook(nil); return }
        fetch([i]) { FileWindow.open(i, $0[0], edit: edit) }
    }
    @objc func copyOver(_ sender: Any?) { over(move: false) }
    @objc func moveOver(_ sender: Any?) { over(move: true) }
    private func over(move: Bool) {
        let files = selection.map(\.url)
        guard !files.isEmpty, move ? canWrite : canTake else { return }
        guard let p = partner, !p.isComputer else { send(to: nil, move: move); return }
        guard p.folder.path != folder.path else { _ = ask("Both sides show the same folder.", "Open another folder on the other side.", ["OK"], false); return }
        let what = files.count == 1 ? "“\(files[0].lastPathComponent)”" : "\(files.count) items"
        if move, ask("Move \(what) to “\(Files.title(p.folder))”?", "", ["Move", "Cancel"], false).0 != 0 { return }
        transfer(files, to: p.folder, move: move)
    }
    /// Marks on each side what the other one lacks or has in an older or different version.
    @objc func compareSides(_ sender: Any?) {
        guard let p = partner, !isComputer, !p.isComputer else { _ = ask("Two folders are needed to compare.", "Choose View > Two folders, then open one on each side.", ["OK"], false); return }
        let a = Self.different(items, from: p.items), b = Self.different(p.items, from: items)
        table.selectRowIndexes(a, byExtendingSelection: false); p.table.selectRowIndexes(b, byExtendingSelection: false)
        if a.isEmpty, b.isEmpty { _ = ask("Both sides have the same files.", "Compared by name, size and date. The contents of folders were not compared.", ["OK"], false) }
    }
    static func different(_ mine: [FileItem], from other: [FileItem]) -> IndexSet {
        let there = Dictionary(other.map { ($0.name.precomposedStringWithCanonicalMapping, $0) }, uniquingKeysWith: { a, _ in a })
        return IndexSet(mine.indices.filter { i in
            let m = mine[i]
            guard let o = there[m.name.precomposedStringWithCanonicalMapping], o.isFolder == m.isFolder else { return true }
            if m.isFolder { return false }
            // Some disks keep the date only to two seconds. Of two dates the newer one counts, so that only one side is marked.
            let newer = (m.modified ?? .distantPast).timeIntervalSince(o.modified ?? .distantPast)
            return newer > 2 || abs(newer) <= 2 && m.size != o.size
        })
    }

    // MARK: Changing files
    @objc func deleteItems(_ sender: Any?) {
        let s = selection
        guard !s.isEmpty, canWrite else { return }
        let what = s.count == 1 ? "“\(s[0].name)”" : "these \(s.count) items"
        if isRemote { if askForGood(what) { deleteForGood(s.map(\.url)) }; return }
        if ask("Move \(what) to the Trash?", "", ["Delete", "Cancel"], false).0 == 0 { trash(s.map(\.url)) }
    }
    func askForGood(_ what: String) -> Bool { ask("Delete \(what) from the server?", "Servers have no Trash. This cannot be undone.", ["Delete Permanently", "Cancel"], false).0 == 0 }
    func deleteForGood(_ urls: [URL]) {
        work("Not everything was deleted.", in: nil, {
            var out = Operations.Outcome()
            do { for u in urls { try Operations.remove(u) } } catch { out.error = error }
            return out
        })
        if busy { status.stringValue = "Deleting…" }
    }
    func trash(_ urls: [URL]) {
        var left: [URL] = []
        work("Not everything was moved to the Trash.", in: nil, {
            var out = Operations.Outcome()
            do { for u in urls { do { try self.moveToTrash(u) } catch where Operations.hasNoTrash(error) { left.append(u) } } } catch { out.error = error }
            return out
        }, then: { _ in
            guard !left.isEmpty else { return }
            let what = left.count == 1 ? "“\(left[0].lastPathComponent)”" : "\(left.count) items"
            guard self.ask("This disk has no Trash. Delete \(what) permanently?", "This cannot be undone.", ["Delete Permanently", "Cancel"], false).0 == 0 else { return }
            self.deleteForGood(left)
        })
    }
    @objc func newFolder(_ sender: Any?) { create { try Operations.newFolder(in: $0) } }
    @objc func newTextFile(_ sender: Any?) { create { try Operations.newTextFile(in: $0) } }
    private func create(_ make: @escaping (URL) throws -> URL) {
        guard canWrite else { return }
        let failed = "The item could not be created."
        if isRemote {
            let dir = folder; setBusy(true)
            DispatchQueue.global(qos: .userInitiated).async {
                let made = Result { try make(dir) }
                DispatchQueue.main.async {
                    self.setBusy(false)
                    switch made { case .success(let u): self.clearSearch(); self.renameWhenShown(u, first: true, tries: 400); case .failure(let e): self.report(failed, e) }
                }
            }
            return
        }
        do {
            let url = try make(folder)
            clearSearch()
            renameWhenShown(url, first: true, tries: 40)
        } catch { report(failed, error) }
    }
    private func renameWhenShown(_ url: URL, first: Bool = false, tries: Int) {
        if first { open(folder, select: [url.lastPathComponent]) }
        if items.contains(where: { $0.name == url.lastPathComponent }) { beginRename(url) }
        else if tries > 0, folder.path == Files.parent(url).path {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.renameWhenShown(url, tries: tries - 1) }
        }
    }

    @objc func renameItem(_ sender: Any?) {
        guard let s = selection.first, canWrite else { return }
        if selection.count > 1 { presentAsSheet(renameSheet(selection)) } else { beginRename(s.url) }
    }
    func renameSheet(_ list: [FileItem]) -> RenameSheet {
        RenameSheet(list) { [weak self] names in
            guard let self = self else { return }
            self.work("The items keep their names.", in: self.folder, { Operations.rename(names) })
        }
    }
    func beginRename(_ url: URL) {
        guard renaming == nil, let row = items.firstIndex(where: { $0.url.path == url.path }) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false); table.scrollRowToVisible(row)
        let field: NSTextField?
        if layout == .details {
            field = (table.view(atColumn: table.column(withIdentifier: .init("name")), row: row, makeIfNecessary: true) as? NameCell)?.textField
        } else {
            icons.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge); icons.layoutSubtreeIfNeeded()
            field = icons.item(at: row)?.textField
        }
        guard let field = field else { return }
        renaming = (field, items[row].url, false)
        field.isEditable = true; field.delegate = self
        field.drawsBackground = true; field.backgroundColor = Theme.window
        guard view.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else { endRename(); return }
        editor.selectedRange = NSRange(location: 0, length: (Files.split(url.lastPathComponent, isFolder: items[row].isFolder).stem as NSString).length)
    }
    private func endRename() { renaming?.field.isEditable = false; renaming?.field.drawsBackground = false; renaming = nil }

    public func controlTextDidEndEditing(_ note: Notification) {
        guard let r = renaming, note.object as? NSTextField === r.field else { return }
        let name = r.field.stringValue, old = r.url.lastPathComponent
        endRename()
        r.field.stringValue = old
        DispatchQueue.main.async {
            if [NSTextMovement.return, .cancel].map(\.rawValue).contains(note.userInfo?["NSTextMovement"] as? Int ?? -1) || r.cancelled { self.focusList() }
            guard !r.cancelled, name != old, !name.isEmpty else { return }
            if Remote.isRemote(r.url) {
                self.work("“\(old)” could not be renamed.", in: self.folder, {
                    var out = Operations.Outcome()
                    do { let to = try Operations.rename(r.url, to: name); out.created = [to]; out.moves = [(r.url, to)] } catch { out.error = error }
                    return out
                }); return
            }
            do {
                let to = try Operations.rename(r.url, to: name)
                Self.undoLog.append([(r.url, to)])
                self.open(self.folder, select: Files.parent(to).path == self.folder.path ? [to.lastPathComponent] : nil, focusList: false)
            } catch { self.report("“\(old)” could not be renamed.", error) }
        }
    }
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if control === filter {
            if command == #selector(insertNewline(_:)) || command == #selector(moveDown(_:)) {
                focusList()
                if !items.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
                return true
            }
            return false
        }
        guard control === renaming?.field, command == #selector(cancelOperation(_:)) else { return false }
        renaming?.cancelled = true
        focusList()
        return true
    }

    // MARK: Opening
    @objc func doubleClick(_ sender: Any?) { openRow(table.clickedRow) }
    func openRow(_ i: Int) { if items.indices.contains(i) { open([items[i]]) } }
    @objc func openSelection(_ sender: Any?) { open(picked) }
    private func open(_ list: [FileItem]) {
        // A server that is not connected yet.
        if let i = list.first, let a = place(i)?.address { a == Place.other.address ? connectToServer(nil) : connect(a); return }
        if list.count == 1, Zip.isArchive(list[0]) { lookInto(list[0]); return }
        if list.count == 1, list[0].isFolder { open(list[0].url); return }
        let files = list.filter { !$0.isFolder }
        if files.count > 10, ask("Open \(files.count) files at once?", "", ["Open", "Cancel"], false).0 != 0 { return }
        for f in files { fetch([f]) { [weak self] u in self?.start(f, u[0]) } }
    }
    /// Shows a zip file as a folder. One on a server or in another zip file is copied to this Mac first.
    private func lookInto(_ i: FileItem) {
        guard Files.isAway(i.url) else { open(i.url); return }
        let here = folder.path
        Checkout.shared.get(i) { [weak self] r in
            switch r {
            case .success(let u): Zip.note(u, from: i.url); if self?.folder.path == here { self?.open(u) }
            case .failure(let e): if !(e is TransferJob.Cancelled) { self?.report("“\(i.name)” could not be opened.", e) }
            }
        }
    }
    /// Copies files of a server to this Mac and sends back what an app saves in them.
    func fetch(_ list: [FileItem], then: @escaping ([URL]) -> Void) {
        guard list.contains(where: { Files.isAway($0.url) }) else { then(list.map(\.url)); return }
        var urls: [URL] = []
        func next(_ i: Int) {
            if i == list.count { then(urls); return }
            Checkout.shared.get(list[i]) { [weak self] r in
                switch r {
                case .success(let u): if Remote.isRemote(list[i].url) { Checkout.shared.watch(list[i]) }; urls.append(u); next(i + 1)
                case .failure(let e): if !(e is TransferJob.Cancelled) { self?.report("“\(list[i].name)” could not be opened.", e) }
                }
            }
        }
        next(0)
    }
    private func start(_ f: FileItem, _ url: URL) {
        // Without PixInsight or the like, the viewer here shows them.
        if AstroFile.isOne(f), NSWorkspace.shared.urlForApplication(toOpen: url) == nil { FileWindow.open(f, url, edit: false); return }
        NSWorkspace.shared.open(url, configuration: .init()) { _, error in
            if let error = error { DispatchQueue.main.async { self.report("“\(f.name)” could not be opened.", error) } }
        }
    }
    @objc func openWith(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        fetch(selection.filter { !Files.isAway($0.url) || !$0.isFolder }) { [weak self] in self?.launch($0, with: app) }
    }
    @objc func openWithOther(_ sender: Any?) {
        let files = selection.filter { !Files.isAway($0.url) || !$0.isFolder }, p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
        p.prompt = "Open"; p.message = "Choose an application."
        if p.runModal() == .OK, let app = p.url { fetch(files) { [weak self] in self?.launch($0, with: app) } }
    }
    private func launch(_ files: [URL], with app: URL) {
        NSWorkspace.shared.open(files, withApplicationAt: app, configuration: .init()) { _, error in
            if let error = error { DispatchQueue.main.async { self.report("The files could not be opened.", error) } }
        }
    }
    @objc func showInFinder(_ sender: Any?) {
        let s = selection.map(\.url)
        if isRemote { return }
        if let z = Zip.split(folder) { if Zip.origin(folder) == nil { NSWorkspace.shared.activateFileViewerSelecting([z.archive]) }; return }
        NSWorkspace.shared.activateFileViewerSelecting(s.isEmpty ? [realFolder] : s)
    }
    @objc func openTerminal(_ sender: Any?) {
        terminal(selection.first.flatMap { $0.isFolder ? $0.url : nil } ?? realFolder)
    }
    func terminal(_ url: URL) {
        let url = Zip.outside(url)
        if let s = Remote.split(url)?.server {
            var c = URLComponents(); c.scheme = "ssh"; c.user = s.user; c.host = s.host; c.port = s.port
            if let u = c.url { NSWorkspace.shared.open(u) }
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        launch([url], with: app)
    }

    @objc func folderSizes(_ sender: Any?) {
        sizes(selection.count == 1 && selection[0].isFolder ? selection[0].url : realFolder)
    }
    func sizes(_ url: URL) {
        FolderSizes.show(Zip.outside(url)) { [weak self] u in
            guard let v = self?.active, let w = v.view.window else { (NSApp.delegate as? AppDelegate)?.openWindow(Files.parent(u)); return }
            w.makeKeyAndOrderFront(nil); v.open(Files.parent(u), select: [u.lastPathComponent])
        }
    }
    @objc func properties(_ sender: Any?) {
        let s = selection.map { isComputer ? Files.item($0.url) : $0 }
        showProperties(s.isEmpty ? [Files.item(realFolder)] : s)
    }
    /// The lines of the window; without a sum the size is still being added up.
    static func facts(_ list: [FileItem], _ sum: Sizes.Sum?) -> [(String, String)] {
        let one = list.count == 1 ? list[0] : nil, types = Set(list.map(\.type)), dirs = Set(list.map { Files.parent($0.url).path })
        var rows = [("Type", types.count == 1 ? (one == nil ? "All of type " : "") + types.first! : "Several types"), ("Location", dirs.count == 1 ? Remote.text(URL(fileURLWithPath: dirs.first!, isDirectory: false)) : "Several folders")]
        rows.append(("Size", sum.map { "\(size($0.bytes)) (\($0.bytes.formatted()) bytes)" } ?? "calculating…"))
        rows.append((list.contains { Zip.isInside($0.url) } ? "Packed" : "Size on disk", sum.map { size($0.disk) } ?? "calculating…"))
        if one == nil || one!.isFolder {
            // The folders themselves are not in the sum.
            let folders = (sum?.folders ?? 0) + (one == nil ? list.filter(\.isFolder).count : 0)
            rows.append(("Contains", sum.map { "\($0.files.formatted()) \($0.files == 1 ? "file" : "files"), \(folders.formatted()) \(folders == 1 ? "folder" : "folders")" } ?? "calculating…"))
        }
        if let i = one {
            if !Files.isAway(i.url) { rows.append(("Created", (try? i.url.resourceValues(forKeys: [.creationDateKey]))?.creationDate.map(date.string) ?? "unknown")) }
            rows.append(("Modified", i.modified.map(date.string) ?? "unknown"))
        }
        if let i = one, AstroFile.isOne(i) { rows += AstroIndex.facts(i) }
        if sum?.partial == true { rows.append(("Note", "Some items could not be read.")) }
        return rows
    }
    func showProperties(_ list: [FileItem]) {
        guard let first = list.first else { return }
        let a = NSAlert(), text = NSTextField(wrappingLabelWithString: "")
        func fill(_ sum: Sizes.Sum?) { text.stringValue = Self.facts(list, sum).map { "\($0.0):  \($0.1)" }.joined(separator: "\n") }
        fill(nil)
        let sky = list.count == 1 && AstroFile.isOne(first)
        text.isSelectable = true; text.frame = NSRect(x: 0, y: 0, width: 340, height: sky ? 430 : 170)
        a.messageText = list.count == 1 ? first.name : "\(list.count) items"; a.accessoryView = text
        a.icon = list.count == 1 ? first.isFolder && Files.isAway(first.url) ? Theme.folder(32) : Kinds.icon(first.url) : NSImage(named: NSImage.multipleDocumentsName)
        let token = TransferJob() // only to stop the counting
        DispatchQueue.global(qos: .userInitiated).async {
            if sky { AstroIndex.read(first) }
            var sum = Sizes.Sum()
            for i in list where !token.isCancelled { sum = sum + Sizes.total(i.url, stop: { token.isCancelled }) }
            let total = sum
            DispatchQueue.main.async { if !token.isCancelled { fill(total) } }
        }
        a.runModal(); token.cancel()
    }

    // MARK: Keys
    func run(_ a: FKeys.Action) {
        guard let s = a.selector else { return }
        if a == .help { About.show() } else if responds(to: s) { _ = perform(s, with: nil) } else { NSApp.sendAction(s, to: nil, from: nil) }
    }
    /// Also while the tree has the keyboard.
    public override func keyDown(with e: NSEvent) { if let a = FKeys.action(e) { if !e.isARepeat { active.run(a) } } else { super.keyDown(with: e) } }
    func key(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let a = FKeys.action(event) { if !event.isARepeat { run(a) }; return true }
        switch (Int(event.keyCode), mods) {
        case (36, []), (76, []): if !event.isARepeat { openSelection(nil) }
        case (49, []): if !event.isARepeat { quickLook(nil) } // Space
        case (51, []): goUp(nil)                       // Backspace, as in Windows
        case (117, []): deleteItems(nil)               // forward delete
        case (123, .option): goBack(nil)
        case (124, .option): goForward(nil)
        case (126, .option): goUp(nil)
        case (36, .option): properties(nil)
        case (53, []): if Self.cut != nil { Self.cut = nil; arrange() } else { table.deselectAll(nil) }
        default: return false
        }
        return true
    }

    // MARK: Menus
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let some = !selection.isEmpty
        switch item.action {
        case #selector(copy(_:)), #selector(openSelection(_:)): return some
        case #selector(cut(_:)), #selector(deleteItems(_:)), #selector(renameItem(_:)): return some && canWrite
        case #selector(zipItems(_:)): return hasLocal && canWrite
        case #selector(unzipItems(_:)): return canExtract
        case #selector(showInFinder(_:)): return !isRemote && Zip.origin(folder) == nil
        case #selector(quickLook(_:)): return some
        case #selector(paste(_:)): return canPaste
        case #selector(ejectDisk(_:)): return ejectable != nil && !busy
        case #selector(undo(_:)): return !Self.undoLog.isEmpty && !busy
        case #selector(newFolder(_:)), #selector(newTextFile(_:)): return canWrite
        case #selector(viewFile(_:)): return some
        case #selector(editFile(_:)): return !isZip && selection.first.map { !$0.isFolder && !$0.isPackage } ?? false
        case #selector(copyOver(_:)): return some && canTake
        case #selector(moveOver(_:)): return some && canWrite
        case #selector(compareSides(_:)): return partner != nil
        case #selector(toggleKeyBar(_:)): item.state = FKeys.showsBar ? .on : .off; return true
        case #selector(togglePair(_:)): item.state = partner == nil ? .off : .on; return true
        case #selector(otherSide(_:)): return partner != nil
        case #selector(toggleRibbon(_:)): item.state = ribbon.isFolded ? .off : .on; return true
        case #selector(toggleHidden(_:)): item.state = showHidden ? .on : .off; return true
        default: return true
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu !== table.menu { fillOpenWith(menu); return }
        func add(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods; i.target = self; i.isEnabled = validateMenuItem(i)
        }
        let line = { menu.addItem(.separator()) }
        if let p = picked.first.flatMap(place), let a = p.address {
            func item(_ title: String, _ action: Selector) { let i = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self; i.representedObject = a }
            if a == Place.other.address { item("Connect to Server…", #selector(connectToServer(_:))) } else { item("Connect", #selector(connectItem(_:))); item("Remove from List", #selector(forgetItem(_:))) }
            return
        }
        if selection.isEmpty {
            add("Paste", #selector(paste(_:)), "v"); add("Undo", #selector(undo(_:)), "z"); line()
            add("New Folder", #selector(newFolder(_:)), "n", [.command, .shift]); add("New Text Document", #selector(newTextFile(_:))); line()
            if isZip { add("Extract All", #selector(unzipItems(_:))); line() }
            add("Show Hidden Items", #selector(toggleHidden(_:)), ".", [.command, .shift]); add("Refresh", #selector(refresh(_:)), "r"); line()
            add("Open in Terminal", #selector(openTerminal(_:))); add("Folder Sizes", #selector(folderSizes(_:)))
        } else {
            add("Open", #selector(openSelection(_:)))
            if selection.count == 1, selection[0].isFolder { add("Open in New Tab", #selector(openInTab(_:))); add("Open in New Window", #selector(openInWindow(_:))); add("Open in Terminal", #selector(openTerminal(_:))); add("Folder Sizes", #selector(folderSizes(_:))) }
            add("Quick Look", #selector(quickLook(_:)), " ", []); if selection.count == 1, !selection[0].isFolder, !selection[0].isPackage { add("View", #selector(viewFile(_:)), FKeys.key(.view), []); add("Edit", #selector(editFile(_:)), FKeys.key(.edit), []) }
            let with = menu.addItem(withTitle: "Open With", action: nil, keyEquivalent: ""), sub = NSMenu()
            sub.delegate = self; sub.autoenablesItems = false; with.submenu = sub; line()
            add("Cut", #selector(cut(_:)), "x"); add("Copy", #selector(copy(_:)), "c"); line()
            add("Compress to Zip", #selector(zipItems(_:))); if !isZip, !zips.isEmpty { add("Extract", #selector(unzipItems(_:))) }; line()
            add("Delete", #selector(deleteItems(_:)), "\u{8}"); add(selection.count > 1 ? "Rename \(selection.count) Items…" : "Rename", #selector(renameItem(_:)), FKeys.key(.rename), []); line()
        }
        if selection.count == 1, let p = place(selection[0]), p.canEject { let i = menu.addItem(withTitle: Remote.isRemote(p.url) ? "Disconnect" : "Eject", action: #selector(ejectItem(_:)), keyEquivalent: ""); i.target = self; i.representedObject = p.url }
        add("Copy Path", #selector(copyPath(_:))); add("Show in Finder", #selector(showInFinder(_:))); add("Properties", #selector(properties(_:)), "i")
    }
    private func fillOpenWith(_ menu: NSMenu) {
        guard let file = selection.first?.url else { return }
        let ws = NSWorkspace.shared, type = UTType(filenameExtension: file.pathExtension) ?? .data, far = Files.isAway(file)
        let usual = far ? ws.urlForApplication(toOpen: type) : ws.urlForApplication(toOpen: file)
        func add(_ app: URL, _ note: String = "") {
            let name = FileManager.default.displayName(atPath: app.path)
            let i = menu.addItem(withTitle: (name.hasSuffix(".app") ? String(name.dropLast(4)) : name) + note, action: #selector(openWith(_:)), keyEquivalent: "")
            let icon = ws.icon(forFile: app.path); icon.size = NSSize(width: 16, height: 16)
            i.image = icon; i.target = self; i.representedObject = app
        }
        if let usual = usual { add(usual, " (default)"); menu.addItem(.separator()) }
        let others = (far ? ws.urlsForApplications(toOpen: type) : ws.urlsForApplications(toOpen: file)).filter { $0.path != usual?.path }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        others.forEach { add($0) }
        if !others.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Other…", action: #selector(openWithOther(_:)), keyEquivalent: "").target = self
    }
}
