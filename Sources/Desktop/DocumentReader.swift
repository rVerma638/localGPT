import ChatCore
import PDFKit
import SwiftUI

/// The passage to show when a citation or search result opens its source.
struct ReadingTarget: Identifiable, Equatable {
    let sourceID: UUID
    let ordinal: Int
    let title: String
    let place: Place
    var id: String { "\(sourceID):\(ordinal)" }

    init(_ reference: Reference) {
        sourceID = reference.sourceID
        ordinal = reference.ordinal
        title = reference.title
        place = reference.place
    }

    init(_ passage: Passage) {
        sourceID = passage.sourceID
        ordinal = passage.ordinal
        title = passage.title
        place = passage.place
    }
}

/// Opens the saved copy of a source at the cited page or lines.
struct DocumentReader: View {
    let chat: ChatModel
    let target: ReadingTarget
    @Environment(\.dismiss) private var dismiss
    @State private var passages: [Passage] = []
    @State private var pdf: PDFDocument?
    @State private var error: String?

    private var cited: Passage? { passages.first { $0.ordinal == target.ordinal } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: target.title).font(.title2.bold()).lineLimit(1)
                    Text(target.place.label).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
            if let pdf {
                if let cited {
                    GroupBox("Cited passage") {
                        ScrollView {
                            Text(verbatim: cited.text).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 110)
                    }
                }
                PDFPages(document: pdf, page: target.place.start)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(passages) { passage in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(passage.place.label).font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: passage.text).textSelection(.enabled)
                                }
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(passage.ordinal == target.ordinal ? Color.accentColor.opacity(0.14) : .clear,
                                            in: .rect(cornerRadius: 8))
                                .id(passage.ordinal)
                            }
                        }
                    }.onChange(of: passages) { reader.scrollTo(target.ordinal, anchor: .top) }
                }
            }
        }
        .padding(22).frame(width: 780, height: 720)
        .onAppear(perform: load)
    }

    private func load() {
        do {
            passages = try chat.passages(of: target.sourceID)
            guard !passages.isEmpty else { throw LibraryError.missing }
            if chat.documents.first(where: { $0.id == target.sourceID })?.format == .pdf {
                pdf = PDFDocument(data: try chat.original(of: target.sourceID))
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct PDFPages: NSViewRepresentable {
    let document: PDFDocument
    let page: Int

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        // PDFView lays out after it joins the window, so move to the page on the next pass.
        DispatchQueue.main.async {
            if let page = document.page(at: page - 1) { view.go(to: page) }
        }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
