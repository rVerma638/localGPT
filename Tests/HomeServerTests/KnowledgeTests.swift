import ChatCore
import Foundation
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer
#if canImport(PDFKit)
import CoreText
import PDFKit
#endif

final class KnowledgeTests: HomeTestCase {
    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    func testPrivateFilesStayPrivateAndSharedOnesAreForEveryone() async throws {
        try await withHome { owner, _, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await owner.add("Surprise.txt", self.bytes("The birthday lantern is hidden in the attic."))
            try await owner.add("House.txt", self.bytes("The boiler lantern code is 4417."), shared: true)
            try await kim.add("Diary.txt", self.bytes("Kim's lantern diary."))
            try await kim.add("Mine.txt", self.bytes("Anything"), shared: true, expect: 403)

            let ownersFiles = try await owner.files(), kimsFiles = try await kim.files()
            XCTAssertEqual(Set(ownersFiles.keys), ["Surprise.txt", "House.txt"])
            XCTAssertEqual(Set(kimsFiles.keys), ["Diary.txt", "House.txt"])
            let secretID = try XCTUnwrap(ownersFiles["Surprise.txt"]), house = try XCTUnwrap(kimsFiles["House.txt"])

            // Every way to reach the private file fails, also with its ID.
            kim.received = ""
            for path in ["", "/original", "/pages/1"] { try await kim.call(.get, "/api/files/\(secretID)\(path)", expect: 404) }
            try await kim.call(.delete, "/api/files/\(secretID)", expect: 404)
            try await kim.call(.put, "/api/facts/\(secretID)", ["title": "a", "text": "b"], expect: 404)
            let found = try await kim.call(.post, "/api/files/search", ["text": "lantern"]) as? [[String: Any]]
            XCTAssertEqual(Set((found ?? []).compactMap { $0["title"] as? String }), ["Diary.txt", "House.txt"])
            let chosen = try await kim.call(.post, "/api/files/search", ["text": "lantern", "files": [secretID, house]]) as? [[String: Any]]
            XCTAssertEqual((chosen ?? []).compactMap { $0["title"] as? String }, ["House.txt"])
            try await kim.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Where is the lantern?",
                                                        "files": [secretID, house]], expect: 404)
            XCTAssertFalse(kim.received.contains("attic"))
            try await kim.call(.delete, "/api/files/\(house)", expect: 403)
            let before = await fake.requests
            XCTAssertEqual(before.count, 0)

