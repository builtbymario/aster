import AsterAgent
import AsterKit
import AsterPolicy
import Foundation

/// The document formats that need macOS, for the file and web tools.
public enum MacDocuments {
    /// By lowercase extension.
    public static let readers: [String: DocumentReader] = ["pdf": { try await PDFReader.text($0) }]
    public static let exporters: [String: @Sendable (_ markdown: String, _ title: String) async throws -> Data] = ["pdf": { try PDFWriter.data(markdown: $0, title: $1) }]
    /// Looks for what must not leave this Mac inside pictures and PDFs.
    public static let inspector: any FileInspecting = FileInspector()

    /// A picture any model accepts: some take neither HEIC nor TIFF, and most refuse more than 5 MB once encoded.
    public static func picture(_ blob: Blob) throws -> Blob {
        let accepted = ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(blob.mimeType)
        guard !accepted || blob.data.count > 3_500_000 else { return blob }
        return try ScreenCapture.encode(TextRecognizer.image(from: blob.data, longestSide: 2_576), .jpeg(quality: 0.85), name: blob.name)
    }
}

/// Tools over documents that only exist on a Mac.
struct DocumentTools: Sendable {
    let files: FileAccess

    var tools: [any AgentTool] { [recognize, export] }

    private var recognize: MacTool {
        MacTool("image_text", "Lee el texto de una imagen o un PDF escaneado, sin enviarlo a ningún sitio. Para ver la imagen usa read_file.", .readExternal, [.text("path", "Ruta de la imagen")],
                title: { LF("Leer el texto de %@", $0.text("path").brief()) }) { arguments, _ in
            let (url, data) = try await files.read(try arguments.required("path"))
            let text = url.pathExtension.lowercased() == "pdf" ? try await PDFReader.text(data) : try await TextRecognizer.text(in: TextRecognizer.image(from: data))
            guard !text.isEmpty else { return ToolOutput(L("No se ve ningún texto en la imagen."), summary: L("Sin texto")) }
            return ToolOutput(text, summary: LF("%@ caracteres", "\(text.count)"))
        }
    }
    private var export: MacTool {
        MacTool("pdf_export", "Convierte un archivo .md, .html o .txt en PDF. Para un documento nuevo usa write_document.", .writeExternal,
                [.text("source", "Ruta del archivo"), .text("target", "Ruta del PDF; por defecto, junto al original").optional, .flag("overwrite", "Sustituir el PDF si ya existe").optional],
                title: { LF("Convertir %@ en PDF", $0.text("source").brief()) }) { arguments, _ in
            let (url, data) = try await files.read(try arguments.required("source"), limit: 8 << 20)
            let name = url.deletingPathExtension().lastPathComponent
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else { throw AsterError(.invalidInput, L("El archivo no es de texto.")) }
            let markdown: String
            switch url.pathExtension.lowercased() {
            case "html", "htm": markdown = HTMLReader.read(text, base: url).markdown
            case "md", "markdown": markdown = text
            // Marks that Markdown would interpret stay as they were typed.
            case "txt", "log", "csv": markdown = "```\n" + text.replacingOccurrences(of: "```", with: "'''") + "\n```"
            default: throw AsterError(.unsupported, L("Solo se convierten archivos .md, .html y .txt."))
            }
            let target = arguments.optional("target") ?? url.deletingPathExtension().appendingPathExtension("pdf").path
            guard target.lowercased().hasSuffix(".pdf") else { throw AsterError(.invalidInput, L("El destino debe acabar en .pdf.")) }
            let saved = try await files.write(try PDFWriter.data(markdown: markdown, title: name), to: target, overwrite: arguments.flag("overwrite"))
            return ToolOutput(LF("PDF guardado en %@.", saved.path), summary: saved.lastPathComponent)
        }
    }
}
