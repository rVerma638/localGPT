import ChatCore
import CryptoKit
import Foundation
import HTTPTypes

/// Lets a household's other devices in, through a private network's proxy on this Mac. Off until the owner turns it on,
/// and until then Home answers its own Mac only.
///
/// It has a file of its own. Backups leave that out, so a restored home starts without devices and with access off.
final class DeviceAccess: @unchecked Sendable {
    static let file = "access.v1.db"
    static let codeLifetime: TimeInterval = 10 * 60
    /// The start of every session made on another device. No other session has a dot.
    static let mark = "device."
    static let deviceHeader = HTTPField.Name("X-Home-Device")!

    /// The device a request came from. Empty for the Mac itself.
    @TaskLocal static var current: Caller?
    /// True for a request from another device that isn't enrolled.
    @TaskLocal static var isUnknown = false

    struct Caller: Sendable {
        let id: UUID
        fileprivate let secret: String

        /// Home saves this in place of the browser's own token, so the token alone is worth nothing.
        /// Its start marks it, because a request on the Mac itself may not use it.
        func bound(_ token: String) -> String {
            DeviceAccess.mark + Data(SHA256.hash(data: Data("device session 1 \(token) \(secret)".utf8))).token
        }
    }

    struct Device: Encodable, Equatable {
        let id: UUID
        let person: UUID
        let name: String
        let added: Date
        /// The day only. Home keeps no location, network address or browser details.
        let lastUsed: Date
    }

    struct Settings: Equatable {
        var on = false
        var network = HouseholdNetworks.all[0].id
        var address = ""
    }

    private let db: CipherDatabase
    private let lock = NSLock()
    /// The device that started each chat's newest reply, while this server runs.
    private var starters: [UUID: UUID] = [:]

    init(folder: URL, key: SymmetricKey) throws {
        db = try HomeStore.open(folder.appendingPathComponent(Self.file), key: key, purpose: "access")
        try db.locked {
            guard try db.rows("PRAGMA user_version", read: { $0.int(0) }).first == 0 else { return }
            try db.transaction {
                try db.execute("""
                CREATE TABLE network(one INTEGER PRIMARY KEY CHECK (one = 1), active INTEGER NOT NULL, kind TEXT NOT NULL, address TEXT NOT NULL);
                CREATE TABLE code(person TEXT PRIMARY KEY NOT NULL, digest BLOB NOT NULL UNIQUE, expires INTEGER NOT NULL);
                CREATE TABLE device(
                    id TEXT PRIMARY KEY NOT NULL, person TEXT NOT NULL, digest BLOB NOT NULL UNIQUE, name TEXT NOT NULL,
                    added INTEGER NOT NULL, used INTEGER NOT NULL);
                CREATE TABLE session(
                    digest BLOB PRIMARY KEY NOT NULL, device TEXT NOT NULL REFERENCES device(id) ON DELETE CASCADE, made INTEGER NOT NULL);
                PRAGMA user_version = 1;
                """)
            }
        }
    }

