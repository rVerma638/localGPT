import ChatCore
import Foundation
import Hummingbird

/// Remembers when the scheduler last looked for something to do.
final class SchedulerPulse: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (at: Date, failed: Bool)?

    func looked(failed: Bool, now: Date = Date()) { lock.withLock { last = (now, failed) } }
    var look: (at: Date, failed: Bool)? { lock.withLock { last } }
}

/// How the home is doing, for someone who helps with a problem. It holds only numbers, dates, yes or no, and words from
/// the lists below. Nothing a person typed can get in, because no field here could hold it.
struct Diagnostics: Encodable, Equatable {
    struct Service: Encodable, Equatable {
        /// The build number of the app, or 0 when it isn't a number.
        let build: Int
        let macOS: [Int]
        let processor: Processor
        let runningMinutes: Int
        let repliesInProgress: Int
    }

    enum Processor: String, Encodable { case appleSilicon, intel, other }

    struct Storage: Encodable, Equatable {
        enum Space: String, Encodable { case enough, low, unknown }

        /// The version of the accounts database.
        let version: Int
        let databases: Int
        let megabytes: Int
        /// Folders with chats or files that were found without an owner.
        let setAside: Int
        /// Low is under 5 GB.
        let space: Space
    }

    struct Provider: Encodable, Equatable {
        let kind: HomeServer.ProviderKind
        let problem: ProviderHealth.Problem?
        let modelsOn: Int
        /// Whole days since a model last answered. Nil when none has.
        let daysSinceReply: Int?
    }

    struct Backup: Encodable, Equatable {
        enum Freshness: String, Encodable {
            /// Recent is up to 7 days old, and old is more than 30.
            case never, recent, aging, old
        }

        let hasCode: Bool
        let last: Date?
        let freshness: Freshness

        init(hasCode: Bool, last: Date?, now: Date) {
            (self.hasCode, self.last) = (hasCode, last)
            let days = last.map { now.timeIntervalSince($0) / 86_400 }
            freshness = days.map { $0 <= 7 ? .recent : $0 <= 30 ? .aging : .old } ?? .never
        }
    }

    struct Scheduler: Encodable, Equatable {
        enum State: String, Encodable {
            /// It looks every few seconds. Stalled is more than a minute without a look.
            case notStarted, working, failing, stalled
        }

        let state: State
        let lastLook: Date?
        let active: Int
        let paused: Int
        let failed: Int
        /// Active and more than a minute late.
        let overdue: Int
        /// In the last 7 days.
        let runs: Int
        let runsWithProblem: Int

        static func state(_ look: (at: Date, failed: Bool)?, now: Date) -> State {
            guard let look else { return .notStarted }
            return now.timeIntervalSince(look.at) > 60 ? .stalled : look.failed ? .failing : .working
        }
    }

    let made: Date
    let service: Service
    let storage: Storage
    let providers: [Provider]
    let backup: Backup
    let scheduler: Scheduler

    /// The words to save or pass on. A page shows exactly these first.
    var text: String {
        func date(_ date: Date?) -> String { date.map { $0.ISO8601Format() } ?? "never" }
        func yes(_ value: Bool) -> String { value ? "yes" : "no" }
        return ([
            "localGPT Home diagnostics", "Made: \(date(made))",
            "Numbers and states only. It holds no names, addresses, keys, chats or files, and Home sends it nowhere.", "",
            "Service", "  Build: \(service.build)", "  macOS: \(service.macOS.map(String.init).joined(separator: "."))", "  Processor: \(service.processor.rawValue)",
            "  Running: \(service.runningMinutes) minutes", "  Replies in progress: \(service.repliesInProgress)", "",
            "Storage", "  Version: \(storage.version)", "  Databases: \(storage.databases), \(storage.megabytes) MB", "  Set aside: \(storage.setAside)", "  Free space: \(storage.space.rawValue)", "",
            "Providers: \(providers.count)"
        ] + providers.enumerated().map { index, provider in
            "  \(index + 1): \(provider.kind.rawValue), \(provider.modelsOn) models on, problem \(provider.problem?.rawValue ?? "none"), last reply "
                + (provider.daysSinceReply.map { "\($0) days ago" } ?? "never")
        } + [
            "", "Backup", "  Code made: \(yes(backup.hasCode))", "  Last: \(date(backup.last))", "  Freshness: \(backup.freshness.rawValue)", "",
            "Scheduler", "  State: \(scheduler.state.rawValue)", "  Last look: \(date(scheduler.lastLook))",
            "  Schedules: \(scheduler.active) active, \(scheduler.paused) paused, \(scheduler.failed) failed, \(scheduler.overdue) overdue",
            "  Runs in 7 days: \(scheduler.runs), with a problem \(scheduler.runsWithProblem)"
        ]).joined(separator: "\n") + "\n"
    }
}

