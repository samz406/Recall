import AppKit
import RecallKit
import UserNotifications

@MainActor
package final class RecallAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    package override init() {
        super.init()
    }

    package func applicationDidFinishLaunching(_ notification: Notification) {
        RecallAppearance.load().applyToApplication()
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        DispatchQueue.main.async { Self.activateMainWindow() }
    }

    /// While Recall is the frontmost app, macOS ignores the System Settings alert style
    /// and shows only what this method requests. `.list` keeps it in Notification Center
    /// when a banner is easy to miss.
    package nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    package nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let reminderID = response.notification.request.content.userInfo["reminderID"] as? String
        let weeklyReportID = response.notification.request.content.userInfo["weeklyReportID"] as? String
        let dailySummaryID = response.notification.request.content.userInfo["dailySummaryID"] as? String
        let action = response.actionIdentifier
        completionHandler()
        // Complete and snooze buttons are handled in the background; only opening the notification
        // brings Recall forward and reveals the exact reminder.
        let opensApp = action == UNNotificationDefaultActionIdentifier || reminderID == nil
        DispatchQueue.main.async {
            if let reminderID {
                NotificationCenter.default.post(
                    name: .recallReminderAction,
                    object: nil,
                    userInfo: ["reminderID": reminderID, "action": action]
                )
                if opensApp { NotificationCenter.default.post(name: .recallOpenReminders, object: nil) }
            }
            if let weeklyReportID {
                NotificationCenter.default.post(name: .recallOpenWeeklyReview, object: nil, userInfo: ["weeklyReportID": weeklyReportID])
            }
            if let dailySummaryID {
                NotificationCenter.default.post(name: .recallOpenDailyReview, object: nil, userInfo: ["dailySummaryID": dailySummaryID])
            }
            if opensApp { Self.activateMainWindow() }
        }
    }

    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.activateMainWindow()
        return true
    }

    @MainActor
    package static func activateMainWindow() {
        NSApp.setActivationPolicy(.regular)
        let runningApp = NSRunningApplication.current
        runningApp.activate(options: [.activateAllWindows])
        NSApp.activate()
        // WindowGroup 会在启动后的一个 run loop 内创建窗口，因此再次前置以避免窗口可见但不接收键盘事件。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            runningApp.activate(options: [.activateAllWindows])
            let mainWindow = NSApp.windows.first { window in
                window.canBecomeKey && window.styleMask.contains(.titled) && window.title.contains("Recall") && !(window is NSPanel)
            } ?? NSApp.windows.first { $0.canBecomeKey && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            if mainWindow?.isMiniaturized == true {
                mainWindow?.deminiaturize(nil)
            }
            mainWindow?.orderFrontRegardless()
            mainWindow?.makeKeyAndOrderFront(nil)
        }
    }
}
