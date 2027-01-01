import ChatCore
import CryptoKit
import Foundation

/// Which connectors the owner turned on, and each person's own links to them.
///
/// It has a file of its own. Backups leave that out, so a restored home starts with every connector off and nobody linked.
/// The file holds no token, only the random reference under which `ConnectionSecrets` keeps it.
final class Connections: @unchecked Sendable {
    static let file = "connections.v1.db"

    struct View: Encodable, Equatable {
        let id: String
        let name: String
        let enabled: Bool
        /// The rest is about the person who asks, never about someone else.
        let linked: Bool
        let accountLabel: String?
        let scopes: [String]
        let online: Bool
        /// What a model may use in this person's chats. Missing when there is nothing.
        var chatTools: [Tool]?

        struct Tool: Encodable, Equatable {
            let name: String
            let about: String
            let asks: Bool
        }

        /// Writes a missing label as null, as the contract says.
        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(id, forKey: .id)
            try box.encode(name, forKey: .name)
            try box.encode(enabled, forKey: .enabled)
            try box.encode(linked, forKey: .linked)
            try box.encode(accountLabel, forKey: .accountLabel)
            try box.encode(scopes, forKey: .scopes)
            try box.encode(online, forKey: .online)
            try box.encodeIfPresent(chatTools, forKey: .chatTools)
        }

