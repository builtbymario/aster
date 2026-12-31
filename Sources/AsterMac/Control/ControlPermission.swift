import AppKit
import ApplicationServices

/// The permissions Estela needs. Reading the status never shows anything; `request()` does, so call it
/// only from a button.
public enum ControlPermission: String, CaseIterable, Sendable {
    /// Read and operate other apps. Without it Estela does not work.
    case accessibility
    /// Only for apps that do not describe their interface.
    case screenRecording
    /// Only if macOS asks for it to notice Escape and the person's hands; with Accessibility it is not needed.
    case inputMonitoring

    public var isGranted: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .inputMonitoring: CGPreflightListenEventAccess()
        }
    }
    /// Shows the system's request. After a refusal macOS does not ask again: open `settingsURL` then.
    @discardableResult public func request() -> Bool {
        switch self {
        case .accessibility: AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording: CGRequestScreenCaptureAccess()
        case .inputMonitoring: CGRequestListenEventAccess()
        }
    }
    public var settingsURL: URL {
        let pane = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
    }
}
