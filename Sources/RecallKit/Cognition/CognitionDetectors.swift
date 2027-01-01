import Foundation

public enum CognitionDetectors {
    struct DetectorContext {
        let allowedRecords: [UUID: CaptureRecord]
        let allowedIDs: Set<UUID>
        let sourceVersions: [UUID: String]
        let userEntries: [UserEntryRow]
        let centeredVectors: [String: ConceptVectorRecord]
    }

    static func makeContext(
        in state: RecallState,
        vectors: [String: ConceptVectorRecord] = [:],
        includeUserEntries: Bool = true
    ) -> DetectorContext {
        let records = EvidenceAccess.records(state)
        let allowedRecords = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let allowedIDs = Set(allowedRecords.keys)
        let sourceVersions = Dictionary(uniqueKeysWithValues: records.map {
            ($0.id, CaptureUnderstandingEngine.sourceVersion($0, in: state))
        })
        let userEntries = includeUserEntries
            ? collectUserLedgerEntries(in: state, allowedRecords: allowedRecords, sourceVersions: sourceVersions)
            : []
        let centeredVectors = ConceptEmbeddingEngine.centerVectors(vectors)
        return DetectorContext(
            allowedRecords: allowedRecords,
            allowedIDs: allowedIDs,
            sourceVersions: sourceVersions,
            userEntries: userEntries,
            centeredVectors: centeredVectors
        )
    }

    static func inputStamp(for sourceIDs: [UUID], using context: DetectorContext) -> String {
        inputStamp(for: sourceIDs, versions: context.sourceVersions)
    }

    static func inputStamp(for sourceIDs: [UUID], versions: [UUID: String]) -> String {
        let unique = Array(Set(sourceIDs)).sorted { $0.uuidString < $1.uuidString }
        let parts = unique.compactMap { id -> String? in
            guard let version = versions[id] else { return nil }
            return "\(id.uuidString):\(version)"
        }
        guard parts.count == unique.count, !parts.isEmpty else { return "" }
        return CognitionHash.sha256(parts.joined(separator: "|"))
    }

    public static func inputStamp(for sourceIDs: [UUID], in state: RecallState) -> String {
        let context = makeContext(in: state, includeUserEntries: false)
        return inputStamp(for: sourceIDs, using: context)
    }

    public static func pruneStaleSignals(in state: inout RecallState, now: Date = .now) {
        let context = makeContext(in: state, includeUserEntries: false)
        pruneStaleSignals(in: &state, context: context, now: now)
    }

    static func pruneStaleSignals(in state: inout RecallState, context: DetectorContext, now: Date = .now) {
        let snapshot = state
        let allowedIDs = context.allowedIDs
        let disabled = Set(snapshot.cognition.settings.disabledKinds)
        let legacyGenericBlockerKey = "blocker:\(DailyKnowledgeEngine.topicKey("推进受阻"))"
        let blockerFreshCutoff = now.addingTimeInterval(-21 * 86_400)
        state.cognition.signals.removeAll { signal in
            if signal.expiresAt <= now { return true }
            if signal.kind != .reentryBrief && !ThinkingEvidence.isCurrent(signal, in: snapshot, records: context.allowedRecords, now: now, calendar: .current) { return true }
            if disabled.contains(signal.kind) { return true }
            if snapshot.cognition.isSuppressed(subjectKey: signal.subjectKey) { return true }
            if signal.insight == nil && !signal.localSupport { return true }
            if signal.kind == .recurringBlocker {
                if signal.subjectKey == legacyGenericBlockerKey || signal.headline.hasPrefix("多处受阻于") {
                    return true
                }
                let hasFreshEvidence = signal.evidence.contains { ($0.eventAt ?? $0.recordedAt) >= blockerFreshCutoff }
                if !hasFreshEvidence { return true }
            }
            if signal.kind == .principleCandidate,
               let suggested = signal.suggestedPrinciple,
               !AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(suggested, topic: signal.topicLabels.first) {
                return true
            }
            let src = signal.sourceIDs
            if src.isEmpty || !Set(src).isSubset(of: allowedIDs) { return true }
            let minCaptures = (signal.kind == .reentryBrief || signal.kind == .principleCandidate) ? 1 : 2
            if Set(signal.evidence.map(\.captureID)).count < minCaptures { return true }
            let liveStamp = inputStamp(for: Array(Set(signal.evidence.map(\.captureID) + signal.counterEvidence.map(\.captureID))), using: context)
            return liveStamp.isEmpty || liveStamp != signal.inputStamp
        }
    }

    /// 运行全部检测器、准入门槛校验、周预算裁剪与月度认知快照更新。
    @discardableResult
    public static func run(
        in state: inout RecallState,
        vectors: [String: ConceptVectorRecord] = [:],
        discoveries: [CognitiveSignal] = [],
        verifiedRelations: [VerifiedStanceRelation] = [],
        verifiedDecisionAlternatives: [UUID: Bool] = [:],
        responder: (any LLMResponding)? = nil,
        now: Date = .now,
        calendar: Calendar = .current
    ) async -> [CognitiveSignal] {
        guard state.cognition.settings.isRunningAllowed else { return [] }

        let context = makeContext(in: state, vectors: vectors, includeUserEntries: true)
        pruneStaleSignals(in: &state, context: context, now: now)
        updateMonthlySnapshots(in: &state, context: context, now: now, calendar: calendar)

        let disabled = Set(state.cognition.settings.disabledKinds)
        var candidates = discoveries

        if !disabled.contains(.openLoop) {
            candidates += detectOpenLoops(in: state, context: context, now: now, calendar: calendar)
        }
        if !disabled.contains(.architecturalChurn) {
            candidates += detectArchitecturalChurn(in: state, context: context, now: now, calendar: calendar)
        }
        if !disabled.contains(.principleCandidate) {
            candidates += detectPrincipleCandidates(in: state, context: context, now: now, calendar: calendar)
        }
        if !disabled.contains(.recurringBlocker) {
            candidates += detectRecurringBlockers(in: state, context: context, now: now, calendar: calendar)
        }
        if !disabled.contains(.attentionDrift) {
            candidates += detectAttentionDrift(in: state, context: context, now: now, calendar: calendar)
        }
        if !disabled.contains(.stanceShift) {
            candidates += detectStanceShifts(in: state, context: context, verifiedRelations: verifiedRelations, now: now, calendar: calendar)
        }
        if !disabled.contains(.untestedAssumption) {
            candidates += detectUntestedAssumptions(
                in: state,
                context: context,
                verifiedDecisionAlternatives: verifiedDecisionAlternatives,
                now: now,
                calendar: calendar
            )
        }
        if !disabled.contains(.bridge) {
            let bridges = await detectBridges(
                in: state,
                context: context,
                responder: nil, // One shared semantic check after quota and evidence checks.
                now: now,
                calendar: calendar
            )
            candidates += bridges
        }

        // 统一质量准入门槛（§7）：独立 captureID、个人类必须全为 user 发言、未被抑制、未与现有可见信号同主体重复
        // Replace work cards only when their supporting records actually changed.
        let fresh = candidates.filter { candidate in
            candidate.kind == .architecturalChurn && candidate.localSupport
                && passesAdmissionGates(candidate, in: state)
                && ThinkingEvidence.isCurrent(candidate, in: state, records: context.allowedRecords, now: now, calendar: calendar)
        }
        state.cognition.signals.removeAll { old in
            old.kind == .architecturalChurn && old.isVisible(at: now) && fresh.contains {
                $0.subjectKey == old.subjectKey && $0.inputStamp != old.inputStamp
            }
        }
        let existingKeys = Set(state.cognition.signals.filter {
            $0.isVisible(at: now) || ($0.deferredUntil ?? .distantPast) > now
                || $0.state == .answered || $0.state == .known || $0.state == .dismissed
        }.map { "\($0.kind.rawValue)|\($0.subjectKey)" })
        var duplicates = 0
        var rejected = 0
        var seen = existingKeys
        let stored = Set(state.cognition.signals.map(\.inputStamp))
        let admitted = candidates.filter { candidate in
            guard !state.cognition.refinedCandidateHashes.contains(candidate.rejectionHash),
                  (candidate.evidence + candidate.counterEvidence).allSatisfy({ ev in
                      guard let record = context.allowedRecords[ev.captureID] else { return false }
                      return ev.sourceVersion == context.sourceVersions[record.id]
                  }),
                  passesAdmissionGates(candidate, in: state),
                  ThinkingEvidence.isCurrent(candidate, in: state, records: context.allowedRecords, now: now, calendar: calendar) else { return false }
            let compositeKey = "\(candidate.kind.rawValue)|\(candidate.subjectKey)"
            if !seen.insert(compositeKey).inserted || (candidate.kind == .discovery && stored.contains(candidate.inputStamp)) {
                duplicates += 1
                return false
            }
            return true
        }

        rejected = candidates.count - admitted.count - duplicates
        let reporting = state.cognition.analysis.lastRun == now
        if reporting {
            state.cognition.analysis.candidates += candidates.count
            state.cognition.analysis.duplicates = duplicates
            state.cognition.analysis.rejected += rejected
        }
        // 按分数排序并执行每周配额、类型多样性上限与自动降频规则
        let sevenDaysAgo = now.addingTimeInterval(-7 * 86_400)
        let recentCount = state.cognition.signals.filter { $0.createdAt >= sevenDaysAgo && $0.kind != .reentryBrief }.count
        let remainingWeeklyBudget = max(0, state.cognition.settings.weeklySignalLimit - recentCount)
        if reporting { state.cognition.analysis.quotaLimited = remainingWeeklyBudget == 0 && !admitted.isEmpty }
        guard remainingWeeklyBudget > 0, !admitted.isEmpty else {
            state.cognition.lastDetectorRunAt = now
            return []
        }

        var accepted: [CognitiveSignal] = []
        var perKindAccepted: [CognitiveSignal.Kind: Int] = [:]
        var modelBudget = ThinkingDigest.dailyLimit
        var verifiedCandidates: [CognitiveSignal] = []
        for var signal in admitted {
            guard signal.kind == .discovery else {
                verifiedCandidates.append(signal)
                continue
            }
            guard modelBudget > 0, let responder, state.cognition.settings.activeDiscovery,
                  CognitionRefiner.canUseModel(in: state), !Task.isCancelled else { continue }
            modelBudget -= 1
            do {
                guard let verified = try await CognitionRefiner.insight(for: signal, responder: responder) else {
                    state.cognition.analysis.rejected += 1
                    state.cognition.refinedCandidateHashes.append(signal.rejectionHash)
                    state.cognition.refinedCandidateHashes = Array(state.cognition.refinedCandidateHashes.suffix(1200))
                    continue
                }
                signal.insight = verified
                signal.headline = verified.headline
                signal.body = verified.citations.map { "「" + ThinkingEvidence.display($0) + "」" }.joined(separator: " → ")
                signal.question = verified.question
                guard passesAdmissionGates(signal, in: state) else {
                    state.cognition.analysis.rejected += 1
                    continue
                }
                verifiedCandidates.append(signal)
            } catch {
                if Task.isCancelled || ModelCallCancellation.isCancellation(error) { return [] }
                state.cognition.analysis.status = .failed
                state.cognition.analysis.rejected += 1
                modelBudget = 0
            }
        }
        let qualityByID = Dictionary(verifiedCandidates.map { ($0.id, ThinkingDigest.rankedQuality($0, in: state, now: now)) },
                                     uniquingKeysWith: { max($0, $1) })
        let sorted = verifiedCandidates.sorted {
            let lhs = qualityByID[$0.id] ?? 0
            let rhs = qualityByID[$1.id] ?? 0
            if lhs != rhs { return lhs > rhs }
            return $0.score == $1.score ? $0.subjectKey < $1.subjectKey : $0.score > $1.score
        }

        for var signal in sorted {
            if accepted.contains(where: { ($0.kind == .discovery || signal.kind == .discovery) && $0.inputStamp == signal.inputStamp }) {
                if reporting { state.cognition.analysis.duplicates += 1 }
                continue
            }
            guard accepted.count < remainingWeeklyBudget else { break }
            if signal.kind != .principleCandidate && (qualityByID[signal.id] ?? 0) < ThinkingDigest.threshold { continue }
            let stats = state.cognition.feedbackStats[signal.kind.rawValue] ?? SignalFeedbackStats()
            if stats.reducedFrequency == true && (perKindAccepted[signal.kind] != nil ||
                state.cognition.signals.contains(where: { $0.kind == signal.kind && $0.createdAt >= sevenDaysAgo })) { continue }
            if stats.isAutoThrottled {
                if signal.score < 1.15 || (perKindAccepted[signal.kind] ?? 0) >= 1 { continue }
            }
            // 同类多样性护栏：bridge / recurringBlocker / architecturalChurn 每周最多 1 条，防止单一类型霸榜挤占名额
            if signal.kind == .bridge || signal.kind == .recurringBlocker || signal.kind == .architecturalChurn {
                let recentSameKind = state.cognition.signals.filter { $0.kind == signal.kind && $0.createdAt >= sevenDaysAgo }.count
                if recentSameKind + (perKindAccepted[signal.kind] ?? 0) >= 1 { continue }
            }
            if signal.kind == .principleCandidate {
                let recentPrinciples = state.cognition.signals.filter { $0.kind == .principleCandidate && $0.createdAt >= sevenDaysAgo }.count
                if recentPrinciples + (perKindAccepted[.principleCandidate] ?? 0) >= 2 { continue }
            }
            if Task.isCancelled { return [] }
            if signal.insight == nil, signal.kind != .principleCandidate, let responder, modelBudget > 0,
               CognitionRefiner.canUseModel(in: state) {
                modelBudget -= 1
                do {
                    guard let verified = try await CognitionRefiner.insight(for: signal, responder: responder) else {
                        if reporting { state.cognition.analysis.rejected += 1 }
                        state.cognition.refinedCandidateHashes.append(signal.rejectionHash)
                        state.cognition.refinedCandidateHashes = Array(state.cognition.refinedCandidateHashes.suffix(1200))
                        continue
                    }
                    signal.insight = verified
                } catch {
                    if Task.isCancelled || ModelCallCancellation.isCancellation(error) { return [] }
                    modelBudget = 0
                }
            }
            guard signal.insight != nil || signal.localSupport else { continue }
            accepted.append(signal)
            perKindAccepted[signal.kind, default: 0] += 1
        }

        if reporting {
            state.cognition.analysis.selected = accepted.count
            state.cognition.analysis.quotaLimited = accepted.count == remainingWeeklyBudget && sorted.count > accepted.count
        }
        for signal in accepted {
            state.cognition.signals.insert(signal, at: 0)
            var stats = state.cognition.feedbackStats[signal.kind.rawValue] ?? SignalFeedbackStats()
            stats.shownCount += 1
            state.cognition.feedbackStats[signal.kind.rawValue] = stats
            if signal.kind == .bridge {
                let pairHash = CognitionHash.sha256(signal.subjectKey)
                if !state.cognition.shownBridgeKeys.contains(pairHash) {
                    state.cognition.shownBridgeKeys.append(pairHash)
                }
            }
        }
        state.cognition.lastDetectorRunAt = now
        if !accepted.isEmpty {
            state.cognition.revision = UUID()
        }
        return accepted
    }

