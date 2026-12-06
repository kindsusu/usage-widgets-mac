import Foundation
import Testing
@testable import UsageCore

@Suite struct CompanionTests {
    @Test func matchesOnlyItsOwnApp() {
        let running: [String?] = ["com.apple.finder", nil, "com.openai.codex"]
        #expect(Companion.isRunning(Companion.bundleIDs(for: .codex), runningBundleIDs: running))
        #expect(!Companion.isRunning(Companion.bundleIDs(for: .claude), runningBundleIDs: running))
        #expect(Companion.isRunning(Companion.bundleIDs(for: .claude), runningBundleIDs: ["com.anthropic.claudefordesktop"]))
        #expect(!Companion.isRunning(Companion.bundleIDs(for: .claude), runningBundleIDs: []))
    }

    @Test func hiddenOnlyWhenEnabledAndAppClosed() {
        #expect(Companion.hidden(enabled: true, companionRunning: false, forcedShown: false))
        #expect(!Companion.hidden(enabled: true, companionRunning: true, forcedShown: false))
        #expect(!Companion.hidden(enabled: true, companionRunning: false, forcedShown: true))
        #expect(!Companion.hidden(enabled: false, companionRunning: false, forcedShown: false))
    }

    @Test func resumeNeverPollsFasterThanTheInterval() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RefreshPolicy.resumeWait(lastAttempt: nil, now: now) == 0)
        #expect(RefreshPolicy.resumeWait(lastAttempt: now.addingTimeInterval(-60), now: now) == 120)
        #expect(RefreshPolicy.resumeWait(lastAttempt: now.addingTimeInterval(-180), now: now) == 0)
        #expect(RefreshPolicy.resumeWait(lastAttempt: now.addingTimeInterval(-600), now: now) == 0)
    }

    @MainActor @Test func pausedControllerDoesNotFetch() async throws {
        let fixture = FixtureSource(kind: .claude, spec: "claude-ultra")
        let controller = UsageController(source: fixture)
        controller.setPaused(true)
        controller.refresh()
        controller.refresh(manual: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(controller.state.snapshot == nil)
        controller.setPaused(false)
        try await Task.sleep(nanoseconds: 700_000_000)  // fixture fetch takes 0.3 s
        #expect(controller.state.snapshot != nil)
    }
}
