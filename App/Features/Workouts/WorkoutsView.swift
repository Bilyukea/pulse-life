import SwiftUI

struct WorkoutsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Тренировки",
                systemImage: "figure.run",
                description: Text("Программы дорожки по пульсу и силовые переедут сюда на этапе 2."))
                .navigationTitle("Тренировки")
        }
    }
}
