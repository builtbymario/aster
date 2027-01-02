import SwiftUI

struct PairingScreen: View {
    @Environment(PhoneModel.self) private var model
    @State private var isScanning = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.xl) {
                AsterMark().fill(Theme.ink).frame(width: 56, height: 56).accessibilityHidden(true)
                if let candidate = model.candidate { confirm(candidate) } else { welcome }
            }
            .frame(maxWidth: 420).padding(Theme.Space.xl).frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { height, _ in height }
        }
        .scrollBounceBehavior(.basedOnSize).background(Theme.canvas)
        .safeAreaInset(edge: .bottom) { actions.frame(maxWidth: 420).padding(Theme.Space.xl).frame(maxWidth: .infinity).background(Theme.canvas) }
        .sheet(isPresented: $isScanning) { ScannerSheet { read($0) } }
    }

    private var welcome: some View {
        VStack(spacing: Theme.Space.m) {
            Text(L("Aster en tu iPhone")).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(L("Habla con Aster y contesta lo que te pregunta. Todo sigue en tu Mac.")).foregroundStyle(Theme.inkSoft)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                step(1, L("Abre Aster en el Mac.")); step(2, L("Entra en Ajustes › iPhone.")); step(3, L("Pulsa «Conectar un iPhone» y escanea el código."))
            }
            .padding(Theme.Space.l).frame(maxWidth: .infinity, alignment: .leading).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card)).padding(.top, Theme.Space.m)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Theme.danger) }
        }
        .multilineTextAlignment(.center)
    }
    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Text(verbatim: "\(number)").monospacedDigit().foregroundStyle(Theme.inkSoft)
            Text(text).multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .combine)
    }
    private func confirm(_ pairing: RemotePairing) -> some View {
        VStack(spacing: Theme.Space.m) {
            Text(LF("¿Enlazar con «%@»?", pairing.name)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(L("Comprueba que es el nombre de tu Mac. Desde este iPhone podrás escribirle y permitirle hacer cosas.")).foregroundStyle(Theme.inkSoft)
            Text(LF("Se encuentran en %@, que solo ve datos cifrados.", pairing.host)).font(.subheadline).foregroundStyle(Theme.inkSoft)
        }
        .multilineTextAlignment(.center)
    }
    @ViewBuilder private var actions: some View {
        VStack(spacing: Theme.Space.m) {
            if let candidate = model.candidate {
                Button(L("Enlazar")) { model.pair(candidate) }.buttonStyle(WideButton())
                Button(L("Cancelar")) { model.candidate = nil }.buttonStyle(WideButton(isMain: false))
            } else {
                Button { problem = nil; isScanning = true } label: { Label(L("Escanear el código"), systemImage: "qrcode.viewfinder") }.buttonStyle(WideButton())
                HStack(spacing: Theme.Space.s) {
                    Text(L("¿Copiaste el enlace en el Mac?")).font(.subheadline).foregroundStyle(Theme.inkSoft)
                    // The system's button: it reads the clipboard without asking each time.
                    PasteButton(payloadType: String.self) { texts in Task { @MainActor in read(texts.first ?? "") } }.buttonBorderShape(.capsule).labelStyle(.titleOnly).tint(Theme.accent)
                }
                .frame(minHeight: 44)
            }
        }
    }
    private func read(_ code: String) {
        isScanning = false
        do { model.candidate = try RemotePairing.parse(code); problem = nil } catch { problem = (error as? RemoteError).map { L($0.message) } }
    }
}

extension RemotePairing { var host: String { address()?.host() ?? relay } }
