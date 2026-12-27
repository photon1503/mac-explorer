import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// An open window with its tabs, kept for the next start.
struct SavedWindow: Equatable {
    var tabs: [String], current: Int, frame: String
    /// The second folder of each tab, or "".
    var others: [String] = []

    static func load(_ d: UserDefaults) -> [SavedWindow] {
        (d.array(forKey: "windows") as? [[String: Any]] ?? []).compactMap {
            guard let tabs = $0["tabs"] as? [String], !tabs.isEmpty else { return nil }
            return SavedWindow(tabs: tabs, current: $0["current"] as? Int ?? 0, frame: $0["frame"] as? String ?? "", others: $0["others"] as? [String] ?? [])
        }
    }
    static func save(_ list: [SavedWindow], _ d: UserDefaults) {
        d.set(list.map { ["tabs": $0.tabs, "current": $0.current, "frame": $0.frame, "others": $0.others] as [String: Any] }, forKey: "windows")
    }
    /// The folders that still exist, and which of them was open.
    var folders: (urls: [URL], current: Int, others: [URL?]) {
        let here = tabs.enumerated().map { ($0.offset, URL(fileURLWithPath: $0.element, isDirectory: false)) }.filter { Files.isFolder($0.1) }
        return (here.map(\.1), here.firstIndex { $0.0 == current } ?? 0, here.map { i, _ in
            guard others.indices.contains(i), !others[i].isEmpty else { return nil }
            let u = URL(fileURLWithPath: others[i], isDirectory: false); return Files.isFolder(u) ? u : nil
        })
    }
}

/// ⌃⌘E in any app, as Windows+E. Needs no permission, unlike watching the keyboard.
final class HotKey {
    static let shared = HotKey()
    var onPress: () -> Void = {}
    private var key: EventHotKeyRef?, handler: EventHandlerRef?
    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "hotKey") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hotKey"); update() }
    }
    func update() {
        if let k = key { UnregisterEventHotKey(k); key = nil }
        guard isOn else { return }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.shared.onPress() }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(controlKey | cmdKey), EventHotKeyID(signature: 0x5345_5850, id: 1), GetEventDispatcherTarget(), 0, &key)
    }
}

/// Starting with the Mac, so that the shortcut works at once. Needs macOS 13.
enum LoginItem {
    static var isAvailable: Bool { if #available(macOS 13, *) { return true }; return false }
    static var isOn: Bool { if #available(macOS 13, *) { return SMAppService.mainApp.status == .enabled }; return false }
    static func toggle() throws {
        guard #available(macOS 13, *) else { return }
        if isOn { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    /// Whether macOS started the app at login, which should not open a window.
    static var startedUs: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication) else { return false }
        return e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}
