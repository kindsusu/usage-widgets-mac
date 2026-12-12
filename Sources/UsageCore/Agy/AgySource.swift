import Foundation

/// Reads Antigravity CLI quota by running `agy usage --json`. The CLI does its own sign-in and network call;
/// this source never reads or stores any token.
public final class AgySource: UsageSource, @unchecked Sendable {
    public let kind: AppKind = .agy

    typealias Locator = @Sendable () -> URL?
    /// Runs the binary and returns (stdout, stderr, exit code).
    typealias Runner = @Sendable (URL) async throws -> (String, String, Int32)

    private let locate: Locator
    private let run: Runner

    public init() {
        self.locate = { AgySource.findBinary() }
        self.run = { try await AgySource.runUsage($0) }
    }

    init(locate: @escaping Locator, run: @escaping Runner) {
        self.locate = locate; self.run = run
    }

    static let notFound = "agy를 찾을 수 없습니다. Antigravity CLI를 설치한 뒤 터미널에서 agy를 실행해 로그인하세요."

    public func fetch() async throws -> UsageSnapshot {
        guard let bin = locate() else { throw UsageError.needsSetup(Self.notFound) }
        let (out, err, code) = try await run(bin)
        return try AgyParser.parse(stdout: out, stderr: err, exitCode: code)
    }

    /// Looking for the binary is silent, so keep checking at the normal interval.
    public func setupRetryDelay(for message: String) -> TimeInterval? { RefreshPolicy.interval }

    // MARK: binary search

    /// Apps started from Finder get a minimal PATH, so the usual install folders are listed too.
    static func candidatePaths(pathEnv: String?, home: String) -> [String] {
        var out: [String] = (pathEnv ?? "").split(separator: ":").map { "\($0)/agy" }
        out += [
            "\(home)/.local/bin/agy",
            "\(home)/.gemini/antigravity-cli/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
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

    /// `agy usage` took ~5 s on this Mac; the Windows widget allows 60 s.
    static let timeout: TimeInterval = 60

    static func runUsage(_ bin: URL) async throws -> (String, String, Int32) {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                do { cont.resume(returning: try runBlocking(bin)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private static func runBlocking(_ bin: URL) throws -> (String, String, Int32) {
        let p = Process()
        p.executableURL = bin
        p.arguments = ["usage", "--json"]
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do { try p.run() } catch { throw UsageError.failed("agy를 실행할 수 없습니다.") }

        let timedOut = Flag()
        let timer = DispatchWorkItem {
            timedOut.set()
            if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }

        // Drain stderr on its own thread so a full pipe can never block the CLI.
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        group.wait()
        if timedOut.value { throw UsageError.failed("agy 응답 시간이 초과되었습니다.") }
        return (String(decoding: out, as: UTF8.self), String(decoding: errBox.data, as: UTF8.self), p.terminationStatus)
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.lock(); v = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    }
}
