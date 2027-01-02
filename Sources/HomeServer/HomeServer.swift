import ChatCore
import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import Logging

/// The home server: accounts, providers and chats for one household, reached from a browser.
/// It accepts connections from this Mac only. A private network's proxy on this Mac may bring in other devices once the owner turns that on.
public final class HomeServer: Sendable {
    public static let defaultPort = 8470

    private let current: CurrentStore
    var store: HomeStore { current.store }
    let replies = ReplyCenter()
    let signIns = SignInGuard()
    let imports = ImportDesk()
    let modelTests = ModelTestDesk()
    let backups = BackupDesk()
    let pulse = SchedulerPulse()
    let voice = VoiceDesk(HomeServer.macSpeech)
    let started = Date()
    /// Separate from sign-ins, so wrong guesses on the sign-in page don't hold up someone who is signed in.
    let confirmations = SignInGuard()
    /// Proves that whoever sets up the owner account opened the page from the app on this Mac.
    /// It follows from the key, so the app can make the same link when the server runs in the background.
    /// It is worth nothing once there is an owner.
    let setupCode: String
    private let presenceKey: SymmetricKey
    /// Lets no other device in until the owner turns that on.
    let devices: DeviceAccess
    let connections: Connections
    let folder: URL
    private let mainKey: Data
    let build: String
    let edition: HomeEdition
    private let port: Int
    let desktop: DesktopSource?
    /// Held for as long as this object lives.
    private let lock: FolderLock?

    /// Data in `folder` is encrypted with keys derived from `key`, which must be 32 bytes. Without `secrets`, nobody can connect an account.
    /// Waits for an earlier server to finish before it opens anything, so two never use the same files.
    public static func open(folder: URL, key: Data, build: String = "", port: Int = HomeServer.defaultPort,
                            desktop: DesktopSource? = nil, edition: HomeEdition = HomeEdition(), secrets: (any ConnectionSecrets)? = nil) async throws -> HomeServer {
        try await open(folder: folder, key: key, build: build, port: port, desktop: desktop, features: [], edition: edition, secrets: secrets)
    }

    /// For the test server, which only knows a made-up provider. It can't be called from outside this package.
    /// `features` are on from the start, unless someone turned them off. In the app only an admin turns them on.
    package static func open(folder: URL, key: Data, build: String, port: Int, desktop: DesktopSource?, features: Set<HomeFeature>,
                             edition: HomeEdition = HomeEdition(), secrets: (any ConnectionSecrets)? = nil,
                             destinations: ConnectorDestinations = .none) async throws -> HomeServer {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = try await FolderLock(folder)
        HomeStore.clearScratch(in: folder)
        try HomeStore.finishRestore(in: folder, key: key)
        return try HomeServer(folder: folder, key: key, build: build, port: port, lock: lock, desktop: desktop, features: features, edition: edition,
                              secrets: secrets, destinations: destinations)
    }

    init(folder: URL, key: Data, build: String = "", port: Int = HomeServer.defaultPort, lock: FolderLock? = nil, desktop: DesktopSource? = nil,
         features: Set<HomeFeature> = [], edition: HomeEdition = HomeEdition(),
         secrets: (any ConnectionSecrets)? = nil, connectors: [Connector] = [ExamplePlaylists.connector],
         kinds: ConnectorKinds = .standard, destinations: ConnectorDestinations = .none) throws {
        self.lock = lock
        self.desktop = desktop
        self.folder = folder
        let store = try HomeStore(folder: folder, key: key)
        try store.start(with: features)
        current = CurrentStore(store)
        // Before anyone sets up or restores a home here, so neither inherits a device.
        if try !store.hasOwner() {
            DeviceAccess.clear(in: folder)
            Connections.clear(in: folder, key: store.mainKey, secrets: secrets)
        }
        devices = try DeviceAccess(folder: folder, key: store.mainKey)
        connections = try Connections(folder: folder, key: store.mainKey, secrets: secrets, connectors: connectors, kinds: kinds,
                                      destinations: destinations)
        try connections.tidy { try store.canUseDevices($0) }
        mainKey = key
        setupCode = Self.setupCode(key)
        presenceKey = HomePresence.proofKey(key)
        self.build = build
        self.edition = edition
        self.port = port
    }

    public static func newKey() -> Data { Data.random(32) }

    /// Any database counts, so a new key is never made while someone's chats remain.
    public static func hasData(in folder: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.contains { $0.hasSuffix(".db") }
    }

    /// The page to open. Before setup it carries the one-time code after `#`, which browsers do not send or log.
    public func entrance() throws -> URL {
        Self.page(needsSetup: try !store.hasOwner(), code: setupCode, port: port)
    }

    static func page(needsSetup: Bool, code: String, port: Int) -> URL {
        URL(string: "http://127.0.0.1:\(port)/" + (needsSetup ? "#setup=" + code : ""))!
    }

    static func setupCode(_ key: Data) -> String {
        HomePresence.derive(key, "setup").withUnsafeBytes { Data($0) }.token
    }

