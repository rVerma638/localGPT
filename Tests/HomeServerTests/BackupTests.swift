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
            XCTAssertEqual(files, ["home.v1.db"])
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
            let made = try store.prepareBackup()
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
        let size = try store.prepareBackup().size
        XCTAssertNoThrow(try store.prepareBackup(limit: size + 100))
        XCTAssertThrowsError(try store.prepareBackup(limit: size - 100)) {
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
        let made = try store.prepareBackup()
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

    func testOnlyKnownFileNamesAreUnpacked() {
        XCTAssertEqual(HomeStore.purpose(ofFile: "home.v1.db"), "home")
        XCTAssertNotNil(HomeStore.purpose(ofFile: HomeStore.chatFile(UUID())))
        for name in ["../home.v1.db", "chats-../../x.v1.db", "chats-.v1.db", "server.lock", "/etc/passwd", ""] {
            XCTAssertNil(HomeStore.purpose(ofFile: name), name)
        }
    }
}
