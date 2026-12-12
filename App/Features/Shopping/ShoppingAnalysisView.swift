import SwiftUI
import SwiftData
import Charts

private struct AmountPoint: Identifiable {
    let id = UUID()
    let label: String
    let date: Date
    let amount: Double
}

/// Траты на еду: бюджет месяца, сравнение месяцев, магазины, категории, недели и динамика цен.
struct ShoppingAnalysisView: View {
    @Query(sort: \Purchase.date) private var purchases: [Purchase]
    @AppStorage(Prefs.monthlyBudget) private var budget = Prefs.defaultBudget

    private var calendar: Calendar { Calendar.current }

    private func monthStart(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    private var thisMonth: [Purchase] {
        let start = monthStart(Date())
        return purchases.filter { $0.date >= start }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ChainAnalyticsView()
                } label: {
                    Label("Biedronka и Lidl: подробный анализ", systemImage: "chart.bar.doc.horizontal")
                }
                NavigationLink {
                    QuantityAnalysisView()
                } label: {
                    Label("Количество: сколько чего куплено", systemImage: "scalemass")
                }
            }
            if purchases.isEmpty {
                Text("Пока нет покупок. Добавьте чек во вкладке «Покупки».").foregroundStyle(.secondary)
            } else {
                budgetSection
                monthsSection
                storesSection
                categoriesSection
                weeksSection
                pricesSection
            }
        }
    }

    // MARK: Бюджет

    private var budgetSection: some View {
        let spent = thisMonth.reduce(0) { $0 + $1.total }
        let day = calendar.component(.day, from: Date())
        let daysInMonth = calendar.range(of: .day, in: .month, for: Date())?.count ?? 30
        let forecast = day > 0 ? spent / Double(day) * Double(daysInMonth) : spent
        return Section("Этот месяц") {
            LabeledContent("Потрачено", value: money(spent))
            ProgressView(value: min(spent / max(budget, 1), 1))
                .tint(spent > budget ? .red : .green)
            LabeledContent("Лимит", value: money(budget))
            LabeledContent(spent > budget ? "Перерасход" : "Осталось", value: money(abs(budget - spent)))
            LabeledContent("Прогноз на месяц", value: money(forecast))
        }
    }

    // MARK: Месяцы

    private var monthsSection: some View {
        let points: [AmountPoint] = (0..<6).reversed().compactMap { offset in
            guard let start = calendar.date(byAdding: .month, value: -offset, to: monthStart(Date())),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
            let total = purchases.filter { $0.date >= start && $0.date < end }.reduce(0) { $0 + $1.total }
            return AmountPoint(label: start.formatted(.dateTime.month(.abbreviated)), date: start, amount: total)
        }
        return Section("По месяцам") {
            Chart(points) { point in
                BarMark(x: .value("Месяц", point.label), y: .value("zł", point.amount))
                    .foregroundStyle(.teal)
                RuleMark(y: .value("Лимит", budget))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
            }
            .frame(height: 160)
            if points.count >= 2, let previous = points.dropLast().last, previous.amount > 0, let current = points.last {
                let change = (current.amount - previous.amount) / previous.amount * 100
                LabeledContent("К прошлому месяцу", value: "\(change > 0 ? "+" : "")\(Int(change.rounded())) %")
            }
        }
    }

    // MARK: Магазины

    private var storesSection: some View {
        let groups = Dictionary(grouping: thisMonth) { $0.store.isEmpty ? "Без магазина" : $0.store }
        let points = groups.map { AmountPoint(label: $0.key, date: Date(), amount: $0.value.reduce(0) { $0 + $1.total }) }
            .sorted { $0.amount > $1.amount }
        return Section("Магазины, этот месяц") {
            if points.isEmpty {
                Text("В этом месяце покупок нет.").foregroundStyle(.secondary)
            } else {
                Chart(points) { point in
                    BarMark(x: .value("zł", point.amount), y: .value("Магазин", point.label))
                        .foregroundStyle(.indigo)
                }
                .frame(height: CGFloat(max(points.count, 2)) * 32)
                ForEach(points) { point in
                    LabeledContent(point.label, value: "\(money(point.amount)) · \(groups[point.label]?.count ?? 0) чек.")
                }
            }
        }
    }

    // MARK: Категории

    private var categoriesSection: some View {
        var totals: [String: Double] = [:]
        for purchase in thisMonth {
            if purchase.lines.isEmpty {
                totals["Без разбивки", default: 0] += purchase.total
            } else {
                for line in purchase.lines { totals[line.category.rawValue, default: 0] += line.total }
            }
        }
        let points = totals.map { AmountPoint(label: $0.key, date: Date(), amount: $0.value) }
            .sorted { $0.amount > $1.amount }
        let sum = max(points.reduce(0) { $0 + $1.amount }, 1)
        return Section("Категории, этот месяц") {
            if !points.isEmpty {
                Chart(points) { point in
                    SectorMark(angle: .value("zł", point.amount), innerRadius: .ratio(0.5))
                        .foregroundStyle(by: .value("Категория", point.label))
                }
                .frame(height: 200)
                ForEach(points) { point in
                    LabeledContent(point.label, value: "\(money(point.amount)) · \(Int(point.amount / sum * 100)) %")
                }
            }
        }
    }

    // MARK: Недели

    private var weeksSection: some View {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        let points: [AmountPoint] = (0..<12).reversed().compactMap { offset in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -offset, to: thisWeek),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            let total = purchases.filter { $0.date >= start && $0.date < end }.reduce(0) { $0 + $1.total }
            return AmountPoint(label: "", date: start, amount: total)
        }
        let nonEmpty = points.filter { $0.amount > 0 }
        return Section("По неделям") {
            Chart(points) { point in
                BarMark(x: .value("Неделя", point.date, unit: .weekOfYear), y: .value("zł", point.amount))
                    .foregroundStyle(.orange)
            }
            .frame(height: 140)
            if !nonEmpty.isEmpty {
                LabeledContent("В среднем за неделю",
                               value: money(nonEmpty.reduce(0) { $0 + $1.amount } / Double(nonEmpty.count)))
            }
        }
    }

    // MARK: Цены

    private var pricesSection: some View {
        let history = PriceHistory.build(purchases)
        return Section {
            if history.isEmpty {
                Text("Динамика цен появится, когда один и тот же товар встретится хотя бы в двух чеках.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(history) { item in
                NavigationLink {
                    PriceHistoryView(item: item)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                            Text("мин. \(money(item.minPrice)) · макс. \(money(item.maxPrice))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(money(item.lastPrice))
                            if item.changePercent != 0 {
                                Text("\(item.changePercent > 0 ? "+" : "")\(Int(item.changePercent.rounded())) %")
                                    .font(.caption)
                                    .foregroundStyle(item.changePercent > 0 ? .red : .green)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Динамика цен")
        } footer: {
            Text("Изменение — последняя цена к первой. Цена за единицу из строк чеков.")
        }
    }
}

struct PricePoint: Identifiable {
    let id = UUID()
    let date: Date
    let store: String
    let price: Double
}

struct PriceHistory: Identifiable {
    let name: String
    let points: [PricePoint]
    var id: String { name }

    var lastPrice: Double { points.last?.price ?? 0 }
    var minPrice: Double { points.map(\.price).min() ?? 0 }
    var maxPrice: Double { points.map(\.price).max() ?? 0 }
    var changePercent: Double {
        guard let first = points.first?.price, first > 0 else { return 0 }
        return (lastPrice - first) / first * 100
    }

    static func build(_ purchases: [Purchase]) -> [PriceHistory] {
        var byName: [String: (title: String, points: [PricePoint])] = [:]
        for purchase in purchases.sorted(by: { $0.date < $1.date }) {
            for line in purchase.lines where line.price > 0 {
                let key = line.name.lowercased().trimmingCharacters(in: .whitespaces)
                var entry = byName[key] ?? (line.name, [])
                entry.points.append(PricePoint(date: purchase.date, store: purchase.store, price: line.price))
                byName[key] = entry
            }
        }
        return byName.values
            .filter { $0.points.count >= 2 }
            .map { PriceHistory(name: $0.title, points: $0.points) }
            .sorted { abs($0.changePercent) > abs($1.changePercent) }
    }
}

struct PriceHistoryView: View {
    let item: PriceHistory

    var body: some View {
        List {
            Section {
                Chart(item.points) { point in
                    LineMark(x: .value("Дата", point.date), y: .value("zł", point.price),
                             series: .value("Магазин", point.store))
                        .foregroundStyle(by: .value("Магазин", point.store))
                    PointMark(x: .value("Дата", point.date), y: .value("zł", point.price))
                        .foregroundStyle(by: .value("Магазин", point.store))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 200)
            }
            Section("Покупки") {
                ForEach(item.points.reversed()) { point in
                    LabeledContent("\(point.date.formatted(date: .abbreviated, time: .omitted)) · \(point.store)",
                                   value: money(point.price))
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
