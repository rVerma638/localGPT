import ChatCore
import SwiftUI

struct DigestActions: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var name = ""
    @State private var scope: Set<UUID> = []
    @State private var error: String?

    private var notes: [KnowledgeSource] { chat.sources.filter { $0.kind == .note } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Digest").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if creating {
                TextField("Digest name", text: $name)
                List(notes) { note in
                    Toggle(isOn: Binding(get: { scope.contains(note.id) }, set: { selected in
                        if selected { scope.insert(note.id) } else { scope.remove(note.id) }
                    })) {
                        Text(verbatim: note.title).lineLimit(1)
                    }.toggleStyle(.checkbox)
                        .disabled(scope.count >= DigestContent.sourceLimit && !scope.contains(note.id))
                }
                Text("Select up to four notes. The digest runs offline and cites the original lines.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { reset() }
                    Spacer()
                    Button("Save Digest") {
                        do { try chat.createDigest(name: name, scope: scope); reset() }
                        catch { self.error = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scope.isEmpty)
                }
            } else {
                Text("Save the notes a digest should cover. Choose when it runs in Schedules.")
                    .foregroundStyle(.secondary)
                if chat.digestActions.isEmpty {
                    ContentUnavailableView("No digests yet", systemImage: "doc.text",
                        description: Text(notes.isEmpty ? "Import notes in Knowledge first." : "Create a digest to get started."))
                } else {
                    List(chat.digestActions) { action in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: action.name).font(.headline)
                            Text(verbatim: action.sourceSummary(in: notes)).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
                Button("New Digest") { creating = true }.disabled(notes.isEmpty)
            }
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
        }.padding(22).frame(width: 580, height: 450)
    }

    private func reset() {
        name = ""
        scope = []
        error = nil
        creating = false
    }
}

extension DigestAction {
    func sourceSummary(in notes: [KnowledgeSource]) -> String {
        let names = notes.filter { sourceIDs.contains($0.id) }.map(\.title)
        let missing = sourceIDs.count - names.count
        return (names + (missing > 0 ? ["\(missing) unavailable"] : [])).joined(separator: ", ")
    }
}
