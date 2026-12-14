import Foundation

public struct DirectDailyReviewOutcome: Sendable {
    public var summary: DailySummary
    public var metrics: DailyReviewMetrics
    public var reminders = DailyReminderSync()
}

public enum DailyReviewGenerationPolicy: Sendable {
    case replaceExisting, fillMissing, scheduled
}

public enum DailyReviewSkipped: Error {
    case alreadySaved, alreadyAttempted, inProgress, scheduleDisabled
}

extension RecallState {
    public func dailyReview(on day: Date, calendar: Calendar = .current) -> DailySummary? {
        dailySummaries.first { calendar.isDate($0.day, inSameDayAs: day) }
    }

    public func hasAttemptedDailyReview(on day: Date, calendar: Calendar = .current) -> Bool {
        dailyReviewAttemptedDays.contains { calendar.isDate($0, inSameDayAs: day) }
    }

    public static func dailyReviewDayKey(for day: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: day))
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    /// Returns IDs of review-eligible captures on `day` not yet included in the saved daily review.
    public func uncoveredDailyReviewCaptureIDs(on day: Date, period: ReviewPeriod? = nil, calendar: Calendar = .current) -> Set<UUID> {
        let start = calendar.startOfDay(for: day)
        guard let summary = dailyReview(on: start, calendar: calendar) else { return [] }
        let resolvedPeriod: ReviewPeriod
        if let period {
            resolvedPeriod = period
        } else {
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            resolvedPeriod = ReviewPeriod(start: start, end: end, timeZoneIdentifier: calendar.timeZone.identifier)
        }
        let eligible = Set(ModelReviewEvidence.records(in: self, period: resolvedPeriod).map(\.id))
        return eligible.subtracting(summary.sourceCaptureIDs)
    }

    /// True when `day` already has a saved daily review created before its scheduled trigger time,
    /// newer review-eligible captures arrived after that review, and this trigger slot has not yet
    /// attempted an automatic refresh.
    public func canRunScheduledDailyReviewRefresh(
        on day: Date,
        now: Date = .now,
        period: ReviewPeriod? = nil,
        calendar: Calendar = .current
    ) -> Bool {
        guard dailySummarySettings.isEnabled else { return false }
        let start = calendar.startOfDay(for: day)
        guard let summary = dailyReview(on: start, calendar: calendar) else { return false }
        let triggerDate = dailySummarySettings.scheduledTriggerDate(forTargetDay: start, calendar: calendar)
        guard now >= triggerDate, summary.createdAt < triggerDate else { return false }
        let dayKey = Self.dailyReviewDayKey(for: start, calendar: calendar)
        guard dailyReviewScheduledRefreshTriggers[dayKey] != triggerDate else { return false }
        return !uncoveredDailyReviewCaptureIDs(on: start, period: period, calendar: calendar).isEmpty
    }
}

private actor DailyReviewMeter: LLMResponding {
    let responder: any LLMResponding
    var metrics = DailyReviewMetrics()
    init(_ responder: any LLMResponding) { self.responder = responder }
    func answer(to request: LLMRequest) async throws -> LLMAnswer {
        try Task.checkCancellation()
        metrics.modelCalls += 1
        metrics.inputBytes += request.question.utf8.count + request.context.reduce(0) { $0 + $1.ocrText.utf8.count }
        let start = Date.now
        defer { metrics.modelMilliseconds += Self.milliseconds(since: start) }
        return try await responder.answerCancellably(to: request)
    }
    func prepared(_ input: DailyReviewInput, milliseconds: Int) {
        metrics.sourceCount = input.recordIDs.count; metrics.documentCount = input.documents.count
        metrics.reusedRecords = input.reusedRecords; metrics.readMilliseconds = milliseconds
    }
    func hit() { metrics.cacheHits += 1 }
    func finish(start: Date, saveMilliseconds: Int = 0) -> DailyReviewMetrics {
        metrics.totalMilliseconds = Self.milliseconds(since: start); metrics.saveMilliseconds = saveMilliseconds
        return metrics
    }
    static func milliseconds(since start: Date) -> Int { max(0, Int(Date.now.timeIntervalSince(start) * 1000)) }
}

