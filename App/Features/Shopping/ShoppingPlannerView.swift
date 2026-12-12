import SwiftUI
import SwiftData

/// Товар-кандидат в список покупок, собранный из чеков за полгода.
struct PlanCandidate: Identifiable {
    let id: String              // нормализованное название
    let name: String
    let category: FoodCategory
    /// В скольких походах в магазин товар был куплен.
    let receipts: Int
    let spent: Double
    let lastDate: Date
    /// Средний промежуток между покупками, дней.
    let intervalDays: Double?
    /// Где брать: магазин, в котором товар покупали чаще всего.
    let store: String
    /// Последняя цена за единицу в этом магазине (после скидок).
    let price: Double
    /// Другой магазин, где последняя цена заметно ниже.
    let otherStore: String?
    let otherPrice: Double?
    /// Сколько штук обычно берёте за раз.
    let typicalCount: Int

    var daysSinceLast: Int {
        max(Int(Date().timeIntervalSince(lastDate) / 86_400), 0)
    }

    /// Пора покупать: с прошлой покупки прошло примерно столько, сколько обычно проходит.
    var isDue: Bool {
        guard let intervalDays, receipts >= 2 else { return false }
        return Double(daysSinceLast) >= intervalDays * 0.8
    }

    var frequencyText: String {
        var parts = ["\(receipts) \(Self.times(receipts)) за полгода"]
        if let intervalDays, receipts >= 2 {
            parts.append("раз в \(max(Int(intervalDays.rounded()), 1)) дн.")
        }
        parts.append(daysSinceLast == 0 ? "последний раз сегодня" : "последний раз \(daysSinceLast) дн. назад")
        return parts.joined(separator: " · ")
    }

    var storeText: String {
        var text = store.isEmpty ? "Магазин не указан" : "Где брать: \(store)"
        if price > 0 { text += " · \(money(price))" }
        if let otherStore, let otherPrice {
            text += " (в \(otherStore) дешевле: \(money(otherPrice)))"
        }
        return text
    }

    private static func times(_ count: Int) -> String {
        let lastTwo = count % 100
        let last = count % 10
        if (2...4).contains(last) && !(12...14).contains(lastTwo) { return "раза" }
        return "раз"
    }
}

struct PlanGroup: Identifiable {
    let category: FoodCategory
    let candidates: [PlanCandidate]
    var id: String { category.rawValue }
}

/// Собирает из чеков за полгода самые частые товары по категориям.
enum ShoppingPlanner {
    static let months = 6
    static let topCount = 15
    private static let hiddenKey = "shopping.planner.hidden"
    /// Строки чека, которые не товары: залог за тару, пакеты, сборы.
    private static let serviceWords = ["kaucj", "torba", "reklam", "opłata", "oplata", "zwrot", "siatka", "залог", "пакет"]

