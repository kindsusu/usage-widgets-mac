import Foundation
import Testing
@testable import UsageCore

@Suite struct ReleaseVersionTests {
    @Test func parsesWithOrWithoutV() {
        #expect(ReleaseVersion("1.2.3")?.description == "1.2.3")
        #expect(ReleaseVersion("v1.2.3")?.description == "1.2.3")
        #expect(ReleaseVersion("V10.0.20")?.description == "10.0.20")
        #expect(ReleaseVersion("v0.0.0") != nil)
    }

    @Test func rejectsMalformed() {
        for bad in ["", "v", "1", "1.2", "1.2.3.4", "1.2.x", "v1.2.3-beta", "1.2.3+5", " 1.2.3", "1.2.3 ",
                    "01.2.3", "1.02.3", "vv1.2.3", "1..3", "-1.2.3", "１.２.３", "1.2.9999999999", "latest"] {
            #expect(ReleaseVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func comparesNumerically() {
        let v = { ReleaseVersion($0)! }
        #expect(v("1.0.10") > v("1.0.9"))
        #expect(v("1.10.0") > v("1.9.9"))
        #expect(v("2.0.0") > v("1.99.99"))
        #expect(v("v1.2.3") == v("1.2.3"))
        #expect(!(v("1.2.3") < v("1.2.3")))
    }
}

@Suite struct UpdateLogicTests {
    @Test func tagFromLocation() {
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases/tag/v1.2.3") == "v1.2.3")
        #expect(UpdateLogic.tag(fromLocation: "/kindsusu/usage-widgets-mac/releases/tag/v1.2.3") == "v1.2.3")
        #expect(UpdateLogic.tag(fromLocation: "http://127.0.0.1:8765/releases/tag/1.0.1") == "1.0.1")
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases/tag/v1.2.3/") == "v1.2.3")
        // No release yet: GitHub redirects to the releases list.
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases") == nil)
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases/tag/nightly") == nil)
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases/tag/v1.2.3-rc1") == nil)
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/tree/tag/v1.2.3") == nil)
        #expect(UpdateLogic.tag(fromLocation: "https://github.com/kindsusu/usage-widgets-mac/releases/tag/..%2Fv1.2.3") == nil)
        #expect(UpdateLogic.tag(fromLocation: "") == nil)
        #expect(UpdateLogic.tag(fromLocation: nil) == nil)
    }

    @Test func decision() {
        #expect(UpdateLogic.decide(currentVersion: "1.0.0", latestTag: "v1.0.1") == .update(tag: "v1.0.1", version: ReleaseVersion("1.0.1")!))
        #expect(UpdateLogic.decide(currentVersion: "1.0.0", latestTag: "1.1.0") == .update(tag: "1.1.0", version: ReleaseVersion("1.1.0")!))
        #expect(UpdateLogic.decide(currentVersion: "1.0.1", latestTag: "v1.0.1") == .upToDate)
        // Never downgrade (e.g. a local build ahead of the last release).
        #expect(UpdateLogic.decide(currentVersion: "1.2.0", latestTag: "v1.1.9") == .upToDate)
        #expect(UpdateLogic.decide(currentVersion: "1.0.0", latestTag: nil) == .noRelease)
        #expect(UpdateLogic.decide(currentVersion: "1.0.0", latestTag: "v2") == .noRelease)
        #expect(UpdateLogic.decide(currentVersion: nil, latestTag: "v1.0.1") == .badCurrentVersion)
        #expect(UpdateLogic.decide(currentVersion: "1.0", latestTag: "v1.0.1") == .badCurrentVersion)
    }

