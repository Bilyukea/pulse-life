import SwiftUI

/// Вторая страница: выбор программы дорожки и режим переходов.
struct StartView: View {
    @EnvironmentObject var workout: WorkoutManager
    @EnvironmentObject var state: WatchState
    @AppStorage("transitionMode") private var modeRaw: String = TransitionMode.confirm.rawValue
    @AppStorage("autoDelaySeconds") private var autoDelay: Int = 10

    private var settings: EngineSettings {
        var s = EngineSettings()
        s.mode = TransitionMode(rawValue: modeRaw) ?? .confirm
        s.autoDelaySeconds = autoDelay
        return s
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        workout.start(program: .outdoor(), settings: settings, outdoor: true)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Бег на улице").font(.headline)
                            Text("Коридор 125–140, темп, уклон, ускорения")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                } header: {
                    Text("Улица")
                }
                Section("Дорожка") {
                    ForEach(state.programs) { program in
                        Button {
                            workout.start(program: program, settings: settings)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(program.title).font(.headline)
                                if !program.subtitle.isEmpty {
                                    Text(program.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Text("≈\(program.estimatedSeconds / 60) мин")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Переходы по пульсу") {
                    Picker("Режим", selection: $modeRaw) {
                        ForEach(TransitionMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode.rawValue)
                        }
                    }
                    if modeRaw == TransitionMode.auto.rawValue {
                        Stepper(value: $autoDelay, in: 0...60, step: 5) {
                            Text("Задержка \(autoDelay) с")
                        }
                    }
                }
                Section {
                    Stepper(value: $workout.window, in: RunMath.windowRange, step: 1) {
                        Text("Окно \(workout.window) с")
                    }
                } header: {
                    Text("Усреднение")
                } footer: {
                    Text("Темп, каденс и уклон показываются средними за это окно. Во время бега окно меняется колёсиком.")
                }
                if let err = workout.lastError {
                    Section {
                        Text(err).font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Тренировка")
        }
        .onAppear { workout.requestAuthorization() }
    }
}
