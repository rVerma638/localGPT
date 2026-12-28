import ChatCore
import Foundation
import Hummingbird

/// A shared place for a few people of the home, with files and facts of its own. Chats in it stay private to whoever
/// started them, and can be read only while that person is in the project.
struct Project: Encodable, Equatable {
    struct Member: Encodable, Equatable {
        let id: UUID
        let name: String
        /// May change the name and the people, and delete the project.
        let manager: Bool
    }

    let id: UUID
    let name: String
    let members: [Member]
    let settings: Settings

    struct Settings: Codable, Equatable {
        /// Sent with every question in the project, after the home's own.
        var instructions = ""
        /// Offered first in a new chat here. Nobody has to use it.
        var model: ModelChoice?
    }
}

extension HomeStore {
    /// The same words for a project that doesn't exist and one of others, so nobody learns which it is.
    static let noProject = HomeError.missing("This project doesn’t exist, or you aren’t in it.")
    private static let projectCount = 100

    // MARK: Who is in

    /// Call it inside `locked`. Nil for someone who isn't in it.
    func isManager(_ person: UUID, of project: UUID) throws -> Bool? {
        try db.rows("""
        SELECT m.manager FROM project_member m JOIN project p ON p.id = m.project_id JOIN account a ON a.id = m.account_id
        WHERE m.project_id = ? AND m.account_id = ? AND p.deleted = 0 AND a.status = 'active' AND a.role != 'child'
        """, [.text(project.uuidString), .text(person.uuidString)]) { $0.int(0) == 1 }.first
    }

    func checkMember(_ person: UUID, of project: UUID) throws {
        guard try db.locked({ try isManager(person, of: project) }) != nil else { throw Self.noProject }
    }

    /// Call it inside `locked`.
    private func checkManager(_ person: UUID, of project: UUID) throws {
        guard let manages = try isManager(person, of: project) else { throw Self.noProject }
        guard manages else { throw HomeError.notManager }
    }

    /// Call it inside `locked`.
    func liveProjects() throws -> [UUID] { try db.rows("SELECT id FROM project WHERE deleted = 0 ORDER BY id") { try $0.uuid(0) } }

    func projects(of person: UUID) throws -> [Project] {
        try db.locked {
            let found = try db.rows("""
            SELECT p.id, p.name FROM project p JOIN project_member m ON m.project_id = p.id JOIN account a ON a.id = m.account_id
            WHERE m.account_id = ? AND p.deleted = 0 AND a.status = 'active' AND a.role != 'child' ORDER BY p.rowid
            """, [.text(person.uuidString)]) { (try $0.uuid(0), $0.text(1)) }
            return try found.map { id, name in Project(id: id, name: name, members: try members(of: id), settings: try settings(of: id)) }
        }
    }

    /// Call it inside `locked`.
    private func members(of project: UUID) throws -> [Project.Member] {
        try db.rows("SELECT a.id, a.name, m.manager FROM project_member m JOIN account a ON a.id = m.account_id WHERE m.project_id = ? ORDER BY m.rowid",
                    [.text(project.uuidString)]) { Project.Member(id: try $0.uuid(0), name: $0.text(1), manager: $0.int(2) == 1) }
    }

    // MARK: Instructions and model

    private static func settingsName(_ project: UUID) -> String { "project/" + project.uuidString }

    /// Call it inside `locked`.
    private func settings(of project: UUID) throws -> Project.Settings {
        try saved(Project.Settings.self, Self.settingsName(project)) ?? Project.Settings()
    }

    /// Fails for someone who isn't in the project.
    func settings(of project: UUID, for person: UUID) throws -> Project.Settings {
        try db.locked {
            guard try isManager(person, of: project) != nil else { throw Self.noProject }
            return try settings(of: project)
        }
    }

    func setSettings(_ settings: Project.Settings, of project: UUID, by person: UUID) throws {
        try db.locked {
            try db.transaction {
                try checkManager(person, of: project)
                try save(settings, Self.settingsName(project))
            }
        }
    }

    // MARK: Changes

    /// Whoever makes a project manages it.
    @discardableResult
    func addProject(_ name: String, by person: UUID) throws -> UUID {
        let id = UUID()
        try db.locked {
            try db.transaction {
                guard try active(person).role.canChat else { throw HomeError.childChat }
                guard try liveProjects().count < Self.projectCount else { throw HomeError.busy("Delete a project that is no longer needed first.") }
                try db.execute("INSERT INTO project(id, name) VALUES (?, ?)", [.text(id.uuidString), .text(name)])
                try db.execute("INSERT INTO project_member VALUES (?, ?, 1)", [.text(id.uuidString), .text(person.uuidString)])
            }
        }
        return id
    }

