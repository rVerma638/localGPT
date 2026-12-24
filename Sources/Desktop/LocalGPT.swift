import SwiftUI
import ChatCore

@main
enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst() == ["--localgpt-worker"] {
            Task.detached {
                await WorkerRequest.run()
                exit(0)
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst() == ["--localgpt-digest"] {
            Task.detached {
                await DigestRequest.run()
                exit(0)
            }
            dispatchMain()
        }
        LocalGPT.main()
    }
}

enum ActionPanel: String, Identifiable {
    case digest, schedules, activity
    var id: Self { self }
}

struct LocalGPT: App {
    @StateObject private var chat = ChatModel()
    @State private var newChat = UUID()
    @State private var panel: ActionPanel?

    init() {
        // Explicit one-time setup. Finder launches never import environment credentials.
        if CommandLine.arguments.dropFirst() == ["--import-nvidia-key"] {
            do {
                guard let key = ProcessInfo.processInfo.environment["NVIDIA_API_KEY"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { exit(64) }
                let vault = try Vault()
                try vault.importNvidiaKey(key)
                print("NVIDIA Keychain entry verified.")
                exit(0)
            } catch {
                print("NVIDIA import failed. Check Keychain access or an existing entry in Settings.")
                exit(1)
            }
        }
    }

    var body: some Scene {
        Window("localGPT", id: "chat") {
            Workspace(chat: chat, panel: $panel, newChat: newChat)
                .frame(minWidth: 990, minHeight: 610)
                .tint(.indigo)
        }
        .defaultSize(width: 1210, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { newChat = UUID() }
                    .keyboardShortcut("n").disabled(chat.busy || chat.settings)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { chat.settings = true }
                    .keyboardShortcut(",").disabled(chat.busy || chat.storageFailure != nil)
            }
        }

    }
}

private struct Workspace: View {
    @ObservedObject var chat: ChatModel
    @State private var deletion: Conversation?
    @Binding var panel: ActionPanel?
    let newChat: UUID

    var body: some View {
        Group {
            if let failure = chat.storageFailure {
                ContentUnavailableView {
                    Label("History unavailable", systemImage: "lock.trianglebadge.exclamationmark")
                } description: { Text(failure) } actions: {
                    Button("Try Again") { chat.reload() }
                }
            } else {
                HomeWorkspace(chat: chat, panel: $panel, deletion: $deletion, newChat: newChat)
            }
        }
        .sheet(item: $panel) { selected in
            switch selected {
            case .digest: DigestActions(chat: chat)
            case .schedules: SchedulesView(chat: chat)
            case .activity: DigestActivity(chat: chat)
            }
        }
        .sheet(isPresented: $chat.knowledgeOpen) { KnowledgeView(chat: chat) }
        .alert("Delete this conversation?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { item in
            Button("Delete", role: .destructive) { chat.delete(item.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This removes the chat from this Mac. It cannot undo earlier transmissions.") }
    }

}

struct Preferences: View {
    let initial: Mode
    @ObservedObject var chat: ChatModel

    var body: some View {
        TabView {
            ProviderPreferences(initial: initial, chat: chat)
                .tabItem { Label("Providers", systemImage: "key") }
            AdminPreferences(chat: chat)
                .tabItem { Label("Admin", systemImage: "gearshape") }
        }.frame(width: 540, height: 410)
    }
}

private struct AdminPreferences: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var instructions = ""
    @State private var loaded = false
    @State private var feedback: String?
    @State private var failed = false
    private var normalized: String { instructions.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var overLimit: Bool { normalized.utf8.count > ChatInstructions.byteLimit }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Assistant instructions").font(.title2.bold())
            Text("Each live send shares these instructions and this Mac’s date, time, and time zone with the selected provider. The offline demo and digests don’t use them.")
                .foregroundStyle(.secondary)
            TextEditor(text: $instructions)
                .font(.body)
                .accessibilityLabel("Assistant instructions")
                .border(.quaternary)
                .onChange(of: instructions) { feedback = nil }
            if overLimit {
                Text("Keep instructions to 4,096 bytes or less.").foregroundStyle(.orange)
            } else if let feedback {
                Text(verbatim: feedback).foregroundStyle(failed ? Color.orange : .secondary)
            }
            HStack {
                Button("Restore Default") { instructions = ChatInstructions.defaultText }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Instructions") {
                    do {
                        try chat.saveAdminInstructions(instructions)
                        feedback = "Saved."
                        failed = false
                    } catch {
                        feedback = error.localizedDescription
                        failed = true
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(overLimit || normalized == chat.adminInstructions)
            }
        }.padding(22).onAppear {
            guard !loaded else { return }
            instructions = chat.adminInstructions
            loaded = true
        }
    }
}

private struct ProviderPreferences: View {
    let initial: Mode
    @ObservedObject var chat: ChatModel
    @State private var provider: Mode = .nvidia
    private var configured: Bool { provider == .nvidia ? chat.hasNvidiaKey : chat.hasKey }
    @State private var key = ""
    @State private var model = ""
    @State private var failure: String?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Provider settings").font(.title2.bold())
            Picker("Provider", selection: $provider) {
                Text("NVIDIA · Nemotron").tag(Mode.nvidia)
                Text("OpenAI").tag(Mode.openAI)
            }.pickerStyle(.segmented).onChange(of: provider) {
                key = ""
                failure = nil
            }
            Label(configured ? "Key saved in Keychain" : "No API key saved", systemImage: "key")
            SecureField(configured ? "New key (leave blank to keep current)" : provider.rawValue + " API key", text: $key).id(provider)
            if provider == .nvidia {
                Text(Nemotron.model).font(.callout.monospaced())
            } else {
                TextField("Model ID", text: $model)
            }
            Text("New chats use this model. Continuing an existing chat sends its history using the current key, even if you change accounts. Each live send includes the whole selected chat and may incur API charges. Saving settings makes no network request.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                if configured { Button("Remove key", role: .destructive) { save(true) } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(false) }.keyboardShortcut(.defaultAction)
                    .disabled((provider == .openAI && model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || (!configured && key.isEmpty))
            }
        }.textFieldStyle(.roundedBorder).padding(22)
            .onAppear {
                model = chat.model
                provider = initial == .demo ? .nvidia : initial
            }
    }

    private func save(_ remove: Bool) {
        do {
            try chat.configure(key: key.isEmpty ? nil : key, model: remove ? chat.model : model.trimmingCharacters(in: .whitespacesAndNewlines), remove: remove, provider: provider)
            key = ""
        } catch { failure = error.localizedDescription }
    }
}
