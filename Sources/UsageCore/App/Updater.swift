import AppKit
import Foundation
import Darwin

/// Appends one line per step to `~/Library/Logs/UsageWidgets/update.log` (both apps share the file).
/// Only timestamps, the app's executable name, tags, step names, failure categories, HTTP status codes
/// and exit codes go in. Never tokens, Keychain content, or error descriptions (they can carry anything).
enum UpdateLog {
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/UsageWidgets/update.log")
    }
    private static let maxBytes = 512 * 1024
    private static let lock = NSLock()

    static func write(app: String, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        let url = fileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let old = url.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        // O_APPEND keeps lines whole when both apps write at once.
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        let line = Array(UpdateLogic.logLine(date: Date(), app: app, message: message).utf8)
        _ = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }
}

/// A failed step. `category` is a fixed word for the log, e.g. `sha256-mismatch`, `gate-selftest`.
struct UpdateFailure: Error { let category: String }

/// Refuses every redirect for the `/releases/latest` probe (we only read its `Location`), and for downloads
/// allows only https targets (GitHub sends release assets to its CDN), or anything on a local test base.
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let follow: Bool
    let allowHTTP: Bool
    init(follow: Bool, allowHTTP: Bool) { self.follow = follow; self.allowHTTP = allowHTTP }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard follow, let scheme = request.url?.scheme?.lowercased() else { return completionHandler(nil) }
        completionHandler(scheme == "https" || (allowHTTP && scheme == "http") ? request : nil)
    }
}

/// One check-and-install run, off the main thread. Touches the installed app only after every gate passed.
struct UpdateJob: Sendable {
    enum Outcome: Sendable, Equatable {
        case upToDate, noRelease, badCurrentVersion
        case installed(tag: String)
        case failed(String)
    }

    let base: URL
    let bundleURL: URL
    let bundleID: String
    let executable: String
    let currentVersion: String?
    let log: @Sendable (String) -> Void
    /// Re-read right before the swap: turning the menu setting off mid-download cancels the install.
    let stillEnabled: @Sendable () -> Bool

    private var allowHTTP: Bool { base.scheme?.lowercased() == "http" }

    func run() async -> Outcome {
        do {
            log("check current=\(currentVersion ?? "-")")
            let latest = try await latestTag()
            switch UpdateLogic.decide(currentVersion: currentVersion, latestTag: latest) {
            case .badCurrentVersion:
                log("skip bad-current-version")
                return .badCurrentVersion
            case .noRelease:
                log("no-release")
                return .noRelease
            case .upToDate:
                log("up-to-date latest=\(latest ?? "-")")
                return .upToDate
            case .update(let tag, _):
                log("update-available latest=\(tag)")
                try await install(tag: tag)
                log("installed \(tag)")
                return .installed(tag: tag)
            }
        } catch let failure as UpdateFailure {
            log("failed \(failure.category)")
            return .failed(failure.category)
        } catch {
            log("failed unexpected")
            return .failed("unexpected")
        }
    }

    // MARK: Network

