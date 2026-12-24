import ChatCore
import Darwin
import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeView: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Set<UUID> = []
    @State private var query = ""
    @State private var matches: [KnowledgeMatch]?
    @State private var importing = false
    @State private var editor: FactDraft?
    @State private var deletion: KnowledgeSource?
    @State private var error: String?

    private static let fileTypes: [UTType] = [
        .plainText, .json, .commaSeparatedText, .tabSeparatedText, .xml
    ] + ["md", "jsonl", "yaml", "yml", "toml", "log"].compactMap {
        UTType(filenameExtension: $0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Knowledge").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Search selected sources on this Mac. Normal chats and their providers have no access to these sources.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Import File…") { importing = true }
                Button("Add Fact…") { editor = FactDraft() }
            }
            if chat.sources.isEmpty {
                ContentUnavailableView("No sources", systemImage: "doc.text",
                                       description: Text("Import a UTF-8 file such as Markdown, CSV or JSON, or enter a fact."))
                    .frame(height: 140)
            } else {
                List {
                    Section("Sources to search") {
                        ForEach(chat.sources) { source in
                            sourceRow(source)
                        }
                    }
                }.frame(minHeight: 140, idealHeight: 190)
            }
            HStack {
                TextField("Search for words, an ID, or a date", text: $query)
                    .accessibilityLabel("Search selected sources")
                    .onSubmit(search)
                Button("Search", action: search).disabled(!canSearch)
            }
            if query.utf8.count > KnowledgeSearch.queryByteLimit {
                Text("Shorten the search to 2 KB or less.").foregroundStyle(.orange)
            }
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
            results
        }
        .padding(22)
        .frame(width: 650, height: 620)
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.fileTypes,
                      allowsMultipleSelection: false, onCompletion: importFile)
        .sheet(item: $editor) { draft in
            FactEditor(draft: draft) { title, text in
                let fact = try KnowledgeSource(kind: .fact, title: title, bytes: Data(text.utf8))
                try chat.saveSource(fact, replacing: draft.sourceID)
            }
        }
        .alert("Delete this source?", isPresented: Binding(get: { deletion != nil },
            set: { if !$0 { deletion = nil } }), presenting: deletion) { source in
            Button("Delete", role: .destructive) {
                do {
                    try chat.deleteSource(source.id)
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the saved copy from localGPT. The original file stays where it is.")
        }
        .onChange(of: chat.sources.map(\.id)) { _, ids in
            scope.formIntersection(ids)
            matches = nil
        }
        .onChange(of: query) { matches = nil }
    }

    private func sourceRow(_ source: KnowledgeSource) -> some View {
        HStack {
            Toggle(isOn: Binding(get: { scope.contains(source.id) }, set: { selected in
                if selected { scope.insert(source.id) } else { scope.remove(source.id) }
                matches = nil
            })) {
                VStack(alignment: .leading) {
                    Text(verbatim: source.title).lineLimit(1)
                    Text(source.kind == .note ? "Imported note" : "Approved fact")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.toggleStyle(.checkbox)
            Spacer()
            if source.kind == .fact {
                Button("Edit…") { editor = FactDraft(source) }.buttonStyle(.borderless)
            }
            Button(role: .destructive) { deletion = source } label: {
                Image(systemName: "trash")
            }.buttonStyle(.borderless).accessibilityLabel("Delete \(source.title)")
        }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let matches {
                    if matches.isEmpty {
                        Text("No matching evidence in the selected sources.").foregroundStyle(.secondary)
                    }
                    ForEach(matches) { match in
                        if let quote = match.resolve(in: chat.sources, scope: scope),
                           let source = chat.sources.first(where: { $0.id == match.sourceID }) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: "\(source.title) · Line \(match.line)")
                                    .font(.headline)
                                Text(verbatim: quote).textSelection(.enabled)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }

    private var canSearch: Bool {
        !scope.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && query.utf8.count <= KnowledgeSearch.queryByteLimit
    }

    private func search() {
        guard canSearch else { return }
        matches = KnowledgeSearch.find(query, in: chat.sources, scope: scope)
    }

    private func importFile(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let fd = url.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
            }
            guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            // Read in bounded chunks. A short read does not necessarily mean EOF.
            var bytes = Data()
            while bytes.count <= KnowledgeSource.byteLimit,
                  let chunk = try file.read(upToCount: KnowledgeSource.byteLimit + 1 - bytes.count),
                  !chunk.isEmpty {
                bytes.append(chunk)
            }
            let note = try KnowledgeSource(kind: .note, title: url.lastPathComponent, bytes: bytes)
            try chat.saveSource(note)
            error = nil
        } catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Could not import this file." }
    }
}

private struct FactDraft: Identifiable {
    let id = UUID()
    var sourceID: UUID?
    var title = ""
    var text = ""

    init() {}

    init(_ source: KnowledgeSource) {
        sourceID = source.id
        title = source.title
        text = source.text
    }
}

private struct FactEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: FactDraft
    let save: (String, String) throws -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.sourceID == nil ? "Add an approved fact" : "Correct this fact").font(.headline)
            TextField("Title", text: $draft.title)
            TextEditor(text: $draft.text)
                .accessibilityLabel("Fact text")
                .border(.quaternary)
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Fact") {
                    do {
                        try save(draft.title, draft.text)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 420, height: 260)
    }
}
