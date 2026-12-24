import CryptoKit
import Foundation

public struct KnowledgeSource: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case note, fact
    }

    public static let byteLimit = 64 * 1024
    public static let countLimit = 50

    public let id: UUID
    public let kind: Kind
    public let title: String
    public let text: String
    public let fingerprint: String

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

    var lines: [Substring] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }
}

public struct KnowledgeMatch: Identifiable, Codable, Equatable, Sendable {
    public let sourceID: UUID
    public let fingerprint: String
    public let line: Int
    public var id: String { "\(sourceID):\(line)" }

    public func resolve(in sources: [KnowledgeSource], scope: Set<UUID>) -> String? {
        guard scope.contains(sourceID), let source = sources.first(where: {
            $0.id == sourceID && $0.fingerprint == fingerprint
        }) else { return nil }
        let lines = source.lines
        guard (1...lines.count).contains(line) else { return nil }
        return String(lines[line - 1])
    }
}

public enum KnowledgeSearch {
    public static let queryByteLimit = 2048

    private static let commonWords: Set<String> = [
        "a", "an", "and", "are", "can", "did", "do", "does", "for", "in", "is", "me",
        "of", "on", "or", "the", "to", "was", "what", "when", "where", "which", "who", "with"
    ]

    private static func terms<S: StringProtocol>(in text: S) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" }
            .map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } })
    }

    public static func find(_ query: String, in sources: [KnowledgeSource],
                            scope: Set<UUID>) -> [KnowledgeMatch] {
        guard query.utf8.count <= queryByteLimit else { return [] }
        let keywords = terms(in: query).subtracting(commonWords)
        guard !keywords.isEmpty else { return [] }

        var best: [(match: KnowledgeMatch, score: Int)] = []
        for source in sources where scope.contains(source.id) {
            for (index, line) in source.lines.enumerated() {
                let score = terms(in: line).intersection(keywords).count
                guard score > 0 else { continue }
                let match = KnowledgeMatch(sourceID: source.id, fingerprint: source.fingerprint, line: index + 1)
                let position = best.firstIndex { $0.score < score } ?? best.endIndex
                guard position < 3 else { continue }
                best.insert((match, score), at: position)
                if best.count > 3 { best.removeLast() }
            }
        }
        return best.map(\.match)
    }
}
