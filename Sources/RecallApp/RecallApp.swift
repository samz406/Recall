import AppKit
import RecallAppCore
import RecallKit
import SwiftUI

@main
struct RecallApp: App {
    @NSApplicationDelegateAdaptor(RecallAppDelegate.self) private var appDelegate
    @StateObject private var startup = RecallStartupController()

    var body: some Scene {
        Window("Recall", id: "main") {
            Group {
                if let model = startup.model { RecallRootView().environmentObject(model) }
                else if startup.failure == nil { LaunchView(startup: startup) }
                else { ArchiveRecoveryView(startup: startup) }
            }.recallColors().frame(minWidth: 980, minHeight: 680)
        }
        .defaultSize(width: 1180, height: 780)

        MenuBarExtra("Recall", systemImage: startup.model?.isRecording == true ? "circle.dotted.circle" : "brain.head.profile") {
            if let model = startup.model { MenuBarPanel().environmentObject(model).recallColors() }
            else if startup.failure == nil { Text(startup.phase) }
            else { Button(RecallLocalization.both("打开恢复页面", "Open recovery")) { RecallAppDelegate.activateMainWindow() } }
        }
        .menuBarExtraStyle(.window)

        Settings {
            Group {
                if let model = startup.model { RecallSettingsView().environmentObject(model) }
                else if startup.failure == nil { LaunchView(startup: startup) }
                else { ArchiveRecoveryView(startup: startup) }
            }.recallColors().frame(width: 620, height: 560)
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
