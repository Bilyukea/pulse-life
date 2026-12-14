import SwiftUI
import SwiftData
import Charts

/// «Разбор»: вывод, показатели, графики на общей оси времени с окном усреднения, уклон и совет на следующий раз.
struct RunAnalysisView: View {
    let log: WorkoutLog

    @Query(sort: \WorkoutLog.start, order: .reverse) private var logs: [WorkoutLog]
    @AppStorage(Prefs.z2Low) private var z2Low = Prefs.defaultZ2Low
    @AppStorage(Prefs.z2High) private var z2High = Prefs.defaultZ2High
    @State private var summary: TreadmillSummary
    @State private var window: Double
    @State private var loadingMap = false
    @State private var mapError: String?

    init(log: WorkoutLog, summary: TreadmillSummary) {
        self.log = log
        _summary = State(initialValue: summary)
        _window = State(initialValue: Double(summary.window ?? RunMath.defaultWindow))
    }

    private var samples: [RunSample] { summary.samples ?? [] }
    private var isOutdoor: Bool { summary.outdoor ?? false }
    private var windowSeconds: Int { RunMath.clampWindow(Int(window.rounded())) }
    private var xMax: Double { max(summary.duration, summary.hr.last?.t ?? 0) / 60 }

    var body: some View {
        let analysis = RunAnalysis(summary: summary, low: z2Low, high: z2High)
        RunScreen {
            header(analysis)
            tiles(analysis)
            if samples.count > 10 {
                windowCard
            }
            lanes
            if analysis.repeats.count >= 2 {
                repeatsCard(analysis)
            }
            if let previous = previousAnalysis {
                compareCard(analysis, previous.analysis, previous.date)
            }
            if isOutdoor, samples.contains(where: { $0.b != nil }) {
                elevationCard
            }
            if let kcal = summary.kcal, kcal > 0 {
                energyCard(kcal)
            }
            if let advice = analysis.advice(high: z2High) {
                adviceCard(advice)
            }
            if !summary.transitions.isEmpty {
                transitionsCard
            }
        }
        .navigationTitle(log.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Вывод

    private func verdict(_ analysis: RunAnalysis) -> (title: String, text: String) {
        var sentences: [String] = []
        var title = "Тренировка записана"
        if let share = analysis.inCorridor {
            let percent = Int((share * 100).rounded())
            if share >= 0.75 {
                title = "Ровная аэробная работа"
            } else if share >= 0.5 {
                title = "Часть бега вне коридора"
            } else {
                title = "Бег в основном вне коридора"
            }
            sentences.append("\(percent) % времени бега пульс был в коридоре \(z2Low)–\(z2High).")
        }
        if let drift = analysis.drift {
            let percent = (drift * 1000).rounded() / 10
            if abs(drift) < 0.05 {
                sentences.append("Дрейф пульса \(signed(percent)) % — в норме.")
            } else {
                sentences.append("Дрейф пульса \(signed(percent)) % — выше 5 %, нагрузка для такой длительности великовата.")
            }
        }
        let reps = analysis.repeats.filter { $0.speed > 0 }
        if reps.count >= 3, let first = reps.first, let last = reps.last, last.duration < first.duration * 0.65 {
            sentences.append("К концу отрезки бега стали заметно короче: \(formatClock(first.duration)) → \(formatClock(last.duration)).")
        }
        if sentences.isEmpty {
            sentences.append("В записи мало данных для вывода: нет пульса на отрезках бега.")
        }
        return (title, sentences.joined(separator: " "))
    }

    private func signed(_ value: Double) -> String {
        (value > 0 ? "+" : (value < 0 ? "−" : "")) + abs(value).short
    }

    private func header(_ analysis: RunAnalysis) -> some View {
        let result = verdict(analysis)
        return VStack(alignment: .leading, spacing: 8) {
            Text("РАЗБОР · \(summary.start.formatted(date: .abbreviated, time: .shortened)) · \(formatClock(summary.duration))".uppercased())
                .runCaption()
            Text(result.title)
                .font(.title2.bold())
            Text(result.text)
                .font(.subheadline)
                .foregroundStyle(PulseColors.soft)
        }
    }

    // MARK: - Показатели

    private func tiles(_ analysis: RunAnalysis) -> some View {
        let corridor = analysis.inCorridor.map { "\(Int(($0 * 100).rounded())) %" } ?? "–"
        let drift = analysis.drift.map { "\(signed(($0 * 1000).rounded() / 10)) %" } ?? "–"
        let cadence = analysis.cadence.map { String(Int($0.rounded())) } ?? "–"
        let recovery = summary.recoveryDrop.map { "−\(Int($0.rounded()))" } ?? "–"
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                RunTile(title: "В коридоре", value: corridor, note: "времени бега", highlighted: analysis.inCorridor != nil)
                RunTile(title: "Дрейф пульса", value: drift, note: analysis.drift == nil ? "нужно 10 мин бега" : "норма — до 5 %")
            }
            HStack(spacing: 8) {
                RunTile(title: "Каденс", value: cadence, note: "цель 165–170")
                RunTile(title: "Восстановление", value: recovery, note: summary.recoveryDrop == nil ? "тест не проводился" : "уд. за 2 мин")
            }
        }
    }

