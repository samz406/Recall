import AppKit
import Foundation
import Observation
import RecallKit

enum DailySummaryReason {
    case scheduled, generate, regenerate, rebuildAfterDeletion

    var policy: DailyReviewGenerationPolicy {
        switch self {
        case .scheduled: .scheduled
        case .regenerate: .replaceExisting
        case .generate, .rebuildAfterDeletion: .fillMissing
        }
    }
}

/// Owns daily review generation, period review queueing, review schedules,
/// topic summary generation state, and daily-summary action completions.
@Observable
@MainActor
package final class ReviewOrchestrator {
    var isGeneratingDailySummary = false
    var generatingDailyReviewDay: Date?
    var isGeneratingWeeklyReview = false
    var runningWeeklyVersionKey: String?
    var queuedWeeklyReviews: [RecallAppModel.QueuedWeeklyReview] = []
    var weeklyReviewMessage: String?
    var savingReviewScheduleIDs: Set<UUID> = []
    var deletingWeeklyReportIDs: Set<UUID> = []
    var generatingTopicID: String?
    var pendingPeriodReview: RecallAppModel.PendingPeriodReview?
    var completingSummaryActionIDs: Set<UUID> = []
    var dailyReviewActionMessages: [UUID: String] = [:]

    @ObservationIgnored var automaticTopicSummaryBudget = 3
    @ObservationIgnored let topicReviewResponderOverride: (any LLMResponding)?
    @ObservationIgnored var topicReviewIsAutomatic = false
    @ObservationIgnored var topicSummaryAttempts: [String: String] = [:]
    @ObservationIgnored var topicReviewTask: Task<Void, Never>?
    @ObservationIgnored var topicReviewStatusID: UUID?

    @ObservationIgnored var weeklyReviewTask: Task<Void, Never>?
    @ObservationIgnored var weeklyOutputVersionKey: String?
    @ObservationIgnored var weeklyReviewStatusID: UUID?
    @ObservationIgnored var weeklyReviewMetrics: DailyReviewMetrics?
    @ObservationIgnored var weeklyWakeObserver: NSObjectProtocol?

    @ObservationIgnored var dailyReviewTask: Task<Void, Never>?
    @ObservationIgnored let dailyReviewResponderOverride: (any LLMResponding)?
    @ObservationIgnored var dailyReviewStatusID: UUID?
    @ObservationIgnored var dailyReviewBackfillPausedUntil: Date?
    @ObservationIgnored var pendingDailySummaries: [(day: Date, reason: DailySummaryReason)] = []
    @ObservationIgnored var scheduledDailyTransientRetries: [Date: Int] = [:]
    @ObservationIgnored var scheduledDailyRetryAfter: [Date: Date] = [:]
    @ObservationIgnored var attemptedScheduleBackfillTriggers: [UUID: Date] = [:]

    var isDailyReviewBackfillPaused: Bool {
        dailyReviewBackfillPausedUntil.map { Date.now < $0 } ?? false
    }

    package init(
        dailyReviewResponderOverride: (any LLMResponding)? = nil,
        topicReviewResponderOverride: (any LLMResponding)? = nil
    ) {
        self.dailyReviewResponderOverride = dailyReviewResponderOverride
        self.topicReviewResponderOverride = topicReviewResponderOverride
    }
}

@MainActor
extension RecallAppModel {
    package func weeklyQueuePosition(for versionKey: String) -> Int? {
        queuedWeeklyReviews.firstIndex(where: { $0.versionKey == versionKey || $0.presentationKey == versionKey }).map { $0 + 1 }
    }

    package func cancelQueuedWeeklyReview(versionKey: String) {
        queuedWeeklyReviews.removeAll { $0.versionKey == versionKey || $0.presentationKey == versionKey }
    }

    func clearQueuedWeeklyReviews() {
        queuedWeeklyReviews.removeAll()
    }

    private func weeklyOriginalVersionKey(_ id: UUID?) -> String? {
        id.flatMap { id in state.weeklyReports.first(where: { $0.id == id })?.versionKey }
    }

    private func enqueueWeeklyReview(_ request: QueuedWeeklyReview) {
        var request = request
        request.originalVersionKey = weeklyOriginalVersionKey(request.requiredReportID)
        let keys = [request.versionKey, request.presentationKey]
        guard !keys.contains(where: {
            runningWeeklyVersionKey == $0 || reviewOrchestrator.weeklyOutputVersionKey == $0
                || pendingPeriodReview?.versionKey == $0 || pendingPeriodReview?.presentationKey == $0
                || weeklyQueuePosition(for: $0) != nil
        }) else { return }
        queuedWeeklyReviews.append(request)
    }

    package func updateWeeklyReviews(_ ids: [UUID]) {
        guard state.allowsModelTextProcessing else { return }
        let groups = weeklyReviewsListSnapshot().groupByReportID
        for id in ids {
            guard let report = groups[id]?.latest, report.id == id, !report.isReadable else { continue }
            enqueueWeeklyReview(QueuedWeeklyReview(period: report.period, template: report.template,
                scope: report.scope, replacing: nil, isRetry: false,
                requiredReportID: report.id, fillsCurrentGaps: true))
        }
        processNextWeeklyReviewIfReady()
    }

