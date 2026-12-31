import CryptoKit
import Foundation
import Hummingbird

/// The guide in use, and the file beside the databases that parents can edit. The encrypted copy counts and goes into
/// backups. The file is the same text to write in, so a mistake in it leaves the copy as it was.
final class GuideShelf: @unchecked Sendable {
    struct Saved: Codable, Equatable {
        /// Nil for the guide that came with the app.
        var text: String?
        /// What the file held when Home last wrote or took it, so an edit can be told from an old file.
        var seen = ""
    }

    struct Current {
        var saved = Saved()
        var guide = ChildGuide.standard
        /// What keeps the file from being used.
        var problem: Problem?
        /// What keeps the saved copy from being used, such as a word that only a later build knows.
        var copyProblem: Problem?

        var text: String { saved.text ?? ChildGuide.standardText }
        /// Changes with the text and with the file, so nobody saves over an edit they haven't seen.
        var fingerprint: String { GuideShelf.digest(text + "\u{0}" + (problem?.text ?? "")) }
    }

    struct Problem {
        let mistake: GuideMistake
        /// Empty when the file couldn't be read as text.
        let text: String
    }

    /// One look at the file at a time. Taken before the database, never inside it.
    fileprivate let turn = NSLock()
    private let lock = NSLock()
    private var held = Current()
    fileprivate var stamp: Stamp?

    fileprivate struct Stamp: Equatable {
        let size: Int
        let changed: Date
        let number: Int
    }

    var current: Current {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    /// Nil for anything but a plain file of text. A link isn't followed, because it could name any file on the Mac.
    fileprivate static func text(in file: URL) -> String? {
        let opened = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard opened >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: opened, closeOnDealloc: true)
        var found = stat()
        guard fstat(opened, &found) == 0, found.st_mode & S_IFMT == S_IFREG, let data = try? handle.read(upToCount: ChildGuide.mostBytes + 1) ?? Data(),
              data.count <= ChildGuide.mostBytes else { return nil }
        return String(data: data, encoding: .utf8)
    }

    fileprivate static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
}

extension HomeStore {
    private static let guideName = "childGuide"
    private static let sameTime = HomeError.busy("The text was changed meanwhile. Reload the page to see it.")
    var guideFile: URL { folder.appendingPathComponent(ChildGuide.fileName) }

    /// The one in use. It reads no file or database, so it can be called anywhere.
    var guide: ChildGuide { shelf.current.guide }

    /// When the home opens. A copy that this build can't read stays saved, and the guide that came with the app is used.
    func loadGuide() throws {
        try db.locked {
            var current = GuideShelf.Current()
            current.saved = try saved(GuideShelf.Saved.self, Self.guideName) ?? .init()
            if let text = current.saved.text {
                do { current.guide = try ChildGuide(text) } catch let mistake as GuideMistake { current.copyProblem = .init(mistake: mistake, text: text) }
                current.problem = current.copyProblem
            }
            shelf.current = current
        }
    }

    /// Takes over an edit of the file. Call it outside `locked`, before the guide is used for a child or shown.
    func refreshGuide() throws {
        try shelf.turn.withLock {
            guard let stamp = Self.stamp(of: guideFile) else {
                shelf.current.problem = shelf.current.copyProblem
                return try writeGuide()
            }
            guard stamp != shelf.stamp else { return }
            var current = shelf.current
            guard let text = GuideShelf.text(in: guideFile) else {
                current.problem = .init(mistake: GuideMistake(line: 1, message: "Home can’t read the file. It has to be plain text of up to \(ChildGuide.mostBytes / 1024) KB."), text: "")
                (shelf.current, shelf.stamp) = (current, stamp)
                return
            }
            if text == current.text || GuideShelf.digest(text) == current.saved.seen {
                // Nobody edited it. It may be older than the copy, for example after an update of the app.
                current.problem = current.copyProblem
                shelf.current = current
                return text == current.text ? try keep(current, seen: text, stamp) : try writeGuide()
            }
            do {
                let guide = try ChildGuide(text)
                (current.guide, current.problem, current.copyProblem, current.saved.text) = (guide, nil, nil, text == ChildGuide.standardText ? nil : text)
                try keep(current, seen: text, stamp, noting: Account(id: UUID(), name: "Someone at this Mac", role: .owner))
            } catch let mistake as GuideMistake {
                current.problem = .init(mistake: mistake, text: text)
                (shelf.current, shelf.stamp) = (current, stamp)
            }
        }
    }

