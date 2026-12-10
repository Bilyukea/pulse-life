import SwiftUI

/// Первая страница: итоги дня и быстрая запись воды, кофе и избранного.
struct QuickLogView: View {
    @EnvironmentObject var state: WatchState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(Int(abs(state.day.kcalLeft).rounded()))")
                                .font(.title2.bold())
                            Text(state.day.kcalLeft < 0 ? "ккал сверх" : "ккал осталось")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(Int(state.day.waterMl)) мл").foregroundStyle(.cyan)
                            Text("кофе \(Int(state.day.cups))").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Вода") {
                    Button { state.logWater(250) } label: {
                        Label("+250 мл", systemImage: "drop.fill")
                    }
                    Button { state.logWater(500) } label: {
                        Label("+500 мл", systemImage: "drop.fill")
                    }
                }
                Section("Кофе") {
                    ForEach(CoffeeDrink.allCases) { drink in
                        Button { state.logCoffee(drink) } label: {
                            HStack {
                                Text(drink.rawValue)
                                Spacer()
                                Text("\(Int(drink.caffeineMg))").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Избранное") {
                    if state.favorites.isEmpty {
                        Text("Отметьте продукты звёздочкой на iPhone — они появятся здесь.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(state.favorites) { food in
                        Button { state.logFood(food) } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(food.name).lineLimit(2)
                                Text("\(Int(food.grams)) г · \(Int(food.kcal.rounded())) ккал")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Сегодня")
        }
    }
}
