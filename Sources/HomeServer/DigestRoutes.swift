import ChatCore
import Foundation
import Hummingbird

/// Digests a person saves, when they run, and what they found.
extension HomeServer {
    /// Looks every few seconds rather than sleeping until the next run, because the Mac can sleep and its clock can change.
    func runSchedules() async {
        try? store.endInterruptedTaskRuns()
        while !Task.isCancelled {
            var failed = false
            do { try store.runDue() } catch { failed = true }
            // Trouble with digests must not hold up the questions.
            do { try await runDueTasks() } catch { failed = true }
            pulse.looked(failed: failed)
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private struct DigestView: Encodable {
        let id: UUID
        let name: String
        let files: [FileView]
        /// Files that were removed.
        let missing: Int
    }

    private struct ScheduleView: Encodable {
        let id: UUID
        let name: String
        let timing: Timing
        let state: DigestSchedule.State
        let next: Date?
        /// It came from localGPT.app, which may still run it, so it can't be turned on here yet.
        let awaitsHandoff: Bool
    }

    private struct Line: Encodable {
        let source: UUID
        let line: Int
        /// Missing when the file was removed or changed since.
        let title: String?
        let text: String?
        let ordinal: Int?
    }

    private struct RunView: Encodable {
        let id: Int
        let name: String
        let due: Date
        let zone: String?
        let finished: Date
        let scheduled: Bool
        let problem: String
        let lines: [Line]
    }

    private struct Overview: Encodable {
        let digests: [DigestView]
        let schedules: [ScheduleView]
        let runs: [RunView]
        /// What a new digest can cover.
        let files: [FileView]
    }

    /// How a page describes a schedule.
    private struct Timing: Encodable {
        enum Frequency: String, Codable { case once, daily, weekly, soon }

        let frequency: Frequency
        var at: Date?
        /// Sunday is 1.
        var weekday: Int?
        var hour: Int?
        var minute: Int?
        let zone: String

        init(frequency: Frequency, at: Date?, weekday: Int?, hour: Int?, minute: Int?, zone: String) {
            (self.frequency, self.at, self.weekday, self.hour, self.minute, self.zone) = (frequency, at, weekday, hour, minute, zone)
        }

        init(_ timing: ScheduleTiming) {
            zone = timing.zoneID
            switch timing {
            case .once(let at, _): (frequency, self.at) = (.once, at)
            case .daily(let hour, let minute, _): (frequency, self.hour, self.minute) = (.daily, hour, minute)
            case .weekly(let day, let hour, let minute, _): (frequency, weekday, self.hour, self.minute) = (.weekly, day, hour, minute)
            }
        }

        func timing(now: Date) throws -> ScheduleTiming {
            let problem = HomeError.invalid("Choose when the digest should run.")
            guard TimeZone(identifier: zone) != nil else { throw problem }
            switch frequency {
            case .soon: return .once(at: Date(timeIntervalSince1970: (now.timeIntervalSince1970 + 20).rounded()), zoneID: zone)
            case .once:
                guard let at, at.timeIntervalSince(now) < 5 * 366 * 86_400 else { throw problem }
                return .once(at: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded()), zoneID: zone)
            case .daily, .weekly:
                guard let hour, let minute, (0...23).contains(hour), (0...59).contains(minute) else { throw problem }
                if frequency == .daily { return .daily(hour: hour, minute: minute, zoneID: zone) }
                guard let weekday, (1...7).contains(weekday) else { throw problem }
                return .weekly(weekday: weekday, hour: hour, minute: minute, zoneID: zone)
            }
        }
    }

    func overview(_ person: Account, now: Date = Date()) throws -> Response {
        let shelves = try [(try store.library(of: person.id), false), (try store.library(of: nil), true)].map { ($0.0, $0.1, try $0.0.entries()) }
        let files = shelves.flatMap { shelf in shelf.2.map { FileView(entry: $0, shared: shelf.1) } }
        let digests = try store.digests(of: person.id)
        let names = Dictionary(uniqueKeysWithValues: digests.map { ($0.id, $0.name) })
        // Each text is read and split once, however many results quote it.
        var texts: [UUID: (source: KnowledgeSource, lines: [Substring], library: Library)] = [:]
        func line(_ match: KnowledgeMatch) throws -> Line {
            if texts[match.sourceID] == nil,
               let shelf = shelves.first(where: { $0.2.contains { $0.id == match.sourceID } }),
               let entry = shelf.2.first(where: { $0.id == match.sourceID }) {
                let source = KnowledgeSource(id: entry.id, kind: .note, title: entry.title, text: String(decoding: try shelf.0.original(of: entry.id), as: UTF8.self),
                                             fingerprint: entry.fingerprint, length: entry.length)
                texts[entry.id] = (source, source.lines, shelf.0)
            }
            guard let found = texts[match.sourceID], found.source.fingerprint == match.fingerprint,
                  found.lines.indices.contains(match.line - 1) else {
                return Line(source: match.sourceID, line: match.line, title: nil, text: nil, ordinal: nil)
            }
            return Line(source: match.sourceID, line: match.line, title: found.source.title, text: String(found.lines[match.line - 1].prefix(1000)),
                        ordinal: try found.library.ordinal(of: match.sourceID, line: match.line))
        }
        let waiting = try store.db.locked { try store.awaitingHandoff(of: person.id) }
        return try Self.json(Overview(
            digests: digests.map { digest in
                let found = files.filter { digest.files.contains($0.entry.id) }
                return DigestView(id: digest.id, name: digest.name, files: found, missing: digest.files.count - found.count)
            },
            schedules: try store.schedules(of: person.id).map {
                ScheduleView(id: $0.id, name: names[$0.digest] ?? "", timing: Timing($0.timing), state: $0.state, next: $0.next(now: now), awaitsHandoff: waiting.contains($0.id))
            },
            runs: try store.runs(of: person.id).prefix(30).map {
                RunView(id: $0.id, name: $0.name, due: $0.due, zone: $0.zone, finished: $0.finished, scheduled: $0.scheduled, problem: $0.problem,
                        lines: try $0.citations.map(line))
            },
            files: files.filter { HomeStore.canDigest($0.entry) }))
    }

    func addDigests(to router: Router<BasicRequestContext>) {
        router.get("/api/digests") { request, _ in try self.overview(try self.reader(request)) }

        struct DigestForm: Decodable {
            let name: String
            let files: [UUID]
        }
        @Sendable func checked(_ form: DigestForm, for person: Account) throws -> (name: String, files: [UUID]) {
            let name = try ProviderRules.name(form.name)
            guard (1...DigestContent.sourceLimit).contains(form.files.count), Set(form.files).count == form.files.count else {
                throw HomeError.invalid("Choose up to \(DigestContent.sourceLimit) texts.")
            }
            let found = try self.files(form.files, for: person)
            guard found.count == form.files.count, found.allSatisfy({ HomeStore.canDigest($0.entry) }) else {
                throw HomeError.missing("One of these texts can’t be used. Reload the page and choose again.")
            }
            return (name, form.files)
        }
        router.post("/api/digests") { request, _ in
            let form = try await Self.body(DigestForm.self, request)
            let person = try self.reader(request)
            let (name, files) = try checked(form, for: person)
            try self.store.addDigest(name, files: files, for: person.id)
            return try self.overview(person)
        }
        router.put("/api/digests/:id") { request, context in
            let form = try await Self.body(DigestForm.self, request)
            let person = try self.reader(request)
            let (name, files) = try checked(form, for: person)
            try self.store.changeDigest(try Self.id(context), name: name, files: files, of: person.id)
            return try self.overview(person)
        }
        router.delete("/api/digests/:id") { request, context in
            let person = try self.reader(request)
            try self.store.deleteDigest(try Self.id(context), of: person.id)
            return try self.overview(person)
        }
        router.post("/api/digests/:id/run") { request, context in
            let person = try self.reader(request)
            try self.store.runNow(try Self.id(context), for: person.id)
            return try self.overview(person)
        }
        router.post("/api/digests/:id/schedules") { request, context in
            let decoded = try await Self.body(TimingForm.self, request)
            let person = try self.reader(request), now = Date()
            try self.store.addSchedule(try decoded.value.timing(now: now), for: try Self.id(context), of: person.id, now: now)
            return try self.overview(person)
        }

        struct Change: Decodable { let active: Bool }
        router.patch("/api/schedules/:id") { request, context in
            let form = try await Self.body(Change.self, request)
            let person = try self.reader(request)
            try self.store.setSchedule(try Self.id(context), active: form.active, of: person.id)
            return try self.overview(person)
        }
        router.delete("/api/schedules/:id") { request, context in
            let person = try self.reader(request)
            try self.store.deleteSchedule(try Self.id(context), of: person.id)
            return try self.overview(person)
        }
        router.delete("/api/runs/:run") { request, context in
            let person = try self.reader(request)
            try self.store.deleteRun(context.parameters.get("run").flatMap { Int($0) } ?? 0, of: person.id)
            return try self.overview(person)
        }
    }

    /// Dates arrive as seconds, which every browser writes the same way.
    private struct TimingForm: Decodable {
        let value: Timing

        private enum Keys: String, CodingKey { case frequency, at, weekday, hour, minute, zone }

        init(from decoder: Decoder) throws {
            let form = try decoder.container(keyedBy: Keys.self)
            value = Timing(frequency: try form.decode(Timing.Frequency.self, forKey: .frequency),
                           at: try form.decodeIfPresent(Double.self, forKey: .at).map(Date.init(timeIntervalSince1970:)),
                           weekday: try form.decodeIfPresent(Int.self, forKey: .weekday), hour: try form.decodeIfPresent(Int.self, forKey: .hour),
                           minute: try form.decodeIfPresent(Int.self, forKey: .minute), zone: try form.decode(String.self, forKey: .zone))
        }
    }
}
