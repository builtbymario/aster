import AppKit
import AsterKit
import AVFoundation
import Contacts
import EventKit
import Foundation
import Speech

/// The macOS permissions that calendar, contacts, voice and mail need. Accessibility and screen
/// recording belong to Mac control.
public enum Permission: String, Sendable, Hashable, CaseIterable {
    case calendar, reminders, contacts, microphone, speech, fullDisk
    /// Automation of Mail. While Mail is closed macOS does not say, and the status is `notAsked`.
    case mail

    public enum Status: String, Sendable, Hashable { case granted, denied, notAsked }

    public var status: Status {
        switch self {
        case .calendar: Self.status(EKEventStore.authorizationStatus(for: .event))
        case .reminders: Self.status(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) { case .authorized: .granted; case .notDetermined: .notAsked; default: .denied }
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) { case .authorized: .granted; case .notDetermined: .notAsked; default: .denied }
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() { case .authorized: .granted; case .notDetermined: .notAsked; default: .denied }
        case .fullDisk: Self.readsProtectedFiles ? .granted : .denied
        case .mail: Self.automation(of: AppleMail.bundle, asking: false)
        }
    }
    private static func status(_ status: EKAuthorizationStatus) -> Status {
        switch status { case .fullAccess: .granted; case .notDetermined: .notAsked; default: .denied }
    }
    /// macOS has no question for Full Disk Access: a file that only it opens gives the answer.
    private static var readsProtectedFiles: Bool {
        FileManager.default.isReadableFile(atPath: NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db")
    }

    /// Shows macOS's own question the first time; afterwards it only reads the answer. Full Disk Access can only be given in System Settings.
    public func request() async -> Bool {
        switch self {
        case .calendar: await EventStore().requestEvents()
        case .reminders: await EventStore().requestReminders()
        case .contacts: (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
        case .microphone: await AVCaptureDevice.requestAccess(for: .audio)
        case .speech: await Self.requestSpeech()
        case .fullDisk: status == .granted
        case .mail: await Self.requestMail()
        }
    }
    private static func automation(of bundle: String, asking: Bool) -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundle)
        let result = withExtendedLifetime(target) { target.aeDesc.map { AEDeterminePermissionToAutomateTarget($0, typeWildCard, typeWildCard, asking) } }
        // -1743 is a refusal; -1744 means that nobody has asked yet, and -600 that the app is closed.
        return result == noErr ? .granted : result == -1743 ? .denied : .notAsked
    }
    /// macOS only asks about an app that is open, and does not return until the person answers.
    private static func requestMail() async -> Bool {
        if NSRunningApplication.runningApplications(withBundleIdentifier: AppleMail.bundle).isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppleMail.bundle) {
            let quietly = NSWorkspace.OpenConfiguration()
            quietly.activates = false; quietly.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: quietly)
        }
        return await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async { reply.resume(returning: automation(of: AppleMail.bundle, asking: true) == .granted) }
        }
    }
    private static func requestSpeech() async -> Bool {
        await withCheckedContinuation { reply in SFSpeechRecognizer.requestAuthorization { reply.resume(returning: $0 == .authorized) } }
    }

    /// The pane of System Settings where the person can change it.
    public var settingsURL: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) }
    private var pane: String {
        switch self {
        case .calendar: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .contacts: "Privacy_Contacts"
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .fullDisk: "Privacy_AllFiles"
        case .mail: "Privacy_Automation"
        }
    }
    @MainActor public func openSettings() { if let settingsURL { NSWorkspace.shared.open(settingsURL) } }

    /// Its name in System Settings.
    public var title: String {
        switch self {
        case .calendar: L("Calendarios")
        case .reminders: L("Recordatorios")
        case .contacts: L("Contactos")
        case .microphone: L("Micrófono")
        case .speech: L("Reconocimiento de voz")
        case .fullDisk: L("Acceso total al disco")
        case .mail: L("Automatización")
        }
    }
    public var missing: AsterError {
        AsterError(.permissionMissing, LF("Aster no tiene permiso. Actívalo en Ajustes del Sistema → Privacidad y seguridad → %@.", title))
    }
    func require() throws { if status != .granted { throw missing } }
}
