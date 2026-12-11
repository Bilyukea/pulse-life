import SwiftUI
import SwiftData
import Charts

/// Аналитика покупок в Biedronka и Lidl: траты и экономия по сетям, категории, топ товаров,
/// изменения цен, когда и где покупаете, где дешевле одинаковые товары.
struct ChainAnalyticsView: View {
    @Query(sort: \Purchase.date) private var purchases: [Purchase]
    @State private var period = Period.sixMonths

    enum Period: String, CaseIterable, Identifiable {
        case threeMonths = "3 мес"
        case sixMonths = "6 мес"
        case year = "Год"
        case all = "Всё"
        var id: String { rawValue }

        var start: Date? {
            let cal = Calendar.current
            let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
            switch self {
            case .threeMonths: return cal.date(byAdding: .month, value: -2, to: monthStart)
            case .sixMonths: return cal.date(byAdding: .month, value: -5, to: monthStart)
            case .year: return cal.date(byAdding: .month, value: -11, to: monthStart)
            case .all: return nil
            }
        }
    }

    var body: some View {
        let stats = ChainStats(purchases: purchases, since: period.start)
        List {
            Section {
                Picker("Период", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if stats.receipts.isEmpty {
                Section {
                    Text("За этот период чеков Biedronka и Lidl нет. Подключите сервер чеков: Настройки → Чеки Biedronka и Lidl.")
                        .foregroundStyle(.secondary)
                }
            } else {
                summarySection(stats)
                monthsSection(stats)
                savingsSection(stats)
                categoriesSection(stats)
                topProductsSection(stats)
                frequentSection(stats)
                priceChangesSection(stats)
                cheaperSection(stats)
                whenSection(stats)
                branchesSection(stats)
            }
        }
        .navigationTitle("Biedronka и Lidl")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await ReceiptsService.shared.syncWithServerFetch() }
    }

    // MARK: Итоги

    private func summarySection(_ s: ChainStats) -> some View {
        Section {
            ForEach(s.chains, id: \.self) { chain in
                let r = s.receipts.filter { $0.chain == chain }
                let spent = r.reduce(0) { $0 + $1.total }
                let saved = r.reduce(0) { $0 + $1.discount }
                let lines = r.reduce(0) { $0 + $1.lines.count }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ChainBadge(chain: chain)
                        Text(ReceiptsService.chainTitle(chain)).font(.headline)
                        Spacer()
                        Text(money(spent)).font(.headline)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        GridRow {
                            stat("Чеков", "\(r.count)")
                            stat("Средний чек", money(r.isEmpty ? 0 : spent / Double(r.count)))
                        }
                        GridRow {
                            stat("Сэкономлено", money(saved))
                            stat("Доля скидок", spent + saved > 0 ? "\(Int((saved / (spent + saved) * 100).rounded())) %" : "—")
                        }
                        GridRow {
                            stat("Позиций в чеке", r.isEmpty ? "—" : String(format: "%.0f", Double(lines) / Double(r.count)))
                            stat("Доля трат", s.totalSpent > 0 ? "\(Int((spent / s.totalSpent * 100).rounded())) %" : "—")
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            LabeledContent("Всего за период", value: money(s.totalSpent))
            LabeledContent("В среднем в месяц", value: money(s.monthlyAverage))
            if s.totalSaved > 0 {
                LabeledContent("Скидки и акции сэкономили", value: money(s.totalSaved))
            }
        } header: {
            Text("Итоги")
        } footer: {
            Text("Скидки — то, что магазин вычел из цен на кассе: акции, Lidl Plus, Moja Biedronka.")
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.monospacedDigit())
        }
    }

    // MARK: Месяцы

    private func monthsSection(_ s: ChainStats) -> some View {
        Section("Траты по месяцам") {
            Chart(s.monthly) { point in
                BarMark(x: .value("Месяц", point.month, unit: .month), y: .value("zł", point.spent))
                    .foregroundStyle(by: .value("Сеть", ReceiptsService.chainTitle(point.chain)))
            }
            .chartForegroundStyleScale(ChainStats.colorScale)
            .frame(height: 180)
        }
    }

    private func savingsSection(_ s: ChainStats) -> some View {
        Section {
            Chart(s.monthly) { point in
                BarMark(x: .value("Месяц", point.month, unit: .month), y: .value("zł", point.saved))
                    .foregroundStyle(by: .value("Сеть", ReceiptsService.chainTitle(point.chain)))
            }
            .chartForegroundStyleScale(ChainStats.colorScale)
            .frame(height: 140)
        } header: {
            Text("Экономия по месяцам")
        }
    }

    // MARK: Категории

    private func categoriesSection(_ s: ChainStats) -> some View {
        let points = s.categories
        let height = CGFloat(Set(points.map(\.category)).count) * 34 + 30
        return Section {
            Chart(points) { point in
                BarMark(x: .value("zł", point.amount), y: .value("Категория", point.category))
                    .foregroundStyle(by: .value("Сеть", ReceiptsService.chainTitle(point.chain)))
            }
            .chartForegroundStyleScale(ChainStats.colorScale)
            .frame(height: height)
            ForEach(s.categoryTotals) { item in
                LabeledContent(item.category,
                               value: "\(money(item.amount)) · \(Int((item.amount / max(s.linesSpent, 1) * 100).rounded())) %")
            }
        } header: {
            Text("Категории")
        } footer: {
            Text("Категории угадываются по названию из чека. Если товар попал не туда — откройте чек и поправьте: приложение запомнит.")
        }
    }

    // MARK: Товары

    private func topProductsSection(_ s: ChainStats) -> some View {
        Section("Больше всего денег уходит на") {
            ForEach(s.products.prefix(15)) { product in
                productRow(product, trailing: money(product.spent),
                           detail: "\(product.receipts) раз · ср. цена \(money(product.averagePrice))")
            }
        }
    }

    private func frequentSection(_ s: ChainStats) -> some View {
        let frequent = s.products.sorted { ($0.receipts, $0.spent) > ($1.receipts, $1.spent) }.prefix(10)
        return Section("Покупаете чаще всего") {
            ForEach(Array(frequent)) { product in
                productRow(product, trailing: "\(product.receipts)×",
                           detail: "всего \(money(product.spent)) · раз в \(product.intervalText)")
            }
        }
    }

    private func productRow(_ product: ChainStats.Product, trailing: String, detail: String) -> some View {
        NavigationLink {
            PriceHistoryView(item: PriceHistory(name: product.name, points: product.points))
        } label: {
            HStack {
                ChainBadge(chain: product.chain)
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.name).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(trailing).monospacedDigit()
            }
        }
    }

    // MARK: Цены

    private func priceChangesSection(_ s: ChainStats) -> some View {
        let changing = s.products.filter { $0.points.count >= 3 && $0.priceChange != 0 }
        let up = changing.filter { $0.priceChange > 0 }.sorted { $0.priceChange > $1.priceChange }.prefix(8)
        let down = changing.filter { $0.priceChange < 0 }.sorted { $0.priceChange < $1.priceChange }.prefix(5)
        return Section {
            if up.isEmpty && down.isEmpty {
                Text("Цены на регулярные покупки за период не менялись (или товар встречался меньше трёх раз).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(up) + Array(down)) { product in
                NavigationLink {
                    PriceHistoryView(item: PriceHistory(name: product.name, points: product.points))
                } label: {
                    HStack {
                        ChainBadge(chain: product.chain)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(product.name).lineLimit(1)
                            Text("\(money(product.firstPrice)) → \(money(product.lastPrice))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(product.priceChange > 0 ? "+" : "")\(Int(product.priceChange.rounded())) %")
                            .foregroundStyle(product.priceChange > 0 ? .red : .green)
                            .monospacedDigit()
                    }
                }
            }
            if let inflation = s.inflation {
                LabeledContent("Ваша «корзинная» инфляция",
                               value: "\(inflation > 0 ? "+" : "")\(String(format: "%.1f", inflation)) %")
            }
        } header: {
            Text("Подорожало и подешевело")
        } footer: {
            Text("Цена за единицу до скидок: первая покупка за период против последней. «Корзинная» инфляция — среднее изменение цен по товарам, купленным не меньше трёх раз, взвешенное по тратам.")
        }
    }

    private func cheaperSection(_ s: ChainStats) -> some View {
        Group {
            if !s.sameProducts.isEmpty {
                Section {
                    ForEach(s.sameProducts) { pair in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pair.name).lineLimit(1)
                            HStack {
                                Text("Biedronka \(money(pair.biedronka))")
                                    .foregroundStyle(pair.biedronka <= pair.lidl ? .green : .secondary)
                                Spacer()
                                Text("Lidl \(money(pair.lidl))")
                                    .foregroundStyle(pair.lidl <= pair.biedronka ? .green : .secondary)
                            }
                            .font(.caption.monospacedDigit())
                        }
                    }
                } header: {
                    Text("Один и тот же товар — где дешевле")
                } footer: {
                    Text("Сравнение по штрихкоду (EAN) товаров, которые вы покупали в обеих сетях; средняя цена за единицу до скидок.")
                }
            }
        }
    }