    // MARK: - Окно усреднения

    private var windowCard: some View {
        RunCard {
            HStack(alignment: .firstTextBaseline) {
                Text("Окно усреднения")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(windowSeconds) с")
                    .numeral(30)
                    .foregroundStyle(PulseColors.inZone)
            }
            Slider(value: $window, in: 2...120, step: 1)
                .tint(PulseColors.inZone)
                .accessibilityLabel("Окно усреднения, секунд")
            HStack(spacing: 6) {
                ForEach([5, 15, 30, 60, 120], id: \.self) { preset in
                    Button {
                        window = Double(preset)
                    } label: {
                        Text("\(preset) с")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(windowSeconds == preset ? PulseColors.ground : PulseColors.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(windowSeconds == preset ? PulseColors.inZone : PulseColors.cardRaised,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Показания отстают примерно на \(max(1, windowSeconds / 2)) с. На часах стояло окно \(summary.window ?? RunMath.defaultWindow) с.")
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
        }
    }

    // MARK: - Графики на общей оси

    /// Точки из посекундной записи: не больше ~400 на график.
    private func series(_ value: (Int) -> Double?) -> [RunPoint] {
        let data = samples
        guard !data.isEmpty else { return [] }
        let step = max(1, data.count / 400)
        var points: [RunPoint] = []
        var index = 0
        while index < data.count {
            if let y = value(index), y.isFinite {
                points.append(RunPoint(id: index, x: data[index].t / 60, y: y))
            }
            index += step
        }
        return points
    }

    private var hrPoints: [RunPoint] {
        summary.hr.enumerated().map { RunPoint(id: $0.offset, x: $0.element.t / 60, y: $0.element.bpm) }
    }

    /// Скорость или наклон дорожки ступеньками.
    private func modePoints(_ value: (TimelinePoint) -> Double) -> [RunPoint] {
        var points: [RunPoint] = []
        for (index, point) in summary.timeline.enumerated() {
            let end = index + 1 < summary.timeline.count ? summary.timeline[index + 1].t : summary.duration
            points.append(RunPoint(id: points.count, x: point.t / 60, y: value(point)))
            points.append(RunPoint(id: points.count, x: end / 60, y: value(point)))
        }
        return points
    }

    private var lanes: some View {
        let data = samples
        let w = windowSeconds
        let pace = series { RunMath.pace(speed: RunMath.speed(data, at: $0, window: w)).map { min($0, 900) / 60 } }
        let cadence = series { index in
            guard let value = RunMath.cadence(data, at: index, window: w), value >= 60 else { return nil }
            return value
        }
        return RunCard {
            Text("Пульс, темп и каденс на одной оси")
                .font(.subheadline.weight(.semibold))
            if !summary.hr.isEmpty {
                LaneChart(title: "Пульс, уд/мин · коридор \(z2Low)–\(z2High)", points: hrPoints,
                          band: Double(z2Low)...Double(max(z2High, z2Low + 1)), xMax: xMax)
            }
            if isOutdoor {
                if pace.count > 2 {
                    LaneChart(title: "Темп, мин/км · окно \(w) с", points: pace,
                              color: PulseColors.inZone, xMax: xMax, reversed: true)
                }
            } else if !summary.timeline.isEmpty {
                LaneChart(title: "Скорость дорожки, км/ч", points: modePoints { $0.speed },
                          color: PulseColors.under, xMax: xMax, height: 80)
                LaneChart(title: "Наклон, %", points: modePoints { $0.incline },
                          color: PulseColors.over, xMax: xMax, height: 60)
            }
            if cadence.count > 2 {
                LaneChart(title: "Каденс, шаг/мин · окно \(w) с", points: cadence, xMax: xMax, height: 90)
            }
            Text("Минуты от старта")
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
        }
    }

    // MARK: - Отрезки бега

    private func repeatsCard(_ analysis: RunAnalysis) -> some View {
        let longest = max(analysis.repeats.map(\.duration).max() ?? 1, 1)
        let topSpeed = analysis.repeats.map(\.speed).max() ?? 0
        return RunCard {
            Text("Сколько длился каждый отрезок бега")
                .font(.subheadline.weight(.semibold))
            ForEach(analysis.repeats) { rep in
                HStack(spacing: 10) {
                    Text("\(rep.id)")
                        .font(.caption)
                        .foregroundStyle(PulseColors.muted)
                        .frame(width: 18, alignment: .leading)
                    GeometryReader { geo in
                        Capsule()
                            .fill(rep.speed >= topSpeed - 0.05 ? PulseColors.inZone : PulseColors.text)
                            .frame(width: max(6, geo.size.width * CGFloat(rep.duration / longest)))
                    }
                    .frame(height: 14)
                    Text(formatClock(rep.duration))
                        .numeral(18, weight: .semibold)
                        .frame(width: 46, alignment: .trailing)
                    if rep.speed > 0 {
                        Text(rep.speed.short)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(PulseColors.muted)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }
            Text("Справа — скорость дорожки, км/ч. Светлым выделены отрезки не на максимальной скорости.")
                .font(.caption)
                .foregroundStyle(PulseColors.muted)
        }
    }

    // MARK: - Сравнение с прошлой такой же

    private var previousAnalysis: (analysis: RunAnalysis, date: Date, recovery: Double?)? {
        let start = log.start
        let title = log.title
        guard let previous = logs.first(where: { $0.start < start && $0.title == title && !$0.isStrength }),
              let other = previous.treadmill else { return nil }
        return (RunAnalysis(summary: other, low: z2Low, high: z2High), previous.start, other.recoveryDrop)
    }

    private func compareCard(_ current: RunAnalysis, _ previous: RunAnalysis, _ date: Date) -> some View {
        let runDiff = current.runSeconds - previous.runSeconds
        let runNote = (runDiff >= 0 ? "+" : "−") + formatClock(abs(runDiff))
        return RunCard {
            Text("Против такой же тренировки \(date.formatted(date: .abbreviated, time: .omitted))")
                .font(.subheadline.weight(.semibold))
            compareRow("Бега в сумме", formatClock(current.runSeconds), runNote, runDiff >= 0)
            if let now = current.avgRunHR, let before = previous.avgRunHR {
                let diff = Int(now.rounded()) - Int(before.rounded())
                compareRow("Средний пульс бега", "\(Int(now.rounded()))",
                           diff == 0 ? "без изменений" : "\(diff > 0 ? "+" : "−")\(abs(diff))", diff <= 0)
            }
            if let now = summary.recoveryDrop, let before = previousAnalysis?.recovery {
                compareRow("Восстановление за 2 мин", "−\(Int(now.rounded()))",
                           "было −\(Int(before.rounded()))", now >= before)
            }
        }
    }

    private func compareRow(_ title: String, _ value: String, _ note: String, _ better: Bool) -> some View {
        HStack {
            Text(title)
                .font(.footnote)
                .foregroundStyle(PulseColors.soft)
            Spacer()
            Text(value)
                .font(.footnote.weight(.semibold).monospacedDigit())
            Text(note)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(better ? PulseColors.inZone : PulseColors.over)
        }
    }

    // MARK: - Уклон и высота

    private var elevationCard: some View {
        let data = samples
        let fused = GradeFusion().fuse(data)
        let totals = GradeFusion.gainLoss(altitude: fused.altitude, samples: data)
        let w = max(windowSeconds, 10)
        let altitude = series { fused.altitude[$0] }
        let grade = series { GradeFusion.grade(altitude: fused.altitude, samples: data, at: $0, window: w) }
        let maxGrade = grade.map(\.y).max(by: { abs($0) < abs($1) })
        let usedShare = fused.mapUsed.isEmpty ? 0 : Double(fused.mapUsed.filter { $0 }.count) / Double(fused.mapUsed.count)
        let hasCoordinates = data.contains { $0.lat != nil }
        return RunCard {
            Text("Уклон и высота")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                RunTile(title: "Набор", value: "+\(Int(totals.gain.rounded())) м")
                RunTile(title: "Сброс", value: "−\(Int(totals.loss.rounded())) м")
                RunTile(title: "Макс. уклон", value: maxGrade.map { "\(signed(($0 * 10).rounded() / 10)) %" } ?? "–")
            }
            if altitude.count > 2 {
                LaneChart(title: fused.hasMap ? "Высота, м · барометр + карта" : "Высота от старта, м · барометр",
                          points: altitude, color: PulseColors.inZone, xMax: xMax, height: 110)
            }
            if grade.count > 2 {
                LaneChart(title: "Уклон, % · окно \(w) с", points: grade, color: PulseColors.over, xMax: xMax, height: 90)
            }
            if fused.hasMap {
                Text("Карта учтена на \(Int((usedShare * 100).rounded())) % пути. На остальном (мосты, слабый GPS) высота взята по барометру.")
                    .font(.caption)
                    .foregroundStyle(PulseColors.muted)
            } else if hasCoordinates {
                Button {
                    loadMapHeights()
                } label: {
                    HStack {
                        if loadingMap { ProgressView().tint(PulseColors.ground) }
                        Text(loadingMap ? "Загружаю высоты…" : "Уточнить по карте высот")
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(PulseColors.ground)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(PulseColors.inZone, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(loadingMap)
                Text(mapError ?? "Сейчас высота только по барометру: к концу пробежки она может уплыть. Карта высот GUGiK (Польша) убирает дрейф.")
                    .font(.caption)
                    .foregroundStyle(mapError == nil ? PulseColors.muted : PulseColors.over)
            } else {
                Text("В записи нет координат GPS, поэтому высота только по барометру.")
                    .font(.caption)
                    .foregroundStyle(PulseColors.muted)
            }
        }
    }

    private func loadMapHeights() {
        guard !loadingMap else { return }
        loadingMap = true
        mapError = nil
        let data = samples
        Task {
            do {
                let filled = try await ElevationService.fillMapHeights(data)
                await MainActor.run {
                    var updated = summary
                    updated.samples = filled
                    summary = updated
                    // Высоты карты сохраняются в записи: повторно загружать их не нужно.
                    if let encoded = try? JSONEncoder().encode(updated) {
                        log.detailData = encoded
                    }
                    loadingMap = false
                }
            } catch {
                await MainActor.run {
                    mapError = error.localizedDescription
                    loadingMap = false
                }
            }
        }
    }

    // MARK: - Энергия, совет, переключения

    private func energyCard(_ kcal: Double) -> some View {
        RunCard {
            Text("Энергия")
                .font(.subheadline.weight(.semibold))
            Text("\(Int(kcal.rounded())) активных ккал записаны в «Здоровье» и учтены в балансе дня на экране «Сегодня».")
                .font(.footnote)
                .foregroundStyle(PulseColors.soft)
        }
    }

    private func adviceCard(_ advice: String) -> some View {
        RunCard(tint: Color(red: 0.106, green: 0.141, blue: 0.063)) {
            Text("В СЛЕДУЮЩИЙ РАЗ")
                .runCaption(PulseColors.inZone)
            Text(advice)
                .font(.subheadline.weight(.semibold))
        }
    }

    private var transitionsCard: some View {
        RunCard {
            DisclosureGroup {
                ForEach(summary.transitions) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(formatClock(entry.at)) → \(entry.toSegment ?? "конец")")
                            .font(.footnote)
                        Text(entry.reason.title + (entry.heartRate.map { ", пульс \(Int($0))" } ?? ""))
                            .font(.caption)
                            .foregroundStyle(PulseColors.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            } label: {
                Text("Переключения: \(summary.transitions.count)")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(PulseColors.muted)
        }
    }
}
