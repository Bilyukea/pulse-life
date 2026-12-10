import SwiftUI
import SwiftData

/// Одна база на всё приложение: экраны, Siri и данные с часов работают с ней же.
@MainActor
enum MainStore {
    static let shared = Store.make(cloud: true, shared: true)
}

@main
@MainActor
struct PulseLifeApp: App {
    init() {
        WatchImporter.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView(storeMode: MainStore.shared.mode)
        }
        .modelContainer(MainStore.shared.container)
    }
}

struct RootView: View {
    let storeMode: Store.Mode
    @Environment(\.scenePhase) private var scenePhase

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
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                WatchImporter.importPendingWater()
                SnapshotService.refresh()
            }
        }
    }
}
