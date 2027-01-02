import AsterFlow
@testable import AsterMac
@preconcurrency import ScreenCaptureKit

/// The live picture of an app's window, for the target that is hit by sight. The product takes single
/// pictures: nothing in it watches the screen all the time.
final class PixelStream: NSObject, SCStreamOutput, Sendable {
    private let send: @Sendable (CVPixelBuffer) -> Void
    private init(_ send: @escaping @Sendable (CVPixelBuffer) -> Void) { self.send = send }

    /// Calls `send` with each new picture of `area` until the returned closure is called.
    static func start(pid: pid_t, area: UIRect, framesPerSecond: Int32, _ send: @escaping @Sendable (CVPixelBuffer) -> Void) async throws -> @Sendable () async -> Void {
        guard let display = ScreenGeometry.current().display(for: area) else { throw AsterFailure.noApp }
        let configuration = ScreenCapture.configuration(area, on: display, maximumSide: nil)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let output = PixelStream(send), stream = SCStream(filter: try await ScreenCapture.filter(pid, display.id), configuration: configuration, delegate: nil)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "aster.capture", qos: .userInteractive))
        try await stream.startCapture()
        // The stream does not keep its output alive.
        return { try? await stream.stopCapture(); withExtendedLifetime(output) {} }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer else { return }
        send(pixels)
    }
}
