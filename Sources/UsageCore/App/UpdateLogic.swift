import Foundation
import CryptoKit

/// A release version `X.Y.Z` (decimal digits, no leading zeros). A leading `v` is ignored.
/// Anything else (pre-release suffixes, two parts, letters) is malformed and never triggers an update.
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int, minor: Int, patch: Int

    public init?(_ text: String) {
        var s = Substring(text)
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9,
                  part.allSatisfy({ ("0"..."9").contains($0) }),
                  part == "0" || part.first != "0",
                  let n = Int(part) else { return nil }
            numbers.append(n)
        }
        major = numbers[0]; minor = numbers[1]; patch = numbers[2]
    }

    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

/// What a check found.
enum UpdateDecision: Equatable {
    /// A newer release: `tag` exactly as GitHub named it (used in download URLs and logs).
    case update(tag: String, version: ReleaseVersion)
    case upToDate
    /// `/releases/latest` did not point at a usable tag (no release yet, or a malformed tag).
    case noRelease
    /// The running bundle has no parseable version (e.g. a hand-made build); never update it.
    case badCurrentVersion
}

/// Why the updater does nothing at all for this run of the app.
enum UpdateSkip: String, Equatable {
    case envDisabled = "env-USAGE_UPDATE=0"
    case fixture = "env-USAGE_FIXTURE"
    case snapshot = "env-USAGE_SNAPSHOT"
    case notAppBundle = "not-app-bundle"
    case translocated = "translocated"
    case notInApplications = "not-in-applications"
    case notWritable = "not-writable"
    case badBase = "bad-USAGE_UPDATE_BASE"
}

/// Pure parts of the release-gated self-update (see `docs/DESIGN.md`, "Auto-update").
/// Everything here is deterministic and unit-tested; `AutoUpdater` / `UpdateJob` do the I/O.
enum UpdateLogic {
    static let defaultBase = "https://github.com/kindsusu/usage-widgets-mac"
    static let checksumsName = "SHA256SUMS"
    /// Settings key (UserDefaults, per app). Missing = on.
    static let settingKey = "autoUpdate"
    static let firstDelay: TimeInterval = 20
    static let interval: TimeInterval = 12 * 3600
    static let toggleDelay: TimeInterval = 3
    static let selfTestTimeout: TimeInterval = 10
    /// Upper bound for a downloaded zip; a release asset is a few MB.
    static let maxZipBytes = 64 * 1024 * 1024
    static let maxChecksumBytes = 64 * 1024

    /// Release asset for an app, chosen by its executable name: `ClaudeUsageBar.zip`, `CodexUsageBar.zip`.
    static func assetName(executable: String) -> String { executable + ".zip" }

    /// `USAGE_UPDATE_BASE` or the GitHub repository. https only, except plain http to this machine
    /// (localhost, 127.0.0.1, ::1) for local tests. No credentials, query or fragment. nil = refuse.
    static func baseURL(override: String?) -> URL? {
        let raw = (override?.isEmpty == false ? override! : defaultBase)
        guard let comps = URLComponents(string: raw), let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil, comps.query == nil, comps.fragment == nil else { return nil }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        var clean = comps
        clean.path = path
        return clean.url
    }

    static func latestURL(base: URL) -> URL {
        base.appendingPathComponent("releases").appendingPathComponent("latest")
    }

    static func assetURL(base: URL, tag: String, file: String) -> URL {
        base.appendingPathComponent("releases").appendingPathComponent("download")
            .appendingPathComponent(tag).appendingPathComponent(file)
    }

    /// Tag from the `Location` of `/releases/latest` (absolute or relative), e.g.
    /// `https://github.com/kindsusu/usage-widgets-mac/releases/tag/v1.2.3` → `v1.2.3`.
    /// nil when the path does not end in `/releases/tag/<tag>` or the tag is not a valid version
    /// (with no release GitHub redirects to `/releases` instead).
    static func tag(fromLocation location: String?) -> String? {
        guard let location, !location.isEmpty,
              let url = URL(string: location, relativeTo: URL(string: "https://github.com/")) else { return nil }
        let parts = url.absoluteURL.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[parts.count - 3] == "releases", parts[parts.count - 2] == "tag" else { return nil }
        let tag = String(parts[parts.count - 1])
        return ReleaseVersion(tag) != nil ? tag : nil
    }

