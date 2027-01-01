import ChatCore
import Foundation

struct TokenUsage: Codable, Equatable, Sendable {
    var input = 0
    var output = 0

    /// Nil when the provider gave no counts.
    var reported: TokenUsage? { self == TokenUsage() ? nil : self }
}

enum ReplyPiece: Equatable, Sendable {
    case text(String)
    case usage(TokenUsage)
    /// The provider said the reply is complete. A note explains a reply that was cut short.
    case end(note: String)
}

/// Why a provider request failed, without echoing anything the provider sent.
enum ProviderFailure: LocalizedError, Equatable {
    case key, billing, model, rejected, tooLong, refused, unavailable, connection, interrupted, format
    /// The key may not use this model. Some providers also answer this way for an account that may use none.
    case denied
    /// The provider named a part of the request that this model doesn't take, so no chat can work.
    case unsupported
    /// Too many messages at once. Some providers say how many seconds to wait.
    case limit(wait: Int?)

    init(status: Int) {
        switch status {
        case 401: self = .key
        case 403: self = .denied
        // 410 is how a provider answers for a model it has retired.
        case 404, 410: self = .model
        case 413: self = .tooLong
        case 402: self = .billing
        case 429: self = .limit(wait: nil)
        // NVIDIA accepted the request but won't stream the reply, so it may still run and be charged for.
        case 202: self = .interrupted
        case 400..<500: self = .rejected
        default: self = .unavailable
        }
    }

    /// Several causes share a status, so the provider's own error codes decide first. Its words are never kept.
    init(status: Int, body: Data, wait: Int? = nil) {
        let object = try? JSONSerialization.jsonObject(with: body)
        // Gemini sometimes wraps the error in a list.
        let error = ((object as? [Any])?.first ?? object) as? [String: Any]
        self = Self.named(in: error?["error"]) ?? ProviderFailure(status: status)
        if case .limit = self { self = .limit(wait: wait) }
    }

    /// Reads the fixed codes in an error object. Nil when none of them is known.
    static func named(in error: Any?) -> ProviderFailure? {
        guard let error = error as? [String: Any] else { return nil }
        // Gemini lists its reasons. Anthropic has one code, which is more exact than the type beside it.
        let reasons = (error["details"] as? [[String: Any]])?.map { $0["reason"] } ?? []
        let detail = (error["details"] as? [String: Any])?["error_code"]
        let names = ([detail, error["code"], error["type"], error["status"]] + reasons).compactMap { ($0 as? String)?.lowercased() }
        for name in names {
            switch name {
            case "invalid_api_key", "api_key_invalid", "authentication_error": return .key
            case "insufficient_quota", "billing_error", "credit_balance_exhausted", "organization_spend_limit_exceeded",
                 "project_spend_limit_exceeded", "api_key_spend_limit_exceeded", "organization_usage_limit_exceeded",
                 "enforced_spend_limit_reached": return .billing
            case "context_length_exceeded", "request_too_large": return .tooLong
            case "model_not_found": return .model
            case "permission_error": return .denied
            // Not "unsupported_value": OpenAI also sends it when the account must be verified first.
            case "unsupported_parameter": return .unsupported
            case "rate_limit_exceeded", "rate_limit_error", "slow_down": return .limit(wait: nil)
            case "overloaded_error", "server_is_overloaded": return .unavailable
            default: continue
            }
        }
        return nil
    }

    private static func delay(_ seconds: Int) -> String {
        seconds < 90 ? "\(seconds) seconds" : seconds < 5400 ? "\((seconds + 59) / 60) minutes" : "\((seconds + 3599) / 3600) hours"
    }

    var errorDescription: String? {
        switch self {
        case .key: return "The provider didn’t accept the key. An admin can check it in Providers and models."
        case .denied: return "The provider doesn’t let this home’s key use this model. Try another model. If none work, an admin can check the key’s permissions on the provider’s website."
        case .unsupported: return "This model doesn’t accept messages the way Home sends them. Start a new chat with another model."
        case .billing: return "The provider account is out of credit or has reached its spending limit. An admin can check billing on the provider’s website."
        case .limit(let wait): return "The provider is getting too many messages from this home. Try again in " + (wait.map(Self.delay) ?? "a minute") + ". Nothing was retried."
        case .model: return "The provider couldn’t find this model. A model can be listed without being available to your account. Start a new chat with another model."
        case .rejected: return "The provider rejected the request. The chat may be too long for this model, the model may not work here, or the account may have reached a spending limit. Try a new chat or another model."
        case .tooLong: return "This chat is too long for the model. Start a new chat."
        case .refused: return "The model declined to answer. Try rephrasing, or start a new chat."
        case .unavailable: return "The provider is having problems. Try again later. Nothing was retried."
        case .connection: return "Couldn’t reach the provider. Check the internet connection and the provider’s address."
        case .interrupted: return "The reply stopped before it was complete. The provider may still charge for it. Nothing was retried, so you can send your question again."
        case .format: return "The provider sent something this app doesn’t understand. Check the provider’s type and address."
        }
    }
}

