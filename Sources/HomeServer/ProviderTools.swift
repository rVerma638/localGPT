import ChatCore
import Foundation

struct ToolCall: Equatable, Sendable {
    let id: String
    let word: String
    /// As the model wrote it.
    let details: String
}

/// What a model said when it asked for tools. It goes back to the provider unchanged, with the answers.
struct ToolTurn: Sendable {
    var calls: [ToolCall] = []
    /// A list in the provider's own format.
    fileprivate(set) var said = Data("[]".utf8)
    var bytes: Int { said.count }
}

/// Collects the calls in one reply. Each provider sends them in pieces of its own.
struct ToolCollector {
    private let kind: Provider.Kind
    /// Anthropic's blocks, or the calls of the other kinds, by their place.
    private var parts: [Int: [String: Any]] = [:]
    private var written: [Int: String] = [:]
    private var items: [[String: Any]] = []
    private var text = "", thought = ""
    private var size = 0

    init(_ kind: Provider.Kind) { self.kind = kind }

    mutating func feed(_ event: String) throws {
        guard event != "[DONE]", let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any] else { return }
        size += event.utf8.count
        guard size <= 8 * 1024 * 1024, parts.count <= 200, items.count <= 200 else { throw ProviderFailure.format }
        switch kind {
        case .openAI: responses(object)
        case .anthropic: anthropic(object)
        case .compatible: completions(object)
        }
    }

    private mutating func responses(_ object: [String: Any]) {
        guard object["type"] as? String == "response.output_item.done", let item = object["item"] as? [String: Any] else { return }
        switch item["type"] as? String {
        case "function_call":
            // Without the provider's own ID. With it, the thinking before the call would have to come back too, and that
            // isn't kept at the provider.
            items.append(["type": "function_call", "call_id": item["call_id"] ?? "", "name": item["name"] ?? "", "arguments": item["arguments"] ?? "{}"])
        case "message":
            let words = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            if !words.isEmpty { items.append(["role": "assistant", "content": words]) }
        default: break
        }
    }

    private mutating func anthropic(_ object: [String: Any]) {
        guard let index = object["index"] as? Int else { return }
        switch object["type"] as? String {
        case "content_block_start": parts[index] = object["content_block"] as? [String: Any]
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any] else { return }
            var part = parts[index] ?? [:]
            func add(_ name: String) { part[name] = (part[name] as? String ?? "") + (delta[name] as? String ?? "") }
            switch delta["type"] as? String {
            case "text_delta": add("text")
            case "thinking_delta": add("thinking")
            case "signature_delta": add("signature")
            case "input_json_delta": written[index, default: ""] += delta["partial_json"] as? String ?? ""
            default: break
            }
            parts[index] = part
        default: break
        }
    }

    private mutating func completions(_ object: [String: Any]) {
        guard let delta = ((object["choices"] as? [[String: Any]])?.first)?["delta"] as? [String: Any] else { return }
        text += delta["content"] as? String ?? ""
        // Some models refuse the answers when this is missing.
        thought += delta["reasoning_content"] as? String ?? ""
        for piece in delta["tool_calls"] as? [[String: Any]] ?? [] {
            let last = parts.keys.max(), id = piece["id"] as? String ?? ""
            // Some servers leave out the place, or give every call the same one.
            var index = piece["index"] as? Int ?? (id.isEmpty ? last ?? 0 : (last ?? -1) + 1)
            if !id.isEmpty, let known = parts[index]?["id"] as? String, !known.isEmpty, known != id { index = (last ?? -1) + 1 }
            var part = parts[index] ?? [:]
            let function = piece["function"] as? [String: Any] ?? [:]
            // Anything else a provider adds, such as Gemini's signature, has to come back too.
            for (key, value) in piece where !["index", "id", "type", "function"].contains(key) { part[key] = value }
            if !id.isEmpty { part["id"] = id }
            if let name = function["name"] as? String, !name.isEmpty { part["name"] = name }
            written[index, default: ""] += function["arguments"] as? String ?? ""
            parts[index] = part
        }
    }

    func turn() -> ToolTurn {
        var turn = ToolTurn(), list: [[String: Any]] = []
        switch kind {
        case .openAI:
            list = items
            turn.calls = items.filter { $0["type"] != nil }.map { ToolCall(id: $0["call_id"] as? String ?? "", word: $0["name"] as? String ?? "", details: $0["arguments"] as? String ?? "") }
        case .anthropic:
            var blocks: [[String: Any]] = []
            for (index, block) in parts.sorted(by: { $0.key < $1.key }) {
                var block = block
                switch block["type"] as? String {
                // An empty one is refused.
                case "text" where (block["text"] as? String ?? "").isEmpty: continue
                case "tool_use":
                    let details = written[index] ?? ""
                    block["input"] = (try? JSONSerialization.jsonObject(with: Data(details.utf8)) as? [String: Any]) ?? [String: Any]()
                    turn.calls.append(ToolCall(id: block["id"] as? String ?? "", word: block["name"] as? String ?? "", details: details))
                default: break
                }
                blocks.append(block)
            }
            list = [["role": "assistant", "content": blocks]]
        case .compatible:
            var calls: [[String: Any]] = []
            for (index, part) in parts.sorted(by: { $0.key < $1.key }) {
                var call = part
                let id = part["id"] as? String ?? "call_\(index)", name = part["name"] as? String ?? "", details = written[index] ?? ""
                call["name"] = nil
                call["id"] = id
                call["type"] = "function"
                // A server that reads them would fail on what isn't JSON.
                call["function"] = ["name": name, "arguments": ToolDesk.details(details) == nil || details.isEmpty ? "{}" : details]
                calls.append(call)
                turn.calls.append(ToolCall(id: id, word: name, details: details))
            }
            var message: [String: Any] = ["role": "assistant", "tool_calls": calls, "content": text.isEmpty ? NSNull() : text as Any]
            if !thought.isEmpty { message["reasoning_content"] = thought }
            list = [message]
        }
        if !turn.calls.isEmpty { turn.said = (try? JSONSerialization.data(withJSONObject: list)) ?? turn.said }
        return turn
    }
}

