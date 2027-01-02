import RecallAppCore
import Foundation
import RecallKit

extension RecallLayoutPreviews {
    private enum MemoryReminderFailure: Error { case failed(String) }
    @MainActor private final class NotificationProbe: ReminderCreationScheduling {
        enum Permission { case allowed, denied, unavailable }
        let permission: Permission
        var requests = 0
        var scheduled: [ReminderCandidate] = []
        var cancelled: [UUID] = []
        var queueFails = false
        var onRequest: (@MainActor () async throws -> Void)?
        var onSchedule: (@MainActor () throws -> Void)?
        init(_ permission: Permission) { self.permission = permission }
        func requestAuthorization() async throws -> Bool {
            requests += 1; try await onRequest?()
            if permission == .unavailable { throw ReminderNotificationError.hostApplicationRequired }
            return permission == .allowed
        }
        func schedule(_ reminder: ReminderCandidate) async throws {
            if queueFails { throw ReminderNotificationError.notificationSchedulingFailed }
            scheduled.append(reminder)
            try onSchedule?()
        }
        func cancel(_ reminder: ReminderCandidate) { cancelled.append(reminder.id) }
        func notificationsAllowed() async -> Bool? { permission == .unavailable ? nil : permission == .allowed }
        /// Simulates a system queue that lost every request, as after a relaunch or a cleared notification center.
        var pendingIDs: Set<UUID> = []
        func deliveryStates(for reminders: [ReminderCandidate]) async throws -> [UUID: ReminderDeliveryState] {
            Dictionary(uniqueKeysWithValues: reminders.map { ($0.id, pendingIDs.contains($0.id) ? .pending : .notFound) })
        }
    }

