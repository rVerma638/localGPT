import CryptoKit
import Foundation

/// Someone in the household, as the owner and admins see them.
struct Person: Encodable, Equatable {
    enum Status: String, Encodable {
        /// Has a link but no password yet, can sign in, or has had their access turned off.
        case invited, active, off
    }

    let id: UUID
    let name: String
    let role: Role
    let status: Status
    /// When the current invitation or password link stops working.
    let linkExpires: Date?
}

/// Who may do what to whom. Every change is checked again inside the transaction that makes it.
enum PeopleRules {
    /// The owner manages everyone else. An admin manages everyone who isn't an admin. Nobody manages themselves or the owner.
    static func manages(_ actor: Account, _ person: Account) -> Bool {
        guard actor.id != person.id, person.role != .owner else { return false }
        return actor.role == .owner || (actor.role == .admin && !person.role.managesHome)
    }

    /// Only the owner makes admins, and nobody can make a second owner. Whether there are child accounts at all is up to
    /// the server.
    static func grants(_ actor: Account, _ role: Role) -> Bool {
        switch role {
        case .owner: return false
        case .admin: return actor.role == .owner
        case .member, .child: return actor.role.managesHome
        }
    }
}

extension HomeStore {
    static let linkLifetime: TimeInterval = 3 * 24 * 60 * 60
    private static let expiredLink = HomeError.missing("This link has expired or has already been used. Ask for a new one.")

    private static func linkDigest(_ token: String) -> Data { Data(SHA256.hash(data: Data(("link 1 " + token).utf8))) }

    func people(now: Date = Date()) throws -> [Person] {
        try db.locked {
            try db.rows("""
            SELECT a.id, a.name, a.role, a.status, coalesce(l.expires, 0) FROM account a
            LEFT JOIN link l ON l.account_id = a.id AND l.expires > ?
            ORDER BY CASE a.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END, a.lookup
            """, [.int(Int(now.timeIntervalSince1970))]) {
                let account = try Self.account($0)
                guard let status = Person.Status(rawValue: $0.text(3)) else { throw HomeError.storage }
                return Person(id: account.id, name: account.name, role: account.role, status: status,
                              linkExpires: $0.int(4) > 0 ? Date(timeIntervalSince1970: TimeInterval($0.int(4))) : nil)
            }
        }
    }

    func active(_ id: UUID) throws -> Account {
        guard let account = try db.rows("SELECT id, name, role FROM account WHERE id = ? AND status = 'active'",
                                        [.text(id.uuidString)], read: Self.account).first else { throw HomeError.signIn }
        return account
    }

    /// The person to change, once the caller is known to be allowed to change them.
    func managed(_ id: UUID, by actor: UUID) throws -> (Account, Person.Status) {
        let actor = try active(actor)
        guard actor.role.managesHome else { throw HomeError.notAllowed }
        guard let (person, status) = try db.rows("SELECT id, name, role, status FROM account WHERE id = ?", [.text(id.uuidString)],
                                                 read: { (try Self.account($0), Person.Status(rawValue: $0.text(3))) }).first,
              let status else { throw HomeError.missing("This person is no longer here. Reload the page.") }
        guard PeopleRules.manages(actor, person) else { throw HomeError.notYours }
        return (person, status)
    }

    // MARK: Invitations and password links

    /// Adds someone who has no password yet. Returns the secret part of their one-time link, which is not kept.
    func invite(name: String, role: Role, by actor: UUID, now: Date = Date()) throws -> (id: UUID, link: String) {
        try db.locked {
            try db.transaction {
                let caller = try active(actor)
                guard PeopleRules.grants(caller, role) else { throw HomeError.notYours }
                guard try db.rows("SELECT 1 FROM account WHERE lookup = ?", [.text(Self.lookup(name))], read: { _ in true }).isEmpty else {
                    throw HomeError.busy("Someone here already uses this name. Choose another one, such as a nickname.")
                }
                // Random bytes in place of a password hash, so no password can match until the link is used.
                let person = try insert(name: name, role: role, status: .invited,
                                        password: PasswordHash(salt: Data.random(16), digest: Data.random(32), rounds: PasswordHash.rounds))
                try note(.invited, by: caller, name, role.rawValue)
                return (person.id, try insertLink(for: person.id, by: actor, now: now))
            }
        }
    }

    /// Replaces any earlier link. The current password and sessions keep working until the new link is used.
    func newLink(for id: UUID, by actor: UUID, now: Date = Date()) throws -> String {
        try db.locked {
            try db.transaction {
                let (person, status) = try managed(id, by: actor)
                guard status != .off else { throw HomeError.busy("Turn this person’s access on first.") }
                try note(.linkMade, by: try active(actor), person.name)
                return try insertLink(for: id, by: actor, now: now)
            }
        }
    }

