import SwiftUI
import SwiftData
import Charts

/// Сколько чего куплено: количество в базовых единицах (кг, л, шт.) по товарам и категориям.
/// Товары, привязанные к одному базовому продукту, считаются одной позицией.
struct QuantityAnalysisView: View {
    private enum Period: String, CaseIterable, Identifiable {
        case month = "30 дней"
        case quarter = "90 дней"
        case year = "Год"
        case all = "Всё"

        var id: String { rawValue }
        var days: Int? {
            switch self {
            case .month: return 30
            case .quarter: return 90
            case .year: return 365
            case .all: return nil
            }
        }
    }

    @Query(sort: \Purchase.date) private var purchases: [Purchase]
    @State private var period = Period.quarter
    @State private var unit = BaseUnit.kg

    private var stats: QuantityStats {
        let since = period.days.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()) }
        return QuantityStats(purchases: purchases, since: since, unit: unit)
    }

    var body: some View {
        content(stats)
            .navigationTitle("Количество")
            .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ stats: QuantityStats) -> some View {
        List {
            Section {
                Picker("Период", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Единица", selection: $unit) {
                    ForEach(BaseUnit.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Количество берётся из строк чеков: сохранённое в чеке, а для остальных — рассчитанное по названию товара.")
            }
            if stats.items.isEmpty {
                Text("За этот период нет товаров в «\(unit.title)».").foregroundStyle(.secondary)
            } else {
                Section("По категориям, \(unit.title)") {
                    Chart(stats.categories) { point in
                        BarMark(x: .value(unit.title, point.amount), y: .value("Категория", point.category))
                            .foregroundStyle(.teal)
                    }
                    .frame(height: CGFloat(max(stats.categories.count, 2)) * 32)
                    ForEach(stats.categories) { point in
                        LabeledContent(point.category, value: amountText(point.amount))
                    }
                }
                Section {
                    ForEach(stats.items) { item in
                        row(item, weeks: stats.weeks)
                    }
                } header: {
                    Text("Товары")
                } footer: {
                    Text("Значок связи — базовый продукт, объединяющий несколько названий с чеков. Привязать товар можно в строке чека.")
                }
            }
        }
    }

    private func row(_ item: QuantityStats.Item, weeks: Double) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.isBaseProduct { Image(systemName: "link").font(.caption).foregroundStyle(.green) }
                    Text(item.name)
                }
                Text(item.isBaseProduct ? "\(item.variants.count) назв. · \(item.receipts) чек." : "\(item.receipts) чек.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(amountText(item.amount)).monospacedDigit()
                Text("\(amountText(item.amount / weeks))/нед. · \(money(item.spent / item.amount))/\(unit.title)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func amountText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit.title
    }
}

// MARK: - Расчёты

struct QuantityStats {
    struct Item: Identifiable {
        let id: String
        let name: String
        let isBaseProduct: Bool
        var amount = 0.0
        var spent = 0.0
        var receipts = 0
        /// Разные названия с чеков, вошедшие в позицию.
        var variants = Set<String>()
    }

    struct CategoryTotal: Identifiable {
        let category: String
        let amount: Double
        var id: String { category }
    }

    let items: [Item]
    let categories: [CategoryTotal]
    /// Длина периода в неделях (не меньше одной) — для «в среднем за неделю».
    let weeks: Double

    init(purchases: [Purchase], since: Date?, unit: BaseUnit) {
        let unitMemory = BaseUnitMemory.all()
        let links = BaseProductMemory.all()
        var items: [String: Item] = [:]
        var categories: [String: Double] = [:]
        var firstDate: Date?

        for purchase in purchases where since.map({ purchase.date >= $0 }) ?? true {
            var seen = Set<String>()
            for line in purchase.lines {
                let key = CategoryMemory.normalized(line.name)
                guard !key.isEmpty else { continue }
                let base = line.resolvedBase(memory: unitMemory)
                guard base.unit == unit, base.amount > 0 else { continue }
                if firstDate.map({ purchase.date < $0 }) ?? true { firstDate = purchase.date }

                let baseTitle = links[key]
                let id = baseTitle.map { "base|" + $0.lowercased() } ?? "name|" + key
                var item = items[id] ?? Item(id: id, name: baseTitle ?? line.name, isBaseProduct: baseTitle != nil)
                item.amount += base.amount
                item.spent += line.total
                item.variants.insert(key)
                if seen.insert(id).inserted { item.receipts += 1 }
                items[id] = item
                categories[line.category.rawValue, default: 0] += base.amount
            }
        }

        self.items = items.values.sorted { $0.amount > $1.amount }
        self.categories = categories.map { CategoryTotal(category: $0.key, amount: $0.value) }
            .sorted { $0.amount > $1.amount }
        let start = [since, firstDate].compactMap { $0 }.max() ?? Date()
        weeks = max(Date().timeIntervalSince(start) / (7 * 86_400), 1)
    }
}
