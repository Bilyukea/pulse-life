import SwiftUI

/// «Идёт тренировка»: то, что сейчас на часах, плюс журнал дорожки с крупными кнопками.
struct LiveWorkoutView: View {
    @ObservedObject private var live = LiveWorkoutStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            RunScreen {
                if let state = live.state, live.isActive(at: context.date) {
                    content(state)
                } else {
                    waiting
                }
            }
        }
        .navigationTitle("Идёт тренировка")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var waiting: some View {
        RunCard {
            Text("Часы не на связи")
                .font(.headline)
            Text("Экран оживает, когда на часах идёт тренировка, а iPhone рядом. Данные приходят раз в пару секунд.")
                .font(.footnote)
                .foregroundStyle(PulseColors.soft)
        }
    }

    @ViewBuilder
    private func content(_ state: LiveWorkoutStore.State) -> some View {
        let color = PulseColors.heartRate(state.hr, low: state.low, high: state.high)

        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.segment.uppercased())
                    .runCaption(color)
                if let next = state.next {
                    Text("дальше: \(next.lowercased())")
                        .font(.caption)
                        .foregroundStyle(PulseColors.muted)
                }
            }
            Spacer()
            Text(formatClock(state.t))
                .numeral(34, weight: .semibold)
        }

        HStack(alignment: .lastTextBaseline, spacing: 14) {
            Text(state.hr.map { String(Int($0.rounded())) } ?? "--")
                .numeral(120)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            VStack(alignment: .leading, spacing: 6) {
                Text("уд/мин")
                    .font(.footnote)
                    .foregroundStyle(PulseColors.muted)
                Text(zoneText(state))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PulseColors.ground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(color, in: Capsule())
                if let trend = state.trend, abs(trend) >= 2 {
                    Text(trendText(trend))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(trend > 0 ? PulseColors.over : PulseColors.under)
                }
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            CorridorGauge(value: state.hr, forecast: state.forecast, low: state.low, high: state.high, barHeight: 14)
            HStack {
                Text("\(Int(state.low))")
                Spacer()
                Text("коридор")
                    .foregroundStyle(PulseColors.muted)
                Spacer()
                Text("\(Int(state.high))")
            }
            .font(.caption.monospacedDigit())
        }

        if let advice = adviceText(state) {
            Text(advice)
                .font(.subheadline)
                .foregroundStyle(Color(red: 1.0, green: 0.851, blue: 0.749))
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.165, green: 0.114, blue: 0.071),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }

        if !state.outdoor {
            journalCard(state)
        }

        HStack(spacing: 8) {
            RunTile(title: "Каденс", value: state.cadence.map { String(Int($0.rounded())) } ?? "–")
            if state.outdoor {
                RunTile(title: "Темп, окно \(state.window) с", value: RunMath.paceText(state.pace))
                RunTile(title: "Уклон", value: state.grade.map { "\($0.short) %" } ?? "–")
            } else {
                RunTile(title: "Темп", value: RunMath.paceText(state.pace))
            }
        }
    }

    private func zoneText(_ state: LiveWorkoutStore.State) -> String {
        guard let hr = state.hr else { return "нет пульса" }
        if hr > state.high { return "выше коридора" }
        if hr < state.low { return "ниже коридора" }
        return "в коридоре"
    }

    private func trendText(_ trend: Double) -> String {
        let value = Int(abs(trend).rounded())
        return trend > 0 ? "растёт: +\(value) за 20 с" : "падает: −\(value) за 20 с"
    }

    /// Подсказка: что будет с пульсом через 20 секунд и что с этим сделать.
    private func adviceText(_ state: LiveWorkoutStore.State) -> String? {
        if let hint = state.hint { return hint }
        guard let hr = state.hr, let forecast = state.forecast, let trend = state.trend else { return nil }
        if hr <= state.high, forecast > state.high, trend >= 2 {
            let perSecond = trend / 20
            let seconds = Int(((state.high - hr) / perSecond).rounded())
            let action = state.outdoor ? "Сбавьте темп" : "Сбавьте скорость на 0,2 км/ч"
            return "Через ~\(max(seconds, 1)) с пульс дойдёт до \(Int(state.high)). \(action) — останетесь в коридоре."
        }
        return nil
    }

    // MARK: - Журнал дорожки

    private func journalCard(_ state: LiveWorkoutStore.State) -> some View {
        RunCard {
            Text("Журнал дорожки")
                .font(.subheadline.weight(.semibold))
            stepper(value: state.speed.short, unit: "км/ч",
                    minus: { live.setMode(speed: state.speed - 0.1, incline: state.incline) },
                    plus: { live.setMode(speed: state.speed + 0.1, incline: state.incline) },
                    label: "Скорость")
            stepper(value: state.incline.short, unit: "% наклон",
                    minus: { live.setMode(speed: state.speed, incline: state.incline - 0.5) },
                    plus: { live.setMode(speed: state.speed, incline: state.incline + 0.5) },
                    label: "Наклон")
            Text("Правка сразу уходит на часы и в запись тренировки.")
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
        }
    }

    private func stepper(value: String, unit: String, minus: @escaping () -> Void,
                         plus: @escaping () -> Void, label: String) -> some View {
        HStack(spacing: 12) {
            stepButton("minus", action: minus)
                .accessibilityLabel("\(label) меньше")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .numeral(44, weight: .semibold)
                Text(unit)
                    .font(.footnote)
                    .foregroundStyle(PulseColors.muted)
            }
            .frame(maxWidth: .infinity)
            stepButton("plus", action: plus)
                .accessibilityLabel("\(label) больше")
        }
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(PulseColors.text)
                .frame(width: 52, height: 52)
                .background(PulseColors.cardRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
