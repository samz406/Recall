import Foundation

public struct CognitionRunOutcome: Sendable, Equatable {
    public var extractedCount: Int
    public var generatedSignals: [CognitiveSignal]
    public var proactiveNoticeToDeliver: AttentionNotice?
    public var modelUsed: Bool
    public var modelFallbackUsed: Bool

    public init(
        extractedCount: Int = 0,
        generatedSignals: [CognitiveSignal] = [],
        proactiveNoticeToDeliver: AttentionNotice? = nil,
        modelUsed: Bool = false,
        modelFallbackUsed: Bool = false
    ) {
        self.extractedCount = extractedCount
        self.generatedSignals = generatedSignals
        self.proactiveNoticeToDeliver = proactiveNoticeToDeliver
        self.modelUsed = modelUsed
        self.modelFallbackUsed = modelFallbackUsed
    }
}

extension RecallState {
    public mutating func enqueueCognitionIfAllowed(for summary: DailySummary, now: Date = .now) {
        guard cognition.settings.isRunningAllowed else { return }
        let version = CognitionExtractor.ledgerVersion(for: summary, in: self)
        if cognition.processedLedgerVersions[summary.id.uuidString] == version,
           !cognition.jobs.contains(where: { $0.summaryID == summary.id && $0.status != .completed }) {
            return
        }
        if let idx = cognition.jobs.firstIndex(where: { $0.summaryID == summary.id }) {
            cognition.jobs[idx].ledgerVersion = version
            cognition.jobs[idx].status = .queued
            cognition.jobs[idx].attempts = 0
            cognition.jobs[idx].failure = nil
            cognition.jobs[idx].retryAt = nil
            cognition.jobs[idx].updatedAt = now
        } else {
            cognition.jobs.append(CognitionJob(summaryID: summary.id, ledgerVersion: version, status: .queued, updatedAt: now))
        }
    }
}

extension FileMemoryStore {
    /// 认知层主处理循环：本地确定性抽取 -> SQLite 概念向量更新 -> 可选模型精炼（带校验与失败回退）-> 检测器与主动预算。
    /// 当 `cognition.settings.enabled == false` 或 `paused == true` 时不执行任何任务。
    @discardableResult
    public func processCognition(
        responder: (any LLMResponding)? = nil,
        forceDetectors: Bool = false,
        forceDiscovery: Bool = false,
        now: Date = .now,
        calendar: Calendar = .current
    ) async throws -> CognitionRunOutcome {
        try await refreshCognition(responder: responder, forceDetectors: forceDetectors, forceDiscovery: forceDiscovery, now: now,
                                   calendar: calendar, previousReviews: state.cognition.stances.filter { $0.reviewSourceID != nil })
    }

