import AppKit
import ChatCore
import HomeServer
import Security
import SwiftUI

/// The same signed program is the app and, when macOS starts it with an argument, the background service.
@main
enum Main {
    @MainActor static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case BackgroundService.argument: BackgroundService.run()
        case "--background": BackgroundService.command(CommandLine.arguments.dropFirst(2).first)
        case "--rehearse": rehearse(CommandLine.arguments.dropFirst(2).first)
        default: HomeApp.main()
        }
    }

    /// Tries an upgrade on a copy of the data folder, for scripts/install-home.sh. The copy is only read.
    private static func rehearse(_ folder: String?) -> Never {
        do {
            guard let folder else { throw VaultError.disk }
            let found = try UpgradeRehearsal.run(on: URL(fileURLWithPath: folder, isDirectory: true), key: try HomeFiles.key(mayCreate: false))
            print("The upgrade works on a copy of your data. People: \(found.people), chats: \(found.chats), messages: \(found.messages), files and facts: \(found.files).")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("The upgrade didn’t work on a copy of your data: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}

struct HomeApp: App {
    @NSApplicationDelegateAdaptor(HomeDelegate.self) private var delegate
    @StateObject private var home = HomeControl.shared

    var body: some Scene {
        Window(HomeFiles.edition.name, id: "home") {
            HomeWindow(home: home)
                .frame(width: 440)
                .tint(.indigo)
        }
        .windowResizability(.contentSize)
    }
}

/// Keeps the server on when its window closes, and saves unfinished replies before the app quits.
@MainActor
final class HomeDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await HomeControl.shared.endReplies()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The home server's data folder and key, shared by the app and its background service.
enum HomeFiles {
    static let edition = HomeEdition(bundle: Bundle.main.bundleIdentifier, version: Bundle.main.object(forInfoDictionaryKey: "HomeVersion") as? String)

    static func folder() throws -> URL {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw VaultError.disk
        }
        return base.appendingPathComponent(edition.name, isDirectory: true)
    }

    /// The key that unlocks everything the server stores. A new one is never made while data exists.
    static func key(mayCreate: Bool) throws -> Data {
        let keychain = LoginKeychain(service: edition.keychainService)
        if let key = try keychain.read("main") {
            guard key.count == 32 else { throw VaultError.invalidSecret }
            return key
        }
        guard mayCreate, !HomeServer.hasData(in: try folder()) else { throw VaultError.missingKey }
        let key = HomeServer.newKey()
        try keychain.add(key, for: "main")
        return key
    }

    /// The way to localGPT.app's data of this Mac account. Nothing is read, and macOS isn't asked for the key, before the
    /// owner wants to look at it in the browser.
    static func desktop() -> DesktopAccess? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return DesktopAccess(folder: base.appendingPathComponent("localGPT", isDirectory: true)) {
            do { return try LoginKeychain().read("history") } catch VaultError.keychain(errSecUserCanceled), VaultError.keychain(errSecAuthFailed) {
                throw DesktopAccess.Refusal.refused
            } catch { throw DesktopAccess.Refusal.unavailable }
        }
    }

    /// Changes with every build, so a service left over from an earlier one can be noticed and restarted.
    static let build: String = {
        let changed = Bundle.main.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]) }
        return String(Int(changed?.contentModificationDate?.timeIntervalSince1970 ?? 0))
    }()
}

/// Turns the home server on and off. It runs inside this app, or as a background service that outlives the app.
@MainActor
final class HomeControl: ObservableObject {
    enum Status: Equatable {
        case off, starting, on, failed(String)
    }

    static let shared = HomeControl()
    private static let choice = "runsInBackground"

    @Published private(set) var status = Status.off
    /// Whether the server runs as a background service. Kept while Home is off, so turning it on again does the same.
    @Published private(set) var background = UserDefaults.standard.bool(forKey: choice)
    @Published private(set) var needsApproval = false
    private var server: HomeServer?
    private var task: Task<Void, Never>?
    private var turn = 0

    private init() { start() }

    func start() { change { try await self.serve() } }

    func stop() {
        change {
            if self.background { try await BackgroundService.turnOff() }
        }
    }

    /// Moves the server between this app and the background service. Replies in progress are stopped and saved.
    func setBackground(_ on: Bool) {
        guard on != background else { return }
        background = on
        UserDefaults.standard.set(on, forKey: Self.choice)
        change {
            try await self.serve()
        }
    }

    /// Ends what is running, then does the next thing. A later change replaces an earlier one.
    private func change(_ action: @escaping @MainActor () async throws -> Void) {
        let earlier = task
        earlier?.cancel()
        turn += 1
        let mine = turn
        status = .starting
        needsApproval = false
        task = Task {
            await earlier?.value
            guard mine == turn else { return }
            var ending = Status.off
            do {
                try await action()
                // The background service goes on after this task has done its part.
                if status == .on, server == nil { ending = .on }
            } catch is CancellationError {
            } catch {
                ending = .failed(Self.explain(error))
            }
            server = nil
            if mine == turn { status = ending }
        }
    }