/// Splits a byte stream into server-sent event payloads. Chunks can end anywhere, even inside a character.
struct EventParser {
    /// Limits for one event, counting every line of it.
    static let byteLimit = 4 * 1024 * 1024
    static let lineLimit = 10_000
    private var line: [UInt8] = []
    private var data: [String] = []
    private var bytesSeen = 0
    private var linesSeen = 0

    mutating func feed(_ bytes: Data) throws -> [String] {
        var events: [String] = []
        for byte in bytes {
            bytesSeen += 1
            guard bytesSeen <= Self.byteLimit else { throw ProviderFailure.format }
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            linesSeen += 1
            guard linesSeen <= Self.lineLimit else { throw ProviderFailure.format }
            if line.last == 0x0D { line.removeLast() }
            if line.isEmpty {
                if !data.isEmpty { events.append(data.joined(separator: "\n")) }
                data = []
                (bytesSeen, linesSeen) = (0, 0)
            } else if line.starts(with: Array("data:".utf8)) {
                let value = line.dropFirst(5)
                data.append(String(decoding: value.first == 0x20 ? value.dropFirst() : value, as: UTF8.self))
            }
            line = []
        }
        return events
    }
}

/// Each provider's own wire format. The key goes into a header and nowhere else.
struct ProviderClient: Sendable {
    let provider: Provider

