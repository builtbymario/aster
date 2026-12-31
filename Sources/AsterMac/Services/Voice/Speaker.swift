@preconcurrency import AVFoundation
import Foundation
import NaturalLanguage

/// Reads answers aloud with the voices of macOS, sentence by sentence while they are being written.
@MainActor public final class Speaker {
    /// Called when it starts and when it falls silent.
    public var onChange: ((Bool) -> Void)?
    public private(set) var isSpeaking = false { didSet { if oldValue != isSpeaking { onChange?(isSpeaking) } } }
    /// 1 is the usual speed of macOS.
    public var speed: Float = 1
    /// The `id` of the voice the person chose, for texts in its language. nil, or a voice that is no
    /// longer installed, means the best one of each language.
    public var voice: String?

    private let synthesizer = AVSpeechSynthesizer()
    private let observer = Observer()
    private var sentences = SentenceQueue()
    private var language = "es"
    private var pending: Set<ObjectIdentifier> = []
    private var isOpen = false
    private var best: [String: AVSpeechSynthesisVoice] = [:]

    public init() {
        synthesizer.delegate = observer
        observer.ended = { [weak self] id in Task { @MainActor in self?.ended(id) } }
    }

    /// Starts an answer that arrives in pieces: then `add` each one and `finish`. It interrupts what it was saying.
    public func begin(language: String) { stop(); self.language = language; isOpen = true }
    public func add(_ text: String) { if isOpen { speak(sentences.add(text)) } }
    public func finish() {
        guard isOpen else { return }
        isOpen = false; speak(sentences.finish())
        if pending.isEmpty { isSpeaking = false }
    }
    public func say(_ text: String, language: String) { begin(language: language); add(text); finish() }
    /// Silence at once, in the middle of a word.
    public func stop() {
        isOpen = false; sentences = SentenceQueue(); pending = []
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    private func speak(_ texts: [String]) {
        for text in texts {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = synthesisVoice(for: Self.language(of: text, usual: language))
            utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * speed, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            pending.insert(ObjectIdentifier(utterance)); observer.keep(utterance)
            isSpeaking = true
            synthesizer.speak(utterance)
        }
    }
    private func ended(_ id: ObjectIdentifier) {
        guard pending.remove(id) != nil else { return }
        // Between two sentences of an answer still arriving it is only waiting.
        if pending.isEmpty, !isOpen { isSpeaking = false }
    }

    // MARK: Voices

    /// A voice installed on this Mac.
    public struct Voice: Sendable, Hashable, Identifiable {
        public enum Quality: Int, Sendable, Hashable, Comparable {
            case basic, enhanced, premium
            public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
        }
        public var id: String
        public var name: String
        /// "es-ES".
        public var language: String
        public var quality: Quality
    }
    /// The best ones first. `language`: "es" for every accent, "es-MX" for one, nil for all.
    public nonisolated static func voices(for language: String? = nil) -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices().filter { voice in !voice.voiceTraits.contains(.isNoveltyVoice) && (language.map { voice.language == $0 || voice.language.hasPrefix($0 + "-") } ?? true) }
            .map { Voice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality == .premium ? .premium : $0.quality == .enhanced ? .enhanced : .basic) }
            .sorted { ($1.quality, $0.language, $0.name) < ($0.quality, $1.language, $1.name) }
    }
    func synthesisVoice(for language: String) -> AVSpeechSynthesisVoice? {
        if let voice, let chosen = AVSpeechSynthesisVoice(identifier: voice), chosen.language.prefix(2) == language.prefix(2) { return chosen }
        if let known = best[language] { return known }
        let found = Self.bestVoice(for: language) ?? AVSpeechSynthesisVoice(language: language)
        best[language] = found
        return found
    }
    /// An English sentence inside a Spanish answer is read in English, when it is long enough to be sure.
    nonisolated static func language(of text: String, usual: String) -> String {
        guard text.count >= 40 else { return usual }
        let recognizer = NLLanguageRecognizer(); recognizer.processString(text)
        guard let (found, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence > 0.9 else { return usual }
        return usual.hasPrefix(found.rawValue) ? usual : found.rawValue
    }
    nonisolated static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let code = language.split(separator: "-").first.map(String.init) ?? language
        let region = language.contains("-") ? language.split(separator: "-").last.map(String.init) ?? "" : Locale.current.region?.identifier ?? ""
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code + "-") && !$0.voiceTraits.contains(.isNoveltyVoice) }.max { score($0, region) < score($1, region) }
    }
    /// Quality first, then the person's own accent.
    private nonisolated static func score(_ voice: AVSpeechSynthesisVoice, _ region: String) -> Int { voice.quality.rawValue * 2 + (!region.isEmpty && voice.language.hasSuffix(region) ? 1 : 0) }
    /// False when macOS only has the basic voice: Settings can then suggest downloading a better one.
    public nonisolated static func hasNaturalVoice(for language: String) -> Bool { (bestVoice(for: language)?.quality ?? .default) != .default }

    /// macOS calls it from any thread.
    private final class Observer: NSObject, AVSpeechSynthesizerDelegate, Sendable {
        private struct State { var ended: (@Sendable (ObjectIdentifier) -> Void)?; var alive: [ObjectIdentifier: AVSpeechUtterance] = [:] }
        private let state = Protected(State())
        var ended: (@Sendable (ObjectIdentifier) -> Void)? { get { state.withLock { $0.ended } } set { state.withLock { $0.ended = newValue } } }
        /// Alive until it ends: an identifier is only unique while its object exists.
        func keep(_ utterance: AVSpeechUtterance) { state.withLock { $0.alive[ObjectIdentifier(utterance)] = utterance } }
        private func done(_ utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            ended?(id); state.withLock { _ = $0.alive.removeValue(forKey: id) }
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { done(utterance) }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { done(utterance) }
    }
}
