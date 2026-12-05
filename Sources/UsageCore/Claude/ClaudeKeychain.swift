import Foundation

/// Why the Keychain item could not be read or written. Carries no item content.
enum ClaudeKeychainError: Error, Equatable {
    /// `security` exit 44: no such item.
    case notFound
    /// The user denied or cancelled the access prompt.
    case accessDenied
    case timedOut
    case failed(Int32)
}

/// Reads the raw Keychain item. Injectable so tests never touch the Keychain.
protocol ClaudeCredentialReading: Sendable {
    /// Returns the item's secret bytes (JSON). Callers must not log, persist or echo them,
    /// and should zero the buffer when done.
    func readCredentials() throws -> Data
}

/// Read and write access to the `Claude Code-credentials` item. Injectable so tests never touch the Keychain.
protocol ClaudeCredentialStore: ClaudeCredentialReading {
    /// The item's `acct` attribute (no secret is read), nil when it cannot be determined.
    func readAccount() -> String?
    /// Replaces the item's secret with `json` (the full item JSON). Callers zero `json` afterwards.
    func writeCredentials(_ json: Data, account: String) throws
}

/// Access through `/usr/bin/security`, exactly as the Claude Code CLI does it. The item's ACL trusts
/// `/usr/bin/security`, so going through it keeps the ACL as the CLI expects and never prompts.
/// Never uses SecItem APIs. Secrets stay in memory and buffers this type owns are zeroed.
struct SecurityCLICredentialReader: ClaudeCredentialStore {
    var service = "Claude Code-credentials"
    var timeout: TimeInterval = 10

    func readCredentials() throws -> Data {
        var result = try Self.runSecurity(["find-generic-password", "-s", service, "-w"], stdin: nil, timeout: timeout)
        guard result.status == 0 else {
            result.stdout.resetBytes(in: 0..<result.stdout.count)
            throw Self.error(forExitStatus: result.status)
        }
        return result.stdout
    }

    /// `security find-generic-password -s <service>` without `-w` prints only attributes, never the secret.
    func readAccount() -> String? {
        guard let (status, out) = try? Self.runSecurity(["find-generic-password", "-s", service], stdin: nil, timeout: timeout),
              status == 0 else { return nil }
        return Self.account(fromAttributes: String(decoding: out, as: UTF8.self))
    }

    func writeCredentials(_ json: Data, account: String) throws {
        let status: Int32
        switch SecurityWriteCommand.make(account: account, service: service, json: json) {
        case .stdin(var line):
            defer { line.resetBytes(in: 0..<line.count) }
            status = try Self.runSecurity(["-i"], stdin: line, timeout: timeout).status
        case .argv(let args):
            status = try Self.runSecurity(args, stdin: nil, timeout: timeout).status
        }
        guard status == 0 else { throw Self.error(forExitStatus: status) }
    }

    /// `security` exits with the low byte of the OSStatus: 44 = errSecItemNotFound (-25300);
    /// 128 = errSecUserCanceled (-128), 51 = errSecAuthFailed (-25293),
    /// 36 = errSecInteractionNotAllowed (-25308) all mean access was not granted.
    static func error(forExitStatus status: Int32) -> ClaudeKeychainError {
        switch status {
        case 44: return .notFound
        case 128, 51, 36: return .accessDenied
        default: return .failed(status)
        }
    }

    /// Parses `"acct"<blob>="susu"` (or the `0x…` hex form `security` uses for non-ASCII values).
    static func account(fromAttributes text: String) -> String? {
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\"acct\"<blob>=") else { continue }
            let value = line.dropFirst("\"acct\"<blob>=".count)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                let inner = String(value.dropFirst().dropLast())
                return inner.isEmpty ? nil : inner
            }
            if value.hasPrefix("0x") {
                let hexPart = value.dropFirst(2).prefix { $0.isHexDigit }
                var bytes: [UInt8] = []
                var it = hexPart.makeIterator()
                while let hi = it.next(), let lo = it.next(), let b = UInt8(String([hi, lo]), radix: 16) { bytes.append(b) }
                let s = String(decoding: bytes, as: UTF8.self)
                return s.isEmpty ? nil : s
            }
            return nil
        }
        return nil
    }

    /// Runs `/usr/bin/security` with optional stdin, draining stdout concurrently. stderr is discarded
    /// (it can echo command lines). On timeout the child is terminated and the output zeroed.
    static func runSecurity(_ args: [String], stdin: Data?, timeout: TimeInterval) throws -> (status: Int32, stdout: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        process.standardInput = inPipe ?? FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        if inPipe != nil { signal(SIGPIPE, SIG_IGN) }
        do { try process.run() } catch { throw ClaudeKeychainError.failed(-1) }

        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }

        if let inPipe, let stdin {
            // The line is at most a few KB, well under the pipe buffer, so this cannot block on a live child.
            try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
            try? inPipe.fileHandleForWriting.close()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = drained.wait(timeout: .now() + 1)
            box.data.resetBytes(in: 0..<box.data.count)
            throw ClaudeKeychainError.timedOut
        }
        drained.wait()
        return (process.terminationStatus, box.data)
    }
}

/// How to hand the new item to `security`, mirroring Claude Code CLI 2.1.x:
/// `security -i` with one stdin line when it fits the 4032-character line limit, argv otherwise.
enum SecurityWriteCommand: Equatable {
    /// The full line, newline included, for `security -i`. Holds the secret: zero after use.
    case stdin(Data)
    /// Arguments for `security` (the hex is briefly visible to `ps`, as with the CLI's own fallback).
    case argv([String])

    static let interactiveLineLimit = 4032

    static func make(account: String, service: String, json: Data) -> SecurityWriteCommand {
        var hex = hexBytes(ofCredentialJSON: json)
        defer { hex.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        let prefix = "add-generic-password -U -a \"\(account)\" -s \"\(service)\" -X \""
        let suffix = "\"\n"
        // The CLI compares the JavaScript string length (UTF-16 units) of the whole line, newline included.
        let length = prefix.utf16.count + hex.count + suffix.utf16.count
        if length <= interactiveLineLimit {
            var line = Data(prefix.utf8)
            line.append(contentsOf: hex)
            line.append(contentsOf: Array(suffix.utf8))
            return .stdin(line)
        }
        return .argv(["add-generic-password", "-U", "-a", account, "-s", service, "-X", String(decoding: hex, as: UTF8.self)])
    }

    /// Lowercase hex of the JSON after escaping every UTF-16 unit outside 0x20…0x7e as `\uXXXX`
    /// (the CLI does this so the stored bytes are plain ASCII). For ASCII JSON this is the hex of its UTF-8.
    static func hexBytes(ofCredentialJSON json: Data) -> [UInt8] {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(json.count * 2)
        func put(_ b: UInt8) { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 0x0f)]) }
        if !json.contains(where: { $0 < 0x20 || $0 > 0x7e }) {
            for b in json { put(b) }
            return out
        }
        let text = String(decoding: json, as: UTF8.self)
        for unit in text.utf16 {
            if unit >= 0x20 && unit <= 0x7e {
                put(UInt8(unit))
            } else {
                for b in String(format: "\\u%04x", unit).utf8 { put(b) }
            }
        }
        return out
    }
}
