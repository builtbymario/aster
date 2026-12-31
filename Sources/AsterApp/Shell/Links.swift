import AsterKit
import AsterMac
import Foundation

extension AppCore {
    /// A link from another app or web page, which may come from anybody: it can show a place or fill in
    /// a text, never send, join or change anything by itself.
    func open(_ url: URL) {
        // The sources of Lumi's cards point at the signal that woke her.
        if url.scheme?.lowercased() == "aster", url.host()?.lowercased() == "signal" { destination = .responsibilities; return }
        switch DeepLink(url) {
        case .conversation(let id): destination = .conversation(id)
        case .project(let id): destination = .project(id)
        case .compose(let text): newChat(draft: ComposerDraft(text: text))
        case .enroll(let hub, let code): invitation = Invitation(hub: hub, code: code)
        case .activity: destination = .activity
        case .responsibilities: destination = .responsibilities
        case .today: destination = .today
        case nil: show(Notice(text: L("Aster no entiende ese enlace")))
        }
    }
}
