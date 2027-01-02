import ChatCore
import CryptoKit
import Foundation
import XCTest
@testable import HomeServer

/// What each released version of a database looked like, written down once and never edited afterwards. They are
/// copies on purpose: a slip in the app's own upgrade code must not change what the tests start from.
///
/// To add a version: append its step to `home` or `chats`, with an obstacle that stops the step at its very end, and
/// some rows that only this version could hold. `testEveryVersionIsCovered` fails until that is done.
enum PastVersions {
    struct Step {
        /// Takes the version before it to this one.
        let sql: String
        /// Made-up rows, added after the step.
        var rows = ""
        /// Something in the way of the step's last change, as a full disk or a crash would be, and how to clear it.
        var obstacle: (add: String, clear: String)?
    }

    static let sam = "00000000-0000-4000-8000-000000000001", kim = "00000000-0000-4000-8000-000000000002"
    static let provider = "00000000-0000-4000-8000-000000000003", digest = "00000000-0000-4000-8000-000000000004"
    static let schedule = "00000000-0000-4000-8000-000000000005", chat = "00000000-0000-4000-8000-000000000006"
    static let session = "synthetic session"
    private static let sessionDigest = HomeStore.digest(session).map { String(format: "%02x", $0) }.joined()

    static let home: [Step] = [
        Step(sql: """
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
        """, rows: """
        INSERT INTO account VALUES ('\(sam)', 'Sam', 'sam', 'owner', x'01', x'02', 1000);
        INSERT INTO account VALUES ('\(kim)', 'Kim', 'kim', 'member', x'03', x'04', 1000);
        INSERT INTO session VALUES (x'\(sessionDigest)', '\(sam)', 4000000000);
        INSERT INTO provider VALUES ('\(provider)', 1, 'Stand-in', 'compatible', 'http://127.0.0.1:9/v1', 'synthetic-key-0000');
        INSERT INTO model(provider_id, id, label, max_output, enabled) VALUES ('\(provider)', 'small', 'Small', 0, 1), ('\(provider)', 'large', 'Large', 900, 0);
        INSERT INTO setting VALUES ('instructions', 'Be brief.');
        """),
        Step(sql: """
        ALTER TABLE model ADD COLUMN source TEXT NOT NULL DEFAULT 'listed';
        ALTER TABLE model ADD COLUMN answered INTEGER NOT NULL DEFAULT 0;
        PRAGMA user_version = 2;
        """, rows: "UPDATE model SET answered = 1, source = 'manual' WHERE id = 'small';",
             obstacle: ("ALTER TABLE model ADD COLUMN answered INTEGER", "ALTER TABLE model DROP COLUMN answered")),
        Step(sql: """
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
        """, rows: """
        INSERT INTO link VALUES (x'05', '\(kim)', '\(sam)', 4000000000);
        INSERT INTO setting VALUES ('recovery', 'made up');
        """, obstacle: ("CREATE TABLE link(x)", "DROP TABLE link")),
        Step(sql: """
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
        """, rows: """
        INSERT INTO usage VALUES (1, '\(kim)', 1767268800, 'Stand-in', 'small', 11, 2);
        INSERT INTO allowance VALUES ('\(kim)', 5000);
        INSERT INTO event VALUES (1, 1767268800, 'Sam', 'invited', 'Kim', 'member');
        """, obstacle: ("CREATE TABLE event(x)", "DROP TABLE event")),
        // Only the number changes, which is one write. There is no middle to stop in.
        Step(sql: "PRAGMA user_version = 5;"),
        Step(sql: """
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
        """, rows: """
        INSERT INTO digest VALUES ('\(digest)', '\(kim)', 'Week', '[]');
        INSERT INTO schedule VALUES ('\(schedule)', '\(digest)', '{"daily":{"hour":8,"minute":0,"zoneID":"UTC"}}', 1767268800, 1767268800, 'stopped');
        INSERT INTO run VALUES (1, '\(kim)', '\(schedule)', 'Week', 1767268800, 1767268801, '[]', '[]', '');
        """, obstacle: ("CREATE INDEX run_person ON setting(name)", "DROP INDEX run_person")),
        // Only the number changes. Chat files moved to their version 3.
        Step(sql: "PRAGMA user_version = 7;"),
        // One change and its number. Nothing can stand in its way from version 1, which has no usage yet.
        Step(sql: """
        ALTER TABLE usage ADD COLUMN held INTEGER NOT NULL DEFAULT 0;
        PRAGMA user_version = 8;
        """, rows: "UPDATE usage SET held = 40 WHERE id = 1;"),
        Step(sql: """
        ALTER TABLE usage ADD COLUMN provider_id TEXT NOT NULL DEFAULT '';
        UPDATE usage SET provider_id = (SELECT id FROM provider WHERE name = usage.provider)
            WHERE (SELECT count(*) FROM provider WHERE name = usage.provider) = 1;
        CREATE TABLE rate(
            provider_id TEXT NOT NULL, model TEXT NOT NULL, entered INTEGER NOT NULL, currency TEXT NOT NULL,
            input TEXT NOT NULL, output TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY(provider_id, model)
        );
        PRAGMA user_version = 9;
        """, rows: "INSERT INTO rate VALUES ('\(provider)', 'small', 1767268800, 'USD', '1', '2', 'made up');",
             obstacle: ("CREATE TABLE rate(x)", "DROP TABLE rate")),
        Step(sql: """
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
        """, rows: "INSERT INTO task_run VALUES (1, '\(kim)', NULL, 'Morning', 1767268800, 1767268801, '', 'Made up.');",
             obstacle: ("CREATE INDEX task_run_person ON setting(name)", "DROP INDEX task_run_person")),
        Step(sql: """
        ALTER TABLE usage ADD COLUMN task_id TEXT NOT NULL DEFAULT '';
        ALTER TABLE task ADD COLUMN budget TEXT NOT NULL DEFAULT '{"tokens":0}';
        CREATE INDEX usage_task ON usage(account_id, task_id, at);
        PRAGMA user_version = 11;
        """, rows: "UPDATE usage SET task_id = 'made up' WHERE id = 1;",
             obstacle: ("CREATE INDEX usage_task ON setting(name)", "DROP INDEX usage_task")),
        Step(sql: """
        CREATE TABLE approval(
            task_id TEXT PRIMARY KEY NOT NULL REFERENCES task(id) ON DELETE CASCADE,
            scope TEXT NOT NULL, given INTEGER NOT NULL, expires INTEGER NOT NULL
        );
        PRAGMA user_version = 12;
        """, obstacle: ("CREATE TABLE approval(x)", "DROP TABLE approval")),
        Step(sql: """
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
        """, obstacle: ("CREATE INDEX project_chat_person ON setting(name)", "DROP INDEX project_chat_person")),
        Step(sql: """
        ALTER TABLE task_run ADD COLUMN outcome TEXT NOT NULL DEFAULT '';
        ALTER TABLE task_run ADD COLUMN cancelled INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE task_run ADD COLUMN retry_of INTEGER;
        CREATE UNIQUE INDEX task_run_retry ON task_run(retry_of);
        PRAGMA user_version = 14;
        """, rows: "UPDATE task_run SET outcome = 'blocked';",
             obstacle: ("CREATE INDEX task_run_retry ON setting(name)", "DROP INDEX task_run_retry"))
    ]