    private func refreshCognition(responder: (any LLMResponding)?, forceDetectors: Bool, forceDiscovery: Bool = false, now: Date,
                                  calendar: Calendar, previousReviews: [StanceSnapshot]) async throws -> CognitionRunOutcome {
        guard !cognitionRefreshInFlight, state.cognition.settings.isRunningAllowed else {
            return CognitionRunOutcome()
        }
        cognitionRefreshInFlight = true
        defer { cognitionRefreshInFlight = false }

        var totalExtracted = 0
        var didExtractAny = false

        // 1. 确保所有未处理或版本变化的每日回顾账本进入本地抽取；若某日回顾被删除或版本变化，先撤回其旧贡献
        let liveSummaryIDStrings = Set(state.dailySummaries.map { $0.id.uuidString })
        let orphanedSummaryKeys = state.cognition.processedLedgerVersions.keys.filter { !liveSummaryIDStrings.contains($0) }
        for key in orphanedSummaryKeys {
            if let uuid = UUID(uuidString: key) {
                state.cognition.retractLedgerContributions(of: uuid)
                didExtractAny = true
            }
            state.cognition.processedLedgerVersions.removeValue(forKey: key)
        }

        let sortedSummaries = state.dailySummaries.sorted { $0.day < $1.day }
        for summary in sortedSummaries {
            let version = CognitionExtractor.ledgerVersion(for: summary, in: state)
            let existingJobIdx = state.cognition.jobs.firstIndex(where: { $0.summaryID == summary.id })
            if let jIdx = existingJobIdx {
                let job = state.cognition.jobs[jIdx]
                if job.status == .failed && (job.attempts >= 3 || (job.retryAt ?? .distantPast) > now) && state.cognition.processedLedgerVersions[summary.id.uuidString] == version {
                    continue
                }
            }
            let previousVersion = state.cognition.processedLedgerVersions[summary.id.uuidString]
            if previousVersion != version {
                if previousVersion != nil {
                    state.cognition.retractLedgerContributions(of: summary.id)
                }
                let count = CognitionExtractor.extract(summary: summary, into: &state, calendar: calendar)
                totalExtracted += count
                state.cognition.processedLedgerVersions[summary.id.uuidString] = version
                didExtractAny = true
                if let jIdx = existingJobIdx {
                    if !CognitionRefiner.canUseModel(in: state) {
                        state.cognition.jobs[jIdx].status = count > 0 ? .completed : .insufficientEvidence
                        state.cognition.jobs[jIdx].updatedAt = now
                    }
                }
            } else if let jIdx = existingJobIdx, !CognitionRefiner.canUseModel(in: state), state.cognition.jobs[jIdx].status == .queued {
                state.cognition.jobs[jIdx].status = .completed
                state.cognition.jobs[jIdx].updatedAt = now
            }
        }

        // 补充提取尚未生成每日回顾的本人直接思考输入
        let beforeThreads = state.cognition.threads.count
        let beforeStances = state.cognition.stances.count
        CognitionExtractor.extractDirectUserThoughts(in: &state, calendar: calendar)
        if state.cognition.threads.count != beforeThreads || state.cognition.stances.count != beforeStances {
            didExtractAny = true
            totalExtracted += (state.cognition.threads.count - beforeThreads) + (state.cognition.stances.count - beforeStances)
        }

        let beforeAudit = state.cognition.signals.count
        if ThinkingEvidence.audit(&state) { didExtractAny = true }
        if !state.cognition.signals.isEmpty {
            CognitionDetectors.pruneStaleSignals(in: &state, now: now)
        }
        if state.cognition.signals.count != beforeAudit {
            ThinkingEvidence.cleanNotices(&state)
            didExtractAny = true
        }
        if !previousReviews.isEmpty {
            // Ledger refreshes can replace snapshot UUIDs. Match only the original statement
            // and its live sources, never a similar title or a topic alone.
            let live = Set(EvidenceAccess.records(state).map(\.id))
            for old in previousReviews {
                guard let note = old.reviewSourceID, live.contains(note),
                      let i = state.cognition.stances.firstIndex(where: {
                          $0.reviewSourceID == nil && $0.day == old.day && $0.statement == old.statement
                              && $0.subjectKey == old.subjectKey && Set($0.evidence) == Set(old.evidence)
                      }) else { continue }
                state.cognition.stances[i].reviewSourceID = note
                didExtractAny = true
            }
        }
        if let currentSnapshot = state.cognition.snapshots.first(where: { $0.monthKey == CognitiveSnapshot.rollingCurrentKey }),
           CognitionDetectors.hasUnmergedVariantFocuses(in: currentSnapshot) {
            CognitionDetectors.updateMonthlySnapshots(in: &state, now: now, calendar: calendar)
            didExtractAny = true
        }
        if didExtractAny {
            try persistReviewState(indexChanged: true, invalidateAnalysis: false)
        }

        // 2. 可选模型精炼（满足门禁时才调用；支持取消保留检查点、来源变更拒绝提交、失败回退到本地结果）
        var verifiedRelations: [VerifiedStanceRelation] = []
        var verifiedDecisionAlts: [UUID: Bool] = [:]
        var modelUsed = false
        var modelFallbackUsed = false

        let eligibleJobIndices = state.cognition.jobs.indices.filter { idx in
            let job = state.cognition.jobs[idx]
            return job.status == .queued || (job.status == .failed && job.attempts < 3 && (job.retryAt ?? .distantPast) <= now)
        }

        if CognitionRefiner.canUseModel(in: state), let responder {
            let batch = CognitionRefiner.buildBatch(in: state)
            if !batch.isEmpty {
                let baselineRevision = state.cognition.revision
                let baselineSourceVersions = currentSourceVersionSnapshot()
                for idx in eligibleJobIndices {
                    state.cognition.jobs[idx].status = .running
                    state.cognition.jobs[idx].updatedAt = now
                }
                try persistReviewState(invalidateAnalysis: false)

                do {
                    try Task.checkCancellation()
                    let refined = try await CognitionRefiner.refineBatch(batch, responder: responder)
                    try Task.checkCancellation()

                    // 并发安全校验：若生成期间源记录被删除/修改或设置已变更，拒绝提交旧草稿
                    guard state.cognition.settings.isRunningAllowed,
                          state.cognition.revision == baselineRevision,
                          currentSourceVersionSnapshot() == baselineSourceVersions else {
                        throw CognitionRefinementError.staleBaseline
                    }

                    for (tid, normalizedQ) in refined.normalizedThreadQuestions {
                        if let tIdx = state.cognition.threads.firstIndex(where: { $0.id == tid }) {
                            state.cognition.threads[tIdx].question = normalizedQ
                        }
                    }
                    for (sid, hasAlt) in refined.decisionAlternatives {
                        if let sIdx = state.cognition.stances.firstIndex(where: { $0.id == sid }) {
                            state.cognition.stances[sIdx].hasAlternatives = hasAlt
                            state.cognition.stances[sIdx].alternativesVerifiedByModel = hasAlt
                        }
                    }
                    for (threadID, stanceID) in refined.answeredThreadPairs {
                        guard let tIdx = state.cognition.threads.firstIndex(where: { $0.id == threadID }),
                              state.cognition.threads[tIdx].isActiveOpen(at: now),
                              let stance = state.cognition.stances.first(where: { $0.id == stanceID }) else { continue }
                        let lastThreadDaySort = state.cognition.threads[tIdx].mentionDays.map(\.sortKey).max() ?? 0
                        guard stance.day.sortKey >= lastThreadDaySort else { continue }
                        let resText = refined.threadResolutionQuotes[threadID] ?? stance.statement
                        state.cognition.threads[tIdx].state = .answered
                        state.cognition.threads[tIdx].resolution = String(resText.prefix(180))
                        state.cognition.threads[tIdx].resolutionSourceID = stance.evidence.first?.captureID
                        state.cognition.threads[tIdx].updatedAt = now
                    }
                    verifiedRelations = refined.stanceRelations
                    verifiedDecisionAlts = refined.decisionAlternatives
                    // 持久化模型核验的观点关系（上限保留最近 300 对），避免本周配额满时丢失核验结论
                    for rel in refined.stanceRelations {
                        state.cognition.verifiedStanceRelations.removeAll {
                            $0.oldStanceID == rel.oldStanceID && $0.newStanceID == rel.newStanceID
                        }
                        state.cognition.verifiedStanceRelations.append(rel)
                    }
                    if state.cognition.verifiedStanceRelations.count > 300 {
                        state.cognition.verifiedStanceRelations.removeFirst(state.cognition.verifiedStanceRelations.count - 300)
                    }

                    let existingHashes = Set(state.cognition.refinedCandidateHashes)
                    for h in refined.processedCandidateHashes where !existingHashes.contains(h) {
                        state.cognition.refinedCandidateHashes.append(h)
                    }
                    if state.cognition.refinedCandidateHashes.count > 1_200 {
                        state.cognition.refinedCandidateHashes.removeFirst(state.cognition.refinedCandidateHashes.count - 1_200)
                    }

                    let existingPairHashes = Set(state.cognition.refinedPairHashes)
                    for h in refined.processedPairHashes where !existingPairHashes.contains(h) {
                        state.cognition.refinedPairHashes.append(h)
                    }
                    if state.cognition.refinedPairHashes.count > 1_200 {
                        state.cognition.refinedPairHashes.removeFirst(state.cognition.refinedPairHashes.count - 1_200)
                    }
                    for idx in state.cognition.jobs.indices where state.cognition.jobs[idx].status == .running {
                        state.cognition.jobs[idx].status = .completed
                        state.cognition.jobs[idx].failure = nil
                        state.cognition.jobs[idx].retryAt = nil
                        state.cognition.jobs[idx].updatedAt = now
                    }
                    modelUsed = true
                } catch {
                    if ModelCallCancellation.isCancellation(error) || (error as? CognitionRefinementError) == .staleBaseline {
                        for idx in state.cognition.jobs.indices where state.cognition.jobs[idx].status == .running {
                            state.cognition.jobs[idx].status = .queued
                            state.cognition.jobs[idx].updatedAt = now
                        }
                        try persist()
                        if ModelCallCancellation.isCancellation(error) {
                            throw CancellationError()
                        }
                        return CognitionRunOutcome(extractedCount: totalExtracted)
                    }
                    // 模型失败回退：记录重试状态，但继续保留并使用纯本地抽取与检测结果
                    modelFallbackUsed = true
                    for idx in state.cognition.jobs.indices where state.cognition.jobs[idx].status == .running {
                        state.cognition.jobs[idx].status = .failed
                        state.cognition.jobs[idx].attempts += 1
                        state.cognition.jobs[idx].failure = error is CognitionRefinementError ? "format" : "service"
                        let delay: TimeInterval = state.cognition.jobs[idx].attempts == 1 ? 30 : 120
                        state.cognition.jobs[idx].retryAt = now.addingTimeInterval(delay)
                        state.cognition.jobs[idx].updatedAt = now
                    }
                }
            } else {
                for idx in eligibleJobIndices {
                    state.cognition.jobs[idx].status = .completed
                    state.cognition.jobs[idx].updatedAt = now
                }
            }
        }

        // 3. 检测器（新账本入库、主题合并刷新、快照版本升级、强制触发、或本地日期变化时运行）
        let needsRollingSnapshotUpgrade = !state.dailySummaries.isEmpty
            && !state.cognition.snapshots.contains(where: { $0.monthKey == CognitiveSnapshot.rollingCurrentKey })
        let shouldRunDetectors: Bool = {
            if state.cognition.analysis.lastRun == nil || forceDiscovery || forceDetectors || didExtractAny || !verifiedRelations.isEmpty || state.cognition.needsStanceShiftRefresh || needsRollingSnapshotUpgrade { return true }
            guard let lastRun = state.cognition.lastDetectorRunAt else { return true }
            return !calendar.isDate(lastRun, inSameDayAs: now)
        }()

        var generated: [CognitiveSignal] = []
        var noticeToDeliver: AttentionNotice?
        if shouldRunDetectors {
            let vectors = intelligenceIndex?.loadConceptVectors() ?? [:]
            let detectorBaselineRevision = state.cognition.revision
            let detectorBaselineSources = currentSourceVersionSnapshot()
            var workingState = state
            let discoveries = try await ThinkingDiscovery.run(in: &workingState, responder: responder,
                                                               force: forceDiscovery, now: now, calendar: calendar)
            try Task.checkCancellation()
            guard state.cognition.settings == workingState.cognition.settings,
                  state.cognition.revision == detectorBaselineRevision,
                  currentSourceVersionSnapshot() == detectorBaselineSources,
                  CognitionRefiner.canUseModel(in: state) == CognitionRefiner.canUseModel(in: workingState) else {
                return CognitionRunOutcome()
            }
            let candidateGenerated = await CognitionDetectors.run(
                in: &workingState,
                vectors: vectors,
                discoveries: discoveries,
                verifiedRelations: verifiedRelations,
                verifiedDecisionAlternatives: verifiedDecisionAlts,
                responder: ((!modelFallbackUsed || !discoveries.isEmpty) && CognitionRefiner.canUseModel(in: workingState)) ? responder : nil,
                now: now,
                calendar: calendar
            )
            try Task.checkCancellation()
            workingState.cognition.needsStanceShiftRefresh = false
            if state.cognition.settings.isRunningAllowed, state.cognition.settings == workingState.cognition.settings,
               CognitionRefiner.canUseModel(in: state) == CognitionRefiner.canUseModel(in: workingState),
               state.cognition.revision == detectorBaselineRevision,
               currentSourceVersionSnapshot() == detectorBaselineSources {
                workingState.cognition.analysis.events = state.cognition.analysis.events
                state.cognition = workingState.cognition
                if state.cognition.analysis.lastRun == now {
                    modelUsed = modelUsed || state.cognition.analysis.status == .analyzed
                    modelFallbackUsed = modelFallbackUsed || state.cognition.analysis.status == .failed
                }
                ThinkingEvidence.cleanNotices(&state)
                modelUsed = modelUsed || candidateGenerated.contains { $0.insight != nil }
                generated = candidateGenerated
                noticeToDeliver = admitProactiveCognitionNoticeIfDue(from: generated, now: now, calendar: calendar)
                try persistReviewState(indexChanged: didExtractAny, invalidateAnalysis: false)
            }
        } else if modelUsed || modelFallbackUsed {
            try persistReviewState(invalidateAnalysis: false)
        }

        return CognitionRunOutcome(
            extractedCount: totalExtracted,
            generatedSignals: generated,
            proactiveNoticeToDeliver: noticeToDeliver,
            modelUsed: modelUsed,
            modelFallbackUsed: modelFallbackUsed
        )
    }

