import AppKit
import Foundation
import Network
import notify

/// Moments when waiting work may be possible again: the Mac woke or was unlocked, the network came
/// back, the charger or the low power mode changed, it cooled down, or the clock or the time zone moved.
enum EnvironmentChanges {
    static func broadcaster() -> Broadcaster<Void> {
        Broadcaster { emit in
            let queue = DispatchQueue(label: "aster.environment", qos: .utility)
            var stops: [@Sendable () -> Void] = [
                observe(NSWorkspace.shared.notificationCenter, [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification], emit),
                observe(DistributedNotificationCenter.default(), [Notification.Name("com.apple.screenIsUnlocked")], emit),
                observe(.default, [.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange], emit),
            ]
            stops.append(observeNetwork(queue, emit))
            stops.append(observePowerSource(queue, emit))
            return { [stops] in for stop in stops { stop() } }
        }
    }
    private static func observe(_ center: NotificationCenter, _ names: [Notification.Name], _ emit: @escaping @Sendable (()) -> Void) -> @Sendable () -> Void {
        let tokens = Protected(names.map { center.addObserver(forName: $0, object: nil, queue: nil) { _ in emit(()) } })
        return { tokens.withLock { tokens in tokens.forEach(center.removeObserver); tokens = [] } }
    }
    private static func observeNetwork(_ queue: DispatchQueue, _ emit: @escaping @Sendable (()) -> Void) -> @Sendable () -> Void {
        let monitor = NWPathMonitor(), gate = Protected(NetworkGate())
        monitor.pathUpdateHandler = { path in
            if gate.withLock({ $0.cameBack(online: path.status == .satisfied) }) { emit(()) }
        }
        monitor.start(queue: queue)
        return { monitor.cancel() }
    }
    private static func observePowerSource(_ queue: DispatchQueue, _ emit: @escaping @Sendable (()) -> Void) -> @Sendable () -> Void {
        var token: Int32 = 0
        // kIOPSNotifyPowerSource: charger connected or removed, not every percent of the battery.
        guard notify_register_dispatch("com.apple.system.powersources.source", &token, queue, { _ in emit(()) }) == NOTIFY_STATUS_OK else { return {} }
        let registered = token
        return { notify_cancel(registered) }
    }
}

/// Fires only when the network returns after being away, not for the first report or for each new route.
struct NetworkGate {
    private var online: Bool?
    mutating func cameBack(online now: Bool) -> Bool {
        defer { online = now }
        return now && online == false
    }
}