    /// Saves what has arrived of every reply in progress. Call it before the app quits.
    public func endReplies() async { await replies.stopAll() }

    /// Serves until the surrounding task is cancelled.
    public func run(onReady: @escaping @Sendable () async -> Void) async throws {
        // Digests run here, so no browser or window needs to be open.
        let schedules = Task(priority: .utility) { await self.runSchedules() }
        let backups = Task(priority: .utility) { await self.runBackups() }
        let tidying = Task(priority: .utility) {
            while !Task.isCancelled {
                try? self.connections.forgetOld()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
        defer {
            schedules.cancel()
            backups.cancel()
            tidying.cancel()
        }
        do {
            try await application(onReady: onReady).runService(gracefulShutdownSignals: [])
        } catch {
            await replies.stopAll()
            throw error
        }
        await replies.stopAll()
    }

    func application(onReady: @escaping @Sendable () async -> Void = {}) -> some ApplicationProtocol {
        // Request lines are never logged. Only failures inside the web server itself are.
        var logger = Logger(label: "localGPT.home")
        logger.logLevel = .error
        return Application(router: router(),
                           configuration: .init(address: .hostname("127.0.0.1", port: port), serverName: nil),
                           onServerRunning: { _ in await onReady() }, logger: logger)
    }

    func router() -> Router<BasicRequestContext> {
        let router = Router()
        router.add(middleware: Door(devices: devices) { try self.store.canUseDevices($0) })
        addPages(to: router)
        addAccounts(to: router)
        addPeople(to: router)
        addFeatures(to: router)
        addDevices(to: router)
        addConnections(to: router)
        addChildren(to: router)
        addChildQuestions(to: router)
        addChildChats(to: router)
        addChildGuide(to: router)
        addLedger(to: router)
        addRates(to: router)
        addProviders(to: router)
        addBackup(to: router)
        addBackupPlan(to: router)
        addMigration(to: router)
        addMigrationImport(to: router)
        addScheduleHandoff(to: router)
        addChats(to: router)
        addChatActions(to: router)
        addTemplates(to: router)
        addNotices(to: router)
        addKnowledge(to: router)
        addPhotos(to: router)
        addChatFiles(to: router)
        addProjects(to: router)
        addCollections(to: router)
        addMemory(to: router)
        addDigests(to: router)
        addPromptTasks(to: router)
        addDiagnostics(to: router)
        addVoice(to: router)
        return router
    }

    func checkSetupCode(_ code: String) throws {
        guard SymmetricKey(data: Data(code.utf8)) == SymmetricKey(data: Data(setupCode.utf8)) else { throw HomeError.setupCode }
    }

    /// Takes the backup's data in place of an empty home. Fails if someone has set it up meanwhile.
    func replaceStore(with backup: URL, code: String) throws {
        try current.replace { try HomeStore.prepareRestore(backup, code: code, in: folder, key: mainKey) }
    }

    // MARK: Pages

    private func addPages(to router: Router<BasicRequestContext>) {
        // In the page itself, so it is marked from the first moment, also before anyone signs in.
        let index = edition.isStage
            ? Array(String(decoding: PackageResources.index_html, as: UTF8.self)
                .replacingOccurrences(of: "<title>localGPT Home</title>", with: "<title>\(edition.name)</title>")
                .replacingOccurrences(of: "<body>", with: "<body class=\"stage\">").utf8)
            : PackageResources.index_html
        let files: [(RouterPath, [UInt8], String)] = [
            ("/", index, "text/html; charset=utf-8"),
            ("/app.js", PackageResources.app_js, "text/javascript; charset=utf-8"),
            ("/style.css", PackageResources.style_css, "text/css; charset=utf-8"),
            // For a phone's home screen.
            ("/manifest.webmanifest", PackageResources.manifest_webmanifest, "application/manifest+json"),
            ("/icon-180.png", PackageResources.icon_180_png, "image/png"),
            ("/icon-192.png", PackageResources.icon_192_png, "image/png"),
            ("/icon-512.png", PackageResources.icon_512_png, "image/png")
        ]
        for (path, bytes, type) in files {
            router.get(path) { _, _ in
                Response(status: .ok, headers: [.contentType: type], body: .init(byteBuffer: ByteBuffer(bytes: bytes)))
            }
        }
    }

    // MARK: Accounts

    /// The page keeps the session and sends it itself. A cookie would also go to other servers on this Mac,
    /// because browsers share cookies between ports.
    static func session(_ request: Request) -> String? {
        guard let value = request.headers[.authorization], value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }

    func account(_ request: Request) throws -> Account {
        guard let token = Self.session(request), let account = try store.account(session: token) else {
            throw HomeError.signIn
        }
        return account
    }

    func admin(_ request: Request) throws -> Account {
        let account = try account(request)
        guard account.role.managesHome else { throw HomeError.notAllowed }
        return account
    }

    /// Reads a form from an admin. The role is checked again after the form has arrived, because a slow request
    /// could outlast it.
    func adminForm<T: Decodable>(_ type: T.Type, _ request: Request) async throws -> T {
        _ = try admin(request)
        let form = try await Self.body(type, request)
        _ = try admin(request)
        return form
    }

    func signedIn(_ account: Account, password: PasswordHash) throws -> Response {
        try Self.json(SignedIn(account: account, session: try startSession(for: account, password: password, on: DeviceAccess.current)))
    }

    /// A session made on another device works only together with that device's secret.
    func startSession(for account: Account, password: PasswordHash, on device: DeviceAccess.Caller?) throws -> String {
        guard let device else { return try store.createSession(for: account, password: password) }
        let token = Data.random(32).token, bound = device.bound(token)
        try devices.note(session: HomeStore.digest(bound), on: device.id)
        try store.createSession(for: account, password: password, token: bound)
        return token
    }

    private struct SignedIn: Encodable {
        let account: Account
        let session: String
    }

    private struct State: Encodable {
        let needsSetup: Bool
        let account: Account?
        /// True on another device that has to be enrolled before anyone can sign in there. Left out otherwise.
        var needsDevice: Bool?
        /// Only for someone who is signed in. Left out when the build has none.
        var version: String?
    }

    private func addAccounts(to router: Router<BasicRequestContext>) {
        router.get("/api/state") { request, _ in
            // Only a missing session means signed out. The page forgets everything then, so trouble must not look like it.
            let account: Account?
            do { account = try self.account(request) } catch HomeError.signIn { account = nil }
            return try Self.json(State(needsSetup: account == nil ? !self.store.hasOwner() : false, account: account,
                                        needsDevice: DeviceAccess.isUnknown ? true : nil,
                                        version: account == nil || self.edition.version.isEmpty ? nil : self.edition.version))
        }

        router.get("/api/presence/:challenge") { _, context in
            guard let challenge = context.parameters.get("challenge"), challenge.utf8.count <= 100 else {
                throw HomeError.invalid("This request is too large.")
            }
            return try Self.json(HomePresence(needsSetup: try !self.store.hasOwner(), build: self.build,
                                              challenge: challenge, key: self.presenceKey))
        }

        struct Setup: Decodable {
            let code: String
            let name: String
            let password: String
        }
        router.post("/api/setup") { request, _ in
            let form = try await Self.body(Setup.self, request)
            guard try !self.store.hasOwner() else { throw HomeError.setupDone }
            try self.checkSetupCode(form.code)
            let name = try ProviderRules.name(form.name)
            let password = try Self.newPassword(form.password)
            return try self.signedIn(try self.current.createOwner(name: name, password: password), password: password)
        }

        struct SignIn: Decodable {
            let name: String
            let password: String
        }
        router.post("/api/session") { request, _ in
            let form = try await Self.body(SignIn.self, request)
            let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count <= 60, form.password.count <= PasswordHash.lengths.upperBound else { throw HomeError.credentials }
            try await self.signIns.begin(name)
            // An unknown name does the same work, so timing does not reveal who has an account.
            let found = try self.store.account(named: name)
            let hash = found?.password ?? PasswordHash(salt: Data(count: 16), digest: Data(count: 32), rounds: PasswordHash.rounds)
            guard try hash.matches(form.password), let found else { throw HomeError.credentials }
            await self.signIns.succeeded(name)
            guard found.status == .active else { throw HomeError.accessOff }
            let response = try self.signedIn(found.account, password: hash)
            try self.store.record(.signedIn, by: found.account)
            return response
        }
        router.delete("/api/session") { request, _ in
            if let token = Self.session(request) { try self.store.endSession(token) }
            return Response(status: .noContent)
        }
    }

    // MARK: Providers

    /// What a browser may know about a provider. The key itself never leaves the server.
    struct ProviderView: Encodable {
        let id: UUID
        let name: String
        let kind: Provider.Kind
        let address: String
        let keyEnding: String
        let models: [ProviderModel]
        /// IDs to show first, when the provider documents which of its models chat.
        let documented: [String]?
        let health: ProviderHealth
        /// Whether something has shown that the provider accepts the key. Many list their models to anyone.
        let keyProven: Bool
    }

    func view(_ provider: Provider) throws -> ProviderView {
        let models = try store.models(of: provider.id)
        let documented = NvidiaCatalog.covers(provider.address)
            ? models.map(\.id).filter(NvidiaCatalog.chatModels.contains) : nil
        let health = try store.health(of: provider.id)
        return ProviderView(id: provider.id, name: provider.name, kind: provider.kind, address: provider.address.absoluteString,
                     keyEnding: String(provider.key.suffix(4)), models: models, documented: documented,
                     health: health, keyProven: health.provesKey(of: provider.kind))
    }

    private func addProviders(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/providers") { request, _ in
            _ = try self.admin(request)
            return try Self.json(try self.store.providers().map(self.view))
        }

        struct NewProvider: Decodable {
            let name: String
            let kind: Provider.Kind
            let address: String?
            let key: String
        }
        router.post("/api/admin/providers") { request, _ in
            let form = try await self.adminForm(NewProvider.self, request)
            let address = try ProviderRules.address(form.address, kind: form.kind)
            let provider = Provider(id: UUID(), name: try ProviderRules.name(form.name), kind: form.kind,
                                    address: address, key: try ProviderRules.key(form.key, address: address))
            // Nothing is saved until the provider has answered.
            let models = try await self.listModels(provider)
            let actor = try self.admin(request)
            try self.store.add(provider)
            try self.store.record(.providerAdded, by: actor, provider.name)
            try self.store.refresh(models, of: provider.id)
            try self.store.record(.listed, of: provider)
            return try Self.json(try self.view(provider))
        }
        addModelTest(to: router)

        struct Change: Decodable {
            let name: String?
            let address: String?
            let key: String?
        }
        router.patch("/api/admin/providers/:id") { request, context in
            _ = try self.admin(request)
            let old = try self.store.provider(try Self.id(context))
            let form = try await self.adminForm(Change.self, request)
            // Chats belong to a provider, so a new address would receive their history. It has to be a new provider.
            guard form.address == nil else {
                throw HomeError.invalid("A provider’s address can’t be changed. Add the new address as another provider.")
            }
            let provider = Provider(id: old.id, name: try form.name.map(ProviderRules.name) ?? old.name, kind: old.kind,
                                    address: old.address,
                                    key: try form.key.map { try ProviderRules.key($0, address: old.address) } ?? old.key)
            if provider.key != old.key {
                let models = try await self.listModels(provider)
                let actor = try self.admin(request)
                try self.store.replace(old, with: provider)
                try self.store.record(.keyReplaced, by: actor, provider.name)
                try self.store.refresh(models, of: provider.id)
                try self.store.record(.listed, of: provider)
            } else {
                try self.store.replace(old, with: provider)
                try self.store.record(.providerRenamed, by: try self.admin(request), provider.name, old.name)
            }
            return try Self.json(try self.view(provider))
        }
        router.delete("/api/admin/providers/:id") { request, context in
            let actor = try self.admin(request)
            let provider = try self.store.provider(try Self.id(context))
            try self.store.deleteProvider(provider.id)
            try self.store.record(.providerRemoved, by: actor, provider.name)
            return Response(status: .noContent)
        }
        router.post("/api/admin/providers/:id/refresh") { request, context in
            _ = try self.admin(request)
            let provider = try self.store.provider(try Self.id(context))
            try self.store.refresh(try await self.listModels(provider, saved: true), of: provider.id)
            try self.store.record(.listed, of: provider)
            return try Self.json(try self.view(provider))
        }

        struct ModelSwitch: Decodable {
            let model: String
            let enabled: Bool
        }
        router.put("/api/admin/providers/:id/models") { request, context in
            _ = try self.admin(request)
            let provider = try self.store.provider(try Self.id(context))
            let form = try await self.adminForm(ModelSwitch.self, request)
            guard ProviderRules.validModel(form.model) else { throw HomeError.invalid("Enter the model’s exact ID.") }
            guard !form.enabled || ProviderRules.canChat(form.model) else {
                throw HomeError.invalid("This model isn’t made for chat, so it can’t be turned on.")
            }
            try self.store.setModel(form.model, enabled: form.enabled, of: provider.id)
            try self.store.record(form.enabled ? .modelOn : .modelOff, by: try self.admin(request), form.model, provider.name)
            return try Self.json(try self.view(provider))
        }

        struct Instructions: Codable {
            let text: String
            var standard: String?
        }
        router.get("/api/admin/instructions") { request, _ in
            _ = try self.admin(request)
            return try Self.json(Instructions(text: try self.store.instructions(), standard: ChatInstructions.defaultText))
        }
        router.put("/api/admin/instructions") { request, _ in
            let form = try await self.adminForm(Instructions.self, request)
            guard form.text.utf8.count <= ChatInstructions.byteLimit else {
                throw HomeError.invalid("Keep the instructions under \(ChatInstructions.byteLimit) characters.")
            }
            try self.store.setInstructions(form.text)
            try self.store.record(.instructionsChanged, by: try self.admin(request))
            return try Self.json(form)
        }
    }

    /// A failure is remembered only for a provider and key that are already saved.
    private func listModels(_ provider: Provider, saved: Bool = false) async throws -> [ProviderModel] {
        let client = ProviderClient(provider: provider)
        do {
            do {
                return try ProviderClient.models(try await ProviderTransport.fetch(client.modelsRequest()))
            } catch let error as ProviderFailure {
                // No model is involved here, so a refusal is about the key.
                let failure = error == .denied ? .key : error
                if saved { try store.record(.failed(failure), of: provider) }
                throw failure
            }
        } catch ProviderFailure.key {
            throw HomeError.invalid("The provider didn’t accept this key. Check that you copied all of it.")
        } catch ProviderFailure.model {
            throw HomeError.invalid("The provider has no model list at this address. Check the web address.")
        } catch ProviderFailure.interrupted {
            throw HomeError.invalid("The provider didn’t finish answering. Try again in a moment.")
        } catch let failure as ProviderFailure {
            throw HomeError.invalid(failure.localizedDescription)
        }
    }

    // MARK: Chats

    private struct Choice: Encodable {
        let providerID: UUID
        let provider: String
        let model: String
        let label: String
        let trial: ProviderModel.Trial
        /// The one the project suggests, or else the one this person picked last.
        let preferred: Bool
        /// False only for that one, when it was turned off or removed. The page says so instead of choosing another.
        let available: Bool
        let standing: ModelStanding
    }

    private struct DemoChoice: Encodable {
        let provider = Demo.id
        let model = Demo.model
        let name = Demo.name
        let about = Demo.about
    }

    private struct ChatView: Encodable {
        let chat: ChatSummary
        let messages: [ChatMessage]
        /// False when the chat's provider or model is no longer offered.
        let available: Bool
        let notFound: Bool
        /// Nil in a demo chat, which has no model.
        let standing: ModelStanding?
        /// The chat's files that are still there. A chat that lost one can be read but not continued.
        let files: [FileView]
    }

    /// Says why a model can't be used, and never offers another in its place.
    func unavailable(_ provider: UUID, _ model: String) throws -> HomeError {
        switch ModelStanding(try store.models(of: provider).first { $0.id == model }) {
        case .removed: return .missing("This model or its provider was removed from this home. Start a new chat and choose another model.")
        default: return .missing("This model is turned off in this home. An admin can turn it on in Providers and models, or you can start a new chat with another one.")
        }
    }

    func usable(_ provider: UUID, _ model: String) throws -> (Provider, ProviderModel)? {
        guard let found = try store.providers().first(where: { $0.id == provider }),
              let choice = try store.models(of: provider).first(where: { $0.id == model && $0.enabled }) else { return nil }
        return (found, choice)
    }

    /// Children can ask only while child accounts are on. What they may ask is up to their rules.
    private func mayAsk(_ account: Account) -> Bool { account.role.canChat || childAccounts }

    func checkMayAsk(_ account: Account) throws {
        guard mayAsk(account) else { throw HomeError.childrenOff }
    }

    private func addChats(to router: Router<BasicRequestContext>) {
        router.get("/api/models") { request, _ in
            let account = try self.account(request)
            guard self.mayAsk(account) else { return try Self.json([Choice]()) }
            // A project's model isn't replaced by the person's own when it can't be used. They choose again.
            let suggested = try Self.project(request).flatMap { try self.store.settings(of: $0, for: account.id).model }
            let preferred = try suggested ?? self.store.preferredModel(of: account.id)
            var choices: [Choice] = [], gone: Choice?
            for provider in try self.store.providers() {
                for model in try self.store.models(of: provider.id) {
                    guard try self.store.mayUse(ModelChoice(provider: provider.id, model: model.id), account) else { continue }
                    let isPreferred = preferred == ModelChoice(provider: provider.id, model: model.id)
                    let choice = Choice(providerID: provider.id, provider: provider.name, model: model.id, label: model.label,
                                        trial: model.trial, preferred: isPreferred, available: model.enabled, standing: .init(model))
                    if model.enabled { choices.append(choice) } else if isPreferred { gone = choice }
                }
            }
            // A child isn't told which models others have.
            if let preferred, account.role.canChat, !choices.contains(where: \.preferred) {
                // Its provider may be gone too, and then only its ID is left.
                choices.append(gone ?? Choice(providerID: preferred.provider, provider: "", model: preferred.model, label: preferred.model,
                                              trial: .untried, preferred: true, available: false, standing: .removed))
            }
            return try Self.json(choices)
        }
        // Kept out of the models, so a page can't pick it when no model is left. Only a person's own choice starts it.
        router.get("/api/demo") { request, _ in
            guard try self.account(request).role.canChat else { throw HomeError.childChat }
            return try Self.json(DemoChoice())
        }
        router.put("/api/models/preferred") { request, _ in
            let form = try await Self.body(ModelChoice.self, request)
            let account = try self.account(request)
            try self.checkMayAsk(account)
            guard form.provider != Demo.id else { throw HomeError.invalid("The demo is chosen for one chat at a time.") }
            guard try self.store.mayUse(form, account) else { throw HomeError.childModel }
            guard try self.usable(form.provider, form.model) != nil else {
                throw try self.unavailable(form.provider, form.model)
            }
            try self.store.setPreferredModel(form, of: account.id)
            return Response(status: .noContent)
        }
        router.get("/api/chats") { request, _ in
            try Self.json(try self.store.chats(of: try self.account(request)).chats())
        }
        router.get("/api/chats/:id") { request, context in
            let account = try self.account(request)
            let chats = try self.store.chats(of: account)
            let chat = try chats.chat(try Self.id(context))
            let allowed = try chat.demo || self.store.mayUse(ModelChoice(provider: chat.providerID, model: chat.model), account)
            let model = allowed ? try self.usable(chat.providerID, chat.model)?.1 : nil
            let standing = chat.demo ? nil : allowed ? ModelStanding(try self.store.models(of: chat.providerID).first { $0.id == chat.model }) : .off
            return try Self.json(ChatView(chat: chat, messages: try chats.messages(in: chat.id),
                                          available: chat.demo ? account.role.canChat : model != nil, notFound: model?.trial == .notFound, standing: standing,
                                          files: try self.files(chat.files, for: account, project: chat.project) + self.chatFiles(chat.files, for: account)))
        }
        router.delete("/api/chats/:id") { request, context in
            let account = try self.account(request)
            let chats = try self.store.chats(of: account)
            let chat = try chats.chat(try Self.id(context))
            guard try self.store.rules(for: account)?.deletesChats != false else { throw HomeError.keptChat }
            await self.replies.stop(chat.id)
            let used = try chats.usedFiles(in: chat.id)
            try chats.delete(chat.id)
            // The chat is gone either way. What is left of its files goes with the next chance.
            await self.replies.alone { try? self.store.clearChatFiles(of: account, used) }
            return Response(status: .noContent)
        }

        struct Question: Decodable {
            /// Chosen by the page. The same one again returns the chat instead of asking the provider twice.
            let id: String?
            let chat: UUID?
            let provider: UUID?
            let model: String?
            let text: String
            let timeZone: String?
            /// The files to ask about from this question on. A chat keeps the ones it has when this is missing.
            let files: [UUID]?
            /// Starts the chat in this project. A chat stays where it started.
            let project: UUID?
            /// A question that a parent allowed once. The text has to be the same.
            let allowed: UUID?
            /// The person's own connections that the model may use for this question, and only for this one.
            let connections: [String]?
            /// Each one a JPEG in base64.
            let photos: [Data]?
        }
        router.post("/api/messages") { request, _ in
            let account = try self.account(request)
            try self.checkMayAsk(account)
            let form = try await Self.body(Question.self, request, upTo: account.role.canChat ? Photos.questionLimit : Self.formLimit)
            let photos = try Photos.checked(form.photos ?? [])
            let text = form.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HomeError.invalid("Write a message first.") }
            guard text.utf8.count <= 200_000 else { throw HomeError.invalid("This message is too long to send.") }
            let chats = try self.store.chats(of: account, startingIn: form.project)
            // A chat keeps the provider and model it started with. Its files can change with every question.
            var chat = try form.chat.map(chats.chat)
            var listed: Set<UUID> = []
            let changed = form.files?.filter { listed.insert($0).inserted }
            let before = Set(chat?.files ?? [])
            if let changed { chat?.files = changed }
            let project = chat == nil ? form.project : chat?.project
            if let project { try self.store.checkMember(account.id, of: project) }
            if let chat { try self.checkSources(of: chat, in: chats, for: account) }
            guard let provider = chat?.providerID ?? form.provider, let model = chat?.model ?? form.model else {
                throw HomeError.invalid("Choose a model first.")
            }
            if provider == Demo.id {
                guard model == Demo.model else { throw HomeError.invalid("Choose a model first.") }
                guard photos.isEmpty else { throw HomeError.invalid("The demo can’t look at photos. Choose a model to ask about them.") }
                guard form.files?.isEmpty != false else { throw HomeError.invalid("The demo can’t read files. Choose a model to ask about them.") }
                guard form.connections?.isEmpty != false else { throw HomeError.invalid("The demo can’t use connections. Choose a model for that.") }
                return try Self.json(try await self.replies.startDemo(
                    form.id.map { String($0.prefix(64)) }, person: account.id, store: chats, chat: chat?.id, prompt: text,
                    checkAccess: {
                        guard try self.account(request).role.canChat else { throw HomeError.childChat }
                        if let project { try self.store.checkMember(account.id, of: project) }
                    }))
            }
            guard try self.store.mayUse(ModelChoice(provider: provider, model: model), account) else { throw HomeError.childModel }
            guard let (chosen, choice) = try self.usable(provider, model) else {
                throw try self.unavailable(provider, model)
            }
            let files = chat?.files ?? form.files ?? []
            guard account.role.canChat || (files.isEmpty && photos.isEmpty) else { throw HomeError.childChat }
            let services = try self.services(form.connections ?? [], for: account, request)
            let zone = form.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
            var rules = try self.store.rules(for: account), check: QuestionCheck?
            if rules != nil {
                guard text.utf8.count <= Self.childQuestionLimit else { throw HomeError.invalid("This message is too long to send.") }
                if let allowed = form.allowed {
                    // Sent twice by the page. The first one used up the yes.
                    if let first = try await self.replies.earlier(form.id.map { String($0.prefix(64)) }, person: account.id, store: chats) { return try Self.json(first) }
                    try self.store.takeAllowed(allowed, of: account.id, chat: chat?.id, question: text)
                    // A parent said yes, so the AI isn't told to hold back either.
                    rules?.allow(self.store.guide.topics)
                } else {
                    check = try self.questionCheck(text, for: account, earlier: try chat.map { try chats.messages(in: $0.id) } ?? [], provider: chosen, model: choice,
                                                   bill: self.bill(request, account, provider: chosen, model: choice.id, checking: true))
                }
            }
            let instructions = ChatInstructions.forSend(text: ([ChatInstructions.joined(
                home: try self.store.instructions(),
                project: try project.map { try self.store.settings(of: $0, for: account.id).instructions } ?? ""), rules.map { self.store.guide.instructions(for: $0) }, services.isEmpty ? nil : ToolDesk.instructions].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: "\n\n"), at: Date(), in: zone, setting: ProviderClient(provider: chosen).setting(of: choice))
            do {
                let chat = try await self.replies.start(
                    form.id.map { String($0.prefix(64)) }, person: account.id, store: chats, chat: chat?.id, prompt: text,
                    // A child's question is checked by its words, which say nothing about a photo.
                    photos: account.role.canChat ? photos : nil, about: files.isEmpty ? nil : try self.question(about: files, for: account, project: project), choosing: chat == nil ? nil : changed,
                    // A file that this question took out of its chat goes, unless an answer cites it or another chat has it.
                    afterwards: { if changed != nil, !before.isEmpty { try? self.store.clearChatFiles(of: account, before) } },
                    remembering: { try self.memoryText(for: account, project: project) }, client: ProviderClient(provider: chosen), model: choice, instructions: instructions,
                    bill: self.bill(request, account, provider: chosen, model: choice.id, project: project), check: check,
                    tools: services.isEmpty ? nil : ToolDesk(offers: ToolDesk.offers(services), hasFiles: !files.isEmpty,
                                                             bill: self.bill(request, account, provider: chosen, model: choice.id, project: project, checking: true)) { offer, details in
                        // They may have signed out, or lost access, while the model wrote.
                        try self.same(account, request)
                        return try await self.connections.use(offer.tool, of: offer.service, details: details, for: account.id)
                    },
                    onSign: { try? self.store.record($0, for: choice.id, of: chosen) })
                await self.noteStart(of: chat.id, request)
                return try Self.json(chat)
            } catch {
                if let allowed = form.allowed, account.role == .child { try? self.store.returnAllowed(allowed, of: account.id) }
                throw (error as? ProviderFailure).map { HomeError.invalid($0.localizedDescription) } ?? error
            }
        }
        router.post("/api/chats/:id/stop") { request, context in
            let chat = try self.store.chats(of: try self.account(request)).chat(try Self.id(context))
            await self.replies.stop(chat.id)
            return Response(status: .noContent)
        }
        router.get("/api/chats/:id/reply") { request, context in
            let chat = try self.store.chats(of: try self.account(request)).chat(try Self.id(context))
            guard let events = await self.replies.watch(chat.id) else { return Response(status: .noContent) }
            return Response(status: .ok, headers: [.contentType: "text/event-stream"], body: .init { writer in
                for await event in events {
                    // The reply goes on for the person's other browsers, but not for one that was signed out.
                    guard let person = try? self.account(request) else { break }
                    // Nor for one whose person was removed from the project.
                    if let project = chat.project, (try? self.store.checkMember(person.id, of: project)) == nil { break }
                    let line = try JSONEncoder().encode(Update(event))
                    try await writer.write(ByteBuffer(string: "data: " + String(decoding: line, as: UTF8.self) + "\n\n"))
                }
                try await writer.finish(nil)
            })
        }
    }

