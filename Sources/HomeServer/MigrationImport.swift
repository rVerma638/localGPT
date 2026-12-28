import ChatCore
import CryptoKit
import Foundation
import Hummingbird

/// What to bring over. The IDs are localGPT.app's own, as `MigrationContents` lists them, and nil means all.
struct MigrationChoice: Decodable {
    var chats: [UUID]?
    var files: [UUID]?
    var facts: [UUID]?
    var digests: [UUID]?
    /// Those of the chosen digests, with their results.
    var schedules: Bool?
    /// They apply to everyone, so they have to be asked for.
    var instructions: Bool?
}

/// Everything that can be chosen. Only the owner gets it, because it names the owner's own things.
struct MigrationContents: Encodable, Equatable {
    struct Entry: Encodable, Equatable {
        let id: UUID
        let title: String
    }

    let chats: [Entry]
    let files: [Entry]
    let facts: [Entry]
    let digests: [Entry]
    let instructions: String?
}

struct MigrationResult: Encodable, Equatable {
    struct Part: Encodable, Equatable {
        let kind: MigrationPreview.Part.Kind
        var chosen = 0
        var added = 0
        /// Here already, from an earlier import or because the same thing was added by hand.
        var present = 0
        /// There was no room for these.
        var left = 0
    }

    var parts: [Part]
    /// Chats that can be read, and continued once a provider for them is added and this is run again.
    var unmatched = 0
    var instructions = false

    subscript(_ kind: MigrationPreview.Part.Kind) -> Part {
        get { parts.first { $0.kind == kind } ?? Part(kind: kind) }
        set { parts.firstIndex { $0.kind == kind }.map { parts[$0] = newValue } ?? parts.append(newValue) }
    }
}

