import Foundation
import HealthKit
import WatchKit
import Combine

/// Ускорения по шагам: счётчик идёт до `target` шагов, затем вибрация.
struct StrideState: Equatable {
    static let target = 60

    var rep: Int
    var total: Int
    /// Секунды от старта тренировки; nil — ускорение закончено, идёт отдых.
    var startedAt: TimeInterval?
    var steps: Int
}

/// Тест восстановления после остановки: 2 минуты стоя, падение пульса от пика.
struct RecoveryState: Equatable {
    static let length: TimeInterval = 120

    var startedAt: TimeInterval
    var peak: Double
    var current: Double?

    var drop: Double { max(0, peak - (current ?? peak)) }
}

/// Тренировка на часах: HealthKit‑сессия (пульс), ход программы, датчики движения и посекундная запись.
final class WorkoutManager: NSObject, ObservableObject {
    /// Для сообщений с iPhone во время тренировки.
    static weak var current: WorkoutManager?

    let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private let sensors = MotionSensors()
    var timer: Timer?
    private var metronomeTimer: Timer?
    /// Режим дорожки по ходу тренировки — для графика в журнале.
    private var timeline: [TimelinePoint] = []
    private var outOfCorridorSince: TimeInterval?
    private var lastCorridorBuzz: TimeInterval = -100
    private var treadmillDistance = 0.0
    private var lastSampleAt: TimeInterval = 0
    private var recoveryResult: RecoveryState?
    private var finishedDuration: TimeInterval = 0

    @Published var heartRate: Double?
    @Published var hrSamples: [HRPoint] = []
    @Published var isRunning = false
    @Published var runner: ProgramRunner?
    @Published var startDate: Date?
    @Published var now = Date()
    @Published var lastError: String?
    @Published var summary: ProgramRunner?
    /// Подсказка, когда пульс вне коридора отрезка.
    @Published var corridorHint: String?

    /// Бег на улице: GPS и уклон по барометру. Иначе дорожка: скорость и наклон из журнала.
    @Published var outdoor = false
    /// Посекундная запись датчиков.
    @Published private(set) var samples: [RunSample] = []
    /// Режим дорожки сейчас (меняется колёсиком или с iPhone).
    @Published private(set) var speedKmh = 0.0
    @Published private(set) var incline = 0.0
    @Published private(set) var modeChangedAt: TimeInterval = 0

    /// Окно усреднения темпа, каденса и уклона, секунды.
    @Published var window: Int = RunMath.clampWindow(UserDefaults.standard.object(forKey: "avgWindow") as? Int ?? RunMath.defaultWindow) {
        didSet { UserDefaults.standard.set(window, forKey: "avgWindow") }
    }
    /// Усреднённые за окно значения.
    @Published private(set) var pace: Double?
    @Published private(set) var cadence: Double?
    @Published private(set) var grade: Double?
    /// Темп с поправкой на уклон, с/км.
    @Published private(set) var flatPace: Double?
    /// Прогноз пульса через 20 секунд и наклон (уд/мин за 20 с).
    @Published private(set) var hrForecast: Double?
    @Published private(set) var hrTrend: Double?

    @Published private(set) var metronomeOn = false
    @Published var metronomeBpm: Int = UserDefaults.standard.object(forKey: "metronomeBpm") as? Int ?? 168 {
        didSet { UserDefaults.standard.set(metronomeBpm, forKey: "metronomeBpm") }
    }
    @Published private(set) var stride: StrideState?
    @Published private(set) var recovery: RecoveryState?
    /// Падение пульса в последнем тесте восстановления — для экрана итога.
    @Published private(set) var lastRecoveryDrop: Double?

    override init() {
        super.init()
        WorkoutManager.current = self
    }

    var elapsed: TimeInterval {
        guard let startDate else { return 0 }
        return now.timeIntervalSince(startDate)
    }

    /// Коридор пульса текущего отрезка: свой, иначе пороги выхода, иначе Z2.
    var corridor: (low: Double, high: Double) {
        let segment = runner?.currentSegment
        let low = segment?.corridorLow ?? segment?.exit.hrBelow ?? 125
        let high = segment?.corridorHigh ?? segment?.exit.hrAbove ?? 140
        return (Double(min(low, high - 1)), Double(high))
    }

