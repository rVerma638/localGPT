import CryptoKit
import Foundation
import Hummingbird

/// A bundle that an admin installs: instructions, templates and services to connect, in one file that people can read.
/// It holds no code, so installing one runs nothing, and it can only ask for what Home allows anyway. Each one starts off.
struct Plugin: Equatable {
    struct Template: Codable, Equatable {
        let name: String
        let text: String
    }

    /// Only a proposal. Adding it goes through the owner's own check, which asks the service again.
    struct Service: Codable, Equatable {
        let name: String
        let kind: String
        let address: String
        let tools: [String]
    }

    var name = ""
    var about = ""
    var instructions = ""
    var templates: [Template] = []
    var services: [Service] = []

    static let mostBytes = 32 * 1024
    static let instructionBytes = 1500
    static let aboutLimit = 500
    static let templateLimit = 20
    static let serviceLimit = 5
    /// How many a home keeps.
    static let limit = 10
    /// What the instructions of the plugins that are on may come to together.
    static let joinedBytes = 4096

    init(_ text: String) throws { self = try PluginReader(text).read() }
    private init() {}
    fileprivate static let empty = Plugin()

    /// Sent with a question while the plugin is on. The home's own instructions win.
    var instructionBlock: String {
        instructions.isEmpty ? "" : "Instructions from the plugin “\(name)”, which an admin of this home installed. Where they disagree with the ones above, follow the ones above.\n\n" + instructions
    }

    static func fingerprint(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
}

/// What is wrong in a plugin's file, and where.
struct PluginMistake: Error, Equatable {
    let line: Int
    let message: String
}

/// Reads a plugin's file strictly. It knows a title, four headings and three kinds of line in a service, and reports
/// anything else with its line, because a part that was skipped quietly could be what someone relied on.
///
///     # Garden helper
///     > A line like this is a note for whoever writes the file.
///     ## About
///     ## Instructions
///     ## Templates
///     ### Weekly plan
///     ## Services
///     ### Garden notes
///     - Kind: mcp
///     - Address: https://garden.example/mcp
///     - Tools: notes.read, notes.list
private struct PluginReader {
    private struct Line {
        let number: Int
        let text: String
    }

    private struct Section {
        let title: String
        let number: Int
        var lines: [Line] = []
        var parts: [Section] = []

        var text: String {
            let filled = lines.indices.filter { !lines[$0].text.isEmpty }
            guard let first = filled.first, let last = filled.last else { return "" }
            return lines[first...last].map(\.text).joined(separator: "\n")
        }
    }

    private enum Part: String, CaseIterable {
        case about = "About", instructions = "Instructions", templates = "Templates", services = "Services"
    }

    let text: String

    init(_ text: String) { self.text = text }

    func read() throws -> Plugin {
        guard text.utf8.count <= Plugin.mostBytes else { throw PluginMistake(line: 1, message: "The file is longer than \(Plugin.mostBytes / 1024) KB.") }
        var plugin = Plugin.empty
        let (title, sections) = try parse()
        plugin.name = title
        for section in sections {
            guard let part = Part.allCases.first(where: { same($0.rawValue, section.title) }) else {
                throw PluginMistake(line: section.number, message: "Home doesn’t know the heading “\(section.title)”. It knows About, Instructions, Templates and Services.")
            }
            switch part {
            case .about:
                try noParts(section)
                plugin.about = section.text
                guard plugin.about.count <= Plugin.aboutLimit else { throw PluginMistake(line: section.number, message: "Write the part About in up to \(Plugin.aboutLimit) characters.") }
            case .instructions:
                try noParts(section)
                plugin.instructions = section.text
                guard plugin.instructions.utf8.count <= Plugin.instructionBytes else {
                    throw PluginMistake(line: section.number, message: "The instructions are longer than \(Plugin.instructionBytes) bytes.")
                }
            case .templates:
                try noLines(section)
                plugin.templates = try section.parts.map(template)
                guard plugin.templates.count <= Plugin.templateLimit else { throw PluginMistake(line: section.number, message: "A plugin has at most \(Plugin.templateLimit) templates.") }
            case .services:
                try noLines(section)
                plugin.services = try section.parts.map(service)
                guard plugin.services.count <= Plugin.serviceLimit else { throw PluginMistake(line: section.number, message: "A plugin proposes at most \(Plugin.serviceLimit) services.") }
            }
        }
        guard !plugin.instructions.isEmpty || !plugin.templates.isEmpty || !plugin.services.isEmpty else {
            throw PluginMistake(line: 1, message: "The file has no instructions, templates or services.")
        }
        return plugin
    }

    private func same(_ one: String, _ other: String) -> Bool { one.caseInsensitiveCompare(other) == .orderedSame }