extension HomeStore {
    /// Counts for the diagnostics. No name, text or address is read.
    func scheduleCounts(now: Date) throws -> (states: [DigestSchedule.State: Int], overdue: Int, runs: Int, problems: Int) {
        try db.locked {
            let states = try db.rows("SELECT state, count(*) FROM schedule GROUP BY state") { (DigestSchedule.State(rawValue: $0.text(0)), $0.int(1)) }
            let since = CipherDatabase.Value.int(Int(now.timeIntervalSince1970) - 7 * 86_400)
            let runs = try db.rows("SELECT count(*), coalesce(sum(problem != ''), 0) FROM run WHERE finished >= ?", [since]) { ($0.int(0), $0.int(1)) }[0]
            let late = now.addingTimeInterval(-60)
            let overdue = try activeSchedules().filter { $0.next(now: now).map { $0 <= late } ?? true }.count
            return (Dictionary(states.compactMap { state, count in state.map { ($0, count) } }, uniquingKeysWith: +), overdue, runs.0, runs.1)
        }
    }

    func version() throws -> Int { try db.locked { try db.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0 } }

    func modelsOn(of provider: UUID) throws -> Int {
        try db.locked { try db.rows("SELECT count(*) FROM model WHERE provider_id = ? AND enabled = 1", [.text(provider.uuidString)]) { $0.int(0) }[0] }
    }
}

extension HomeServer {
    typealias ProviderKind = Provider.Kind

    /// Reads what Home already knows. It asks no provider, changes nothing and leaves no trace in the activity log.
    func diagnostics(now: Date = Date()) async throws -> Diagnostics {
        let store = self.store, system = ProcessInfo.processInfo.operatingSystemVersion, look = pulse.look
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let sizes = names.filter { HomeStore.purpose(ofFile: $0) != nil }.map { name -> Int in
            let found = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return (found?[.size] as? NSNumber)?.intValue ?? 0
        }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber
        let backup = try store.backupState(), counts = try store.scheduleCounts(now: now)
        #if arch(arm64)
        let processor = Diagnostics.Processor.appleSilicon
        #elseif arch(x86_64)
        let processor = Diagnostics.Processor.intel
        #else
        let processor = Diagnostics.Processor.other
        #endif
        return Diagnostics(
            made: now,
            service: .init(build: Int(build) ?? 0, macOS: [system.majorVersion, system.minorVersion, system.patchVersion], processor: processor,
                           runningMinutes: max(0, Int(now.timeIntervalSince(started) / 60)), repliesInProgress: await replies.count),
            storage: .init(version: try store.version(), databases: sizes.count, megabytes: (sizes.reduce(0, +) + 1_048_575) / 1_048_576,
                           setAside: names.filter { $0.hasPrefix(HomeStore.aside) }.count,
                           space: free.map { $0.int64Value < 5_000_000_000 ? .low : .enough } ?? .unknown),
            providers: try store.providers().map { provider in
                let health = try store.health(of: provider.id)
                return .init(kind: provider.kind, problem: health.problem, modelsOn: try store.modelsOn(of: provider.id),
                             daysSinceReply: health.replied.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) })
            },
            backup: .init(hasCode: backup.hasCode, last: backup.last, now: now),
            scheduler: .init(state: Diagnostics.Scheduler.state(look, now: now), lastLook: look?.at, active: counts.states[.active] ?? 0, paused: counts.states[.paused] ?? 0,
                             failed: counts.states[.failed] ?? 0, overdue: counts.overdue, runs: counts.runs, runsWithProblem: counts.problems))
    }

    func addDiagnostics(to router: Router<BasicRequestContext>) {
        struct View: Encodable {
            let report: Diagnostics
            /// The page shows this, and saves the same words when the owner chooses to. The server has no address that sends or saves it.
            let text: String
        }
        router.get("/api/diagnostics") { request, _ in
            _ = try self.owner(request)
            let report = try await self.diagnostics()
            return try Self.json(View(report: report, text: report.text))
        }
    }
}
