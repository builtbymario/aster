import Foundation

/// The words Estela knows without a model, in Spanish and English. Written as compact lists, folded
/// (no accents), and parsed once on first use.
enum Lexicon {
    /// "key: a, b, c" per line → every phrase to its key.
    private static func phrases(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            for phrase in line[line.index(after: colon)...].split(separator: ",") { map[phrase.trimmingCharacters(in: .whitespaces)] = key }
        }
        return map
    }
    private static func set(_ text: String) -> Set<String> { Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) }

    // MARK: Commands

    static let verbs: [String: String] = phrases("""
    open:abre,abrir,abreme,abra,abras,abres,habre,abrid,inicia,iniciar,lanza,lanzar,arranca,arrancar,ejecuta,ejecutar,entra en,entra a,entrar en,open,open up,opens,launch,start,run,bring up,pull up
    switch:cambia a,cambiar a,cambiate a,pasa a,pasar a,ve a,ve al,vete a,vete al,ir a,ir al,llevame a,llevame al,vuelve a,vuelve al,volver a,switch to,go to,go back to,take me to,jump to
    close:cierra,cerrar,cierrame,cierre,cierres,close,sierra
    quit:sal de,salir de,salte de,quit,exit
    press:pulsa,pulsar,pulse,pulses,pulsa en,pulsa sobre,presiona,presionar,presione,presiona en,aprieta,apretar,clica,clicar,clica en,cliquea,toca,tocar,toca en,dale a,dale al,dale,darle a,haz clic en,haz click en,haz clip en,hacer clic en,hacer click en,haga clic en,clic en,click en,clic,press,press on,click,click on,tap,tap on,hit,push,haz clic,haz click
    double:haz doble clic en,doble clic en,doble click en,haz doble click en,hacer doble clic en,double click,double click on
    secondary:haz clic derecho en,clic derecho en,clic secundario en,haz clic secundario en,right click,right click on
    type:escribe,escribir,escribeme,escrive,escriba,escribas,teclea,teclear,introduce,introducir,introduzca,anota,apunta,dicta,type,type in,write,input
    put:pon,poner,ponme,ponga,mete,coloca,put,enter
    fill:rellena,rellenar,rellene,completa,completar,fill,fill in,fill out,complete
    change:cambia,cambiar,cambie,establece,ajusta,set,change
    check:marca,marcar,marque,activa,activar,active,enciende,encender,habilita,check,tick,enable,turn on,switch on
    uncheck:desmarca,desmarcar,desmarque,desactiva,desactivar,apaga,apagar,deshabilita,uncheck,untick,disable,turn off,switch off
    choose:elige,elegir,elija,escoge,escoger,selecciona,seleccionar,seleccione,choose,pick,select
    focus:pon el foco en,pon el cursor en,situate en,focus,focus on
    search:busca,buscar,buscame,busque,busques,googlea,buscar por,encuentra,search,search for,look up,find,google
    create:crea,crear,creame,cree,haz,hazme,create,make,add,nueva,nuevo,new
    wait:espera,esperar,espere,esperate,wait,wait for
    menu:en el menu,ve al menu,abre el menu,del menu,menu,in the menu,from the menu,open the menu
    send:envia,enviar,envialo,enviala,envie,manda,mandar,mandalo,mandala,send,send it
    """)

    /// Whole commands and the keys they mean. The words allowed after them are in `ownObjects`.
    static let shortcuts: [String: String] = phrases("""
    cmd+c:copia,copiar,copialo,copie,copy
    cmd+v:pega,pegar,pegalo,pegue,paste
    cmd+x:corta,cortar,cortalo,cut
    cmd+z:deshaz,deshacer,deshazlo,undo
    cmd+shift+z:rehaz,rehacer,redo
    cmd+s:guarda,guardar,guardalo,guarde,save
    cmd+shift+s:guarda como,guardar como,save as
    cmd+a:selecciona todo,seleccionar todo,seleccionalo todo,select all,select everything
    cmd+t:nueva pestana,abre una pestana,abre una pestana nueva,abre una nueva pestana,crea una pestana,pestana nueva,new tab,open a new tab,open new tab
    cmd+n:nueva ventana,abre una ventana nueva,abre una nueva ventana,ventana nueva,new window,open a new window,nuevo documento,new document
    cmd+w:cierra la pestana,cierra pestana,cerrar pestana,cierra esta pestana,close tab,close the tab,close this tab
    cmd+shift+t:reabre la pestana,recupera la pestana,vuelve a abrir la pestana,reopen tab,reopen the tab
    cmd+p:imprime,imprimir,print
    cmd+r:recarga,recargar,refresca,actualiza la pagina,reload,refresh
    cmd+f:busca en la pagina,buscar en la pagina,find on page,find in page
    ctrl+cmd+f:pantalla completa,pon pantalla completa,ponlo en pantalla completa,full screen,go full screen
    cmd+m:minimiza,minimizar,minimizala,minimize
    cmd+h:oculta la app,oculta la aplicacion,hide the app,hide app
    cmd+=:acerca,amplia,aumenta el zoom,zoom in
    cmd+-:aleja,reduce el zoom,zoom out
    ctrl+tab:siguiente pestana,pestana siguiente,proxima pestana,next tab
    ctrl+shift+tab:pestana anterior,anterior pestana,previous tab
    cmd+[:atras,vuelve atras,ve atras,volver atras,vuelve,volver,regresa,pagina anterior,back,go back
    cmd+]:adelante,ve adelante,ve hacia adelante,pagina siguiente,forward,go forward
    cmd+b:negrita,pon negrita,bold
    cmd+i:cursiva,pon cursiva,italic
    cmd+u:subraya,subrayado,underline
    cmd+up:ve al principio,arriba del todo,sube arriba del todo,scroll to top,go to the top,scroll to the top
    cmd+down:ve al final,abajo del todo,baja al final,baja hasta el final,baja abajo del todo,scroll to bottom,go to the bottom,scroll to the bottom
    cmd+,:abre las preferencias,abre preferencias,open preferences
    return:nueva linea,salto de linea,new line
    """)
    /// What a shortcut may be said to act on without changing its meaning.
    static let ownObjects = set("""
    esto,eso,lo,todo,texto,seleccion,documento,archivo,cambios,pagina,nota,ventana,ultimo,seleccionado,pestana,app,aplicacion,pantalla,
    this,it,that,text,selection,document,file,changes,page,note,window,last,selected,tab,everything,letra
    """)

    static let scroll: [String: String] = phrases("""
    down:baja,bajar,desplazate hacia abajo,desplaza hacia abajo,desplaza abajo,ve hacia abajo,scroll down,scroll,page down
    up:sube,subir,desplazate hacia arriba,desplaza hacia arriba,desplaza arriba,ve hacia arriba,scroll up,page up
    left:desplazate a la izquierda,desplaza a la izquierda,scroll left
    right:desplazate a la derecha,desplaza a la derecha,scroll right
    """)
    static let scrollAmounts: [String: Double] = ["": 1, "un poco": 0.4, "un poquito": 0.3, "poco": 0.4, "a bit": 0.4, "a little": 0.4, "mas": 1, "more": 1, "mucho": 3, "bastante": 2, "a lot": 3,
                                                  "una pagina": 1, "one page": 1, "la pagina": 1, "pagina": 1, "the page": 1, "abajo": 1, "arriba": 1, "down": 1, "up": 1, "dos paginas": 2, "two pages": 2,
                                                  "una vez": 1, "once": 1, "dos veces": 2, "twice": 2, "two times": 2, "tres veces": 3, "three times": 3, "tres paginas": 3, "three pages": 3]

    static let stop = set("para,parate,detente,basta,alto,stop,parar,deten,frena,quieto,halt,stop it,para ya,para todo")
    static let resume = set("sigue,continua,continuar,seguir,reanuda,continue,resume,go on,keep going,sigue tu")

    /// How people start asking for something that takes a model.
    static let requests = set("dime,dinos,cuentame,explicame,resume,resumeme,averigua,comprueba,mira,encuentra,compara,haz,hazme,prepara,organiza,reserva,calcula,traduce,tell me,find out,check if,see if,compare,summarize,summarise,explain,figure out,make,prepare,organize,book,translate,calculate")

    /// Said around a command without changing it. Longest first when stripping.
    static let openers = set("""
    por favor,porfa,porfavor,please,oye,eh,ehh,em,mmm,eee,a ver,vale,bueno,ok,okay,okey,pues,venga,estela,aster,hey,hola estela,oye estela,hey estela,mira,ahora,now,so,well,um,uh,uhm,
    puedes,puede,podrias,podria,me puedes,me podrias,puedes por favor,can you,could you,would you,can you please,could you please,will you,quiero,quiero que,quiero que me,queria,quisiera,me gustaria,
    necesito,necesito que,i want to,i want you to,i need to,i need you to,id like to,id like you to,lets,vamos a,go ahead and,haz el favor de,me,just,also,tambien,rapido,quickly,anda,entonces
    """)
    static let closers = set("por favor,porfa,porfavor,please,gracias,muchas gracias,thanks,thank you,ahora,ahora mismo,right now,now,ya,de nuevo,otra vez,again,rapido,quickly,vale,ok,anda,si puedes")
    static let connectors = set("y,e,luego,despues,entonces,then,and,ademas,and then,y luego,y despues,y entonces,y ahora,a continuacion,y a continuacion,cuando termines,y cuando termines,after that,and after that,y tambien,and also,next,y por ultimo,por ultimo,finally,and finally,primero,first")
    /// "abre Safari, no, Chrome".
    static let repairs = set("no,mejor,mejor dicho,perdon,perdona,digo,quiero decir,no perdon,no mejor,i mean,sorry,no wait,wait no,actually,rather,or rather,no espera,corrijo")

    static let articles = set("el,la,los,las,un,una,unos,unas,al,del,the,a,an,lo,mi,mis,my,este,esta,ese,esa,this,that,su,your,tu")
    static let smallWords = articles.union(set("de,del,en,a,con,por,para,y,o,of,in,on,to,for,and,or,with,at,que,se"))

    static let numbers: [String: Int] = ["un": 1, "uno": 1, "una": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9, "diez": 10, "quince": 15, "veinte": 20, "treinta": 30,
                                         "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30]
    /// 1-based; negative counts from the end.
    static let ordinals: [String: Int] = ["primer": 1, "primero": 1, "primera": 1, "first": 1, "1st": 1, "1o": 1, "1a": 1, "segundo": 2, "segunda": 2, "second": 2, "2nd": 2, "2o": 2, "2a": 2,
                                          "tercer": 3, "tercero": 3, "tercera": 3, "third": 3, "3rd": 3, "3o": 3, "3a": 3, "cuarto": 4, "cuarta": 4, "fourth": 4, "4th": 4, "quinto": 5, "quinta": 5, "fifth": 5, "5th": 5,
                                          "sexto": 6, "sexta": 6, "sixth": 6, "septimo": 7, "septima": 7, "seventh": 7, "octavo": 8, "octava": 8, "eighth": 8, "noveno": 9, "novena": 9, "ninth": 9, "decimo": 10, "decima": 10, "tenth": 10,
                                          "ultimo": -1, "ultima": -1, "last": -1, "penultimo": -2, "penultima": -2]

    // MARK: Controls

    static let roleWords: [String: [UIRole]] = {
        let groups: [(String, [UIRole])] = [
            ("boton,button,tecla,btn", [.button, .menuButton]), ("casilla,checkbox,check box,opcion,option,casilla de verificacion", [.checkbox, .radio, .menuItem, .toggle]),
            ("interruptor,toggle,switch", [.toggle, .checkbox]), ("campo,field,cuadro,caja,box,text field,campo de texto,cuadro de texto,casillero", [.textField, .textArea, .searchField, .comboBox, .secureField]),
            ("buscador,barra de busqueda,search bar,search box,search field,campo de busqueda", [.searchField]), ("enlace,link,vinculo", [.link]), ("pestana,tab", [.tab]),
            ("desplegable,dropdown,popup,lista desplegable,selector", [.popUp, .comboBox, .menuButton]), ("menu", [.menuBarItem, .menuButton, .menu]),
            ("fila,row,elemento,item,entrada,linea,resultado,result,correo,mensaje,email,message,nota,note,archivo,file,video,articulo,article,producto,product,uno,one", [.row, .cell, .link]),
            ("icono,icon,imagen,image,foto", [.image, .button]), ("deslizador,slider,control deslizante", [.slider]),
        ]
        var map: [String: [UIRole]] = [:]
        for (words, roles) in groups { for word in set(words) { map[word] = roles } }
        return map
    }()
    static let containerWords: [String: [UIRole]] = {
        let groups: [(String, [UIRole])] = [("dialogo,dialog,ventana emergente,cuadro de dialogo,aviso,hoja", [.dialog, .sheet]), ("barra de herramientas,toolbar", [.toolbar]),
                                            ("lista,list,tabla,table", [.list, .table, .outline]), ("pagina,page,web", [.webArea]), ("barra lateral,sidebar", [.outline, .list])]
        var map: [String: [UIRole]] = [:]
        for (words, roles) in groups { for word in set(words) { map[word] = roles } }
        return map
    }()

    enum Relation: String, Sendable { case beside, below, above, right, left, inside }
    /// Longest first, so "a la derecha de" is not read as "de".
    static let relations: [(phrase: [String], relation: Relation)] = {
        let lists: [(String, Relation)] = [
            ("al lado del|al lado de|junto al|junto a|next to|beside|cerca de|near", .beside), ("debajo del|debajo de|bajo|below|under|underneath", .below),
            ("encima del|encima de|sobre|above", .above), ("a la derecha del|a la derecha de|to the right of|right of", .right), ("a la izquierda del|a la izquierda de|to the left of|left of", .left),
            ("en la seccion|de la seccion|dentro del|dentro de|en el|en la|del|de la|de|inside|in the|on the|of the|from the", .inside),
        ]
        return lists.flatMap { list, relation in list.split(separator: "|").map { (phrase: $0.split(separator: " ").map(String.init), relation: relation) } }.sorted { $0.phrase.count > $1.phrase.count }
    }()

    /// Words that name the same control in the two languages or in two styles. Each group is one meaning.
    private static let synonymGroups: [[String]] = """
    guardar,save|guardar como,save as|enviar,send,mandar|buscar,search,find,buscador|cancelar,cancel,descartar|aceptar,ok,accept,vale,de acuerdo|cerrar,close|abrir,open|borrar,eliminar,delete,remove,suprimir
    iniciar sesion,log in,login,sign in,entrar,acceder,inicia sesion|cerrar sesion,log out,logout,sign out,salir|registrarse,sign up,crear cuenta,create account,registrate|siguiente,next,continuar,continue
    anterior,previous,atras,back|si,yes|nuevo,nueva,new|editar,edit,modificar|copiar,copy|pegar,paste|cortar,cut|compartir,share|descargar,download|subir,upload,cargar|imprimir,print|ajustes,settings,preferencias,preferences,configuracion,opciones,options
    archivo,file,fichero|edicion,edit|visualizacion,view,ver,vista|ventana,window|ayuda,help|formato,format|exportar,export|importar,import|nombre,name|apellidos,apellido,last name,surname|correo,email,mail,e mail,correo electronico
    contrasena,password,clave|telefono,phone,movil|direccion,address|ciudad,city|pais,country|asunto,subject|mensaje,message,cuerpo,body,texto|para,to,destinatario,destinatarios|fecha,date|hora,time|cantidad,quantity,importe,amount
    responder,reply|reenviar,forward|adjuntar,attach|adjunto,attachment|pagar,pay|comprar,buy|carrito,cart,cesta,basket|anadir,add,agregar|mas,plus,more,sumar|menos,minus,less,restar,subtract|por,multiplicar,multiply,times|entre,dividir,divide
    igual,equals|coma,punto,decimal,point|borrar todo,ac,all clear,limpiar,clear|reproducir,play|pausar,pausa,pause|silenciar,mute|recargar,reload,actualizar,refresh|inicio,home|perfil,profile|cuenta,account|idioma,language|apariencia,appearance,aspecto
    oscuro,dark|claro,light|automatico,auto,automatic|wifi,wi fi|sonido,sound|pantalla,display,screen|brillo,brightness|volumen,volume|notificaciones,notifications|fecha y hora,date and time|teclado,keyboard|raton,mouse
    bandeja de entrada,inbox|enviados,sent|borradores,drafts|papelera,trash,bin|spam,correo no deseado,junk|carpeta,folder|documentos,documents|descargas,downloads|escritorio,desktop|imagenes,pictures|musica,music|peliculas,movies|aplicaciones,applications
    acepto,i agree,agree,aceptar terminos|terminos,terms,condiciones|privacidad,privacy|suscribirse,subscribe|instalar,install|permitir,allow|publicar,publish,post|comentario,comment|comentarios,comments|precio,price|resultado,result|enviar pedido,place order,realizar pedido
    redactar,compose,nuevo mensaje,new message|nueva nota,new note,redactar nota|nueva carpeta,new folder|pantalla completa,full screen|minimizar,minimize|contacto,contact|contactos,contacts|calendario,calendar|terminado,hecho,done,listo|deshacer,undo|rehacer,redo
    """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }

    static let synonyms: [String: [String]] = {
        var map: [String: [String]] = [:]
        for group in synonymGroups { for word in group { map[word, default: []] += group.filter { $0 != word } } }
        return map
    }()

    /// Labels made only of a sign, as calculators and toolbars have.
    static let signs: [String: [String]] = ["+": ["mas", "anadir"], "＋": ["mas", "anadir"], "-": ["menos"], "−": ["menos"], "–": ["menos"], "×": ["por", "cerrar"], "*": ["por"], "÷": ["entre"], "/": ["entre"], "=": ["igual"], "%": ["porcentaje"], ",": ["coma"], ".": ["coma"],
                                            "✕": ["cerrar"], "✖": ["cerrar"], "‹": ["anterior"], "<": ["anterior"], "←": ["atras"], "›": ["siguiente"], ">": ["siguiente"], "→": ["siguiente"], "⚙": ["ajustes"], "…": ["mas"], "⋯": ["mas"], "🔍": ["buscar"]]

    // MARK: Consequences

    /// Words on a control that mean the action leaves the Mac, costs money, cannot be undone or grants access.
    private static let consequentialWords = set("""
    enviar,envia,envio,send,reenviar,forward,responder a todos,reply all,submit,publicar,publish,post,tweet,twittear,pagar,pay,pago,payment,comprar,compra ahora,buy,purchase,order,pedido,checkout,tramitar,transferir,transfer,
    borrar,eliminar,delete,remove,quitar,suprimir,erase,papelera,trash,vaciar,empty,formatear,format disk,restablecer,reset,desinstalar,uninstall,instalar,install,firmar,sign document,aceptar terminos,agree,acepto,i agree,
    confirmar,confirm,suscribirse,subscribe,unsubscribe,cancelar suscripcion,compartir,share,invitar,invite,permitir,allow,conceder,grant,autorizar,authorize,cerrar sesion,log out,sign out,donar,donate,apostar,bet,llamar,merge,deploy,desplegar
    """)
    /// Whether pressing something with this name can have effects that an undo does not take back.
    static func isConsequential(_ label: String) -> Bool {
        let words = Fold.words(label)
        for start in words.indices {
            var phrase = ""
            for word in words[start...].prefix(3) {
                phrase += phrase.isEmpty ? word : " " + word
                if consequentialWords.contains(phrase) { return true }
            }
        }
        return false
    }
}
