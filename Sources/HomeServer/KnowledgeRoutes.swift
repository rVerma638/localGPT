import ChatCore
import Foundation
import HTTPTypes
import Hummingbird

extension HomeStore {
    /// Each person's files are in a library of their own, and shared ones in another. Nil means shared.
    /// A search can't cross into someone else's files, because it never opens them.
    static func libraryFile(_ person: UUID?) -> String { "files-\(person?.uuidString.lowercased() ?? "shared").v1.db" }

    func library(of person: UUID?) throws -> Library {
        try opening { try openLibrary(of: person) }
    }

    /// Call it inside `opening`.
    func openLibrary(of person: UUID?) throws -> Library {
        let name = Self.libraryFile(person)
        if let library = libraries[name] { return library }
        let file = folder.appendingPathComponent(name)
        let library = try Library(file: file, key: Self.derived(mainKey, "files/\(person?.uuidString.lowercased() ?? "shared")"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        libraries[name] = library
        return library
    }
}

/// Reading a file into passages takes memory, so each person adds one at a time.
actor ImportDesk {
    private var busy: Set<UUID> = []

    func enter(_ person: UUID) throws {
        guard busy.insert(person).inserted else { throw HomeError.busy("Another file of yours is still being added. Wait for it to finish.") }
    }

    func leave(_ person: UUID) { busy.remove(person) }
}

struct FileView: Encodable {
    let entry: LibraryEntry
    let shared: Bool
}

/// Private and shared files, approved facts, search, and questions about them.
extension HomeServer {
    static let fileLimit = 50 * 1024 * 1024
    static let libraryLimit = 1024 * 1024 * 1024
    private static let fileCount = 2000
    private static let removed = HomeError.missing("This file or fact has been removed.")
    static let lost = HomeError.missing("A file or fact in this chat was removed, so nothing was sent. Start a new chat to continue.")

    /// Child accounts wait for parental controls, here as in chat.
    func reader(_ request: Request) throws -> Account {
        let account = try account(request)
        guard account.role.canChat else { throw HomeError.childChat }
        return account
    }

    /// Everyone may change their own files. Admins look after the shared ones.
    private func editor(_ request: Request, shared: Bool) throws -> Account {
        let account = try reader(request)
        guard !shared || account.role.managesHome else { throw HomeError.notAllowed }
        return account
    }

    private func shelves(of account: Account) throws -> [(library: Library, shared: Bool)] {
        [(try store.library(of: account.id), false), (try store.library(of: nil), true)]
    }

    private func views(for account: Account) throws -> [FileView] {
        try shelves(of: account).flatMap { shelf in try shelf.library.entries().map { FileView(entry: $0, shared: shelf.shared) } }
    }

    /// The ones that are still there and that this person may use.
    func files(_ ids: [UUID], for account: Account) throws -> [FileView] {
        guard !ids.isEmpty else { return [] }
        return try views(for: account).filter { ids.contains($0.entry.id) }
    }

    private func find(_ id: UUID, for account: Account) throws -> (library: Library, view: FileView) {
        for shelf in try shelves(of: account) {
            if let entry = try shelf.library.entries().first(where: { $0.id == id }) {
                return (shelf.library, FileView(entry: entry, shared: shelf.shared))
            }
        }
        throw Self.removed
    }

    /// Checks what the person may use again for every question.
    func question(about files: [UUID], for account: Account) throws -> ReplyCenter.FileQuestion {
        let shelves = try shelves(of: account)
        return ReplyCenter.FileQuestion(sources: files) { question, history in
            let chosen = Set(files)
            let known = try shelves.map { ($0.library, try $0.library.entries().filter { chosen.contains($0.id) }) }
            let entries = known.flatMap(\.1)
            guard Set(entries.map(\.id)) == chosen else { throw Self.lost }
            guard question.utf8.count <= Library.queryByteLimit else {
                throw HomeError.invalid("Questions about files can have up to \(Library.queryByteLimit) characters. Shorten this one.")
            }
            guard let evidence = try Evidence.gather(for: question, from: known.map { Shelf($0.0, Set($0.1.map(\.id))) },
                                                     history: history, byteLimit: 32_000) else {
                throw HomeError.invalid("Nothing in the chosen files matches this question, so nothing was sent. "
                    + "Try words that the files use, or choose a single file to ask about it as a whole.")
            }
            let fingerprints = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.fingerprint) })
            return (evidence.prompt, evidence.references.map { Citation(reference: $0, fingerprint: fingerprints[$0.sourceID] ?? "") })
        }
    }

    private struct PassageView: Encodable {
        let source: UUID
        let ordinal: Int
        let title: String
        let heading: String
        let place: String
        let page: Int?
        let text: String

        init(_ passage: Passage) {
            (source, ordinal, title) = (passage.sourceID, passage.ordinal, passage.title)
            (heading, place, text) = (passage.heading, passage.place.label, passage.text)
            page = passage.place.unit == .page ? passage.place.start : nil
        }
    }

    private struct ListView: Encodable {
        let files: [FileView]
        let canShare: Bool
    }

    private func list(_ account: Account) throws -> Response {
        try Self.json(ListView(files: try views(for: account), canShare: account.role.managesHome))
    }

    func addKnowledge(to router: Router<BasicRequestContext>) {
        router.get("/api/files") { request, _ in try self.list(try self.reader(request)) }

        // The body is the file itself, so its name travels in a header.
        router.post("/api/files") { request, _ in
            let shared = request.uri.queryParameters.get("shared") == "true"
            let person = try self.editor(request, shared: shared)
            let title = try Self.fileName(request.headers[.init("X-File-Name")!])
            try await self.imports.enter(person.id)
            do {
                var request = request
                guard let buffer = try? await request.collectBody(upTo: Self.fileLimit) else {
                    throw HomeError.invalid("This file is over the \(Self.fileLimit / 1_048_576) MB limit, or its upload was cut off.")
                }
                let bytes = Data(buffer.readableBytesView)
                let content: FileImport.Content
                do {
                    content = try await Task.detached(priority: .utility) { try FileImport.content(title: title, bytes: bytes) }.value
                } catch let failure as FileImport.Failure {
                    throw HomeError.invalid(failure.localizedDescription)
                }
                // Someone's access can change while a large file arrives.
                let person = try self.editor(request, shared: shared)
                let library = try self.store.library(of: shared ? nil : person.id)
                try Self.checkRoom(in: library, for: bytes.count)
                switch content {
                case .note(let note):
                    if let same = try library.entries().first(where: { $0.fingerprint == note.fingerprint }) {
                        throw LibraryError.duplicate(same.title)
                    }
                    try library.add(note)
                case .document(let document): try library.add(document)
                }
                if shared { try self.store.record(.sharedAdded, by: person, title) }
                await self.imports.leave(person.id)
                return try self.list(person)
            } catch {
                await self.imports.leave(person.id)
                if case .duplicate(let title)? = error as? LibraryError { throw HomeError.busy("This file is already here as “\(title)”.") }
                if case .full? = error as? LibraryError { throw HomeError.busy("The home Mac doesn’t have enough free space for this file.") }
                throw error
            }
        }

        struct Fact: Decodable {
            let title: String
            let text: String
            let shared: Bool?
        }
        @Sendable func fact(_ form: Fact) throws -> KnowledgeSource {
            do { return try KnowledgeSource(kind: .fact, title: form.title, bytes: Data(form.text.utf8)) } catch {
                throw HomeError.invalid("Give the fact a short name and some text, up to 64 KB.")
            }
        }
        router.post("/api/facts") { request, _ in
            let form = try await Self.body(Fact.self, request)
            let shared = form.shared ?? false
            let person = try self.editor(request, shared: shared)
            let library = try self.store.library(of: shared ? nil : person.id)
            let fact = try fact(form)
            try Self.checkRoom(in: library, for: form.text.utf8.count)
            try library.add(fact)
            if shared { try self.store.record(.sharedAdded, by: person, fact.title) }
            return try self.list(person)
        }
        router.put("/api/facts/:id") { request, context in
            let id = try Self.id(context)
            let form = try await Self.body(Fact.self, request)
            let (library, old) = try self.find(id, for: try self.reader(request))
            let person = try self.editor(request, shared: old.shared)
            guard old.entry.kind == "fact" else { throw HomeError.invalid("Only facts can be edited. Add the new version of the file instead.") }
            do { try library.add(try fact(form).keeping(id), replacing: id) } catch LibraryError.missing { throw Self.removed }
            if old.shared { try self.store.record(.sharedChanged, by: person, old.entry.title) }
            return try self.list(person)
        }

        router.delete("/api/files/:id") { request, context in
            let id = try Self.id(context)
            let (library, old) = try self.find(id, for: try self.reader(request))
            let person = try self.editor(request, shared: old.shared)
            do { try library.delete(id) } catch LibraryError.missing { throw Self.removed }
            if old.shared { try self.store.record(.sharedRemoved, by: person, old.entry.title) }
            return try self.list(person)
        }

        struct Reading: Encodable {
            let file: FileView
            let passages: [PassageView]
            let more: Bool
        }
        router.get("/api/files/:id") { request, context in
            let (library, view) = try self.find(try Self.id(context), for: try self.reader(request))
            let first = request.uri.queryParameters.get("from").flatMap { Int($0) } ?? 0
            let found = try library.passages(of: view.entry.id, from: max(0, first), count: 41)
            return try Self.json(Reading(file: view, passages: found.prefix(40).map(PassageView.init), more: found.count > 40))
        }
        router.get("/api/files/:id/original") { request, context in
            let (library, view) = try self.find(try Self.id(context), for: try self.reader(request))
            return Response(status: .ok, headers: [.contentType: "application/octet-stream"],
                            body: .init(byteBuffer: ByteBuffer(bytes: try library.original(of: view.entry.id))))
        }
        router.get("/api/files/:id/pages/:page") { request, context in
            let (library, view) = try self.find(try Self.id(context), for: try self.reader(request))
            guard view.entry.kind == "pdf", let page = context.parameters.get("page").flatMap({ Int($0) }),
                  (1...max(1, view.entry.length)).contains(page) else { throw HomeError.missing("This page doesn’t exist.") }
            let bytes = try library.original(of: view.entry.id)
            guard let picture = await Task.detached(operation: { FileImport.picture(ofPage: page, in: bytes) }).value else {
                throw HomeError.missing("This page can’t be shown as a picture.")
            }
            return Response(status: .ok, headers: [.contentType: "image/png"], body: .init(byteBuffer: ByteBuffer(bytes: picture)))
        }

        struct Search: Decodable {
            let text: String
            /// Everything this person may read, when missing.
            let files: [UUID]?
        }
        router.post("/api/files/search") { request, _ in
            let form = try await Self.body(Search.self, request)
            let person = try self.reader(request)
            guard form.text.utf8.count <= Library.queryByteLimit else { throw HomeError.invalid("Search for fewer words.") }
            let shelves = try self.shelves(of: person).map { shelf in
                let ids = Set(try shelf.library.entries().map(\.id))
                return Shelf(shelf.library, form.files.map(ids.intersection) ?? ids)
            }
            return try Self.json(try Evidence.search(form.text, in: shelves, limit: 20).map(PassageView.init))
        }
    }

    private static func checkRoom(in library: Library, for bytes: Int) throws {
        let entries = try library.entries()
        guard entries.count < fileCount, entries.reduce(bytes, { $0 + $1.bytes }) <= libraryLimit else {
            throw HomeError.busy("There’s no room for more here. Remove files that aren’t needed any more.")
        }
    }

    private static func fileName(_ header: String?) throws -> String {
        let name = (header?.removingPercentEncoding ?? "").components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.utf8.count <= 1024 else { throw HomeError.invalid("This file needs a shorter name.") }
        return name
    }
}
