import ChatCore
import Foundation
import HomeServer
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
    private static let agent = SMAppService.agent(plistName: "com.localgpt.home.server.plist")

    static var needsApproval: Bool { agent.status == .requiresApproval }

    static func turnOn() throws {
        guard agent.status != .enabled else { return }
        do { try agent.register() } catch where agent.status == .requiresApproval {
            // The window explains how to allow it.
        }
    }

    static func turnOff() async throws {
        guard agent.status == .enabled || agent.status == .requiresApproval else { return }
        try await agent.unregister()
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// The service itself. It never makes a key, because it has no window to explain a missing one.
    static func run() -> Never {
        let server: HomeServer
        do {
            server = try HomeServer(folder: try HomeFiles.folder(), key: try HomeFiles.key(mayCreate: false), build: HomeFiles.build)
        } catch {
            fail(error)
        }
        let serving = Task.detached {
            do {
                try await server.run {}
                exit(0)
            } catch is CancellationError {
                exit(0)
            } catch {
                fail(error)
            }
        }
        // macOS asks the service to stop when the owner turns it off, logs out or restarts the Mac.
        signal(SIGTERM, SIG_IGN)
        let stopping = DispatchSource.makeSignalSource(signal: SIGTERM)
        stopping.setEventHandler {
            Task.detached {
                await server.endReplies()
                serving.cancel()
            }
        }
        stopping.resume()
        withExtendedLifetime(stopping) { dispatchMain() }
    }

    /// Only the kind of problem is logged, never private content.
    private static func fail(_ error: Error) -> Never {
        FileHandle.standardError.write(Data("localGPT Home could not start: \(type(of: error))\n".utf8))
        exit(1)
    }

    /// Turns the service on or off without a window, for checks on a test Mac.
    static func command(_ word: String?) -> Never {
        Task.detached {
            do {
                switch word {
                case "on":
                    _ = try HomeFiles.key(mayCreate: true)
                    try turnOn()
                case "off": try await turnOff()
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
