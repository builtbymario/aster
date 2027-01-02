import AsterPulse
import Foundation
import IOKit.ps

/// What the Mac can afford right now.
struct PowerReader: Sendable {
    var onBattery: @Sendable () -> Bool = Self.runsOnBattery
    var lowPower: @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    var thermal: @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }

    func read() -> PowerState { PowerState(onBattery: onBattery(), lowPower: lowPower(), constrained: Self.isConstrained(thermal())) }

    static func isConstrained(_ state: ProcessInfo.ThermalState) -> Bool { state == .serious || state == .critical }
    /// A desktop Mac, or an unreadable source, counts as plugged in.
    static let runsOnBattery: @Sendable () -> Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }
}
