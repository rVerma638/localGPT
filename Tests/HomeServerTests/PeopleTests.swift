import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer

final class PeopleTests: HomeTestCase {
    private func id(_ name: String, seenBy browser: Browser) async throws -> String {
        let people = try await browser.people()
        return try XCTUnwrap(people[name]?["id"] as? String)
    }

    func testAnInvitationWorksOnce() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client), kim = Browser(client)
            try await self.setUp(owner, server)
            let link = try await owner.invite("Kim")
            var people = try await owner.people()
            XCTAssertEqual(people["Kim"]?["status"] as? String, "invited")
            // The link is shown once and never listed.
            owner.received = ""
            _ = try await owner.people()
            XCTAssertFalse(owner.received.contains(link))

            let holder = try await kim.object(.post, "/api/join/check", ["code": link])
            XCTAssertEqual(holder["name"] as? String, "Kim")
            XCTAssertEqual(holder["isNew"] as? Bool, true)
            // Nobody can sign in as Kim before the link is used.
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"], expect: 401)
            try await kim.call(.post, "/api/join", ["code": link, "password": "short"], expect: 400)
            try await kim.join(link)
            try await kim.call(.get, "/api/chats")
            try await kim.call(.post, "/api/join", ["code": link, "password": "someone else's"], expect: 404)
            try await kim.call(.post, "/api/join/check", ["code": "made up"], expect: 404)
            try await kim.call(.post, "/api/session", ["name": "kim", "password": "a family password"])
            people = try await owner.people()
            XCTAssertEqual(people["Kim"]?["status"] as? String, "active")
            XCTAssertNil(people["Kim"]?["linkExpires"])

            // A name in use is refused, however it is typed.
            try await owner.call(.post, "/api/admin/people", ["name": "KIM", "role": "member"], expect: 409)
            try await owner.call(.post, "/api/admin/people", ["name": "Second", "role": "owner"], expect: 403)
            // Someone who has joined has chats, so they are not removed.
            let id = try await self.id("Kim", seenBy: owner)
            try await owner.call(.delete, "/api/admin/people/\(id)", expect: 409)
        }
    }

    func testLinksExpireAndCanBeReplacedOrCancelled() async throws {
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: PasswordHash("correct horse battery"))
        let now = Date()
        let (kim, first) = try store.invite(name: "Kim", role: .member, by: owner.id, now: now)
        let late = now.addingTimeInterval(HomeStore.linkLifetime + 1)
        XCTAssertEqual(try store.holder(ofLink: first, now: now).account.name, "Kim")
        XCTAssertThrowsError(try store.holder(ofLink: first, now: late))
        XCTAssertThrowsError(try store.useLink(first, password: PasswordHash("a family password"), now: late))
        let second = try store.newLink(for: kim, by: owner.id, now: now)
        XCTAssertThrowsError(try store.holder(ofLink: first, now: now), "a new link replaces the old one")
        XCTAssertNoThrow(try store.holder(ofLink: second, now: now))
        try store.cancelInvitation(kim, by: owner.id)
        XCTAssertThrowsError(try store.holder(ofLink: second, now: now))
        XCTAssertEqual(try store.people().map(\.name), ["Sam"])
    }

    func testASignedOutBrowserGetsNoMoreOfAReply() async throws {
        try await withHome { owner, server, _, provider in
            let phone = Browser(owner.client)
            try await phone.call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"])
            let chat = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let id = try XCTUnwrap(chat["id"] as? String)
            func follow(_ browser: Browser) async throws -> String {
                String(buffer: try await browser.client.execute(uri: "/api/chats/\(id)/reply", method: .get,
                                                                headers: [.authorization: "Bearer " + (browser.session ?? "")]) { $0 }.body)
            }
            async let ended = follow(phone)
            async let kept = follow(owner)
            try await Task.sleep(for: .milliseconds(200))
            try await owner.call(.delete, "/api/sessions/others", expect: 204)
            try await owner.call(.post, "/api/chats/\(id)/stop", [:], expect: 204)
            let (left, whole) = try await (ended, kept)
            XCTAssertFalse(left.contains("state"), left)
            XCTAssertTrue(whole.contains(#""state":"stopped""#), whole)
        }
    }

    func testTurningAccessOffEndsEverythingAtOnce() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let id = try await self.id("Kim", seenBy: owner)
            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let chatID = try XCTUnwrap(chat["id"] as? String)
            async let follower = kim.client.execute(uri: "/api/chats/\(chatID)/reply", method: .get,
                                                    headers: [.authorization: "Bearer " + (kim.session ?? "")]) { $0 }
            try await Task.sleep(for: .milliseconds(200))
            // A link made earlier must not become a way back in.
            let link = try await owner.passwordLink(for: id)

            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": false])
            let stream = String(buffer: try await follower.body)
            XCTAssertFalse(stream.contains("state"), "nothing more reaches them: " + stream)
            // The page asks this first, and forgets the person when there is no account.
            let state = try await kim.object(.get, "/api/state")
            XCTAssertNil(state["account"] as? [String: Any])
            XCTAssertEqual(state["needsSetup"] as? Bool, false)
            try await kim.call(.get, "/api/chats", expect: 401)
            try await kim.call(.post, "/api/messages", ["chat": chatID, "text": "Still here?"], expect: 401)
            try await kim.call(.post, "/api/join", ["code": link, "password": "a way back in"], expect: 404)
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a wrong password"], expect: 401)
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"], expect: 403)
            try await owner.call(.post, "/api/admin/people/\(id)/link", [:], expect: 409)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)

            // Turning it on again needs a new sign-in, and the chats are still there.
            let old = kim.session
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": true])
            kim.session = old
            try await kim.call(.get, "/api/chats", expect: 401)
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let chats = try await kim.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 1)
            let messages = try await kim.object(.get, "/api/chats/\(chatID)")["messages"] as? [[String: Any]]
            XCTAssertEqual(messages?.last?["state"] as? String, "stopped")
        }
    }

    func testTheSameQuestionTwiceIsSentOnce() async throws {
        try await withHome { owner, _, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let question: [String: Any] = ["id": "one", "provider": provider, "model": "small", "text": "please wait"]
            let started = try await owner.object(.post, "/api/messages", question)
            let first = try XCTUnwrap(started["id"] as? String)
            let again = try await owner.object(.post, "/api/messages", question)
            XCTAssertEqual(again["id"] as? String, first, "also while the reply is still coming")
            // A reply stopped at once may never ask the provider.
            for _ in 0..<200 where await fake.requests.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            try await owner.call(.post, "/api/chats/\(first)/stop", [:], expect: 204)
            let late = try await owner.object(.post, "/api/messages", question)
            XCTAssertEqual(late["id"] as? String, first)
            let messages = try await owner.object(.get, "/api/chats/\(first)")["messages"] as? [Any]
            XCTAssertEqual(messages?.count, 2)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)
            // An ID belongs to one person, and a new one is a new question.
            let other = try await kim.object(.post, "/api/messages", question)
            XCTAssertNotEqual(other["id"] as? String, first)
            var next = question
            next["id"] = "two"
            let second = try await owner.object(.post, "/api/messages", next)
            XCTAssertNotEqual(second["id"] as? String, first)
        }
    }

    func testNoReplyStartsAfterAccessEnds() async throws {
        try await withHome { owner, server, fake, provider in
            try await Browser(owner.client).join(try await owner.invite("Kim"))
            let kim = try XCTUnwrap(try server.store.account(named: "Kim")?.account)
            let chosen = try XCTUnwrap(try server.store.providers().first)
            let chats = try server.store.chats(of: kim)
            // As when a message passes the first check just before access ends.
            struct Ended: Error {}
            do {
                _ = try await server.replies.start(person: kim.id, store: chats, chat: nil, prompt: "Too late", client: ProviderClient(provider: chosen),
                                                   model: ProviderModel(id: "small", label: "small", maxOutput: nil), instructions: "",
                                                   bill: ReplyBill(reserve: { _, _ in throw Ended() }, settle: { _, _ in }), onSign: { _ in })
                XCTFail("The reply started.")
            } catch is Ended {}
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
            XCTAssertTrue(try chats.chats().isEmpty)
        }
    }

    func testWhoCanChangeWhom() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client), alex = Browser(client), kim = Browser(client), robin = Browser(client)
            try await self.setUp(owner, server)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            // An admin invites members but not admins.
            try await alex.call(.post, "/api/admin/people", ["name": "Pat", "role": "admin"], expect: 403)
            try await kim.join(try await alex.invite("Kim"))
            try await robin.join(try await owner.invite("Robin", role: "admin"))
            let sam = try await self.id("Sam", seenBy: alex), alexID = try await self.id("Alex", seenBy: alex)
            let kimID = try await self.id("Kim", seenBy: alex), robinID = try await self.id("Robin", seenBy: alex)

            // Nobody reaches the owner, another admin or themselves through these controls.
            for id in [sam, robinID, alexID] {
                try await alex.call(.patch, "/api/admin/people/\(id)", ["access": false], expect: 403)
                try await alex.call(.post, "/api/admin/people/\(id)/link", [:], expect: 403)
                try await alex.call(.delete, "/api/admin/people/\(id)", expect: 403)
            }
            try await owner.call(.patch, "/api/admin/people/\(sam)", ["role": "member"], expect: 403)
            try await alex.call(.patch, "/api/admin/people/\(kimID)", ["role": "admin"], expect: 403)
            try await owner.call(.patch, "/api/admin/people/\(kimID)", ["role": "owner"], expect: 403)

            // Members see none of it.
            try await kim.call(.get, "/api/admin/people", expect: 403)
            try await kim.call(.post, "/api/admin/people", ["name": "Pat", "role": "member"], expect: 403)
            try await kim.call(.patch, "/api/admin/people/\(kimID)", ["role": "admin"], expect: 403)
            try await kim.call(.post, "/api/admin/people/\(alexID)/link", [:], expect: 403)
            try await Browser(client).call(.get, "/api/admin/people", expect: 401)

            // A role change applies to a session that is already open.
            try await alex.call(.get, "/api/admin/providers")
            try await owner.call(.patch, "/api/admin/people/\(alexID)", ["role": "member"])
            try await alex.call(.get, "/api/admin/providers", expect: 403)
            try await alex.call(.post, "/api/admin/people", ["name": "Pat", "role": "member"], expect: 403)
            try await owner.call(.patch, "/api/admin/people/\(kimID)", ["role": "admin"])
            try await kim.call(.get, "/api/admin/providers")
        }
    }

    func testPasswordsAndOtherSessions() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client), kim = Browser(client), phone = Browser(client)
            try await self.setUp(owner, server)
            try await kim.join(try await owner.invite("Kim"))
            try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let id = try await self.id("Kim", seenBy: owner)

            try await kim.call(.post, "/api/password", ["current": "a wrong password", "new": "a better password"], expect: 400)
            try await kim.call(.post, "/api/password", ["current": "a family password", "new": "short"], expect: 400)
            try await phone.call(.get, "/api/chats")
            let unused = try await owner.passwordLink(for: id)
            try await kim.call(.post, "/api/password", ["current": "a family password", "new": "a better password"], expect: 204)
            try await kim.call(.get, "/api/chats")
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.call(.post, "/api/join/check", ["code": unused], expect: 404)
            try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a family password"], expect: 401)

            try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a better password"])
            try await phone.call(.delete, "/api/sessions/others", expect: 204)
            try await phone.call(.get, "/api/chats")
            try await kim.call(.get, "/api/chats", expect: 401)
            try await owner.call(.get, "/api/chats")

            // A new password link leaves the old password alone until it is used.
            let link = try await owner.passwordLink(for: id)
            try await phone.call(.get, "/api/chats")
            let holder = try await kim.object(.post, "/api/join/check", ["code": link])
            XCTAssertEqual(holder["isNew"] as? Bool, false)
            try await kim.join(link, password: "a third password")
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a better password"], expect: 401)
        }
    }

    func testASignInCannotOutrunAChange() throws {
        let store = try HomeStore(folder: folder, key: key)
        let first = try PasswordHash("correct horse battery")
        let owner = try store.createOwner(name: "Sam", password: first)
        let (id, link) = try store.invite(name: "Kim", role: .member, by: owner.id)
        let old = try PasswordHash("a family password")
        let kim = try store.useLink(link, password: old)
        let session = try store.createSession(for: kim, password: old)
        try store.changePassword(of: id, from: old, to: try PasswordHash("a better password"), keeping: session)
        XCTAssertThrowsError(try store.createSession(for: kim, password: old), "the password was changed during the sign-in")
        XCTAssertThrowsError(try store.changePassword(of: id, from: old, to: first, keeping: session))
        let current = try XCTUnwrap(try store.account(named: "Kim")?.password)
        try store.setAccess(false, of: id, by: owner.id)
        XCTAssertThrowsError(try store.createSession(for: kim, password: current))
    }

    /// Data from step 1 opens, and the owner keeps the same password.
    func testAccountsFromStepOneAreKept() throws {
        let session: String
        do {
            let store = try HomeStore(folder: folder, key: key)
            let password = try PasswordHash("correct horse battery")
            session = try store.createSession(for: try store.createOwner(name: "Sam", password: password), password: password)
            // Take the file back to what step 1 wrote.
            try store.db.locked {
                try store.db.execute("""
                PRAGMA foreign_keys = OFF;
                DROP TABLE run; DROP TABLE schedule; DROP TABLE digest; DROP TABLE link; DROP TABLE usage; DROP TABLE allowance; DROP TABLE event; DROP TABLE rate; DROP TABLE project_chat; DROP TABLE project_member; DROP TABLE project; DROP TABLE approval; DROP TABLE task_run; DROP TABLE task;
                DROP INDEX one_owner;
                CREATE TABLE newer AS SELECT * FROM account;
                DROP TABLE account;
                CREATE TABLE account(
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, lookup TEXT NOT NULL UNIQUE,
                    role TEXT NOT NULL CHECK(role IN ('owner', 'admin', 'member')),
                    salt BLOB NOT NULL, digest BLOB NOT NULL, rounds INTEGER NOT NULL
                );
                INSERT INTO account SELECT id, name, lookup, role, salt, digest, rounds FROM newer;
                DROP TABLE newer;
                CREATE UNIQUE INDEX one_owner ON account(role) WHERE role = 'owner';
                PRAGMA user_version = 2;
                """)
            }
        }
        let store = try HomeStore(folder: folder, key: key)
        let saved = try XCTUnwrap(try store.account(named: "sam"))
        XCTAssertEqual(saved.status, .active)
        XCTAssertEqual(try store.account(session: session)?.name, "Sam")
        XCTAssertThrowsError(try store.db.locked { try store.insert(name: "Eve", role: .owner, status: .active, password: saved.password) })
        // Links between tables work again, so removing a person removes their session.
        try store.db.locked {
            XCTAssertEqual(try store.db.rows("PRAGMA foreign_keys") { $0.int(0) }, [1])
            XCTAssertTrue(try store.db.rows("PRAGMA foreign_key_check") { _ in true }.isEmpty)
        }
        XCTAssertTrue(try saved.password.matches("correct horse battery"))
        XCTAssertNoThrow(try store.createSession(for: saved.account, password: saved.password))
        XCTAssertNoThrow(try store.invite(name: "Kim", role: .member, by: saved.account.id))
    }

    func testAnAdminWithTheCodeCanTakeOver() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client), alex = Browser(client), kim = Browser(client)
            try await self.setUp(owner, server)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await kim.join(try await owner.invite("Kim"))
            try await alex.call(.post, "/api/recovery/use", ["code": ""], expect: 400)
            try await alex.call(.post, "/api/recovery", ["current": "a family password"], expect: 403)
            try await owner.call(.post, "/api/recovery", ["current": "a wrong password"], expect: 400)
            func newCode() async throws -> String {
                let made = try await owner.object(.post, "/api/recovery", ["current": "correct horse battery"])
                return try XCTUnwrap(made["code"] as? String)
            }
            let first = try await newCode(), code = try await newCode()
            XCTAssertEqual(code.count, 29)
            try await alex.call(.post, "/api/recovery/use", ["code": first], expect: 400)
            // The code alone is not enough.
            try await kim.call(.post, "/api/recovery/use", ["code": code], expect: 403)
            try await Browser(client).call(.post, "/api/recovery/use", ["code": code], expect: 401)

            let now = try await alex.object(.post, "/api/recovery/use", ["code": code.lowercased().replacingOccurrences(of: "-", with: " ")])
            XCTAssertEqual(now["role"] as? String, "owner")
            let people = try await alex.people()
            XCTAssertEqual(people["Sam"]?["role"] as? String, "admin")
            XCTAssertEqual(people["Alex"]?["role"] as? String, "owner")
            // It works once, and the earlier owner cannot use it to come back.
            try await owner.call(.post, "/api/recovery/use", ["code": code], expect: 400)
            let state = try await alex.object(.get, "/api/recovery")
            XCTAssertEqual(state["exists"] as? Bool, false)
        }
    }

    func testAChildAccountCannotChatYet() async throws {
        try await withHome { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/people", ["name": "Robin", "role": "child"], expect: 403)
            try await Browser(owner.client).join(try await owner.invite("Kim"))
            let kim = try await self.id("Kim", seenBy: owner)
            try await owner.call(.patch, "/api/admin/people/\(kim)", ["role": "child"], expect: 403)

            // Even if such an account existed, it could not send anything or manage anyone.
            let password = try PasswordHash("a family password")
            let robin = Browser(owner.client)
            let account = try server.store.db.locked { try server.store.insert(name: "Robin", role: .child, status: .active, password: password) }
            robin.session = try server.store.createSession(for: account, password: password)
            let models = try await robin.call(.get, "/api/models") as? [Any]
            XCTAssertEqual(models?.count, 0)
            try await robin.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"], expect: 403)
            try await robin.call(.get, "/api/admin/people", expect: 403)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
        }
    }

    func testALinkEndsWithItsMakersAuthority() throws {
        let store = try HomeStore(folder: folder, key: key)
        let password = try PasswordHash("a family password")
        let owner = try store.createOwner(name: "Sam", password: password)
        func join(_ name: String, _ role: Role) throws -> UUID {
            try store.useLink(try store.invite(name: name, role: role, by: owner.id).link, password: password).id
        }
        let alex = try join("Alex", .admin), kim = try join("Kim", .member)

        // The person moves out of the maker's reach.
        var link = try store.newLink(for: kim, by: alex)
        try store.setRole(.admin, of: kim, by: owner.id)
        XCTAssertThrowsError(try store.holder(ofLink: link))
        try store.setRole(.member, of: kim, by: owner.id)
        // The maker loses their role, then their access. The owner's own link is unaffected.
        link = try store.newLink(for: kim, by: alex)
        let kept = try store.invite(name: "Robin", role: .member, by: owner.id).link
        try store.setRole(.member, of: alex, by: owner.id)
        XCTAssertThrowsError(try store.holder(ofLink: link))
        try store.setRole(.admin, of: alex, by: owner.id)
        link = try store.newLink(for: kim, by: alex)
        try store.setAccess(false, of: alex, by: owner.id)
        XCTAssertThrowsError(try store.holder(ofLink: link))
        XCTAssertNoThrow(try store.holder(ofLink: kept))

        // The earlier owner can't use a kept link to undo a takeover.
        try store.setAccess(true, of: alex, by: owner.id)
        link = try store.newLink(for: alex, by: owner.id)
        _ = try store.takeOver(alex, code: try store.makeRecoveryCode(by: owner.id, password: password))
        XCTAssertThrowsError(try store.holder(ofLink: link))
        XCTAssertNoThrow(try store.holder(ofLink: kept), "the earlier owner is still an admin, so may still invite")
    }

    func testGuessesAtSignInDoNotBlockSomeoneSignedIn() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            try await self.setUp(owner, server)
            for _ in 0..<5 { try await Browser(client).call(.post, "/api/session", ["name": "Sam", "password": "wrong password"], expect: 401) }
            try await owner.call(.post, "/api/recovery", ["current": "correct horse battery"])
            for _ in 0..<5 { try await owner.call(.post, "/api/recovery", ["current": "wrong password"], expect: 400) }
            try await owner.call(.post, "/api/recovery", ["current": "correct horse battery"], expect: 429)
        }
    }
}
