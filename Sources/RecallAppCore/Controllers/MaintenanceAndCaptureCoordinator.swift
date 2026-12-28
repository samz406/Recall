import AppKit
import Foundation
import Observation
import RecallKit

/// Owns capture recording, event rules, enter-key monitor status, background tasks,
/// archive safety/backup status, memory maintenance, and the unified `BackgroundMaintenanceScheduler`.
@Observable
@MainActor
package final class MaintenanceAndCaptureCoordinator {
    package let scheduler = BackgroundMaintenanceScheduler()
    var isRecording = false
    var enterKeyMonitorStatus: GlobalEnterKeyRecorderStatus = .disabled
    var archiveBackupPending = false
    var pendingFileCleanupCount = 0
    var isClearingAllData = false
    var isOrganizingMemory = false
    var memoryMaintenanceMessage: String?
    var tasks: [RecallTaskStatus] = []
    var taskRetryActions: [UUID: () -> Void] = [:]
    var diagnosticEntries: [RecallDiagnosticEntry] = []

    @ObservationIgnored let enterKeyRecorder = GlobalEnterKeyRecorder()
    @ObservationIgnored var memoryMaintenanceTask: Task<Void, Never>?
    @ObservationIgnored var memoryMaintenanceAfter: Date = .distantPast
    @ObservationIgnored var recentlyDeletedRetryAfter: Date?
    @ObservationIgnored var isPurgingRecentlyDeleted = false
    @ObservationIgnored var captureUnderstandingTask: Task<Void, Never>?
    @ObservationIgnored var lastIdleUnderstandingRevision: UInt64?
    @ObservationIgnored var summaryFeedbackTask: Task<Void, Never>?
    @ObservationIgnored var personaProfileTask: Task<Void, Never>?
    @ObservationIgnored var resignActiveObserver: NSObjectProtocol?
    @ObservationIgnored var willTerminateObserver: NSObjectProtocol?

    package init(diagnosticEntries: [RecallDiagnosticEntry] = []) {
        self.diagnosticEntries = diagnosticEntries
    }
}

