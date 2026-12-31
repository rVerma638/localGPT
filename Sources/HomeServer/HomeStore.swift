import ChatCore
import CryptoKit
import Foundation

enum Role: String, Codable {
    case owner, admin, member
    /// Nobody can be given this role in the apps yet.
    case child

    var managesHome: Bool { self == .owner || self == .admin }
    /// Everything an adult can do without being asked twice. A child's rules say what they can do instead.
    var canChat: Bool { self != .child }
}

struct Account: Codable, Equatable {
    let id: UUID
    let name: String
    let role: Role
}

struct Provider: Equatable {
    enum Kind: String, Codable {
        case openAI = "openai", anthropic, compatible
    }

    let id: UUID
    let name: String
    let kind: Kind
    let address: URL
    let key: String
}

struct ProviderModel: Encodable, Equatable {
    enum Source: String, Encodable {
        /// In the provider's latest list, typed in by an admin, or once listed but not any more.
        case listed, manual, dropped
    }

    /// What happened when a chat last used the model. Being listed does not show that a model can chat or that
    /// the account may use it.
    enum Trial: Int, Encodable {
        case untried, answered, notFound
        /// A test showed that the model can't take a plain message.
        case incompatible
    }

    let id: String
    let label: String
    let maxOutput: Int?
    var enabled = false
    var source = Source.listed
    /// False for kinds that are known not to chat, such as embedding models.
    var canChat = true
    var trial = Trial.untried
}

/// Accounts, sign-ins, providers and settings in one encrypted file. Chats are kept in a separate
/// file for each person, encrypted with a key of its own.
final class HomeStore: @unchecked Sendable {
    private static let version = 14
    static let sessionLifetime: TimeInterval = 30 * 24 * 60 * 60

    let folder: URL
    let mainKey: SymmetricKey
    let db: CipherDatabase
    private let lock = NSLock()
    private var opened: [UUID: ChatStore] = [:]
    var libraries: [String: Library] = [:]
    /// The words and choices for children.
    let shelf = GuideShelf()

    init(folder: URL, key: Data) throws {
        guard key.count == 32 else { throw HomeError.storage }
        self.folder = folder
        mainKey = SymmetricKey(data: key)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        db = try Self.open(folder.appendingPathComponent(Self.file), key: mainKey, purpose: "home")
        try migrate()
        try clearDeletedProjects()
        try loadGuide()
    }

    static let file = "home.v1.db"

