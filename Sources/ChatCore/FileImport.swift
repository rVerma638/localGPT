import CryptoKit
import Foundation
#if canImport(PDFKit)
import AppKit
import ImageIO
import PDFKit
import Vision
#endif

/// Turns a chosen file into content the library can save. Runs away from the main thread.
public enum FileImport {
    public static let textByteLimit = 20 * 1024 * 1024
    public static let pdfByteLimit = 200 * 1024 * 1024
    static let extractedByteLimit = 50 * 1024 * 1024
    /// How long one file's scanned pages may take to read. Browsers give up on an upload that takes much longer.
    static let scanLimit: Duration = .seconds(40)

    public enum Content: Sendable {
        /// Short text stays a note, so digests can still use it.
        case note(KnowledgeSource)
        case document(ImportedDocument)
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable, size(Int), text, damaged, locked, scanned, picture, empty

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "This file could not be read."
            case .size(let limit): return "This file is over the \(limit / 1_048_576) MB limit for its type."
            case .text: return "This file is not text, a PDF or a photo. Other file types are not supported yet."
            case .damaged: return "This PDF is damaged and could not be opened."
            case .locked: return "This PDF needs a password. Save a copy without one and import that."
            case .scanned: return "No text could be read in this PDF."
            case .picture: return "No text could be read in this picture."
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
        if let picture = try picture(title: title, bytes: bytes) { return .document(picture) }
        guard bytes.count <= textByteLimit else { throw Failure.size(textByteLimit) }
        guard let found = TextReader.read(bytes, title: title) else { throw Failure.text }
        guard found.text.contains(where: { !$0.isWhitespace }) else { throw Failure.empty }
        if found.isOriginal, bytes.count <= KnowledgeSource.byteLimit {
            return .note(try KnowledgeSource(kind: .note, title: title, bytes: bytes))
        }
        // The original stays as it was. What is searched and cited is the text taken from it.
        let sections = found.text.textLines.enumerated().map { TextSection(number: $0 + 1, text: String($1)) }
        return .document(document(title: title, format: .text, bytes: bytes, sections: sections,
                                  length: sections.count, unread: 0))
    }

    /// The text that a saved text file's citations count the lines of.
    package static func text(of entry: LibraryEntry, in bytes: Data) -> String {
        if entry.kind == LibraryDocument.Format.text.rawValue, let found = TextReader.read(bytes, title: entry.title)?.text,
           found.textLines.count == entry.length { return found }
        // Notes, facts, and web pages that were added when they still kept their code.
        return String(decoding: bytes, as: UTF8.self)
    }

    static func document(title: String, format: LibraryDocument.Format, bytes: Data, sections: [TextSection],
                         length: Int, unread: Int) -> ImportedDocument {
        ImportedDocument(title: title, format: format, fingerprint: SHA256.hash(data: bytes).description,
                         original: bytes, length: length, unreadPages: unread,
                         passages: PassageSplitter.split(sections, unit: format == .pdf ? .page : .line))
    }

    static func pdf(title: String, bytes: Data, scanLimit: Duration = FileImport.scanLimit) throws -> ImportedDocument {
        #if canImport(PDFKit)
        guard let pdf = PDFDocument(data: bytes) else { throw Failure.damaged }
        // An empty owner password still allows reading, so only a locked file is refused.
        guard !pdf.isLocked else { throw Failure.locked }
        guard pdf.pageCount > 0 else { throw Failure.damaged }
        var sections: [TextSection] = []
        var size = 0
        let clock = ContinuousClock(), start = clock.now
        for index in 0..<pdf.pageCount {
            let text = autoreleasepool { () -> String in
                guard let page = pdf.page(at: index) else { return "" }
                let text = words(on: page).replacingOccurrences(of: "\0", with: "")
                guard !text.contains(where: { !$0.isWhitespace }), clock.now - start < scanLimit else { return text }
                return drawing(of: page, width: 2000).map(writing) ?? ""
            }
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

    /// A thumbnail keeps the page's own shape and turns it the right way up. The height is bounded for odd pages.
    private static func drawing(of page: PDFPage, width: CGFloat) -> CGImage? {
        page.thumbnail(of: CGSize(width: width, height: width * 3), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// The words in a picture, read on this Mac. Nothing leaves it.
    private static func writing(in image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static let photoTypes: Set<String> = ["public.jpeg", "public.png", "public.heic", "public.heif", "public.tiff", "org.webmproject.webp"]

    /// A photo turned the right way up and made smaller, or nothing when these bytes are no photo of a usual size.
    private static func photo(_ bytes: Data, longest: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let type = CGImageSourceGetType(source) as String?,
              photoTypes.contains(type), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              // A tiny file can claim a picture that fills the memory. Phones make up to 200 million pixels.
              width > 0, height > 0, width <= 200_000_000 / height else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(longest)
        ] as CFDictionary)
    }
    #endif

    /// A photo of a letter or a receipt is kept like a PDF of one page, so a citation shows the photo.
    private static func picture(title: String, bytes: Data) throws -> ImportedDocument? {
        #if canImport(PDFKit)
        return try autoreleasepool { () -> ImportedDocument? in
            guard let image = photo(bytes, longest: 3000) else { return nil }
            let text = writing(in: image)
            guard text.contains(where: { !$0.isWhitespace }) else { throw Failure.picture }
            return document(title: title, format: .pdf, bytes: bytes, sections: [TextSection(number: 1, text: text)], length: 1, unread: 0)
        }
        #else
        return nil
        #endif
    }

    /// A picture of one page, for browsers that can't open a PDF at a page.
    package static func picture(ofPage number: Int, in bytes: Data, width: CGFloat = 1400) -> Data? {
        #if canImport(PDFKit)
        if !bytes.starts(with: Data("%PDF-".utf8)) { return number == 1 ? photo(bytes, longest: width * 1.5).flatMap(png) : nil }
        guard let pdf = PDFDocument(data: bytes), !pdf.isLocked, let page = pdf.page(at: number - 1) else { return nil }
        return drawing(of: page, width: width).flatMap(png)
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
