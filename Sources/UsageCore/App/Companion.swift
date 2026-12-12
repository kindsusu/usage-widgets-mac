import Foundation

/// "앱 켤 때만 표시": the widget shows only while its companion app runs.
/// The widget itself still starts at login (macOS cannot launch one app when another launches);
/// while the companion is not running it hides everywhere and stops polling.
enum Companion {
    /// Bundle ids of the app each widget belongs to. On this Mac Codex ships as `ChatGPT.app`
    /// with the id `com.openai.codex` (checked 2026-12-07).
    static func bundleIDs(for kind: AppKind) -> Set<String> {
        switch kind {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return ["com.openai.codex"]
        // Antigravity (and the separate Antigravity IDE build). Not installed on this Mac;
        // ids from public app catalogs, 2026-12-11.
        case .agy: return ["com.google.antigravity", "com.google.antigravity-ide"]
        }
    }

    static func isRunning(_ ids: Set<String>, runningBundleIDs: [String?]) -> Bool {
        runningBundleIDs.contains { $0.map(ids.contains) ?? false }
    }

    /// Whether the widget is hidden. `forcedShown` = the user reopened the widget app by hand
    /// (Finder, Spotlight) while its companion was closed.
    static func hidden(enabled: Bool, companionRunning: Bool, forcedShown: Bool) -> Bool {
        enabled && !companionRunning && !forcedShown
    }
}
