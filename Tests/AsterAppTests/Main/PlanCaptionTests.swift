import AsterKit
import Foundation
import Testing
@testable import AsterApp

@Suite struct PlanCaptionTests {
    private nonisolated struct Directory: ModelDirectory {
        var vendors: [String]
        func connections() async -> [ModelConnection] { vendors.map { ModelConnection(id: $0 + "-1", name: $0, vendor: $0, kind: .plan) } }
        func refresh() async {}
        func reason(for ref: ModelRef, tier: ModelTier) async -> String? { ref.provider + " " + tier.rawValue }
        func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    }
    private nonisolated struct Router: ModelRouting {
        var provider: String
        func stream(_ request: ModelRequest, using route: ModelRoute, context: UsageContext) -> AsyncThrowingStream<ModelEvent, Error> { AsyncThrowingStream { $0.finish() } }
        func info(for ref: ModelRef) async -> ModelInfo? { nil }
        func resolve(_ route: ModelRoute) async throws -> ModelRef {
            if provider.isEmpty { throw AsterError(.unsupported, "") }
            return ModelRef(provider: provider, model: "m")
        }
    }
    private func page(_ route: ModelRoute, automatic: String = "", vendors: [String] = ["chatgpt", "openai"]) async -> String? {
        let shelf = ModelShelf(directory: Directory(vendors: vendors))
        await shelf.refresh()
        return await shelf.plan(for: route, router: Router(provider: automatic))?.usagePage?.absoluteString
    }

    @Test func theAutomaticChoicesSayWhatTheyWouldUse() async {
        let shelf = ModelShelf(directory: Directory(vendors: ["openai"]))
        await shelf.findAutomatic(Router(provider: "openai-1"))
        #expect(shelf.automatic.count == ModelTier.allCases.count)
        #expect(shelf.automatic[.fast] == .init(ref: .init(provider: "openai-1", model: "m"), reason: "openai-1 fast"))
        // Without anything that can answer, it says nothing rather than something old.
        await shelf.findAutomatic(Router(provider: ""))
        #expect(shelf.automatic.isEmpty)
    }
    /// Only a ChatGPT plan is announced: not OpenAI with a key, nor an automatic choice nobody knows yet.
    @Test func onlyTheChatGPTPlanIsAnnounced() async {
        let usage = "https://chatgpt.com/settings/usage"
        #expect(await page(.exact(.init(provider: "chatgpt-1", model: "m"))) == usage)
        #expect(await page(.automatic(.balanced), automatic: "chatgpt-1") == usage)
        #expect(await page(.exact(.init(provider: "openai-1", model: "m"))) == nil)
        #expect(await page(.automatic(.balanced), automatic: "openai-1") == nil)
        #expect(await page(.automatic(.balanced)) == nil)
        #expect(await page(.automatic(.balanced), automatic: "chatgpt-1", vendors: ["openai"]) == nil)
    }
}
