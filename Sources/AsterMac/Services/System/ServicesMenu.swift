import AppKit
import AsterKit

/// "Preguntar a Aster" in the Services menu of every app. Info.plist declares it with the message
/// `askAster`; macOS calls it with what is selected.
@MainActor public final class ServicesMenu: NSObject {
    private let received: (TextIntake) -> Void
    public init(received: @escaping (TextIntake) -> Void) { self.received = received }

    public func install() { NSApplication.shared.servicesProvider = self; NSUpdateDynamicServices() }

    @objc func askAster(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let intake = TextIntake(pasteboard) else { error.pointee = L("No hay texto ni archivos seleccionados.") as NSString; return }
        NSApplication.shared.activate()
        received(intake)
    }
}

extension TextIntake {
    /// What a drop, a share or a service leaves on a pasteboard.
    @MainActor public init?(_ pasteboard: NSPasteboard) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        self.init(text: pasteboard.string(forType: .string), files: files)
    }
}