    /// A home without an owner has no devices. What is left in the folder belongs to an earlier one.
    static func clear(in folder: URL) {
        for name in [file, file + "-journal"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    private static func digest(_ secret: String, _ purpose: String) -> Data {
        Data(SHA256.hash(data: Data("\(purpose) 1 \(secret)".utf8)))
    }

    // MARK: Settings

    func settings() throws -> Settings { try db.locked { try read() } }

    private func read() throws -> Settings {
        try db.rows("SELECT active, kind, address FROM network") { Settings(on: $0.int(0) == 1, network: $0.text(1), address: $0.text(2)) }
            .first ?? Settings()
    }

    /// Returns the sessions that this ended. Turning access off ends all of them, and another network or address ends the devices too.
    func save(_ settings: Settings) throws -> [Data] {
        try db.locked {
            try db.transaction {
                let old = try read(), moved = old.network != settings.network || old.address != settings.address
                try db.execute("INSERT OR REPLACE INTO network VALUES (1, ?, ?, ?)",
                               [.int(settings.on ? 1 : 0), .text(settings.network), .text(settings.address)])
                guard moved || !settings.on else { return [] }
                let ended = try db.rows("SELECT digest FROM session") { $0.data(0) }
                try db.execute("DELETE FROM session; DELETE FROM code")
                if moved { try db.execute("DELETE FROM device") }
                return ended
            }
        }
    }

    /// The network whose address this is, while access is on.
    func network(at authority: String) throws -> (network: any HouseholdNetwork, address: String)? {
        let settings = try settings()
        guard settings.on, settings.address == "https://" + authority.lowercased(),
              let network = HouseholdNetworks.network(settings.network) else { return nil }
        return (network, settings.address)
    }

    // MARK: Enrolling

    static let wrongCode = HomeError.deviceCode

    /// Ends the person's earlier code.
    func makeCode(for person: UUID, now: Date = Date()) throws -> (code: String, expires: Date) {
        let code = Data.random(32).token, expires = now.addingTimeInterval(Self.codeLifetime)
        try db.locked {
            try db.execute("INSERT OR REPLACE INTO code VALUES (?, ?, ?)",
                           [.text(person.uuidString), .data(Self.digest(code, "device code")), .int(Int(expires.timeIntervalSince1970))])
        }
        return (code, expires)
    }

    func holder(ofCode code: String, now: Date = Date()) throws -> UUID {
        try db.locked { try holder(code, now) }
    }

    private func holder(_ code: String, _ now: Date) throws -> UUID {
        guard let person = try db.rows("SELECT person FROM code WHERE digest = ? AND expires > ?",
                                       [.data(Self.digest(code, "device code")), .int(Int(now.timeIntervalSince1970))], read: { try $0.uuid(0) }).first
        else { throw Self.wrongCode }
        return person
    }

    /// Uses up the code and saves the device in one step, so an interruption leaves both or neither.
    func enroll(code: String, name: String, now: Date = Date()) throws -> (device: Device, secret: String, caller: Caller) {
        let secret = Data.random(32).token
        let device: Device = try db.locked {
            try db.transaction {
                let person = try holder(code, now)
                guard try read().on else { throw Self.wrongCode }
                try db.execute("DELETE FROM code WHERE person = ?", [.text(person.uuidString)])
                let day = Self.day(now)
                let device = Device(id: UUID(), person: person, name: name, added: Date(timeIntervalSince1970: TimeInterval(Int(now.timeIntervalSince1970))),
                                    lastUsed: Date(timeIntervalSince1970: TimeInterval(day)))
                try db.execute("INSERT INTO device VALUES (?, ?, ?, ?, ?, ?)",
                               [.text(device.id.uuidString), .text(person.uuidString), .data(Self.digest(secret, "device")), .text(name),
                                .int(Int(now.timeIntervalSince1970)), .int(day)])
                return device
            }
        }
        return (device, secret, Caller(id: device.id, secret: secret))
    }

    // MARK: Devices

    private static func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970) / 86_400 * 86_400 }

    private static let columns = "SELECT id, person, name, added, used FROM device"

    private static func device(_ row: CipherDatabase.Row) throws -> Device {
        Device(id: try row.uuid(0), person: try row.uuid(1), name: row.text(2), added: Date(timeIntervalSince1970: TimeInterval(row.int(3))),
               lastUsed: Date(timeIntervalSince1970: TimeInterval(row.int(4))))
    }

    func devices() throws -> [Device] {
        try db.locked { try db.rows(Self.columns + " ORDER BY added, rowid", read: Self.device) }
    }

    /// The device this secret belongs to, or nil.
    func caller(_ secret: String, now: Date = Date()) throws -> (caller: Caller, person: UUID)? {
        try db.locked {
            guard let device = try db.rows(Self.columns + " WHERE digest = ?", [.data(Self.digest(secret, "device"))], read: Self.device).first else { return nil }
            if Int(device.lastUsed.timeIntervalSince1970) != Self.day(now) {
                try db.execute("UPDATE device SET used = ? WHERE id = ?", [.int(Self.day(now)), .text(device.id.uuidString)])
            }
            return (Caller(id: device.id, secret: secret), device.person)
        }
    }