extension HomeStore {
    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
    private static func text(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
    private static func handoffName(_ person: UUID) -> String { "handoff/" + person.uuidString }

    /// The same thing gets the same ID each time it comes in, so an import that stopped halfway, or is repeated, adds only
    /// what isn't here. Each person's IDs are their own, because some of them are shared by the whole home.
    static func imported(_ id: UUID, for person: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("localGPT/import/1 \(person.uuidString) \(id.uuidString)".utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    /// Schedules that localGPT.app may still be running. Call it inside `locked`.
    func awaitingHandoff(of person: UUID) throws -> Set<UUID> { try saved(Set<UUID>.self, Self.handoffName(person)) ?? [] }

    /// Call it inside a transaction.
    func endHandoff(of schedule: UUID, for person: UUID, _ state: DigestSchedule.State, processed: Date?) throws {
        try save(try awaitingHandoff(of: person).subtracting([schedule]), Self.handoffName(person))
        try db.execute("UPDATE schedule SET state = ?, processed = \(processed == nil ? "NULL" : "?") WHERE id = ?",
                       [.text(state.rawValue)] + (processed.map { [.int(Self.seconds($0))] } ?? []) + [.text(schedule.uuidString)])
    }

    func desktopSchedules(_ source: DesktopSource) throws -> [DesktopContents.Schedule] { try reading(source) { $0.contents.schedules } }

    func migrationContents(_ source: DesktopSource) throws -> MigrationContents {
        try reading(source) { reader in
            let found = reader.contents
            func items(_ isFact: Bool) -> [MigrationContents.Entry] { found.items.filter { ($0.kind == "fact") == isFact }.map { .init(id: $0.id, title: $0.title) } }
            return MigrationContents(chats: found.chats.map { .init(id: $0.id, title: $0.title) }, files: items(false), facts: items(true),
                                     digests: found.digests.map { .init(id: $0.id, title: $0.name) }, instructions: found.instructions)
        }
    }

    private func reading<T>(_ source: DesktopSource, _ body: (DesktopReader) throws -> T) throws -> T {
        let scratch = try Self.scratchFolder(in: folder)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try body(try DesktopReader(folder: source.folder, key: source.key, scratch: scratch))
    }

    /// Adds the chosen things to `person`'s own. It changes nothing that is there already and never writes to
    /// localGPT.app's folder. The parts are saved one after another, files first, so running it again completes one that
    /// was interrupted. `check` runs after the reading, which can take a while.
    func migrate(_ source: DesktopSource, _ choice: MigrationChoice, for person: Account, check: () throws -> Void = {}) throws -> MigrationResult {
        try reading(source) { reader in
            let found = reader.contents
            func chosen<T>(_ all: [T], _ ids: [UUID]?, _ id: (T) -> UUID) throws -> [T] {
                guard let ids else { return all }
                let some = all.filter { ids.contains(id($0)) }
                guard some.count == Set(ids).count else { throw HomeError.busy("localGPT.app’s data has changed. Reload the page and choose again.") }
                return some
            }
            let chats = try chosen(found.chats, choice.chats, \.id), digests = try chosen(found.digests, choice.digests, \.id)
            // What a chat or a digest is about comes along with it.
            let linked = Set(chats.flatMap(\.files) + digests.flatMap(\.files))
            let picked = Set(try chosen(found.items.filter { $0.kind != "fact" }, choice.files, \.id).map(\.id)
                + chosen(found.items.filter { $0.kind == "fact" }, choice.facts, \.id).map(\.id))
            let items = found.items.filter { picked.contains($0.id) || linked.contains($0.id) }
            try check()

            var result = MigrationResult(parts: [.chats, .files, .facts, .digests, .schedules, .results].map { .init(kind: $0) })
            let places = try add(items, from: reader, for: person.id, to: &result)
            try add(chats, places, Dictionary(found.items.map { ($0.id, $0.fingerprint) }, uniquingKeysWith: { first, _ in first }), lastSaved: reader.lastSaved, for: person, to: &result)
            var results: [Int] = []
            try db.locked {
                try db.transaction {
                    let homes = try add(digests, places, for: person.id, to: &result)
                    if choice.schedules != false { results = try addSchedules(found, homes, places, for: person.id, to: &result) }
                    if choice.instructions == true, let text = found.instructions {
                        try set("instructions", to: text)
                        result.instructions = true
                    }
                }
            }
            // localGPT.app made these, so they aren't news, also when they are from after this home was upgraded.
            if !results.isEmpty {
                try self.chats(of: person).open(results.map { (.digest, $0) }, existing: [
                    .digest: Set(try runs(of: person.id).map(\.id)), .question: Set(try taskRuns(of: person.id).map(\.id))
                ])
            }
            return result
        }
    }

    /// Where a source is in Home. One that is gone gets a place where nothing is, so its chats and digests say so.
    private typealias Places = (UUID) -> UUID

    private func add(_ items: [DesktopContents.Item], from reader: DesktopReader, for person: UUID, to result: inout MigrationResult) throws -> Places {
        let library = try library(of: person)
        let before = try library.entries()
        var places: [UUID: UUID] = [:], new: [(item: DesktopContents.Item, id: UUID)] = []
        for item in items {
            let id = Self.imported(item.id, for: person), kind = item.kind == "fact" ? MigrationPreview.Part.Kind.facts : .files
            // The same rules as in the preview: a file is its bytes, and a fact its name and words.
            func same(_ kind: String, _ title: String, _ fingerprint: String) -> Bool {
                fingerprint == item.fingerprint && (kind == "fact") == (item.kind == "fact") && (item.kind != "fact" || title == item.title)
            }
            result[kind].chosen += 1
            if let there = before.first(where: { $0.id == id }) ?? before.first(where: { same($0.kind, $0.title, $0.fingerprint) }) {
                places[item.id] = there.id
                result[kind].present += 1
            } else if let earlier = new.first(where: { same($0.item.kind, $0.item.title, $0.item.fingerprint) }) {
                places[item.id] = earlier.id
                result[kind].present += 1
            } else {
                places[item.id] = id
                new.append((item, id))
                result[kind].added += 1
            }
        }
        guard before.count + new.count <= HomeServer.fileCount,
              before.reduce(0, { $0 + $1.bytes }) + new.reduce(0, { $0 + $1.item.bytes }) <= HomeServer.libraryLimit else {
            throw HomeError.busy("There’s no room for all of these files. Choose fewer, or remove some that aren’t needed. Nothing was added.")
        }
        for (item, id) in new { try reader.copy(item.id, into: library, as: id) }
        return { places[$0] ?? Self.imported($0, for: person) }
    }

    private func add(_ chats: [DesktopContents.Chat], _ places: Places, _ prints: [UUID: String], lastSaved: Date, for person: Account, to result: inout MigrationResult) throws {
        let store = try self.chats(of: person), providers = try providers()
        let said = Set(try store.chats().map { try store.messages(in: $0.id).filter { !$0.text.isEmpty }.map { [$0.role, $0.text] } })
        var seen = said
        try store.db.locked {
            try store.db.transaction {
                for (position, chat) in chats.enumerated() {
                    let id = Self.imported(chat.id, for: person.id), (service, name): (UUID?, String)
                    switch chat.service {
                    case .openAI: (service, name) = (providers.first { $0.kind == .openAI }?.id, "OpenAI")
                    case .nvidia: (service, name) = (providers.first { NvidiaCatalog.covers($0.address) }?.id, "NVIDIA")
                    case .demo: (service, name) = (nil, "Offline demo")
                    }
                    // Nothing answers for this one, so the chat can only be read.
                    let nobody = Self.imported(chat.service.placeholder, for: person.id)
                    result[.chats].chosen += 1
                    if service == nil { result.unmatched += 1 }
                    if try !store.db.rows("SELECT 1 FROM chat WHERE id = ?", [.text(id.uuidString)], read: { _ in true }).isEmpty {
                        result[.chats].present += 1
                        if let service {
                            try store.db.execute("UPDATE chat SET provider_id = ?, provider_name = ? WHERE id = ? AND provider_id = ?",
                                                 [.text(service.uuidString), .text(providers.first { $0.id == service }?.name ?? name), .text(id.uuidString), .text(nobody.uuidString)])
                        }
                        continue
                    }
                    guard seen.insert(chat.lines.map { [$0.kind == .answer ? "assistant" : "user", $0.text] }).inserted else {
                        result[.chats].present += 1
                        continue
                    }
                    // The app kept only their order, newest first, so they stand together at the time it last saved.
                    let at = Self.seconds(lastSaved) - position
                    try store.db.execute("INSERT INTO chat(id, title, provider_id, provider_name, model, updated, files) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                         [.text(id.uuidString), .text(chat.title), .text((service ?? nobody).uuidString),
                                          .text(providers.first { $0.id == service }?.name ?? name), .text(chat.model), .int(at), .text(try Self.text(chat.files.map(places)))])
                    try save(chat, as: id, places, prints, at: at, in: store)
                    result[.chats].added += 1
                }
            }
        }
    }

    /// Call it inside a transaction of the person's chats.
    private func save(_ chat: DesktopContents.Chat, as id: UUID, _ places: Places, _ prints: [UUID: String], at: Int, in store: ChatStore) throws {
        func insert(_ role: String, _ text: String, _ state: ChatMessage.State = .done, note: String = "", references: [Reference] = []) throws {
            // With the source as it was there. If it was corrected in Home since, the page says that it has changed.
            let citations = references.map { Citation(reference: $0.moved(to: places($0.sourceID)), fingerprint: prints[$0.sourceID] ?? "") }
            try store.db.execute("""
            INSERT INTO message(chat_id, role, text, state, note, input_tokens, output_tokens, created, citations) VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?)
            """, [.text(id.uuidString), .text(role), .text(text), .text(state.rawValue), .text(note), .int(at), .text(citations.isEmpty ? "" : try Self.text(citations))])
        }
        for (number, line) in chat.lines.enumerated() {
            guard line.kind != .answer else {
                try insert("assistant", line.text, references: line.references)
                continue
            }
            try insert("user", line.text)
            // Every question in Home has a reply under it, so this one says what became of it.
            if number + 1 == chat.lines.count || chat.lines[number + 1].kind != .answer {
                try insert("assistant", "", .failed, note: "This question had no answer in localGPT.app. It wasn’t sent again.")
            }
        }
    }

    /// Returns where each digest is in Home. Call it inside a transaction.
    private func add(_ digests: [DesktopContents.Digest], _ places: Places, for person: UUID, to result: inout MigrationResult) throws -> [UUID: UUID] {
        var there = try db.rows("SELECT id, name, files FROM digest WHERE account_id = ?", [.text(person.uuidString)]) {
            (id: try $0.uuid(0), name: $0.text(1), files: Set(try JSONDecoder().decode([UUID].self, from: $0.data(2))))
        }
        var homes: [UUID: UUID] = [:]
        for digest in digests {
            let id = Self.imported(digest.id, for: person), files = digest.files.map(places)
            result[.digests].chosen += 1
            if let same = there.first(where: { $0.id == id }) ?? there.first(where: { $0.name == digest.name && $0.files == Set(files) }) {
                homes[digest.id] = same.id
                result[.digests].present += 1
            } else if there.count >= Self.digestCount {
                result[.digests].left += 1
            } else {
                try db.execute("INSERT INTO digest VALUES (?, ?, ?, ?)", [.text(id.uuidString), .text(person.uuidString), .text(digest.name), .text(try Self.text(files))])
                there.append((id, digest.name, Set(files)))
                homes[digest.id] = id
                result[.digests].added += 1
            }
        }
        return homes
    }

    /// Call it inside a transaction.
    private func addSchedules(_ found: DesktopContents, _ digests: [UUID: UUID], _ places: Places, for person: UUID, to result: inout MigrationResult) throws -> [Int] {
        let mine = Set(try schedulesInHome(of: person)), files = Dictionary(uniqueKeysWithValues: found.digests.map { ($0.id, $0.files.map(places)) })
        var count = mine.count, waiting = try awaitingHandoff(of: person), known: [UUID: DesktopContents.Schedule] = [:]
        // The one still in use comes first in case there is no room for all.
        for schedule in found.schedules.filter({ digests[$0.digest] != nil }).sorted(by: { $0.isCurrent && !$1.isCurrent }) {
            let id = Self.imported(schedule.id, for: person)
            result[.schedules].chosen += 1
            if mine.contains(id) {
                known[schedule.id] = schedule
                result[.schedules].present += 1
                continue
            }
            guard count < Self.scheduleCount, let digest = digests[schedule.digest] else { result[.schedules].left += 1; continue }
            let last = found.runs.filter { $0.schedule == schedule.id }.map(\.due).max()
            // The app may still be running it, so it can't be turned on here until that is settled (#52).
            let state: DigestSchedule.State = !schedule.isCurrent ? .stopped : !schedule.timing.repeats && last != nil ? .done : .paused
            if state == .paused { waiting.insert(id) }
            try db.execute("INSERT INTO schedule VALUES (?, ?, ?, ?, \(last == nil ? "NULL" : "?"), ?)",
                           [.text(id.uuidString), .text(digest.uuidString), .text(try Self.text(schedule.timing)), .int(Self.seconds(schedule.first))]
                               + (last.map { [.int(Self.seconds($0))] } ?? []) + [.text(state.rawValue)])
            known[schedule.id] = schedule
            count += 1
            result[.schedules].added += 1
        }
        try save(waiting, Self.handoffName(person))

        // Results are listed and dropped by their number, so older ones get numbers below those that are here.
        let numbers = try db.rows("SELECT coalesce(min(id), 1), count(*) FROM run WHERE account_id = ?", [.text(person.uuidString)]) { ($0.int(0), $0.int(1)) }[0]
        var added: [Int] = [], next = min(try db.rows("SELECT coalesce(min(id), 1) FROM run") { $0.int(0) }[0], numbers.0) - 1, room = Self.runCount - numbers.1
        for run in found.runs.filter({ known[$0.schedule] != nil }).sorted(by: { $0.due > $1.due }) {
            let schedule = Self.imported(run.schedule, for: person), due = Self.seconds(run.due)
            result[.results].chosen += 1
            guard try db.rows("SELECT 1 FROM run WHERE schedule_id = ? AND due = ?", [.text(schedule.uuidString), .int(due)], read: { _ in true }).isEmpty else {
                result[.results].present += 1
                continue
            }
            guard room > 0 else { result[.results].left += 1; continue }
            try db.execute("INSERT INTO run(id, account_id, schedule_id, name, due, finished, files, citations, problem) VALUES (?, ?, ?, ?, ?, ?, ?, ?, '')",
                           [.int(next), .text(person.uuidString), .text(schedule.uuidString), .text(run.name), .int(due), .int(due),
                            .text(try Self.text(known[run.schedule].flatMap { files[$0.digest] } ?? [])),
                            .text(try Self.text(run.citations.map { $0.moved(to: places($0.sourceID)) }))])
            added.append(next)
            next -= 1
            room -= 1
            result[.results].added += 1
        }
        return added
    }

    /// Call it inside `locked`.
    private func schedulesInHome(of person: UUID) throws -> [UUID] {
        try db.rows("SELECT s.id FROM schedule s JOIN digest d ON d.id = s.digest_id WHERE d.account_id = ?", [.text(person.uuidString)]) { try $0.uuid(0) }
    }
}

private extension DesktopContents.Chat.Service {
    /// Stands for a provider that isn't in this home. No provider has this ID.
    var placeholder: UUID {
        let last: UInt8 = self == .openAI ? 1 : self == .nvidia ? 2 : 3
        return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, last))
    }
}

extension HomeServer {
    /// Neither answer is given to anyone but the owner, and neither app offers it yet, because none names a source.
    func addMigrationImport(to router: Router<BasicRequestContext>) {
        @Sendable func reading<T>(_ request: Request, _ body: (DesktopSource, Account) throws -> T) throws -> T {
            let owner = try self.owner(request)
            guard let desktop else { throw HomeError.missing("There is nothing to move from localGPT.app here.") }
            do { return try body(desktop, owner) } catch let error as DesktopReadError { throw HomeError.invalid(error.localizedDescription) }
        }
        router.post("/api/migration/contents") { request, _ in
            let contents = try reading(request) { desktop, _ in try self.store.migrationContents(desktop) }
            _ = try self.owner(request)
            return try Self.json(contents)
        }
        router.post("/api/migration/import") { request, _ in
            _ = try self.owner(request)
            let choice = try await Self.body(MigrationChoice.self, request)
            return try Self.json(try reading(request) { desktop, owner in
                try self.store.migrate(desktop, choice, for: owner) {
                    guard try self.owner(request).id == owner.id else { throw HomeError.notYours }
                }
            })
        }
    }
}
