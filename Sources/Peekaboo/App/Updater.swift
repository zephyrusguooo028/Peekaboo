import AppKit
import CryptoKit
import Observation

/// Checks GitHub Releases for a newer version and installs it in place.
/// This is the only network access in Peekaboo; it can be turned off in Settings.
///
/// Quiet by default: a new version downloads in the background and is swapped in while
/// you're away (idle, screen locked or display asleep) or when Peekaboo quits, then
/// Peekaboo reopens where it was. Nothing pops up. Updating by hand goes through
/// `UpdateWindow`, which follows the whole thing from download to "updated".
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let repo = "zephyrusguooo028/Peekaboo"

    enum State: Equatable {
        case idle, checking, upToDate
        case available(version: String)
        case downloading(Double)
        case verifying
        case ready(version: String)
        case installing
        case failed(String)
    }

    var state: State = .idle
    /// Release notes of the version on offer (or of the one just installed), one line per item.
    var notes = ReleaseNotes()
    /// Bytes downloaded so far / expected.
    var received: Int64 = 0
    var expected: Int64 = 0
    /// Size of the dmg on offer, from the release listing.
    var size: Int64 = 0
    /// Set after Peekaboo reopens from an update: the version it is now on.
    var updatedTo: String?

    var lastCheck: Date? { didSet { UserDefaults.standard.set(lastCheck, forKey: "update.lastCheck") } }
    var autoCheck: Bool { didSet { UserDefaults.standard.set(autoCheck, forKey: "update.auto"); schedule() } }
    /// Download in the background and switch over while the user is away or on quit.
    var autoInstall: Bool {
        didSet {
            UserDefaults.standard.set(autoInstall, forKey: "update.autoInstall")
            if !autoInstall, case .ready(let v) = state { state = .available(version: v) }
            if autoInstall, case .available(let v) = state { Task { await stageQuietly(v) } }
        }
    }

    @ObservationIgnored private var asset: (url: URL, sha256: String?)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var staged: URL?
    @ObservationIgnored private var installStarted = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Version of the release in `asset`.
    @ObservationIgnored private(set) var pendingVersion: String?

    var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    /// Only when the user has to do something; a quietly staged update doesn't count.
    var hasUpdate: Bool {
        if case .available = state { return true }
        return false
    }

    private init() {
        let d = UserDefaults.standard
        autoCheck = d.object(forKey: "update.auto") as? Bool ?? true
        lastCheck = d.object(forKey: "update.lastCheck") as? Date
        autoInstall = d.object(forKey: "update.autoInstall") as? Bool ?? true
    }

    // MARK: - Schedule

    func start() {
        guard !Demo.active else { return }
        let d = UserDefaults.standard
        // Back from an update.
        if let v = d.string(forKey: "update.installing") {
            let showPage = d.bool(forKey: "update.showPage")
            d.removeObject(forKey: "update.installing")
            d.removeObject(forKey: "update.showPage")
            if !Self.newer(v, than: current) {
                updatedTo = current
                notes = ReleaseNotes(markdown: d.string(forKey: "update.notes") ?? "")
                d.set(current, forKey: "update.updatedTo")
                d.set(Date(), forKey: "update.updatedAt")
                if showPage { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { UpdateWindow.show() } }
            } else if showPage {
                state = .failed(L("没有装上，可以再试一次", "Didn't install, try again"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { UpdateWindow.show() }
            }
        } else if let v = d.string(forKey: "update.updatedTo"), v == current,
                  let at = d.object(forKey: "update.updatedAt") as? Date, Date().timeIntervalSince(at) < 3 * 86_400 {
            updatedTo = v
            notes = ReleaseNotes(markdown: d.string(forKey: "update.notes") ?? "")
        }
        if let raw = d.string(forKey: "update.reopenTab") {
            d.removeObject(forKey: "update.reopenTab")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { WindowManager.shared.show(MainTab(rawValue: raw)) }
        }

        schedule()
        watchAway()
        if autoCheck, lastCheck.map({ Date().timeIntervalSince($0) > Self.interval }) ?? true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { Task { await self.check(silent: true) } }
        }
    }

    static let interval: TimeInterval = 6 * 3600

    private func schedule() {
        timer?.invalidate()
        guard autoCheck else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(silent: true) }
        }
    }

    /// Install a staged update when the user steps away: screen locked or display asleep.
    /// Waking up also catches up on a check missed while the Mac slept.
    private func watchAway() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let away: @Sendable (Notification) -> Void = { _ in
            Task { @MainActor in Updater.shared.installIfAway(force: true) }
        }
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: away))
        observers.append(DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: away))
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let u = Updater.shared
                if u.autoCheck, u.lastCheck.map({ Date().timeIntervalSince($0) > Updater.interval }) ?? true {
                    try? await Task.sleep(for: .seconds(20))
                    await u.check(silent: true)
                }
            }
        })
    }

    static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: - Check

    func check(silent: Bool = false) async {
        switch state { case .checking, .downloading, .verifying, .installing, .ready: return; default: break }
        state = .checking
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Peekaboo-Updater", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { throw URLError(.badServerResponse) }
            lastCheck = Date()
            let assets = json["assets"] as? [[String: Any]] ?? []
            guard Self.newer(tag, than: current),
                  let dmg = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                  let urlString = dmg["browser_download_url"] as? String, let url = URL(string: urlString) else {
                state = .upToDate
                return
            }
            let digest = (dmg["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            if asset?.url != url { staged = nil }
            asset = (url, digest)
            size = (dmg["size"] as? NSNumber)?.int64Value ?? 0
            let body = json["body"] as? String ?? ""
            UserDefaults.standard.set(body, forKey: "update.notes")
            notes = ReleaseNotes(markdown: body)
            let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            pendingVersion = version
            state = .available(version: version)
            if silent { await announce(version) }
        } catch {
            state = silent ? .idle : .failed(L("连不上 GitHub", "Couldn't reach GitHub"))
        }
    }

    /// An automatic check found `version`: stage it quietly, or (auto-install off) tell the user once.
    private func announce(_ version: String) async {
        if autoInstall { await stageQuietly(version); return }
        let d = UserDefaults.standard
        guard d.string(forKey: "update.notified") != version else { return }
        d.set(version, forKey: "update.notified")
        AlertManager.shared.notify(id: "update", title: L("Peekaboo \(version) 可更新", "Peekaboo \(version) is available"),
                                   body: notes.headline ?? L("点击查看", "Click to see what's new"), tab: .settings, install: true)
    }

    /// Download and verify without telling anyone; it goes in when the user is away.
    private func stageQuietly(_ version: String) async {
        do {
            _ = try await download()
            state = .ready(version: version)
            startIdleWatch()
        } catch {
            state = .available(version: version)
        }
    }

    // MARK: - Download

    /// Downloads and verifies the dmg; reuses an earlier download of the same file.
    private func download() async throws -> URL {
        if let staged, FileManager.default.fileExists(atPath: staged.path) { return staged }
        guard let asset else { throw URLError(.badURL) }
        received = 0
        expected = size
        state = .downloading(0)
        let (tmp, _) = try await URLSession.shared.download(from: asset.url, delegate: ProgressDelegate { got, total in
            Task { @MainActor in
                let u = Updater.shared
                guard case .downloading = u.state else { return }
                u.received = got
                if total > 0 { u.expected = total }
                u.state = .downloading(u.expected > 0 ? min(1, Double(got) / Double(u.expected)) : 0)
            }
        })
        let dir = Paths.support.appendingPathComponent("Updates")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dmg = dir.appendingPathComponent("Peekaboo-update.dmg")
        try? FileManager.default.removeItem(at: dmg)
        try FileManager.default.moveItem(at: tmp, to: dmg)
        state = .verifying
        if let want = asset.sha256?.lowercased() {
            let got = try await Task.detached(priority: .userInitiated) {
                SHA256.hash(data: try Data(contentsOf: dmg, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            }.value
            guard got == want else {
                try? FileManager.default.removeItem(at: dmg)
                throw NSError(domain: "Peekaboo", code: 1, userInfo: [NSLocalizedDescriptionKey: L("文件校验不通过", "Checksum mismatch")])
            }
        }
        staged = dmg
        return dmg
    }

    // MARK: - Install

    /// Updating by hand: the update window shows each step, and comes back after the restart.
    func install() {
        guard asset != nil || staged != nil else { return }
        switch state { case .downloading, .verifying, .installing: return; default: break }
        Task {
            do {
                let dmg = try await download()
                state = .verifying
                try? await Task.sleep(for: .milliseconds(450))
                state = .installing
                try? await Task.sleep(for: .milliseconds(900))
                UserDefaults.standard.set(true, forKey: "update.showPage")
                try runInstaller(dmg: dmg, relaunch: true, quiet: false)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Re-run whatever failed.
    func retry() {
        if asset != nil { install() } else { Task { await check() } }
    }

    /// While an update waits: install once the user has been away for a while.
    private func startIdleWatch() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.installIfAway(force: false) }
        }
    }

    /// Hidden setting `update.idleMinutes`, mainly for testing.
    static var idleMinutes: Double { UserDefaults.standard.object(forKey: "update.idleMinutes") as? Double ?? 8 }

    static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
    }

    /// `force`: the screen just locked or went dark, no need to wait for the idle timer.
    private func installIfAway(force: Bool) {
        guard autoInstall, case .ready = state, let staged, !installStarted,
              force || Self.idleSeconds >= Self.idleMinutes * 60,
              !ScreenshotController.shared.busy, UpdateWindow.window?.isVisible != true else { return }
        // Put the main window back where it was after the restart.
        if WindowManager.shared.window?.isVisible == true {
            UserDefaults.standard.set(AppState.shared.tab.rawValue, forKey: "update.reopenTab")
        }
        state = .installing
        do { try runInstaller(dmg: staged, relaunch: true, quiet: true) } catch { state = .failed(error.localizedDescription) }
    }

    /// Called when Peekaboo quits: put the downloaded version in place without reopening.
    func installOnQuit() {
        guard autoInstall, case .ready = state, let staged, !installStarted else { return }
        try? runInstaller(dmg: staged, relaunch: false, quiet: true)
    }

    private func runInstaller(dmg: URL, relaunch: Bool, quiet: Bool) throws {
        installStarted = true
        idleTimer?.invalidate()
        if let v = pendingVersion { UserDefaults.standard.set(v, forKey: "update.installing") }
        let app = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        // Runs after Peekaboo quits: mount, replace the bundle, clear quarantine, reopen.
        // A quiet reopen (-g) stays in the background so it never takes focus.
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done
        MNT=$(mktemp -d /tmp/peekaboo-mnt.XXXXXX)
        hdiutil attach -nobrowse -noverify -quiet -mountpoint "$MNT" "\(dmg.path)" || exit 1
        if [ -d "$MNT/Peekaboo.app" ]; then
          rm -rf "\(app).old"; mv "\(app)" "\(app).old" && ditto "$MNT/Peekaboo.app" "\(app)" && rm -rf "\(app).old" || mv "\(app).old" "\(app)"
          xattr -dr com.apple.quarantine "\(app)" 2>/dev/null
        fi
        hdiutil detach -quiet "$MNT"; rm -f "\(dmg.path)"
        \(relaunch ? "open \(quiet ? "-g " : "")\"\(app)\"" : "")
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try p.run()
        if relaunch { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) } }
    }

    // MARK: - Preview

    /// Puts the updater in a given state without touching the network, for `--update-preview`.
    func preview(_ s: State, notes markdown: String, received: Int64 = 0, expected: Int64 = 0, updatedTo: String? = nil) {
        state = s
        notes = ReleaseNotes(markdown: markdown)
        self.received = received
        self.expected = expected
        self.size = expected
        self.updatedTo = updatedTo
        if case .available(let v) = s { pendingVersion = v }
    }
}

