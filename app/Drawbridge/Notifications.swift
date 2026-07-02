import Foundation
import UserNotifications

enum Notifications {
    static func requestAuth() {
        // UNUserNotificationCenter traps outside a real .app bundle (bare `swift run`).
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Posts the captive-portal notification with a manual pause action.
    /// The app's UNUserNotificationCenterDelegate maps PAUSE_10 → onPause().
    static func captivePortalDetected(onPause: @escaping () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "疑似登录页网络"
        content.body = "Drawbridge 可能挡住登录页。需要的话可临时暂停拦截。"
        content.categoryIdentifier = "CAPTIVE"
        let pause = UNNotificationAction(identifier: "PAUSE_10", title: "暂停 10 分钟", options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "CAPTIVE", actions: [pause], intentIdentifiers: [], options: [])
        ])
        let req = UNNotificationRequest(identifier: "captive-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
        Self.pauseHandler = onPause
    }

    /// Retained handler invoked by the delegate when PAUSE_10 is tapped.
    static var pauseHandler: (() -> Void)?
}
