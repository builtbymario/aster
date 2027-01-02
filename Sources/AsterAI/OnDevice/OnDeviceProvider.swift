import AsterKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's own model, which works without a connection and never sends anything out.
public enum OnDevice {
    public static let presetID = "apple"

    /// Adds the preset where the system has the model. Returns false elsewhere, and nothing is offered.
    @discardableResult public static func register(in factory: ProviderFactory) -> Bool {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return false }
        let preset = ProviderPreset(presetID, "Apple Intelligence", kind: .onDevice, wire: .custom, baseURL: "", auth: .none, docsURL: "https://support.apple.com/apple-intelligence",
                                    note: "El modelo de Apple en este Mac. Sin clave, sin coste y sin conexión; para textos cortos.")
        factory.register(preset) { FoundationModelProvider(id: $0.connection.id) }
        return true
        #else
        return false
        #endif
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
struct FoundationModelProvider: ModelProvider {
    let id: String
    let kind = ConnectionKind.onDevice
    static let model = "apple-intelligence"

    func models() async throws -> [ModelInfo] {
        try Self.checkAvailability()
        return [ModelInfo(ref: ModelRef(provider: id, model: Self.model), name: "Apple Intelligence", contextWindow: OnDevicePrompt.window, capabilities: [.structuredOutput])]
    }

    private static func checkAvailability() throws {
        switch SystemLanguageModel.default.availability {
        case .available: return
        case .unavailable(.deviceNotEligible): throw AsterError(.unsupported, L("Este Mac no es compatible con Apple Intelligence."))
        case .unavailable(.appleIntelligenceNotEnabled): throw AsterError(.notConfigured, L("Apple Intelligence está desactivado. Actívalo en Ajustes del Sistema › Apple Intelligence y Siri."))
        case .unavailable(.modelNotReady): throw AsterError(.modelUnavailable, L("El modelo de Apple Intelligence todavía se está descargando. Vuelve a intentarlo más tarde."))
        case .unavailable: throw AsterError(.modelUnavailable, L("Apple Intelligence no está disponible ahora."))
        }
    }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do { try await Self.answer(request) { continuation.yield($0) }; continuation.finish() } catch { continuation.finish(throwing: Self.explain(error)) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private static func answer(_ request: ModelRequest, _ emit: (ModelEvent) -> Void) async throws {
        try checkAvailability()
        let prompt = try OnDevicePrompt.text(request)
        let session = LanguageModelSession(instructions: request.instructions)
        let options = GenerationOptions(maximumResponseTokens: request.maxOutputTokens)
        if let schema = request.responseSchema {
            let guided = try GenerationSchema(root: try GuidedSchema(schema).dynamic, dependencies: [])
            emit(.text(try await session.respond(to: prompt, schema: guided, options: options).content.jsonString))
        } else {
            var written = ""
            // Each snapshot holds the whole answer so far.
            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                let whole = snapshot.content
                guard whole.count > written.count, whole.hasPrefix(written) else { continue }
                emit(.text(String(whole.dropFirst(written.count))))
                written = whole
            }
        }
        emit(.finished(.stop))
    }

    private static func explain(_ error: any Error) -> any Error {
        guard let failure = error as? LanguageModelSession.GenerationError else {
            return error is AsterError || error is CancellationError ? error : AsterError(.internalError, L("El modelo de este Mac no pudo responder. Vuelve a intentarlo."))
        }
        switch failure {
        case .exceededContextWindowSize: return AsterError(.contextTooLong, L("El texto es demasiado largo para el modelo de este Mac. Acórtalo o elige otro modelo."))
        case .guardrailViolation, .refusal: return AsterError(.refused, L("El modelo de este Mac se negó a responder. Reformula la petición o prueba otro modelo."))
        case .rateLimited, .concurrentRequests: return AsterError(.rateLimited, L("El modelo de este Mac está ocupado. Vuelve a intentarlo en un momento."))
        case .unsupportedLanguageOrLocale: return AsterError(.unsupported, L("El modelo de este Mac no habla ese idioma. Elige otro modelo."))
        case .assetsUnavailable: return AsterError(.modelUnavailable, L("El modelo de Apple Intelligence todavía se está descargando. Vuelve a intentarlo más tarde."))
        default: return AsterError(.server, L("El modelo de este Mac no pudo responder. Vuelve a intentarlo."))
        }
    }
}

@available(macOS 26.0, *)
private extension GuidedSchema {
    var dynamic: DynamicGenerationSchema {
        switch self {
        case .object(let name, let description, let properties):
            DynamicGenerationSchema(name: name, description: description, properties: properties.map {
                DynamicGenerationSchema.Property(name: $0.name, description: $0.description, schema: $0.schema.dynamic, isOptional: $0.isOptional)
            })
        case .array(let item, let minimum, let maximum): DynamicGenerationSchema(arrayOf: item.dynamic, minimumElements: minimum, maximumElements: maximum)
        case .choice(let name, let options): DynamicGenerationSchema(name: name, anyOf: options)
        case .string: DynamicGenerationSchema(type: String.self)
        case .integer: DynamicGenerationSchema(type: Int.self)
        case .number: DynamicGenerationSchema(type: Double.self)
        case .boolean: DynamicGenerationSchema(type: Bool.self)
        }
    }
}
#endif