extension ProviderClient {
    /// The largest request, with everything that tools answered.
    static let requestLimit = 2 * 1024 * 1024

    private func changed(_ request: URLRequest, _ change: (inout [String: Any]) throws -> Void) throws -> URLRequest {
        guard let data = request.httpBody, var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProviderFailure.format }
        try change(&payload)
        var request = request
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= Self.requestLimit else { throw ProviderFailure.tooLong }
        request.httpBody = body
        return request
    }

    func offering(_ offers: [ToolDesk.Offer], in request: URLRequest) throws -> URLRequest {
        try changed(request) { payload in
            payload["tools"] = offers.map { offer -> [String: Any] in
                let about = "From the service “\(offer.service.name)”: " + offer.tool.about, form = offer.tool.form
                switch provider.kind {
                case .openAI: return ["type": "function", "name": offer.word, "description": about, "parameters": form, "strict": false]
                case .anthropic: return ["name": offer.word, "description": about, "input_schema": form]
                case .compatible: return ["type": "function", "function": ["name": offer.word, "description": about, "parameters": form] as [String: Any]]
                }
            }
        }
    }

    /// The same request again, with what the model said and what the tools answered at the end. Without calls, only the
    /// length changes.
    func continuing(_ request: URLRequest, _ turn: ToolTurn, _ answers: [ToolAnswer], output: Int) throws -> URLRequest {
        try changed(request) { payload in
            if turn.calls.isEmpty {
                payload[provider.kind == .openAI ? "max_output_tokens" : "max_tokens"] = output
                return
            }
            let said = try JSONSerialization.jsonObject(with: turn.said) as? [[String: Any]] ?? [], pairs = zip(turn.calls, answers)
            func words(_ answer: ToolAnswer) -> String { (answer.failed ? "This didn’t work. " : "") + (answer.text.isEmpty ? "No words came back." : answer.text) }
            switch provider.kind {
            case .openAI:
                payload["input"] = (payload["input"] as? [Any] ?? []) + said + pairs.map { ["type": "function_call_output", "call_id": $0.id, "output": words($1)] }
                payload["max_output_tokens"] = output
            case .anthropic:
                let results = pairs.map { ["type": "tool_result", "tool_use_id": $0.id, "content": words($1), "is_error": $1.failed] as [String: Any] }
                payload["messages"] = (payload["messages"] as? [Any] ?? []) + said + [["role": "user", "content": results]]
                payload["max_tokens"] = output
            case .compatible:
                payload["messages"] = (payload["messages"] as? [Any] ?? []) + said + pairs.map { ["role": "tool", "tool_call_id": $0.id, "content": words($1)] }
                payload["max_tokens"] = output
            }
        }
    }
}
