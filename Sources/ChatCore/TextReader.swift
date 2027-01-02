import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// Takes the text out of files that are text in another form: older encodings, saved web pages and RTF.
enum TextReader {
    /// `isOriginal` is true when the text is the file itself, byte for byte.
    static func read(_ bytes: Data, title: String) -> (text: String, isOriginal: Bool)? {
        guard let (text, isUTF8) = decode(bytes) else { return nil }
        let start = text.prefix(200).drop { $0.isWhitespace || $0 == "\u{feff}" }.lowercased()
        if start.hasPrefix("{\\rtf") { return rtf(bytes).map { ($0, false) } }
        let ending = title.lowercased().split(separator: ".").last ?? ""
        if ["html", "htm", "xhtml"].contains(ending) || start.hasPrefix("<!doctype html") || start.hasPrefix("<html") {
            return (page(text), false)
        }
        return (text, isUTF8)
    }

    private static func decode(_ bytes: Data) -> (String, isUTF8: Bool)? {
        if let text = String(data: bytes, encoding: .utf8) { return text.contains("\0") ? nil : (text, true) }
        if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
            guard bytes.count > 2, bytes.count.isMultiple(of: 2), let text = String(data: bytes, encoding: .utf16),
                  !text.contains("\0") else { return nil }
            return (text, false)
        }
        // Older Windows text in Western European languages. Any bytes could be that, so what is mostly letters from
        // another alphabet, or holds control characters, is refused instead of turned into nonsense.
        var other = 0
        for byte in bytes {
            if byte < 0x20, ![0x09, 0x0a, 0x0c, 0x0d].contains(byte) { return nil }
            if [0x7f, 0x81, 0x8d, 0x8f, 0x90, 0x9d].contains(byte) { return nil }
            if byte >= 0x80 { other += 1 }
        }
        guard other * 4 <= bytes.count, let text = String(data: bytes, encoding: .windowsCP1252) else { return nil }
        return (text, false)
    }

    private static func rtf(_ bytes: Data) -> String? {
        #if canImport(AppKit)
        return try? NSAttributedString(data: bytes, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            .string.replacingOccurrences(of: "\0", with: "")
        #else
        return nil
        #endif
    }

    private static let hidden: Set<String> = ["script", "style", "template", "noscript", "svg"]
    private static let breaks: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt", "figcaption", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "option", "p", "pre", "section", "table", "title", "tr", "ul"
    ]

    /// The words of a web page, one block to a line. Nothing in the page is run or loaded.
    static func page(_ text: String) -> String {
        let bytes = Array(text.utf8), count = bytes.count
        var out: [UInt8] = [], at = 0
        out.reserveCapacity(count / 2)
        func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7a }
        func add(_ byte: UInt8) {
            guard [0x20, 0x09, 0x0a, 0x0c, 0x0d].contains(byte) else { out.append(byte); return }
            if let last = out.last, last != 0x20, last != 0x0a { out.append(0x20) }
        }
        func endLine() {
            if out.last == 0x20 { out.removeLast() }
            if let last = out.last, last != 0x0a { out.append(0x0a) }
        }
        func find(_ mark: String, from start: Int) -> Int {
            let mark = Array(mark.utf8)
            var place = start
            while place + mark.count <= count {
                if mark.indices.allSatisfy({ bytes[place + $0] == mark[$0] || (isLetter(mark[$0]) && bytes[place + $0] | 0x20 == mark[$0]) }) { return place }
                place += 1
            }
            return count
        }
        while at < count {
            let byte = bytes[at], next = at + 1 < count ? bytes[at + 1] : 0
            if byte == 0x26, let (letters, length) = entity(bytes[at..<min(count, at + 12)]) {
                letters.utf8.forEach(add)
                at += length
            } else if byte == 0x3c, next == 0x21, bytes[at...].starts(with: "<!--".utf8) {
                at = min(count, find("-->", from: at + 4) + 3)
            } else if byte == 0x3c, isLetter(next) || next == 0x2f || next == 0x21 || next == 0x3f {
                let closes = next == 0x2f
                var end = at + (closes ? 2 : 1)
                let first = end
                while end < count, isLetter(bytes[end]) || (0x30...0x39).contains(bytes[end]) { end += 1 }
                let name = String(decoding: bytes[first..<end], as: UTF8.self).lowercased()
                // A > inside quotes belongs to an attribute.
                var quote: UInt8 = 0
                while end < count, quote != 0 || bytes[end] != 0x3e {
                    if quote != 0 { if bytes[end] == quote { quote = 0 } } else if bytes[end] == 0x22 || bytes[end] == 0x27 { quote = bytes[end] }
                    end += 1
                }
                let closesItself = end < count && bytes[end - 1] == 0x2f
                at = min(count, end + 1)
                if !closes, !closesItself, hidden.contains(name) { at = find("</" + name, from: at) }
                if breaks.contains(name) { endLine() } else if name == "td" || name == "th" { add(0x20) }
            } else {
                add(byte)
                at += 1
            }
        }
        endLine()
        return String(decoding: out, as: UTF8.self)
    }

    private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "euro": "€", "pound": "£",
                                "copy": "©", "deg": "°", "ndash": "–", "mdash": "—", "hellip": "…", "bull": "•", "middot": "·",
                                "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä",
                                "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "agrave": "à", "ccedil": "ç", "ntilde": "ñ"]

    private static func entity(_ bytes: ArraySlice<UInt8>) -> (String, Int)? {
        guard let end = bytes.firstIndex(of: 0x3b) else { return nil }
        let name = String(decoding: bytes[(bytes.startIndex + 1)..<end], as: UTF8.self), length = end - bytes.startIndex + 1
        if let known = names[name] { return (known, length) }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let number = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        guard let number, number != 0, let letter = Unicode.Scalar(number) else { return nil }
        return (number == 0xa0 ? " " : String(Character(letter)), length)
    }
}
