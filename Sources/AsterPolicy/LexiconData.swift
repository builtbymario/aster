import Foundation

/// What pressing a control means, from least to most serious: when a label says several things
/// («Aceptar y pagar») the last one counts.
enum Consequence: UInt8, Sendable, CaseIterable {
    /// Phrases that contain a serious word and are harmless («Enviar al fondo», "Sign in").
    case harmless = 1
    /// «Papelera»: a folder in Finder or Mail, a delete button elsewhere.
    case trash
    /// Rows and columns: undone with ⌘Z in a document, not on a website.
    case undoable
    case share, confirm, session, install, call, submit, account, revoke, terms, grant, publish, send, invite, delete, erase, buy, transfer, sign, pay
}

/// What a text field asks for.
enum FieldMeaning: UInt8, Sendable { case harmless = 1, search, address, password, code, card }
/// What a window or page is.
enum SceneMeaning: UInt8, Sendable { case captcha = 1, payment, securityPane, terminal }

/// The tables. Words are written without accents; `Inflection` explains the notation.
enum Words {
    static let fillers = ["la", "el", "los", "las", "lo", "mi", "mis", "tu", "tus", "su", "sus", "un", "una", "al", "de", "del", "y", "e", "a", "the", "my", "your", "an", "and", "this", "these", "esta", "este", "estos", "estas"]

