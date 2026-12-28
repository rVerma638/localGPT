import CryptoKit
import Foundation

/// Why localGPT.app's data can't be read. The words never include a title, a message or a path.
package enum DesktopReadError: LocalizedError, Equatable {
    case nothing, key, newer, damaged, inUse, disk

    package var errorDescription: String? {
        switch self {
        case .nothing: return "There is no localGPT.app data in this folder. Choose the folder that holds history.v1.enc."
        case .key: return "This key doesn’t open the localGPT.app data, or the history file is damaged. Use the key from the Mac and account the data comes from. Nothing was changed."
        case .newer: return "This data was saved by a version of localGPT.app that this app doesn’t know, so nothing was read. Update localGPT Home, then try again."
        case .damaged: return "Part of the localGPT.app data is damaged, so nothing was read. Try a backup copy of the folder. Nothing was changed."
        case .inUse: return "localGPT.app changed its data while it was being read. Quit localGPT.app, wait for scheduled digests to finish, then try again."
        case .disk: return "The localGPT.app data couldn’t be read. Check that this app may open the folder and that there is enough free space."
        }
    }
}

/// Everything found in localGPT.app's data, named after what it becomes in Home. Reading it changes nothing and starts nothing.
package struct DesktopContents: Equatable, Sendable {
    /// Becomes a chat. The app kept no dates, only the order.
    package struct Chat: Equatable, Sendable {
        package enum Service: Equatable, Sendable { case openAI, nvidia, demo }

        package struct Line: Equatable, Sendable {
            package enum Kind: Equatable, Sendable {
                case question, answer
                /// It never got an answer, and must not be sent by itself.
                case unanswered
            }

            package let id: UUID
            package let kind: Kind
            package let text: String
            package let references: [Reference]
        }

        package let id: UUID
        package let title: String
        package let service: Service
        package let model: String
        package let lines: [Line]
        /// The files and facts it was about, including any that are gone.
        package let files: [UUID]
    }

    /// Becomes a private file or fact. Its bytes come from `DesktopReader.original(of:)`.
    package struct Item: Equatable, Sendable {
        package let id: UUID
        /// The same kinds as in Home's libraries: note, fact, text or pdf.
        package let kind: String
        package let title: String
        package let fingerprint: String
        package let bytes: Int
    }

    /// Becomes a digest.
    package struct Digest: Equatable, Sendable {
        package let id: UUID
        package let name: String
        package let files: [UUID]
    }

    /// Becomes a schedule, which has to start paused, because localGPT.app may still be running it.
    package struct Schedule: Equatable, Sendable {
        package let id: UUID
        package let digest: UUID
        package let timing: ScheduleTiming
        package let first: Date
        /// False for one that was stopped or replaced.
        package let isCurrent: Bool
    }

    /// Becomes a result in Activity.
    package struct Run: Equatable, Sendable {
        package let schedule: UUID
        package let name: String
        package let due: Date
        package let citations: [KnowledgeMatch]
    }

    /// Something the person should know before moving. Only counts, so it can be shown to anyone and logged.
    package enum Problem: Equatable, Sendable {
        case libraryMissing
        case chatsWithoutFiles(Int), digestsWithoutFiles(Int), chatsAboutResults(Int)
        case unanswered(Int), replyWaiting, unreadableResults(Int), differentCopies(Int)

        package var message: String {
            func many(_ count: Int, _ one: String, _ more: String) -> String { count == 1 ? "1 \(one)" : "\(count) \(more)" }
            switch self {
            case .libraryMissing: return "The file library.v1.db is missing, so there are no files or facts to move. Put it back beside history.v1.enc and read again, or add the files again in Home."
            case .chatsWithoutFiles(let count): return many(count, "chat uses a file or fact that is", "chats use files or facts that are") + " gone. They can be moved to read, but not continued."
            case .digestsWithoutFiles(let count): return many(count, "digest covers a text that is", "digests cover texts that are") + " gone. Choose other texts for them after the move."
            case .chatsAboutResults(let count): return many(count, "chat is", "chats are") + " about a digest result, which Home can’t attach to a chat. The words are kept."
            case .unanswered(let count): return many(count, "question never got an answer. It is", "questions never got an answer. They are") + " kept and won’t be sent."
            case .replyWaiting: return "A reply was still in progress. Open localGPT.app once so it can save the reply, quit it, then read again."
            case .unreadableResults(let count): return many(count, "digest result", "digest results") + " couldn’t be read and will be left out."
            case .differentCopies(let count): return many(count, "text differs", "texts differ") + " between the history and the library. The library’s copy is used."
            }
        }
    }

    package let chats: [Chat]
    package let items: [Item]
    package let digests: [Digest]
    package let schedules: [Schedule]
    package let runs: [Run]
    /// Nil when the standard instructions were in use.
    package let instructions: String?
    package let problems: [Problem]
}

