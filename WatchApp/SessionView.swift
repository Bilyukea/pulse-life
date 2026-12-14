import SwiftUI
import Charts

/// Во время тренировки: страницы листаются колёсиком Digital Crown.
/// Когда программа ждёт подтверждения перехода, поверх страниц встаёт экран смены режима.
struct SessionView: View {
    @EnvironmentObject var workout: WorkoutManager
    @State private var page = 0

    var body: some View {
        if let r = workout.runner, r.pending != nil {
            SwitchPromptPage(runner: r)
        } else {
            TabView(selection: $page) {
                MainPage().tag(0)
                PacePage().tag(1)
                if workout.outdoor {
                    GradePage().tag(2)
                } else {
                    TreadmillPage().tag(2)
                }
                CadencePage().tag(3)
                if workout.outdoor {
                    StridePage().tag(4)
                }
                ChartPage().tag(5)
                ProgramPage().tag(6)
            }
            .tabViewStyle(.verticalPage)
        }
    }
}

extension HRZone {
    var color: Color {
        switch self {
        case .below: return .gray
        case .z2: return .green
        case .z3: return .yellow
        case .z4: return .orange
        case .z5: return .red
        }
    }
}

/// Крупное число на странице часов.
struct BigNumber: View {
    let text: String
    var color: Color = PulseColors.text
    var size: CGFloat = 60

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold))
            .fontWidth(.condensed)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// Заголовок страницы: название слева, значение или время справа (с отступом под индикатор страниц).
struct PageHeader: View {
    let title: String
    var color: Color = PulseColors.inZone
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(PulseColors.soft)
                    .padding(.trailing, 14)
            }
        }
    }
}

// MARK: - Коридор

