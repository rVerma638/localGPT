import ChatCore
import CryptoKit
import Foundation
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// Every sample is invented. No real localGPT.app folder is looked for or opened.
final class MigrationPreviewTests: HomeTestCase {
    private let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: app)
        try super.tearDownWithError()
    }

    /// Every file with its bytes and the time it changed.
    private func image(_ folder: URL) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder.path).map { name in
            let file = folder.appendingPathComponent(name)
            let found = try FileManager.default.attributesOfItem(atPath: file.path)
            let bytes = found[.type] as? FileAttributeType == .typeDirectory ? "folder" : SHA256.hash(data: try Data(contentsOf: file)).description
            return (name, "\(bytes) \(String(describing: found[.modificationDate]))")
        })
    }

    private func withDesktop(key: Data = DesktopSample.key, _ body: @escaping (Browser, HomeServer) async throws -> Void) async throws {
        let server = try HomeServer(folder: folder, key: self.key, desktop: DesktopSource(folder: app, key: key))
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            try await self.setUp(browser, server)
            try await body(browser, server)
        }
    }

    private func counts(_ preview: [String: Any]) throws -> [String: [Int]] {
        let parts = try XCTUnwrap(preview["parts"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: parts.map { ($0["kind"] as? String ?? "", [$0["found"] as? Int ?? -1, $0["duplicates"] as? Int ?? -1]) })
    }

    func testThePreviewMatchesTheSampleAndChangesNothing() async throws {
        try DesktopSample.write(to: app)
        try await withDesktop { owner, server in
            let state = try await owner.object(.get, "/api/migration")
            XCTAssertEqual(state["available"] as? Bool, true)
            // Opens the person's files, which are made when they are first needed.
            _ = try await owner.object(.post, "/api/migration/preview", [:])
            let source = try self.image(self.app), home = try self.image(self.folder)

            let preview = try await owner.object(.post, "/api/migration/preview", [:])
            let found = try self.counts(preview)
            // One of the files is there twice.
            XCTAssertEqual(found, ["chats": [4, 0], "files": [2, 1], "facts": [1, 0], "digests": [1, 0], "schedules": [1, 0], "results": [1, 0]])
            let unmatched = try XCTUnwrap(preview["unmatched"] as? [[String: Any]])
            XCTAssertEqual(unmatched.map { "\($0["service"] ?? "") \($0["chats"] ?? "")" }, ["OpenAI 2", "NVIDIA 1", "the offline demo 1"])
            XCTAssertEqual(preview["hasInstructions"] as? Bool, true)
            let problems = try XCTUnwrap(preview["problems"] as? [String])
            XCTAssertEqual(problems.map { String($0.prefix(18)) }, ["1 chat uses a file", "1 question never g", "1 digest result co"])

            XCTAssertEqual(try self.image(self.app), source, "the app's data")
            XCTAssertEqual(try self.image(self.folder), home, "Home's data, with no copy left behind")

            // Nothing from the data itself, and no key or place.
            let answer = String(decoding: try JSONSerialization.data(withJSONObject: preview, options: .withoutEscapingSlashes), as: UTF8.self)
            for secret in DesktopSample.texts + DesktopSample.titles + [DesktopSample.instructions, "sample-model", self.app.path, self.app.lastPathComponent,
                                                                        DesktopSample.key.base64EncodedString(), "SHA256"] {
                XCTAssertFalse(answer.contains(secret), secret)
            }
        }
    }

    func testWhatIsAlreadyInHomeIsCountedOnce() async throws {
        try DesktopSample.write(to: app)
        try await withDesktop { owner, server in
            let member = Browser(owner.client)
            try await member.join(try await owner.invite("Kim"))
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account), kim = try XCTUnwrap(try server.store.account(named: "Kim")?.account)
            let scratch = self.app.appendingPathExtension("scratch")
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let contents = try DesktopReader(folder: self.app, key: DesktopSample.key, scratch: scratch).contents
            /// Saves the sample's first chat, first file, fact and digest for someone, as they could have been typed in.
            func save(for person: Account) throws {
                let library = try server.store.library(of: person.id)
                let week = try KnowledgeSource(kind: .note, title: "Another name.md", bytes: Data("- [ ] renew the lake permit\n".utf8))
                try library.add(week)
                try library.add(try KnowledgeSource(kind: .fact, title: DesktopSample.titles[1], bytes: Data("The shed opens at nine.".utf8)))
                try server.store.addDigest(DesktopSample.titles[2], files: [week.id], for: person.id)
                let chats = try server.store.chats(of: person), provider = Provider(id: UUID(), name: "Any", kind: .openAI, address: URL(string: "https://example.com")!, key: "")
                let chat = try chats.create(provider: provider, model: "m", prompt: contents.chats[0].lines[0].text)
                try chats.db.locked {
                    for line in contents.chats[0].lines {
                        try chats.db.execute("INSERT INTO message(chat_id, role, text, state, note, citations, input_tokens, output_tokens, created) VALUES (?, ?, ?, 'done', '', '', 0, 0, 1)",
                                             [.text(chat.id.uuidString), .text(line.kind == .answer ? "assistant" : "user"), .text(line.text)])
                    }
                }
            }
            // Another person's things say nothing, not even that they exist.
            try save(for: kim)
            var found = try self.counts(try await owner.object(.post, "/api/migration/preview", [:]))
            XCTAssertEqual(found["chats"], [4, 0])
            XCTAssertEqual(found["files"], [2, 1])
            XCTAssertEqual(found["facts"], [1, 0])
            XCTAssertEqual(found["digests"], [1, 0])
            try save(for: sam)
            found = try self.counts(try await owner.object(.post, "/api/migration/preview", [:]))
            XCTAssertEqual(found, ["chats": [4, 1], "files": [2, 2], "facts": [1, 1], "digests": [1, 1], "schedules": [1, 0], "results": [1, 0]])
        }
    }

    func testDataThatCannotBeReadIsExplained() async throws {
        try DesktopSample.write(to: app)
        try await withDesktop(key: Data(repeating: 9, count: 32)) { owner, _ in
            let before = try self.image(self.folder)
            let answer = try await owner.call(.post, "/api/migration/preview", [:], expect: 400) as? [String: Any]
            let words = try XCTUnwrap(answer?["error"] as? String)
            XCTAssertTrue(words.hasPrefix("This key doesn’t open"), words)
            XCTAssertFalse(words.contains(self.app.lastPathComponent))
            XCTAssertEqual(try self.image(self.folder), before)
        }
    }

    /// As both apps start the server today.
    func testWithoutASourceThereIsNoPreview() async throws {
        try await withHome { owner, _, _, _ in
            let state = try await owner.object(.get, "/api/migration")
            XCTAssertEqual(state["available"] as? Bool, false)
            try await owner.call(.post, "/api/migration/preview", ["folder": "/", "key": "AAAA"], expect: 404)
        }
    }
}
