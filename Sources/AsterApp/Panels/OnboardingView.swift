import AsterKit
import SwiftUI

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { EmptyState(symbol: "sun.max", title: "Aster", message: "", action: (L("Empezar"), { dismiss() })).frame(width: 520, height: 420) }
}
