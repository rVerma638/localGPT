import Foundation

/// Made-up files whose facts stand at known pages and lines. Everything is written here, byte by byte, so each fact's
/// place is known without reading the file first.
enum CitationCorpus {
    struct Question {
        let ask: String
        /// The page, or the line as an editor counts it: a line ends at LF, CR or CR LF.
        let place: Int
        /// What stands there.
        let fact: String
        /// The heading above it, where that matters.
        var heading: String?
    }

    struct File {
        let name: String
        /// What makes it hard.
        let about: String
        let bytes: Data
        let questions: [Question]
        /// Known to fail, with the reason. A test fails when this stops being true.
        var gap: String?
    }

    // MARK: Text

    /// Enough other words that the text is split into several passages.
    private static func filler(_ number: Int) -> String { "Note \(number) is about nothing in particular and only fills the page." }

    /// Puts facts at the given lines, counted from one.
    private static func lines(_ count: Int, _ facts: [Int: String]) -> [String] { (1...count).map { facts[$0] ?? filler($0) } }

    private static func text(_ lines: [String], ending: String = "\n") -> Data { Data(lines.joined(separator: ending).utf8) }

    static let texts: [File] = {
        let facts = [3: "The boiler was serviced in Lisbon.", 41: "The spare key hangs behind the piano.", 88: "Our plumber is called Quillfeather."]
        let asked = [Question(ask: "Where was the boiler serviced?", place: 3, fact: facts[3]!), Question(ask: "Where is the spare key?", place: 41, fact: facts[41]!),
                     Question(ask: "What is the plumber called?", place: 88, fact: facts[88]!)]
        var paged = lines(90, facts)
        // A printed page ends with a form feed, which editors show inside a line.
        for line in [20, 40, 60] { paged[line - 1] += "\u{0C}" }
        var separated = lines(90, facts)
        for line in [10, 30, 70] { separated[line - 1] = "First half,\u{2028}second half." }
        var headed = lines(60, [2: "Bulbs are planted in October.", 32: "Hedges are cut in Marchmonth."])
        headed[0] = "\u{FEFF}# Garden"
        headed[30] = "## Hedges"
        let long = String(repeating: "word ", count: 700)
        return [
            File(name: "plain.txt", about: "lines ending in LF", bytes: text(lines(90, facts)), questions: asked),
            File(name: "windows.txt", about: "lines ending in CR LF", bytes: text(lines(90, facts), ending: "\r\n"), questions: asked),
            File(name: "classic.txt", about: "lines ending in CR", bytes: text(lines(90, facts), ending: "\r"), questions: asked),
            File(name: "printed.txt", about: "form feeds at page ends", bytes: text(paged), questions: asked),
            File(name: "separators.txt", about: "Unicode line separators inside lines", bytes: text(separated), questions: asked),
            File(name: "large.txt", about: "over 64 KB, saved as a document", bytes: text(lines(2400, [1977: "The tent is in locker Zephyr."])),
                 questions: [Question(ask: "Which locker has the tent?", place: 1977, fact: "The tent is in locker Zephyr.")]),
            File(name: "long-line.txt", about: "one line longer than a passage", bytes: text([filler(1), long + "the gate code is Marigold " + long, filler(3)]),
                 questions: [Question(ask: "What is the gate code?", place: 2, fact: "the gate code is Marigold")]),
            File(name: "marked.md", about: "a byte order mark before a heading", bytes: text(headed),
                 questions: [Question(ask: "When are bulbs planted in the garden?", place: 2, fact: "Bulbs are planted in October.", heading: "Garden"),
                             Question(ask: "When are hedges cut?", place: 32, fact: "Hedges are cut in Marchmonth.", heading: "Hedges")]),
            File(name: "ligatures.txt", about: "joined letters, as copied from a PDF", bytes: text(lines(60, [35: "The \u{FB01}replace is swept by the o\u{FB03}ce."])),
                 questions: [Question(ask: "fireplace", place: 35, fact: "is swept by the"), Question(ask: "office", place: 35, fact: "is swept by the")]),
            File(name: "soft-hyphens.txt", about: "invisible hyphens inside words", bytes: text(lines(60, [35: "The war\u{AD}ran\u{AD}ty covers the dishwasher."])),
                 questions: [Question(ask: "warranty", place: 35, fact: "covers the dishwasher.")]),
            File(name: "hyphenated.txt", about: "a word divided over two lines", bytes: text(lines(60, [35: "Every appliance has a guaran-", 36: "tee, also the long-", 37: "term rental ones."])),
                 questions: [Question(ask: "guarantee", place: 35, fact: "Every appliance has a guaran-"), Question(ask: "long-term", place: 36, fact: "tee, also the long-")]),
            File(name: "accents.txt", about: "accents written as separate characters", bytes: text(lines(60, [35: "The cafe\u{301} in Me\u{301}rida opens at nine."])),
                 questions: [Question(ask: "café", place: 35, fact: "opens at nine."), Question(ask: "Merida", place: 35, fact: "opens at nine.")]),
            File(name: "chinese.txt", about: "a language without spaces", bytes: text(lines(60, [35: "备用钥匙在钢琴后面。"])),
                 questions: [Question(ask: "钢琴", place: 35, fact: "备用钥匙在钢琴后面。")], gap: "words are found only whole, between spaces")
        ]
    }()

