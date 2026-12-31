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

    /// A project's files are in a library of their own too. Check first that the person is in the project.
    static func projectFile(_ project: UUID) -> String { "project-\(project.uuidString.lowercased()).v1.db" }

    func library(ofProject project: UUID) throws -> Library {
        try opening { try openLibrary(named: Self.projectFile(project)) }
    }

    /// Call it inside `opening`.
    func openLibrary(of person: UUID?) throws -> Library { try openLibrary(named: Self.libraryFile(person)) }

    /// Call it inside `opening`.
    func openLibrary(named name: String) throws -> Library {
        if let library = libraries[name] { return library }
        guard let purpose = Self.purpose(ofFile: name) else { throw HomeError.storage }
        let file = folder.appendingPathComponent(name)
        let library = try Library(file: file, key: Self.derived(mainKey, purpose))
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
    /// Set for a project's file, which only the people in the project can use, and only there.
    var project: UUID?
    /// Set for a file that was added to a chat. It is in no list, and only chats can use it.
    var onlyInChats = false
}

/// Private and shared files, approved facts, search, and questions about them.
extension HomeServer {
    static let fileLimit = 50 * 1024 * 1024
    static let libraryLimit = 1024 * 1024 * 1024
    static let fileCount = 2000
    static let removed = HomeError.missing("This file or fact has been removed.")
    static let lost = HomeError.missing("A file or fact in this chat was removed, so nothing was sent. Start a new chat to continue.")

    /// Child accounts wait for parental controls, here as in chat.
    func reader(_ request: Request) throws -> Account {
        let account = try account(request)
        guard account.role.canChat else { throw HomeError.childChat }
        return account
    }

    /// Everyone may change their own files. Admins look after the shared ones.
    /// Everyone in a project may change its files.
    private func editor(_ request: Request, shared: Bool, project: UUID? = nil) throws -> Account {
        let account = try reader(request)
        if let project { try store.checkMember(account.id, of: project) }
        guard !shared || account.role.managesHome else { throw HomeError.notAllowed }
        return account
    }

    private func shelves(of account: Account) throws -> [(library: Library, shared: Bool)] {
        [(try store.library(of: account.id), false), (try store.library(of: nil), true)]
    }

    /// Without a project, only the person's own and the shared ones. Digests and scheduled questions use those.
    func views(for account: Account, project: UUID? = nil) throws -> [FileView] {
        try shelves(of: account).flatMap { shelf in try shelf.library.entries().map { FileView(entry: $0, shared: shelf.shared) } }
            + (project.map { try views(ofProject: $0, for: account) } ?? [])
    }

    private func views(ofProject project: UUID, for account: Account) throws -> [FileView] {
        try store.checkMember(account.id, of: project)
        return try store.library(ofProject: project).entries().map { FileView(entry: $0, shared: false, project: project) }
    }

    /// The ones that are still there and that this person may use.
    func files(_ ids: [UUID], for account: Account, project: UUID? = nil) throws -> [FileView] {
        guard !ids.isEmpty else { return [] }
        return try views(for: account, project: project).filter { ids.contains($0.entry.id) }
    }

    func find(_ id: UUID, for account: Account) throws -> (library: Library, view: FileView) {
        for shelf in try shelves(of: account) {
            if let entry = try shelf.library.entries().first(where: { $0.id == id }) {
                return (shelf.library, FileView(entry: entry, shared: shelf.shared))
            }
        }
        if let view = try chatFiles([id], for: account).first, let library = try store.chatFiles(of: account.id) { return (library, view) }
        for project in try store.projects(of: account.id) {
            if let view = try views(ofProject: project.id, for: account).first(where: { $0.entry.id == id }) { return (try store.library(ofProject: project.id), view) }
        }
        throw Self.removed
    }

    /// Checks what the person may use again for every question.
    func question(about files: [UUID], for account: Account, project: UUID? = nil) throws -> ReplyCenter.FileQuestion {
        var shelves = try shelves(of: account)
        if let project {
            try store.checkMember(account.id, of: project)
            shelves.append((try store.library(ofProject: project), false))
        }
        if let added = try store.chatFiles(of: account.id) { shelves.append((added, false)) }
        return ReplyCenter.FileQuestion(sources: files) { [shelves] question, history in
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
        /// Only in a project.
        let collections: [FileCollection]?
    }

    func list(_ account: Account, project: UUID? = nil) throws -> Response {
        try Self.json(ListView(files: try project.map { try views(ofProject: $0, for: account) } ?? views(for: account), canShare: account.role.managesHome,
                               collections: try project.map { try store.collections(of: $0, for: account.id) }))
    }

    /// The project named in an address. A wrong one is an error, so nobody adds to their own files by mistake.
    static func project(_ request: Request) throws -> UUID? {
        guard let text = request.uri.queryParameters.get("project") else { return nil }
        guard let id = UUID(uuidString: text) else { throw HomeStore.noProject }
        return id
    }

    private func library(for person: Account, shared: Bool, project: UUID?) throws -> Library {
        guard let project else { return try store.library(of: shared ? nil : person.id) }
        guard !shared else { throw HomeError.invalid("Choose either the project or the whole home.") }
        return try store.library(ofProject: project)
    }

    /// Reads the file that a request carries and passes it on with its size and name.
    func receiving(_ request: Request, from person: Account, _ save: @Sendable (FileImport.Content, Int, String) throws -> Response) async throws -> Response {
        let title = try Self.fileName(request.headers[.init("X-File-Name")!])
        try await imports.enter(person.id)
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
            let answer = try save(content, bytes.count, title)
            await imports.leave(person.id)
            return answer
        } catch {
            await imports.leave(person.id)
            if case .duplicate(let title)? = error as? LibraryError { throw HomeError.busy("This file is already here as “\(title)”.") }
            if case .full? = error as? LibraryError { throw HomeError.busy("The home Mac doesn’t have enough free space for this file.") }
            throw error
        }
    }