    package func generateWeeklyReview(period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope,
                              replacing: UUID? = nil, schedule: ReviewSchedule? = nil, isRetry: Bool = false,
                              requiredReportID: UUID? = nil) {
        let now = Date.now
        let recovery = schedule?.recoveryTarget(in: state, at: now)
        if let schedule {
            guard state.reviewSchedules.contains(schedule) else { return }
            if let recovery {
                guard recovery.id == replacing, recovery.period == period else { return }
            } else {
                guard schedule.isDue(at: now), let trigger = schedule.effectiveTrigger(at: now),
                      schedule.period(at: trigger) == period else { return }
            }
        }
        let versionKey = WeeklyReport.versionKey(period: period, template: template, scope: scope)
        let originalKey = weeklyOriginalVersionKey(requiredReportID)
        if requiredReportID != nil, originalKey == nil { return }
        let presentationKey = originalKey ?? versionKey
        if isGeneratingWeeklyReview || isGeneratingDailySummary || generatingTopicID != nil || pendingPeriodReview != nil {
            guard schedule == nil else {
                weeklyReviewMessage = "另一份回顾正在生成，完成后可以继续。"
                return
            }
            enqueueWeeklyReview(QueuedWeeklyReview(period: period, template: template, scope: scope,
                replacing: replacing, isRetry: isRetry, requiredReportID: requiredReportID))
            return
        }
        cancelQueuedWeeklyReview(versionKey: versionKey)
        isGeneratingWeeklyReview = true
        runningWeeklyVersionKey = presentationKey
        reviewOrchestrator.weeklyOutputVersionKey = versionKey
        memoryMaintenanceTask?.cancel()
        weeklyReviewMessage = nil
        // Retrying reuses this session's verified synthesis (memory only) and redoes just the failed part.
        let taskID = beginTask("周期回顾", target: period.label, phase: "准备记录", weeklyVersionKey: presentationKey, retry: { [weak self] in
            self?.generateWeeklyReview(period: period, template: template, scope: scope, replacing: replacing,
                isRetry: true, requiredReportID: requiredReportID)
        })
        let scheduledTrigger = recovery?.scheduledFor ?? schedule?.effectiveTrigger(at: now)
        weeklyReviewStatusID = taskID
        weeklyReviewMetrics = nil
        weeklyReviewTask = Task {
            defer {
                isGeneratingWeeklyReview = false
                runningWeeklyVersionKey = nil
                reviewOrchestrator.weeklyOutputVersionKey = nil
                weeklyReviewTask = nil
                weeklyReviewStatusID = nil
                weeklyReviewMetrics = nil
                processNextDailySummary()
            }
            let runStarted = Date.now
            do {
                let modelStore = store
                let preparationStarted = Date.now
                let configuration = state.llmConfiguration
                let responder: any LLMResponding
                if let injected = dailyReviewResponderOverride { responder = injected }
                else {
                    guard state.allowsModelTextProcessing else { throw ModelReviewError.unavailable }
                    updateReviewTask(taskID, progress: ReviewGenerationProgress(.preparing, detail: "正在读取模型连接。"))
                    responder = try await LocalOperation.run(stage: "读取模型连接") {
                        try ModelResponderFactory.make(configuration: configuration, credentials: KeychainCredentialStore(interactionAllowed: false))
                    }
                }
                updateReviewTask(taskID, progress: ReviewGenerationProgress(.preparing, detail: "正在读取所选日期的已保存回顾。"))
                let dailyState = try await LocalOperation.run(stage: "读取每日回顾") { await modelStore.snapshot() }
                guard dailyReviewResponderOverride != nil || dailyState.llmConfiguration == configuration else { throw ModelReviewError.changed }
                if let schedule {
                    guard dailyState.reviewSchedules.contains(schedule) else { throw WeeklyReviewError.changedSources }
                    if let recovery {
                        let gaps = PeriodReviewFromDaily.gaps(in: dailyState, period: period)
                        guard schedule.recoveryTarget(in: dailyState, at: .now)?.id == recovery.id,
                              gaps.reviewedDayCount > 0, !gaps.hasActionableGaps else { throw WeeklyReviewError.changedSources }
                    }
                }
                let preparationWaitMs = Int(Date.now.timeIntervalSince(preparationStarted) * 1000)
                try Task.checkCancellation()
                let topicKeys: Set<String>? = scope.useSelectedTopics
                    ? Set(matterFiles.filter { scope.topicIDs.contains(WeeklyReviewEngine.topicID(for: $0)) }.map { DailyKnowledgeEngine.topicKey($0.title) })
                    : nil
                let snapshot = dailyState
                let generated = try await PeriodReviewFromDaily().generate(in: snapshot, period: period, template: template, scope: scope, topicKeys: topicKeys,
                    reuseVerifiedDraft: isRetry || schedule == nil,
                    sourceCheck: { try await modelStore.validateDailyDerivedReviewMeasured(snapshot) },
                    onProgress: { progress in await self.updateReviewTask(taskID, progress: progress) },
                    onMetrics: { metrics in await self.updateWeeklyReviewMetrics(metrics, taskID: taskID) }, responder: responder)
                let result = generated.draft
                try Task.checkCancellation()
                guard !result.items.isEmpty else { throw WeeklyReviewError.noEvidence }
                var report = result.weeklyReport(period: period, template: template, scope: scope, in: snapshot)
                // A body with nothing in it is not a review. Keep the previous version and explain why.
                guard !report.hasNoBody else {
                    throw WeeklyReviewError.noReadableContent(template: template.name, relatedCount: report.supplementaryRows.count)
                }
                report.scheduledFor = scheduledTrigger
                let current = try await LocalOperation.run(stage: "确认回顾来源") { await modelStore.snapshot() }
                guard current.allowsModelTextProcessing == snapshot.allowsModelTextProcessing,
                      current.privacy.excludedBundleIdentifiers == snapshot.privacy.excludedBundleIdentifiers,
                      SummaryFeedbackLearning.revision(in: current) == SummaryFeedbackLearning.revision(in: snapshot) else { throw WeeklyReviewError.changedSources }
                updateReviewTask(taskID, progress: ReviewGenerationProgress(.saving, detail: "核对完成，正在保存回顾。"))
                let saveStarted = Date.now
                let outcome = try await store.commitWeeklyReportMeasured(report, replacing: replacing, schedule: schedule,
                    categories: snapshot.reviewCategories, requiringExistingReport: requiredReportID)
                let saved = outcome.report
                let publishing = Date.now
                state = await store.snapshot()
                let publishMs = Int(Date.now.timeIntervalSince(publishing) * 1000)
                var metrics = generated.metrics
                metrics.sourceWaitMilliseconds += preparationWaitMs
                metrics.saveMilliseconds = Int(Date.now.timeIntervalSince(saveStarted) * 1000)
                let saveQueueMs = max(0, metrics.saveMilliseconds - outcome.metrics.totalMilliseconds - publishMs)
                metrics.totalMilliseconds = Int(Date.now.timeIntervalSince(runStarted) * 1000)
                var metadata = metrics.diagnosticMetadata
                metadata.merge(outcome.metrics.diagnosticMetadata) { _, new in new }
                metadata["saveQueueMs"] = String(saveQueueMs)
                metadata["saveWaitAndPublishMs"] = String(saveQueueMs + publishMs)
                metadata["publishMs"] = String(publishMs)
                metadata["generation"] = "period-from-daily-v4"
                metadata["sourceNotes"] = String(result.items.filter { $0.kind == "reference" }.count)
                recordDiagnostic(.info, source: "WeeklyReview", message: "周期回顾处理统计", metadata: metadata)
                let openVersionKey = weeklyReportToOpen.flatMap { id in state.weeklyReports.first(where: { $0.id == id })?.versionKey }
                if schedule == nil {
                    if foregroundWeeklyReview?.versionKey == saved.versionKey {
                        foregroundWeeklyReview = nil
                        weeklyReportToOpen = saved.id
                    } else if foregroundWeeklyReview == nil,
                              openVersionKey == presentationKey || openVersionKey == saved.versionKey
                                || (weeklyReportToOpen == nil && requiredReportID == nil) {
                        weeklyReportToOpen = saved.id
                    }
                }
                let unverified = result.coverage.unverifiedItemCount ?? 0
                let uncertain = result.coverage.isPartial
                finishTask(taskID, state: uncertain ? .partial : .succeeded,
                    message: unverified > 0
                        ? RecallLocalization.both("回顾已保存；\(unverified) 条事项未通过核对，暂未写入", "Review saved; \(unverified) items failed checks and were left out")
                        : uncertain ? "回顾已保存，部分原文暂无法确认" : "回顾已保存", destination: .review(saved.id),
                    detail: RecallLocalization.both(
                        "共 \(metrics.sourceCount) 天 · \(metrics.documentCount) 项 · 模型请求 \(metrics.modelCalls) 次 · 模型等待 \(max(1, metrics.modelMilliseconds / 1000)) 秒 · 本地读取 \(metrics.readMilliseconds) 毫秒 · 核对 \(metrics.checkMilliseconds) 毫秒 · 本地等待 \(metrics.sourceWaitMilliseconds) 毫秒 · 保存共 \(metrics.saveMilliseconds) 毫秒（排队 \(saveQueueMs) · 来源校验 \(outcome.metrics.sourceCheckMilliseconds) · 编码 \(outcome.metrics.encodeMilliseconds) · 写入 \(outcome.metrics.writeMilliseconds) · 界面刷新 \(publishMs)）",
                        "\(metrics.sourceCount) days · \(metrics.documentCount) items · \(metrics.modelCalls) model requests · Model \(max(1, metrics.modelMilliseconds / 1000))s · Read \(metrics.readMilliseconds)ms · Check \(metrics.checkMilliseconds)ms · Local wait \(metrics.sourceWaitMilliseconds)ms · Save total \(metrics.saveMilliseconds)ms (queue \(saveQueueMs) · sources \(outcome.metrics.sourceCheckMilliseconds) · encode \(outcome.metrics.encodeMilliseconds) · write \(outcome.metrics.writeMilliseconds) · UI \(publishMs))"))
                weeklyReviewMessage = nil
                if !Task.isCancelled, recovery == nil, let schedule, schedule.notifyWhenReady, !saved.refinementPending, !saved.digestRows.isEmpty {
                    let notice = AttentionNotice(kind: .periodReview, title: RecallLocalization.both("周期回顾已整理好", "Period review ready"),
                                                 body: saved.period.label, weeklyReportID: saved.id)
                    if await admitAttention(notice) {
                        do { try await notificationScheduler.deliverWeeklyReview(saved) }
                        catch { recordError(error, source: "WeeklyReview", message: "一周回顾已保存，通知投递失败") }
                    }
                }
            } catch let error where ModelCallCancellation.isCancellation(error) {
                finishTask(taskID, state: .cancelled, message: "已取消，已有回顾保持不变")
                weeklyReviewMessage = nil
                if let schedule {
                    do { try await store.deferReviewSchedule(schedule, noEvidence: true, recoveringID: recovery?.id); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "记录本期取消状态失败") }
                }
            } catch {
                // The headline already says the saved review is unaffected; details only add what happened.
                let elapsed = max(1, Int(Date.now.timeIntervalSince(runStarted)))
                let metrics = weeklyReviewMetrics ?? DailyReviewMetrics()
                let trace = (error as? ReviewPreparationFailure)?.detail
                let format = (error as? PeriodReviewOutputFailure)?.detail
                let timing = RecallLocalization.both(
                    "共用时 \(elapsed) 秒 · 模型请求 \(metrics.modelCalls) 次 · 模型等待 \(Self.seconds(metrics.modelMilliseconds)) 秒 · 本地读取与核对 \(Self.seconds(metrics.readMilliseconds + metrics.checkMilliseconds + metrics.sourceWaitMilliseconds)) 秒",
                    "Elapsed \(elapsed)s · \(metrics.modelCalls) model requests · Model \(Self.seconds(metrics.modelMilliseconds))s · Local read and checks \(Self.seconds(metrics.readMilliseconds + metrics.checkMilliseconds + metrics.sourceWaitMilliseconds))s")
                let hint = (metrics.cacheHits == 0 && metrics.modelCalls > 0 && error is ModelReviewError)
                    ? RecallLocalization.both("重试会复用本次已核对的内容，只重做未通过的部分。", "Retrying reuses what was verified this time and redoes only the failed part.") : nil
                finishTask(taskID, state: .failed, message: error.localizedDescription,
                    detail: [trace, format, timing, hint].compactMap { $0 }.joined(separator: "\n"), error: error)
                var metadata = metrics.diagnosticMetadata
                metadata["generation"] = "period-from-daily-v4"
                metadata["elapsedMs"] = String(Int(Date.now.timeIntervalSince(runStarted) * 1000))
                metadata["failureCode"] = ReviewProcessingDiagnostics.code(for: error)
                if let failure = error as? PeriodReviewOutputFailure { metadata["formatField"] = failure.field }
                recordDiagnostic(.warning, source: "WeeklyReview", message: "周期回顾未完成", metadata: metadata)
                weeklyReviewMessage = nil
                recordError(error, source: "WeeklyReview", message: "一周回顾生成失败")
                if let schedule {
                    let skip: Bool
                    switch error as? WeeklyReviewError {
                    case .noEvidence, .noWorkScope, .invalidPeriod, .noReadableContent: skip = true
                    default: skip = false
                    }
                    do { try await store.deferReviewSchedule(schedule, noEvidence: skip, recoveringID: recovery?.id); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "保存回顾重试状态失败") }
                }
            }
        }
    }

    /// Durations shown to people use seconds with one decimal; milliseconds stay in diagnostics.
    nonisolated static func seconds(_ milliseconds: Int) -> String {
        milliseconds < 100 ? "<0.1" : String(format: "%.1f", Double(milliseconds) / 1000)
    }

    private func updateWeeklyReviewMetrics(_ metrics: DailyReviewMetrics, taskID: UUID) {
        guard weeklyReviewStatusID == taskID else { return }
        weeklyReviewMetrics = metrics
    }

    func rateWeeklyItem(_ report: WeeklyReport, item: ReviewItem, rating: WeeklyRating?) async {
        do {
            try await store.rateWeeklyItem(reportID: report.id, itemID: item.id, rating: rating)
            state = await store.snapshot()
        } catch {
            recordError(error, source: "WeeklyReview", message: "保存周回顾反馈失败")
            noticeMessage = RecallLocalization.both("反馈未保存，请重试。", "Feedback was not saved. Try again.")
        }
    }

    package func weeklyMarkdownForExport(_ id: UUID, full: Bool = false) async -> String? {
        let snapshot = await store.snapshot()
        guard let report = snapshot.weeklyReports.first(where: { $0.id == id && $0.isReadable }),
              WeeklyReviewEngine.sourcesUnchanged(report, in: snapshot) else { return nil }
        if report.usesWeeklyBrief {
            return await Task.detached(priority: .userInitiated) {
                report.readingMarkdown(in: snapshot, full: full)
            }.value
        }
        let gaps = PeriodReviewFromDaily.gaps(in: snapshot, period: report.period)
        return gaps.headline + "\n\n" + report.markdown(in: snapshot)
    }

    func logWeeklyExportFailure(_ error: Error) { recordError(error, source: "WeeklyReview", message: "导出一周回顾失败") }

    func cancelWeeklyReview() {
        guard let id = weeklyReviewStatusID, requestTaskCancellation(id) else { return }
        weeklyReviewTask?.cancel()
    }

    func saveReviewTemplate(_ template: ReviewTemplate) async -> Bool {
        do { try await store.saveReviewTemplate(template); state = await store.snapshot(); return true }
        catch { recordError(error, source: "WeeklyReview", message: "保存回顾模板失败"); return false }
    }

    func deleteReviewTemplate(_ id: String) async {
        do { try await store.deleteReviewTemplate(id: id); state = await store.snapshot() }
        catch { recordError(error, source: "WeeklyReview", message: "删除回顾模板失败") }
    }

    func setReviewCategory(topicID: String, category: ReviewCategory) async {
        do { try await store.saveReviewCategory(topicID: topicID, category: category); await refresh() }
        catch { recordError(error, source: "WeeklyReview", message: "保存主题分类失败") }
    }

    package func saveReviewSchedule(_ value: ReviewSchedule) async -> Bool {
        guard savingReviewScheduleIDs.insert(value.id).inserted else { return false }
        defer { savingReviewScheduleIDs.remove(value.id) }
        var schedule = value
        var notificationMessage: String?
        if schedule.notifyWhenReady {
            do {
                let granted = try await notificationScheduler.requestAuthorization()
                if !granted {
                    schedule.notifyWhenReady = false
                    notificationMessage = "自动生成会照常执行；系统通知未授权。"
                }
            } catch {
                schedule.notifyWhenReady = false
                notificationMessage = RecallLocalization.both("计划会照常执行；系统通知暂不可用。", "The schedule will run, but system notifications are unavailable.")
                recordError(error, source: "WeeklyReview", message: "回顾通知授权失败")
            }
        }
        do {
            try await store.saveReviewSchedule(schedule)
            state.reviewSchedules = await store.currentReviewSchedules()
            // Saving a future plan does not require reminder scans, topic rebuilding,
            // capture understanding, missed reviews or other refresh-time maintenance.
            if !isPreview { armWeeklySchedules() }
            weeklyReviewMessage = notificationMessage ?? RecallLocalization.both("计划已保存。", "Schedule saved.")
            return true
        } catch {
            weeklyReviewMessage = RecallLocalization.both("计划未能保存，原有计划保持不变，请重试。", "Unable to save the schedule. The previous schedule is unchanged; please retry.")
            recordError(error, source: "WeeklyReview", message: "保存回顾计划失败")
            return false
        }
    }

    package func deleteReviewSchedule(_ id: UUID) async {
        do { try await store.deleteReviewSchedule(id: id); state.reviewSchedules = await store.currentReviewSchedules() }
        catch { recordError(error, source: "WeeklyReview", message: "删除回顾计划失败") }
    }

    func editWeeklyReport(_ id: UUID, markdown: String?) async -> Bool {
        do { try await store.editWeeklyReport(id: id, markdown: markdown); state = await store.snapshot(); return true }
        catch { recordError(error, source: "WeeklyReview", message: "保存回顾修改失败"); return false }
    }

    @discardableResult
    package func deleteWeeklyReport(_ id: UUID) async -> Bool {
        guard state.weeklyReports.contains(where: { $0.id == id }), deletingWeeklyReportIDs.insert(id).inserted else { return false }
        defer { deletingWeeklyReportIDs.remove(id) }
        do {
            let deleted = try await store.deleteWeeklyReport(id: id)
            state = await store.snapshot()
            queuedWeeklyReviews.removeAll { $0.requiredReportID == id }
            if pendingPeriodReview?.requiredReportID == id { cancelPendingPeriodReview() }
            archiveBackupPending = await store.backupPending
            if let deleted { deletionUndoNotice = deleted }
            if weeklyReportToOpen == id { weeklyReportToOpen = nil }
            if destination == .review(id) { destination = nil }
            weeklyReviewMessage = RecallLocalization.both("回顾已删除，可在最近删除中恢复。", "Review deleted. It can be restored from Recently Deleted.")
            noticeMessage = weeklyReviewMessage
            // Deletion only needs the saved report list. A full refresh also launches
            // scheduled reviews and unrelated maintenance, obscuring this local action.
            return true
        } catch {
            weeklyReviewMessage = RecallLocalization.both("未能删除回顾，请重试。", "Unable to delete this review. Please retry.")
            noticeMessage = weeklyReviewMessage
            recordError(error, source: "WeeklyReview", message: "删除一周回顾失败")
            return false
        }
    }

    func armWeeklySchedules() {
        guard !maintenanceCoordinator.scheduler.isScheduled(.weeklySchedule) else { return }
        maintenanceCoordinator.scheduler.schedule(id: .weeklySchedule, interval: 60, repeats: true) { [weak self] in
            self?.runDueWeeklySchedule()
        }
    }

    func runDueWeeklySchedule() {
        guard !isGeneratingWeeklyReview, !isGeneratingDailySummary, generatingTopicID == nil,
              pendingPeriodReview == nil, queuedWeeklyReviews.isEmpty,
              let work = WeeklyReviewWork.next(in: state, at: .now, modelAvailable: dailyReviewResponderOverride != nil || dailySummaryResponder() != nil) else { return }
        switch work {
        case .generate(let schedule, let trigger):
            // Coalesce missed runs using the scheduled cutoff, never app reopen time.
            let report = schedule.lastReportID.flatMap { id in state.weeklyReports.first { $0.id == id && $0.scheduledFor == trigger } }
            if report?.editedMarkdown != nil {
                Task {
                    do { try await store.deferReviewSchedule(schedule, noEvidence: true); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "更新已编辑回顾的计划状态失败") }
                }
                return
            }
            let period = schedule.period(at: trigger)
            let gaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: max(trigger, .now))
            let canRunCloudBackfill = schedule.useModel && state.allowsModelTextProcessing
                && (dailyReviewResponderOverride != nil || dailySummaryResponder() != nil)
                && !isDailyReviewBackfillPaused
            if !gaps.allMissingDays.isEmpty, canRunCloudBackfill, attemptedScheduleBackfillTriggers[schedule.id] != trigger {
                attemptedScheduleBackfillTriggers[schedule.id] = trigger
                backfillThenGenerateWeeklyReview(
                    days: gaps.allMissingDays,
                    period: period,
                    template: schedule.template,
                    scope: schedule.scope,
                    replacing: report?.id,
                    schedule: schedule,
                    announcesNotice: false
                )
                return
            }
            // Weekly reviews are built from daily reviews; wait for them rather than failing and backing off.
            if gaps.reviewedDayCount == 0, gaps.hasActionableGaps {
                weeklyReviewMessage = "到点了，但这段时间的每日回顾还没生成；生成后会自动补做这份周期回顾。"
                return
            }
            generateWeeklyReview(period: period, template: schedule.template, scope: schedule.scope,
                replacing: report?.id, schedule: schedule)
        case .recover(let report, let schedule):
            generateWeeklyReview(period: report.period, template: report.template, scope: report.scope,
                replacing: report.id, schedule: schedule, requiredReportID: report.id)
        case .refine(let report, let schedule):
            Task {
                do { try await store.stopLegacyReviewRefinement(report, schedule: schedule); state = await store.snapshot() }
                catch { recordError(error, source: "WeeklyReview", message: "更新旧回顾状态失败") }
            }
        }
    }


    @discardableResult
    package func completeSummaryAction(_ item: DailySummaryItem, summary: DailySummary) async -> Bool {
        guard completingSummaryActionIDs.insert(item.id).inserted else { return false }
        defer { completingSummaryActionIDs.remove(item.id) }
        var queued: DailyReviewActionCompletion?
        do {
            let snapshot = await store.snapshot()
            guard let current = snapshot.dailySummaries.first(where: { $0.id == summary.id }),
                  let action = DailyReviewPresentation.action(for: item, in: current) else { throw DailyReviewActionError.changed }
            guard action.status == .pending || action.status == .inProgress else { return false }
            let completion = try DailyReviewActionCompletion(summaryID: summary.id, itemID: item.id, state: snapshot)
            if completion.schedulesNextOccurrence {
                try await reminderCreationScheduler.schedule(completion.reminder)
                queued = completion
            }
            try await store.completeDailyReviewAction(completion)
            if !completion.schedulesNextOccurrence { reminderCreationScheduler.cancel(completion.reminder) }
            state = await store.snapshot()
            let message = completion.schedulesNextOccurrence
                ? RecallLocalization.both("本次已标记完成，下次提醒时间已更新。", "This occurrence is complete. The next reminder has been updated.")
                : RecallLocalization.both("已标记完成，已从待处理列表移除。", "Marked complete and removed from pending actions.")
            dailyReviewActionMessages[summary.id] = message; noticeMessage = message
            return true
        } catch {
            state = await store.snapshot()
            if let queued {
                reminderCreationScheduler.cancel(queued.reminder)
                if let previous = queued.previousReminder, state.reminders.contains(previous),
                   previous.status == .scheduled || previous.status == .snoozed {
                    try? await reminderCreationScheduler.schedule(previous)
                }
            }
            let message = RecallLocalization.both("未能保存完成状态，请重试。", "Unable to save completion. Please retry.")
            dailyReviewActionMessages[summary.id] = message; noticeMessage = message
            recordError(error, source: "DailySummary", message: "保存每日回顾待办完成状态失败")
            return false
        }
    }


    func updateDailySummarySettings(_ settings: DailySummarySettings) {
        dailyReviewBackfillPausedUntil = nil
        state.dailySummarySettings = settings
        Task {
            do {
                var persisted = settings
                if settings.isEnabled && settings.notifyWhenReady == true {
                    let granted = try await notificationScheduler.requestAuthorization()
                    guard granted else {
                        persisted.notifyWhenReady = false
                        try await store.updateDailySummarySettings(persisted)
                        await refresh()
                        noticeMessage = "系统通知未授权；自动总结仍会执行，但完成后不会推送。"
                        return
                    }
                } else {
                    notificationScheduler.cancelDailyReview()
                }
                try await store.updateDailySummarySettings(persisted)
                await refresh()
                if settings.isEnabled {
                    let scopeLabel = settings.resolvedTargetDay == .sameDay ? "当天" : "前一天"
                    noticeMessage = "每日回顾已开启：将在每天 \(dailySummaryTimeText(settings)) 汇总\(scopeLabel)记录。"
                } else {
                    noticeMessage = "每日回顾已关闭；已有总结会继续保留，直到你手动删除。"
                }
            } catch {
                recordError(error, source: "DailySummary", message: "保存每日回顾设置失败")
            }
        }
    }

    package func generateDailyReview(on day: Date) {
        guard day <= Date.now else { return }
        pauseAutomaticDailyReviews()
        let reason: DailySummaryReason = state.dailyReview(on: day) == nil ? .generate : .regenerate
        enqueueDailyReviews([day], reason: reason)
    }

    package func generateMissingDailyReviews(on days: [Date]) {
        let calendar = Calendar.current
        let now = Date.now
        let missing = days
            .map { calendar.startOfDay(for: $0) }
            .filter { $0 <= now && state.dailyReview(on: $0, calendar: calendar) == nil }
        guard !missing.isEmpty else { return }
        pauseAutomaticDailyReviews()
        enqueueDailyReviews(missing, reason: .generate)
    }
    /// A manual date selection must not resume an unrelated automatic backlog on completion.
    func pauseAutomaticDailyReviews() {
        let now = Date.now, calendar = Calendar.current
        let trigger = state.dailySummarySettings.triggerDate(on: now)
        dailyReviewBackfillPausedUntil = trigger > now ? trigger : state.dailySummarySettings.triggerDate(on: calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400))
        pendingDailySummaries.removeAll { $0.reason == .scheduled }
    }
    package func dailyReviewTask(on day: Date) -> RecallTaskStatus? {
        tasks.first { task in
            task.kind == "每日回顾" && task.reviewDay.map { Calendar.current.isDate($0, inSameDayAs: day) } == true
        }
    }
    /// Generates or refreshes structured daily reviews (including today when newer captures arrived), then generates the period review automatically.
    package func backfillThenGenerateWeeklyReview(
        days: [Date],
        period: ReviewPeriod,
        template: ReviewTemplate,
        scope: ReviewScope,
        replacing: UUID? = nil,
        schedule: ReviewSchedule? = nil,
        announcesNotice: Bool = true,
        requiredReportID: UUID? = nil
    ) {
        let originalKey = weeklyOriginalVersionKey(requiredReportID)
        if requiredReportID != nil, originalKey == nil { return }
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        let normalized = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= now }
        let periodGaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: max(period.end, now))
        let missingDays = normalized.filter { state.dailyReview(on: $0, calendar: calendar) == nil }
        let uncovered = Set(periodGaps.allMissingDays.map { calendar.startOfDay(for: $0) })
        let refreshDays = normalized.intersection(uncovered).subtracting(missingDays)
        let actionable = missingDays.union(refreshDays)
        guard !actionable.isEmpty else {
            generateWeeklyReview(period: period, template: template, scope: scope, replacing: replacing,
                schedule: schedule, requiredReportID: requiredReportID)
            return
        }
        guard state.allowsModelTextProcessing else {
            if announcesNotice { noticeMessage = "请先连接本机模型或允许云端模型使用，再补生成这些天的每日回顾。" }
            return
        }
        if schedule == nil, isGeneratingDailySummary || isGeneratingWeeklyReview || generatingTopicID != nil || pendingPeriodReview != nil {
            enqueueWeeklyReview(QueuedWeeklyReview(period: period, template: template, scope: scope,
                replacing: replacing, isRetry: false, requiredReportID: requiredReportID, backfillDays: normalized))
            return
        }
        pendingPeriodReview = PendingPeriodReview(period: period, template: template, scope: scope, days: actionable,
            replacing: replacing, schedule: schedule, requiredReportID: requiredReportID,
            originalVersionKey: originalKey)
        weeklyReviewMessage = actionable == [today] && !refreshDays.isEmpty
            ? RecallLocalization.both("正在将今天的新记录更新到今日回顾，完成后自动生成这份回顾。", "Updating today's daily review with the latest records; the period review will follow automatically.")
            : RecallLocalization.both("正在补生成 \(actionable.count) 天的每日回顾，完成后自动生成这份回顾。", "Generating \(actionable.count) missing daily reviews; the period review will follow automatically.")
        if schedule == nil { pauseAutomaticDailyReviews() }
        if announcesNotice {
            noticeMessage = !refreshDays.isEmpty && missingDays.isEmpty
                ? "将先更新今天的每日回顾。"
                : "将依次补生成 \(actionable.count) 天的每日回顾。"
        }
        if !missingDays.isEmpty { enqueueDailyReviews(Array(missingDays), reason: .generate) }
        if !refreshDays.isEmpty { enqueueDailyReviews(Array(refreshDays), reason: .regenerate) }
    }
    func cancelPendingPeriodReview() {
        pendingPeriodReview = nil; weeklyReviewMessage = nil
        processNextWeeklyReviewIfReady()
    }
    /// Runs the queued period review once no requested day is still waiting or running.
    func continuePendingPeriodReviewIfReady() {
        guard let pending = pendingPeriodReview, !isGeneratingDailySummary, !isGeneratingWeeklyReview else { return }
        let calendar = Calendar.current
        let waiting = pendingDailySummaries.contains { item in pending.days.contains { calendar.isDate($0, inSameDayAs: item.day) } }
        guard !waiting else { return }
        pendingPeriodReview = nil
        let failed = pending.days.filter { state.dailyReview(on: $0) == nil }
        if !failed.isEmpty {
            if PeriodReviewFromDaily.gaps(in: state, period: pending.period).reviewedDayCount == 0, pending.schedule != nil {
                weeklyReviewMessage = "到点了，但这段时间的每日回顾未能完成；稍后生成每日回顾后再自动补做。"
                return
            }
            weeklyReviewMessage = RecallLocalization.both("有 \(failed.count) 天的每日回顾未能生成，已用现有的每日回顾继续生成。",
                "\(failed.count) daily reviews could not be generated; continuing with the existing ones.")
        }
        generateWeeklyReview(period: pending.period, template: pending.template, scope: pending.scope,
            replacing: pending.replacing, schedule: pending.schedule, requiredReportID: pending.requiredReportID)
    }
    package func backfillDailyReviews(_ days: [Date]) {
        let calendar = Calendar.current
        let missing = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= Date.now && state.dailyReview(on: $0) == nil }
        guard !missing.isEmpty else { return }
        guard state.allowsModelTextProcessing else { noticeMessage = "请先连接本机模型或允许云端模型使用，再补生成这些天的每日回顾。"; return }
        pauseAutomaticDailyReviews()
        noticeMessage = "将依次补生成 \(missing.count) 天的每日回顾。"
        enqueueDailyReviews(Array(missing), reason: .generate)
    }


    package func cancelDailyReview() {
        pendingChatContinuation = nil
        guard let id = dailyReviewStatusID, requestTaskCancellation(id) else { return }
        // Stopping the backfill also drops the period review that was waiting for it.
        pendingPeriodReview = nil
        pauseAutomaticDailyReviews()
        pendingDailySummaries.removeAll()
        maintenanceCoordinator.scheduler.cancel(id: .scheduledDailyRetry)
        dailyReviewTask?.cancel()
    }
    /// Days whose saved daily review predates the structured format. Regenerating them is an explicit,
    /// user-started action; each day is one model call over that day's text and replaces nothing until it succeeds.
    var daysNeedingStructuredReview: [Date] {
        let calendar = Calendar.current
        return state.dailySummaries.filter { summary in
            summary.generationKind == .cloud && !summary.items.contains { $0.knowledge != nil }
        }.map { calendar.startOfDay(for: $0.day) }.sorted(by: >)
    }
    func upgradeDailyReviewsForMemory(limit: Int = 14) {
        guard state.allowsModelTextProcessing else { noticeMessage = "请先连接本机模型或允许云端模型使用，再用每日回顾整理记忆。"; return }
        let days = Array(daysNeedingStructuredReview.prefix(limit))
        guard !days.isEmpty else { noticeMessage = "最近的每日回顾都已包含主题信息。"; return }
        pauseAutomaticDailyReviews()
        noticeMessage = "将依次重新生成 \(days.count) 天的每日回顾，用于整理主题与长期记忆；旧版本会保留。"
        enqueueDailyReviews(days, reason: .regenerate)
    }

    func generatePreviousDaySummaryNow() {
        let previousDay = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
        generateDailyReview(on: previousDay)
    }


    private func canGenerateDailyReview(on day: Date, reason: DailySummaryReason) -> Bool {
        let start = Calendar.current.startOfDay(for: day)
        let existing = state.dailyReview(on: start)
        guard reason == .scheduled else {
            if reason.policy != .replaceExisting, existing != nil { return false }
            return true
        }
        guard state.dailySummarySettings.isEnabled && !isDailyReviewBackfillPaused else { return false }
        if let retryAfter = scheduledDailyRetryAfter[start], Date.now < retryAfter { return false }
        if (scheduledDailyTransientRetries[start] ?? 0) >= 3 { return false }
        let existingTask = dailyReviewTask(on: start)
        let triggerDate = state.dailySummarySettings.scheduledTriggerDate(forTargetDay: start)
        let blockedByTask = existingTask.map { task in
            task.isRunning || (task.state == .failed && scheduledDailyTransientRetries[start] == nil && task.startedAt >= triggerDate)
        } ?? false
        guard !blockedByTask else { return false }
        if existing != nil {
            return state.canRunScheduledDailyReviewRefresh(on: start, now: .now)
        }
        return !state.hasAttemptedDailyReview(on: start)
    }

    func enqueueDailyReviews(_ days: [Date], reason: DailySummaryReason) {
        let calendar = Calendar.current
        for date in days {
            let day = calendar.startOfDay(for: date)
            guard day <= Date.now, generatingDailyReviewDay != day, canGenerateDailyReview(on: day, reason: reason) else { continue }
            if let index = pendingDailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: day) }) {
                if reason == .regenerate || pendingDailySummaries[index].reason == .scheduled {
                    pendingDailySummaries[index].reason = reason
                }
            } else {
                pendingDailySummaries.append((day, reason))
            }
        }
        pendingDailySummaries.sort { $0.day < $1.day }
        processNextDailySummary()
    }

    private func startDailyReview(on day: Date, reason: DailySummaryReason) {
        let calendar = Calendar.current
        let responder = dailyReviewResponderOverride ?? dailySummaryResponder()
        if reason == .scheduled {
            guard responder != nil, state.captures.contains(where: {
                $0.eventTemplate != .dailyReview && calendar.isDate($0.createdAt, inSameDayAs: day)
            }) else { return }
        }
        let replacingID = (reason == .regenerate || reason == .scheduled) ? state.dailyReview(on: day)?.id : nil
        let taskID = beginTask("每日回顾", target: day.formatted(date: .abbreviated, time: .omitted), phase: "准备记录",
                               reviewDay: day, replacingDailyReviewID: replacingID) { [weak self] in
            self?.generateDailyReview(on: day)
        }
        guard let responder else {
            finishTask(taskID, state: .failed, message: ModelReviewError.unavailable.localizedDescription)
            return
        }
        isGeneratingDailySummary = true
        generatingDailyReviewDay = day
        let start = calendar.startOfDay(for: day)
        let end = min(calendar.date(byAdding: .day, value: 1, to: start) ?? day, .now)
        let period = ReviewPeriod(start: start, end: end, timeZoneIdentifier: calendar.timeZone.identifier)
        let modelStore = store
        let requestState = state
        dailyReviewStatusID = taskID
        dailyReviewTask = Task {
            defer {
                isGeneratingDailySummary = false; generatingDailyReviewDay = nil
                dailyReviewTask = nil; dailyReviewStatusID = nil; processNextDailySummary()
            }
            do {
                let outcome = try await modelStore.generateDirectDailyReview(day: day, period: period, responder: responder,
                    policy: reason.policy,
                    expectedConfiguration: requestState.llmConfiguration, expectedPrivacy: requestState.privacy,
                    onProgress: { progress in await self.updateReviewTask(taskID, progress: progress) },
                    onMetrics: { metrics in
                        await self.recordDiagnostic(.info, source: "DailySummary", message: "每日回顾处理统计", metadata: metrics.diagnosticMetadata)
                    })
                let summary = outcome.summary
                let partial = (summary.modelCoverage?.uncertainBlockCount ?? 0) > 0
                let normalizedDay = calendar.startOfDay(for: day)
                scheduledDailyTransientRetries.removeValue(forKey: normalizedDay)
                scheduledDailyRetryAfter.removeValue(forKey: normalizedDay)
                state = await modelStore.snapshot()
                let reminderNotice = outcome.reminders.added > 0 ? "，新增 \(outcome.reminders.added) 项待确认" : ""
                finishTask(taskID, state: partial ? .partial : .succeeded,
                    message: "回顾已保存" + reminderNotice, destination: .daily(summary.id), detail: outcome.metrics.detail)
                if (reason == .generate || reason == .regenerate), pendingPeriodReview == nil, pendingChatContinuation == nil { dailyToOpen = summary.id }
                // Do not run whole-archive maintenance in the user's completion path.
                // Pending local derived work is drained on the existing maintenance cycle.
                let shouldDeliverSystemNotice = reason == .scheduled || !NSApp.isActive
                if !Task.isCancelled, shouldDeliverSystemNotice, state.dailySummarySettings.notifyWhenReady == true {
                    let notice = AttentionNotice(kind: .dailyReview, title: RecallLocalization.both("每日回顾已整理好", "Daily review ready"),
                                                 body: summary.day.formatted(date: .abbreviated, time: .omitted), dailyReviewID: summary.id)
                    if await admitAttention(notice) {
                        do { try await notificationScheduler.deliverDailyBriefing(summary) }
                        catch { recordError(error, source: "DailySummary", message: "回顾已保存，通知投递失败") }
                    }
                }
            } catch is DailyReviewSkipped {
                tasks.removeAll { $0.id == taskID }
                taskRetryActions[taskID] = nil
                state = await store.snapshot()
            } catch {
                let cancelled = ModelCallCancellation.isCancellation(error)
                state = await store.snapshot()
                let saved = state.dailyReview(on: day)
                let normalizedDay = calendar.startOfDay(for: day)
                if !cancelled, reason == .scheduled, FileMemoryStore.isTransientScheduledRetryError(error) {
                    let retries = (scheduledDailyTransientRetries[normalizedDay] ?? 0) + 1
                    scheduledDailyTransientRetries[normalizedDay] = retries
                    if retries <= 2 {
                        let delay: TimeInterval = retries == 1 ? 30 : 120
                        scheduledDailyRetryAfter[normalizedDay] = Date.now.addingTimeInterval(delay)
                        scheduleTransientDailyRetry(after: delay)
                    }
                }
                finishTask(taskID, state: cancelled ? .cancelled : .failed,
                    message: dailyReviewFailureMessage(error, cancelled: cancelled, hasSaved: saved != nil),
                    destination: saved.map { .daily($0.id) },
                    detail: (error as? ReviewPreparationFailure)?.detail, error: error)
                if !cancelled { recordError(error, source: "DailySummary", message: "回顾未完成，未用本地摘录替换") }
            }
        }
    }

    private func dailyReviewFailureMessage(_ error: Error, cancelled: Bool, hasSaved: Bool) -> String {
        if cancelled {
            return hasSaved ? RecallLocalization.both("已取消，原回顾可继续查看。", "Cancelled. The saved review is still available.")
                : RecallLocalization.both("已取消，可手动重试。", "Cancelled. You can retry.")
        }
        if let reviewError = error as? ModelReviewError, case .validation(let issue) = reviewError {
            let message = RecallLocalization.both("回顾未完成，\(issue.explanation)，自动修正后仍未通过。",
                "The review did not pass validation after repair. \(issue.explanation).")
            return hasSaved ? message + RecallLocalization.both("原回顾可继续查看。", " The saved review is still available.") : message
        }
        return error.localizedDescription
    }

    func processNextDailySummary() {
        guard !isGeneratingDailySummary, !isGeneratingWeeklyReview, generatingTopicID == nil else { return }
        while !pendingDailySummaries.isEmpty, !isGeneratingDailySummary {
            let next = pendingDailySummaries.removeFirst()
            if canGenerateDailyReview(on: next.day, reason: next.reason) {
                startDailyReview(on: next.day, reason: next.reason)
            }
        }
        continuePendingPeriodReviewIfReady()
        continuePendingChatIfReady()
        processNextWeeklyReviewIfReady()
    }

    func processNextWeeklyReviewIfReady() {
        guard !isGeneratingWeeklyReview, !isGeneratingDailySummary, generatingTopicID == nil,
              pendingPeriodReview == nil, !queuedWeeklyReviews.isEmpty else { return }
        guard state.allowsModelTextProcessing || dailyReviewResponderOverride != nil else {
            clearQueuedWeeklyReviews()
            return
        }
        while !queuedWeeklyReviews.isEmpty {
            let next = queuedWeeklyReviews.removeFirst()
            if let required = next.requiredReportID,
               !state.weeklyReports.contains(where: { $0.id == required }) { continue }
            if next.fillsCurrentGaps || next.backfillDays != nil {
                // A previous request may already have filled overlapping days.
                let days = next.backfillDays.map { Array($0) }
                    ?? PeriodReviewFromDaily.gaps(in: state, period: next.period).allMissingDays
                backfillThenGenerateWeeklyReview(days: days, period: next.period, template: next.template,
                    scope: next.scope, replacing: next.replacing, announcesNotice: false, requiredReportID: next.requiredReportID)
            } else {
                generateWeeklyReview(period: next.period, template: next.template, scope: next.scope,
                    replacing: next.replacing, isRetry: next.isRetry, requiredReportID: next.requiredReportID)
            }
            return
        }
    }


    func dailySummaryResponder() -> (any LLMResponding)? {
        guard state.isModelReady else { return nil }
        return try? ModelResponderFactory.make(configuration: state.llmConfiguration)
    }

    func eligibleDailyReviewRecordDays(in targetState: RecallState, calendar: Calendar = .current) -> Set<Date> {
        let invalid = Set(targetState.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = targetState.privacy.excludedBundleIdentifiers
        var days = Set<Date>()
        for capture in targetState.captures {
            guard !invalid.contains(capture.id),
                  !excluded.contains(capture.sourceBundleIdentifier ?? ""),
                  capture.eventTemplate != .dailyReview,
                  capture.memoryDirective == nil,
                  capture.isMemoryEvidenceArchive != true else { continue }
            let body = capture.correctedText ?? capture.ocrText
            let hasBody = body.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            let hasNote = capture.userNote?.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
            guard hasBody || hasNote else { continue }
            days.insert(calendar.startOfDay(for: capture.createdAt))
        }
        return days
    }

    private func scheduleTransientDailyRetry(after delay: TimeInterval) {
        maintenanceCoordinator.scheduler.schedule(id: .scheduledDailyRetry, interval: max(delay, 1), repeats: false) { [weak self] in
            self?.generateMissedDailySummaryIfNeeded()
        }
    }

    func armDailySummaryTimer() {
        maintenanceCoordinator.scheduler.cancel(id: .dailySummary)
        let settings = state.dailySummarySettings
        guard settings.isEnabled else { return }

        let calendar = Calendar.current
        let now = Date.now
        var nextTrigger = settings.triggerDate(on: now, calendar: calendar)
        if nextTrigger <= now {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            nextTrigger = settings.triggerDate(on: tomorrow, calendar: calendar)
        }
        // +0.25s ensures wall-clock time has crossed `nextTrigger` when Timer fires slightly early.
        let interval = max(nextTrigger.timeIntervalSince(now) + 0.25, 1)
        maintenanceCoordinator.scheduler.schedule(id: .dailySummary, interval: interval, repeats: false) { [weak self] in
            guard let self else { return }
            let now = Date.now
            let targetDay: Date
            if self.state.dailySummarySettings.resolvedTargetDay == .sameDay {
                targetDay = now
            } else {
                targetDay = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
            }
            self.armDailySummaryTimer()
            self.generateScheduledDailyReview(on: targetDay)
        }
    }

    package func generateScheduledDailyReview(on day: Date) {
        enqueueDailyReviews([day], reason: .scheduled)
    }

    package func generateMissedDailySummaryIfNeeded() {
        let settings = state.dailySummarySettings
        guard settings.isEnabled, !isGeneratingDailySummary, !isDailyReviewBackfillPaused else { return }
        let now = Date.now
        let calendar = Calendar.current
        let capturedDays = eligibleDailyReviewRecordDays(in: state, calendar: calendar)
        let startOffset = settings.resolvedTargetDay == .sameDay ? 0 : 1
        let refreshMaxOffset = startOffset + DailySummarySettings.automaticRefreshLookbackDays - 1
        let offsets = Array(startOffset...DailySummarySettings.automaticLookbackDays)
        let dueDays = offsets.compactMap { offset -> Date? in
            guard let candidate = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let day = calendar.startOfDay(for: candidate)
            guard now >= settings.scheduledTriggerDate(forTargetDay: day, calendar: calendar) else { return nil }
            guard capturedDays.contains(day) else { return nil }
            if state.dailyReview(on: day, calendar: calendar) != nil, offset > refreshMaxOffset {
                return nil
            }
            guard canGenerateDailyReview(on: day, reason: .scheduled) else { return nil }
            return day
        }
        enqueueDailyReviews(dueDays, reason: .scheduled)
    }

    private func dailySummaryTimeText(_ settings: DailySummarySettings) -> String {
        String(format: "%02d:%02d", settings.hour, settings.minute)
    }

}
