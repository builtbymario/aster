@preconcurrency import AVFoundation
import SwiftUI

struct ScannerSheet: View {
    var found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .authorized where AVCaptureDevice.default(for: .video) != nil:
                    Camera(found: found).ignoresSafeArea()
                        .overlay(alignment: .bottom) { Text(L("Apunta al código que muestra tu Mac")).font(.subheadline.weight(.medium)).padding(Theme.Space.m).background(.regularMaterial, in: .capsule).padding(Theme.Space.xxl) }
                case .authorized:
                    ContentUnavailableView(L("No hay cámara"), systemImage: "camera", description: Text(L("Copia el enlace en el Mac y pégalo aquí.")))
                case .notDetermined: Color.clear
                default:
                    ContentUnavailableView {
                        Label(L("Aster no puede usar la cámara"), systemImage: "camera")
                    } description: { Text(L("Permítela en Ajustes para escanear el código, o copia el enlace en el Mac y pégalo.")) } actions: {
                        Button(L("Abrir Ajustes")) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
            .navigationTitle(L("Escanear el código")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cancelar")) { dismiss() } } }
        }
        .task {
            guard access == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }
}

private struct Camera: UIViewRepresentable {
    var found: (String) -> Void
    func makeCoordinator() -> Reader { Reader(found: found) }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.layer.session = context.coordinator.session; view.layer.videoGravity = .resizeAspectFill
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: Preview, context: Context) {}
    static func dismantleUIView(_ view: Preview, coordinator: Reader) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        // The class above makes it so.
        override var layer: AVCaptureVideoPreviewLayer { super.layer as! AVCaptureVideoPreviewLayer }
    }
    @MainActor final class Reader: NSObject, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "aster.scanner")
        private var found: ((String) -> Void)?
        init(found: @escaping (String) -> Void) { self.found = found }

        func start() {
            let output = AVCaptureMetadataOutput()
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input); session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
            // Starting and stopping block for a moment, so not on the main thread.
            queue.async { [session] in session.startRunning() }
        }
        func stop() { found = nil; queue.async { [session] in session.stopRunning() } }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, let found else { return }
            self.found = nil
            found(code)
        }
    }
}