    private func session(follow: Bool) -> (URLSession, RedirectPolicy) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return (URLSession(configuration: config), RedirectPolicy(follow: follow, allowHTTP: allowHTTP))
    }

    private func request(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        r.setValue("usage-widgets-mac", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// `/releases/latest` on github.com (not the API, so no rate limit): the redirect's `Location` names the tag.
    private func latestTag() async throws -> String? {
        let (session, policy) = session(follow: false)
        defer { session.finishTasksAndInvalidate() }
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request(UpdateLogic.latestURL(base: base), timeout: 30), delegate: policy)
        } catch {
            throw UpdateFailure(category: "check-network")
        }
        guard let http = response as? HTTPURLResponse else { throw UpdateFailure(category: "check-response") }
        if (300..<400).contains(http.statusCode) {
            return UpdateLogic.tag(fromLocation: http.value(forHTTPHeaderField: "Location"))
        }
        if http.statusCode == 200 { return nil }
        throw UpdateFailure(category: "check-http-\(http.statusCode)")
    }

    private func fetchChecksums(tag: String) async throws -> [String: String] {
        let (session, policy) = session(follow: true)
        defer { session.finishTasksAndInvalidate() }
        let url = UpdateLogic.assetURL(base: base, tag: tag, file: UpdateLogic.checksumsName)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request(url, timeout: 60), delegate: policy)
        } catch {
            throw UpdateFailure(category: "checksums-network")
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateFailure(category: "checksums-http-\(code)") }
        guard data.count <= UpdateLogic.maxChecksumBytes, let text = String(data: data, encoding: .utf8) else {
            throw UpdateFailure(category: "checksums-format")
        }
        return UpdateLogic.parseChecksums(text)
    }

    private func download(tag: String, file: String, to dest: URL) async throws {
        let (session, policy) = session(follow: true)
        defer { session.finishTasksAndInvalidate() }
        let url = UpdateLogic.assetURL(base: base, tag: tag, file: file)
        let tmp: URL, response: URLResponse
        do {
            (tmp, response) = try await session.download(for: request(url, timeout: 300), delegate: policy)
        } catch {
            throw UpdateFailure(category: "download-network")
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateFailure(category: "download-http-\(code)") }
        let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? Int ?? 0
        guard size > 0, size <= UpdateLogic.maxZipBytes else { throw UpdateFailure(category: "download-size") }
        do { try FileManager.default.moveItem(at: tmp, to: dest) } catch { throw UpdateFailure(category: "download-move") }
    }

    // MARK: Install

    private func install(tag: String) async throws {
        let fm = FileManager.default
        let staging = try makeStaging()
        defer { try? fm.removeItem(at: staging) }

        // 1. Download and verify the zip against the release's SHA256SUMS.
        let zipName = UpdateLogic.assetName(executable: executable)
        let sums = try await fetchChecksums(tag: tag)
        guard let expected = sums[zipName] else { throw UpdateFailure(category: "checksums-missing") }
        let zip = staging.appendingPathComponent(zipName)
        try await download(tag: tag, file: zipName, to: zip)
        guard let zipData = try? Data(contentsOf: zip, options: .mappedIfSafe) else { throw UpdateFailure(category: "download-read") }
        guard UpdateLogic.sha256Hex(zipData) == expected else { throw UpdateFailure(category: "sha256-mismatch") }
        log("downloaded \(tag) sha256-ok")

        // 2. Unpack into the staging folder (same volume as the installed app, never in ~/Applications).
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try? fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        guard await Tool.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], timeout: 120) == .exit(0) else {
            throw UpdateFailure(category: "unzip")
        }
        let entries = (try? fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])) ?? []
        let apps = entries.filter { $0.pathExtension == "app" }
        guard apps.count == 1, let newApp = apps.first,
              let values = try? newApp.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              values.isDirectory == true, values.isSymbolicLink != true else {
            throw UpdateFailure(category: "unzip-layout")
        }

        // 3. Gates. All must pass before the installed app is touched.
        let plistURL = newApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let info = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any] else {
            throw UpdateFailure(category: "gate-info-plist")
        }
        if let mismatch = UpdateLogic.checkInfo(info, bundleID: bundleID, executable: executable, tag: tag) {
            throw UpdateFailure(category: mismatch.rawValue)
        }
        let exe = newApp.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable)
        guard let exeValues = try? exe.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              exeValues.isRegularFile == true, exeValues.isSymbolicLink != true else {
            throw UpdateFailure(category: "gate-executable-missing")
        }
        let sign = await Tool.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path], timeout: 60)
        guard sign == .exit(0) else { throw UpdateFailure(category: "gate-codesign") }
        // Minimal environment: the self-test needs nothing, and must not inherit test overrides.
        let selfTestEnv = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "USAGE_UPDATE": "0"]
        switch await Tool.run(exe.path, ["--selftest"], timeout: UpdateLogic.selfTestTimeout, environment: selfTestEnv) {
        case .exit(0): break
        case .timeout: throw UpdateFailure(category: "gate-selftest-timeout")
        case .exit(let code): throw UpdateFailure(category: "gate-selftest-exit-\(code)")
        case .launchFailed: throw UpdateFailure(category: "gate-selftest-launch")
        }
        log("gates-ok \(tag)")
        guard stillEnabled() else { throw UpdateFailure(category: "setting-off") }

        // 4. Back up the running version (one copy, outside ~/Applications so Spotlight/Launchpad show no twin).
        let backupDir = Self.supportDir.appendingPathComponent("backup", isDirectory: true)
        let backup = backupDir.appendingPathComponent(bundleURL.lastPathComponent)
        do {
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
            try fm.copyItem(at: bundleURL, to: backup)
        } catch {
            throw UpdateFailure(category: "backup")
        }
        log("backup-ok")

        // 5. Swap atomically: after this the installed path holds the new bundle and the old one sits in staging.
        if renamex_np(newApp.path, bundleURL.path, UInt32(RENAME_SWAP)) != 0 {
            let err = errno
            guard err == ENOTSUP || err == EINVAL else { throw UpdateFailure(category: "swap-errno-\(err)") }
            // Not APFS: let Foundation do its safe-save replace on the same volume.
            do { _ = try fm.replaceItemAt(bundleURL, withItemAt: newApp) } catch { throw UpdateFailure(category: "swap-replace") }
        }
        log("swapped \(tag)")
    }

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/UsageWidgets", isDirectory: true)
    }

    /// A fresh folder on the installed app's volume. The system's item-replacement directory is made for
    /// exactly this (hidden, same volume); fall back to Application Support if it is somewhere else.
    private func makeStaging() throws -> URL {
        let fm = FileManager.default
        let parent = bundleURL.deletingLastPathComponent()
        func sameVolume(_ url: URL) -> Bool {
            let a = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            let b = try? parent.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            guard let a, let b else { return false }
            return a.isEqual(b)
        }
        if let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundleURL, create: true) {
            if sameVolume(dir) { return dir }
            try? fm.removeItem(at: dir)
        }
        let dir = Self.supportDir.appendingPathComponent("staging", isDirectory: true)
            .appendingPathComponent("\(executable)-\(UUID().uuidString)", isDirectory: true)
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw UpdateFailure(category: "staging")
        }
        guard sameVolume(dir) else {
            try? fm.removeItem(at: dir)
            throw UpdateFailure(category: "staging-volume")
        }
        return dir
    }
}

