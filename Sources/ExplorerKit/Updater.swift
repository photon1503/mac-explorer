import AppKit
import CryptoKit

/// Looks for a newer release on GitHub once a day, and installs it after a yes.
final class Updater: NSObject {
    static let shared = Updater()
    static let id = "com.photon1503.simple-explorer"
    /// The tests in CI put another address into their copy of the app. The signature is needed from there too.
    static let releases = Bundle.main.object(forInfoDictionaryKey: "UpdateSource") as? String ?? "https://github.com/photon1503/mac-explorer/releases"
    /// Releases carry the public half of the key they are signed with; an own build has none and does not update itself.
    static let key = (Bundle.main.object(forInfoDictionaryKey: "UpdateKey") as? String).flatMap { Data(base64Encoded: $0) }
    /// The version of this app; empty where the code runs in something else, such as a test.
    static var version = Bundle.main.bundleIdentifier == id ? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" : ""

    var isBusy: () -> Bool = { false }, say: (String?) -> Void = { _ in }
    private let defaults = UserDefaults.standard
    private var working = false, timer: Timer?
    var isAutomatic: Bool {
        get { defaults.object(forKey: "autoUpdate") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoUpdate"); if newValue { checkIfDue() } }
    }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
    /// "1.2" from https://github.com/…/releases/tag/v1.2, where "latest" leads to.
    static func version(in url: URL) -> String? {
        guard url.absoluteString.hasPrefix(releases + "/tag/v") else { return nil }
        let v = String(url.lastPathComponent.dropFirst())
        return v.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression) != nil ? v : nil
    }

    func start() {
        guard !Self.version.isEmpty, Self.key != nil else { return }
        checkIfDue()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.checkIfDue() }
    }
    private func checkIfDue() {
        guard isAutomatic, NSApp.isActive, Date().timeIntervalSince(defaults.object(forKey: "updateCheck") as? Date ?? .distantPast) > 86400 else { return }
        check(quiet: true)
    }

    /// `quiet` says nothing when there is nothing new; `agreed` installs without another question.
    func check(quiet: Bool = false, agreed: Bool = false) {
        guard !working else { return }
        working = true
        var ask = URLRequest(url: URL(string: Self.releases + "/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        ask.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: ask) { _, answer, error in
            let new = answer?.url.flatMap(Self.version(in:))
            DispatchQueue.main.async {
                self.working = false
                guard let new = new else {
                    if !quiet { self.tell("Cannot look for updates.", error?.localizedDescription ?? "GitHub did not answer as expected.") }
                    return
                }
                self.defaults.set(Date(), forKey: "updateCheck")
                guard Self.isNewer(new, than: Self.version) else {
                    if !quiet { self.tell("Simple Explorer is up to date.", "You have version \(Self.version).") }
                    return
                }
                if agreed || self.offer(new) { self.install(new) }
            }
        }.resume()
    }
    private func offer(_ new: String) -> Bool {
        let a = NSAlert()
        a.messageText = "Simple Explorer \(new) is available."; a.informativeText = "You have version \(Self.version). Installing restarts the app."
        a.addButton(withTitle: "Install and Restart"); a.addButton(withTitle: "Later")
        return a.runModal() == .alertFirstButtonReturn
    }
    private func tell(_ title: String, _ text: String, page: Bool = false) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.addButton(withTitle: "OK")
        if page { a.addButton(withTitle: "Open Download Page") }
        if a.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(URL(string: Self.releases + "/latest")!) }
    }

    private func install(_ new: String) {
        guard let key = Self.key else { tell("This copy cannot update itself.", "It was built without the key that proves where an update comes from.", page: true); return }
        guard !isBusy() else { tell("Files are still being copied or moved.", "Install the update when that is done."); return }
        working = true; say("Downloading version \(new)…")
        let app = Bundle.main.bundleURL
        let zip = URL(string: Self.releases + "/download/v\(new)/SimpleExplorer.zip")!
        URLSession.shared.downloadTask(with: zip) { file, answer, error in
            let result = Result<Void, Error> {
                if let error = error { throw error }
                guard let file = file, (answer as? HTTPURLResponse)?.statusCode == 200 else { throw OperationError("The download is not there. Try again later.") }
                guard let proof = try? Data(contentsOf: zip.appendingPathExtension("sig")), Self.isSigned(try Data(contentsOf: file), proof, key: key)
                else { throw OperationError("The download has no valid signature, so it may not come from the maker of Simple Explorer. Nothing was changed.") }
                try Self.replace(app, with: file, version: new)
            }
            DispatchQueue.main.async {
                self.working = false; self.say(nil)
                switch result {
                // Not from within this block: quitting may wait for others like it.
                case .success: RunLoop.main.perform(inModes: [.common]) { self.restart(app) }
                case .failure(let e): self.tell("The update could not be installed.", e.localizedDescription, page: true)
                }
            }
        }.resume()
    }

    /// ECDSA with P-256 and SHA-256, as "openssl dgst -sha256 -sign" makes it.
    static func isSigned(_ data: Data, _ proof: Data, key: Data) -> Bool {
        guard let k = try? P256.Signing.PublicKey(derRepresentation: key), let s = try? P256.Signing.ECDSASignature(derRepresentation: proof) else { return false }
        return k.isValidSignature(s, for: data)
    }

    /// Unpacks the download beside the app, checks it, and only then puts it in the app's place.
    static func replace(_ app: URL, with zip: URL, version: String, id: String = Updater.id) throws {
        let fm = FileManager.default
        guard !app.path.contains("/AppTranslocation/") else { throw OperationError("Move Simple Explorer to the Applications folder first, then open it from there.") }
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        try Operations.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path], in: work)
        guard let new = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == id, info["CFBundleShortVersionString"] as? String == version
        else { throw OperationError("The download is not the expected version.") }
        do { try Operations.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", new.path], in: work) } catch { throw OperationError("The download is damaged.") }
        do { _ = try fm.replaceItemAt(app, withItemAt: new) } catch {
            throw OperationError(error.localizedDescription + "\n\nIf macOS is blocking this, turn on Simple Explorer under System Settings > Privacy & Security > App Management, or download the new version yourself.")
        }
    }

    private func restart(_ app: URL) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits until this app has ended.
        p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$1\"", String(ProcessInfo.processInfo.processIdentifier), app.path]
        do { try p.run(); NSApp.terminate(nil) } catch { tell("The update is installed.", "Quit and open Simple Explorer again to use it.") }
    }
}
