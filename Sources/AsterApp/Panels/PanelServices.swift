import AsterAgent
import AsterKit
import AsterMac
import Foundation

/// What Settings, Lumi, Estela and the menu bar need besides the shared services.
struct PanelServices {
    var lumi: any LumiControlling
    var estela: any EstelaRunning
    var estelaSettings: any EstelaConfiguring
    var skills: SkillLibrary
    var connections: any ConnectionManaging
    var access: any SystemAccess
    var system: any SystemIntegration
    var voice: any VoiceControlling
    var privacy: any PrivacyManaging
    var connectors: any ConnectorManaging
    var search: any WebSearching
    var phone: any PhonePairing
    var company: any CompanyManaging
    var audit: any AuditReading
    /// The state of Estela, shared by the bar, the ring on the screen and the menu bar.
    let bar: EstelaModel

    /// `watchEscape` listens for Esc twice in any app while its result lives; nil when macOS does not allow it.
    init(lumi: any LumiControlling, estela: any EstelaRunning, estelaSettings: any EstelaConfiguring, skills: SkillLibrary, connections: any ConnectionManaging, access: any SystemAccess, system: any SystemIntegration,
         voice: any VoiceControlling, privacy: any PrivacyManaging, connectors: any ConnectorManaging, search: any WebSearching, phone: any PhonePairing, company: any CompanyManaging, audit: any AuditReading,
         watchEscape: @escaping (@escaping @Sendable () -> Void) -> AnyObject? = { EscapeWatch($0) }) {
        self.lumi = lumi; self.estela = estela; self.estelaSettings = estelaSettings; self.skills = skills; self.connections = connections; self.access = access; self.system = system; self.voice = voice
        self.privacy = privacy; self.connectors = connectors; self.search = search; self.phone = phone; self.company = company; self.audit = audit
        bar = EstelaModel(engine: estela, voice: voice, allowed: { await access.state(.accessibility) == .granted }, watchEscape: watchEscape)
    }
    static func preview(store: any WorkspaceStore) -> PanelServices {
        let skills = SkillLibrary(folder: FileManager.default.temporaryDirectory.appending(path: "aster-demo-skills-\(UUID().uuidString)", directoryHint: .isDirectory), store: store)
        return PanelServices(lumi: DemoLumi(store: store), estela: DemoEstela(), estelaSettings: DemoEstelaSettings(), skills: skills, connections: DemoConnections(), access: DemoAccess(), system: DemoSystem(), voice: DemoVoice(),
                      privacy: DemoPrivacy(), connectors: DemoConnectors(), search: DemoSearch(), phone: DemoPhone(), company: DemoCompany(), audit: DemoAudit(), watchEscape: { _ in nil })
    }
}
