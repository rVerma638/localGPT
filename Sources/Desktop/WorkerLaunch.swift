import Darwin
import Foundation
import Security

/// Hand off one authorized request to the same signed build. The anonymous pipe
/// is the only input channel. The worker owns completion after receiving EOF.
enum WorkerLaunch {
    enum Failure: LocalizedError {
        case size, signature, pipe, launch

        var errorDescription: String? {
            switch self {
            case .size: return "This request is too large for the background worker."
            case .signature: return "Could not verify the background worker. Reopen the current localGPT build."
            case .pipe: return "The background worker could not receive the request."
            case .launch: return "The background worker could not start."
            }
        }
    }

    enum Kind {
        case chat, digest
    }

    static func start(_ payload: Data, kind: Kind = .chat) throws {
        guard !payload.isEmpty, payload.count <= 2 * 1024 * 1024 else { throw Failure.size }
        guard let executable = Bundle.main.executableURL else { throw Failure.launch }
        var ownCode: SecCode?
        var target: SecStaticCode?
        guard SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
              SecStaticCodeCreateWithPath(executable as CFURL, [], &target) == errSecSuccess,
              let target, SecStaticCodeCheckValidity(target, [], nil) == errSecSuccess else {
            throw Failure.signature
        }
        let expected = try runningHash(ownCode)
        guard try hash(target) == expected else { throw Failure.signature }

        let input = Pipe()
        let writer = input.fileHandleForWriting
        defer { try? writer.close() }
        let fd = writer.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.pipe }

        let process = Process()
        process.executableURL = executable
        process.arguments = [kind == .chat ? "--localgpt-worker" : "--localgpt-digest"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.launch }

        // Check the running guest as well as the file before releasing any bytes.
        var guest: SecCode?
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: process.processIdentifier)]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &guest) == errSecSuccess,
              let guest, try runningHash(guest) == expected, process.isRunning else {
            throw Failure.signature
        }
        try write(payload, to: fd)
    }

    private static func runningHash(_ code: SecCode) throws -> Data {
        var reference: SecStaticCode?
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &reference) == errSecSuccess,
              let reference else { throw Failure.signature }
        return try hash(reference)
    }

    private static func hash(_ code: SecStaticCode) throws -> Data {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let digest = (info as NSDictionary?)?[kSecCodeInfoUnique] as? Data,
              !digest.isEmpty else { throw Failure.signature }
        return digest
    }

    private static func write(_ data: Data, to fd: Int32) throws {
        let deadline = ContinuousClock.now + .seconds(3)
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { throw Failure.size }
            var sent = 0
            while sent < bytes.count {
                guard ContinuousClock.now < deadline else { throw Failure.pipe }
                let n = Darwin.write(fd, start.advanced(by: sent), bytes.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && errno == EAGAIN {
                    var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let result = poll(&event, 1, 50)
                    if result < 0 && errno != EINTR { throw Failure.pipe }
                    if event.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { throw Failure.pipe }
                } else {
                    throw Failure.pipe
                }
            }
        }
    }
}
