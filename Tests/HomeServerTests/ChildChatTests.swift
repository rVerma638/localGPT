import Foundation
import HTTPTypes
import XCTest
@testable import HomeServer

final class ChildChatTests: ChildCase {
    private func path(_ child: Any, _ chat: Any? = nil) -> String { "/api/admin/people/\(child)/chats" + (chat.map { "/\($0)" } ?? "") }

    func testParentsReadAChildsChatsAndChangeNothing() async throws {
        try await withChild { home in
            let sent = try await home.ask("How do made-up birds fly?"), chat = try XCTUnwrap(sent["id"] as? String)
            _ = try await home.robin.finishedReply(in: chat)
            let alex = Browser(home.owner.client)
            try await alex.join(try await home.owner.invite("Alex", role: "admin"))
            let own = try await home.robin.object(.get, "/api/chats/\(chat)")
            for parent in [home.owner, alex] {
                let list = try await parent.object(.get, self.path(home.child))
                XCTAssertEqual((list["chats"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [chat])
                XCTAssertEqual(list["older"] as? Int, 0)
                let read = try await parent.object(.get, self.path(home.child, chat)), messages = read["messages"] as? [[String: Any]]
                XCTAssertEqual(messages?.compactMap { $0["text"] as? String }, ["How do made-up birds fly?", "Hello there"])
            }
            let after = try await home.robin.object(.get, "/api/chats/\(chat)")
            XCTAssertEqual(NSDictionary(dictionary: own), NSDictionary(dictionary: after))
            // Reading is all there is. The parent's own list doesn't get the chat, and can't open it as one of theirs.
            try await home.owner.call(.get, "/api/chats/\(chat)", expect: 404)
            for method in [.delete, .patch, .post] as [HTTPRequest.Method] {
                try await home.owner.call(method, self.path(home.child, chat), method == .delete ? nil : [:], expect: 404)
            }
            // The child is told.
            let rules = try await home.robin.object(.get, "/api/rules")["rules"] as? [String: Any]
            XCTAssertEqual(rules?["parentsReadChats"] as? Bool, true)
            XCTAssertNil(rules?["parentsReadChatsSince"])
        }
    }

    func testNobodyElseReadsThemAndNoAdultsChatsAreRead() async throws {
        try await withChild { home in
            let sent = try await home.ask("A made-up secret"), chat = try XCTUnwrap(sent["id"] as? String)
            _ = try await home.robin.finishedReply(in: chat)
            let kim = Browser(home.owner.client), jo = Browser(home.owner.client), alex = Browser(home.owner.client)
            try await kim.join(try await home.owner.invite("Kim"))
            try await jo.join(try await home.owner.invite("Jo", role: "child"))
            try await alex.join(try await home.owner.invite("Alex", role: "admin"))
            for other in [kim, jo, home.robin] {
                try await other.call(.get, self.path(home.child), expect: 403)
                try await other.call(.get, self.path(home.child, chat), expect: 403)
                XCTAssertFalse(other !== home.robin && other.received.contains("secret"))
            }
            // A chat is found only under its own child.
            let second = try XCTUnwrap(try home.server.store.account(named: "Jo")).account.id
            try await home.owner.call(.get, self.path(second, chat), expect: 404)
            // Members, admins and the owner aren't children, whoever asks.
            for (name, byOwner, byAdmin) in [("Kim", 400, 400), ("Alex", 400, 403), ("Sam", 403, 403)] {
                let adult = try XCTUnwrap(try home.server.store.account(named: name)).account.id
                try await home.owner.call(.get, self.path(adult), expect: byOwner)
                try await alex.call(.get, self.path(adult), expect: byAdmin)
            }
        }
    }

    /// Otherwise an owner could read anyone's chats by changing their role for a moment.
    func testAnAdultsChatsStayPrivateWhenTheAccountBecomesAChilds() async throws {
        try await withChild { home in
            let kim = Browser(home.owner.client)
            try await kim.join(try await home.owner.invite("Kim"))
            let person = try XCTUnwrap(try home.server.store.account(named: "Kim")).account.id
            let old = try await kim.object(.post, "/api/messages", home.small().merging(["text": "A made-up private matter"]) { $1 })
            let before = try XCTUnwrap(old["id"] as? String)
            _ = try await kim.finishedReply(in: before)
            try await home.owner.call(.patch, "/api/admin/people/\(person)", ["role": "child"])
            home.owner.received = ""
            var list = try await home.owner.object(.get, self.path(person))
            XCTAssertEqual((list["chats"] as? [Any])?.count, 0)
            XCTAssertEqual(list["older"] as? Int, 1)
            try await home.owner.call(.get, self.path(person, before), expect: 404)
            XCTAssertFalse(home.owner.received.contains("private matter"))
            let rules = try await kim.object(.get, "/api/rules")["rules"] as? [String: Any]
            XCTAssertNotNil(rules?["parentsReadChatsSince"], "the child is told from when on")

            // A chat that starts afterwards can be read. Times are kept in whole seconds.
            try await Task.sleep(for: .milliseconds(1100))
            try await home.owner.call(.patch, "/api/admin/people/\(person)/rules", ["models": [home.small()], "hours": ["days": Family.always]])
            let new = try await kim.object(.post, "/api/messages", home.small().merging(["text": "Why is the sky blue?"]) { $1 })
            list = try await home.owner.object(.get, self.path(person))
            XCTAssertEqual((list["chats"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, [try XCTUnwrap(new["id"] as? String)])

            // And an adult again: nothing at all.
            try await home.owner.call(.patch, "/api/admin/people/\(person)", ["role": "member"])
            try await home.owner.call(.get, self.path(person), expect: 400)
        }
    }

    func testAHeldQuestionLeadsToItsChat() async throws {
        try await withChild { home in
            await home.fake.sort(["adult"])
            let sent = try await home.ask("A made-up question"), chat = try XCTUnwrap(sent["id"] as? String)
            _ = try await home.robin.finishedReply(in: chat)
            let found = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(found?.first?["chat"] as? String, chat)
            // A hint to check in doesn't say where to look, but the chat can be read like any other.
            await home.fake.sort(worry: "home")
            let worry = try await home.ask("A made-up worry about home"), second = try XCTUnwrap(worry["id"] as? String)
            _ = try await home.robin.finishedReply(in: second)
            let hints = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(hints?.first?["kind"] as? String, "checkIn")
            XCTAssertNil(hints?.first?["chat"])
            let read = try await home.owner.object(.get, self.path(home.child, second))
            XCTAssertEqual((read["messages"] as? [[String: Any]])?.first?["text"] as? String, "A made-up worry about home")
        }
    }
}
