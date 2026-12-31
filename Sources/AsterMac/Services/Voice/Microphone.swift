@preconcurrency import AVFoundation
import AsterKit
import Foundation

/// The input the person chose in System Settings. It follows them when they plug in or take off a headset.
struct Microphone: AudioSource {
    func start(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void, failed: @escaping @Sendable (any Error) -> Void) throws -> @Sendable () -> Void {
        let capture = Capture(receive, failed)
        try capture.start()
        return { capture.stop() }
    }

    private final class Capture: Sendable {
        private struct State { var engine: AVAudioEngine?; var observer: (any NSObjectProtocol)? }
        private let state = Protected(State())
        /// Restarting inside the engine's own notification can block it.
        private let queue = DispatchQueue(label: "aster.microphone", qos: .userInitiated)
        private let receive: @Sendable (AVAudioPCMBuffer) -> Void
        private let failed: @Sendable (any Error) -> Void
        init(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void, _ failed: @escaping @Sendable (any Error) -> Void) { self.receive = receive; self.failed = failed }

        func start() throws {
            try state.withLock { state in
                let engine = AVAudioEngine()
                try Self.open(engine, receive)
                state.engine = engine
                state.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                    self?.queue.async { [weak self] in self?.restart() }
                }
            }
        }
        func stop() {
            state.withLock { state in
                if let observer = state.observer { NotificationCenter.default.removeObserver(observer) }
                if let engine = state.engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
                state = State()
            }
        }
        private func restart() {
            let error = state.withLock { state -> (any Error)? in
                guard let engine = state.engine else { return nil }
                engine.inputNode.removeTap(onBus: 0); engine.stop(); engine.reset()
                do { try Self.open(engine, receive); return nil } catch { return error }
            }
            if let error { stop(); failed(error) }
        }
        private static func open(_ engine: AVAudioEngine, _ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AsterError(.unsupported, L("No hay ningún micrófono. Conecta uno o elígelo en Ajustes del Sistema → Sonido.")) }
            // Called on the audio thread: the closure must not belong to any actor.
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { @Sendable buffer, _ in receive(buffer) }
            engine.prepare()
            do { try engine.start() } catch { input.removeTap(onBus: 0); throw AsterError(.unsupported, L("No se ha podido usar el micrófono. Comprueba que otra app no lo tenga reservado.")) }
        }
    }
}
