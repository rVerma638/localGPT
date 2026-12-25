import ChatCore
import Foundation
import HomeServer
import os
import ServiceManagement

enum ServiceProblem: LocalizedError {
    case approval, silent, stuck

    var errorDescription: String? {
        switch self {
        case .approval: return "macOS needs your permission. In System Settings, open Login Items and allow localGPT Home in the background."
        case .stuck: return "The background service didn’t stop. Try again in a moment."
        case .silent: return "The background service isn’t answering. Try again, or turn off the background option to run Home in this app."
        }
    }
}

/// Runs the home server as a login agent of this Mac user. macOS starts it at login and again if it fails.
///
/// The agent is a file that names this program by its full path. `SMAppService` would keep it inside the app, but on
/// some Macs it registers the agent without the app's location, can't launch it, and nothing short of this repairs that.
enum BackgroundService {
    static let argument = "--serve"
    private static let label = "com.localgpt.home.server"
    private static let log = Logger(subsystem: "com.localgpt.home", category: "service")
    private static let domain = "gui/\(getuid())"
    private static let file = URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")

    static var isOn: Bool { launchctl("print", "\(domain)/\(label)") }
    /// The owner can refuse any agent in System Settings.
    static var needsApproval: Bool { SMAppService.statusForLegacyPlist(at: file) == .requiresApproval }

    /// Turns the service on and waits until it answers. One from an earlier build or place is replaced.
    static func start(key: Data) async throws {
        if await HomePresence.find(key: key)?.build == HomeFiles.build, isOn { return }
        try await turnOff()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try agent().write(to: file, options: .atomic)
        let accepted = launchctl("bootstrap", domain, file.path)
        guard !needsApproval else { throw ServiceProblem.approval }
        guard accepted else { throw ServiceProblem.silent }
        for _ in 0..<60 {
            if await HomePresence.find(key: key)?.build == HomeFiles.build { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ServiceProblem.silent
    }

    /// Returns once the service has saved its replies and ended.
    static func turnOff() async throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        guard isOn else { return }
        _ = launchctl("bootout", "\(domain)/\(label)")
        for _ in 0..<100 where isOn { try await Task.sleep(for: .milliseconds(250)) }
        guard !isOn else { throw ServiceProblem.stuck }
    }

    private static func agent() throws -> Data {
        guard let program = Bundle.main.executablePath else { throw ServiceProblem.silent }
        return try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [program, argument],
            "AssociatedBundleIdentifiers": "com.localgpt.home",
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "ExitTimeOut": 20,
            "ProcessType": "Interactive"
        ] as [String: Any], format: .xml, options: 0)
    }

    private static func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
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
                print(needsApproval ? "requires approval" : isOn ? "enabled" : "not registered")
                exit(0)
            } catch {
                print("failed: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
