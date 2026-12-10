import SwiftUI
import SwiftData
import WidgetKit

struct SettingsView: View {
    let storeMode: Store.Mode
    @Environment(\.modelContext) private var context
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]
    @AppStorage(USDAClient.keyDefaultsName) private var usdaKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Цели на день") {
                    if let goal = goals.first {
                        GoalEditor(goal: goal)
                    } else {
                        Button("Задать цели") { context.insert(DailyGoal()) }
                    }
                }
                Section {
                    LabeledContent("Хранение", value: storeMode.rawValue)
                    Button("Доступ к «Здоровью»") {
                        Task {
                            await HealthKitService.shared.requestAuthorization()
                            await HealthKitService.shared.loadWeights()
                        }
                    }
                } header: {
                    Text("Данные")
                } footer: {
                    Text("Еда, вода и кофеин записываются в «Здоровье», вес читается оттуда. Если запрос не появляется, откройте Настройки → Здоровье → Доступ к данным → Pulse Life.")
                }
                Section {
                    TextField("Свой ключ USDA (необязательно)", text: $usdaKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Поиск продуктов")
                } footer: {
                    Text("Без ключа используется общий бесплатный ключ USDA — до 30 поисков в час. Свой ключ бесплатно выдают на api.data.gov/signup. Позже поиск переедет на собственный сервер.")
                }
                Section("О приложении") {
                    LabeledContent("Версия", value: Self.version)
                }
            }
            .navigationTitle("Настройки")
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

private struct GoalEditor: View {
    @Bindable var goal: DailyGoal

    var body: some View {
        row("Калории, ккал", value: $goal.kcal, step: 50)
        row("Белки, г", value: $goal.protein, step: 5)
        row("Жиры, г", value: $goal.fat, step: 5)
        row("Углеводы, г", value: $goal.carbs, step: 10)
        row("Вода, мл", value: $goal.waterMl, step: 250)
    }

    private func row(_ title: String, value: Binding<Double>, step: Double) -> some View {
        Stepper(value: value, in: 0...10000, step: step) {
            LabeledContent(title, value: "\(Int(value.wrappedValue))")
        }
        .onChange(of: value.wrappedValue) { _, _ in
            goal.updatedAt = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
