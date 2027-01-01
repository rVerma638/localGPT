import ChatCore
import Foundation
import XCTest
@testable import HomeServer

/// Photos in a question.
final class PhotoTests: HomeTestCase {
    /// Only its first bytes look like a JPEG. The server never draws one.
    private func photo(_ name: String, size: Int = 0) -> Data { Data([0xFF, 0xD8, 0xFF]) + Data(name.utf8) + Data(count: size) }
    private func text(_ photos: Data...) -> [String] { photos.map { $0.base64EncodedString() } }

    @discardableResult
    private func ask(_ browser: Browser, _ provider: String, _ text: String, in chat: String? = nil, _ photos: [String] = [], state: String = "done") async throws -> (chat: String, reply: [String: Any]) {
        var form: [String: Any] = ["text": text, "photos": photos]
        if let chat { form["chat"] = chat } else { (form["provider"], form["model"]) = (provider, "small") }
        let made = try await browser.object(.post, "/api/messages", form), id = try XCTUnwrap(made["id"] as? String)
        let reply = try await browser.finishedReply(in: id)
        XCTAssertEqual(reply["state"] as? String, state)
        return (id, reply)
    }

    private func photos(_ browser: Browser, _ chat: String) async throws -> [String] {
        let view = try await browser.object(.get, "/api/chats/\(chat)")
        return (view["messages"] as? [[String: Any]] ?? []).flatMap { $0["photos"] as? [String] ?? [] }
    }

    func testEachProviderGetsPhotosInItsOwnForm() throws {
        let asked = Message(role: "user", text: "What is it?"), earlier = Message(role: "user", text: "Hi"), photo = photo("slash???>>>"), data = photo.base64EncodedString()
        func content(_ kind: Provider.Kind) throws -> [[String: Any]] {
            let client = ProviderClient(provider: Provider(id: UUID(), name: "P", kind: kind, address: URL(string: "https://example.com/v1")!, key: "synthetic-key-0000"))
            let request = try client.replyRequest(model: ProviderModel(id: "m", label: "M", maxOutput: nil), messages: [earlier, asked], photos: [asked.id: [photo]], instructions: "", output: 900)
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertTrue(String(decoding: body, as: UTF8.self).contains(data), "as long as it was counted")
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let turns = try XCTUnwrap(object[kind == .openAI ? "input" : "messages"] as? [[String: Any]])
            XCTAssertTrue(turns.contains { $0["content"] as? String == "Hi" }, "a message without photos stays plain text")
            return try XCTUnwrap(turns.last?["content"] as? [[String: Any]])
        }
        let openAI = try content(.openAI)
        XCTAssertEqual(openAI.map { $0["type"] as? String }, ["input_image", "input_text"])
        XCTAssertEqual(openAI[0]["image_url"] as? String, "data:image/jpeg;base64," + data)
        let anthropic = try content(.anthropic)
        XCTAssertEqual(anthropic.map { $0["type"] as? String }, ["image", "text"])
        XCTAssertEqual(anthropic[0]["source"] as? [String: String], ["type": "base64", "media_type": "image/jpeg", "data": data])
        let compatible = try content(.compatible)
        XCTAssertEqual(compatible.map { $0["type"] as? String }, ["image_url", "text"])
        XCTAssertEqual(compatible[0]["image_url"] as? [String: String], ["url": "data:image/jpeg;base64," + data])
    }

    func testAPhotoStaysWithItsChatAndItsPerson() async throws {
        try await withHome { owner, server, fake, provider in
            let gate = self.photo("gate"), shed = self.photo("shed")
            let (chat, _) = try await self.ask(owner, provider, "What is this?", self.text(gate, shed))
            var sent = await fake.requests
            XCTAssertTrue(sent[0].contains(gate.base64EncodedString()) && sent[0].contains(shed.base64EncodedString()))
            try await self.ask(owner, provider, "And now?", in: chat)
            sent = await fake.requests
            XCTAssertTrue(sent[1].contains(gate.base64EncodedString()), "a later question can be about it")
            let ids = try await self.photos(owner, chat)
            XCTAssertEqual(ids.count, 2)
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account
            XCTAssertEqual(try ids.map { try server.store.chats(of: sam).photo(try XCTUnwrap(UUID(uuidString: $0))) }, [gate, shed])

            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await kim.call(.get, "/api/photos/\(ids[0])", expect: 404)
            try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            try await owner.call(.get, "/api/photos/\(ids[0])", expect: 404)
            let left = try server.store.chats(of: sam).db
            XCTAssertEqual(try left.locked { try left.rows("SELECT count(*) FROM photo") { $0.int(0) } }, [0])
        }
    }

