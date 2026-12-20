import AppKit
import CoreGraphics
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
    @Environment(\.dismiss) private var dismiss
    @State private var relatedContext: MenuBarRelatedContext?

    private var screenAccessGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recall")
                    .font(.headline)
                Spacer()
                if let target = model.lastExternalTarget {
                    Text(target.appName)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(1)
                }
            }
            Text(RecallLocalization.text(model.state.privacy.screenCapturePaused ? "屏幕采集已暂停" : "本地优先的个人记忆"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)

            if let context = relatedContext {
                Button {
                    dismiss()
                    openWindow(id: "main")
                    model.openRelatedContext(context)
                    RecallAppDelegate.activateMainWindow()
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lightbulb.fill")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(RecallLocalization.both("找到 \(context.records.count) 条与当前窗口相关的记录", "\(context.records.count) past records match this window"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.text)
                            Text(context.appName + " · " + context.windowTitle)
                                .font(.caption2)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.top, 3)
                    }
                    .padding(9)
                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if !screenAccessGranted && !model.state.privacy.screenCapturePaused {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.warning)
                    Text(RecallLocalization.both("尚未授予屏幕录制权限", "Screen Recording not allowed"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.text)
                    Spacer(minLength: 4)
                    Button(RecallLocalization.both("去授权", "Allow")) {
                        dismiss()
                        model.requestScreenRecordingAccess()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                }
                .padding(8)
                .background(RecallPalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Divider()

            Button {
                guard let rule = model.state.rules.first(where: { $0.template == .manualMoment }) else { return }
                let target = model.lastExternalTarget
                dismiss()
                // Let the menu bar popover close before capturing so it never blocks the user's window.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    model.record(rule: rule, targetOverride: target, backgroundFeedback: true)
                }
            } label: {
                menuRow(
                    title: model.lastExternalTarget.map { RecallLocalization.both("记录：", "Record: ") + $0.appName } ?? RecallLocalization.text("记录此刻"),
                    shortcut: GlobalShortcutBinding.load("record", fallback: .record).label
                )
            }
            .buttonStyle(.plain)
            .disabled(model.state.privacy.screenCapturePaused || model.isRecording)

            Button {
                dismiss()
                openWindow(id: "main")
                model.showsTextEntry = true
                RecallAppDelegate.activateMainWindow()
            } label: {
                menuRow(title: RecallLocalization.both("快速记一句…", "Quick capture…"), shortcut: nil)
            }
            .buttonStyle(.plain)

            Button {
                let target = model.lastExternalTarget
                dismiss()
                model.saveFrontSelection(targetOverride: target, backgroundFeedback: true)
            } label: {
                menuRow(
                    title: RecallLocalization.both("保存选中文字", "Save selected text"),
                    shortcut: GlobalShortcutBinding.load("saveSelection", fallback: .saveSelection).label
                )
            }
            .buttonStyle(.plain)
            .disabled(model.state.privacy.screenCapturePaused || model.isRecording)

            Button {
                dismiss()
                model.saveClipboard(backgroundFeedback: true)
            } label: {
                menuRow(title: RecallLocalization.both("保存剪贴板文字", "Save clipboard text"), shortcut: nil)
            }
            .buttonStyle(.plain)
            .disabled(model.state.privacy.screenCapturePaused || model.isRecording)

            Divider()

            Button {
                dismiss()
                openWindow(id: "main")
                model.showLastTime()
                RecallAppDelegate.activateMainWindow()
            } label: {
                menuRow(
                    title: RecallLocalization.both("我上次怎么做的", "How did I do this last time"),
                    shortcut: GlobalShortcutBinding.load("lastTime", fallback: .lastTime).label
                )
            }
            .buttonStyle(.plain)

            Button {
                dismiss()
                openWindow(id: "main")
                model.showsGlobalSearch = true
                RecallAppDelegate.activateMainWindow()
            } label: {
                menuRow(
                    title: RecallLocalization.both("搜索记忆", "Search memory"),
                    shortcut: GlobalShortcutBinding.load("search", fallback: .search).label
                )
            }
            .buttonStyle(.plain)

            Button {
                var privacy = model.state.privacy
                privacy.screenCapturePaused.toggle()
                model.updatePrivacy(privacy)
            } label: {
                menuRow(title: RecallLocalization.text(model.state.privacy.screenCapturePaused ? "恢复屏幕采集" : "暂停屏幕采集"), shortcut: nil)
            }
            .buttonStyle(.plain)

            MenuBarReminderSection()

            Divider()

            Button {
                dismiss()
                openWindow(id: "main")
                DispatchQueue.main.async {
                    RecallAppDelegate.activateMainWindow()
                }
            } label: {
                menuRow(title: RecallLocalization.text("打开 Recall"), shortcut: nil)
            }
            .buttonStyle(.plain)

            Button {
                dismiss()
                openWindow(id: "main")
                model.showsMeetingPanel = true
                RecallAppDelegate.activateMainWindow()
            } label: {
                menuRow(title: RecallLocalization.both("会议记录", "Meeting moments"), shortcut: nil)
            }
            .buttonStyle(.plain)

            Divider()

            Button(RecallLocalization.text("退出 Recall")) { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)
        }
        .padding(14)
        .frame(width: 286)
        .onAppear {
            relatedContext = model.relatedMemoryContextForLastWindow()
        }
    }

    private func menuRow(title: String, shortcut: String?) -> some View {
        HStack {
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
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
