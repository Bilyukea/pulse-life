import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var day = Day.start()

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    private var title: String {
        if isToday { return "Сегодня" }
        if Calendar.current.isDateInYesterday(day) { return "Вчера" }
        return day.formatted(.dateTime.day().month(.wide))
    }

    var body: some View {
        NavigationStack {
            DayContent(day: day)
                .id(day)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .disabled(isToday)
                    }
                }
        }
        .onChange(of: scenePhase) { old, phase in
            // Приложение открыли на следующий день — показываем новый день,
            // если до этого был открыт «сегодняшний».
            if phase == .active, old != .active, Calendar.current.isDateInYesterday(day) {
                day = Day.start()
            }
        }
        .task {
            await HealthKitService.shared.requestAuthorization()
            await HealthKitService.shared.loadWeights()
        }
    }

    private func shift(_ days: Int) {
        if let next = Calendar.current.date(byAdding: .day, value: days, to: day), next <= Day.start() {
            day = next
        }
    }
}

private struct DayContent: View {
    let day: Date

    @Environment(\.modelContext) private var context
    @Query private var food: [FoodEntry]
    @Query private var water: [WaterEntry]
    @Query private var coffee: [CaffeineEntry]
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]

    @AppStorage(Prefs.waterButton1) private var water1 = Prefs.defaultWater1
    @AppStorage(Prefs.waterButton2) private var water2 = Prefs.defaultWater2
    @State private var addMeal: MealType?
    @State private var editing: FoodEntry?
    @State private var waterEditor: WaterEditorTarget?
    @State private var composeTarget: ComposeTarget?
    @State private var portionTarget: PortionTarget?
    @State private var pendingPortion: PortionTarget?
    @State private var showCooking = false
    @State private var copySource: FoodEntry?
    @State private var showCopyDialog = false

    init(day: Date) {
        self.day = day
        let from = day
        let to = Day.end(of: day)
        _food = Query(filter: #Predicate<FoodEntry> { $0.date >= from && $0.date < to },
                      sort: \FoodEntry.date)
        _water = Query(filter: #Predicate<WaterEntry> { $0.date >= from && $0.date < to },
                       sort: \WaterEntry.date)
        _coffee = Query(filter: #Predicate<CaffeineEntry> { $0.date >= from && $0.date < to },
                        sort: \CaffeineEntry.date)
    }

    private var goalWater: Double { goals.first?.waterMl ?? 2500 }
    private var waterMl: Double { water.reduce(0) { $0 + $1.milliliters } }

    /// Время для новой записи воды и кофе: сейчас, а для прошлых дней — полдень того дня.
    private var stamp: Date {
        if Calendar.current.isDateInToday(day) { return Date() }
        return Calendar.current.date(byAdding: .hour, value: 12, to: day) ?? day
    }

    var body: some View {
        List {
            SummarySection(food: food, goal: goals.first)

            ForEach(MealType.allCases) { meal in
                MealSection(
                    meal: meal,
                    entries: food.filter { $0.mealRaw == meal.rawValue },
                    onAdd: { addMeal = meal },
                    onRepeat: { repeatYesterday(meal: meal) },
                    onCompose: { composeTarget = ComposeTarget(meal: meal, rows: food.compactMap { EntrySnapshot($0) }) },
                    onEdit: { editing = $0 },
                    onCopy: { entry in
                        copySource = entry
                        showCopyDialog = true
                    },
                    onDelete: delete)
            }

            Section {
                Button("Повторить весь вчерашний день") { repeatYesterday(meal: nil) }
            }

            Section {
                NavigationLink {
                    DishesView(day: day)
                } label: {
                    Label("Мои блюда", systemImage: "fork.knife")
                }
                Button {
                    showCooking = true
                } label: {
                    Label(CookingSession.hasSaved ? "Продолжить готовку" : "Готовить блюдо", systemImage: "frying.pan")
                }
            } header: {
                Text("Блюда")
            } footer: {
                Text("Блюдо собирается из нескольких продуктов; в дневник добавляется съеденная часть. Собрать блюдо из уже записанных продуктов — меню «…» у приёма пищи.")
            }

            waterSection
            CoffeeSection(entries: coffee, stamp: stamp)
            if Calendar.current.isDateInToday(day) {
                SleepSection()
                ActivitySection(eaten: food.reduce(0) { $0 + $1.kcal })
            }
            WeightSection()
        }
        .sheet(item: $waterEditor) { target in
            WaterEntrySheet(entry: target.entry, defaultDate: stamp) { ml, date in
                saveWater(ml: ml, date: date, replacing: target.entry)
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Куда скопировать «\(copySource?.product?.name ?? "запись")»?",
                            isPresented: $showCopyDialog, titleVisibility: .visible) {
            ForEach(MealType.allCases) { meal in
                Button(meal == copySource?.meal ? "\(meal.title) (тот же приём)" : meal.title) {
                    copyEntry(to: meal)
                }
            }
            Button("Отмена", role: .cancel) { copySource = nil }
        }
        .sheet(item: $composeTarget, onDismiss: presentPendingPortion) { target in
            DishComposerView(rows: target.rows,
                             preselected: Set(target.rows.filter { $0.mealRaw == target.meal.rawValue }.map(\.id))) { product in
                if let product {
                    pendingPortion = PortionTarget(product: product, meal: target.meal)
                }
                composeTarget = nil
            }
        }
        .fullScreenCover(isPresented: $showCooking, onDismiss: presentPendingPortion) {
            CookingModeView { product in
                if let product {
                    pendingPortion = PortionTarget(product: product, meal: MealType.suggested())
                }
                showCooking = false
            }
        }
        .sheet(item: $portionTarget) { target in
            NavigationStack {
                AmountView(product: target.product, day: day, meal: target.meal) { portionTarget = nil }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Не сейчас") { portionTarget = nil }
                        }
                    }
            }
        }
        .sheet(item: $addMeal) { meal in
            AddFoodView(day: day, meal: meal)
        }
        .sheet(item: $editing) { entry in
            NavigationStack {
                AmountView(entry: entry) { editing = nil }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Отмена") { editing = nil }
                        }
                    }
            }
        }
    }

    private var waterSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading) {
                    Text("\(Int(waterMl)) мл").font(.title3.bold())
                    Text("цель \(Int(goalWater)) мл").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("+\(water1)") { addWater(Double(water1)) }.buttonStyle(.bordered)
                Button("+\(water2)") { addWater(Double(water2)) }.buttonStyle(.bordered)
                Button {
                    waterEditor = WaterEditorTarget(entry: nil)
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Другой объём")
            }
            ProgressView(value: min(waterMl / max(goalWater, 1), 1)).tint(.cyan)
            ForEach(water) { entry in
                HStack {
                    Image(systemName: entry.isFromDrink ? "cup.and.saucer" : "drop")
                        .foregroundStyle(.cyan)
                        .frame(width: 20)
                    Text(entry.label.isEmpty ? "Вода" : entry.label)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(entry.milliliters)) мл · \(entry.date.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !entry.isFromDrink { waterEditor = WaterEditorTarget(entry: entry) }
                }
                .swipeActions {
                    if !entry.isFromDrink {
                        Button("Удалить", role: .destructive) { deleteWater(entry) }
                    }
                }
            }
        } header: {
            Text("Вода")
        } footer: {
            if water.contains(where: \.isFromDrink) {
                Text("Вода из напитков удаляется и меняется вместе с самим напитком (кофе, чай, продукт).")
            }
        }
    }

    private func addWater(_ ml: Double) {
        saveWater(ml: ml, date: stamp, replacing: nil)
    }

    /// Новая запись воды или изменение существующей (объём и время).
    private func saveWater(ml: Double, date: Date, replacing old: WaterEntry?) {
        guard ml > 0 else { return }
        let entry: WaterEntry
        if let old {
            HealthKitService.shared.delete(uid: old.uid)
            old.uid = UUID().uuidString
            old.milliliters = ml
            old.date = date
            entry = old
        } else {
            entry = WaterEntry(milliliters: ml, date: date)
            context.insert(entry)
        }
        HealthKitService.shared.saveWater(uid: entry.uid, milliliters: ml, date: entry.date)
        saveAndRefresh()
    }

    private func deleteWater(_ entry: WaterEntry) {
        HealthKitService.shared.delete(uid: entry.uid)
        context.delete(entry)
        saveAndRefresh()
    }

    /// После сохранения блюда предлагает указать съеденную часть.
    private func presentPendingPortion() {
        if let pending = pendingPortion {
            pendingPortion = nil
            portionTarget = pending
        }
    }

    /// Копия записи в выбранный приём пищи: тот же продукт и количество, время — текущее.
    private func copyEntry(to meal: MealType) {
        guard let source = copySource else { return }
        copySource = nil
        let copy = FoodEntry(product: source.product, amount: source.amount, unit: source.unit,
                             grams: source.grams, date: stamp, meal: meal)
        context.insert(copy)
        HealthKitService.shared.saveFood(copy)
        DrinkWater.record(for: copy, in: context)
        saveAndRefresh()
    }

    private func delete(_ entry: FoodEntry) {
        HealthKitService.shared.delete(uid: entry.uid)
        DrinkWater.remove(sourceUID: entry.uid, in: context)
        context.delete(entry)
        saveAndRefresh()
    }

    /// Копирует вчерашние записи в открытый день с тем же временем суток.
    private func repeatYesterday(meal: MealType?) {
        let from = Calendar.current.date(byAdding: .day, value: -1, to: day) ?? day
        let to = day
        let descriptor = FetchDescriptor<FoodEntry>(
            predicate: #Predicate { $0.date >= from && $0.date < to })
        let source = (try? context.fetch(descriptor)) ?? []
        for old in source {
            if let meal, old.mealRaw != meal.rawValue { continue }
            let date = Calendar.current.date(byAdding: .day, value: 1, to: old.date) ?? old.date
            let copy = FoodEntry(product: old.product, amount: old.amount, unit: old.unit,
                                 grams: old.grams, date: date, meal: old.meal)
            context.insert(copy)
            HealthKitService.shared.saveFood(copy)
            DrinkWater.record(for: copy, in: context)
        }
        saveAndRefresh()
    }

    private func saveAndRefresh() {
        try? context.save()
        SnapshotService.refresh()
    }
}

