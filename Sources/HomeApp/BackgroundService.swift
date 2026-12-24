import ChatCore
import Foundation
import HomeServer
import os
import ServiceManagement

enum ServiceProblem: LocalizedError {
    case approval, silent

    var errorDescription: String? {
        switch self {
        case .approval: return "macOS needs your permission. In System Settings, open Login Items and allow localGPT Home in the background."
        case .silent: return "The background service isn’t answering. Try again, or turn off the background option to run Home in this app."
        }
    }
}

/// Runs the home server as a login agent of this Mac user. macOS starts it at login and again if it fails.
enum BackgroundService {
    static let argument = "--serve"
    private static let log = Logger(subsystem: "com.localgpt.home", category: "service")
    private static let agent = SMAppService.agent(plistName: "com.localgpt.home.server.plist")

    static var isOn: Bool { agent.status == .enabled }
    static var needsApproval: Bool { agent.status == .requiresApproval }

    static func turnOn() throws {
        guard agent.status != .enabled else { return }
        do { try agent.register() } catch where agent.status == .requiresApproval {
            // The window explains how to allow it.
        }
    }

    /// Turns the service on and waits until it answers.
    /// macOS sometimes accepts the service but refuses to launch it (`launchctl print` says "spawn failed", code 78),
    /// for example after the app was replaced. It stays that way until the service is registered again.
    static func start(key: Data) async throws {
        var repairs = 0
        while true {
            try turnOn()
            guard !needsApproval else { throw ServiceProblem.approval }
            var absent = 0
            for _ in 0..<60 {
                if await HomePresence.find(key: key)?.build == HomeFiles.build { return }
                try await Task.sleep(for: .milliseconds(500))
                // One that is running may be waiting for the Keychain or opening its data, so it is left alone.
                absent = isRunning ? 0 : absent + 1
                if absent == 12, repairs < 2 { break }
            }
            guard absent >= 12, repairs < 2 else { throw ServiceProblem.silent }
            repairs += 1
            log.error("Registered but not started. Registering it again.")
            try await turnOff()
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// Whether macOS has started the service: another process of this same program.
    private static var isRunning: Bool {
        func path(_ process: pid_t) -> String? {
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
        var processes = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 100)
        _ = proc_listallpids(&processes, Int32(processes.count * MemoryLayout<pid_t>.stride))
        let program = path(getpid())
        return processes.contains { $0 > 0 && $0 != getpid() && path($0) == program }
    }

    static func turnOff() async throws {
        guard agent.status == .enabled || agent.status == .requiresApproval else { return }
        try await agent.unregister()
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// The service itself. It never makes a key, because it has no window to explain a missing one.
    static func run() -> Never {
        let serving = Task.detached {
            do {
                let server = try await HomeServer.open(folder: try HomeFiles.folder(), key: try HomeFiles.key(mayCreate: false),
                                                       build: HomeFiles.build)
                try await server.run {}
                exit(0)
            } catch is CancellationError {
                exit(0)
            } catch {
                // Only the kind of problem goes to the Mac's log, never private content.
                let kind = "\(type(of: error)) \((error as NSError).code)"
                log.error("Could not start: \(kind, privacy: .public)")
                // macOS starts it again only after a failure that trying again could fix. The app explains the others.
                exit(canPass(error) ? 1 : 0)
            }
        }
        // macOS asks the service to stop when the owner turns it off, logs out or restarts the Mac.
        // Ending the task also saves the replies in progress.
        signal(SIGTERM, SIG_IGN)
        let stopping = DispatchSource.makeSignalSource(signal: SIGTERM)
        stopping.setEventHandler { serving.cancel() }
        stopping.resume()
        withExtendedLifetime(stopping) { dispatchMain() }
    }

    /// A missing or refused key, or data this build can't read, stays that way until someone acts.
    private static func canPass(_ error: Error) -> Bool {
        if error is VaultError { return false }
        switch error as? LibraryError {
        case .newer, .unreadable, .cipher: return false
        default: return true
        }
    }

    /// Turns the service on or off, or looks for it, without a window, for checks on a test Mac.
    static func command(_ word: String?) -> Never {
        Task.detached {
            do {
                switch word {
                case "on":
                    try await start(key: try HomeFiles.key(mayCreate: true))
                case "off": try await turnOff()
                case "check":
                    // Finds it the way the app does: at the real address, with this home's key.
                    guard await HomePresence.find(key: try HomeFiles.key(mayCreate: false))?.build == HomeFiles.build else {
                        throw ServiceProblem.silent
                    }
                default: break
                }
                print(["not registered", "enabled", "requires approval", "not found"][min(agent.status.rawValue, 3)])
                exit(0)
            } catch {
                print("failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