    /// The title and the sections, in the order of the file.
    private func parse() throws -> (String, [Section]) {
        var title: String?, found: [Section] = []
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n")
        for (index, raw) in plain.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            // Only text that a person can read and check. A tab or a control character could hide something.
            if let odd = raw.unicodeScalars.first(where: { $0 != "\t" && ([.control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator] as [Unicode.GeneralCategory]).contains($0.properties.generalCategory) }) {
                throw PluginMistake(line: number, message: "This line has a character that can’t be seen (U+\(String(odd.value, radix: 16, uppercase: true))).")
            }
            let line = Line(number: number, text: raw.trimmingCharacters(in: .whitespaces))
            if line.text.hasPrefix(">") { continue }
            if line.text.hasPrefix("#") {
                let depth = line.text.prefix { $0 == "#" }.count, name = line.text.dropFirst(depth).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, (1...3).contains(depth), line.text.dropFirst(depth).first == " " else {
                    throw PluginMistake(line: number, message: "A heading starts with #, ## or ###, a space and a name.")
                }
                switch depth {
                case 1:
                    guard title == nil, found.isEmpty else { throw PluginMistake(line: number, message: "The name with # comes once, at the top.") }
                    guard name.count <= 60 else { throw PluginMistake(line: number, message: "Give the plugin a name of up to 60 characters.") }
                    title = name
                case 2:
                    guard title != nil else { throw PluginMistake(line: number, message: "Start the file with # and the plugin’s name.") }
                    guard !found.contains(where: { same($0.title, name) }) else { throw PluginMistake(line: number, message: "The heading “\(name)” is there twice.") }
                    found.append(Section(title: name, number: number))
                default:
                    guard let last = found.indices.last else { throw PluginMistake(line: number, message: "“\(name)” needs a heading with ## above it.") }
                    guard !found[last].parts.contains(where: { same($0.title, name) }) else { throw PluginMistake(line: number, message: "“\(name)” is there twice.") }
                    found[last].parts.append(Section(title: name, number: number))
                }
                continue
            }
            guard let last = found.indices.last else {
                guard line.text.isEmpty else {
                    throw PluginMistake(line: number, message: title == nil ? "Start the file with # and the plugin’s name." : "This text needs a heading with ## above it.")
                }
                continue
            }
            if let part = found[last].parts.indices.last { found[last].parts[part].lines.append(line) } else { found[last].lines.append(line) }
        }
        guard let title else { throw PluginMistake(line: 1, message: "Start the file with # and the plugin’s name.") }
        return (title, found)
    }

    private func noParts(_ section: Section) throws {
        if let part = section.parts.first { throw PluginMistake(line: part.number, message: "“\(section.title)” has no headings with ### under it.") }
    }

    private func noLines(_ section: Section) throws {
        if let line = section.lines.first(where: { !$0.text.isEmpty }) {
            throw PluginMistake(line: line.number, message: "This text needs a heading with ### above it. Start the line with > if it is a note.")
        }
    }

    private func template(_ section: Section) throws -> Plugin.Template {
        guard section.title.count <= 60 else { throw PluginMistake(line: section.number, message: "Give the template a name of up to 60 characters.") }
        let text = section.text
        guard !text.isEmpty else { throw PluginMistake(line: section.number, message: "The template “\(section.title)” has no text.") }
        guard text.utf8.count <= 20_000 else { throw PluginMistake(line: section.number, message: "The template “\(section.title)” is too long.") }
        return Plugin.Template(name: section.title, text: text)
    }

    private func service(_ section: Section) throws -> Plugin.Service {
        guard section.title.count <= 60 else { throw PluginMistake(line: section.number, message: "Give the service a name of up to 60 characters.") }
        var kind: String?, address: String?, tools: [String]?
        for line in section.lines where !line.text.isEmpty {
            guard line.text.hasPrefix("- "), let colon = line.text.firstIndex(of: ":") else {
                throw PluginMistake(line: line.number, message: "Write each line of a service as - Kind:, - Address: or - Tools:.")
            }
            let key = line.text.dropFirst(2)[..<colon].trimmingCharacters(in: .whitespaces), value = line.text[line.text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key.lowercased() {
            case "kind" where kind == nil:
                guard ["mcp", "direct"].contains(value.lowercased()) else { throw PluginMistake(line: line.number, message: "The kind is mcp or direct.") }
                kind = value.lowercased()
            case "address" where address == nil:
                // A plugin never carries a sign-in. Each person connects their own account.
                guard value.utf8.count <= 500, let parts = URLComponents(string: value), parts.url != nil, ["https", "http"].contains(parts.scheme ?? ""), parts.host?.isEmpty == false,
                      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
                    throw PluginMistake(line: line.number, message: "Give a web address that starts with https:// and has no name, password or ? in it.")
                }
                address = value
            case "tools" where tools == nil:
                let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard !names.isEmpty, names.count <= 40, names.allSatisfy(OutsideText.isToolName), Set(names).count == names.count else {
                    throw PluginMistake(line: line.number, message: "List the tools by their names, with commas between them.")
                }
                tools = names
            case "kind", "address", "tools": throw PluginMistake(line: line.number, message: "“\(key)” is there twice.")
            default: throw PluginMistake(line: line.number, message: "Home doesn’t know “\(key)”. A service has a Kind, an Address and Tools, and never a key or a password.")
            }
        }
        guard let kind, let address, let tools else {
            throw PluginMistake(line: section.number, message: "The service “\(section.title)” needs a Kind, an Address and Tools.")
        }
        return Plugin.Service(name: section.title, kind: kind, address: address, tools: tools)
    }
}

