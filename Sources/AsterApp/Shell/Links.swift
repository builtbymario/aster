import AsterKit
import AsterMac
import Foundation

/// What arrives from outside the windows of Aster.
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
    /// What was selected in another app. What to ask about it is the person's choice.
    func take(_ intake: TextIntake) {
        let id = newChat(draft: ComposerDraft(text: intake.text))
        if !intake.files.isEmpty { chat(id).composer.attach(intake.files) }
        showMain()
    }
    /// What the person chose on the notification of a card.
    func answer(_ response: CardResponse) async {
        do {
            if response.action == .open {
                let conversation = if let id = response.conversation { try await services.store.conversation(id) } else { Conversation?.none }
                destination = conversation.map { .conversation($0.id) } ?? .today
                showMain()
            } else if let card = try await services.store.feed(state: .open, limit: 1000).first(where: { $0.id == response.card }) {
                if response.action == .done { library.close(card, as: .done) } else { judge(card, .lessLikeThis) }
            }
        } catch { library.report(error) }
    }
}