extension FileMemoryStore {
    /// The app's single entry point for manual, scheduled and retried daily reviews.
    /// This never prepares per-capture understanding or invokes independent model audits.
    public func generateDirectDailyReview(day: Date, period: ReviewPeriod, responder: any LLMResponding,
                                          policy: DailyReviewGenerationPolicy = .replaceExisting,
                                          expectedConfiguration: LLMConfiguration? = nil, expectedPrivacy: PrivacySettings? = nil,
                                          limits: DailyReviewLimits = DailyReviewLimits(),
                                          onProgress: (@Sendable (ReviewGenerationProgress) async -> Void)? = nil,
                                          onMetrics: (@Sendable (DailyReviewMetrics) async -> Void)? = nil) async throws -> DirectDailyReviewOutcome {
        let start = Date.now, meter = DailyReviewMeter(responder)
        let calendar = Calendar.current
        let reviewDay = calendar.startOfDay(for: day)
        do {
            try Task.checkCancellation()
            let original = state.dailyReview(on: reviewDay, calendar: calendar)
            let isScheduledRefresh: Bool
            let scheduledRefreshTrigger: Date?
            if policy == .scheduled {
                guard state.dailySummarySettings.isEnabled else { throw DailyReviewSkipped.scheduleDisabled }
                if original != nil {
                    let trigger = state.dailySummarySettings.scheduledTriggerDate(forTargetDay: reviewDay, calendar: calendar)
                    guard state.canRunScheduledDailyReviewRefresh(on: reviewDay, now: start, period: period, calendar: calendar) else {
                        let key = RecallState.dailyReviewDayKey(for: reviewDay, calendar: calendar)
                        if state.dailyReviewScheduledRefreshTriggers[key] == trigger {
                            throw DailyReviewSkipped.alreadyAttempted
                        }
                        throw DailyReviewSkipped.alreadySaved
                    }
                    isScheduledRefresh = true
                    scheduledRefreshTrigger = trigger
                } else {
                    guard !state.hasAttemptedDailyReview(on: reviewDay, calendar: calendar) else { throw DailyReviewSkipped.alreadyAttempted }
                    isScheduledRefresh = false
                    scheduledRefreshTrigger = nil
                }
            } else {
                if policy != .replaceExisting, original != nil { throw DailyReviewSkipped.alreadySaved }
                isScheduledRefresh = false
                scheduledRefreshTrigger = nil
            }
            guard state.privacy.cloudUseEnabled, state.llmConfiguration.provider != .localOnly, state.llmConfiguration.hasCredential,
                  expectedConfiguration == nil || state.llmConfiguration == expectedConfiguration,
                  expectedPrivacy == nil || state.privacy == expectedPrivacy else { throw ModelReviewError.unavailable }
            guard activeDailyReviewDays.insert(reviewDay).inserted else { throw DailyReviewSkipped.inProgress }
            defer { activeDailyReviewDays.remove(reviewDay) }

            // Claim the date before requesting the model only for scheduled runs. Manual or
            // pre-trigger backfill attempts (such as Sunday evening weekly backfill before
            // Monday's scheduled summary time) must not block the scheduled run if they fail.
            // Transient network or upstream overload errors release the marker so scheduled
            // backfill can retry with bounded backoff.
            let recordedAttemptNow: Bool
            let recordedRefreshAttemptNow: Bool
            if isScheduledRefresh, let trigger = scheduledRefreshTrigger {
                recordedAttemptNow = false
                recordedRefreshAttemptNow = try recordScheduledRefreshAttempt(on: reviewDay, trigger: trigger, now: start, calendar: calendar)
            } else if policy == .scheduled {
                recordedAttemptNow = try recordDailyReviewAttempt(on: reviewDay, now: start, calendar: calendar)
                recordedRefreshAttemptNow = false
            } else {
                recordedAttemptNow = false
                recordedRefreshAttemptNow = false
            }
            let baseline = state
            await onProgress?(ReviewGenerationProgress(.preparing, detail: "正在读取所选日期的材料；已有整理直接复用，其余使用脱敏原文。"))
            let preparation = Task.detached(priority: .userInitiated) {
                try DailyReviewInput.make(in: baseline, period: period, previous: original)
            }
            let input = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
            await meter.prepared(input, milliseconds: DailyReviewMeter.milliseconds(since: start))
            try validateDirectDailyReview(input, baseline: baseline)
            let checkpoints = state.dailyReviewCheckpoints.filter { checkpoint in
                checkpoint.configurationVersion == input.configurationVersion && checkpoint.feedbackRevision == input.feedbackRevision
                    && Date.now.timeIntervalSince(checkpoint.createdAt) <= 7 * 86_400
                    && checkpoint.sourceVersions.allSatisfy { input.sourceVersions[$0.key] == $0.value }
            }
            let result: ModelReviewResult
            do {
                result = try await DirectDailyReviewEngine(limits: limits).generate(input, checkpoints: checkpoints,
                    beforeCall: { try await self.validateDirectDailyReview(input, baseline: baseline) },
                    saveCheckpoint: { try await self.saveDailyReviewCheckpoint($0, input: input, baseline: baseline) },
                    onProgress: onProgress, onCacheHit: { await meter.hit() }, responder: meter)
            } catch {
                if policy == .scheduled && Self.isTransientScheduledRetryError(error) {
                    if recordedRefreshAttemptNow, let trigger = scheduledRefreshTrigger {
                        try? releaseScheduledRefreshAttempt(on: reviewDay, trigger: trigger, calendar: calendar)
                    } else if recordedAttemptNow {
                        try? releaseDailyReviewAttempt(on: reviewDay, calendar: calendar)
                    }
                }
                throw error
            }
            try Task.checkCancellation(); try validateDirectDailyReview(input, baseline: baseline)
            guard !result.items.isEmpty else { throw WeeklyReviewError.noEvidence }
            var summary = result.dailySummary(day: day)
            let contextIDs = DailyReviewReminderEngine.contextIDs(input.reminderContext)
            for i in summary.items.indices {
                if let id = summary.items[i].knowledge?.reminderID,
                   contextIDs.contains(id), let original = baseline.reminders.first(where: { $0.id == id }) {
                    summary.items[i].knowledge?.reminderRevision = SummaryFeedbackLearning.hash(original)
                } else { summary.items[i].knowledge?.reminderID = nil }
            }
            await onProgress?(ReviewGenerationProgress(.saving, detail: "回顾已生成，本地来源和格式校验通过，正在保存。"))
            try Task.checkCancellation(); try validateDirectDailyReview(input, baseline: baseline)
            let old = state.dailyReview(on: reviewDay, calendar: calendar)
            if policy != .replaceExisting, !isScheduledRefresh, old != nil { throw DailyReviewSkipped.alreadySaved }
            guard old?.id == original?.id, old?.content == original?.content else { throw ModelReviewError.changed }
            let saveStart = Date.now, previous = state
            var saved = summary
            if let old {
                saved.versions = Array(([DailyReviewVersion(summary: old)] + (old.versions ?? [])).prefix(8))
                saved.sourceCaptureIDs = Array(Set(saved.sourceCaptureIDs + (saved.versions ?? []).flatMap(\.sourceIDs)))
            }
            state.dailySummaries.removeAll { calendar.isDate($0.day, inSameDayAs: reviewDay) }
            state.dailySummaries.append(saved); state.dailySummaries.sort { $0.day > $1.day }
            let liveSummaries = Set(state.dailySummaries.map(\.id))
            state.pendingDailyReviewMaintenance.removeAll { !liveSummaries.contains($0) }
            state.pendingDailyReviewMaintenance.append(saved.id)
            // 新一天的主题进入登记表，下一次回顾才有已有主题可选；同时同步更新关于我的高置信度候选，无需等待 5 分钟后台维护。
            syncTopicRegistry(for: saved)
            state.syncPersonalCandidatesFromDailyReviews()
            state.enqueueCognitionIfAllowed(for: saved)
            let reminders = DailyReviewReminderEngine.reconcile(&state)
            do { try persistReviewState(indexChanged: true) } catch { state = previous; throw error }
            let metrics = await meter.finish(start: start, saveMilliseconds: DailyReviewMeter.milliseconds(since: saveStart))
            await onMetrics?(metrics)
            return DirectDailyReviewOutcome(summary: saved, metrics: metrics, reminders: reminders)
        } catch let skip as DailyReviewSkipped {
            throw skip
        } catch {
            let metrics = await meter.finish(start: start)
            await onMetrics?(metrics)
            if ModelCallCancellation.isCancellation(error) { throw CancellationError() }
            throw error
        }
    }

