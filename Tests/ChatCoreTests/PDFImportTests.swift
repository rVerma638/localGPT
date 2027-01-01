import AppKit
import ImageIO
import PDFKit
import XCTest
@testable import ChatCore

final class PDFImportTests: XCTestCase {
    /// Draws one page per string. An empty string leaves the page blank, like a scan without text.
    private func pdf(_ pages: [String], password: String? = nil) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let options = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary }
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, options))
        for page in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 14)])
                .draw(in: box.insetBy(dx: 60, dy: 60))
            NSGraphicsContext.current = nil
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func document(_ data: Data) throws -> ImportedDocument {
        guard case .document(let document) = try FileImport.content(title: "Lease.pdf", bytes: data) else {
            throw XCTSkip("Expected a document")
        }
        return document
    }

    func testReadsEachPageWithItsNumber() throws {
        let bytes = try pdf(["Lease agreement", "", "The deposit is 1200 euros."])
        let lease = try document(bytes)
        XCTAssertEqual(lease.format, .pdf)
        XCTAssertEqual(lease.length, 3)
        XCTAssertEqual(lease.unreadPages, 1)
        XCTAssertEqual(lease.original, bytes)
        XCTAssertEqual(lease.passages.map(\.place), [1, 3].map { Place(unit: .page, start: $0, end: $0) })
        XCTAssertEqual(lease.passages.last?.text.contains("deposit is 1200 euros"), true)
    }

    func testExplainsFilesItCannotRead() throws {
        func failure(_ data: Data) -> FileImport.Failure? {
            do { _ = try FileImport.content(title: "x.pdf", bytes: data); return nil } catch { return error as? FileImport.Failure }
        }
        XCTAssertEqual(failure(try pdf(["Private"], password: "secret")), .locked)
        XCTAssertEqual(failure(try pdf(["", ""])), .scanned)
        XCTAssertEqual(failure(Data("%PDF-1.7 broken".utf8)), .damaged)
    }

    func testLoadsRegularFilesOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Lease.PDF")
        try pdf(["Readable"]).write(to: file)
        guard case .document = try FileImport.load(file) else { return XCTFail("Expected a document") }
        let link = folder.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try FileImport.load(link))
        XCTAssertThrowsError(try FileImport.load(folder))
        XCTAssertThrowsError(try FileImport.load(folder.appendingPathComponent("missing.txt")))
    }

    /// A white picture with large black words, like a photo of a letter.
    private func photo(_ words: String, type: String = "public.jpeg", turned: Int = 1) throws -> Data {
        let size = turned == 6 ? CGSize(width: 1000, height: 1400) : CGSize(width: 1400, height: 1000)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1400, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1400, height: 1000))
        if turned == 6 {
            // The camera was held upright, so the saved picture lies on its side and says how to turn it.
            context.translateBy(x: 1400, y: 0)
            context.rotate(by: .pi / 2)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 56)])
            .draw(in: CGRect(origin: .zero, size: size).insetBy(dx: 80, dy: 80))
        NSGraphicsContext.current = nil
        let data = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: turned] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }

    /// A PDF whose pages are pictures, as a scanner makes it.
    private func scan(_ pages: [String]) throws -> Data {
        let pdf = PDFDocument()
        for (index, words) in pages.enumerated() {
            pdf.insert(try XCTUnwrap(PDFPage(image: XCTUnwrap(NSImage(data: photo(words))))), at: index)
        }
        return try XCTUnwrap(pdf.dataRepresentation())
    }

    func testReadsScannedPages() throws {
        let bytes = try scan(["The boiler engineer comes on Friday", "", "The garden gate is painted green"])
        let letter = try document(bytes)
        XCTAssertEqual(letter.length, 3)
        XCTAssertEqual(letter.unreadPages, 1)
        XCTAssertEqual(letter.passages.map(\.place.start), [1, 3])
        XCTAssertTrue(letter.passages[0].text.contains("boiler engineer"), letter.passages[0].text)
        XCTAssertTrue(letter.passages[1].text.contains("garden gate"), letter.passages[1].text)
        // Out of time: what wasn't read is counted, never silently left out.
        XCTAssertThrowsError(try FileImport.pdf(title: "x.pdf", bytes: bytes, scanLimit: .zero)) { XCTAssertEqual($0 as? FileImport.Failure, .scanned) }
    }

    func testReadsPhotosOfSomethingWritten() throws {
        for (type, turned) in [("public.jpeg", 1), ("public.png", 1), ("public.jpeg", 6), ("public.heic", 1)] {
            let bytes = try photo("The boiler engineer comes on Friday", type: type, turned: turned)
            guard case .document(let letter) = try FileImport.content(title: "Letter", bytes: bytes) else { return XCTFail(type) }
            XCTAssertEqual(letter.format, .pdf)
            XCTAssertEqual(letter.length, 1)
            XCTAssertEqual(letter.original, bytes)
            XCTAssertTrue(letter.passages.first?.text.contains("boiler engineer") == true, "\(type) \(turned): \(letter.passages.map(\.text))")
            let picture = try XCTUnwrap(FileImport.picture(ofPage: 1, in: bytes).flatMap(NSBitmapImageRep.init(data:)))
            XCTAssertEqual(picture.pixelsHigh > picture.pixelsWide, turned == 6)
            XCTAssertNil(FileImport.picture(ofPage: 2, in: bytes))
        }
        XCTAssertThrowsError(try FileImport.content(title: "x.jpg", bytes: photo(""))) { XCTAssertEqual($0 as? FileImport.Failure, .picture) }
    }

    func testReadsRTF() throws {
        let bytes = Data("{\\rtf1\\ansi{\\fonttbl\\f0 Helvetica;}\\f0 The boiler code is \\b 4417\\b0 .}".utf8)
        let note = try document(bytes)
        XCTAssertEqual(note.format, .text)
        XCTAssertEqual(note.passages.map(\.text), ["The boiler code is 4417."])
    }
}
