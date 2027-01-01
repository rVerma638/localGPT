import Foundation
import HomeServer

/// Hears the same words in every recording that has any sound in it, so a test can tell whether the sound arrived.
actor MadeUpSpeech: SpeechReader {
    private let words: String
    private var isReady: Bool

    init(_ words: String) {
        isReady = !words.hasPrefix("setup:")
        self.words = isReady ? words : String(words.dropFirst(6))
    }

    func standing(in language: Locale) -> SpeechStanding { isReady ? .ready : .needsSetup }

    func prepare(for language: Locale) async throws {
        try await Task.sleep(for: .milliseconds(300))
        isReady = true
    }

    func text(from samples: [Int16], in language: Locale) -> String {
        samples.contains { abs(Int($0)) > 1000 } ? words : ""
    }
}
