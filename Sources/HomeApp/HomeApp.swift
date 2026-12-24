import AppKit
import ChatCore
import HomeServer
import SwiftUI

@main
struct HomeApp: App {
    @NSApplicationDelegateAdaptor(HomeDelegate.self) private var delegate
    @StateObject private var home = HomeControl.shared

    var body: some Scene {
        Window("localGPT Home", id: "home") {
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

/// Turns the home server on and off. It runs inside this app, so quitting the app stops it.
@MainActor
final class HomeControl: ObservableObject {
    enum Status: Equatable {
        case off, starting, on, failed(String)
    }

    static let shared = HomeControl()

    @Published private(set) var status = Status.off
    private var server: HomeServer?
    private var task: Task<Void, Never>?

    private init() { start() }

    func start() {
        guard task == nil else { return }
        status = .starting
        task = Task {
            do {
                // The Keychain can wait for the owner's approval, so it is read away from the window.
                let server = try await Task.detached { try Self.open() }.value
                self.server = server
                try await server.run { await self.ready() }
                status = .off
            } catch is CancellationError {
                status = .off
            } catch {
                status = .failed(Self.explain(error))
            }
            server = nil
            task = nil
        }
    }

    private func ready() { status = .on }

    func stop() { task?.cancel() }

    func endReplies() async { await server?.endReplies() }

    func openBrowser() {
        guard let page = try? server?.entrance() else { return }
        NSWorkspace.shared.open(page)
    }

    nonisolated private static func open() throws -> HomeServer {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw VaultError.disk
        }
        let folder = base.appendingPathComponent("localGPT Home", isDirectory: true)
        return try HomeServer(folder: folder, key: try mainKey(existing: HomeServer.hasData(in: folder)))
    }

    /// The key that unlocks everything the server stores. A new one is never made while data exists.
    nonisolated private static func mainKey(existing: Bool) throws -> Data {
        let keychain = LoginKeychain(service: "localGPT.home.v1")
        if let key = try keychain.read("main") {
            guard key.count == 32 else { throw VaultError.invalidSecret }
            return key
        }
        guard !existing else { throw VaultError.missingKey }
        let key = HomeServer.newKey()
        try keychain.add(key, for: "main")
        return key
    }

    nonisolated private static func explain(_ error: Error) -> String {
        if let error = error as? VaultError {
            if case .missingKey = error {
                return "The key for your saved data is missing from the login keychain. Your data has not been changed."
            }
            return error.localizedDescription
        }
        if error is LibraryError {
            return "The saved data could not be opened. It has not been changed. Check that no other copy is running."
        }
        return "The server couldn’t start. Check that no other copy of localGPT Home is running, then try again."
    }
}

private struct HomeWindow: View {
    @ObservedObject var home: HomeControl

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: symbol).font(.title2.bold())
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                switch home.status {
                case .on:
                    Button("Open in Browser") { home.openBrowser() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("Turn Off") { home.stop() }
                case .off:
                    Button("Turn On") { home.start() }.buttonStyle(.borderedProminent)
                case .failed:
                    Button("Try Again") { home.start() }.buttonStyle(.borderedProminent)
                case .starting:
                    ProgressView().controlSize(.small)
                }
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
        case .on: return "Open it in a browser on this Mac. Other devices can’t connect yet. It stays on when you close this window. Quitting the app turns it off."
        case .off: return "Your chats and settings stay encrypted on this Mac."
        case .starting: return "macOS may ask to use your keychain. Approve it to unlock your saved data."
        case .failed(let reason): return reason
        }
    }
}
