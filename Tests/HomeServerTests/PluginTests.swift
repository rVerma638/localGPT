import Foundation
import XCTest
@testable import HomeServer

/// Plugins are made up here. Nothing in them reaches a real service.
final class PluginTests: HomeTestCase {
    private static let garden = """
    # Garden helper
    > Made up for the tests.

    ## About
    Plans for a made-up garden.

    ## Instructions
    Answer questions about the garden in the words of a gardener called Basil.

    ## Templates
    ### Weekly plan
    Plan this week in the garden for:

    ### Frost check
    Is there anything to cover tonight?

    ## Services
    ### Garden notes
    - Kind: mcp
    - Address: http://127.0.0.1:9/mcp
    - Tools: notes.read, notes.list
    """

    func testTheReaderIsStrictAndSaysWhere() throws {
        let plugin = try Plugin(Self.garden)
        XCTAssertEqual(plugin.name, "Garden helper")
        XCTAssertEqual(plugin.about, "Plans for a made-up garden.")
        XCTAssertEqual(plugin.templates.map(\.name), ["Weekly plan", "Frost check"])
        XCTAssertEqual(plugin.templates.first?.text, "Plan this week in the garden for:")
        XCTAssertEqual(plugin.services, [Plugin.Service(name: "Garden notes", kind: "mcp", address: "http://127.0.0.1:9/mcp", tools: ["notes.read", "notes.list"])])

        func mistake(_ text: String) -> PluginMistake? {
            do { _ = try Plugin(text); return nil } catch { return error as? PluginMistake }
        }
        XCTAssertEqual(mistake("## Instructions\nHi")?.line, 1, "no name")
        XCTAssertEqual(mistake("# A\n## Instructions\nHi\n## Secrets\nx")?.line, 4)
        XCTAssertEqual(mistake("# A\n## Instructions\nHi\n## Instructions\nAgain")?.line, 4)
        XCTAssertEqual(mistake("# A\nloose text")?.line, 2)
        XCTAssertEqual(mistake("# A\n## Instructions\nHi\u{202E}there")?.line, 3, "a character that can’t be seen")
        XCTAssertEqual(mistake("# A\n## Templates\n### One")?.line, 3, "a template with no text")
        XCTAssertEqual(mistake("# A\n## Services\n### S\n- Kind: mcp\n- Address: https://s.example\n- Tools: read\n- Key: abc")?.line, 7, "no keys in a plugin")
        XCTAssertEqual(mistake("# A\n## Services\n### S\n- Kind: mcp\n- Address: https://name:word@s.example\n- Tools: read")?.line, 5)
        XCTAssertEqual(mistake("# A\n## Services\n### S\n- Kind: mcp\n- Address: https://s.example?token=1\n- Tools: read")?.line, 5)
        XCTAssertEqual(mistake("# A\n## Services\n### S\n- Kind: mcp\n- Address: https://s.example")?.line, 3, "no tools")
        XCTAssertEqual(mistake("# A\n## About\nOnly about"), PluginMistake(line: 1, message: "The file has no instructions, templates or services."))
        XCTAssertNotNil(mistake("# A\n## Instructions\n" + String(repeating: "a", count: Plugin.mostBytes)))
    }

    func testAPluginDoesNothingUntilItIsOnAndNothingOnceItIsGone() async throws {
        try await withHome { owner, server, fake, provider in
            func sent() async throws -> String {
                let id = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "What now?"])["id"] as? String ?? ""
                _ = try await owner.finishedReply(in: id)
                return await fake.requests.last ?? ""
            }
            let servicesBefore = try await server.connections.list(for: UUID()).count
            let read = try await owner.object(.post, "/api/admin/plugins/read", ["text": Self.garden])
            XCTAssertEqual(read["name"] as? String, "Garden helper")
            XCTAssertEqual(read["text"] as? String, Self.garden, "the whole file, to read before installing")
            XCTAssertEqual(try server.store.plugins(), [], "reading saves nothing")
            let fingerprint = try XCTUnwrap(read["fingerprint"] as? String)

            try await owner.call(.post, "/api/admin/plugins", ["text": Self.garden + "\nMore", "fingerprint": fingerprint], expect: 400)
            let installed = try await owner.object(.post, "/api/admin/plugins", ["text": Self.garden, "fingerprint": fingerprint])
            let plugin = try XCTUnwrap((installed["plugins"] as? [[String: Any]])?.first)
            let id = try XCTUnwrap(plugin["id"] as? String)
            XCTAssertEqual(plugin["on"] as? Bool, false)
            XCTAssertEqual(installed["addsServices"] as? Bool, true)
            try await owner.call(.post, "/api/admin/plugins", ["text": Self.garden, "fingerprint": fingerprint], expect: 400)

            var text = try await sent()
            XCTAssertFalse(text.contains("Basil"), "off")
            var templates = try await owner.call(.get, "/api/plugins/templates") as? [Any]
            XCTAssertEqual(templates?.count, 0)

