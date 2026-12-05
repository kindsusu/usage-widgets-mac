import Foundation

/// Why the Keychain item could not be read. Carries no item content.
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
    /// Returns the item's secret bytes (JSON). Callers must not log, persist or echo them.
    func readCredentials() throws -> Data
}

/// Read-only access through `/usr/bin/security find-generic-password -w`.
/// Never writes the Keychain. Output stays in memory and is handed straight to the caller.
struct SecurityCLICredentialReader: ClaudeCredentialReading {
    var service = "Claude Code-credentials"
    var timeout: TimeInterval = 10

    func readCredentials() throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-w"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { throw ClaudeKeychainError.failed(-1) }

        // Drain stdout concurrently so a full pipe can never block the child.
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = drained.wait(timeout: .now() + 1)
            box.data.resetBytes(in: 0..<box.data.count)
            throw ClaudeKeychainError.timedOut
        }
        drained.wait()

        let status = process.terminationStatus
        guard status == 0 else {
            box.data.resetBytes(in: 0..<box.data.count)
            throw Self.error(forExitStatus: status)
        }
        return box.data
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
}
