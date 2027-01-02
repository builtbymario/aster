@preconcurrency import AVFoundation
import AsterKit
import Foundation
@preconcurrency import Speech

/// The speech recogniser of macOS 14 and 15. Only on the Mac: when the language has no local model it
/// fails instead of sending the person's voice to Apple.
struct RecognizerEngine: SpeechEngine {
    let permissions: [Permission] = [.speech]

    static func locales() -> Set<Locale> { SFSpeechRecognizer.supportedLocales() }
    static func supports(_ locale: Locale) -> Bool { SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true }
    private static func recognizer(_ locale: Locale) throws -> SFSpeechRecognizer {
        let name = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { throw AsterError(.unsupported, LF("El dictado no está disponible en %@ en este Mac.", name)) }
        guard recognizer.supportsOnDeviceRecognition else {
            throw AsterError(.unsupported, LF("Falta el dictado sin conexión en %@. Añade el idioma en Ajustes del Sistema → Teclado → Dictado.", name))
        }
        guard recognizer.isAvailable else { throw AsterError(.unsupported, L("El dictado no está disponible ahora. Vuelve a intentarlo en un momento.")) }
        return recognizer
    }
    func prepare(_ locale: Locale) async throws { _ = try Self.recognizer(locale) }
    func session(_ locale: Locale) async throws -> any SpeechSession { Session(try Self.recognizer(locale)) }

    private final class Session: SpeechSession {
        let texts: AsyncThrowingStream<String, any Error>
        private let request = Protected(SFSpeechAudioBufferRecognitionRequest())
        private let task: Protected<SFSpeechRecognitionTask?>

        init(_ recognizer: SFSpeechRecognizer) {
            let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
            texts = stream
            // Results go to a queue of its own, not to the main one.
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            recognizer.queue = queue
            let transcript = Protected(RestartingTranscript())
            task = Protected(request.withLock { request in
                request.shouldReportPartialResults = true
                request.addsPunctuation = true
                request.requiresOnDeviceRecognition = true
                return recognizer.recognitionTask(with: request) { @Sendable result, error in
                    if let result {
                        continuation.yield(transcript.withLock { $0.update(result.bestTranscription.formattedString) })
                        if result.isFinal { continuation.finish() }
                    }
                    if let error { continuation.finish(throwing: RecognizerEngine.isQuiet(error) ? nil : error) }
                }
            })
            // Keeps the recogniser alive for as long as somebody reads.
            continuation.onTermination = { @Sendable _ in _ = recognizer }
        }
        func feed(_ buffer: AVAudioPCMBuffer) { request.withLock { $0.append(buffer) } }
        func finish() async { request.withLock { $0.endAudio() } }
        func cancel() async { task.withLock { task in task?.cancel(); task = nil } }
    }

    /// "No speech" and cancelling end a dictation without being errors for the person.
    static func isQuiet(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == "kAFAssistantErrorDomain" && [203, 216, 301, 1110].contains(error.code) || error.domain == "kLSRErrorDomain" && error.code == 301
    }
}
