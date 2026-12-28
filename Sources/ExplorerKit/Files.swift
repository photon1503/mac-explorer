import Foundation

/// One row of the file list.
struct FileItem: Equatable {
    let url: URL
    let name: String
    /// A folder to browse. Packages such as apps are not folders here.
    let isFolder: Bool
    let isPackage: Bool
    let isLink: Bool
    let isHidden: Bool
    let size: Int64?
    let modified: Date?
    let type: String
    /// For disks: the part that is used, and "10 GB free of 50 GB".
    var used: Double? = nil
    var space: String? = nil
}

struct Sorting: Equatable {
    enum Key: String { case name, date, type, size, field }
    var key: Key = .name
    var ascending = true
    /// For `field`: the keyword in the header of an image.
    var field: String? = nil
    /// As it is saved and as the columns are called.
    var name: String { field.map { ExplorerViewController.astro + $0 } ?? key.rawValue }
    init(key: Key = .name, ascending: Bool = true) { self.key = key; self.ascending = ascending }
    init?(_ name: String, ascending: Bool) {
        if name.hasPrefix(ExplorerViewController.astro) { key = .field; field = String(name.dropFirst(ExplorerViewController.astro.count)) } else if let k = Key(rawValue: name), k != .field { key = k } else { return nil }
        self.ascending = ascending
    }
}

enum Files {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
    ]

    /// Stands for "This Mac", the page with the folders and disks. No real folder can have this path.
    static let computer = URL(fileURLWithPath: "/This Mac", isDirectory: false)
    static func isComputer(_ url: URL) -> Bool { url.path == computer.path }

    /// The same spelling of a location every time: absolute, without a trailing slash.
    static func clean(_ url: URL) -> URL { URL(fileURLWithPath: url.path, isDirectory: false) }
    static func child(_ dir: URL, _ name: String) -> URL { dir.appendingPathComponent(name, isDirectory: false) }
    static func parent(_ url: URL) -> URL { clean(url.deletingLastPathComponent()) }

    /// The location with all links followed. Foundation's own way turns /private/tmp back into the link /tmp.
    static func real(_ url: URL) -> URL {
        guard let p = realpath(url.path, nil) else { return url }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p), isDirectory: false)
    }

    static func list(_ dir: URL) throws -> [FileItem] {
        if isComputer(dir) { return Place.all().filter(\.inComputer).map(\.item) }
        if Remote.isRemote(dir) { return try Remote.list(dir) }
        if let z = Zip.split(dir) { return try Zip.list(dir, z) }
        // Asking for all details at once matters on network shares.
        return try FileManager.default.contentsOfDirectory(at: real(dir), includingPropertiesForKeys: Array(keys))
            .map { item(child(dir, $0.lastPathComponent), known: $0) }
    }

    /// On a server or inside a zip file: other apps cannot open it there.
    static func isAway(_ url: URL) -> Bool { Remote.isRemote(url) || Zip.isInside(url) }

    /// For a person: the name of a folder, or of the server when it is the top one.
    static func title(_ url: URL) -> String {
        if let s = Remote.split(url), s.path == "/" { return s.server.host }
        return url.path == "/" ? "/" : url.lastPathComponent
    }

    static func item(_ url: URL, known: URL? = nil) -> FileItem {
        // Without asking the server; its folders are listed with all details anyway.
        if Remote.isRemote(url) { return FileItem(url: url, name: title(url), isFolder: true, isPackage: false, isLink: false, isHidden: false, size: nil, modified: nil, type: "File folder") }
        if known == nil, let z = Zip.split(url), !z.path.isEmpty, let e = Zip.entry(url) { return Zip.item(url, e) }
        let own = try? (known ?? url).resourceValues(forKeys: keys)
        let isLink = own?.isSymbolicLink ?? false
        // A link shows what it points to, as in Windows; a broken one shows itself.
        let target = isLink ? (try? real(url).resourceValues(forKeys: keys)) ?? own : own
        let isPackage = target?.isPackage ?? false
        let isFolder = (target?.isDirectory ?? false) && !isPackage
        let name = url.lastPathComponent
        return FileItem(
            url: url, name: name, isFolder: isFolder, isPackage: isPackage, isLink: isLink,
            isHidden: name.hasPrefix(".") || (own?.isHidden ?? false),
            size: isFolder || isPackage ? nil : target?.fileSize.map(Int64.init),
            modified: target?.contentModificationDate,
            type: isFolder ? "File folder" : AstroFile.kind(name) ?? target?.localizedTypeDescription ?? "File")
    }

    static func isFolder(_ url: URL) -> Bool {
        if isComputer(url) || Remote.isRemote(url) { return true }
        if let z = Zip.split(url) { return z.path.isEmpty || Zip.entry(url)?.isFolder == true }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    /// Folders always come first, whatever the column.
    static func arrange(_ items: [FileItem], by sort: Sorting, showHidden: Bool, filter: String, narrow: SearchFilter = SearchFilter()) -> [FileItem] {
        let filter = filter.trimmingCharacters(in: .whitespaces)
        var values: [String: String] = [:]
        if let f = sort.field { for i in items where AstroFile.isOne(i) { if let d = AstroIndex.known(i) { let t = AstroIndex.text(f, d); if !t.isEmpty { values[i.url.path] = t } } } }
        return items
            .filter { (showHidden || !$0.isHidden) && (filter.isEmpty || $0.name.localizedStandardContains(filter)) && narrow.matches($0) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                var order = ComparisonResult.orderedSame
                switch sort.key {
                case .name: break
                case .date: order = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
                case .size: order = compare(a.size ?? -1, b.size ?? -1)
                case .field:
                    // What has no value stays at the end either way.
                    let x = values[a.url.path], y = values[b.url.path]
                    if (x == nil) != (y == nil) { return y == nil }
                    if let x = x, let y = y { order = number(x).flatMap { n in number(y).map { compare(n, $0) } } ?? x.localizedStandardCompare(y) }
                case .type: order = a.type.localizedStandardCompare(b.type)
                }
                if order == .orderedSame { order = a.name.localizedStandardCompare(b.name) }
                return order == (sort.ascending ? .orderedAscending : .orderedDescending)
            }
    }

    private static func number(_ t: String) -> Double? { Double(t) ?? t.split(separator: " ").first.flatMap { Double($0) } }
    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    /// Name without its extension, and the extension with its dot. Folders have no extension.
    static func split(_ name: String, isFolder: Bool) -> (stem: String, ext: String) {
        guard !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    static func volume(_ url: URL) -> NSObjectProtocol? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObjectProtocol
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        if Remote.isRemote(a) || Remote.isRemote(b) { return Remote.sameServer(a, b) }
        guard let x = volume(a), let y = volume(b) else { return false }
        return x.isEqual(y)
    }

    /// Turns what was typed in the address bar into a location.
    static func typed(_ text: String, in dir: URL) -> URL {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("file://"), let url = URL(string: text) { return clean(url) }
        if text.lowercased() == computer.lastPathComponent.lowercased() { return computer }
        let path = (text as NSString).expandingTildeInPath
        return clean((path.hasPrefix("/") ? URL(fileURLWithPath: path) : dir.appendingPathComponent(path)).standardizedFileURL)
    }
}