/// Runs a system tool or the staged executable with a hard timeout. Output is discarded.
enum Tool {
    enum Result: Equatable { case exit(Int32), timeout, launchFailed }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval, environment: [String: String]? = nil) async -> Result {
        await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            if let environment { p.environment = environment }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            let once = Once()
            p.terminationHandler = { proc in
                if once.claim() { cont.resume(returning: .exit(proc.terminationStatus)) }
            }
            do { try p.run() } catch {
                if once.claim() { cont.resume(returning: .launchFailed) }
                return
            }
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() {
                    kill(pid, SIGKILL)
                    cont.resume(returning: .timeout)
                }
            }
        }
    }
}

/// Schedules checks (20 s after launch, then every 12 h of wall-clock time) and relaunches after an install.
/// Inert unless running from an installed, writable `.app` under an `Applications` folder (see `UpdateLogic.skipReason`).
@MainActor
final class AutoUpdater {
    private let env: [String: String]
    private let bundle: Bundle
    private var armed = false
    private var running = false
    private var lastAttempt: Date?
    private var ticker: Timer?
    private var pending: DispatchWorkItem?

    init(env: [String: String], bundle: Bundle = .main) {
        self.env = env
        self.bundle = bundle
    }

    nonisolated static var settingOn: Bool {
        UserDefaults.standard.object(forKey: UpdateLogic.settingKey) as? Bool ?? true
    }

    /// `CFBundleShortVersionString` of the running app (set from `VERSION` by `scripts/assemble-app.sh`).
    nonisolated static var currentVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    private var executable: String {
        bundle.executableURL?.lastPathComponent ?? (bundle.infoDictionary?["CFBundleExecutable"] as? String ?? "UsageBar")
    }

    func start() {
        let skip: UpdateSkip? = bundle.bundleIdentifier == nil ? .notAppBundle
            : UpdateLogic.skipReason(env: env, bundlePath: bundle.bundleURL.path, isWritable: { access($0, W_OK) == 0 })
        if let skip {
            // Dev and screenshot runs stay silent; anything else says once why updates are off.
            if ![.notAppBundle, .fixture, .snapshot, .notInApplications].contains(skip) {
                UpdateLog.write(app: executable, "disabled \(skip.rawValue)")
            }
            return
        }
        armed = true
        schedule(after: UpdateLogic.firstDelay)
        // Hourly tick, check when 12 h of wall-clock time have passed (a Timer alone would not count sleep).
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    /// Menu checkbox. Turning it on checks in ~3 s.
    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: UpdateLogic.settingKey)
        pending?.cancel()
        pending = nil
        if on, armed { schedule(after: UpdateLogic.toggleDelay) }
    }

    private func tick() {
        if UpdateLogic.isDue(lastAttempt: lastAttempt, now: Date()) { check() }
    }

    private func schedule(after delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func check() {
        pending = nil
        guard armed, Self.settingOn, !running,
              let bundleID = bundle.bundleIdentifier,
              let base = UpdateLogic.baseURL(override: env["USAGE_UPDATE_BASE"]) else { return }
        running = true
        lastAttempt = Date()
        let name = executable
        let job = UpdateJob(base: base, bundleURL: bundle.bundleURL, bundleID: bundleID, executable: name,
                            currentVersion: Self.currentVersion,
                            log: { UpdateLog.write(app: name, $0) },
                            stillEnabled: { AutoUpdater.settingOn })
        // `UpdateJob.run` is nonisolated async, so the work itself runs off the main thread.
        Task(priority: .utility) { @MainActor [weak self] in
            let outcome = await job.run()
            self?.finish(outcome)
        }
    }

    /// Failures wait for the next 12 h tick; there is no retry loop.
    private func finish(_ outcome: UpdateJob.Outcome) {
        running = false
        guard case .installed = outcome else { return }
        relaunch()
    }

    private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", UpdateLogic.relaunchScript, bundle.bundleURL.path, String(getpid())]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            // The new version is installed; it starts next time the app is opened.
            UpdateLog.write(app: executable, "relaunch-failed")
            return
        }
        UpdateLog.write(app: executable, "relaunch")
        NSApp.terminate(nil)
    }
}