    private struct Update: Encodable {
        var text: String?
        var state: ChatMessage.State?
        var note: String?
        var usage: TokenUsage?
        var tools: [ToolUse]?
        var asking: ToolQuestion?

        init(_ event: ReplyEvent) {
            switch event {
            case .text(let text): self.text = text
            case .tools(let tools, let asking): (self.tools, self.asking) = (tools, asking)
            case .finished(let state, let note, let usage): (self.state, self.note, self.usage) = (state, note, usage)
            }
        }
    }

    // MARK: Requests

    static func id(_ context: BasicRequestContext) throws -> UUID {
        guard let id = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
            throw HomeError.missing("This item doesn’t exist.")
        }
        return id
    }

    static let formLimit = 1024 * 1024

    static func body<T: Decodable>(_ type: T.Type, _ request: Request, upTo limit: Int = formLimit) async throws -> T {
        var request = request
        guard let buffer = try? await request.collectBody(upTo: limit) else {
            throw HomeError.invalid("This request is too large.")
        }
        guard let form = try? JSONDecoder().decode(type, from: Data(buffer.readableBytesView)) else {
            throw HomeError.invalid("Something was missing. Reload the page and try again.")
        }
        return form
    }

    static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Always in the same order, so the page can tell an unchanged answer from a changed one.
        encoder.outputFormatting = .sortedKeys
        return Response(status: status, headers: [.contentType: "application/json; charset=utf-8"],
                        body: .init(byteBuffer: ByteBuffer(bytes: try encoder.encode(value))))
    }
}

