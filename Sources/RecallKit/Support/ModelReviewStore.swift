import Foundation

extension FileMemoryStore {
    /// Queue time is measured by the caller; this measures only work executing inside the store.
    public func validateDailyDerivedReviewMeasured(_ expected: RecallState) throws -> Int {
        let started = Date.now
        try validateDailyDerivedReview(expected)
        return Int(Date.now.timeIntervalSince(started) * 1000)
    }

    /// Explicit generation prepares only this range. Pausing automatic processing does not
    /// prevent a user-requested review; the cloud permission always applies to every call.
    public func prepareModelReview(period: ReviewPeriod, sourceIDs: Set<UUID>? = nil,
                                   responder: any LLMResponding,
                                   expectedConfiguration: LLMConfiguration? = nil, expectedPrivacy: PrivacySettings? = nil,
                                   onPhase: (@Sendable (String) async -> Void)? = nil,
                                   onProgress: (@Sendable (ReviewGenerationProgress) async -> Void)? = nil) async throws -> RecallState {
        try Task.checkCancellation()
        guard state.isModelReady else { throw ModelReviewError.unavailable }
        guard expectedConfiguration == nil || state.llmConfiguration == expectedConfiguration,
              expectedPrivacy == nil || state.privacy == expectedPrivacy else { throw ModelReviewError.changed }
        let baseline = state
        let records = ModelReviewEvidence.records(in: baseline, period: period, sourceIDs: sourceIDs)
        guard !records.isEmpty else { throw WeeklyReviewError.noEvidence }
        let reused = records.filter { record in
            (record.manualMatter != nil && record.textOrigin == .userInput)
                || record.understanding.map { CaptureUnderstandingEngine.isCurrent($0, in: baseline) } == true
        }.count
        await onPhase?("准备记录")
        await onProgress?(ReviewGenerationProgress(.preparing, detail: "范围内有 \(records.count) 条记录，\(reused) 条可直接复用；仅补齐未处理的记录。"))
        let expected = Dictionary(uniqueKeysWithValues: records.map { ($0.id, CaptureUnderstandingEngine.sourceVersion($0, in: baseline)) })
        for (offset, record) in records.enumerated() {
            try Task.checkCancellation()
            try validateReviewPreparation(expected, baseline: baseline)
            if record.manualMatter != nil && record.textOrigin == .userInput { continue }
            if let result = state.captures.first(where: { $0.id == record.id })?.understanding,
               CaptureUnderstandingEngine.isCurrent(result, in: state) { continue }
            if state.understandingJobs.contains(where: { $0.captureID == record.id && $0.state == .discarded }) { throw ModelReviewError.declined }
            // Reuse completed pages after interruption. An explicitly retried failed job
            // resumes from its last saved page rather than restarting a long document.
            if let i = state.understandingJobs.firstIndex(where: { $0.captureID == record.id }),
               [.failed, .retrying, .paused, .completed].contains(state.understandingJobs[i].state) {
                let before = state
                if state.understandingJobs[i].state == .completed { state.understandingJobs[i] = CaptureUnderstandingJob(captureID: record.id) }
                else { state.understandingJobs[i].state = .queued; state.understandingJobs[i].attempts = 0; state.understandingJobs[i].retryAt = nil }
                do { try persist() } catch { state = before; throw error }
            }
            _ = try enqueueCaptureUnderstanding(captureID: record.id, forReview: true)
            while true {
                try Task.checkCancellation(); try validateReviewPreparation(expected, baseline: baseline)
                if let ready = state.captures.first(where: { $0.id == record.id })?.understanding,
                   CaptureUnderstandingEngine.isCurrent(ready, in: state) { break }
                guard let job = try claimCaptureUnderstanding(captureID: record.id, forReview: true) else {
                    if state.understandingJobs.contains(where: { $0.captureID == record.id && $0.state == .processing }) {
                        try await Task.sleep(for: .milliseconds(250)); continue
                    }
                    throw ModelReviewError.incomplete
                }
                let detail = "准备第 \(offset + 1)/\(records.count) 条记录 · 第 \(job.nextPage + 1)/\(job.pageCount) 段；已保存的段落不会重复处理。"
                await onProgress?(ReviewGenerationProgress(.preparing, detail: detail))
                do {
                    let outcome = try await processCaptureUnderstandingPage(job, responder: responder,
                        configuration: baseline.llmConfiguration, privacy: baseline.privacy, forReview: true, beforeCall: {
                        try await self.validateReviewPreparation(expected, baseline: baseline)
                    }, onRepair: { issue in
                        await onProgress?(ReviewGenerationProgress(.preparing, detail: "\(detail)\n\(issue.explanation)，正在自动修正一次。"))
                    })
                    if case .subdivided = outcome {
                        await onProgress?(ReviewGenerationProgress(.preparing,
                            detail: "第 \(offset + 1)/\(records.count) 条记录超出模型单次容量，已拆成更小段继续；原文和已完成进度保留。"))
                    }
                } catch {
                    // Preserve cursor and accepted pages on cancellation. Changed sources will
                    // be reset by the normal source-version reconciliation.
                    if ModelCallCancellation.isCancellation(error) {
                        try releaseCaptureUnderstanding(job, pause: true)
                        throw CancellationError()
                    }
                    let changed = (error as? CaptureUnderstandingError).map { if case .changed = $0 { true } else { false } } ?? false
                    let reviewChanged = (error as? ModelReviewError).map { if case .changed = $0 { true } else { false } } ?? false
                    try failCaptureUnderstanding(job, changed: changed || reviewChanged, error: error)
                    if changed || reviewChanged { throw error }
                    throw ReviewPreparationFailure(record: offset + 1, total: records.count, page: job.nextPage + 1,
                        pageCount: job.pageCount, reason: ReviewProcessingDiagnostics.reason(for: error), code: ReviewProcessingDiagnostics.code(for: error))
                }
            }
        }
        try validateReviewPreparation(expected, baseline: baseline)
        return state
    }

