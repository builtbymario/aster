import Foundation

/// Decides when a dictation ends. Pure: time comes from the audio itself, so it behaves the same in a
/// test and with a microphone that delivers late.
struct DictationMachine: Sendable {
    /// Ends by itself after a pause, or lasts while the person holds a key.
    enum Mode: Sendable, Hashable { case handsFree, holding }
    struct Limits: Sendable {
        /// Quiet after the last word that ends a hands-free dictation.
        var silence = 1.3
        /// Without a single word, nobody is dictating.
        var noSpeech = 8.0
        var longest = 300.0
    }
    enum Decision: Sendable, Hashable { case go, finish, abandon }

    let mode: Mode
    var limits = Limits()
    private(set) var text = ""
    private var clock = 0.0, lastVoice = 0.0, lastWord = 0.0

    init(mode: Mode, limits: Limits = Limits()) { self.mode = mode; self.limits = limits }

    /// The next piece of audio, and whether a voice is heard in it.
    mutating func heard(voice: Bool, seconds: Double) -> Decision {
        clock += seconds
        if voice { lastVoice = clock }
        if clock >= limits.longest { return .finish }
        guard mode == .handsFree else { return .go }
        if text.isEmpty { return clock - lastVoice >= limits.noSpeech ? .abandon : .go }
        // Both must stop: a noisy room never sounds quiet, and the recogniser writes a word some time after it is said.
        let words = clock - lastWord, voices = clock - lastVoice
        return words >= limits.silence && voices >= limits.silence * 0.6 || words >= limits.silence * 2.5 ? .finish : .go
    }
    /// True when the text changed.
    mutating func recognized(_ new: String) -> Bool {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != text, !new.isEmpty else { return false }
        text = new; lastWord = clock
        return true
    }
}

/// Tells a voice from the noise of the room, which it learns as it goes.
struct VoiceActivity: Sendable {
    private var floor: Float = -50
    private var heard = false

    /// `level`: decibels of one buffer of about 20 to 100 ms, 0 being the loudest.
    mutating func isVoice(level: Float) -> Bool {
        let level = max(-90, min(level, 0))
        // Quick to accept a quieter room, slow to accept that a constant voice is noise.
        floor += (level - floor) * (level < floor ? 0.3 : 0.01)
        // Two thresholds, so the end of a word does not flicker.
        heard = level > floor + (heard ? 6 : 10) && level > -60
        return heard
    }
    /// From decibels to the 0…1 the interface draws.
    static func meter(_ level: Float) -> Float { max(0, min(1, (level + 55) / 45)) }
}

/// The whole of what was said, from a recogniser that forgets the beginning after each pause.
struct RestartingTranscript: Sendable {
    private var kept = "", current = ""
    mutating func update(_ text: String) -> String {
        if Self.restarted(from: current, to: text) { kept = Self.joined(kept, current) }
        current = text
        return Self.joined(kept, current)
    }
    /// A correction keeps most of the length or the beginning; a new sentence keeps neither.
    static func restarted(from old: String, to new: String) -> Bool {
        guard !new.isEmpty, old.count >= 6, new.count * 2 < old.count else { return false }
        return new.lowercased().commonPrefix(with: old.lowercased()).count < min(4, new.count)
    }
    static func joined(_ first: String, _ second: String) -> String { first.isEmpty ? second : second.isEmpty ? first : first + " " + second }
}