    // MARK: - Settings, Rebuild & Clear

    public func updateCognitionSettings(
        _ newSettings: CognitionSettings,
        clearDataWhenDisabled: Bool = false,
        now: Date = .now
    ) throws {
        let before = state
        let wasEnabled = state.cognition.settings.enabled
        if newSettings.activeDiscovery != state.cognition.settings.activeDiscovery || newSettings.modelRefinement != state.cognition.settings.modelRefinement {
            state.cognition.analysis.fingerprint = nil
            state.cognition.lastDetectorRunAt = nil
        }
        if newSettings.modelRefinement && !state.cognition.settings.modelRefinement {
            // Let pending local cards pass through the newly enabled semantic check once.
            state.cognition.signals.removeAll { $0.state == .new && $0.presentedAt == nil && $0.insight == nil && $0.kind != .principleCandidate }
            state.cognition.lastDetectorRunAt = nil
        }
        state.cognition.settings = newSettings
        if newSettings.enabled {
            state.cognition.settings.onboardingAcknowledged = true
        }
        if !newSettings.enabled {
            for i in state.cognition.jobs.indices where state.cognition.jobs[i].status == .running {
                state.cognition.jobs[i].status = .queued
            }
            if clearDataWhenDisabled {
                state.cognition.clearDerivedData(keepSuppressedKeys: false)
                state.attentionInbox.removeAll { $0.kind == .cognition }
                try? intelligenceIndex?.clearConceptVectors()
            }
        } else if newSettings.paused {
            for i in state.cognition.jobs.indices where state.cognition.jobs[i].status == .running {
                state.cognition.jobs[i].status = .queued
            }
        } else if !wasEnabled && newSettings.isRunningAllowed {
            for summary in state.dailySummaries {
                state.enqueueCognitionIfAllowed(for: summary, now: now)
            }
        }
        CognitionDetectors.pruneStaleSignals(in: &state, now: now)
        ThinkingEvidence.cleanNotices(&state)
        state.cognition.revision = UUID()
        do {
            try persistReviewState(indexChanged: !newSettings.enabled, invalidateAnalysis: false)
        } catch {
            state = before
            throw error
        }
    }

    public func clearCognitionData() throws {
        let before = state
        state.cognition.clearDerivedData(keepSuppressedKeys: false)
        state.attentionInbox.removeAll { $0.kind == .cognition }
        do {
            try? intelligenceIndex?.clearConceptVectors()
            try persistReviewState(indexChanged: true, invalidateAnalysis: false)
        } catch {
            state = before
            throw error
        }
    }

    @discardableResult
    public func rebuildCognition(
        responder: (any LLMResponding)? = nil,
        now: Date = .now,
        calendar: Calendar = .current
    ) async throws -> CognitionRunOutcome {
        let before = state
        guard state.cognition.settings.isRunningAllowed, !cognitionRefreshInFlight else { return CognitionRunOutcome() }
        state.cognition.clearDerivedData(keepSuppressedKeys: true)
        state.cognition.analysis.events = before.cognition.analysis.events
        // Preserve direct user notes, including their explicit decisions, during a rebuild.
        // Clearing cognitive data still uses clearDerivedData without this restoration.
        let live = Set(EvidenceAccess.records(before).map(\.id))
        state.cognition.stances = before.cognition.stances.filter {
            $0.originSummaryIDs.isEmpty && Set($0.sourceIDs).isSubset(of: live)
        }
        state.cognition.threads = before.cognition.threads.filter {
            $0.origin == .userAdded && $0.originSummaryIDs.isEmpty && Set($0.sourceIDs).isSubset(of: live)
        }
        for summary in state.dailySummaries {
            state.enqueueCognitionIfAllowed(for: summary, now: now)
        }
        do {
            try? intelligenceIndex?.clearConceptVectors()
            try persistReviewState(indexChanged: true, invalidateAnalysis: false)
        } catch {
            state = before
            throw error
        }
        return try await refreshCognition(responder: responder, forceDetectors: true, now: now, calendar: calendar,
                                          previousReviews: before.cognition.stances.filter { $0.reviewSourceID != nil })
    }

    // MARK: - Feedback & Thread Lifecycle