    func renameProject(_ id: UUID, _ name: String, by person: UUID) throws {
        try db.locked {
            try db.transaction {
                try checkManager(person, of: id)
                try db.execute("UPDATE project SET name = ? WHERE id = ?", [.text(name), .text(id.uuidString)])
            }
        }
    }

    /// Only the exact name of someone who already joined the home works.
    func addMember(named name: String, to project: UUID, manager: Bool, by person: UUID) throws {
        try db.locked {
            try db.transaction {
                try checkManager(person, of: project)
                guard let found = try db.rows("SELECT id FROM account WHERE lookup = ? AND status = 'active' AND role != 'child'",
                                              [.text(Self.lookup(name.trimmingCharacters(in: .whitespacesAndNewlines)))], read: { try $0.uuid(0) }).first else {
                    throw HomeError.missing("Nobody in this home with that name can join a project.")
                }
                guard try isManager(found, of: project) == nil else { throw HomeError.busy("This person is already in the project.") }
                try db.execute("INSERT INTO project_member VALUES (?, ?, ?)", [.text(project.uuidString), .text(found.uuidString), .int(manager ? 1 : 0)])
            }
        }
    }

    func setManager(_ on: Bool, for member: UUID, in project: UUID, by person: UUID) throws {
        try db.locked {
            try db.transaction {
                try checkManager(person, of: project)
                try db.execute("UPDATE project_member SET manager = ? WHERE project_id = ? AND account_id = ?",
                               [.int(on ? 1 : 0), .text(project.uuidString), .text(member.uuidString)])
                guard db.changes == 1 else { throw HomeError.missing("This person isn’t in the project.") }
                try checkSomeoneManages(project)
            }
        }
    }

    /// Everyone may leave. Only a manager may remove someone else. Returns the chats that this ends, whose replies have to stop.
    func removeMember(_ member: UUID, from project: UUID, by person: UUID) throws -> [UUID] {
        try db.locked {
            try db.transaction {
                if member == person {
                    guard try isManager(person, of: project) != nil else { throw Self.noProject }
                } else {
                    try checkManager(person, of: project)
                }
                try db.execute("DELETE FROM project_member WHERE project_id = ? AND account_id = ?", [.text(project.uuidString), .text(member.uuidString)])
                guard db.changes == 1 else { throw HomeError.missing("This person isn’t in the project.") }
                try checkSomeoneManages(project)
                return try db.rows("SELECT chat_id FROM project_chat WHERE project_id = ? AND account_id = ?",
                                   [.text(project.uuidString), .text(member.uuidString)]) { try $0.uuid(0) }
            }
        }
    }

    /// Call it at the end of a change, which it undoes by throwing.
    private func checkSomeoneManages(_ project: UUID) throws {
        guard try members(of: project).contains(where: \.manager) else {
            throw HomeError.busy("Someone has to manage the project. Choose another person first, or delete it.")
        }
    }

    /// Its files go for good. Each person who is in it keeps their own chats, which become ordinary ones. Someone who was
    /// removed earlier doesn't get theirs back. Returns the project's chats, whose replies have to stop.
    func deleteProject(_ id: UUID, by person: UUID) throws -> [UUID] {
        let chats = try db.locked {
            try db.transaction {
                try checkManager(person, of: id)
                try db.execute("UPDATE project SET deleted = 1, name = '' WHERE id = ?", [.text(id.uuidString)])
                try db.execute("DELETE FROM setting WHERE name IN (?, ?)", [.text(Self.settingsName(id)), .text(Self.collectionsName(id))])
                return try db.rows("SELECT chat_id FROM project_chat WHERE project_id = ?", [.text(id.uuidString)]) { try $0.uuid(0) }
            }
        }
        try? removeFiles(of: id)
        return chats
    }

    private func removeFiles(of project: UUID) throws {
        let name = Self.projectFile(project)
        try opening {
            libraries[name] = nil
            for part in [name, name + "-journal"] where FileManager.default.fileExists(atPath: folder.appendingPathComponent(part).path) {
                try FileManager.default.removeItem(at: folder.appendingPathComponent(part))
            }
        }
    }

    /// A crash can leave the files of a project that was deleted.
    func clearDeletedProjects() throws {
        for project in try db.locked({ try db.rows("SELECT id FROM project WHERE deleted = 1", read: { try $0.uuid(0) }) }) { try? removeFiles(of: project) }
    }

