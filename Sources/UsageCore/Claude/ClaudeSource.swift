import Foundation

/// Reads Claude usage with the Claude Code OAuth token from the macOS Keychain. Read-only.
public final class ClaudeSource: UsageSource, @unchecked Sendable {
    public let kind: AppKind = .claude
    public init() {}
    public func fetch() async throws -> UsageSnapshot {
        throw UsageError.needsSetup("구현 중")
    }
}
