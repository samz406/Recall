import AppKit
import Foundation
import Observation
import RecallKit

/// Owns reminder candidate discovery, approval/snooze/completion/history flows,
/// delivery verification, and notification action handling.
@Observable
@MainActor
package final class ReminderCoordinator {
    var proposedReminderCount = 0
    var reminderDiscoveryStatus: ReminderDiscoveryStatus = .idle
    var reminderDiscoveryProgress = ReminderDiscoveryProgress(completedRecords: 0, totalRecords: 0, phase: "准备记录")
    var reminderDeliveryStates: [UUID: ReminderDeliveryState] = [:]
    var reminderNotificationsAllowed: Bool?
    var isUpdatingReminderHistory = false
    var completingReminderIDs: Set<UUID> = []

    /// One catch-up popup per reminder occurrence for this launch.
    @ObservationIgnored var deliveredOverdueKeys: Set<String> = []
    /// Notification actions that arrived before the saved archive finished loading.
    @ObservationIgnored var pendingReminderActions: [(id: UUID, action: String)] = []
    @ObservationIgnored var reminderDiscoveryTask: Task<Void, Never>?
    @ObservationIgnored var reminderDiscoveryRunID = UUID()
    @ObservationIgnored var reminderDiscoveryTaskID: UUID?
    @ObservationIgnored let notificationScheduler = LocalNotificationScheduler()
    @ObservationIgnored let reminderCreationScheduler: any ReminderCreationScheduling

    package init(reminderCreationScheduler: (any ReminderCreationScheduling)? = nil) {
        self.reminderCreationScheduler = reminderCreationScheduler ?? LocalNotificationScheduler()
    }
}

@MainActor
extension RecallAppModel {
    func verifyReminderDelivery() {
        Task {
            await refreshReminderDeliveryStates(repair: true)
            let scheduled = state.reminders.filter(\.status.needsNotification)
            let missing = scheduled.filter { reminderDeliveryStates[$0.id] == .notFound }.count
            noticeMessage = scheduled.isEmpty ? "当前没有已安排的提醒。"
                : (missing == 0 ? "已核验 \(scheduled.count) 项提醒，系统通知均已就绪。" : "有 \(missing) 项提醒未能写入系统通知，请检查通知权限。")
        }
    }

    /// Re-registers every scheduled reminder whose system request is missing (relaunch, permission
    /// regained, cleared queue) and tops up monthly dates. Never prompts for permission.
    func refreshReminderDeliveryStates(repair: Bool = false) async {
        let scheduled = state.reminders.filter(\.status.needsNotification)
        reminderNotificationsAllowed = await reminderCreationScheduler.notificationsAllowed()
        guard !scheduled.isEmpty else {
            reminderDeliveryStates = [:]
            return
        }
        do {
            var nextStates = try await reminderCreationScheduler.deliveryStates(for: scheduled)
            if repair, reminderNotificationsAllowed == true {
                var repaired = 0
                for reminder in scheduled where !ReminderTimeline.requests(for: reminder).isEmpty {
                    // Monthly dates are explicit one-offs; refresh them so the lookahead never runs dry.
                    let monthly = reminder.recurrence == .monthly
                    guard nextStates[reminder.id] != .pending || monthly else { continue }
                    do { try await reminderCreationScheduler.schedule(reminder); nextStates[reminder.id] = .pending; repaired += monthly ? 0 : 1 }
                    catch { continue }
                }
                if repaired > 0 { recordDiagnostic(.info, source: "Reminders", message: "已重新写入缺失的系统通知", metadata: ["count": "\(repaired)"]) }
            }
            let byID = Dictionary(uniqueKeysWithValues: scheduled.map { ($0.id, $0) })
            let missing = nextStates.filter { id, value in
                value == .notFound && byID[id].map { !ReminderTimeline.requests(for: $0).isEmpty } == true
            }.count
            if missing > 0, missing != reminderDeliveryStates.values.filter({ $0 == .notFound }).count {
                recordDiagnostic(.warning, source: "Reminders", message: "已安排提醒未出现在系统通知队列", metadata: ["count": "\(missing)"])
            }
            await deliverMissedReminders(scheduled, states: &nextStates)
            reminderDeliveryStates = nextStates
        } catch {
            reminderDeliveryStates = [:]
            recordDiagnostic(.warning, source: "Reminders", message: "无法核验系统通知队列", metadata: ["error": String(describing: type(of: error))])
        }
    }