    static let chats: [Step] = [
        Step(sql: """
        CREATE TABLE chat(
            id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, provider_id TEXT NOT NULL,
            provider_name TEXT NOT NULL, model TEXT NOT NULL, updated INTEGER NOT NULL
        );
        CREATE TABLE message(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            chat_id TEXT NOT NULL REFERENCES chat(id) ON DELETE CASCADE,
            role TEXT NOT NULL CHECK(role IN ('user', 'assistant')),
            text TEXT NOT NULL, state TEXT NOT NULL, note TEXT NOT NULL,
            input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, created INTEGER NOT NULL
        );
        CREATE INDEX message_chat ON message(chat_id, id);
        PRAGMA user_version = 1;
        """, rows: """
        INSERT INTO chat(id, title, provider_id, provider_name, model, updated) VALUES ('\(chat)', 'Picnic', '\(provider)', 'Stand-in', 'small', 1767268800);
        INSERT INTO message(id, chat_id, role, text, state, note, input_tokens, output_tokens, created) VALUES
            (1, '\(chat)', 'user', 'Plan it', 'done', '', 0, 0, 1767268800), (2, '\(chat)', 'assistant', 'Bring soup', 'done', '', 11, 2, 1767268800);
        """),
        Step(sql: """
        ALTER TABLE chat ADD COLUMN files TEXT NOT NULL DEFAULT '[]';
        ALTER TABLE message ADD COLUMN citations TEXT NOT NULL DEFAULT '';
        PRAGMA user_version = 2;
        """, obstacle: ("ALTER TABLE message ADD COLUMN citations TEXT", "ALTER TABLE message DROP COLUMN citations")),
        Step(sql: """
        ALTER TABLE chat ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE chat ADD COLUMN archived INTEGER NOT NULL DEFAULT 0;
        PRAGMA user_version = 3;
        """, rows: "UPDATE chat SET pinned = 1;", obstacle: ("ALTER TABLE chat ADD COLUMN archived INTEGER", "ALTER TABLE chat DROP COLUMN archived")),
        // home.v1.db keeps its version. A build from before this refuses the chats, and changes nothing in them.
        Step(sql: """
        ALTER TABLE chat ADD COLUMN folder TEXT NOT NULL DEFAULT '';
        PRAGMA user_version = 4;
        """, rows: "UPDATE chat SET folder = 'Trips';", obstacle: ("ALTER TABLE chat ADD COLUMN folder TEXT", "ALTER TABLE chat DROP COLUMN folder")),
        Step(sql: """
        CREATE TABLE template(id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, text TEXT NOT NULL);
        PRAGMA user_version = 5;
        """, rows: "INSERT INTO template VALUES ('\(digest)', 'Weekly plan', 'Plan dinners for');", obstacle: ("CREATE TABLE template(x)", "DROP TABLE template")),
        Step(sql: """
        CREATE TABLE opened(kind TEXT NOT NULL, value INTEGER NOT NULL, PRIMARY KEY(kind, value));
        INSERT INTO opened VALUES ('since', 1767268800);
        PRAGMA user_version = 6;
        """, rows: "INSERT INTO opened VALUES ('digest', 1);", obstacle: ("CREATE TABLE opened(x)", "DROP TABLE opened")),
        Step(sql: """
        CREATE TABLE photo(
            id TEXT PRIMARY KEY NOT NULL, message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
            place INTEGER NOT NULL, bytes BLOB NOT NULL
        );
        CREATE INDEX photo_message ON photo(message_id, place);
        PRAGMA user_version = 7;
        """, rows: "INSERT INTO photo VALUES ('\(digest)', 1, 0, x'FFD8FF');", obstacle: ("CREATE INDEX photo_message ON message(id)", "DROP INDEX photo_message")),
        Step(sql: """
        ALTER TABLE message ADD COLUMN web TEXT NOT NULL DEFAULT '';
        PRAGMA user_version = 8;
        """, obstacle: ("ALTER TABLE message ADD COLUMN web TEXT", "ALTER TABLE message DROP COLUMN web"))
    ]
}

