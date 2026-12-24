import ChatCore
import CryptoKit
import Darwin
import Foundation

struct DigestReport: Codable, Identifiable, Equatable {
    let due: Date
    let citations: [KnowledgeMatch]
    var id: Date { due }
}

struct DigestAction: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let sourceIDs: Set<UUID>
}

struct DigestTicket: Identifiable, Codable, Sendable {
    let id: UUID
    let timing: ScheduleTiming
    let action: DigestAction
    let first: Date
    private let created: Date
    var sourceIDs: Set<UUID> { action.sourceIDs }
    private let isolated: Bool
    private let secret: Data

    init(action: DigestAction, timing: ScheduleTiming, first: Date, isolated: Bool) {
        id = UUID()
        self.action = action
        self.timing = timing
        self.first = first
        created = Date()
        self.isolated = isolated
        secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, action, timing, first, created, isolated, secret
    }

    private struct Legacy: Decodable {
        struct Week: Decodable {
            let weekday: Int
            let hour: Int
            let minute: Int
            let zoneID: String
        }
        let week: Week
        let sourceIDs: Set<UUID>
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        first = try values.decode(Date.self, forKey: .first)
        created = try values.decode(Date.self, forKey: .created)
        isolated = try values.decode(Bool.self, forKey: .isolated)
        secret = try values.decode(Data.self, forKey: .secret)
        if values.contains(.timing) {
            timing = try values.decode(ScheduleTiming.self, forKey: .timing)
            action = try values.decode(DigestAction.self, forKey: .action)
        } else {
            let legacy = try Legacy(from: decoder)
            timing = .weekly(weekday: legacy.week.weekday, hour: legacy.week.hour,
                             minute: legacy.week.minute, zoneID: legacy.week.zoneID)
            action = DigestAction(id: id, name: "Digest", sourceIDs: legacy.sourceIDs)
        }
    }

    func nextRun(now: Date, latest: Date?) -> Date? {
        timing.pending(first: first, after: latest, now: now, grace: DigestRequest.grace)
    }

    var directory: URL {
        JobTicket.storageRoot(isolated: isolated).appendingPathComponent("Digests/" + id.uuidString, isDirectory: true)
    }

    private func path(_ name: String) -> URL { directory.appendingPathComponent(name) }
    private var stopped: URL { path("stopped") }
    var isStopped: Bool { FileManager.default.fileExists(atPath: stopped.path) }

    enum Status { case starting, running, stopped, inactive }

    var status: Status {
        (try? withControl {
            if isStopped { return .stopped }
            let fd = open(path("worker").path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { return .inactive }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) < 0 {
                return errno == EWOULDBLOCK ? .running : .inactive
            }
            let claimed = FileManager.default.fileExists(atPath: path("claimed").path)
            return claimed || Date().timeIntervalSince(created) >= 10 ? .inactive : .starting
        }) ?? .inactive
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        for name in ["control", "worker"] {
            try Data().write(to: path(name), options: .withoutOverwriting)
        }
    }

    func acquireWorker() throws -> Int32 {
        let fd = open(path("worker").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        do {
            try withControl {
                guard !isStopped, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CancellationError() }
                // Claim once for the lifetime of the schedule, including after an uncertain exit.
                try Data().write(to: path("claimed"), options: .withoutOverwriting)
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func withControl<T>(_ body: () throws -> T) throws -> T {
        let fd = open(path("control").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return try body()
    }

    func stop() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try withControl { try Data().write(to: stopped, options: .atomic) }
    }

    private func binding(_ name: String) -> Data { Data("localGPT/digest/v1/\(id)/\(name)".utf8) }

    func publish(_ report: DigestReport) throws {
        let name = String(report.due.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + ".receipt"
        let payload = try JSONEncoder().encode(report)
        let key = SymmetricKey(data: secret)
        guard let sealed = try AES.GCM.seal(payload, using: key, authenticating: binding(name)).combined
        else { throw CocoaError(.fileWriteUnknown) }

        try withControl {
            guard !isStopped else { throw CancellationError() }
            let temporary = path(UUID().uuidString)
            try sealed.write(to: temporary, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temporary) }
            if link(temporary.path, path(name).path) != 0, errno != EEXIST {
                throw CocoaError(.fileWriteUnknown)
            }
            // Keep eight results per schedule. The only worker advances its cursor
            // after every eligible slot and never returns to an earlier slot.
            for old in try receiptFiles().dropFirst(8) {
                try? FileManager.default.removeItem(at: old.url)
            }
        }
    }

    private func receiptFiles() throws -> [(url: URL, date: Date)] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .compactMap { url -> (url: URL, date: Date)? in
                guard url.pathExtension == "receipt",
                      let bits = UInt64(url.deletingPathExtension().lastPathComponent, radix: 16) else { return nil }
                let seconds = Double(bitPattern: bits)
                guard seconds.isFinite else { return nil }
                return (url, Date(timeIntervalSinceReferenceDate: seconds))
            }.sorted { $0.date > $1.date }
    }

    func reports() throws -> [DigestReport] {
        try withControl {
            try receiptFiles().prefix(8).map { file in
                let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file.url))
                let data = try AES.GCM.open(box, using: SymmetricKey(data: secret),
                                           authenticating: binding(file.url.lastPathComponent))
                let report = try JSONDecoder().decode(DigestReport.self, from: data)
                guard report.due == file.date, report.citations.allSatisfy({ sourceIDs.contains($0.sourceID) })
                else { throw CocoaError(.fileReadCorruptFile) }
                return report
            }
        }
    }

    func cleanUp() {
        let retired = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard rename(directory.path, retired.path) == 0 else { return }
        try? FileManager.default.removeItem(at: retired)
    }
}

struct DigestRequest: Codable, Sendable {
    let ticket: DigestTicket
    let notes: [KnowledgeSource]

    static let grace: TimeInterval = 3600

    static func run() async {
        let limit = 2 * 1024 * 1024
        var data = Data()
        do {
            while data.count <= limit,
                  let chunk = try FileHandle.standardInput.read(upToCount: limit + 1 - data.count),
                  !chunk.isEmpty {
                data.append(chunk)
            }
        } catch { return }
        guard data.count <= limit, let request = try? JSONDecoder().decode(Self.self, from: data) else { return }
        await request.execute()
    }

    func execute() async {
        guard (1...DigestContent.sourceLimit).contains(notes.count),
              Set(notes.map(\.id)) == ticket.sourceIDs,
              notes.allSatisfy({ $0.kind == .note }),
              let fd = try? ticket.acquireWorker() else { return }
        defer { close(fd) }

        var processed: Date?
        while !Task.isCancelled, !ticket.isStopped,
              FileManager.default.fileExists(atPath: ticket.directory.path) {
            let now = Date()
            guard let due = ticket.nextRun(now: now, latest: processed) else { return }
            if due > now {
                do { try await Task.sleep(for: .seconds(min(10, due.timeIntervalSince(now)))) }
                catch { return }
                continue
            }
            let citations = DigestContent.citations(from: notes, scope: ticket.sourceIDs)
            do { try ticket.publish(DigestReport(due: due, citations: citations)) }
            catch { return }
            processed = due
        }
    }
}