    private func insertLink(for id: UUID, by issuer: UUID, now: Date) throws -> String {
        let token = Data.random(32).token
        try db.execute("DELETE FROM link WHERE account_id = ? OR expires <= ?",
                       [.text(id.uuidString), .int(Int(now.timeIntervalSince1970))])
        try db.execute("INSERT INTO link(digest, account_id, issuer_id, expires) VALUES (?, ?, ?, ?)",
                       [.data(Self.linkDigest(token)), .text(id.uuidString), .text(issuer.uuidString),
                        .int(Int(now.addingTimeInterval(Self.linkLifetime).timeIntervalSince1970))])
        return token
    }

    /// Ends links whose maker may no longer manage the person they are for. Call it after any change of role or
    /// access, or a kept link would outlast the maker's authority.
    private func endStrayLinks() throws {
        let links = try db.rows("""
        SELECT a.id, a.name, a.role, i.id, i.name, i.role, i.status FROM link l
        JOIN account a ON a.id = l.account_id JOIN account i ON i.id = l.issuer_id
        """) { row -> (Account, Account, String) in
            guard let role = Role(rawValue: row.text(5)) else { throw HomeError.storage }
            return (try Self.account(row), Account(id: try row.uuid(3), name: row.text(4), role: role), row.text(6))
        }
        for (person, issuer, status) in links
        where status != Person.Status.active.rawValue || !PeopleRules.manages(issuer, person) {
            try db.execute("DELETE FROM link WHERE account_id = ?", [.text(person.id.uuidString)])
        }
    }

    /// Who a link is for. It stays usable.
    func holder(ofLink token: String, now: Date = Date()) throws -> (account: Account, isNew: Bool) {
        try db.locked { try linkHolder(token, now) }
    }

    private func linkHolder(_ token: String, _ now: Date) throws -> (account: Account, isNew: Bool) {
        guard let found = try db.rows("""
        SELECT a.id, a.name, a.role, a.status FROM link l JOIN account a ON a.id = l.account_id
        WHERE l.digest = ? AND l.expires > ? AND a.status != 'off'
        """, [.data(Self.linkDigest(token)), .int(Int(now.timeIntervalSince1970))],
              read: { (try Self.account($0), $0.text(3) == Person.Status.invited.rawValue) }).first else { throw Self.expiredLink }
        return found
    }

    /// Uses up a link. Anyone signed in with the old password is signed out.
    func useLink(_ token: String, password: PasswordHash, now: Date = Date()) throws -> Account {
        try db.locked {
            try db.transaction {
                let (account, isNew) = try linkHolder(token, now)
                try note(isNew ? .joined : .passwordReplaced, by: account)
                try setPassword(password, of: account.id)
                try db.execute("UPDATE account SET status = 'active' WHERE id = ?", [.text(account.id.uuidString)])
                try db.execute("DELETE FROM session WHERE account_id = ?", [.text(account.id.uuidString)])
                return account
            }
        }
    }

    /// A changed password also ends any link that could have replaced it.
    private func setPassword(_ password: PasswordHash, of id: UUID) throws {
        try db.execute("UPDATE account SET salt = ?, digest = ?, rounds = ? WHERE id = ?",
                       [.data(password.salt), .data(password.digest), .int(password.rounds), .text(id.uuidString)])
        try db.execute("DELETE FROM link WHERE account_id = ?", [.text(id.uuidString)])
    }

    // MARK: Changes to a person

    func setRole(_ role: Role, of id: UUID, by actor: UUID) throws {
        try db.locked {
            try db.transaction {
                let person = try managed(id, by: actor).0
                // An admin may not turn a member into an admin, and only the owner reaches an admin at all.
                guard try active(actor).role == .owner, PeopleRules.grants(try active(actor), role) else { throw HomeError.notYours }
                try note(.roleChanged, by: try active(actor), person.name, role.rawValue)
                if role == .child, person.role != .child { try startChildChats(of: id) }
                try db.execute("UPDATE account SET role = ? WHERE id = ?", [.text(role.rawValue), .text(id.uuidString)])
                try endStrayLinks()
            }
        }
    }