    func requestAuthorization() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let share: Set<HKSampleType> = [HKObjectType.workoutType(), HKQuantityType(.activeEnergyBurned)]
        var read: Set<HKObjectType> = [HKObjectType.workoutType(), HKQuantityType(.activeEnergyBurned)]
        if let hr = HKQuantityType.quantityType(forIdentifier: .heartRate) { read.insert(hr) }
        healthStore.requestAuthorization(toShare: share, read: read) { _, error in
            if let error {
                DispatchQueue.main.async { self.lastError = error.localizedDescription }
            }
        }
    }

    func start(program: TreadmillProgram, settings: EngineSettings, outdoor: Bool = false) {
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = outdoor ? .outdoor : .indoor

        do {
            let s = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
        } catch {
            lastError = error.localizedDescription
            // Без HealthKit программа всё равно идёт по времени.
        }

        let start = Date()
        session?.startActivity(with: start)
        builder?.beginCollection(withStart: start) { _, _ in }

        var r = ProgramRunner(program: program, settings: settings)
        r.start(at: 0)
        runner = r
        summary = nil
        startDate = start
        now = start
        heartRate = nil
        hrSamples = []
        timeline = []
        corridorHint = nil
        outOfCorridorSince = nil
        lastCorridorBuzz = -100
        self.outdoor = outdoor
        samples = []
        treadmillDistance = 0
        lastSampleAt = 0
        pace = nil
        cadence = nil
        grade = nil
        flatPace = nil
        hrForecast = nil
        hrTrend = nil
        stride = nil
        recovery = nil
        recoveryResult = nil
        lastRecoveryDrop = nil
        finishedDuration = 0
        recordMode(at: 0)
        isRunning = true
        sensors.start(outdoor: outdoor)

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func tick() {
        now = Date()
        let t = elapsed
        if recovery != nil {
            tickRecovery(at: t)
            return
        }
        guard var r = runner else { return }
        let event = r.update(at: t, heartRate: heartRate)
        runner = r
        handle(event)
        guard isRunning, recovery == nil else { return }
        // Пока переход не подтверждён — напоминаем вибрацией каждые 5 секунд.
        if r.pending != nil, event == .none, Int(t) % 5 == 0 {
            WKInterfaceDevice.current().play(.notification)
        }
        checkCorridor(at: t)
        record(at: t)
        tickStride(at: t)
        sendLive(at: t)
    }

    /// Пульс вне коридора дольше 5 секунд — подсказка и вибрация, не чаще раза в 30 секунд.
    private func checkCorridor(at t: TimeInterval) {
        guard let segment = runner?.currentSegment, let hr = heartRate else {
            corridorHint = nil
            outOfCorridorSince = nil
            return
        }
        var hint: String?
        if let high = segment.corridorHigh, hr > Double(high) {
            hint = outdoor ? "Выше \(high): сбавь темп" : "Выше \(high): сбавь скорость или наклон"
        } else if let low = segment.corridorLow, hr < Double(low) {
            hint = "Ниже \(low): можно прибавить"
        }
        guard let hint else {
            corridorHint = nil
            outOfCorridorSince = nil
            return
        }
        if outOfCorridorSince == nil { outOfCorridorSince = t }
        if let since = outOfCorridorSince, t - since >= 5 {
            corridorHint = hint
            if t - lastCorridorBuzz >= 30 {
                lastCorridorBuzz = t
                WKInterfaceDevice.current().play(.directionDown)
            }
        }
    }

    // MARK: - Посекундная запись и усреднение

    private func record(at t: TimeInterval) {
        let dt = max(0, t - lastSampleAt)
        lastSampleAt = t
        var sample = RunSample(t: (t * 10).rounded() / 10)
        sample.s = sensors.steps
        if let altitude = sensors.relativeAltitude {
            sample.b = (altitude * 100).rounded() / 100
        }
        if outdoor {
            if let fix = sensors.lastFix, Date().timeIntervalSince(fix.timestamp) < 5 {
                sample.lat = (fix.coordinate.latitude * 1_000_000).rounded() / 1_000_000
                sample.lon = (fix.coordinate.longitude * 1_000_000).rounded() / 1_000_000
                sample.acc = fix.horizontalAccuracy.rounded()
                if fix.speed >= 0 { sample.v = (fix.speed * 100).rounded() / 100 }
            }
            if let distance = sensors.distance {
                sample.d = (distance * 10).rounded() / 10
            }
        } else {
            treadmillDistance += speedKmh / 3.6 * dt
            sample.d = (treadmillDistance * 10).rounded() / 10
            sample.v = (speedKmh / 3.6 * 100).rounded() / 100
        }
        samples.append(sample)
        refreshLive()
    }

    /// Пересчёт усреднённых значений: раз в секунду и сразу после смены окна.
    func refreshLive() {
        guard !samples.isEmpty else { return }
        let i = samples.count - 1
        let speed = RunMath.speed(samples, at: i, window: window)
        pace = RunMath.pace(speed: speed)
        cadence = RunMath.cadence(samples, at: i, window: window) ?? sensors.pedometerCadence
        if outdoor {
            grade = GradeFusion.baroGrade(samples, at: i, window: max(window, 10))
        } else {
            grade = incline
        }
        if let speed, let grade {
            flatPace = RunMath.pace(speed: RunMath.flatSpeed(speed: speed, gradePercent: grade))
        } else {
            flatPace = pace
        }
        if let trend = RunMath.forecast(Array(hrSamples.suffix(40))) {
            hrForecast = trend.value
            hrTrend = trend.slope * 20
        } else {
            hrForecast = nil
            hrTrend = nil
        }
    }

    /// Усреднённый темп за последнюю минуту — для линии на странице темпа.
    func paceHistory(points: Int = 30) -> [Double] {
        guard samples.count > 2 else { return [] }
        let last = samples.count - 1
        let step = 2
        var values: [Double] = []
        var index = max(0, last - points * step)
        while index <= last {
            if let p = RunMath.pace(speed: RunMath.speed(samples, at: index, window: window)) {
                values.append(min(p, 900))
            }
            index += step
        }
        return values
    }

    /// Набор высоты по барометру с начала тренировки, м.
    var climbed: Double {
        GradeFusion.gainLoss(altitude: samples.map(\.b), samples: samples).gain
    }

    // MARK: - Режим дорожки

    private func recordMode(at t: TimeInterval) {
        guard let segment = runner?.currentSegment else { return }
        speedKmh = segment.speed
        incline = segment.incline
        modeChangedAt = t
        timeline.append(TimelinePoint(t: t, speed: segment.speed, incline: segment.incline,
                                      name: segment.name, kind: segment.kind.rawValue))
    }

    /// Скорость или наклон изменены вручную: колёсиком на часах или с iPhone.
    func setMode(speed: Double? = nil, incline newIncline: Double? = nil) {
        guard isRunning, !outdoor, let segment = runner?.currentSegment else { return }
        if let speed { speedKmh = min(max((speed * 10).rounded() / 10, 1), 20) }
        if let newIncline { incline = min(max((newIncline * 2).rounded() / 2, 0), 15) }
        let t = elapsed
        modeChangedAt = t
        // Колёсико даёт серию правок подряд: в журнал идёт последняя.
        if let last = timeline.last, t - last.t < 3 {
            timeline[timeline.count - 1] = TimelinePoint(t: last.t, speed: speedKmh, incline: incline,
                                                          name: segment.name, kind: segment.kind.rawValue)
        } else {
            timeline.append(TimelinePoint(t: t, speed: speedKmh, incline: incline,
                                          name: segment.name, kind: segment.kind.rawValue))
        }
    }

    /// Сообщение с iPhone во время тренировки.
    func handleRemote(_ payload: [String: Any]) {
        guard payload["kind"] as? String == "setMode" else { return }
        setMode(speed: payload["speed"] as? Double, incline: payload["incline"] as? Double)
    }

    // MARK: - Метроном и ускорения

    func toggleMetronome() {
        metronomeOn.toggle()
        restartMetronome()
    }

    func restartMetronome() {
        metronomeTimer?.invalidate()
        metronomeTimer = nil
        guard metronomeOn, isRunning, recovery == nil else { return }
        let interval = 60.0 / Double(max(metronomeBpm, 60))
        metronomeTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            WKInterfaceDevice.current().play(.click)
        }
    }

    func startStride() {
        guard isRunning else { return }
        let rep = (stride?.rep ?? 0) + 1
        stride = StrideState(rep: rep, total: max(stride?.total ?? 6, rep), startedAt: elapsed, steps: 0)
        WKInterfaceDevice.current().play(.start)
    }

    func resetStrides() {
        stride = nil
    }

    private func tickStride(at t: TimeInterval) {
        guard var state = stride, let startedAt = state.startedAt else { return }
        // Шагомер отдаёт шаги пачками раз в пару секунд, поэтому счёт идёт по времени и каденсу.
        let stepsPerMinute = max(sensors.pedometerCadence ?? 180, 150)
        state.steps = min(StrideState.target, Int((t - startedAt) * stepsPerMinute / 60))
        if state.steps >= StrideState.target {
            state.startedAt = nil
            WKInterfaceDevice.current().play(.success)
        }
        stride = state
    }

    // MARK: - Переходы

    /// «Переключил дорожку» / «Далее».
    func confirmStep() {
        guard var r = runner else { return }
        now = Date()
        let event = r.confirm(at: elapsed, heartRate: heartRate)
        runner = r
        handle(event)
    }

    private func handle(_ event: ProgramRunner.Event) {
        switch event {
        case .none:
            break
        case .pending:
            WKInterfaceDevice.current().play(.notification)
        case .advanced:
            WKInterfaceDevice.current().play(.directionUp)
            recordMode(at: elapsed)
            outOfCorridorSince = nil
            corridorHint = nil
        case .finished:
            WKInterfaceDevice.current().play(.success)
            end()
        }
    }

    // MARK: - Завершение и тест восстановления

    /// Завершение тренировки. Если пульс ещё высокий, сначала идёт тест восстановления.
    func end() {
        guard isRunning else { return }
        if recovery != nil {
            finish()
            return
        }
        if let hr = heartRate, hr >= 110 {
            now = Date()
            finishedDuration = elapsed
            recovery = RecoveryState(startedAt: elapsed, peak: hr, current: hr)
            stride = nil
            corridorHint = nil
            restartMetronome()
            WKInterfaceDevice.current().play(.stop)
        } else {
            finish()
        }
    }

    private func tickRecovery(at t: TimeInterval) {
        guard var state = recovery else { return }
        state.current = heartRate
        recovery = state
        let passed = t - state.startedAt
        if abs(passed - 60) < 0.5 { WKInterfaceDevice.current().play(.click) }
        if passed >= RecoveryState.length {
            WKInterfaceDevice.current().play(.success)
            finish()
        }
    }

    /// Окончательное завершение: закрыть сессию и отправить итог на iPhone.
    func finish() {
        guard isRunning else { return }
        timer?.invalidate()
        timer = nil
        metronomeTimer?.invalidate()
        metronomeTimer = nil
        now = Date()
        if let state = recovery {
            // Тест засчитывается, только если простояли хотя бы минуту.
            if elapsed - state.startedAt >= 60 {
                recoveryResult = state
                lastRecoveryDrop = state.drop
            }
        } else {
            finishedDuration = elapsed
        }
        recovery = nil
        sensors.stop()
        summary = runner
        let kcal = activeKcal()
        session?.end()
        session = nil
        isRunning = false
        sendToPhone(kcal: kcal)
    }

    private func activeKcal() -> Double? {
        let type = HKQuantityType(.activeEnergyBurned)
        guard let sum = builder?.statistics(for: type)?.sumQuantity() else { return nil }
        return sum.doubleValue(for: .kilocalorie())
    }

    /// Итог тренировки — в журнал на iPhone.
    private func sendToPhone(kcal: Double?) {
        guard let runner, let startDate else { return }
        // Пульс приходит примерно раз в несколько секунд; для журнала хватает точки в 5 секунд.
        var points: [HRPoint] = []
        var lastT = -10.0
        for point in hrSamples where point.t - lastT >= 5 {
            points.append(point)
            lastT = point.t
        }
        var summary = TreadmillSummary(
            uid: UUID().uuidString,
            title: runner.program.title,
            start: startDate,
            duration: finishedDuration > 0 ? finishedDuration : elapsed,
            hr: points,
            timeline: timeline,
            transitions: runner.log)
        summary.samples = samples
        summary.outdoor = outdoor
        summary.recoveryPeak = recoveryResult?.peak
        summary.recoveryDrop = recoveryResult?.drop
        summary.kcal = kcal
        summary.window = window
        guard let data = try? JSONEncoder().encode(summary) else { return }
        if !WatchLink.shared.sendFile(data, metadata: ["kind": "workout"]) {
            // Файл записать не удалось — отправляем без посекундной записи обычным путём.
            summary.samples = nil
            if let light = try? JSONEncoder().encode(summary) {
                WatchLink.shared.send(["kind": "workout", "data": light])
            }
        }
    }

    // MARK: - Живые данные для iPhone

    private func sendLive(at t: TimeInterval) {
        guard Int(t) % 2 == 0, let segment = runner?.currentSegment else { return }
        let bounds = corridor
        var payload: [String: Any] = [
            "kind": "live",
            "t": t,
            "segment": segment.name,
            "speed": speedKmh,
            "incline": incline,
            "low": bounds.low,
            "high": bounds.high,
            "outdoor": outdoor,
            "window": window,
        ]
        if let heartRate { payload["hr"] = heartRate }
        if let hrForecast { payload["forecast"] = hrForecast }
        if let hrTrend { payload["trend"] = hrTrend }
        if let cadence { payload["cadence"] = cadence }
        if let pace { payload["pace"] = pace }
        if let grade { payload["grade"] = grade }
        if let next = runner?.nextSegment(at: t) { payload["next"] = next.name }
        if let corridorHint { payload["hint"] = corridorHint }
        WatchLink.shared.sendLive(payload)
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    func workoutSession(_ workoutSession: HKWorkoutSession,
                        didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState,
                        date: Date) {
        if toState == .ended {
            builder?.endCollection(withEnd: date) { [weak self] _, _ in
                self?.builder?.finishWorkout { _, _ in }
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.lastError = error.localizedDescription }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(hrType),
              let stats = workoutBuilder.statistics(for: hrType),
              let quantity = stats.mostRecentQuantity() else { return }
        let bpm = quantity.doubleValue(for: HKUnit.count().unitDivided(by: HKUnit.minute()))
        DispatchQueue.main.async {
            self.heartRate = bpm
            if let s = self.startDate {
                self.hrSamples.append(HRPoint(t: Date().timeIntervalSince(s), bpm: bpm))
            }
        }
    }
}
