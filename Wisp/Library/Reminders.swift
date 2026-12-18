import Foundation
import UserNotifications

struct Reminder: Sendable {
    let id: String
    let date: Date

    static func schedule(_ library: LibraryState, now: Date = .now) -> [Self] {
        guard library.preferences.reminders else { return [] }
        let calendar = Calendar.current
        var result = [Self]()
        for doc in library.documents where doc.deleted == nil && !doc.metadata.expirationNeedsConfirmation {
            guard let expiration = doc.metadata.expirationDate else { continue }
            for days in Set(doc.reminderDays ?? library.preferences.reminderDays) {
                guard (0...36500).contains(days), let day = calendar.date(byAdding: .day, value: -days, to: expiration),
                      let date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day), date > now else { continue }
                result.append(Self(id: "wisp-\(doc.id)-\(days)", date: date))
            }
        }
        return Array(result.sorted { $0.date < $1.date }.prefix(60))
    }
}

extension Library {
    func requestNotifications() async throws -> Bool {
        if fixture { return false }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func refreshReminders() {
        guard !fixture, phase == .open else { return }
        notifications?.cancel()
        let now = Date.now
        let requests = Reminder.schedule(state, now: now)
        nextReminderRefresh = requests.first?.date ?? .distantFuture
        notifications = Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let keep = Set(requests.map(\.id))
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter {
                $0.hasPrefix("wisp-") && !keep.contains($0)
            })
            guard !requests.isEmpty else { return }
            let authorization = await center.notificationSettings().authorizationStatus
            guard !Task.isCancelled else { return }
            if authorization == .notDetermined || authorization == .denied {
                notice = "Open Settings → Reminders to allow notifications on this device."
                return
            }
            for reminder in requests {
                if Task.isCancelled { return }
                let content = UNMutableNotificationContent()
                content.title = "Wisp"
                content.body = "Open your vault to check an upcoming date."
                content.sound = .default
                let date = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
                do { try await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)) }
                catch { notice = "Check notification permissions to receive reminders."; return }
            }
        }
    }
}
