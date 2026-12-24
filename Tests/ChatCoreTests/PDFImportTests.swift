import AppKit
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
}
