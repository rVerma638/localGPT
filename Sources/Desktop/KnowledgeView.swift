import ChatCore
import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeView: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Set<UUID> = []
    @State private var query = ""
    @State private var matches: [Passage]?
    @State private var reading: ReadingTarget?
    @State private var failures: [ChatModel.ImportFailure] = []
    @State private var importing = false
    @State private var editor: FactDraft?
    @State private var deletion: Deletion?
    @State private var error: String?

    private struct Deletion: Identifiable {
        let id: UUID
        let title: String
    }

    private static let fileTypes: [UTType] = [
        .pdf, .plainText, .json, .commaSeparatedText, .tabSeparatedText, .xml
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
            Text("Files stay on this Mac. When you ask about them, only the passages that match your question go to the provider you choose.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Import Files…") { importing = true }.disabled(chat.importStatus != nil)
                Button("Add Fact…") { editor = FactDraft() }
                if let status = chat.importStatus {
                    ProgressView().controlSize(.small)
                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Ask About Selected") {
                    chat.filesToAsk = scope
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(scope.isEmpty)
            }
            if !failures.isEmpty { importFailures }
            if chat.sources.isEmpty && chat.documents.isEmpty {
                ContentUnavailableView("No sources", systemImage: "doc.text",
                                       description: Text("Import PDF or text files, or enter a fact."))
                    .frame(height: 140)
            } else {
                List {
                    Section {
                        ForEach(chat.documents) { document in documentRow(document) }
                        ForEach(chat.sources) { source in sourceRow(source) }
                    } header: {
                        HStack {
                            Text("Sources to search or ask about")
                            Spacer()
                            Button(scope == chat.libraryIDs ? "Select None" : "Select All") {
                                scope = scope == chat.libraryIDs ? [] : chat.libraryIDs
                                matches = nil
                            }.buttonStyle(.borderless)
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
            if query.utf8.count > Library.queryByteLimit {
                Text("Shorten the search to 2 KB or less.").foregroundStyle(.orange)
            }
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
            results
        }
        .padding(22)
        .frame(width: 700, height: 680)
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.fileTypes,
                      allowsMultipleSelection: true, onCompletion: importFiles)
        .sheet(item: $reading) { DocumentReader(chat: chat, target: $0) }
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
        .onChange(of: chat.libraryIDs) { _, ids in
            scope.formIntersection(ids)
            matches = nil
        }
        .onChange(of: query) { matches = nil }
    }

    private var importFailures: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(failures.count == 1 ? "1 file was not imported" : "\(failures.count) files were not imported").font(.headline)
            ScrollView {
                ForEach(failures) { failure in
                    Text(verbatim: "\(failure.file): \(failure.reason)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxHeight: 60)
        }.foregroundStyle(.orange)
    }

    private func selection(_ id: UUID, title: String, detail: String) -> some View {
        Toggle(isOn: Binding(get: { scope.contains(id) }, set: { selected in
            if selected { scope.insert(id) } else { scope.remove(id) }
            matches = nil
        })) {
            VStack(alignment: .leading) {
                Text(verbatim: title).lineLimit(1)
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }
        }.toggleStyle(.checkbox)
    }

    private func documentRow(_ document: LibraryDocument) -> some View {
        HStack {
            selection(document.id, title: document.title, detail: summary(of: document))
            Spacer()
            deleteButton(document.id, title: document.title)
        }
    }

    private func summary(of document: LibraryDocument) -> String {
        guard document.format == .pdf else { return "Text file · \(document.length.formatted()) lines" }
        let pages = document.length == 1 ? "PDF · 1 page" : "PDF · \(document.length.formatted()) pages"
        guard document.unreadPages > 0 else { return pages }
        return pages + " · \(document.unreadPages.formatted()) without readable text"
    }

    private func deleteButton(_ id: UUID, title: String) -> some View {
        Button(role: .destructive) { deletion = Deletion(id: id, title: title) } label: {
            Image(systemName: "trash")
        }.buttonStyle(.borderless).accessibilityLabel("Delete \(title)")
    }

    private func sourceRow(_ source: KnowledgeSource) -> some View {
        HStack {
            selection(source.id, title: source.title, detail: source.kind == .note ? "Imported note" : "Approved fact")
            Spacer()
            if source.kind == .fact {
                Button("Edit…") { editor = FactDraft(source) }.buttonStyle(.borderless)
            }
            deleteButton(source.id, title: source.title)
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
                        VStack(alignment: .leading, spacing: 4) {
                            Button("\(match.title) · \(match.place.label)") { reading = ReadingTarget(match) }
                                .buttonStyle(.link).font(.headline)
                            Text(verbatim: match.text).lineLimit(6).textSelection(.enabled)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }

    private var canSearch: Bool {
        !scope.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && query.utf8.count <= Library.queryByteLimit
    }

    private func search() {
        guard canSearch else { return }
        do {
            matches = try chat.searchLibrary(query, scope: scope)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        error = nil
        failures = []
        switch result {
        case .success(let urls): Task { failures = await chat.importFiles(urls) }
        case .failure(let failure): error = failure.localizedDescription
        }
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