// MARK: - Сводка дня

private struct SummarySection: View {
    let food: [FoodEntry]
    let goal: DailyGoal?

    private var goalKcal: Double { goal?.kcal ?? 2200 }
    private var kcal: Double { food.reduce(0) { $0 + $1.kcal } }
    private var protein: Double { food.reduce(0) { $0 + $1.protein } }
    private var fat: Double { food.reduce(0) { $0 + $1.fat } }
    private var carbs: Double { food.reduce(0) { $0 + $1.carbs } }

    var body: some View {
        Section {
            HStack(spacing: 20) {
                Ring(value: kcal, goal: goalKcal, color: kcal > goalKcal ? .orange : .red, lineWidth: 12) {
                    VStack(spacing: 0) {
                        Text("\(Int(abs(goalKcal - kcal).rounded()))").font(.title2.bold())
                        Text(kcal > goalKcal ? "ккал сверх цели" : "ккал осталось")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 10) {
                    MacroBar(title: "Белки", value: protein, goal: goal?.protein ?? 140, color: .blue)
                    MacroBar(title: "Жиры", value: fat, goal: goal?.fat ?? 70, color: .orange)
                    MacroBar(title: "Углеводы", value: carbs, goal: goal?.carbs ?? 240, color: .green)
                }
            }
            .padding(.vertical, 6)
            LabeledContent("Съедено", value: "\(Int(kcal.rounded())) из \(Int(goalKcal)) ккал")
                .font(.footnote)
        }
    }
}

// MARK: - Приём пищи

private struct MealSection: View {
    let meal: MealType
    let entries: [FoodEntry]
    let onAdd: () -> Void
    let onRepeat: () -> Void
    let onCompose: () -> Void
    let onEdit: (FoodEntry) -> Void
    let onCopy: (FoodEntry) -> Void
    let onDelete: (FoodEntry) -> Void

