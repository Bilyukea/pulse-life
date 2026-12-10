import Foundation
import UserNotifications

/// Локальные напоминания: сон, вода, взвешивание.
enum NotificationService {
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func reschedule() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ours = requests.map(\.identifier).filter { $0.hasPrefix("pl.") }
            center.removePendingNotificationRequests(withIdentifiers: ours)

            if Prefs.bool(Prefs.bedtimeReminder) {
                let minutes = Prefs.int(Prefs.bedtimeMinutes, Prefs.defaultBedtime) - 30
                add(center, id: "pl.bedtime", title: "Скоро спать",
                    body: "Через 30 минут — время сна. Отложите экран, приглушите свет.",
                    hour: (minutes + 1440) % 1440 / 60, minute: (minutes + 1440) % 60)
            }
            if Prefs.bool(Prefs.waterReminder) {
                let step = max(1, Prefs.int(Prefs.waterReminderHours, Prefs.defaultWaterHours))
                for hour in stride(from: 10, through: 20, by: step) {
                    add(center, id: "pl.water.\(hour)", title: "Вода",
                        body: "Пора выпить стакан воды.", hour: hour, minute: 0)
                }
            }
            if Prefs.bool(Prefs.weighReminder) {
                let minutes = Prefs.int(Prefs.weighMinutes, Prefs.defaultWeighMinutes)
                add(center, id: "pl.weigh", title: "Взвешивание и замеры",
                    body: "Встаньте на весы и запишите талию — раз в неделю, утром натощак.",
                    hour: minutes / 60, minute: minutes % 60,
                    weekday: Prefs.int(Prefs.weighWeekday, Prefs.defaultWeighWeekday))
            }
        }
    }

    private static func add(_ center: UNUserNotificationCenter, id: String, title: String, body: String,
                            hour: Int, minute: Int, weekday: Int? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        components.weekday = weekday
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
