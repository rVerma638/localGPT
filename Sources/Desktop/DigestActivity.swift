import SwiftUI

struct DigestActivity: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot = ActivitySnapshot()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Activity").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if snapshot.reportError {
                Text("Some saved results could not be verified.").foregroundStyle(.orange)
            }
            if snapshot.reports.isEmpty {
                ContentUnavailableView("No completed runs", systemImage: "clock",
                                       description: Text("Digest results will appear here."))
            }
            reports
        }
        .padding(22)
        .frame(width: 640, height: 560)
        .task {
            while !Task.isCancelled {
                snapshot = .read(chat)
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    private var reports: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(snapshot.reports) { entry in
                    let report = entry.report
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: entry.ticket.action.name).font(.headline)
                        Text("Completed · Scheduled for " + report.due.formatted(.dateTime.month().day().hour().minute().second()) + " · Offline")
                            .font(.caption).foregroundStyle(.secondary)
                        let scope = entry.ticket.sourceIDs
                        if report.citations.isEmpty {
                            Text("No open checklist items or excerpts found.").foregroundStyle(.secondary)
                        }
                        ForEach(report.citations) { citation in
                            if let source = chat.sources.first(where: { $0.id == citation.sourceID }),
                               let quote = citation.resolve(in: chat.sources, scope: scope) {
                                Text(verbatim: "\(source.title) · Line \(citation.line)").font(.caption.bold())
                                Text(verbatim: quote).textSelection(.enabled)
                            } else {
                                Text("Source no longer available.").foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

struct ActivityReport: Identifiable {
    let ticket: DigestTicket
    let report: DigestReport
    var id: String { "\(ticket.id)/\(report.due.timeIntervalSinceReferenceDate)" }
}

struct ActivitySnapshot {
    var reports: [ActivityReport] = []
    var reportError = false
    var latest: Date?
    var currentError = false

    @MainActor static func read(_ chat: ChatModel) -> Self {
        guard let ticket = chat.digest else {
            return Self()
        }
        var updated = Self()
        for saved in [ticket] + chat.previousDigests {
            do { updated.reports += try saved.reports().map { ActivityReport(ticket: saved, report: $0) } }
            catch {
                updated.reportError = true
                if saved.id == ticket.id { updated.currentError = true }
            }
        }
        updated.reports.sort { $0.report.due > $1.report.due }
        updated.latest = updated.reports.first { $0.ticket.id == ticket.id }?.report.due
        updated.reports = Array(updated.reports.prefix(8))
        return updated
    }

}