    @Test func checksums() {
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "B", count: 64)
        let text = """
        \(a)  ClaudeUsageBar.zip
        \(b) *CodexUsageBar.zip

        not-a-hash  Other.zip
        \(String(repeating: "c", count: 63))  Short.zip
        \(a)
        """
        let sums = UpdateLogic.parseChecksums(text)
        #expect(sums == ["ClaudeUsageBar.zip": a, "CodexUsageBar.zip": b.lowercased()])
        // CRLF line endings from another tool still parse.
        #expect(UpdateLogic.parseChecksums("\(a)  ClaudeUsageBar.zip\r\n")["ClaudeUsageBar.zip"] == a)
        // Same file with two different digests: ambiguous, so it never verifies.
        let dup = "\(a)  ClaudeUsageBar.zip\n\(String(repeating: "d", count: 64))  ClaudeUsageBar.zip\n"
        #expect(UpdateLogic.parseChecksums(dup)["ClaudeUsageBar.zip"] == nil)
        #expect(UpdateLogic.parseChecksums("\(a)  X.zip\n\(a)  X.zip\n")["X.zip"] == a)
    }

    @Test func sha256() {
        #expect(UpdateLogic.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(UpdateLogic.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func assetNamesFollowTheExecutable() {
        #expect(UpdateLogic.assetName(executable: "ClaudeUsageBar") == "ClaudeUsageBar.zip")
        #expect(UpdateLogic.assetName(executable: "CodexUsageBar") == "CodexUsageBar.zip")
    }

    @Test func baseURLOverride() {
        #expect(UpdateLogic.baseURL(override: nil)?.absoluteString == "https://github.com/kindsusu/usage-widgets-mac")
        #expect(UpdateLogic.baseURL(override: "")?.absoluteString == "https://github.com/kindsusu/usage-widgets-mac")
        #expect(UpdateLogic.baseURL(override: "http://127.0.0.1:8765/")?.absoluteString == "http://127.0.0.1:8765")
        #expect(UpdateLogic.baseURL(override: "http://localhost:8765/repo")?.absoluteString == "http://localhost:8765/repo")
        #expect(UpdateLogic.baseURL(override: "https://example.test/a/b/")?.absoluteString == "https://example.test/a/b")
        // Plain http anywhere else, other schemes, credentials, queries: refused.
        #expect(UpdateLogic.baseURL(override: "http://example.com/repo") == nil)
        #expect(UpdateLogic.baseURL(override: "http://127.0.0.1.example.com") == nil)
        #expect(UpdateLogic.baseURL(override: "file:///tmp/repo") == nil)
        #expect(UpdateLogic.baseURL(override: "ftp://127.0.0.1/") == nil)
        #expect(UpdateLogic.baseURL(override: "https://user:pw@example.com/") == nil)
        #expect(UpdateLogic.baseURL(override: "https://example.com/?x=1") == nil)
        #expect(UpdateLogic.baseURL(override: "not a url") == nil)
    }