@MainActor
extension RecallAppModel {
    func startMemoryMaintenance() {
        guard memoryMaintenanceTask == nil, !isThinking, !isGeneratingDailySummary, !isGeneratingWeeklyReview,
              topicReviewTask == nil, Date.now >= memoryMaintenanceAfter else { return }
        memoryMaintenanceTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.memoryMaintenanceTask = nil }
            let didMutate = await self.maintainMemoryWithResult()
            guard !Task.isCancelled else { return }
            if didMutate {
                self.rebuildMatterFiles()
            }
        }
    }

    func maintainMemory(force: Bool = false) async {
        _ = await maintainMemoryWithResult(force: force)
    }

    @discardableResult
    private func maintainMemoryWithResult(force: Bool = false) async -> Bool {
        guard !isOrganizingMemory, force || Date.now >= memoryMaintenanceAfter else { return false }
        isOrganizingMemory = true
        defer { isOrganizingMemory = false }
        memoryMaintenanceAfter = Date.now.addingTimeInterval(5 * 60)
        do {
            let revBefore = await store.currentArchiveRevision()
            let before = await store.snapshot()
            let didOrganize = try await store.organizeMemoryInBackground(force: force, pruningExpired: true)
            try Task.checkCancellation()
            guard didOrganize else { return false }
            let paths = (await store.snapshot()).memoryKnowledge.pendingScreenshotDeletions
            _ = try await store.queueOrphanScreenshots()
            _ = try await store.retryPendingFileCleanup()
            var cleaned: [String] = []
            var failed = false
            for path in paths {
                do { try storage.deleteScreenshot(relativePath: path); cleaned.append(path) }
                catch { failed = true; recordError(error, source: "Memory", message: "到期截图清理失败，将重试") }
            }
            if !cleaned.isEmpty { try await store.finishScreenshotCleanup(paths: cleaned) }
            let revAfter = await store.currentArchiveRevision()
            let after = await store.snapshot()
            if revAfter != revBefore || force {
                state = after
            }
            if await store.memoryIndexNeedsRebuild() {
                recordDiagnostic(.warning, source: "Memory", message: "本地索引暂不可用，已回退内存检索，将重建索引")
                memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
            }
            let remaining = Set(after.reminders.map(\.id))
            for reminder in before.reminders where !remaining.contains(reminder.id) { notificationScheduler.cancel(reminder) }
            if failed { memoryMaintenanceAfter = Date.now.addingTimeInterval(60) }
            if force {
                memoryMaintenanceMessage = await Task.detached(priority: .utility) {
                    MemoryOrganizationSummary(state: after).message
                }.value
            }
            return revAfter != revBefore || force
        } catch let error where ModelCallCancellation.isCancellation(error) {
            // Foreground reviews preempt optional local organization; the next idle cycle resumes it.
            memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
            return false
        } catch {
            memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
            recordError(error, source: "Memory", message: "记忆整理或到期清理失败，将重试")
            memoryMaintenanceMessage = "暂未完成整理，稍后会自动重试。"
            return false
        }
    }


    /// 到期时间触发清理；睡眠或应用不在前台时错过的触发在重新激活时补跑。
    func armRecentlyDeletedTimer() {
        maintenanceCoordinator.scheduler.cancel(id: .recentlyDeleted)
        let expiry = state.recentlyDeletedMemories.map(\.expiresAt).min()
        let pending = !(state.pendingFileDeletions ?? []).isEmpty || state.pendingRecoveryCleanup == true
        let deadline = pending ? min(expiry ?? Date.now, Date.now) : expiry
        guard let expiry = deadline else { return }
        let now = Date.now
        let nextAttempt = expiry <= now ? max(now, recentlyDeletedRetryAfter ?? now) : expiry
        maintenanceCoordinator.scheduler.schedule(id: .recentlyDeleted, interval: max(1, nextAttempt.timeIntervalSince(now)), repeats: false) { [weak self] in
            await self?.cleanupExpiredRecentlyDeleted()
        }
    }

    func cleanupExpiredRecentlyDeleted() async {
        guard !isPurgingRecentlyDeleted else { return }
        isPurgingRecentlyDeleted = true
        defer {
            isPurgingRecentlyDeleted = false
            armRecentlyDeletedTimer()
        }
        do {
            let revBefore = await store.currentArchiveRevision()
            _ = try await store.queueOrphanScreenshots()
            if await store.backupPending { try await store.retryArchiveBackup() }
            let count = try await store.purgeExpiredRecentlyDeleted()
            let cleanup = try await store.retryPendingFileCleanup()
            pendingFileCleanupCount = cleanup.pendingCount
            if cleanup.pendingCount > 0 {
                recentlyDeletedRetryAfter = Date.now.addingTimeInterval(60)
                recordDiagnostic(.warning, source: "MemoryGovernance", message: "文件清理未完成，将自动重试", metadata: ["pendingCount": String(cleanup.pendingCount)])
            }
            archiveBackupPending = await store.backupPending
            let revAfter = await store.currentArchiveRevision()
            if revAfter != revBefore || count > 0 {
                state = await store.snapshot()
            }
            if cleanup.pendingCount == 0 && !archiveBackupPending { recentlyDeletedRetryAfter = nil }
            else if archiveBackupPending { recentlyDeletedRetryAfter = Date.now.addingTimeInterval(60) }
            if count > 0 {
                if let undo = deletionUndoNotice, undo.expiresAt <= .now { deletionUndoNotice = nil }
                recordDiagnostic(.info, source: "MemoryGovernance", message: "到期内容已永久清理", metadata: ["count": String(count)])
            }
        } catch {
            recentlyDeletedRetryAfter = Date.now.addingTimeInterval(15 * 60)
            recordError(error, source: "MemoryGovernance", message: "到期内容清理失败，将自动重试")
        }
    }


    func clearDiagnosticLog() {
        diagnosticLog.clear()
        diagnosticEntries = diagnosticLog.entries
    }

    func recordDiagnostic(
        _ level: RecallDiagnosticLevel,
        source: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        diagnosticLog.record(level, source: source, message: message, metadata: metadata)
        diagnosticEntries = diagnosticLog.entries
    }

    func recordError(_ error: Error, source: String, message: String) {
        var metadata = ["error": recallSafeErrorCode(error)]
        if let failure = error as? LLMResponseFailure { metadata.merge(failure.diagnosticMetadata) { current, _ in current } }
        recordDiagnostic(.error, source: source, message: message, metadata: metadata)
    }

    func updateEnterKeyRecorder() {
        guard let rule = state.rules.first(where: { $0.template == .enterKeyTrigger }) else {
            enterKeyRecorder.stop()
            enterKeyMonitorStatus = .disabled
            return
        }
        let shouldMonitor = rule.isEnabled && !state.privacy.screenCapturePaused
        let nextStatus = enterKeyRecorder.update(isEnabled: shouldMonitor) { [weak self] in
            guard let self else { return }
            guard let currentRule = self.state.rules.first(where: { $0.template == .enterKeyTrigger }), currentRule.isEnabled else { return }
            self.recordDiagnostic(.info, source: "GlobalEnter", message: "收到其他应用的 Enter 事件", metadata: ["scope": currentRule.scope.rawValue])
            self.record(rule: currentRule, diagnosticSource: "GlobalEnter")
        }
        if enterKeyMonitorStatus != nextStatus {
            recordDiagnostic(
                nextStatus == .inputMonitoringPermissionRequired ? .warning : .info,
                source: "GlobalEnter",
                message: "跨应用 Enter 监听状态更新：\(nextStatus.title)",
                metadata: ["ruleEnabled": rule.isEnabled ? "true" : "false", "capturePaused": state.privacy.screenCapturePaused ? "true" : "false"]
            )
        }
        enterKeyMonitorStatus = nextStatus
    }

    func updateRule(_ updatedRule: EventRule) {
        var rules = state.rules
        guard let index = rules.firstIndex(where: { $0.id == updatedRule.id }) else { return }
        rules[index] = updatedRule
        state.rules = rules
        updateEnterKeyRecorder()
        persistRules(rules)
        if updatedRule.template == .enterKeyTrigger && updatedRule.isEnabled {
            switch enterKeyMonitorStatus {
            case .monitoring:
                noticeMessage = "Enter 键记录已启用，正在监听 Recall 以外应用中的 Enter 键。"
            case .inputMonitoringPermissionRequired:
                noticeMessage = "Enter 键记录已启用，但需要在系统设置中允许 Recall 的输入监控和辅助功能权限。"
            case .disabled:
                break
            }
        }
        if updatedRule.template == .dailyReview {
            noticeMessage = updatedRule.isEnabled
                ? "“定时个人回顾”事件可手动记录；自动每日回顾请在“设置”中单独开启。"
                : "已关闭手动定时个人回顾事件。"
        }
    }

    func checkEnterKeyMonitor() {
        recordDiagnostic(.info, source: "GlobalEnter", message: "用户请求检查跨应用权限")
        enterKeyRecorder.requestRequiredPermissions()
        updateEnterKeyRecorder()
        switch enterKeyMonitorStatus {
        case .monitoring:
            noticeMessage = "键盘输入监控已可用：Recall 正在监听其他应用中的 Enter 键。"
        case .inputMonitoringPermissionRequired:
            noticeMessage = "尚未获得跨应用键盘监听权限。请在系统设置 → 隐私与安全性中允许 Recall 的“输入监控”和“辅助功能”，然后回到此处再次检查。"
        case .disabled:
            noticeMessage = "请先启用“Enter 键触发记录”规则。"
        }
    }

    func toggleRule(_ rule: EventRule, isEnabled: Bool) {
        var updated = rule
        updated.isEnabled = isEnabled
        updateRule(updated)
    }

    private func persistRules(_ rules: [EventRule]) {
        Task {
            do {
                try await store.updateRules(rules)
                await refresh()
            } catch {
                recordError(error, source: "Rules", message: "保存记录规则失败")
            }
        }
    }

    package func requestScreenRecordingAccess() {
        let granted = ScreenCaptureService().requestScreenRecordingAccess()
        recordDiagnostic(granted ? .info : .warning, source: "ScreenCapture", message: granted ? "屏幕权限检查通过" : "屏幕权限检查未通过")
        noticeMessage = granted ? "屏幕记录权限已可用。" : "请在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”中允许 Recall。"
    }

    package func record(rule: EventRule, userText: String? = nil, diagnosticSource: String = "Capture", targetOverride: CaptureTarget? = nil, backgroundFeedback: Bool = false) {
        guard !isRecording else { return }
        guard !isShowingOnboardingSample else { noticeMessage = RecallLocalization.both("请先退出样例，再保存真实记录。", "Leave the sample before saving a real record."); return }
        if rule.template == .dailyReview {
            guard rule.isEnabled else { noticeMessage = "请先启用这条记录规则。"; return }
            generateDailyReview(on: .now)
            return
        }
        isRecording = true
        captureFeedback.dismiss()
        noticeMessage = nil
        recordDiagnostic(
            .info,
            source: diagnosticSource,
            message: "开始记录",
            metadata: ["eventTemplate": rule.template.rawValue, "scope": rule.scope.rawValue]
        )
        let target = targetOverride ?? CaptureTargetResolver.current()
        Task {
            var saved: CaptureRecord?
            defer {
                isRecording = false
                // Every record started outside the main window gets the floating panel, success or failure.
                if backgroundFeedback {
                    if let saved { showSavedFeedback(saved, target: target) }
                    else if let message = noticeMessage { captureFeedback.show(RecallLocalization.text(message), target: target) }
                }
            }
            do {
                let record = try await pipeline.record(using: rule, userText: userText, targetOverride: target)
                saved = record
                await refresh()
                recordDiagnostic(
                    .info,
                    source: diagnosticSource,
                    message: "记录已写入时间线",
                    metadata: ["eventTemplate": record.eventTemplate.rawValue, "hasScreenshot": record.imageRelativePath == nil ? "false" : "true"]
                )
                noticeMessage = Self.savedMessage(for: record) + (record.summary.map { "：" + $0 } ?? "")
            } catch CapturePipelineError.screenRecordingPermissionRequired {
                recordDiagnostic(.warning, source: diagnosticSource, message: "屏幕权限不可用", metadata: ["eventTemplate": rule.template.rawValue])
                // 记录失败不应阻塞其他本地功能；提醒发现只读取已有记录，无需此权限。
                noticeMessage = "未能截图记录：如需保存屏幕内容，请在系统设置中允许屏幕与系统音频录制。"
            } catch CapturePipelineError.suppressedByUser {
                noticeMessage = CapturePipelineError.suppressedByUser.localizedDescription
                recordDiagnostic(.info, source: diagnosticSource, message: "内容命中本地忽略规则，已跳过")
            } catch {
                recordDiagnostic(.error, source: diagnosticSource, message: "记录失败", metadata: ["eventTemplate": rule.template.rawValue, "error": recallSafeErrorCode(error)])
                noticeMessage = error is CapturePipelineError || error is CredentialError ? error.localizedDescription : RecallLocalization.both("未能保存记录，请检查屏幕权限或重试。", "Unable to save. Check Screen Recording permission or try again.")
            }
        }
    }

    func deletionImpact(for captures: [CaptureRecord]) -> MemoryDeletionImpact {
        MemoryGovernance.impact(of: Set(captures.map(\.id)), in: state)
    }

    func deleteCaptures(
        _ captures: [CaptureRecord],
        reason: MemoryDeletionReason,
        suppressSimilar: Bool
    ) {
        let ids = Set(captures.map(\.id))
        let derivedReminders = state.reminders.filter { reminder in
            reminder.origin != .manual && ids.contains(where: reminder.sourceCaptureIDs.contains)
        }
        Task {
            do {
                guard let transaction = try await store.moveCapturesToRecentlyDeleted(
                    ids: ids,
                    reason: reason,
                    suppressSimilar: suppressSimilar
                ) else { return }
                notificationScheduler.cancelAll(derivedReminders)
                await refresh()
                deletionUndoNotice = transaction
                scheduleDerivedDataRebuild(after: transaction)
            } catch {
                recordError(error, source: "Capture", message: "删除记录失败")
            }
        }
    }

    func deleteCapture(_ capture: CaptureRecord) {
        deleteCaptures([capture], reason: .noLongerNeeded, suppressSimilar: false)
    }

    func deleteDailySummary(_ summary: DailySummary) {
        Task {
            do {
                guard let transaction = try await store.moveDailySummaryToRecentlyDeleted(id: summary.id) else { return }
                await refresh()
                deletionUndoNotice = transaction
            } catch {
                recordError(error, source: "DailySummary", message: "删除每日回顾失败")
            }
        }
    }

    func removeSummaryItem(_ item: DailySummaryItem, from summary: DailySummary, reason: MemoryDeletionReason) {
        Task {
            do {
                guard let transaction = try await store.removeDailySummaryItem(
                    summaryID: summary.id,
                    itemID: item.id,
                    reason: reason
                ) else { return }
                await refresh()
                deletionUndoNotice = transaction
            } catch {
                recordError(error, source: "DailySummary", message: "移除总结条目失败")
            }
        }
    }

    func forgetSources(for item: DailySummaryItem, in summary: DailySummary, reason: MemoryDeletionReason, suppressSimilar: Bool) {
        let ids = Set(item.evidenceIDs.isEmpty ? summary.sourceCaptureIDs : item.evidenceIDs)
        let captures = state.captures.filter { ids.contains($0.id) }
        deleteCaptures(captures, reason: reason, suppressSimilar: suppressSimilar)
    }

    func restoreRecentlyDeleted(_ item: RecentlyDeletedMemory) {
        Task {
            do {
                guard let restored = try await store.restoreRecentlyDeleted(id: item.id) else { return }
                await refresh()
                if deletionUndoNotice?.id == item.id { deletionUndoNotice = nil }
                for reminder in restored.reminders where reminder.status == .scheduled || reminder.status == .snoozed {
                    try? await notificationScheduler.schedule(reminder)
                }
                noticeMessage = "已恢复“\(restored.label)”。"
            } catch RecentlyDeletedRestoreError.expired {
                await cleanupExpiredRecentlyDeleted()
                noticeMessage = "已超过 7 天恢复期限，无法恢复。"
            } catch {
                recordError(error, source: "MemoryGovernance", message: "恢复删除内容失败")
            }
        }
    }

    func undoLastDeletion() {
        guard let item = deletionUndoNotice else { return }
        restoreRecentlyDeleted(item)
    }

    func dismissDeletionUndoNotice() {
        deletionUndoNotice = nil
    }

    func permanentlyDelete(_ item: RecentlyDeletedMemory) {
        Task {
            do {
                try await store.purgeRecentlyDeleted(id: item.id)
                await refresh()
                if deletionUndoNotice?.id == item.id { deletionUndoNotice = nil }
                noticeMessage = "已永久删除。"
            } catch {
                recordError(error, source: "MemoryGovernance", message: "永久删除失败")
            }
        }
    }

    func removeSuppressionRule(_ rule: MemorySuppressionRule) {
        Task {
            do {
                try await store.removeSuppressionRule(id: rule.id)
                await refresh()
            } catch {
                recordError(error, source: "MemoryGovernance", message: "删除忽略规则失败")
            }
        }
    }

    func scheduleDerivedDataRebuild(after transaction: RecentlyDeletedMemory) {
        guard !transaction.affectedDays.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))
            let current = await store.snapshot()
            guard current.recentlyDeletedMemories.contains(where: { $0.id == transaction.id }) else { return }
            guard current.allowsModelTextProcessing, dailyReviewResponderOverride != nil || dailySummaryResponder() != nil else { return }
            let calendar = Calendar.current
            let liveDays = eligibleDailyReviewRecordDays(in: current, calendar: calendar)
            let rebuildable = transaction.affectedDays.map { calendar.startOfDay(for: $0) }.filter { liveDays.contains($0) }
            guard !rebuildable.isEmpty else { return }
            enqueueDailyReviews(rebuildable, reason: .rebuildAfterDeletion)
        }
    }


    package func updatePrivacy(_ privacy: PrivacySettings) {
        var previewState = state
        previewState.privacy = privacy
        if !previewState.allowsModelTextProcessing {
            clearQueuedWeeklyReviews()
            personaProfileTask?.cancel()
            Task { await PeriodReviewFromDaily.discardRetryCheckpoints() }
        }
        state.privacy = privacy
        updateEnterKeyRecorder()
        Task {
            do {
                try await store.updatePrivacy(privacy)
                await refresh()
            } catch {
                recordError(error, source: "Privacy", message: "保存隐私设置失败")
            }
        }
    }


    func updateLLM(configuration: LLMConfiguration, apiKey: String?) {
        Task {
            do {
                var updatedConfiguration = configuration
                if let apiKey, !apiKey.isEmpty {
                    updatedConfiguration.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                try await store.updateLLMConfiguration(updatedConfiguration)
                await refresh()
                noticeMessage = configuration.provider == .localOnly
                    ? "已切换为仅本地离线模式；正式回顾需要启用本机或云端模型。"
                    : (configuration.isLocalEndpoint
                        ? "已保存本机模型配置（文字不离开这台 Mac）。"
                        : "模型配置已保存；允许云端文本使用后，只发送当前任务需要的脱敏文本。")
            } catch {
                recordError(error, source: "Model", message: "保存模型配置失败")
            }
        }
    }

    /// 模型连接表单的提交入口。本机模型（localhost/127.0.0.1）只启用 localModelEnabled，不污染 cloudUseEnabled。
    func saveModelConnection(
        configuration: LLMConfiguration,
        apiKey: String,
        excludedBundleIdentifiers: Set<String>,
        enableDailyAutoReview: Bool? = nil
    ) {
        Task {
            do {
                let cleanedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                var updatedConfiguration = configuration
                if !cleanedKey.isEmpty {
                    updatedConfiguration.apiKey = cleanedKey
                }
                var privacy = state.privacy
                privacy.excludedBundleIdentifiers = excludedBundleIdentifiers
                if updatedConfiguration.isLocalEndpoint {
                    privacy.localModelEnabled = true
                } else if updatedConfiguration.provider != .localOnly {
                    privacy.cloudUseEnabled = true
                }
                try await store.updatePrivacy(privacy)
                try await store.updateLLMConfiguration(updatedConfiguration)
                if let enableDailyAutoReview, enableDailyAutoReview, !state.dailySummarySettings.isEnabled {
                    var daily = state.dailySummarySettings
                    daily.isEnabled = true
                    try await store.updateDailySummarySettings(daily)
                }
                await refresh()
                noticeMessage = updatedConfiguration.isLocalEndpoint
                    ? RecallLocalization.both("已连接本机模型 \(updatedConfiguration.model)（文字不离开这台 Mac）。", "Connected local model \(updatedConfiguration.model) (stays on this Mac).")
                    : RecallLocalization.both("模型连接已保存；下一次回顾与“问一问”将使用 \(updatedConfiguration.model)。", "Model connection saved; reviews and Ask will now use \(updatedConfiguration.model).")
            } catch {
                recordError(error, source: "Model", message: "保存模型连接失败")
            }
        }
    }

    func clearAllData() {
        guard !isClearingAllData else { return }
        isClearingAllData = true
        stopChat()
        cancelDailyReview()
        wakeRefreshTask?.cancel()
        maintenanceCoordinator.scheduler.cancelAll()
        scheduledDailyTransientRetries.removeAll()
        scheduledDailyRetryAfter.removeAll()
        clearQueuedWeeklyReviews()
        cancelWeeklyReview()
        cancelReminderDiscovery()
        captureUnderstandingTask?.cancel()
        summaryFeedbackTask?.cancel()
        memoryMaintenanceTask?.cancel()
        topicReviewTask?.cancel()
        Task {
            defer { isClearingAllData = false }
            do {
                let reminders = state.reminders
                try await store.clearAllMemoryData()
                await PeriodReviewFromDaily.discardRetryCheckpoints()
                notificationScheduler.cancelAll(reminders)
                await cleanupExpiredRecentlyDeleted()
                await refresh()
                deletionUndoNotice = nil
                noticeMessage = pendingFileCleanupCount == 0
                    ? RecallLocalization.both("已删除全部本地记忆记录和应用管理的备份。", "Local memory and app-managed backups have been cleared.")
                    : RecallLocalization.both("记忆已移除，仍有文件待清理。将自动重试，也可在设置中重试。", "Memory is removed. Some files still need cleanup; Recall will retry. You can also retry in Settings.")
            } catch { recordError(error, source: "Data", message: "清除本地数据失败") }
        }
    }

    /// Schedules a debounced SQLite recovery mirror refresh after 30 seconds of idle time
    /// when a backup is pending, avoiding per-write full database copies on the hot path.
    func scheduleIdleRecoveryMirrorRefresh() {
        guard !isPreview, archiveBackupPending else {
            maintenanceCoordinator.scheduler.cancel(id: .idleRecoveryMirror)
            return
        }
        maintenanceCoordinator.scheduler.schedule(id: .idleRecoveryMirror, interval: 30, repeats: false) { [weak self] in
            await self?.flushRecoveryMirrorIfNeeded()
        }
    }

    func flushRecoveryMirrorIfNeeded() async {
        guard !isPreview, archiveBackupPending else { return }
        do {
            try await store.retryArchiveBackup()
            archiveBackupPending = await store.backupPending
        } catch {
            recordError(error, source: "Backup", message: "后台刷新本地恢复镜像失败，将在空闲时重试")
        }
    }
}
