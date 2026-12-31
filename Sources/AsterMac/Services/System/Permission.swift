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
        }
    }
    public var missing: AsterError {
        AsterError(.permissionMissing, LF("Aster no tiene permiso. Actívalo en Ajustes del Sistema → Privacidad y seguridad → %@.", title))
    }
    func require() throws { if status != .granted { throw missing } }
}
