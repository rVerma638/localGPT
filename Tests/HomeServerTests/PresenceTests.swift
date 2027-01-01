import Foundation
import HummingbirdTesting
import XCTest
@testable import HomeServer

final class PresenceTests: HomeTestCase {
    func testTheAppRecognizesItsOwnServer() async throws {
        let server = try HomeServer(folder: folder, key: key, build: "7", port: 0)
        let folder = self.folder, key = self.key
        try await server.application().test(.live) { client in
            let port = try XCTUnwrap(client.port)
            // The test server listens on localhost, which a Mac may take to mean ::1. The real one uses 127.0.0.1.
            let answer = await HomePresence.find(key: key, host: "localhost", port: port)
            let found = try XCTUnwrap(answer)
            XCTAssertEqual(found.build, "7")
            XCTAssertTrue(found.needsSetup)
            XCTAssertEqual(found.page(key: key).fragment, "setup=" + server.setupCode)
            // Another home's key, or another program on the port, is not mistaken for this one.
            let stranger = await HomePresence.find(key: Data(repeating: 5, count: 32), host: "localhost", port: port)
            XCTAssertNil(stranger)

            _ = try server.store.createOwner(name: "Sam", password: PasswordHash("correct horse battery"))
            let later = await HomePresence.find(key: key, host: "localhost", port: port)
            XCTAssertEqual(later?.needsSetup, false)
            XCTAssertNil(later?.page(key: key).fragment)
        }
        // The app and the service make the same link without talking to each other.
        XCTAssertEqual(try HomeServer(folder: folder, key: key).setupCode, server.setupCode)
        XCTAssertNotEqual(HomeServer.setupCode(Data(repeating: 5, count: 32)), server.setupCode)
    }

    func testAnAnswerCannotBeReplayedOrChanged() throws {
        let secret = HomePresence.proofKey(key)
        let answer = HomePresence(needsSetup: false, build: "7", challenge: "one", key: secret)
        XCTAssertTrue(answer.isGenuine("one", key: secret))
        XCTAssertFalse(answer.isGenuine("two", key: secret))
        let text = String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
        let changed = text.replacingOccurrences(of: #""needsSetup":false"#, with: #""needsSetup":true"#)
        XCTAssertNotEqual(text, changed)
        XCTAssertFalse(try JSONDecoder().decode(HomePresence.self, from: Data(changed.utf8)).isGenuine("one", key: secret))
    }

    func testOneServerAtATime() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var first: FolderLock? = try await FolderLock(folder)
        withExtendedLifetime(first) {}
        do {
            _ = try await FolderLock(folder, patience: .milliseconds(300))
            XCTFail("Two servers may not share a folder.")
        } catch { XCTAssertTrue(error is HomeError) }
        // The next one waits for the first to finish.
        async let next = FolderLock(folder, patience: .seconds(10))
        try await Task.sleep(for: .milliseconds(300))
        first = nil
        _ = try await next
    }

    /// As when the owner turns Home off and on again, or moves it to the background.
    func testTheNextServerStartsOnceTheFirstHasStopped() async throws {
        for _ in 0..<2 {
            let ready = expectation(description: "ready")
            let folder = self.folder, key = self.key
            let serving = Task {
                let server = try await HomeServer.open(folder: folder, key: key, port: 0)
                try await server.run { ready.fulfill() }
            }
            await fulfillment(of: [ready], timeout: 5)
            do {
                _ = try await FolderLock(folder, patience: .milliseconds(100))
                XCTFail("The lock is not held while serving.")
            } catch { XCTAssertTrue(error is HomeError) }
            serving.cancel()
            _ = await serving.result
        }
        _ = try await FolderLock(folder, patience: .milliseconds(500))
    }

    func testAMovedAppNeedsANewLoginAgent() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("agent.plist")
        let old = "/Users/sam/Downloads/localGPT Home.app/Contents/MacOS/localGPT Home"
        let new = "/Applications/localGPT Home.app/Contents/MacOS/localGPT Home"
        func isCurrent(_ running: String?, _ program: String?) -> Bool {
            LoginAgent.isCurrent(running: running, build: "7", program: program, file: file)
        }
        XCTAssertFalse(isCurrent("7", old), "without a file nothing starts at login")
        try LoginAgent.contents(program: old, argument: "--serve").write(to: file)
        XCTAssertTrue(isCurrent("7", old))
        XCTAssertFalse(isCurrent("7", new), "the same build still runs, but macOS would look for it in the old place")
        XCTAssertFalse(isCurrent("6", old))
        XCTAssertFalse(isCurrent(nil, old))
        try LoginAgent.contents(program: new, argument: "--serve").write(to: file)
        XCTAssertTrue(isCurrent("7", new))
        try Data("not a property list".utf8).write(to: file)
        XCTAssertFalse(isCurrent("7", new))
    }

    func testStageSharesNothingWithTheRealHome() throws {
        let home = HomeEdition(bundle: "com.localgpt.home"), stage = HomeEdition(bundle: "com.localgpt.home.stage")
        // These names lead to the household's data, so they must never change by accident.
        XCTAssertEqual([home.name, home.bundle, home.keychainService, home.agentLabel, String(home.port)],
                       ["localGPT Home", "com.localgpt.home", "localGPT.home.v1", "com.localgpt.home.server", "8470"])
        XCTAssertEqual([stage.name, stage.bundle, stage.keychainService, stage.agentLabel, String(stage.port)],
                       ["localGPT Home Stage", "com.localgpt.home.stage", "localGPT.home.stage.v1", "com.localgpt.home.stage.server", "8471"])
        XCTAssertFalse(HomeEdition().isStage)
        let agent = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: LoginAgent.contents(program: "/a", argument: "--serve", edition: stage), format: nil) as? [String: Any])
        XCTAssertEqual(agent["Label"] as? String, "com.localgpt.home.stage.server")
        XCTAssertEqual(agent["AssociatedBundleIdentifiers"] as? String, "com.localgpt.home.stage")
    }

    func testOnlyStageMarksItsPageAndOnlyPeopleSeeTheVersion() async throws {
        for isStage in [false, true] {
            let edition = HomeEdition(bundle: isStage ? HomeEdition.stageBundle : nil, version: "1.2.3")
            let server = try HomeServer(folder: folder.appendingPathComponent(edition.name), key: key, edition: edition)
            try await server.application().test(.router) { client in
                let page = try await client.execute(uri: "/", method: .get) { String(buffer: $0.body) }
                XCTAssertEqual(page.contains("<body class=\"stage\">"), isStage)
                XCTAssertTrue(page.contains("<title>\(edition.name)</title>"))
                let text = try await client.execute(uri: "/manifest.webmanifest", method: .get) { Data(buffer: $0.body) }
                let manifest = try XCTUnwrap(try JSONSerialization.jsonObject(with: text) as? [String: Any])
                XCTAssertEqual(manifest["name"] as? String, edition.name, "a phone can have both on its home screen")
                XCTAssertEqual(manifest["short_name"] as? String, isStage ? "Home Stage" : "localGPT")
                let state = try await client.execute(uri: "/api/state", method: .get) { String(buffer: $0.body) }
                XCTAssertFalse(state.contains("version"))
            }
        }
    }
}