private final class CurrentStore: @unchecked Sendable {
    private let lock = NSLock()
    private var held: HomeStore
    private var restoring = false

    init(_ store: HomeStore) { held = store }

    var store: HomeStore {
        lock.lock()
        defer { lock.unlock() }
        return held
    }

    /// Refused while a backup is being restored, so neither can undo the other.
    func createOwner(name: String, password: PasswordHash) throws -> Account {
        try lock.withLock {
            try checkFree()
            // Nothing that is already here may reach the new owner.
            guard try !held.hasOwner() else { throw HomeError.setupDone }
            try HomeStore.setAsideStrays(in: held.folder)
            return try held.createOwner(name: name, password: password)
        }
    }

    /// The slow part runs without the lock, so the server goes on answering meanwhile.
    func replace(_ prepare: () throws -> PreparedRestore) throws {
        try lock.withLock {
            try checkFree()
            guard try !held.hasOwner() else { throw HomeError.setupDone }
            restoring = true
        }
        defer { lock.withLock { restoring = false } }
        let prepared = try prepare()
        try lock.withLock { held = try prepared.install() }
    }

    /// Call it with the lock.
    private func checkFree() throws {
        guard !restoring else { throw Self.busy }
        // The next start would put the backup in place of anything set up now.
        guard !HomeStore.isRestoreDecided(in: held.folder) else { throw HomeStore.unfinishedRestore }
    }