struct MainPage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        if let r = workout.runner, let seg = r.currentSegment {
            content(r, seg)
        } else {
            Text("Программа завершена")
        }
    }

    @ViewBuilder
    private func content(_ r: ProgramRunner, _ seg: Segment) -> some View {
        let t = workout.elapsed
        let bounds = workout.corridor
        let color = PulseColors.heartRate(workout.heartRate, low: bounds.low, high: bounds.high)

        VStack(alignment: .leading, spacing: 3) {
            PageHeader(title: seg.name, color: color, trailing: formatClock(t))

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                BigNumber(text: hrText, color: color, size: 62)
                VStack(alignment: .leading, spacing: 0) {
                    Text("уд/мин")
                        .font(.caption2)
                        .foregroundStyle(PulseColors.muted)
                    if let forecast = workout.hrForecast, let trend = workout.hrTrend, abs(trend) >= 2 {
                        Text("\(trend > 0 ? "↗" : "↘") \(Int(forecast.rounded()))")
                            .font(.system(size: 17, weight: .semibold))
                            .fontWidth(.condensed)
                            .monospacedDigit()
                            .foregroundStyle(forecast > bounds.high ? PulseColors.over : PulseColors.soft)
                    }
                }
            }

            CorridorGauge(value: workout.heartRate, forecast: workout.hrForecast, low: bounds.low, high: bounds.high)

            HStack {
                Text(modeText)
                    .font(.footnote.weight(.semibold))
                Spacer(minLength: 4)
                if let cadence = workout.cadence {
                    Text("\(Int(cadence.rounded())) ш/мин")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(PulseColors.soft)
                }
            }

            Text(bottomLine(r, seg, t))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(workout.corridorHint == nil ? PulseColors.muted : PulseColors.over)
                .lineLimit(2)
        }
        .padding(.horizontal, 2)
    }

    private var hrText: String {
        guard let hr = workout.heartRate else { return "--" }
        return String(Int(hr.rounded()))
    }

    private var modeText: String {
        if workout.outdoor {
            return "\(RunMath.paceText(workout.pace)) /км"
        }
        return "\(workout.speedKmh.short) км/ч · \(workout.incline.short)%"
    }

    private func bottomLine(_ r: ProgramRunner, _ seg: Segment, _ t: TimeInterval) -> String {
        if let hint = workout.corridorHint { return hint }
        var parts = [formatClock(r.segmentElapsed(at: t))]
        if let a = seg.exit.hrAbove { parts.append("до \(a)↑") }
        if let b = seg.exit.hrBelow { parts.append("до \(b)↓") }
        if let m = seg.exit.maxSeconds { parts.append("из \(formatClock(Double(m)))") }
        if let next = r.nextSegment(at: t) { parts.append("далее \(next.name.lowercased())") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Смена режима

struct SwitchPromptPage: View {
    @EnvironmentObject var workout: WorkoutManager
    let runner: ProgramRunner

    var body: some View {
        let t = workout.elapsed
        let next = runner.nextSegment(at: t)
        let reason = runner.pending ?? .time
        let color = reason == .hrBelow ? PulseColors.under : (reason == .hrAbove ? PulseColors.over : PulseColors.text)

        VStack(alignment: .leading, spacing: 4) {
            PageHeader(title: title(reason), color: color, trailing: formatClock(t))

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                BigNumber(text: workout.heartRate.map { String(Int($0.rounded())) } ?? "--", color: color, size: 46)
                Text("уд/мин")
                    .font(.caption2)
                    .foregroundStyle(PulseColors.muted)
            }

            if let next {
                Text(next.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("\(next.speed.short) км/ч · \(next.incline.short)%")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(PulseColors.soft)
            } else {
                Text("Программа пройдена")
                    .font(.headline)
            }

            Spacer(minLength: 2)

            Button {
                workout.confirmStep()
            } label: {
                Text(next == nil ? "Завершить" : "Переключил")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .tint(PulseColors.inZone)
        }
        .padding(.horizontal, 2)
    }

    private func title(_ reason: TransitionLogEntry.Reason) -> String {
        switch reason {
        case .hrAbove: return "Выше порога"
        case .hrBelow: return "Пульс упал"
        case .time: return "Время вышло"
        case .manual: return "Переход"
        }
    }
}

// MARK: - Темп и каденс с окном усреднения

/// Плашка окна: касание открывает настройку колёсиком.
struct WindowChip: View {
    @EnvironmentObject var workout: WorkoutManager
    @State private var editing = false

    var body: some View {
        Button {
            editing = true
        } label: {
            Text("окно \(workout.window) с")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .overlay(Capsule().stroke(PulseColors.inZone, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.trailing, 14)
        .sheet(isPresented: $editing) {
            CrownValueSheet(
                title: "Окно усреднения",
                unit: "секунд",
                range: Double(RunMath.windowRange.lowerBound)...Double(RunMath.windowRange.upperBound),
                step: 1,
                initial: Double(workout.window),
                format: { String(Int($0.rounded())) },
                onChange: { value in
                    workout.window = RunMath.clampWindow(Int(value.rounded()))
                    workout.refreshLive()
                })
        }
    }
}

/// Настройка числа колёсиком: в листе колёсико не занято перелистыванием страниц.
struct CrownValueSheet: View {
    let title: String
    let unit: String
    let range: ClosedRange<Double>
    let step: Double
    let initial: Double
    let format: (Double) -> String
    let onChange: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var crown = 0.0
    @FocusState private var focused: Bool

    init(title: String, unit: String, range: ClosedRange<Double>, step: Double, initial: Double,
         format: @escaping (Double) -> String, onChange: @escaping (Double) -> Void) {
        self.title = title
        self.unit = unit
        self.range = range
        self.step = step
        self.initial = initial
        self.format = format
        self.onChange = onChange
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
            BigNumber(text: format(crown), color: PulseColors.inZone, size: 58)
            Text(unit)
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
            Button("Готово") { dismiss() }
                .padding(.top, 4)
        }
        .focusable()
        .focused($focused)
        .digitalCrownRotation($crown, from: range.lowerBound, through: range.upperBound, by: step,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        .onAppear {
            crown = initial
            focused = true
        }
        .onChange(of: crown) { _, value in
            let snapped = (value / step).rounded() * step
            onChange(min(max(snapped, range.lowerBound), range.upperBound))
        }
    }
}

struct PacePage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        let history = workout.paceHistory()
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("ТЕМП")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(PulseColors.inZone)
                Spacer(minLength: 4)
                WindowChip()
            }

            HStack(alignment: .lastTextBaseline, spacing: 4) {
                BigNumber(text: RunMath.paceText(workout.pace), color: PulseColors.inZone, size: 56)
                Text("/км")
                    .font(.caption2)
                    .foregroundStyle(PulseColors.muted)
            }

            if history.count > 2 {
                // Быстрее — выше: для линии темп переворачивается.
                Sparkline(values: history.map { -$0 }, color: PulseColors.text)
                    .frame(height: 22)
            } else {
                Color.clear.frame(height: 22)
            }

            HStack {
                Text("каденс")
                    .font(.footnote)
                    .foregroundStyle(PulseColors.muted)
                Spacer()
                BigNumber(text: workout.cadence.map { String(Int($0.rounded())) } ?? "--", size: 26)
            }

            Text("отстаёт на ~\(max(1, workout.window / 2)) с")
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Уклон (улица)

struct GradePage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        let grade = workout.grade
        let rising = (grade ?? 0) >= 0
        let color = grade == nil ? PulseColors.muted : (abs(grade ?? 0) < 1 ? PulseColors.text : (rising ? PulseColors.over : PulseColors.under))

        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title(grade))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(color)
                Spacer(minLength: 4)
                WindowChip()
            }

            HStack(alignment: .lastTextBaseline, spacing: 4) {
                BigNumber(text: gradeText(grade), color: color, size: 56)
                Text("%")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(color)
            }

            HStack {
                Text("с поправкой")
                    .font(.footnote)
                    .foregroundStyle(PulseColors.muted)
                Spacer()
                BigNumber(text: RunMath.paceText(workout.flatPace), size: 26)
            }

            HStack {
                Text("набор")
                    .font(.footnote)
                    .foregroundStyle(PulseColors.muted)
                Spacer()
                Text("+\(Int(workout.climbed.rounded())) м")
                    .font(.footnote.monospacedDigit())
            }

            Text("барометр · карта — в разборе")
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 2)
    }

    private func title(_ grade: Double?) -> String {
        guard let grade else { return "УКЛОН" }
        if abs(grade) < 1 { return "РОВНО" }
        return grade > 0 ? "ПОДЪЁМ" : "СПУСК"
    }

    private func gradeText(_ grade: Double?) -> String {
        guard let grade else { return "–" }
        let rounded = (grade * 10).rounded() / 10
        let sign = rounded > 0 ? "+" : (rounded < 0 ? "−" : "")
        return sign + abs(rounded).short
    }
}