/// A plugin as the home keeps it: the file exactly as an admin read it, and whether it is on.
struct InstalledPlugin: Codable, Equatable {
    let id: UUID
    let text: String
    var on: Bool
}

extension HomeStore {
    private static var pluginSetting: String { "plugins" }
    private static var goneAway: HomeError { .missing("This plugin has been removed.") }

    /// Call it inside `locked`. One that this build can't read is left out, and stays saved.
    private func savedPlugins() throws -> [InstalledPlugin] {
        guard let text = try setting(Self.pluginSetting) else { return [] }
        return (try? JSONDecoder().decode([InstalledPlugin].self, from: Data(text.utf8))) ?? []
    }

    private func savePlugins(_ plugins: [InstalledPlugin]) throws {
        try set(Self.pluginSetting, to: String(decoding: try JSONEncoder().encode(plugins), as: UTF8.self))
    }

    func plugins() throws -> [InstalledPlugin] { try db.locked { try savedPlugins() } }

    /// Only an admin. `fingerprint` is of the text that they read, so what is kept is what they saw. It starts off.
    func installPlugin(_ text: String, fingerprint: String, by admin: UUID) throws -> [InstalledPlugin] {
        guard Plugin.fingerprint(text) == fingerprint else { throw HomeError.invalid("The file changed after you read it. Read it again before installing it.") }
        let plugin = try Self.readPlugin(text)
        return try db.locked {
            try db.transaction {
                let actor = try active(admin)
                guard actor.role.managesHome else { throw HomeError.notAllowed }
                var all = try savedPlugins()
                guard all.count < Plugin.limit else { throw HomeError.invalid("This home has \(Plugin.limit) plugins. Remove one first.") }
                guard !all.contains(where: { (try? Plugin($0.text))?.name.caseInsensitiveCompare(plugin.name) == .orderedSame }) else {
                    throw HomeError.invalid("A plugin called “\(plugin.name)” is installed already. Remove it first.")
                }
                all.append(InstalledPlugin(id: UUID(), text: text, on: false))
                try savePlugins(all)
                try note(.pluginInstalled, by: actor, plugin.name)
                return all
            }
        }
    }

    func turnPlugin(_ id: UUID, on: Bool, by admin: UUID) throws -> [InstalledPlugin] {
        try db.locked {
            try db.transaction {
                let actor = try active(admin)
                guard actor.role.managesHome else { throw HomeError.notAllowed }
                var all = try savedPlugins()
                guard let index = all.firstIndex(where: { $0.id == id }) else { throw Self.goneAway }
                guard all[index].on != on else { return all }
                let plugin = try Self.readPlugin(all[index].text)
                all[index].on = on
                if on {
                    let joined = all.filter(\.on).compactMap { try? Plugin($0.text).instructionBlock }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                    guard joined.utf8.count <= Plugin.joinedBytes else {
                        throw HomeError.invalid("With the plugins that are on, the instructions would be longer than \(Plugin.joinedBytes / 1024) KB. Turn another plugin off first.")
                    }
                }
                try savePlugins(all)
                try note(on ? .pluginOn : .pluginOff, by: actor, plugin.name)
                return all
            }
        }
    }

    func removePlugin(_ id: UUID, by admin: UUID) throws -> [InstalledPlugin] {
        try db.locked {
            try db.transaction {
                let actor = try active(admin)
                guard actor.role.managesHome else { throw HomeError.notAllowed }
                var all = try savedPlugins()
                guard let index = all.firstIndex(where: { $0.id == id }) else { throw Self.goneAway }
                let removed = all.remove(at: index)
                try savePlugins(all)
                try note(.pluginRemoved, by: actor, (try? Plugin(removed.text))?.name ?? "")
                return all
            }
        }
    }

    /// The plugins that are on. A child gets none of them, so none can change what a child's rules say.
    func pluginsOn(for role: Role) throws -> [Plugin] {
        guard role.canChat else { return [] }
        return try plugins().filter(\.on).compactMap { try? Plugin($0.text) }
    }