final class MigrationTests: HomeTestCase {
    /// A kind of database, with how the app opens it.
    private struct Kind {
        let steps: [PastVersions.Step]
        let file: String
        let purpose: String
    }

    private let home = Kind(steps: PastVersions.home, file: HomeStore.file, purpose: "home")
    private let chats = Kind(steps: PastVersions.chats, file: "chats-\(PastVersions.kim).v1.db", purpose: "chats/\(PastVersions.kim)")
    private let kim = Account(id: UUID(uuidString: PastVersions.kim)!, name: "Kim", role: .member)

    private func raw(_ kind: Kind, in folder: URL) throws -> CipherDatabase {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try HomeStore.open(folder.appendingPathComponent(kind.file), key: SymmetricKey(data: key), purpose: kind.purpose)
    }

    /// Writes the file as a build of that version left it.
    private func make(_ kind: Kind, version: Int, in folder: URL) throws {
        let db = try raw(kind, in: folder)
        try db.locked {
            for step in kind.steps.prefix(version) {
                try db.execute("PRAGMA foreign_keys = OFF; BEGIN;" + step.sql + "COMMIT; PRAGMA foreign_keys = ON;" + step.rows)
            }
        }
    }

    /// Opens the file the way the app does, which upgrades it.
    private func open(_ kind: Kind, in folder: URL) throws {
        if kind.purpose == "home" { _ = try HomeStore(folder: folder, key: key) } else { _ = try ChatStore(try raw(kind, in: folder)) }
    }

