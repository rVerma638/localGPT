import ChatCore
import Foundation
import Hummingbird

/// Where localGPT.app's data is. Neither app sets this yet, so only tests with invented data can see the preview.
public struct DesktopSource: Sendable {
    let folder: URL
    let key: Data

    public init(folder: URL, key: Data) { (self.folder, self.key) = (folder, key) }
}

/// What moving localGPT.app's data into Home would do. It holds only counts and fixed words, never a title, text, ID,
/// path or key.
struct MigrationPreview: Encodable, Equatable {
    struct Part: Encodable, Equatable {
        enum Kind: String, Encodable { case chats, files, facts, digests, schedules, results }

        let kind: Kind
        let found: Int
        /// Already with this person, or twice in the app's own data. A move would leave these out.
        var duplicates = 0
    }

    /// Chats to read only, until a provider for them is added.
    struct Unmatched: Encodable, Equatable {
        let service: String
        let chats: Int
    }

    let parts: [Part]
    let unmatched: [Unmatched]
    let hasInstructions: Bool
    let problems: [String]
}

extension HomeStore {
    /// Reads both sides and changes neither. The comparison is with what `person` has, and with no one else's things.
    func preview(_ source: DesktopSource, for person: Account) throws -> MigrationPreview {
        let scratch = try Self.scratchFolder(in: folder)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let found = try DesktopReader(folder: source.folder, key: source.key, scratch: scratch).contents

        /// Counts what is there already, and what comes a second time.
        func duplicates<T: Hashable>(_ values: [T], _ present: [T]) -> Int {
            var seen = Set(present)
            return values.filter { !seen.insert($0).inserted }.count
        }
        let entries = try library(of: person.id).entries(), chats = try chats(of: person)
        let items = duplicates(found.items.filter { $0.kind != "fact" }.map(\.fingerprint), entries.filter { $0.kind != "fact" }.map(\.fingerprint))
        let facts = duplicates(found.items.filter { $0.kind == "fact" }.map { [$0.title, $0.fingerprint] },
                               entries.filter { $0.kind == "fact" }.map { [$0.title, $0.fingerprint] })
        // Chats have no mark that both apps know, so they are the same when the same was said in the same order.
        let said = try chats.chats().map { try chats.messages(in: $0.id).filter { !$0.text.isEmpty }.map { [$0.role, $0.text] } }
        let texts = found.chats.map { $0.lines.map { [$0.kind == .answer ? "assistant" : "user", $0.text] } }
        // A digest is the same with the same name and texts.
        let prints = Dictionary((found.items.map { ($0.id, $0.fingerprint) }) + entries.map { ($0.id, $0.fingerprint) }, uniquingKeysWith: { first, _ in first })
        func digest(_ name: String, _ files: [UUID]) -> [String] { [name] + files.map { prints[$0] ?? $0.uuidString }.sorted() }
        let digests = duplicates(found.digests.map { digest($0.name, $0.files) }, try self.digests(of: person.id).map { digest($0.name, $0.files) })

        let providers = try providers()
        let services: [(DesktopContents.Chat.Service, String, Bool)] = [
            (.openAI, "OpenAI", providers.contains { $0.kind == .openAI }),
            (.nvidia, "NVIDIA", providers.contains { NvidiaCatalog.covers($0.address) }),
            (.demo, "the offline demo", false)
        ]
        return MigrationPreview(parts: [
            .init(kind: .chats, found: texts.count, duplicates: duplicates(texts, said)),
            .init(kind: .files, found: found.items.filter { $0.kind != "fact" }.count, duplicates: items),
            .init(kind: .facts, found: found.items.filter { $0.kind == "fact" }.count, duplicates: facts),
            .init(kind: .digests, found: found.digests.count, duplicates: digests),
            .init(kind: .schedules, found: found.schedules.count), .init(kind: .results, found: found.runs.count)
        ], unmatched: services.compactMap { service, name, isReady in
            let count = found.chats.filter { $0.service == service }.count
            return isReady || count == 0 ? nil : .init(service: name, chats: count)
        }, hasInstructions: found.instructions != nil, problems: found.problems.map(\.message))
    }
}

extension HomeServer {
    /// No request can name a folder or a key. They come only from whoever starts the server.
    func addMigration(to router: Router<BasicRequestContext>) {
        router.get("/api/migration") { request, _ in
            _ = try self.owner(request)
            return try Self.json(["available": self.desktop != nil])
        }
        router.post("/api/migration/preview") { request, _ in
            let owner = try self.owner(request)
            guard let desktop = self.desktop else { throw HomeError.missing("There is nothing to move from localGPT.app here.") }
            do {
                let preview = try self.store.preview(desktop, for: owner)
                // Reading can take a while, and the role may have changed meanwhile.
                guard try self.owner(request).id == owner.id else { throw HomeError.notYours }
                return try Self.json(preview)
            } catch let error as DesktopReadError {
                // Its words are safe to show, and hold nothing from the data.
                throw HomeError.invalid(error.localizedDescription)
            }
        }
    }
}