    private static let busy = HomeError.busy("A backup is being restored. Wait for it to finish.")
}

/// Turns away other websites that try to reach this server through the browser, and devices that aren't enrolled.
/// It also sets the page's security rules, and keeps internal error details out of replies.
struct Door: RouterMiddleware {
    typealias Context = BasicRequestContext

    let devices: DeviceAccess
    let canUseDevices: @Sendable (UUID) throws -> Bool

    private static let rules: HTTPFields = [
        .contentSecurityPolicy: "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; manifest-src 'self'; img-src 'self' data:; form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
        .xContentTypeOptions: "nosniff",
        .init("Referrer-Policy")!: "no-referrer",
        .init("Cross-Origin-Resource-Policy")!: "same-origin",
        .cacheControl: "no-store"
    ]

    /// Returns the private network's address when the request came through it.
    private func check(_ request: Request) throws -> String? {
        // A hostile site can point its own name at this Mac, so the name in the request must be a local one.
        let authority = request.head.authority ?? ""
        let host = authority.split(separator: ":", maxSplits: 1).first.map { $0.lowercased() }
        var remote: String?
        if host.map(["127.0.0.1", "localhost"].contains) != true {
            // Only the exact address the owner saved. Nothing else in the request says where it came from.
            guard let found = try devices.network(at: authority), !found.network.isPublic(request.headers) else { throw HomeError.notAllowed }
            remote = found.address
        }
        guard request.method != .get, request.method != .head else { return remote }
        guard request.headers[.origin] == remote ?? "http://" + authority else { throw HomeError.notAllowed }
        if request.method != .delete {
            // Neither type can be sent by another site's plain form.
            let type = request.headers[.contentType] ?? ""
            guard type.hasPrefix("application/json") || type == "application/octet-stream" else { throw HomeError.notAllowed }
        }
        return remote
    }

