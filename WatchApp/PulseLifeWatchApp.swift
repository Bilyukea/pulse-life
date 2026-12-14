import SwiftUI

@main
struct PulseLifeWatchApp: App {
    @StateObject private var workout = WorkoutManager()
    @StateObject private var state = WatchState.shared

    init() {
        WatchLink.shared.onContext = { context in
            WatchState.shared.apply(context: context)
        }
        // Во время тренировки iPhone может менять скорость и наклон в журнале дорожки.
        WatchLink.shared.onReceive = { payload in
            WorkoutManager.current?.handleRemote(payload)
        }
        WatchLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(workout)
                .environmentObject(state)
        }
    }
}

struct WatchRootView: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        if workout.isRunning, let recovery = workout.recovery {
            RecoveryView(state: recovery)
        } else if workout.isRunning {
            SessionView()
        } else if let summary = workout.summary {
            SummaryView(runner: summary)
        } else {
            TabView {
                QuickLogView()
                StartView()
            }
            .tabViewStyle(.verticalPage)
        }
    }
}