/// GitHub release notes boiled down to a headline and a few items in the UI language.
/// Releases are written as "中文 · English" lines; each line keeps only the matching half.
struct ReleaseNotes: Equatable {
    var headline: String?
    var items: [String] = []

    init() {}

    init(markdown: String) {
        for raw in markdown.components(separatedBy: .newlines) {
            var s = raw.trimmingCharacters(in: .whitespaces)
            // Stop at the download / checksum section.
            if s.hasPrefix("```") || s.uppercased().hasPrefix("SHA-256") || s.hasPrefix("**下载") || s.lowercased().hasPrefix("**download") { break }
            if s.isEmpty || s.hasPrefix("<!--") || s.lowercased().hasPrefix("**full changelog") { continue }
            let bold = s.hasPrefix("**") || s.hasPrefix("#")
            var bullet = false
            for p in ["- ", "* ", "• "] where s.hasPrefix(p) { s.removeFirst(p.count); bullet = true }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "#* ")).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            s = Self.pickLanguage(s)
            guard !s.isEmpty else { continue }
            if bold && !bullet && headline == nil && items.isEmpty { headline = s } else if items.count < 6 { items.append(s) }
        }
    }

    /// "中文 · English" → one half. Also splits "中文标题 English title" on the last CJK character.
    static func pickLanguage(_ s: String) -> String {
        let en = Loc.isEnglish
        if let r = s.range(of: " · ", options: .backwards) {
            let a = String(s[..<r.lowerBound]), b = String(s[r.upperBound...])
            if hasCJK(a) && !hasCJK(b) { return (en ? b : a).trimmingCharacters(in: .whitespaces) }
        }
        guard hasCJK(s), let last = s.lastIndex(where: { isCJK($0) }) else { return s }
        let tail = s[s.index(after: last)...].trimmingCharacters(in: .whitespaces)
        // Only split when the tail is a real English phrase, not a unit or a version.
        guard tail.filter(\.isLetter).count >= 6, tail.first?.isLetter == true else { return s }
        return en ? tail : String(s[...last]).trimmingCharacters(in: .whitespaces)
    }

    private static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3000...0x303F).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
    }
    private static func hasCJK(_ s: String) -> Bool { s.contains(where: isCJK) }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: (Int64, Int64) -> Void
    init(_ f: @escaping (Int64, Int64) -> Void) { onProgress = f }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        onProgress(w, t)
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
