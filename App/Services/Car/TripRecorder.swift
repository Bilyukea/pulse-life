import Foundation
import CoreLocation
import SwiftData
import UserNotifications

/// Автоматическая запись поездок: адаптер OBD2 + GPS телефона.
///
/// Состояния:
/// - «стоянка» — ничего не опрашивается, GPS выключен;
/// - «ожидание» — адаптер только что подключился (или пользователь нажал «Начать поездку»):
///   несколько минут опрашиваем обороты; GPS включён и не даёт приложению уснуть в фоне;
/// - «запись» — двигатель работает: раз в секунду скорость, обороты, расход воздуха, трек GPS.
///
/// Поездка начинается, когда обороты больше нуля. Заканчивается, когда признаков движения
/// (обороты с адаптера или скорость по GPS) нет дольше заданного времени; короткие обрывы
/// связи внутри этого окна запись не разрывают.
@MainActor
final class TripRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = TripRecorder()

    enum Phase: String {
        case parked = "Стоянка"
        case armed = "Жду запуска двигателя"
        case recording = "Идёт запись поездки"
    }

    @Published private(set) var phase = Phase.parked
    /// Последние значения параметров с адаптера.
    @Published private(set) var live: [OBDPid: Double] = [:]
    @Published private(set) var tripStart: Date?
    @Published private(set) var obdMeters = 0.0
    @Published private(set) var gpsMeters = 0.0
    @Published private(set) var fuelLiters = 0.0
    /// Номера параметров, которые отдаёт машина; nil — ещё не спрашивали.
    @Published private(set) var supported: Set<Int>?
    @Published private(set) var locationAccess = CLAuthorizationStatus.notDetermined

    /// Открыта консоль команд: опрос приостановлен, чтобы ответы не перемешивались.
    var consoleActive = false

    private let link = OBDLink.shared
    private let location = CLLocationManager()
    private var loop: Task<Void, Never>?
    private var started = false
    private var wantsAlways = false

    private var armedUntil = Date.distantPast
    private var parkedAt = Date.distantPast
    private var lastMotion = Date.distantPast
    private var tick = 0

    private var lastSpeed: (at: Date, value: Double)?
    private var lastMaf: (at: Date, value: Double)?
    private var obdSeconds = 0.0
    private var maxSpeed = 0.0
    private var samples: [TripSample] = []
    private var track: [TripPoint] = []
    private var lastFix: CLLocation?
    private var lastTrackFix: CLLocation?
    private var startFix: CLLocation?

    private var endTimeout: TimeInterval {
        Double(max(1, Prefs.int(Prefs.carEndMinutes, Prefs.defaultCarEndMinutes))) * 60
    }

    // MARK: - Запуск

    /// Вызывается при старте приложения (в том числе когда систему разбудил адаптер).
    func start() {
        guard !started else { return }
        started = true
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.activityType = .automotiveNavigation
        location.pausesLocationUpdatesAutomatically = false
        locationAccess = location.authorizationStatus
        supported = Self.storedSupported
        link.onReady = { [weak self] in self?.arm() }
        link.onDisconnect = { [weak self] in self?.live = [:] }
        guard OBDLink.hasSavedAdapter else { return }
        link.activate()
        watchMovement()
        purgeOldSamples()
    }

    /// Запрос геопозиции «Всегда»: сначала «При использовании», затем система предложит «Всегда».
    func requestLocationAccess() {
        wantsAlways = true
        switch location.authorizationStatus {
        case .notDetermined: location.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: location.requestAlwaysAuthorization()
        default: break
        }
    }

    /// Начать ждать запуска двигателя: адаптер подключился, приложение открыли
    /// или сработала команда «Начать поездку».
    func arm(manual: Bool = false) {
        start()
        link.activate()
        guard phase == .parked else { return }
        phase = .armed
        armedUntil = Date().addingTimeInterval(manual ? 600 : 180)
        tick = 0
        startLocation()
        startLoop()
    }

    /// Приложение открыли: если адаптер на связи — проверяем, не заведена ли машина.
    func appBecameActive() {
        guard OBDLink.hasSavedAdapter else { return }
        start()
        if link.isReady { arm() }
    }

    /// Завершить вручную: поездка сохраняется сразу, ожидание отменяется.
    func stopNow() {
        if phase == .recording {
            lastMotion = Date()
            finish()
        } else {
            park()
        }
    }

    /// Адаптер заново настроен после консоли команд.
    func consoleClosed() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.link.isReady { _ = await self.link.initialize() }
            self.consoleActive = false
        }
    }

    // MARK: - Опрос

    private func startLoop() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase != .parked else { return }
                let began = Date()
                if self.link.isReady && !self.consoleActive { await self.poll() }
                self.evaluate()
                let spent = Date().timeIntervalSince(began)
                if spent < 1 {
                    try? await Task.sleep(nanoseconds: UInt64((1 - spent) * 1_000_000_000))
                }
            }
        }
    }

    private func read(_ pid: OBDPid) async -> Double? {
        guard let reply = try? await link.send("01" + pid.rawValue, timeout: 3) else { return nil }
        return ELM.value(reply, pid: pid)
    }

    private func isActive(_ pid: OBDPid) -> Bool {
        if pid.isRequired { return true }
        if Self.disabledPids.contains(pid.rawValue) { return false }
        return supported?.contains(pid.number) ?? false
    }

    private func poll() async {
        // Список поддерживаемых параметров: заодно это проверка, что зажигание включено.
        if supported == nil || live.isEmpty {
            guard let reply = try? await link.send("0100", timeout: 8),
                  !ELM.payloads(reply, pid: "00").isEmpty else { return }
            var numbers = ELM.supported(reply, base: 0x00)
            if numbers.contains(0x20), let more = try? await link.send("0120", timeout: 3) {
                numbers.formUnion(ELM.supported(more, base: 0x20))
            }
            supported = numbers
            Self.storedSupported = numbers
        }

        tick += 1
        let rpm = await read(.rpm)
        let speed = await read(.speed)
        var maf: Double?
        if isActive(.maf) { maf = await read(.maf) }
        var slow: (OBDPid, Double)?
        if tick % 10 == 1 {
            // Медленные параметры — по одному раз в десять секунд, по кругу.
            let pids = OBDPid.allCases.filter { !$0.isFast && isActive($0) }
            if !pids.isEmpty {
                let pid = pids[(tick / 10) % pids.count]
                if let value = await read(pid) { slow = (pid, value) }
            }
        }

        let now = Date()
        guard rpm != nil || speed != nil else {
            live = [:]   // машина не отвечает: зажигание выключено
            return
        }
        if let rpm { live[.rpm] = rpm }
        if let speed { live[.speed] = speed }
        if let maf { live[.maf] = maf }
        if let slow { live[slow.0] = slow.1 }

        let engineOn = (rpm ?? 0) > 0
        if engineOn { lastMotion = now }
        if phase == .armed && engineOn { begin(at: now) }
        guard phase == .recording, let tripStart else { return }

        if let speed {
            if let last = lastSpeed {
                let dt = now.timeIntervalSince(last.at)
                if dt > 0, dt <= 5 {
                    obdMeters += (speed + last.value) / 2 / 3.6 * dt
                    obdSeconds += dt
                }
            }
            lastSpeed = (now, speed)
            maxSpeed = max(maxSpeed, speed)
        }
        if let maf {
            if let last = lastMaf {
                let dt = now.timeIntervalSince(last.at)
                if dt > 0, dt <= 5 { fuelLiters += ELM.fuelLiters(maf: (maf + last.value) / 2, seconds: dt) }
            }
            lastMaf = (now, maf)
        }
        var sample = TripSample(t: now.timeIntervalSince(tripStart), speed: speed, rpm: rpm, maf: maf)
        if let slow {
            if slow.0 == .coolant { sample.coolant = slow.1 }
            if slow.0 == .fuelLevel { sample.fuelLevel = slow.1 }
        }
        samples.append(sample)
    }

    private func evaluate() {
        let now = Date()
        switch phase {
        case .armed:
            if now > armedUntil { park() }
        case .recording:
            if now.timeIntervalSince(lastMotion) > endTimeout { finish() }
        case .parked:
            break
        }
    }

    // MARK: - Поездка

    private func begin(at date: Date) {
        phase = .recording
        tripStart = date
        lastMotion = date
        obdMeters = 0
        obdSeconds = 0
        gpsMeters = 0
        fuelLiters = 0
        maxSpeed = 0
        lastSpeed = nil
        lastMaf = nil
        samples = []
        track = []
        lastTrackFix = nil
        startFix = nil
        if let fix = lastFix, date.timeIntervalSince(fix.timestamp) < 60 {
            startFix = fix
            lastTrackFix = fix
            track = [TripPoint(t: 0, lat: fix.coordinate.latitude, lon: fix.coordinate.longitude)]
        }
    }

    private func finish() {
        guard phase == .recording, let tripStart else { park(); return }
        let end = max(lastMotion, tripStart)
        let duration = end.timeIntervalSince(tripStart)
        let trip = Trip(start: tripStart, end: end)

        // Хвост после остановки (ожидание конца поездки) в маршрут и данные не идёт.
        let points = track.filter { $0.t <= duration + 5 }
        var gps = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            gps += CLLocation(latitude: a.lat, longitude: a.lon)
                .distance(from: CLLocation(latitude: b.lat, longitude: b.lon))
        }
        trip.track = points
        trip.samples = samples.filter { $0.t <= duration + 5 }
        trip.distanceGPS = points.count > 1 ? gps : nil
        trip.distanceOBD = obdSeconds > 0 ? obdMeters : nil
        trip.obdSeconds = obdSeconds
        trip.fuelLiters = fuelLiters > 0 ? fuelLiters : nil
        trip.maxSpeed = maxSpeed
        if let first = points.first {
            trip.startLat = first.lat
            trip.startLon = first.lon
        }
        if let last = points.last {
            trip.endLat = last.lat
            trip.endLon = last.lon
        }
        park()

        let minimum = Double(Prefs.int(Prefs.carMinDistance, Prefs.defaultCarMinDistance))
        guard trip.distance >= minimum else { return }
        let context = MainStore.shared.container.mainContext
        context.insert(trip)
        try? context.save()
        notify(trip)
        Task { @MainActor in await Self.resolvePlaces(trip) }
    }

    private func park() {
        phase = .parked
        parkedAt = Date()
        tripStart = nil
        live = [:]
        loop?.cancel()
        loop = nil
        location.stopUpdatingLocation()
    }

    /// Тихое уведомление с итогом поездки.
    private func notify(_ trip: Trip) {
        let content = UNMutableNotificationContent()
        content.title = "Поездка записана"
        var parts = ["\(trip.distanceKm.short) км", TripFormat.duration(trip.duration)]
        if let per100 = trip.litersPer100 { parts.append("≈\(per100.short) л/100 км") }
        content.body = parts.joined(separator: " · ")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "car.trip.\(trip.uid)", content: content, trigger: nil))
    }

    /// Адреса начала и конца поездки (нужен интернет; без него остаются пустыми).
    static func resolvePlaces(_ trip: Trip) async {
        let geocoder = CLGeocoder()
        func place(_ lat: Double?, _ lon: Double?) async -> String {
            guard let lat, let lon,
                  let mark = try? await geocoder.reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon)).first
            else { return "" }
            return [mark.thoroughfare, mark.locality].compactMap { $0 }.joined(separator: ", ")
        }
        let from = await place(trip.startLat, trip.startLon)
        let to = await place(trip.endLat, trip.endLon)
        if !from.isEmpty { trip.startPlace = from }
        if !to.isEmpty { trip.endPlace = to }
        try? MainStore.shared.container.mainContext.save()
    }

    // MARK: - Геопозиция

    private func startLocation() {
        let status = location.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return }
        location.allowsBackgroundLocationUpdates = true
        location.showsBackgroundLocationIndicator = true
        location.startUpdatingLocation()
    }

    /// Крупные перемещения телефона будят приложение: если адаптер на связи, а двигатель завели
    /// позже окна ожидания, поездка всё равно начнётся (без первых сотен метров).
    private func watchMovement() {
        if location.authorizationStatus == .authorizedAlways {
            location.startMonitoringSignificantLocationChanges()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        locationAccess = manager.authorizationStatus
        if wantsAlways, manager.authorizationStatus == .authorizedWhenInUse {
            wantsAlways = false
            manager.requestAlwaysAuthorization()
        }
        if OBDLink.hasSavedAdapter { watchMovement() }
        if phase != .parked { startLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for fix in locations where fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy <= 30 {
            lastFix = fix
            guard phase == .recording, let tripStart else { continue }
            // Адаптер может замолчать посреди дороги — движение по GPS тоже продлевает поездку.
            if fix.speed > 3 { lastMotion = Date() }
            if let previous = lastTrackFix {
                let step = fix.distance(from: previous)
                guard step >= 5 else { continue }
                gpsMeters += step
            }
            lastTrackFix = fix
            track.append(TripPoint(t: max(0, fix.timestamp.timeIntervalSince(tripStart)),
                                   lat: fix.coordinate.latitude, lon: fix.coordinate.longitude))
        }
        if phase == .parked, link.isReady, Date().timeIntervalSince(parkedAt) > 60 { arm() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    // MARK: - Хранение

    nonisolated static var disabledPids: Set<String> {
        Set((UserDefaults.standard.string(forKey: Prefs.carDisabledPids) ?? "")
            .split(separator: ",").map(String.init))
    }

    nonisolated static func setEnabled(_ pid: OBDPid, _ on: Bool) {
        var disabled = disabledPids
        if on { disabled.remove(pid.rawValue) } else { disabled.insert(pid.rawValue) }
        UserDefaults.standard.set(disabled.sorted().joined(separator: ","), forKey: Prefs.carDisabledPids)
    }

    private static var storedSupported: Set<Int>? {
        get {
            guard let text = UserDefaults.standard.string(forKey: Prefs.carSupportedPids), !text.isEmpty
            else { return nil }
            return Set(text.split(separator: ",").compactMap { Int($0) })
        }
        set {
            let text = (newValue ?? []).sorted().map(String.init).joined(separator: ",")
            UserDefaults.standard.set(text, forKey: Prefs.carSupportedPids)
        }
    }

    /// Посекундные данные адаптера хранятся ограниченное время; итоги и маршруты — без срока.
    private func purgeOldSamples() {
        let days = max(1, Prefs.int(Prefs.carRawDays, Prefs.defaultCarRawDays))
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let context = MainStore.shared.container.mainContext
        let old = (try? context.fetch(FetchDescriptor<Trip>(predicate: #Predicate { $0.end < cutoff }))) ?? []
        var changed = false
        for trip in old where trip.samplesData != nil {
            trip.samplesData = nil
            changed = true
        }
        if changed { try? context.save() }
    }
}

enum TripFormat {
    /// «47 мин», «1 ч 05 мин»
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) мин" : String(format: "%d ч %02d мин", minutes / 60, minutes % 60)
    }
}
