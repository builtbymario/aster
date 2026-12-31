import AppKit
import AsterFlow
import AsterKit
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// Single pictures of one app's front window. Other apps, and Aster itself, are not in them.
actor ScreenCapture {
    struct Picture: Sendable {
        let image: CGImage
        /// Where it was on the screen, in points.
        let frame: UIRect
        func point(_ x: Double, _ y: Double) -> UIPoint { .init(x: frame.x + x / Double(image.width) * frame.width, y: frame.y + y / Double(image.height) * frame.height) }
    }
    enum Format: Sendable {
        case jpeg(quality: Double), heic(quality: Double)
        var type: UTType { switch self { case .jpeg: .jpeg; case .heic: .heic } }
        var quality: Double { switch self { case .jpeg(let quality), .heic(let quality): quality } }
    }
    /// Asking for the shareable content is the slow part, and a filter by app keeps working when its
    /// windows change.
    private var filters: [Key: SCContentFilter] = [:]
    private struct Key: Hashable { var pid: pid_t; var display: UInt32 }

    func frontWindow(of pid: pid_t, maximumSide: Int?) async throws -> Picture {
        guard CGPreflightScreenCaptureAccess() else { throw AsterFailure.noScreen }
        guard let frame = Self.windowFrame(of: pid), let display = ScreenGeometry.current().display(for: frame) else { throw AsterFailure.noApp }
        let shown = frame.intersection(display.frame)
        guard !shown.isEmpty else { throw AsterFailure.noApp }
        let configuration = Self.configuration(shown, on: display, maximumSide: maximumSide)
        let key = Key(pid: pid, display: display.id)
        if let filter = filters[key], let image = try? await Self.capture(filter, configuration) { return Picture(image: image, frame: shown) }
        let filter = try await Self.filter(pid, display.id)
        if filters.count > 8 { filters = [:] }
        filters[key] = filter
        return Picture(image: try await Self.capture(filter, configuration), frame: shown)
    }

    /// The front window of the app, with the sheets and menus above it.
    static func windowFrame(of pid: pid_t) -> UIRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String], let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary), rect.width > 40, rect.height > 40 else { continue }
            return UIRect(rect)
        }
        return nil
    }

    static func configuration(_ area: UIRect, on display: ScreenGeometry.Display, maximumSide: Int?) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: area.x - display.frame.x, y: area.y - display.frame.y, width: area.width, height: area.height)
        let full = max(area.width, area.height) * display.scale
        let scale = display.scale * min(1, Double(maximumSide ?? .max) / max(1, full))
        configuration.width = max(1, Int((area.width * scale).rounded())); configuration.height = max(1, Int((area.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.scalesToFit = true
        return configuration
    }

    static func filter(_ pid: pid_t, _ display: UInt32) async throws -> SCContentFilter {
        let content = try await limited { try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        guard let screen = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first,
              let app = content.applications.first(where: { $0.processID == pid }) else { throw AsterFailure.noApp }
        return SCContentFilter(display: screen, including: [app], exceptingWindows: [])
    }
    private static func capture(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws -> CGImage {
        try await limited { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
    }

    /// The capture service can stop answering; a task must not wait for it.
    private static func limited<T>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let shot = OneShot<Boxed<T>?>()
        let task = Task { do { shot.resolve(Boxed(result: .success(try await body()))) } catch { shot.resolve(Boxed(result: .failure(error))) } }
        guard let boxed = await shot.wait(.seconds(2), else: nil) else { task.cancel(); throw AsterError(.timeout, L("macOS no ha entregado la imagen de la pantalla. Prueba otra vez.")) }
        do { return try boxed.result.get() } catch let error as SCStreamError where error.code == .userDeclined { throw AsterFailure.noScreen }
    }
    /// ScreenCaptureKit objects are immutable descriptions once delivered; this hands one over once.
    private struct Boxed<T>: @unchecked Sendable { let result: Result<T, any Error> }

    static func encode(_ image: CGImage, _ format: Format = .jpeg(quality: 0.72)) throws -> Blob {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { throw AsterError(.unsupported, L("Este Mac no puede guardar la imagen.")) }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: format.quality] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw AsterError(.unsupported, L("Este Mac no puede guardar la imagen.")) }
        return Blob(name: "pantalla." + (format.type.preferredFilenameExtension ?? "jpg"), mimeType: format.type.preferredMIMEType ?? "image/jpeg", data: data as Data)
    }
}

/// Reports which parts of an app's window change, for apps that do not announce anything. It keeps the
/// screen capture running, so it is only used on request and stops with its last reference.
final class ScreenChanges: NSObject, SCStreamOutput, Sendable {
    private let send: @Sendable ([UIRect], CVPixelBuffer) -> Void
    private let area: UIRect
    private init(area: UIRect, send: @escaping @Sendable ([UIRect], CVPixelBuffer) -> Void) { self.area = area; self.send = send }

    /// Calls `send` with the changed areas in screen points and the new picture, until the returned closure is called.
    static func start(pid: pid_t, framesPerSecond: Double, maximumSide: Int? = nil, _ send: @escaping @Sendable ([UIRect], CVPixelBuffer) -> Void) async throws -> @Sendable () async -> Void {
        guard CGPreflightScreenCaptureAccess() else { throw AsterFailure.noScreen }
        guard let frame = ScreenCapture.windowFrame(of: pid), let display = ScreenGeometry.current().display(for: frame) else { throw AsterFailure.noApp }
        let area = frame.intersection(display.frame)
        let configuration = ScreenCapture.configuration(area, on: display, maximumSide: maximumSide)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, min(60, framesPerSecond))))
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let output = ScreenChanges(area: area, send: send)
        let stream = SCStream(filter: try await ScreenCapture.filter(pid, display.id), configuration: configuration, delegate: nil)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "aster.capture", qos: .userInteractive))
        try await stream.startCapture()
        // The stream does not keep its output alive.
        return { try? await stream.stopCapture(); withExtendedLifetime(output) {} }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer else { return }
        let width = Double(CVPixelBufferGetWidth(pixels)), height = Double(CVPixelBufferGetHeight(pixels))
        let rects = (info[.dirtyRects] as? [NSDictionary] ?? []).compactMap { CGRect(dictionaryRepresentation: $0) }
        send(rects.map { UIRect(x: area.x + $0.minX / width * area.width, y: area.y + $0.minY / height * area.height, width: $0.width / width * area.width, height: $0.height / height * area.height) }, pixels)
    }
}
