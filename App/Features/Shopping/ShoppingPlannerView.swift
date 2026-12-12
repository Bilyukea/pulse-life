import SwiftUI
import SwiftData

/// Кандидат в список покупок, собранный из чеков за полгода: базовый продукт
/// (все привязанные к нему товары вместе) или отдельный товар без привязки.
struct PlanCandidate: Identifiable {
    let id: String              // «base|название» для базового продукта, иначе нормализованное название товара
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
    /// Это базовый продукт, объединяющий несколько названий с чеков.
    let isBaseProduct: Bool
    /// Сколько разных названий с чеков вошло в позицию.
    let variants: Int
    /// Средненедельное потребление в базовой единице за период чеков — рекомендованное количество.
    let weeklyAmount: Double?
    let weeklyUnit: BaseUnit?
    /// Сколько в среднем уходит на этот продукт в неделю, zł.
    let weeklyCost: Double?

    /// Рекомендованное количество считается в кг или литрах (а не в штуках).
    var isMeasured: Bool { weeklyUnit == .kg || weeklyUnit == .l }

    /// «0,6 кг» — средненедельное потребление.
    var weeklyText: String? {
        guard let weeklyAmount, let weeklyUnit, weeklyAmount > 0 else { return nil }
        let digits = weeklyUnit == .pcs ? 1 : 2
        return weeklyAmount.formatted(.number.precision(.fractionLength(0...digits))) + " " + weeklyUnit.title
    }

    /// Сколько штук предложить в список: для штучных — недельное потребление, иначе как обычно берёте.
    var recommendedCount: Int {
        if let weeklyAmount, weeklyUnit == .pcs { return min(max(Int(weeklyAmount.rounded()), 1), 99) }
        return isMeasured ? 1 : typicalCount
    }

    /// Ориентировочная стоимость одной позиции списка.
    var positionPrice: Double {
        if isMeasured, let weeklyCost { return weeklyCost }
        return price
    }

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

/// Одна покупка позиции: строка чека с количеством в базовой единице.
struct PlanTransaction: Identifiable {
    let id = UUID()
    let date: Date
    let store: String
    let name: String
    let unit: BaseUnit
    /// Количество в базовой единице.
    let amount: Double
    /// Оплачено за строку после скидок.
    let paid: Double

    /// Цена за базовую единицу: zł за кг, литр или штуку.
    var unitPrice: Double? { amount > 0 ? paid / amount : nil }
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
        var isBase = false
        var variants: Set<String> = []
        /// Куплено в базовых единицах и число строк по каждой единице.
        var amounts: [BaseUnit: Double] = [:]
        var unitLines: [BaseUnit: Int] = [:]
    }