    /// Their instructions, after the home's own.
    func homeInstructions(for role: Role) throws -> String {
        let home = try instructions(), added = try pluginsOn(for: role).map(\.instructionBlock)
        return ([home] + added).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func readPlugin(_ text: String) throws -> Plugin {
        do { return try Plugin(text) } catch let mistake as PluginMistake { throw HomeError.invalid("Line \(mistake.line): \(mistake.message)") }
    }
}

extension HomeServer {
    private struct PluginView: Encodable {
        let id: UUID?
        let name: String
        let about: String
        let instructions: String
        let templates: [Plugin.Template]
        let services: [Plugin.Service]
        let on: Bool
        /// The whole file, for someone to read before they decide.
        let text: String
        let fingerprint: String

        init(_ plugin: Plugin, id: UUID?, on: Bool, text: String) {
            self.id = id
            name = plugin.name
            about = plugin.about
            instructions = plugin.instructions
            templates = plugin.templates
            services = plugin.services
            self.on = on
            self.text = text
            fingerprint = Plugin.fingerprint(text)
        }
    }

    private struct PluginsView: Encodable {
        let plugins: [PluginView]
        /// Whether this person may add a plugin's services. Adding a service is the owner's.
        let addsServices: Bool
    }

    private func pluginsView(_ installed: [InstalledPlugin], for account: Account) throws -> Response {
        try Self.json(PluginsView(plugins: installed.compactMap { item in (try? Plugin(item.text)).map { PluginView($0, id: item.id, on: item.on, text: item.text) } },
                                  addsServices: account.role == .owner))
    }

    private static func plugin(_ context: BasicRequestContext) throws -> UUID {
        guard let id = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else { throw HomeError.missing("This plugin has been removed.") }
        return id
    }

    func addPlugins(to router: Router<BasicRequestContext>) {
        struct Text: Decodable {
            let text: String
        }
        struct Install: Decodable {
            let text: String
            let fingerprint: String
        }
        struct Turn: Decodable {
            let on: Bool
        }
        struct Pick: Decodable {
            let name: String
        }
        struct Shown: Encodable {
            let plugin: String
            let name: String
            let text: String
        }
        router.get("/api/admin/plugins") { request, _ in
            let admin = try self.admin(request)
            return try self.pluginsView(try self.store.plugins(), for: admin)
        }
        // Reads a file and shows what is in it. Nothing is saved.
        router.post("/api/admin/plugins/read") { request, _ in
            let form = try await self.adminForm(Text.self, request)
            return try Self.json(PluginView(try HomeStore.readPlugin(form.text), id: nil, on: false, text: form.text))
        }
        router.post("/api/admin/plugins") { request, _ in
            let form = try await self.adminForm(Install.self, request)
            let admin = try self.admin(request)
            return try self.pluginsView(try self.store.installPlugin(form.text, fingerprint: form.fingerprint, by: admin.id), for: admin)
        }
        router.put("/api/admin/plugins/:id") { request, context in
            let form = try await self.adminForm(Turn.self, request)
            let admin = try self.admin(request)
            return try self.pluginsView(try self.store.turnPlugin(try Self.plugin(context), on: form.on, by: admin.id), for: admin)
        }
        router.delete("/api/admin/plugins/:id") { request, context in
            let admin = try self.admin(request)
            return try self.pluginsView(try self.store.removePlugin(try Self.plugin(context), by: admin.id), for: admin)
        }
        // A service that a plugin proposes is added like any other: by the owner, after Home asks the service again, and off.
        router.post("/api/admin/plugins/:id/services") { request, context in
            _ = try self.owner(request)
            let form = try await Self.body(Pick.self, request)
            let owner = try self.owner(request), id = try Self.plugin(context)
            guard let installed = try self.store.plugins().first(where: { $0.id == id }) else { throw HomeError.missing("This plugin has been removed.") }
            let plugin = try HomeStore.readPlugin(installed.text)
            guard let service = plugin.services.first(where: { $0.name == form.name }) else { throw HomeError.missing("This plugin has no such service.") }
            let name = try ProviderRules.name(service.name)
            try await self.connections.add(name: name, kind: service.kind, address: service.address, tools: service.tools) { _ = try self.owner(request) }
            try self.store.record(.connectionAdded, by: owner, name)
            return try self.pluginsView(try self.store.plugins(), for: owner)
        }
        // Templates of the plugins that are on, beside a person's own. They aren't copied, so turning a plugin off removes them.
        router.get("/api/plugins/templates") { request, _ in
            let account = try self.reader(request)
            return try Self.json(try self.store.pluginsOn(for: account.role).flatMap { plugin in plugin.templates.map { Shown(plugin: plugin.name, name: $0.name, text: $0.text) } })
        }
    }
}