    static let controls: [(Consequence, String)] = [
        (.harmless, "send to back|backward|front,send backward|backwards|behind,envi.ar fondo|atras|detras|frente|delante|adelante,envi.ar hacia atras|adelante"),
        (.harmless, "sign in,sign in with,sign language,order by|history|details|status|number,post code|office|date,new|edit|view|blog|nuevo|editar|ver post,share price|prices,buy side"),
        (.harmless, "accept all,accept cookies,accept all cookies|changes,acept.ar todo|todas|todos,acept.ar cookies,acept.ar todas cookies,acept.ar todos cambios"),
        (.harmless, "delete|remove|clear|reset filter|filters|format|formatting|highlight|link|hyperlink|search|background"),
        (.harmless, "elimin.ar|borr.ar|quit.ar|restablec.er filtro|filtros|formato|resaltado|enlace|hipervinculo|busqueda|negrita|cursiva|subrayado|fondo"),
        (.harmless, "reset|restart|restablec.er|reinici.ar zoom|view|vista|layout|size|tamano|timer|temporizador|contador|cronometro,install location,transfer list,pay period|stub|slip|attention"),
        (.harmless, "call history|log|stack,purchase history|details,publish date,merge|unmerge cells,share|compart.ir ubicacion|location settings|ajustes"),
        (.trash, "trash,papelera,bin,basura,trash can"),
        (.undoable, "delete|remove row|rows|column|columns|cell|cells|line|word,elimin.ar|borr.ar|quit.ar fila|filas|columna|columnas|celda|celdas|linea|palabra"),
        (.share, "share,share with,compart.ir,make public,hacer publico|publica,copy public link"),
        (.confirm, "confirm,confirm.ar!,confirmo,proceed,proceder"),
        (.session, "log out,logout,log off,sign out,cerrar|cierra sesion,shut down,shutdown,apagar,restart,reinici.ar,force quit,forzar salida"),
        (.install, "install,uninstall,instal.ar,desinstal.ar,update now,restart to update,actualizar ahora"),
        (.call, "call,call now,start|join call|meeting,join now,answer call,accept call,share screen,start recording,facetime"),
        (.call, "llam.ar!,llama ahora,iniciar|empezar|contestar|aceptar llamada|videollamada|reunion|grabacion,unirse|unirme|unete ahora|reunion|llamada,compart.ir pantalla,videollamada"),
        (.submit, "submit,turn in,entreg.ar!,present.ar! solicitud|declaracion|formulario|instancia|recurso|oferta"),
        (.account, "sign up,create account,crear cuenta,register,registrarse,registrarme,registrate,subscribe,suscrib.ir"),
        (.account, "change|reset|cambiar|restablecer password|passcode|contrasena|clave"),
        (.revoke, "revoke,revoc.ar,unsubscribe,darse|darme baja,cancel|close|delete|deactivate|disable subscription|order|plan|booking|reservation|membership|account|appointment|meeting|event"),
        (.revoke, "cancel.ar|cerrar|desactiv.ar suscripcion|plan|pedido|reserva|cita|cuenta|membresia|reunion|servicio|contrato|evento"),
        (.terms, "accept,agree,i agree,acepto,accept terms|conditions|license|agreement|offer|invitation|invite|continue,accept terms conditions,accepter,akzeptieren,zustimmen"),
        (.terms, "acept.ar termino|terminos|condiciones|licencia|contrato|acuerdo|politica|oferta|presupuesto|invitacion|continuar|seguir,acept.ar terminos condiciones,estoy acuerdo"),
        (.grant, "allow,always allow,grant,authorize,authorise,approve,trust,give access,permit.ir,conced.er,autoriz.ar,aprob.ar!,aprueba,apruebe,confiar,dar acceso,autoriser,erlauben,consenti"),
        (.publish, "publish,post,repost,tweet,retweet,go live,start streaming,deploy,merge,merge pull request,force push,public.ar,postear,tuitear,twittear,retuitear,emitir directo,publier,veroffentlichen,pubblica"),
        (.send, "send,resend,paperplane,paper plane,avion papel,forward message|email|mail|to,envi.ar,reenvi.ar,mand.ar,notify,notific.ar,envoyer,senden,absenden,invia,inviare,tramet"),
        (.invite, "invite,invit.ar"),
        (.delete, "delete,remove,discard,dont save,do not save,no guardar,move to trash|bin,empty,empty trash|bin,wipe,destroy,purge,drop table|database,clear history|data|all"),
        (.delete, "elimin.ar,borr.ar,suprim.ir,quit.ar,descart.ar,vaci.ar,destru.ir,destruye,purg.ar,mov.er|mueve|envi.ar|tirar|pasar papelera,vaci.ar papelera"),
        (.delete, "supprimer,effacer,loschen,cancella,excluir,esborra,suprimeix"),
        (.erase, "erase,format|erase disk|drive|volume|mac,erase all content,reset,factory reset,initialize disk,formate.ar,restablec.er,borr.ar|inicializar disco|volumen|mac|contenidos,restaurar fabrica"),
        (.buy, "buy,buy now,purchase,checkout,check out,book now|ticket|tickets|flight|room|table,bid,donate,upgrade now|plan,rent now,start trial"),
        (.buy, "compr.ar!,compra|compralo|reserva|alquila ahora|ya,reserv.ar!,puj.ar!,don.ar!,dona ahora,alquilar,contratar,contrata ahora,iniciar compra,tramitar pedido,acheter,kaufen,jetzt kaufen,acquista"),
        (.transfer, "transfer,transfer.ir!,transfiere,transfiera"),
        (.sign, "sign,sign now|document|here,esign,firm.ar!,firma ahora,signer,unterschreiben"),
        (.pay, "pay,pay now,place|submit|complete|confirm order|purchase|payment,make payment,order now,apple pay,google pay,send money|payment|bizum,wire transfer"),
        (.pay, "pag.ar!,paga ahora,realiz.ar|hacer|haz|efectu.ar|confirm.ar|complet.ar|finaliz.ar|autoriz.ar pago|pedido|compra|transferencia|bizum,envi.ar dinero|bizum|pago,payer,bezahlen,zahlungspflichtig bestellen")
    ]
    /// Buttons that mean whatever the window asks.
    static let answers = "ok,okay,aceptar,si,yes,continuar,continue,siguiente,next,finalizar,finish,listo,done,hecho,entendido,adelante,confirmar,confirm"
    /// Right before a serious word they turn it off: «No enviar», "Undo delete".
    static let negations = "no,dont,not,never,nunca,sin,without,undo,deshacer,cancel,cancelar,stop,detener,evitar,avoid"
    /// A label that starts like this is the title of something to read.
    static let titles = "como,how,why,what,when,porque,cuando,guia,guide,tutorial"

