import SwiftUI
import SwiftData
import HealthKit

/// «Перед стартом»: готовность, план тренировки и правила, по которым часы ведут программу.
struct WorkoutBriefView: View {
    let program: TreadmillProgram

    @Query(sort: \WorkoutLog.start, order: .reverse) private var logs: [WorkoutLog]
    @AppStorage(Prefs.sleepTarget) private var sleepTarget = Prefs.defaultSleepTarget
    @State private var night: SleepNight?
    @State private var resting: (latest: Double, average: Double)?
    @State private var loaded = false
    @State private var watchNote: String?

    init(program: TreadmillProgram) {
        self.program = program
    }

    /// Строка плана: отрезок или заголовок блока.
    private struct PlanRow: Identifiable {
        let id: String
        let title: String
        let detail: String
        let speed: String?
        let color: Color
        let indented: Bool
    }

    private struct BarPart: Identifiable {
        let id: Int
        let weight: Double
        let color: Color
    }

    var body: some View {
        RunScreen {
            header
            readinessCard
            planSection
            rulesCard
            sourcesRow
            startBlock
        }
        .navigationTitle("Перед стартом")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let nights = await HealthKitService.shared.sleepNights(days: 2)
            night = nights.first { Calendar.current.isDateInToday($0.day) }
            resting = await HealthKitService.shared.restingHeartRate()
            loaded = true
        }
    }

    // MARK: - Заголовок

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Date().formatted(.dateTime.weekday(.abbreviated).day().month(.wide)).uppercased())
                .runCaption()
            Text(program.title)
                .font(.title2.bold())
            Text(headerDetail)
                .font(.subheadline)
                .foregroundStyle(PulseColors.muted)
        }
    }

    private var headerDetail: String {
        var parts: [String] = []
        if !program.subtitle.isEmpty { parts.append(program.subtitle) }
        if program.estimatedSeconds > 0 { parts.append("≈\(program.estimatedSeconds / 60) мин") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Готовность

    private var sleepShort: Bool {
        guard let night, night.asleep > 0 else { return false }
        return night.asleep < (sleepTarget - 1.5) * 3600
    }

    private var restingElevated: Bool {
        guard let resting else { return false }
        return resting.latest >= resting.average + 5
    }

    private var readinessLabel: (text: String, color: Color) {
        if sleepShort || restingElevated { return ("легче плана", PulseColors.over) }
        if night == nil && resting == nil { return (loaded ? "нет данных" : "загрузка", PulseColors.muted) }
        return ("можно по плану", PulseColors.inZone)
    }

    private var readinessText: String {
        if sleepShort && restingElevated {
            return "Сон короче нормы, и пульс покоя выше обычного. Держитесь нижней половины коридора и не добавляйте скорость."
        }
        if sleepShort {
            return "Сон заметно короче нормы. Держитесь нижней половины коридора."
        }
        if restingElevated {
            return "Пульс покоя выше среднего за неделю на 5 ударов и больше. Сегодня без ускорений."
        }
        if night == nil && resting == nil {
            return "Данных о сне и пульсе покоя нет: спите в часах, чтобы видеть готовность."
        }
        return "Сон и пульс покоя в норме. Работайте по плану."
    }

    private var yesterdayText: String {
        if let log = logs.first(where: { Calendar.current.isDateInYesterday($0.start) }) {
            return log.isStrength ? "силовая" : "бег"
        }
        return "отдых"
    }

    private var readinessCard: some View {
        RunCard {
            HStack {
                Text("Готовность")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(readinessLabel.text)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PulseColors.ground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(readinessLabel.color, in: Capsule())
            }
            HStack(alignment: .top, spacing: 8) {
                readinessCell("Сон", night.map { formatHours($0.asleep) } ?? "–")
                readinessCell("Пульс покоя", resting.map { String(Int($0.latest.rounded())) } ?? "–")
                readinessCell("Вчера", yesterdayText)
            }
            Text(readinessText)
                .font(.footnote)
                .foregroundStyle(PulseColors.soft)
        }
    }

    private func readinessCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
            Text(value)
                .numeral(24, weight: .semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - План

    private func color(for kind: Segment.Kind) -> Color {
        switch kind {
        case .run: return PulseColors.inZone
        case .recovery: return PulseColors.text
        case .warmup, .walk, .cooldown: return PulseColors.under
        }
    }

    private var barParts: [BarPart] {
        var parts: [BarPart] = []
        for step in program.steps {
            switch step {
            case .single(let segment):
                let seconds = Double(segment.exit.maxSeconds ?? 300)
                parts.append(BarPart(id: parts.count, weight: seconds, color: color(for: segment.kind)))
            case .repeating(_, _, let total):
                parts.append(BarPart(id: parts.count, weight: Double(total), color: PulseColors.inZone))
            }
        }
        return parts
    }

    private func speedText(_ segment: Segment) -> String? {
        segment.speed > 0 ? "\(segment.speed.short) км/ч" : nil
    }

    private var planRows: [PlanRow] {
        var rows: [PlanRow] = []
        for step in program.steps {
            switch step {
            case .single(let segment):
                rows.append(PlanRow(id: "s-\(rows.count)", title: segment.name, detail: segment.exit.summary,
                                    speed: speedText(segment), color: color(for: segment.kind), indented: false))
            case .repeating(_, let segments, let total):
                rows.append(PlanRow(id: "b-\(rows.count)", title: "Блок \(total / 60) мин",
                                    detail: "отрезки повторяются по кругу", speed: nil,
                                    color: PulseColors.inZone, indented: false))
                for segment in segments {
                    rows.append(PlanRow(id: "s-\(rows.count)", title: segment.name, detail: segment.exit.summary,
                                        speed: speedText(segment), color: color(for: segment.kind), indented: true))
                }
            }
        }
        return rows
    }

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("План тренировки")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("шагов: \(program.steps.count)")
                    .font(.caption)
                    .foregroundStyle(PulseColors.muted)
            }
            GeometryReader { geo in
                let parts = barParts
                let total = max(parts.reduce(0) { $0 + $1.weight }, 1)
                let free = geo.size.width - CGFloat(max(parts.count - 1, 0)) * 3
                HStack(spacing: 3) {
                    ForEach(parts) { part in
                        Capsule()
                            .fill(part.color)
                            .frame(width: max(4, free * CGFloat(part.weight / total)))
                    }
                }
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            RunCard {
                ForEach(planRows) { row in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(row.color)
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.title)
                                .font(.subheadline.weight(.semibold))
                            if !row.detail.isEmpty {
                                Text(row.detail)
                                    .font(.caption)
                                    .foregroundStyle(PulseColors.muted)
                            }
                        }
                        Spacer(minLength: 8)
                        if let speed = row.speed {
                            Text(speed)
                                .numeral(20, weight: .semibold)
                        }
                    }
                    .padding(.leading, row.indented ? 18 : 0)
                }
            }
        }
    }

    // MARK: - Правила

    private var rules: [(color: Color, text: String)] {
        var result: [(color: Color, text: String)] = []
        var seen = Set<String>()
        for step in program.steps {
            for segment in step.segments {
                if let above = segment.exit.hrAbove {
                    let text = "\(segment.name): пульс \(above) и выше → следующий отрезок"
                    if seen.insert(text).inserted { result.append((PulseColors.over, text)) }
                }
                if let below = segment.exit.hrBelow {
                    let text = "\(segment.name): пульс \(below) и ниже → следующий отрезок"
                    if seen.insert(text).inserted { result.append((PulseColors.under, text)) }
                }
                if let corridor = segment.corridorSummary {
                    let text = "\(segment.name): \(corridor), вне его часы вибрируют"
                    if seen.insert(text).inserted { result.append((PulseColors.inZone, text)) }
                }
            }
        }
        return result
    }

    private var rulesCard: some View {
        RunCard {
            Text("Правила на часах")
                .font(.subheadline.weight(.semibold))
            let list = rules
            if list.isEmpty {
                Text("Отрезки сменяются по времени.")
                    .font(.footnote)
                    .foregroundStyle(PulseColors.soft)
            } else {
                ForEach(Array(list.enumerated()), id: \.offset) { _, rule in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(rule.color)
                            .frame(width: 8, height: 8)
                        Text(rule.text)
                            .font(.footnote)
                    }
                }
            }
            Text("Смена режима: вибрация и касание для подтверждения, либо автоматически — выбирается на часах.")
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
        }
    }

    private var sourcesRow: some View {
        HStack(spacing: 8) {
            sourceChip("Пульс: часы")
            sourceChip("Скорость: журнал дорожки")
        }
    }

    private func sourceChip(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PulseColors.cardRaised, in: Capsule())
    }

    // MARK: - Старт

    private var startBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                openWatchApp()
            } label: {
                Text("Открыть на часах")
                    .font(.headline)
                    .foregroundStyle(PulseColors.ground)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(PulseColors.inZone, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            Text(watchNote ?? "На часах: Pulse Life → прокрутить вниз → «Тренировка» → \(program.title).")
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
        }
    }

    private func openWatchApp() {
        guard HKHealthStore.isHealthDataAvailable() else {
            watchNote = "«Здоровье» недоступно на этом устройстве. Запустите тренировку на часах вручную."
            return
        }
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = .indoor
        HKHealthStore().startWatchApp(with: config) { success, _ in
            DispatchQueue.main.async {
                watchNote = success
                    ? "Приложение на часах открыто. Выберите «\(program.title)»."
                    : "Не удалось открыть приложение на часах. Запустите тренировку вручную: Pulse Life → «Тренировка»."
            }
        }
    }
}
