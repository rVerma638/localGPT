import Foundation
import HummingbirdTesting
import NIOCore
import XCTest
@testable import HomeServer

private final class Reader: SpeechReader, @unchecked Sendable {
    private let lock = NSLock()
    private var now: SpeechStanding
    private var heard: [(count: Int, first: Int16?, language: String)] = []
    let answer: @Sendable () async throws -> String

    init(_ now: SpeechStanding = .ready, answer: @escaping @Sendable () async throws -> String = { " What is a seal? " }) { (self.now, self.answer) = (now, answer) }

    var calls: [(count: Int, first: Int16?, language: String)] { lock.withLock { heard } }
    func standing(in language: Locale) async -> SpeechStanding { lock.withLock { now } }
    func prepare(for language: Locale) async throws { lock.withLock { now = .ready } }
    func text(from samples: [Int16], in language: Locale) async throws -> String {
        lock.withLock { heard.append((samples.count, samples.first, language.identifier)) }
        return try await answer()
    }
}

private struct Failure: Error {}

/// Speech from a browser, with a made-up recognition in place of the Mac's.
final class VoiceTests: HomeTestCase {
    private let second = Data(repeating: 1, count: VoiceDesk.rate * 2)

    private func say(_ sound: Data, as person: Browser, language: String = "en-US", expect status: Int = 200) async throws -> [String: Any] {
        let response = try await person.client.execute(uri: "/api/voice/text?language=" + language, method: .post, headers: [
            .authorization: "Bearer " + (person.session ?? ""), .origin: "http://localhost", .contentType: "application/octet-stream"
        ], body: ByteBuffer(bytes: sound)) { $0 }
        XCTAssertEqual(Int(response.status.code), status, String(buffer: response.body))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])
    }

    func testSpeechBecomesTextAndGoesToNoProvider() async throws {
        try await withHome(children: true) { owner, server, fake, _ in
            let reader = Reader()
            await server.useSpeech(reader)
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            for person in [owner, robin] {
                let said = try await self.say(self.second, as: person)
                XCTAssertEqual(said["text"] as? String, "What is a seal?")
            }
            XCTAssertEqual(reader.calls.map(\.count), [VoiceDesk.rate, VoiceDesk.rate])
            XCTAssertEqual(reader.calls.first?.first, 0x0101)
            XCTAssertEqual(reader.calls.first?.language, "en-US")
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
            let chats = try await owner.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 0, "nothing is asked or saved until someone sends it")
        }
    }

    func testWhatIsRefused() async throws {
        try await withHome { owner, server, _, _ in
            let reader = Reader()
            await server.useSpeech(reader)
            let short = try await self.say(self.second.prefix(100), as: owner)
            XCTAssertEqual(short["text"] as? String, "")
            _ = try await self.say(self.second.dropLast(), as: owner, expect: 400)
            _ = try await self.say(Data(count: VoiceDesk.byteLimit + 2), as: owner, expect: 400)
            for language in ["", "x", "en_US", "..%2F..", String(repeating: "a", count: 36)] { _ = try await self.say(self.second, as: owner, language: language, expect: 400) }
            XCTAssertEqual(reader.calls.count, 0)
            // Each refusal gave the place back.
            _ = try await self.say(self.second, as: owner)
        }
    }

    func testAnAdminGetsSpeechReady() async throws {
        try await withHome { owner, server, _, _ in
            await server.useSpeech(Reader(.needsSetup))
            var view = try await owner.object(.get, "/api/voice?language=en-US")
            XCTAssertEqual(view["standing"] as? String, "needsSetup")
            _ = try await self.say(self.second, as: owner, expect: 409)
            try await owner.call(.post, "/api/admin/voice", ["language": "en-US"])
            for _ in 0..<100 where view["standing"] as? String != "ready" {
                try await Task.sleep(for: .milliseconds(20))
                view = try await owner.object(.get, "/api/voice?language=en-US")
            }
            XCTAssertEqual(view["standing"] as? String, "ready")
            _ = try await self.say(self.second, as: owner)

            await server.useSpeech(nil)
            view = try await owner.object(.get, "/api/voice?language=en-US")
            XCTAssertEqual(view["standing"] as? String, "unsupported")
        }
    }

    func testAFailureSaysNothingOfItsReason() async throws {
        try await withHome { owner, server, _, _ in
            await server.useSpeech(Reader { throw Failure() })
            let answer = try await self.say(self.second, as: owner, expect: 409)
            XCTAssertTrue((answer["error"] as? String)?.contains("couldn’t write this down") == true)
            await server.useSpeech(Reader())
            _ = try await self.say(self.second, as: owner)
        }
    }

    func testAFailedPreparationSaysWhichKind() async throws {
        struct Refusing: SpeechReader {
            func standing(in language: Locale) async -> SpeechStanding { .needsSetup }
            func prepare(for language: Locale) async throws { throw NSError(domain: "made up", code: 7, userInfo: [NSLocalizedDescriptionKey: "wombat"]) }
            func text(from samples: [Int16], in language: Locale) async throws -> String { "" }
        }
        let desk = VoiceDesk(Refusing()), english = Locale(identifier: "en-US")
        await desk.prepare(for: english)
        var found = await desk.standing(in: english)
        for _ in 0..<100 where found.now == .preparing {
            try await Task.sleep(for: .milliseconds(20))
            found = await desk.standing(in: english)
        }
        XCTAssertEqual(found.problem, "made up 7")
    }

    func testARecognitionThatHangsIsGivenUp() async throws {
        let desk = VoiceDesk(Reader { try await Task.sleep(for: .seconds(60)); return "" }, patience: .milliseconds(50))
        do {
            _ = try await desk.text(from: [1], in: Locale(identifier: "en-US"))
            XCTFail("It waited.")
        } catch let error as HomeError { XCTAssertEqual(error.status, 409) }
    }

    func testAPersonHasOnePlaceAndTheMacThree() async throws {
        let desk = VoiceDesk(nil), people = (0..<4).map { _ in UUID() }
        try await desk.enter(people[0])
        do { try await desk.enter(people[0]); XCTFail("twice") } catch {}
        for person in people[1...2] { try await desk.enter(person) }
        do { try await desk.enter(people[3]); XCTFail("four") } catch {}
        await desk.leave(people[0])
        try await desk.enter(people[3])
    }
}
