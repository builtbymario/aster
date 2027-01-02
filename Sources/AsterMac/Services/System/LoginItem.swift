import AsterKit
import ServiceManagement

/// Opening Aster when the person logs in.
public enum LoginItem {
    public enum State: Sendable, Hashable {
        case off, on
        /// Registered, but switched off in System Settings: only the person can allow it there.
        case needsApproval
    }
    public static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }
    @discardableResult public static func set(_ on: Bool) throws -> State {
        do {
            if on { if state != .on { try SMAppService.mainApp.register() } } else if state != .off { try SMAppService.mainApp.unregister() }
        } catch where state != .needsApproval {
            throw AsterError(.permissionMissing, L("macOS no ha guardado el cambio. Mueve Aster a la carpeta Aplicaciones o cámbialo en Ajustes del Sistema → General → Ítems de inicio."))
        } catch {}
        return state
    }
    public static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