    static var hidden: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
    }

    static func hide(_ id: String) {
        var set = hidden
        set.insert(id)
        UserDefaults.standard.set(Array(set), forKey: hiddenKey)
    }

    static func resetHidden() {
        UserDefaults.standard.removeObject(forKey: hiddenKey)
    }

    private struct StoreStats {
        var count = 0
        var lastDate = Date.distantPast
        var lastPrice = 0.0
    }

    private struct Stats {
        var name = ""
        var category = FoodCategory.other
        var latest = Date.distantPast
        var days: Set<Date> = []
        var spent = 0.0
        var quantities: [Double] = []
        var stores: [String: StoreStats] = [:]
    }

    static func groups(purchases: [Purchase], excluding existing: Set<String>, now: Date = Date()) -> [PlanGroup] {
        let calendar = Calendar.current
        let since = calendar.date(byAdding: .month, value: -months, to: now) ?? now
        let skip = existing.union(hidden)
        var stats: [String: Stats] = [:]

        for purchase in purchases where purchase.date >= since {
            let day = calendar.startOfDay(for: purchase.date)
            var seen = Set<String>()
            for line in purchase.lines {
                let name = line.name.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                let key = CategoryMemory.normalized(name)
                if skip.contains(key) { continue }
                if serviceWords.contains(where: { key.contains($0) }) { continue }

                var item = stats[key] ?? Stats()
                if purchase.date >= item.latest {
                    item.latest = purchase.date
                    item.name = name
                    item.category = category(of: line)
                }
                item.days.insert(day)
                item.spent += line.total
                if line.isWeight != true, line.quantity > 0 {
                    item.quantities.append(line.quantity)
                }
                var store = item.stores[purchase.store] ?? StoreStats()
                if seen.insert(key).inserted { store.count += 1 }
                if purchase.date >= store.lastDate {
                    store.lastDate = purchase.date
                    store.lastPrice = unitPrice(of: line)
                }
                item.stores[purchase.store] = store
                stats[key] = item
            }
        }

        var byCategory: [FoodCategory: [PlanCandidate]] = [:]
        for (key, item) in stats {
            let candidate = makeCandidate(key: key, item: item)
            byCategory[candidate.category, default: []].append(candidate)
        }

        var result: [PlanGroup] = []
        for category in FoodCategory.allCases {
            guard var list = byCategory[category], !list.isEmpty else { continue }
            list.sort { lhs, rhs in
                if lhs.receipts != rhs.receipts { return lhs.receipts > rhs.receipts }
                if lhs.spent != rhs.spent { return lhs.spent > rhs.spent }
                return lhs.name < rhs.name
            }
            result.append(PlanGroup(category: category, candidates: Array(list.prefix(topCount))))
        }
        return result
    }

    private static func category(of line: PurchaseLine) -> FoodCategory {
        if let remembered = CategoryMemory.category(for: line.name) { return remembered }
        return line.category == .other ? FoodCategory.guess(line.name) : line.category
    }

    /// Цена за единицу после скидки.
    private static func unitPrice(of line: PurchaseLine) -> Double {
        if let paid = line.paid, line.quantity > 0 { return paid / line.quantity }
        return line.price
    }

    private static func makeCandidate(key: String, item: Stats) -> PlanCandidate {
        // Где брать: магазин, где покупали чаще; при равенстве — где последняя цена ниже.
        var bestStore = ""
        var best = StoreStats()
        for (store, value) in item.stores {
            let better = value.count > best.count
                || (value.count == best.count && value.lastPrice > 0 && (best.lastPrice == 0 || value.lastPrice < best.lastPrice))
            if better {
                bestStore = store
                best = value
            }
        }
        var otherStore: String?
        var otherPrice: Double?
        for (store, value) in item.stores where store != bestStore {
            guard value.lastPrice > 0, best.lastPrice > 0, value.lastPrice < best.lastPrice * 0.97 else { continue }
            if otherPrice == nil || value.lastPrice < (otherPrice ?? 0) {
                otherStore = store
                otherPrice = value.lastPrice
            }
        }

        let days = item.days.sorted()
        var interval: Double?
        if let first = days.first, let last = days.last, days.count > 1 {
            interval = last.timeIntervalSince(first) / 86_400 / Double(days.count - 1)
        }

        var typical = 1
        if !item.quantities.isEmpty {
            let sorted = item.quantities.sorted()
            typical = min(max(Int(sorted[sorted.count / 2].rounded()), 1), 20)
        }

        return PlanCandidate(id: key, name: item.name, category: item.category, receipts: days.count,
                             spent: item.spent, lastDate: item.latest, intervalDays: interval,
                             store: bestStore, price: best.lastPrice, otherStore: otherStore,
                             otherPrice: otherPrice, typicalCount: typical)
    }
}

/// Составление списка покупок по истории чеков: по категориям, топ-15 в каждой.
/// Смахнуть вправо — нужно, влево — не нужно.
struct ShoppingPlannerView: View {
    let onDone: () -> Void

    @Environment(\.modelContext) private var context
    @Query(sort: \Purchase.date) private var purchases: [Purchase]
    @Query private var items: [ShoppingItem]

    @State private var groups: [PlanGroup] = []
    @State private var loaded = false
    @State private var selected: FoodCategory?
    /// Выбранные товары: id → сколько штук.
    @State private var needed: [String: Int] = [:]
    @State private var skipped: Set<String> = []

    private var current: PlanGroup? {
        groups.first(where: { $0.category == selected }) ?? groups.first
    }

    private var neededCount: Int { needed.count }

    private var neededCost: Double {
        var sum = 0.0
        for group in groups {
            for candidate in group.candidates {
                if let count = needed[candidate.id] { sum += candidate.price * Double(count) }
            }
        }
        return sum
    }

    private func isDecided(_ candidate: PlanCandidate) -> Bool {
        needed[candidate.id] != nil || skipped.contains(candidate.id)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !groups.isEmpty {
                    categoryChips
                }
                List {
                    if loaded && groups.isEmpty {
                        Section {
                            Text("За последние полгода нет чеков с товарами — предлагать пока нечего. Подключите чеки Biedronka и Lidl в настройках или добавьте покупки вручную.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let group = current {
                        groupSections(group)
                    }
                }
            }
            .navigationTitle("Что купить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { onDone() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                summaryBar
            }
        }
        .task {
            guard !loaded else { return }
            let existing = Set(items.filter { !$0.isBought }.map { CategoryMemory.normalized($0.name) })
            groups = ShoppingPlanner.groups(purchases: purchases, excluding: existing)
            selected = groups.first?.category
            loaded = true
        }
    }