    /// Past one-off times are omitted from the system queue, so a missed request never pops.
    /// Repeating reminders keep their own trigger. Only the last 36 hours are caught up, so an old
    /// overdue item does not pop again on every launch.
    private func deliverMissedReminders(_ scheduled: [ReminderCandidate], states: inout [UUID: ReminderDeliveryState]) async {
        guard reminderNotificationsAllowed == true else { return }
        let now = Date.now
        for reminder in scheduled where ReminderTimeline.requests(for: reminder, now: now).isEmpty && ReminderTimeline.isOverdue(reminder, now: now) {
            guard states[reminder.id] != .delivered, states[reminder.id] != .pending else { continue }
            guard let due = ReminderTimeline.effectiveDueAt(reminder), now.timeIntervalSince(due) < 36 * 60 * 60 else { continue }
            let key = "\(reminder.id.uuidString)|\(due.timeIntervalSince1970)"
            guard deliveredOverdueKeys.insert(key).inserted else { continue }
            do {
                try await reminderCreationScheduler.deliverOverdue(reminder)
                states[reminder.id] = .pending
                recordDiagnostic(.info, source: "Reminders", message: "已补发错过时间的提醒", metadata: ["id": reminder.id.uuidString])
            } catch {
                deliveredOverdueKeys.remove(key)
                recordDiagnostic(.warning, source: "Reminders", message: "补发错过的提醒失败", metadata: ["error": String(describing: type(of: error))])
            }
        }
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        NSWorkspace.shared.open(url)
    }


    func proposeReminders() {
        discoverReminders(force: true, announce: true)
    }

    func retryReminderDiscovery() {
        discoverReminders(force: false, announce: true)
    }

    func setReviewReminderDiscovery(_ enabled: Bool) {
        Task {
            do {
                try await store.setReviewReminderDiscovery(enabled)
                await refresh()
                noticeMessage = enabled ? "每日回顾中的明确承诺会进入待确认，不增加模型调用；由你决定确认或定时提醒。" : "已暂停从每日回顾自动识别待办，已有待办保留。"
            } catch {
                noticeMessage = "设置未保存，请重试。"
                recordError(error, source: "Reminders", message: "保存回顾提醒设置失败")
            }
        }
    }

    package func cancelReminderDiscovery() {
        guard reminderDiscoveryTask != nil else { return }
        if let id = reminderDiscoveryTaskID { _ = requestTaskCancellation(id) }
        reminderDiscoveryProgress.phase = "正在停止，保留已完成的分析…"
        reminderDiscoveryTask?.cancel()
    }

