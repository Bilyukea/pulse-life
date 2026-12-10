import Foundation
import HealthKit
import WatchKit
import Combine

/// Тренировка на часах: HealthKit‑сессия (пульс) + ход программы дорожки.
final class WorkoutManager: NSObject, ObservableObject {
    let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    var timer: Timer?
    /// Режим дорожки по ходу тренировки — для графика в журнале.
    private var timeline: [TimelinePoint] = []
    private var outOfCorridorSince: TimeInterval?
    private var lastCorridorBuzz: TimeInterval = -100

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

    var elapsed: TimeInterval {
        guard let startDate else { return 0 }
        return now.timeIntervalSince(startDate)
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

    func start(program: TreadmillProgram, settings: EngineSettings) {
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = .indoor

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
        recordMode(at: 0)
        isRunning = true

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func tick() {
        guard var r = runner else { return }
        now = Date()
        let t = elapsed
        let event = r.update(at: t, heartRate: heartRate)
        runner = r
        handle(event)
        // Пока переход не подтверждён — напоминаем вибрацией каждые 5 секунд.
        if r.pending != nil, event == .none, Int(t) % 5 == 0 {
            WKInterfaceDevice.current().play(.notification)
        }
        checkCorridor(at: t)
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
            hint = "Выше \(high): сбавь скорость или наклон"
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

    private func recordMode(at t: TimeInterval) {
        guard let segment = runner?.currentSegment else { return }
        timeline.append(TimelinePoint(t: t, speed: segment.speed, incline: segment.incline, name: segment.name))
    }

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

    func end() {
        timer?.invalidate()
        timer = nil
        now = Date()
        summary = runner
        session?.end()
        session = nil
        isRunning = false
        sendToPhone()
    }

    /// Итог тренировки — в журнал на iPhone.
    private func sendToPhone() {
        guard let runner, let startDate else { return }
        // Пульс приходит примерно раз в несколько секунд; для журнала хватает точки в 5 секунд.
        var samples: [HRPoint] = []
        var lastT = -10.0
        for point in hrSamples where point.t - lastT >= 5 {
            samples.append(point)
            lastT = point.t
        }
        let summary = TreadmillSummary(
            uid: UUID().uuidString,
            title: runner.program.title,
            start: startDate,
            duration: elapsed,
            hr: samples,
            timeline: timeline,
            transitions: runner.log)
        if let data = try? JSONEncoder().encode(summary) {
            WatchLink.shared.send(["kind": "workout", "data": data])
        }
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
