import AppKit
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Desktop

final class ScreenTests: XCTestCase {
    @MainActor private func shot<V: View>(_ name: String, _ size: CGSize, _ view: V, then: () -> Void = {}) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1)); then(); try await Task.sleep(for: .seconds(2))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let text = png.base64EncodedString()
        print("SHOT-BEGIN \(name)")
        var i = text.startIndex
        while i < text.endIndex { let j = text.index(i, offsetBy: 4000, limitedBy: text.endIndex) ?? text.endIndex; print("SHOT " + text[i..<j]); i = j }
        print("SHOT-END")
        window.close()
    }
    private func pdf(_ pages: [String]) throws -> Data {
        let data = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for p in pages { c.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            NSAttributedString(string: p, attributes: [.font: NSFont.systemFont(ofSize: 16)]).draw(in: box.insetBy(dx: 60, dy: 60)); NSGraphicsContext.current = nil; c.endPDFPage() }
        c.closePDF(); return data as Data
    }
    @MainActor func testScreens() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lease = dir.appendingPathComponent("Sample lease.pdf"), note = dir.appendingPathComponent("Moving checklist.md"), bad = dir.appendingPathComponent("Holiday photo.png")
        try pdf(["Sample lease agreement\n\nRent is 900 euros per month.", "Deposit\n\nThe deposit is 1200 euros, returned within 30 days.", ""]).write(to: lease)
        try Data("# Moving\n- [ ] Pay the deposit\n- [ ] Order boxes".utf8).write(to: note)
        try Data([0x89, 0x50, 0, 1]).write(to: bad)
        let store = MemoryStore(); store.nvidia = "nvapi-fixture"
        let chat = ChatModel(launch: { try $0.ticket.publish(.answer("The deposit is 1200 euros, and it is returned within 30 days [S1]. It is also on your checklist [S2]. Pets are not mentioned [S8].")) }, isolated: true, makeStore: { store })
        _ = await chat.importFiles([lease, note, bad])
        chat.assistantMode = .nvidia
        try await shot("knowledge", CGSize(width: 700, height: 680), KnowledgeView(chat: chat))
        let ids = chat.libraryIDs
        let home = { HomeWorkspace(chat: chat, panel: .constant(nil), deletion: .constant(nil), newChat: UUID()) }
        try await shot("new-chat", CGSize(width: 1210, height: 760), home()) { chat.filesToAsk = ids }
        XCTAssertNotNil(chat.askAssistant("How much is the deposit?", including: .library(ids)), chat.error ?? "")
        chat.reconcile()
        try await shot("answer", CGSize(width: 1210, height: 760), home()) { chat.filesToAsk = ids }
        let doc = try XCTUnwrap(chat.documents.first)
        let hit = try XCTUnwrap(chat.passages(of: doc.id).last)
        try await shot("reader", CGSize(width: 780, height: 720), DocumentReader(chat: chat, target: ReadingTarget(hit)))
    }
}