    private func version(_ kind: Kind, in folder: URL) throws -> Int {
        let db = try raw(kind, in: folder)
        return try db.locked { try db.rows("PRAGMA user_version") { $0.int(0) }[0] }
    }

    private func schema(_ kind: Kind, in folder: URL) throws -> [String] {
        let db = try raw(kind, in: folder)
        return try db.locked {
            try db.rows("SELECT type, name, coalesce(sql, '') FROM sqlite_master ORDER BY type, name") {
                [$0.text(0), $0.text(1), $0.text(2).split(whereSeparator: \.isWhitespace).joined(separator: " ")].joined(separator: " | ")
            }
        }
    }

    /// Every row of every table, by column name, so columns added later can be told apart.
    private func contents(_ kind: Kind, in folder: URL) throws -> [String: [[String: String]]] {
        let db = try raw(kind, in: folder)
        return try db.locked {
            var found: [String: [[String: String]]] = [:]
            for table in try db.rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'", read: { $0.text(0) }) {
                let columns = try db.rows("SELECT name FROM pragma_table_info('\(table)')") { $0.text(0) }
                let values = columns.map { "quote(\"\($0)\")" }.joined(separator: ", ")
                found[table] = try db.rows("SELECT \(values) FROM \"\(table)\" ORDER BY rowid") { row in
                    Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, row.text(Int32($0))) })
                }
            }
            return found
        }
    }

    /// Everything that was in the old file is in the new one.
    private func assertKept(_ old: [String: [[String: String]]], _ new: [String: [[String: String]]], _ message: String) {
        for (table, rows) in old {
            let columns = Set(rows.first.map { Array($0.keys) } ?? [])
            XCTAssertEqual(rows, new[table]?.map { $0.filter { columns.contains($0.key) } } ?? [], "\(message), \(table)")
        }
    }

    private func assertSound(_ kind: Kind, in folder: URL, _ message: String) throws {
        let db = try raw(kind, in: folder)
        try db.locked {
            XCTAssertEqual(try db.rows("PRAGMA integrity_check") { $0.text(0) }, ["ok"], message)
            XCTAssertTrue(try db.rows("PRAGMA foreign_key_check") { $0.text(0) }.isEmpty, message)
        }
    }

    private func subfolder(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func testEveryVersionIsCovered() throws {
        for kind in [home, chats] {
            let new = subfolder("new " + kind.steps.count.description)
            try open(kind, in: try { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true); return new }())
            XCTAssertEqual(try version(kind, in: new), kind.steps.count, "Add the new version of \(kind.file) to PastVersions.")
        }
    }

    func testEveryPastVersionOpensWithItsData() throws {
        for kind in [home, chats] {
            let new = subfolder("fresh " + kind.purpose.prefix(4))
            try make(kind, version: 0, in: new)
            try open(kind, in: new)
            let expected = try schema(kind, in: new)
            for version in 1...kind.steps.count {
                let old = subfolder("\(kind.purpose.prefix(4)) \(version)")
                try make(kind, version: version, in: old)
                let before = try contents(kind, in: old)
                // Twice, because the second time must change nothing.
                for _ in 0..<2 {
                    try open(kind, in: old)
                    XCTAssertEqual(try self.version(kind, in: old), kind.steps.count)
                    XCTAssertEqual(try schema(kind, in: old), expected, "from version \(version)")
                    assertKept(before, try contents(kind, in: old), "from version \(version)")
                    try assertSound(kind, in: old, "from version \(version)")
                }
            }
        }
    }

    /// The app can use what it upgraded, starting from the oldest files.
    func testAnOldHomeWorksAfterItsUpgrade() throws {
        try make(home, version: 1, in: folder)
        try make(chats, version: 1, in: folder)
        let store = try HomeStore(folder: folder, key: key)
        XCTAssertEqual(try store.account(session: PastVersions.session)?.name, "Sam", "nobody has to sign in again")
        XCTAssertEqual(try store.people().map(\.status), [.active, .active])
        XCTAssertEqual(try store.providers().map(\.key), ["synthetic-key-0000"])
        XCTAssertEqual(try store.models(of: try XCTUnwrap(UUID(uuidString: PastVersions.provider))).map(\.enabled), [false, true])
        XCTAssertEqual(try store.instructions(), "Be brief.")
        let chat = try XCTUnwrap(try store.chats(of: kim).chats().first)
        XCTAssertEqual(try store.chats(of: kim).messages(in: chat.id).map(\.text), ["Plan it", "Bring soup"])
        XCTAssertNoThrow(try store.chats(of: kim).begin("And dessert?", in: chat.id))
        XCTAssertEqual(try store.runs(of: kim.id), [])
    }

    /// An upgrade that fails at its last change leaves the version before it whole, and works on the next start.
    func testAnUpgradeThatFailsHalfway() throws {
        for kind in [home, chats] {
            for (index, step) in kind.steps.enumerated() {
                guard let obstacle = step.obstacle else { continue }
                // From the version just before, and from the oldest, whose earlier steps are done and stay done.
                for start in Set([1, index]) {
                    let name = "\(kind.purpose.prefix(4)) step \(index + 1) from \(start)"
                    let place = subfolder(name)
                    try make(kind, version: start, in: place)
                    func change(_ sql: String) throws {
                        let db = try raw(kind, in: place)
                        try db.locked { try db.execute(sql) }
                    }
                    let before = try contents(kind, in: place)
                    try change(obstacle.add)
                    XCTAssertThrowsError(try open(kind, in: place), name)
                    XCTAssertEqual(try version(kind, in: place), index, name)
                    let stopped = try schema(kind, in: place)
                    XCTAssertThrowsError(try open(kind, in: place), name)
                    XCTAssertEqual(try schema(kind, in: place), stopped, "trying again adds nothing: \(name)")
                    try change(obstacle.clear)
                    assertKept(before, try contents(kind, in: place), name)
                    try open(kind, in: place)
                    XCTAssertEqual(try version(kind, in: place), kind.steps.count, name)
                    assertKept(before, try contents(kind, in: place), name)
                    try assertSound(kind, in: place, name)
                }
            }
        }
    }

    /// Power is lost while an upgrade is being written. The files are copied as they are on disk at that moment.
    func testAnUpgradeCutOffByAPowerLoss() throws {
        let files = FileManager.default
        for kind in [home, chats] {
            for (index, step) in kind.steps.enumerated() where index > 0 && step.obstacle != nil {
                let name = "\(kind.purpose.prefix(4)) step \(index + 1)"
                let running = subfolder(name), found = subfolder(name + " found")
                try make(kind, version: index, in: running)
                let before = try contents(kind, in: running)
                let whole = try Data(contentsOf: running.appendingPathComponent(kind.file))
                try files.createDirectory(at: found, withIntermediateDirectories: true)
                let db = try raw(kind, in: running)
                try db.locked {
                    // With so little memory, changes reach the disk before they are complete.
                    try db.execute("PRAGMA foreign_keys = OFF; PRAGMA cache_size = 1; BEGIN IMMEDIATE;" + step.sql)
                    try db.execute("CREATE TABLE padding(x); INSERT INTO padding VALUES (randomblob(200000)); DROP TABLE padding;")
                    for file in try files.contentsOfDirectory(atPath: running.path) {
                        try files.copyItem(at: running.appendingPathComponent(file), to: found.appendingPathComponent(file))
                    }
                    try db.execute("ROLLBACK")
                }
                XCTAssertNotEqual(try Data(contentsOf: found.appendingPathComponent(kind.file)), whole, "half written: \(name)")
                XCTAssertTrue(files.fileExists(atPath: found.appendingPathComponent(kind.file + "-journal").path), name)
                try open(kind, in: found)
                XCTAssertEqual(try version(kind, in: found), kind.steps.count, name)
                assertKept(before, try contents(kind, in: found), name)
                try assertSound(kind, in: found, name)
            }
        }
    }

    /// Going back to an earlier build is refused before anything is written. The way back is a copy or a backup.
    func testAnEarlierBuildLeavesNewerDataAlone() throws {
        for kind in [home, chats] {
            try make(kind, version: kind.steps.count, in: folder)
            let db = try raw(kind, in: folder)
            try db.locked { try db.execute("CREATE TABLE later(x); PRAGMA user_version = \(kind.steps.count + 1)") }
            let file = folder.appendingPathComponent(kind.file)
            let before = try Data(contentsOf: file)
            XCTAssertThrowsError(try open(kind, in: folder)) { XCTAssertEqual($0 as? LibraryError, .newer) }
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    /// The install script tries an upgrade on a copy before it touches the home.
    func testAnUpgradeIsRehearsedWithoutChangingTheCopy() throws {
        for version in 1...home.steps.count {
            let place = subfolder("rehearsal \(version)"), copy = place.appendingPathComponent("copy")
            try make(home, version: version, in: copy)
            try make(chats, version: min(version, chats.steps.count), in: copy)
            _ = try Library(file: copy.appendingPathComponent(HomeStore.libraryFile(kim.id)),
                            key: HomeStore.derived(SymmetricKey(data: key), "files/\(PastVersions.kim)"))
            func bytes() throws -> [String: Data] {
                Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(atPath: copy.path).map {
                    ($0, try Data(contentsOf: copy.appendingPathComponent($0)))
                })
            }
            let before = try bytes()
            let found = try UpgradeRehearsal.run(on: copy, key: key)
            XCTAssertEqual([found.people, found.chats, found.messages, found.files], [2, 1, 2, 0], "version \(version)")
            XCTAssertEqual(try bytes(), before, "version \(version)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path), ["copy"], "nothing is left behind")
        }
    }

    func testARehearsalFailsWhenTheUpgradeWould() throws {
        let place = subfolder("rehearsal"), copy = place.appendingPathComponent("copy")
        XCTAssertThrowsError(try UpgradeRehearsal.run(on: copy, key: key), "no home")
        try make(home, version: 3, in: copy)
        try make(chats, version: 1, in: copy)
        XCTAssertThrowsError(try UpgradeRehearsal.run(on: copy, key: Data(repeating: 9, count: 32)), "another key")
        let db = try raw(chats, in: copy)
        try db.locked { try db.execute("PRAGMA user_version = 99") }
        XCTAssertThrowsError(try UpgradeRehearsal.run(on: copy, key: key)) { XCTAssertEqual($0 as? LibraryError, .newer) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path), ["copy"])
    }

    /// The upgrade is made to lose or change one thing, which the comparison has to notice.
    func testARehearsalNoticesWhatAnUpgradeLoses() throws {
        let changes = ["DELETE FROM schedule", "UPDATE setting SET value = 'x' WHERE name = 'instructions'", "UPDATE account SET role = 'admin' WHERE name = 'Kim'",
                       "DELETE FROM allowance", "UPDATE usage SET output = output + 1", "DROP TABLE run"]
        for (index, change) in changes.enumerated() {
            let copy = subfolder("loses \(index)").appendingPathComponent("copy")
            try make(home, version: 7, in: copy)
            try make(chats, version: 3, in: copy)
            let db = try raw(home, in: copy)
            // Runs in the middle of the upgrade, at the first change to a row that version 9 makes.
            if change.hasPrefix("DROP") {
                try db.locked { try db.execute(change) }
                XCTAssertNoThrow(try UpgradeRehearsal.run(on: copy, key: key), "what was gone before isn't the upgrade's doing")
            } else {
                try db.locked { try db.execute("CREATE TRIGGER slip AFTER UPDATE OF provider_id ON usage BEGIN \(change); END") }
                XCTAssertThrowsError(try UpgradeRehearsal.run(on: copy, key: key), change) {
                    guard case UpgradeRehearsal.Problem.changed = $0 else { return XCTFail("\(change): \($0)") }
                }
            }
        }
    }

    func testARehearsalAllowsOnlyDeletedProjectsToGo() throws {
        let copy = subfolder("projects").appendingPathComponent("copy"), gone = UUID(), kept = UUID()
        do {
            let store = try { try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true); return try HomeStore(folder: copy, key: key) }()
            for project in [gone, kept] {
                try store.db.locked { try store.db.execute("INSERT INTO project VALUES (?, 'P', 0)", [.text(project.uuidString)]) }
                _ = try store.library(ofProject: project)
            }
        }
        XCTAssertNoThrow(try UpgradeRehearsal.run(on: copy, key: key))
        let db = try raw(home, in: copy)
        try db.locked { try db.execute("UPDATE project SET deleted = 1 WHERE id = ?", [.text(gone.uuidString)]) }
        XCTAssertNoThrow(try UpgradeRehearsal.run(on: copy, key: key))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent(HomeStore.projectFile(gone)).path), "the copy itself is only read")
    }

    func testARehearsalAllowsAReplyThatWasCutOff() throws {
        let copy = subfolder("cut off").appendingPathComponent("copy")
        try make(home, version: 7, in: copy)
        try make(chats, version: 3, in: copy)
        let db = try raw(chats, in: copy)
        try db.locked { try db.execute("UPDATE message SET state = 'pending' WHERE role = 'assistant'") }
        XCTAssertEqual(try UpgradeRehearsal.run(on: copy, key: key).messages, 2)
    }

    func testARehearsalRefusesAnUnfinishedRestoreAndLinks() throws {
        let files = FileManager.default
        let copy = subfolder("odd").appendingPathComponent("copy"), outside = subfolder("outside")
        try make(home, version: 3, in: copy)
        try make(home, version: 3, in: outside)
        let sentinel = outside.appendingPathComponent(home.file)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sentinel.path)
        let bytes = try Data(contentsOf: sentinel)
        func assertRefused(_ problem: UpgradeRehearsal.Problem) throws {
            XCTAssertThrowsError(try UpgradeRehearsal.run(on: copy, key: key)) { XCTAssertEqual($0 as? UpgradeRehearsal.Problem, problem) }
            XCTAssertEqual(try Data(contentsOf: sentinel), bytes)
            XCTAssertEqual(try files.attributesOfItem(atPath: sentinel.path)[.posixPermissions] as? Int, 0o644)
        }
        // A file, a folder of a restore, and something deeper.
        let library = copy.appendingPathComponent(HomeStore.libraryFile(nil)), restore = copy.appendingPathComponent(HomeStore.decided)
        try files.createSymbolicLink(at: library, withDestinationURL: sentinel)
        try assertRefused(.link(library.lastPathComponent))
        try files.removeItem(at: library)
        try files.createSymbolicLink(at: restore, withDestinationURL: outside)
        try assertRefused(.link(restore.lastPathComponent))
        try files.removeItem(at: restore)
        try files.createDirectory(at: restore, withIntermediateDirectories: false)
        try assertRefused(.unfinishedRestore)
        try files.createSymbolicLink(at: restore.appendingPathComponent(home.file), withDestinationURL: sentinel)
        try assertRefused(.link(home.file))
        // The home itself.
        try files.removeItem(at: copy)
        try files.createSymbolicLink(at: copy, withDestinationURL: outside)
        try assertRefused(.link("copy"))
    }

    /// Backups began with version 4. One made then opens on a new Mac today.
    func testBackupsOfPastVersionsOpen() throws {
        for past in 4...home.steps.count {
            let old = subfolder("backup \(past)"), new = subfolder("new \(past)")
            try make(home, version: past, in: old)
            // Chat files moved to their version 2 together with version 5 of the accounts file.
            try make(chats, version: past < 5 ? 1 : past < 7 ? 2 : 3, in: old)
            var bytes = Data(), listed: [BackupFormat.Contents.File] = []
            for name in [chats.file, home.file] {
                let file = old.appendingPathComponent(name)
                let found = try BackupFormat.digest(of: file)
                listed.append(.init(name: name, size: found.size, digest: found.digest))
                bytes += try Data(contentsOf: file)
            }
            let code = PrintedCode.random(), file = subfolder("backup file \(past)"), newKey = Data(repeating: 9, count: 32)
            try (try BackupFormat.header(.init(key: key, made: Date(), files: listed), code: code) + bytes).write(to: file)
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
            let store = try HomeStore.prepareRestore(file, code: code, in: new, key: newKey).install()
            XCTAssertEqual(try store.people().map(\.name), ["Sam", "Kim"], "version \(past)")
            XCTAssertEqual(try store.usage(of: kim.id, now: Date(timeIntervalSince1970: 1_767_268_800)).limit, 5000)
            XCTAssertEqual(try store.chats(of: kim).chats().map(\.title), ["Picnic"])
            XCTAssertNil(try store.account(session: PastVersions.session), "sessions don't move")
        }
    }
}
