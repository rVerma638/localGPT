import Foundation

/// Where Home may send a connector's requests. The apps allow nowhere yet, so the owner can't add a real service
/// before the checks in #155. Only tests use another one.
package struct ConnectorDestinations: Sendable {
    package let allows: @Sendable (URL) -> Bool
    package init(_ allows: @escaping @Sendable (URL) -> Bool) { self.allows = allows }
    package static let none = ConnectorDestinations { _ in false }
}

/// The kinds of service the owner can add. Each makes an adapter for one address.
struct ConnectorKinds: Sendable {
    typealias Make = @Sendable (ConnectorTransport) -> any ConnectorAdapter
    let all: [String: Make]
    static let standard = ConnectorKinds(all: ["mcp": { MCPAdapter(transport: $0) }, "direct": { DirectAdapter(transport: $0) }])
}

/// Sends requests to one saved address and nowhere else. No cookies, redirects or retries, and short answers only.
struct ConnectorTransport: Sendable {
    let address: URL
    let destinations: ConnectorDestinations
    var deadline: Duration = .seconds(10)
    static let limit = 256 * 1024

    /// `path` is one more part of the address, and has to be a tool's name.
    func send(_ method: String, _ path: String? = nil, headers: [String: String] = [:], body: Data? = nil, token: Data?) async throws -> Data {
        let (status, data) = try await answer(method, path, headers: headers, body: body, token: token.map { String(decoding: $0, as: UTF8.self) })
        switch status {
        case 200: return data
        case 401: throw ConnectorFailure.revoked
        case 429, 500...: throw ConnectorFailure.offline
        // Also a redirect, which is never followed.
        default: throw ConnectorFailure.unusable
        }
    }

    /// For a service whose errors say more than their status.
    func answer(_ method: String, _ path: String? = nil, query: [String: String] = [:], headers: [String: String] = [:], body: Data? = nil,
                token: String?) async throws -> (status: Int, body: Data) {
        // Again for each request, because what is allowed can change after an address was saved.
        guard destinations.allows(address), path.map(OutsideText.isToolName) != false else { throw ConnectorFailure.unusable }
        var url = path.map { address.appendingPathComponent($0) } ?? address
        if !query.isEmpty { url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0, value: $1) }) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("localGPT-Home", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return try await within(deadline) { [request] in
            let status: Int, body: AsyncThrowingStream<Data, Error>, cancel: @Sendable () -> Void
            do { (status, _, body, cancel) = try await ProviderTransport.open(request) } catch { throw ConnectorFailure.offline }
            defer { cancel() }
            var data = Data()
            do {
                for try await chunk in body {
                    data.append(chunk)
                    guard data.count <= Self.limit else { throw ConnectorFailure.unusable }
                }
            } catch { throw error as? ConnectorFailure ?? .offline }
            return (status, data)
        }
    }

    /// A service that sends a little now and then would otherwise hold a request forever.
    private func within<T: Sendable>(_ time: Duration, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: body)
            group.addTask {
                try await Task.sleep(for: time)
                throw ConnectorFailure.offline
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ConnectorFailure.offline }
            return first
        }
    }
}

// MARK: MCP

/// A Model Context Protocol server over Streamable HTTP, in the revision of 28 July 2026, which has no sessions. Home asks
/// for the list of tools and calls the allowed ones without arguments. It offers the server nothing: no model, no files and
/// no questions to the person, so an answer that asks for any of these is refused. Nothing is ever started on the Mac.
struct MCPAdapter: ConnectorAdapter {
    static let revision = "2026-07-28"
    let transport: ConnectorTransport
    /// For a tool in a chat, which can have more to do than a list.
    var patience: Duration = .seconds(30)

    private static let pages = 5

    private func call(_ method: String, name: String? = nil, _ parameters: [String: Any], headers more: [String: String] = [:], patient: Bool = false,
                      token: Data?) async throws -> [String: Any] {
        let id = UUID().uuidString
        var parameters = parameters
        if let name { parameters["name"] = name }
        parameters["_meta"] = ["io.modelcontextprotocol/protocolVersion": Self.revision, "io.modelcontextprotocol/clientCapabilities": [String: Any](),
                               "io.modelcontextprotocol/clientInfo": ["name": "localGPT Home", "version": "1"]]
        var headers = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream", "MCP-Protocol-Version": Self.revision, "Mcp-Method": method]
        headers["Mcp-Name"] = name
        headers.merge(more) { first, _ in first }
        var transport = transport
        if patient { transport.deadline = patience }
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": parameters])
        let reply = try await transport.send("POST", headers: headers, body: body, token: token)
        guard let answer = Self.messages(reply).first(where: { $0["id"] as? String == id }), let result = answer["result"] as? [String: Any],
              ["complete", nil].contains(result["resultType"] as? String), result["resultType"] == nil || result["resultType"] is String else {
            throw ConnectorFailure.unusable
        }
        return result
    }