    public static func passesAdmissionGates(_ signal: CognitiveSignal, in state: RecallState) -> Bool {
        if state.cognition.settings.disabledKinds.contains(signal.kind) { return false }
        if let id = signal.targetGoalClaimID {
            guard state.memoryKnowledgeSettings.referencesEnabled,
                  state.memoryKnowledge.claims.contains(where: {
                      $0.id == id && $0.explicit && $0.kind == .goal && $0.scope != .conversation && state.memoryKnowledgeSettings.references($0)
                  }) else { return false }
        }
        if state.cognition.isSuppressed(subjectKey: signal.subjectKey) { return false }
        if CognitionExtractor.containsPromptInjection(signal.headline + " " + signal.body + " " + signal.question) {
            return false
        }
        let distinctCaptures = Set(signal.evidence.map(\.captureID))
        let minCaptures = signal.kind == .principleCandidate ? 1 : 2
        guard distinctCaptures.count >= minCaptures else { return false }

        let distinctDays = Set(signal.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) })
        if signal.kind != .stanceShift && signal.kind != .principleCandidate && distinctDays.count < 2 {
            return false
        }
        if signal.kind != .bridge {
            guard signal.evidence.allSatisfy({ $0.speaker == "user" }) else { return false }
        }
        return !signal.inputStamp.isEmpty
    }

    // MARK: - A1. 长期未解决的问题 (openLoop)

    public static func detectOpenLoops(in state: RecallState, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: false)
        return detectOpenLoops(in: state, context: context, now: now, calendar: calendar)
    }

    static func detectOpenLoops(in state: RecallState, context: DetectorContext, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.openLoop.rawValue] ?? SignalFeedbackStats()
        let confirmedGoalTerms = activeGoalTerms(in: state)
        let allowedIDs = context.allowedIDs
        var results: [CognitiveSignal] = []

        for thread in state.cognition.threads {
            guard thread.origin != .recurringBlocker,
                  thread.isActiveOpen(at: now),
                  thread.mentionDays.count >= 3 else { continue }
            let span = thread.daySpan(calendar: calendar)
            guard span >= 14,
                  let lastDate = thread.lastMentionDate,
                  now.timeIntervalSince(lastDate) <= 45 * 86_400 else { continue }

            let userEvidences = thread.evidence.filter { $0.speaker == "user" && allowedIDs.contains($0.captureID) }
            guard Set(userEvidences.map(\.captureID)).count >= 2 else { continue }

            // 检查是否在最后一次提及后该主题已有完成记录
            if hasSubsequentCompletion(for: thread, in: state, calendar: calendar) { continue }

            let counter = partialProgressCounterEvidence(for: thread, in: state, context: context)
            let isBlocked = userEvidences.contains { ["受阻", "卡在", "卡住", "无法", "没法"].contains(where: $0.quote.contains) }
            let threadTerms = Set(QuestionTerms.topicTerms(thread.question))
            let matchesGoal = !threadTerms.isDisjoint(with: confirmedGoalTerms)

            let spanWeight = min(2.0, Double(span) / 14.0)
            let rawScore = log(Double(thread.mentionDays.count) + 1.0) * spanWeight * (isBlocked ? 1.3 : 1.0) * (matchesGoal ? 1.5 : 1.0)
            let score = rawScore + stats.scoreBoost - stats.noveltyThresholdDelta
            guard score >= 0.75 else { continue }

            let dateLabels = thread.mentionDays.suffix(3).map { "\($0.month)/\($0.day)" }.joined(separator: "、")
            let selectedEvidences = selectDistinctDayEvidences(userEvidences, limit: 4)
            let allIDs = selectedEvidences.map(\.captureID) + counter.map(\.captureID)
            let stamp = inputStamp(for: allIDs, using: context)
            guard !stamp.isEmpty else { continue }

            let subjectKey = "thread:\(DailyKnowledgeEngine.topicKey(thread.question))"
            let body = RecallLocalization.both(
                "记录里你在 \(dateLabels) 等 \(thread.mentionDays.count) 天提到这个问题（跨度 \(span) 天），目前还没有记下结论。",
                "In your records, this came up on \(thread.mentionDays.count) days (\(dateLabels), \(span)-day span) with no recorded conclusion yet."
            )
            let question = RecallLocalization.both(
                "现在缺的是信息、一个决定，还是时间？",
                "Is what's missing right now information, a decision, or time?"
            )
            let why = RecallLocalization.both(
                "这个问题在 \(thread.mentionDays.count) 个不同日期出现、跨度 \(span) 天，且后续记录未见结论。",
                "Mentioned across \(thread.mentionDays.count) distinct days spanning \(span) days without a resolution."
            )

            let openLoopTopics = thread.topicIDs.compactMap { state.topicRegistry.topic(id: $0)?.title }
            results.append(CognitiveSignal(
                kind: .openLoop,
                subjectKey: subjectKey,
                headline: thread.question,
                body: body,
                question: question,
                whyShown: why,
                evidence: selectedEvidences,
                counterEvidence: counter,
                threadIDs: [thread.id],
                topicIDs: thread.topicIDs,
                topicLabels: openLoopTopics,
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(21 * 86_400)
            ))
        }
        return results
    }

    // MARK: - A2. 反复出现的受阻 (recurringBlocker) — 半衰期衰减 + 隐式销账 + 具象根因分类

    public static func detectRecurringBlockers(in state: RecallState, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: true)
        return detectRecurringBlockers(in: state, context: context, now: now, calendar: calendar)
    }

    static func detectRecurringBlockers(in state: RecallState, context: DetectorContext, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.recurringBlocker.rawValue] ?? SignalFeedbackStats()
        let allowedIDs = context.allowedIDs
        let freshCutoff = now.addingTimeInterval(-21 * 86_400)
        var results: [CognitiveSignal] = []

        for thread in state.cognition.threads where thread.origin == .recurringBlocker && thread.isActiveOpen(at: now) {
            guard let category = thread.blockerCategory,
                  DailyKnowledgeEngine.topicKey(category) != DailyKnowledgeEngine.topicKey("推进受阻") else { continue }

            // 1. 半衰期过滤（仅保留近 21 天内、非噪音、非已沉淀铁律的本人阻塞证据，彻底杜绝 50 天前僵尸报错复活）
            // 2. 隐式销账：若该证据所属主题已标记完成，或后续日子有同关键词的推进/完成记录，视为已跨过
            let freshUnresolvedEvidences = thread.evidence.filter { ev in
                guard ev.speaker == "user",
                      allowedIDs.contains(ev.captureID),
                      !CognitionExtractor.isNoiseOrFragmentQuote(ev.quote),
                      !CognitionExtractor.isSettledGotchaOrPrinciple(ev.quote) else { return false }
                let evDate = ev.eventAt ?? ev.recordedAt
                guard evDate >= freshCutoff else { return false }
                return !isBlockerEvidenceImplicitlyResolved(ev, in: state, context: context, calendar: calendar)
            }
            guard Set(freshUnresolvedEvidences.map(\.captureID)).count >= 2 else { continue }

            let survivingDays = Set(freshUnresolvedEvidences.map { LocalDay($0.eventAt ?? $0.recordedAt, timeZone: calendar.timeZone) })
            guard survivingDays.count >= 2 else { continue }

            // 反查存活证据实际归属的主题，要求仍跨越 >= 2 个独立未完成主题
            var survivingTopicIDs: [UUID] = []
            for ev in freshUnresolvedEvidences {
                if let matchedRow = context.userEntries.first(where: { $0.evidence.captureID == ev.captureID }),
                   let tid = matchedRow.topicID,
                   !isTopicClosed(state.topicRegistry.topic(id: tid)),
                   !survivingTopicIDs.contains(tid) {
                    survivingTopicIDs.append(tid)
                }
            }
            if survivingTopicIDs.count < 2 {
                let fallbackTopics = thread.topicIDs.filter { !isTopicClosed(state.topicRegistry.topic(id: $0)) }
                if survivingTopicIDs.isEmpty && fallbackTopics.count >= 2 {
                    survivingTopicIDs = fallbackTopics
                }
            }
            guard survivingTopicIDs.count >= 2 else { continue }

            let topicLabels = survivingTopicIDs.compactMap { state.topicRegistry.topic(id: $0)?.title }
            let selectedEvidences = selectDistinctDayEvidences(freshUnresolvedEvidences, limit: 4)
            let stamp = inputStamp(for: selectedEvidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            // 调低阻塞分值上限，防止压死真正高价值的返工/观点变化/原则提炼信号
            let score = 0.96 + min(0.32, Double(survivingTopicIDs.count) * 0.1) + stats.scoreBoost - stats.noveltyThresholdDelta
            let topicDisplay = topicLabels.isEmpty ? "\(survivingTopicIDs.count) 个主题" : topicLabels.prefix(3).joined(separator: "、")
            let body = RecallLocalization.both(
                "近三周记录里，\(topicDisplay)等 \(survivingTopicIDs.count) 个主题在 \(survivingDays.count) 天反复卡在「\(category)」。",
                "Over the last 3 weeks, \(survivingTopicIDs.count) topics (\(topicDisplay)) hit '\(category)' across \(survivingDays.count) days."
            )
            let question = blockerSpecificQuestion(for: category)
            let why = RecallLocalization.both(
                "仅统计近 21 天未隐式销账的同类具象阻塞：跨越 \(survivingTopicIDs.count) 个未完成主题、\(survivingDays.count) 天。",
                "Filtered to unresolved blockers from the last 21 days across \(survivingTopicIDs.count) active topics and \(survivingDays.count) days."
            )

            results.append(CognitiveSignal(
                kind: .recurringBlocker,
                subjectKey: "blocker:\(DailyKnowledgeEngine.topicKey(category))",
                headline: RecallLocalization.both("多处卡在「\(category)」", "Recurring blocker: \(category)"),
                body: body,
                question: question,
                whyShown: why,
                evidence: selectedEvidences,
                threadIDs: [thread.id],
                topicIDs: survivingTopicIDs,
                topicLabels: topicLabels,
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(14 * 86_400)
            ))
        }
        return results
    }

    private static func blockerSpecificQuestion(for category: String) -> String {
        if category.contains("环境") || category.contains("权限") || category.lowercased().contains("environment") {
            return RecallLocalization.both(
                "要不要把这套环境/权限前置条件固化成一条长期规则，避免下次从头踩坑？",
                "Should you capture these environment prerequisites as a reusable rule so you don't hit them again?"
            )
        }
        if category.contains("外部") || category.contains("依赖") || category.lowercased().contains("external") {
            return RecallLocalization.both(
                "多条线都在等外部配合，适合集中做一次对齐，还是先把不依赖对方的部分拆出来推进？",
                "Multiple threads are waiting on others — batch a follow-up, or split out the independent work first?"
            )
        }
        if category.contains("方案") || category.lowercased().contains("decision") {
            return RecallLocalization.both(
                "这几处卡顿都在等方案定调，是缺一个关键边界判断，还是可以先定最小验证版本？",
                "Are these stalls waiting on one boundary decision, or can you ship a minimal check first?"
            )
        }
        return RecallLocalization.both(
            "这几处卡点能否拆出一个可复用的前置排查清单，避免下次再重复耗时？",
            "Can you extract a small checklist from these stalls to avoid repeating the same debug loop?"
        )
    }

    private static func isTopicClosed(_ topic: Topic?) -> Bool {
        guard let lifecycle = topic?.lifecycle else { return false }
        return lifecycle == .done || lifecycle == .archived
    }

    private static func isBlockerEvidenceImplicitlyResolved(
        _ ev: MemoryEvidence,
        in state: RecallState,
        context: DetectorContext,
        calendar: Calendar
    ) -> Bool {
        let evDay = calendar.startOfDay(for: ev.eventAt ?? ev.recordedAt)
        let evTerms = Set(QuestionTerms.topicTerms(ev.quote))
        let originRow = context.userEntries.first { $0.evidence.captureID == ev.captureID }
        let originTopicID = originRow?.topicID
        if let tid = originTopicID, isTopicClosed(state.topicRegistry.topic(id: tid)) {
            return true
        }
        // 后续日期同主题出现明确完成或同词项的推进记录，且非 blocked，视为已隐式跨过该卡点
        for row in context.userEntries {
            let rowDay = calendar.startOfDay(for: row.day)
            guard rowDay > evDay else { continue }
            let sameTopic = (originTopicID != nil && row.topicID == originTopicID)
            guard sameTopic else { continue }
            let lowerStatus = row.status.lowercased()
            if ["blocked", "受阻", "卡住", "卡住了"].contains(lowerStatus) { continue }
            let rowTerms = Set(QuestionTerms.topicTerms(row.title + " " + row.detail + " " + row.evidence.quote))
            let overlap = evTerms.intersection(rowTerms).count
            if (CognitionExtractor.isCompletedStatus(row.status) || CognitionExtractor.isResolutionStatement(row.detail + " " + row.evidence.quote)) && overlap >= 1 {
                return true
            }
            if ["progressed", "completed", "done"].contains(lowerStatus) && overlap >= 2 {
                return true
            }
        }
        return false
    }

    // MARK: - A3. 高频返工未收敛 (architecturalChurn)

    public static func detectArchitecturalChurn(in state: RecallState, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: true)
        return detectArchitecturalChurn(in: state, context: context, now: now, calendar: calendar)
    }

    static func detectArchitecturalChurn(in state: RecallState, context: DetectorContext, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.architecturalChurn.rawValue] ?? SignalFeedbackStats()
        let windowStart = calendar.date(byAdding: .day, value: -21, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(-21 * 86_400)
        let recentEntries = context.userEntries.filter {
            $0.day >= windowStart
                && $0.day <= now && ($0.evidence.eventAt ?? $0.day) <= now
                && !CognitionExtractor.isNoiseOrFragmentQuote($0.evidence.quote)
        }
        guard recentEntries.count >= 3 else { return [] }

        let reworkMarkers = [
            "修复", "重构", "返工", "置灰", "异常", "报错", "回退", "改回",
            "重试", "调整", "冲突", "未解决", "卡住", "排查", "补丁", "兜底", "又出现", "还没收",
            "fix", "bug", "rework", "retry", "revert", "broken", "still failing"
        ]

        let grouped = Dictionary(grouping: recentEntries) { row -> String in
            if let tid = row.topicID { return "topic:\(tid.uuidString)" }
            let key = DailyKnowledgeEngine.topicKey(row.topicTitle ?? row.title)
            return key.isEmpty ? "" : "title:\(key)"
        }

        var results: [CognitiveSignal] = []
        for (groupKey, rows) in grouped where !groupKey.isEmpty {
            let sorted = rows.sorted { ($0.evidence.eventAt ?? $0.day) < ($1.evidence.eventAt ?? $1.day) }
            guard let latest = sorted.last else { continue }
            if let tid = latest.topicID, isTopicClosed(state.topicRegistry.topic(id: tid)) { continue }

            let distinctDays = Array(Set(sorted.map { LocalDay($0.day, timeZone: calendar.timeZone) })).sorted { $0.sortKey < $1.sortKey }
            guard distinctDays.count >= 3 else { continue }

            let reworkRows = sorted.filter { row in
                let text = row.evidence.quote.lowercased()
                return reworkMarkers.contains(where: text.contains)
            }
            guard let lastFix = reworkRows.last, !CognitionExtractor.isCompletedStatus(lastFix.status),
                  !CognitionExtractor.isResolutionStatement(lastFix.evidence.quote) else { continue }
            let reworkDays = Set(reworkRows.map { LocalDay($0.evidence.eventAt ?? $0.day, timeZone: calendar.timeZone) })
            guard reworkDays.count >= 2 else { continue }

            let selectedEvidences = selectDistinctDayEvidences(reworkRows.map(\.evidence), limit: 4)
            guard Set(selectedEvidences.map(\.captureID)).count >= 2,
                  Set(selectedEvidences.map { LocalDay($0.eventAt ?? $0.recordedAt, timeZone: calendar.timeZone) }).count >= 2 else { continue }
            let stamp = inputStamp(for: selectedEvidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            let topicTitle = latest.topicID.flatMap { state.topicRegistry.topic(id: $0)?.title }
                ?? latest.topicTitle
                ?? latest.title
            let dates = reworkDays.sorted { $0.sortKey < $1.sortKey }
            guard let first = dates.first, let last = dates.last,
                  let cutoff = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)),
                  last.date >= cutoff else { continue }
            let range = "\(first.year)/\(first.month)/\(first.day) – \(last.year)/\(last.month)/\(last.day)"
            let body = RecallLocalization.both(
                "\(range) 期间，有 \(dates.count) 天记录了修改或排障。", "\(dates.count) days with fixes or troubleshooting during \(range).")
            let question = RecallLocalization.both(
                "这些修改里，哪两次是在处理同一种故障？", "Which two changes addressed the same failure?")
            let why = RecallLocalization.both(
                "只统计有排障线索的日期。同一主题也可能包含不同需求。", "Only days with troubleshooting evidence count. One topic can cover distinct requests.")
            let score = 1.32 + min(0.28, Double(distinctDays.count - 3) * 0.1) + stats.scoreBoost - stats.noveltyThresholdDelta

            results.append(CognitiveSignal(
                kind: .architecturalChurn,
                subjectKey: "churn:\(groupKey)",
                headline: RecallLocalization.both("多次修改 · \(String(topicTitle.prefix(18)))", "Recurring rework: \(String(topicTitle.prefix(20)))"),
                body: body,
                question: question,
                whyShown: why,
                evidence: selectedEvidences,
                topicIDs: latest.topicID.map { [$0] } ?? [],
                topicLabels: [topicTitle],
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(14 * 86_400)
            ))
        }
        return results
    }

    // MARK: - A4. 可沉淀的隐性原则与踩坑经验 (principleCandidate)

    public static func detectPrincipleCandidates(in state: RecallState, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: true)
        return detectPrincipleCandidates(in: state, context: context, now: now, calendar: calendar)
    }

    static func detectPrincipleCandidates(in state: RecallState, context: DetectorContext, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.principleCandidate.rawValue] ?? SignalFeedbackStats()
        let allowedIDs = context.allowedIDs

        // 已有「关于我」原则/偏好/经验文本，避免重复推荐已沉淀规则
        let existingClaims = state.memoryKnowledge.claims.filter {
            $0.usable(at: now) && [.constraint, .workflow, .preference, .habit, .experience].contains($0.kind)
        }
        let existingKeys = Set(existingClaims.map { DailyKnowledgeEngine.topicKey($0.content) })
        let existingTermSets = existingClaims.map { Set(QuestionTerms.topicTerms($0.content)) }

        let principleStances = state.cognition.stances.filter { stance in
            stance.kind == .principle
                && stance.supersededBy == nil
                && !stance.evidence.isEmpty
                && stance.evidence.allSatisfy { $0.speaker == "user" && allowedIDs.contains($0.captureID) && !CognitionExtractor.isNoiseOrFragmentQuote($0.quote) }
        }.sorted { $0.day.sortKey == $1.day.sortKey ? $0.createdAt > $1.createdAt : $0.day.sortKey > $1.day.sortKey }

        var results: [CognitiveSignal] = []
        var seenNormKeys = Set<String>()

        for stance in principleStances {
            let topicTitle = stance.topicID.flatMap { state.topicRegistry.topic(id: $0)?.title } ?? stance.subjectLabel
            let cleanedStmt = AboutMeStatementNormalizer.cleanUserStatement(stance.statement)
            guard AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(cleanedStmt, topic: topicTitle) else { continue }
            let normKey = DailyKnowledgeEngine.topicKey(cleanedStmt)
            guard normKey.count >= 4,
                  !existingKeys.contains(normKey),
                  seenNormKeys.insert(normKey).inserted else { continue }

            let stmtTerms = Set(QuestionTerms.topicTerms(cleanedStmt))
            let alreadyCovered = existingClaims.contains { AboutMeStatementNormalizer.areNearDuplicates($0.content, cleanedStmt) }
                || existingTermSets.contains { existingTerms in
                    guard !stmtTerms.isEmpty, !existingTerms.isEmpty else { return false }
                    let overlap = Double(stmtTerms.intersection(existingTerms).count) / Double(min(stmtTerms.count, existingTerms.count))
                    return overlap >= 0.72
                }
            if alreadyCovered { continue }

            // 优先附带同一主题或相同关键词的另一条支撑证据（如“git push timed out”+“Shadowsocks has to be running”）
            var evidences = stance.evidence.filter { $0.speaker == "user" && allowedIDs.contains($0.captureID) }
            if let relatedRow = context.userEntries.first(where: { row in
                guard row.evidence.captureID != evidences.first?.captureID,
                      !CognitionExtractor.isNoiseOrFragmentQuote(row.evidence.quote) else { return false }
                let rowTerms = Set(QuestionTerms.topicTerms(row.title + " " + row.evidence.quote))
                let sameTopic = stance.topicID != nil && row.topicID == stance.topicID
                return (sameTopic && stmtTerms.intersection(rowTerms).count >= 1) || stmtTerms.intersection(rowTerms).count >= 2
            }) {
                evidences.append(relatedRow.evidence)
            }
            evidences = Array(deduplicateEvidences(evidences).prefix(3))
            guard !evidences.isEmpty else { continue }
            let stamp = inputStamp(for: evidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            let lower = cleanedStmt.lowercased()
            let isEnvGotcha = ["running", "fail", "error", "timeout", "踩坑", "否则", "不然", "代理", "权限", "证书", "配置", "shadowsocks", "github"].contains(where: lower.contains)
            let suggestedKind: MemoryClaimKind = isEnvGotcha ? .workflow : .constraint
            let badgePrefix = isEnvGotcha
                ? RecallLocalization.both("可沉淀的踩坑经验", "Reusable gotcha")
                : RecallLocalization.both("可沉淀的协作/工程原则", "Reusable principle")
            let dayStr = "\(stance.day.month)/\(stance.day.day)"
            let shortStmt = String(cleanedStmt.prefix(70))
            let body = RecallLocalization.both(
                "记录里你在 \(dayStr) 明确写下结论：「\(shortStmt)」，尚未收入「关于我」。",
                "On \(dayStr) you noted a clear rule: '\(shortStmt)', which isn't saved in About Me yet."
            )
            let question = RecallLocalization.both(
                "这条做法适合长期保留，还是只适用于当时的任务？",
                "Does this belong in your long-term preferences or just that task?"
            )
            let why = RecallLocalization.both(
                "从你本人的踩坑结论或纠偏边界中提炼，且尚未收录在「关于我」长期记忆中。",
                "Distilled from your explicit gotcha or steering boundary and not yet stored in About Me."
            )
            let score = (evidences.count >= 2 ? 1.36 : 1.18) + stats.scoreBoost - stats.noveltyThresholdDelta

            results.append(CognitiveSignal(
                kind: .principleCandidate,
                subkind: isEnvGotcha ? "envGotcha" : "steeringPrinciple",
                subjectKey: "principle:\(normKey)",
                headline: "\(badgePrefix) · \(String(cleanedStmt.prefix(28)))",
                body: body,
                question: question,
                whyShown: why,
                evidence: evidences,
                stanceIDs: [stance.id],
                topicIDs: stance.topicID.map { [$0] } ?? [],
                topicLabels: topicTitle.isEmpty ? [] : [topicTitle],
                suggestedPrinciple: cleanedStmt,
                suggestedPrincipleKind: suggestedKind,
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(30 * 86_400)
            ))
        }
        return results
    }

    // MARK: - B. 目标与注意力偏离 (attentionDrift) + 免预设重心漂移 + 月度认知快照

    public static func detectAttentionDrift(in state: RecallState, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: true)
        return detectAttentionDrift(in: state, context: context, now: now, calendar: calendar)
    }

    static func detectAttentionDrift(in state: RecallState, context: DetectorContext, now: Date, calendar: Calendar) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.attentionDrift.rawValue] ?? SignalFeedbackStats()
        let allowedRecords = context.allowedRecords

        let recentStart = calendar.date(byAdding: .day, value: -14, to: calendar.startOfDay(for: now)) ?? now
        let baselineStart = calendar.date(byAdding: .day, value: -42, to: calendar.startOfDay(for: now)) ?? now

        let allEntries = context.userEntries
        let baselineEntries = allEntries.filter { $0.day >= baselineStart && $0.day < recentStart }
        let recentEntries = allEntries.filter { $0.day >= recentStart && $0.day <= now }

        guard baselineEntries.count >= 4, recentEntries.count >= 3,
              Set(baselineEntries.map { calendar.startOfDay(for: $0.day) }).count >= 3,
              Set(recentEntries.map { calendar.startOfDay(for: $0.day) }).count >= 2 else { return [] }

        let explicitGoals = state.memoryKnowledge.claims.filter {
            $0.kind == .goal && $0.explicit && $0.scope != .conversation && $0.usable(at: now) &&
                state.memoryKnowledgeSettings.referencesEnabled && state.memoryKnowledgeSettings.references($0)
        }

        // 1. 优先对比已确认的显式目标
        var results: [CognitiveSignal] = []
        for goal in explicitGoals {
            if let until = state.cognition.goalReviewAfter[goal.id], until > now { continue }
            let goalLabel = extractCoreGoalLabel(from: goal.content)
            let goalTerms = Set(QuestionTerms.topicTerms(goalLabel))
            guard !goalTerms.isEmpty else { continue }

            let baseMatched = baselineEntries.filter { matchesGoalEntry($0, goalTerms: goalTerms) }
            let recentMatched = recentEntries.filter { matchesGoalEntry($0, goalTerms: goalTerms) }
            guard Set(baseMatched.map { calendar.startOfDay(for: $0.day) }).count >= 2 else { continue }

            let baseShare = Double(baseMatched.count) / Double(baselineEntries.count)
            let recentShare = Double(recentEntries.isEmpty ? 0 : recentMatched.count) / Double(max(1, recentEntries.count))

            let rising = topRisingNonGoalTopic(
                baseline: baselineEntries,
                recent: recentEntries,
                excludingGoalTerms: goalTerms
            )
            let droppedSharply = recentShare <= baseShare * 0.5 && (baseShare - recentShare) >= 0.15
            let zeroedWhileOtherGrew = recentMatched.isEmpty && (rising?.recentCount ?? 0) >= 2
            guard droppedSharply || zeroedWhileOtherGrew else { continue }

            // 收集至少 2 条用户本人证据（前四周目标记录 + 近期增长主题记录；若目标本身有来源也纳入）
            var evidences: [MemoryEvidence] = []
            for ev in goal.evidence where ev.speaker == "user" && allowedRecords[ev.captureID] != nil {
                evidences.append(ev)
            }
            if let baseSample = baseMatched.last?.evidence { evidences.append(baseSample) }
            if let risingSample = rising?.evidences {
                evidences.append(contentsOf: risingSample.prefix(2))
            }
            evidences = deduplicateEvidences(evidences)
            guard Set(evidences.map(\.captureID)).count >= 2,
                  Set(evidences.map { LocalDay($0.eventAt ?? $0.recordedAt) }).count >= 2 else { continue }

            let counter = recentMatched.prefix(2).map(\.evidence)
            let allIDs = evidences.map(\.captureID) + counter.map(\.captureID)
            let stamp = inputStamp(for: allIDs, using: context)
            guard !stamp.isEmpty else { continue }

            let recentPct = Int((recentShare * 100).rounded())
            let basePct = Int((baseShare * 100).rounded())
            let risingClause = rising.map { "；增长最多的是「\($0.title)」" } ?? ""
            let body = RecallLocalization.both(
                "「\(String(goalLabel.prefix(18)))」近两周记录分布为 \(recentMatched.count)/\(recentEntries.count) 条本人记录（\(recentPct)%），此前四周为 \(baseMatched.count)/\(baselineEntries.count) 条（\(basePct)%）\(risingClause)。记录多少不代表实际投入时间。",
                "Your stated goal '\(String(goalLabel.prefix(20)))' matched \(recentMatched.count)/\(recentEntries.count) records in two weeks (\(recentPct)%) vs \(baseMatched.count)/\(baselineEntries.count) over the prior four (\(basePct)%). Counts do not measure time spent."
            )
            let question = RecallLocalization.both(
                "最近两周，相关记录占比下降了。这个目标现在还重要吗？",
                "This goal appeared less often in the last two weeks. Is it still important to you?"
            )
            let why = RecallLocalization.both(
                "对比已确认的目标与最近两周及前四周的记录分布占比计算得出（仅统计记录分布，不代表实际花费时间）。",
                "Computed by comparing confirmed goal records in the last 14 days against the preceding 28-day baseline."
            )
            let score = 1.25 + (baseShare - recentShare) + stats.scoreBoost - stats.noveltyThresholdDelta
            let labels = [goalLabel, rising?.title].compactMap { $0 }.filter { !$0.isEmpty }

            results.append(CognitiveSignal(
                kind: .attentionDrift,
                subjectKey: "drift:\(goal.key)",
                headline: RecallLocalization.both("「\(String(goalLabel.prefix(16)))」记录占比变化", "Shift on '\(String(goalLabel.prefix(18)))'"),
                body: body,
                question: question,
                whyShown: why,
                evidence: evidences,
                counterEvidence: Array(counter),
                topicLabels: labels,
                targetGoalClaimID: goal.id,
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(14 * 86_400)
            ))
        }

        // 2. 免预设目标的自然重心漂移：未设置显式目标（或无显式目标触发）时，自动比对前四周主力主题 vs 近两周投入迁移
        if results.isEmpty {
            let baseByTopic = Dictionary(grouping: baselineEntries) { row -> String in
                if let tid = row.topicID { return "topic:\(tid.uuidString)" }
                return "title:\(DailyKnowledgeEngine.topicKey(row.topicTitle ?? row.title))"
            }
            let recentByTopic = Dictionary(grouping: recentEntries) { row -> String in
                if let tid = row.topicID { return "topic:\(tid.uuidString)" }
                return "title:\(DailyKnowledgeEngine.topicKey(row.topicTitle ?? row.title))"
            }

            let dominantDropped = baseByTopic
                .filter { key, list in
                    guard !key.isEmpty, list.count >= 3 else { return false }
                    if let tid = list.last?.topicID, isTopicClosed(state.topicRegistry.topic(id: tid)) { return false }
                    if let last = list.last, CognitionExtractor.isCompletedStatus(last.status) { return false }
                    let baseShare = Double(list.count) / Double(baselineEntries.count)
                    let recentShare = Double(recentByTopic[key]?.count ?? 0) / Double(recentEntries.count)
                    return baseShare >= 0.25 && recentShare <= baseShare * 0.4 && (baseShare - recentShare) >= 0.2
                }
                .sorted { $0.value.count > $1.value.count }
                .first

            if let (dropKey, dropList) = dominantDropped,
               let dropTitle = dropList.last?.topicTitle ?? dropList.last?.title {
                let risingEntry = recentByTopic
                    .filter { $0.key != dropKey && !$0.key.isEmpty && $0.value.count >= 2 }
                    .sorted { lhs, rhs in
                        let lg = lhs.value.count - (baseByTopic[lhs.key]?.count ?? 0)
                        let rg = rhs.value.count - (baseByTopic[rhs.key]?.count ?? 0)
                        if lg != rg { return lg > rg }
                        if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                        return lhs.key < rhs.key
                    }
                    .first

                if let (_, riseList) = risingEntry,
                   let riseTitle = riseList.last?.topicTitle ?? riseList.last?.title,
                   let baseEv = dropList.last?.evidence,
                   let riseEv = riseList.last?.evidence {
                    let evidences: [MemoryEvidence] = deduplicateEvidences([baseEv, riseEv])
                    let distinctCaptures = Set(evidences.map { $0.captureID })
                    let distinctDays = Set(evidences.map { LocalDay($0.eventAt ?? $0.recordedAt, timeZone: calendar.timeZone) })
                    if distinctCaptures.count >= 2, distinctDays.count >= 2 {
                        let baseShare = Double(dropList.count) / Double(baselineEntries.count)
                        let recentShare = Double(recentByTopic[dropKey]?.count ?? 0) / Double(recentEntries.count)
                        let stamp = inputStamp(for: evidences.map { $0.captureID }, using: context)
                        if !stamp.isEmpty {
                            let basePct = Int((baseShare * 100).rounded())
                            let recentPct = Int((recentShare * 100).rounded())
                            let body = RecallLocalization.both(
                                "前四周你的记录分布里「\(String(dropTitle.prefix(16)))」占 \(basePct)%，近两周降至 \(recentPct)%。同期「\(String(riseTitle.prefix(16)))」的记录较多。",
                                "'\(String(dropTitle.prefix(18)))' dropped from \(basePct)% in the prior 4 weeks to \(recentPct)% recently, shifting toward '\(String(riseTitle.prefix(18)))'."
                            )
                            let question = RecallLocalization.both(
                                "这是有意切换阶段重心，还是「\(String(dropTitle.prefix(16)))」被突发事务打断了？",
                                "Was this an intentional phase shift, or was '\(String(dropTitle.prefix(18)))' interrupted?"
                            )
                            let why = RecallLocalization.both(
                                "无需预设目标：直接对比近两周与前四周本人记录分布的显著迁移（仅统计记录分布）。",
                                "Detected organically by comparing personal record distribution over the last 14 days vs the prior 28 days."
                            )
                            results.append(CognitiveSignal(
                                kind: .attentionDrift,
                                subkind: "organicFocusShift",
                                subjectKey: "organic_drift:\(dropKey)",
                                headline: RecallLocalization.both("重心迁移：\(String(dropTitle.prefix(10))) → \(String(riseTitle.prefix(10)))", "Focus shift: \(String(dropTitle.prefix(10))) → \(String(riseTitle.prefix(10)))"),
                                body: body,
                                question: question,
                                whyShown: why,
                                evidence: evidences,
                                topicIDs: [dropList.last?.topicID, riseList.last?.topicID].compactMap { $0 }.memoryUnique(),
                                topicLabels: [dropTitle, riseTitle],
                                score: 1.18 + (baseShare - recentShare) * 0.5 + stats.scoreBoost - stats.noveltyThresholdDelta,
                                inputStamp: stamp,
                                createdAt: now,
                                expiresAt: now.addingTimeInterval(14 * 86_400)
                            ))
                        }
                    }
                }
            }
        }
        return results
    }

    public static func updateMonthlySnapshots(in state: inout RecallState, now: Date = .now, calendar: Calendar = .current) {
        let context = makeContext(in: state, includeUserEntries: true)
        updateMonthlySnapshots(in: &state, context: context, now: now, calendar: calendar)
    }

    static func updateMonthlySnapshots(in state: inout RecallState, context: DetectorContext, now: Date = .now, calendar: Calendar = .current) {
        let pair = computeRollingSnapshots(in: state, context: context, now: now, calendar: calendar)
        var next: [CognitiveSnapshot] = []
        if let current = pair.current { next.append(current) }
        if let previous = pair.previous { next.append(previous) }
        state.cognition.snapshots = next
    }

    public static func snapshotDiff(in state: RecallState, now: Date = .now, calendar: Calendar = .current) -> CognitiveSnapshotDiff? {
        guard state.cognition.settings.enabled else { return nil }
        let (currentInterval, _) = rollingWindowIntervals(now: now, calendar: calendar)
        if let persistedCurrent = state.cognition.snapshots.first(where: { $0.monthKey == CognitiveSnapshot.rollingCurrentKey }),
           let persistedEnd = persistedCurrent.windowEnd,
           calendar.isDate(persistedEnd, inSameDayAs: currentInterval.end),
           !Self.hasUnmergedVariantFocuses(in: persistedCurrent) {
            let persistedPrevious = state.cognition.snapshots.first(where: { $0.monthKey == CognitiveSnapshot.rollingPreviousKey })
            return CognitiveSnapshotDiff(current: persistedCurrent, previous: persistedPrevious)
        }
        let context = makeContext(in: state, includeUserEntries: true)
        let pair = computeRollingSnapshots(in: state, context: context, now: now, calendar: calendar)
        if let current = pair.current {
            return CognitiveSnapshotDiff(current: current, previous: pair.previous)
        }
        if let fallbackCurrent = state.cognition.snapshots.first(where: { $0.monthKey == CognitiveSnapshot.rollingCurrentKey }) {
            let fallbackPrevious = state.cognition.snapshots.first(where: { $0.monthKey == CognitiveSnapshot.rollingPreviousKey })
            return CognitiveSnapshotDiff(current: fallbackCurrent, previous: fallbackPrevious)
        }
        return nil
    }

    // MARK: - C. 观念变化 (stanceShift)

    public static func detectStanceShifts(
        in state: RecallState,
        verifiedRelations: [VerifiedStanceRelation],
        now: Date,
        calendar: Calendar
    ) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: false)
        return detectStanceShifts(in: state, context: context, verifiedRelations: verifiedRelations, now: now, calendar: calendar)
    }

    static func detectStanceShifts(
        in state: RecallState,
        context: DetectorContext,
        verifiedRelations: [VerifiedStanceRelation],
        now: Date,
        calendar: Calendar
    ) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.stanceShift.rawValue] ?? SignalFeedbackStats()
        let allowedIDs = context.allowedIDs
        // 合并读取持久化核验关系与当次运行核验关系（后者覆盖同键旧值）
        let combinedRelations = state.cognition.verifiedStanceRelations + verifiedRelations
        let verifiedMap = Dictionary(
            combinedRelations.map { ("\($0.oldStanceID.uuidString)|\($0.newStanceID.uuidString)", $0.relation) },
            uniquingKeysWith: { _, latest in latest }
        )

        let activeStances = state.cognition.stances.filter { stance in
            stance.supersededBy == nil
                && !stance.evidence.isEmpty
                && stance.evidence.allSatisfy { $0.speaker == "user" && allowedIDs.contains($0.captureID) }
        }
        let grouped = Dictionary(grouping: activeStances, by: \.subjectKey)
        var results: [CognitiveSignal] = []

        for (subjectKey, group) in grouped where group.count >= 2 {
            let sorted = group.sorted {
                $0.day.sortKey == $1.day.sortKey ? $0.createdAt < $1.createdAt : $0.day.sortKey < $1.day.sortKey
            }
            guard let newStance = sorted.last else { continue }
            // 找最近一条来源不同、表述不同的旧观点
            guard let oldStance = sorted.dropLast().last(where: {
                Set($0.sourceIDs).isDisjoint(with: Set(newStance.sourceIDs))
                    && DailyKnowledgeEngine.topicKey($0.statement) != DailyKnowledgeEngine.topicKey(newStance.statement)
            }) else { continue }

            let pairKey = "\(oldStance.id.uuidString)|\(newStance.id.uuidString)"
            let relation: CognitiveSignal.StanceRelation?
            if let verified = verifiedMap[pairKey] {
                relation = (verified == .reverse || verified == .refine) ? verified : nil
            } else {
                relation = detectLocalStanceRelation(old: oldStance, new: newStance)
            }
            guard let finalRelation = relation else { continue }

            let evidences = deduplicateEvidences(oldStance.evidence.prefix(1) + newStance.evidence.prefix(1))
            guard Set(evidences.map(\.captureID)).count >= 2 else { continue }
            let stamp = inputStamp(for: evidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            let oldDay = "\(oldStance.day.month)/\(oldStance.day.day)"
            let newDay = "\(newStance.day.month)/\(newStance.day.day)"
            let shortOld = String(oldStance.statement.prefix(28))
            let shortNew = String(newStance.statement.prefix(28))
            let body = RecallLocalization.both(
                "记录里 \(oldDay) 你写「\(shortOld)」，\(newDay) 你写「\(shortNew)」。",
                "On \(oldDay) you wrote '\(shortOld)'; on \(newDay) you wrote '\(shortNew)'."
            )
            let question = RecallLocalization.both(
                "两次判断的前提一样吗？如果确实改变了想法，可以记下原因。",
                "Were the assumptions the same? If your view changed, what prompted it?"
            )
            let why = RecallLocalization.both(
                "同一主题「\(newStance.subjectLabel)」下前后两条本人判断出现\(finalRelation.title)。",
                "Two personal statements under '\(newStance.subjectLabel)' showed a \(finalRelation.title.lowercased()) shift."
            )
            let baseScore = finalRelation == .reverse ? 1.45 : 1.18
            let score = baseScore + stats.scoreBoost - stats.noveltyThresholdDelta

            results.append(CognitiveSignal(
                kind: .stanceShift,
                subjectKey: "stance:\(subjectKey):\(oldStance.id.uuidString):\(newStance.id.uuidString)",
                headline: RecallLocalization.both("关于「\(String(newStance.subjectLabel.prefix(16)))」的两次判断", "Two views on '\(String(newStance.subjectLabel.prefix(18)))'"),
                body: body,
                question: question,
                whyShown: why,
                evidence: evidences,
                stanceIDs: [oldStance.id, newStance.id],
                topicIDs: [newStance.topicID, oldStance.topicID].compactMap { $0 }.memoryUnique(),
                stanceRelation: finalRelation,
                score: score,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(30 * 86_400)
            ))
        }
        return results
    }

    public static func detectLocalStanceRelation(old: StanceSnapshot, new: StanceSnapshot) -> CognitiveSignal.StanceRelation? {
        let a = old.statement.lowercased()
        let b = new.statement.lowercased()

        guard !a.contains("?"), !a.contains("？"), !b.contains("?"), !b.contains("？"),
              DailyKnowledgeEngine.topicKey(a) != DailyKnowledgeEngine.topicKey(b) else { return nil }
        let explicitReverseMarkers = ["放弃", "不再", "改为", "改用", "推翻", "转向", "其实不需要", "原来不", "取消"]
        let polarityPairs: [([String], [String])] = [
            (["不够用", "不够", "不行", "不可行", "没法", "不能用"], ["足够", "够用", "可行", "完全可以", "能胜任"]),
            (["必须上云", "必须用云端", "只能上云", "依赖云端"], ["本地模型足够", "本地足够", "不需要上云", "纯本地", "离线即可"]),
            (["应该", "必须", "值得", "优先做"], ["不应该", "不必", "不值得", "暂不做", "放弃"]),
            (["默认开启", "自动开启"], ["默认关闭", "手动开启"])
        ]

        for (negGroup, posGroup) in polarityPairs {
            // Match longer phrases first so “不可行” never counts as “可行” too.
            func direction(_ text: String) -> Int {
                var remaining = text
                var signs = Set<Int>()
                for phrase in (negGroup + posGroup).sorted(by: { $0.count > $1.count }) where remaining.contains(phrase) {
                    signs.insert(negGroup.contains(phrase) ? -1 : 1)
                    remaining = remaining.replacingOccurrences(of: phrase, with: "")
                }
                return signs.count == 1 ? (signs.first ?? 0) : 0
            }
            if direction(a) * direction(b) == -1 {
                return .reverse
            }
        }

        let oldTerms = Set(QuestionTerms.topicTerms(old.statement))
        let newTerms = Set(QuestionTerms.topicTerms(new.statement))
        let shared = oldTerms.intersection(newTerms)
        if !shared.isEmpty && explicitReverseMarkers.contains(where: b.contains) && !explicitReverseMarkers.contains(where: a.contains) {
            return .refine
        }
        return nil
    }

    // MARK: - D. 跨领域未建立的联系 (bridge)

    public static func detectBridges(
        in state: RecallState,
        vectors: [String: ConceptVectorRecord],
        responder: (any LLMResponding)?,
        now: Date,
        calendar: Calendar
    ) async -> [CognitiveSignal] {
        let context = makeContext(in: state, vectors: vectors, includeUserEntries: false)
        let allowed = CognitionRefiner.canUseModel(in: state)
        return await detectBridges(in: state, context: context, responder: allowed ? responder : nil, now: now, calendar: calendar)
    }

    static func detectBridges(
        in state: RecallState,
        context: DetectorContext,
        responder: (any LLMResponding)?,
        now: Date,
        calendar: Calendar
    ) async -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.bridge.rawValue] ?? SignalFeedbackStats()
        let allowedIDs = context.allowedIDs
        let centeredVectors = context.centeredVectors
        let shownPairs = Set(state.cognition.shownBridgeKeys)

        let cutoffDate = now.addingTimeInterval(-180 * 86_400)
        let pool = state.cognition.concepts.filter { concept in
            concept.lastSeen.date >= cutoffDate
                && concept.evidence.contains(where: { allowedIDs.contains($0.captureID) })
        }
        let newest = pool.sorted { $0.lastSeen.sortKey > $1.lastSeen.sortKey }
        let recent = now.addingTimeInterval(-14 * 86_400)
        let archive = newest.filter { $0.lastSeen.date < recent }
        guard newest.contains(where: { $0.lastSeen.date >= recent }) else { return [] }
        let activeConcepts = Array(newest.filter { $0.lastSeen.date >= recent }.prefix(60)) + Array(archive.prefix(120))
        guard activeConcepts.count >= 2 else { return [] }

        // 建立同日同账本共现集合，排除已经共同出现过的概念对
        var cooccurredConceptPairs = Set<String>()
        for summary in state.dailySummaries {
            let summaryCaptureIDs = Set(summary.sourceCaptureIDs)
            let dayConcepts = activeConcepts.filter { !Set($0.sourceIDs).isDisjoint(with: summaryCaptureIDs) }
            if dayConcepts.count >= 2 {
                for i in 0..<(dayConcepts.count - 1) {
                    for j in (i + 1)..<dayConcepts.count {
                        let pair = [dayConcepts[i].id, dayConcepts[j].id].sorted().joined(separator: "|")
                        cooccurredConceptPairs.insert(pair)
                    }
                }
            }
        }

        let effectiveThreshold = min(0.94, max(0.65,
            state.cognition.settings.bridgeSimilarityThreshold
                + stats.noveltyThresholdDelta
                - min(0.06, Double(stats.helpfulCount) * 0.015)
        ))

        struct CandidatePair {
            var left: ConceptNode
            var right: ConceptNode
            var similarity: Double
            var rankScore: Double
            var pairKey: String
        }
        func newestEvidence(_ concept: ConceptNode) -> MemoryEvidence? {
            concept.evidence.filter { allowedIDs.contains($0.captureID) }.max {
                ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt)
            }
        }
        var bestPair: CandidatePair?

        for i in 0..<(activeConcepts.count - 1) {
            for j in (i + 1)..<activeConcepts.count {
                let a = activeConcepts[i]
                let b = activeConcepts[j]
                guard DailyKnowledgeEngine.topicKey(a.label) != DailyKnowledgeEngine.topicKey(b.label) else { continue }
                guard Set(a.topicIDs).isDisjoint(with: Set(b.topicIDs)) else { continue }
                guard Set(a.sourceIDs).isDisjoint(with: Set(b.sourceIDs)) else { continue }

                let crossProject = !a.projectIDs.isEmpty && !b.projectIDs.isEmpty && Set(a.projectIDs).isDisjoint(with: Set(b.projectIDs))
                let crossCategory = !a.categories.isEmpty && !b.categories.isEmpty && Set(a.categories).isDisjoint(with: Set(b.categories))
                let separated = abs(a.lastSeen.date.timeIntervalSince(b.lastSeen.date)) >= 30 * 86_400
                guard max(a.lastSeen.date, b.lastSeen.date) >= recent,
                      crossProject || crossCategory || (separated && !a.topicIDs.isEmpty && !b.topicIDs.isEmpty) else { continue }

                let pairKey = [a.id, b.id].sorted().joined(separator: "|")
                guard !cooccurredConceptPairs.contains(pairKey) else { continue }
                let pairHash = CognitionHash.sha256("bridge:" + pairKey)
                guard !shownPairs.contains(pairHash), !state.cognition.isSuppressed(subjectKey: "bridge:" + pairKey) else { continue }

                let sim = ConceptEmbeddingEngine.shared.similarity(between: a, and: b, storedVectors: centeredVectors)
                guard sim >= effectiveThreshold else { continue }

                let daysA = max(0, now.timeIntervalSince(a.lastSeen.date) / 86_400)
                let daysB = max(0, now.timeIntervalSince(b.lastSeen.date) / 86_400)
                let recency = max(0.5, 1.0 - (daysA + daysB) / 120.0)
                let rank = sim * recency + stats.scoreBoost + (separated ? 0.2 : 0)
                if bestPair == nil || rank > bestPair!.rankScore {
                    guard let first = newestEvidence(a), let second = newestEvidence(b) else { continue }
                    let combination = [first, second].map { ThinkingEvidence.key($0) }.sorted().joined(separator: "|")
                    guard !state.cognition.isSuppressed(subjectKey: "unrelated|" + combination) else { continue }
                    bestPair = CandidatePair(left: a, right: b, similarity: sim, rankScore: rank, pairKey: "bridge:" + pairKey)
                }
            }
        }

        guard let winner = bestPair,
              let leftEv = newestEvidence(winner.left),
              let rightEv = newestEvidence(winner.right) else {
            return []
        }

        var evidences = [leftEv, rightEv]
        let days = Set(evidences.map { LocalDay($0.eventAt ?? $0.recordedAt) })
        if days.count < 2,
           let altRight = winner.right.evidence.first(where: {
               allowedIDs.contains($0.captureID) && LocalDay($0.eventAt ?? $0.recordedAt) != LocalDay(leftEv.eventAt ?? leftEv.recordedAt)
           }) {
            evidences = [leftEv, altRight]
        }
        guard Set(evidences.map { LocalDay($0.eventAt ?? $0.recordedAt) }).count >= 2 else { return [] }
        let stamp = inputStamp(for: evidences.map(\.captureID), using: context)
        guard !stamp.isEmpty else { return [] }

        var headline = RecallLocalization.both(
            "「\(String(winner.left.label.prefix(12)))」与「\(String(winner.right.label.prefix(12)))」",
            "'\(String(winner.left.label.prefix(14)))' & '\(String(winner.right.label.prefix(14)))'"
        )
        let leftDate = LocalDay(leftEv.eventAt ?? leftEv.recordedAt, timeZone: calendar.timeZone)
        let rightDate = LocalDay(evidences[1].eventAt ?? evidences[1].recordedAt, timeZone: calendar.timeZone)
        let leftDay = "\(leftDate.year)/\(leftDate.month)/\(leftDate.day)"
        let rightDay = "\(rightDate.year)/\(rightDate.month)/\(rightDate.day)"
        var body = RecallLocalization.both(
            "记录里 \(leftDay) 的「\(winner.left.label)」与 \(rightDay) 的「\(winner.right.label)」来自不同主题，可能存在联系（相似度 \(Int((winner.similarity * 100).rounded()))%）。",
            "Records on \(leftDay) ('\(winner.left.label)') and \(rightDay) ('\(winner.right.label)') span distinct topics with \(Int((winner.similarity * 100).rounded()))% concept similarity."
        )
        var question = RecallLocalization.both(
            "其中一边的做法或经验，能不能迁移到另一边当前遇到的问题上？",
            "Could an approach from one side transfer to what you're tackling on the other?"
        )

        if let responder {
            if let refined = try? await CognitionRefiner.refineBridgeHypothesis(
                leftConcept: winner.left,
                leftQuote: leftEv.quote,
                rightConcept: winner.right,
                rightQuote: evidences[1].quote,
                responder: responder
            ) {
                headline = refined.headline
                body = refined.body
                question = refined.question
            }
        }

        let why = RecallLocalization.both(
            "两个概念跨项目、类别或时间出现，未在同一份回顾中共现，语义相似度达 \(Int((winner.similarity * 100).rounded()))%。",
            "Concepts from distinct contexts reached \(Int((winner.similarity * 100).rounded()))% similarity."
        )

        return [CognitiveSignal(
            kind: .bridge,
            subjectKey: winner.pairKey,
            headline: headline,
            body: body,
            question: question,
            whyShown: why,
            evidence: evidences,
            conceptIDs: [winner.left.id, winner.right.id],
            topicIDs: (winner.left.topicIDs + winner.right.topicIDs).memoryUnique(),
            score: max(0.85, winner.rankScore),
            inputStamp: stamp,
            createdAt: now,
            expiresAt: now.addingTimeInterval(21 * 86_400)
        )]
    }

    // MARK: - E. 值得检验的问题 (untestedAssumption)

    public static func detectUntestedAssumptions(
        in state: RecallState,
        verifiedDecisionAlternatives: [UUID: Bool],
        now: Date,
        calendar: Calendar
    ) -> [CognitiveSignal] {
        let context = makeContext(in: state, includeUserEntries: true)
        return detectUntestedAssumptions(
            in: state,
            context: context,
            verifiedDecisionAlternatives: verifiedDecisionAlternatives,
            now: now,
            calendar: calendar
        )
    }

    static func detectUntestedAssumptions(
        in state: RecallState,
        context: DetectorContext,
        verifiedDecisionAlternatives: [UUID: Bool],
        now: Date,
        calendar: Calendar
    ) -> [CognitiveSignal] {
        let stats = state.cognition.feedbackStats[CognitiveSignal.Kind.untestedAssumption.rawValue] ?? SignalFeedbackStats()
        let allowedRecords = context.allowedRecords
        let allUserEntries = context.userEntries
        var results: [CognitiveSignal] = []

        // 1. 未检验的假设：超过 14 天，相关主题已有后续进展，但未见证实或证伪记录
        for stance in state.cognition.stances where stance.kind == .assumption && stance.reviewSourceID == nil && stance.verifiedAt == nil && stance.supersededBy == nil {
            let ageDays = max(0, calendar.dateComponents([.day], from: stance.day.date, to: now).day ?? 0)
            guard ageDays >= 14,
                  let stanceEv = stance.evidence.first(where: { $0.speaker == "user" && allowedRecords[$0.captureID] != nil }) else {
                continue
            }
            let laterProgress = allUserEntries.filter { entry in
                guard entry.day > stance.day.date.addingTimeInterval(86_400),
                      entry.evidence.captureID != stanceEv.captureID else { return false }
                if let tid = stance.topicID, entry.topicID == tid { return true }
                return DailyKnowledgeEngine.topicKey(entry.topicTitle ?? "") == DailyKnowledgeEngine.topicKey(stance.subjectLabel)
            }
            guard let latestProgress = laterProgress.last else { continue }

            let evidences = [stanceEv, latestProgress.evidence]
            let stamp = inputStamp(for: evidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            let dayStr = "\(stance.day.month)/\(stance.day.day)"
            let shortStmt = String(stance.statement.prefix(30))
            let body = RecallLocalization.both(
                "记录里你在 \(dayStr) 假设「\(shortStmt)」，此后该主题已有 \(laterProgress.count) 条进展，尚未见到验证记录。",
                "On \(dayStr) you assumed '\(shortStmt)'; the topic has \(laterProgress.count) later updates with no verification note."
            )
            let question = RecallLocalization.both(
                "后来实际验证过这个前提吗？结果是否符合当时的预期？",
                "Have you validated this assumption since then?"
            )
            let why = RecallLocalization.both(
                "该假设已满 \(ageDays) 天，主题继续推进了 \(laterProgress.count) 次但未记录验证结果。",
                "Assumption is \(ageDays) days old with \(laterProgress.count) subsequent topic updates and no verification."
            )

            results.append(CognitiveSignal(
                kind: .untestedAssumption,
                subkind: "expiredAssumption",
                subjectKey: "assumption:\(stance.id.uuidString)",
                headline: RecallLocalization.both("待验证的前提：\(String(stance.subjectLabel.prefix(16)))", "Unverified assumption: \(String(stance.subjectLabel.prefix(18)))"),
                body: body,
                question: question,
                whyShown: why,
                evidence: evidences,
                stanceIDs: [stance.id],
                topicIDs: stance.topicID.map { [$0] } ?? [],
                score: 1.05 + stats.scoreBoost - stats.noveltyThresholdDelta,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(21 * 86_400)
            ))
        }

        // 2. 决策未见备选方案（低频：最多 1 条，要求已开启模型核验或该主题有多日讨论仍无对比词）
        var emittedNoAlt = false
        for stance in state.cognition.stances where stance.kind == .decision && stance.reviewSourceID == nil && !stance.hasAlternatives && stance.supersededBy == nil {
            guard !emittedNoAlt else { break }
            let modelConfirmedNoAlt = (verifiedDecisionAlternatives[stance.id] == false) || (stance.alternativesVerifiedByModel == false)
            guard modelConfirmedNoAlt || state.cognition.settings.modelRefinement == false else { continue }
            guard let stanceEv = stance.evidence.first(where: { $0.speaker == "user" && allowedRecords[$0.captureID] != nil }) else { continue }
            let siblingEntries = allUserEntries.filter { entry in
                entry.evidence.captureID != stanceEv.captureID
                    && LocalDay(entry.day) != stance.day
                    && ((stance.topicID != nil && entry.topicID == stance.topicID)
                        || DailyKnowledgeEngine.topicKey(entry.topicTitle ?? "") == DailyKnowledgeEngine.topicKey(stance.subjectLabel))
            }
            guard modelConfirmedNoAlt || siblingEntries.count >= 2,
                  let secondEv = siblingEntries.last?.evidence else { continue }

            let allText = (siblingEntries.map { $0.evidence.quote } + [stance.statement]).joined(separator: " ")
            if ["对比", "备选", "方案", "权衡", "还是", "vs"].contains(where: { allText.localizedCaseInsensitiveContains($0) }) {
                continue
            }

            let evidences = [stanceEv, secondEv]
            let stamp = inputStamp(for: evidences.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }
            emittedNoAlt = true

            let dayStr = "\(stance.day.month)/\(stance.day.day)"
            let body = RecallLocalization.both(
                "记录里你在 \(dayStr) 决定「\(String(stance.statement.prefix(28)))」，关联的 \(siblingEntries.count + 1) 条记录里没有提到备选方案。",
                "On \(dayStr) you decided '\(String(stance.statement.prefix(28)))' with no alternatives noted across \(siblingEntries.count + 1) records."
            )
            results.append(CognitiveSignal(
                kind: .untestedAssumption,
                subkind: "noAlternatives",
                subjectKey: "decision_alt:\(stance.id.uuidString)",
                headline: RecallLocalization.both("决策备选回顾：\(String(stance.subjectLabel.prefix(14)))", "Alternatives check: \(String(stance.subjectLabel.prefix(16)))"),
                body: body,
                question: RecallLocalization.both("如果这个决定受阻，你最可能选的备选做法是什么？", "If this decision hits a wall, what would be your fallback option?"),
                whyShown: RecallLocalization.both("该决定关联的多日记录里未见备选方案或对比条件。", "No alternative options appeared across related records."),
                evidence: evidences,
                stanceIDs: [stance.id],
                topicIDs: stance.topicID.map { [$0] } ?? [],
                score: 0.92 + stats.scoreBoost - stats.noveltyThresholdDelta,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(21 * 86_400)
            ))
        }

        // 3. 单一来源：某条问题线 >= 3 条独立来源、跨 >= 2 天，但全部来自同一个外部应用 Bundle
        for thread in state.cognition.threads where thread.isActiveOpen(at: now) && thread.origin != .recurringBlocker {
            let userEvs = thread.evidence.filter { $0.speaker == "user" && allowedRecords[$0.captureID] != nil }
            let uniqueCaptures = Set(userEvs.map(\.captureID))
            guard uniqueCaptures.count >= 3, thread.mentionDays.count >= 2 else { continue }
            let bundles = Set(uniqueCaptures.compactMap { allowedRecords[$0]?.sourceBundleIdentifier }.filter { !$0.isEmpty })
            guard bundles.count == 1, let onlyBundle = bundles.first, onlyBundle != "im.recall.app" else { continue }

            let appName = uniqueCaptures.compactMap { allowedRecords[$0]?.sourceAppName }.first ?? onlyBundle
            let selected = selectDistinctDayEvidences(userEvs, limit: 3)
            guard Set(selected.map(\.captureID)).count >= 2 else { continue }
            let stamp = inputStamp(for: selected.map(\.captureID), using: context)
            guard !stamp.isEmpty else { continue }

            let body = RecallLocalization.both(
                "记录里「\(String(thread.question.prefix(22)))」在 \(thread.mentionDays.count) 天被提到 \(uniqueCaptures.count) 次，全部来自「\(appName)」单一来源。",
                "In your records, '\(String(thread.question.prefix(24)))' appeared \(uniqueCaptures.count) times over \(thread.mentionDays.count) days, all within '\(appName)'."
            )
            results.append(CognitiveSignal(
                kind: .untestedAssumption,
                subkind: "singleSource",
                subjectKey: "single_source:\(thread.id.uuidString)",
                headline: RecallLocalization.both("单一来源提醒：\(String(thread.question.prefix(16)))", "Single-source question"),
                body: body,
                question: RecallLocalization.both("要不要换一份外部资料或不同场景核对一下这个问题？", "Would checking another source or context give a fuller picture?"),
                whyShown: RecallLocalization.both("该问题线的 \(uniqueCaptures.count) 条来源全部集中在同一个应用（\(appName)）。", "All \(uniqueCaptures.count) records for this question came from a single app (\(appName))."),
                evidence: selected,
                threadIDs: [thread.id],
                topicIDs: thread.topicIDs,
                score: 0.90 + stats.scoreBoost - stats.noveltyThresholdDelta,
                inputStamp: stamp,
                createdAt: now,
                expiresAt: now.addingTimeInterval(21 * 86_400)
            ))
        }

        return results
    }

    // MARK: - F. 重新进入简报 & 周期回顾认知栏目（100% 本地）

    public static func buildReentryBrief(
        for topicUUID: UUID,
        idleDays: Int,
        in state: RecallState,
        vectors: [String: ConceptVectorRecord] = [:],
        now: Date = .now
    ) -> ReentryBrief? {
        guard state.cognition.settings.enabled,
              let topic = state.topicRegistry.topic(id: topicUUID) else { return nil }
        let allowedRecords = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        let validIDs = Set(allowedRecords.keys)
        let file = MatterMemoryEngine().files(in: state).first {
            state.topicRegistry.resolvedTopic(for: $0)?.id == topicUUID &&
                !$0.evidenceIDs.isEmpty && $0.evidenceIDs.allSatisfy(validIDs.contains)
        }
        let lastSummary = file.map { file in
            TopicText.summary(file, reading: TopicReading(file: file, review: state.topicReviews.first { $0.id == file.id }))
        } ?? ""

        let openThreads = state.cognition.threads.filter {
            $0.isActiveOpen(at: now) && $0.topicIDs.contains(topicUUID)
                && !$0.evidence.isEmpty && $0.evidence.allSatisfy { $0.speaker == "user" && validIDs.contains($0.captureID) }
        }
        let priorStances = state.cognition.stances
            .filter {
                $0.supersededBy == nil
                    && ($0.topicID == topicUUID || $0.subjectKey == "topic:\(topicUUID.uuidString)")
                    && !$0.evidence.isEmpty && $0.evidence.allSatisfy { $0.speaker == "user" && validIDs.contains($0.captureID) }
            }
            .sorted { $0.day.sortKey > $1.day.sortKey }

        // Connections are computed against the selected file in the dossier, never by product name.
        var sourceIDs = Set(file?.evidenceIDs ?? [])
        for t in openThreads { sourceIDs.formUnion(t.sourceIDs.filter { allowedRecords[$0] != nil }) }
        for s in priorStances.prefix(3) { sourceIDs.formUnion(s.sourceIDs.filter { allowedRecords[$0] != nil }) }

        guard file != nil || !openThreads.isEmpty || !priorStances.isEmpty else { return nil }
        return ReentryBrief(
            topicID: topicUUID,
            topicTitle: topic.title,
            idleDays: idleDays,
            lastStoppedSummary: lastSummary,
            lastStoppedDate: file?.latest.date,
            openThreads: Array(openThreads.prefix(3)),
            priorStances: Array(priorStances.prefix(3)),
            relatedTopicTitle: nil,
            relatedTopicID: nil,
            relatedReason: nil,
            sourceIDs: Array(sourceIDs).sorted { $0.uuidString < $1.uuidString }
        )
    }

    public struct PeriodCognitionEntry: Equatable, Identifiable, Sendable {
        public var id: UUID
        public var kindTitle: String
        public var headline: String
        public var body: String
        public var question: String
        public var sourceIDs: [UUID]
    }

    /// 周期回顾的「认知变化与下周值得想的事」栏目，100% 本地从有效信号拼装，不发起模型调用。
    public static func periodReviewEntries(
        for period: ReviewPeriod,
        scope: ReviewScope,
        in state: RecallState,
        now: Date = .now
    ) -> [PeriodCognitionEntry] {
        guard state.cognition.settings.enabled else { return [] }
        let allowedIDs = Set(EvidenceAccess.records(state).map(\.id))
        let scopedUUIDs: Set<UUID>? = scope.useSelectedTopics
            ? Set(scope.topicIDs.compactMap { raw in
                let trimmed = raw.hasPrefix("topic:") ? String(raw.dropFirst(6)) : raw
                return UUID(uuidString: trimmed)
            })
            : nil

        let matching = state.cognition.signals.filter { signal in
            guard signal.kind != .reentryBrief, signal.kind != .principleCandidate,
                  ThinkingDigest.quality(signal, now: now) >= ThinkingDigest.threshold,
                  Set(signal.sourceIDs).isSubset(of: allowedIDs),
                  signal.isVisible(at: now) || (signal.state == .answered && period.contains(signal.createdAt)) else {
                return false
            }
            if let scopedUUIDs, !scopedUUIDs.isEmpty {
                guard !Set(signal.topicIDs).isDisjoint(with: scopedUUIDs) else { return false }
            }
            let hasEvidenceInPeriod = signal.evidence.contains { period.contains($0.eventAt ?? $0.recordedAt) }
            return hasEvidenceInPeriod || period.contains(signal.createdAt)
        }.sorted { $0.score > $1.score }

        return matching.prefix(3).map { sig in
            PeriodCognitionEntry(
                id: sig.id,
                kindTitle: sig.kind.title,
                headline: sig.headline,
                body: sig.body,
                question: sig.reflection.prompt,
                sourceIDs: sig.sourceIDs
            )
        }
    }

    /// 写入当下的纯本地毫秒级认知回响：仅在认知层启用未暂停且记录为用户明确输入时运行，
    /// 不调模型、不发通知、不占打扰预算；源记录被删除或排除后不会命中。
    public static func instantEcho(
        for record: CaptureRecord,
        in state: RecallState,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> CognitionEcho? {
        guard state.cognition.settings.isRunningAllowed,
              record.textOrigin == .userInput else {
            return nil
        }
        let allowedIDs = Set(EvidenceAccess.records(state).map(\.id))
        guard allowedIDs.contains(record.id) else { return nil }

        let rawText = (record.manualMatter?.detail ?? record.ocrText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawText.count >= 4,
              !CognitionExtractor.containsPromptInjection(rawText) else {
            return nil
        }

        let topicTitle = (record.manualMatter?.title ?? record.windowTitle)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTopic = topicTitle.flatMap { $0.isEmpty ? nil : state.topicRegistry.topic(forName: $0) }
        let recordDate = record.manualMatter?.eventAt ?? record.createdAt
        let recordDay = LocalDay(recordDate, timeZone: calendar.timeZone)
        let recordStartOfDay = calendar.startOfDay(for: recordDate)
        let recordTerms = Set(QuestionTerms.topicTerms((topicTitle ?? "") + " " + rawText))

        let candidateStance = StanceSnapshot(
            subjectKey: resolvedTopic.map { "topic:\($0.id.uuidString)" }
                ?? "concept:\(DailyKnowledgeEngine.topicKey(topicTitle ?? rawText))",
            subjectLabel: resolvedTopic?.title ?? topicTitle ?? "",
            topicID: resolvedTopic?.id,
            statement: rawText,
            kind: .judgment,
            day: recordDay,
            evidence: [],
            createdAt: recordDate
        )

        let assumptionContrastMarkers = [
            "验证", "证实", "实测", "推翻", "并非", "并不是", "并不会", "不会",
            "很少", "没法", "没有", "其实不", "相反", "结果发现", "数据证明", "测试表明",
            "并不", "不每天", "不再"
        ]

        // 1. 优先比对同主题下 >= 7 天前的历史判断或未验证假设
        let sortedStances = state.cognition.stances.sorted {
            $0.day.sortKey == $1.day.sortKey ? $0.createdAt > $1.createdAt : $0.day.sortKey > $1.day.sortKey
        }
        for stance in sortedStances {
            guard stance.supersededBy == nil,
                  !stance.evidence.isEmpty,
                  !stance.sourceIDs.contains(record.id),
                  Set(stance.sourceIDs).isSubset(of: allowedIDs) else {
                continue
            }
            let ageDays = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: stance.day.date),
                to: recordStartOfDay
            ).day ?? 0
            guard ageDays >= 7 else { continue }

            let sameTopic: Bool = {
                if let tid = resolvedTopic?.id, stance.topicID == tid { return true }
                if let title = topicTitle, !title.isEmpty,
                   DailyKnowledgeEngine.topicKey(stance.subjectLabel) == DailyKnowledgeEngine.topicKey(title) {
                    return true
                }
                let stanceTerms = Set(QuestionTerms.topicTerms(stance.subjectLabel + " " + stance.statement))
                return stanceTerms.intersection(recordTerms).count >= 2
            }()
            guard sameTopic else { continue }

            let localRelation = detectLocalStanceRelation(old: stance, new: candidateStance)
            let hitsRelation = (localRelation == .reverse || localRelation == .refine)
            let hitsUntestedAssumption = stance.kind == .assumption
                && stance.verifiedAt == nil
                && assumptionContrastMarkers.contains { rawText.localizedCaseInsensitiveContains($0) }

            guard hitsRelation || hitsUntestedAssumption else { continue }

            let dayStr = "\(stance.day.month)/\(stance.day.day)"
            let shortStmt = String(stance.statement.prefix(32))
            let message: String
            let actionTitle: String
            if stance.kind == .assumption {
                message = RecallLocalization.both(
                    "已保存。记录里你在 \(dayStr) 曾假设「\(shortStmt)」，这条新进展是否已验证该前提？",
                    "Saved. On \(dayStr) you assumed '\(shortStmt)'. Does this update verify that assumption?"
                )
                actionTitle = RecallLocalization.both("标记已验证", "Mark verified")
            } else {
                message = RecallLocalization.both(
                    "已保存。记录里你在 \(dayStr) 曾判断「\(shortStmt)」，是否将旧判断标记为已更新？",
                    "Saved. On \(dayStr) you judged '\(shortStmt)'. Mark the earlier stance as updated?"
                )
                actionTitle = RecallLocalization.both("标记已更新", "Mark updated")
            }
            return CognitionEcho(
                kind: .priorStanceContrast(stance),
                triggerRecordID: record.id,
                message: message,
                actionTitle: actionTitle,
                sourceIDs: stance.sourceIDs + [record.id]
            )
        }

        // 2. 其次比对 open 且跨度/悬置 >= 7 天的未决问题线
        let sortedThreads = state.cognition.threads.sorted {
            ($0.lastMentionDate ?? $0.updatedAt) > ($1.lastMentionDate ?? $1.updatedAt)
        }
        for thread in sortedThreads {
            guard thread.origin != .recurringBlocker,
                  thread.isActiveOpen(at: now),
                  !thread.evidence.isEmpty,
                  !thread.sourceIDs.contains(record.id),
                  Set(thread.sourceIDs).isSubset(of: allowedIDs) else {
                continue
            }
            let firstAgeDays: Int = {
                guard let first = thread.mentionDays.first?.date else { return 0 }
                return max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: first), to: recordStartOfDay).day ?? 0)
            }()
            let effectiveSpan = max(thread.daySpan(calendar: calendar), firstAgeDays)
            guard effectiveSpan >= 7 else { continue }

            let threadTerms = Set(QuestionTerms.topicTerms(thread.question))
            let overlap = threadTerms.intersection(recordTerms).count
            let sameTopic = resolvedTopic.map { thread.topicIDs.contains($0.id) } ?? false
            guard (sameTopic && overlap >= 1) || overlap >= 2 else { continue }

            let shortQ = String(thread.question.prefix(32))
            let message = RecallLocalization.both(
                "已保存。这与你已悬置 \(effectiveSpan) 天的未决问题「\(shortQ)」相关，是否顺手标记已有结论？",
                "Saved. This relates to your open question '\(shortQ)' (\(effectiveSpan)d old). Mark it answered?"
            )
            return CognitionEcho(
                kind: .relatedOpenQuestion(thread),
                triggerRecordID: record.id,
                message: message,
                actionTitle: RecallLocalization.both("标记已有结论", "Mark answered"),
                sourceIDs: thread.sourceIDs + [record.id]
            )
        }

        return nil
    }

    /// 主动思考台实时本地历史对照：100% 本地毫秒级检索，不调模型、不发网络请求。
    /// 当用户写下正在纠结的想法或判断时，立刻摊开：① 相关的「关于我」原则/目标；② 关联主题停在哪；③ 相关历史原话、未决问题与过往判断。
    public static func buildReflectionContext(
        for draft: String,
        in state: RecallState,
        now: Date = .now
    ) -> ThoughtReflectionContext {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return ThoughtReflectionContext(query: trimmed) }

        let context = makeContext(in: state, includeUserEntries: true)
        let allowedIDs = context.allowedIDs
        let queryTerms = Set(QuestionTerms.topicTerms(trimmed))
        let lowerQuery = trimmed.lowercased()

        func relevanceScore(for text: String) -> Int {
            let terms = Set(QuestionTerms.topicTerms(text))
            var score = queryTerms.intersection(terms).count * 2
            if !lowerQuery.isEmpty && text.lowercased().contains(lowerQuery) {
                score += 4
            } else {
                for term in queryTerms where term.count >= 2 && text.lowercased().contains(term.lowercased()) {
                    score += 1
                }
            }
            return score
        }

        // 1. 匹配「关于我」中有效的原则、边界、偏好与目标（directive 来源不在 EvidenceAccess 普通记录里，按 AboutMeLexicon 同口径校验未删除且未排除）
        let invalidCorrectionIDs = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excludedBundles = state.privacy.excludedBundleIdentifiers
        let allowedClaimSourceIDs = Set(state.captures.lazy.filter {
            !invalidCorrectionIDs.contains($0.id) && !excludedBundles.contains($0.sourceBundleIdentifier ?? "")
        }.map(\.id))
        let activePersonalClaims = state.memoryKnowledge.claims.filter {
            $0.kind.isPersonal
                && $0.usable(at: now)
                && state.memoryKnowledgeSettings.references($0)
                && ($0.sourceIDs.isEmpty || Set($0.sourceIDs).isSubset(of: allowedClaimSourceIDs))
        }
        let scoredClaims = activePersonalClaims.compactMap { claim -> (MemoryClaim, Int)? in
            let s = relevanceScore(for: claim.content)
            return s > 0 ? (claim, s) : nil
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.updatedAt > rhs.0.updatedAt : lhs.1 > rhs.1
        }
        let matchingPrinciples = Array(scoredClaims.prefix(4).map(\.0))

        // 2. 匹配关联主题及其最新停止点
        var topicAnchors: [(ThoughtReflectionContext.TopicAnchor, Int)] = []
        for topic in state.topicRegistry.topics where !topic.isProject {
            let topicRows = context.userEntries.filter {
                $0.topicID == topic.id || DailyKnowledgeEngine.topicKey($0.topicTitle ?? "") == DailyKnowledgeEngine.topicKey(topic.title)
            }
            let latestRow = topicRows.last
            let combinedParts: [String] = [
                topic.title,
                topic.aliases.joined(separator: " "),
                latestRow?.title ?? "",
                latestRow?.detail ?? ""
            ]
            let combined = combinedParts.joined(separator: " ")
            let s = relevanceScore(for: combined)
            guard s >= 2 else { continue }
            let summaryText = latestRow.map {
                let d = $0.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                return d.isEmpty ? $0.title : "\($0.title)：\(String(d.prefix(70)))"
            } ?? RecallLocalization.both("暂无近期整理条目", "No recent organized entry")
            let statusLabel: String = {
                switch topic.lifecycle {
                case .done: return RecallLocalization.both("已做完", "Done")
                case .archived: return RecallLocalization.both("已归档", "Archived")
                case .dormant: return RecallLocalization.both("已暂停", "Paused")
                case .active:
                    let st = latestRow?.status.lowercased() ?? ""
                    if ["blocked", "受阻", "卡住"].contains(st) { return RecallLocalization.both("卡住了", "Blocked") }
                    return RecallLocalization.both("推进中", "Active")
                }
            }()
            topicAnchors.append((
                ThoughtReflectionContext.TopicAnchor(
                    id: topic.id,
                    title: topic.title,
                    lastSummary: summaryText,
                    lastDate: latestRow?.day ?? topic.lastEventAt,
                    statusLabel: statusLabel
                ),
                s
            ))
        }
        let relatedTopics = topicAnchors
            .sorted { $0.1 == $1.1 ? ($0.0.lastDate ?? .distantPast) > ($1.0.lastDate ?? .distantPast) : $0.1 > $1.1 }
            .prefix(3)
            .map(\.0)

        // 3. 匹配相关未决问题线与历史判断/原则快照
        let relatedThreads = state.cognition.threads
            .filter { thread in
                thread.origin != .recurringBlocker
                    && thread.isActiveOpen(at: now)
                    && Set(thread.sourceIDs).isSubset(of: allowedIDs)
            }
            .compactMap { thread -> (CognitiveThread, Int)? in
                let s = relevanceScore(for: thread.question + " " + thread.evidence.map(\.quote).joined(separator: " "))
                return s >= 2 ? (thread, s) : nil
            }
            .sorted { $0.1 > $1.1 }
            .prefix(3)
            .map(\.0)

        let relatedStances = state.cognition.stances
            .filter { stance in
                stance.supersededBy == nil
                    && !stance.evidence.isEmpty
                    && Set(stance.sourceIDs).isSubset(of: allowedIDs)
            }
            .compactMap { stance -> (StanceSnapshot, Int)? in
                let s = relevanceScore(for: stance.subjectLabel + " " + stance.statement)
                return s >= 2 ? (stance, s) : nil
            }
            .sorted { $0.1 == $1.1 ? $0.0.day.sortKey > $1.0.day.sortKey : $0.1 > $1.1 }
            .prefix(4)
            .map(\.0)

        // 4. 匹配历史本人原话依据（排除 UI 噪音碎片）
        var seenCaptures = Set<UUID>()
        let scoredRows = context.userEntries
            .filter { !CognitionExtractor.isNoiseOrFragmentQuote($0.evidence.quote) }
            .compactMap { row -> (ThoughtReflectionContext.HistoricalHit, Int)? in
                let s = relevanceScore(for: (row.topicTitle ?? "") + " " + row.title + " " + row.evidence.quote)
                guard s >= 2 else { return nil }
                let reason = row.topicTitle.map { RecallLocalization.both("来自主题「\($0)」", "From topic '\($0)'") }
                    ?? RecallLocalization.both("历史相关原话", "Related past note")
                return (
                    ThoughtReflectionContext.HistoricalHit(
                        topicTitle: row.topicTitle,
                        evidence: row.evidence,
                        matchReason: reason
                    ),
                    s
                )
            }
            .sorted { $0.1 == $1.1 ? ($0.0.evidence.eventAt ?? $0.0.evidence.recordedAt) > ($1.0.evidence.eventAt ?? $1.0.evidence.recordedAt) : $0.1 > $1.1 }

        var relatedEvidences: [ThoughtReflectionContext.HistoricalHit] = []
        for (hit, _) in scoredRows {
            if seenCaptures.insert(hit.evidence.captureID).inserted {
                relatedEvidences.append(hit)
                if relatedEvidences.count >= 5 { break }
            }
        }

        return ThoughtReflectionContext(
            query: trimmed,
            matchingPrinciples: matchingPrinciples,
            relatedTopics: Array(relatedTopics),
            relatedThreads: Array(relatedThreads),
            relatedStances: Array(relatedStances),
            relatedEvidences: relatedEvidences
        )
    }

    /// 数据稀疏提示：不硬凑信号，给出预计还需记录的天数。
    public static func sparseDataReadiness(in state: RecallState, now: Date = .now, calendar: Calendar = .current) -> (isReady: Bool, recordedDays: Int, estimatedDaysRemaining: Int) {
        let allowedIDs = Set(EvidenceAccess.records(state).map(\.id))
        let reviewedDays = Set(state.dailySummaries.filter {
            !Set($0.sourceCaptureIDs).isDisjoint(with: allowedIDs)
        }.map { calendar.startOfDay(for: $0.day) })
        let count = reviewedDays.count
        if count >= 3 || !state.cognition.signals.filter({ $0.isVisible(at: now) }).isEmpty {
            return (true, count, 0)
        }
        return (false, count, max(1, 3 - count))
    }

    // MARK: - Private Helpers

    struct UserEntryRow {
        var summaryID: UUID
        var day: Date
        var topicID: UUID?
        var topicTitle: String?
        var category: String?
        var title: String
        var detail: String
        var status: String
        var evidence: MemoryEvidence
    }

    private static func collectUserLedgerEntries(
        in state: RecallState,
        allowedRecords: [UUID: CaptureRecord],
        sourceVersions: [UUID: String]
    ) -> [UserEntryRow] {
        var rows: [UserEntryRow] = []
        let privacy = PrivacyEngine()
        for summary in state.dailySummaries {
            if !summary.ledger.isEmpty {
                for entry in summary.ledger where entry.ownedByUser && [.matter, .preference, .agreement].contains(entry.kind) {
                    guard let quote = entry.quotes.first(where: {
                        $0.speaker == "user"
                            && !$0.sourceIDs.isEmpty && $0.sourceIDs.allSatisfy { allowedRecords[$0] != nil }
                            && ThinkingEvidence.acceptable($0.text)
                    }),
                          let cid = quote.sourceIDs.first(where: { id in
                              guard let source = allowedRecords[id], entry.evidenceIDs.contains(id) else { return false }
                              return ThinkingEvidence.owns(quote.text, record: source)
                          }),
                          let record = allowedRecords[cid] else { continue }
                    let resolvedTopic = entry.topicID.flatMap { state.topicRegistry.topic(id: $0) }
                        ?? entry.topic.flatMap { state.topicRegistry.topic(forName: $0) }
                    let ev = MemoryEvidence(
                        captureID: cid,
                        fragment: 0,
                        quote: privacy.redact(String(quote.text.prefix(200))),
                        speaker: "user",
                        sourceVersion: sourceVersions[cid] ?? CaptureUnderstandingEngine.sourceVersion(record, in: state),
                        recordedAt: record.createdAt,
                        eventAt: entry.occurredAt ?? summary.day,
                        sourceApp: record.sourceAppName,
                        sourceBundle: record.sourceBundleIdentifier
                    )
                    rows.append(UserEntryRow(
                        summaryID: summary.id,
                        day: summary.day,
                        topicID: resolvedTopic?.id ?? entry.topicID,
                        topicTitle: resolvedTopic?.title ?? entry.topic ?? entry.title,
                        category: entry.category,
                        title: entry.title,
                        detail: entry.detail,
                        status: entry.status,
                        evidence: ev
                    ))
                }
            } else {
                for item in summary.items {
                    guard let k = item.knowledge, k.ownedByUser, [.matter, .preference, .agreement].contains(k.kind),
                          let cid = item.evidenceIDs.first(where: { allowedRecords[$0] != nil }),
                          let record = allowedRecords[cid], record.textOrigin == .userInput else { continue }
                    let qText = k.quotes.first ?? item.title
                    guard ThinkingEvidence.owns(qText, record: record) else { continue }
                    let resolvedTopic = k.topicID.flatMap { state.topicRegistry.topic(id: $0) }
                        ?? k.topic.flatMap { state.topicRegistry.topic(forName: $0) }
                    let ev = MemoryEvidence(
                        captureID: cid,
                        fragment: 0,
                        quote: privacy.redact(String(qText.prefix(200))),
                        speaker: "user",
                        sourceVersion: sourceVersions[cid] ?? CaptureUnderstandingEngine.sourceVersion(record, in: state),
                        recordedAt: record.createdAt,
                        eventAt: summary.day,
                        sourceApp: record.sourceAppName,
                        sourceBundle: record.sourceBundleIdentifier
                    )
                    rows.append(UserEntryRow(
                        summaryID: summary.id,
                        day: summary.day,
                        topicID: resolvedTopic?.id ?? k.topicID,
                        topicTitle: resolvedTopic?.title ?? k.topic ?? item.title,
                        category: k.category,
                        title: item.title,
                        detail: item.detail,
                        status: k.status,
                        evidence: ev
                    ))
                }
            }
        }
        return rows.filter { !state.cognition.isSuppressed(subjectKey: ThinkingEvidence.key($0.evidence)) }.sorted { $0.day < $1.day }
    }

    private static func rollingWindowIntervals(
        now: Date,
        calendar: Calendar
    ) -> (current: DateInterval, previous: DateInterval) {
        let todayStart = calendar.startOfDay(for: now)
        let currentEnd = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now
        let currentStart = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
        let previousStart = calendar.date(byAdding: .day, value: -30, to: currentStart) ?? currentStart
        return (
            DateInterval(start: currentStart, end: currentEnd),
            DateInterval(start: previousStart, end: currentStart)
        )
    }

    private struct ResolvedFocusBucket {
        var key: String
        var title: String
        var isProjectGroup: Bool
        var leafTopicID: String?
        var leafTitle: String
        var isLeafClosed: Bool
    }

    static func hasUnmergedVariantFocuses(in snapshot: CognitiveSnapshot) -> Bool {
        let tokens = snapshot.topDistributions.compactMap { FocusGroupResolver.projectPrefixToken(in: $0.title)?.lowercased() }
        return Set(tokens).count < tokens.count
    }

    private struct FocusGroupResolver {
        let state: RecallState
        let registeredProjects: [Topic]
        let inferredProjectPrefixes: Set<String>
        let prefixDisplayName: [String: String]

        private static let standalonePrefixRegex = try! NSRegularExpression(
            pattern: #"^[A-Za-z][A-Za-z0-9_-]{1,23}$"#
        )
        private static let genericStandaloneTokens: Set<String> = [
            "life", "learning", "work", "personal", "todo", "note", "notes", "ai", "pr", "mr",
            "http", "https", "api", "ui", "ux", "ios", "macos", "web", "app", "cli", "sdk",
            "mcp", "ocr", "llm", "json", "sql", "git", "chrome", "safari", "slack", "wechat", "x"
        ]

        static func projectPrefixToken(in text: String) -> String? {
            if let leading = PeriodReviewFromDaily.leadingProjectPrefix(in: text) {
                return leading
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 24 else { return nil }
            let range = NSRange(location: 0, length: (trimmed as NSString).length)
            guard standalonePrefixRegex.firstMatch(in: trimmed, range: range) != nil else { return nil }
            guard !genericStandaloneTokens.contains(trimmed.lowercased()) else { return nil }
            return trimmed
        }

        private static func preferredDisplayName(existing: String?, candidate: String, isExactStandalone: Bool) -> String {
            guard let existing else { return candidate }
            let existingHasUpper = existing.contains(where: \.isUppercase)
            let candidateHasUpper = candidate.contains(where: \.isUppercase)
            if candidateHasUpper != existingHasUpper {
                return candidateHasUpper ? candidate : existing
            }
            if isExactStandalone && existing.lowercased() == candidate.lowercased() {
                return candidate
            }
            return existing
        }

        init(state: RecallState, entriesIn60Days: [UserEntryRow]) {
            self.state = state
            self.registeredProjects = state.topicRegistry.topics.filter(\.isProject)

            var topicsByPrefix: [String: Set<String>] = [:]
            var displayNames: [String: String] = [:]
            for row in entriesIn60Days {
                let resolved = Self.resolveTopic(for: row, in: state)
                let leafTitle = (resolved?.title ?? row.topicTitle ?? row.title).trimmingCharacters(in: .whitespacesAndNewlines)
                if let prefix = Self.projectPrefixToken(in: leafTitle) {
                    let lower = prefix.lowercased()
                    let signature: String
                    if let resolved {
                        signature = "id:" + resolved.id.uuidString
                    } else {
                        let canon = DailyKnowledgeEngine.canonicalKey(leafTitle, aliases: state.topicAliases)
                        signature = canon.isEmpty ? DailyKnowledgeEngine.topicKey(row.title) : "key:" + canon
                    }
                    if !signature.isEmpty {
                        topicsByPrefix[lower, default: []].insert(signature)
                        let isExact = leafTitle.caseInsensitiveCompare(prefix) == .orderedSame
                        displayNames[lower] = Self.preferredDisplayName(existing: displayNames[lower], candidate: prefix, isExactStandalone: isExact)
                    }
                }
                if let parentID = resolved?.parentID,
                   let parent = state.topicRegistry.topic(id: parentID),
                   let parentPrefix = Self.projectPrefixToken(in: parent.title) {
                    let lower = parentPrefix.lowercased()
                    topicsByPrefix[lower, default: []].insert("id:" + parent.id.uuidString)
                    let isExact = parent.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(parentPrefix) == .orderedSame
                    displayNames[lower] = Self.preferredDisplayName(existing: displayNames[lower], candidate: parentPrefix, isExactStandalone: isExact)
                }
            }
            self.inferredProjectPrefixes = Set(topicsByPrefix.compactMap { $0.value.count >= 2 ? $0.key : nil })
            self.prefixDisplayName = displayNames
        }

        private static let genericProjectSuffixes: [String] = [
            "优化", "迭代", "重构", "改版", "升级", "开发", "修复", "维护", "体验", "梳理", "推进"
        ]

        private static func hasGenericSuffix(_ title: String, afterPrefix prefix: String) -> Bool {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let foldedBase = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard foldedBase.count >= 2, folded.count > foldedBase.count, folded.hasPrefix(foldedBase) else {
                return false
            }
            let remainder = String(folded.dropFirst(foldedBase.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·-_/:：")))
            guard !remainder.isEmpty else { return true }
            return genericProjectSuffixes.contains(where: { remainder == $0 || remainder.hasSuffix($0) })
        }

        private static func canonicalProject(for topic: Topic, among projects: [Topic]) -> Topic {
            let trimmed = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidates = projects.filter { candidate in
                guard candidate.id != topic.id else { return false }
                let base = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard base.count >= 2, base.count < trimmed.count else { return false }
                return hasGenericSuffix(trimmed, afterPrefix: base)
            }
            return candidates.min(by: { $0.title.count < $1.title.count }) ?? topic
        }

        private func resolveProjectBucket(_ project: Topic, leafTopicID: String?, leafTitle: String, leafClosed: Bool) -> ResolvedFocusBucket {
            let canonical = Self.canonicalProject(for: project, among: registeredProjects)
            if let prefix = Self.projectPrefixToken(in: canonical.title)?.lowercased(),
               inferredProjectPrefixes.contains(prefix),
               Self.hasGenericSuffix(canonical.title, afterPrefix: prefix) {
                if let matched = registeredProjects.first(where: {
                    $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == prefix
                }) {
                    let base = Self.canonicalProject(for: matched, among: registeredProjects)
                    return ResolvedFocusBucket(
                        key: "project:\(base.id.uuidString)",
                        title: base.title,
                        isProjectGroup: true,
                        leafTopicID: leafTopicID,
                        leafTitle: leafTitle,
                        isLeafClosed: leafClosed || CognitionDetectors.isTopicClosed(base)
                    )
                }
                return ResolvedFocusBucket(
                    key: "project-prefix:\(prefix)",
                    title: prefixDisplayName[prefix] ?? prefix,
                    isProjectGroup: true,
                    leafTopicID: leafTopicID,
                    leafTitle: leafTitle,
                    isLeafClosed: leafClosed || CognitionDetectors.isTopicClosed(canonical)
                )
            }
            return ResolvedFocusBucket(
                key: "project:\(canonical.id.uuidString)",
                title: canonical.title,
                isProjectGroup: true,
                leafTopicID: leafTopicID,
                leafTitle: leafTitle,
                isLeafClosed: leafClosed || CognitionDetectors.isTopicClosed(canonical)
            )
        }

        private static func resolveTopic(for row: UserEntryRow, in state: RecallState) -> Topic? {
            if let tid = row.topicID, let found = state.topicRegistry.topic(id: tid) {
                return found
            }
            if let title = row.topicTitle, let found = state.topicRegistry.topic(forName: title) {
                return found
            }
            return nil
        }

        func resolve(_ row: UserEntryRow) -> ResolvedFocusBucket {
            let resolvedTopic = Self.resolveTopic(for: row, in: state)
            let rawLeafTitle = (resolvedTopic?.title ?? row.topicTitle ?? row.title).trimmingCharacters(in: .whitespacesAndNewlines)
            let leafTitle = rawLeafTitle.isEmpty ? row.title : rawLeafTitle
            let rawLeafTopicID: String? = {
                if let resolvedTopic, !resolvedTopic.isProject {
                    return "topic:\(resolvedTopic.id.uuidString)"
                }
                if let tid = row.topicID {
                    return "topic:\(tid.uuidString)"
                }
                let canon = DailyKnowledgeEngine.canonicalKey(leafTitle, aliases: state.topicAliases)
                guard !canon.isEmpty else { return nil }
                return "topic:\(canon)"
            }()
            let leafTopicID = rawLeafTopicID.map { state.canonicalTopicID($0) }
            let leafClosed = CognitionDetectors.isTopicClosed(resolvedTopic)
                || CognitionExtractor.isCompletedStatus(row.status)

            if let parentID = resolvedTopic?.parentID,
               let parent = state.topicRegistry.topic(id: parentID) {
                return resolveProjectBucket(parent, leafTopicID: leafTopicID, leafTitle: leafTitle, leafClosed: leafClosed)
            }
            if let resolvedTopic, resolvedTopic.isProject {
                return resolveProjectBucket(resolvedTopic, leafTopicID: leafTopicID, leafTitle: leafTitle, leafClosed: false)
            }

            let folded = leafTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let matchedProjects = registeredProjects.filter { project in
                let name = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.count >= 2 else { return false }
                let foldedName = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                return folded.hasPrefix(foldedName)
            }
            let canonicalMatched = Array(Dictionary(
                matchedProjects.map { p -> (UUID, Topic) in
                    let c = Self.canonicalProject(for: p, among: registeredProjects)
                    return (c.id, c)
                },
                uniquingKeysWith: { first, _ in first }
            ).values)
            if canonicalMatched.count == 1, let project = canonicalMatched.first {
                return resolveProjectBucket(project, leafTopicID: leafTopicID, leafTitle: leafTitle, leafClosed: leafClosed)
            }

            if let prefix = Self.projectPrefixToken(in: leafTitle)?.lowercased(),
               inferredProjectPrefixes.contains(prefix) {
                if let matched = registeredProjects.first(where: {
                    $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == prefix
                }) {
                    let canonical = Self.canonicalProject(for: matched, among: registeredProjects)
                    return ResolvedFocusBucket(
                        key: "project:\(canonical.id.uuidString)",
                        title: canonical.title,
                        isProjectGroup: true,
                        leafTopicID: leafTopicID,
                        leafTitle: leafTitle,
                        isLeafClosed: leafClosed || CognitionDetectors.isTopicClosed(canonical)
                    )
                }
                return ResolvedFocusBucket(
                    key: "project-prefix:\(prefix)",
                    title: prefixDisplayName[prefix] ?? prefix,
                    isProjectGroup: true,
                    leafTopicID: leafTopicID,
                    leafTitle: leafTitle,
                    isLeafClosed: leafClosed
                )
            }

            if let resolvedTopic {
                return ResolvedFocusBucket(
                    key: "topic:\(resolvedTopic.id.uuidString)",
                    title: resolvedTopic.title,
                    isProjectGroup: false,
                    leafTopicID: leafTopicID,
                    leafTitle: leafTitle,
                    isLeafClosed: leafClosed
                )
            }
            if let tid = row.topicID {
                return ResolvedFocusBucket(
                    key: "topic:\(tid.uuidString)",
                    title: leafTitle,
                    isProjectGroup: false,
                    leafTopicID: leafTopicID,
                    leafTitle: leafTitle,
                    isLeafClosed: leafClosed
                )
            }
            let canon = DailyKnowledgeEngine.canonicalKey(leafTitle, aliases: state.topicAliases)
            let fallbackKey = canon.isEmpty ? DailyKnowledgeEngine.topicKey(row.title) : canon
            return ResolvedFocusBucket(
                key: "topic:\(fallbackKey)",
                title: leafTitle,
                isProjectGroup: false,
                leafTopicID: leafTopicID,
                leafTitle: leafTitle,
                isLeafClosed: leafClosed
            )
        }
    }

    private static func isTransientOneOffTaskTitle(_ title: String, isProjectGroup: Bool) -> Bool {
        guard !isProjectGroup else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lowered = trimmed.lowercased()
        let transientSuffixes = ["修复", "排查", "改版", "迁移", "清理", "补丁", "热修", "调试", "bugfix", "hotfix", "fix"]
        return transientSuffixes.contains(where: { lowered.hasSuffix($0) })
    }

    private static func stripRedundantProjectPrefix(_ leafTitle: String, projectTitle: String) -> String {
        let trimmed = leafTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = projectTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty,
              trimmed.count > prefix.count,
              trimmed.lowercased().hasPrefix(prefix.lowercased()) else {
            return trimmed
        }
        let remainder = String(trimmed.dropFirst(prefix.count))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·-_/:：")))
        return remainder.count >= 2 ? remainder : trimmed
    }

    private static func computeRollingSnapshots(
        in state: RecallState,
        context: DetectorContext,
        now: Date,
        calendar: Calendar
    ) -> (current: CognitiveSnapshot?, previous: CognitiveSnapshot?) {
        let allEntries = context.userEntries
        guard !allEntries.isEmpty else { return (nil, nil) }

        let (currentInterval, previousInterval) = rollingWindowIntervals(now: now, calendar: calendar)
        let entriesIn60Days = allEntries.filter { $0.day >= previousInterval.start && $0.day < currentInterval.end }
        guard !entriesIn60Days.isEmpty else { return (nil, nil) }

        let resolver = FocusGroupResolver(state: state, entriesIn60Days: entriesIn60Days)

        // Track groups whose latest status across the full 60-day span is completed/closed so finished tasks
        // are not mislabeled as "cooled down" focuses.
        var latestRowByGroup: [String: (row: UserEntryRow, resolved: ResolvedFocusBucket)] = [:]
        for row in entriesIn60Days {
            let resolved = resolver.resolve(row)
            if let existing = latestRowByGroup[resolved.key] {
                if row.day >= existing.row.day {
                    latestRowByGroup[resolved.key] = (row, resolved)
                }
            } else {
                latestRowByGroup[resolved.key] = (row, resolved)
            }
        }
        let completedGroupKeys = Set(latestRowByGroup.compactMap { key, pair -> String? in
            if !pair.resolved.isProjectGroup && pair.resolved.isLeafClosed {
                return key
            }
            return nil
        })

        let previousSnapshot = buildRollingWindowSnapshot(
            key: CognitiveSnapshot.rollingPreviousKey,
            interval: previousInterval,
            previous: nil,
            entries: entriesIn60Days,
            resolver: resolver,
            completedGroupKeys: completedGroupKeys,
            state: state,
            now: now,
            calendar: calendar
        )
        let currentSnapshot = buildRollingWindowSnapshot(
            key: CognitiveSnapshot.rollingCurrentKey,
            interval: currentInterval,
            previous: previousSnapshot,
            entries: entriesIn60Days,
            resolver: resolver,
            completedGroupKeys: completedGroupKeys,
            state: state,
            now: now,
            calendar: calendar
        )
        return (currentSnapshot, previousSnapshot)
    }

    private static func buildRollingWindowSnapshot(
        key windowKey: String,
        interval: DateInterval,
        previous: CognitiveSnapshot?,
        entries: [UserEntryRow],
        resolver: FocusGroupResolver,
        completedGroupKeys: Set<String>,
        state: RecallState,
        now: Date,
        calendar: Calendar
    ) -> CognitiveSnapshot? {
        let windowEntries = entries.filter { $0.day >= interval.start && $0.day < interval.end }
        guard !windowEntries.isEmpty else { return nil }

        let cognition = state.cognition
        let total = max(1, windowEntries.count)
        let recordedDays = Set(windowEntries.map { calendar.startOfDay(for: $0.day) }).count

        let resolvedPairs: [(row: UserEntryRow, bucket: ResolvedFocusBucket)] = windowEntries.map { ($0, resolver.resolve($0)) }
        let grouped = Dictionary(grouping: resolvedPairs, by: { $0.bucket.key })

        let allDistributions: [CognitiveSnapshot.DistributionEntry] = grouped.map { key, list in
            let title = list.last?.bucket.title ?? key
            let isProjectGroup = list.contains { $0.bucket.isProjectGroup }
            let activeDays = Set(list.map { calendar.startOfDay(for: $0.row.day) }).count
            let lastActiveDay = list.map(\.row.day).max()
            let category = list.compactMap(\.row.category).first

            // Rank leaf topics inside the group for representative subtopic labels & click-through navigation.
            struct LeafStats {
                var title: String
                var topicID: String?
                var count: Int = 0
                var latestDay: Date = .distantPast
                var allClosed: Bool = true
            }
            var leafStatsByKey: [String: LeafStats] = [:]
            for pair in list {
                let leafKey = pair.bucket.leafTopicID ?? pair.bucket.leafTitle.lowercased()
                var stat = leafStatsByKey[leafKey] ?? LeafStats(title: pair.bucket.leafTitle, topicID: pair.bucket.leafTopicID)
                stat.count += 1
                if pair.row.day >= stat.latestDay {
                    stat.latestDay = pair.row.day
                    stat.title = pair.bucket.leafTitle
                    if pair.bucket.leafTopicID != nil { stat.topicID = pair.bucket.leafTopicID }
                }
                if !pair.bucket.isLeafClosed {
                    stat.allClosed = false
                }
                leafStatsByKey[leafKey] = stat
            }
            let rankedLeaves = leafStatsByKey.values.sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                if lhs.latestDay != rhs.latestDay { return lhs.latestDay > rhs.latestDay }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }

            let targetTopicID = rankedLeaves.first?.topicID
            let subtopics: [String] = {
                guard isProjectGroup else { return [] }
                var seen = Set<String>()
                var labels: [String] = []
                for leaf in rankedLeaves {
                    let cleaned = stripRedundantProjectPrefix(leaf.title, projectTitle: title)
                    guard !cleaned.isEmpty,
                          cleaned.lowercased() != title.lowercased(),
                          seen.insert(cleaned.lowercased()).inserted else { continue }
                    labels.append(cleaned)
                    if labels.count >= 3 { break }
                }
                return labels
            }()
            let isCompleted = completedGroupKeys.contains(key)
                || (!rankedLeaves.isEmpty && rankedLeaves.allSatisfy(\.allClosed))

            return CognitiveSnapshot.DistributionEntry(
                key: key,
                title: title,
                category: category,
                entryCount: list.count,
                activeDays: activeDays,
                share: Double(list.count) / Double(total),
                lastActiveDay: lastActiveDay,
                subtopics: subtopics,
                targetTopicID: targetTopicID,
                isProjectGroup: isProjectGroup,
                isCompleted: isCompleted
            )
        }.sorted { lhs, rhs in
            if lhs.entryCount != rhs.entryCount { return lhs.entryCount > rhs.entryCount }
            if lhs.activeDays != rhs.activeDays { return lhs.activeDays > rhs.activeDays }
            let lDay = lhs.lastActiveDay ?? .distantPast
            let rDay = rhs.lastActiveDay ?? .distantPast
            if lDay != rDay { return lDay > rDay }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        let allShares = Dictionary(uniqueKeysWithValues: allDistributions.map { ($0.key, $0.share) })
        let allEntryCounts = Dictionary(uniqueKeysWithValues: allDistributions.map { ($0.key, $0.entryCount) })

        // Filter out single-entry one-off noise (require >= 2 entries or >= 2 active days).
        let qualified = allDistributions.filter { $0.entryCount >= 2 || $0.activeDays >= 2 }
        let top5 = Array(qualified.prefix(5))
        let currentTopKeys = Set(top5.map(\.key))

        let added: [String] = previous.map { prev in
            top5.filter { (prev.allEntryCounts[$0.key] ?? 0) == 0 }.map(\.title)
        } ?? []

        let dropped: [String] = {
            guard let previous else { return [] }
            return previous.topDistributions.filter { prevItem in
                guard !prevItem.isCompleted,
                      !completedGroupKeys.contains(prevItem.key),
                      !currentTopKeys.contains(prevItem.key),
                      !isTransientOneOffTaskTitle(prevItem.title, isProjectGroup: prevItem.isProjectGroup) else {
                    return false
                }
                let currCount = allEntryCounts[prevItem.key] ?? 0
                let currShare = allShares[prevItem.key] ?? 0
                if currCount == 0 { return true }
                return (prevItem.share - currShare) >= 0.08 && currShare <= prevItem.share * 0.5
            }
            .prefix(4)
            .map(\.title)
        }()

        let newThreads = cognition.threads.filter {
            $0.origin != .recurringBlocker
                && $0.state != .dismissed
                && ($0.mentionDays.first?.date).map { $0 >= interval.start && $0 < interval.end } == true
        }.count
        let resolvedThreads = cognition.threads.filter {
            $0.origin != .recurringBlocker
                && $0.state == .answered
                && $0.updatedAt >= interval.start
                && $0.updatedAt < interval.end
        }.count

        // Deduplicate stance shifts so a confirmed stanceShift signal isn't double-counted alongside its superseded stance.
        let shiftSignals = cognition.signals.filter {
            $0.kind == .stanceShift
                && $0.state != .dismissed
                && $0.state != .inaccurate
                && $0.createdAt >= interval.start
                && $0.createdAt < interval.end
        }
        let countedOldStanceIDs = Set(shiftSignals.compactMap { $0.stanceIDs.first })
        let stanceByID = Dictionary(uniqueKeysWithValues: cognition.stances.map { ($0.id, $0) })
        let captureDateByID = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0.createdAt) })
        let extraSupersededCount = cognition.stances.filter { stance in
            guard let supID = stance.supersededBy, !countedOldStanceIDs.contains(stance.id) else { return false }
            let eventDate = stanceByID[supID]?.day.date
                ?? stance.changeReasonSourceID.flatMap { captureDateByID[$0] }
                ?? stance.day.date
            return eventDate >= interval.start && eventDate < interval.end
        }.count
        let stanceShifts = shiftSignals.count + extraSupersededCount

        let sourceIDs = windowEntries.map { $0.evidence.captureID }
        return CognitiveSnapshot(
            monthKey: windowKey,
            topDistributions: top5,
            allShares: allShares,
            allEntryCounts: allEntryCounts,
            recordedDays: recordedDays,
            totalEntryCount: windowEntries.count,
            windowStart: interval.start,
            windowEnd: interval.end,
            windowDays: 30,
            addedFocuses: added,
            droppedFocuses: dropped,
            newThreadCount: newThreads,
            resolvedThreadCount: resolvedThreads,
            stanceShiftCount: stanceShifts,
            sourceIDs: sourceIDs,
            createdAt: now
        )
    }

    private static func activeGoalTerms(in state: RecallState) -> Set<String> {
        var terms = Set<String>()
        for claim in state.memoryKnowledge.claims where claim.kind == .goal && claim.explicit && claim.scope != .conversation && claim.usable() && state.memoryKnowledgeSettings.references(claim) {
            terms.formUnion(QuestionTerms.topicTerms(claim.content))
        }
        for project in state.topicRegistry.topics where project.isProject {
            terms.formUnion(QuestionTerms.topicTerms(project.title))
        }
        return terms
    }

    private static func extractCoreGoalLabel(from content: String) -> String {
        let prefixes = ["我目前负责的核心方向是：", "我的主线项目是：", "主线目标是：", "正在重点推进：", "正在开发", "正在推进", "我的目标是：", "目标："]
        var cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in prefixes where cleaned.hasPrefix(p) {
            cleaned = String(cleaned.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let stop = cleaned.firstIndex(where: { "。；;\n".contains($0) }) {
            cleaned = String(cleaned[..<stop])
        }
        return cleaned.isEmpty ? content : cleaned
    }

    private static func matchesGoalEntry(_ entry: UserEntryRow, goalTerms: Set<String>) -> Bool {
        let entryTerms = Set(QuestionTerms.topicTerms((entry.topicTitle ?? "") + " " + entry.title + " " + entry.detail))
        return !entryTerms.isDisjoint(with: goalTerms)
    }

    private static func topRisingNonGoalTopic(
        baseline: [UserEntryRow],
        recent: [UserEntryRow],
        excludingGoalTerms: Set<String>
    ) -> (title: String, recentCount: Int, evidences: [MemoryEvidence])? {
        let nonGoalRecent = recent.filter { !matchesGoalEntry($0, goalTerms: excludingGoalTerms) }
        guard !nonGoalRecent.isEmpty else { return nil }
        let baseByTitle = Dictionary(grouping: baseline.filter { !matchesGoalEntry($0, goalTerms: excludingGoalTerms) }) {
            DailyKnowledgeEngine.topicKey($0.topicTitle ?? $0.title)
        }
        let recentByTitle = Dictionary(grouping: nonGoalRecent) {
            DailyKnowledgeEngine.topicKey($0.topicTitle ?? $0.title)
        }
        var best: (title: String, growth: Int, recentCount: Int, evidences: [MemoryEvidence])?
        for (key, recList) in recentByTitle where !key.isEmpty {
            let baseCount = baseByTitle[key]?.count ?? 0
            let growth = recList.count - baseCount
            let title = recList.last?.topicTitle ?? recList.last?.title ?? key
            if best == nil || growth > best!.growth || (growth == best!.growth && recList.count > best!.recentCount) {
                best = (title, growth, recList.count, recList.map(\.evidence))
            }
        }
        return best.map { ($0.title, $0.recentCount, $0.evidences) }
    }

    static func hasSubsequentCompletion(for thread: CognitiveThread, in state: RecallState, calendar: Calendar) -> Bool {
        guard let lastDate = thread.lastMentionDate else { return false }
        let lastDay = calendar.startOfDay(for: lastDate)
        let threadTerms = Set(QuestionTerms.topicTerms(thread.question))
        for summary in state.dailySummaries where calendar.startOfDay(for: summary.day) >= lastDay {
            for entry in summary.ledger where entry.ownedByUser {
                guard CognitionExtractor.isCompletedStatus(entry.status)
                    || entry.quotes.contains(where: { $0.speaker == "user" && CognitionExtractor.isResolutionStatement($0.text) }) else {
                    continue
                }
                let sameTopic = entry.topicID.map { thread.topicIDs.contains($0) } ?? false
                let entryTerms = Set(QuestionTerms.topicTerms(entry.title + " " + entry.detail))
                let overlap = threadTerms.intersection(entryTerms).count
                if (sameTopic && overlap >= 1) || overlap >= 2 {
                    return true
                }
            }
        }
        return false
    }

    private static func partialProgressCounterEvidence(
        for thread: CognitiveThread,
        in state: RecallState,
        context: DetectorContext
    ) -> [MemoryEvidence] {
        guard let firstDay = thread.mentionDays.first?.date else { return [] }
        let threadCaptures = Set(thread.evidence.map(\.captureID))
        let allowedIDs = context.allowedIDs
        var counters: [MemoryEvidence] = []
        for summary in state.dailySummaries where summary.day >= firstDay {
            for entry in summary.ledger where entry.ownedByUser && entry.status.lowercased() == "progressed" {
                guard let tid = entry.topicID, thread.topicIDs.contains(tid),
                      let q = entry.quotes.first(where: { $0.speaker == "user" && $0.sourceIDs.contains(where: { allowedIDs.contains($0) && !threadCaptures.contains($0) }) }),
                      let cid = q.sourceIDs.first(where: { allowedIDs.contains($0) && !threadCaptures.contains($0) }),
                      let record = context.allowedRecords[cid] else { continue }
                counters.append(MemoryEvidence(
                    captureID: cid,
                    fragment: 0,
                    quote: PrivacyEngine().redact(String(q.text.prefix(160))),
                    speaker: "user",
                    sourceVersion: context.sourceVersions[cid] ?? CaptureUnderstandingEngine.sourceVersion(record, in: state),
                    recordedAt: record.createdAt,
                    eventAt: entry.occurredAt ?? summary.day,
                    sourceApp: record.sourceAppName,
                    sourceBundle: record.sourceBundleIdentifier
                ))
                if counters.count >= 2 { return counters }
            }
        }
        return counters
    }

    private static func selectDistinctDayEvidences(_ evidences: [MemoryEvidence], limit: Int) -> [MemoryEvidence] {
        var chosen: [MemoryEvidence] = []
        var seenDays = Set<LocalDay>()
        var seenCaptures = Set<UUID>()
        let chronological = evidences.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
        var sorted = chronological
        if chronological.count > limit && limit >= 2 {
            sorted = Array(chronological.prefix(1))
            sorted.append(contentsOf: chronological.suffix(limit - 1))
            sorted.append(contentsOf: chronological.dropFirst().dropLast(limit - 1))
        }
        for ev in sorted {
            let day = LocalDay(ev.eventAt ?? ev.recordedAt)
            if seenDays.insert(day).inserted && seenCaptures.insert(ev.captureID).inserted {
                chosen.append(ev)
                if chosen.count >= limit { return chosen }
            }
        }
        for ev in sorted where chosen.count < limit {
            if seenCaptures.insert(ev.captureID).inserted {
                chosen.append(ev)
            }
        }
        return chosen
    }

    private static func deduplicateEvidences(_ evidences: some Sequence<MemoryEvidence>) -> [MemoryEvidence] {
        var seen = Set<String>()
        var out: [MemoryEvidence] = []
        for ev in evidences {
            let key = "\(ev.captureID.uuidString)|\(ev.quote)"
            if seen.insert(key).inserted {
                out.append(ev)
            }
        }
        return out
    }
}
