import CryptoKit
import Foundation
#if canImport(PDFKit)
import AppKit
import PDFKit
#endif

/// Turns a chosen file into content the library can save. Runs away from the main thread.
public enum FileImport {
    public static let textByteLimit = 20 * 1024 * 1024
    public static let pdfByteLimit = 200 * 1024 * 1024
    static let extractedByteLimit = 50 * 1024 * 1024

    public enum Content: Sendable {
        /// Short text stays a note, so digests can still use it.
        case note(KnowledgeSource)
        case document(ImportedDocument)
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable, size(Int), text, damaged, locked, scanned, empty

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "This file could not be read."
            case .size(let limit): return "This file is over the \(limit / 1_048_576) MB limit for its type."
            case .text: return "This file is not UTF-8 text or a PDF. Other file types are not supported yet."
            case .damaged: return "This PDF is damaged and could not be opened."
            case .locked: return "This PDF needs a password. Save a copy without one and import that."
            case .scanned: return "This PDF has no readable text. Scanned pages are not supported yet."
            case .empty: return "This file has no text."
            }
        }
    }

    public static func load(_ url: URL) throws -> Content {
        let isPDF = url.pathExtension.lowercased() == "pdf"
        let bytes = try read(url, limit: isPDF ? pdfByteLimit : textByteLimit)
        return try content(title: url.lastPathComponent, bytes: bytes)
    }

    package static func content(title: String, bytes: Data) throws -> Content {
        if bytes.starts(with: Data("%PDF-".utf8)) { return .document(try pdf(title: title, bytes: bytes)) }
        guard bytes.count <= textByteLimit else { throw Failure.size(textByteLimit) }
        guard let text = String(data: bytes, encoding: .utf8), !text.contains("\0") else { throw Failure.text }
        guard text.contains(where: { !$0.isWhitespace }) else { throw Failure.empty }
        if bytes.count <= KnowledgeSource.byteLimit {
            return .note(try KnowledgeSource(kind: .note, title: title, bytes: bytes))
        }
        let sections = text.textLines.enumerated().map { TextSection(number: $0 + 1, text: String($1)) }
        return .document(document(title: title, format: .text, bytes: bytes, sections: sections,
                                  length: sections.count, unread: 0))
    }

    static func document(title: String, format: LibraryDocument.Format, bytes: Data, sections: [TextSection],
                         length: Int, unread: Int) -> ImportedDocument {
        ImportedDocument(title: title, format: format, fingerprint: SHA256.hash(data: bytes).description,
                         original: bytes, length: length, unreadPages: unread,
                         passages: PassageSplitter.split(sections, unit: format == .pdf ? .page : .line))
    }

    private static func pdf(title: String, bytes: Data) throws -> ImportedDocument {
        #if canImport(PDFKit)
        guard let pdf = PDFDocument(data: bytes) else { throw Failure.damaged }
        // An empty owner password still allows reading, so only a locked file is refused.
        guard !pdf.isLocked else { throw Failure.locked }
        guard pdf.pageCount > 0 else { throw Failure.damaged }
        var sections: [TextSection] = []
        var size = 0
        for index in 0..<pdf.pageCount {
            let text = autoreleasepool { pdf.page(at: index).map(words) ?? "" }.replacingOccurrences(of: "\0", with: "")
            guard text.contains(where: { !$0.isWhitespace }) else { continue }
            size += text.utf8.count
            guard size <= extractedByteLimit else { throw Failure.size(extractedByteLimit) }
            sections.append(TextSection(number: index + 1, text: text))
        }
        guard !sections.isEmpty else { throw Failure.scanned }
        return document(title: title, format: .pdf, bytes: bytes, sections: sections,
                        length: pdf.pageCount, unread: pdf.pageCount - sections.count)
        #else
        throw Failure.text
        #endif
    }

    #if canImport(PDFKit)
    /// A page's text, then what was typed into its form fields. PDFKit leaves those out of the page's own text.
    private static func words(on page: PDFPage) -> String {
        let text = page.string ?? ""
        let typed = page.annotations.compactMap { field -> String? in
            guard field.widgetFieldType == .text, field.shouldDisplay, !field.isPasswordField,
                  let value = field.widgetStringValue, !text.contains(value) else { return nil }
            return value
        }
        return ([text] + typed).joined(separator: "\n")
    }
    #endif

    /// A picture of one page, for browsers that can't open a PDF at a page.
    package static func picture(ofPage number: Int, in bytes: Data, width: CGFloat = 1400) -> Data? {
        #if canImport(PDFKit)
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked, let page = pdf.page(at: number - 1) else { return nil }
        // A thumbnail keeps the page's own shape and turns it the right way up. The height is bounded for odd pages.
        let picture = page.thumbnail(of: CGSize(width: width, height: width * 3), for: .cropBox)
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw Failure.unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.unreadable }
        guard info.st_size <= limit else { throw Failure.size(limit) }
        // Read in bounded chunks. A short read does not necessarily mean EOF.
        var bytes = Data()
        while bytes.count <= limit, let chunk = try file.read(upToCount: min(1 << 20, limit + 1 - bytes.count)),
              !chunk.isEmpty {
            bytes.append(chunk)
        }
        guard bytes.count <= limit else { throw Failure.size(limit) }
        return bytes
    }
}
