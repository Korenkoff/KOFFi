import Foundation
import UserNotifications

@MainActor
public final class NotificationHelper {
    public static let shared = NotificationHelper()
    private var didRequestAuth = false
    private let notifiedKey = "koffi.notifiedSignatureTimestamps"

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func syncExpiringSignatureNotifications(records: [SignedAppRecord]) {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        let now = Date()

        let freeRecords = records.filter { !$0.isPaidDev && $0.expiresAt > now }
        guard !freeRecords.isEmpty else {
            center.removeAllPendingNotificationRequests()
            return
        }

        if !didRequestAuth {
            didRequestAuth = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        var lastNotified = (UserDefaults.standard.dictionary(forKey: notifiedKey) as? [String: TimeInterval]) ?? [:]
        let activeIds = Set(freeRecords.map { $0.id.uuidString })
        lastNotified = lastNotified.filter { activeIds.contains($0.key) }

        center.removeAllPendingNotificationRequests()

        for rec in freeRecords {
            let recKey = rec.id.uuidString
            let remaining = rec.expiresAt.timeIntervalSince(now)

            // 1. Запланированное напоминание за 48 часов до истечения (совпадает с бейджем в боковом меню)
            let twoDaysBefore = remaining - 172_800
            if twoDaysBefore > 30 {
                let content = UNMutableNotificationContent()
                content.title = "Скоро истечёт подпись «\(rec.appName)»"
                content.body = "До истечения 7-дневной подписи осталось 2 дня (\(rec.accountEmail)). Откройте KOFFi → Установить файл для переподписи в 1 клик."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: twoDaysBefore, repeats: false)
                center.add(UNNotificationRequest(identifier: "koffi.sign.48h.\(recKey)", content: content, trigger: trigger))
            }

            // 2. Срочное напоминание за 18 часов до истечения (или разово, если осталось < 18 часов и ещё не напоминали за последние 12 часов)
            let urgentDelay = remaining - 64_800
            if urgentDelay > 30 {
                let content = UNMutableNotificationContent()
                content.title = "Пора обновить подпись «\(rec.appName)»"
                content.body = "7-дневная подпись истечёт меньше чем через сутки (\(rec.accountEmail))."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: urgentDelay, repeats: false)
                center.add(UNNotificationRequest(identifier: "koffi.sign.urgent.\(recKey)", content: content, trigger: trigger))
            } else {
                let prev = lastNotified[recKey] ?? 0
                if now.timeIntervalSince1970 - prev >= 43_200 {
                    lastNotified[recKey] = now.timeIntervalSince1970
                    let content = UNMutableNotificationContent()
                    content.title = "Пора обновить подпись «\(rec.appName)»"
                    content.body = "7-дневная подпись скоро истечёт. Откройте KOFFi → Установить файл, чтобы переподписать в 1 клик."
                    content.sound = .default
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
                    center.add(UNNotificationRequest(identifier: "koffi.sign.now.\(recKey)", content: content, trigger: trigger))
                }
            }
        }

        UserDefaults.standard.set(lastNotified, forKey: notifiedKey)
    }
}
