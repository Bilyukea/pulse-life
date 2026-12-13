import SwiftUI
import SwiftData

/// Выбор базового продукта для строки чека. В первую очередь предлагается внутренний справочник —
/// те же продукты, что в дневнике питания: своя база и встроенный справочник КБЖУ.
struct BaseProductPicker: View {
    /// Название товара с чека.
    let lineName: String
    /// Текущая привязка, если есть.
    let current: String?
    /// Базовые продукты, к которым уже привязаны другие товары.
    let known: [String]
    /// nil — убрать привязку.
    let onPick: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Product.name) private var products: [Product]
    @State private var query = ""

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    /// Своя база без блюд.
    private var ownNames: [String] {
        products.filter { $0.sourceRaw != ProductSource.dish.rawValue }.map(\.name)
    }

    /// Подсказки по названию с чека: «Jabłka Gala» → «Яблоко».
    private var suggestions: [String] {
        Self.unique(ReceiptNameHints.foods(for: lineName).map(\.name))
    }

    /// Поиск по справочнику: своя база, затем встроенный справочник КБЖУ.
    private var catalogResults: [String] {
        let own = ownNames.filter { $0.localizedCaseInsensitiveContains(trimmed) }
        return Self.unique(own + ReferenceFoods.search(trimmed).map(\.name))
    }

    private var knownResults: [String] {
        trimmed.isEmpty ? known : known.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    /// Можно ли создать базовый продукт с введённым названием (такого ещё нет в списках).
    private var canCreate: Bool {
        guard !trimmed.isEmpty else { return false }
        return !(catalogResults + known).contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        List {
            if let current {
                Section {
                    Button("Убрать привязку «\(current)»", role: .destructive) { pick(nil) }
                }
            }
            if trimmed.isEmpty {
                section("Подходит по названию", suggestions)
                section("Уже используются", knownResults)
                section("Своя база продуктов", ownNames)
            } else {
                section("Справочник", catalogResults)
                section("Уже используются", knownResults)
                if canCreate {
                    Section {
                        Button {
                            pick(trimmed)
                        } label: {
                            Label("Создать «\(trimmed)»", systemImage: "plus")
                        }
                    } footer: {
                        Text("Если в справочнике нет подходящего продукта, можно завести своё название.")
                    }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск в справочнике")
        .navigationTitle(lineName.isEmpty ? "Базовый продукт" : lineName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            Section(title) {
                ForEach(names, id: \.self) { name in
                    Button {
                        pick(name)
                    } label: {
                        HStack {
                            Text(name).foregroundStyle(Color.primary)
                            Spacer()
                            if name == current { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
        }
    }

    private func pick(_ title: String?) {
        onPick(title)
        dismiss()
    }

    /// Убирает повторы без учёта регистра, порядок сохраняется.
    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0.lowercased()).inserted }
    }
}

/// Товар, для которого открыт выбор базового продукта.
struct LinkTarget: Identifiable {
    let name: String
    var id: String { name }
}

/// Кнопка-метка «Базовый продукт» в строке списка: показывает текущую привязку и открывает выбор.
struct BaseProductChip: View {
    /// Текущий базовый продукт; nil — товар не привязан.
    let title: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "link")
                Text(title ?? "Базовый продукт").lineLimit(1)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((title == nil ? Color.secondary : Color.green).opacity(0.15), in: Capsule())
        }
        .buttonStyle(.borderless)
    }
}

/// Маленькая цветная пометка в строке списка: «пора», «конкретный товар», «продукт».
struct TagLabel: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Лист выбора базового продукта для товара; выбор сразу сохраняется и действует на все чеки.
struct BaseProductLinkSheet: View {
    let target: LinkTarget
    /// Вызывается с обновлённой картой привязок.
    let onChange: ([String: String]) -> Void

    var body: some View {
        let links = BaseProductMemory.all()
        NavigationStack {
            BaseProductPicker(lineName: target.name,
                              current: BaseProductMemory.title(for: target.name, in: links),
                              known: BaseProductMemory.titles(in: links)) { title in
                onChange(BaseProductMemory.setLink(title, for: target.name))
            }
        }
    }
}

/// Подсказки справочника по кассовому названию: польские корни → запрос к справочнику КБЖУ.
enum ReceiptNameHints {
    private static let fold: [Character: Character] = [
        "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
    ]

    /// Корень (без польских диакритик) → запрос к справочнику. Длинные корни проверяются первыми.
    private static let stems: [(String, String)] = [
        // Фрукты и ягоды
        ("jabl", "яблоко"), ("grusz", "груша"), ("banan", "банан"), ("pomarancz", "апельсин"),
        ("mandaryn", "мандарин"), ("cytryn", "лимон"), ("limonk", "лайм"), ("grejpfrut", "грейпфрут"),
        ("kiwi", "киви"), ("ananas", "ананас"), ("mango", "манго"), ("brzoskwin", "персик"),
        ("nektaryn", "нектарин"), ("morel", "абрикос"), ("sliwk", "слива"), ("wisni", "вишня"),
        ("czeresn", "черешня"), ("winogr", "виноград"), ("granat", "гранат"), ("arbuz", "арбуз"),
        ("melon", "дыня"), ("awokado", "авокадо"), ("truskaw", "клубника"), ("malin", "малина"),
        ("borowk", "черника"), ("jagod", "черника"), ("zurawin", "клюква"),
        // Овощи, зелень, грибы
        ("ziemniak", "картофель"), ("batat", "батат"), ("marchew", "морковь"), ("burak", "свекла"),
        ("cebul", "лук репчатый"), ("czosnek", "чеснок"), ("kalafior", "капуста цветная"),
        ("kapust", "капуста"), ("brokul", "брокколи"), ("pomidor", "помидор"), ("ogor", "огурец"),
        ("papryk", "перец болгарский"), ("baklazan", "баклажан"), ("cukini", "кабачок"),
        ("dynia", "тыква"), ("rzodkiew", "редис"), ("seler", "сельдерей"), ("szparag", "спаржа"),
        ("kukurydz", "кукуруза"), ("pieczark", "шампиньоны"), ("salat", "салат"), ("rukol", "руккола"),
        ("szpinak", "шпинат"), ("pietruszk", "петрушка"), ("koper", "укроп"), ("bazyli", "базилик"),
        // Мясо и рыба
        ("kurcz", "курица"), ("indyk", "индейка"), ("karkow", "свинина шея"), ("schab", "свинина корейка"),
        ("wieprz", "свинина"), ("wolow", "говядина"), ("mielon", "фарш"), ("szynk", "ветчина"),
        ("kielbas", "колбаса"), ("parowk", "сосиски"), ("kabanos", "кабаносы"), ("salami", "салями"),
        ("boczek", "бекон"), ("pasztet", "паштет"), ("losos", "лосось"), ("pstrag", "форель"),
        ("dorsz", "треска"), ("mintaj", "минтай"), ("makrel", "скумбрия"), ("sledz", "сельдь"),
        ("tunczyk", "тунец"), ("krewet", "креветки"),
        // Молочное и яйца
        ("jaj", "яйцо"), ("mlek", "молоко"), ("kefir", "кефир"), ("maslank", "пахта"),
        ("jogurt", "йогурт"), ("skyr", "скир"), ("twarog", "творог"), ("smietank", "сливки"),
        ("smietan", "сметана"), ("maslo", "масло сливочное"), ("gouda", "гауда"),
        ("mozzarel", "моцарелла"), ("feta", "фета"), ("parmez", "пармезан"), ("camembert", "камамбер"),
        ("cheddar", "чеддер"), ("serek", "сыр сливочный"),
        // Крупы, хлеб
        ("gryczan", "гречка"), ("owsian", "овсяные"), ("makaron", "макароны"), ("kuskus", "кускус"),
        ("bulgur", "булгур"), ("soczewic", "чечевица"), ("ciecierzyc", "нут"), ("fasol", "фасоль"),
        ("ryz", "рис"), ("maka", "мука"), ("chleb", "хлеб"), ("bulk", "булочка"), ("bagiet", "багет"),
        ("tortill", "тортилья"), ("croissant", "круассан"), ("rogal", "круассан"),
        // Масла, сладкое, орехи
        ("oliwk", "оливки"), ("oliw", "масло оливковое"), ("olej", "масло подсолнечное"),
        ("miod", "мед"), ("cukier", "сахар"), ("czekolad", "шоколад"), ("lody", "мороженое"),
        ("dzem", "варенье"), ("chips", "чипсы"), ("orzech", "орех"), ("migdal", "миндаль"),
        // Напитки и прочее
        ("kawa", "кофе"), ("herbat", "чай"), ("cola", "кола"), ("piwo", "пиво"), ("wino", "вино"),
        ("wodk", "водка"), ("sok", "сок"), ("majonez", "майонез"), ("ketchup", "кетчуп"),
        ("musztard", "горчица"), ("hummus", "хумус"), ("tofu", "тофу"),
    ].sorted { $0.0.count > $1.0.count }

    /// Запросы к справочнику для кассового названия; пусто, если знакомых корней нет.
    static func queries(for name: String) -> [String] {
        var text = String(name.lowercased().map { fold[$0] ?? $0 })
        var result: [String] = []
        for (stem, query) in stems {
            guard let range = text.range(of: stem) else { continue }
            // Короткий корень засчитывается только в начале слова: «sok», но не «wysoki».
            if stem.count <= 4, range.lowerBound != text.startIndex,
               text[text.index(before: range.lowerBound)].isLetter {
                continue
            }
            if !result.contains(query) { result.append(query) }
            text.replaceSubrange(range, with: String(repeating: " ", count: stem.count))
        }
        return result
    }

    /// Продукты справочника, подходящие к названию с чека (польскому или русскому).
    static func foods(for name: String, limit: Int = 8) -> [ReferenceFood] {
        var found: [ReferenceFood] = []
        for query in queries(for: name) {
            found += ReferenceFoods.search(query, limit: 4)
        }
        if found.isEmpty {
            found = ReferenceFoods.search(name, limit: limit)
        }
        if found.isEmpty, let first = name.split(separator: " ").first {
            found = ReferenceFoods.search(String(first), limit: limit)
        }
        var seen = Set<String>()
        return Array(found.filter { seen.insert($0.name).inserted }.prefix(limit))
    }
}
