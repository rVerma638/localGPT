import Foundation
import Hummingbird
import HummingbirdTesting
import NIOCore
import NIOPosix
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
        let stuck = Stuck(), desk = VoiceDesk(stuck, patience: .milliseconds(50)), english = Locale(identifier: "en-US"), person = UUID()
        try await desk.enter(person)
        do { try await desk.enter(person); XCTFail("twice") } catch {}
        try await desk.enter(UUID())
        await desk.leave(person)
        try await desk.enter(person)
        // These ignore that they should stop. Everyone gets an answer anyway, and no more than three pile up.
        for _ in 0..<3 {
            do { _ = try await desk.text(from: [1], in: english); XCTFail("It waited.") } catch let error as HomeError {
                XCTAssertTrue(error.localizedDescription.contains("too long"), error.localizedDescription)
            }
        }
        do { _ = try await desk.text(from: [1], in: english); XCTFail("four") } catch let error as HomeError {
            XCTAssertTrue(error.localizedDescription.contains("still writing down"), error.localizedDescription)
        }
        XCTAssertEqual(stuck.count, 3)
        // The next one runs as soon as one of them ends.
        stuck.end()
        for _ in 0..<100 {
            if let text = try? await desk.text(from: [1], in: english) { XCTAssertEqual(text, "late"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("No place came back.")
    }

    func testARevokedSessionGetsNoWords() async throws {
        try await withHome { owner, server, _, _ in
            let stuck = Stuck()
            await server.useSpeech(stuck)
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            async let answer = self.say(self.second, as: kim, expect: 401)
            try await self.wait { stuck.count == 1 }
            let same = Browser(owner.client)
            same.session = kim.session
            try await same.call(.delete, "/api/session", expect: 204)
            stuck.end()
            let said = try await answer
            XCTAssertNil(said["text"])
            XCTAssertFalse("\(said)".contains("late"))
        }
    }

    /// Real connections that break off while the sound arrives, and while it is written down.
    func testAPageThatIsGoneFreesItsPlace() async throws {
        let server = try HomeServer(folder: folder, key: key, port: 0)
        let ended = Counter()
        try await server.application().test(.live) { client in
            let owner = Browser(client), port = try XCTUnwrap(client.port), origin = "http://localhost:\(port)"
            try await owner.call(.post, "/api/setup", ["code": server.setupCode, "name": "Sam", "password": "correct horse battery"])
            let head = "POST /api/voice/text?language=en-US HTTP/1.1\r\nHost: localhost:\(port)\r\nOrigin: \(origin)\r\nContent-Type: application/octet-stream\r\nAuthorization: Bearer \(owner.session ?? "")\r\nContent-Length: \(self.second.count)\r\n\r\n"
            let started = Counter()
            await server.useSpeech(Reader {
                started.add()
                do { try await Task.sleep(for: .seconds(60)) } catch { ended.add(); throw error }
                return ""
            })
            for sound in [self.second.prefix(1000), self.second] {
                let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).connect(host: "localhost", port: port).get()
                try await channel.writeAndFlush(ByteBuffer(bytes: Data(head.utf8) + sound))
                if sound.count == self.second.count { try await self.wait { started.count == 1 } } else { try await Task.sleep(for: .milliseconds(200)) }
                try await channel.close()
            }
            try await self.wait { ended.count == 1 }
            XCTAssertEqual(started.count, 1, "half a recording isn't written down")
            await server.useSpeech(Reader())
            for _ in 0..<3 {
                var request = URLRequest(url: try XCTUnwrap(URL(string: origin + "/api/voice/text?language=en-US")))
                request.httpMethod = "POST"
                request.httpBody = self.second
                for (name, value) in ["Authorization": "Bearer " + (owner.session ?? ""), "Origin": origin, "Content-Type": "application/octet-stream"] { request.setValue(value, forHTTPHeaderField: name) }
                let (data, answer) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 200, String(decoding: data, as: UTF8.self))
            }
        }
    }

    func testASoundThatStopsArrivingIsGivenUp() async throws {
        let desk = VoiceDesk(nil, patience: .milliseconds(50)), (stream, source) = AsyncStream<ByteBuffer>.makeStream()
        source.yield(ByteBuffer(string: "ab"))
        let request = Request(head: .init(method: .post, scheme: "http", authority: "localhost", path: "/"), body: .init(asyncSequence: stream))
        do { _ = try await desk.sound(of: request); XCTFail("It waited.") } catch let error as HomeError {
            XCTAssertTrue(error.localizedDescription.contains("took too long to arrive"), error.localizedDescription)
        }
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), "It took too long.")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var count: Int { lock.withLock { number } }
    func add() { lock.withLock { number += 1 } }
}

/// A recognition that doesn't stop when it is told to, until `end`.
private final class Stuck: SpeechReader, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<String, Never>] = []
    private var isOver = false
    private var calls = 0
    var count: Int { lock.withLock { calls } }

    func standing(in language: Locale) async -> SpeechStanding { .ready }
    func prepare(for language: Locale) async throws {}
    func text(from samples: [Int16], in language: Locale) async throws -> String {
        await withCheckedContinuation { continuation in
            let over = lock.withLock {
                calls += 1
                if !isOver { waiting.append(continuation) }
                return isOver
            }
            if over { continuation.resume(returning: "late") }
        }
    }
    func end() {
        for continuation in lock.withLock({ isOver = true; defer { waiting = [] }; return waiting }) { continuation.resume(returning: "late") }
    }
}