    // MARK: PDF

    /// A small PDF writer. Drawing with the system's own would leave no say in how the letters are stored.
    struct Page {
        /// Drawing commands. F1 is Helvetica, F2 has joined letters at codes 1 (fi) and 2 (ffi), named only by their glyphs, and F3 maps them to Unicode.
        let drawing: String
        var turned = 0
        /// The text of a filled-in field. It isn't part of the page's own drawing.
        var field: String?

        static func text(_ lines: [String], x: Int = 72, top: Int = 720, font: String = "F1") -> String {
            "BT /\(font) 12 Tf 15 TL \(x) \(top) Td " + lines.map { "(" + $0 + ") Tj T* " }.joined() + "ET\n"
        }

        init(_ lines: [String]) { drawing = Self.text(lines) }
        init(drawing: String, turned: Int = 0, field: String? = nil) { (self.drawing, self.turned, self.field) = (drawing, turned, field) }
    }

    static func pdf(_ pages: [Page]) -> Data {
        var objects = [
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [1 /fi /ffi] >> >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [1 /fi /ffi] >> /ToUnicode 4 0 R >>"
        ]
        func stream(_ text: String, _ more: String = "") -> String { "<< \(more)/Length \(text.utf8.count) >>\nstream\n\(text)\nendstream" }
        objects.append(stream("""
        /CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Made-Up def /CMapType 2 def
        1 begincodespacerange <00> <FF> endcodespacerange
        2 beginbfchar <01> <FB01> <02> <FB03> endbfchar
        1 beginbfrange <20> <7E> <0020> endbfrange
        endcmap end end
        """))
        // Objects 5 and 6 are the list of pages and the catalog, and the rest follows them.
        var kids: [Int] = [], fields: [Int] = [], rest: [String] = []
        func add(_ object: String) -> Int { rest.append(object); return 6 + rest.count }
        for page in pages {
            let content = add(stream(page.drawing))
            var notes = ""
            if let value = page.field {
                let look = add(stream("/Tx BMC BT /F1 12 Tf 2 5 Td (\(value)) Tj ET EMC", "/Type /XObject /Subtype /Form /BBox [0 0 300 20] /Resources << /Font << /F1 1 0 R >> >> "))
                let field = add("<< /Type /Annot /Subtype /Widget /FT /Tx /T (answer) /V (\(value)) /DA (/F1 12 Tf 0 g) /F 4 /Rect [72 600 372 620] /AP << /N \(look) 0 R >> >>")
                fields.append(field)
                notes = " /Annots [\(field) 0 R]"
            }
            kids.append(add("<< /Type /Page /Parent 5 0 R /MediaBox [0 0 612 792] /Rotate \(page.turned) /Resources << /Font << /F1 1 0 R /F2 2 0 R /F3 3 0 R >> >> /Contents \(content) 0 R\(notes) >>"))
        }
        func list(_ numbers: [Int]) -> String { "[" + numbers.map { "\($0) 0 R" }.joined(separator: " ") + "]" }
        objects.append("<< /Type /Pages /Count \(kids.count) /Kids \(list(kids)) >>")
        objects.append("<< /Type /Catalog /Pages 5 0 R /AcroForm << /Fields \(list(fields)) /DR << /Font << /F1 1 0 R >> >> >> >>")
        objects += rest
        var data = Data("%PDF-1.7\n".utf8), places: [Int] = []
        for (index, object) in objects.enumerated() {
            places.append(data.count)
            data += Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let table = data.count
        data += Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for place in places { data += Data((String(repeating: "0", count: 10 - "\(place)".count) + "\(place) 00000 n \n").utf8) }
        return data + Data("trailer\n<< /Size \(objects.count + 1) /Root 6 0 R >>\nstartxref\n\(table)\n%%EOF\n".utf8)
    }

    static let pdfs: [File] = {
        let other = Page((1...12).map(filler))
        let blank = Page(drawing: "0.8 g 72 72 468 648 re f\n")
        func one(_ name: String, _ about: String, _ page: Page, _ questions: [(String, String)]) -> File {
            File(name: name, about: about, bytes: pdf([other, blank, page, other]), questions: questions.map { Question(ask: $0.0, place: 3, fact: $0.1) })
        }
        return [
            one("pages.pdf", "a page without text before the fact", Page([filler(1), "The lease ends on the ninth of Mayfield.", filler(2)]),
                [("When does the lease end?", "The lease ends on the ninth of Mayfield.")]),
            one("turned.pdf", "a page turned by a quarter", Page(drawing: Page.text([filler(1), "The insurer is called Harbourlight."]), turned: 90),
                [("Who is the insurer?", "The insurer is called Harbourlight.")]),
            one("columns.pdf", "two columns", Page(drawing: Page.text(["The rent is due on", "every first Tuesday.", "It is paid in shells."]) +
                                                   Page.text(["Pets are welcome", "if they are otters.", "Others must ask."], x: 330)),
                [("When is the rent due?", "The rent is due on"), ("Which pets are welcome?", "if they are otters.")]),
            one("ligature-names.pdf", "joined letters, named by glyph", Page(drawing: Page.text(["The \\001replace is swept by the o\\002ce."], font: "F2")),
                [("fireplace", "is swept by the"), ("office", "is swept by the")]),
            one("ligature-map.pdf", "joined letters, mapped to Unicode", Page(drawing: Page.text(["The \\001replace is swept by the o\\002ce."], font: "F3")),
                [("fireplace", "is swept by the"), ("office", "is swept by the")]),
            one("hyphenated.pdf", "words divided over two lines", Page(["Every appliance has a guaran-", "tee, also the long-", "term rental ones."]),
                [("guarantee", "Every appliance has a"), ("long-term", "rental ones.")]),
            one("spaced.pdf", "spaces made by moving, not typed", Page(drawing: "BT /F1 12 Tf 72 700 Td [(The) -300 (deposit) -300 (is) -300 (Seventeen) -300 (pebbles.)] TJ ET\n"),
                [("deposit", "The deposit is Seventeen pebbles.")]),
            one("hidden-text.pdf", "a scan with a hidden text layer", Page(drawing: "0.9 g 72 72 468 648 re f 0 g 3 Tr\n" + Page.text(["The meter number is Bluebell."])),
                [("What is the meter number?", "The meter number is Bluebell.")]),
            one("form.pdf", "a filled-in field", Page(drawing: Page.text(["Name of the landlord"]), field: "Marguerite Applewhistle"),
                [("Applewhistle", "Marguerite Applewhistle")])
        ]
    }()
}