    // MARK: - Части экрана

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(groups) { group in
                    let decided = group.candidates.filter { isDecided($0) }.count
                    Button {
                        selected = group.category
                    } label: {
                        Text("\(group.category.rawValue) \(decided)/\(group.candidates.count)")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .tint(group.category == current?.category ? Color.accentColor : Color.gray)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func groupSections(_ group: PlanGroup) -> some View {
        let pending = group.candidates.filter { !isDecided($0) }
        let taken = group.candidates.filter { needed[$0.id] != nil }
        let skippedHere = group.candidates.filter { skipped.contains($0.id) }

        Section {
            ForEach(pending) { candidate in
                CandidateRow(candidate: candidate)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            needed[candidate.id] = candidate.typicalCount
                        } label: {
                            Label("Нужно", systemImage: "cart.badge.plus")
                        }
                        .tint(.green)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            skipped.insert(candidate.id)
                        } label: {
                            Label("Не нужно", systemImage: "xmark")
                        }
                        .tint(.gray)
                        Button {
                            ShoppingPlanner.hide(candidate.id)
                            skipped.insert(candidate.id)
                        } label: {
                            Label("Не предлагать", systemImage: "eye.slash")
                        }
                        .tint(.red)
                    }
            }
            if pending.isEmpty {
                Text("Категория разобрана.")
                    .foregroundStyle(.secondary)
                if let next = nextCategory(after: group.category) {
                    Button("Дальше: \(next.rawValue)") { selected = next }
                }
            }
        } header: {
            Text("\(group.category.rawValue): топ-\(group.candidates.count)")
        } footer: {
            Text("Смахните вправо — нужно, влево — не нужно. «Не предлагать» убирает товар из подсказок насовсем.")
        }

        if !taken.isEmpty {
            Section {
                ForEach(taken) { candidate in
                    HStack {
                        ChainBadge(chain: storeChain(candidate.store))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.name).lineLimit(2)
                            Text(candidate.storeText).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("×\(needed[candidate.id] ?? 1)")
                            .font(.headline)
                            .monospacedDigit()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        needed[candidate.id] = min((needed[candidate.id] ?? 1) + 1, 99)
                    }
                    .swipeActions {
                        Button("Убрать", role: .destructive) {
                            needed[candidate.id] = nil
                        }
                    }
                }
            } header: {
                Text("Берём")
            } footer: {
                Text("Нажатие на строку — плюс одна штука. Смахните влево, чтобы убрать.")
            }
        }

        if !skippedHere.isEmpty {
            Section {
                Button("Вернуть пропущенные (\(skippedHere.count))") {
                    for candidate in skippedHere { skipped.remove(candidate.id) }
                }
            }
        }
    }

    private var summaryBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("В список: \(neededCount) поз.")
                    .font(.subheadline.bold())
                if neededCost > 0 {
                    Text("примерно \(money(neededCost))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Готово") { commit() }
                .buttonStyle(.borderedProminent)
                .disabled(needed.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Действия

    /// Следующая категория, в которой ещё есть неразобранные товары.
    private func nextCategory(after category: FoodCategory) -> FoodCategory? {
        guard let index = groups.firstIndex(where: { $0.category == category }) else { return nil }
        let ordered = Array(groups[(index + 1)...]) + Array(groups[..<index])
        return ordered.first(where: { group in group.candidates.contains(where: { !isDecided($0) }) })?.category
    }

    private func commit() {
        for group in groups {
            for candidate in group.candidates {
                guard let count = needed[candidate.id] else { continue }
                let item = ShoppingItem(name: candidate.name, store: candidate.store)
                item.count = count
                item.categoryRaw = candidate.category.rawValue
                item.priceHint = candidate.price
                context.insert(item)
            }
        }
        try? context.save()
        onDone()
    }
}

private struct CandidateRow: View {
    let candidate: PlanCandidate

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ChainBadge(chain: storeChain(candidate.store))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(candidate.name).lineLimit(2)
                    if candidate.isDue {
                        Text("пора")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(candidate.frequencyText)
                    .font(.caption).foregroundStyle(.secondary)
                Text(candidate.storeText)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}
