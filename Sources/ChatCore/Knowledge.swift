import CryptoKit
import Foundation

public struct KnowledgeSource: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case note, fact
    }

    public static let byteLimit = 64 * 1024

    public let id: UUID
    public let kind: Kind
    public let title: String
    public let text: String
    public let fingerprint: String
    /// True for a text that was saved when form feeds and Unicode separators still counted as line ends. Its citations
    /// were numbered that way, so it keeps that until it is added again.
    private var countsEveryBreak: Bool?

    public init(kind: Kind, title: String, bytes: Data) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 1024 else { throw InputError.title }
        guard bytes.count <= Self.byteLimit else { throw InputError.size }
        guard let text = String(data: bytes, encoding: .utf8), !text.contains("\0"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw InputError.text
        }

        id = UUID()
        self.kind = kind
        self.title = title
        self.text = text
        fingerprint = SHA256.hash(data: bytes).description
    }

    /// Restores a source that was validated when it was first added. `length` is how many lines were counted then.
    package init(id: UUID, kind: Kind, title: String, text: String, fingerprint: String, length: Int? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.fingerprint = fingerprint
        if let length, length != text.textLines.count { countsEveryBreak = true }
    }

    /// The same source with new words, so chats that use it follow the correction.
    package func keeping(_ id: UUID) -> KnowledgeSource {
        KnowledgeSource(id: id, kind: kind, title: title, text: text, fingerprint: fingerprint)
    }

    public enum InputError: LocalizedError {
        case size, title, text

        public var errorDescription: String? {
            switch self {
            case .size: return "Choose a file or fact of 64 KB or less."
            case .title: return "Enter a title of up to 1,024 bytes."
            case .text: return "Use nonempty UTF-8 text."
            }
        }
    }

    package var lines: [Substring] {
        countsEveryBreak == true ? text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) : text.textLines
    }
}

extension String {
    /// Lines as editors number them. They end at LF, CR or CR LF, and a form feed or Unicode separator is part of its line.
    package var textLines: [Substring] {
        split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
    }
}

public struct KnowledgeMatch: Identifiable, Codable, Equatable, Sendable {
    public let sourceID: UUID
    public let fingerprint: String
    public let line: Int
    public var id: String { "\(sourceID):\(line)" }

    /// The same line in a copy of the source that has another ID.
    package func moved(to source: UUID) -> KnowledgeMatch { KnowledgeMatch(sourceID: source, fingerprint: fingerprint, line: line) }

    public func resolve(in sources: [KnowledgeSource], scope: Set<UUID>) -> String? {
        guard scope.contains(sourceID), let source = sources.first(where: {
            $0.id == sourceID && $0.fingerprint == fingerprint
        }) else { return nil }
        let lines = source.lines
        guard (1...lines.count).contains(line) else { return nil }
        return String(lines[line - 1])
    }
}