    private func serve() async throws {
        // The Keychain can wait for the owner's approval, so it is read away from the window.
        let key = try await Task.detached { try HomeFiles.key(mayCreate: true) }.value
        try Task.checkCancellation()
        if background { try await useService(key) } else { try await serveHere(key) }
    }

    private func serveHere(_ key: Data) async throws {
        // Also after a failed attempt to turn the service off, or it would keep the data to itself.
        try await BackgroundService.turnOff()
        let server = try await HomeServer.open(folder: try HomeFiles.folder(), key: key, build: HomeFiles.build,
                                               port: HomeFiles.edition.port, desktop: HomeFiles.desktop(), edition: HomeFiles.edition, secrets: ConnectionKeychain())
        self.server = server
        try await server.run { await self.ready() }
    }

    private func ready() { if server != nil, task?.isCancelled == false { status = .on } }

    private func useService(_ key: Data) async throws {
        // It may be starting or busy, so one missed answer proves nothing.
        var found = await HomePresence.find(key: key, port: HomeFiles.edition.port)
        for _ in 0..<20 where found == nil && BackgroundService.isOn {
            try await Task.sleep(for: .milliseconds(500))
            found = await HomePresence.find(key: key, port: HomeFiles.edition.port)
        }
        do { try await BackgroundService.start(key: key) } catch ServiceProblem.approval {
            needsApproval = true
            throw ServiceProblem.approval
        }
        status = .on
    }

    func endReplies() async { await server?.endReplies() }

    func openBrowser() {
        if let page = try? server?.entrance() {
            NSWorkspace.shared.open(page)
            return
        }
        Task {
            let key = try? await Task.detached { try HomeFiles.key(mayCreate: false) }.value
            guard let key, let running = await HomePresence.find(key: key, port: HomeFiles.edition.port) else {
                status = .failed(ServiceProblem.silent.localizedDescription)
                return
            }
            NSWorkspace.shared.open(running.page(key: key, port: HomeFiles.edition.port))
        }
    }

    nonisolated private static func explain(_ error: Error) -> String {
        if let error = error as? VaultError {
            if case .missingKey = error {
                return "The key for your saved data is missing from the login keychain. Your data has not been changed."
            }
            return error.localizedDescription
        }
        if let error = error as? ServiceProblem { return error.localizedDescription }
        if error is LibraryError {
            return "The saved data could not be opened. It has not been changed. Check that no other copy is running."
        }
        return "The server couldn’t start. Check that no other copy of \(HomeFiles.edition.name) is running, then try again."
    }
}

private struct HomeWindow: View {
    @ObservedObject var home: HomeControl

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: symbol).font(.title2.bold())
            if HomeFiles.edition.isStage {
                Text("Stage is for trying a new version. It has its own people, chats and keys, and never touches your real Home.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                switch home.status {
                case .on:
                    Button("Open in Browser") { home.openBrowser() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("Turn Off") { home.stop() }
                case .off:
                    Button("Turn On") { home.start() }.buttonStyle(.borderedProminent)
                case .failed where home.needsApproval:
                    Button("Open Login Items") { BackgroundService.openSettings() }.buttonStyle(.borderedProminent)
                    Button("Try Again") { home.start() }
                case .failed:
                    Button("Try Again") { home.start() }.buttonStyle(.borderedProminent)
                case .starting:
                    ProgressView().controlSize(.small)
                }
            }
            Divider()
            Toggle(isOn: Binding(get: { home.background }, set: { home.setBackground($0) })) {
                Text("Keep Home on in the background")
                Text("Home starts when you log in to this Mac and stays on after you quit this app. It can’t run while the Mac is asleep or before you log in.")
            }
            .toggleStyle(.switch)
            .disabled(home.status == .starting)
            if !HomeFiles.edition.version.isEmpty {
                Text("Version \(HomeFiles.edition.version)").font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String {
        switch home.status {
        case .on: return "Home server is on"
        case .off: return "Home server is off"
        case .starting: return "Starting…"
        case .failed: return "Home server couldn’t start"
        }
    }

    private var symbol: String {
        switch home.status {
        case .on: return "house.fill"
        case .off, .starting: return "house"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var detail: String {
        switch home.status {
        case .on: return "Open it in a browser on this Mac. Other devices can connect only if you allow it in Features. "
            + (home.background ? "It stays on when you quit this app." : "It stays on when you close this window. Quitting the app turns it off.")
        case .off: return "Your chats and settings stay encrypted on this Mac."
        case .starting: return "macOS may ask to use your keychain. Approve it to unlock your saved data."
        case .failed(let reason): return reason
        }
    }
}