    @discardableResult
    private func recordDailyReviewAttempt(on day: Date, now: Date, calendar: Calendar) throws -> Bool {
        let today = calendar.startOfDay(for: now)
        guard let earliest = calendar.date(byAdding: .day, value: -DailySummarySettings.automaticLookbackDays, to: today),
              (earliest...today).contains(day), !state.hasAttemptedDailyReview(on: day, calendar: calendar) else { return false }
        let previous = state
        state.dailyReviewAttemptedDays = state.dailyReviewAttemptedDays.filter { (earliest...today).contains($0) } + [day]
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
        return true
    }

    private func releaseDailyReviewAttempt(on day: Date, calendar: Calendar) throws {
        guard state.hasAttemptedDailyReview(on: day, calendar: calendar) else { return }
        let previous = state
        state.dailyReviewAttemptedDays.removeAll { calendar.isDate($0, inSameDayAs: day) }
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
    }

    @discardableResult
    private func recordScheduledRefreshAttempt(on day: Date, trigger: Date, now: Date, calendar: Calendar) throws -> Bool {
        let today = calendar.startOfDay(for: now)
        let key = RecallState.dailyReviewDayKey(for: day, calendar: calendar)
        guard state.dailyReviewScheduledRefreshTriggers[key] != trigger else { return false }
        let earliest = calendar.date(byAdding: .day, value: -DailySummarySettings.automaticLookbackDays, to: today) ?? today
        let cutoff = calendar.date(byAdding: .day, value: -1, to: earliest) ?? earliest
        let previous = state
        var updated = state.dailyReviewScheduledRefreshTriggers.filter { $0.value >= cutoff }
        updated[key] = trigger
        state.dailyReviewScheduledRefreshTriggers = updated
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
        return true
    }