            try await owner.call(.put, "/api/admin/plugins/\(id)", ["on": true])
            text = try await sent()
            XCTAssertTrue(text.contains("Basil"))
            XCTAssertTrue(text.contains("installed"), "said where the instructions come from")
            templates = try await owner.call(.get, "/api/plugins/templates") as? [Any]
            XCTAssertEqual(templates?.count, 2)
            let services = try await server.connections.list(for: UUID())
            XCTAssertEqual(services.count, servicesBefore, "a plugin adds no service by itself")

            try await owner.call(.put, "/api/admin/plugins/\(id)", ["on": false])
            text = try await sent()
            XCTAssertFalse(text.contains("Basil"))
            try await owner.call(.put, "/api/admin/plugins/\(id)", ["on": true])
            try await owner.call(.delete, "/api/admin/plugins/\(id)")
            text = try await sent()
            XCTAssertFalse(text.contains("Basil"), "nothing is left behind")
            templates = try await owner.call(.get, "/api/plugins/templates") as? [Any]
            XCTAssertEqual(templates?.count, 0)
            try await owner.call(.put, "/api/admin/plugins/\(id)", ["on": true], expect: 404)

            let kinds = try server.store.events().map(\.kind)
            XCTAssertEqual(kinds.filter { $0.rawValue.hasPrefix("plugin") }, [.pluginRemoved, .pluginOn, .pluginOff, .pluginOn, .pluginInstalled])
        }
    }

    func testOnlyAdminsChangePluginsAndChildrenGetNone() async throws {
        try await withHome(children: true) { owner, server, fake, provider in
            let kim = Browser(owner.client), alex = Browser(owner.client), robin = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await robin.join(try await owner.invite("Robin", role: "child"))
            let fingerprint = Plugin.fingerprint(Self.garden)
            try await kim.call(.post, "/api/admin/plugins", ["text": Self.garden, "fingerprint": fingerprint], expect: 403)
            try await robin.call(.post, "/api/admin/plugins", ["text": Self.garden, "fingerprint": fingerprint], expect: 403)
            let installed = try await alex.object(.post, "/api/admin/plugins", ["text": Self.garden, "fingerprint": fingerprint])
            XCTAssertEqual(installed["addsServices"] as? Bool, false, "adding a service is the owner’s")
            let id = try XCTUnwrap((installed["plugins"] as? [[String: Any]])?.first?["id"] as? String)
            try await kim.call(.put, "/api/admin/plugins/\(id)", ["on": true], expect: 403)
            try await kim.call(.delete, "/api/admin/plugins/\(id)", expect: 403)
            try await alex.call(.post, "/api/admin/plugins/\(id)/services", ["name": "Garden notes"], expect: 403)
            try await alex.call(.put, "/api/admin/plugins/\(id)", ["on": true])

            let kims = try await kim.call(.get, "/api/plugins/templates") as? [Any]
            XCTAssertEqual(kims?.count, 2, "adults use the templates")
            try await robin.call(.get, "/api/plugins/templates", expect: 403)
            XCTAssertEqual(try server.store.pluginsOn(for: .child), [])
            XCTAssertFalse(try server.store.homeInstructions(for: .child).contains("Basil"))
            XCTAssertTrue(try server.store.homeInstructions(for: .member).contains("Basil"))
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
            _ = provider
        }
    }

    func testAMistakeChangesNothing() async throws {
        try await withHome { owner, server, _, _ in
            let broken = "# Broken\n## Instructions\nHi\n## Secrets\nkey"
            let answer = try await owner.call(.post, "/api/admin/plugins/read", ["text": broken], expect: 400)
            XCTAssertTrue(owner.received.contains("Line 4"), "\(String(describing: answer))")
            try await owner.call(.post, "/api/admin/plugins", ["text": broken, "fingerprint": Plugin.fingerprint(broken)], expect: 400)
            XCTAssertEqual(try server.store.plugins(), [])

            // Turning one on can't make the instructions longer than a model is sent.
            let long = String(repeating: "Be kind. ", count: 160)
            var ids: [String] = []
            for name in ["One", "Two", "Three"] {
                let text = "# \(name)\n## Instructions\n\(long)"
                let view = try await owner.object(.post, "/api/admin/plugins", ["text": text, "fingerprint": Plugin.fingerprint(text)])
                ids.append(try XCTUnwrap((view["plugins"] as? [[String: Any]])?.last?["id"] as? String))
            }
            try await owner.call(.put, "/api/admin/plugins/\(ids[0])", ["on": true])
            try await owner.call(.put, "/api/admin/plugins/\(ids[1])", ["on": true])
            try await owner.call(.put, "/api/admin/plugins/\(ids[2])", ["on": true], expect: 400)
            XCTAssertEqual(try server.store.plugins().map(\.on), [true, true, false])
        }
    }
}
