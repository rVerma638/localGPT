@testable import HomeServer
import ChatCore
import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import NIOEmbedded
import XCTest

/// Projects: who is in them, and that nobody else reads or changes what is there.
final class ProjectTests: HomeTestCase {
    private func project(_ browser: Browser, _ name: String) async throws -> String {
        let list = try await browser.call(.post, "/api/projects", ["name": name]) as? [[String: Any]] ?? []
        return try XCTUnwrap(list.first { $0["name"] as? String == name }?["id"] as? String)
    }

    private func names(_ browser: Browser) async throws -> [String] {
        (try await browser.call(.get, "/api/projects") as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    private func fact(_ browser: Browser, _ title: String, _ text: String, in project: String? = nil) async throws -> String {
        var form: [String: Any] = ["title": title, "text": text]
        form["project"] = project
        let list = try await browser.object(.post, "/api/facts", form)
        let entries = (list["files"] as? [[String: Any]] ?? []).compactMap { $0["entry"] as? [String: Any] }
        return try XCTUnwrap(entries.first { $0["title"] as? String == title }?["id"] as? String)
    }

    private func titles(_ browser: Browser, in project: String? = nil) async throws -> [String] {
        let list = try await browser.object(.get, "/api/files" + (project.map { "?project=\($0)" } ?? ""))
        return (list["files"] as? [[String: Any]] ?? []).compactMap { ($0["entry"] as? [String: Any])?["title"] as? String }.sorted()
    }

    /// The files of each collection.
    private func collections(_ browser: Browser, in project: String) async throws -> [String: [String]] {
        let list = try await browser.object(.get, "/api/files?project=\(project)")
        return Dictionary(uniqueKeysWithValues: (list["collections"] as? [[String: Any]] ?? []).map { ($0["name"] as? String ?? "", $0["files"] as? [String] ?? []) })
    }

    private func collection(_ browser: Browser, _ name: String, _ files: [String], in project: String) async throws -> String {
        let list = try await browser.object(.post, "/api/projects/\(project)/collections", ["name": name, "files": files])
        let made = (list["collections"] as? [[String: Any]] ?? []).first { $0["name"] as? String == name.trimmingCharacters(in: .whitespaces) }
        return try XCTUnwrap(made?["id"] as? String)
    }

    private func ask(_ browser: Browser, _ provider: String, _ text: String, in project: String, files: [String] = []) async throws -> String {
        let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": text, "project": project, "files": files])
        XCTAssertEqual((chat["project"] as? String)?.lowercased(), project.lowercased())
        return try XCTUnwrap(chat["id"] as? String)
    }

    private func chats(_ browser: Browser) async throws -> [String] {
        (try await browser.call(.get, "/api/chats") as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    private func id(_ name: String, _ server: HomeServer) throws -> UUID { try XCTUnwrap(try server.store.account(named: name)).account.id }

    /// Search and folders see a project's chats only while their person is in it.
    func testSearchAndFoldersFollowTheProject() async throws {
        try await withHome { owner, _, _, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let garden = try await self.project(owner, "Garden"), attic = try await self.project(owner, "Attic")
            var list = try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"]) as? [[String: Any]] ?? []
            let members = try XCTUnwrap(list.first { $0["id"] as? String == garden }?["members"] as? [[String: Any]])
            let member = try XCTUnwrap(members.first { $0["name"] as? String == "Kim" }?["id"] as? String)
            let inside = try await self.ask(kim, provider, "Where is the heron?", in: garden)
            _ = try await kim.finishedReply(in: inside)
            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Draw a heron"])
            let outside = try XCTUnwrap(chat["id"] as? String)
            _ = try await kim.finishedReply(in: outside)
            for id in [inside, outside] { try await kim.call(.patch, "/api/chats/\(id)", ["folder": "Birds"]) }
            func find(_ filter: [String: Any], _ text: String = "heron") async throws -> [String] {
                let found = try await kim.call(.post, "/api/chats/search", ["text": text, "filter": filter]) as? [[String: Any]] ?? []
                for match in found { XCTAssertEqual(match["project"] as? String, match["chat"] as? String == inside ? garden : nil) }
                return found.compactMap { $0["chat"] as? String }
            }
            var found = try await find([:])
            XCTAssertEqual(Set(found), [inside, outside])
            found = try await find(["project": garden])
            XCTAssertEqual(found, [inside])
            found = try await find(["project": garden, "model": "small", "provider": provider], "")
            XCTAssertEqual(found, [inside], "together with another filter, and without words")
            found = try await find(["project": garden, "model": "large"])
            XCTAssertEqual(found, [])
            for other in [attic, UUID().uuidString] { try await kim.call(.post, "/api/chats/search", ["text": "heron", "filter": ["project": other]], expect: 404) }

            try await owner.call(.delete, "/api/projects/\(garden)/members/\(member)")
            found = try await find([:])
            XCTAssertEqual(found, [outside])
            try await kim.call(.post, "/api/chats/search", ["text": "heron", "filter": ["project": garden]], expect: 404)
            // The folder is renamed for what Kim can see, and the hidden chat stays as it was.
            list = try await kim.call(.put, "/api/folders", ["from": "Birds", "to": "Drawings"]) as? [[String: Any]] ?? []
            XCTAssertEqual(list.map { $0["folder"] as? String }, ["Drawings"])
            try await kim.call(.put, "/api/folders", ["from": "Birds", "to": "Other"], expect: 404)
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            let back = try await kim.call(.get, "/api/chats") as? [[String: Any]] ?? []
            XCTAssertEqual(back.first { $0["id"] as? String == inside }?["folder"] as? String, "Birds")
        }
    }

    /// Two projects with one manager each, and an owner and an admin who are in neither.
    func testNobodyOutsideReadsOrChangesAProject() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client), robin = Browser(owner.client), alex = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await robin.join(try await owner.invite("Robin"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            let garden = try await self.project(kim, "Garden"), attic = try await self.project(robin, "Attic")
            let heron = try await self.fact(kim, "Pond", "The heron comes at dawn.", in: garden)
            let trunk = try await self.fact(robin, "Trunk", "The trunk key is behind the clock.", in: attic)
            let birds = try await self.collection(kim, "Waders", [heron], in: garden)
            let chat = try await self.ask(kim, provider, "Where is the heron?", in: garden, files: [heron])
            _ = try await kim.finishedReply(in: chat)
            let sent = await fake.requests.last ?? ""
            XCTAssertTrue(sent.contains("comes at dawn"))
            let kimID = try self.id("Kim", server), before = await fake.requests.count

            for outsider in [robin, owner, alex] {
                outsider.received = ""
                try await outsider.call(.patch, "/api/projects/\(garden)", ["name": "Taken"], expect: 404)
                try await outsider.call(.delete, "/api/projects/\(garden)", expect: 404)
                try await outsider.call(.put, "/api/projects/\(garden)/settings", ["instructions": "Mine"], expect: 404)
                try await outsider.call(.get, "/api/models?project=\(garden)", expect: 404)
                try await outsider.call(.post, "/api/projects/\(garden)/members", ["name": "Robin"], expect: 404)
                try await outsider.call(.put, "/api/projects/\(garden)/members/\(kimID)", ["manager": false], expect: 404)
                try await outsider.call(.delete, "/api/projects/\(garden)/members/\(kimID)", expect: 404)
                try await outsider.call(.get, "/api/files?project=\(garden)", expect: 404)
                try await outsider.call(.post, "/api/projects/\(garden)/collections", ["name": "Mine"], expect: 404)
                try await outsider.call(.patch, "/api/projects/\(garden)/collections/\(birds)", ["name": "Mine", "remove": [heron]], expect: 404)
                try await outsider.call(.delete, "/api/projects/\(garden)/collections/\(birds)", expect: 404)
                _ = try await outsider.add("Mine.txt", Data("Mine".utf8), project: garden, expect: 404)
                try await outsider.call(.post, "/api/facts", ["title": "Mine", "text": "Mine", "project": garden], expect: 404)
                try await outsider.call(.post, "/api/files/search", ["text": "heron", "project": garden], expect: 404)
                try await outsider.call(.get, "/api/files/\(heron)", expect: 404)
                try await outsider.call(.get, "/api/files/\(heron)/original", expect: 404)
                try await outsider.call(.get, "/api/files/\(heron)/pages/1", expect: 404)
                try await outsider.call(.put, "/api/facts/\(heron)", ["title": "Mine", "text": "Mine"], expect: 404)
                try await outsider.call(.delete, "/api/files/\(heron)", expect: 404)
                try await outsider.call(.get, "/api/chats/\(chat)", expect: 404)
                try await outsider.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi", "project": garden], expect: 404)
                // Someone else's file can't come along by its ID, not even in a project of one's own.
                try await outsider.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "heron", "files": [heron]], expect: 404)
                try await outsider.call(.get, "/api/projects")
                try await outsider.call(.get, "/api/files")
                try await outsider.call(.post, "/api/files/search", ["text": "heron"])
                for text in ["Garden", "Pond", "dawn", "Waders"] { XCTAssertFalse(outsider.received.contains(text), text) }
            }
            try await robin.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "heron", "project": attic, "files": [heron]], expect: 404)
            for path in ["/api/admin/activity", "/api/admin/usage", "/api/admin/people"] { try await owner.call(.get, path) }
            XCTAssertFalse(owner.received.contains("Garden"))
            let after = await fake.requests.count
            XCTAssertEqual(before, after)
            let people = try await self.names(kim), things = try await self.titles(kim, in: garden), own = try await self.titles(kim)
            XCTAssertEqual(people, ["Garden"])
            XCTAssertEqual(things, ["Pond"])
            XCTAssertEqual(own, [], "a project's file showed up among one's own")
            let theirs = try await self.titles(robin, in: attic)
            XCTAssertEqual(theirs, ["Trunk"])
            try await robin.call(.get, "/api/files/\(trunk)")
        }
    }

    /// Someone in two projects can't carry a file from one to the other, or into an ordinary chat or a digest.
    func testFilesStayInTheirProject() async throws {
        try await withHome { owner, server, fake, provider in
            let garden = try await self.project(owner, "Garden"), attic = try await self.project(owner, "Attic")
            let heron = try await self.fact(owner, "Pond", "The heron comes at dawn.", in: garden)
            let own = try await self.fact(owner, "Mine", "My heron book is blue.")
            func send(_ form: [String: Any], expect status: Int) async throws {
                try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "heron"].merging(form) { $1 }, expect: status)
            }
            try await send(["project": attic, "files": [heron]], expect: 404)
            try await send(["files": [heron]], expect: 404)
            let chat = try await self.ask(owner, provider, "Which heron?", in: garden, files: [heron, own])
            _ = try await owner.finishedReply(in: chat)
            let sent = await fake.requests.last ?? ""
            XCTAssertTrue(sent.contains("comes at dawn") && sent.contains("book is blue"))
            try await owner.call(.post, "/api/digests", ["name": "Herons", "files": [heron]], expect: 404)
            func found(_ form: [String: Any]) async throws -> Int {
                let view = try await owner.call(.post, "/api/files/search", ["text": "heron"].merging(form) { $1 })
                return String(describing: view ?? "").components(separatedBy: "comes at dawn").count - 1
            }
            let here = try await found(["project": garden]), there = try await found(["project": attic]), plain = try await found([:])
            XCTAssertGreaterThan(here, 0)
            XCTAssertEqual([there, plain], [0, 0])
            try await owner.call(.get, "/api/files?project=garden", expect: 404)
            try await owner.call(.post, "/api/facts", ["title": "A", "text": "B", "shared": true, "project": garden], expect: 400)
        }
    }

    /// A collection sorts files and never decides who may read them.
    func testCollectionsSortAProjectsFiles() async throws {
        try await withHome { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let garden = try await self.project(owner, "Garden"), attic = try await self.project(owner, "Attic")
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            let pond = try await self.fact(owner, "Pond", "The heron comes at dawn.", in: garden), gate = try await self.fact(owner, "Gate", "The heron sits on the gate.", in: garden)
            let trunk = try await self.fact(owner, "Trunk", "A stuffed heron.", in: attic), own = try await self.fact(owner, "Mine", "My heron book.")
            let path = "/api/projects/\(garden)/collections"
            func sorted(_ browser: Browser) async throws -> [String: [String]] { try await self.collections(browser, in: garden) }

            // Anyone in the project may sort. Two people who do so at once keep each other's changes.
            let birds = try await self.collection(kim, " Waders ", [pond, pond], in: garden)
            try await owner.call(.patch, "\(path)/\(birds)", ["add": [gate]])
            try await kim.call(.patch, "\(path)/\(birds)", ["name": "Birds", "remove": [pond]])
            var now = try await sorted(owner)
            XCTAssertEqual(now, ["Birds": [gate]])
            try await kim.call(.patch, "\(path)/\(birds)", ["add": [pond]])
            _ = try await self.collection(kim, "Locks", [gate], in: garden)
            now = try await sorted(kim)
            XCTAssertEqual(now, ["Birds": [gate, pond], "Locks": [gate]], "a file can be in more than one")

            // Refused, and nothing changes: a name twice, no name, and files from elsewhere.
            try await kim.call(.post, path, ["name": "BIRDS"], expect: 409)
            try await kim.call(.patch, "\(path)/\(birds)", ["name": "locks"], expect: 409)
            try await kim.call(.post, path, ["name": " "], expect: 400)
            for file in [trunk, own, UUID().uuidString] {
                try await owner.call(.post, path, ["name": "Mixed", "files": [pond, file]], expect: 404)
                try await owner.call(.patch, "\(path)/\(birds)", ["name": "Mixed", "add": [file]], expect: 404)
            }
            try await owner.call(.patch, "/api/projects/\(attic)/collections/\(birds)", ["name": "Mixed"], expect: 404)
            try await owner.call(.delete, "/api/projects/\(attic)/collections/\(birds)", expect: 404)
            now = try await sorted(owner)
            XCTAssertEqual(now, ["Birds": [gate, pond], "Locks": [gate]])
            let elsewhere = try await self.collections(owner, in: attic), plain = try await owner.object(.get, "/api/files")
            XCTAssertEqual(elsewhere, [:])
            XCTAssertNil(plain["collections"])

            // A removed file leaves its collections. A corrected fact stays.
            try await owner.call(.put, "/api/facts/\(pond)", ["title": "Pond", "text": "The heron comes at noon."])
            try await owner.call(.delete, "/api/files/\(gate)")
            now = try await sorted(kim)
            XCTAssertEqual(now, ["Birds": [pond], "Locks": []])

            // Without a collection its files are still there.
            try await kim.call(.delete, "\(path)/\(birds)")
            try await kim.call(.delete, "\(path)/\(birds)", expect: 404)
            let left = try await self.titles(kim, in: garden)
            XCTAssertEqual(left, ["Pond"])
            now = try await sorted(owner)
            XCTAssertEqual(now, ["Locks": []])

            // Out of the project, out of its collections, and deleting the project leaves nothing of them.
            try await owner.call(.delete, "/api/projects/\(garden)/members/\(try self.id("Kim", server))")
            kim.received = ""
            try await kim.call(.get, "/api/files?project=\(garden)", expect: 404)
            try await kim.call(.post, path, ["name": "Mine"], expect: 404)
            XCTAssertFalse(kim.received.contains("Locks"))
            try await owner.call(.delete, "/api/projects/\(garden)")
            let project = try XCTUnwrap(UUID(uuidString: garden))
            XCTAssertNil(try server.store.db.locked { try server.store.setting(HomeStore.collectionsName(project)) })
        }
    }

    func testAProjectHasRoomForFiftyCollections() async throws {
        try await withHome { owner, _, _, _ in
            let garden = try await self.project(owner, "Garden")
            for number in 1...50 { _ = try await self.collection(owner, "Box \(number)", [], in: garden) }
            try await owner.call(.post, "/api/projects/\(garden)/collections", ["name": "Box 51"], expect: 409)
            let list = try await owner.object(.get, "/api/files?project=\(garden)")
            let names = (list["collections"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            XCTAssertEqual(names, (1...50).map { "Box \($0)" }, "in the order people count")
        }
    }

    // MARK: Instructions and model

    func testInstructionsStayInTheirProject() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let garden = try await self.project(owner, "Garden"), attic = try await self.project(owner, "Attic")
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            try await owner.call(.put, "/api/admin/instructions", ["text": "Be brief."])
            try await owner.call(.put, "/api/projects/\(garden)/settings", ["instructions": "  Name plants in Latin. "])
            try await owner.call(.put, "/api/projects/\(attic)/settings", ["instructions": "Talk about boxes."])
            try await kim.call(.put, "/api/projects/\(garden)/settings", ["instructions": "Mine"], expect: 403)
            try await owner.call(.put, "/api/projects/\(garden)/settings", ["instructions": String(repeating: "a", count: 4097)], expect: 400)

            /// What the provider was told in a chat, by person and project.
            func told(_ browser: Browser, _ project: String?, chat: String? = nil) async throws -> (chat: String, text: String) {
                var form: [String: Any] = chat.map { ["chat": $0, "text": "Hi"] } ?? ["provider": provider, "model": "small", "text": "Hi"]
                form["project"] = project
                let id = try await browser.object(.post, "/api/messages", form)["id"] as? String ?? ""
                _ = try await browser.finishedReply(in: id)
                return (id, await fake.requests.last ?? "")
            }
            let first = try await told(kim, garden)
            let home = try XCTUnwrap(first.text.range(of: "Be brief.")), own = try XCTUnwrap(first.text.range(of: "Name plants in Latin."))
            XCTAssertLessThan(home.lowerBound, own.lowerBound)
            XCTAssertFalse(first.text.contains("boxes"))
            XCTAssertTrue(first.text.contains("You are the AI model small"))
            let second = try await told(owner, attic).text, plain = try await told(owner, nil).text
            XCTAssertTrue(second.contains("boxes") && !second.contains("Latin"))
            XCTAssertTrue(plain.contains("Be brief.") && !plain.contains("Latin") && !plain.contains("boxes") && !plain.contains("this project"))
            // Naming another project in a later message changes nothing, and a correction counts from the next one.
            try await owner.call(.put, "/api/projects/\(garden)/settings", ["instructions": "Name plants in Greek."])
            let later = try await told(kim, attic, chat: first.chat).text
            XCTAssertTrue(later.contains("Greek") && !later.contains("Latin") && !later.contains("boxes"))
            // Once the project is gone, so are its instructions.
            try await owner.call(.delete, "/api/projects/\(garden)")
            let after = try await told(kim, nil, chat: first.chat).text
            XCTAssertFalse(after.contains("Greek"))
            XCTAssertNil(try server.store.db.locked { try server.store.setting("project/" + garden.uppercased()) })
        }
    }

    func testAProjectSuggestsAModelAndNeverPicksOne() async throws {
        try await withHome { owner, server, fake, provider in
            try await owner.call(.put, "/api/admin/providers/\(provider)/models", ["model": "large", "enabled": true])
            try await owner.call(.put, "/api/models/preferred", ["provider": provider, "model": "small"], expect: 204)
            let garden = try await self.project(owner, "Garden"), attic = try await self.project(owner, "Attic")
            let settings = "/api/projects/\(garden)/settings", large: [String: Any] = ["provider": provider, "model": "large"]
            try await owner.call(.put, settings, ["instructions": "", "model": large])
            /// The preselected model, with a mark when it can't be used.
            func offered(_ place: String) async throws -> [String] {
                let list = try await owner.call(.get, "/api/models" + place) as? [[String: Any]] ?? []
                return list.filter { $0["preferred"] as? Bool == true }.map { "\($0["model"] ?? "")" + ($0["available"] as? Bool == true ? "" : " off") }
            }
            var seen = [try await offered(""), try await offered("?project=\(garden)"), try await offered("?project=\(attic)")]
            XCTAssertEqual(seen, [["small"], ["large"], ["small"]])
            // Another model can be chosen, and a question without one is refused.
            let chat = try await self.ask(owner, provider, "Hi", in: garden)
            _ = try await owner.finishedReply(in: chat)
            try await owner.call(.post, "/api/messages", ["text": "Hi", "project": garden], expect: 400)
            // Turned off, it is shown as off and nothing takes its place.
            try await owner.call(.put, "/api/admin/providers/\(provider)/models", ["model": "large", "enabled": false])
            seen = [try await offered(""), try await offered("?project=\(garden)")]
            XCTAssertEqual(seen, [["small"], ["large off"]])
            let before = await fake.requests.count
            try await owner.call(.post, "/api/messages", large.merging(["text": "Hi", "project": garden]) { $1 }, expect: 404)
            let after = await fake.requests.count
            XCTAssertEqual(before, after)
            // The instructions can still be changed. Choosing it anew can't be done.
            try await owner.call(.put, settings, ["instructions": "Be kind.", "model": large])
            try await owner.call(.put, "/api/projects/\(attic)/settings", ["instructions": "", "model": large], expect: 404)
            try await owner.call(.put, "/api/projects/\(attic)/settings", ["instructions": "", "model": ["provider": Demo.id.uuidString, "model": Demo.model]], expect: 400)
            try await owner.call(.put, settings, ["instructions": "Be kind."])
            let own = try await offered("?project=\(garden)")
            XCTAssertEqual(own, ["small"])
        }
    }

    func testManagersAndMembers() async throws {
        try await withHome { owner, server, _, _ in
            let kim = Browser(owner.client), robin = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await robin.join(try await owner.invite("Robin"))
            _ = try await owner.invite("Waiting")
            let garden = try await self.project(kim, "Garden"), path = "/api/projects/\(garden)"
            let kimID = try self.id("Kim", server), robinID = try self.id("Robin", server)
            for name in ["Nobody", "Waiting", "Rob"] { try await kim.call(.post, path + "/members", ["name": name], expect: 404) }
            try await kim.call(.post, path + "/members", ["name": " robin "])
            try await kim.call(.post, path + "/members", ["name": "Robin"], expect: 409)
            // A member adds and corrects, and only a manager changes the project itself.
            let note = try await self.fact(robin, "Note", "Water the beans.", in: garden)
            try await robin.call(.put, "/api/facts/\(note)", ["title": "Note", "text": "Water the peas."])
            try await robin.call(.patch, path, ["name": "Taken"], expect: 403)
            try await robin.call(.delete, path, expect: 403)
            try await robin.call(.post, path + "/members", ["name": "Sam"], expect: 403)
            try await robin.call(.put, path + "/members/\(robinID)", ["manager": true], expect: 403)
            try await robin.call(.delete, path + "/members/\(kimID)", expect: 403)
            // Somebody always manages it.
            try await kim.call(.delete, path + "/members/\(kimID)", expect: 409)
            try await kim.call(.put, path + "/members/\(kimID)", ["manager": false], expect: 409)
            try await kim.call(.put, path + "/members/\(robinID)", ["manager": true])
            try await kim.call(.patch, path, ["name": "Big garden"])
            try await kim.call(.delete, path + "/members/\(kimID)")
            let left = try await self.names(kim), stays = try await self.names(robin)
            XCTAssertEqual(left, [])
            XCTAssertEqual(stays, ["Big garden"])
            try await kim.call(.get, "/api/files/\(note)", expect: 404)
        }
    }

    func testRemovalEndsWhatIsOpen() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client), second = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await second.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let garden = try await self.project(owner, "Garden"), kimID = try self.id("Kim", server)
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            let heron = try await self.fact(owner, "Pond", "The heron comes at dawn.", in: garden)
            let mine = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "An ordinary chat"])["id"] as? String ?? ""
            _ = try await kim.finishedReply(in: mine)
            let chat = try await self.ask(kim, provider, "please wait for the heron", in: garden, files: [heron])
            let session = second.session ?? "", client = owner.client
            let stream = Task {
                try await client.execute(uri: "/api/chats/\(chat)/reply", method: .get, headers: [.authorization: "Bearer " + session]) { String(buffer: $0.body) }
            }
            try await Task.sleep(for: .milliseconds(100))
            try await owner.call(.delete, "/api/projects/\(garden)/members/\(kimID)")
            // The stream ends without the provider answering, because the reply was stopped.
            let heard = try await stream.value
            XCTAssertFalse(heard.contains("there"))
            for browser in [kim, second] {
                let seen = try await self.chats(browser)
                XCTAssertEqual(seen, [mine])
                try await browser.call(.get, "/api/chats/\(chat)", expect: 404)
                try await browser.call(.get, "/api/chats/\(chat)/reply", expect: 404)
                try await browser.call(.post, "/api/chats/\(chat)/stop", [:], expect: 404)
                try await browser.call(.patch, "/api/chats/\(chat)", ["title": "Mine"], expect: 404)
                try await browser.call(.delete, "/api/chats/\(chat)", expect: 404)
                try await browser.call(.post, "/api/messages", ["chat": chat, "text": "And now?"], expect: 404)
                try await browser.call(.get, "/api/files/\(heron)", expect: 404)
                let search = try await browser.call(.post, "/api/chats/search", ["text": "heron"])
                XCTAssertFalse(String(describing: search ?? "").contains("heron"))
            }
            await fake.release()
            // Back in, the chat is as it was, with its reply stopped.
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            let reply = try await kim.finishedReply(in: chat)
            XCTAssertEqual(reply["state"] as? String, "stopped")
        }
    }

    /// Every way a request could go on after its person was removed checks again at the last moment.
    func testARemovedPersonsOlderWorkStops() async throws {
        try await withHome { owner, server, _, _ in
            let store = server.store
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let person = try XCTUnwrap(try store.account(named: "Kim")).account, sam = try self.id("Sam", server)
            let garden = try store.addProject("Garden", by: sam)
            try store.addMember(named: "Kim", to: garden, manager: false, by: sam)
            let view = try store.chats(of: person, startingIn: garden)
            _ = try store.removeMember(person.id, from: garden, by: sam)
            XCTAssertThrowsError(try store.link(UUID(), to: garden, for: person.id))
            XCTAssertThrowsError(try view.create(provider: UUID(), named: "Fake", model: "small", prompt: "Hi"))
            XCTAssertEqual(try store.chats(of: person).chats().count, 0)
            // Access that is off, or a child's account, ends it too.
            try store.addMember(named: "Kim", to: garden, manager: false, by: sam)
            XCTAssertNoThrow(try store.checkMember(person.id, of: garden))
            try store.db.locked { try store.db.execute("UPDATE account SET role = 'child' WHERE id = ?", [.text(person.id.uuidString)]) }
            XCTAssertThrowsError(try store.checkMember(person.id, of: garden))
            XCTAssertEqual(try store.projects(of: person.id), [])
        }
    }

    /// The upload's body arrives after the person was removed.
    func testASlowUploadAfterRemovalIsNotKept() async throws {
        try await withHome { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let sam = try self.id("Sam", server), person = try self.id("Kim", server)
            let garden = try server.store.addProject("Garden", by: sam)
            try server.store.addMember(named: "Kim", to: garden, manager: false, by: sam)
            let store = server.store
            let body = RequestBody(asyncSequence: SlowBody { _ = try? store.removeMember(person, from: garden, by: sam) })
            let request = Request(head: .init(method: .post, scheme: "http", authority: "localhost", path: "/api/files?project=\(garden)", headerFields: [
                .authorization: "Bearer " + (kim.session ?? ""), .origin: "http://localhost", .contentType: "application/octet-stream", .init("X-File-Name")!: "Late.txt"
            ]), body: body)
            let context = BasicRequestContext(source: ApplicationRequestContextSource(channel: EmbeddedChannel(), logger: Logger(label: "test")))
            let response = try await server.router().buildResponder().respond(to: request, context: context)
            XCTAssertEqual(response.status, .notFound)
            XCTAssertEqual(try store.library(ofProject: garden).entries().count, 0)
        }
    }

    func testDeletingAProject() async throws {
        try await withHome { owner, server, _, provider in
            let kim = Browser(owner.client), robin = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await robin.join(try await owner.invite("Robin"))
            let garden = try await self.project(owner, "Garden"), path = "/api/projects/\(garden)"
            for name in ["Kim", "Robin"] { try await owner.call(.post, path + "/members", ["name": name]) }
            let heron = try await self.fact(owner, "Pond", "The heron comes at dawn.", in: garden)
            let stays = try await self.ask(kim, provider, "Hello", in: garden), gone = try await self.ask(robin, provider, "Hello", in: garden)
            _ = try await kim.finishedReply(in: stays)
            _ = try await robin.finishedReply(in: gone)
            try await owner.call(.delete, path + "/members/\(try self.id("Robin", server))")
            let file = server.store.folder.appendingPathComponent(HomeStore.projectFile(try XCTUnwrap(UUID(uuidString: garden))))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            try await owner.call(.delete, path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            try await owner.call(.get, "/api/files/\(heron)", expect: 404)
            try await owner.call(.get, "/api/files?project=\(garden)", expect: 404)
            let kept = try await kim.object(.get, "/api/chats/\(stays)")
            XCTAssertNil((kept["chat"] as? [String: Any])?["project"])
            try await robin.call(.get, "/api/chats/\(gone)", expect: 404)
            // Files that a crash left are removed when Home starts.
            try Data("left".utf8).write(to: file)
            _ = try HomeStore(folder: server.store.folder, key: self.key)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testABackupBringsProjectsBackWithTheirRules() throws {
        let store = try HomeStore(folder: folder, key: key), password = try PasswordHash("correct horse battery")
        let sam = try store.createOwner(name: "Sam", password: password)
        let garden = try store.addProject("Garden", by: sam.id)
        try store.library(ofProject: garden).add(try KnowledgeSource(kind: .fact, title: "Pond", bytes: Data("The heron comes at dawn.".utf8)))
        let pond = try XCTUnwrap(try store.library(ofProject: garden).entries().first?.id), box = FileCollection(id: UUID(), name: "Birds", files: [pond])
        try store.changeCollections(of: garden, by: sam.id) { all, _ in all.append(box) }
        let chat = try store.chats(of: sam, startingIn: garden).create(provider: UUID(), named: "Fake", model: "small", prompt: "Hi")
        let code = try store.backupCode(for: sam.id, password: password, replace: false)
        let made = try store.prepareBackup(for: sam.id)
        var data = made.header
        for part in made.files { data += try Data(contentsOf: part) }
        let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: other) }
        let target = other.appendingPathComponent("home"), file = other.appendingPathComponent("backup")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try data.write(to: file)
        let restored = try HomeStore.prepareRestore(file, code: code, in: target, key: Data(repeating: 9, count: 32)).install()
        XCTAssertEqual(try restored.projects(of: sam.id).map(\.name), ["Garden"])
        XCTAssertEqual(try restored.library(ofProject: garden).entries().map(\.title), ["Pond"])
        XCTAssertEqual(try restored.collections(of: garden, for: sam.id), [box])
        XCTAssertThrowsError(try restored.collections(of: garden, for: UUID()))
        XCTAssertEqual(try restored.chats(of: sam).chats().map(\.project), [garden])
        XCTAssertEqual(try restored.chats(of: sam).chats().map(\.id), [chat.id])
        XCTAssertThrowsError(try restored.checkMember(UUID(), of: garden))
    }
}

/// A body that does something before its last part arrives.
private struct SlowBody: AsyncSequence, Sendable {
    typealias Element = ByteBuffer
    let meanwhile: @Sendable () -> Void

    struct AsyncIterator: AsyncIteratorProtocol {
        let meanwhile: @Sendable () -> Void
        var part = 0
        mutating func next() async throws -> ByteBuffer? {
            part += 1
            if part == 2 { meanwhile() }
            return part < 3 ? ByteBuffer(string: "Some text. ") : nil
        }
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(meanwhile: meanwhile) }
}
