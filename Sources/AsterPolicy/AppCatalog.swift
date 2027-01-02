import Foundation

/// Kinds of apps that change what a step means.
public enum AppKind: UInt8, Sendable, Hashable {
    /// Holds passwords or keys: never read nor operated.
    case passwords = 1
    /// The system asking for a password or a permission: only the person answers.
    case systemPrompt
    /// Aster itself, so nothing can approve its own requests.
    case aster
    /// Runs commands: only if the person or the company allows it.
    case terminal, automation
    case systemSettings, browser, messaging, mail, launcher, finder, document
}

enum AppCatalog {
    /// Bundle ids in lowercase; a trailing `.*` covers the whole family.
    private static let bundles: [(AppKind, String)] = [
        (.passwords, "com.apple.passwords com.apple.keychainaccess com.1password.* com.agilebits.* com.bitwarden.* com.lastpass.* com.dashlane.* org.keepassxc.* com.markmcguill.strongbox.* in.sinew.enpass-desktop.* com.callpod.keepermac.* me.proton.pass.* com.nordpass.* com.okta.mobile com.authy.*"),
        (.systemPrompt, "com.apple.securityagent com.apple.localauthentication.* com.apple.coreservices.uiagent com.apple.usernotificationcenter com.apple.authorizationhost com.apple.installer com.apple.accessibility.universalaccessauthwarn com.apple.loginwindow com.apple.migrateassistant com.apple.diskutility"),
        (.aster, "com.aster.*"),
        (.terminal, "com.apple.terminal com.googlecode.iterm2 dev.warp.* net.kovidgoyal.kitty com.github.wez.wezterm io.alacritty org.alacritty co.zeit.hyper com.mitchellh.ghostty org.tabby com.termius.* com.apple.activitymonitor"),
        (.automation, "com.apple.scripteditor2 com.apple.automator com.apple.shortcuts com.hegenberg.bettertouchtool com.stairways.keyboardmaestro.* org.hammerspoon.hammerspoon"),
        (.systemSettings, "com.apple.systempreferences com.apple.systemsettings"),
        (.browser, "com.apple.safari com.apple.safaritechnologypreview com.google.chrome com.google.chrome.* company.thebrowser.* org.mozilla.* com.microsoft.edgemac com.brave.browser com.operasoftware.opera com.vivaldi.vivaldi org.chromium.chromium com.kagi.kagimacos com.openai.atlas ai.perplexity.comet"),
        (.messaging, "com.apple.mobilesms com.apple.ichat net.whatsapp.whatsapp ru.keepcoder.telegram org.telegram.desktop com.tinyspeck.slackmacgap com.hnc.discord com.microsoft.teams com.microsoft.teams2 org.whispersystems.signal-desktop com.facebook.archon com.linear us.zoom.xos com.google.chat"),
        (.mail, "com.apple.mail com.microsoft.outlook com.readdle.smartemail-mac com.superhuman.electron it.bloop.airmail2 org.mozilla.thunderbird"),
        (.launcher, "com.apple.spotlight com.raycast.macos com.runningwithcrayons.alfred"),
        (.finder, "com.apple.finder com.apple.dock"),
        (.document, "com.microsoft.word com.microsoft.excel com.microsoft.powerpoint com.apple.iwork.* com.apple.textedit com.apple.dt.xcode com.microsoft.vscode com.sublimetext.* org.libreoffice.* com.jetbrains.* md.obsidian com.todesktop.230313mzl4w4u92 dev.zed.zed")
    ]
    /// Names, for "abre Terminal" and for apps whose id is unknown.
    static let names: [(AppKind, String)] = [
        (.passwords, "keychain access,acceso llaveros,llaveros,passwords,contrasenas,1password,bitwarden,lastpass,dashlane,keepassxc,keeper,enpass,strongbox,proton pass,nordpass,authy,okta verify"),
        (.systemPrompt, "securityagent,disk utility,utilidad discos,migration assistant,asistente migracion"),
        (.aster, "aster,estela,lumi"),
        (.terminal, "terminal,iterm,iterm2,warp,kitty,wezterm,alacritty,hyper,ghostty,termius,activity monitor,monitor actividad"),
        (.automation, "script editor,editor scripts,automator,shortcuts,atajos,keyboard maestro,bettertouchtool,hammerspoon"),
        (.systemSettings, "system settings,system preferences,ajustes sistema,preferencias sistema,configuracion sistema")
    ]
    private static let table: [UInt64: AppKind] = {
        var out: [UInt64: AppKind] = [:]
        for (kind, ids) in bundles { for id in ids.split(separator: " ") { out[Vocabulary.hash(id.hasSuffix(".*") ? id.dropLast().utf8 : id.utf8)] = kind } }
        return out
    }()

    /// Hashes the id once and looks it up at every dot, so families need no scan.
    static func kind(bundle: String) -> AppKind? {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325, family: AppKind?
        for byte in bundle.utf8 {
            hash = (hash ^ UInt64(byte >= 65 && byte <= 90 ? byte + 32 : byte)) &* 0x100_0000_01b3
            if byte == UInt8(ascii: "."), let found = table[hash] { family = found }
        }
        return table[hash] ?? family
    }
    /// Reads the name the way a person does: «Тerminal» with a Cyrillic letter is still Terminal.
    static func kind(name: String) -> AppKind? { Tables.shared.apps.first(in: Tables.shared.read(name)) }
}
