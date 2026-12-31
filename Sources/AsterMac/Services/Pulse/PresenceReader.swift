import AppKit
import AsterPulse
import CoreAudio
import Foundation
import IOKit.pwr_mgt
import Intents

/// The facts that say whether this is a good moment to interrupt.
struct PresenceFacts: Sendable, Hashable {
    var locked = false
    /// Another person is using the Mac, or the login window is shown.
    var offConsole = false
    var displayAsleep = false
    var idleSeconds: Double = 0
    var focusOn = false
    /// Another app is listening: a call, a recording, a meeting.
    var microphoneInUse = false
    /// A presentation or a meeting app keeps the screen on.
    var presenting = false

    /// Away wins: nobody sees a notification on a locked Mac, whatever else is running.
    func presence(awayAfter limit: Double) -> Presence {
        if locked || offConsole || displayAsleep { return .away }
        if microphoneInUse || presenting { return .busy }
        if idleSeconds >= limit { return .away }
        return focusOn ? .busy : .active
    }
}

struct PresenceReader: Sendable {
    /// Apps that keep the screen on while presenting or in a meeting. A video player does it too and is not busy.
    static let presenters = ["keynote", "powerpoint", "zoom", "teams", "webex", "facetime", "slack", "screensharing"]

    /// Aster's own dictation also uses the microphone; that is not a call.
    var isListening: @Sendable () -> Bool

    func read() -> PresenceFacts {
        var facts = PresenceFacts()
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            facts.locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
            facts.offConsole = !(session["kCGSSessionOnConsoleKey"] as? Bool ?? true)
        }
        facts.displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        facts.idleSeconds = Self.secondsSinceInput()
        facts.focusOn = Self.focusIsOn()
        facts.microphoneInUse = !isListening() && Self.microphoneInUse()
        facts.presenting = Self.isPresenting(processes: Self.screenKeepers())
        return facts
    }

    static func isPresenting(processes: [String]) -> Bool {
        processes.contains { name in presenters.contains { name.lowercased().contains($0) } }
    }
    private static func secondsSinceInput() -> Double {
        // kCGAnyInputEventType, which Swift does not import.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
    private static func focusIsOn() -> Bool {
        INFocusStatusCenter.default.authorizationStatus == .authorized && INFocusStatusCenter.default.focusStatus.isFocused == true
    }
    private static func microphoneInUse() -> Bool {
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown else { return false }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }
    /// Names of the processes that keep the display awake now.
    private static func screenKeepers() -> [String] {
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess, let table = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let kinds: Set<String> = [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep]
        return table.values.joined().compactMap { assertion in
            guard let kind = assertion[kIOPMAssertionTypeKey] as? String, kinds.contains(kind) else { return nil }
            return assertion["Process Name"] as? String
        }
    }
}