    private func request(_ path: String, query: String? = nil) -> URLRequest {
        let address = provider.address.absoluteString + path + (query.map { "?" + $0 } ?? "")
        var request = URLRequest(url: URL(string: address)!)
        switch provider.kind {
        case .anthropic:
            request.setValue(provider.key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openAI, .compatible:
            if !provider.key.isEmpty {
                request.setValue("Bearer \(provider.key)", forHTTPHeaderField: "Authorization")
            }
        }
        return request
    }

    func modelsRequest() -> URLRequest {
        request("/models", query: provider.kind == .anthropic ? "limit=1000" : nil)
    }

    /// Far above any real reply, and small enough that no sum of these can overflow.
    private static func count(_ value: Any?) -> Int { min(max(value as? Int ?? 0, 0), 100_000_000) }

    static func models(_ body: Data) throws -> [ProviderModel] {
        struct List: Decodable {
            struct Entry: Decodable {
                let id: String
                let display_name: String?
                let max_tokens: Int?
            }
            let data: [Entry]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: body) else { throw ProviderFailure.format }
        var seen = Set<String>()
        return list.data.prefix(2000).filter { ProviderRules.validModel($0.id) && seen.insert($0.id).inserted }.map {
            ProviderModel(id: $0.id, label: $0.display_name.map { String($0.prefix(120)) } ?? $0.id, maxOutput: $0.max_tokens)
        }
    }

    /// The longest reply to ask for, in tokens. Thinking counts toward it, so it is generous.
    func outputLimit(of model: ProviderModel) -> Int {
        switch provider.kind {
        case .openAI: return 16_384
        // It never exceeds what the model allows.
        case .anthropic: return min(model.maxOutput ?? 16_000, 32_000)
        case .compatible: return 8192
        }
    }

    /// What the model is told about where it runs. An address elsewhere can also be a computer of the household.
    func setting(of model: ProviderModel) -> String {
        ChatInstructions.setting(model: model.id, provider: provider.name, onThisMac: ProviderRules.isThisMac(provider.address))
    }

    /// What went wrong, for someone at home. A model on this Mac has other causes than a service on the internet.
    func words(for failure: ProviderFailure) -> String {
        guard ProviderRules.isThisMac(provider.address) else { return failure.localizedDescription }
        switch failure {
        case .connection: return "“\(provider.name)” isn’t answering on this Mac. Open the app that runs the model there and check that its server is on."
        case .unavailable: return "“\(provider.name)” on this Mac isn’t ready. It may still be loading the model. Try again in a minute. Nothing was retried."
        case .model: return "“\(provider.name)” on this Mac doesn’t have this model. Download or load it there, or start a new chat with another model."
        case .rejected: return "“\(provider.name)” on this Mac turned down the request. The chat may be too long for this model, or no model is loaded there."
        case .interrupted: return "The model on this Mac stopped before the reply was complete. The Mac may be short of memory. Nothing was retried, so you can send your question again."
        default: return failure.localizedDescription
        }
    }

    /// `output` is the longest reply the provider may write, in tokens.
    func replyRequest(model: ProviderModel, messages: [Message], instructions: String, output: Int) throws -> URLRequest {
        let turns = messages.map { ["role": $0.role, "content": $0.text] }
        let path: String
        let payload: [String: Any]
        switch provider.kind {
        case .openAI:
            path = "/responses"
            payload = ["model": model.id, "stream": true, "store": false, "max_output_tokens": output,
                       "instructions": instructions, "input": turns]
        case .anthropic:
            path = "/messages"
            payload = ["model": model.id, "stream": true, "max_tokens": output,
                       "system": instructions, "messages": turns]
        case .compatible:
            path = "/chat/completions"
            payload = ["model": model.id, "stream": true, "max_tokens": output,
                       "stream_options": ["include_usage": true],
                       "messages": [["role": "system", "content": instructions]] + turns]
        }
        var request = request(path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= 2 * 1024 * 1024 else { throw ProviderFailure.tooLong }
        request.httpBody = body
        return request
    }

    /// OpenAI-compatible providers send token counts after the reply ends, then `[DONE]`.
    func isLast(_ event: String, ended: Bool) -> Bool { event == "[DONE]" || (ended && provider.kind != .compatible) }

    /// Reads one reply to its end and returns the closing note.
    func read(_ body: AsyncThrowingStream<Data, Error>, _ receive: @Sendable (ReplyPiece) async throws -> Void) async throws -> String {
        var parser = EventParser()
        var ending: String?
        var hasBytes = false, hasEvents = false
        do {
            reading: for try await chunk in body {
                hasBytes = hasBytes || !chunk.isEmpty
                for event in try parser.feed(chunk) {
                    hasEvents = true
                    for piece in try pieces(event) {
                        if case .end(let note) = piece { ending = note } else { try await receive(piece) }
                    }
                    if isLast(event, ended: ending != nil) { break reading }
                }
            }
        } catch ProviderFailure.interrupted where ending != nil {
            // The reply was already complete when the connection dropped.
        }
        try Task.checkCancellation()
        guard let ending else {
            // It ended by itself without one event, so it wasn't a reply that broke off but something else entirely.
            throw hasBytes && !hasEvents ? ProviderFailure.format : .interrupted
        }
        return ending
    }

    /// Whether the reply ended because it reached its length limit.
    static func ranOut(_ ending: String) -> Bool { ending == cutShort }

    /// Why a finished reply has no text. A thinking model can use up its length before it writes anything.
    static func emptyNote(_ ending: String) -> String {
        ranOut(ending) ? "The model reached its length limit before it wrote an answer. Try a shorter question or another model."
            : "The model sent an empty reply. Try again, or start a new chat with another model."
    }

    private static let cutShort = "The reply reached the length limit and was cut short."

    func pieces(_ event: String) throws -> [ReplyPiece] {
        if event == "[DONE]" { return [] }
        guard let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any] else {
            throw ProviderFailure.format
        }
        switch provider.kind {
        case .openAI: return try Self.responses(object)
        case .anthropic: return try Self.anthropic(object)
        case .compatible: return try Self.completions(object)
        }
    }

    private static func usage(_ object: Any?, _ input: String, _ output: String) -> [ReplyPiece] {
        guard let usage = object as? [String: Any] else { return [] }
        return [.usage(TokenUsage(input: Self.count(usage[input]), output: Self.count(usage[output])))]
    }

    private static func responses(_ object: [String: Any]) throws -> [ReplyPiece] {
        let response = object["response"] as? [String: Any]
        let used = usage(response?["usage"], "input_tokens", "output_tokens")
        switch object["type"] as? String {
        case "response.output_text.delta", "response.refusal.delta":
            return (object["delta"] as? String).map { [.text($0)] } ?? []
        case "response.completed": return used + [.end(note: "")]
        case "response.incomplete":
            let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
            if reason == "content_filter" { throw ProviderFailure.refused }
            return used + [.end(note: cutShort)]
        case "response.failed": throw ProviderFailure.named(in: response?["error"]) ?? .unavailable
        case "error": throw ProviderFailure.named(in: object["error"] ?? object) ?? .unavailable
        default: return []
        }
    }

    private static func anthropic(_ object: [String: Any]) throws -> [ReplyPiece] {
        let delta = object["delta"] as? [String: Any]
        switch object["type"] as? String {
        case "message_start":
            return usage((object["message"] as? [String: Any])?["usage"], "input_tokens", "output_tokens")
        case "content_block_delta" where delta?["type"] as? String == "text_delta":
            return (delta?["text"] as? String).map { [.text($0)] } ?? []
        case "message_delta":
            // Later counts are running totals. Input is only repeated by some models.
            let used = usage(object["usage"], "input_tokens", "output_tokens")
            switch delta?["stop_reason"] as? String {
            case "refusal": throw ProviderFailure.refused
            case "max_tokens", "model_context_window_exceeded": return used + [.end(note: cutShort)]
            case "end_turn", "stop_sequence": return used + [.end(note: "")]
            default: return used
            }
        case "error": throw ProviderFailure.named(in: object["error"]) ?? .unavailable
        default: return []
        }
    }

    private static func completions(_ object: [String: Any]) throws -> [ReplyPiece] {
        if let error = object["error"] as? [String: Any] {
            // Some servers put the status they would have sent in the code.
            let status = (error["code"] as? Int).flatMap { (400..<600).contains($0) ? ProviderFailure(status: $0) : nil }
            throw ProviderFailure.named(in: error) ?? status ?? .unavailable
        }
        var pieces = usage(object["usage"], "prompt_tokens", "completion_tokens")
        guard let choice = (object["choices"] as? [[String: Any]])?.first else { return pieces }
        if let text = (choice["delta"] as? [String: Any])?["content"] as? String, !text.isEmpty {
            pieces.append(.text(text))
        }
        switch choice["finish_reason"] as? String {
        case nil: break
        case "content_filter": throw ProviderFailure.refused
        case "length": pieces.append(.end(note: cutShort))
        default: pieces.append(.end(note: ""))
        }
        return pieces
    }
}

/// Checks on what an admin types in, before it is saved or used in a request.
enum ProviderRules {
    /// Providers list every model they host without saying what each is for. This catches the kinds whose names
    /// give them away. Any other model counts as unproven until it has answered.
    static func canChat(_ id: String) -> Bool {
        let id = id.lowercased()
        let words = id.split { !$0.isLetter && !$0.isNumber }
        let others: Set<Substring> = ["bge", "nvclip", "whisper", "tts", "transcribe", "realtime", "moderation",
                                      "dall", "imagen", "sora", "veo"]
        return !id.contains("gpt-image")
            && !words.contains { others.contains($0) || $0.hasPrefix("embed") || $0.hasPrefix("rerank") }
    }

