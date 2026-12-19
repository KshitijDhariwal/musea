import AppKit

// MARK: - Updates from GitHub Releases

/// Looks for a newer release of Muséa on GitHub, and installs it when asked.
@MainActor
final class Updater {
    static let repo = "KshitijDhariwal/musea"
    private let store = UserDefaults.standard
    private var busy = false
    private var timer: Timer?

    struct Release {
        let version: String
        let notes: String
        let zip: URL
        let page: URL
    }

    var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Checks quietly a minute after launch, then about once a day.
    func start() {
        let check = { [weak self] in
            guard let self else { return }
            let last = self.store.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
            if Date().timeIntervalSince(last) > 20 * 3600 { Task { await self.check(quietly: true) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { check() }
        timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { _ in
            DispatchQueue.main.async { check() }
        }
    }

    /// True when version `a` is newer than `b`. "v0.10" is newer than "0.9".
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func check(quietly: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        store.set(Date(), forKey: "lastUpdateCheck")
        let release: Release
        do {
            release = try await latest()
        } catch {
            log("update check failed: \(error)")
            if !quietly { tell("Couldn't check for updates", "Check your internet connection and try again.") }
            return
        }
        log("update check: have \(current), latest is \(release.version)")
        guard Updater.newer(release.version, than: current) else {
            if !quietly { tell("Muséa is up to date", "You have the newest version, \(current).") }
            return
        }
        if quietly && store.string(forKey: "skippedVersion") == release.version { return }
        ask(release, quietly: quietly)
    }

    private func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Updater.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Musea/\(current)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let asset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".zip") == true }),
              let zip = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
              let page = (json["html_url"] as? String).flatMap(URL.init(string:))
        else { throw URLError(.badServerResponse) }
        let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return Release(version: version, notes: json["body"] as? String ?? "", zip: zip, page: page)
    }

    private func ask(_ release: Release, quietly: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Muséa \(release.version) is available"
        var notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > 700 { notes = String(notes.prefix(700)) + "…" }
        alert.informativeText = "You have \(current)." + (notes.isEmpty ? "" : "\n\n" + notes)
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        if quietly { alert.addButton(withTitle: "Skip This Version") }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { await install(release) }
        case .alertThirdButtonReturn:
            store.set(release.version, forKey: "skippedVersion")
        default:
            break
        }
    }

    private func install(_ release: Release) async {
        log("installing \(release.version)")
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("musea-update-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let (downloaded, response) = try await URLSession.shared.download(from: release.zip)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let zip = work.appendingPathComponent("Musea.zip")
            try fm.moveItem(at: downloaded, to: zip)
            let unpacked = work.appendingPathComponent("new")
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
            guard let app = try fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "app" }),
                  Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
            else { throw CocoaError(.fileReadCorruptFile) }
            try run("/usr/bin/codesign", ["--verify", "--deep", app.path])

            // A small helper waits for this copy to quit, swaps in the new one and opens it.
            let swap = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            old="$2"; new="$3"; spare="$2.old"
            rm -rf "$spare"
            mv "$old" "$spare" || exit 1
            if mv "$new" "$old"; then rm -rf "$spare"; else mv "$spare" "$old"; fi
            xattr -dr com.apple.quarantine "$old" 2>/dev/null
            open "$old"
            rm -rf "$4"
            """
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", swap, "musea-swap", String(ProcessInfo.processInfo.processIdentifier),
                                Bundle.main.bundleURL.path, app.path, work.path]
            try helper.run()
            log("update ready, restarting")
            NSApp.terminate(nil)
        } catch {
            log("update failed: \(error)")
            try? fm.removeItem(at: work)
            let alert = NSAlert()
            alert.messageText = "The update didn't install"
            alert.informativeText = "Muséa \(current) is still installed. You can download \(release.version) from GitHub instead."
            alert.addButton(withTitle: "Open GitHub")
            alert.addButton(withTitle: "Close")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "Musea", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(tool) failed"])
        }
    }

    private func tell(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
