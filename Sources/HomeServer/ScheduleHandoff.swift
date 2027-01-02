import ChatCore
import Foundation
import Hummingbird

extension HomeStore {
    /// Where a handoff can be cut off. Tests stop it there.
    enum HandoffStep: CaseIterable { case start, stopped, saved }

    /// Lets Home run a schedule that came from localGPT.app. The app is stopped first and can't go back on that, and only
    /// then does Home start, in one step. Cut off anywhere, it is either still the app's, or nobody's until this is
    /// asked for again. It is never both.
    func takeOver(_ id: UUID, from source: DesktopSource, for person: UUID, now: Date = Date(), check: () throws -> Void = {},
                  reached: (HandoffStep) throws -> Void = { _ in }) throws {
        guard let mine = try schedules(of: person).first(where: { $0.id == id }) else { throw HomeError.missing("This digest or schedule has been removed.") }
        // Home has it already, or it never came from the app.
        guard try db.locked({ try awaitingHandoff(of: person) }).contains(id) else { return }
        let found = try desktopSchedules(source)
        guard let original = found.first(where: { Self.imported($0.id, for: person) == id }), original.timing == mine.timing else { throw Self.unsure }
        try check()
        try reached(.start)
        let last: Date?
        do { last = try DesktopHandoff.stop(original.id, in: source.folder) } catch DesktopHandoff.Failure.busy {
            throw HomeError.busy("localGPT.app is using this schedule right now. Try again in a moment.")
        } catch { throw Self.unsure }
        try reached(.stopped)
        try db.locked {
            try db.transaction {
                guard try awaitingHandoff(of: person).contains(id) else { return }
                // The app's last slot is used up here too, so Home goes on right after it.
                let processed = [last, mine.processed].compactMap { $0 }.max()
                let next = mine.timing.pending(first: mine.first, after: processed, now: now, grace: Self.grace)
                let state: DigestSchedule.State = next != nil ? .active : processed != nil ? .done : .missed
                try endHandoff(of: id, for: person, state, processed: processed)
            }
        }
        try reached(.saved)
    }

    private static let unsure = HomeError.busy("Home can’t tell whether localGPT.app still runs this schedule, so it stays paused. Open localGPT.app, stop the schedule there, then try again.")
}

extension HomeServer {
    func addScheduleHandoff(to router: Router<BasicRequestContext>) {
        router.post("/api/migration/schedules/:id") { request, context in
            let owner = try self.owner(request)
            // It would end a schedule that the household uses, for a trial.
            guard !self.edition.isStage else { throw HomeError.busy("Stage is only for trying things, so it leaves the schedules of localGPT.app alone. Take them over in localGPT Home.") }
            try self.withDesktop(request) { desktop, owner in
                try self.store.takeOver(try Self.id(context), from: desktop, for: owner.id) {
                    guard try self.owner(request).id == owner.id else { throw HomeError.notYours }
                }
            }
            return try self.overview(owner)
        }
    }
}