    private var kcal: Double { entries.reduce(0) { $0 + $1.kcal } }

    var body: some View {
        Section {
            ForEach(entries) { entry in
                Button { onEdit(entry) } label: { EntryRow(entry: entry) }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Удалить", role: .destructive) { onDelete(entry) }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            onCopy(entry)
                        } label: {
                            Label("Копировать", systemImage: "plus.square.on.square")
                        }
                        .tint(.blue)
                    }
            }
            Button(action: onAdd) {
                Label("Добавить", systemImage: "plus")
            }
        } header: {
            HStack {
                Text(meal.title)
                Spacer()
                if kcal > 0 { Text("\(Int(kcal.rounded())) ккал") }
                Menu {
                    Button("Повторить вчерашний", action: onRepeat)
                    Button("Собрать блюдо из записей", action: onCompose)
                        .disabled(entries.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }
}

private struct EntryRow: View {
    let entry: FoodEntry

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.product?.name ?? "Продукт удалён")
                Text("\(entry.amount.formatted()) \(entry.unit.title) · \(entry.date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(entry.kcal.rounded())) ккал").foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Общие элементы

struct Ring<Content: View>: View {
    let value: Double
    let goal: Double
    let color: Color
    var lineWidth: CGFloat = 10
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(value / max(goal, 1), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            content()
        }
        .padding(lineWidth / 2)
    }
}

private struct MacroBar: View {
    let title: String
    let value: Double
    let goal: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text("\(Int(value.rounded())) / \(Int(goal)) г").font(.caption).foregroundStyle(.secondary)
            }
            ProgressView(value: min(value / max(goal, 1), 1)).tint(color)
        }
    }
}

