import RecallKit
import SwiftUI
import AppKit
import UserNotifications

@main
struct RecallApp: App {
    @NSApplicationDelegateAdaptor(RecallAppDelegate.self) private var appDelegate
    @StateObject private var startup = RecallStartupController(automatic: !CommandLine.arguments.contains("--layout-previews"))

    var body: some Scene {
        Window("Recall", id: "main") {
            if CommandLine.arguments.contains("--layout-previews") {
                // Each native probe owns its synthetic data and appearance. A late startup
                // transition in this unrelated window must not reset NSApp's test appearance.
                Color.clear
            } else {
                Group {
                    if let model = startup.model { RecallRootView().environmentObject(model) }
                    else if startup.failure == nil { LaunchView(startup: startup) }
                    else { ArchiveRecoveryView(startup: startup) }
                }.recallColors().frame(minWidth: 980, minHeight: 680)
            }
        }
        .defaultSize(width: 1180, height: 780)

        MenuBarExtra("Recall", systemImage: startup.model?.isRecording == true ? "circle.dotted.circle" : "brain.head.profile") {
            if let model = startup.model { MenuBarPanel().environmentObject(model).recallColors() }
            else if startup.failure == nil { Text(startup.phase) }
            else { Button(RecallLocalization.both("打开恢复页面", "Open recovery")) { RecallAppDelegate.activateMainWindow() } }
        }

        Settings {
            if CommandLine.arguments.contains("--layout-previews") {
                Color.clear
            } else {
                Group {
                    if let model = startup.model { RecallSettingsView().environmentObject(model) }
                    else if startup.failure == nil { LaunchView(startup: startup) }
                    else { ArchiveRecoveryView(startup: startup) }
                }.recallColors().frame(width: 620, height: 560)
            }
        }
    }
}

@MainActor
final class RecallAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--layout-previews") {
            UserDefaults.standard.set("zh-Hans", forKey: RecallLocalization.languageKey)
            Task { @MainActor in
                do { try await RecallLayoutPreviews.run(); exit(0) }
                catch { print("FAIL: layout previews: \(error)"); exit(1) }
            }
            return
        }
        RecallAppearance.load().applyToApplication()
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        DispatchQueue.main.async { Self.activateMainWindow() }
    }

    /// While Recall is the frontmost app, macOS ignores the System Settings alert style
    /// and shows only what this method requests. `.list` keeps it in Notification Center
    /// when a banner is easy to miss.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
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

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.activateMainWindow()
        return true
    }

    @MainActor
    static func activateMainWindow() {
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

private struct MenuBarPanel: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recall")
                .font(.headline)
            Text(RecallLocalization.text(model.state.privacy.screenCapturePaused ? "屏幕采集已暂停" : "本地优先的个人记忆"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            Divider()
            Button(RecallLocalization.text("记录此刻") + " " + GlobalShortcutBinding.load("record", fallback: .record).label) {
                if let rule = model.state.rules.first(where: { $0.template == .manualMoment }) {
                    model.record(rule: rule)
                }
            }
            .disabled(model.state.privacy.screenCapturePaused || model.isRecording)
            Button(RecallLocalization.both("保存选中文字", "Save selected text") + " " + GlobalShortcutBinding.load("saveSelection", fallback: .saveSelection).label) { model.saveFrontSelection() }
                .disabled(model.state.privacy.screenCapturePaused || model.isRecording)
            Button(RecallLocalization.both("保存剪贴板文字", "Save clipboard text")) { model.saveClipboard() }
                .disabled(model.state.privacy.screenCapturePaused || model.isRecording)
            Button(RecallLocalization.both("我上次怎么做的", "How did I do this last time") + " " + GlobalShortcutBinding.load("lastTime", fallback: .lastTime).label) { model.showLastTime() }
            Button(RecallLocalization.both("搜索记忆", "Search memory") + " " + GlobalShortcutBinding.load("search", fallback: .search).label) {
                openWindow(id: "main"); model.showsGlobalSearch = true; RecallAppDelegate.activateMainWindow()
            }
            Button(RecallLocalization.text(model.state.privacy.screenCapturePaused ? "恢复屏幕采集" : "暂停屏幕采集")) {
                var privacy = model.state.privacy
                privacy.screenCapturePaused.toggle()
                model.updatePrivacy(privacy)
            }
            MenuBarReminderSection()
            Button(RecallLocalization.text("打开 Recall")) {
                openWindow(id: "main")
                DispatchQueue.main.async {
                    RecallAppDelegate.activateMainWindow()
                }
            }
            Button(RecallLocalization.both("写一条记录", "Write a record")) { openWindow(id: "main"); model.showsTextEntry = true; RecallAppDelegate.activateMainWindow() }
            Button(RecallLocalization.both("会议记录", "Meeting moments")) { openWindow(id: "main"); model.showsMeetingPanel = true; RecallAppDelegate.activateMainWindow() }
            Divider()
            Button(RecallLocalization.text("退出 Recall")) { NSApplication.shared.terminate(nil) }
        }
        .padding()
        .frame(width: 250)
    }
}

/// Due and overdue reminders at a glance, with one-click completion. Reads only local state.
private struct MenuBarReminderSection: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = ReminderMenuSummary(reminders: model.state.reminders, now: context.date)
            if summary.overdue > 0 || summary.today > 0 {
                Divider()
                Text(RecallLocalization.both("提醒：今天 \(summary.today) 项" + (summary.overdue > 0 ? "，已逾期 \(summary.overdue) 项" : ""),
                                             "Reminders: \(summary.today) today" + (summary.overdue > 0 ? ", \(summary.overdue) overdue" : "")))
                    .font(.caption).foregroundStyle(summary.overdue > 0 ? RecallPalette.danger : RecallPalette.secondary)
                ForEach(summary.upcoming) { reminder in
                    HStack(spacing: 6) {
                        Button {
                            model.destination = .reminder(reminder.id)
                            NotificationCenter.default.post(name: .recallOpenReminders, object: nil)
                            openWindow(id: "main"); RecallAppDelegate.activateMainWindow()
                        } label: {
                            Text(reminder.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        if let due = ReminderTimeline.effectiveDueAt(reminder) {
                            Text(due.formatted(date: .omitted, time: .shortened)).font(.caption)
                                .foregroundStyle(due < context.date ? RecallPalette.danger : RecallPalette.secondary)
                        }
                        Button { model.completeReminder(reminder) } label: { Image(systemName: "checkmark.circle") }
                            .buttonStyle(.plain).help(RecallLocalization.both("标记完成", "Mark complete"))
                    }.font(.callout)
                }
                Divider()
            }
        }
    }
}

struct ReminderMenuSummary {
    let overdue: Int
    let today: Int
    let upcoming: [ReminderCandidate]
    init(reminders: [ReminderCandidate], now: Date, calendar: Calendar = .current) {
        let active = reminders.filter(\.status.needsNotification)
        overdue = active.filter { ReminderTimeline.isOverdue($0, now: now) }.count
        let todayRows = active.filter { reminder in
            guard let due = ReminderTimeline.effectiveDueAt(reminder) else { return false }
            return due < now || calendar.isDate(due, inSameDayAs: now)
        }.sorted { (ReminderTimeline.effectiveDueAt($0) ?? .distantFuture) < (ReminderTimeline.effectiveDueAt($1) ?? .distantFuture) }
        today = todayRows.count - overdue
        upcoming = Array(todayRows.prefix(3))
    }
}