    private struct Problem: Encodable {
        let error: String
    }

    func handle(_ request: Request, context: Context,
                next: (Request, Context) async throws -> Response) async throws -> Response {
        var response: Response
        do {
            if try check(request) != nil {
                let (headers, caller) = try devices.admit(request.method, request.uri.path, request.headers, canUseDevices: canUseDevices)
                var head = request.head
                head.headerFields = headers
                let request = Request(head: head, body: request.body)
                response = try await DeviceAccess.$current.withValue(caller) {
                    try await DeviceAccess.$isUnknown.withValue(caller == nil) { try await next(request, context) }
                }
            } else {
                var head = request.head
                // Whoever has a lost device could work out its session, which must not open anything on the Mac.
                if HomeServer.session(request)?.hasPrefix(DeviceAccess.mark) == true { head.headerFields[.authorization] = nil }
                response = try await next(Request(head: head, body: request.body), context)
            }
        } catch let error as HomeError {
            response = try HomeServer.json(Problem(error: error.localizedDescription), status: .init(code: error.status))
        } catch let error as HTTPError {
            response = try HomeServer.json(Problem(error: "This page doesn’t exist."), status: error.status)
        } catch {
            response = try HomeServer.json(Problem(error: HomeError.storage.localizedDescription), status: .internalServerError)
        }
        for field in Self.rules { response.headers[field.name] = field.value }
        // Noticing that a page is gone uses up this connection, so the browser shouldn't send its next request on it.
        if request.uri.path == "/api/voice/text" { response.headers[.connection] = "close" }
        return response
    }
}
