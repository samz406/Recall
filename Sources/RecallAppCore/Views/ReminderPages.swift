import RecallKit
import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RemindersView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var reminderBeingScheduled: ReminderCandidate?
    @State private var reminderShowingSources: ReminderCandidate?
    @State private var isCreatingReminder = false
    @State private var isConfirmingDismissAll = false
    @State private var reminderTab = 0
    @State private var proposedPage = 1
    @State private var scheduledPage = 1
    @State private var creationResult: ReminderCreationResult?
    @State private var highlightedReminderID: UUID?
    @State private var lists: ReminderPageLists?
    @State private var isConfirmingAddAll = false
    @State private var remindingAgain: ReminderCandidate?
    @State private var scheduledLimit = 20
    @State private var proposedLimit = 20
    private let pageSize = 20

    // Filtered and sorted once per reminder change instead of on every property access;
    // falls back synchronously on the very first frame before onAppear caches it so switching tabs never flashes empty.
    private var currentLists: ReminderPageLists {
        lists ?? ReminderPageLists(model.state.reminders, captures: model.state.captures)
    }
    private var proposed: [ReminderCandidate] { currentLists.proposed }
    private var scheduled: [ReminderCandidate] { currentLists.active }

    let previewHistoryHover: Bool
    init(initialTab: Int = 0, previewHistoryHover: Bool = false) {
        _reminderTab = State(initialValue: initialTab); self.previewHistoryHover = previewHistoryHover
    }

    private var isDiscovering: Bool {
        if case .searching = model.reminderDiscoveryStatus { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            reminderTabBar
            Divider()
            if reminderTab == 0 && model.reminderNotificationsAllowed == false && scheduled.contains(where: \.status.needsNotification) {
                HStack(spacing: 10) {
                    Image(systemName: "bell.slash")
                    Text(RecallLocalization.both("通知未打开，或提醒样式是「无」，已设时间的待办到点不会弹出。", "Notifications are off, or the alert style is None, so timed reminders won't pop up."))
                        .font(.callout)
                    Spacer(minLength: 8)
                    Button(RecallLocalization.both("去系统设置", "Open System Settings")) { model.openNotificationSettings() }
                }.foregroundStyle(RecallPalette.warning)
                    .padding(14).background(RecallPalette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 24).padding(.top, 12)
            }
            if let result = creationResult {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: result.notificationIssue == nil ? "checkmark.circle" : "info.circle")
                    Text(result.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { creationResult = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel(RecallLocalization.text("关闭"))
                }.foregroundStyle(result.notificationIssue == nil ? RecallPalette.accent : RecallPalette.warning)
                    .padding(14).background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 24).padding(.top, 12)
            }
            if reminderTab == 2 {
                ReminderHistoryView(previewHover: previewHistoryHover, showSources: { reminderShowingSources = $0 }, remindAgain: { remindingAgain = $0 })
            } else {
            ScrollViewReader { proxy in
            ScrollView {
            VStack(spacing: 20) {
                if (reminderTab == 0 && scheduled.isEmpty) || (reminderTab == 1 && proposed.isEmpty) {
                    emptyState
                } else { reminderLists }

            }
            .frame(maxWidth: 1_100)
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
            .task(id: highlightedReminderID) {
                guard let id = highlightedReminderID else { return }
                await Task.yield()
                proxy.scrollTo(id, anchor: .center)
            }
            }
            reminderDiscoveryFeedback.padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RecallPalette.background)
        .onAppear { lists = ReminderPageLists(model.state.reminders, captures: model.state.captures); openRequestedReminder() }
        .onChange(of: model.state.reminders) { _, reminders in lists = ReminderPageLists(reminders, captures: model.state.captures) }
        .onChange(of: model.navigationRevision) { _, _ in openRequestedReminder() }
        .sheet(item: $reminderBeingScheduled) { reminder in
            ReminderScheduleSheet(
                reminder: reminder,
                preferredHour: model.state.reminderLearningProfile.preferredHour
            ) { dueAt, recurrence in
                model.approveReminder(reminder, dueAt: dueAt, recurrence: recurrence)
            }
        }
        .sheet(isPresented: $isCreatingReminder) {
            NewReminderSheet(
                preferredHour: model.state.reminderLearningProfile.preferredHour,
                notificationsAllowed: model.reminderNotificationsAllowed,
                openNotificationSettings: { model.openNotificationSettings() }
            ) { title, detail, dueAt, recurrence in
                let result: ReminderCreationResult
                if let dueAt {
                    result = try await model.createReminder(title: title, detail: detail, dueAt: dueAt, recurrence: recurrence)
                } else {
                    result = try await model.createPlannedTask(title: title, detail: detail)
                }
                creationResult = result
                model.destination = .reminder(result.reminder.id)
                openRequestedReminder()
            }
        }
        .sheet(item: $remindingAgain) { reminder in
            ReminderScheduleSheet(reminder: reminder, preferredHour: model.state.reminderLearningProfile.preferredHour) { dueAt, recurrence in
                Task { @MainActor in
                    do {
                        let result = try await model.createReminder(title: reminder.title, detail: reminder.detail, dueAt: dueAt, recurrence: recurrence)
                        creationResult = result
                        model.destination = .reminder(result.reminder.id)
                        openRequestedReminder()
                    } catch {
                        model.noticeMessage = error.localizedDescription
                    }
                }
            }
        }
        .sheet(item: $reminderShowingSources) { reminder in
            ReminderSourceSheet(
                reminder: reminder,
                captures: model.state.captures.filter { reminder.sourceCaptureIDs.contains($0.id) }
            )
        }
        .onChange(of: proposed.count) { _, count in proposedPage = clampedPage(proposedPage, itemCount: count) }
        .onChange(of: scheduled.count) { _, count in scheduledPage = clampedPage(scheduledPage, itemCount: count) }
        .confirmationDialog(
            RecallLocalization.both("忽略全部待确认待办？", "Dismiss all suggested to-dos?"),
            isPresented: $isConfirmingDismissAll,
            titleVisibility: .visible
        ) {
            Button(RecallLocalization.both("忽略 \(proposed.count) 项待办", "Dismiss \(proposed.count) items"), role: .destructive) {
                model.dismissAllProposedReminders()
            }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: {
            Text(RecallLocalization.both("这些候选会标记为已忽略，不会影响已确认的待办或已安排的系统通知。", "These suggestions will be marked dismissed without affecting confirmed to-dos or scheduled notifications."))
        }
        .confirmationDialog(RecallLocalization.both("确认全部 \(proposed.count) 项为待办？", "Confirm all \(proposed.count) as to-dos?"), isPresented: $isConfirmingAddAll, titleVisibility: .visible) {
            Button(RecallLocalization.both("全部确认（\(proposed.count)）", "Confirm all (\(proposed.count))")) { model.confirmAllProposedForToday() }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: {
            Text(RecallLocalization.both("这些事项会进入「待处理」，不会弹出系统通知；需要时可随时开启定时提醒。", "They move to Pending without system notifications. Turn on a reminder time later if you want an alert."))
        }
    }

    private var showsPageActions: Bool { true }

    private var completedCount: Int {
        model.state.reminders.reduce(0) { $0 + ($1.status == .completed ? 1 : 0) }
    }

    private var lastScanText: String? {
        guard let last = model.state.reminderDiscoveryCheckpoint.lastRunAt else { return nil }
        let sameDay = Calendar.current.isDateInToday(last)
        let stamp = last.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        return RecallLocalization.both("上次扫描 \(stamp)", "Last scan \(stamp)")
    }

    private func reminderTabButton(_ title: String, count: Int, tab: Int, badge: Bool = false) -> some View {
        let selected = reminderTab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                reminderTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Text(RecallLocalization.text(title))
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? RecallPalette.text : RecallPalette.secondary)
                if badge && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(RecallPalette.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RecallPalette.accent, in: Capsule())
                } else if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: selected ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(
                selected ? RecallPalette.surface : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue("\(count)")
    }
    private func openRequestedReminder() {
        if case .reminder(let id) = model.destination,
           let location = ReminderListLocation(id: id, reminders: model.state.reminders, pageSize: pageSize) {
            highlightedReminderID = id
            reminderTab = location.tab
            if location.tab == 1 {
                proposedPage = location.page
                proposedLimit = max(proposedLimit, location.page * pageSize)
            }
            if location.tab == 0 {
                scheduledPage = location.page
                scheduledLimit = max(scheduledLimit, location.page * pageSize)
            }
        }
    }
    private var reminderTabBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 3) {
                reminderTabButton("待处理", count: scheduled.count, tab: 0)
                reminderTabButton("待确认", count: proposed.count, tab: 1, badge: true)
                reminderTabButton("历史", count: currentLists.historyRows, tab: 2)
            }
            .padding(3)
            .background(RecallPalette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(RecallPalette.border.opacity(0.8), lineWidth: 1))
            Spacer(minLength: 12)
            headerActions
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 24)
        .padding(.vertical, 4)
    }

    private var headerActions: some View {
        HStack(spacing: 10) {
            discoverButton(prominent: false)
            newReminderButton(prominent: true)
            Menu {
                Toggle(RecallLocalization.text("从每日回顾自动识别待办"), isOn: Binding(get: { model.state.reminderLearningProfile.reviewDiscoveryEnabled != false }, set: { value in model.setReviewReminderDiscovery(value) }))
                Text(RecallLocalization.text("只复用已有回顾，确认后才会加入待处理；设了时间才会弹出通知。"))
            } label: { Image(systemName: "slider.horizontal.3").accessibilityLabel(RecallLocalization.text("待办发现设置")) }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .controlSize(.regular)
    }

    private var emptyState: some View {
        let pending = reminderTab == 0
        let finished = pending && currentLists.historyRows > 0
        let title = pending
            ? (finished
               ? RecallLocalization.both("待办都处理完了", "All to-dos are done")
               : RecallLocalization.both("没有待处理的待办", "No pending to-dos"))
            : RecallLocalization.both("没有待确认的待办", "Nothing to confirm")
        let detail = pending
            ? (finished
               ? (completedCount > 0
                  ? RecallLocalization.both("已完成 \(completedCount) 条。", "\(completedCount) completed.")
                  : RecallLocalization.both("处理过的待办都在历史里。", "Handled to-dos are in History."))
               : RecallLocalization.both("确认过的待办会出现在这里，也可以直接新建；需要时再开启定时提醒。", "Confirmed to-dos show up here, or create one directly. Turn on timed alerts only when needed."))
            : RecallLocalization.both("每日回顾中识别出的待办会先放在这里等你确认。也可以点「发现待办」，手动扫描最近的记录。", "Actions found in Daily Review wait here for you to confirm. You can also choose Find actions to scan recent records.")
        let symbol = pending ? (finished ? "checkmark.circle" : "checklist") : "tray"
        let flowIndex = pending ? (finished ? 3 : 2) : 1
        return VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 38, weight: .light)).foregroundStyle(RecallPalette.accent)
            Text(title).font(.headline)
            Text(detail)
                .font(.callout).foregroundStyle(RecallPalette.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            ReminderFlowHint(active: flowIndex)
            HStack(spacing: 12) {
                if pending {
                    newReminderButton(prominent: true)
                    if !proposed.isEmpty {
                        Button(RecallLocalization.both("去看待确认（\(proposed.count)）", "To confirm (\(proposed.count))")) { reminderTab = 1 }
                            .buttonStyle(.bordered)
                    } else {
                        discoverButton(prominent: false)
                    }
                    if finished {
                        Button(RecallLocalization.both("查看历史", "View history")) { reminderTab = 2 }.buttonStyle(.bordered)
                    }
                } else {
                    discoverButton(prominent: true)
                    newReminderButton(prominent: false)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 360)
    }

    @ViewBuilder private func newReminderButton(prominent: Bool) -> some View {
        if prominent {
            Button { isCreatingReminder = true } label: {
                Label(RecallLocalization.text("新建待办"), systemImage: "plus")
            }.buttonStyle(ReminderProminentButtonStyle())
        } else {
            Button { isCreatingReminder = true } label: {
                Label(RecallLocalization.text("新建待办"), systemImage: "plus")
            }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func discoverButton(prominent: Bool) -> some View {
        Group {
            if prominent {
                Button { model.proposeReminders() } label: { discoverLabel(onAccent: true) }
                    .buttonStyle(ReminderProminentButtonStyle())
            } else {
                Button { model.proposeReminders() } label: { discoverLabel(onAccent: false) }
                    .buttonStyle(.bordered)
            }
        }
        .disabled(isDiscovering)
        .help(discoverHelp)
    }

    private func discoverLabel(onAccent: Bool) -> some View {
        HStack(spacing: 6) {
            if isDiscovering { ProgressView().controlSize(.small).tint(onAccent ? RecallPalette.onAccent : RecallPalette.accent) }
            Text(RecallLocalization.text(isDiscovering ? "正在发现…" : "发现待办"))
        }
    }

    private var discoverHelp: String {
        var text = RecallLocalization.both("扫描最近的记录，找出可以确认的待办。", "Scan recent records for actions to confirm.")
        if let lastScanText { text += " " + lastScanText }
        return text
    }

    private var reminderDiscoveryFeedback: some View {
        ReminderDiscoveryStatusView()
    }

    @ViewBuilder
    private var reminderLists: some View {
        VStack(alignment: .leading, spacing: 22) {
            if reminderTab == 0 && !scheduled.isEmpty {
                // Re-evaluated every minute so rows turn overdue while the page stays open.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                let now = context.date
                let overdue = scheduled.filter { ReminderTimeline.isOverdue($0, now: now) }
                let dueToday = scheduled.filter { ReminderTimeline.effectiveDueAt($0).map { $0 >= now && Calendar.current.isDate($0, inSameDayAs: now) } == true }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(overdue.isEmpty && dueToday.isEmpty ? "接下来" : "现在需要处理")
                            .font(.title3.weight(.semibold))
                        Text("\(scheduled.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(overdue.isEmpty ? RecallPalette.accent : RecallPalette.danger)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background((overdue.isEmpty ? RecallPalette.accent : RecallPalette.danger).opacity(0.12), in: Capsule())
                        Spacer()
                        if !overdue.isEmpty {
                            Label("\(overdue.count) 项已逾期", systemImage: "exclamationmark.circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.danger)
                        }
                    }
                    let rows = Array(scheduled.prefix(scheduledLimit))
                    let showsGroupHeaders = Set(rows.map { timeGroup($0, now: now) }).count > 1
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, reminder in
                        if showsGroupHeaders, index == 0 || timeGroup(rows[index - 1], now: now) != timeGroup(reminder, now: now) {
                            Text(RecallLocalization.text(timeGroup(reminder, now: now))).font(.subheadline.weight(.semibold)).foregroundStyle(RecallPalette.secondary).padding(.top, 6)
                        }
                        reminderCard(reminder, deliveryState: model.reminderDeliveryStates[reminder.id], now: now)
                    }
                    if scheduled.count > scheduledLimit {
                        Button(RecallLocalization.both("展开其余 \(scheduled.count - scheduledLimit) 条", "Show \(scheduled.count - scheduledLimit) more")) {
                            scheduledLimit += 20
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.top, 4)
                    }
                    if scheduled.count < 3 {
                        shortListHint
                    }
                }
                }
            }
            if reminderTab == 1 && !proposed.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(RecallLocalization.text("待你确认"))
                                    .font(.title3.weight(.semibold))
                                Text("\(proposed.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RecallPalette.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(RecallPalette.selected, in: Capsule())
                            }
                            Text(RecallLocalization.both("确认后进入「待处理」；需要到点通知可再点「定时提醒」。", "Confirmed items move to Pending. Set a reminder time only when you want an alert."))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer()
                        if proposed.count >= 2 {
                            Button(RecallLocalization.both("全部确认待办", "Confirm all")) { isConfirmingAddAll = true }
                                .buttonStyle(.bordered)
                            Button(RecallLocalization.text("全部忽略"), role: .destructive) {
                                isConfirmingDismissAll = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    ForEach(Array(proposed.prefix(proposedLimit))) { reminder in
                        reminderCard(reminder, deliveryState: nil, now: .now)
                    }
                    if proposed.count > proposedLimit {
                        Button(RecallLocalization.both("展开其余 \(proposed.count - proposedLimit) 条", "Show \(proposed.count - proposedLimit) more")) {
                            proposedLimit += 20
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.top, 4)
                    }
                }
            }

        }
    }

    /// A one-item list leaves a lot of empty canvas; give it a light next step
    /// instead of a blank page.
    private var shortListHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass")
            Text(RecallLocalization.both("每日回顾识别出的明确待办会先进入「待确认」，确认后出现在这里。", "Actions found in daily reviews appear in To confirm first, then move here once confirmed."))
            Button(RecallLocalization.text("发现待办")) { model.proposeReminders() }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.accent)
                .disabled(isDiscovering)
        }
        .font(.caption)
        .foregroundStyle(RecallPalette.secondary)
        .padding(.top, 6)
    }

    private func timeGroup(_ reminder: ReminderCandidate, now: Date) -> String {
        if let day = reminder.plannedForDay, reminder.status == .planned { return day.sortKey == LocalDay().sortKey ? "今天" : (day.sortKey < LocalDay().sortKey ? "此前安排" : "未定时间") }
        guard let due = ReminderTimeline.effectiveDueAt(reminder) else { return "未定时间" }
        if due < now { return "已逾期" }
        return Calendar.current.isDate(due, inSameDayAs: now) ? "今天" : "以后"
    }
    private func reminderCard(_ reminder: ReminderCandidate, deliveryState: ReminderDeliveryState?, now: Date) -> some View {
        ReminderCandidateCard(
            reminder: reminder,
            deliveryState: deliveryState,
            now: now,
            schedule: { reminderBeingScheduled = reminder },
            complete: { model.completeReminder(reminder) },
            snooze: { date in model.snoozeReminder(reminder, until: date) },
            dismiss: { model.dismissReminder(reminder) },
            remove: { model.removeReminder(reminder) },
            viewSources: { reminderShowingSources = reminder },
            preferredHour: model.state.reminderLearningProfile.preferredHour
        )
        .id(reminder.id)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(highlightedReminderID == reminder.id ? RecallPalette.accent : .clear, lineWidth: 1.5))
    }

    private func paged<T>(_ items: [T], page: Int) -> [T] {
        let start = min(max(page - 1, 0) * pageSize, items.count)
        let end = min(start + pageSize, items.count)
        return Array(items[start..<end])
    }

    private func clampedPage(_ page: Int, itemCount: Int) -> Int {
        min(max(page, 1), max(1, Int(ceil(Double(itemCount) / Double(pageSize)))))
    }
}