    // MARK: Когда и где

    private func whenSection(_ s: ChainStats) -> some View {
        Section {
            Chart(s.weekdays) { point in
                BarMark(x: .value("День", point.label), y: .value("Чеков", point.count))
                    .foregroundStyle(by: .value("Сеть", ReceiptsService.chainTitle(point.chain)))
            }
            .chartForegroundStyleScale(ChainStats.colorScale)
            .frame(height: 140)
            if let interval = s.averageDaysBetweenVisits {
                LabeledContent("В магазин в среднем", value: "раз в \(String(format: "%.1f", interval)) дн.")
            }
            if let hour = s.favoriteHour {
                LabeledContent("Чаще всего", value: "с \(hour):00 до \(hour + 1):00")
            }
        } header: {
            Text("Когда покупаете")
        }
    }

    private func branchesSection(_ s: ChainStats) -> some View {
        Section("Магазины") {
            ForEach(s.branches) { branch in
                HStack {
                    ChainBadge(chain: branch.chain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(branch.name.isEmpty ? ReceiptsService.chainTitle(branch.chain) : branch.name).lineLimit(1)
                        Text("\(branch.count) чек. · средний \(money(branch.spent / Double(max(branch.count, 1))))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(money(branch.spent)).monospacedDigit()
                }
            }
        }
    }
}

// MARK: - Расчёты

struct ChainStats {
    struct Receipt {
        let chain: String
        let date: Date
        let total: Double
        let discount: Double
        let branch: String
        let lines: [PurchaseLine]
    }

    struct MonthPoint: Identifiable {
        let id = UUID()
        let month: Date
        let chain: String
        let spent: Double
        let saved: Double
    }

    struct CategoryPoint: Identifiable {
        let id = UUID()
        let category: String
        let chain: String
        let amount: Double
    }

    struct Product: Identifiable {
        let id: String
        let chain: String
        let name: String
        var spent: Double = 0
        var receipts = 0
        var quantity: Double = 0
        var points: [PricePoint] = []
        var dates: [Date] = []

        var averagePrice: Double { quantity > 0 ? (spent / quantity) : 0 }
        var firstPrice: Double { points.first?.price ?? 0 }
        var lastPrice: Double { points.last?.price ?? 0 }
        var priceChange: Double { firstPrice > 0 ? (lastPrice - firstPrice) / firstPrice * 100 : 0 }
        var intervalText: String {
            guard let first = dates.first, let last = dates.last, dates.count > 1 else { return "—" }
            let days = last.timeIntervalSince(first) / 86_400 / Double(dates.count - 1)
            return days < 1.5 ? "день" : "\(Int(days.rounded())) дн."
        }
    }

    struct SamePair: Identifiable {
        let id: String
        let name: String
        let biedronka: Double
        let lidl: Double
    }

    struct WeekdayPoint: Identifiable {
        let id = UUID()
        let order: Int
        let label: String
        let chain: String
        let count: Int
    }

    struct CategoryTotal: Identifiable {
        let category: String
        let amount: Double
        var id: String { category }
    }

    struct Branch: Identifiable {
        let chain: String
        let name: String
        let spent: Double
        let count: Int
        var id: String { chain + "|" + name }
    }

    static var colorScale: KeyValuePairs<String, Color> { ["Biedronka": .red, "Lidl": .blue] }

    let receipts: [Receipt]
    let chains: [String]
    let totalSpent: Double
    let totalSaved: Double
    let linesSpent: Double
    let monthlyAverage: Double
    let monthly: [MonthPoint]
    let categories: [CategoryPoint]
    let categoryTotals: [CategoryTotal]
    let products: [Product]
    let sameProducts: [SamePair]
    let inflation: Double?
    let weekdays: [WeekdayPoint]
    let averageDaysBetweenVisits: Double?
    let favoriteHour: Int?
    let branches: [Branch]

    static func chainKey(_ purchase: Purchase) -> String? {
        if !purchase.chain.isEmpty { return purchase.chain }
        let store = purchase.store.lowercased()
        if store.contains("biedronka") { return "biedronka" }
        if store.contains("lidl") { return "lidl" }
        return nil
    }

    init(purchases: [Purchase], since: Date?) {
        let cal = Calendar.current
        let receipts: [Receipt] = purchases.compactMap { (p: Purchase) -> Receipt? in
            guard let chain = Self.chainKey(p), since.map({ p.date >= $0 }) ?? true else { return nil }
            return Receipt(chain: chain, date: p.date, total: p.total, discount: p.discount, branch: p.branch, lines: p.lines)
        }.sorted { $0.date < $1.date }
        self.receipts = receipts
        chains = ["biedronka", "lidl"].filter { c in receipts.contains { $0.chain == c } }
        totalSpent = receipts.reduce(0) { $0 + $1.total }
        totalSaved = receipts.reduce(0) { $0 + $1.discount }
        var linesSum = 0.0
        for receipt in receipts {
            for line in receipt.lines { linesSum += line.total }
        }
        linesSpent = linesSum

        // Месяцы
        func monthStart(_ d: Date) -> Date { cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d }
        var byMonth: [Date: [String: (Double, Double)]] = [:]
        for r in receipts {
            let m = monthStart(r.date)
            var v = byMonth[m, default: [:]][r.chain, default: (0, 0)]
            v.0 += r.total
            v.1 += r.discount
            byMonth[m, default: [:]][r.chain] = v
        }
        monthly = byMonth.keys.sorted().flatMap { m in
            (byMonth[m] ?? [:]).map { MonthPoint(month: m, chain: $0.key, spent: $0.value.0, saved: $0.value.1) }
        }
        monthlyAverage = byMonth.isEmpty ? 0 : totalSpent / Double(byMonth.count)

        // Категории
        var cat: [String: [String: Double]] = [:]
        for r in receipts {
            for line in r.lines { cat[line.category.rawValue, default: [:]][r.chain, default: 0] += line.total }
        }
        let totals = cat.mapValues { $0.values.reduce(0, +) }.sorted { $0.value > $1.value }
        categoryTotals = totals.map { CategoryTotal(category: $0.key, amount: $0.value) }
        categories = totals.flatMap { entry in
            (cat[entry.key] ?? [:]).map { CategoryPoint(category: entry.key, chain: $0.key, amount: $0.value) }
        }

        // Товары
        var products: [String: Product] = [:]
        var byEAN: [String: [String: (sum: Double, n: Int, name: String)]] = [:]
        for r in receipts {
            var seenInReceipt = Set<String>()
            for line in r.lines {
                let key = r.chain + "|" + CategoryMemory.normalized(line.name)
                var p = products[key] ?? Product(id: key, chain: r.chain, name: line.name)
                p.spent += line.total
                p.quantity += line.quantity
                if line.price > 0 {
                    p.points.append(PricePoint(date: r.date, store: ReceiptsService.chainTitle(r.chain), price: line.price))
                }
                if seenInReceipt.insert(key).inserted {
                    p.receipts += 1
                    p.dates.append(r.date)
                }
                products[key] = p
                if let ean = line.ean, ean.count >= 8, line.price > 0 {
                    var e = byEAN[ean, default: [:]][r.chain] ?? (0, 0, line.name)
                    e.sum += line.price
                    e.n += 1
                    byEAN[ean, default: [:]][r.chain] = e
                }
            }
        }
        self.products = products.values.sorted { $0.spent > $1.spent }
        sameProducts = byEAN.compactMap { (ean: String, chains: [String: (sum: Double, n: Int, name: String)]) -> SamePair? in
            guard let b = chains["biedronka"], let l = chains["lidl"] else { return nil }
            return SamePair(id: ean, name: b.name, biedronka: b.sum / Double(b.n), lidl: l.sum / Double(l.n))
        }
        .sorted { abs($0.biedronka - $0.lidl) > abs($1.biedronka - $1.lidl) }

        // «Корзинная» инфляция: средневзвешенное по тратам изменение цены регулярных товаров.
        let regular = self.products.filter { $0.points.count >= 3 && $0.firstPrice > 0 }
        let weight = regular.reduce(0) { $0 + $1.spent }
        inflation = weight > 0 ? regular.reduce(0) { $0 + $1.priceChange * $1.spent } / weight : nil

        // Дни недели (с понедельника)
        let symbols = cal.shortWeekdaySymbols
        var wd: [String: [Int: Int]] = [:]
        var hours: [Int: Int] = [:]
        for r in receipts {
            let weekday = cal.component(.weekday, from: r.date)   // 1 = воскресенье
            let order = (weekday + 5) % 7                          // 0 = понедельник
            wd[r.chain, default: [:]][order, default: 0] += 1
            hours[cal.component(.hour, from: r.date), default: 0] += 1
        }
        weekdays = (0..<7).flatMap { (order: Int) -> [WeekdayPoint] in
            let weekday = (order + 1) % 7 + 1
            let label = symbols[weekday - 1]
            return ["biedronka", "lidl"].compactMap { chain -> WeekdayPoint? in
                guard let count = wd[chain]?[order] else { return nil }
                return WeekdayPoint(order: order, label: label, chain: chain, count: count)
            }
        }
        let visitDays = Set(receipts.map { cal.startOfDay(for: $0.date) }).sorted()
        if let first = visitDays.first, let last = visitDays.last, visitDays.count > 1 {
            averageDaysBetweenVisits = last.timeIntervalSince(first) / 86_400 / Double(visitDays.count - 1)
        } else {
            averageDaysBetweenVisits = nil
        }
        favoriteHour = hours.max { $0.value < $1.value }?.key

        // Магазины
        var br: [String: (chain: String, name: String, spent: Double, count: Int)] = [:]
        for r in receipts {
            let key = r.chain + "|" + r.branch
            var v = br[key] ?? (r.chain, r.branch, 0, 0)
            v.spent += r.total
            v.count += 1
            br[key] = v
        }
        branches = br.values.map { Branch(chain: $0.chain, name: $0.name, spent: $0.spent, count: $0.count) }
            .sorted { $0.spent > $1.spent }
    }
}