struct WaterEditorTarget: Identifiable {
    let id = UUID()
    let entry: WaterEntry?
}

/// Добавление воды нестандартного объёма или правка записи: объём и время.
struct WaterEntrySheet: View {
    let entry: WaterEntry?
    let onSave: (Double, Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var ml: Double?
    @State private var date: Date

    private let presets: [Double] = [100, 150, 200, 300, 330, 400, 750, 1000]

    init(entry: WaterEntry?, defaultDate: Date, onSave: @escaping (Double, Date) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _ml = State(initialValue: entry?.milliliters)
        _date = State(initialValue: entry?.date ?? defaultDate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Объём") {
                    HStack {
                        TextField("Сколько выпили", value: $ml, format: .number)
                            .keyboardType(.numberPad)
                        Text("мл").foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(presets, id: \.self) { value in
                            Button("\(Int(value))") { ml = value }
                                .buttonStyle(.bordered)
                                .tint(ml == value ? .cyan : .gray)
                        }
                    }
                }
                Section("Время") {
                    DatePicker("Когда", selection: $date, displayedComponents: [.hourAndMinute])
                }
            }
            .navigationTitle(entry == nil ? "Вода" : "Изменить запись")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        onSave(ml ?? 0, date)
                        dismiss()
                    }
                    .disabled((ml ?? 0) <= 0 || (ml ?? 0) > 5000)
                }
            }
        }
    }
}

/// Сбор блюда из записей дня: приём пищи, откуда открыли, и снимок записей.
struct ComposeTarget: Identifiable {
    let id = UUID()
    let meal: MealType
    let rows: [EntrySnapshot]
}

/// Блюдо, для которого нужно указать съеденную часть.
struct PortionTarget: Identifiable {
    let id = UUID()
    let product: Product
    let meal: MealType
}
