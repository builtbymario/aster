@preconcurrency import AVFoundation
import AsterKit
import Foundation
import Speech

/// Apple's speech model of macOS 26: on the Mac, for long and natural speech.
@available(macOS 26, *)
struct AnalyzerEngine: SpeechEngine {
    let permissions: [Permission] = []

    /// Whether this Mac and this language can use it.
    static func supports(_ locale: Locale) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        return await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil
    }
    static func locales() async -> [Locale] { SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales : [] }
    private static func transcriber(_ locale: Locale) async throws -> SpeechTranscriber {
        guard let found = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw AsterError(.unsupported, LF("El dictado no está disponible en %@ en este Mac.", Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)) }
        return SpeechTranscriber(locale: found, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }
    func prepare(_ locale: Locale) async throws { try await Self.install(for: Self.transcriber(locale)) }
    private static func install(for transcriber: SpeechTranscriber) async throws {
        do { try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall() } catch is CancellationError { throw CancellationError() } catch {
            throw AsterError(.network, L("No se ha podido descargar el modelo de dictado de Apple. Comprueba la conexión y vuelve a intentarlo."))
        }
    }

    func session(_ locale: Locale) async throws -> any SpeechSession {
        let transcriber = try await Self.transcriber(locale)
        try await Self.install(for: transcriber)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw AsterError(.unsupported, L("El dictado no está disponible ahora. Reinicia Aster y vuelve a intentarlo.")) }
        // Lingering keeps the model loaded a while, so the next dictation starts at once.
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)
        let (inputs, feeder) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: inputs)
        return Session(transcriber: transcriber, analyzer: analyzer, feeder: feeder, format: format)
    }

    private final class Session: SpeechSession {
        let texts: AsyncThrowingStream<String, any Error>
        private let analyzer: SpeechAnalyzer
        private let feeder: AsyncStream<AnalyzerInput>.Continuation
        private let converter: Protected<PCMConverter>

        init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, feeder: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) {
            self.analyzer = analyzer; self.feeder = feeder; converter = Protected(PCMConverter(to: format))
            texts = AsyncThrowingStream { continuation in
                let task = Task {
                    // A volatile result is replaced by the next one; a final one stays.
                    var settled = ""
                    do {
                        for try await result in transcriber.results {
                            let piece = String(result.text.characters)
                            continuation.yield(settled + piece)
                            if result.isFinal { settled += piece }
                        }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        func feed(_ buffer: AVAudioPCMBuffer) {
            // Inside the lock, so the pieces keep their order.
            converter.withLock { converter in if let converted = converter.convert(buffer) { feeder.yield(AnalyzerInput(buffer: converted)) } }
        }
        func finish() async {
            feeder.finish()
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        }
        func cancel() async { feeder.finish(); await analyzer.cancelAndFinishNow() }
    }
}
