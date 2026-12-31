import AsterKit
import CSQLite
import Foundation

struct SQLiteError: Error, CustomStringConvertible {
    /// The extended result code.
    var code: Int32
    var message: String
    var primary: Int32 { code & 0xff }
    var isDamage: Bool { primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB }
    var description: String { "SQLite \(code): \(message)" }

    /// What the person can do about it.
    var forPerson: AsterError {
        switch primary {
        case SQLITE_FULL: .init(.storage, L("No queda espacio en el disco. Libera espacio y vuelve a intentarlo."))
        case SQLITE_BUSY, SQLITE_LOCKED: .init(.storage, L("Otra copia de Aster está usando los datos. Ciérrala y vuelve a intentarlo."))
        case SQLITE_CORRUPT, SQLITE_NOTADB: .init(.storage, L("El archivo de datos está dañado. Cierra Aster y ábrelo de nuevo para recuperarlo."))
        case SQLITE_READONLY, SQLITE_PERM, SQLITE_CANTOPEN, SQLITE_AUTH: .init(.storage, L("Aster no puede escribir en su carpeta de datos. Revisa los permisos."))
        case SQLITE_IOERR: .init(.storage, L("El disco no responde bien. Comprueba el disco y vuelve a intentarlo."))
        case SQLITE_TOOBIG: .init(.invalidInput, L("El contenido es demasiado grande para guardarlo."))
        default: .init(.storage, LF("No se han podido leer o guardar los datos (código %@).", String(code)))
        }
    }
}
