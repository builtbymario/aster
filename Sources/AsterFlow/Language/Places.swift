import AsterKit
import Foundation

/// Apps, sites and folders people name, and what they mean.
enum Places {
    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"]
    static let messaging: Set<String> = ["com.apple.MobileSMS", "com.apple.mail", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.Outlook", "org.whispersystems.signal-desktop"]

    private static let appNames: [String: String] = {
        let list = """
        com.apple.Safari=safari,navegador,el navegador,browser,safary,zafari|com.google.Chrome=chrome,google chrome,crome,cromo|org.mozilla.firefox=firefox,mozilla|company.thebrowser.Browser=arc|com.microsoft.edgemac=edge|com.brave.Browser=brave
        com.apple.mail=mail,correo,el correo,email,apple mail|com.apple.Notes=notas,notes|com.apple.iCal=calendario,calendar,agenda|com.apple.reminders=recordatorios,reminders|com.apple.MobileSMS=mensajes,messages,imessage|com.apple.finder=finder,el finder
        com.apple.systempreferences=ajustes,ajustes del sistema,configuracion,preferencias del sistema,system settings,settings,system preferences|com.apple.calculator=calculadora,calculator|com.apple.Photos=fotos,photos|com.apple.Music=musica,music,apple music
        com.apple.Maps=mapas,maps|com.apple.Preview=vista previa,preview|com.apple.TextEdit=textedit,editor de texto,text edit|com.apple.AppStore=app store,tienda de aplicaciones|com.apple.AddressBook=contactos,contacts|com.apple.facetime=facetime|com.apple.Terminal=terminal
        com.apple.iWork.Pages=pages|com.apple.iWork.Numbers=numbers|com.apple.iWork.Keynote=keynote|com.microsoft.Word=word|com.microsoft.Excel=excel|com.microsoft.Powerpoint=powerpoint,power point|com.microsoft.Outlook=outlook|com.microsoft.teams2=teams
        net.whatsapp.WhatsApp=whatsapp,guasap,wasap,whats app|ru.keepcoder.Telegram=telegram|com.tinyspeck.slackmacgap=slack|com.hnc.Discord=discord|com.spotify.client=spotify,espotifai|us.zoom.xos=zoom|notion.id=notion|com.figma.Desktop=figma|com.microsoft.VSCode=visual studio code,vs code,vscode
        com.apple.dt.Xcode=xcode|com.apple.ActivityMonitor=monitor de actividad,activity monitor|com.apple.podcasts=podcasts|com.apple.TV=apple tv|com.apple.iBooksX=libros,books|com.apple.VoiceMemos=notas de voz,voice memos|com.apple.freeform=freeform
        """
        var map: [String: String] = [:]
        for entry in list.split(whereSeparator: { $0 == "|" || $0 == "\n" }) {
            let sides = entry.split(separator: "=")
            guard sides.count == 2 else { continue }
            for name in sides[1].split(separator: ",") { map[String(name)] = String(sides[0]).trimmingCharacters(in: .whitespaces) }
        }
        return map
    }()

    /// The app a person means, among the ones on this Mac. Several matches give none: the caller asks.
    static func app(_ spoken: String, among apps: [AppRef]) -> (app: AppRef, exact: Bool)? {
        let name = Fold.string(spoken)
        guard !name.isEmpty else { return nil }
        if let app = apps.first(where: { Fold.string($0.name) == name || $0.bundleID.lowercased() == spoken.lowercased() }) { return (app, true) }
        if let bundle = appNames[name], let app = apps.first(where: { $0.bundleID == bundle }) { return (app, true) }
        // "Word" for "Microsoft Word": every word said is in the name, and in one name only.
        let words = Set(name.split(separator: " "))
        let containing = apps.filter { words.isSubset(of: Set(Fold.string($0.name).split(separator: " "))) }
        if containing.count == 1 { return (containing[0], true) }
        let close = apps.filter { Typos.close(Fold.string($0.name), name) }
        if close.count == 1 { return (close[0], false) }
        let alias = Set(appNames.filter { $0.key.utf8.count > 4 && Typos.close($0.key, name) }.compactMap { entry in apps.first { $0.bundleID == entry.value } })
        return alias.count == 1 ? alias.first.map { ($0, false) } : nil
    }

    // MARK: Sites

    private static let sites: [String: String] = ["youtube": "https://www.youtube.com", "yutub": "https://www.youtube.com", "you tube": "https://www.youtube.com", "google": "https://www.google.com", "gmail": "https://mail.google.com", "jimeil": "https://mail.google.com",
        "google drive": "https://drive.google.com", "drive": "https://drive.google.com", "google docs": "https://docs.google.com", "google calendar": "https://calendar.google.com", "google maps": "https://maps.google.com",
        "wikipedia": "https://es.wikipedia.org", "github": "https://github.com", "linkedin": "https://www.linkedin.com", "twitter": "https://x.com", "x": "https://x.com", "facebook": "https://www.facebook.com", "instagram": "https://www.instagram.com",
        "netflix": "https://www.netflix.com", "amazon": "https://www.amazon.es", "reddit": "https://www.reddit.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "whatsapp web": "https://web.whatsapp.com", "spotify": "https://open.spotify.com",
        "notion": "https://www.notion.so", "figma": "https://www.figma.com", "el pais": "https://elpais.com", "el mundo": "https://www.elmundo.es", "marca": "https://www.marca.com", "twitch": "https://www.twitch.tv", "tiktok": "https://www.tiktok.com", "ebay": "https://www.ebay.es", "stack overflow": "https://stackoverflow.com"]
    private static let searches: [String: String] = ["youtube": "https://www.youtube.com/results?search_query=", "yutub": "https://www.youtube.com/results?search_query=", "google": "https://www.google.com/search?q=", "internet": "https://www.google.com/search?q=", "la web": "https://www.google.com/search?q=", "web": "https://www.google.com/search?q=", "the web": "https://www.google.com/search?q=",
        "wikipedia": "https://es.wikipedia.org/w/index.php?search=", "github": "https://github.com/search?q=", "amazon": "https://www.amazon.es/s?k=", "google maps": "https://www.google.com/maps/search/", "maps": "https://www.google.com/maps/search/", "mapas": "https://www.google.com/maps/search/",
        "gmail": "https://mail.google.com/mail/u/0/#search/", "reddit": "https://www.reddit.com/search/?q=", "twitter": "https://x.com/search?q=", "x": "https://x.com/search?q=", "linkedin": "https://www.linkedin.com/search/results/all/?keywords=", "spotify": "https://open.spotify.com/search/",
        "google drive": "https://drive.google.com/drive/search?q=", "drive": "https://drive.google.com/drive/search?q=", "google imagenes": "https://www.google.com/search?tbm=isch&q=", "stack overflow": "https://stackoverflow.com/search?q=", "ebay": "https://www.ebay.es/sch/i.html?_nkw="]

    static func site(_ spoken: String) -> String? { sites[Fold.string(spoken)] }
    static func search(_ query: String, on site: String) -> String? {
        guard let base = searches[Fold.string(site)] else { return nil }
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return query.addingPercentEncoding(withAllowedCharacters: allowed).map { base + $0 }
    }

    /// "elpais.com", "https://…", "el pais punto com" → a web address. Only http and https.
    static func webAddress(_ spoken: String) -> String? {
        var text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        for (word, sign) in [(" punto ", "."), (" dot ", "."), (" barra ", "/"), (" slash ", "/")] { text = text.replacingOccurrences(of: word, with: sign, options: [.caseInsensitive]) }
        // Only a spoken "punto" lets the words around it join into one name.
        if text != spoken, !text.contains("://") { text = text.replacingOccurrences(of: " ", with: "").folding(options: .diacriticInsensitive, locale: nil).lowercased() }
        guard !text.contains(" ") else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: text)?.host.map { _ in text } }
        guard !text.contains("@"), !text.contains("://"), !lower.hasPrefix("/"), !lower.hasPrefix("~") else { return nil }
        let host = lower.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" }
        if host == "localhost" { return "http://" + text }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }), let last = labels.last,
              topLevel.contains(String(last)) || labels.first == "www" else { return nil }
        return URL(string: "https://" + text) == nil ? nil : "https://" + text
    }
    /// The endings people say; a file name such as "informe.pdf" must not become a site.
    private static let topLevel: Set<String> = ["com", "es", "org", "net", "io", "dev", "ai", "app", "edu", "gov", "eu", "mx", "ar", "cl", "co", "pe", "uk", "us", "de", "fr", "it", "pt", "cat", "info", "tv", "me", "so", "xyz", "gob", "example", "test"]

    private static let folders: [String: String] = ["descargas": "~/Downloads", "downloads": "~/Downloads", "documentos": "~/Documents", "documents": "~/Documents", "escritorio": "~/Desktop", "desktop": "~/Desktop", "imagenes": "~/Pictures", "pictures": "~/Pictures",
        "peliculas": "~/Movies", "movies": "~/Movies", "aplicaciones": "/Applications", "applications": "/Applications", "inicio": "~", "home": "~"]
    static func folder(_ spoken: String) -> String? { folders[Fold.string(spoken)] }
}
