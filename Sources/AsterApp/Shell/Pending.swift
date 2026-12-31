import AsterKit
import SwiftUI

struct TodayView: View { var body: some View { Text(L("Hoy")) } }
struct SearchView: View { var body: some View { Text(L("Buscar")) } }
struct ProjectView: View { var id: UUID; var body: some View { Text(L("Proyecto")) } }
struct CommandPalette: View { var body: some View { Text(L("Buscar y mandar")) } }
struct ChatScreen: View {
    var chat: ChatModel
    var body: some View { List(chat.rows) { Text(String(describing: $0.content)).lineLimit(3) }.task { await chat.load() } }
}
