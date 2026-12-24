import Foundation

enum ChatTransport {
    private final class DirectOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: DirectOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
}

public enum OpenAI {
    enum Failure: LocalizedError, Equatable {
        case key, invalidInput, tooLarge, denied, limit, incomplete, uncertain

        var errorDescription: String? {
            switch self {
            case .key: return "Check the OpenAI API key in Settings."
            case .invalidInput: return "Check the model name and send a nonempty message."
            case .tooLarge: return "This chat is too long to send. Start a new chat or shorten your message."
            case .denied: return "OpenAI rejected this request. Check model access and try a shorter conversation."
            case .limit: return "OpenAI’s rate or quota limit was reached. Check billing or wait before sending again."
            case .incomplete: return "OpenAI stopped before finishing. A charge may apply. Try asking for a shorter reply."
            case .uncertain: return "Couldn’t confirm a complete OpenAI reply. The request may have been billed. Nothing was retried."
            }
        }
    }

    public static func validateModel(_ model: String) throws {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !name.contains("nvapi-"), !name.hasPrefix("sk-"),
              !name.contains("sk-proj-"), name.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw Failure.invalidInput }
    }

    static func request(messages: [Message], model: String, key: String, instructions: String? = nil) throws -> URLRequest {
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, !secret.hasPrefix("nvapi-"), secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.key }
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        try validateModel(name)
        guard messages.last?.role == "user",
              messages.allSatisfy({ ["user", "assistant"].contains($0.role) &&
                  !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw Failure.invalidInput }
        var payload: [String: Any] = [
            "model": name, "store": false, "background": false, "max_output_tokens": 4096,
            "input": messages.map { ["role": $0.role, "content": $0.text] }
        ]
        if let instructions, !instructions.isEmpty { payload["instructions"] = instructions }
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= 256 * 1024 else { throw Failure.tooLarge }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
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
        } catch let error as Failure {
            throw error
        } catch {
            try Task.checkCancellation()
            // Never propagate an underlying transport error or echo a server payload.
            throw Failure.uncertain
        }
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            struct Part: Decodable {
                let type: String
                let text: String?
                let refusal: String?
            }
            let type: String
            let role: String?
            let content: [Part]?
        }
        let status: String
        let output: [Item]
    }

    static func parse(_ data: Data, status: Int) throws -> String {
        switch status {
        case 200: break
        case 401: throw Failure.key
        case 400, 403, 404, 422: throw Failure.denied
        case 413: throw Failure.tooLarge
        case 429: throw Failure.limit
        default: throw Failure.uncertain
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw Failure.uncertain }
        if response.status == "incomplete" { throw Failure.incomplete }
        guard response.status == "completed" else { throw Failure.uncertain }
        var parts = [String]()
        for item in response.output where item.type == "message" && item.role == "assistant" {
            for part in item.content ?? [] {
                switch part.type {
                case "output_text": if let text = part.text { parts.append(text) }
                case "refusal": if let refusal = part.refusal { parts.append(refusal) }
                default: break
                }
            }
        }
        let result = parts.joined(separator: "\n")
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.uncertain }
        return result
    }
}
