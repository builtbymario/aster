import AsterKit
import Foundation

@main
struct Aster {
    static func main() async {
        var arguments = Arguments(Array(CommandLine.arguments.dropFirst()))
        do {
            exit(try await run(arguments.next() ?? "help", &arguments))
        } catch let error as AsterError {
            Terminal.complain(error.message)
        } catch {
            Terminal.complain(error.localizedDescription)
        }
        exit(1)
    }

    /// The exit code: 0 when all is well, 1 when a check did not pass.
    private static func run(_ command: String, _ arguments: inout Arguments) async throws -> Int32 {
        switch command {
        case "run": try await RunCommand(&arguments).run()
        case "models": try await ModelsCommand(&arguments).run()
        case "bench": try await BenchCommand(&arguments).run()
        case "audit": try await AuditCommand(&arguments).run()
        case "policy": try PolicyCommand(&arguments).run()
        case "help", "--help", "-h": help()
        default: throw AsterError(.invalidInput, LF("No existe la orden «%@». Escribe aster help para ver las que hay.", command))
        }
    }

    private static func help() -> Int32 {
        Terminal.line(L("""
        aster: Aster en la línea de órdenes.

          aster run [opciones] "lo que quieras"    Hace una tarea con herramientas y termina.
              --model conexión/modelo              Modelo exacto. Sin esto, el mejor disponible.
              --folder carpeta                     Deja leer una carpeta.
              --write                              Deja también escribir en ella.
              --policy archivo                     Aplica una política de empresa.
          aster models [--all]                     Modelos disponibles con las claves del entorno.
          aster bench [módulo] [--json]            Mide el rendimiento: store, ai, agent, flow o pulse.
          aster audit verify archivo               Comprueba que nadie ha tocado un registro de auditoría.
          aster policy check archivo               Explica un perfil de configuración o una política.

        Las claves se leen de las variables de entorno de cada proveedor, como ANTHROPIC_API_KEY u
        OPENAI_API_KEY, y no se guardan. También se usan los modelos locales de Ollama y LM Studio.
        """))
        return 0
    }
}
