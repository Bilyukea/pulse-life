import Foundation
import CoreMotion
import CoreLocation

/// Датчики движения на часах: шагомер (шаги, путь, каденс), барометр и GPS.
/// Значения читаются раз в секунду из `WorkoutManager.tick()`; все обновления приходят на главный поток.
final class MotionSensors: NSObject, CLLocationManagerDelegate {
    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    private let location = CLLocationManager()

    private(set) var steps: Int?
    private(set) var pedometerDistance: Double?
    /// Каденс по шагомеру, шагов в минуту (уже сглажен системой).
    private(set) var pedometerCadence: Double?
    /// Высота относительно старта, м.
    private(set) var relativeAltitude: Double?
    private(set) var lastFix: CLLocation?

    private var previousFix: CLLocation?
    private var gpsDistance = 0.0
    /// Путь по шагомеру в момент первой хорошей точки GPS: чтобы путь не прыгал при смене источника.
    private var gpsOffset = 0.0

    /// Путь от старта: GPS, как только появилась точка с хорошей точностью, до этого — шагомер.
    var distance: Double? {
        if previousFix != nil { return gpsOffset + gpsDistance }
        return pedometerDistance
    }

    func start(outdoor: Bool) {
        stop()
        steps = nil
        pedometerDistance = nil
        pedometerCadence = nil
        relativeAltitude = nil
        lastFix = nil
        previousFix = nil
        gpsDistance = 0
        gpsOffset = 0

        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] data, _ in
                guard let data else { return }
                let steps = data.numberOfSteps.intValue
                let distance = data.distance?.doubleValue
                let cadence = data.currentCadence?.doubleValue
                DispatchQueue.main.async {
                    self?.steps = steps
                    if let distance { self?.pedometerDistance = distance }
                    if let cadence { self?.pedometerCadence = cadence * 60 }
                }
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                self?.relativeAltitude = data.relativeAltitude.doubleValue
            }
        }
        if outdoor {
            location.delegate = self
            location.desiredAccuracy = kCLLocationAccuracyBest
            location.activityType = .fitness
            // Фоновые обновления разрешены только при объявленном режиме location, иначе система роняет приложение.
            let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
            if modes.contains("location") {
                location.allowsBackgroundLocationUpdates = true
            }
            location.requestWhenInUseAuthorization()
            location.startUpdatingLocation()
        }
    }

    func stop() {
        pedometer.stopUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        location.stopUpdatingLocation()
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for fix in locations where fix.horizontalAccuracy >= 0 {
            if fix.horizontalAccuracy <= 25 {
                if let previous = previousFix {
                    // Стоя на месте GPS «гуляет»: путь прибавляется только в движении.
                    if fix.speed < 0 || fix.speed >= 0.4 {
                        gpsDistance += fix.distance(from: previous)
                    }
                } else {
                    gpsOffset = pedometerDistance ?? 0
                }
                previousFix = fix
            }
            lastFix = fix
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
