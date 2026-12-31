@preconcurrency import AVFoundation
import AsterKit
import Foundation

public enum DictationUpdate: Sendable, Hashable {
    /// Asking for permission or getting the model ready.
    case preparing
    case listening
    /// Everything said so far; later updates may correct it.
    case text(String)
    /// How loud it is now, 0…1, some 20 times a second.
    case level(Float)
    /// The last update, with the whole text. It does not come when nobody spoke or it was cancelled.
    case finished(String)
}

/// A language dictation knows.
public struct DictationLanguage: Sendable, Hashable, Identifiable {
    /// "es-ES": what `start` and `prepare` take.
    public var id: String
    /// In the language of the Mac: "Español (España)".
    public var name: String
    /// It can be used here. The first use may download Apple's model; `prepare` does it in advance.
    public var worksHere: Bool
}

/// Speech to text on this Mac, with the words appearing while the person speaks. One at a time:
/// starting another cancels the one before.
public final class Dictation: Sendable {
    public enum Mode: Sendable, Hashable {
        /// Ends by itself after a pause.
        case handsFree
        /// Lasts until `finish`, for push-to-talk.
        case holding
    }
    private let engine: @Sendable (Locale) async -> any SpeechEngine
    private let audio: any AudioSource
    private let ask: @Sendable (Permission) async -> Bool
    private let limits: DictationMachine.Limits
    /// How long to wait for the last words once the microphone is off.
    private let patience: Duration
    private let current = Protected<Run?>(nil)

    public convenience init() { self.init(engine: Self.best, audio: Microphone(), ask: { await $0.request() }) }
    init(engine: @escaping @Sendable (Locale) async -> any SpeechEngine, audio: any AudioSource, ask: @escaping @Sendable (Permission) async -> Bool, limits: DictationMachine.Limits = .init(), patience: Duration = .seconds(2)) {
        self.engine = engine; self.audio = audio; self.ask = ask; self.limits = limits; self.patience = patience
    }
    private static func best(_ locale: Locale) async -> any SpeechEngine {
        if #available(macOS 26, *), await AnalyzerEngine.supports(locale) { return AnalyzerEngine() }
        return RecognizerEngine()
    }

