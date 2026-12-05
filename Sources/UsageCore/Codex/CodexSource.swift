import Foundation

/// Reads Codex usage through `codex app-server` JSON-RPC.
public final class CodexSource: UsageSource, @unchecked Sendable {
    public let kind: AppKind = .codex
    public init() {}
    public func fetch() async throws -> UsageSnapshot {
        throw UsageError.needsSetup("구현 중")
    }
}
