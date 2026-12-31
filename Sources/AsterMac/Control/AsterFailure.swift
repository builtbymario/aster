import AsterFlow
import AsterKit

/// The errors of the Mac layer, in the person's words.
enum AsterFailure {
    static var noAccess: AsterError { .init(.permissionMissing, L("Permite que Aster controle el Mac en Ajustes del Sistema › Privacidad y seguridad › Accesibilidad.")) }
    static var noScreen: AsterError { .init(.permissionMissing, L("Permite que Aster vea la pantalla en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla.")) }
    static var noApp: AsterError { .init(.notFound, L("No hay ninguna app delante. Abre una y repite la orden.")) }
    static var gone: AsterError { .init(.notFound, L("Ese control ya no está en la pantalla.")) }
    static var password: AsterError { .init(.denied, L("Las contraseñas las escribes tú.")) }
    static func appMissing(_ name: String) -> AsterError { .init(.notFound, LF("No encuentro la app «%@» en este Mac.", name)) }
    static func menuMissing(_ name: String) -> AsterError { .init(.notFound, LF("No encuentro «%@» en los menús.", name)) }
    static func disabled(_ name: String) -> AsterError { .init(.unsupported, LF("«%@» no está disponible ahora.", name)) }
    static func hung(_ app: String) -> AsterError { .init(.timeout, LF("%@ no responde.", app)) }
    static func refused(_ name: String) -> AsterError { .init(.unsupported, LF("«%@» no aceptó el cambio.", name)) }

    static func from(_ fault: AXFault, app: String) -> AsterError {
        switch fault {
        case .gone: gone
        case .unresponsive: hung(app)
        case .notAllowed: noAccess
        }
    }
}
