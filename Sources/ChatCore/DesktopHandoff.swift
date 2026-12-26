import Foundation

/// Takes a schedule away from localGPT.app for good, with the app's own rules: whoever holds the file `control` decides,
/// nothing is published once `stopped` exists, and a schedule that was stopped never starts again.
package enum DesktopHandoff {
    package enum Failure: Error, Equatable {
        /// Nothing shows whether the app still runs it here. The folder could be a copy of the one it uses.
        case uncertain
        /// The app was busy with it all the time.
        case busy
    }

    /// Returns the last slot that the app has run, or nil when it ran none. After that it runs no other.
    /// It fails without changing anything unless the schedule was stopped before, or is seen running in this very folder.
    package static func stop(_ schedule: UUID, in folder: URL, patience: TimeInterval = 2) throws -> Date? {
        let place = folder.appendingPathComponent("Digests/" + schedule.uuidString, isDirectory: true)
        let control = open(place.appendingPathComponent("control").path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard control >= 0 else { throw Failure.uncertain }
        defer { close(control) }
        let end = Date().addingTimeInterval(patience)
        while flock(control, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < end else { throw Failure.busy }
            usleep(20_000)
        }
        // Closing the file lets go of it. Until then the app can neither publish nor stop.
        let stopped = place.appendingPathComponent("stopped").path
        if !exists(stopped) {
            guard isRunning(place) else { throw Failure.uncertain }
            let mark = open(stopped, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard mark >= 0 else { throw Failure.uncertain }
            defer { close(mark) }
            guard fsync(mark) == 0, exists(stopped) else { throw Failure.uncertain }
        }
        // The names are enough, so a result that can't be read still counts as run.
        return try FileManager.default.contentsOfDirectory(atPath: place.path).compactMap { name -> Date? in
            guard name.hasSuffix(".receipt") else { return nil }
            guard let bits = UInt64(name.dropLast(8), radix: 16), Double(bitPattern: bits).isFinite else { return nil }
            return Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits))
        }.max()
    }

    private static func exists(_ path: String) -> Bool {
        var found = stat()
        return lstat(path, &found) == 0
    }

    /// The app's worker holds this file for as long as it lives, which no copy of the folder can show.
    private static func isRunning(_ place: URL) -> Bool {
        let worker = open(place.appendingPathComponent("worker").path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard worker >= 0 else { return false }
        defer { close(worker) }
        return flock(worker, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
}