// MARK: - Журнал дорожки

struct TreadmillPage: View {
    @EnvironmentObject var workout: WorkoutManager
    @State private var editingSpeed = false
    @State private var editingIncline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            PageHeader(title: "Дорожка", color: PulseColors.under)

            Button {
                editingSpeed = true
            } label: {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    BigNumber(text: workout.speedKmh.short, size: 58)
                    Text("км/ч")
                        .font(.caption2)
                        .foregroundStyle(PulseColors.muted)
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button {
                editingIncline = true
            } label: {
                HStack {
                    Text("Наклон")
                    Spacer()
                    Text("\(workout.incline.short) %")
                        .monospacedDigit()
                }
                .font(.footnote.weight(.semibold))
            }

            Text("нажмите число, крутите колёсико · в журнале с \(formatClock(workout.modeChangedAt))")
                .font(.caption2)
                .foregroundStyle(PulseColors.muted)
                .lineLimit(2)
        }
        .padding(.horizontal, 2)
        .sheet(isPresented: $editingSpeed) {
            CrownValueSheet(title: "Скорость", unit: "км/ч", range: 1...20, step: 0.1,
                            initial: workout.speedKmh,
                            format: { $0.short },
                            onChange: { workout.setMode(speed: $0) })
        }
        .sheet(isPresented: $editingIncline) {
            CrownValueSheet(title: "Наклон", unit: "%", range: 0...15, step: 0.5,
                            initial: workout.incline,
                            format: { $0.short },
                            onChange: { workout.setMode(incline: $0) })
        }
    }
}