private struct ReminderPagination: View {
    @Binding var page: Int
    let itemCount: Int
    let pageSize: Int

    private var pageCount: Int {
        max(1, Int(ceil(Double(itemCount) / Double(pageSize))))
    }

    var body: some View {
        if pageCount > 1 {
            HStack(spacing: 10) {
                Spacer()
                Button(RecallLocalization.text("上一页")) { page = max(1, page - 1) }
                    .disabled(page <= 1)
                Text("\(page) / \(pageCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(RecallPalette.secondary)
                Button(RecallLocalization.text("下一页")) { page = min(pageCount, page + 1) }
                    .disabled(page >= pageCount)
            }
            .buttonStyle(.bordered)
        }
    }
}

struct ReminderScheduleSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminder: ReminderCandidate
    let preferredHour: Int
    let onConfirm: (Date, ReminderRecurrence) -> Void
    @State private var selectedDate: Date
    @State private var recurrence: ReminderRecurrence

    init(reminder: ReminderCandidate, preferredHour: Int, onConfirm: @escaping (Date, ReminderRecurrence) -> Void) {
        self.reminder = reminder
        self.preferredHour = preferredHour
        self.onConfirm = onConfirm
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now.addingTimeInterval(24 * 60 * 60)
        let fallback = calendar.date(bySettingHour: preferredHour, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        let earliest = Date.now.addingTimeInterval(60)
        _selectedDate = State(initialValue: max(reminder.dueAt ?? fallback, earliest))
        _recurrence = State(initialValue: reminder.recurrence)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(reminder.status == .scheduled || reminder.status == .snoozed ? RecallLocalization.both("修改提醒时间", "Edit reminder time") : RecallLocalization.both("设置定时提醒", "Set reminder time"))
                    .font(.title2.weight(.semibold))
                Text(reminder.title)
                    .font(.subheadline)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(2)
                if reminder.status == .scheduled || reminder.status == .snoozed, let currentDate = ReminderTimeline.effectiveDueAt(reminder) {
                    Text("当前安排：\(currentDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                } else if let suggestedDate = reminder.dueAt {
                    Text(RecallLocalization.text("已根据记录中的时间线索预填建议时间，你可以直接修改。"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    Text("建议：\(suggestedDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                } else if reminder.origin == .manual {
                    Text(RecallLocalization.both(String(format: "已预填明天 %02d:00，可以改成你要的时间。", preferredHour),
                                                 String(format: "Prefilled tomorrow at %02d:00. Change it if you want.", preferredHour)))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                } else {
                    Text(RecallLocalization.both(String(format: "记录中没有明确时间；已预填明天 %02d:00，请按需要调整。", preferredHour),
                                                 String(format: "No time was found in the record. Prefilled tomorrow at %02d:00; adjust as needed.", preferredHour)))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }

            CalendarDateTimeField(title: RecallLocalization.text("提醒时间"), date: $selectedDate, earliestDay: .now, matchedControls: true)
            if selectedDate <= .now {
                Text(RecallLocalization.both("请选择未来的提醒时间。", "Choose a future reminder time."))
                    .font(.caption).foregroundStyle(RecallPalette.warning)
            }

            Picker(RecallLocalization.text("重复"), selection: $recurrence) {
                ForEach(ReminderRecurrence.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Text(RecallLocalization.both("安排之后可以修改或取消。", "You can edit or cancel it later."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(reminder.status == .scheduled || reminder.status == .snoozed ? RecallLocalization.both("保存修改", "Save changes") : RecallLocalization.both("开启提醒", "Set reminder")) {
                    onConfirm(selectedDate, recurrence)
                    dismiss()
                }
                .buttonStyle(ReminderProminentButtonStyle())
                .disabled(selectedDate <= Date.now)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}

struct NewReminderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preferredHour: Int
    let notificationsAllowed: Bool?
    let openNotificationSettings: () -> Void
    let onCreate: @MainActor (String, String, Date?, ReminderRecurrence) async throws -> Void
    @State private var title = ""
    @State private var detail = ""
    @State private var enablesTimedReminder = false
    @State private var dueAt: Date
    @State private var recurrence: ReminderRecurrence = .none
    @State private var isSaving = false
    @State private var saveError: String?
    @FocusState private var focused: Field?

    private enum Field: Hashable { case title, detail }
    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!enablesTimedReminder || dueAt > .now) && !isSaving
    }

    init(preferredHour: Int, notificationsAllowed: Bool? = nil, openNotificationSettings: @escaping () -> Void = {}, onCreate: @escaping @MainActor (String, String, Date?, ReminderRecurrence) async throws -> Void) {
        self.preferredHour = preferredHour
        self.notificationsAllowed = notificationsAllowed
        self.openNotificationSettings = openNotificationSettings
        self.onCreate = onCreate
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now.addingTimeInterval(86_400)
        _dueAt = State(initialValue: Calendar.current.date(bySettingHour: preferredHour, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(RecallLocalization.text("新建待办")).font(.title2.weight(.semibold))
                Text(RecallLocalization.both("记下一件要处理的事，需要时可开启定时提醒", "Add something to handle, with an optional timed alert"))
                    .font(.subheadline).foregroundStyle(RecallPalette.secondary)
            }
            formRow(RecallLocalization.both("事项", "Item")) {
                TextField(RecallLocalization.text("要处理什么"), text: $title)
                    .focused($focused, equals: .title)
                    .onSubmit(submit)
                    .modifier(ReminderFocusField(focused: focused == .title))
            }
            formRow(RecallLocalization.both("说明", "Details"), alignment: .top) {
                TextField(RecallLocalization.text("补充说明（可选）"), text: $detail, axis: .vertical)
                    .focused($focused, equals: .detail)
                    .lineLimit(1...6)
                    .modifier(ReminderFocusField(focused: focused == .detail))
            }
            formRow(RecallLocalization.text("定时提醒")) {
                HStack(spacing: 10) {
                    Toggle("", isOn: $enablesTimedReminder.animation(.snappy(duration: 0.18)))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    Text(enablesTimedReminder
                         ? RecallLocalization.both("到点弹出系统通知", "Send a macOS notification at the chosen time")
                         : RecallLocalization.both("不弹窗，直接加入「待处理」", "No alert — add straight to Pending"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }
            if enablesTimedReminder {
                formRow(RecallLocalization.both("快捷", "Soon")) { quickTimes }
                formRow(RecallLocalization.both("时间", "When")) {
                    CalendarDateTimeField(title: "", date: $dueAt, earliestDay: .now, matchedControls: true)
                }
                if dueAt <= .now {
                    Text(RecallLocalization.both("请选择未来的提醒时间。", "Choose a future reminder time."))
                        .font(.caption).foregroundStyle(RecallPalette.warning)
                        .padding(.leading, 80)
                }
                formRow(RecallLocalization.text("重复")) {
                    Picker(RecallLocalization.text("重复"), selection: $recurrence) {
                        ForEach(ReminderRecurrence.allCases) { option in
                            Text(RecallLocalization.text(option.title)).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            if let saveError {
                Label(saveError, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(RecallPalette.danger).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .padding(24)
        .frame(width: 540)
        .background(RecallPalette.surface)
        .tint(RecallPalette.accent)
        .onAppear { focused = .title }
    }

    private var quickTimes: some View {
        let options = ReminderSnoozeOption.allCases.filter { $0.isAvailable() }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(options) { quickChip($0) } }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { ForEach(Array(options.prefix(2))) { quickChip($0) } }
                HStack(spacing: 8) { ForEach(Array(options.dropFirst(2))) { quickChip($0) } }
            }
        }
    }

    private func quickChip(_ option: ReminderSnoozeOption) -> some View {
        let selected = abs(option.date(preferredHour: preferredHour).timeIntervalSince(dueAt)) < 60
        return Button {
            dueAt = option.date(preferredHour: preferredHour)
        } label: {
            Text(option.title(preferredHour: preferredHour))
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? RecallPalette.onAccent : RecallPalette.text)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(selected ? RecallPalette.accent : RecallPalette.background, in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.clear : RecallPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func formRow<Content: View>(_ label: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: alignment, spacing: 12) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(RecallPalette.text)
                .frame(width: 68, alignment: .leading)
                .padding(.top, alignment == .top ? 8 : 0)
            content()
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            if enablesTimedReminder && notificationsAllowed == false {
                Text(RecallLocalization.both("通知未打开，保存后不会到点弹出。", "Notifications are off, so this will not pop up."))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(RecallLocalization.both("去授权", "Allow")) { openNotificationSettings() }
                    .buttonStyle(.bordered)
            }
            Spacer(minLength: 8)
            Button(RecallLocalization.text("取消")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(action: submit) {
                HStack(spacing: 6) {
                    if isSaving { ProgressView().controlSize(.small).tint(RecallPalette.onAccent) }
                    Text(enablesTimedReminder
                         ? RecallLocalization.both(isSaving ? "正在保存" : "创建并提醒", isSaving ? "Saving" : "Create & remind")
                         : RecallLocalization.both(isSaving ? "正在保存" : "添加待办", isSaving ? "Saving" : "Add to-do"))
                }
            }
            .buttonStyle(ReminderProminentButtonStyle())
            .disabled(!canSave)
            .keyboardShortcut(.defaultAction)
            .keyboardShortcut(.return, modifiers: [.command])
        }
    }

    private func submit() {
        guard canSave else { return }
        isSaving = true
        saveError = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onCreate(title, detail, enablesTimedReminder ? dueAt : nil, enablesTimedReminder ? recurrence : .none)
                dismiss()
            } catch { saveError = error.localizedDescription }
        }
    }
}

private struct ReminderFocusField: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? RecallPalette.accent : RecallPalette.border, lineWidth: focused ? 1.5 : 1))
            .shadow(color: focused ? RecallPalette.accent.opacity(0.28) : .clear, radius: focused ? 6 : 0)
            .focusEffectDisabled()
    }
}

struct ReminderProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(RecallPalette.onAccent)
            .background(RecallPalette.accent, in: RoundedRectangle(cornerRadius: 8))
            .opacity(!enabled ? 0.4 : (configuration.isPressed ? 0.82 : 1))
    }
}

private struct ReminderFlowHint: View {
    let active: Int
    private var steps: [String] {
        [
            RecallLocalization.both("发现", "Find"),
            RecallLocalization.both("确认", "Confirm"),
            RecallLocalization.both("处理", "Handle"),
            RecallLocalization.both("完成", "Done")
        ]
    }
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Text(step)
                    .font(.caption.weight(index == active ? .semibold : .regular))
                    .foregroundStyle(index == active ? RecallPalette.accent : RecallPalette.secondary)
                if index < steps.count - 1 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary.opacity(0.7))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

package struct ReminderSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminder: ReminderCandidate
    let captures: [CaptureRecord]

    package init(reminder: ReminderCandidate, captures: [CaptureRecord]) {
        self.reminder = reminder
        self.captures = captures
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(RecallLocalization.text("待办来源"))
                    .font(RecallTypography.title)
                Spacer()
                Button(RecallLocalization.text("关闭")) { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()

            // Short reminders use their natural height; long text and multiple sources scroll.
            ViewThatFits(in: .vertical) {
                sourceContent.fixedSize(horizontal: false, vertical: true)
                ScrollView { sourceContent }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: min(520, max(180, (NSScreen.main?.visibleFrame.height ?? 800) - 200)))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: captures.isEmpty ? 540 : 660)
        .background(RecallPalette.surface)
    }

    private var sourceContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(reminder.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if captures.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: reminder.origin == .manual ? "square.and.pencil" : "doc.questionmark")
                        .font(.system(size: 20))
                        .foregroundStyle(reminder.origin == .manual ? RecallPalette.accent : RecallPalette.secondary)
                        .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(RecallLocalization.both(reminder.origin == .manual ? "手动创建的待办" : "来源记录已不可用",
                                                     reminder.origin == .manual ? "Manually created to-do" : "Source records unavailable"))
                            .font(.subheadline.weight(.medium))
                        Text(RecallLocalization.both(reminder.origin == .manual ? "由你直接创建，没有关联的采集记录。" : "对应记录可能已被删除或超过保留期限。",
                                                     reminder.origin == .manual ? "Created by you, with no linked capture records." : "The records may have been deleted or passed their retention period."))
                            .font(.caption).foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 10))
            }
            if !reminder.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(RecallLocalization.both("补充说明", "Details"))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                    Text(reminder.detail).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if let basis = reminder.analysis?.basis, !basis.isEmpty {
                Label(basis, systemImage: "text.bubble")
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !captures.isEmpty {
                HStack {
                    Text(RecallLocalization.both("关联记录", "Linked records")).font(.subheadline.weight(.medium))
                    Spacer()
                    Text(RecallLocalization.both("\(captures.count) 条", "\(captures.count) records"))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                let missing = Set(reminder.sourceCaptureIDs).subtracting(captures.map(\.id)).count
                if missing > 0 {
                    Text(RecallLocalization.both("另有 \(missing) 条来源已删除或超过保留期限。", "Another \(missing) source records were deleted or passed their retention period."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                ForEach(captures.sorted(by: { $0.createdAt > $1.createdAt })) { capture in
                    sourceRow(capture)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceRow(_ capture: CaptureRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(capture.sourceAppName ?? RecallLocalization.text(capture.eventTemplate.title)).font(.subheadline.weight(.medium))
                    Spacer(minLength: 12)
                    sourceDate(capture)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(capture.sourceAppName ?? RecallLocalization.text(capture.eventTemplate.title)).font(.subheadline.weight(.medium))
                    sourceDate(capture)
                }
            }
            if !capture.ocrText.isEmpty {
                Text(capture.ocrText).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if let summary = capture.summary, !summary.isEmpty {
                Text(summary).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else {
                Text(RecallLocalization.both("未保留原始文字", "Original text was not retained"))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private func sourceDate(_ capture: CaptureRecord) -> some View {
        Text(capture.createdAt.formatted(date: .abbreviated, time: .shortened))
            .font(.caption).foregroundStyle(RecallPalette.secondary).fixedSize()
    }
}

private struct ReminderCandidateCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let reminder: ReminderCandidate
    let deliveryState: ReminderDeliveryState?
    let now: Date
    let schedule: () -> Void
    let complete: () -> Void
    let snooze: (Date) -> Void
    let dismiss: () -> Void
    let remove: () -> Void
    let viewSources: () -> Void
    let preferredHour: Int

    private var isActive: Bool { reminder.status.needsNotification }
    private var isOverdue: Bool { ReminderTimeline.isOverdue(reminder, now: now) }

    private var statusColor: Color {
        switch reminder.status {
        case .planned: RecallPalette.accent
        case .proposed: RecallPalette.warning
        case .scheduled, .snoozed: isOverdue ? RecallPalette.danger : .accentColor
        case .completed: RecallPalette.accent
        case .dismissed, .cancelled: RecallPalette.secondary
        }
    }

    private var statusIcon: String {
        switch reminder.status {
        case .planned: "checklist"
        case .proposed: "checklist.unchecked"
        case .scheduled: isOverdue ? "exclamationmark.bell.fill" : "bell.fill"
        case .snoozed: "clock.badge"
        case .completed: "checkmark.circle.fill"
        case .dismissed, .cancelled: "nosign"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .frame(width: 36, height: 36)
                .background(statusColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 7) {
                Text(reminder.title).font(.system(size: 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !reminder.detail.isEmpty {
                    Text(reminder.detail)
                        .font(RecallTypography.body)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(2)
                }
                metaRow
                if isActive, deliveryState == .notFound, model.reminderNotificationsAllowed != false {
                    ReminderDeliveryBadge(state: deliveryState)
                } else if reminder.status == .completed {
                    Label(reminder.origin == .discovered ? "已完成" : "已由你标记完成", systemImage: "checkmark.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.secondary)
                }
            }
            Spacer(minLength: 12)
            actionArea.disabled(model.completingReminderIDs.contains(reminder.id))
        }
        .padding(16)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(RecallPalette.border, lineWidth: 1))
    }

    /// Status is card metadata, not an action, so it sits with the other labels
    /// instead of occupying the right-hand button column.
    private var statusText: (title: String, warning: Bool)? {
        switch reminder.status {
        case .planned: return (RecallLocalization.both("未设提醒", "No alert"), false)
        case .scheduled: return (isOverdue ? RecallLocalization.both("已逾期", "Overdue") : RecallLocalization.both("定时提醒", "Reminder set"), isOverdue)
        case .snoozed: return (RecallLocalization.both("已稍后", "Snoozed"), false)
        case .proposed, .completed, .dismissed, .cancelled: return nil
        }
    }

    /// When the reminder fires is the core fact on this card, so the time reads
    /// at body weight rather than blending into the caption row.
    private var dueText: String? {
        if reminder.status == .planned, let day = reminder.plannedForDay { return day.label }
        if reminder.status == .snoozed, let snoozed = reminder.snoozedUntil {
            return RecallLocalization.both("稍后至 \(snoozed.formatted(date: .abbreviated, time: .shortened))", "Snoozed until \(snoozed.formatted(date: .abbreviated, time: .shortened))")
        }
        if let dueAt = reminder.dueAt {
            return reminder.status == .proposed
                ? RecallLocalization.both("建议时间：\(dueAt.formatted(date: .abbreviated, time: .shortened))", "Suggested: \(dueAt.formatted(date: .abbreviated, time: .shortened))")
                : dueAt.formatted(date: .abbreviated, time: .shortened)
        }
        return nil
    }

    private var metaRow: some View {
        HStack(spacing: 10) {
            if let status = statusText {
                RecallStatusBadge(title: status.title, warning: status.warning)
            }
            if let due = dueText {
                Label(due, systemImage: "calendar")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.text)
            }
            if !reminder.sourceCaptureIDs.isEmpty {
                Button(action: viewSources) {
                    Label("\(reminder.sourceCaptureIDs.count) 条来源", systemImage: "link")
                }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.accent)
            }
            if reminder.status == .proposed {
                Text(reminder.analysis?.basis ?? "请核对行动与时间")
            }
            if reminder.recurrence != .none {
                Label(reminder.recurrence.title, systemImage: "repeat")
            }
            Text(reminder.origin.title)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(RecallPalette.border.opacity(0.35), in: Capsule())
        }
        .font(.caption)
        .foregroundStyle(RecallPalette.secondary)
        .lineLimit(1)
    }

    private var completionButton: some View {
        let saving = model.completingReminderIDs.contains(reminder.id)
        return Button(saving ? RecallLocalization.both("保存中…", "Saving…") : RecallLocalization.text("标记完成"), action: complete)
            .buttonStyle(.borderedProminent)
    }

    /// One primary action, one frequent secondary, and everything else behind
    /// the overflow menu so destructive choices never sit beside the main button.
    @ViewBuilder
    private var actionArea: some View {
        switch reminder.status {
        case .planned:
            HStack(spacing: 8) {
                completionButton
                Button(RecallLocalization.text("定时提醒…"), action: schedule)
                overflowMenu(includeSchedule: false, removeTitle: RecallLocalization.text("取消待办"))
            }
        case .scheduled, .snoozed:
            HStack(spacing: 8) {
                completionButton
                RecallActionMenu(RecallLocalization.text("稍后")) {
                    ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable(now: now) }) { option in
                        Button(option.title(preferredHour: preferredHour)) { snooze(option.date(preferredHour: preferredHour, now: .now)) }
                    }
                    Divider()
                    Button(RecallLocalization.both("选择时间…", "Choose a time…"), action: schedule)
                }
                overflowMenu(includeSchedule: true, removeTitle: RecallLocalization.text("取消提醒"))
            }
        case .proposed:
            HStack(spacing: 8) {
                Button(RecallLocalization.text("确认待办")) { model.addActionToToday(reminder.id) }
                    .buttonStyle(.borderedProminent)
                Button(RecallLocalization.text("定时提醒…"), action: schedule)
                    .buttonStyle(.bordered)
                Button(RecallLocalization.text("忽略"), action: dismiss)
                    .buttonStyle(.borderless)
                    .foregroundStyle(RecallPalette.secondary)
                    .help(RecallLocalization.both("忽略这条建议（可撤销）", "Dismiss suggestion (undoable)"))
            }
        case .completed, .cancelled, .dismissed:
            Button(RecallLocalization.text("从列表移除"), action: remove)
                .buttonStyle(.borderless)
        }
    }

    private func overflowMenu(includeSchedule: Bool, removeTitle: String) -> some View {
        let timeLabel = reminder.status == .planned || reminder.status == .proposed
            ? RecallLocalization.both("设置时间", "Set time")
            : RecallLocalization.both("修改时间", "Change time")
        return Menu {
            if includeSchedule {
                Button(timeLabel, action: schedule)
                Divider()
            }
            Button(removeTitle, role: .destructive, action: dismiss)
        } label: { Image(systemName: "ellipsis").frame(width: 16) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(RecallLocalization.text("更多待办操作"))
    }
}

private struct ReminderDeliveryBadge: View {
    let state: ReminderDeliveryState?

    private var presentation: (text: String, symbol: String, color: Color) {
        switch state {
        case .pending:
            return (RecallLocalization.both("已安排系统提醒", "Notification scheduled"), "clock.badge.checkmark", RecallPalette.accent)
        case .delivered:
            return (RecallLocalization.both("已发出提醒", "Notification delivered"), "checkmark.bubble", RecallPalette.accent)
        case .notFound:
            return (RecallLocalization.both("未安排系统通知，可点击「修改时间」重设", "Alert not scheduled — choose Change time to reschedule"), "exclamationmark.triangle", RecallPalette.warning)
        case .none:
            return (RecallLocalization.both("正在检查提醒状态…", "Checking notification status…"), "arrow.triangle.2.circlepath", RecallPalette.secondary)
        }
    }

    var body: some View {
        Label(presentation.text, systemImage: presentation.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(presentation.color)
    }
}


/// Derived lists for the reminder page, rebuilt only when reminders change.
struct ReminderPageLists {
    var proposed: [ReminderCandidate] = []
    var active: [ReminderCandidate] = []
    /// Matches the merged rows the history tab shows, not raw records.
    var historyRows = 0
    init() {}
    init(_ reminders: [ReminderCandidate], captures: [CaptureRecord]) {
        proposed = ReminderListLocation.proposed(reminders)
        active = ReminderListLocation.active(reminders)
        historyRows = ReminderHistoryIndex(reminders: reminders, captures: captures).rows().count
    }
}
