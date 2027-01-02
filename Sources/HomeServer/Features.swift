import Foundation
import Hummingbird

/// Parts of Home that a household turns on for itself. Each is off until an admin decides otherwise.
/// Access from other devices has settings of its own, in `DeviceAccess`, because it also needs a network and an address.
package enum HomeFeature: String, CaseIterable, Sendable {
    /// Saved with the home, so the names never change.
    case children, questions
    /// Things an adult asks Home to look after until they say it is done (#175).
    case requests

    fileprivate var setting: String { "feature/" + rawValue }
}

extension HomeStore {
    /// Call it inside `locked`.
    func savedIsOn(_ feature: HomeFeature) throws -> Bool { try setting(feature.setting) == "on" }

    func isOn(_ feature: HomeFeature) throws -> Bool { try db.locked { try savedIsOn(feature) } }

    /// Turns on what nobody has decided about yet. Only tests need it.
    func start(with features: Set<HomeFeature>) throws {
        try db.locked { for feature in features where try setting(feature.setting) == nil { try set(feature.setting, to: "on") } }
    }

    /// Changes all of them or none, and notes only what is different now.
    func turn(_ changes: [HomeFeature: Bool], by admin: UUID) throws {
        try db.locked {
            try db.transaction {
                let actor = try active(admin)
                guard actor.role.managesHome else { throw HomeError.notAllowed }
                for feature in HomeFeature.allCases {
                    guard let on = changes[feature], try savedIsOn(feature) != on else { continue }
                    try set(feature.setting, to: on ? "on" : "off")
                    try note(on ? .featureOn : .featureOff, by: actor, feature.rawValue)
                }
            }
        }
    }
}

extension HomeServer {
    /// Whether Home asks scheduled questions. When the answer can't be read, nothing is sent.
    var runsPromptTasks: Bool { (try? store.isOn(.questions)) ?? false }
    /// Whether children can have accounts and ask.
    var childAccounts: Bool { (try? store.isOn(.children)) ?? false }

    private struct FeaturesView: Encodable {
        let children: Bool
        let questions: Bool
        let requests: Bool
        let devices: Bool
    }

    private func featuresView() throws -> Response {
        try Self.json(FeaturesView(children: try store.isOn(.children), questions: try store.isOn(.questions), requests: try store.isOn(.requests), devices: try devices.settings().on))
    }

    func addFeatures(to router: Router<BasicRequestContext>) {
        router.get("/api/features") { request, _ in
            _ = try self.reader(request)
            return try self.featuresView()
        }

        /// Only what is named changes.
        struct Change: Decodable {
            let children: Bool?
            let questions: Bool?
            let requests: Bool?
        }
        router.put("/api/admin/features") { request, _ in
            let form = try await self.adminForm(Change.self, request)
            var changes: [HomeFeature: Bool] = [:]
            changes[.children] = form.children
            changes[.questions] = form.questions
            changes[.requests] = form.requests
            try self.store.turn(changes, by: try self.admin(request).id)
            // From here on every new question of a child is refused, so none can start after these are stopped.
            if form.children == false {
                for child in try self.store.people() where child.role == .child { await self.replies.stopAll(of: child.id) }
            }
            return try self.featuresView()
        }
    }
}