    func addKnowledge(to router: Router<BasicRequestContext>) {
        router.get("/api/files") { request, _ in try self.list(try self.reader(request), project: try Self.project(request)) }

        // The body is the file itself, so its name travels in a header.
        router.post("/api/files") { request, _ in
            let shared = request.uri.queryParameters.get("shared") == "true", project = try Self.project(request)
            let person = try self.editor(request, shared: shared, project: project)
            return try await self.receiving(request, from: person) { content, bytes, title in
                // Someone's access can change while a large file arrives.
                let person = try self.editor(request, shared: shared, project: project)
                let library = try self.library(for: person, shared: shared, project: project)
                try Self.checkRoom(in: library, for: bytes)
                switch content {
                case .note(let note):
                    if let same = try library.entries().first(where: { $0.fingerprint == note.fingerprint }) {
                        throw LibraryError.duplicate(same.title)
                    }
                    try library.add(note)
                case .document(let document): try library.add(document)
                }
                if shared { try self.store.record(.sharedAdded, by: person, title) }
                return try self.list(person, project: project)
            }
        }

        struct Fact: Decodable {
            let title: String
            let text: String
            let shared: Bool?
            let project: UUID?
        }
        @Sendable func fact(_ form: Fact) throws -> KnowledgeSource {
            do { return try KnowledgeSource(kind: .fact, title: form.title, bytes: Data(form.text.utf8)) } catch {
                throw HomeError.invalid("Give the fact a short name and some text, up to 64 KB.")
            }
        }
        router.post("/api/facts") { request, _ in
            let form = try await Self.body(Fact.self, request)
            let shared = form.shared ?? false
            let person = try self.editor(request, shared: shared, project: form.project)
            let library = try self.library(for: person, shared: shared, project: form.project)
            let fact = try fact(form)
            try Self.checkRoom(in: library, for: form.text.utf8.count)
            try library.add(fact)
            if shared { try self.store.record(.sharedAdded, by: person, fact.title) }
            return try self.list(person, project: form.project)
        }
        router.put("/api/facts/:id") { request, context in
            let id = try Self.id(context)
            let form = try await Self.body(Fact.self, request)
            let (library, old) = try self.find(id, for: try self.reader(request))
            let person = try self.editor(request, shared: old.shared)
            guard old.entry.kind == "fact" else { throw HomeError.invalid("Only facts can be edited. Add the new version of the file instead.") }
            let new = try fact(form).keeping(id)
            do { try library.add(new, replacing: id) } catch LibraryError.missing { throw Self.removed }
            try self.store.corrected(id, from: old.entry.fingerprint, to: new.fingerprint, by: person.id)
            if old.shared { try self.store.record(.sharedChanged, by: person, old.entry.title) }
            return try self.list(person, project: old.project)
        }

        router.delete("/api/files/:id") { request, context in
            let id = try Self.id(context)
            let (library, old) = try self.find(id, for: try self.reader(request))
            let person = try self.editor(request, shared: old.shared)
            do { try library.delete(id) } catch LibraryError.missing { throw Self.removed }
            try self.store.changeMemory(of: person.id) { memory in memory.facts.removeAll { $0.id == id } }
            if old.shared { try self.store.record(.sharedRemoved, by: person, old.entry.title) }
            return try self.list(person, project: old.project)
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
            /// Looks in this project's files only. Without it, no project's files are searched.
            let project: UUID?
        }
        router.post("/api/files/search") { request, _ in
            let form = try await Self.body(Search.self, request)
            let person = try self.reader(request)
            guard form.text.utf8.count <= Library.queryByteLimit else { throw HomeError.invalid("Search for fewer words.") }
            if let project = form.project { try self.store.checkMember(person.id, of: project) }
            let libraries = try form.project.map { [try self.store.library(ofProject: $0)] } ?? self.shelves(of: person).map(\.library)
            let shelves = try libraries.map { library in
                let ids = Set(try library.entries().map(\.id))
                return Shelf(library, form.files.map(ids.intersection) ?? ids)
            }
            return try Self.json(try Evidence.search(form.text, in: shelves, limit: 20).map(PassageView.init))
        }
    }

    static func checkRoom(in library: Library, for bytes: Int) throws {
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
