import ChatCore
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
        if let heading = question.heading, first["heading"] as? String != heading { return "misses its heading" }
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

    /// Texts from an earlier build counted form feeds as line ends. What was cited then still opens at the same words.
    func testATextFromAnEarlierBuildKeepsItsLineNumbers() async throws {
        try await withHome { browser, server, _, _ in
            let words = "First page\u{0C}\nSecond page\u{0C}\nThird page"
            try await browser.add("printed.txt", Data(words.utf8))
            let ids = try await browser.files(), id = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(ids["printed.txt"])))
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account.id), library = try server.store.library(of: sam)
            XCTAssertEqual(try library.entries()[0].length, 3)
            XCTAssertEqual(try library.sources()[0].lines, ["First page\u{0C}", "Second page\u{0C}", "Third page"])
            try library.db.locked { try library.db.execute("UPDATE source SET length = 5; UPDATE passage SET last = 5") }
            let old = try library.sources()[0]
            XCTAssertEqual(old.lines, ["First page", "", "Second page", "", "Third page"])
            XCTAssertEqual(DigestContent.citations(from: [old], scope: [id]).map { $0.resolve(in: [old], scope: [id]) }, ["First page", "Second page", "Third page"])

            try await browser.call(.post, "/api/digests", ["name": "Pages", "files": [id.uuidString]])
            let view = try await browser.object(.get, "/api/digests")
            let digest = try XCTUnwrap((view["digests"] as? [[String: Any]])?.first?["id"] as? String)
            let after = try await browser.object(.post, "/api/digests/\(digest)/run", [:])
            let lines = try XCTUnwrap(((after["runs"] as? [[String: Any]])?.first?["lines"]) as? [[String: Any]])
            XCTAssertEqual(lines.map { $0["line"] as? Int }, [1, 3, 5])
            XCTAssertEqual(lines.map { $0["text"] as? String }, ["First page", "Second page", "Third page"])
        }
    }

    /// Other spellings are tried for the first words only, so a long question stays quick and valid.
    func testALongQuestionStillFindsItsFile() async throws {
        try await withHome { browser, _, _, _ in
            try await browser.add("Bins.txt", Data("The bins go out on Tuesday.".utf8))
            let letters = "abcdefghijklm"
            let words = letters.flatMap { first in letters.map { "zebra\(first)\($0)crossing" } }.prefix(120)
            let found = try await browser.call(.post, "/api/files/search", ["text": (Array(words) + ["bins"]).joined(separator: " ")]) as? [[String: Any]]
            XCTAssertEqual(found?.count, 1)
        }
    }

    /// A reply's sources open only for someone who may read them, and say so once they are gone.
    func testACitedPassageOpensOnlyWhileItsReaderMayReadIt() async throws {
        try await withHome { owner, _, _, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let file = CitationCorpus.texts[0], question = file.questions[1]
            try await owner.add(file.name, file.bytes)
            try await owner.add("house.txt", Data("The boiler was serviced in Porto.".utf8), shared: true)
            func cited(_ person: Browser, _ ask: String, _ id: String) async throws -> String {
                let chat = try await person.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": ask + " please cite", "files": [id]])
                let reply = try await person.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
                let reference = try XCTUnwrap(((reply["citations"] as? [[String: Any]])?.first)?["reference"] as? [String: Any])
                XCTAssertEqual(reference["sourceID"] as? String, id)
                return "/api/files/\(id)?from=\(try XCTUnwrap(reference["ordinal"] as? Int))"
            }
            func words(_ person: Browser, _ path: String) async throws -> String? {
                (try await person.object(.get, path)["passages"] as? [[String: Any]])?.first?["text"] as? String
            }
            let owners = try await owner.files(), own = try XCTUnwrap(owners[file.name]), shared = try XCTUnwrap(owners["house.txt"])
            let mine = try await cited(owner, question.ask, own), both = try await cited(kim, "Where was the boiler serviced?", shared)
            let first = try await words(owner, mine), second = try await words(kim, both)
            XCTAssertEqual(first?.contains(question.fact), true)
            XCTAssertEqual(second, "The boiler was serviced in Porto.")
            try await kim.call(.get, mine, expect: 404)
            try await owner.call(.delete, "/api/files/\(shared)")
            let gone = try await kim.call(.get, both, expect: 404) as? [String: Any]
            XCTAssertEqual(gone?["error"] as? String, "This file or fact has been removed.")
        }
    }

    #if canImport(PDFKit)
    func testPDFsAreCitedAtTheirPages() async throws { try await check(CitationCorpus.pdfs, isPDF: true) }
    #endif
}
