import Foundation
import UsageCore

// Update gate (and CI): load the module, run pure checks, exit. No UI, network or Keychain.
if CommandLine.arguments.dropFirst().contains("--selftest") {
    exit(SelfTest.run(kind: .claude))
}

MainActor.assumeIsolated {
    UsageBarApp.run(source: ClaudeSource())
}
