import Foundation

public enum DigestContent {
    public static let sourceLimit = 4

    public static func citations(from notes: [KnowledgeSource], scope: Set<UUID>) -> [KnowledgeMatch] {
        notes.lazy.filter { $0.kind == .note && scope.contains($0.id) }
            .prefix(sourceLimit).flatMap { note in
                var hasTasks = false
                var openTasks: [KnowledgeMatch] = []
                var excerpts: [KnowledgeMatch] = []
                for (index, line) in note.lines.enumerated() {
                    let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, !text.hasPrefix("#") else { continue }
                    let citation = KnowledgeMatch(sourceID: note.id, fingerprint: note.fingerprint, line: index + 1)
                    let prefix = text.prefix(6).lowercased()
                    let isTask = ["- ", "* ", "+ "].contains { prefix.hasPrefix($0 + "[ ] ") || prefix.hasPrefix($0 + "[x] ") }
                    if isTask {
                        hasTasks = true
                        if prefix.contains("[ ]"), openTasks.count < 3 { openTasks.append(citation) }
                    } else if excerpts.count < 3 {
                        excerpts.append(citation)
                    }
                }
                return hasTasks ? openTasks : excerpts
            }
    }
}
