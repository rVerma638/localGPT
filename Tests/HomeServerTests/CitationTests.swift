import Foundation
import XCTest
@testable import HomeServer

/// Asks about made-up files and opens what comes back, as the page does.
final class CitationTests: HomeTestCase {
    /// What went wrong, or nil. The first passage found must hold the fact, name its place, and open at the same words.
    private func problem(_ question: CitationCorpus.Question, in file: String, isPDF: Bool, _ browser: Browser) async throws -> String? {
        let found = try await browser.call(.post, "/api/files/search", ["text": question.ask, "files": [file]]) as? [[String: Any]] ?? []
        guard let first = found.first else { return "nothing found" }
        let text = try XCTUnwrap(first["text"] as? String), place = try XCTUnwrap(first["place"] as? String)
        let numbers = place.split { !$0.isNumber }.compactMap { Int($0) }, start = numbers.first ?? 0, end = numbers.last ?? 0
        guard text.contains(question.fact) else { return "wrong passage, \(place)" }
        guard (start...max(start, end)).contains(question.place) else { return "says \(place), is \(question.place)" }
        if isPDF {
            guard start == end, first["page"] as? Int == question.place else { return "says \(place), is \(question.place)" }
        } else if text.contains("\n") {
            // Each line of the passage is a line of the file, so the fact's own line is known exactly.
            let line = text.components(separatedBy: "\n").firstIndex { $0.contains(question.fact) }.map { start + $0 }
            guard line == question.place else { return "says line \(line ?? 0), is \(question.place)" }
        }
        let opened = try await browser.object(.get, "/api/files/\(file)?from=\(try XCTUnwrap(first["ordinal"] as? Int))")
        guard (opened["passages"] as? [[String: Any]])?.first?["text"] as? String == text else { return "opens elsewhere" }
        return nil
    }

    private func check(_ files: [CitationCorpus.File], isPDF: Bool) async throws {
        try await withHome { browser, _, fake, _ in
            var table = ["| File | What makes it hard | Question | Result |", "|---|---|---|---|"]
            for file in files {
                try await browser.add(file.name, file.bytes)
                let ids = try await browser.files(), id = try XCTUnwrap(ids[file.name])
                var problems: [String] = []
                for question in file.questions {
                    let problem = try await self.problem(question, in: id, isPDF: isPDF, browser)
                    table.append("| \(file.name) | \(file.about) | \(question.ask) | \(problem ?? "right") |")
                    if let problem { problems.append("\(question.ask): \(problem)") }
                }
                if file.gap == nil { XCTAssertEqual(problems, [], file.name) } else { XCTAssertFalse(problems.isEmpty, "\(file.name) works now, so it isn't a gap any more") }
            }
            print("Citation fixtures\n" + table.joined(separator: "\n"))
            let sent = await fake.requests
            XCTAssertEqual(sent.count, 0)
        }
    }

    func testTextFilesAreCitedAtTheirLines() async throws { try await check(CitationCorpus.texts, isPDF: false) }

    #if canImport(PDFKit)
    func testPDFsAreCitedAtTheirPages() async throws { try await check(CitationCorpus.pdfs, isPDF: true) }
    #endif
}