// MARK: - Каденс и метроном

struct CadencePage: View {
    @EnvironmentObject var workout: WorkoutManager

    private let targetLow = 165.0
    private let targetHigh = 170.0

    var body: some View {
        let cadence = workout.cadence
        let inTarget = (cadence ?? 0) >= targetLow
        VStack(alignment: .leading, spacing: 3) {
            PageHeader(title: "Каденс", trailing: "165–170")

            HStack(alignment: .lastTextBaseline, spacing: 4) {
                BigNumber(text: cadence.map { String(Int($0.rounded())) } ?? "--",
                          color: cadence == nil ? PulseColors.muted : (inTarget ? PulseColors.inZone : PulseColors.under),
                          size: 58)
                Text("ш/мин")
                    .font(.caption2)
                    .foregroundStyle(PulseColors.muted)
            }

            CorridorGauge(value: cadence, low: targetLow, high: targetHigh)

            Button {
                workout.toggleMetronome()
            } label: {
                HStack {
                    Image(systemName: "metronome")
                    Text("Метроном \(workout.metronomeBpm)")
                        .monospacedDigit()
                    Spacer()
                    Text(workout.metronomeOn ? "вкл" : "выкл")
                        .foregroundStyle(workout.metronomeOn ? PulseColors.inZone : PulseColors.muted)
                }
                .font(.footnote.weight(.semibold))
            }
            .tint(workout.metronomeOn ? PulseColors.inZone : nil)
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Ускорения по шагам

struct StridePage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let state = workout.stride {
                PageHeader(title: "Ускорение", trailing: "\(state.rep) / \(state.total)")

                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    BigNumber(text: String(state.steps), color: PulseColors.inZone, size: 62)
                    Text("из \(StrideState.target)\nшагов")
                        .font(.caption2)
                        .foregroundStyle(PulseColors.soft)
                }

                ProgressView(value: Double(state.steps), total: Double(StrideState.target))
                    .tint(PulseColors.inZone)

                if state.startedAt == nil {
                    Button("Следующее") { workout.startStride() }
                        .tint(PulseColors.inZone)
                } else {
                    Text("вибрация на \(StrideState.target)-м шаге")
                        .font(.caption2)
                        .foregroundStyle(PulseColors.muted)
                }
            } else {
                PageHeader(title: "Ускорения")
                Text("\(StrideState.target) шагов быстро, затем трусца. Счёт идёт по шагам, а не по GPS.")
                    .font(.caption2)
                    .foregroundStyle(PulseColors.soft)
                Spacer(minLength: 2)
                Button("Начать ускорение") { workout.startStride() }
                    .tint(PulseColors.inZone)
            }
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - График пульса

struct ChartPage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        let points = Array(workout.hrSamples.suffix(300))
        let tEnd = (points.last?.t ?? 600) / 60
        let tStart = min(points.first?.t ?? 0, tEnd * 60 - 60) / 60
        let bounds = workout.corridor
        VStack(alignment: .leading, spacing: 4) {
            Text("Пульс, последние ~10 мин")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Chart {
                RuleMark(y: .value("Низ коридора", bounds.low))
                    .foregroundStyle(.green.opacity(0.4))
                RuleMark(y: .value("Верх коридора", bounds.high))
                    .foregroundStyle(.green.opacity(0.4))
                ForEach(points) { p in
                    LineMark(x: .value("Время", p.t / 60), y: .value("Пульс", p.bpm))
                        .foregroundStyle(.red)
                }
            }
            .chartYScale(domain: 90...180)
            .chartXScale(domain: max(0, tStart)...max(tEnd, tStart + 1))
            .chartXAxis {
                AxisMarks(values: .stride(by: 2)) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let m = v.as(Double.self) { Text("\(Int(m))′") }
                    }
                }
            }
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Вся программа

struct ProgramPage: View {
    @EnvironmentObject var workout: WorkoutManager

