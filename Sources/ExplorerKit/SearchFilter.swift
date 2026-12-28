import AppKit
import UniformTypeIdentifiers

/// Narrows a search by kind, date and size.
struct SearchFilter: Equatable {
    enum Kind: String, CaseIterable {
        case any = "Any kind", folders = "Folders", documents = "Documents", pictures = "Pictures", music = "Music", videos = "Videos", archives = "Archives", apps = "Applications"
    }
    enum Age: String, CaseIterable {
        case any = "Any time", today = "Today", week = "Last 7 days", month = "Last 30 days", year = "Last 12 months", older = "Older than a year"
    }
    enum Size: String, CaseIterable {
        case any = "Any size", small = "Up to 1 MB", medium = "1 to 100 MB", large = "100 MB to 1 GB", huge = "More than 1 GB"
    }
    var kind = Kind.any, age = Age.any, size = Size.any
    var isOn: Bool { self != SearchFilter() }
    var words: String { [kind == .any ? nil : kind.rawValue, age == .any ? nil : age.rawValue, size == .any ? nil : size.rawValue].compactMap { $0 }.joined(separator: ", ") }

    private static let office: Set<String> = ["doc", "docx", "docm", "dot", "dotx", "odt", "rtf", "pages", "xls", "xlsx", "xlsm", "ods", "numbers", "csv", "ppt", "pptx", "odp", "key", "pdf", "txt", "md", "tex", "epub"]
    private static let packed: Set<String> = ["zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar", "dmg", "iso", "pkg", "zst"]

    func matches(_ item: FileItem, now: Date = Date()) -> Bool {
        kindFits(item) && ageFits(item.modified, now) && sizeFits(item)
    }
    private func kindFits(_ i: FileItem) -> Bool {
        if kind == .any { return true }
        if kind == .folders || i.isFolder { return kind == .folders && i.isFolder }
        let ext = String(Files.split(i.name, isFolder: false).ext.dropFirst()).lowercased()
        func isA(_ types: UTType...) -> Bool { UTType(filenameExtension: ext).map { t in types.contains { t.conforms(to: $0) } } ?? false }
        switch kind {
        case .documents: return Self.office.contains(ext)
        case .pictures: return isA(.image) || AstroFile.isOne(i.name)
        case .music: return isA(.audio)
        case .videos: return isA(.movie, .video)
        case .archives: return Self.packed.contains(ext)
        case .apps: return ext == "app"
        case .any, .folders: return true
        }
    }
    private func ageFits(_ d: Date?, _ now: Date) -> Bool {
        if age == .any { return true }
        guard let d = d else { return false }
        let c = Calendar.current
        func since(_ part: Calendar.Component, _ n: Int) -> Date { c.date(byAdding: part, value: -n, to: now) ?? now }
        switch age {
        case .any: return true
        case .today: return c.isDate(d, inSameDayAs: now)
        case .week: return d >= since(.day, 7)
        case .month: return d >= since(.day, 30)
        case .year: return d >= since(.year, 1)
        case .older: return d < since(.year, 1)
        }
    }
    /// A folder has no size of its own.
    private func sizeFits(_ i: FileItem) -> Bool {
        if size == .any { return true }
        guard !i.isFolder, let n = i.size else { return false }
        switch size {
        case .any: return true
        case .small: return n <= 1_000_000
        case .medium: return n > 1_000_000 && n <= 100_000_000
        case .large: return n > 100_000_000 && n <= 1_000_000_000
        case .huge: return n > 1_000_000_000
        }
    }

    /// Each entry carries the filter that it leads to.
    func menu(_ target: AnyObject, _ action: Selector) -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ to: SearchFilter, _ on: Bool) { let i = m.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = target; i.representedObject = to; i.state = on ? .on : .off; i.indentationLevel = 1 }
        func head(_ s: String) { if !m.items.isEmpty { m.addItem(.separator()) }; m.addItem(withTitle: s, action: nil, keyEquivalent: "").isEnabled = false }
        head("Kind"); for k in Kind.allCases { var f = self; f.kind = k; add(k.rawValue, f, k == kind) }
        head("Date modified"); for a in Age.allCases { var f = self; f.age = a; add(a.rawValue, f, a == age) }
        head("Size"); for s in Size.allCases { var f = self; f.size = s; add(s.rawValue, f, s == size) }
        if isOn { m.addItem(.separator()); add("Clear Filters", SearchFilter(), false) }
        return m
    }
}
