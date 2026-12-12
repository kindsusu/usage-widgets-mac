import Foundation

/// `--selftest`: the gate the updater (and CI) runs on a new build before it may replace the installed app.
/// Proves the executable loads with all its libraries and the pure code paths work. It must stay side-effect
/// free: no NSApplication/UI, no network, no Keychain, no `/usr/bin/security`, no files written.
public enum SelfTest {
    /// Returns the process exit code: 0 = pass.
    public static func run(kind: AppKind) -> Int32 {
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) { if !ok { failures.append(name) } }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Presentation from canned data (both widths).
        let fixture = FixtureSource(kind: kind, spec: "", now: now)
        let state = UsageState(kind: kind, snapshot: fixture.snapshot, status: .ok)
        check(!StatusItemContent.make(state, narrow: false, now: now).rows.isEmpty, "status-item")
        check(!StatusItemContent.make(state, narrow: true, now: now).rows.isEmpty, "status-item-narrow")
        check(!PopoverContent.make(state, now: now).meters.isEmpty, "popover")

        // Parsers on sample payloads.
        let claude = #"{"five_hour":{"utilization":36,"resets_at":"2027-01-15T08:00:00Z"},"seven_day":{"utilization":51,"resets_at":"2027-01-20T08:00:00Z"}}"#
        check((try? ClaudeParsing.usage(from: Data(claude.utf8)))?.windows.count == 2, "claude-parse")
        let codex = #"{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":1},"secondary":{"usedPercent":25,"windowDurationMins":10080,"resetsAt":2},"planType":"plus"}}"#
        if let obj = try? JSONSerialization.jsonObject(with: Data(codex.utf8)) as? [String: Any] {
            check((try? CodexParser.parse(result: obj, now: now))?.windows.count == 2, "codex-parse")
        } else {
            check(false, "codex-json")
        }

        let agy = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.463,"reset_time":"2027-01-15T08:00:00Z"},{"window":"5h","remaining_fraction":1}]}]}}}"#
        let agySnap = try? AgyParser.parse(stdout: "progress\n" + agy, stderr: "", exitCode: 0, now: now)
        check(agySnap?.windows.map(\.id) == ["weekly", "5h"] && agySnap?.windows.first?.remainingPercent == 46, "agy-parse")

        // Updater logic.
        check(UpdateLogic.decide(currentVersion: "1.0.0", latestTag: "v1.0.1") == .update(tag: "v1.0.1", version: ReleaseVersion("1.0.1")!), "update-decide")
        check(UpdateLogic.tag(fromLocation: "/kindsusu/usage-widgets-mac/releases/tag/v2.0.0") == "v2.0.0", "update-tag")
        check(UpdateLogic.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256")

        // A bundled build must carry a usable version (stamped from VERSION by assemble-app.sh).
        if Bundle.main.bundleURL.pathExtension == "app" {
            check(AutoUpdater.currentVersion.flatMap(ReleaseVersion.init) != nil, "bundle-version")
        }

        if failures.isEmpty {
            print("selftest ok \(kind.rawValue) \(AutoUpdater.currentVersion ?? "-")")
            return 0
        }
        print("selftest failed: \(failures.joined(separator: ", "))")
        return 1
    }
}