    static func derived(_ key: SymmetricKey, _ purpose: String) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("localGPT/home/v1/\(purpose)".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    static func chatFile(_ person: UUID) -> String { "chats-\(person.uuidString.lowercased()).v1.db" }

    static func open(_ file: URL, key: SymmetricKey, purpose: String) throws -> CipherDatabase {
        let database = try CipherDatabase(file: file, key: derived(key, purpose))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return database
    }

    private func migrate() throws {
        try db.locked {
            let current = try db.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
            guard current <= Self.version else { throw LibraryError.newer }
            if current == 0 { try createTables() }
            if current < 2 {
                try db.transaction {
                    try db.execute("ALTER TABLE model ADD COLUMN source TEXT NOT NULL DEFAULT 'listed'")
                    try db.execute("ALTER TABLE model ADD COLUMN answered INTEGER NOT NULL DEFAULT 0")
                    try db.execute("PRAGMA user_version = 2")
                }
            }
            if current < 3 {
                // The table is rebuilt to allow another role. Foreign keys are off meanwhile, so sessions stay.
                try db.execute("PRAGMA foreign_keys = OFF")
                defer { try? db.execute("PRAGMA foreign_keys = ON") }
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE next_account(
                        id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, lookup TEXT NOT NULL UNIQUE,
                        role TEXT NOT NULL CHECK(role IN ('owner', 'admin', 'member', 'child')),
                        salt BLOB NOT NULL, digest BLOB NOT NULL, rounds INTEGER NOT NULL,
                        status TEXT NOT NULL CHECK(status IN ('invited', 'active', 'off'))
                    );
                    INSERT INTO next_account SELECT id, name, lookup, role, salt, digest, rounds, 'active' FROM account;
                    DROP TABLE account;
                    ALTER TABLE next_account RENAME TO account;
                    CREATE UNIQUE INDEX one_owner ON account(role) WHERE role = 'owner';
                    CREATE TABLE link(
                        digest BLOB PRIMARY KEY NOT NULL,
                        account_id TEXT NOT NULL UNIQUE REFERENCES account(id) ON DELETE CASCADE,
                        issuer_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        expires INTEGER NOT NULL
                    );
                    PRAGMA user_version = 3;
                    """)
                }
            }
            if current < 4 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE usage(
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE, at INTEGER NOT NULL,
                        provider TEXT NOT NULL, model TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL
                    );
                    CREATE INDEX usage_month ON usage(account_id, at);
                    CREATE TABLE allowance(
                        account_id TEXT PRIMARY KEY NOT NULL REFERENCES account(id) ON DELETE CASCADE, tokens INTEGER NOT NULL
                    );
                    CREATE TABLE event(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, actor TEXT NOT NULL, kind TEXT NOT NULL,
                        subject TEXT NOT NULL, detail TEXT NOT NULL
                    );
                    PRAGMA user_version = 4;
                    """)
                }
            }
            // Nothing changes in this file. Chats and files do, so an earlier build has to stop here.
            if current < 5 { try db.execute("PRAGMA user_version = 5") }
            if current < 6 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE digest(
                        id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        name TEXT NOT NULL, files TEXT NOT NULL
                    );
                    CREATE TABLE schedule(
                        id TEXT PRIMARY KEY NOT NULL, digest_id TEXT NOT NULL REFERENCES digest(id) ON DELETE CASCADE,
                        timing TEXT NOT NULL, first INTEGER NOT NULL, processed INTEGER,
                        state TEXT NOT NULL CHECK(state IN ('active', 'paused', 'stopped', 'done', 'missed', 'failed'))
                    );
                    CREATE TABLE run(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        schedule_id TEXT REFERENCES schedule(id) ON DELETE SET NULL, name TEXT NOT NULL,
                        due INTEGER NOT NULL, finished INTEGER NOT NULL, files TEXT NOT NULL, citations TEXT NOT NULL,
                        problem TEXT NOT NULL, UNIQUE(schedule_id, due)
                    );
                    CREATE INDEX run_person ON run(account_id, id);
                    PRAGMA user_version = 6;
                    """)
                }
            }
            // Nothing changes in this file. Chat files do, so an earlier build has to stop here.
            if current < 7 { try db.execute("PRAGMA user_version = 7") }
            if current < 8 {
                try db.transaction {
                    try db.execute("ALTER TABLE usage ADD COLUMN held INTEGER NOT NULL DEFAULT 0")
                    try db.execute("PRAGMA user_version = 8")
                }
            }
            if current < 9 {
                try db.transaction {
                    // Usage kept only the provider's name, which can change. Earlier entries get the provider that has
                    // the name now, unless two share it.
                    try db.execute("""
                    ALTER TABLE usage ADD COLUMN provider_id TEXT NOT NULL DEFAULT '';
                    UPDATE usage SET provider_id = (SELECT id FROM provider WHERE name = usage.provider)
                        WHERE (SELECT count(*) FROM provider WHERE name = usage.provider) = 1;
                    CREATE TABLE rate(
                        provider_id TEXT NOT NULL, model TEXT NOT NULL, entered INTEGER NOT NULL, currency TEXT NOT NULL,
                        input TEXT NOT NULL, output TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY(provider_id, model)
                    );
                    PRAGMA user_version = 9;
                    """)
                }
            }
            if current < 10 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE task(
                        id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        name TEXT NOT NULL, prompt TEXT NOT NULL, provider_id TEXT NOT NULL, provider TEXT NOT NULL,
                        model TEXT NOT NULL, files TEXT NOT NULL, timing TEXT NOT NULL, first INTEGER NOT NULL, processed INTEGER,
                        state TEXT NOT NULL CHECK(state IN ('active', 'paused', 'stopped', 'done', 'missed', 'failed'))
                    );
                    CREATE TABLE task_run(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        task_id TEXT REFERENCES task(id) ON DELETE SET NULL, name TEXT NOT NULL,
                        due INTEGER NOT NULL, started INTEGER NOT NULL, chat TEXT NOT NULL, problem TEXT NOT NULL, UNIQUE(task_id, due)
                    );
                    CREATE INDEX task_run_person ON task_run(account_id, id);
                    PRAGMA user_version = 10;
                    """)
                }
            }
            if current < 11 {
                try db.transaction {
                    // A task from before has nothing it may use, so it can't run.
                    try db.execute("""
                    ALTER TABLE usage ADD COLUMN task_id TEXT NOT NULL DEFAULT '';
                    ALTER TABLE task ADD COLUMN budget TEXT NOT NULL DEFAULT '{"tokens":0}';
                    CREATE INDEX usage_task ON usage(account_id, task_id, at);
                    PRAGMA user_version = 11;
                    """)
                }
            }
            if current < 12 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE approval(
                        task_id TEXT PRIMARY KEY NOT NULL REFERENCES task(id) ON DELETE CASCADE,
                        scope TEXT NOT NULL, given INTEGER NOT NULL, expires INTEGER NOT NULL
                    );
                    PRAGMA user_version = 12;
                    """)
                }
            }
            if current < 13 {
                try db.transaction {
                    // Which project a chat belongs to is kept here and not with the chat, beside who may read it.
                    try db.execute("""
                    CREATE TABLE project(
                        id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE project_member(
                        project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
                        account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                        manager INTEGER NOT NULL, PRIMARY KEY(project_id, account_id)
                    );
                    CREATE TABLE project_chat(
                        chat_id TEXT PRIMARY KEY NOT NULL, project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
                        account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE
                    );
                    CREATE INDEX project_chat_person ON project_chat(account_id);
                    PRAGMA user_version = 13;
                    """)
                }
            }
            if current < 14 {
                try db.transaction {
                    // How each run ended was only in its words until now.
                    try db.execute("""
                    ALTER TABLE task_run ADD COLUMN outcome TEXT NOT NULL DEFAULT '';
                    ALTER TABLE task_run ADD COLUMN cancelled INTEGER NOT NULL DEFAULT 0;
                    ALTER TABLE task_run ADD COLUMN retry_of INTEGER;
                    CREATE UNIQUE INDEX task_run_retry ON task_run(retry_of);
                    UPDATE task_run SET outcome = CASE
                        WHEN chat != '' THEN 'sent' WHEN problem = '' THEN ''
                        WHEN problem LIKE 'Home stopped while this was being sent.%' THEN 'unknown'
                        WHEN problem LIKE '% missed. Home was off or asleep, %' THEN 'missed' ELSE 'blocked' END;
                    PRAGMA user_version = 14;
                    """)
                }
            }
        }
    }

    private func createTables() throws {
        try db.transaction {
            try db.execute("""
            CREATE TABLE account(
                id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, lookup TEXT NOT NULL UNIQUE,
                role TEXT NOT NULL CHECK(role IN ('owner', 'admin', 'member')),
                salt BLOB NOT NULL, digest BLOB NOT NULL, rounds INTEGER NOT NULL
            );
            CREATE UNIQUE INDEX one_owner ON account(role) WHERE role = 'owner';
            CREATE TABLE session(
                digest BLOB PRIMARY KEY NOT NULL,
                account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                expires INTEGER NOT NULL
            );
            CREATE TABLE provider(
                id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL, name TEXT NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('openai', 'anthropic', 'compatible')),
                address TEXT NOT NULL, secret TEXT NOT NULL
            );
            CREATE TABLE model(
                provider_id TEXT NOT NULL REFERENCES provider(id) ON DELETE CASCADE,
                id TEXT NOT NULL, label TEXT NOT NULL, max_output INTEGER NOT NULL, enabled INTEGER NOT NULL,
                PRIMARY KEY(provider_id, id)
            );
            CREATE TABLE setting(name TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
            PRAGMA user_version = 1;
            """)
        }
    }

    // MARK: Accounts

    /// How names are compared. Look-alike forms such as full-width letters count as the same name.
    static func lookup(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.lowercased()
    }

    func hasOwner() throws -> Bool {
        try db.locked { try !db.rows("SELECT 1 FROM account WHERE role = 'owner'") { _ in true }.isEmpty }
    }

    func createOwner(name: String, password: PasswordHash) throws -> Account {
        try db.locked {
            try db.transaction {
                guard try db.rows("SELECT 1 FROM account", read: { _ in true }).isEmpty else { throw HomeError.setupDone }
                let owner = try insert(name: name, role: .owner, status: .active, password: password)
                try note(.setUp, by: owner)
                return owner
            }
        }
    }

    /// Call it inside `locked`.
    func insert(name: String, role: Role, status: Person.Status, password: PasswordHash) throws -> Account {
        let account = Account(id: UUID(), name: name, role: role)
        try db.execute("INSERT INTO account(id, name, lookup, role, salt, digest, rounds, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                       [.text(account.id.uuidString), .text(name), .text(Self.lookup(name)), .text(role.rawValue),
                        .data(password.salt), .data(password.digest), .int(password.rounds),
                        .text(status.rawValue)])
        return account
    }

    static func account(_ row: CipherDatabase.Row) throws -> Account {
        guard let role = Role(rawValue: row.text(2)) else { throw HomeError.storage }
        return Account(id: try row.uuid(0), name: row.text(1), role: role)
    }

    func account(named name: String) throws -> (account: Account, password: PasswordHash, status: Person.Status)? {
        try db.locked {
            try db.rows("SELECT id, name, role, salt, digest, rounds, status FROM account WHERE lookup = ?",
                        [.text(Self.lookup(name))]) {
                guard let status = Person.Status(rawValue: $0.text(6)) else { throw HomeError.storage }
                return (try Self.account($0), PasswordHash(salt: $0.data(3), digest: $0.data(4), rounds: $0.int(5)), status)
            }.first
        }
    }

    // MARK: Sessions

    /// Only a digest is stored, so the file cannot be used to sign in.
    /// The prefix retires sessions from early builds, which kept them in a cookie.
    static func digest(_ token: String) -> Data { Data(SHA256.hash(data: Data(("session 2 " + token).utf8))) }

    /// Fails if access was turned off, or the password changed, while the sign-in was being checked.
    @discardableResult
    func createSession(for account: Account, password: PasswordHash, token: String = Data.random(32).token, now: Date = Date()) throws -> String {
        try db.locked {
            try db.execute("DELETE FROM session WHERE expires <= ?", [.int(Int(now.timeIntervalSince1970))])
            try db.execute("""
            INSERT INTO session SELECT ?, id, ? FROM account WHERE id = ? AND digest = ? AND status = 'active'
            """, [.data(Self.digest(token)), .int(Int(now.addingTimeInterval(Self.sessionLifetime).timeIntervalSince1970)),
                  .text(account.id.uuidString), .data(password.digest)])
            guard db.changes == 1 else { throw HomeError.credentials }
        }
        return token
    }

    func account(session token: String, now: Date = Date()) throws -> Account? {
        try db.locked {
            try db.rows("""
            SELECT a.id, a.name, a.role FROM session s JOIN account a ON a.id = s.account_id
            WHERE s.digest = ? AND s.expires > ? AND a.status = 'active'
            """, [.data(Self.digest(token)), .int(Int(now.timeIntervalSince1970))], read: Self.account).first
        }
    }

    func endSession(_ token: String) throws {
        try db.locked { try db.execute("DELETE FROM session WHERE digest = ?", [.data(Self.digest(token))]) }
    }

    func endSessions(_ digests: [Data]) throws {
        try db.locked { for digest in digests { try db.execute("DELETE FROM session WHERE digest = ?", [.data(digest)]) } }
    }

    // MARK: Providers

    private static func provider(_ row: CipherDatabase.Row) throws -> Provider {
        guard let kind = Provider.Kind(rawValue: row.text(2)), let address = URL(string: row.text(3)) else {
            throw HomeError.storage
        }
        return Provider(id: try row.uuid(0), name: row.text(1), kind: kind, address: address, key: row.text(4))
    }

    func providers() throws -> [Provider] { try db.locked { try savedProviders() } }

    /// Call it inside `locked`.
    func savedProviders() throws -> [Provider] {
        try db.rows("SELECT id, name, kind, address, secret FROM provider ORDER BY position", read: Self.provider)
    }

    func provider(_ id: UUID) throws -> Provider {
        guard let provider = try providers().first(where: { $0.id == id }) else {
            throw HomeError.missing("This provider has been removed.")
        }
        return provider
    }

    func add(_ provider: Provider) throws {
        try db.locked {
            try db.execute("INSERT INTO provider VALUES (?, (SELECT coalesce(max(position), 0) + 1 FROM provider), ?, ?, ?, ?)",
                           [.text(provider.id.uuidString), .text(provider.name), .text(provider.kind.rawValue),
                            .text(provider.address.absoluteString), .text(provider.key)])
        }
    }

    /// Changes a provider's name and key. Its address is fixed, because its chats must not reach another one.
    /// Testing a key takes time. If the provider was changed or removed meanwhile, nothing is saved.
    func replace(_ old: Provider, with new: Provider) throws {
        try db.locked {
            try db.transaction {
                try db.execute("""
                UPDATE provider SET name = ?, secret = ? WHERE id = ? AND name = ? AND secret = ?
                """, [.text(new.name), .text(new.key), .text(old.id.uuidString), .text(old.name), .text(old.key)])
                guard db.changes == 1 else {
                    throw HomeError.busy("This provider was changed or removed by someone else. Reload the page and try again.")
                }
                // What a model did with the old key says nothing about the new one.
                if new.key != old.key {
                    try db.execute("UPDATE model SET answered = 0 WHERE provider_id = ?", [.text(old.id.uuidString)])
                    try forgetHealth(of: old.id)
                    // Another key can be another account, with other terms.
                    try forgetTerms(of: old.id)
                }
            }
        }
    }

    func deleteProvider(_ id: UUID) throws {
        try db.locked {
            try db.execute("DELETE FROM provider WHERE id = ?", [.text(id.uuidString)])
            guard db.changes == 1 else { throw HomeError.missing("This provider has been removed.") }
            try forgetHealth(of: id)
            try forgetTerms(of: id)
        }
    }

    func models(of provider: UUID) throws -> [ProviderModel] { try db.locked { try savedModels(of: provider) } }

    /// Call it inside `locked`.
    func savedModels(of provider: UUID) throws -> [ProviderModel] {
        try db.rows("SELECT id, label, max_output, enabled, source, answered FROM model WHERE provider_id = ? ORDER BY label, id",
                    [.text(provider.uuidString)]) {
            let canChat = ProviderRules.canChat($0.text(0))
            return ProviderModel(id: $0.text(0), label: $0.text(1), maxOutput: $0.int(2) > 0 ? $0.int(2) : nil,
                                 enabled: $0.int(3) == 1 && canChat, source: .init(rawValue: $0.text(4)) ?? .listed,
                                 canChat: canChat, trial: .init(rawValue: $0.int(5)) ?? .untried)
        }
    }

    /// Takes a fresh list from the provider. Models the family already uses stay, even when they are not listed.
    /// What a listed model did here stays too, because being listed again shows nothing new about it.
    func refresh(_ models: [ProviderModel], of provider: UUID) throws {
        try db.locked {
            try db.transaction {
                let listed = Set(models.map(\.id))
                let off = try db.rows("SELECT id FROM model WHERE provider_id = ? AND enabled = 0", [.text(provider.uuidString)]) { $0.text(0) }
                for id in off where !listed.contains(id) {
                    try db.execute("DELETE FROM model WHERE provider_id = ? AND id = ?", [.text(provider.uuidString), .text(id)])
                }
                try db.execute("UPDATE model SET source = 'dropped' WHERE provider_id = ? AND source = 'listed'",
                               [.text(provider.uuidString)])
                for model in models { try insert(model, provider: provider) }
            }
        }
    }

    func setModel(_ id: String, enabled: Bool, of provider: UUID) throws {
        try db.locked {
            try db.transaction {
                try insert(ProviderModel(id: id, label: id, maxOutput: nil, source: .manual), provider: provider, keepExisting: true)
                try db.execute("UPDATE model SET enabled = ? WHERE provider_id = ? AND id = ?",
                               [.int(enabled ? 1 : 0), .text(provider.uuidString), .text(id)])
            }
        }
    }

    /// The `answered` column holds the trial's number.
    /// Ignored when the key has changed since the message was sent. Call it inside `locked`.
    func mark(_ trial: ProviderModel.Trial, for id: String, of provider: Provider) throws {
        try db.execute("""
        UPDATE model SET answered = ? WHERE provider_id = ? AND id = ?
            AND EXISTS (SELECT 1 FROM provider WHERE id = provider_id AND secret = ?)
        """, [.int(trial.rawValue), .text(provider.id.uuidString), .text(id), .text(provider.key)])
    }

    private func insert(_ model: ProviderModel, provider: UUID, keepExisting: Bool = false) throws {
        let update = keepExisting ? "NOTHING"
            : "UPDATE SET label = excluded.label, max_output = excluded.max_output, source = excluded.source"
        try db.execute("""
        INSERT INTO model(provider_id, id, label, max_output, enabled, source) VALUES (?, ?, ?, ?, 0, ?)
        ON CONFLICT(provider_id, id) DO \(update)
        """, [.text(provider.uuidString), .text(model.id), .text(model.label), .int(model.maxOutput ?? 0),
              .text(model.source.rawValue)])
    }

    // MARK: Settings

    /// Call it inside `locked`.
    func setting(_ name: String) throws -> String? {
        try db.rows("SELECT value FROM setting WHERE name = ?", [.text(name)]) { $0.text(0) }.first
    }

    /// Call it inside `locked`.
    func set(_ name: String, to value: String) throws {
        try db.execute("INSERT INTO setting VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET value = excluded.value",
                       [.text(name), .text(value)])
    }

    func instructions() throws -> String {
        try db.locked { try setting("instructions") } ?? ChatInstructions.defaultText
    }

    func setInstructions(_ text: String) throws {
        try db.locked { try set("instructions", to: text) }
    }

    // MARK: Chats

    /// Runs with the lock that guards the open files.
    func opening<T>(_ body: () throws -> T) rethrows -> T { try lock.withLock(body) }

    /// One shared connection per person, so a reply that is still arriving and a page load never collide.
    /// What this returns shows only the chats that the person may read now, so get it anew for every request.
    /// A chat that starts from it belongs to `project`, if there is one.
    func chats(of account: Account, startingIn project: UUID? = nil) throws -> ChatStore {
        let chats = try opening { try openChats(of: account.id) }
        let (projects, hidden) = try projectChats(of: account.id)
        return ChatStore(chats, projects: projects, hidden: hidden,
                         starting: project.map { project in (project, { try self.link($0, to: project, for: account.id) }) })
    }

    /// Call it inside `opening`.
    func openChats(of person: UUID) throws -> ChatStore {
        if let store = opened[person] { return store }
        let store = try ChatStore(Self.open(folder.appendingPathComponent(Self.chatFile(person)), key: mainKey,
                                            purpose: "chats/\(person.uuidString.lowercased())"))
        opened[person] = store
        return store
    }
}
