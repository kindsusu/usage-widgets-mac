import Foundation
import UsageCore

// Update gate (and CI): load the module, run pure checks, exit. No UI, network or agy process.
if CommandLine.arguments.dropFirst().contains("--selftest") {
    exit(SelfTest.run(kind: .agy))
}

MainActor.assumeIsolated {
    UsageBarApp.run(source: AgySource())
}
