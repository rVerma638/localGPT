import Foundation
import ChatCore

extension AssistantContext {

    struct Excerpt: Encodable {
        let title: String
        let line: Int?
        let text: String
    }

    // Recheck the receipt and library at Send, even if the displayed page is stale.
    @MainActor func excerpts(in chat: ChatModel) -> [Excerpt]? {
        switch self {
        case .note(let id):
            guard let source = chat.sources.first(where: { $0.id == id && $0.kind == .note }) else { return nil }
            return [Excerpt(title: source.title, line: nil, text: source.text)]
        case .digest(let id):
            guard let entry = ActivitySnapshot.read(chat).reports.first(where: { $0.id == id }),
                  !entry.report.citations.isEmpty else { return nil }
            var parts = [Excerpt]()
            for citation in entry.report.citations {
                guard let source = chat.sources.first(where: { $0.id == citation.sourceID }),
                      let quote = citation.resolve(in: chat.sources, scope: entry.ticket.sourceIDs) else { return nil }
                parts.append(Excerpt(title: source.title, line: citation.line, text: quote))
            }
            return parts
        case .library:
            // Files are searched for each question instead of being attached whole.
            return nil
        }
    }
}
