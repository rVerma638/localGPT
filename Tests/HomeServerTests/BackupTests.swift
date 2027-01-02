import ChatCore
import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer

final class BackupTests: HomeTestCase {
    private let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    /// A new Mac makes its own main key.
    private let newKey = Data(repeating: 9, count: 32)

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: elsewhere)
        try super.tearDownWithError()
    }

    private func download(_ browser: Browser, expect status: Int = 200) async throws -> Data {
        let response = try await browser.client.execute(uri: "/api/backup", method: .post, headers: [
            .authorization: "Bearer " + (browser.session ?? ""), .origin: "http://localhost", .contentType: "application/json"
        ], body: ByteBuffer(string: "{}")) { $0 }
        XCTAssertEqual(Int(response.status.code), status)
        return Data(response.body.readableBytesView)
    }

    private func restore(_ client: any TestClientProtocol, _ file: Data, code: String, setup: String) async throws -> Int {
        try await client.execute(uri: "/api/restore", method: .post, headers: [
            .origin: "http://localhost", .contentType: "application/octet-stream",
            .init("X-Setup-Code")!: setup, .init("X-Backup-Code")!: code
        ], body: ByteBuffer(bytes: file)) { Int($0.status.code) }
    }

    func testAHomeMovesToANewMac() async throws {
        var backup = Data(), code = "", chatID = "", oldSession: String?, link = ""
        try await withHome { owner, server, _, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Remember the picnic"])
            chatID = try XCTUnwrap(chat["id"] as? String)
            _ = try await kim.finishedReply(in: chatID)
            link = try await owner.invite("Robin")
            try await kim.add("Diary.txt", Data("The heron came back.".utf8))
            try await owner.add("House.txt", Data("The heron pond needs a net.".utf8), shared: true)
            _ = try await self.download(owner, expect: 409)
            _ = try await self.download(kim, expect: 403)
            try await kim.call(.post, "/api/backup/code", ["current": "a family password"], expect: 403)
            try await owner.call(.post, "/api/backup/code", ["current": "a wrong password"], expect: 400)
            func ask() async throws -> String {
                let made = try await owner.object(.post, "/api/backup/code", ["current": "correct horse battery"])
                return try XCTUnwrap(made["code"] as? String)
            }
            code = try await ask()
            let again = try await ask()
            XCTAssertEqual(code, again, "one page opens every backup")
            backup = try await self.download(owner)
            oldSession = kim.session
            let left = try FileManager.default.contentsOfDirectory(atPath: self.folder.path).filter { !$0.hasSuffix(".db") }
            XCTAssertEqual(left, [], "the copies are removed")
        }
        // Nothing shorter: three letters turn up in encrypted bytes by chance.
        for text in [secret, "picnic", "Robin", "heron", code] { XCTAssertNil(backup.range(of: Data(text.utf8)), text) }
        XCTAssertNil(backup.range(of: key))

        try await checkOnNewMac(backup, code: code, chatID: chatID, oldSession: oldSession, link: link)
    }

    private func checkOnNewMac(_ backup: Data, code: String, chatID: String, oldSession: String?, link: String) async throws {
        let server = try HomeServer(folder: elsewhere, key: newKey)
        try await server.application().test(.router) { client in
            let refused = try await self.restore(client, backup, code: code, setup: "guess")
            XCTAssertEqual(refused, 403)
            let wrong = try await self.restore(client, backup, code: "00000-00000-00000-00000-00000", setup: server.setupCode)
            XCTAssertEqual(wrong, 400)
            var damaged = backup
            damaged[damaged.count - 100] ^= 1
            for file in [damaged, backup.dropLast(1), backup + Data([0]), Data("something else".utf8), Data()] {
                let status = try await self.restore(client, Data(file), code: code, setup: server.setupCode)
                XCTAssertEqual(status, 400)
            }
            // A failed attempt leaves the new Mac as it was.
            let files = try FileManager.default.contentsOfDirectory(atPath: self.elsewhere.path)
            XCTAssertEqual(Set(files), ["home.v1.db", DeviceAccess.file, Connections.file])
            XCTAssertFalse(try server.store.hasOwner())

            let done = try await self.restore(client, backup, code: code.lowercased(), setup: server.setupCode)
            XCTAssertEqual(done, 204)
            let kim = Browser(client), owner = Browser(client)
            kim.session = oldSession
            try await kim.call(.get, "/api/chats", expect: 401)
            try await kim.call(.post, "/api/join/check", ["code": link], expect: 404)
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let chat = try await kim.object(.get, "/api/chats/\(chatID)")
            XCTAssertEqual((chat["messages"] as? [[String: Any]])?.map { $0["text"] as? String }, ["Remember the picnic", "Hello there"])
            let found = try await kim.call(.post, "/api/files/search", ["text": "heron"]) as? [[String: Any]]
            XCTAssertEqual(Set((found ?? []).compactMap { $0["title"] as? String }), ["Diary.txt", "House.txt"])
            try await owner.call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"])
            let ownersFiles = try await owner.files()
            XCTAssertEqual(Array(ownersFiles.keys), ["House.txt"])
            XCTAssertEqual(try server.store.providers().map(\.key), [secret])
            // A home with an owner is never replaced.
            let second = try await self.restore(client, backup, code: code, setup: server.setupCode)
            XCTAssertEqual(second, 409)
        }
        // The files now belong to the new Mac's key alone.
        XCTAssertNoThrow(try HomeServer(folder: elsewhere, key: newKey))
        XCTAssertThrowsError(try HomeServer(folder: elsewhere, key: key))
    }

    func testANewCodeOpensOnlyLaterBackups() async throws {
        let store = try HomeStore(folder: folder, key: key)
        let password = try PasswordHash("correct horse battery")
        let owner = try store.createOwner(name: "Sam", password: password)
        func file() throws -> URL {
            let made = try store.prepareBackup(for: owner.id)
            var data = made.header
            for part in made.files { data += try Data(contentsOf: part) }
            XCTAssertEqual(data.count, made.size)
            let url = elsewhere.appendingPathComponent(UUID().uuidString)
            try data.write(to: url)
            return url
        }
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let first = try store.backupCode(for: owner.id, password: password, replace: false)
        let early = try file()
        let second = try store.backupCode(for: owner.id, password: password, replace: true)
        let late = try file()
        XCTAssertNotEqual(first, second)
        let target = elsewhere.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        XCTAssertThrowsError(try HomeStore.prepareRestore(late, code: first, in: target, key: newKey))
        XCTAssertThrowsError(try HomeStore.prepareRestore(early, code: second, in: target, key: newKey))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
        XCTAssertEqual(try HomeStore.prepareRestore(early, code: first, in: target, key: newKey).install().people().map(\.name), ["Sam"])
    }

    func testABackupTooLargeToRestoreIsNotMade() throws {
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery"))
        _ = try store.backupCode(for: owner.id, password: try XCTUnwrap(try store.account(named: "Sam")).password, replace: false)
        // The time inside a backup varies in length, so two backups can differ by a few bytes.
        let size = try store.prepareBackup(for: owner.id).size
        XCTAssertNoThrow(try store.prepareBackup(for: owner.id, limit: size + 100))
        XCTAssertThrowsError(try store.prepareBackup(for: owner.id, limit: size - 100)) {
            XCTAssertTrue(($0 as? HomeError)?.localizedDescription.contains("no backup was made") == true, "\($0)")
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasSuffix(".db") }
        XCTAssertEqual(left, [], "the copies are removed")
    }

    func testABackupFromANewerVersionSaysSo() throws {
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery"))
        let code = try store.backupCode(for: owner.id, password: try XCTUnwrap(try store.account(named: "Sam")).password, replace: false)
        try store.db.locked { try store.db.execute("PRAGMA user_version = 99") }
        let made = try store.prepareBackup(for: owner.id)
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let file = target.appendingPathComponent("backup")
        try (try made.files.reduce(made.header) { $0 + (try Data(contentsOf: $1)) }).write(to: file)
        XCTAssertThrowsError(try HomeStore.prepareRestore(file, code: code, in: target, key: Data(repeating: 9, count: 32))) {
            XCTAssertTrue(($0 as? HomeError)?.localizedDescription.contains("newer") == true, "\($0)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["backup"], "nothing is left behind")
    }

    // MARK: Another owner

    func testATakeoverEndsTheOldBackupCode() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let sam = Browser(client), alex = Browser(client)
            try await self.setUp(sam, server)
            try await alex.join(try await sam.invite("Alex", role: "admin"))
            func code(_ browser: Browser, _ password: String) async throws -> String {
                let made = try await browser.object(.post, "/api/backup/code", ["current": password])
                return try XCTUnwrap(made["code"] as? String)
            }
            let old = try await code(sam, "correct horse battery")
            let early = try await self.download(sam)
            let made = try await sam.object(.post, "/api/recovery", ["current": "correct horse battery"])
            try await alex.call(.post, "/api/recovery/use", ["code": try XCTUnwrap(made["code"] as? String)])

            // The new owner starts without a code, and the earlier owner is an admin like any other.
            let state = try await alex.object(.get, "/api/backup")
            XCTAssertEqual(state["hasCode"] as? Bool, false)
            XCTAssertNil(state["last"])
            _ = try await self.download(alex, expect: 409)
            _ = try await self.download(sam, expect: 403)
            try await sam.call(.get, "/api/backup", expect: 403)
            try await sam.call(.post, "/api/backup/code", ["current": "correct horse battery"], expect: 403)

            let new = try await code(alex, "a family password")
            XCTAssertNotEqual(old, new)
            let late = try await self.download(alex)
            func open(_ data: Data, _ code: String) throws -> [String] {
                let file = try self.newFolder().appendingPathComponent("backup")
                try data.write(to: file)
                return try HomeStore.prepareRestore(file, code: code, in: try self.newFolder(), key: self.newKey).install().people().map(\.name)
            }
            XCTAssertEqual(try open(early, old), ["Sam", "Alex"])
            XCTAssertEqual(try open(late, new), ["Alex", "Sam"])
            XCTAssertThrowsError(try open(late, old))
            XCTAssertThrowsError(try open(early, new))

            let events = "\(try server.store.events())"
            for code in [old, new] { XCTAssertFalse(events.contains(code)) }
        }
    }

    /// An old backup and its code must not give away a later one, whose databases follow the sealed list as they are.
    func testAnEarlierBackupsKeyDoesNotOpenALaterOne() throws {
        let store = try HomeStore(folder: folder, key: key)
        let password = try PasswordHash("correct horse battery")
        let owner = try store.createOwner(name: "Sam", password: password)
        let old = try store.backupCode(for: owner.id, password: password, replace: false)
        let early = try BackupFormat.unpack(try file(try store.prepareBackup(for: owner.id)), code: old, into: try newFolder())
        _ = try store.backupCode(for: owner.id, password: password, replace: true)
        let late = try store.prepareBackup(for: owner.id)
        let database = try XCTUnwrap(late.files.first { $0.lastPathComponent == HomeStore.file })
        for known in [early.key, key] {
            let opened = try HomeStore.open(database, key: SymmetricKey(data: known), purpose: "home")
            XCTAssertThrowsError(try opened.locked { try opened.rows("SELECT count(*) FROM sqlite_master") { $0.int(0) } })
        }
        XCTAssertNoThrow(try HomeStore(folder: folder, key: key), "the home keeps its own key")
    }

    /// Backups made before each had a key of its own.
    func testABackupWithTheMainKeyStillOpens() throws {
        let store = try HomeStore(folder: folder, key: key)
        _ = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery"))
        let code = PrintedCode.random(), database = folder.appendingPathComponent(HomeStore.file)
        let found = try BackupFormat.digest(of: database)
        let contents = BackupFormat.Contents(key: key, made: Date(), files: [.init(name: HomeStore.file, size: found.size, digest: found.digest)])
        let backup = try newFolder().appendingPathComponent("backup")
        try (try BackupFormat.header(contents, code: code) + Data(contentsOf: database)).write(to: backup)
        XCTAssertEqual(try HomeStore.prepareRestore(backup, code: code, in: try newFolder(), key: newKey).install().people().map(\.name), ["Sam"])
    }

    func testADownloadStopsWhenItsOwnerChangesOrSignsOut() async throws {
        let password = try PasswordHash("correct horse battery")
        for takeover in [true, false] {
            let home = try newFolder()
            let server = try HomeServer(folder: home, key: key)
            let store = server.store
            let sam = try store.createOwner(name: "Sam", password: password)
            let alex = try store.useLink(try store.invite(name: "Alex", role: .admin, by: sam.id).link, password: password)
            let session = try store.createSession(for: sam, password: password)
            _ = try store.backupCode(for: sam.id, password: password, replace: false)
            // A second database, so there are several parts.
            try store.library(of: sam.id).add(try document("Diary"))
            let recovery = try store.makeRecoveryCode(by: sam.id, password: password)
            let request = Request(head: .init(method: .post, scheme: "http", authority: "localhost", path: "/api/backup",
                                              headerFields: [.authorization: "Bearer " + session]), body: .init(buffer: ByteBuffer()))
            let backup = try store.prepareBackup(for: sam.id)
            var parts = 0
            do {
                try await server.send(backup, for: request) { _ in
                    parts += 1
                    guard parts == 2 else { return }
                    if takeover { _ = try store.takeOver(alex.id, code: recovery) } else { try store.endSession(session) }
                }
                XCTFail("The download went on")
            } catch { XCTAssertEqual(error as? HomeError, takeover ? .notYours : .signIn) }
            XCTAssertEqual(parts, 2, "of at least \(backup.files.count + 1)")
            XCTAssertGreaterThan(backup.files.count, 1)
            XCTAssertNil(try store.backupState().last)
            XCTAssertFalse(try store.events().contains { $0.kind == .backupMade })
            if takeover { XCTAssertThrowsError(try store.prepareBackup(for: sam.id)) { XCTAssertEqual($0 as? HomeError, .notYours) } }
        }
    }

    // MARK: One moment

    /// Someone joins, chats and adds a file while each part of the backup is being copied.
    func testABackupHoldsOneMomentWhileOthersWrite() throws {
        let password = try PasswordHash("correct horse battery")
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: password)
        let code = try store.backupCode(for: owner.id, password: password, replace: false)
        let provider = Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "http://localhost/v1")!, key: secret)
        _ = try store.chats(of: owner).create(provider: provider.id, named: provider.name, model: "small", prompt: "Before")
        try store.library(of: owner.id).add(try document("Before"))
        try store.library(of: nil).add(try document("Before"))

        let writers = DispatchGroup(), problems = Problems()
        var copies = 0
        let made = try store.prepareBackup(for: owner.id) { _ in
            copies += 1
            let number = copies, finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: writers) {
                defer { finished.signal() }
                do {
                    // Each step leaves a mark in another database, always in this order.
                    _ = try store.chats(of: owner).create(provider: provider.id, named: provider.name, model: "small", prompt: "During \(number)")
                    try store.library(of: owner.id).add(try self.document("During \(number)"))
                    try store.library(of: nil).add(try self.document("During \(number)"))
                    let link = try store.invite(name: "Guest \(number)", role: .member, by: owner.id).link
                    let guest = try store.useLink(link, password: password)
                    _ = try store.chats(of: guest).create(provider: provider.id, named: provider.name, model: "small", prompt: "Hello")
                } catch { problems.add(error) }
            }
            // Time enough to finish, if nothing holds the writer back.
            _ = finished.wait(timeout: .now() + 0.5)
        }
        XCTAssertEqual(writers.wait(timeout: .now() + 30), .success, "writers go on after the copies")
        XCTAssertEqual(problems.all.map { "\($0)" }, [])
        XCTAssertEqual(copies, 4)

        let restored = try HomeStore.prepareRestore(try file(made), code: code, in: try newFolder(), key: newKey).install()
        XCTAssertEqual(try restored.people().map(\.name), ["Sam"])
        XCTAssertEqual(try restored.chats(of: owner).chats().map(\.title), ["Before"])
        XCTAssertEqual(try restored.library(of: owner.id).entries().map(\.title), ["Before"])
        XCTAssertEqual(try restored.library(of: nil).entries().map(\.title), ["Before"])
        XCTAssertEqual(try store.people().count, 5, "the home itself has everyone")
        XCTAssertEqual(try store.chats(of: owner).chats().count, 5)
    }

    // MARK: An interrupted restore

    /// Keeps a copy of the folder as each step leaves it, which is what a crash there would leave, and starts from every copy.
    func testARestoreInterruptedAnywhereIsWholeOrAbsent() async throws {
        let (backup, code, person) = try sample()
        let target = try newFolder(), images = try newFolder()
        _ = try HomeStore(folder: target, key: newKey)
        // An earlier version's interrupted restore left this one.
        try HomeStore(folder: target, key: newKey).library(of: nil).add(try document("Stray"))
        var steps: [String] = []
        func keep(_ step: String) throws {
            steps.append(step)
            try FileManager.default.copyItem(at: target, to: images.appendingPathComponent(step))
        }
        let prepared = try HomeStore.prepareRestore(backup, code: code, in: target, key: newKey)
        try keep("prepared")
        _ = try prepared.install(step: keep)
        XCTAssertEqual(steps, ["prepared", "cleared", "decided", HomeStore.chatFile(person), HomeStore.libraryFile(person),
                               HomeStore.libraryFile(nil), HomeStore.file, "done"])

        for step in steps {
            let image = images.appendingPathComponent(step)
            let server = try await HomeServer.open(folder: image, key: newKey, port: 0)
            let left = try FileManager.default.contentsOfDirectory(atPath: image.path)
            XCTAssertFalse(left.contains { $0.hasPrefix(HomeStore.scratch) || $0 == HomeStore.decided }, step)
            if ["prepared", "cleared"].contains(step) {
                XCTAssertFalse(try server.store.hasOwner(), step)
                try await server.application().test(.router) { client in
                    let owner = Browser(client)
                    try await self.setUp(owner, server)
                    let files = try await owner.files()
                    XCTAssertEqual(Array(files.keys), [], step)
                }
            } else {
                try check(server.store, person, step)
            }
            // The stray file is kept either way.
            let aside = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: image.path).first { $0.hasPrefix("set-aside-") }, step)
            let stray = image.appendingPathComponent(aside).appendingPathComponent(HomeStore.libraryFile(nil))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path), step)
        }
        // The backup still works after all of this.
        XCTAssertNoThrow(try HomeStore.prepareRestore(backup, code: code, in: try newFolder(), key: newKey))
    }

    /// The files fail to move, but the server goes on running.
    func testSetupWaitsForAnUnfinishedRestore() async throws {
        let (backup, code, person) = try sample()
        let target = try newFolder()
        let server = try HomeServer(folder: target, key: newKey)
        // A folder in the way of one of the files.
        let obstacle = target.appendingPathComponent(HomeStore.libraryFile(person))
        let prepared = try HomeStore.prepareRestore(backup, code: code, in: target, key: newKey)
        XCTAssertThrowsError(try prepared.install { step in
            if step == "decided" { try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false) }
        }) { XCTAssertEqual($0 as? HomeError, HomeStore.unfinishedRestore) }
        try await server.application().test(.router) { client in
            try await Browser(client).call(.post, "/api/setup", ["code": server.setupCode, "name": "Eve", "password": "correct horse battery"], expect: 409)
            let again = try await self.restore(client, try Data(contentsOf: backup), code: code, setup: server.setupCode)
            XCTAssertEqual(again, 409)
        }
        XCTAssertFalse(try server.store.hasOwner())
        try FileManager.default.removeItem(at: obstacle)
        try check(try await HomeServer.open(folder: target, key: newKey, port: 0).store, person, "reopened")
    }

    func testAnUnfinishedRestoreNeverReplacesAnOwner() async throws {
        let (backup, code, person) = try sample()
        let target = try newFolder()
        let prepared = try HomeStore.prepareRestore(backup, code: code, in: target, key: newKey)
        struct Crash: Error {}
        XCTAssertThrowsError(try prepared.install { if $0 == "decided" { throw Crash() } })
        _ = try HomeStore(folder: target, key: newKey).createOwner(name: "Robin", password: try PasswordHash("correct horse battery"))
        let opened = try await HomeServer.open(folder: target, key: newKey, port: 0)
        XCTAssertEqual(try opened.store.people().map(\.name), ["Robin"])
        let aside = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: target.path).first { $0.hasPrefix("set-aside-") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent(aside).appendingPathComponent(HomeStore.chatFile(person)).path))
    }

    /// A backup of a home with one person, a chat, a private file and a shared one.
    private func sample() throws -> (backup: URL, code: String, person: UUID) {
        let store = try HomeStore(folder: folder, key: key)
        let password = try PasswordHash("correct horse battery")
        let owner = try store.createOwner(name: "Sam", password: password)
        let code = try store.backupCode(for: owner.id, password: password, replace: false)
        let provider = Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "http://localhost/v1")!, key: secret)
        _ = try store.chats(of: owner).create(provider: provider.id, named: provider.name, model: "small", prompt: "Picnic")
        try store.library(of: owner.id).add(try document("Diary"))
        try store.library(of: nil).add(try document("House"))
        return (try file(try store.prepareBackup(for: owner.id)), code, owner.id)
    }

    private func check(_ store: HomeStore, _ person: UUID, _ step: String) throws {
        let owner = try XCTUnwrap(try store.people().first, step)
        XCTAssertEqual(owner.id, person, step)
        XCTAssertEqual(try store.chats(of: Account(id: person, name: "Sam", role: .owner)).chats().map(\.title), ["Picnic"], step)
        XCTAssertEqual(try store.library(of: person).entries().map(\.title), ["Diary"], step)
        XCTAssertEqual(try store.library(of: nil).entries().map(\.title), ["House"], step)
    }

    private func newFolder() throws -> URL {
        let made = elsewhere.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        return made
    }

    private func file(_ made: PreparedBackup) throws -> URL {
        let url = try newFolder().appendingPathComponent("backup")
        try (try made.files.reduce(made.header) { $0 + (try Data(contentsOf: $1)) }).write(to: url)
        return url
    }

    private func document(_ title: String) throws -> KnowledgeSource {
        guard case .note(let note) = try FileImport.content(title: title, bytes: Data("About \(title)".utf8)) else { throw HomeError.storage }
        return note
    }

    private final class Problems: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [any Error] = []
        var all: [any Error] { lock.withLock { found } }
        func add(_ error: any Error) { lock.withLock { found.append(error) } }
    }

    func testOnlyKnownFileNamesAreUnpacked() {
        XCTAssertEqual(HomeStore.purpose(ofFile: "home.v1.db"), "home")
        XCTAssertNotNil(HomeStore.purpose(ofFile: HomeStore.chatFile(UUID())))
        for name in ["../home.v1.db", "chats-../../x.v1.db", "chats-.v1.db", "server.lock", "/etc/passwd", ""] {
            XCTAssertNil(HomeStore.purpose(ofFile: name), name)
        }
    }
}
