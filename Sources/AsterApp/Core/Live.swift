import AsterKit
import Foundation

extension AppCore {
    /// Joins the real modules: the only place that names their concrete types.
    static func live(preferences: Preferences) async throws -> AppCore {
        throw AsterError(.notConfigured, L("Esta compilación solo tiene la interfaz. Ábrela con --demo para ver el espacio de ejemplo."))
    }
}