/// Reads the data of localGPT.app from a folder and a key that the caller names. It never looks for the real ones, never
/// asks the Keychain, and never reads provider keys, which are not in the folder.
///
/// It writes nothing in that folder. A database can't be opened without the chance of a write, so the library is opened
/// from an encrypted copy, which goes away with this object.
package final class DesktopReader {
    package let contents: DesktopContents
    /// When the app last saved its history. The app kept no other date for its chats.
    package let lastSaved: Date
    private let copy: URL
    private let library: Library?
    /// Texts that earlier versions kept in the history itself.
    private let earlier: [UUID: KnowledgeSource]

    private static let history = "history.v1.enc"
    private static let database = "library.v1.db"

    /// `scratch` is an existing folder for the copy. It must not be the folder that is read. `reading` lets
    /// tests act before the last check.
    package init(folder: URL, key: Data, scratch: URL, reading: () throws -> Void = {}) throws {
        guard key.count == 32 else { throw DesktopReadError.key }
        let copy = scratch.appendingPathComponent("desktop-" + UUID().uuidString, isDirectory: true)
        do {
            let before = try Self.state(of: folder)
            try Self.checkVersions(before.keys)
            let saved = before[Self.history] == nil ? nil : try Self.open(folder.appendingPathComponent(Self.history), key)
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            library = before[Self.database] == nil ? nil : try Self.library(in: folder, copy: copy, key: key)
            guard saved != nil || library != nil else { throw DesktopReadError.nothing }
            (contents, earlier) = try Self.gather(saved, library, folder)
            try reading()
            guard try Self.state(of: folder) == before else { throw DesktopReadError.inUse }
            self.copy = copy
            lastSaved = before[Self.history]?.changed ?? before[Self.database]?.changed ?? Date()
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw Self.plain(error)
        }
    }

    deinit { try? FileManager.default.removeItem(at: copy) }

    /// The bytes that were imported or typed in.
    package func original(of id: UUID) throws -> Data {
        do {
            if let library, try library.entries().contains(where: { $0.id == id }) { return try library.original(of: id) }
            guard let source = earlier[id] else { throw LibraryError.missing }
            return Data(source.text.utf8)
        } catch { throw Self.plain(error) }
    }

    /// Copies one item into a library of Home, under the ID it has there.
    package func copy(_ id: UUID, into other: Library, as new: UUID) throws {
        do {
            if let library, try library.entries().contains(where: { $0.id == id }) { return try other.copy(id, from: library, as: new) }
            guard let source = earlier[id] else { throw LibraryError.missing }
            if try !other.entries().contains(where: { $0.id == new }) { try other.add(source.keeping(new)) }
        } catch { throw Self.plain(error) }
    }

    /// Other errors can carry a path or a piece of the data.
    private static func plain(_ error: any Error) -> DesktopReadError {
        switch error {
        case let error as DesktopReadError: return error
        case LibraryError.newer: return .newer
        case LibraryError.unreadable: return .key
        case LibraryError.full: return .disk
        case is LibraryError, is DecodingError, is CryptoKitError: return .damaged
        default: return .disk
        }
    }

    // MARK: Files

    /// What would show that a file was changed or replaced.
    private struct Stamp: Equatable {
        let size: Int
        let changed: Date?
        let number: Int
    }

    private static func state(of folder: URL) throws -> [String: Stamp] {
        var names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let digests = folder.appendingPathComponent("Digests").path
        if names.contains("Digests") { names += try FileManager.default.subpathsOfDirectory(atPath: digests).map { "Digests/" + $0 } }
        // A job's own folder comes and goes. The history says whether one is waiting.
        return try Dictionary(uniqueKeysWithValues: names.filter { $0 != "Jobs" }.map { name in
            let found = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return (name, Stamp(size: (found[.size] as? NSNumber)?.intValue ?? 0, changed: found[.modificationDate] as? Date,
                                number: (found[.systemFileNumber] as? NSNumber)?.intValue ?? 0))
        })
    }

    /// A later version would use another name for a new format.
    private static func checkVersions(_ names: some Sequence<String>) throws {
        for name in names where name != history && name.range(of: #"^(history|library)\.v[0-9]+\."#, options: .regularExpression) != nil {
            guard name.hasPrefix(database) else { throw DesktopReadError.newer }
        }
    }

    private static func open(_ file: URL, _ key: Data) throws -> Saved {
        let bytes = try Data(contentsOf: file)
        guard let box = try? AES.GCM.SealedBox(combined: bytes),
              let data = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data("localGPT/history/v1".utf8)) else {
            throw DesktopReadError.key
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DesktopReadError.damaged }
        // Each version that adds something also renames the field that holds the model, so that earlier ones stop.
        // An unknown field therefore means a later version, and leaving it out would lose data.
        guard Set(object.keys).isSubset(of: Saved.known) else { throw DesktopReadError.newer }
        guard !Saved.markers.isDisjoint(with: object.keys) else { throw DesktopReadError.damaged }
        return try JSONDecoder().decode(Saved.self, from: data)
    }

    private static func library(in folder: URL, copy: URL, key: Data) throws -> Library {
        // With an unfinished write's journal, the copy recovers as the original would.
        for name in [database, database + "-journal"] where FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: copy.appendingPathComponent(name))
        }
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), info: Data("localGPT/library/v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
        let file = copy.appendingPathComponent(database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // An empty file would otherwise turn into a new library.
        let version = try CipherDatabase(file: file, key: derived).rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version > 0 else { throw DesktopReadError.damaged }
        return try Library(file: file, key: derived)
    }

    // MARK: Contents

    /// The history file, from the first version to the last. Conversations and timings use the app's own types.
    private struct Saved: Decodable {
        struct Action: Decodable {
            let id: UUID
            let name: String
            let sourceIDs: Set<UUID>
        }

        struct Ticket: Decodable {
            let id: UUID
            let action: Action
            let timing: ScheduleTiming
            let first: Date
            let secret: Data

            private enum Keys: String, CodingKey { case id, action, timing, first, secret, week, sourceIDs }

            private struct Week: Decodable {
                let weekday: Int
                let hour: Int
                let minute: Int
                let zoneID: String
            }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: Keys.self)
                id = try values.decode(UUID.self, forKey: .id)
                first = try values.decode(Date.self, forKey: .first)
                secret = try values.decode(Data.self, forKey: .secret)
                if values.contains(.timing) {
                    timing = try values.decode(ScheduleTiming.self, forKey: .timing)
                    action = try values.decode(Action.self, forKey: .action)
                } else {
                    // The first schedules were weekly and had no digest of their own.
                    let week = try values.decode(Week.self, forKey: .week)
                    timing = .weekly(weekday: week.weekday, hour: week.hour, minute: week.minute, zoneID: week.zoneID)
                    action = Action(id: id, name: "Digest", sourceIDs: try values.decode(Set<UUID>.self, forKey: .sourceIDs))
                }
            }
        }

        struct Job: Decodable {}

        static let markers: Set<String> = ["model", "defaultModel", "scheduleModel", "actionModel", "referenceModel", "instructionsModel", "libraryModel"]
        static let known = markers.union(["chats", "adminInstructions", "actions", "digest", "previousDigests", "job", "sources"])

        let chats: [Conversation]
        let libraryModel: String?
        let adminInstructions: String?
        let actions: [Action]?
        let digest: Ticket?
        let previousDigests: [Ticket]?
        let job: Job?
        let sources: [KnowledgeSource]?
    }

    private struct Report: Decodable {
        let due: Date
        let citations: [KnowledgeMatch]
    }

    private static func fingerprint(_ bytes: Data) -> String { SHA256.hash(data: bytes).description }

    private static func gather(_ saved: Saved?, _ library: Library?, _ folder: URL) throws -> (DesktopContents, [UUID: KnowledgeSource]) {
        var problems: [DesktopContents.Problem] = []
        func note(_ count: Int, _ problem: (Int) -> DesktopContents.Problem) { if count > 0 { problems.append(problem(count)) } }
        if saved?.libraryModel != nil, library == nil { problems.append(.libraryMissing) }

        var items = try library?.entries().map {
            DesktopContents.Item(id: $0.id, kind: $0.kind, title: $0.title, fingerprint: $0.fingerprint, bytes: $0.bytes)
        } ?? []
        for item in items { guard try fingerprint(library!.original(of: item.id)) == item.fingerprint else { throw DesktopReadError.damaged } }
        var earlier: [UUID: KnowledgeSource] = [:], different = 0
        for source in saved?.sources ?? [] {
            let bytes = Data(source.text.utf8)
            guard fingerprint(bytes) == source.fingerprint else { throw DesktopReadError.damaged }
            if let item = items.first(where: { $0.id == source.id }) {
                if item.fingerprint != source.fingerprint || item.title != source.title { different += 1 }
            } else {
                earlier[source.id] = source
                items.append(.init(id: source.id, kind: source.kind.rawValue, title: source.title, fingerprint: source.fingerprint, bytes: bytes.count))
            }
        }
        note(different) { .differentCopies($0) }
        let present = Set(items.map(\.id))

        let chats = try (saved?.chats ?? []).map(chat)
        note(chats.filter { !present.isSuperset(of: $0.files) }.count) { .chatsWithoutFiles($0) }
        note((saved?.chats ?? []).filter { if case .digest = $0.workspace { return true } else { return false } }.count) { .chatsAboutResults($0) }
        note(chats.reduce(0) { $0 + $1.lines.filter { $0.kind == .unanswered }.count }) { .unanswered($0) }
        if saved?.job != nil { problems.append(.replyWaiting) }

        let tickets = (saved?.digest.map { [$0] } ?? []) + (saved?.previousDigests ?? [])
        // Before digests could be saved by name, each schedule had one of its own.
        var digests: [DesktopContents.Digest] = []
        for action in (saved?.actions ?? []) + tickets.map(\.action) where !digests.contains(where: { $0.id == action.id }) {
            digests.append(.init(id: action.id, name: action.name, files: action.sourceIDs.sorted { $0.uuidString < $1.uuidString }))
        }
        note(digests.filter { !present.isSuperset(of: $0.files) }.count) { .digestsWithoutFiles($0) }

        var runs: [DesktopContents.Run] = [], unreadable = 0
        let schedules = try tickets.map { ticket in
            let place = folder.appendingPathComponent("Digests/" + ticket.id.uuidString, isDirectory: true)
            let names = FileManager.default.fileExists(atPath: place.path) ? try FileManager.default.contentsOfDirectory(atPath: place.path) : []
            for name in names.sorted() where name.hasSuffix(".receipt") {
                guard let report = try? report(place.appendingPathComponent(name), ticket) else { unreadable += 1; continue }
                runs.append(.init(schedule: ticket.id, name: ticket.action.name, due: report.due, citations: report.citations))
            }
            return DesktopContents.Schedule(id: ticket.id, digest: ticket.action.id, timing: ticket.timing, first: ticket.first,
                                            isCurrent: ticket.id == saved?.digest?.id && !names.contains("stopped"))
        }
        note(unreadable) { .unreadableResults($0) }
        return (DesktopContents(chats: chats, items: items, digests: digests, schedules: schedules, runs: runs.sorted { $0.due < $1.due },
                                instructions: saved?.adminInstructions, problems: problems), earlier)
    }

    private static func chat(_ saved: Conversation) throws -> DesktopContents.Chat {
        let files: [UUID]
        switch saved.workspace {
        case .note(let id): files = [id]
        case .library(let ids): files = ids.sorted { $0.uuidString < $1.uuidString }
        case .digest, nil: files = []
        }
        return .init(id: saved.id, title: saved.title, service: saved.mode == .openAI ? .openAI : saved.mode == .nvidia ? .nvidia : .demo,
                     model: saved.model, lines: try saved.messages.map { message in
            let kinds: [String: DesktopContents.Chat.Line.Kind] = ["user": .question, "assistant": .answer, "interrupted": .unanswered]
            guard let kind = kinds[message.role] else { throw DesktopReadError.newer }
            return .init(id: message.id, kind: kind, text: message.text, references: message.references ?? [])
        }, files: files)
    }

    /// Each result is sealed with its schedule's own secret and bound to its name.
    private static func report(_ file: URL, _ ticket: Saved.Ticket) throws -> Report {
        let name = file.lastPathComponent
        let box = try AES.GCM.SealedBox(combined: try Data(contentsOf: file))
        let data = try AES.GCM.open(box, using: SymmetricKey(data: ticket.secret), authenticating: Data("localGPT/digest/v1/\(ticket.id)/\(name)".utf8))
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard name == String(report.due.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + ".receipt",
              report.citations.allSatisfy({ ticket.action.sourceIDs.contains($0.sourceID) }) else { throw DesktopReadError.damaged }
        return report
    }
}
