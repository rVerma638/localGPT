import Foundation

public enum Nemotron {
    public static let model = "nvidia/nemotron-3.5-lightning-30b-a3b"

    enum Failure: LocalizedError {
        case key, invalidInput, limit, incomplete, uncertain

        var errorDescription: String? {
            switch self {
            case .key: return "Check your NVIDIA API key and model access in Settings."
            case .invalidInput: return "Check the Nemotron model and try a shorter conversation."
            case .limit: return "NVIDIA rate or quota limit reached. Check your account before retrying."
            case .incomplete: return "NVIDIA stopped before finishing. A charge may apply."
            case .uncertain: return "Could not confirm a complete NVIDIA reply. A charge may apply. Nothing was retried."
            }
        }
    }

    static func request(messages: [Message], model: String, key: String, instructions: String? = nil) throws -> URLRequest {
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.hasPrefix("nvapi-"), secret.count > 6,
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.key }
        guard model == Self.model, messages.last?.role == "user",
              messages.enumerated().allSatisfy({ index, message in
                  message.role == (index.isMultiple(of: 2) ? "user" : "assistant") &&
                  !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { throw Failure.invalidInput }
        var wireMessages = messages.map { ["role": $0.role, "content": $0.text] }
        if let instructions, !instructions.isEmpty {
            wireMessages.insert(["role": "system", "content": instructions], at: 0)
        }
        let payload: [String: Any] = [
            "model": model, "stream": false, "max_tokens": 4096, "reasoning_budget": 512,
            "messages": wireMessages
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= 256 * 1024 else { throw Failure.invalidInput }
        var request = URLRequest(url: URL(string: "https://integrate.api.nvidia.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    public static func reply(messages: [Message], model: String, key: String, instructions: String? = nil) async throws -> String {
        let request = try request(messages: messages, model: model, key: key, instructions: instructions)
        do {
            let (data, status) = try await ChatTransport.send(request)
            return try parse(data, status: status)
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw Failure.uncertain
        }
    }

    static func parse(_ data: Data, status: Int) throws -> String {
        switch status {
        case 200: break
        case 401, 403: throw Failure.key
        case 400, 404, 413, 422: throw Failure.invalidInput
        case 429: throw Failure.limit
        default: throw Failure.uncertain
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]], choices.count == 1,
              let choice = choices.first else { throw Failure.uncertain }
        if choice["finish_reason"] as? String == "length" { throw Failure.incomplete }
        guard choice["finish_reason"] as? String == "stop",
              let message = choice["message"] as? [String: Any],
              message["role"] as? String == "assistant",
              message["tool_calls"] == nil || message["tool_calls"] is NSNull,
              message["function_call"] == nil || message["function_call"] is NSNull,
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !content.localizedCaseInsensitiveContains("<think>"),
              !content.localizedCaseInsensitiveContains("</think>") else { throw Failure.uncertain }
        return content
    }
}
