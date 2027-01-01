import ChatCore
import Foundation
import Hummingbird

/// Keeps a double click, or two admins at once, from paying for the same test twice.
actor ModelTestDesk {
    private var running: [ModelChoice] = []

    func begin(_ choice: ModelChoice) throws {
        guard !running.contains(choice) else { throw HomeError.busy("This model is already being tested. Wait for it to finish.") }
        running.append(choice)
    }

    func end(_ choice: ModelChoice) { running.removeAll { $0 == choice } }
}

/// Adds up a test's reply without keeping what it said.
private actor TestTally {
    private(set) var usage = TokenUsage()
    private(set) var bytes = 0

    func add(_ piece: ReplyPiece) {
        switch piece {
        case .text(let text): bytes += text.utf8.count
        case .usage(let counts): usage = TokenUsage(input: max(usage.input, counts.input), output: max(usage.output, counts.output))
        case .end: break
        }
    }
}

/// A test an admin starts by hand. It sends one short message in the same format as a chat, because a model can
/// be listed, and its key accepted, without being able to chat here.
extension HomeServer {
    private struct TestResult: Encodable {
        let provider: ProviderView
        let worked: Bool
        let message: String
    }

    func addModelTest(to router: Router<BasicRequestContext>) {
        struct Form: Decodable {
            let model: String
        }
        router.post("/api/admin/providers/:id/test") { request, context in
            let form = try await self.adminForm(Form.self, request)
            let actor = try self.admin(request)
            let provider = try self.store.provider(try Self.id(context))
            guard let model = try self.store.models(of: provider.id).first(where: { $0.id == form.model }) else {
                throw HomeError.missing("This model isn’t in the list any more. Update the list and try again.")
            }
            guard model.canChat else { throw HomeError.invalid("This model isn’t made for chat, so there is nothing to test.") }
            let choice = ModelChoice(provider: provider.id, model: model.id)
            try await self.modelTests.begin(choice)
            let problem: String?
            do {
                problem = try await self.tryOut(model, of: provider, bill: self.bill(request, actor, provider: provider, model: model.id))
            } catch {
                await self.modelTests.end(choice)
                throw error
            }
            await self.modelTests.end(choice)
            try self.store.record(.modelTested, by: actor, model.id, provider.name)
            // The role can change while the model is thinking.
            _ = try self.admin(request)
            return try Self.json(TestResult(provider: try self.view(try self.store.provider(provider.id)), worked: problem == nil,
                                            message: problem ?? "It answered. This model works."))
        }
    }

    /// Returns why the model couldn't answer, or nil if it did. It counts toward the admin's own usage and limit.
    private func tryOut(_ model: ProviderModel, of provider: Provider, bill: ReplyBill) async throws -> String? {
        let client = ProviderClient(provider: provider)
        let wanted = client.outputLimit(of: model)
        func request(_ output: Int) throws -> URLRequest {
            try client.replyRequest(model: model, messages: [Message(role: "user", text: "Reply with the word OK.")],
                                    instructions: "This is a connection test. Answer in one word.", output: output)
        }
        let booking = try bill.reserve(try request(wanted).httpBody?.count ?? 0, wanted), entry = booking.entry
        let tally = TestTally()
        var served = false
        do {
            let (_, _, body, cancel) = try await ProviderTransport.accepted(try request(booking.output))
            defer { cancel() }
            served = true
            let ending = try await client.read(body) { await tally.add($0) }
            let bytes = await tally.bytes
            bill.settle(entry, .served(await tally.usage, bytes: bytes, ProviderClient.ranOut(ending) ? .atLimit : .complete))
            if bytes == 0, ProviderClient.ranOut(ending) {
                try store.record(.ranOut, for: model.id, of: provider)
                return "The model was still thinking when it reached its length limit, so this test doesn’t show whether it can chat. You can test it again or try it in a chat."
            }
            guard bytes > 0 else {
                try store.record(.testFailed(.unsupported), for: model.id, of: provider)
                return ProviderClient.emptyNote(ending)
            }
            try store.record(.replied, for: model.id, of: provider)
            return nil
        } catch {
            let failure = error as? ProviderFailure ?? .interrupted
            bill.settle(entry, served || failure == .interrupted
                ? .served(await tally.usage, bytes: await tally.bytes, .brokenOff) : .notServed)
            try store.record(.testFailed(failure), for: model.id, of: provider)
            if ProviderRules.isThisMac(provider.address), [.rejected, .model].contains(failure) { return client.words(for: failure) }
            switch failure {
            case .unsupported, .tooLong: return "This model can’t take the messages Home sends, so it can’t chat here. Choose another model."
            case .format: return "The model’s answer came in a form Home can’t read, so it can’t chat here. Choose another model. If none work, check the provider’s type and address."
            case .rejected: return "The provider turned down the test without a clear reason, so this doesn’t show whether the model can chat. Check the account’s spending limit on the provider’s website, or try another model."
            case .denied: return "The provider doesn’t let your key use this model. Choose another model. If none work, check the key’s permissions on the provider’s website."
            case .model: return "The provider couldn’t find this model for your account. Choose another model."
            case .refused: return "The model answered by declining the test. It may still work in a chat."
            default: return client.words(for: failure)
            }
        }
    }
}