    static func validModel(_ id: String) -> Bool {
        (1...200).contains(id.utf8.count) && id.utf8.allSatisfy { (33...126).contains($0) }
            && !looksLikeKey(id)
    }

    /// Names and model IDs are shown to others and kept in the activity log, so a key pasted into the wrong box is refused.
    static func looksLikeKey(_ text: String) -> Bool {
        ["sk-", "nvapi-", "AIza", "AQ."].contains { text.hasPrefix($0) }
    }

    static func key(_ text: String, address: URL) throws -> String {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty && needsNoKey(address) { return key }
        guard (8...4096).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw HomeError.invalid("Paste the whole API key, with no spaces.")
        }
        return key
    }

    static func name(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(name.count), !name.contains(where: \.isNewline) else {
            throw HomeError.invalid("Enter a name of up to 60 characters.")
        }
        guard !looksLikeKey(name) else { throw HomeError.invalid("That looks like an API key. Paste it in the API key box instead.") }
        return name
    }

    static func isThisMac(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")
    }

    /// A model on this Mac, or on another computer of the household's private network. Only that network reaches it there,
    /// and the usual servers have no key.
    static func needsNoKey(_ url: URL) -> Bool { isThisMac(url) || url.scheme == "https" && url.host?.lowercased().hasSuffix(".ts.net") == true }

    /// An address that only exists inside a home. Nothing is allowed for it, it only gets a better explanation.
    private static func isHomeNetwork(_ host: String) -> Bool {
        let host = host.lowercased(), parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        if host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1]) || parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// Keys and questions only travel over HTTPS. Plain HTTP is allowed for a model running on this Mac.
    static func address(_ text: String?, kind: Provider.Kind) throws -> URL {
        let standard = ["openai": "https://api.openai.com/v1", "anthropic": "https://api.anthropic.com/v1"]
        var text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty { text = standard[kind.rawValue] ?? "" }
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string: text), let url = parts.url, parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme == "https" || (parts.scheme == "http" && isThisMac(url)) else {
            if let parts = URLComponents(string: text), parts.scheme == "http", isHomeNetwork(parts.host ?? "") {
                throw HomeError.invalid("Questions to this computer would cross your network unencrypted, so Home doesn’t use this address. Run the model on this Mac, or give that computer an https address in your private network.")
            }
            throw HomeError.invalid("Enter the provider’s web address, starting with https://.")
        }
        return url
    }
}
