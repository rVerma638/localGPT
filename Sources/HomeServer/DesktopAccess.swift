import ChatCore
import Foundation
import Hummingbird

/// The way to localGPT.app's data on this Mac. Home knows where it is from the start, but not its key. Only macOS can
/// hand that over, after whoever sits at the Mac agreed, and Home asks for it only when the owner wants to look.
public final class DesktopAccess: @unchecked Sendable {
    /// Why there is no key. The raw values are for the page, which explains them.
    public enum Refusal: String, Error, Sendable {
        /// Someone said no, or the Mac's password was wrong.
        case refused
        /// macOS couldn't show its question, or the keychain can't be used.
        case unavailable
        /// This Mac account has no key for the data.
        case missing
    }

    struct Status: Encodable, Equatable {
        enum Step: String, Encodable { case closed, asking, open }

        let available: Bool
        let step: Step
        let problem: String?
    }

    /// How long the key is used after the last time it was needed.
    static let patience: TimeInterval = 30 * 60

    private let folder: URL
    private let read: @Sendable () throws -> Data?
    private let lock = NSLock()
    // All of these belong to one person, so a new owner has to ask the Mac again.
    private var person: UUID?
    private var key: Data?
    private var used = Date.distantPast
    private var asking = false
    private var problem: Refusal?

    /// `read` may wait for someone at the Mac. It is never called before the owner asks.
    public init(folder: URL, read: @escaping @Sendable () throws -> Data?) { (self.folder, self.read) = (folder, read) }

    private var isThere: Bool {
        ["history.v1.enc", "library.v1.db"].contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// Call it while holding the lock.
    private func settle(for person: UUID, _ now: Date) {
        if self.person != person { (self.person, key, problem) = (person, nil, nil) }
        if now.timeIntervalSince(used) > Self.patience { key = nil }
    }

    func status(for person: UUID, now: Date = Date()) -> Status {
        guard isThere else { return Status(available: false, step: .closed, problem: nil) }
        return lock.withLock {
            // Looking at the page doesn't take the question away from the person who asked it.
            guard self.person == person else { return Status(available: true, step: .closed, problem: nil) }
            settle(for: person, now)
            return Status(available: true, step: asking ? .asking : key != nil ? .open : .closed, problem: asking ? nil : problem?.rawValue)
        }
    }

    /// Has macOS ask for permission, and returns at once. While its question is open there is never a second one.
    func ask(for person: UUID, now: Date = Date()) {
        let isNew = lock.withLock {
            if asking, self.person != person { return false }
            settle(for: person, now)
            guard key == nil, !asking else { return false }
            (asking, problem) = (true, nil)
            return true
        }
        guard isNew else { return }
        // Someone may take minutes to answer, so this can't be one of the threads that serve requests.
        Thread.detachNewThread { [self] in
            let found = Result { () throws -> Data in
                guard let key = try read() else { throw Refusal.missing }
                return key
            }
            lock.withLock {
                asking = false
                switch found {
                case .success(let data): (key, used) = (data, Date())
                case .failure(let error): problem = error as? Refusal ?? .unavailable
                }
            }
        }
    }

    func source(for person: UUID, now: Date = Date()) throws -> DesktopSource {
        guard isThere else { throw HomeError.missing("There is nothing to move from localGPT.app here.") }
        return try lock.withLock {
            guard self.person == person else { throw Self.closed }
            settle(for: person, now)
            guard let key else { throw Self.closed }
            used = now
            return DesktopSource(folder: folder, key: key)
        }
    }

    /// After the key turned out not to fit, so the next try reads it again.
    func forget() { lock.withLock { key = nil } }

    private static let closed = HomeError.busy("Home has to ask this Mac for permission again. Go to Backup and choose what to bring over.")
}

extension HomeServer {
    /// Runs `body` with localGPT.app's data, for the owner only. Only the page of this Mac gets here.
    func withDesktop<T>(_ request: Request, _ body: (DesktopSource, Account) throws -> T) throws -> T {
        let owner = try self.owner(request)
        guard let desktop else { throw HomeError.missing("There is nothing to move from localGPT.app here.") }
        do { return try body(try desktop.source(for: owner.id), owner) } catch let error as DesktopReadError {
            if error == .key { desktop.forget() }
            // Its words are safe to show, and hold nothing from the data.
            throw HomeError.invalid(error.localizedDescription)
        }
    }

    /// No request can name a folder or a key. Both come from whoever starts the server.
    func addDesktopAccess(to router: Router<BasicRequestContext>) {
        @Sendable func status(_ owner: Account) -> DesktopAccess.Status {
            self.desktop?.status(for: owner.id) ?? .init(available: false, step: .closed, problem: nil)
        }
        router.get("/api/migration") { request, _ in try Self.json(status(try self.owner(request))) }
        router.post("/api/migration/open") { request, _ in
            let owner = try self.owner(request)
            guard let desktop = self.desktop, status(owner).available else { throw HomeError.missing("There is nothing to move from localGPT.app here.") }
            desktop.ask(for: owner.id)
            return try Self.json(status(owner))
        }
    }
}
