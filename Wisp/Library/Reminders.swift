import Foundation
import UserNotifications

struct Reminder: Sendable {
    let id: String
    let date: Date

    static func schedule(_ library: LibraryState, now: Date = .now) -> [Self] {
        guard library.preferences.reminders else { return [] }
        let calendar = Calendar.current
        var result = [Self]()
        for doc in library.active where !doc.metadata.expirationNeedsConfirmation {
            guard let expiration = doc.metadata.expirationDate else { continue }
            for days in Set(doc.reminderDays ?? library.preferences.reminderDays) {
                guard let day = calendar.date(byAdding: .day, value: -days, to: expiration),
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
        let requests = Reminder.schedule(state)
        notifications = Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let keep = Set(requests.map(\.id))
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { !keep.contains($0) })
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
