import SwiftUI

/// Активность из «Здоровья» и баланс «съедено − потрачено» за сегодня.
struct ActivitySection: View {
    let eaten: Double
    @ObservedObject private var health = HealthKitService.shared

    private var spent: Double { health.activeKcal + health.basalKcal }
    private var balance: Double { eaten - spent }

    var body: some View {
        Section {
            LabeledContent("Съедено", value: "\(Int(eaten.rounded())) ккал")
            LabeledContent("Потрачено", value: "\(Int(spent.rounded())) ккал")
            LabeledContent("Баланс") {
                Text("\(balance > 0 ? "+" : "")\(Int(balance.rounded())) ккал")
                    .foregroundStyle(balance > 0 ? .orange : .green)
            }
            LabeledContent("Шаги", value: "\(Int(health.steps))")
        } header: {
            Text("Активность")
        } footer: {
            Text("Потрачено = активные \(Int(health.activeKcal.rounded())) + в покое \(Int(health.basalKcal.rounded())) ккал с начала дня, по данным «Здоровья».")
        }
        .task { await health.loadActivity() }
    }
}