    var body: some View {
        List {
            if let r = workout.runner {
                ForEach(Array(r.program.steps.enumerated()), id: \.offset) { index, step in
                    StepRow(step: step, isCurrent: index == r.stepIndex, isDone: index < r.stepIndex, cycles: index == r.stepIndex ? r.cycles : nil)
                }
            }
            Section {
                if !workout.outdoor {
                    Button("Пропустить сегмент") { workout.confirmStep() }
                }
                Button("Завершить тренировку", role: .destructive) { workout.end() }
            } footer: {
                Text("Если пульс выше 110, после завершения идёт тест восстановления: 2 минуты стоя.")
            }
        }
    }
}

struct StepRow: View {
    let step: ProgramStep
    let isCurrent: Bool
    let isDone: Bool
    let cycles: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch step {
            case .single(let s):
                Text(s.name).font(.footnote.weight(isCurrent ? .bold : .regular))
                if s.speed > 0 {
                    Text("\(s.speed.short) км/ч · \(s.incline.short)% · \(s.exit.summary)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let corridor = s.corridorSummary {
                    Text(corridor).font(.caption2).foregroundStyle(.secondary)
                }
            case .repeating(_, let segs, let total):
                Text("Блок \(total / 60) мин" + (cycles.map { ", кругов: \($0)" } ?? ""))
                    .font(.footnote.weight(isCurrent ? .bold : .regular))
                ForEach(segs) { s in
                    Text("\(s.name): \(s.speed.short) км/ч · \(s.exit.summary)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .opacity(isDone ? 0.45 : 1)
        .listRowBackground(isCurrent ? Color.green.opacity(0.2) : nil)
    }
}

// MARK: - Тест восстановления

struct RecoveryView: View {
    @EnvironmentObject var workout: WorkoutManager
    let state: RecoveryState

    var body: some View {
        let passed = max(0, workout.elapsed - state.startedAt)
        let left = max(0, RecoveryState.length - passed)
        VStack(alignment: .leading, spacing: 3) {
            PageHeader(title: "Стойте", color: PulseColors.under, trailing: formatClock(left))

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                BigNumber(text: "−\(Int(state.drop.rounded()))", color: PulseColors.under, size: 58)
                Text("уд.\nот \(Int(state.peak.rounded()))")
                    .font(.caption2)
                    .foregroundStyle(PulseColors.soft)
            }

            ProgressView(value: min(passed, RecoveryState.length), total: RecoveryState.length)
                .tint(PulseColors.under)

            Text("сейчас \(state.current.map { String(Int($0.rounded())) } ?? "--") уд/мин")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(PulseColors.soft)

            Button("Пропустить") { workout.finish() }
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Итог

struct SummaryView: View {
    @EnvironmentObject var workout: WorkoutManager
    let runner: ProgramRunner

    var body: some View {
        List {
            Section(runner.program.title) {
                if let drop = workout.lastRecoveryDrop {
                    Text("Восстановление: −\(Int(drop.rounded())) уд. за 2 мин")
                }
                Text("Переходов: \(runner.log.count)")
                ForEach(runner.log) { e in
                    VStack(alignment: .leading) {
                        Text("\(formatClock(e.at)) → \(e.toSegment ?? "конец")").font(.footnote)
                        Text(e.reason.title + (e.heartRate.map { ", пульс \(Int($0))" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Тренировка сохранена в «Здоровье». Разбор с посекундной записью появится в журнале на iPhone.")
                .font(.caption2).foregroundStyle(.secondary)
            Button("Готово") { workout.summary = nil }
        }
    }
}