            for person in [owner, kim] {
                let chat = try await person.object(.post, "/api/messages", ["provider": provider, "model": "small",
                                                                            "text": "What is the boiler code? please cite", "files": [house]])
                let id = try XCTUnwrap(chat["id"] as? String)
                let reply = try await person.finishedReply(in: id)
                let citations = try XCTUnwrap(reply["citations"] as? [[String: Any]])
                let reference = try XCTUnwrap(citations.first?["reference"] as? [String: Any])
                XCTAssertEqual(reference["sourceID"] as? String, house)
                XCTAssertEqual(reference["number"] as? Int, 1)
                let opened = try await person.object(.get, "/api/files/\(house)?from=0")
                XCTAssertEqual((opened["passages"] as? [[String: Any]])?.first?["text"] as? String, "The boiler lantern code is 4417.")
            }
            let sent = await fake.requests
            XCTAssertEqual(sent.count, 2)
            XCTAssertTrue(sent.allSatisfy { $0.contains("4417") && !$0.contains("attic") && !$0.contains("diary") })
            let log = try await owner.call(.get, "/api/admin/activity") as? [[String: Any]]
            XCTAssertEqual(log?.filter { $0["kind"] as? String == "sharedAdded" }.count, 1)
            XCTAssertFalse(owner.received.contains("Diary.txt"))
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            XCTAssertNil(try Data(contentsOf: folder.appendingPathComponent(name)).range(of: bytes("lantern")), name)
        }
    }

    func testACorrectedFactIsUsedNextAndARemovedOneEndsTheChat() async throws {
        try await withHome { browser, _, fake, provider in
            try await browser.call(.post, "/api/facts", ["title": "Bins", "text": "The bins go out on Tuesday."])
            let files = try await browser.files()
            let fact = try XCTUnwrap(files["Bins"])
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small",
                                                                         "text": "When do the bins go out? please cite", "files": [fact]])
            let id = try XCTUnwrap(chat["id"] as? String)
            let first = try await browser.finishedReply(in: id)
            try await browser.call(.put, "/api/facts/\(fact)", ["title": "Bins", "text": "The bins go out on Friday."])
            let again = try await browser.files()
            XCTAssertEqual(again["Bins"], fact)
            // A page can tell that the first reply cited the earlier words.
            let opened = try await browser.object(.get, "/api/files/\(fact)")
            let entry = (opened["file"] as? [String: Any])?["entry"] as? [String: Any]
            let cited = (first["citations"] as? [[String: Any]])?.first?["fingerprint"] as? String
            XCTAssertNotNil(cited)
            XCTAssertNotEqual(entry?["fingerprint"] as? String, cited)

            try await browser.call(.post, "/api/messages", ["chat": id, "text": "And now?"])
            _ = try await browser.finishedReply(in: id)
            let sent = await fake.requests
            XCTAssertEqual(sent.count, 2)
            XCTAssertTrue(sent[1].contains("Friday"))
            XCTAssertFalse(sent[1].contains("Tuesday"))

            try await browser.call(.post, "/api/messages", ["chat": id, "text": String(repeating: "bins ", count: 500)], expect: 400)
            try await browser.call(.delete, "/api/files/\(fact)", expect: 200)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Once more, the bins?"], expect: 404)
            let saved = try await browser.object(.get, "/api/chats/\(id)")
            XCTAssertEqual((saved["messages"] as? [Any])?.count, 4)
            XCTAssertEqual((saved["files"] as? [Any])?.count, 0)
            let last = await fake.requests
            XCTAssertEqual(last.count, 2, "nothing is sent once a source is gone")
        }
    }

    func testNothingIsSentWithoutAMatch() async throws {
        try await withHome { browser, _, fake, provider in
            try await browser.add("a.md", self.bytes("# Garden\nPlant the bulbs in October."))
            try await browser.add("b.md", self.bytes("# Car\nThe tyres were changed in May."))
            let files = try await browser.files()
            let ask: ([String]) -> [String: Any] = { ["provider": provider, "model": "small", "text": "Summarize this", "files": $0] }
            try await browser.call(.post, "/api/messages", ask(Array(files.values)), expect: 400)
            let none = await fake.requests
            XCTAssertEqual(none.count, 0)
            let chats = try await browser.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 0)
            // One file can be asked about as a whole.
            let chat = try await browser.object(.post, "/api/messages", ask([try XCTUnwrap(files["a.md"])]))
            _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            let sent = await fake.requests
            XCTAssertTrue(sent[0].contains("October") && !sent[0].contains("tyres"))
        }
    }

    func testEachRefusedFileSaysWhy() async throws {
        try await withHome { browser, _, _, _ in
            try await browser.add("good.txt", self.bytes("Fine"))
            for (name, data, status) in [("copy.txt", self.bytes("Fine"), 409), ("empty.txt", self.bytes(" \n"), 400),
                                         ("photo.jpg", Data([0xff, 0xd8, 0xff, 0xe0, 0x00]), 400), ("", self.bytes("Text"), 400)] {
                let problem = try await browser.add(name, data, expect: status)
                XCTAssertNotNil(problem["error"] as? String, name)
            }
            // A longer text is split, and its last lines can be read in parts.
            let long = (1...3000).map { "Line \($0) mentions item\($0) and little else." }.joined(separator: "\n")
            try await browser.add("long.txt", self.bytes(long))
            let files = try await browser.files()
            XCTAssertEqual(Set(files.keys), ["good.txt", "long.txt"])
            let found = try await browser.call(.post, "/api/files/search", ["text": "item2987"]) as? [[String: Any]]
            let hit = try XCTUnwrap(found?.first), ordinal = try XCTUnwrap(hit["ordinal"] as? Int)
            XCTAssertEqual(found?.count, 1)
            let part = try await browser.object(.get, "/api/files/\(try XCTUnwrap(files["long.txt"]))?from=\(ordinal)")
            XCTAssertEqual((part["passages"] as? [[String: Any]])?.first?["text"] as? String, hit["text"] as? String)
        }
    }

    func testChatsFromAnEarlierVersionOpen() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("old.db"), id = UUID()
        do {
            let old = try CipherDatabase(file: file, key: key)
            try old.locked {
                try old.execute("""
                CREATE TABLE chat(id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, provider_id TEXT NOT NULL,
                    provider_name TEXT NOT NULL, model TEXT NOT NULL, updated INTEGER NOT NULL);
                CREATE TABLE message(id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id TEXT NOT NULL REFERENCES chat(id) ON DELETE CASCADE,
                    role TEXT NOT NULL, text TEXT NOT NULL, state TEXT NOT NULL, note TEXT NOT NULL,
                    input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, created INTEGER NOT NULL);
                INSERT INTO chat VALUES ('\(id.uuidString)', 'Picnic', '\(UUID().uuidString)', 'Fake', 'small', 5);
                INSERT INTO message VALUES (1, '\(id.uuidString)', 'user', 'Hi', 'done', '', 0, 0, 5), (2, '\(id.uuidString)', 'assistant', 'Hello', 'done', '', 1, 1, 5);
                PRAGMA user_version = 1;
                """)
            }
        }
        let store = try ChatStore(try CipherDatabase(file: file, key: key))
        XCTAssertEqual(try store.chat(id).files, [])
        let messages = try store.messages(in: id)
        XCTAssertEqual(messages.map(\.text), ["Hi", "Hello"])
        XCTAssertNil(messages[1].citations)
    }

    #if canImport(PDFKit)
    func testAPDFOpensAtItsPage() async throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for text in ["The first page is about gardens.", "The warranty ends in March 2031."] {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            ]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        try await withHome { browser, _, _, _ in
            try await browser.add("Warranty.pdf", data as Data)
            try await browser.add("broken.pdf", self.bytes("%PDF-1.4 nothing here"), expect: 400)
            let files = try await browser.files()
            let id = try XCTUnwrap(files["Warranty.pdf"])
            let found = try await browser.call(.post, "/api/files/search", ["text": "warranty March"]) as? [[String: Any]]
            XCTAssertEqual(found?.first?["page"] as? Int, 2)
            let page = try await browser.client.execute(uri: "/api/files/\(id)/pages/2", method: .get,
                                                        headers: [.authorization: "Bearer " + (browser.session ?? "")]) { $0 }
            XCTAssertEqual(page.status, .ok)
            XCTAssertTrue(Data(page.body.readableBytesView).starts(with: [0x89, 0x50, 0x4e, 0x47]))
            try await browser.call(.get, "/api/files/\(id)/pages/3", expect: 404)
        }
    }
    #endif
}