    /// One message, or a stream of events of which the last is the answer.
    private static func messages(_ reply: Data) -> [[String: Any]] {
        func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
        if let one = object(reply) { return [one] }
        var found: [[String: Any]] = [], lines: [Substring] = []
        let text = String(decoding: reply, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let all: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false) + [""]
        for line in all {
            if line.hasPrefix("data:") { lines.append(line.dropFirst(5)) }
            guard line.isEmpty, !lines.isEmpty else { continue }
            if let one = object(Data(lines.joined(separator: "\n").utf8)) { found.append(one) }
            lines = []
        }
        return found
    }

    func tools() async throws -> [ConnectorTool] {
        var tools: [ConnectorTool] = [], cursor: String?
        for _ in 0..<Self.pages {
            let result = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:], token: nil)
            guard let list = result["tools"] as? [[String: Any]] else { throw ConnectorFailure.unusable }
            tools += list.compactMap { tool in
                guard let name = tool["name"] as? String else { return nil }
                // Only a hint from the service, so the owner has to agree as well.
                let reads = (tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true
                let needed = (tool["inputSchema"] as? [String: Any])?["required"] as? [Any] ?? []
                return ConnectorTool(name: name, about: tool["description"] as? String ?? "", canAdd: reads && needed.isEmpty,
                                     chat: ChatTool(name: name, about: tool["description"] as? String ?? "", asks: !reads, schema: tool["inputSchema"]))
            }
            cursor = result["nextCursor"] as? String
            if cursor == nil { break }
        }
        return tools
    }

    func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] {
        let result = try await call("tools/call", name: tool, ["arguments": [String: Any]()], token: token)
        guard result["isError"] as? Bool != true else { throw ConnectorFailure.unusable }
        if let entries = (result["structuredContent"] as? [String: Any])?["entries"],
           let data = try? JSONSerialization.data(withJSONObject: entries), let found = try? JSONDecoder().decode([ConnectorEntry].self, from: data) { return found }
        // Links, pictures and sounds are left out. Home doesn't fetch what a service points to.
        let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        return [ConnectorEntry(id: tool, title: tool, items: texts.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) })]
    }
}

extension MCPAdapter {
    func use(_ tool: ChatTool, details: Data, token: Data) async throws -> ToolAnswer {
        guard let details = try? JSONSerialization.jsonObject(with: details) as? [String: Any], let headers = ToolHeaders(tool.form) else { throw ConnectorFailure.unusable }
        let result = try await call("tools/call", name: tool.name, ["arguments": details], headers: headers.headers(for: details), patient: true, token: token)
        let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { part -> String? in
            switch part["type"] as? String {
            case "text": return part["text"] as? String
            // What came along, not what it points to.
            case "resource": return (part["resource"] as? [String: Any])?["text"] as? String
            default: return nil
            }
        }
        var text = texts.joined(separator: "\n")
        if texts.isEmpty, let value = result["structuredContent"], let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) {
            text = String(decoding: data, as: UTF8.self)
        }
        return ToolAnswer(text: text, failed: result["isError"] as? Bool == true)
    }
}

// MARK: Direct

/// A plain JSON service. `GET address` lists the tools as `{tools: [{name, about, readOnly}]}`, and `GET address/tool`
/// answers with `{entries: [{id, title, items}]}`.
struct DirectAdapter: ConnectorAdapter {
    let transport: ConnectorTransport

    private struct Tools: Decodable {
        struct Tool: Decodable {
            let name: String
            let about: String?
            let readOnly: Bool?
        }
        let tools: [Tool]
    }

    private struct Entries: Decodable {
        let entries: [ConnectorEntry]
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String?, token: Data?) async throws -> T {
        let data = try await transport.send("GET", path, headers: ["Accept": "application/json"], token: token)
        guard let answer = try? JSONDecoder().decode(type, from: data) else { throw ConnectorFailure.unusable }
        return answer
    }

    func tools() async throws -> [ConnectorTool] {
        try await get(Tools.self, nil, token: nil).tools.map { ConnectorTool(name: $0.name, about: $0.about ?? "", canAdd: $0.readOnly == true) }
    }

    func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] { try await get(Entries.self, tool, token: token).entries }
}