        private enum CodingKeys: String, CodingKey { case id, name, enabled, linked, accountLabel, scopes, online, chatTools }
    }

    struct Reading: Encodable, Equatable {
        let accountLabel: String
        let entries: [ConnectorEntry]
        let readAt: Date
        /// False for what was read earlier, shown because the service can't be reached now.
        let current: Bool
    }

    private struct Link {
        let reference: String
        let label: String
        /// What each tool returned last, as JSON.
        let content: String
    }

    private struct Saved: Codable {
        let entries: [ConnectorEntry]
        let read: Int

        func isFresh(_ now: Date) -> Bool { TimeInterval(read) > now.timeIntervalSince1970 - Connections.keeping }
    }

    /// A service that the owner added. Nothing in it can be changed later, because people agreed to what it says.
    struct Definition: Encodable, Equatable {
        let id: String
        let name: String
        let kind: String
        let address: URL
        let tools: [String]
        /// What a model may use in chats.
        var chatTools: [ChatTool] = []
    }

    static let unknown = HomeError.missing("This connection isn’t part of this home.")
    static let off = HomeError.busy("This connection is turned off in this home. The owner can turn it on.")
    static let notLinked = HomeError.busy("Connect your account first.")
    static let ended = HomeError.busy("This connection was ended or turned off meanwhile. Nothing was shown.")
    static let refused = HomeError.busy("The service no longer accepts this connection. Connect your account again.")
    static let offline = HomeError.busy("The service can’t be reached right now. Try again later.")
    static let unusable = HomeError.busy("The service answered in a way that Home can’t use.")
    static let notAllowed = HomeError.invalid("Home can’t connect to this address.")
    static let noSecrets = HomeError.busy("This home has no safe place for a sign-in, so nothing was connected.")

    let db: CipherDatabase
    private let secrets: (any ConnectionSecrets)?
    /// Those that come with the app.
    private let connectors: [Connector]
    private let kinds: ConnectorKinds
    private let destinations: ConnectorDestinations
    /// For every service that the owner added.
    private let signIn: any ConnectorSignIn
    private let lock = NSLock()
    /// Services that couldn't be reached the last time someone used them.
    private var unreachable: Set<String> = []
    /// Reads under way, by the reference of their link.
    private var running: [String: [UUID: @Sendable () -> Void]] = [:]

    init(folder: URL, key: SymmetricKey, secrets: (any ConnectionSecrets)?, connectors: [Connector], kinds: ConnectorKinds = .standard,
         destinations: ConnectorDestinations = .none, signIn: any ConnectorSignIn = ExampleSignIn()) throws {
        (self.secrets, self.connectors, self.kinds, self.destinations, self.signIn) = (secrets, connectors, kinds, destinations, signIn)
        db = try HomeStore.open(folder.appendingPathComponent(Self.file), key: key, purpose: "connections")
        try db.locked {
            let version = try db.rows("PRAGMA user_version", read: { $0.int(0) }).first ?? 0
            guard version <= 3 else { throw LibraryError.newer }
            if version == 0 { try db.transaction {
                // A link is saved before its token, so a token that a crash left behind can always be found.
                try db.execute("""
                CREATE TABLE connector(id TEXT PRIMARY KEY NOT NULL, enabled INTEGER NOT NULL);
                CREATE TABLE link(
                    reference TEXT PRIMARY KEY NOT NULL, connector TEXT NOT NULL, person TEXT NOT NULL,
                    state TEXT NOT NULL CHECK(state IN ('pending', 'linked', 'ended')),
                    label TEXT NOT NULL DEFAULT '', content TEXT NOT NULL DEFAULT '', read INTEGER NOT NULL DEFAULT 0);
                CREATE UNIQUE INDEX one_link ON link(connector, person) WHERE state = 'linked';
                PRAGMA user_version = 1;
                """)
            } }
            if version < 2 { try db.transaction {
                // What was read before was saved in another form.
                try db.execute("""
                CREATE TABLE definition(
                    id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL,
                    address TEXT NOT NULL, tools TEXT NOT NULL);
                UPDATE link SET content = '', read = 0;
                PRAGMA user_version = 2;
                """)
            } }
            if version < 3 { try db.transaction {
                try db.execute("""
                CREATE TABLE chat_tools(definition TEXT PRIMARY KEY NOT NULL, tools TEXT NOT NULL);
                PRAGMA user_version = 3;
                """)
            } }
        }
    }

    /// A home without an owner has no links. What is left in the folder belongs to an earlier one, and so do its tokens.
    static func clear(in folder: URL, key: SymmetricKey, secrets: (any ConnectionSecrets)?) {
        let path = folder.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: path.path) else { return }
        if let old = try? Connections(folder: folder, key: key, secrets: secrets, connectors: []) { try? old.tidy { _ in false } }
        for name in [file, file + "-journal"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Ends the links of people who may not have any, and removes tokens that no link uses. Call it only at the start,
    /// while nothing else runs. A token that can't be removed now is tried again at the next start.
    func tidy(mayLink: (UUID) throws -> Bool) throws {
        let people = try db.locked { try db.rows("SELECT DISTINCT person FROM link WHERE state = 'linked'") { try $0.uuid(0) } }
        for person in people where try !mayLink(person) { _ = try end("person = ?", [.text(person.uuidString)]) }
        for reference in try db.locked({ try db.rows("SELECT reference FROM link WHERE state != 'linked'", read: { $0.text(0) }) }) { discard(reference) }
    }

    // MARK: Connectors

    private func all() throws -> [Connector] {
        connectors + (try definitions().map { Connector(id: $0.id, name: $0.name, scopes: $0.tools, adapter: try adapter($0.kind, $0.address), signIn: signIn, chatTools: $0.chatTools) })
    }

    private func connector(_ id: String) throws -> Connector {
        guard let found = try all().first(where: { $0.id == id }) else { throw Self.unknown }
        return found
    }

    /// A kind that this build doesn't know can be seen and removed, and does nothing.
    private func adapter(_ kind: String, _ address: URL) throws -> any ConnectorAdapter {
        kinds.all[kind]?(ConnectorTransport(address: address, destinations: destinations)) ?? MissingAdapter()
    }

    private struct MissingAdapter: ConnectorAdapter {
        func isOnline() async -> Bool { false }
        func tools() async throws -> [ConnectorTool] { throw ConnectorFailure.unusable }
        func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] { throw ConnectorFailure.unusable }
    }

    func name(of id: String) throws -> String { try connector(id).name }

    /// Call it inside `locked`.
    private func isOn(_ id: String) throws -> Bool {
        try db.rows("SELECT enabled FROM connector WHERE id = ?", [.text(id)]) { $0.int(0) == 1 }.first ?? false
    }

    /// Call it inside `locked`.
    private func link(_ id: String, of person: UUID) throws -> Link? {
        try db.rows("SELECT reference, label, content FROM link WHERE connector = ? AND person = ? AND state = 'linked'",
                    [.text(id), .text(person.uuidString)]) { Link(reference: $0.text(0), label: $0.text(1), content: $0.text(2)) }.first
    }

    func list(for person: UUID) async throws -> [View] {
        var views: [View] = []
        for connector in try all() {
            let online = await connector.adapter.isOnline() && !lock.withLock { unreachable.contains(connector.id) }
            views.append(try db.locked {
                let link = try link(connector.id, of: person)
                return View(id: connector.id, name: connector.name, enabled: try isOn(connector.id), linked: link != nil,
                            accountLabel: link?.label, scopes: connector.scopes + connector.chatTools.map(\.name).filter { !connector.scopes.contains($0) }, online: online,
                            chatTools: connector.chatTools.isEmpty ? nil : connector.chatTools.map { View.Tool(name: $0.name, about: $0.about, asks: $0.asks) })
            })
        }
        return views
    }

    /// Turning one off stops what it is doing and forgets what it read. Each person's link stays theirs, unused, until they
    /// end it or the connector is turned on again. Returns whether anything changed.
    func turn(_ id: String, on: Bool) throws -> Bool {
        _ = try connector(id)
        let (changed, links): (Bool, [String]) = try db.locked {
            try db.transaction {
                guard try isOn(id) != on else { return (false, []) }
                try db.execute("INSERT OR REPLACE INTO connector VALUES (?, ?)", [.text(id), .int(on ? 1 : 0)])
                guard !on else { return (true, []) }
                // Someone who is connecting right now has to begin again.
                try db.execute("UPDATE link SET state = 'ended' WHERE connector = ? AND state = 'pending'", [.text(id)])
                try db.execute("UPDATE link SET content = '', read = 0 WHERE connector = ?", [.text(id)])
                return (true, try db.rows("SELECT reference FROM link WHERE connector = ? AND state = 'linked'", [.text(id)]) { $0.text(0) })
            }
        }
        links.forEach(cancel)
        return changed
    }

    // MARK: Services the owner adds

    static let definitionLimit = 20

    func definitions() throws -> [Definition] {
        try db.locked {
            try db.rows("SELECT id, name, kind, address, d.tools, coalesce(c.tools, '[]') FROM definition d LEFT JOIN chat_tools c ON c.definition = d.id ORDER BY position") {
                guard let address = URL(string: $0.text(3)), let tools = try? JSONDecoder().decode([String].self, from: $0.data(4)),
                      let chat = try? JSONDecoder().decode([ChatTool].self, from: Data($0.text(5).utf8)) else { throw HomeError.storage }
                return Definition(id: $0.text(0), name: $0.text(1), kind: $0.text(2), address: address, tools: tools, chatTools: chat)
            }
        }
    }

    var kindNames: [String] { kinds.all.keys.sorted() }

    /// How many people have connected an account. Never who.
    func people(on id: String) throws -> Int {
        try db.locked { try db.rows("SELECT count(*) FROM link WHERE connector = ? AND state = 'linked'", [.text(id)]) { $0.int(0) }.first ?? 0 }
    }

    /// The address as it will be used. Fails unless Home may connect to it.
    private func checked(_ kind: String, _ address: String) throws -> URL {
        guard kinds.all[kind] != nil else { throw HomeError.invalid("Choose one of the listed kinds.") }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 500, let parts = URLComponents(string: text), let url = parts.url, parts.host?.isEmpty == false, parts.scheme == "https" || parts.scheme == "http",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, destinations.allows(url) else { throw Self.notAllowed }
        return url
    }

    /// Asks the service what it offers, without anyone's account. Nothing is saved.
    func tools(_ kind: String, _ address: String) async throws -> [ConnectorTool] {
        let url = try checked(kind, address), found: [ConnectorTool]
        do { found = try await adapter(kind, url).tools() } catch ConnectorFailure.revoked {
            throw HomeError.busy("The service wants a sign-in before it says what it offers. Home can’t add such a service yet.")
        } catch { throw Self.explained(error) }
        // Two tools with one name can't be told apart, so neither can be added.
        let names = Dictionary(grouping: found, by: \.name)
        return found.prefix(100).compactMap { tool in
            guard OutsideText.isToolName(tool.name) else { return nil }
            return ConnectorTool(name: tool.name, about: OutsideText.clean(tool.about, limit: 300), canAdd: tool.canAdd && names[tool.name]?.count == 1, chat: names[tool.name]?.count == 1 ? tool.chat : nil)
        }
    }

    /// Adds a service with the tools the owner chose, and no others. It starts off. `confirm` is asked once the service has answered.
    /// `chat` are the tools that models may use, exactly as the owner was shown them.
    func add(name: String, kind: String, address: String, tools chosen: [String], chat allowed: [ChatTool] = [], confirm: () throws -> Void) async throws {
        let url = try checked(kind, address), found = try await tools(kind, address), offered = Set(found.filter(\.canAdd).map(\.name))
        let chosen = Array(Set(chosen)).sorted()
        let chat = found.compactMap(\.chat).filter(allowed.contains)
        guard allowed.count <= ToolDesk.tools, chat.count == allowed.count else {
            throw HomeError.invalid("A tool for chats isn’t offered, or changed since you looked. Check the service again.")
        }
        guard !chosen.isEmpty || !chat.isEmpty else { throw HomeError.invalid("Choose at least one thing that this service may be asked for.") }
        guard offered.isSuperset(of: chosen) else { throw HomeError.invalid("Home only allows what the service offers for reading. Check the service again.") }
        try confirm()
        let tools = String(decoding: try JSONEncoder().encode(chosen), as: UTF8.self)
        try db.locked {
            try db.transaction {
                guard try db.rows("SELECT count(*) FROM definition", read: { $0.int(0) }).first ?? 0 < Self.definitionLimit else {
                    throw HomeError.busy("This home has \(Self.definitionLimit) added services already. Remove one first.")
                }
                // The random part is never used again, so an old link can't come to mean another service.
                let id = "added-" + UUID().uuidString.lowercased()
                try db.execute("INSERT INTO definition VALUES (?, (SELECT coalesce(max(position), 0) + 1 FROM definition), ?, ?, ?, ?)",
                               [.text(id), .text(name), .text(kind), .text(url.absoluteString), .text(tools)])
                if !chat.isEmpty { try db.execute("INSERT INTO chat_tools VALUES (?, ?)", [.text(id), .text(String(decoding: try JSONEncoder().encode(chat), as: UTF8.self))]) }
            }
        }
    }

    /// Ends everyone's links to it as well. Returns its name.
    func remove(_ id: String) throws -> String {
        guard let found = try definitions().first(where: { $0.id == id }) else {
            throw connectors.contains { $0.id == id } ? HomeError.invalid("This one comes with Home. You can turn it off instead.") : Self.unknown
        }
        _ = try end("connector = ?", [.text(id)]) {
            try db.execute("DELETE FROM definition WHERE id = ?", [.text(id)])
            try db.execute("DELETE FROM chat_tools WHERE definition = ?", [.text(id)])
            try db.execute("DELETE FROM connector WHERE id = ?", [.text(id)])
        }
        return found.name
    }

    // MARK: Linking

    /// Call it only when the person has agreed. `confirm` throws when they may not go on, and is asked again before the link
    /// counts and right after. Replaces an earlier link once the new one is ready.
    func link(_ id: String, for person: UUID, confirm: () throws -> Void) async throws {
        let connector = try connector(id)
        guard let secrets else { throw Self.noSecrets }
        let reference = UUID().uuidString.lowercased()
        try db.locked {
            try db.transaction {
                guard try isOn(id) else { throw Self.off }
                try db.execute("INSERT INTO link(reference, connector, person, state) VALUES (?, ?, ?, 'pending')",
                               [.text(reference), .text(id), .text(person.uuidString)])
            }
        }
        let earlier: Link?
        do {
            let made = try await connector.signIn.link(for: person)
            try secrets.save(made.token, for: reference)
            try confirm()
            earlier = try db.locked {
                try db.transaction {
                    let earlier = try link(id, of: person)
                    if let earlier { try db.execute("UPDATE link SET state = 'ended', content = '' WHERE reference = ?", [.text(earlier.reference)]) }
                    // Disconnecting, or turning the connector off, ended it while it was being made.
                    try db.execute("UPDATE link SET state = 'linked', label = ? WHERE reference = ? AND state = 'pending'", [.text(made.accountLabel), .text(reference)])
                    guard db.changes == 1 else { throw Self.ended }
                    return earlier
                }
            }
        } catch {
            discard(reference)
            throw Self.explained(error)
        }
        if let earlier {
            cancel(earlier.reference)
            discard(earlier.reference)
        }
        // Their access may have ended after the last look and before the link counted, when there was nothing to end yet.
        do { try confirm() } catch {
            _ = try end("reference = ?", [.text(reference)])
            throw error
        }
    }

    /// Works also while the connector is off.
    func unlink(_ id: String, for person: UUID) throws {
        _ = try connector(id)
        _ = try end("connector = ? AND person = ?", [.text(id), .text(person.uuidString)])
    }

    /// For someone whose access ended, or who became a child.
    func unlinkAll(of person: UUID) throws { _ = try end("person = ?", [.text(person.uuidString)]) }

    /// From here on nothing uses these links. A link that is still being made removes its own token. Returns whether there was one.
    /// `also` happens in the same step.
    private func end(_ which: String, _ values: [CipherDatabase.Value], also: () throws -> Void = {}) throws -> Bool {
        let links: [String] = try db.locked {
            try db.transaction {
                let links = try db.rows("SELECT reference FROM link WHERE state = 'linked' AND " + which, values) { $0.text(0) }
                try db.execute("UPDATE link SET state = 'ended', content = '', label = '' WHERE " + which, values)
                try also()
                return links
            }
        }
        for link in links {
            cancel(link)
            discard(link)
        }
        return !links.isEmpty
    }

    /// Removes the token, then the last trace of its link. If the token can't be removed now, the next start tries again.
    /// The service is told afterwards, and nobody waits for that.
    private func discard(_ reference: String) {
        let token = try? secrets?.read(reference), id = try? db.locked { try db.rows("SELECT connector FROM link WHERE reference = ?", [.text(reference)]) { $0.text(0) }.first }
        try? db.locked { try db.execute("UPDATE link SET state = 'ended', content = '', label = '' WHERE reference = ?", [.text(reference)]) }
        guard let secrets, (try? secrets.remove(reference)) != nil else { return }
        try? db.locked { try db.execute("DELETE FROM link WHERE reference = ?", [.text(reference)]) }
        guard let token, let id else { return }
        let signIn = connectors.first { $0.id == id }?.signIn ?? signIn
        Task {
            // If Home can't tell which accounts are still in use, it says nothing, so no other link breaks.
            guard let others = try? self.tokens(of: id) else { return }
            await signIn.forget(token, others: others)
        }
    }

    private func tokens(of id: String) throws -> [Data] {
        try db.locked { try db.rows("SELECT reference FROM link WHERE connector = ? AND state = 'linked'", [.text(id)]) { $0.text(0) } }
            .compactMap { try secrets?.read($0) }
    }

    private static func explained(_ error: any Error) -> any Error {
        switch error {
        case ConnectorFailure.revoked: return refused
        case ConnectorFailure.offline: return offline
        case ConnectorFailure.unusable: return unusable
        case is CancellationError: return ended
        default: return error
        }
    }

    // MARK: Reading

    private func cancel(_ reference: String) {
        for stop in lock.withLock({ running.removeValue(forKey: reference) ?? [:] }).values { stop() }
    }

    /// The person's link, if it may be used now.
    private func usable(_ id: String, _ person: UUID) throws -> Link {
        try db.locked {
            guard try isOn(id) else { throw Self.off }
            guard let link = try link(id, of: person) else { throw Self.notLinked }
            return link
        }
    }

    /// How long something that was read may be kept for use without a connection. YouTube's rules allow 30 days.
    static let keeping: TimeInterval = 30 * 24 * 60 * 60

    /// Removes what was read longer ago than that. The server calls it every hour.
    func forgetOld(now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                let links = try db.rows("SELECT reference, label, content FROM link WHERE content != ''") { Link(reference: $0.text(0), label: $0.text(1), content: $0.text(2)) }
                for link in links {
                    let all = Self.saved(link), kept = all.filter { $0.value.isFresh(now) }
                    guard kept.count < all.count else { continue }
                    let content = kept.isEmpty ? "" : String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)
                    try db.execute("UPDATE link SET content = ? WHERE reference = ?", [.text(content), .text(link.reference)])
                }
            }
        }
    }

    /// What each tool returned last, for this link.
    private static func saved(_ link: Link) -> [String: Saved] {
        (try? JSONDecoder().decode([String: Saved].self, from: Data(link.content.utf8))) ?? [:]
    }

    /// Runs something with the person's own token, in a way that ending the link stops.
    private func run<T: Sendable>(_ link: Link, _ id: String, _ person: UUID, _ body: @escaping @Sendable (Data) async throws -> T) async throws -> Result<T, any Error> {
        let number = UUID(), reference = link.reference
        let work = Task { () -> T in
            guard let token = try self.secrets?.read(reference) else { throw ConnectorFailure.revoked }
            guard try self.usable(id, person).reference == reference else { throw Self.ended }
            try Task.checkCancellation()
            return try await body(token)
        }
        lock.withLock { running[reference, default: [:]][number] = { work.cancel() } }
        defer {
            lock.withLock {
                running[reference]?[number] = nil
                if running[reference]?.isEmpty == true { running[reference] = nil }
            }
        }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        // Also when the connector was turned off and on again meanwhile, or the service didn't notice that it was told to stop.
        guard !work.isCancelled else { throw Self.ended }
        return result
    }

    // MARK: In chats

    /// The services that someone picked for a question. Fails if one can't be used.
    func services(_ ids: [String], for person: UUID) throws -> [ChatService] {
        try ids.map { id in
            let connector = try connector(id), link = try usable(id, person)
            guard !connector.chatTools.isEmpty else { throw HomeError.invalid("\(connector.name) has nothing that a chat may use.") }
            return ChatService(id: id, name: connector.name, reference: link.reference, tools: connector.chatTools)
        }
    }

    /// Uses a tool once, with the link that the person had when they asked. Nothing of the answer is kept here.
    func use(_ tool: ChatTool, of service: ChatService, details: Data, for person: UUID) async throws -> ToolAnswer {
        let connector = try connector(service.id), link = try usable(service.id, person)
        guard link.reference == service.reference, connector.chatTools.contains(tool) else { throw Self.ended }
        let result = try await run(link, service.id, person) { try await connector.adapter.use(tool, details: details, token: $0) }
        lock.withLock {
            if case .failure(ConnectorFailure.offline) = result { unreachable.insert(service.id) } else { unreachable.remove(service.id) }
        }
        switch result {
        case .success(let answer):
            guard try usable(service.id, person).reference == service.reference else { throw Self.ended }
            return ToolAnswer(text: OutsideText.lines(answer.text, limit: ToolDesk.answerLimit), failed: answer.failed)
        case .failure(ConnectorFailure.revoked):
            _ = try end("reference = ?", [.text(link.reference)])
            throw Self.refused
        case .failure(let error): throw Self.explained(error)
        }
    }

    /// Reads with the person's own token. The link is checked again once the answer is here, so nothing arrives after it ended.
    func read(_ tool: String, from id: String, for person: UUID, now: Date = Date()) async throws -> Reading {
        let connector = try connector(id)
        guard connector.scopes.contains(tool) else { throw Self.unknown }
        let link = try usable(id, person)
        let result = try await run(link, id, person) { OutsideText.clean(try await connector.adapter.read(tool, token: $0)) }
        lock.withLock {
            if case .failure(ConnectorFailure.offline) = result { unreachable.insert(id) } else { unreachable.remove(id) }
        }
        switch result {
        case .success(let entries):
            let now = Int(now.timeIntervalSince1970)
            try db.locked {
                try db.transaction {
                    guard try isOn(id), let current = try self.link(id, of: person), current.reference == link.reference else { throw Self.ended }
                    // Another tool may have been read meanwhile.
                    var all = Self.saved(current)
                    all[tool] = Saved(entries: entries, read: now)
                    try db.execute("UPDATE link SET content = ? WHERE reference = ?", [.text(String(decoding: try JSONEncoder().encode(all), as: UTF8.self)), .text(link.reference)])
                }
            }
            return Reading(accountLabel: link.label, entries: entries, readAt: Date(timeIntervalSince1970: TimeInterval(now)), current: true)
        case .failure(ConnectorFailure.revoked):
            _ = try end("reference = ?", [.text(link.reference)])
            throw Self.refused
        case .failure(ConnectorFailure.offline):
            guard let current = try? usable(id, person), current.reference == link.reference else { throw Self.ended }
            guard let saved = Self.saved(current)[tool], saved.isFresh(now) else { throw Self.offline }
            return Reading(accountLabel: current.label, entries: saved.entries, readAt: Date(timeIntervalSince1970: TimeInterval(saved.read)), current: false)
        case .failure(let error):
            throw Self.explained(error)
        }
    }
}
