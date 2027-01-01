import Foundation
import Hummingbird

/// Turns speech into text on the home Mac. The sound is only held in memory, and goes to nobody else.
package protocol SpeechReader: Sendable {
    func standing(in language: Locale) async -> SpeechStanding
    /// Downloads what is missing or asks for permission. It can take minutes.
    func prepare(for language: Locale) async throws
    /// `samples` is one channel of 16-bit numbers, 16,000 a second.
    func text(from samples: [Int16], in language: Locale) async throws -> String
}

package enum SpeechStanding: String, Encodable, Sendable {
    /// `refused` means that someone at the Mac said no when macOS asked.
    case ready, needsSetup, preparing, refused, unsupported
}

/// Speech arriving from the household's browsers. Each person has one recording here at a time, and the Mac writes down three at once.
actor VoiceDesk {
    static let rate = 16_000
    static let longest = 120
    /// A little more than the page records, for a browser that stops late.
    static let byteLimit = (longest + 5) * rate * 2
    private static let places = 3

    private var reader: (any SpeechReader)?
    private let patience: Duration
    private var people: Set<UUID> = []
    /// Recordings that are being written down, also those that nobody waits for any more. A recognition that doesn't stop
    /// when it is told to keeps its place, so they can't pile up.
    private var working = 0
    private var preparing: Set<String> = []
    /// Languages whose preparation failed, and the kind of error: a domain and a number, never a text. It is forgotten at the next try.
    private var failed: [String: String] = [:]

    init(_ reader: (any SpeechReader)?, patience: Duration = .seconds(60)) { (self.reader, self.patience) = (reader, patience) }

    func use(_ reader: (any SpeechReader)?) { self.reader = reader }

    func standing(in language: Locale) async -> (now: SpeechStanding, problem: String?) {
        guard let reader else { return (.unsupported, nil) }
        if preparing.contains(language.identifier) { return (.preparing, nil) }
        return (await reader.standing(in: language), failed[language.identifier])
    }

    /// Goes on after the request that asked for it.
    func prepare(for language: Locale) {
        guard let reader, preparing.insert(language.identifier).inserted else { return }
        failed[language.identifier] = nil
        Task {
            var problem: String?
            do { try await reader.prepare(for: language) } catch { problem = "\((error as NSError).domain) \((error as NSError).code)" }
            preparing.remove(language.identifier)
            failed[language.identifier] = problem
        }
    }

    func enter(_ person: UUID) throws {
        guard people.insert(person).inserted else { throw Self.busy }
    }

    func leave(_ person: UUID) { people.remove(person) }

    private static var busy: HomeError { .busy("Home is still writing down what was said before. Try again in a moment.") }

    /// The sound of a request. Someone whose connection stalls gets their place back.
    nonisolated func sound(of request: Request) async throws -> ByteBuffer {
        try await withThrowingTaskGroup(of: ByteBuffer.self) { group in
            group.addTask {
                var request = request
                do { return try await request.collectBody(upTo: Self.byteLimit) } catch {
                    throw HomeError.invalid("This is too long. Say it in parts of up to \(Self.longest / 60) minutes.")
                }
            }
            group.addTask { [patience] in
                try await Task.sleep(for: patience)
                throw HomeError.busy("The recording took too long to arrive. Try again.")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// Ends with the words, when the time is up, or when whoever asked is gone, even if the recognition itself goes on.
    func text(from samples: [Int16], in language: Locale) async throws -> String {
        guard let reader else { throw Self.notReady }
        guard working < Self.places else { throw Self.busy }
        working += 1
        let answer = Answer()
        let work = Task {
            let result: Result<String, any Error>
            do {
                guard await reader.standing(in: language) == .ready else { throw Self.notReady }
                try Task.checkCancellation()
                result = .success(try await reader.text(from: samples, in: language))
            } catch { result = .failure(error) }
            working -= 1
            answer.give(result)
        }
        let limit = Task { [patience] in
            try await Task.sleep(for: patience)
            answer.give(.failure(HomeError.busy("The home Mac took too long to write this down. Try again, or say it in shorter parts.")))
        }
        defer {
            work.cancel()
            limit.cancel()
        }
        do {
            let text = try await withTaskCancellationHandler { try await answer.value() } onCancel: { answer.give(.failure(CancellationError())) }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as HomeError {
            throw error
        } catch {
            // Apple's reasons are for programmers, and could one day quote what was said.
            throw HomeError.busy("The home Mac couldn’t write this down. Try again. If it happens again, check on the Mac that Dictation is on in System Settings, Keyboard.")
        }
    }

    private static var notReady: HomeError { .busy("Speech isn’t ready on the home Mac. Press Dictate to see why.") }

    /// The first of several possible endings. The others are ignored.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<String, any Error>?
        private var waiting: CheckedContinuation<String, any Error>?

        func give(_ ending: Result<String, any Error>) {
            let waiting = lock.withLock { () -> CheckedContinuation<String, any Error>? in
                guard result == nil else { return nil }
                result = ending
                defer { self.waiting = nil }
                return self.waiting
            }
            waiting?.resume(with: ending)
        }

        /// Waited for once.
        func value() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                let result = lock.withLock {
                    if self.result == nil { waiting = continuation }
                    return self.result
                }
                if let result { continuation.resume(with: result) }
            }
        }
    }
}

extension HomeServer {
    /// For the test server and tests, which must not depend on what the Mac can do.
    package func useSpeech(_ reader: (any SpeechReader)?) async { await voice.use(reader) }

    static var macSpeech: (any SpeechReader)? {
        #if canImport(Speech)
        MacSpeech()
        #else
        nil
        #endif
    }

    static func language(_ name: String?) throws -> Locale {
        guard let name, (2...35).contains(name.utf8.count),
              name.unicodeScalars.allSatisfy({ $0 == "-" || ("0"..."9").contains($0) || ("a"..."z").contains($0) || ("A"..."Z").contains($0) }) else {
            throw HomeError.invalid("Home doesn’t know this language.")
        }
        return Locale(identifier: name)
    }

    private struct VoiceView: Encodable {
        let standing: SpeechStanding
        /// The kind of error, when the last try to get it ready didn't work.
        let problem: String?
        let seconds = VoiceDesk.longest
    }

    /// Children have it too: it only fills the message box, and what they send goes through their rules as if typed.
    func addVoice(to router: Router<BasicRequestContext>) {
        router.get("/api/voice") { request, _ in
            _ = try self.account(request)
            let found = await self.voice.standing(in: try Self.language(request.uri.queryParameters.get("language")))
            return try Self.json(VoiceView(standing: found.now, problem: found.problem))
        }

        struct Preparation: Decodable { let language: String }
        router.post("/api/admin/voice") { request, _ in
            let language = try Self.language(try await self.adminForm(Preparation.self, request).language)
            await self.voice.prepare(for: language)
            let found = await self.voice.standing(in: language)
            return try Self.json(VoiceView(standing: found.now, problem: found.problem))
        }

        struct Said: Encodable { let text: String }
        // The body is the sound itself. It is never written to disk, and neither the sound nor the words are logged.
        router.post("/api/voice/text") { request, _ in
            let person = try self.account(request)
            try await self.voice.enter(person.id)
            do {
                let buffer = try await self.voice.sound(of: request)
                // Access can change while the sound arrives.
                _ = try self.account(request)
                let language = try Self.language(request.uri.queryParameters.get("language"))
                let bytes = Array(buffer.readableBytesView)
                guard bytes.count.isMultiple(of: 2) else { throw HomeError.invalid("The recording was cut off. Try again.") }
                let samples = stride(from: 0, to: bytes.count, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
                // Less than a quarter of a second is a slip of the finger.
                let text = samples.count < VoiceDesk.rate / 4 ? "" : try await request.body.withCancellationOnInboundClose {
                    // Nobody waits for the words of a page that is gone, and its person may already be speaking again.
                    try await self.voice.text(from: samples, in: language)
                }
                _ = try self.account(request)
                await self.voice.leave(person.id)
                return try Self.json(Said(text: text))
            } catch {
                await self.voice.leave(person.id)
                throw error
            }
        }
    }
}