    static func groups(purchases: [Purchase], excluding existing: Set<String>, now: Date = Date()) -> [PlanGroup] {
        let calendar = Calendar.current
        let since = calendar.date(byAdding: .month, value: -months, to: now) ?? now
        let skip = existing.union(hidden)
        let links = BaseProductMemory.all()
        let unitMemory = BaseUnitMemory.all()
        var stats: [String: Stats] = [:]
        var firstDate = now

        for purchase in purchases where purchase.date >= since {
            if purchase.date < firstDate { firstDate = purchase.date }
            let day = calendar.startOfDay(for: purchase.date)
            var seen = Set<String>()
            for line in purchase.lines {
                let name = line.name.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                let lineKey = CategoryMemory.normalized(name)
                if serviceWords.contains(where: { lineKey.contains($0) }) { continue }
                // Товары, привязанные к базовому продукту, считаются одной позицией.
                let baseTitle = links[lineKey]
                let key = baseTitle.map { "base|" + $0.lowercased() } ?? lineKey
                if skip.contains(key) || skip.contains(lineKey) { continue }
                if let baseTitle, skip.contains(CategoryMemory.normalized(baseTitle)) { continue }

                var item = stats[key] ?? Stats()
                if purchase.date >= item.latest {
                    item.latest = purchase.date
                    item.name = baseTitle ?? name
                    item.category = category(of: line)
                }
                item.isBase = baseTitle != nil
                item.variants.insert(lineKey)
                let base = line.resolvedBase(memory: unitMemory)
                if base.amount > 0 {
                    item.amounts[base.unit, default: 0] += base.amount
                    item.unitLines[base.unit, default: 0] += 1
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

        // Период, за который есть чеки, в неделях — на него делится купленное.
        let weeks = max(now.timeIntervalSince(firstDate) / (7 * 86_400), 1)
        var byCategory: [FoodCategory: [PlanCandidate]] = [:]
        for (key, item) in stats {
            let candidate = makeCandidate(key: key, item: item, weeks: weeks)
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

    /// Ключ позиции для строки чека: базовый продукт, если товар привязан, иначе сам товар.
    static func candidateID(for name: String, links: [String: String]) -> String {
        let lineKey = CategoryMemory.normalized(name.trimmingCharacters(in: .whitespaces))
        return links[lineKey].map { "base|" + $0.lowercased() } ?? lineKey
    }

    /// Покупки позиции за последние месяцы, новые сверху.
    static func transactions(for candidateID: String, purchases: [Purchase], months: Int = 3,
                             now: Date = Date()) -> [PlanTransaction] {
        let since = Calendar.current.date(byAdding: .month, value: -months, to: now) ?? now
        let links = BaseProductMemory.all()
        let unitMemory = BaseUnitMemory.all()
        var result: [PlanTransaction] = []
        for purchase in purchases where purchase.date >= since {
            for line in purchase.lines where Self.candidateID(for: line.name, links: links) == candidateID {
                let base = line.resolvedBase(memory: unitMemory)
                result.append(PlanTransaction(date: purchase.date, store: purchase.store, name: line.name,
                                              unit: base.unit, amount: base.amount, paid: line.total))
            }
        }
        return result.sorted { $0.date > $1.date }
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

    private static func makeCandidate(key: String, item: Stats, weeks: Double) -> PlanCandidate {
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

        // Единица, в которой продукт покупали чаще всего; потребление считается в ней.
        var unit: BaseUnit?
        var unitCount = 0
        for candidate in BaseUnit.allCases {
            let count = item.unitLines[candidate] ?? 0
            if count > unitCount {
                unit = candidate
                unitCount = count
            }
        }
        let weekly = unit.flatMap { item.amounts[$0] }.map { $0 / weeks }

        return PlanCandidate(id: key, name: item.name, category: item.category, receipts: days.count,
                             spent: item.spent, lastDate: item.latest, intervalDays: interval,
                             store: bestStore, price: best.lastPrice, otherStore: otherStore,
                             otherPrice: otherPrice, typicalCount: typical,
                             isBaseProduct: item.isBase, variants: item.variants.count,
                             weeklyAmount: weekly, weeklyUnit: unit, weeklyCost: item.spent / weeks)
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
    /// Позиция, для которой открыта история покупок.
    @State private var historyCandidate: PlanCandidate?

    private var current: PlanGroup? {
        groups.first(where: { $0.category == selected }) ?? groups.first
    }

    private var neededCount: Int { needed.count }

    private var neededCost: Double {
        var sum = 0.0
        for group in groups {
            for candidate in group.candidates {
                if let count = needed[candidate.id] { sum += candidate.positionPrice * Double(count) }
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
        .sheet(item: $historyCandidate) { candidate in
            NavigationStack {
                PlanHistoryView(candidate: candidate,
                                transactions: ShoppingPlanner.transactions(for: candidate.id, purchases: purchases))
            }
            .presentationDetents([.medium, .large])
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
                    .contentShape(Rectangle())
                    .onTapGesture { historyCandidate = candidate }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            needed[candidate.id] = candidate.recommendedCount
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
            Text("Нажатие на позицию — её покупки за три месяца с ценами. Смахните вправо — нужно, влево — не нужно. «Не предлагать» убирает позицию из подсказок насовсем. «В неделю» — среднее потребление за период чеков, оно же предлагается как количество. Товары, привязанные к базовому продукту, считаются вместе.")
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
                        Text(amountLabel(candidate))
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
                Text("Нажатие на строку — плюс одна штука (для весовых — ещё одна недельная порция). Смахните влево, чтобы убрать.")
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

    /// Количество в разделе «Берём»: недельная порция в кг или литрах либо число штук.
    private func amountLabel(_ candidate: PlanCandidate) -> String {
        let count = needed[candidate.id] ?? 1
        if candidate.isMeasured, let weekly = candidate.weeklyText {
            return count > 1 ? "≈\(weekly) ×\(count)" : "≈\(weekly)"
        }
        return "×\(count)"
    }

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
                item.priceHint = candidate.positionPrice
                if candidate.isMeasured, let weekly = candidate.weeklyText { item.quantity = "≈\(weekly)" }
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
                    if candidate.isBaseProduct {
                        Image(systemName: "link").font(.caption).foregroundStyle(.green)
                    }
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
                if let weekly = candidate.weeklyText {
                    Text("В неделю: ≈\(weekly)" + (candidate.isBaseProduct ? " · \(candidate.variants) назв." : ""))
                        .font(.caption.bold()).foregroundStyle(.teal)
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

/// Покупки позиции за три месяца: узкие строки с количеством, суммой и ценой за кг, литр или штуку.
private struct PlanHistoryView: View {
    let candidate: PlanCandidate
    let transactions: [PlanTransaction]

    @Environment(\.dismiss) private var dismiss

    /// Единица, в которой позицию покупали чаще всего, — по ней считается средняя цена.
    private var mainUnit: BaseUnit? {
        var counts: [BaseUnit: Int] = [:]
        for item in transactions { counts[item.unit, default: 0] += 1 }
        return BaseUnit.allCases.max { (counts[$0] ?? 0) < (counts[$1] ?? 0) }
    }

    var body: some View {
        List {
            if transactions.isEmpty {
                Text("За последние три месяца покупок нет.").foregroundStyle(.secondary)
            } else {
                if let unit = mainUnit {
                    summary(unit)
                }
                Section {
                    ForEach(transactions) { item in
                        row(item)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                } header: {
                    Text("Покупки за 3 месяца")
                }
            }
        }
        .environment(\.defaultMinListRowHeight, 0)
        .navigationTitle(candidate.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
        }
    }

    @ViewBuilder
    private func summary(_ unit: BaseUnit) -> some View {
        let same = transactions.filter { $0.unit == unit && $0.amount > 0 }
        let amount = same.reduce(0) { $0 + $1.amount }
        let paid = same.reduce(0) { $0 + $1.paid }
        let prices = same.compactMap(\.unitPrice)
        if amount > 0 {
            Section {
                LabeledContent("Куплено", value: "\(amountText(amount, unit)) за \(money(paid))")
                LabeledContent("Средняя цена", value: "\(money(paid / amount))/\(unit.title)")
                if let low = prices.min(), let high = prices.max(), high > low {
                    LabeledContent("Диапазон", value: "\(money(low)) – \(money(high))/\(unit.title)")
                }
            }
        }
    }

    private func row(_ item: PlanTransaction) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.caption).lineLimit(1)
                Text("\(item.date.formatted(.dateTime.day().month(.abbreviated))) · \(item.store.isEmpty ? "магазин не указан" : item.store)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(amountText(item.amount, item.unit)) · \(money(item.paid))")
                    .font(.caption).monospacedDigit()
                if let price = item.unitPrice {
                    Text("\(money(price))/\(item.unit.title)")
                        .font(.caption2.bold()).monospacedDigit().foregroundStyle(.teal)
                }
            }
        }
    }

    private func amountText(_ value: Double, _ unit: BaseUnit) -> String {
        value.formatted(.number.precision(.fractionLength(0...3))) + " " + unit.title
    }
}
