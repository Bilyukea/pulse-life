import SwiftUI
import SwiftData

@main
struct PulseLifeApp: App {
    private let store = Store.make(cloud: true, shared: true)

    var body: some Scene {
        WindowGroup {
            RootView(storeMode: store.mode)
        }
        .modelContainer(store.container)
    }
}

struct RootView: View {
    let storeMode: Store.Mode

    var body: some View {
        TabView {
            TodayView()
                .tabItem { Label("Сегодня", systemImage: "sun.max") }
            WorkoutsView()
                .tabItem { Label("Тренировки", systemImage: "figure.run") }
            SettingsView(storeMode: storeMode)
                .tabItem { Label("Настройки", systemImage: "gearshape") }
        }
        .tint(.red)
    }
}