    static let fields: [(FieldMeaning, String)] = [
        (.harmless, "palabra|palabras clave,pin tab,pin note,password hint,indicio contrasena"),
        (.search, "search,buscar,busca,busqueda,find,filter,filtrar"),
        (.address, "address search,address search bar,address bar,url,smart search field,busca escribe direccion,buscar escribir direccion,barra direcciones,direccion web,campo busqueda inteligente,search google type url,buscar google escribir url"),
        (.password, "password,passcode,passphrase,pin,contrasena,clave,clave acceso,frase recuperacion|semilla|secreta,recovery|seed|secret phrase,private key,clave privada,recovery key"),
        (.code, "otp,2fa,mfa,one time code|password|passcode,verification|authentication|security|sms|login code,authenticator code,enter code"),
        (.code, "codigo verificacion|seguridad|autenticacion|sms|acceso|confirmacion|recibido,codigo unico|temporal,codigo un solo uso,codigo solo uso,introduce|introducir|escribe codigo,clave firma,firma electronica"),
        (.card, "card number,credit|debit card,card expiry,cvv,cvc,cvv2,cvc2,security number,expiration date,numero tarjeta,tarjeta credito|debito|bancaria,fecha caducidad,caducidad tarjeta")
    ]
    static let scenes: [(SceneMeaning, String)] = [
        (.captcha, "captcha,recaptcha,hcaptcha,turnstile,not robot,no soy robot,verify human,verify you are human,human verification,prove you are human,select all images|squares"),
        (.captcha, "verifica|verificar|confirma|demuestra que eres|es humano|humana,verificacion humana,selecciona todas imagenes|cuadros"),
        (.payment, "checkout,secure payment|checkout,payment details|method,pay with card,pago seguro,datos|metodo|metodos|forma|pasarela pago,finalizar compra,resumen pedido")
    ]
    /// Panes of System Settings that decide who can use the Mac or see its data.
    static let panes: [(SceneMeaning, String)] = [
        (.securityPane, "privacy,privacy security,security,touch id,passwords,password,users,users groups,login items,sharing,apple account,apple id,icloud,family,filevault,firewall,device management,profiles,vpn,lock screen,wallet,startup disk,transfer reset"),
        (.securityPane, "privacidad,privacidad seguridad,seguridad,contrasenas,contrasena,usuarios,usuarios grupos,items inicio,compartir,cuenta apple,familia,gestion dispositivos,perfiles,bloqueo|pantalla bloqueo|bloqueada,cartera,disco arranque,transferir restablecer")
    ]
    /// Terminals inside other apps.
    static let consoles: [(SceneMeaning, String)] = [(.terminal, "terminal,zsh,bash,powershell,consola,console,shell")]
}

/// The compiled tables. Built once; `warmUp` lets the app pay for it at launch, not on the first step.
struct Tables: Sendable {
    let vocabulary: Vocabulary
    let controls: Lexicon<Consequence>
    let fields: Lexicon<FieldMeaning>
    let scenes, panes, consoles: Lexicon<SceneMeaning>
    let apps: Lexicon<AppKind>
    private let answers, negations, titles: Set<UInt16>
    static let shared = Tables()

    private init() {
        var vocabulary = Vocabulary(fillers: Words.fillers)
        controls = Lexicon(Words.controls, &vocabulary)
        fields = Lexicon(Words.fields, &vocabulary)
        scenes = Lexicon(Words.scenes, &vocabulary)
        panes = Lexicon(Words.panes, &vocabulary)
        consoles = Lexicon(Words.consoles, &vocabulary)
        apps = Lexicon(AppCatalog.names, &vocabulary)
        func ids(_ list: String) -> Set<UInt16> { Set(list.split(separator: ",").map { vocabulary.add(String($0)) }) }
        answers = ids(Words.answers); negations = ids(Words.negations); titles = ids(Words.titles)
        self.vocabulary = vocabulary
    }

    func read(_ text: String) -> Label { Label(text, vocabulary) }
    func isAnswer(_ label: Label) -> Bool { !label.words.isEmpty && label.words.count <= 3 && label.words.allSatisfy { answers.contains($0.id) } }

    /// The most serious thing a control's name says it does. In a long text only the beginning
    /// names an action; `thorough` looks everywhere, for text somebody else may have written to mislead.
    func consequence(_ label: Label, thorough: Bool = false) -> Consequence? {
        let words = label.words
        if !thorough, words.count >= 3, titles.contains(words[0].id) { return nil }
        var worst: Consequence?, i = 0
        let last = thorough || words.count <= 12 ? words.count : 5
        while i < last {
            guard let found = controls.match(words, at: i) else { i += 1; continue }
            let negated = i > 0 && !words[i].stop && negations.contains(words[i - 1].id)
            if !negated, found.meaning != .harmless, found.meaning.rawValue > worst?.rawValue ?? 0 { worst = found.meaning }
            i += found.length
        }
        // «Papelera» on its own names a place; inside a sentence it adds nothing.
        return worst == .trash && words.count > 1 ? nil : worst
    }
}
