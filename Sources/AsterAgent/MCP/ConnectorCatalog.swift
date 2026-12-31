import AsterKit
import Foundation

/// A well-known service with an official MCP server.
public struct Connector: Sendable, Hashable, Identifiable {
    public enum SignIn: Sendable, Hashable {
        /// Aster registers itself and the person signs in with the browser.
        case browser
        /// The same, but the service asks for an application created in its own settings first.
        case browserWithOwnApplication
        /// A personal token made in the service, sent as `Authorization: Bearer …`.
        case token
    }
    public var id: String
    public var name: String
    public var summary: String
    public var address: String
    public var signIn: SignIn
    /// The vendor's page this entry was checked against.
    public var documentation: String
    /// What to prepare before connecting.
    public var note: String?

    /// The connection to save. With a token, its `Authorization` value goes in the secret store as "Bearer <token>".
    public func server(clientID: String? = nil) -> MCPServer? {
        URL(string: address).map { MCPServer(name: name, connection: .web($0), variables: signIn == .token ? ["Authorization"] : [], clientID: clientID) }
    }
}

/// Checked in each vendor's documentation on 31 December 2026.
public enum ConnectorCatalog {
    public static var all: [Connector] {
        [Connector(id: "notion", name: "Notion", summary: L("Busca, lee y escribe páginas y bases de datos."), address: "https://mcp.notion.com/mcp", signIn: .browser, documentation: "https://developers.notion.com/guides/mcp/build-mcp-client"),
         Connector(id: "linear", name: "Linear", summary: L("Consulta y crea incidencias, proyectos y comentarios."), address: "https://mcp.linear.app/mcp", signIn: .browser, documentation: "https://linear.app/docs/mcp"),
         Connector(id: "atlassian", name: "Atlassian", summary: L("Jira y Confluence: incidencias, páginas y búsquedas."), address: "https://mcp.atlassian.com/v2/mcp", signIn: .browser,
                   documentation: "https://support.atlassian.com/atlassian-ai-gateway/docs/get-started-with-the-atlassian-remote-mcp-server/", note: L("Un administrador puede tener que autorizarlo antes.")),
         Connector(id: "github", name: "GitHub", summary: L("Repositorios, incidencias y cambios propuestos."), address: "https://api.githubcopilot.com/mcp/", signIn: .token, documentation: "https://github.com/github/github-mcp-server",
                   note: L("Crea un token personal en GitHub con los permisos justos.")),
         Connector(id: "sentry", name: "Sentry", summary: L("Errores de tus aplicaciones y su contexto."), address: "https://mcp.sentry.dev/mcp", signIn: .browser, documentation: "https://docs.sentry.io/product/sentry-mcp/"),
         Connector(id: "stripe", name: "Stripe", summary: L("Clientes, pagos, facturas y suscripciones."), address: "https://mcp.stripe.com", signIn: .browser, documentation: "https://docs.stripe.com/mcp", note: L("Empieza con una cuenta de pruebas.")),
         Connector(id: "asana", name: "Asana", summary: L("Tareas, proyectos y equipos."), address: "https://mcp.asana.com/v2/mcp", signIn: .browserWithOwnApplication, documentation: "https://developers.asana.com/docs/using-asanas-mcp-server",
                   note: L("Crea una aplicación MCP en la consola de Asana y copia su identificador y su secreto.")),
         Connector(id: "hubspot", name: "HubSpot", summary: L("Contactos, empresas y negocios de tu CRM."), address: "https://mcp.hubspot.com", signIn: .browserWithOwnApplication, documentation: "https://developers.hubspot.com/docs/build-with-ai/remote-mcp-server",
                   note: L("Crea un conector MCP en HubSpot, en Development › MCP Connectors, y copia su identificador y su secreto.")),
         Connector(id: "slack", name: "Slack", summary: L("Busca y lee mensajes, y escribe en canales."), address: "https://mcp.slack.com/mcp", signIn: .browserWithOwnApplication, documentation: "https://docs.slack.dev/ai/slack-mcp-server/",
                   note: L("Necesita una aplicación de Slack de tu empresa y el permiso de un administrador."))]
    }
}
