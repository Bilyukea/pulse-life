import SwiftUI
import SwiftData

struct SettingsView: View {
    let storeMode: Store.Mode
    @Environment(\.modelContext) private var context
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]
    @AppStorage(USDAClient.keyDefaultsName) private var usdaKey = ""
    @AppStorage(Prefs.usdaEnabled) private var usdaEnabled = false

    // Профиль
    @AppStorage(Prefs.sex) private var sex = Prefs.defaultSex
    @AppStorage(Prefs.birthYear) private var birthYear = Prefs.defaultBirthYear
    @AppStorage(Prefs.heightCm) private var height = Prefs.defaultHeight
    // Вода и кофе
    @AppStorage(Prefs.waterButton1) private var water1 = Prefs.defaultWater1
    @AppStorage(Prefs.waterButton2) private var water2 = Prefs.defaultWater2
    @AppStorage(Prefs.caffeineLimit) private var caffeineLimit = Prefs.defaultCaffeineLimit
    @AppStorage(Prefs.coffeeCutoffHour) private var coffeeCutoff = Prefs.defaultCoffeeCutoff
    @AppStorage(Prefs.drinkWater) private var countDrinkWater = true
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
    @AppStorage(Prefs.plannerCategoryMenu) private var plannerCategoryMenu = false
    @AppStorage(Prefs.plannerPickVariant) private var plannerPickVariant = false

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

                Section {
                    if let goal = goals.first {
                        GoalEditor(goal: goal)
                    } else {
                        Button("Задать цели") {
                            context.insert(DailyGoal())
                            SnapshotService.refresh()
                        }
                    }
                } header: {
                    Text("Цели на день")
                } footer: {
                    Text("Калории и БЖУ связаны: 1 г белка или углеводов — 4 ккал, 1 г жира — 9 ккал. Меняете белки, жиры или углеводы — калории пересчитываются. Меняете калории — БЖУ уменьшаются или растут пропорционально, соотношение сохраняется. Проценты — доля калорий из каждого.")
                }

                Section {
                    Stepper(value: $water1, in: 50...1000, step: 50) {
                        LabeledContent("Кнопка 1", value: "\(water1) мл")
                    }
                    Stepper(value: $water2, in: 50...1500, step: 50) {
                        LabeledContent("Кнопка 2", value: "\(water2) мл")
                    }
                    Toggle("Напитки засчитываются в воду", isOn: $countDrinkWater)
                    Stepper(value: $caffeineLimit, in: 100...800, step: 50) {
                        LabeledContent("Предел кофеина", value: "\(caffeineLimit) мг/день")
                    }
                    Stepper(value: $coffeeCutoff, in: 10...22) {
                        LabeledContent("Кофе не позже", value: "\(coffeeCutoff):00")
                    }
                } header: {
                    Text("Вода и кофе")
                } footer: {
                    Text("Напитки в воду: кофе и чай — по объёму чашки (эспрессо 30 мл, капучино 180, американо 250, чай 350), продукты — по водному эквиваленту из карточки (кола, сок — 100 %). Кофе после этого часа и сверх предела подсвечивается на экране дня и сравнивается со сном в аналитике.")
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
                    Picker("Категории в «Что купить»", selection: $plannerCategoryMenu) {
                        Text("Лента сверху").tag(false)
                        Text("Выпадающий список").tag(true)
                    }
                    Toggle("Выбор конкретного товара вместо продукта", isOn: $plannerPickVariant)
                } header: {
                    Text("Покупки")
                } footer: {
                    Text("Магазины появятся в списке покупок и в чеках. Чеки Biedronka и Lidl приходят автоматически с сервера Pulse Receipts. «Выбор конкретного товара»: в «Что купить» по нажатию на продукт можно взять один из входящих в него товаров.")
                }

                Section {
                    NavigationLink {
                        BodyView()
                    } label: {
                        Label("Весы Mi Body Composition Scale 2", systemImage: "scalemass")
                    }
                    NavigationLink {
                        PressureView()
                    } label: {
                        Label("Тонометр Omron", systemImage: "heart.text.square")
                    }
                } header: {
                    Text("Устройства")
                }

                Section {
                    NavigationLink {
                        TripsView()
                    } label: {
                        Label("Журнал поездок", systemImage: "road.lanes")
                    }
                    NavigationLink {
                        CarView()
                    } label: {
                        Label("Адаптер OBD2 и запись поездок", systemImage: "car")
                    }
                } header: {
                    Text("Машина")
                } footer: {
                    Text("Журнал пробегов ведётся сам: адаптер OBD2 по Bluetooth даёт скорость и обороты, телефон — маршрут.")
                }

                Section {
                    LabeledContent("Справочник КБЖУ", value: "\(ReferenceFoods.all.count) продуктов")
                    Toggle("Искать ещё и в USDA", isOn: $usdaEnabled)
                    if usdaEnabled {
                        TextField("Свой ключ USDA (необязательно)", text: $usdaKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Поиск продуктов")
                } footer: {
                    Text(usdaEnabled
                         ? "Сначала ищем во встроенном справочнике, затем в Open Food Facts и в американской базе USDA. Без своего ключа USDA — до 30 поисков в час; ключ бесплатно выдают на api.data.gov/signup."
                         : "Основная база — встроенный справочник КБЖУ: работает без интернета. Упакованные товары ищутся в Open Food Facts. Американскую базу USDA можно включить как дополнительную.")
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

/// Цели на день. Калории и БЖУ связаны: 1 г белка и углеводов ≈ 4 ккал, 1 г жира ≈ 9 ккал (коэффициенты Этуотера).
/// Меняете белки, жиры или углеводы — калории пересчитываются из БЖУ.
/// Меняете калории — белки, жиры и углеводы пропорционально масштабируются, соотношение сохраняется.
private struct GoalEditor: View {
    @Bindable var goal: DailyGoal

    static let kcalPerProtein = 4.0
    static let kcalPerFat = 9.0
    static let kcalPerCarbs = 4.0

    private var macroKcal: Double {
        goal.protein * Self.kcalPerProtein + goal.fat * Self.kcalPerFat + goal.carbs * Self.kcalPerCarbs
    }

    var body: some View {
        Stepper(value: kcalBinding, in: 800...6000, step: 50) {
            LabeledContent("Калории, ккал", value: "\(Int(goal.kcal.rounded()))")
        }
        macroRow("Белки, г", value: macroBinding(\.protein), step: 5, kcalPerGram: Self.kcalPerProtein)
        macroRow("Жиры, г", value: macroBinding(\.fat), step: 5, kcalPerGram: Self.kcalPerFat)
        macroRow("Углеводы, г", value: macroBinding(\.carbs), step: 10, kcalPerGram: Self.kcalPerCarbs)
        if abs(macroKcal - goal.kcal) > 15 {
            VStack(alignment: .leading, spacing: 6) {
                Text("Калории не совпадают с БЖУ: по белкам, жирам и углеводам выходит \(Int(macroKcal.rounded())) ккал.")
                    .font(.footnote).foregroundStyle(.orange)
                HStack {
                    Button("Калории = БЖУ") { setKcalFromMacros() }
                    Spacer()
                    Button("БЖУ под калории") { scaleMacros(to: goal.kcal) }
                }
                .buttonStyle(.bordered)
                .font(.footnote)
            }
        }
        Stepper(value: $goal.waterMl, in: 0...6000, step: 250) {
            LabeledContent("Вода, мл", value: "\(Int(goal.waterMl))")
        }
        .onChange(of: goal.waterMl) { _, _ in touch() }
    }

    private func macroRow(_ title: String, value: Binding<Double>, step: Double, kcalPerGram: Double) -> some View {
        Stepper(value: value, in: 0...1000, step: step) {
            LabeledContent(title) {
                let share = goal.kcal > 0 ? value.wrappedValue * kcalPerGram / goal.kcal * 100 : 0
                Text("\(Int(value.wrappedValue.rounded()))  ·  \(Int(share.rounded())) %")
                    .monospacedDigit()
            }
        }
    }

    /// Изменение калорий масштабирует БЖУ пропорционально.
    private var kcalBinding: Binding<Double> {
        Binding(
            get: { goal.kcal },
            set: { newKcal in scaleMacros(to: newKcal) }
        )
    }

    /// Изменение белков, жиров или углеводов пересчитывает калории.
    private func macroBinding(_ keyPath: ReferenceWritableKeyPath<DailyGoal, Double>) -> Binding<Double> {
        Binding(
            get: { goal[keyPath: keyPath] },
            set: { newValue in
                goal[keyPath: keyPath] = max(0, newValue.rounded())
                setKcalFromMacros()
            }
        )
    }

    private func setKcalFromMacros() {
        goal.kcal = macroKcal.rounded()
        touch()
    }

    private func scaleMacros(to newKcal: Double) {
        let current = macroKcal
        if current > 0 {
            let factor = newKcal / current
            goal.protein = (goal.protein * factor).rounded()
            goal.fat = (goal.fat * factor).rounded()
            goal.carbs = (goal.carbs * factor).rounded()
        } else {
            // БЖУ не заданы: стартовое соотношение 25 % белки, 30 % жиры, 45 % углеводы.
            goal.protein = (newKcal * 0.25 / Self.kcalPerProtein).rounded()
            goal.fat = (newKcal * 0.30 / Self.kcalPerFat).rounded()
            goal.carbs = (newKcal * 0.45 / Self.kcalPerCarbs).rounded()
        }
        goal.kcal = newKcal
        touch()
    }

    private func touch() {
        goal.updatedAt = Date()
        SnapshotService.refresh()
    }
}
