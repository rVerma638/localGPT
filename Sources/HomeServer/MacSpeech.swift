#if canImport(Speech)
import AVFoundation
import Speech

/// Apple's speech recognition, only in the forms that work on the Mac itself. Where these don't know a language, Home says so
/// and never sends the sound to Apple instead.
///
/// macOS 26 has a newer recognition for longer speech. Macs and languages without it use the one behind Dictation: through the
/// same analyzer from macOS 26, which asks no permission, and through `SFSpeechRecognizer` before that.
struct MacSpeech: SpeechReader {
    // Not private, so that the kind of error has a readable name.
    struct Unavailable: Error {}

    func standing(in language: Locale) async -> SpeechStanding {
        #if compiler(>=6.2)
        if #available(macOS 26, *), let transcriber = await Self.transcriber(for: language) {
            switch await AssetInventory.status(forModules: [transcriber.module]) {
            case .installed: return .ready
            case .downloading: return .preparing
            case .supported: return .needsSetup
            default: break
            }
        }
        #endif
        guard Self.recognizer(for: language) != nil else { return .unsupported }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .ready
        case .notDetermined: return .needsSetup
        default: return .refused
        }
    }

    func prepare(for language: Locale) async throws {
        #if compiler(>=6.2)
        if #available(macOS 26, *), let transcriber = await Self.transcriber(for: language) {
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber.module])?.downloadAndInstall()
            return
        }
        #endif
        // macOS ends a program that asks without this explanation. Only the built app has it.
        guard Self.recognizer(for: language) != nil, Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else { throw Unavailable() }
        await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { _ in done.resume() } }
    }

    func text(from samples: [Int16], in language: Locale) async throws -> String {
        let sound = try Self.buffer(samples)
        #if compiler(>=6.2)
        if #available(macOS 26, *), let transcriber = await Self.transcriber(for: language),
           await AssetInventory.status(forModules: [transcriber.module]) == .installed {
            return try await Self.read(sound, with: transcriber)
        }
        #endif
        guard let recognizer = Self.recognizer(for: language) else { throw Unavailable() }
        return try await Dictation(recognizer).text(of: sound)
    }

    // MARK: macOS 26

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private enum Transcriber {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): return transcriber
            case .dictation(let transcriber): return transcriber
            }
        }

        /// Everything it writes down, until its analyzer finishes.
        func words() async throws -> String {
            switch self {
            case .speech(let transcriber): return try await transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
            case .dictation(let transcriber): return try await transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
            }
        }
    }

    /// The newest one that this Mac has for the language, downloaded or not. Nil when it has neither.
    @available(macOS 26, *)
    private static func transcriber(for language: Locale) async -> Transcriber? {
        if SpeechTranscriber.isAvailable, let known = await SpeechTranscriber.supportedLocale(equivalentTo: language) {
            let transcriber = SpeechTranscriber(locale: known, preset: .transcription)
            if await AssetInventory.status(forModules: [transcriber]) != .unsupported { return .speech(transcriber) }
        }
        if let known = await DictationTranscriber.supportedLocale(equivalentTo: language) {
            let transcriber = DictationTranscriber(locale: known, preset: .longDictation)
            if await AssetInventory.status(forModules: [transcriber]) != .unsupported { return .dictation(transcriber) }
        }
        return nil
    }

    @available(macOS 26, *)
    private static func read(_ sound: AVAudioPCMBuffer, with transcriber: Transcriber) async throws -> String {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber.module]) else { throw Unavailable() }
        let input = AnalyzerInput(buffer: try convert(sound, to: format))
        let analyzer = SpeechAnalyzer(modules: [transcriber.module])
        return try await withTaskCancellationHandler {
            async let words = transcriber.words()
            do {
                let (sequence, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
                feed.yield(input)
                feed.finish()
                if let end = try await analyzer.analyzeSequence(sequence) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                // Also ends the results, which are waited for before this returns.
                await analyzer.cancelAndFinishNow()
                throw error
            }
            return try await words
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func convert(_ sound: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if sound.format == format { return sound }
        let room = AVAudioFrameCount(Double(sound.frameLength) * format.sampleRate / sound.format.sampleRate) + 4096
        guard let converter = AVAudioConverter(from: sound.format, to: format),
              let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { throw Unavailable() }
        var given = false, problem: NSError?
        let ending = converter.convert(to: result, error: &problem) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : sound
        }
        guard ending != .error, problem == nil else { throw Unavailable() }
        return result
    }
    #endif

    // MARK: Before macOS 26

    /// Nil unless it can work without a connection.
    private static func recognizer(for language: Locale) -> SFSpeechRecognizer? {
        guard let recognizer = SFSpeechRecognizer(locale: language), recognizer.supportsOnDeviceRecognition else { return nil }
        return recognizer
    }

    private static func buffer(_ samples: [Int16]) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(VoiceDesk.rate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw Unavailable() }
        for (index, sample) in samples.enumerated() { channel[index] = Float(sample) / 32768 }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    /// One recognition. It answers once, also when it is cancelled.
    private final class Dictation: @unchecked Sendable {
        private let recognizer: SFSpeechRecognizer
        private let lock = NSLock()
        private var task: SFSpeechRecognitionTask?
        private var answer: CheckedContinuation<String, any Error>?
        private var isCancelled = false

        init(_ recognizer: SFSpeechRecognizer) {
            self.recognizer = recognizer
            // Its own queue, because a background service may not have a main one that runs.
            recognizer.queue = OperationQueue()
        }

        func text(of sound: AVAudioPCMBuffer) async throws -> String {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            request.append(sound)
            request.endAudio()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { answer = continuation }
                    let task = recognizer.recognitionTask(with: request) { result, error in
                        if let error {
                            // Silence is an answer, not a failure.
                            if (error as NSError).domain == "kAFAssistantErrorDomain", (error as NSError).code == 1110 { self.finish(.success("")) } else { self.finish(.failure(error)) }
                        } else if let result, result.isFinal {
                            self.finish(.success(result.bestTranscription.formattedString))
                        }
                    }
                    let late = lock.withLock { self.task = task; return isCancelled }
                    if late { cancel() }
                }
            } onCancel: { self.cancel() }
        }

        private func cancel() {
            lock.withLock { isCancelled = true; return task }?.cancel()
            finish(.failure(CancellationError()))
        }

        private func finish(_ result: Result<String, any Error>) {
            lock.withLock { defer { answer = nil }; return answer }?.resume(with: result)
        }
    }
}
#endif