    func testOnlyTheNewestPhotosGoAlong() async throws {
        try await withHome { owner, _, fake, provider in
            let all = (1...9).map { self.photo("photo \($0) ") }
            let (chat, _) = try await self.ask(owner, provider, "One", self.text(all[0], all[1], all[2]))
            try await self.ask(owner, provider, "Two", in: chat, self.text(all[3], all[4], all[5]))
            try await self.ask(owner, provider, "Three", in: chat, self.text(all[6], all[7], all[8]))
            let last = await fake.requests.last ?? ""
            XCTAssertEqual(all.map { last.contains($0.base64EncodedString()) }, [false, false, false, true, true, true, true, true, true])
        }
    }

    func testWhatIsRefusedSendsAndSavesNothing() async throws {
        try await withHome(children: true) { owner, _, fake, provider in
            let form: [String: Any] = ["provider": provider, "model": "small", "text": "What is this?"]
            for photos in [self.text(Data("<svg>".utf8)), self.text(self.photo("large", size: Photos.byteLimit)), Array(repeating: self.photo("x").base64EncodedString(), count: 5), ["not base64!"]] {
                try await owner.call(.post, "/api/messages", form.merging(["photos": photos]) { $1 }, expect: 400)
            }
            try await owner.call(.post, "/api/messages", ["provider": Demo.id.uuidString, "model": Demo.model, "text": "Hi", "photos": self.text(self.photo("x"))], expect: 400)
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            try await robin.call(.post, "/api/messages", form.merging(["photos": self.text(self.photo("x"))]) { $1 }, expect: 403)
            let sent = await fake.requests, chats = try await owner.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(sent, [])
            XCTAssertEqual(chats?.count, 0)
        }
    }

    /// A refusal may be about the photos, so it says so and the model isn't marked as one that doesn't work.
    func testAModelThatTakesNoPhotosKeepsItsStanding() async throws {
        try await withHome { owner, _, fake, provider in
            for status in [400, 404] {
                await fake.fail(status)
                let (_, reply) = try await self.ask(owner, provider, "What is this?", self.text(self.photo("gate")), state: "failed")
                XCTAssertEqual(reply["note"] as? String, ProviderFailure.photos.localizedDescription)
            }
            await fake.fail(nil)
            let models = try await owner.call(.get, "/api/models") as? [[String: Any]] ?? []
            XCTAssertEqual(models.first { $0["model"] as? String == "small" }?["trial"] as? Int, 0)
            // The failed question and its photo don't go along with the next one.
            let (chat, _) = try await self.ask(owner, provider, "Hello")
            await fake.fail(400)
            try await self.ask(owner, provider, "This?", in: chat, self.text(self.photo("gate")), state: "failed")
            await fake.fail(nil)
            try await self.ask(owner, provider, "Never mind", in: chat)
            let last = await fake.requests.last ?? ""
            XCTAssertFalse(last.contains(self.photo("gate").base64EncodedString()))
        }
    }

    /// By its bytes, one photo would use up a limit that it hardly touches.
    func testAPhotoIsBookedByWhatProvidersCount() async throws {
        try await withHome { owner, server, _, provider in
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account
            try server.store.setLimit(20_000, of: sam.id, by: sam.id)
            try await self.ask(owner, provider, "What is this?", self.text(self.photo("gate", size: 500_000)))
            try server.store.setLimit(3000, of: sam.id, by: sam.id)
            try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "And this?", "photos": self.text(self.photo("x"))], expect: 403)
        }
    }
}