    @Test func releaseURLs() {
        let base = UpdateLogic.baseURL(override: nil)!
        #expect(UpdateLogic.latestURL(base: base).absoluteString == "https://github.com/kindsusu/usage-widgets-mac/releases/latest")
        #expect(UpdateLogic.assetURL(base: base, tag: "v1.2.3", file: "SHA256SUMS").absoluteString
                == "https://github.com/kindsusu/usage-widgets-mac/releases/download/v1.2.3/SHA256SUMS")
        let local = UpdateLogic.baseURL(override: "http://127.0.0.1:8765")!
        #expect(UpdateLogic.assetURL(base: local, tag: "v1.2.3", file: "ClaudeUsageBar.zip").absoluteString
                == "http://127.0.0.1:8765/releases/download/v1.2.3/ClaudeUsageBar.zip")
    }

    @Test func skipReasons() {
        let app = "/Users/u/Applications/Claude 사용량.app"
        let yes: (String) -> Bool = { _ in true }
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: app, isWritable: yes) == nil)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: "/Applications/Claude 사용량.app", isWritable: yes) == nil)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: "/Users/u/Applications/Tools/Claude 사용량.app", isWritable: yes) == nil)
        #expect(UpdateLogic.skipReason(env: ["USAGE_UPDATE": "0"], bundlePath: app, isWritable: yes) == .envDisabled)
        #expect(UpdateLogic.skipReason(env: ["USAGE_UPDATE": "1"], bundlePath: app, isWritable: yes) == nil)
        #expect(UpdateLogic.skipReason(env: ["USAGE_FIXTURE": "claude-ultra"], bundlePath: app, isWritable: yes) == .fixture)
        #expect(UpdateLogic.skipReason(env: ["USAGE_SNAPSHOT": "/tmp/x"], bundlePath: app, isWritable: yes) == .snapshot)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: "/Users/u/src/.build/release", isWritable: yes) == .notAppBundle)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: "/Users/u/src/dist/Claude 사용량.app", isWritable: yes) == .notInApplications)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: "/Applications.app", isWritable: yes) == .notInApplications)
        #expect(UpdateLogic.skipReason(env: [:],
                                       bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/Applications/Claude 사용량.app",
                                       isWritable: yes) == .translocated)
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: app, isWritable: { _ in false }) == .notWritable)
        // Parent writable but the bundle itself not (it has to move): still not writable.
        #expect(UpdateLogic.skipReason(env: [:], bundlePath: app, isWritable: { !$0.hasSuffix(".app") }) == .notWritable)
        #expect(UpdateLogic.skipReason(env: ["USAGE_UPDATE_BASE": "http://example.com"], bundlePath: app, isWritable: yes) == .badBase)
        #expect(UpdateLogic.skipReason(env: ["USAGE_UPDATE_BASE": "http://127.0.0.1:9"], bundlePath: app, isWritable: yes) == nil)
    }

    @Test func infoGate() {
        let good: [String: Any] = ["CFBundleIdentifier": "com.kindsusu.usagebar.claude", "CFBundleExecutable": "ClaudeUsageBar",
                                   "CFBundleShortVersionString": "1.2.3"]
        func check(_ info: [String: Any], tag: String = "v1.2.3") -> UpdateLogic.InfoMismatch? {
            UpdateLogic.checkInfo(info, bundleID: "com.kindsusu.usagebar.claude", executable: "ClaudeUsageBar", tag: tag)
        }
        #expect(check(good) == nil)
        #expect(check(good, tag: "1.2.3") == nil)
        #expect(check(good, tag: "v1.2.4") == .version)
        var other = good; other["CFBundleIdentifier"] = "com.kindsusu.usagebar.codex"
        #expect(check(other) == .bundleID)
        var exe = good; exe["CFBundleExecutable"] = "CodexUsageBar"
        #expect(check(exe) == .executable)
        var noVersion = good; noVersion["CFBundleShortVersionString"] = nil
        #expect(check(noVersion) == .version)
        #expect(check([:]) == .bundleID)
    }

    @Test func dueEveryTwelveHours() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateLogic.isDue(lastAttempt: nil, now: now))
        #expect(!UpdateLogic.isDue(lastAttempt: now.addingTimeInterval(-3600), now: now))
        #expect(!UpdateLogic.isDue(lastAttempt: now.addingTimeInterval(-(12 * 3600 - 1)), now: now))
        #expect(UpdateLogic.isDue(lastAttempt: now.addingTimeInterval(-12 * 3600), now: now))
        #expect(UpdateLogic.isDue(lastAttempt: now.addingTimeInterval(600), now: now))  // clock went back
    }

    @Test func logLineIsOneLine() {
        let line = UpdateLogic.logLine(date: Date(timeIntervalSince1970: 0), app: "ClaudeUsageBar", message: "failed\ngate-selftest")
        #expect(line == "1970-01-01T00:00:00Z ClaudeUsageBar failed gate-selftest\n")
    }

    @Test func relaunchScriptTakesThePathAsAnArgument() {
        #expect(UpdateLogic.relaunchScript.contains("open \"$0\""))
        #expect(UpdateLogic.relaunchScript.contains("kill -0 \"$1\""))
    }

    @Test func selfTestPasses() {
        #expect(SelfTest.run(kind: .claude) == 0)
        #expect(SelfTest.run(kind: .codex) == 0)
    }
}
