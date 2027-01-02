@preconcurrency import AVFoundation
import AsterKit
import Foundation

/// Turns audio into text. Aster only uses engines that work on this Mac.
protocol SpeechEngine: Sendable {
    /// What the person must allow besides the microphone.
    var permissions: [Permission] { get }
    /// Downloads what the language needs, when it is missing.
    func prepare(_ locale: Locale) async throws
    func session(_ locale: Locale) async throws -> any SpeechSession
}
protocol SpeechSession: Sendable {
    /// Everything said so far, each time it changes. Ends after `finish` with the last words, or after `cancel`.
    var texts: AsyncThrowingStream<String, any Error> { get }
    /// Called from the audio thread, in order.
    func feed(_ buffer: AVAudioPCMBuffer)
    func finish() async
    func cancel() async
}

/// Where the sound comes from.
protocol AudioSource: Sendable {
    /// Returns how to stop. `failed` is called once when the microphone goes away for good.
    func start(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void, failed: @escaping @Sendable (any Error) -> Void) throws -> @Sendable () -> Void
}

/// Changes sample rate, channels and format, keeping what the resampler needs between buffers.
struct PCMConverter {
    let target: AVAudioFormat
    private var converter: AVAudioConverter?
    init(to target: AVAudioFormat) { self.target = target }

    mutating func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        // Another microphone brings another format.
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target); converter?.primeMethod = .none }
        guard let converter else { return nil }
        let frames = AVAudioFrameCount((Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else { return nil }
        // The converter calls the block before `convert` returns, on this same thread.
        nonisolated(unsafe) let input = buffer
        nonisolated(unsafe) var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true; state.pointee = .haveData
            return input
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}

extension AVAudioPCMBuffer {
    var seconds: Double { format.sampleRate > 0 ? Double(frameLength) / format.sampleRate : 0 }
    /// Decibels of the first channel, 0 being the loudest.
    var level: Float {
        guard let samples = floatChannelData?[0], frameLength > 0 else { return -90 }
        var sum: Float = 0
        for index in 0..<Int(frameLength) { sum += samples[index * stride] * samples[index * stride] }
        return max(-90, 10 * log10(max(sum / Float(frameLength), 1e-9)))
    }
}