    /// Raw OCR discovery is a manual deep scan. Automatic updates only reuse saved daily reviews.
    package func discoverReminders(force: Bool, announce: Bool = true, extendEarlier: Bool = false, responder: (any LLMResponding)? = nil) {
        // Automatic triggers only project saved daily reviews; raw OCR analysis is explicitly manual.
        if !announce { return }
        guard reminderDiscoveryTask == nil else { return }
        let config = state.llmConfiguration
        guard state.isModelReady else {
            if announce {
                let message = ReminderDiscoveryError.unavailable.localizedDescription
                reminderDiscoveryStatus = .unavailable(message); noticeMessage = message
            }
            return
        }
        let runID = UUID(); reminderDiscoveryRunID = runID
        let taskID = beginTask("发现待办", target: "已保存记录", phase: "准备脱敏文本", retry: { [weak self] in self?.retryReminderDiscovery() })
        reminderDiscoveryTaskID = taskID
        reminderDiscoveryProgress = ReminderDiscoveryProgress(completedRecords: 0, totalRecords: 0, phase: "准备脱敏文本")
        reminderDiscoveryStatus = .searching(eligibleRecordCount: 0, analyzingRecordCount: 0)
        let store = self.store
        reminderDiscoveryTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.reminderDiscoveryRunID == runID {
                    self.reminderDiscoveryTask = nil; self.reminderDiscoveryTaskID = nil
                }
            }
            do {
                let result = try await store.discoverRemindersUsingModel(force: force, automatic: false, extendEarlier: extendEarlier,
                    responder: responder ?? (try ModelResponderFactory.make(configuration: config)), progress: { [weak self] value in
                        await self?.updateReminderDiscovery(value, runID: runID, taskID: taskID)
                    })
                try Task.checkCancellation()
                guard reminderDiscoveryRunID == runID else { return }
                await refresh()
                reminderDiscoveryStatus = .completed(eligibleRecordCount: result.eligibleRecords, analyzedRecordCount: result.analyzedRecords,
                    discoveredCount: result.added, completedAt: .now)
                let message: String
                if result.unconfirmedRecords > 0 {
                    message = "已保存通过核对的结果，新增 \(result.added) 项待确认；\(result.unconfirmedRecords) 条记录尚未核对完整，可以继续发现。"
                    reminderDiscoveryStatus = .partial(message)
                }
                else if result.eligibleRecords == 0 { message = "当前没有允许参与分析的记录，可检查记录规则与来源设置。" }
                else if result.analyzedRecords == 0 { message = "没有新增或变化的记录，已保留上次分析结果。" }
                else { message = result.added > 0 ? "新增 \(result.added) 项待确认" : "模型已核对本次记录，没有新的待办。" }
                finishTask(taskID, state: .succeeded, message: message)
                if announce { noticeMessage = message }
            } catch {
                guard reminderDiscoveryRunID == runID else { return }
                let cancelled = ModelCallCancellation.isCancellation(error)
                let message = cancelled ? "本次已停止，已完成的分析已保存；可以继续发现。"
                    : ((error as? ReminderDiscoveryError)?.errorDescription ?? "本次模型分析未完成，已有提醒和已完成进度已保留。请重试或检查模型连接。")
                state = await store.snapshot()
                reminderDiscoveryStatus = cancelled ? .cancelled(message) : .failed(message)
                finishTask(taskID, state: cancelled ? .cancelled : .failed, message: message, error: error)
                if announce { noticeMessage = message }
                if !cancelled { recordError(error, source: "Reminders", message: "模型待办分析未完成，已有提醒保留") }
            }
        }
    }

    private func updateReminderDiscovery(_ progress: ReminderDiscoveryProgress, runID: UUID, taskID: UUID) {
        guard reminderDiscoveryRunID == runID, reminderDiscoveryTask?.isCancelled != true else { return }
        reminderDiscoveryProgress = progress
        reminderDiscoveryStatus = .searching(eligibleRecordCount: progress.totalRecords, analyzingRecordCount: progress.totalRecords)
        updateTask(taskID, phase: progress.phase, detail: "已保存 \(progress.completedRecords)/\(progress.totalRecords) 条记录的分析结果")
    }

    func approveReminder(_ reminder: ReminderCandidate, dueAt: Date, recurrence: ReminderRecurrence = .none) {
        guard dueAt > Date.now else {
            recordDiagnostic(.warning, source: "Reminders", message: "提醒时间不是未来时间")
            return
        }
        // A new reminder draft has no persisted row yet.
        guard completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            do {
                var updated = ReminderTimeline.rescheduling(reminder, dueAt: dueAt, recurrence: recurrence)
                let granted = try await reminderCreationScheduler.requestAuthorization()
                reminderNotificationsAllowed = granted
                guard granted else {
                    updated.status = .proposed
                    try await store.updateReminder(updated)
                state = await store.snapshot()
                reminderDeliveryStates.removeValue(forKey: updated.id)
                    noticeMessage = "事项已保存为待确认；系统通知未授权，尚未安排提醒。"
                    return
                }
                // schedule() already confirms the request is in the system queue.
                try await reminderCreationScheduler.schedule(updated)
                var learningProfile = state.reminderLearningProfile
                learningProfile.record(
                    .confirmed(hour: Calendar.current.component(.hour, from: dueAt)),
                    semanticKey: reminderSemanticKey(updated)
                )
                do {
                    try await store.updateReminder(updated, learningProfile: learningProfile)
                } catch {
                    reminderCreationScheduler.cancel(updated)
                    throw error
                }
            state = await store.snapshot()
            reminderDeliveryStates[updated.id] = .pending
                noticeMessage = "提醒已安排，将在 \(dueAt.formatted(date: .abbreviated, time: .shortened)) 推送。"
            } catch {
                noticeMessage = (error as? ReminderNotificationError)?.errorDescription ?? "安排提醒失败，请重试。"
                recordError(error, source: "Reminders", message: "安排提醒失败")
            }
        }
    }

    package func createPlannedTask(title: String, detail: String, now: Date = .now, timeZone: TimeZone = .current) async throws -> ReminderCreationResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw ReminderCreationError.invalidInput }
        var task = ReminderCandidate(
            title: cleanTitle,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            dueAt: nil,
            sourceCaptureIDs: [],
            confidence: 1,
            status: .planned,
            createdAt: now,
            updatedAt: now,
            origin: .manual,
            recurrence: .none,
            semanticKey: String(
                cleanTitle
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .filter { $0.isLetter || $0.isNumber }
            )
        )
        task.acceptedAt = now
        task.plannedForDay = LocalDay(now, timeZone: timeZone)
        do { try await store.updateReminder(task) }
        catch {
            recordError(error, source: "Reminders", message: "手动待办保存失败")
            throw ReminderCreationError.saveFailed
        }
        state = await store.snapshot()
        let result = ReminderCreationResult(reminder: task, notificationIssue: nil)
        noticeMessage = result.message
        return result
    }

    package func createReminder(title: String, detail: String, dueAt: Date, recurrence: ReminderRecurrence) async throws -> ReminderCreationResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, dueAt > .now else { throw ReminderCreationError.invalidInput }
        var reminder = ReminderCandidate(
            title: cleanTitle,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            dueAt: dueAt,
            sourceCaptureIDs: [],
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: recurrence,
            semanticKey: String(
                cleanTitle
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .filter { $0.isLetter || $0.isNumber }
            )
        )
        // Persist the user's text before asking macOS for notification permission.
        // A denied or unavailable notification service must never lose the reminder.
        do { try await store.updateReminder(reminder) }
        catch {
            recordError(error, source: "Reminders", message: "手动提醒保存失败")
            throw ReminderCreationError.saveFailed
        }
        state = await store.snapshot()
        do {
            guard try await reminderCreationScheduler.requestAuthorization() else { throw ReminderNotificationError.authorizationRequired }
            guard dueAt > .now else { throw ReminderCreationError.invalidInput }
            reminder = ReminderTimeline.rescheduling(reminder, dueAt: dueAt, recurrence: recurrence)
            try await reminderCreationScheduler.schedule(reminder)
            do {
                var profile = await store.snapshot().reminderLearningProfile
                profile.record(.confirmed(hour: Calendar.current.component(.hour, from: dueAt)), semanticKey: reminder.semanticKey)
                try await store.updateReminder(reminder, learningProfile: profile)
            }
            catch { reminderCreationScheduler.cancel(reminder); throw ReminderCreationError.scheduleSaveFailed }
            state = await store.snapshot()
            let result = ReminderCreationResult(reminder: reminder, notificationIssue: nil)
            noticeMessage = result.message
            return result
        } catch {
            // The durable proposed record remains retryable under To confirm, with its date and text.
            state = await store.snapshot()
            guard let saved = state.reminders.first(where: { $0.id == reminder.id }) else { throw ReminderCreationError.saveFailed }
            recordError(error, source: "Reminders", message: "手动提醒已保存，系统通知尚未安排")
            let issue = (error as? ReminderNotificationError)?.errorDescription
                ?? (error as? ReminderCreationError)?.errorDescription
                ?? ReminderCreationError.scheduleSaveFailed.localizedDescription
            let result = ReminderCreationResult(reminder: saved, notificationIssue: issue)
            noticeMessage = result.message
            return result
        }
    }

    func dismissReminder(_ reminder: ReminderCandidate) {
        let previous = reminder
        let previousProfile = state.reminderLearningProfile
        guard state.reminders.contains(reminder), completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            do {
                var updated = reminder
                if reminder.status == .proposed {
                    updated.status = .dismissed
                    updated.dismissedUntil = Calendar.current.date(byAdding: .day, value: 30, to: .now)
                } else {
                    updated.status = .cancelled
                }
                updated.updatedAt = .now
                updated.closedAt = updated.updatedAt
                var learningProfile = previousProfile
                if reminder.status == .proposed {
                    learningProfile.record(.dismissed, semanticKey: reminderSemanticKey(updated))
                }
                try await store.updateReminder(updated, learningProfile: learningProfile)
                reminderCreationScheduler.cancel(updated)
                state = await store.snapshot()
                reminderDeliveryStates.removeValue(forKey: updated.id)
                if reminder.status == .proposed {
                    addedTodayUndo = nil
                    let shortTitle = LocalBriefing.conciseHeadline(reminder.title, limit: 24)
                    todayUndo = TodayUndoNotice(
                        label: RecallLocalization.both("已忽略「\(shortTitle)」", "Dismissed “\(shortTitle)”"),
                        kind: .dismissedReminder(previous: previous, previousProfile: previousProfile)
                    )
                } else {
                    noticeMessage = reminder.status == .planned ? "已取消这条待办。" : "提醒已取消，系统通知已撤回。"
                }
            } catch {
                recordError(error, source: "Reminders", message: "更新提醒状态失败")
            }
        }
    }


    package func completeReminder(_ reminder: ReminderCandidate) {
        guard reminder.status == .planned || reminder.status.needsNotification,
              state.reminders.contains(reminder), completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            let updated = ReminderTimeline.completing(reminder)
            var scheduledNext = false
            do {
                if updated.status == .scheduled {
                    do {
                        try await reminderCreationScheduler.schedule(updated)
                        scheduledNext = true
                    } catch { recordError(error, source: "Reminders", message: "下次重复提醒未写入系统通知") }
                }
                try await store.completeReminder(reminder, updated: updated, semanticKey: reminderSemanticKey(updated))
                if updated.status == .scheduled, let nextDueAt = updated.dueAt {
                    reminderDeliveryStates[updated.id] = scheduledNext ? .pending : .notFound
                    noticeMessage = scheduledNext
                        ? "本次已完成，下次将在 \(nextDueAt.formatted(date: .abbreviated, time: .shortened)) 提醒。"
                        : "本次已完成。系统通知未开启，下次提醒暂不会推送。"
                } else {
                    reminderCreationScheduler.cancel(updated)
                    reminderDeliveryStates.removeValue(forKey: updated.id)
                    noticeMessage = "提醒已完成。"
                }
                state = await store.snapshot()
            } catch {
                state = await store.snapshot()
                if scheduledNext {
                    reminderCreationScheduler.cancel(updated)
                    if let current = state.reminders.first(where: { $0.id == reminder.id }), current.status.needsNotification {
                        try? await reminderCreationScheduler.schedule(current)
                    }
                }
                noticeMessage = "未能保存完成状态，请重试。"
                recordError(error, source: "Reminders", message: "完成提醒失败")
            }
        }
    }

    package func snoozeReminder(_ reminder: ReminderCandidate, until dueAt: Date) {
        guard dueAt > .now else { return }
        guard state.reminders.contains(reminder), completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            do {
                let updated = ReminderTimeline.snoozing(reminder, until: dueAt)
                var learningProfile = state.reminderLearningProfile
                learningProfile.record(
                    .snoozed(hour: Calendar.current.component(.hour, from: dueAt)),
                    semanticKey: reminderSemanticKey(updated)
                )
                try await reminderCreationScheduler.schedule(updated)
                do {
                    try await store.updateReminder(updated, learningProfile: learningProfile)
                } catch {
                    try? await reminderCreationScheduler.schedule(reminder)
                    throw error
                }
                state = await store.snapshot()
                reminderDeliveryStates[updated.id] = .pending
                let series = reminder.recurrence == .none ? "" : "，之后仍按\(reminder.recurrence.title)的原时间提醒"
                noticeMessage = "已稍后到 \(dueAt.formatted(date: .abbreviated, time: .shortened))\(series)。"
            } catch {
                noticeMessage = (error as? ReminderNotificationError)?.errorDescription ?? "稍后提醒未能安排，原提醒保留。"
                recordError(error, source: "Reminders", message: "稍后提醒失败")
            }
        }
    }

    func removeReminder(_ reminder: ReminderCandidate) {
        guard state.reminders.contains(reminder), completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            do {
                try await store.removeReminders(ids: Set([reminder.id]))
                reminderCreationScheduler.cancel(reminder)
                state = await store.snapshot()
                reminderDeliveryStates.removeValue(forKey: reminder.id)
            } catch {
                recordError(error, source: "Reminders", message: "移除提醒失败")
            }
        }
    }

    package func restoreReminderHistory(_ ids: Set<UUID>) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                let count = try await store.restoreReminderHistory(ids: ids)
                state = await store.snapshot()
                noticeMessage = count > 0 ? "已恢复 \(count) 条到待确认；选择时间后才会通知。" : "记录状态已变化，请刷新后查看。"
            } catch {
                noticeMessage = (error as? ReminderHistoryError)?.errorDescription ?? "恢复未完成，请重试。"
                recordError(error, source: "Reminders", message: "恢复历史提醒失败")
            }
        }
    }

    package func deleteReminderHistory(_ ids: Set<UUID>, onlyDismissed: Bool) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                let count = try await store.removeReminderHistory(ids: ids, onlyDismissed: onlyDismissed)
                state = await store.snapshot()
                noticeMessage = "已清理 \(count) 条历史记录，原始记忆已保留。"
            } catch {
                noticeMessage = "清理历史记录未完成，请重试。原始记忆已保留。"
                recordError(error, source: "Reminders", message: "清理历史提醒失败")
            }
        }
    }

    func setReminderApplication(_ source: ReminderSourceChoice, disabled: Bool) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                try await store.setReminderApplication(source, disabled: disabled)
                await refresh()
                noticeMessage = disabled ? "不再从“\(source.title)”识别待办，已有提醒和原始记录保留。" : "已恢复从“\(source.title)”识别待办。"
            } catch {
                noticeMessage = "来源设置未保存，请重试。"
                recordError(error, source: "Reminders", message: "保存提醒来源设置失败")
            }
        }
    }

    /// Notification buttons can arrive before the archive loads on a cold launch; queue them instead of dropping.
    package func handleReminderNotificationAction(id: UUID, action: String) {
        guard !isLoadingSavedState else { pendingReminderActions.append((id, action)); return }
        guard let reminder = state.reminders.first(where: { $0.id == id }) else { return }
        switch action {
        case LocalNotificationScheduler.completeActionIdentifier:
            completeReminder(reminder)
        case LocalNotificationScheduler.snoozeHourActionIdentifier:
            snoozeReminder(reminder, until: .now.addingTimeInterval(60 * 60))
        case LocalNotificationScheduler.snoozeTomorrowActionIdentifier:
            snoozeReminder(reminder, until: ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour))
        default:
            // Tapping the notification itself opens and highlights the reminder.
            destination = .reminder(id)
        }
    }

    func drainPendingReminderActions() {
        let queued = pendingReminderActions; pendingReminderActions = []
        for item in queued { handleReminderNotificationAction(id: item.id, action: item.action) }
    }

    func confirmAllProposedForToday() {
        Task {
            do {
                let count = try await store.addAllProposedToToday()
                state = await store.snapshot()
                noticeMessage = count > 0 ? "已确认 \(count) 项待办，进入「待处理」（未设提醒）。" : "待确认事项已变化，请刷新后重试。"
            } catch {
                noticeMessage = "未能确认全部待办，请重试。"
                recordError(error, source: "Reminders", message: "批量确认待办失败")
            }
        }
    }

    private func reminderSemanticKey(_ reminder: ReminderCandidate) -> String {
        if !reminder.semanticKey.isEmpty { return reminder.semanticKey }
        return String(
            reminder.title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
    }

    func dismissAllProposedReminders() {
        Task {
            do {
                let dismissedCount = try await store.dismissAllProposedReminders()
                state = await store.snapshot()
                noticeMessage = dismissedCount > 0
                    ? "已忽略 \(dismissedCount) 项待确认待办。"
                    : "当前没有待确认待办。"
            } catch {
                recordError(error, source: "Reminders", message: "批量忽略提醒失败")
            }
        }
    }

}
