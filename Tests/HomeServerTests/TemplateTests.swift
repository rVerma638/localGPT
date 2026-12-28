import Foundation
import XCTest
@testable import HomeServer

final class TemplateTests: HomeTestCase {
    private func list(_ browser: Browser, _ found: Any?) throws -> [(id: String, name: String, text: String)] {
        try XCTUnwrap(found as? [[String: Any]]).map { ($0["id"] as? String ?? "", $0["name"] as? String ?? "", $0["text"] as? String ?? "") }
    }

    func testTemplatesAreSavedChangedAndRemoved() async throws {
        try await withHome { browser, server, fake, _ in
            let text = "Plan dinners for:\n\n<b>\u{1F9AD} é</b> `x` "
            try await browser.call(.post, "/api/templates", ["name": " weekly plan ", "text": text])
            var all = try self.list(browser, try await browser.call(.post, "/api/templates", ["name": "Letter", "text": "Dear"]))
            XCTAssertEqual(all.map(\.name), ["Letter", "weekly plan"])
            XCTAssertEqual(all[1].text, text, "kept exactly, with its spaces")
            for (name, text) in [("", "a"), ("  ", "a"), ("two\nlines", "a"), (String(repeating: "a", count: 61), "a"), ("A", " \n"), ("A", String(repeating: "é", count: 10_001))] {
                try await browser.call(.post, "/api/templates", ["name": name, "text": text], expect: 400)
                try await browser.call(.put, "/api/templates/\(all[0].id)", ["name": name, "text": text], expect: 400)
            }
            all = try self.list(browser, try await browser.call(.put, "/api/templates/\(all[0].id)", ["name": "Zoo", "text": "Dear zoo"]))
            XCTAssertEqual(all.map(\.name), ["weekly plan", "Zoo"])
            let id = all[0].id
            all = try self.list(browser, try await browser.call(.delete, "/api/templates/\(id)"))
            XCTAssertEqual(all.map(\.text), ["Dear zoo"])
            try await browser.call(.delete, "/api/templates/\(id)", expect: 404)
            try await browser.call(.put, "/api/templates/\(id)", ["name": "A", "text": "b"], expect: 404)
            all = try self.list(browser, try await browser.call(.get, "/api/templates"))
            XCTAssertEqual(all.count, 1)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0, "saving a template asks the provider nothing")

            // There is an end to how many one person keeps.
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account)
            let store = try server.store.chats(of: sam)
            for number in 1..<ChatStore.templateLimit { _ = try store.addTemplate(name: "\(number)", text: "a") }
            try await browser.call(.post, "/api/templates", ["name": "One more", "text": "a"], expect: 400)
        }
    }

    /// Not even the owner can read, change or remove another person's templates.
    func testTemplatesOfOnePersonAreNoOneElses() async throws {
        try await withHome { owner, _, _, _ in
            let member = Browser(owner.client)
            try await member.join(try await owner.invite("Kim"))
            let theirs = try self.list(member, try await member.call(.post, "/api/templates", ["name": "Surprise", "text": "party"]))
            let id = try XCTUnwrap(theirs.first?.id)
            let seen = try self.list(owner, try await owner.call(.get, "/api/templates"))
            XCTAssertTrue(seen.isEmpty)
            try await owner.call(.put, "/api/templates/\(id)", ["name": "Seen", "text": "Seen"], expect: 404)
            try await owner.call(.delete, "/api/templates/\(id)", expect: 404)
            let kept = try self.list(member, try await member.call(.get, "/api/templates"))
            XCTAssertEqual(kept.map(\.text), ["party"])

            let person = try await owner.people()["Kim"]
            let kim = try XCTUnwrap(person?["id"] as? String)
            try await owner.call(.patch, "/api/admin/people/\(kim)", ["access": false])
            try await member.call(.get, "/api/templates", expect: 401)
            try await member.call(.post, "/api/templates", ["name": "Late", "text": "Late"], expect: 401)
        }
    }
}
