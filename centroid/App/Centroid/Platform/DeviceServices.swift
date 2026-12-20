import CentroidAppModel
import Foundation
import LocalAuthentication
import UserNotifications

/// Face ID, Touch ID or the device passcode.
struct DeviceAuthenticator: Authenticator {
    /// Whether the device has any owner authentication set up.
    static var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        // Without a passcode there is nothing to check against, so nothing can be protected.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return true }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// Date-based reminders as local notifications with generic text: no firearm names,
/// serials or places ever appear on the lock screen. If notifications are denied,
/// reminders still show in Today.
enum ReminderNotifications {
    static let body = "A maintenance reminder is due."

    @MainActor
    static func sync(_ app: AppModel) async {
        let center = UNUserNotificationCenter.current()
        let reminders = (try? app.store.reminders()) ?? []
        let now = Date()
        let pending = reminders.compactMap { (r: Reminder) -> (id: String, at: Date)? in
            guard case .date(let date) = r.basis else { return nil }
            switch r.state {
            case .active: return (r.id.description, date)
            case .snoozed(let until): return (r.id.description, max(date, until))
            case .acknowledged, .completed: return nil
            }
        }.filter { $0.at > now }
        center.removeAllPendingNotificationRequests()
        guard !pending.isEmpty else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        for item in pending {
            let content = UNMutableNotificationContent()
            content.title = "Centroid"
            content.body = body
            content.sound = .default
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.at)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "reminder-\(item.id)", content: content, trigger: trigger))
        }
    }

    /// Asks once, when the first dated reminder is created.
    static func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
}
