import SwiftUI
import Charts

/// Вес из «Здоровья» за 30 дней и изменение за неделю. Скрыт, пока данных нет.
struct WeightSection: View {
    @ObservedObject private var health = HealthKitService.shared

    var body: some View {
        if let last = health.weights.last {
            Section("Вес") {
                HStack {
                    Text("\(last.kg.formatted(.number.precision(.fractionLength(1)))) кг")
                        .font(.title3.bold())
                    Spacer()
                    if let trend = health.weeklyTrend {
                        Text("\(trend > 0 ? "+" : "")\(trend.formatted(.number.precision(.fractionLength(1)))) кг за неделю")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if health.weights.count > 1 {
                    Chart(health.weights) { point in
                        LineMark(x: .value("Дата", point.date), y: .value("кг", point.kg))
                            .interpolationMethod(.monotone)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 110)
                }
            }
        }
    }
}
