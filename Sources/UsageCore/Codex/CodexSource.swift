import Foundation

/// Reads Codex usage through `codex app-server` JSON-RPC.
public final class CodexSource: UsageSource, @unchecked Sendable {
    public let kind: AppKind = .codex

    /// Locates the codex binary; nil when not installed.
    typealias Locator = @Sendable () -> URL?
    /// Runs the protocol against a binary and returns the `result` object of `account/rateLimits/read`.
    typealias Runner = @Sendable (URL) async throws -> [String: Any]

    private let locate: Locator
    private let run: Runner

    public init() {
        self.locate = { CodexSource.findBinary() }
        self.run = { try await CodexSource.runAppServer($0) }
    }

    init(locate: @escaping Locator, run: @escaping Runner) {
        self.locate = locate; self.run = run
    }

    public func fetch() async throws -> UsageSnapshot {
        guard let bin = locate() else {
            throw UsageError.needsSetup("Codex를 찾을 수 없습니다. ChatGPT 앱 또는 Codex CLI를 설치하세요.")
        }
        let result: [String: Any]
        do {
            result = try await run(bin)
        } catch let e as CodexRPCError {
            throw CodexParser.classify(e.message)
        }
        return try CodexParser.parse(result: result)
    }

    // MARK: binary search

    static func candidatePaths(pathEnv: String?, home: String) -> [String] {
        var out: [String] = (pathEnv ?? "").split(separator: ":").map { "\($0)/codex" }
        out += [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
        ]
        return out
    }

    static func findBinary() -> URL? {
        let fm = FileManager.default
        for p in candidatePaths(pathEnv: ProcessInfo.processInfo.environment["PATH"], home: NSHomeDirectory())
        where fm.isExecutableFile(atPath: p) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    // MARK: process

    static let timeout: TimeInterval = 15

    static func runAppServer(_ bin: URL) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                do { cont.resume(returning: try runBlocking(bin)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private static func runBlocking(_ bin: URL) throws -> [String: Any] {
        signal(SIGPIPE, SIG_IGN)
        let p = Process()
        p.executableURL = bin
        p.arguments = ["app-server"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UsageError.failed("Codex를 실행할 수 없습니다.") }

        let timedOut = Flag()
        let timer = DispatchWorkItem { timedOut.set(); if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer {
            timer.cancel()
            try? inPipe.fileHandleForWriting.close()
            if p.isRunning { p.terminate() }
            // Escalate if it ignores SIGTERM.
            if p.isRunning {
                usleep(300_000)
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }

        let writer = inPipe.fileHandleForWriting
        func send(_ obj: [String: Any]) {
            guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
            d.append(0x0A)
            try? writer.write(contentsOf: d)
        }
        var buffer = Data()
        let reader = outPipe.fileHandleForReading
        func wait(id: Int) throws -> [String: Any] {
            while true {
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                          o["method"] == nil, (o["id"] as? NSNumber)?.intValue == id else { continue }
                    if let err = o["error"] as? [String: Any] {
                        throw CodexRPCError(message: (err["message"] as? String) ?? "알 수 없는 오류")
                    }
                    if let r = o["result"] as? [String: Any] { return r }
                    throw UsageError.failed("Codex 응답 형식을 해석할 수 없습니다.")
                }
                let chunk = reader.availableData
                if chunk.isEmpty {
                    throw UsageError.failed(timedOut.value ? "Codex 응답 시간이 초과되었습니다." : "Codex가 응답 없이 종료되었습니다.")
                }
                buffer.append(chunk)
            }
        }

        send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "usage-widgets-mac", "title": "Usage Widgets", "version": "1.0"],
            "capabilities": ["experimentalApi": true],
        ] as [String: Any]])
        _ = try wait(id: 1)
        send(["method": "initialized"])
        send(["id": 2, "method": "account/rateLimits/read", "params": NSNull()])
        return try wait(id: 2)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.lock(); v = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    }
}