    /// Turning access off ends every session and link at once. Chats are kept.
    func setAccess(_ on: Bool, of id: UUID, by actor: UUID) throws {
        try db.locked {
            try db.transaction {
                let (person, status) = try managed(id, by: actor)
                guard status != .invited else {
                    throw HomeError.busy("This person hasn’t joined yet. Cancel the invitation instead.")
                }
                try note(on ? .accessOn : .accessOff, by: try active(actor), person.name)
                try db.execute("UPDATE account SET status = ? WHERE id = ?",
                               [.text((on ? Person.Status.active : .off).rawValue), .text(id.uuidString)])
                guard !on else { return }
                try db.execute("DELETE FROM session WHERE account_id = ?", [.text(id.uuidString)])
                try db.execute("DELETE FROM link WHERE account_id = ?", [.text(id.uuidString)])
                try endStrayLinks()
            }
        }
    }

    /// Only someone who never joined can be removed, so this never leaves chats without an owner.
    func cancelInvitation(_ id: UUID, by actor: UUID) throws {
        try db.locked {
            try db.transaction {
                let (person, status) = try managed(id, by: actor)
                guard status == .invited else {
                    throw HomeError.busy("This person has already joined. Turn off their access instead.")
                }
                try note(.invitationCancelled, by: try active(actor), person.name)
                try db.execute("DELETE FROM account WHERE id = ?", [.text(id.uuidString)])
            }
        }
    }

    // MARK: The owner's recovery code

    private static func recoveryDigest(_ code: String) -> String {
        Data(SHA256.hash(data: Data(("recovery 1 " + PrintedCode.plain(code)).utf8))).token
    }

    /// Replaces any earlier code. Only a digest is kept. 25 characters carry 125 bits, too many to guess.
    func makeRecoveryCode(by owner: UUID, password: PasswordHash) throws -> String {
        let code = PrintedCode.random()
        try db.locked {
            try db.transaction {
                guard try active(owner).role == .owner else { throw HomeError.notYours }
                guard try hasPassword(password, id: owner) else { throw HomeError.signIn }
                try set("recovery", to: Self.recoveryDigest(code))
                try note(.recoveryCodeMade, by: try active(owner))
            }
        }
        return code
    }

    func hasRecoveryCode() throws -> Bool { try db.locked { try !(setting("recovery") ?? "").isEmpty } }

    /// An admin with the printed code becomes the owner, and the earlier owner becomes an admin. The code is used up.
    func takeOver(_ admin: UUID, code: String) throws -> Account {
        try db.locked {
            try db.transaction {
                guard try active(admin).role == .admin else { throw HomeError.notAllowed }
                guard let saved = try setting("recovery"), !saved.isEmpty, saved == Self.recoveryDigest(code) else {
                    throw HomeError.invalid("This isn’t the current recovery code. Check it against the latest printed page.")
                }
                try db.execute("UPDATE account SET role = 'admin' WHERE role = 'owner'")
                try db.execute("UPDATE account SET role = 'owner' WHERE id = ?", [.text(admin.uuidString)])
                try set("recovery", to: "")
                // The earlier owner knows the backup code, so it must not open what is backed up from now on. The new
                // owner makes their own, and until then there is no backup that they could open.
                // Automatic backups end too, because the earlier owner chose where they go.
                try db.execute("DELETE FROM setting WHERE name IN ('backupCode', 'lastBackup', 'backupPlan', 'backupShelf')")
                try endStrayLinks()
                let owner = try active(admin)
                try note(.tookOver, by: owner)
                return owner
            }
        }
    }

    // MARK: Your own account

    /// Other devices are for adults only, until parents can decide about a child's.
    func canUseDevices(_ id: UUID) throws -> Bool {
        try db.locked { try !db.rows("SELECT 1 FROM account WHERE id = ? AND status = 'active' AND role != 'child'", [.text(id.uuidString)], read: { _ in true }).isEmpty }
    }

    func hasPassword(_ password: PasswordHash, id: UUID) throws -> Bool {
        try !db.rows("SELECT 1 FROM account WHERE id = ? AND digest = ? AND status = 'active'",
                     [.text(id.uuidString), .data(password.digest)], read: { _ in true }).isEmpty
    }

    /// Saves nothing if the password was changed by someone else while the old one was being checked.
    func changePassword(of id: UUID, from old: PasswordHash, to new: PasswordHash, keeping session: String) throws {
        try db.locked {
            try db.transaction {
                guard try hasPassword(old, id: id) else { throw HomeError.signIn }
                try setPassword(new, of: id)
                try endSessions(of: id, except: session)
                try note(.passwordChanged, by: try active(id))
            }
        }
    }

    func endOtherSessions(of id: UUID, keeping session: String) throws {
        try db.locked { try endSessions(of: id, except: session) }
    }

    private func endSessions(of id: UUID, except session: String) throws {
        try db.execute("DELETE FROM session WHERE account_id = ? AND digest != ?",
                       [.text(id.uuidString), .data(Self.digest(session))])
    }
}