    public func recordThinkingAction(_ action: ThinkingAnalysis.Action, id: UUID? = nil, now: Date = .now) throws {
        guard state.cognition.settings.isRunningAllowed else { return }
        let prior = state.cognition.analysis.events
        state.cognition.analysis.track(action, id: id, now: now)
        guard prior.count != state.cognition.analysis.events.count || prior.last?.date != state.cognition.analysis.events.last?.date else { return }
        do { try persistReviewState(invalidateAnalysis: false) }
        catch { state.cognition.analysis.events = prior; throw error }
    }

    public func rejectThinkingAttribution(_ evidence: MemoryEvidence) throws {
        guard state.cognition.settings.enabled, evidence.speaker == "user" else { return }
        let before = state
        state.cognition.analysis.track(.corrected, id: evidence.captureID, now: .now)
        let key = ThinkingEvidence.key(evidence)
        state.cognition.suppress(subjectKey: key)
        let redactedSnippet = PrivacyEngine().redact(ThinkingEvidence.display(evidence.quote))
        if !redactedSnippet.isEmpty,
           !state.cognition.excludedQuotes.contains(where: { $0.key == key }) {
            state.cognition.excludedQuotes.append(ExcludedThinkingQuote(
                key: key,
                captureID: evidence.captureID,
                snippet: redactedSnippet,
                excludedAt: .now
            ))
            if state.cognition.excludedQuotes.count > 50 {
                state.cognition.excludedQuotes = Array(state.cognition.excludedQuotes.suffix(50))
            }
        }
        state.cognition.signals.removeAll {
            ($0.evidence + $0.counterEvidence).contains { ThinkingEvidence.key($0) == key }
        }
        _ = ThinkingEvidence.audit(&state)
        ThinkingEvidence.cleanNotices(&state)
        state.cognition.revision = UUID()
        state.cognition.lastDetectorRunAt = nil
        do { try persistReviewState(indexChanged: true, invalidateAnalysis: false) }
        catch { state = before; throw error }
    }

    public func restoreThinkingAttribution(key: String, now: Date = .now, calendar: Calendar = .current) throws {
        guard state.cognition.settings.enabled else { return }
        let existing = state.cognition.excludedQuotes.first { $0.key == key }
        guard existing != nil || state.cognition.isSuppressed(subjectKey: key) else { return }
        let before = state
        state.cognition.unsuppress(subjectKey: key)
        state.cognition.excludedQuotes.removeAll { $0.key == key }
        if let captureID = existing?.captureID {
            for summary in state.dailySummaries where summary.sourceCaptureIDs.contains(captureID)
                || summary.ledger.contains(where: { $0.evidenceIDs.contains(captureID) }) {
                state.cognition.processedLedgerVersions.removeValue(forKey: summary.id.uuidString)
                _ = CognitionExtractor.extract(summary: summary, into: &state, calendar: calendar)
            }
            CognitionExtractor.extractDirectUserThoughts(in: &state, calendar: calendar)
        }
        _ = ThinkingEvidence.audit(&state)
        state.cognition.revision = UUID()
        state.cognition.lastDetectorRunAt = nil
        do { try persistReviewState(indexChanged: true, invalidateAnalysis: false) }
        catch { state = before; throw error }
    }

    public func recordSignalFeedback(
        signalID: UUID,
        choice: SignalFeedbackChoice,
        now: Date = .now
    ) throws {
        guard let idx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) else { return }
        let before = state
        let signal = state.cognition.signals[idx]
        var stats = state.cognition.feedbackStats[signal.kind.rawValue] ?? SignalFeedbackStats()
        let subjectHash = CognitionHash.sha256(signal.subjectKey)

        switch choice {
        case .helpful:
            state.cognition.signals[idx].state = .helpful
            state.cognition.analysis.track(.helpful, id: signalID, now: now)
            stats.helpfulCount += 1
            stats.reducedFrequency = false
            stats.consecutiveInaccurateBySubjectHash[subjectHash] = 0
            appendActionEvent(.helpful, kind: signal.kind, now: now)
        case .known:
            state.cognition.signals[idx].state = .known
            stats.knownCount += 1
            state.cognition.suppress(subjectKey: signal.analysisKey)
            stats.consecutiveInaccurateBySubjectHash[subjectHash] = 0
        case .inaccurate:
            state.cognition.signals[idx].state = .inaccurate
            stats.inaccurateCount += 1
            let nextConsecutive = (stats.consecutiveInaccurateBySubjectHash[subjectHash] ?? 0) + 1
            stats.consecutiveInaccurateBySubjectHash[subjectHash] = nextConsecutive
            if nextConsecutive >= 2 {
                state.cognition.suppress(subjectKey: signal.subjectKey)
                state.cognition.signals.removeAll { $0.subjectKey == signal.subjectKey && $0.id != signalID }
            }
        case .unrelated:
            state.cognition.signals[idx].state = .inaccurate
            state.cognition.suppress(subjectKey: signal.connectionKey)
            stats.inaccurateCount += 1
        case .lessOften:
            state.cognition.signals[idx].state = .dismissed
            stats.reducedFrequency = true
            stats.dismissedCount += 1
        case .disableKind:
            state.cognition.signals[idx].state = .dismissed
            stats.dismissedCount += 1
            if !state.cognition.settings.disabledKinds.contains(signal.kind) {
                state.cognition.settings.disabledKinds.append(signal.kind)
            }
            state.cognition.signals.removeAll { $0.kind == signal.kind && $0.isVisible(at: now) }
        case .dismiss:
            state.cognition.signals[idx].state = .dismissed
            stats.dismissedCount += 1
        }

