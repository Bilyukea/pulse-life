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
        ScaleImporter.start()
        PressureImporter.start()
        // Журнал пробегов: ждём адаптер OBD2 в фоне (если он сопряжён и журнал включён).
        CarTripService.shared.activate()
        NotificationService.reschedule()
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
            AnalyticsView()
                .tabItem { Label("Аналитика", systemImage: "chart.xyaxis.line") }
            WorkoutsView()
                .tabItem { Label("Тренировки", systemImage: "figure.run") }
            ShoppingView()
                .tabItem { Label("Покупки", systemImage: "cart") }
            SettingsView(storeMode: storeMode)
                .tabItem { Label("Настройки", systemImage: "gearshape") }
        }
        .tint(.red)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                WatchImporter.importPendingWater()
                SnapshotService.refresh()
                ReceiptsService.shared.syncIfNeeded()
                CarTripService.shared.wake()
            }
        }
    }
}