    /// Every language of Apple's recognisers, in alphabetical order.
    public static func languages() async -> [DictationLanguage] {
        var here: Set<String> = []
        if #available(macOS 26, *) { here = await Set(AnalyzerEngine.locales().map { $0.identifier(.bcp47) }) }
        let older = RecognizerEngine.locales().map { $0.identifier(.bcp47) }
        for id in older where !here.contains(id) && RecognizerEngine.supports(Locale(identifier: id)) { here.insert(id) }
        return here.union(older).map { id in
            let name = Locale.current.localizedString(forIdentifier: id) ?? id
            return DictationLanguage(id: id, name: name.prefix(1).localizedUppercase + name.dropFirst(), worksHere: here.contains(id))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Downloads the model of a language in advance, so the first dictation does not wait. `language`: "es", "en-GB"…
    public func prepare(language: String) async throws { let locale = Self.locale(for: language); try await engine(locale).prepare(locale) }

    public func start(language: String, mode: Mode = .handsFree) -> AsyncThrowingStream<DictationUpdate, any Error> {
        let (stream, updates) = AsyncThrowingStream<DictationUpdate, any Error>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let run = Run(updates: updates, machine: DictationMachine(mode: mode == .handsFree ? .handsFree : .holding, limits: limits), patience: patience)
        let previous = current.withLock { current in defer { current = run }; return current }
        previous?.cancel()
        run.begin { [engine, audio, ask] in try await Self.listen(run, Self.locale(for: language), engine, audio, ask) }
        // The interface went away.
        updates.onTermination = { reason in if case .cancelled = reason { run.cancel() } }
        return stream
    }
    /// Stops listening and delivers the last words.
    public func finish() { current.withLock { $0 }?.finish() }
    /// Stops at once and delivers nothing.
    public func cancel() { current.withLock { current in defer { current = nil }; return current }?.cancel() }

    private static func listen(_ run: Run, _ locale: Locale, _ engine: @Sendable (Locale) async -> any SpeechEngine, _ audio: any AudioSource, _ ask: @Sendable (Permission) async -> Bool) async throws {
        run.updates.yield(.preparing)
        let engine = await engine(locale)
        for permission in [.microphone] + engine.permissions where await !ask(permission) { throw permission.missing }
        let session = try await engine.session(locale)
        do {
            try Task.checkCancellation()
            guard run.adopt(session) else { throw CancellationError() }
            run.adopt(stop: try audio.start({ run.heard($0) }, failed: { _ in run.finish() }))
            run.updates.yield(.listening)
            for try await text in session.texts { run.recognized(text) }
            try Task.checkCancellation()
        } catch {
            run.stopAudio(); await session.cancel()
            // An engine that fails at the end does not take the words already written with it.
            if error is CancellationError || run.text.isEmpty { throw error }
        }
        run.stopAudio()
    }

    /// The person's own region when it speaks that language, otherwise a common one.
    static func locale(for language: String, current: Locale = .current) -> Locale {
        let wanted = Locale(identifier: language)
        if wanted.region != nil { return wanted }
        if current.language.languageCode == wanted.language.languageCode { return Locale(identifier: current.identifier(.bcp47)) }
        let regions = ["es": "ES", "en": "US", "fr": "FR", "de": "DE", "it": "IT", "pt": "PT", "ja": "JP", "zh": "CN", "ca": "ES"]
        return Locale(identifier: regions[language].map { language + "-" + $0 } ?? language)
    }
}

/// One dictation, reached from the audio thread, the recogniser and the interface.
private final class Run: Sendable {
    private struct State {
        var machine: DictationMachine
        var activity = VoiceActivity()
        var session: (any SpeechSession)?
        var stop: (@Sendable () -> Void)?
        var task: Task<Void, Never>?
        var ended = false
    }
    let updates: AsyncThrowingStream<DictationUpdate, any Error>.Continuation
    private let state: Protected<State>
    private let patience: Duration

    init(updates: AsyncThrowingStream<DictationUpdate, any Error>.Continuation, machine: DictationMachine, patience: Duration) {
        self.updates = updates; self.patience = patience; state = Protected(State(machine: machine))
    }
    var text: String { state.withLock { $0.machine.text } }

    func begin(_ work: @escaping @Sendable () async throws -> Void) {
        let task = Task {
            do {
                try await work()
                let text = text
                if !text.isEmpty { updates.yield(.finished(text)) }
                updates.finish()
            } catch is CancellationError { updates.finish() } catch { updates.finish(throwing: error) }
        }
        state.withLock { $0.task = task }
    }
    /// False when the person already let go or cancelled while it was getting ready.
    func adopt(_ session: any SpeechSession) -> Bool { state.withLock { state in guard !state.ended else { return false }; state.session = session; return true } }
    func adopt(stop: @escaping @Sendable () -> Void) {
        let late = state.withLock { state in if !state.ended { state.stop = stop }; return state.ended }
        if late { stop() }
    }

    func heard(_ buffer: AVAudioPCMBuffer) {
        let level = buffer.level
        let (session, decision) = state.withLock { state -> ((any SpeechSession)?, DictationMachine.Decision) in
            guard !state.ended else { return (nil, .go) }
            let voice = state.activity.isVoice(level: level)
            return (state.session, state.machine.heard(voice: voice, seconds: buffer.seconds))
        }
        guard let session else { return }
        session.feed(buffer)
        updates.yield(.level(VoiceActivity.meter(level)))
        switch decision { case .go: break; case .finish: finish(); case .abandon: cancel() }
    }
    func recognized(_ text: String) {
        let changed = state.withLock { state in state.machine.recognized(text) ? state.machine.text : nil }
        if let changed { updates.yield(.text(changed)) }
    }
    func finish() {
        let (session, task) = state.withLock { state -> ((any SpeechSession)?, Task<Void, Never>?) in
            guard !state.ended else { return (nil, nil) }
            state.ended = true
            return (state.session, state.task)
        }
        guard let session else { task?.cancel(); return }
        let patience = patience
        Task.detached { [self] in
            // Off the audio thread, which cannot stop itself.
            stopAudio()
            let limit = Task { try await Task.sleep(for: patience); await session.cancel() }
            await session.finish()
            await task?.value
            limit.cancel()
        }
    }
    func cancel() {
        let (session, task) = state.withLock { state in state.ended = true; return (state.session, state.task) }
        task?.cancel()
        Task.detached { [self] in stopAudio(); await session?.cancel() }
    }
    func stopAudio() { state.withLock { state in defer { state.stop = nil }; return state.stop }?() }
}