        state.cognition.feedbackStats[signal.kind.rawValue] = stats
        state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == signalID }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func markSignalSeen(signalID: UUID, now: Date = .now) throws {
        guard let idx = state.cognition.signals.firstIndex(where: { $0.id == signalID }),
              state.cognition.signals[idx].isVisible(at: now) else { return }
        let signal = state.cognition.signals[idx]
        guard signal.presentedAt == nil || signal.deferredUntil != nil else { return }
        let before = state
        if signal.kind != .principleCandidate {
            let dates = state.cognition.presentationDates.filter { Calendar.current.isDate($0, inSameDayAs: now) }
            guard dates.count < ThinkingDigest.dailyLimit else { return }
            state.cognition.analysis.track(.shown, id: signalID, now: now)
            for ev in signal.evidence where ev.speaker == "user" {
                state.cognition.analysis.track(.viewShown, id: ev.captureID, now: now)
            }
            state.cognition.presentationDates = dates + [now]
        }
        if signal.state == .new { state.cognition.signals[idx].state = .seen }
        state.cognition.signals[idx].presentedAt = now
        state.cognition.signals[idx].deferredUntil = nil
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func keepGoalImportant(_ id: UUID, now: Date = .now, calendar: Calendar = .current) throws {
        guard let until = calendar.date(byAdding: .day, value: 30, to: now),
              state.memoryKnowledge.claims.contains(where: { $0.id == id && $0.kind == .goal && $0.usable(at: now) }) else { return }
        let before = state
        state.cognition.goalReviewAfter = state.cognition.goalReviewAfter.filter { $0.value > now }
        state.cognition.goalReviewAfter[id] = until
        let ids = Set(state.cognition.signals.filter { $0.targetGoalClaimID == id }.map(\.id))
        state.attentionInbox.removeAll { item in item.kind == .cognition && ids.contains(where: { item.signalID == $0 }) }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func deferThinkingSignal(_ id: UUID, now: Date = .now) throws {
        guard let i = state.cognition.signals.firstIndex(where: { $0.id == id && $0.isVisible(at: now) }) else { return }
        let before = state
        state.cognition.signals[i].presentedAt = now
        state.cognition.signals[i].deferredUntil = now.addingTimeInterval(3 * 86_400)
        state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == id }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func deferJudgment(_ id: UUID, days: Int? = 3, now: Date = .now) throws {
        guard let idx = state.cognition.stances.firstIndex(where: { $0.id == id }) else { return }
        let before = state
        state.cognition.stances[idx].deferredUntil = days == 0 ? nil : (days.map { now.addingTimeInterval(Double(max(1, $0)) * 86_400) } ?? Date.distantFuture)
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func parkThread(id: UUID, days: Int? = 30, now: Date = .now) throws {
        guard let idx = state.cognition.threads.firstIndex(where: { $0.id == id }) else { return }
        let before = state
        let until = days.map { now.addingTimeInterval(Double(max(1, $0)) * 86_400) } ?? Date.distantFuture
        state.cognition.threads[idx].state = .parked
        state.cognition.threads[idx].parkedUntil = until
        state.cognition.threads[idx].updatedAt = now
        let linked = Set(state.cognition.signals.filter { $0.threadIDs.contains(id) }.map(\.id))
        state.cognition.signals.removeAll { linked.contains($0.id) }
        state.attentionInbox.removeAll { item in item.kind == .cognition && linked.contains(where: { item.signalID == $0 }) }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func resolveThinkingThread(id: UUID, now: Date = .now) throws {
        guard let idx = state.cognition.threads.firstIndex(where: { $0.id == id }),
              state.cognition.threads[idx].isActiveOpen(at: now) else { return }
        let before = state
        state.cognition.threads[idx].state = .answered
        state.cognition.threads[idx].parkedUntil = nil
        state.cognition.threads[idx].updatedAt = now
        let linked = Set(state.cognition.signals.filter { $0.threadIDs.contains(id) }.map(\.id))
        state.cognition.signals.removeAll { linked.contains($0.id) }
        state.attentionInbox.removeAll { item in item.kind == .cognition && linked.contains(where: { item.signalID == $0 }) }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func dismissThread(id: UUID) throws {
        guard let idx = state.cognition.threads.firstIndex(where: { $0.id == id }) else { return }
        let before = state
        let subjectKey = "thread:\(DailyKnowledgeEngine.topicKey(state.cognition.threads[idx].question))"
        state.cognition.threads[idx].state = .dismissed
        state.cognition.suppress(subjectKey: subjectKey)
        state.cognition.signals.removeAll { $0.threadIDs.contains(id) }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    public func reopenThread(id: UUID, now: Date = .now) throws {
        guard let idx = state.cognition.threads.firstIndex(where: { $0.id == id }) else { return }
        let before = state
        state.cognition.threads[idx].state = .open
        state.cognition.threads[idx].parkedUntil = nil
        state.cognition.threads[idx].resolution = nil
        state.cognition.threads[idx].resolutionSourceID = nil
        state.cognition.threads[idx].updatedAt = now
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    // MARK: - Answer Flywheel & Explicit Thought Recording

    @discardableResult
    public func submitCognitionThought(_ input: CognitionThoughtInput, now: Date = .now, calendar: Calendar = .current, occurredAt: Date? = nil) throws -> CaptureRecord {
        let eventTime = occurredAt ?? now
        let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...2_000).contains(trimmed.count),
              trimmed.filter({ $0.isLetter || $0.isNumber }).count >= 2 else {
            throw LLMError.serviceError(RecallLocalization.both("请输入 2–2000 字的具体想法或回答。", "Please enter 2–2000 characters."))
        }

        let before = state
        if input.mode == .decisionReview {
            guard state.cognition.settings.enabled, let id = input.oldStanceID,
                  let stance = state.cognition.stances.first(where: { $0.id == id }),
                  stance.reviewSourceID == nil, stance.kind != .principle,
                  ThinkingHistory.permits(stance, in: state) else {
                throw LLMError.serviceError(RecallLocalization.both("原判断已变化，请重新打开复盘。", "This judgment changed. Reopen the review."))
            }
        }
        let resolvedTopic: Topic? = {
            if let tid = input.topicID, let found = state.topicRegistry.topic(id: tid) { return found }
            if let title = input.topicTitle, !title.isEmpty, let found = state.topicRegistry.topic(forName: title) { return found }
            if let sid = input.signalID,
               let sig = state.cognition.signals.first(where: { $0.id == sid }),
               let firstTID = sig.topicIDs.first,
               let found = state.topicRegistry.topic(id: firstTID) { return found }
            if let thID = input.threadID,
               let th = state.cognition.threads.first(where: { $0.id == thID }),
               let firstTID = th.topicIDs.first,
               let found = state.topicRegistry.topic(id: firstTID) { return found }
            return nil
        }()

        let noteTitle: String = {
            if let title = input.topicTitle, title.count >= 3 { return String(title.prefix(60)) }
            if let topic = resolvedTopic, topic.title.count >= 3 { return String(topic.title.prefix(60)) }
            switch input.mode {
            case .openQuestion: return RecallLocalization.both("思考问题记录", "Recorded Question")
            case .thoughtOrStance: return RecallLocalization.both("个人判断与想法", "Personal Thought")
            case .signalAnswer: return RecallLocalization.both("思考问题回答", "Signal Reflection")
            case .decisionReview: return RecallLocalization.both("判断复盘", "Decision review")
            case .stanceChangeConfirmation: return RecallLocalization.both("观念变化原因", "Decision Log Note")
            }
        }()

        let status: WorkEpisodeStatus = (input.mode == .signalAnswer) ? .progressed : .explored
        let manualNote = ManualMatterNote(
            title: noteTitle,
            detail: trimmed,
            status: status,
            eventAt: eventTime
        )
        var record = try manualNote.capture(recordedAt: now)
        record.sourceAppName = RecallLocalization.both("思考记录", "Thinking Note")
        record.tags = ["cognition", input.mode.rawValue]

        state.captures.insert(record, at: 0)
        let day = LocalDay(eventTime, timeZone: calendar.timeZone)
        let evidence = MemoryEvidence(
            captureID: record.id,
            fragment: 0,
            quote: PrivacyEngine().redact(String(trimmed.prefix(220))),
            speaker: "user",
            sourceVersion: CaptureUnderstandingEngine.sourceVersion(record, in: state),
            recordedAt: now,
            eventAt: eventTime,
            sourceApp: record.sourceAppName,
            sourceBundle: record.sourceBundleIdentifier
        )

        if state.cognition.settings.enabled {
            switch input.mode {
            case .openQuestion:
                let formattedQ = CognitionExtractor.extractQuestion(from: trimmed, topicTitle: resolvedTopic?.title)
                    ?? String((trimmed.hasSuffix("？") || trimmed.hasSuffix("?") ? trimmed : trimmed + "？").prefix(60))
                CognitionExtractor.mergeThread(
                    question: formattedQ,
                    origin: .userAdded,
                    blockerCategory: nil,
                    topicUUID: resolvedTopic?.id,
                    day: day,
                    evidence: evidence,
                    now: now,
                    into: &state.cognition
                )

            case .thoughtOrStance:
                let subjectKey = resolvedTopic.map { "topic:\($0.id.uuidString)" }
                    ?? "concept:\(DailyKnowledgeEngine.topicKey(noteTitle))"
                let stance = StanceSnapshot(
                    subjectKey: subjectKey,
                    subjectLabel: resolvedTopic?.title ?? noteTitle,
                    topicID: resolvedTopic?.id,
                    statement: String(trimmed.prefix(220)),
                    kind: .judgment,
                    day: day,
                    evidence: [evidence],
                    createdAt: now
                )
                CognitionExtractor.mergeStance(stance, into: &state.cognition)
                if let id = input.threadID, let index = state.cognition.threads.firstIndex(where: { $0.id == id }) {
                    state.cognition.threads[index].evidence.append(evidence)
                    if !state.cognition.threads[index].mentionDays.contains(day) {
                        state.cognition.threads[index].mentionDays.append(day)
                    }
                    state.cognition.threads[index].updatedAt = now
                }

            case .decisionReview:
                if let id = input.oldStanceID, let index = state.cognition.stances.firstIndex(where: { $0.id == id }) {
                    state.cognition.analysis.track(.reviewed, id: record.id, now: now)
                    state.cognition.stances[index].reviewSourceID = record.id
                    state.cognition.stances[index].deferredUntil = nil
                    for i in state.cognition.signals.indices where state.cognition.signals[i].kind == .untestedAssumption
                        && state.cognition.signals[i].stanceIDs.contains(id) {
                        let signalID = state.cognition.signals[i].id
                        state.cognition.signals[i].state = .answered
                        state.cognition.signals[i].answeredCaptureID = record.id
                        state.attentionInbox.removeAll { $0.signalID == signalID && $0.kind == .cognition }
                    }
                }

            case .signalAnswer:
                var targetThreadIDs = Set<UUID>()
                if let tid = input.threadID { targetThreadIDs.insert(tid) }
                if let sid = input.signalID, let sIdx = state.cognition.signals.firstIndex(where: { $0.id == sid }) {
                    let sig = state.cognition.signals[sIdx]
                    targetThreadIDs.formUnion(sig.threadIDs)
                    state.cognition.signals[sIdx].state = .answered
                    state.cognition.signals[sIdx].answeredCaptureID = record.id
                    var stats = state.cognition.feedbackStats[sig.kind.rawValue] ?? SignalFeedbackStats()
                    stats.answeredCount += 1
                    state.cognition.feedbackStats[sig.kind.rawValue] = stats
                    appendActionEvent(.answered, kind: sig.kind, now: now)
                    state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == sid }

                    // 如果是未验证假设的回答，同步标记假设已核对
                    if sig.kind == .untestedAssumption {
                        for stanceID in sig.stanceIDs {
                            if let stIdx = state.cognition.stances.firstIndex(where: { $0.id == stanceID }) {
                                state.cognition.stances[stIdx].verifiedAt = now
                                state.cognition.stances[stIdx].reviewSourceID = record.id
                                state.cognition.stances[stIdx].verificationNote = String(trimmed.prefix(160))
                            }
                        }
                    }
                }
                for tid in targetThreadIDs {
                    if let tIdx = state.cognition.threads.firstIndex(where: { $0.id == tid }) {
                        state.cognition.threads[tIdx].state = .answered
                        state.cognition.threads[tIdx].parkedUntil = nil
                        state.cognition.threads[tIdx].resolution = String(trimmed.prefix(180))
                        state.cognition.threads[tIdx].resolutionSourceID = record.id
                        state.cognition.threads[tIdx].evidence.append(evidence)
                        state.cognition.threads[tIdx].updatedAt = now
                    }
                }
                for index in state.cognition.signals.indices where state.cognition.signals[index].kind == .openLoop
                    && !targetThreadIDs.isDisjoint(with: state.cognition.signals[index].threadIDs) {
                    let signalID = state.cognition.signals[index].id
                    state.cognition.signals[index].state = .answered
                    state.cognition.signals[index].answeredCaptureID = record.id
                    state.attentionInbox.removeAll { $0.signalID == signalID && $0.kind == .cognition }
                }
                // 同时将回答中的新判断沉淀为观点快照
                if let topic = resolvedTopic {
                    let stance = StanceSnapshot(
                        subjectKey: "topic:\(topic.id.uuidString)",
                        subjectLabel: topic.title,
                        topicID: topic.id,
                        statement: String(trimmed.prefix(220)),
                        kind: .decision,
                        day: day,
                        evidence: [evidence],
                        createdAt: now
                    )
                    CognitionExtractor.mergeStance(stance, into: &state.cognition)
                }

            case .stanceChangeConfirmation:
                let resolvedOldID: UUID? = input.oldStanceID ?? input.signalID.flatMap { sid in
                    state.cognition.signals.first(where: { $0.id == sid })?.stanceIDs.first
                }
                let resolvedNewID: UUID? = input.newStanceID ?? input.signalID.flatMap { sid in
                    let ids = state.cognition.signals.first(where: { $0.id == sid })?.stanceIDs ?? []
                    return ids.count >= 2 ? ids.last : nil
                }
                if let oldID = resolvedOldID,
                   let oldIdx = state.cognition.stances.firstIndex(where: { $0.id == oldID }) {
                    state.cognition.analysis.track(.revised, id: oldID, now: now)
                    state.cognition.stances[oldIdx].supersededBy = resolvedNewID ?? UUID()
                    state.cognition.stances[oldIdx].changeReason = String(trimmed.prefix(200))
                    state.cognition.stances[oldIdx].changeReasonSourceID = record.id
                }
                if let sid = input.signalID,
                   let sIdx = state.cognition.signals.firstIndex(where: { $0.id == sid }) {
                    let kind = state.cognition.signals[sIdx].kind
                    state.cognition.signals[sIdx].state = .answered
                    state.cognition.signals[sIdx].answeredCaptureID = record.id
                    var stats = state.cognition.feedbackStats[kind.rawValue] ?? SignalFeedbackStats()
                    stats.answeredCount += 1
                    state.cognition.feedbackStats[kind.rawValue] = stats
                    appendActionEvent(.confirmedStanceShift, kind: kind, now: now)
                    state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == sid }
                }
            }
            state.cognition.revision = UUID()
        }

        do {
            try persistReviewState(indexChanged: true)
            return record
        } catch {
            state = before
            throw error
        }
    }

    @discardableResult
    public func updateGoalFromAttentionDrift(
        signalID: UUID,
        newGoalStatement: String,
        now: Date = .now
    ) throws -> CaptureRecord {
        let cleaned = AboutMeStatementNormalizer.cleanUserStatement(newGoalStatement)
        guard (3...400).contains(cleaned.count) else {
            throw LLMError.serviceError(RecallLocalization.both("请输入明确的新目标描述。", "Please enter a clear goal statement."))
        }
        let signal = state.cognition.signals.first(where: { $0.id == signalID })
        let targetClaim = signal?.targetGoalClaimID.flatMap { id in
            state.memoryKnowledge.claims.first(where: { $0.id == id })
        }
        let oldRecord = targetClaim.flatMap { claim in
            state.captures.filter { claim.sourceIDs.contains($0.id) && $0.memoryDirective != nil }.max(by: { $0.createdAt < $1.createdAt })
        }
        let resolvedKey = oldRecord?.memoryDirective?.key ?? targetClaim?.key ?? ("goal:" + MemoryDirective.normalized(cleaned))
        let effectiveNow = oldRecord.map { max(now, $0.createdAt.addingTimeInterval(0.001)) } ?? now
        var directive = MemoryDirective(
            content: cleaned,
            key: resolvedKey,
            kind: .goal,
            scope: targetClaim?.scope ?? .global,
            scopeID: targetClaim?.scopeID,
            replacesPrevious: true
        )
        directive.scopeExplicitlySet = true
        let savedRecord = try remember(directive, now: effectiveNow)

        if let sIdx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) {
            let before = state
            let kind = state.cognition.signals[sIdx].kind
            state.cognition.signals[sIdx].state = .answered
            state.cognition.signals[sIdx].answeredCaptureID = savedRecord.id
            var stats = state.cognition.feedbackStats[kind.rawValue] ?? SignalFeedbackStats()
            stats.answeredCount += 1
            state.cognition.feedbackStats[kind.rawValue] = stats
            appendActionEvent(.updatedGoal, kind: kind, now: now)
            state.cognition.revision = UUID()
            do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
        }
        return savedRecord
    }

    /// 将「可沉淀的原则与经验」信号一键收入「关于我」（写入 `MemoryKnowledge` 长期记忆，供问答、回顾与只读 MCP 复用）。
    @discardableResult
    public func promotePrincipleFromSignal(
        signalID: UUID,
        statement: String? = nil,
        kind: MemoryClaimKind? = nil,
        scope: MemoryScope = .global,
        now: Date = .now
    ) throws -> CaptureRecord {
        let signal = state.cognition.signals.first(where: { $0.id == signalID })
        guard let candidate = signal, candidate.isVisible(at: now),
              ThinkingDigest.selection(in: state, principles: true, now: now).contains(where: { $0.id == signalID }) else {
            throw LLMError.serviceError(RecallLocalization.both("建议的来源已变化，请重新核对。", "The sources changed. Review the suggestion again."))
        }
        let rawText = (statement ?? signal?.suggestedPrinciple ?? signal?.evidence.first?.quote ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = AboutMeStatementNormalizer.cleanUserStatement(rawText)
        guard (4...400).contains(cleaned.count) else {
            throw LLMError.serviceError(RecallLocalization.both("请输入明确的原则或经验表述（至少 4 字）。", "Please enter a clear principle or lesson (at least 4 characters)."))
        }
        let resolvedKind = kind ?? signal?.suggestedPrincipleKind ?? .workflow
        var directive = MemoryDirective(
            content: cleaned,
            key: "principle:" + MemoryDirective.normalized(cleaned),
            kind: resolvedKind,
            scope: scope,
            scopeID: nil,
            replacesPrevious: true
        )
        directive.scopeExplicitlySet = true
        let savedRecord = try remember(directive, now: now)

        if let sIdx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) {
            let before = state
            let sig = state.cognition.signals[sIdx]
            state.cognition.signals[sIdx].state = .answered
            state.cognition.signals[sIdx].answeredCaptureID = savedRecord.id
            for sid in sig.stanceIDs {
                if let stIdx = state.cognition.stances.firstIndex(where: { $0.id == sid }) {
                    state.cognition.stances[stIdx].verifiedAt = now
                    state.cognition.stances[stIdx].verificationNote = String(cleaned.prefix(160))
                }
            }
            var stats = state.cognition.feedbackStats[sig.kind.rawValue] ?? SignalFeedbackStats()
            stats.answeredCount += 1
            state.cognition.feedbackStats[sig.kind.rawValue] = stats
            appendActionEvent(.promotedPrinciple, kind: sig.kind, now: now)
            state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == signalID }
            state.cognition.revision = UUID()
            do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
        }
        return savedRecord
    }

    /// 一键标记该信号对应事项「已翻篇 / 已解决」，关闭关联问题线并抑制该主体避免重复打扰。
    public func markSignalMovedOn(signalID: UUID, now: Date = .now) throws {
        guard let sIdx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) else { return }
        let before = state
        let sig = state.cognition.signals[sIdx]
        state.cognition.signals[sIdx].state = .dismissed
        state.cognition.suppress(subjectKey: sig.subjectKey)
        for tid in sig.threadIDs {
            if let tIdx = state.cognition.threads.firstIndex(where: { $0.id == tid }),
               state.cognition.threads[tIdx].isActiveOpen(at: now) {
                state.cognition.threads[tIdx].state = .answered
                state.cognition.threads[tIdx].resolution = RecallLocalization.both("已标记翻篇", "Marked as resolved")
                state.cognition.threads[tIdx].updatedAt = now
            }
        }
        state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == signalID }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    /// 恢复此前在「关于我 → 待你确认」中忽略的长期做法提议。
    public func restoreDismissedPrincipleSignals() throws {
        let dismissedIndices = state.cognition.signals.indices.filter {
            state.cognition.signals[$0].kind == .principleCandidate
                && state.cognition.signals[$0].state == .dismissed
        }
        guard !dismissedIndices.isEmpty else { return }
        let before = state
        for idx in dismissedIndices {
            let key = state.cognition.signals[idx].subjectKey
            state.cognition.signals[idx].state = .new
            state.cognition.unsuppress(subjectKey: key)
        }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }

    /// 构造内存中的「认知信号转提醒」草稿，不提前写入磁盘；仅在用户确认提醒时间后由 `updateReminder` 落盘并计入行动指标。
    public static func makeReminderDraft(
        from signal: CognitiveSignal,
        existingReminders: [ReminderCandidate] = [],
        dueAt: Date? = nil,
        now: Date = .now
    ) -> ReminderCandidate {
        let semanticKey = "cognition-signal:" + signal.id.uuidString
        if let existing = existingReminders.first(where: { $0.semanticKey == semanticKey }) {
            return existing
        }
        return ReminderCandidate(
            title: signal.headline,
            detail: signal.question,
            dueAt: dueAt,
            sourceCaptureIDs: Array(Set(signal.evidence.map(\.captureID))),
            confidence: 0.9,
            status: .proposed,
            createdAt: now,
            updatedAt: now,
            origin: .discovered,
            recurrence: .none,
            semanticKey: semanticKey
        )
    }

    /// 供现有提醒保存链路调用：当内存构造的认知信号提醒首次落盘时，记录一次 `.convertedToReminder` 北极星行动事件。
    func recordCognitionReminderConversionIfNeeded(
        for reminder: ReminderCandidate,
        wasExisting: Bool,
        now: Date = .now
    ) {
        guard !wasExisting,
              reminder.semanticKey.hasPrefix("cognition-signal:") else { return }
        let rawID = String(reminder.semanticKey.dropFirst("cognition-signal:".count))
        let signalKind = UUID(uuidString: rawID).flatMap { sid in
            state.cognition.signals.first(where: { $0.id == sid })?.kind
        } ?? .openLoop
        appendActionEvent(.convertedToReminder, kind: signalKind, now: now)
        state.cognition.revision = UUID()
    }

    /// 将认知信号转为「待确认提醒候选」，严格走现有提醒确认与通知授权闭环，绝不直接发送未确认系统通知。
    @discardableResult
    public func proposeReminderFromSignal(
        signalID: UUID,
        dueAt: Date? = nil,
        now: Date = .now
    ) throws -> ReminderCandidate {
        guard let sIdx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) else {
            throw LLMError.serviceError(RecallLocalization.both("该思考信号已失效。", "This signal is no longer available."))
        }
        let before = state
        let signal = state.cognition.signals[sIdx]
        let semanticKey = "cognition-signal:" + signal.id.uuidString
        if let existing = state.reminders.first(where: { $0.semanticKey == semanticKey }) {
            return existing
        }
        let candidate = Self.makeReminderDraft(from: signal, existingReminders: state.reminders, dueAt: dueAt, now: now)
        state.reminders.insert(candidate, at: 0)
        appendActionEvent(.convertedToReminder, kind: signal.kind, now: now)
        state.cognition.revision = UUID()
        do {
            try persistReviewState(invalidateAnalysis: false)
            return candidate
        } catch {
            state = before
            throw error
        }
    }

    /// 一键处理即时认知回响：将关联未决问题标记为已有结论，或将历史假设/判断标记为已验证/已更新。
    public func resolveCognitionEcho(_ echo: CognitionEcho, now: Date = .now) throws {
        let before = state
        let triggerText = state.captures.first(where: { $0.id == echo.triggerRecordID })
            .map { ($0.manualMatter?.detail ?? $0.ocrText).trimmingCharacters(in: .whitespacesAndNewlines) }

        switch echo.kind {
        case .relatedOpenQuestion(let thread):
            guard let idx = state.cognition.threads.firstIndex(where: { $0.id == thread.id }) else { return }
            let note = triggerText.flatMap { $0.isEmpty ? nil : $0 }
                ?? RecallLocalization.both("已在新记录中形成结论", "Answered in a new note")
            state.cognition.threads[idx].state = .answered
            state.cognition.threads[idx].resolution = String(note.prefix(180))
            state.cognition.threads[idx].resolutionSourceID = echo.triggerRecordID
            state.cognition.threads[idx].updatedAt = now
            state.cognition.signals.removeAll { $0.threadIDs.contains(thread.id) && $0.isVisible(at: now) }
            appendActionEvent(.answered, kind: .openLoop, now: now)

        case .priorStanceContrast(let oldStance):
            guard let idx = state.cognition.stances.firstIndex(where: { $0.id == oldStance.id }) else { return }
            let note = triggerText.flatMap { $0.isEmpty ? nil : $0 }
                ?? RecallLocalization.both("已由新进展更新", "Updated by a new note")
            if state.cognition.stances[idx].kind == .assumption {
                state.cognition.stances[idx].verifiedAt = now
                state.cognition.stances[idx].verificationNote = String(note.prefix(160))
                state.cognition.signals.removeAll {
                    $0.kind == .untestedAssumption && $0.stanceIDs.contains(oldStance.id) && $0.isVisible(at: now)
                }
                appendActionEvent(.answered, kind: .untestedAssumption, now: now)
            } else {
                state.cognition.stances[idx].supersededBy = echo.triggerRecordID
                state.cognition.stances[idx].changeReason = String(note.prefix(200))
                state.cognition.stances[idx].changeReasonSourceID = echo.triggerRecordID
                state.cognition.signals.removeAll {
                    $0.kind == .stanceShift && $0.stanceIDs.contains(oldStance.id) && $0.isVisible(at: now)
                }
                appendActionEvent(.confirmedStanceShift, kind: .stanceShift, now: now)
            }
        }
        state.cognition.revision = UUID()
        do {
            try persistReviewState(invalidateAnalysis: false)
        } catch {
            state = before
            throw error
        }
    }

    /// 记录用户打开某主题；若该主题处于搁置或距离上次打开/记录已满 7 天，返回纯本地重新进入简报。
    public func recordTopicOpenedForReentry(
        topicID: String,
        now: Date = .now,
        calendar: Calendar = .current
    ) throws -> ReentryBrief? {
        guard state.cognition.settings.enabled, !state.cognition.settings.paused else { return nil }
        guard let topic = state.topicRegistry.resolvedTopic(id: topicID) else { return nil }
        let before = state
        let key = topic.id.uuidString
        let previous = state.cognition.topicLastOpenedAt[key]
        // The visit is used at day granularity. Avoid repeated archive writes on navigation.
        if let previous, calendar.isDate(previous, inSameDayAs: now) { return nil }
        let referenceDate = previous ?? topic.lastEventAt
        var brief: ReentryBrief?

        let idleDays: Int = {
            guard let ref = referenceDate else { return 0 }
            return max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: ref), to: calendar.startOfDay(for: now)).day ?? 0)
        }()
        if topic.manualLifecycle == .dormant || topic.lifecycle == .dormant || idleDays >= 3 {
            brief = CognitionDetectors.buildReentryBrief(
                for: topic.id,
                idleDays: idleDays,
                in: state,
                now: now
            )
        }
        brief?.previousVisit = previous
        state.cognition.topicLastOpenedAt[key] = now
        do {
            try persistReviewState(invalidateAnalysis: false)
            return brief
        } catch {
            state = before
            throw error
        }
    }

    // MARK: - Private Helpers

    private func currentSourceVersionSnapshot() -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map {
            ($0.id, CaptureUnderstandingEngine.sourceVersion($0, in: state))
        })
    }

    private func appendActionEvent(_ action: CognitionActionEvent.ActionKind, kind: CognitiveSignal.Kind, now: Date) {
        state.cognition.actionEvents.append(CognitionActionEvent(action: action, signalKind: kind, createdAt: now))
        if state.cognition.actionEvents.count > 400 {
            state.cognition.actionEvents.removeFirst(state.cognition.actionEvents.count - 400)
        }
    }

    private func admitProactiveCognitionNoticeIfDue(
        from generated: [CognitiveSignal],
        now: Date,
        calendar: Calendar
    ) -> AttentionNotice? {
        guard state.cognition.settings.proactiveNotifications,
              let top = ThinkingDigest.selection(in: state, now: now, calendar: calendar)
                .first(where: { candidate in generated.contains { $0.id == candidate.id } }) else {
            return nil
        }
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        let comps = iso.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        let weekKey = "\(comps.yearForWeekOfYear ?? 2026)-W\(comps.weekOfYear ?? 1)"
        guard state.cognition.lastProactiveNoticeWeekKey != weekKey else { return nil }

        state.cognition.lastProactiveNoticeWeekKey = weekKey
        let notice = AttentionNotice(
            kind: .cognition,
            title: top.displayTitle,
            body: top.reflection.prompt,
            createdAt: now,
            signalID: top.id
        )
        let mayPostSystemNotification = AttentionBudget.admit(notice, in: &state, now: now, timeZone: calendar.timeZone)
        return mayPostSystemNotification ? notice : nil
    }
}
