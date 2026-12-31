import AsterKit
import Foundation
import Testing
@testable import AsterAI

@Suite struct OnDeviceTests {
    private func request(_ messages: [ChatMessage], tools: [ToolSpec] = []) -> ModelRequest { ModelRequest(model: "apple-intelligence", messages: messages, tools: tools) }

    @Test func aShortConversationBecomesOneText() throws {
        #expect(try OnDevicePrompt.text(request([ChatMessage(role: .user, text: " Título ")])) == "Título")
        let text = try OnDevicePrompt.text(request([ChatMessage(role: .user, text: "Hola"), ChatMessage(role: .assistant, text: "¿Sí?"), ChatMessage(role: .user, text: "Resume")]))
        #expect(text.contains("User: Hola\nAssistant: ¿Sí?") && text.hasSuffix("Resume"))
    }
    @Test func whatDoesNotFitIsRefusedBeforeStarting() {
        func code(_ request: ModelRequest) -> AsterError.Code? { do { _ = try OnDevicePrompt.text(request); return nil } catch { return (error as? AsterError)?.code } }
        #expect(code(request([ChatMessage(role: .user, text: String(repeating: "largo ", count: 4000))])) == .contextTooLong)
        #expect(code(request([ChatMessage(role: .user, text: "x")], tools: [CodecTests.weather])) == .unsupported)
        #expect(code(request([])) == .invalidInput)
    }
    @Test func readsTheSchemasItCanExpress() throws {
        let schema: JSONValue = ["type": "object", "required": ["urgency"], "properties": ["urgency": ["type": "string", "enum": ["low", "high"]], "tags": ["type": "array", "maxItems": 3, "items": ["type": "string"]]]]
        #expect(try GuidedSchema(schema) == .object(name: "Answer", description: nil, [
            .init(name: "tags", description: nil, schema: .array(.string, minimum: nil, maximum: 3), isOptional: true),
            .init(name: "urgency", description: nil, schema: .choice(name: "Answer_urgency", ["low", "high"]), isOptional: false),
        ]))
        #expect(throws: AsterError.self) { try GuidedSchema(["anyOf": [["type": "string"]]]) }
    }
}
