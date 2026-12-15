import Foundation
import UserNotifications

@MainActor
public final class NotificationHelper {
    public static let shared = NotificationHelper()
    private var didRequestAuth = false

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func syncExpiringSignatureNotifications(records: [SignedAppRecord]) {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()

        let freeRecords = records.filter { !$0.isPaidDev && $0.expiresAt > Date() }
        guard !freeRecords.isEmpty else {
            center.removeAllPendingNotificationRequests()
            return
        }

        if !didRequestAuth {
            didRequestAuth = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        center.removeAllPendingNotificationRequests()
        for rec in freeRecords {
            // Напоминание за 24 часа до истечения 7-дневной подписи (или через 10 секунд, если осталось <= 24 ч)
            let reminderDate = rec.expiresAt.addingTimeInterval(-86_400)
            let interval = max(10, reminderDate.timeIntervalSinceNow)

            let content = UNMutableNotificationContent()
            content.title = "Пора обновить подпись «\(rec.appName)»"
            content.body = rec.daysLeft <= 1
                ? "7-дневная подпись скоро истечёт. Откройте KOFFi → Установить файл, чтобы переподписать в 1 клик."
                : "До истечения 7-дневной подписи осталось меньше суток (\(rec.accountEmail))."
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let req = UNNotificationRequest(identifier: "koffi.sign.\(rec.id.uuidString)", content: content, trigger: trigger)
            center.add(req)
        }
    }
}