    @MainActor static func verifyMemoryReminderActions() async throws {
        try await verifyDismissAction()
        for permission in [NotificationProbe.Permission.allowed, .denied, .unavailable] {
            try await verifyManualCreation(permission: permission, queueFails: false)
        }
        try await verifyManualCreation(permission: .allowed, queueFails: true)
        try await verifyPlannedTaskCreation()
        try await verifyManualWriteFailures()
        try verifyReminderCalendar()
        try await verifyReminderLifecycle()
        print("PASS: native memory/reminder actions (immediate dismissal, restart/failure, save before permission, denial/unavailable/queue fallback, write rollback, pagination, future calendar, relaunch repair, permission state, late completion, series-preserving snooze, background notification actions and cold-launch queueing)")
    }
    @MainActor private static func verifyDismissAction() async throws {
        let now = Date.now.addingTimeInterval(-60)
        let notes = [ManualMatterNote(title: "Atlas 账单导出验收", detail: "Atlas 发布的历史验收已完成，保留合成结果。", status: .completed, eventAt: now.addingTimeInterval(-86_400)),
            ManualMatterNote(title: "Atlas 账单导出接口", detail: "正在推进合成接口。", status: .progressed, eventAt: now),
            ManualMatterNote(title: "Atlas 账单导出页面", detail: "正在推进合成页面。", status: .progressed, eventAt: now)]
        let records = try notes.map { try $0.capture(recordedAt: now) }
        let model = try RecallAppModel(previewState: RecallState(captures: records, experienceHintsEnabled: true))
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        while model.isBuildingMatters { try await Task.sleep(for: .milliseconds(5)) }
        func recommendation() -> ExperienceHint? {
            guard let file = model.matterFiles.first(where: { $0.latest.status == .progressed }) else { return nil }
            let links = TopicMatch.links(for: file, files: model.matterFiles, state: model.state)
            return TopicMatch.recommended(for: file, links: links, state: model.state, excluding: model.dismissingExperienceIDs)
        }
        guard let hint = recommendation() else { throw MemoryReminderFailure.failed("合成主题没有生成历史经验") }
        model.dismissExperience(hint)
        guard recommendation() == nil else { throw MemoryReminderFailure.failed("点击后同一经验仍在其他主题显示") }
        try await waitForDismissal(model)
        let reopened = try FileMemoryStore(storage: model.storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        guard hint.isDismissed(using: await reopened.snapshot().dismissedExperienceIDs),
              model.noticeMessage == RecallLocalization.both("已关闭这条历史经验提示。", "This historical suggestion has been dismissed.") else {
            throw MemoryReminderFailure.failed("关闭状态没有保存或没有反馈")
        }
        // Make persistence fail, then ensure the optimistic removal returns instead of claiming success.
        let other = ExperienceHint(currentID: hint.currentID, past: MatterEvent(id: UUID(), title: "Nova 合成经验", detail: "独立的合成历史结果。",
            recordedAt: now, status: .completed, evidenceIDs: [UUID()]), matchingTerms: [])
        let backup = try blockStateFile(model.storage)
        model.dismissExperience(other)
        try await waitForDismissal(model)
        guard !other.isDismissed(using: model.state.dismissedExperienceIDs),
              model.noticeMessage == RecallLocalization.both("未能保存关闭操作，请重试。", "Unable to save the dismissal. Please try again.") else {
            throw MemoryReminderFailure.failed("失败的关闭操作没有回滚和提示")
        }
        try restoreStateFile(model.storage, backup: backup)
    }
    @MainActor private static func waitForDismissal(_ model: RecallAppModel) async throws {
        for _ in 0..<300 {
            if model.dismissingExperienceIDs.isEmpty { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw MemoryReminderFailure.failed("关闭操作没有结束")
    }
    @MainActor private static func verifyManualCreation(permission: NotificationProbe.Permission, queueFails: Bool) async throws {
        let probe = NotificationProbe(permission); probe.queueFails = queueFails
        let model = try RecallAppModel(previewState: RecallState(), reminderCreationScheduler: probe)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let store = model.store
        var verifiedDraft = false
        probe.onRequest = {
            let current = await store.snapshot()
            guard current.reminders.count == 1, current.reminders[0].status == .proposed, current.reminders[0].detail == "完整的合成说明" else {
                throw MemoryReminderFailure.failed("通知授权前没有先持久保存手动内容")
            }
            verifiedDraft = true
        }
        let result = try await model.createReminder(title: "  核对合成验收  ", detail: "完整的合成说明", dueAt: .now.addingTimeInterval(86_400), recurrence: .weekly)
        let reopened = try FileMemoryStore(storage: model.storage, deferMaintenance: true, credentials: InMemoryCredentialStore()), persisted = await reopened.snapshot()
        let succeeds = permission == .allowed && !queueFails
        let confirmations = persisted.reminderLearningProfile.semanticFeedback[result.reminder.semanticKey]?.confirmed ?? 0
        guard verifiedDraft, persisted.reminders.count == 1, persisted.reminders[0].id == result.reminder.id,
              result.reminder.status == (succeeds ? .scheduled : .proposed), result.reminder.origin == .manual,
              result.reminder.recurrence == .weekly, result.reminder.title == "核对合成验收",
              result.reminder.sourceCaptureIDs.isEmpty, (result.notificationIssue == nil) == succeeds,
              confirmations == (succeeds ? 1 : 0) else {
            throw MemoryReminderFailure.failed("手动提醒没有按通知结果保存为待处理或待确认")
        }
        let location = ReminderListLocation(id: result.reminder.id, reminders: model.state.reminders, pageSize: 6)
        guard location?.tab == (succeeds ? 0 : 1), model.noticeMessage == result.message else {
            throw MemoryReminderFailure.failed("保存结果与展示位置或提示不一致")
        }
        let earlier = (0..<13).map { i in ReminderCandidate(title: "较早的合成提醒 \(i)", detail: "", dueAt: .now.addingTimeInterval(Double(i + 1) * 60), confidence: 1, status: .scheduled, origin: .manual) }
        if succeeds {
            let thirdPage = ReminderListLocation(id: result.reminder.id, reminders: earlier + [result.reminder], pageSize: 6)
            guard thirdPage?.tab == 0 && thirdPage?.page == 3 else { throw MemoryReminderFailure.failed("较晚的新建提醒没有定位到第三页") }
        }
    }
    @MainActor private static func verifyPlannedTaskCreation() async throws {
        let probe = NotificationProbe(.denied), model = try RecallAppModel(previewState: RecallState(), reminderCreationScheduler: probe)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        do {
            _ = try await model.createPlannedTask(title: "   ", detail: "空标题")
            throw MemoryReminderFailure.failed("空白待办标题没有被拦截")
        } catch is ReminderCreationError {}
        let result = try await model.createPlannedTask(title: "  整理合成待办清单  ", detail: "不需要弹窗提醒")
        let reopened = try FileMemoryStore(storage: model.storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let persisted = await reopened.snapshot().reminders
        let location = ReminderListLocation(id: result.reminder.id, reminders: model.state.reminders, pageSize: 6)
        guard probe.requests == 0, probe.scheduled.isEmpty,
              persisted.count == 1, persisted[0].id == result.reminder.id,
              result.reminder.status == .planned, result.reminder.dueAt == nil,
              result.reminder.plannedForDay != nil, result.reminder.origin == .manual,
              result.reminder.title == "整理合成待办清单", result.notificationIssue == nil,
              location?.tab == 0, model.noticeMessage == result.message else {
            throw MemoryReminderFailure.failed("无定时待办创建没有按待处理持久保存或错误触发了通知授权")
        }
    }
    @MainActor private static func verifyManualWriteFailures() async throws {
        let probe = NotificationProbe(.allowed), model = try RecallAppModel(previewState: RecallState(), reminderCreationScheduler: probe)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let backup = try blockStateFile(model.storage)
        do {
            _ = try await model.createReminder(title: "保留合成输入", detail: "说明", dueAt: .now.addingTimeInterval(86_400), recurrence: .none)
            throw MemoryReminderFailure.failed("保存失败仍关闭了新建流程")
        } catch is ReminderCreationError {} // A failed disk write is returned to the sheet.
        guard probe.requests == 0, model.state.reminders.isEmpty, await model.store.snapshot().reminders.isEmpty else {
            throw MemoryReminderFailure.failed("保存失败却请求通知或留下幽灵提醒")
        }
        try restoreStateFile(model.storage, backup: backup)
        var secondBackup: URL?
        probe.onSchedule = { secondBackup = try blockStateFile(model.storage) }
        let result = try await model.createReminder(title: "保留合成输入", detail: "说明", dueAt: .now.addingTimeInterval(86_400), recurrence: .none)
        guard result.reminder.status == .proposed, result.notificationIssue != nil, probe.cancelled == [result.reminder.id],
              model.state.reminders.count == 1, model.state.reminderLearningProfile.semanticFeedback.isEmpty,
              let secondBackup else { throw MemoryReminderFailure.failed("排队后保存失败没有撤回通知并保留草稿") }
        try restoreStateFile(model.storage, backup: secondBackup)
        let reopened = try FileMemoryStore(storage: model.storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        guard await reopened.snapshot().reminders.first?.status == .proposed else { throw MemoryReminderFailure.failed("通知失败的草稿重启后丢失") }
    }
    @MainActor private static func verifyReminderLifecycle() async throws {
        let calendar = Calendar.current
        let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.startOfDay(for: .now).addingTimeInterval(-2 * 86_400))!
        var series = ReminderCandidate(title: "合成每日巡检", detail: "", dueAt: start, confidence: 1, status: .scheduled, origin: .manual, recurrence: .daily)
        series.recurrenceAnchor = start
        let future = ReminderCandidate(title: "合成未来提醒", detail: "", dueAt: .now.addingTimeInterval(86_400), confidence: 1, status: .scheduled, origin: .manual)
        let probe = NotificationProbe(.allowed)
        let model = try RecallAppModel(previewState: RecallState(reminders: [series, future]), reminderCreationScheduler: probe)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        await model.refresh()
        guard model.reminderNotificationsAllowed == true, Set(probe.scheduled.map(\.id)).isSuperset(of: [series.id, future.id]) else {
            throw MemoryReminderFailure.failed("重启后缺失的系统通知没有重新写入或权限状态未读取")
        }
        guard let rolled = model.state.reminders.first(where: { $0.id == series.id }), let due = rolled.dueAt,
              calendar.isDateInToday(due), calendar.component(.hour, from: due) == 9 else {
            throw MemoryReminderFailure.failed("重复提醒没有前移到今天的原时间")
        }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<400 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
            throw MemoryReminderFailure.failed("提醒操作没有完成")
        }
        // Snoozing keeps the 9:00 series; completing afterwards returns to it.
        let snoozeUntil = Date.now.addingTimeInterval(3_600)
        let schedulesBefore = probe.scheduled.count
        model.snoozeReminder(rolled, until: snoozeUntil)
        guard model.completingReminderIDs.contains(rolled.id) else { throw MemoryReminderFailure.failed("稍后未立即进入保存状态") }
        model.snoozeReminder(rolled, until: snoozeUntil)
        try await wait { model.state.reminders.first { $0.id == series.id }?.status == .snoozed }
        guard probe.scheduled.count == schedulesBefore + 1, !model.completingReminderIDs.contains(rolled.id) else {
            throw MemoryReminderFailure.failed("稍后重复排期或保存状态未解除")
        }
        let snoozed = model.state.reminders.first { $0.id == series.id }!
        guard snoozed.dueAt == rolled.dueAt, snoozed.snoozedUntil == snoozeUntil else { throw MemoryReminderFailure.failed("稍后改变了重复提醒的原时间") }
        model.completeReminder(snoozed)
        guard model.completingReminderIDs.contains(snoozed.id) else { throw MemoryReminderFailure.failed("点击完成后缺少即时反馈") }
        model.completeReminder(snoozed)
        try await wait { model.state.reminders.first { $0.id == series.id }?.status == .scheduled }
        let next = model.state.reminders.first { $0.id == series.id }!
        guard let nextDue = next.dueAt, calendar.isDateInTomorrow(nextDue) || nextDue > .now,
              calendar.component(.hour, from: nextDue) == 9, calendar.component(.minute, from: nextDue) == 0, next.snoozedUntil == nil else {
            throw MemoryReminderFailure.failed("晚完成或稍后后完成使重复提醒偏离原时间")
        }
        // Background notification buttons must not be lost while the archive is loading.
        let cold = try RecallAppModel(previewState: RecallState(reminders: [future]), reminderCreationScheduler: NotificationProbe(.allowed))
        defer { try? FileManager.default.removeItem(at: cold.storage.rootURL) }
        cold.isLoadingSavedState = true
        cold.handleReminderNotificationAction(id: future.id, action: LocalNotificationScheduler.completeActionIdentifier)
        cold.isLoadingSavedState = false
        await cold.refresh()
        try await wait { cold.state.reminders.first?.status == .completed }
        // Denied permission is visible without prompting.
        let denied = try RecallAppModel(previewState: RecallState(reminders: [future]), reminderCreationScheduler: NotificationProbe(.denied))
        defer { try? FileManager.default.removeItem(at: denied.storage.rootURL) }
        await denied.refresh()
        guard denied.reminderNotificationsAllowed == false else { throw MemoryReminderFailure.failed("通知权限被拒时没有显示状态") }
    }
    @MainActor private static func verifyReminderCalendar() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 16, minute: 45))!
        let nextYear = calendar.date(from: DateComponents(year: 2027, month: 1, day: 5))!
        let moved = CalendarDateTimeField.moving(date, to: nextYear, calendar: calendar)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: moved)
        guard parts.year == 2027, parts.month == 1, parts.day == 5, parts.hour == 16, parts.minute == 45 else {
            throw MemoryReminderFailure.failed("更换提醒日期改变了时刻或年份")
        }
        let reminder = TimelineCalendarPopover(selectedDay: .now, earliestDay: .now, latestDay: nil) { _ in }
        let timeline = TimelineCalendarPopover(selectedDay: .now) { _ in }
        guard reminder.latestDay == nil, reminder.earliestDay != nil, timeline.latestDay != nil else { throw MemoryReminderFailure.failed("未来提醒日期仍被时间线的今天上限限制") }
    }
    private static func blockStateFile(_ storage: RecallStorage) throws -> URL {
        let lockURL = storage.rootURL.appendingPathComponent("archive.lock")
        let backup = lockURL.appendingPathExtension("action-backup")
        if FileManager.default.fileExists(atPath: lockURL.path) {
            try FileManager.default.moveItem(at: lockURL, to: backup)
        }
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
        return backup
    }
    private static func restoreStateFile(_ storage: RecallStorage, backup: URL) throws {
        let lockURL = storage.rootURL.appendingPathComponent("archive.lock")
        try FileManager.default.removeItem(at: lockURL)
        if FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.moveItem(at: backup, to: lockURL)
        }
    }
}