    // MARK: Chats

    /// The project of each chat this person may read, and the chats they may not.
    func projectChats(of person: UUID) throws -> (projects: [UUID: UUID], hidden: Set<UUID>) {
        try db.locked {
            var projects: [UUID: UUID] = [:], hidden: Set<UUID> = []
            _ = try db.rows("""
            SELECT c.chat_id, c.project_id, p.deleted, m.account_id IS NOT NULL FROM project_chat c JOIN project p ON p.id = c.project_id
            LEFT JOIN project_member m ON m.project_id = c.project_id AND m.account_id = c.account_id WHERE c.account_id = ?
            """, [.text(person.uuidString)]) { row in
                let chat = try row.uuid(0)
                if row.int(3) == 0 { hidden.insert(chat) } else if row.int(2) == 0 { projects[chat] = try row.uuid(1) }
            }
            return (projects, hidden)
        }
    }

    func link(_ chat: UUID, to project: UUID, for person: UUID) throws {
        try db.locked {
            try db.transaction {
                guard try isManager(person, of: project) != nil else { throw Self.noProject }
                try db.execute("INSERT INTO project_chat VALUES (?, ?, ?)", [.text(chat.uuidString), .text(project.uuidString), .text(person.uuidString)])
            }
        }
    }
}

extension HomeServer {
    private func projectsView(_ person: Account) throws -> Response { try Self.json(try store.projects(of: person.id)) }

    private static func member(_ context: BasicRequestContext) throws -> UUID {
        guard let id = context.parameters.get("member").flatMap(UUID.init(uuidString:)) else { throw HomeError.missing("This person isn’t in the project.") }
        return id
    }

    /// Each answer is the person's list of projects after the change.
    func addProjects(to router: Router<BasicRequestContext>) {
        struct Naming: Decodable { let name: String }
        struct Joining: Decodable {
            let name: String
            let manager: Bool?
        }
        struct Managing: Decodable { let manager: Bool }

        router.get("/api/projects") { request, _ in try self.projectsView(try self.reader(request)) }
        router.post("/api/projects") { request, _ in
            _ = try self.reader(request)
            let form = try await Self.body(Naming.self, request)
            let person = try self.reader(request)
            try self.store.addProject(try ProviderRules.name(form.name), by: person.id)
            return try self.projectsView(person)
        }
        router.patch("/api/projects/:id") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Naming.self, request)
            let person = try self.reader(request)
            try self.store.renameProject(try Self.id(context), try ProviderRules.name(form.name), by: person.id)
            return try self.projectsView(person)
        }
        // Replaces both. Without a model, nobody is offered one for the project.
        router.put("/api/projects/:id/settings") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Project.Settings.self, request)
            let person = try self.reader(request), project = try Self.id(context)
            let old = try self.store.settings(of: project, for: person.id)
            let text = form.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.utf8.count <= ChatInstructions.byteLimit else {
                throw HomeError.invalid("Keep the instructions under \(ChatInstructions.byteLimit) characters.")
            }
            // One that was turned off since may stay, so the instructions can still be corrected.
            if let model = form.model, model != old.model {
                guard model.provider != Demo.id else { throw HomeError.invalid("The demo is chosen for one chat at a time.") }
                guard try self.usable(model.provider, model.model) != nil else { throw try self.unavailable(model.provider, model.model) }
            }
            try self.store.setSettings(Project.Settings(instructions: text, model: form.model), of: project, by: person.id)
            return try self.projectsView(person)
        }
        router.delete("/api/projects/:id") { request, context in
            let person = try self.reader(request)
            await self.replies.stop(try self.store.deleteProject(try Self.id(context), by: person.id))
            return try self.projectsView(person)
        }
        router.post("/api/projects/:id/members") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Joining.self, request)
            let person = try self.reader(request)
            try self.store.addMember(named: form.name, to: try Self.id(context), manager: form.manager ?? false, by: person.id)
            return try self.projectsView(person)
        }
        router.put("/api/projects/:id/members/:member") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Managing.self, request)
            let person = try self.reader(request)
            try self.store.setManager(form.manager, for: try Self.member(context), in: try Self.id(context), by: person.id)
            return try self.projectsView(person)
        }
        router.delete("/api/projects/:id/members/:member") { request, context in
            let person = try self.reader(request)
            // The change is saved first, so no new reply can start after these are stopped.
            await self.replies.stop(try self.store.removeMember(try Self.member(context), from: try Self.id(context), by: person.id))
            return try self.projectsView(person)
        }
    }
}