    /// Periodic check: due once `interval` (12 h) of wall-clock time has passed since the last attempt,
    /// successful or not. A clock set backwards counts as due rather than never.
    static func isDue(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed >= interval || elapsed < 0
    }

    static func decide(currentVersion: String?, latestTag: String?) -> UpdateDecision {
        guard let currentVersion, let current = ReleaseVersion(currentVersion) else { return .badCurrentVersion }
        guard let latestTag, let latest = ReleaseVersion(latestTag) else { return .noRelease }
        return latest > current ? .update(tag: latestTag, version: latest) : .upToDate
    }

    /// `SHA256SUMS` (`shasum -a 256` / `sha256sum` output): `<64 hex>  <file>` or `<64 hex> *<file>` per line.
    /// Returns file → lowercase hex. Malformed lines are ignored; a file listed twice with different
    /// digests is dropped (ambiguous), so it can never verify.
    static func parseChecksums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var conflicting = Set<String>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let hex = line[..<space].lowercased()
            var name = line[space...].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit && $0.isASCII }), !name.isEmpty else { continue }
            if let existing = result[name], existing != hex { conflicting.insert(name) }
            result[name] = hex
        }
        for name in conflicting { result[name] = nil }
        return result
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Checks done before the updater is armed at all. `isWritable` is `access(path, W_OK)` in the app.
    static func skipReason(env: [String: String], bundlePath: String, isWritable: (String) -> Bool) -> UpdateSkip? {
        if env["USAGE_UPDATE"] == "0" { return .envDisabled }
        if env["USAGE_FIXTURE"] != nil { return .fixture }
        if env["USAGE_SNAPSHOT"] != nil { return .snapshot }
        let url = URL(fileURLWithPath: bundlePath).standardizedFileURL
        guard url.pathExtension == "app" else { return .notAppBundle }
        let components = url.pathComponents
        if components.contains("AppTranslocation") { return .translocated }
        // Installed = somewhere under an `Applications` folder (~/Applications, /Applications, subfolders).
        // Keeps `dist/` builds and copies on the Desktop out of it.
        guard components.dropLast().contains("Applications") else { return .notInApplications }
        let parent = url.deletingLastPathComponent().path
        guard isWritable(parent), isWritable(url.path) else { return .notWritable }
        if baseURL(override: env["USAGE_UPDATE_BASE"]) == nil { return .badBase }
        return nil
    }

    enum InfoMismatch: String, Equatable {
        case bundleID = "gate-bundle-id"
        case version = "gate-version"
        case executable = "gate-executable"
    }

    /// Info.plist gate for the unpacked bundle: same bundle id and executable as the running app,
    /// and `CFBundleShortVersionString` equal to the tag without its `v`.
    static func checkInfo(_ info: [String: Any], bundleID: String, executable: String, tag: String) -> InfoMismatch? {
        guard info["CFBundleIdentifier"] as? String == bundleID else { return .bundleID }
        guard info["CFBundleExecutable"] as? String == executable else { return .executable }
        let expected = (tag.first == "v" || tag.first == "V") ? String(tag.dropFirst()) : tag
        guard info["CFBundleShortVersionString"] as? String == expected else { return .version }
        return nil
    }

    /// Script for the relaunch: waits (≤ 10 s) for the old process to exit, then opens the bundle.
    /// Run as `/bin/sh -c <script> <bundle path> <pid>`; the path is an argument, never spliced into code.
    static let relaunchScript = "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.2; i=$((i+1)); done; exec /usr/bin/open \"$0\""

    /// `2026-12-09T03:00:00Z ClaudeUsageBar check latest=v1.2.0`
    static func logLine(date: Date, app: String, message: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        let oneLine = message.replacingOccurrences(of: "\n", with: " ")
        return "\(f.string(from: date)) \(app) \(oneLine)\n"
    }
}
