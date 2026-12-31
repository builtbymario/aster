import AppKit
import AsterKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PhonePane: View {
    @Environment(AppCore.self) private var core
    var managed: ManagedPolicy
    @State private var phones: [PairedPhone] = []
    @State private var invitation: PairingInvitation?
    @State private var problem: String?

    var body: some View {
        PaneForm(problem: problem) {
            if managed.allowRemote == false {
                Section { StatusLabel(LF("%@ no permite usar Aster desde el iPhone", managed.managerName), symbol: "lock") }
            } else {
                Section {
                    if let invitation { code(invitation) } else {
                        HStack(spacing: Theme.Space.m) {
                            Explained(L("Lleva Aster en el iPhone"), L("Habla con Aster, aprueba lo que te pide y mira cómo van tus encargos. Todo sigue en este Mac."))
                            Spacer()
                            Button(L("Conectar un iPhone"), action: invite).buttonStyle(.primary)
                        }
                    }
                }
            }
            if !phones.isEmpty {
                Section(L("Conectados")) {
                    ForEach(phones) { phone in
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: "iphone").foregroundStyle(Theme.inkSoft).frame(width: 20).accessibilityHidden(true)
                            Explained(phone.name, phone.lastSeen.map { LF("Visto %@", Format.ago($0)) } ?? L("Sin usar todavía"))
                            Spacer()
                            Button(L("Desconectar")) { Task { do { try await core.panels.phone.remove(phone.id) } catch { problem = error.localizedDescription }; await load() } }.buttonStyle(.secondary).accessibilityLabel(LF("Desconectar %@", phone.name))
                        }
                    }
                }
            }
        }
        .task { await load() }
        .task(id: invitation) {
            guard invitation != nil else { return }
            do { _ = try await core.panels.phone.waitForPhone(); invitation = nil; await load() } catch { if !Task.isCancelled { problem = error.localizedDescription; invitation = nil } }
        }
    }
    private func code(_ invitation: PairingInvitation) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.xl) {
            QRCode(text: invitation.link).frame(width: 168, height: 168)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(L("Apunta con la cámara del iPhone")).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(L("Abre el enlace y añade Aster a la pantalla de inicio.")).foregroundStyle(Theme.inkSoft)
                Text(LF("El código vale para un solo iPhone y caduca %@.", Format.until(invitation.expires))).foregroundStyle(Theme.inkSoft)
                HStack(spacing: Theme.Space.s) {
                    Button(L("Copiar enlace")) { Clipboard.copy(invitation.link) }.buttonStyle(.secondary)
                    Button(L("Cancelar")) { self.invitation = nil }.buttonStyle(.secondary)
                }
                .padding(.top, Theme.Space.s)
            }
        }
        .padding(.vertical, Theme.Space.s)
    }
    private func load() async { phones = await core.panels.phone.phones() }
    private func invite() { problem = nil; Task { do { invitation = try await core.panels.phone.invite() } catch { problem = error.localizedDescription } } }
}

/// Dark on white in both appearances: many cameras do not read an inverted code.
struct QRCode: View {
    var text: String
    var body: some View {
        Group { if let image = Self.image(text) { Image(nsImage: image).interpolation(.none).resizable() } else { Color.clear } }
            .padding(Theme.Space.s).background(.white, in: .rect(cornerRadius: Theme.Radius.card)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.line))
            .accessibilityElement().accessibilityLabel(L("Código QR para conectar el iPhone"))
    }
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage, let picture = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
    }
}
