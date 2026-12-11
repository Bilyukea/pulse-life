import SwiftUI
import SwiftData

struct SettingsView: View {
    let storeMode: Store.Mode
    @Environment(\.modelContext) private var context
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]
    @AppStorage(USDAClient.keyDefaultsName) private var usdaKey = ""

    // Профиль
    @AppStorage(Prefs.sex) private var sex = Prefs.defaultSex
    @AppStorage(Prefs.birthYear) private var birthYear = Prefs.defaultBirthYear
    @AppStorage(Prefs.heightCm) private var height = Prefs.defaultHeight
    // Вода и кофе
    @AppStorage(Prefs.waterButton1) private var water1 = Prefs.defaultWater1
    @AppStorage(Prefs.waterButton2) private var water2 = Prefs.defaultWater2
    @AppStorage(Prefs.caffeineLimit) private var caffeineLimit = Prefs.defaultCaffeineLimit
    @AppStorage(Prefs.coffeeCutoffHour) private var coffeeCutoff = Prefs.defaultCoffeeCutoff
    // Сон
    @AppStorage(Prefs.sleepTarget) private var sleepTarget = Prefs.defaultSleepTarget
    @AppStorage(Prefs.bedtimeReminder) private var bedtimeReminder = false
    @AppStorage(Prefs.bedtimeMinutes) private var bedtimeMinutes = Prefs.defaultBedtime
    // Напоминания
    @AppStorage(Prefs.waterReminder) private var waterReminder = false
    @AppStorage(Prefs.waterReminderHours) private var waterHours = Prefs.defaultWaterHours
    @AppStorage(Prefs.weighReminder) private var weighReminder = false
    @AppStorage(Prefs.weighWeekday) private var weighWeekday = Prefs.defaultWeighWeekday
    @AppStorage(Prefs.weighMinutes) private var weighMinutes = Prefs.defaultWeighMinutes
    // Пульс
    @AppStorage(Prefs.z2Low) private var z2Low = Prefs.defaultZ2Low
    @AppStorage(Prefs.z2High) private var z2High = Prefs.defaultZ2High
    @AppStorage(Prefs.maxHR) private var maxHR = Prefs.defaultMaxHR
    // Покупки
    @AppStorage(Prefs.monthlyBudget) private var budget = Prefs.defaultBudget
    @AppStorage(Prefs.stores) private var stores = Prefs.defaultStores

    @State private var exportFiles: [URL] = []

    private var age: Int { Calendar.current.component(.year, from: Date()) - birthYear }

    /// Основной обмен по формуле Миффлина — Сан Жеора.
    private var bmr: Double {
        let weight = HealthKitService.shared.weights.last?.kg ?? 80
        return 10 * weight + 6.25 * height - 5 * Double(age) + (sex == "male" ? 5 : -161)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Пол", selection: $sex) {
                        Text("Мужской").tag("male")
                        Text("Женский").tag("female")
                    }
                    Stepper(value: $birthYear, in: 1930...2015) {
                        LabeledContent("Год рождения", value: "\(birthYear) (\(age) лет)")
                    }
                    Stepper(value: $height, in: 120...220, step: 1) {
                        LabeledContent("Рост", value: "\(Int(height)) см")
                    }
                    LabeledContent("Основной обмен", value: "≈\(Int(bmr)) ккал")
                } header: {
                    Text("Профиль")
                } footer: {
                    Text("Нужен для состава тела с весов, ИМТ и оценки основного обмена (Миффлин — Сан Жеор).")
                }

                Section("Цели на день") {
                    if let goal = goals.first {
                        GoalEditor(goal: goal)
                    } else {
                        Button("Задать цели") {
                            context.insert(DailyGoal())
                            SnapshotService.refresh()
                        }
                    }
                }

                Section {
                    Stepper(value: $water1, in: 50...1000, step: 50) {
                        LabeledContent("Кнопка 1", value: "\(water1) мл")
                    }
                    Stepper(value: $water2, in: 50...1500, step: 50) {
                        LabeledContent("Кнопка 2", value: "\(water2) мл")
                    }
                    Stepper(value: $caffeineLimit, in: 100...800, step: 50) {
                        LabeledContent("Предел кофеина", value: "\(caffeineLimit) мг/день")
                    }
                    Stepper(value: $coffeeCutoff, in: 10...22) {
                        LabeledContent("Кофе не позже", value: "\(coffeeCutoff):00")
                    }
                } header: {
                    Text("Вода и кофе")
                } footer: {
                    Text("Кофе после этого часа и сверх предела подсвечивается на экране дня и сравнивается со сном в аналитике.")
                }

                Section {
                    Stepper(value: $sleepTarget, in: 5...10, step: 0.5) {
                        LabeledContent("Цель сна", value: "\(sleepTarget.short) ч")
                    }
                    timeRow("Отбой", minutes: $bedtimeMinutes)
                    Toggle("Напоминать за 30 минут до отбоя", isOn: $bedtimeReminder)
                        .onChange(of: bedtimeReminder) { _, on in remindersChanged(on) }
                } header: {
                    Text("Сон")
                }

                Section {
                    Toggle("Пить воду", isOn: $waterReminder)
                        .onChange(of: waterReminder) { _, on in remindersChanged(on) }
                    if waterReminder {
                        Stepper(value: $waterHours, in: 1...4) {
                            LabeledContent("Каждые", value: "\(waterHours) ч, с 10 до 20")
                        }
                    }
                    Toggle("Взвешивание и замеры", isOn: $weighReminder)
                        .onChange(of: weighReminder) { _, on in remindersChanged(on) }
                    if weighReminder {
                        Picker("День", selection: $weighWeekday) {
                            ForEach(1...7, id: \.self) { day in
                                Text(Calendar.current.weekdaySymbols[day - 1].capitalized).tag(day)
                            }
                        }
                        timeRow("Время", minutes: $weighMinutes)
                    }
                } header: {
                    Text("Напоминания")
                }
                .onChange(of: waterHours) { _, _ in NotificationService.reschedule() }
                .onChange(of: weighWeekday) { _, _ in NotificationService.reschedule() }
                .onChange(of: weighMinutes) { _, _ in NotificationService.reschedule() }
                .onChange(of: bedtimeMinutes) { _, _ in NotificationService.reschedule() }

                Section {
                    Stepper(value: $z2Low, in: 90...170) {
                        LabeledContent("Z2 от", value: "\(z2Low) уд/мин")
                    }
                    Stepper(value: $z2High, in: 100...180) {
                        LabeledContent("Z2 до", value: "\(z2High) уд/мин")
                    }
                    Stepper(value: $maxHR, in: 150...210) {
                        LabeledContent("Максимальный пульс", value: "\(maxHR) уд/мин")
                    }
                } header: {
                    Text("Пульсовые зоны")
                } footer: {
                    Text("Используются в графиках тренировок. Коридор пульса для часов задаётся в программе.")
                }

                Section {
                    LabeledContent("Лимит на еду в месяц") {
                        TextField("2000", value: $budget, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 100)
                    }
                    TextField("Магазины через запятую", text: $stores, axis: .vertical)
                    NavigationLink {
                        ReceiptsSettingsView()
                    } label: {
                        Label("Чеки Biedronka и Lidl", systemImage: "doc.text.magnifyingglass")
                    }
                } header: {
                    Text("Покупки")
                } footer: {
                    Text("Магазины появятся в списке покупок и в чеках. Чеки Biedronka и Lidl приходят автоматически с сервера Pulse Receipts.")
                }

                Section {
                    NavigationLink {
                        BodyView()
                    } label: {
                        Label("Весы Mi Body Composition Scale 2", systemImage: "scalemass")
                    }
                } header: {
                    Text("Устройства")
                }

                Section {
                    TextField("Свой ключ USDA (необязательно)", text: $usdaKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Поиск продуктов")
                } footer: {
                    Text("Без ключа используется общий бесплатный ключ USDA — до 30 поисков в час. Свой ключ бесплатно выдают на api.data.gov/signup.")
                }

                Section {
                    LabeledContent("Хранение", value: storeMode.rawValue)
                    Button("Доступ к «Здоровью»") {
                        Task {
                            await HealthKitService.shared.requestAuthorization()
                            await HealthKitService.shared.loadWeights()
                        }
                    }
                    if exportFiles.isEmpty {
                        Button("Подготовить выгрузку в CSV") { exportFiles = ExportService.makeFiles() }
                    } else {
                        ShareLink(items: exportFiles) {
                            Label("Отправить файлы (\(exportFiles.count))", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("Данные")
                } footer: {
                    Text("Еда, вода, кофеин, вес и тренировки записываются в «Здоровье»; вес, активность и сон читаются оттуда. Если запрос доступа не появляется: Настройки → Здоровье → Доступ к данным → Pulse Life.")
                }

                Section("О приложении") {
                    LabeledContent("Версия", value: Self.version)
                }
            }
            .navigationTitle("Настройки")
        }
    }

    private func timeRow(_ title: String, minutes: Binding<Int>) -> some View {
        let binding = Binding<Date>(
            get: {
                Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                      second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            })
        return DatePicker(title, selection: binding, displayedComponents: .hourAndMinute)
    }

    private func remindersChanged(_ turnedOn: Bool) {
        Task {
            if turnedOn { _ = await NotificationService.requestAuthorization() }
            NotificationService.reschedule()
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
            SnapshotService.refresh()
        }
    }
}
