import Foundation
import Hummingbird

/// A named group of a project's files and facts. It only sorts them: who may read a file never depends on it.
struct FileCollection: Codable, Equatable {
    let id: UUID
    var name: String
    var files: [UUID]
}

extension HomeStore {
    private static let collectionCount = 50

    static func collectionsName(_ project: UUID) -> String { "project/\(project.uuidString)/collections" }

    /// Fails for someone who isn't in the project. Files that were removed since are left out.
    func collections(of project: UUID, for person: UUID) throws -> [FileCollection] {
        try checkMember(person, of: project)
        let files = Set(try library(ofProject: project).entries().map(\.id))
        return try db.locked {
            guard try isManager(person, of: project) != nil else { throw Self.noProject }
            return try savedCollections(of: project, with: files)
        }
    }

    /// Call it inside `locked`.
    private func savedCollections(of project: UUID, with files: Set<UUID>) throws -> [FileCollection] {
        try (saved([FileCollection].self, Self.collectionsName(project)) ?? []).map {
            FileCollection(id: $0.id, name: $0.name, files: $0.files.filter(files.contains))
        }
    }

    /// Everyone in a project may sort its files, as they may change them. `change` also gets the files there are.
    func changeCollections(of project: UUID, by person: UUID, _ change: (inout [FileCollection], Set<UUID>) throws -> Void) throws {
        try checkMember(person, of: project)
        let files = Set(try library(ofProject: project).entries().map(\.id))
        try db.locked {
            try db.transaction {
                guard try isManager(person, of: project) != nil else { throw Self.noProject }
                var all = try savedCollections(of: project, with: files)
                try change(&all, files)
                guard all.count <= Self.collectionCount else { throw HomeError.busy("Delete a collection that is no longer needed first.") }
                guard Set(all.map { Self.lookup($0.name) }).count == all.count else { throw HomeError.busy("There is already a collection with this name.") }
                try save(all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, Self.collectionsName(project))
            }
        }
    }
}

extension HomeServer {
    private static func collection(_ context: BasicRequestContext, in all: [FileCollection]) throws -> Int {
        guard let id = context.parameters.get("collection").flatMap(UUID.init(uuidString:)), let index = all.firstIndex(where: { $0.id == id }) else {
            throw HomeError.missing("This collection doesn’t exist any more.")
        }
        return index
    }

    /// Each answer is the project's list of files after the change, with its collections.
    func addCollections(to router: Router<BasicRequestContext>) {
        struct Making: Decodable {
            let name: String
            let files: [UUID]?
        }
        /// Says what changes instead of the whole list, so two people can sort at the same time.
        struct Changing: Decodable {
            let name: String?
            let add: [UUID]?
            let remove: [UUID]?
        }
        @Sendable func adding(_ new: [UUID], to old: [UUID], of files: Set<UUID>) throws -> [UUID] {
            guard files.isSuperset(of: new) else { throw Self.removed }
            var seen = Set(old)
            return old + new.filter { seen.insert($0).inserted }
        }

        router.post("/api/projects/:id/collections") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Making.self, request)
            let person = try self.reader(request), project = try Self.id(context), name = try ProviderRules.name(form.name)
            try self.store.changeCollections(of: project, by: person.id) { all, files in
                all.append(FileCollection(id: UUID(), name: name, files: try adding(form.files ?? [], to: [], of: files)))
            }
            return try self.list(person, project: project)
        }
        router.patch("/api/projects/:id/collections/:collection") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Changing.self, request)
            let person = try self.reader(request), project = try Self.id(context), name = try form.name.map(ProviderRules.name)
            try self.store.changeCollections(of: project, by: person.id) { all, files in
                let index = try Self.collection(context, in: all), gone = Set(form.remove ?? [])
                all[index].name = name ?? all[index].name
                all[index].files = try adding(form.add ?? [], to: all[index].files.filter { !gone.contains($0) }, of: files)
            }
            return try self.list(person, project: project)
        }
        router.delete("/api/projects/:id/collections/:collection") { request, context in
            let person = try self.reader(request), project = try Self.id(context)
            try self.store.changeCollections(of: project, by: person.id) { all, _ in all.remove(at: try Self.collection(context, in: all)) }
            return try self.list(person, project: project)
        }
    }
}