    func validateReviewPreparation(_ versions: [UUID: String], baseline: RecallState) throws {
        try Task.checkCancellation()
        guard state.allowsModelTextProcessing, state.privacy == baseline.privacy,
              state.llmConfiguration == baseline.llmConfiguration,
              state.matterCorrections == baseline.matterCorrections,
              SummaryFeedbackLearning.revision(in: state) == SummaryFeedbackLearning.revision(in: baseline) else { throw ModelReviewError.changed }
        let sources = Dictionary(uniqueKeysWithValues: state.correctedForAnalysis().captures.map { ($0.id, $0) })
        guard versions.allSatisfy({ id, version in
            sources[id].map { CaptureUnderstandingEngine.sourceVersion($0, in: state) == version
                && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") } ?? false
        }) else { throw ModelReviewError.changed }
    }

    public func validateModelReview(_ expected: RecallState, period: ReviewPeriod, sourceIDs: Set<UUID>? = nil) throws {
        try Task.checkCancellation()
        let oldRecords = ModelReviewEvidence.records(in: expected, period: period, sourceIDs: sourceIDs)
        let currentRecords = ModelReviewEvidence.records(in: state, period: period, sourceIDs: sourceIDs)
        guard Set(oldRecords.map(\.id)) == Set(currentRecords.map(\.id)) else { throw ModelReviewError.changed }
        try validateDailySummaryModelCall(sourceIDs: Set(oldRecords.map(\.id)).union(oldRecords.compactMap(\.understanding).flatMap { $0.sourceVersions.keys }), expected: expected)
    }
}

extension FileMemoryStore {
    /// A review derived from daily reviews depends only on privacy, configuration and corrections;
    /// its sources are checked again when the report is committed.
    public func validateDailyDerivedReview(_ expected: RecallState) throws {
        try Task.checkCancellation()
        guard state.allowsModelTextProcessing, state.privacy == expected.privacy,
              state.llmConfiguration == expected.llmConfiguration,
              state.matterCorrections == expected.matterCorrections,
              state.memoryKnowledgeSettings == expected.memoryKnowledgeSettings,
              state.personaProfileRevision == expected.personaProfileRevision,
              state.dismissedPersonaDimensions == expected.dismissedPersonaDimensions,
              state.memoryKnowledge.claims.filter({ $0.kind.isPersonal && $0.usable() }) == expected.memoryKnowledge.claims.filter({ $0.kind.isPersonal && $0.usable() }),
              SummaryFeedbackLearning.revision(in: state) == SummaryFeedbackLearning.revision(in: expected),
              state.dailySummaries == expected.dailySummaries
        else { throw ModelReviewError.changed }
        // Compare the actual dependencies without rebuilding the whole knowledge graph (twice)
        // for every model request. New unrelated captures are harmless; edits/deletions are not.
        let ids = Set(expected.dailySummaries.flatMap { summary in
            summary.sourceCaptureIDs + summary.items.flatMap(\.evidenceIDs) + summary.ledger.flatMap(\.evidenceIDs)
        }).union(expected.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.usable() }.flatMap(\.sourceIDs))
        let before = Dictionary(uniqueKeysWithValues: expected.captures.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        let live = Dictionary(uniqueKeysWithValues: state.captures.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        guard before.count == live.count, before.allSatisfy({ id, source in
            live[id].map { MemoryKnowledgeEngine.sameSourceContent(source, $0) } == true
        }) else { throw ModelReviewError.changed }
    }
    public func commitModelDailySummary(_ summary: DailySummary, expected: RecallState, period: ReviewPeriod) throws {
        try Task.checkCancellation()
        try validateModelReview(expected, period: period)
        let before = state
        state.dailySummaries.removeAll { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }
        var saved = summary
        if let old = before.dailySummaries.first(where: { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }) {
            saved.versions = Array(([DailyReviewVersion(summary: old)] + (old.versions ?? [])).prefix(8))
            saved.sourceCaptureIDs = Array(Set(saved.sourceCaptureIDs + (saved.versions ?? []).flatMap(\.sourceIDs)))
        }
        state.dailySummaries.append(saved)
        state.dailySummaries.sort { $0.day > $1.day }
        projectDayFromMatters(saved.day)
        do { try Task.checkCancellation(); try persist() } catch { state = before; throw error }
    }
    public func stopLegacyReviewRefinement(_ report: WeeklyReport, schedule: ReviewSchedule) throws {
        guard let i = state.weeklyReports.firstIndex(where: { $0.id == report.id }), state.reviewSchedules.contains(schedule) else { return }
        let before = state
        state.weeklyReports[i].refinementPending = false
        do { try persist() } catch { state = before; throw error }
    }
}

extension FileMemoryStore {
    /// A newly completed interpretation must not erase a previous review before a new
    /// synthesis succeeds. Never restore after raw edits, corrections, exclusion or deletion.
    func preserveReviewHistory(from previous: RecallState) {
        let missingDaily = !previous.dailySummaries.isEmpty && {
            let existingIDs = Set(state.dailySummaries.map(\.id))
            return previous.dailySummaries.contains { !existingIDs.contains($0.id) }
        }()
        let existingWeeklyIndexByID = Dictionary(
            uniqueKeysWithValues: state.weeklyReports.enumerated().map { ($0.element.id, $0.offset) }
        )
        let invalidatedWeekly = previous.weeklyReports.contains { report in
            guard report.isReadable, let i = existingWeeklyIndexByID[report.id] else { return false }
            return !state.weeklyReports[i].isReadable
        }
        let existingTopicReviewIDs = Set(state.topicReviews.map(\.id))
        let missingTopicReview = previous.topicReviews.contains { !existingTopicReviewIDs.contains($0.id) }
        guard missingDaily || invalidatedWeekly || missingTopicReview else { return }

        let current = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        let before = Dictionary(uniqueKeysWithValues: previous.captures.map { ($0.id, $0) })
        let correctionsAndFeedbackSame = previous.matterCorrections == state.matterCorrections
            && previous.summaryFeedback == state.summaryFeedback
        var prevValidator = CaptureUnderstandingEngine.Validator(state: previous)
        var currValidator = CaptureUnderstandingEngine.Validator(state: state)
        let correctionsByCapture = MemoryKnowledgeEngine.groupCorrectionsByCaptureID(state.matterCorrections)

        func unchanged(_ ids: Set<UUID>) -> Bool {
            !ids.isEmpty && ids.allSatisfy { id in
                guard let old = before[id], let source = current[id],
                      !state.privacy.excludedBundleIdentifiers.contains(source.sourceBundleIdentifier ?? "") else { return false }
                if correctionsAndFeedbackSame && old._rawSourceGeneration == source._rawSourceGeneration {
                    return true
                }
                return prevValidator.currentSourceVersion(for: id) == currValidator.currentSourceVersion(for: id)
            }
        }
        if missingDaily {
            var existingDailyIDs = Set(state.dailySummaries.map(\.id))
            var appended = false
            for report in previous.dailySummaries where !existingDailyIDs.contains(report.id) && unchanged(Set(report.sourceCaptureIDs)) {
                state.dailySummaries.append(report)
                existingDailyIDs.insert(report.id)
                appended = true
            }
            if appended {
                state.dailySummaries.sort { $0.day > $1.day }
            }
        }
        if invalidatedWeekly {
            for var report in previous.weeklyReports where report.isReadable {
                guard let i = existingWeeklyIndexByID[report.id], !state.weeklyReports[i].isReadable else { continue }
                guard unchanged(report.sourceIDs) else { continue }
                report.sourceVersions = Dictionary(uniqueKeysWithValues: report.sourceIDs.compactMap { id in
                    guard let source = current[id] else { return nil }
                    return (id, WeeklyReviewEngine.sourceVersion(source, state: state, matchingCorrections: correctionsByCapture[id] ?? []))
                })
                state.weeklyReports[i] = report
            }
        }
        if missingTopicReview {
            for var review in previous.topicReviews where !existingTopicReviewIDs.contains(review.id) && unchanged(Set(review.sourceVersions.keys)) {
                review.sourceVersions = Dictionary(uniqueKeysWithValues: review.sourceVersions.keys.compactMap { id in
                    guard let source = current[id] else { return nil }
                    return (id, WeeklyReviewEngine.sourceVersion(source, state: state, matchingCorrections: correctionsByCapture[id] ?? []))
                })
                state.topicReviews.removeAll { $0.id == review.id }
                state.topicReviews.append(review)
            }
        }
    }
}
