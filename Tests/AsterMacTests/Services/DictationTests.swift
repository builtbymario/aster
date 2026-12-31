@preconcurrency import AVFoundation
import AsterKit
import Foundation
import Testing
@testable import AsterMac

/// A recogniser that writes a word for each piece of sound, and its corrected text at the end.
private final class FakeEngine: SpeechEngine, SpeechSession {
    let permissions: [Permission] = [.speech]
    let texts: AsyncThrowingStream<String, any Error>
    private let output: AsyncThrowingStream<String, any Error>.Continuation
    let state = Protected((heard: 0, cancelled: false))
    private let answers: Bool
    init(answers: Bool = true) { (texts, output) = AsyncThrowingStream.makeStream(); self.answers = answers }
    func prepare(_ locale: Locale) async throws {}
    func session(_ locale: Locale) async throws -> any SpeechSession { self }
    func feed(_ buffer: AVAudioPCMBuffer) {
        guard buffer.level > -40 else { return }
        let count = state.withLock { $0.heard += 1; return $0.heard }
        if answers { output.yield(Array(repeating: "palabra", count: count).joined(separator: " ")) }
    }
    func finish() async { let count = state.withLock { $0.heard }; if answers, count > 0 { output.yield("Final \(count)"); output.finish() } }
    func cancel() async { state.withLock { $0.cancelled = true }; output.finish(throwing: CancellationError()) }
    func fail() { output.finish(throwing: AsterError(.internalError, "x")) }
}
private final class FakeMicrophone: AudioSource {
    let receive = Protected<(@Sendable (AVAudioPCMBuffer) -> Void)?>(nil), failed = Protected<(@Sendable (any Error) -> Void)?>(nil)
    var isOn: Bool { receive.withLock { $0 != nil } }
    func start(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void, failed: @escaping @Sendable (any Error) -> Void) throws -> @Sendable () -> Void {
        self.receive.withLock { $0 = receive }; self.failed.withLock { $0 = failed }
        return { self.receive.withLock { $0 = nil } }
    }
    /// A tenth of a second of sound, loud or almost silent.
    func play(loud: Bool, times: Int = 1) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600) else { return }
        buffer.frameLength = 1_600
        for index in 0..<1_600 { buffer.floatChannelData?[0][index] = (loud ? 0.3 : 0.0001) * sin(Float(index) * 0.2) }
        for _ in 0..<times { receive.withLock { $0 }?(buffer) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct DictationTests {
    private func parts(answers: Bool = true, refused: Permission? = nil, patience: Duration = .seconds(5)) -> (Dictation, FakeEngine, FakeMicrophone) {
        let engine = FakeEngine(answers: answers), microphone = FakeMicrophone()
        return (Dictation(engine: { _ in engine }, audio: microphone, ask: { $0 != refused }, patience: patience), engine, microphone)
    }
    /// The updates without the levels, playing `script` once it listens.
    private func collect(_ stream: AsyncThrowingStream<DictationUpdate, any Error>, _ script: () -> Void) async throws -> [DictationUpdate] {
        var updates: [DictationUpdate] = []
        for try await update in stream {
            if case .level = update { continue }
            updates.append(update)
            if update == .listening { script() }
        }
        return updates
    }
    @Test func theWordsAppearAndItEndsAfterAPause() async throws {
        let (dictation, _, microphone) = parts()
        var updates: [DictationUpdate] = []
        for try await update in dictation.start(language: "es") {
            updates.append(update)
            if update == .listening { microphone.play(loud: true, times: 3) }
            // The pause counts from the last word that was written.
            if update == .text("palabra palabra palabra") { microphone.play(loud: false, times: 40) }
        }
        #expect(updates.first == .preparing && updates.contains(.text("palabra palabra")) && updates.last == .finished("Final 3"))
        #expect(!microphone.isOn)
    }
    @Test func pushToTalkLastsUntilReleased() async throws {
        let (dictation, _, microphone) = parts()
        let updates = try await collect(dictation.start(language: "es", mode: .holding)) {
            microphone.play(loud: true, times: 2); microphone.play(loud: false, times: 60); microphone.play(loud: true)
            dictation.finish()
        }
        #expect(updates.last == .finished("Final 3") && !microphone.isOn)
    }
    @Test func cancellingDeliversNothing() async throws {
        let (dictation, engine, microphone) = parts()
        let updates = try await collect(dictation.start(language: "es")) { microphone.play(loud: true, times: 3); dictation.cancel() }
        #expect(!updates.contains { if case .finished = $0 { return true }; return false })
        while microphone.isOn || !engine.state.withLock({ $0.cancelled }) { await Task.yield() }
    }
    @Test func nobodySpeaks() async throws {
        let (dictation, _, microphone) = parts()
        #expect(try await collect(dictation.start(language: "es")) { microphone.play(loud: false, times: 200) } == [.preparing, .listening])
    }
    @Test func aMissingPermissionIsExplained() async {
        for permission in [Permission.microphone, .speech] {
            let (dictation, _, microphone) = parts(refused: permission)
            await #expect { try await collect(dictation.start(language: "es")) {} } throws: { ($0 as? AsterError)?.code == .permissionMissing }
            #expect(!microphone.isOn)
        }
    }
    @Test func losingTheMicrophoneKeepsWhatWasSaid() async throws {
        let (dictation, _, microphone) = parts()
        let updates = try await collect(dictation.start(language: "es")) { microphone.play(loud: true, times: 2); microphone.failed.withLock { $0 }?(AsterError(.internalError, "x")) }
        #expect(updates.last == .finished("Final 2"))
    }
    @Test func anEngineThatFailsAtTheEndKeepsWhatWasSaid() async throws {
        let (dictation, engine, microphone) = parts()
        let updates = try await collect(dictation.start(language: "es")) { microphone.play(loud: true, times: 2); engine.fail() }
        #expect(updates.last == .finished("palabra palabra"))
    }
    @Test func anEngineThatNeverAnswersDoesNotHoldThePerson() async throws {
        let (dictation, engine, microphone) = parts(answers: false, patience: .milliseconds(20))
        _ = try await collect(dictation.start(language: "es", mode: .holding)) { microphone.play(loud: true, times: 2); dictation.finish() }
        #expect(engine.state.withLock { $0.cancelled })
    }
    @Test func theRegionOfThePerson() {
        #expect(Dictation.locale(for: "en-GB", current: Locale(identifier: "es_ES")).identifier(.bcp47) == "en-GB")
        #expect(Dictation.locale(for: "es", current: Locale(identifier: "es_MX")).identifier(.bcp47) == "es-MX")
        #expect(Dictation.locale(for: "es", current: Locale(identifier: "en_US")).identifier(.bcp47) == "es-ES")
    }
    @Test func listsTheLanguages() async throws {
        let languages = await Dictation.languages()
        #expect(Set(languages.map(\.id)).count == languages.count && languages.contains { $0.id == "es-ES" } && languages.allSatisfy { !$0.name.isEmpty })
    }
    @Test func changesTheSampleRateWithoutLosingSound() throws {
        let from = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)), to = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        var converter = PCMConverter(to: to), frames = 0
        for _ in 0..<50 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 4_800)); buffer.frameLength = 4_800
            for channel in 0..<2 { for index in 0..<4_800 { buffer.floatChannelData?[channel][index] = sin(Float(index) * 0.1) } }
            let converted = converter.convert(buffer)
            frames += Int(try #require(converted).frameLength)
        }
        #expect(abs(frames - 80_000) < 200)
    }
}

@Suite @MainActor struct SpeakerTests {
    @Test func theChosenVoiceReadsItsLanguage() throws {
        let voices = Speaker.voices(for: "en"), chosen = try #require(voices.last), speaker = Speaker()
        #expect(voices.allSatisfy { $0.language.hasPrefix("en-") } && voices.map(\.quality) == voices.map(\.quality).sorted(by: >))
        speaker.voice = chosen.id
        #expect(speaker.synthesisVoice(for: "en")?.identifier == chosen.id && speaker.synthesisVoice(for: "es")?.identifier != chosen.id)
        speaker.voice = "com.example.desinstalada"
        #expect(speaker.synthesisVoice(for: "en")?.identifier == Speaker.bestVoice(for: "en")?.identifier)
    }
    @Test func interruptingLeavesNothingToSay() {
        let speaker = Speaker()
        speaker.begin(language: "es"); speaker.add("Hola a todos. "); speaker.add("Esto es una prueba. "); speaker.stop()
        #expect(!speaker.isSpeaking)
        speaker.add("Tarde. ")
        #expect(!speaker.isSpeaking, "Text of an answer that was interrupted is not read")
    }
}