    private func releaseScheduledRefreshAttempt(on day: Date, trigger: Date, calendar: Calendar) throws {
        let key = RecallState.dailyReviewDayKey(for: day, calendar: calendar)
        guard state.dailyReviewScheduledRefreshTriggers[key] == trigger else { return }
        let previous = state
        state.dailyReviewScheduledRefreshTriggers.removeValue(forKey: key)
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
    }

    /// True when an error indicates a transient network transport failure (e.g. Wi-Fi still reconnecting after wake)
    /// rather than a model output/validation/authorization error.
    public static func isTransientNetworkError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .timedOut,
                 .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return [
                NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff
            ].contains(nsError.code)
        }
        return false
    }

    /// True when a scheduled daily review failed due to a transient transport or upstream overload error
    /// (e.g. Wi-Fi reconnecting after wake, HTTP 429/503/529) rather than a persistent format/auth/business error.
    public static func isTransientScheduledRetryError(_ error: Error) -> Bool {
        if isTransientNetworkError(error) { return true }
        if let failure = error as? LLMResponseFailure { return failure.isTransientServiceError }
        return false
    }

    private func validateDirectDailyReview(_ input: DailyReviewInput, baseline: RecallState) throws {
        try Task.checkCancellation()
        guard state.privacy.cloudUseEnabled, state.privacy == baseline.privacy, state.llmConfiguration == baseline.llmConfiguration,
              state.matterCorrections == baseline.matterCorrections,
              SummaryFeedbackLearning.revision(in: state) == input.feedbackRevision,
              Set(ModelReviewEvidence.records(in: state, period: input.period).map(\.id)) == input.recordIDs else { throw ModelReviewError.changed }
        let live = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        guard input.sourceVersions.allSatisfy({ id, version in
            guard let source = live[id], !state.privacy.excludedBundleIdentifiers.contains(source.sourceBundleIdentifier ?? "") else { return false }
            return CaptureUnderstandingEngine.sourceVersion(source, in: state) == version
        }) else { throw ModelReviewError.changed }
    }
    private func saveDailyReviewCheckpoint(_ checkpoint: DailyReviewCheckpoint, input: DailyReviewInput, baseline: RecallState) throws {
        try validateDirectDailyReview(input, baseline: baseline)
        let previous = state
        state.dailyReviewCheckpoints.removeAll { $0.key == checkpoint.key }
        state.dailyReviewCheckpoints.append(checkpoint)
        state.dailyReviewCheckpoints = Array(state.dailyReviewCheckpoints.suffix(128))
        do { try persistReviewState() } catch { state = previous; throw error }
    }
    func reconcileDailyReviewCheckpoints(now: Date = .now) { state.reconcileDailyReviewCheckpoints(now: now) }
    /// Drained by the existing local maintenance cycle, not the user's model wait.
    func finishPendingDailyReviewMaintenance() {
        guard let id = state.pendingDailyReviewMaintenance.first else { return }
        state.pendingDailyReviewMaintenance.removeFirst()
        guard let summary = state.dailySummaries.first(where: { $0.id == id }) else { return }
        projectDayFromMatters(summary.day)
    }
}

