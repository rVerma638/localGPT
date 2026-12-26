import Foundation

/// Where a passage came from in the original file. Lines and pages start at one.
public struct Place: Codable, Hashable, Sendable {
    public enum Unit: String, Codable, Sendable {
        case line, page
    }

    public let unit: Unit
    public let start: Int
    public let end: Int

    public init(unit: Unit, start: Int, end: Int) {
        self.unit = unit
        self.start = start
        self.end = end
    }

    public var label: String {
        let name = unit == .line ? "Line" : "Page"
        return start == end ? "\(name) \(start)" : "\(name)s \(start)–\(end)"
    }
}

/// Text read from one line of a text file or one page of a PDF.
public struct TextSection: Equatable, Sendable {
    public let number: Int
    public let text: String

    public init(number: Int, text: String) {
        self.number = number
        self.text = text
    }
}

struct PassageDraft: Equatable {
    let place: Place
    let heading: String
    let text: String
}

/// Splits extracted text into passages small enough to cite and to send together.
enum PassageSplitter {
    static let targetWords = 170
    static let wordLimit = 280
    static let byteLimit = 2400

    static func split(_ sections: [TextSection], unit: Place.Unit) -> [PassageDraft] {
        var builder = Builder(unit: unit)
        for section in sections {
            // Invisible hyphens only mark where a word may be divided. They would split it for the search.
            let text = section.text.replacingOccurrences(of: "\u{AD}", with: "")
            switch unit {
            case .line:
                builder.add(text, at: section.number, markdown: true)
            case .page:
                // A citation should open one page, so a passage never spans two.
                builder.flush()
                for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                    builder.add(String(line), at: section.number, markdown: false)
                }
            }
        }
        builder.flush()
        return builder.passages
    }

    private struct Builder {
        let unit: Place.Unit
        var passages: [PassageDraft] = []
        var heading = ""
        var lines: [(number: Int, text: String)] = []
        var words = 0
        var bytes = 0

        init(unit: Place.Unit) { self.unit = unit }

        mutating func add(_ line: String, at number: Int, markdown: Bool) {
            let isBlank = line.allSatisfy(\.isWhitespace)
            if isBlank {
                if words >= targetWords { flush() } else if !lines.isEmpty { lines.append((number, "")) }
                return
            }
            if markdown, let title = Self.headingTitle(line) {
                flush()
                heading = title
            }
            for piece in Self.pieces(of: line) {
                let count = piece.split(whereSeparator: \.isWhitespace).count
                if words + count > wordLimit || bytes + piece.utf8.count + 1 > byteLimit { flush() }
                lines.append((number, piece))
                words += count
                bytes += piece.utf8.count + 1
            }
        }

        mutating func flush() {
            while let last = lines.last, last.text.isEmpty { lines.removeLast() }
            if let first = lines.first, let last = lines.last {
                passages.append(PassageDraft(place: Place(unit: unit, start: first.number, end: last.number),
                                             heading: heading,
                                             text: lines.map(\.text).joined(separator: "\n")))
            }
            lines = []
            words = 0
            bytes = 0
        }

        private static func headingTitle(_ line: String) -> String? {
            // A file's first line can start with a byte order mark, and a page's first line with a form feed.
            let line = line.drop { $0 == "\u{FEFF}" || $0 == "\u{0C}" }
            let level = line.prefix { $0 == "#" }.count
            guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
            return String(line.dropFirst(level).trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        }

        /// Breaks a line that exceeds the limits, such as minified JSON, at a space where possible.
        private static func pieces(of line: String) -> [String] {
            var pieces: [String] = []
            var current = ""
            var bytes = 0
            var words = 0
            var inWord = false
            var lastSpace: String.Index?
            for character in line {
                let size = character.utf8.count
                let startsWord = !character.isWhitespace && !inWord
                if !current.isEmpty, bytes + size >= byteLimit || (startsWord && words == wordLimit) {
                    let cut = startsWord ? current.endIndex : (lastSpace.map { current.index(after: $0) } ?? current.endIndex)
                    pieces.append(String(current[..<cut]))
                    current = String(current[cut...])
                    bytes = current.utf8.count
                    words = current.contains { !$0.isWhitespace } ? 1 : 0
                    lastSpace = nil
                }
                if startsWord { words += 1 }
                inWord = !character.isWhitespace
                current.append(character)
                bytes += size
                if character.isWhitespace { lastSpace = current.index(before: current.endIndex) }
            }
            if current.contains(where: { !$0.isWhitespace }) { pieces.append(current) }
            return pieces
        }
    }
}
