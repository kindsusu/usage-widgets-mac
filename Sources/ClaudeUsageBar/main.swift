import UsageCore

MainActor.assumeIsolated {
    UsageBarApp.run(source: ClaudeSource())
}