    /// Saved before the session itself, so removing the device always finds it.
    func note(session digest: Data, on device: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.execute("DELETE FROM session WHERE made < ?", [.int(Int((now - HomeStore.sessionLifetime).timeIntervalSince1970))])
            guard try !db.rows("SELECT 1 FROM device WHERE id = ?", [.text(device.uuidString)], read: { _ in true }).isEmpty else { throw HomeError.device }
            try db.execute("INSERT INTO session VALUES (?, ?, ?)", [.data(digest), .text(device.uuidString), .int(Int(now.timeIntervalSince1970))])
        }
    }

    /// A session works only while it is listed with its device. So what ended here stays ended, even if Home stopped before it
    /// ended the session itself.
    private func hasSession(_ token: String, on device: UUID) throws -> Bool {
        try db.locked {
            try !db.rows("SELECT 1 FROM session WHERE digest = ? AND device = ?", [.data(HomeStore.digest(token)), .text(device.uuidString)], read: { _ in true }).isEmpty
        }
    }

    /// Removes devices and returns the sessions made on them.
    func remove(_ devices: [UUID]) throws -> [Data] {
        try db.locked {
            try db.transaction {
                try devices.flatMap { device in
                    let ended = try db.rows("SELECT digest FROM session WHERE device = ?", [.text(device.uuidString)]) { $0.data(0) }
                    try db.execute("DELETE FROM device WHERE id = ?", [.text(device.uuidString)])
                    return ended
                }
            }
        }
    }

    func removeCode(of person: UUID) throws {
        try db.locked { try db.execute("DELETE FROM code WHERE person = ?", [.text(person.uuidString)]) }
    }

    // MARK: Replies

    func started(_ chat: UUID, on device: UUID?) { lock.withLock { starters[chat] = device } }

    /// Chats whose newest reply was started on one of these devices, or on any device.
    func chats(startedOn devices: [UUID]?) -> [UUID] {
        lock.withLock { starters.filter { devices?.contains($0.value) ?? true }.map(\.key) }
    }

    // MARK: What other devices can reach

    /// Everything that isn't listed works only on the Mac, so a new address stays there until someone decides otherwise.
    /// Setup, joining, restoring, taking over, codes, backups, provider keys and these settings are left out on purpose.
    static let reachable: Set<String> = [
        "GET /", "GET /app.js", "GET /style.css", "GET /manifest.webmanifest", "GET /icon-180.png", "GET /icon-192.png", "GET /icon-512.png",
        "GET /api/state", "POST /api/session", "DELETE /api/session", "POST /api/devices",
        "GET /api/devices", "DELETE /api/devices/:id",
        "POST /api/password", "DELETE /api/sessions/others", "GET /api/usage", "GET /api/models", "PUT /api/models/preferred",
        "GET /api/chats", "GET /api/chats/:id", "PATCH /api/chats/:id", "DELETE /api/chats/:id", "POST /api/chats/search",
        "POST /api/chats/:id/stop", "GET /api/chats/:id/reply", "POST /api/messages",
        "GET /api/photos/:id", "GET /api/voice", "POST /api/voice/text",
        "GET /api/files", "POST /api/files", "POST /api/files/search", "GET /api/files/:id", "GET /api/files/:id/original",
        "GET /api/files/:id/pages/:page", "DELETE /api/files/:id", "POST /api/facts", "PUT /api/facts/:id",
        "GET /api/digests", "POST /api/digests", "PUT /api/digests/:id", "DELETE /api/digests/:id", "POST /api/digests/:id/run",
        "POST /api/digests/:id/schedules", "PATCH /api/schedules/:id", "DELETE /api/schedules/:id", "DELETE /api/runs/:run",
        "GET /api/admin/people", "POST /api/admin/people", "PATCH /api/admin/people/:id", "POST /api/admin/people/:id/link",
        "DELETE /api/admin/people/:id", "PUT /api/admin/people/:id/limit", "GET /api/admin/usage", "GET /api/admin/activity",
        "GET /api/admin/providers", "POST /api/admin/providers/:id/refresh", "POST /api/admin/providers/:id/test",
        "PUT /api/admin/providers/:id/models", "GET /api/admin/rates", "PUT /api/admin/providers/:id/rates",
        "GET /api/demo", "GET /api/features", "GET /api/admin/instructions", "PUT /api/admin/instructions"
    ]
    /// These work before a device is enrolled. The page and its state hold nothing private.
    private static let open: Set<String> = ["GET /", "GET /app.js", "GET /style.css", "GET /manifest.webmanifest", "GET /icon-180.png", "GET /icon-192.png",
                                            "GET /icon-512.png", "GET /api/state", "POST /api/devices"]

    private static let patterns = reachable.map { ($0, $0.split(separator: "/", omittingEmptySubsequences: false)) }

    /// The listed address this request matches. A whole word goes before a placeholder, as in the router.
    private static func listed(_ method: HTTPRequest.Method, _ path: String) -> String? {
        let parts = (method.rawValue + " " + path).split(separator: "/", omittingEmptySubsequences: false)
        return patterns.filter { _, pattern in
            pattern.count == parts.count && zip(pattern, parts).allSatisfy { $0.hasPrefix(":") ? !$1.isEmpty : $0 == $1 }
        }.min { $0.1.filter { $0.hasPrefix(":") }.count < $1.1.filter { $0.hasPrefix(":") }.count }?.0
    }

    /// Decides about a request from the private network. Returns its headers as the rest of the server should see them, and
    /// the device. The server never learns the browser's own token, only the one bound to the device.
    func admit(_ method: HTTPRequest.Method, _ path: String, _ headers: HTTPFields, canUseDevices: (UUID) throws -> Bool) throws -> (HTTPFields, Caller?) {
        guard let address = Self.listed(method, path) else { throw HomeError.macOnly }
        var headers = headers
        let token = headers[.authorization], secret = headers[Self.deviceHeader]
        headers[.authorization] = nil
        headers[Self.deviceHeader] = nil
        // A device goes when its person's access does, or when they become a child. This also covers an interruption between the two.
        guard let secret, secret.utf8.count <= 100, let (caller, person) = try caller(secret), try canUseDevices(person) else {
            guard Self.open.contains(address) else { throw HomeError.device }
            return (headers, nil)
        }
        if let token, token.hasPrefix("Bearer ") {
            let bound = caller.bound(String(token.dropFirst(7)))
            if try hasSession(bound, on: caller.id) { headers[.authorization] = "Bearer " + bound }
        }
        return (headers, caller)
    }
}