    /// From the page. The file follows.
    func setGuide(_ text: String, over fingerprint: String, by parent: UUID) throws {
        try shelf.turn.withLock {
            var current = shelf.current
            guard fingerprint == current.fingerprint else { throw Self.sameTime }
            let guide: ChildGuide
            do { guide = try ChildGuide(text) } catch let mistake as GuideMistake { throw HomeError.invalid("Line \(mistake.line): \(mistake.message)") }
            let account = try db.locked { try active(parent) }
            guard account.role.managesHome else { throw HomeError.notAllowed }
            let changed = text != current.text
            (current.guide, current.problem, current.copyProblem, current.saved.text) = (guide, nil, nil, text == ChildGuide.standardText ? nil : text)
            try keep(current, seen: nil, nil, noting: changed ? account : nil)
            try writeGuide()
        }
    }

    /// Saves first, so nothing is used that a crash would undo.
    private func keep(_ new: GuideShelf.Current, seen: String?, _ stamp: GuideShelf.Stamp?, noting actor: Account? = nil) throws {
        var new = new
        if let seen { new.saved.seen = GuideShelf.digest(seen) }
        try db.locked {
            try db.transaction {
                if try saved(GuideShelf.Saved.self, Self.guideName) != new.saved { try save(new.saved, Self.guideName) }
                if let actor { try note(.childGuideChanged, by: actor) }
            }
        }
        (shelf.current, shelf.stamp) = (new, stamp)
    }

    /// A disk that can't take the file doesn't keep the guide from being used.
    private func writeGuide() throws {
        let current = shelf.current, text = current.text, next = folder.appendingPathComponent(".children-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: next.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return }
        guard rename(next.path, guideFile.path) == 0 else {
            try? FileManager.default.removeItem(at: next)
            return
        }
        try keep(current, seen: text, Self.stamp(of: guideFile))
    }

    /// Nil when nothing is there. Something other than a plain file has a stamp and no text.
    private static func stamp(of file: URL) -> GuideShelf.Stamp? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        return .init(size: (found[.size] as? NSNumber)?.intValue ?? 0, changed: found[.modificationDate] as? Date ?? .distantPast,
                     number: (found[.systemFileNumber] as? NSNumber)?.intValue ?? 0)
    }
}

extension HomeServer {
    private struct GuideView: Encodable {
        struct Problem: Encodable {
            let line: Int
            let message: String
            /// What the file holds, to correct it on the page.
            let text: String
        }
        /// The last good one, which Home uses.
        let text: String
        /// The one that came with the app.
        let standard: String
        let fingerprint: String
        let file: String
        let problem: Problem?
    }

    private func guideView() throws -> Response {
        let current = store.shelf.current
        return try Self.json(GuideView(text: current.text, standard: ChildGuide.standardText, fingerprint: current.fingerprint,
                                       file: store.guideFile.path.replacingOccurrences(of: NSHomeDirectory(), with: "~", options: .anchored),
                                       problem: current.problem.map { .init(line: $0.mistake.line, message: $0.mistake.message, text: $0.text) }))
    }

    /// For the page about a child, where a parent is most likely to look.
    var guideProblem: String? {
        store.shelf.current.problem.map { "\(ChildGuide.fileName), line \($0.mistake.line): \($0.mistake.message) Home uses the last good version." }
    }

    func addChildGuide(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/children/guide") { request, _ in
            _ = try self.admin(request)
            try self.store.refreshGuide()
            return try self.guideView()
        }
        struct Change: Decodable {
            let text: String
            let fingerprint: String
        }
        router.put("/api/admin/children/guide") { request, _ in
            let form = try await self.adminForm(Change.self, request)
            try self.store.refreshGuide()
            try self.store.setGuide(form.text, over: form.fingerprint, by: try self.admin(request).id)
            return try self.guideView()
        }
    }
}
