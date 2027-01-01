import Foundation
import RecallKit

@MainActor
extension RecallAppModel {
    func topTodayCognitiveSignal(now: Date = .now) -> CognitiveSignal? {
        guard state.cognition.settings.enabled, !state.cognition.settings.paused else { return nil }
        return ThinkingDigest.selection(in: state, now: now).first
    }

    func activeCognitionSignalCount(now: Date = .now) -> Int {
        ThinkingDigest.selection(in: state, now: now).filter { $0.state == .new }.count
    }

    func keepGoalImportant(_ goal: MemoryClaim) {
        Task {
            do {
                try await store.keepGoalImportant(goal.id)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已保留目标，30 天内不再询问。", "Goal kept. We won't ask again for 30 days.")
            } catch {
                recordError(error, source: "Cognition", message: "暂时无法保存目标反馈")
            }
        }
    }

    func deferThinkingSignal(_ signal: CognitiveSignal) {
        Task {
            do {
                try await store.deferThinkingSignal(signal.id)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "暂时放下这条思考失败")
            }
        }
    }

    func deferThinkingJudgment(_ stance: StanceSnapshot, days: Int? = 3) {
        Task {
            do {
                try await store.deferJudgment(stance.id, days: days)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "暂缓回看这条判断失败")
            }
        }
    }

    func quickReviewJudgment(_ stance: StanceSnapshot, verdict: String) {
        Task {
            let ok = await submitCognitionThought(CognitionThoughtInput(
                mode: .decisionReview,
                text: verdict,
                topicID: stance.topicID,
                oldStanceID: stance.id
            ))
            if ok {
                noticeMessage = RecallLocalization.both(
                    "已记下复盘，可在「已复盘」随时查看或删除。",
                    "Review saved. You can inspect or delete it anytime under Reviewed."
                )
            }
        }
    }

    func trackThinking(_ action: ThinkingAnalysis.Action, id: UUID? = nil) {
        guard !isPreview, state.cognition.settings.isRunningAllowed else { return }
        Task {
            do {
                try await store.recordThinkingAction(action, id: id)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "保存本地思考统计失败")
            }
        }
    }

    func runCognitionIfNeeded(forceDetectors: Bool = false, forceDiscovery: Bool = false) {
        guard !isPreview, state.cognition.settings.isRunningAllowed, cognitionTask == nil else { return }
        isRunningCognition = true
        let config = state.llmConfiguration
        let canRefine = CognitionRefiner.canUseModel(in: state)
        cognitionTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.isRunningCognition = false
                self.cognitionTask = nil
            }
            let responder: (any LLMResponding)? = canRefine ? (try? ModelResponderFactory.make(configuration: config)) : nil
            do {
                let revBefore = await self.store.currentArchiveRevision()
                let outcome = try await self.store.processCognition(responder: responder, forceDetectors: forceDetectors, forceDiscovery: forceDiscovery)
                guard !Task.isCancelled else { return }
                if await self.store.currentArchiveRevision() != revBefore {
                    self.state = await self.store.snapshot()
                }
                if let notice = outcome.proactiveNoticeToDeliver {
                    try? await self.notificationScheduler.deliverNotice(
                        title: notice.title,
                        body: notice.body,
                        identifier: "im.recall.app.cognition." + notice.id.uuidString
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                self.recordError(error, source: "Cognition", message: "持续认知整理失败，已回退保留本地结果")
                self.state = await self.store.snapshot()
            }
        }
    }

    func updateCognitionSettings(_ settings: CognitionSettings, clearWhenDisabled: Bool = false) {
        if !settings.isRunningAllowed || (state.cognition.settings.modelRefinement && !settings.modelRefinement)
            || (state.cognition.settings.activeDiscovery && !settings.activeDiscovery) {
            cognitionTask?.cancel()
            cognitionTask = nil
            isRunningCognition = false
        }
        Task {
            do {
                try await store.updateCognitionSettings(settings, clearDataWhenDisabled: clearWhenDisabled)
                state = await store.snapshot()
                if settings.isRunningAllowed {
                    runCognitionIfNeeded(forceDetectors: true)
                }
            } catch {
                recordError(error, source: "Cognition", message: "保存认知服务设置失败")
            }
        }
    }

    func rebuildCognitionNow() {
        cognitionTask?.cancel()
        cognitionTask = nil
        let taskID = beginTask(
            RecallLocalization.both("重新分析认知脉络", "Rebuild cognition"),
            target: RecallLocalization.both("每日回顾", "Daily ledgers"),
            phase: RecallLocalization.both("整理问题线与观点变化", "Extracting threads and stances"),
            retry: { [weak self] in self?.rebuildCognitionNow() }
        )
        isRunningCognition = true
        let config = state.llmConfiguration
        let canRefine = CognitionRefiner.canUseModel(in: state)
        cognitionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRunningCognition = false
                self.cognitionTask = nil
            }
            let responder: (any LLMResponding)? = canRefine ? (try? ModelResponderFactory.make(configuration: config)) : nil
            do {
                let outcome = try await self.store.rebuildCognition(responder: responder)
                self.state = await self.store.snapshot()
                let msg = RecallLocalization.both(
                    "已从账本重建认知脉络，生成 \(outcome.generatedSignals.count) 条思考信号。",
                    "Rebuilt cognition with \(outcome.generatedSignals.count) signals."
                )
                self.finishTask(taskID, state: .succeeded, message: msg)
                self.noticeMessage = msg
            } catch is CancellationError {
                self.finishTask(taskID, state: .cancelled, message: RecallLocalization.both("已取消重新分析", "Cancelled"))
            } catch {
                self.recordError(error, source: "Cognition", message: "重建认知层失败")
                self.finishTask(taskID, state: .failed, message: error.localizedDescription, error: error)
            }
        }
    }

    func clearCognitionDataNow() {
        cognitionTask?.cancel()
        cognitionTask = nil
        isRunningCognition = false
        Task {
            do {
                try await store.clearCognitionData()
                reentryBriefByTopicID.removeAll()
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已清除整理出的思考内容，原始记录与回顾不受影响。", "Cleared all cognitive derived data.")
            } catch {
                recordError(error, source: "Cognition", message: "清除认知数据失败")
            }
        }
    }

    func rejectThinkingAttribution(_ evidence: MemoryEvidence) {
        Task {
            do {
                try await store.rejectThinkingAttribution(evidence)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已隐藏这段引文，可在思考记录底部随时恢复，原始记录保留。", "Hidden this quote. Restore anytime from the journal footer; original record preserved.")
            } catch {
                recordError(error, source: "Cognition", message: "保存归属反馈失败")
            }
        }
    }

    func restoreThinkingAttribution(key: String) {
        Task {
            do {
                try await store.restoreThinkingAttribution(key: key)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已恢复该引文。", "Restored this quote.")
            } catch {
                recordError(error, source: "Cognition", message: "恢复已隐藏引文失败")
            }
        }
    }

    func rateReviewInsight(_ insight: ReviewInsight, vote: ReviewInsightVote?) {
        Task {
            do {
                try await store.rateReviewInsight(insight, vote: vote)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "保存观察反馈失败")
            }
        }
    }

    func submitSignalFeedback(_ signal: CognitiveSignal, choice: SignalFeedbackChoice) {
        Task {
            do {
                try await store.recordSignalFeedback(signalID: signal.id, choice: choice)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "保存思考信号反馈失败")
            }
        }
    }

    func markCognitiveSignalSeen(_ signalID: UUID) {
        Task {
            try? await store.markSignalSeen(signalID: signalID)
            state = await store.snapshot()
        }
    }

    func submitCognitionThought(_ input: CognitionThoughtInput, occurredAt: Date? = nil) async -> Bool {
        do {
            let savedRecord = try await store.submitCognitionThought(input, occurredAt: occurredAt)
            await refresh()
            if input.mode == .thoughtOrStance || input.mode == .openQuestion,
               let echo = CognitionDetectors.instantEcho(for: savedRecord, in: state) {
                activeCognitionEcho = echo
            }
            runCognitionIfNeeded(forceDetectors: true)
            return true
        } catch {
            recordError(error, source: "Cognition", message: error.localizedDescription)
            noticeMessage = error.localizedDescription
            return false
        }
    }

    func applyCognitionEcho(_ echo: CognitionEcho) {
        activeCognitionEcho = nil
        Task {
            do {
                try await store.resolveCognitionEcho(echo)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已更新认知记录状态。", "Updated cognitive record.")
            } catch {
                recordError(error, source: "Cognition", message: "更新即时认知回响失败")
            }
        }
    }

    func dismissCognitionEcho() {
        activeCognitionEcho = nil
    }

    func updateGoalFromDriftSignal(_ signal: CognitiveSignal, newGoalText: String) async -> Bool {
        do {
            _ = try await store.updateGoalFromAttentionDrift(signalID: signal.id, newGoalStatement: newGoalText)
            await refresh()
            noticeMessage = RecallLocalization.both("已更新目标，旧目标已归档为历史版本。", "Updated primary goal.")
            return true
        } catch {
            recordError(error, source: "Cognition", message: error.localizedDescription)
            noticeMessage = error.localizedDescription
            return false
        }
    }

    func promotePrincipleFromSignal(
        _ signal: CognitiveSignal,
        statement: String? = nil,
        kind: MemoryClaimKind? = nil
    ) async -> Bool {
        do {
            _ = try await store.promotePrincipleFromSignal(
                signalID: signal.id,
                statement: statement,
                kind: kind
            )
            await refresh()
            noticeMessage = RecallLocalization.both("已收入「关于我」。", "Saved to About Me.")
            return true
        } catch {
            recordError(error, source: "Cognition", message: error.localizedDescription)
            noticeMessage = error.localizedDescription
            return false
        }
    }

    func markCognitiveSignalMovedOn(_ signal: CognitiveSignal) {
        Task {
            do {
                try await store.markSignalMovedOn(signalID: signal.id)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已标记翻篇，不再重复提示。", "Marked as moved on.")
            } catch {
                recordError(error, source: "Cognition", message: "更新思考信号状态失败")
            }
        }
    }

    func restoreDismissedPrincipleSignals() async {
        do {
            try await store.restoreDismissedPrincipleSignals()
            state = await store.snapshot()
        } catch {
            recordError(error, source: "Cognition", message: "恢复已忽略的做法提议失败")
        }
    }

    func continueThinking(_ thread: CognitiveThread, steps: [ThinkingHistory.Step]) {
        trackThinking(.revisited, id: thread.id)
        let context = steps.suffix(5).map { step in
            let date = (step.evidence.eventAt ?? step.evidence.recordedAt).formatted(date: .abbreviated, time: .omitted)
            return date + " · " + step.text
        }.joined(separator: "\n")
        let instruction = RecallLocalization.both("对照以下记录，哪些新证据会改变我的选择？请区分原话与推测，列出反例和一个可验证的下一步。", "Compare these notes. Separate quotes from hypotheses, identify counterexamples and suggest one test.")
        prepareReflection([instruction, thread.question, context].joined(separator: "\n"), target: .thread(thread.id))
    }

    func resolveThinkingThread(_ id: UUID) {
        Task {
            do {
                try await store.resolveThinkingThread(id: id)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "标记已解决失败")
            }
        }
    }

    private func prepareReflection(_ text: String, target: ReflectionTarget) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingReflection = (prompt, target)
        pendingChatDraft = prompt
        openAskRequested = true
    }

    func discussJudgment(_ stance: StanceSnapshot, later: [MemoryEvidence]) {
        let instruction = RecallLocalization.both("对照原判断和后续记录，列出支持证据、反例和尚未验证的预期。证据不足时不要下结论。", "Check the original judgment against later notes. Separate evidence, counterexamples and unresolved predictions.")
        let lines = [instruction, stance.statement] + later.suffix(4).map { $0.quote }
        prepareReflection(lines.joined(separator: "\n"), target: .judgment(stance.id))
    }

    // Resolve IDs against current, privacy-filtered records only when the user chooses to save.
    func reflectionComposer() -> ThinkingSheetContext? {
        guard let chat = reflectionChat, state.cognition.settings.enabled else { return nil }
        switch chat.target {
        case .thread(let id):
            guard let thread = ThinkingHistory(in: state).pendingQuestions.first(where: { $0.id == id }) else { return nil }
            return ThinkingSheetContext(action: .answerThread(thread))
        case .judgment(let id):
            let history = ThinkingHistory(in: state)
            guard let stance = history.judgments.first(where: { $0.id == id && $0.reviewSourceID == nil }) else { return nil }
            return ThinkingSheetContext(action: .review(stance))
        case .signal(let id):
            guard let signal = state.cognition.signals.first(where: { $0.id == id && $0.isVisible(at: .now) }) else { return nil }
            return ThinkingSheetContext(action: .answerSignal(signal))
        }
    }

    func openAskWithSignalContext(_ signal: CognitiveSignal) {
        trackThinking(.discussed, id: signal.id)
        let quotes = signal.evidence.prefix(4).map { evidence in
            let role = evidence.speaker == "user" ? RecallLocalization.both("本人", "You") : RecallLocalization.both("资料", "Reference")
            return role + "「\(evidence.quote)」"
        }.joined(separator: " · ")
        let counter = signal.counterEvidence.prefix(2).map { "「\($0.quote)」" }.joined(separator: " · ")
        let context = [signal.displayTitle, signal.body, quotes, counter, signal.insight?.interpretation ?? "", signal.reflection.prompt].filter { !$0.isEmpty }.joined(separator: "\n")
        let prompt = RecallLocalization.both(
            "请结合这些历史记录分析。区分事实与推测，给出能推翻当前解释的反例，再提出一次最小验证。\n\(context)",
            "Use these records to separate facts from hypotheses, look for counterexamples and suggest a small test.\n\(context)"
        )
        prepareReflection(prompt, target: .signal(signal.id))
    }

    func reflectionContext(for draft: String) -> ThoughtReflectionContext {
        CognitionDetectors.buildReflectionContext(for: draft, in: state)
    }

    var canRunModelReflection: Bool {
        CognitionRefiner.canUseModelForExplicitReflection(in: state)
    }

    func runThoughtCritique(draft: String, context: ThoughtReflectionContext) async -> ThoughtCritiqueResult {
        let canUseModel = CognitionRefiner.canUseModelForExplicitReflection(in: state)
        let config = state.llmConfiguration
        let responder: (any LLMResponding)? = canUseModel ? (try? ModelResponderFactory.make(configuration: config)) : nil
        return await CognitionRefiner.critiqueThought(draft: draft, context: context, responder: responder)
    }

    func convertSignalToReminder(_ signal: CognitiveSignal) {
        // 仅在内存中构造草稿；用户取消提醒弹窗时零写入、零残留，确认时间后才落盘并计入北极星指标
        reminderDraft = FileMemoryStore.makeReminderDraft(
            from: signal,
            existingReminders: state.reminders
        )
    }

    func parkCognitiveThread(_ id: UUID, days: Int? = 30) {
        Task {
            do {
                try await store.parkThread(id: id, days: days)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "暂缓问题线失败")
            }
        }
    }

    func dismissCognitiveThread(_ id: UUID) {
        Task {
            do {
                try await store.dismissThread(id: id)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Cognition", message: "忽略问题线失败")
            }
        }
    }

    func reopenCognitiveThread(_ id: UUID) {
        Task {
            do {
                try await store.reopenThread(id: id)
                state = await store.snapshot()
                runCognitionIfNeeded(forceDetectors: true)
            } catch {
                recordError(error, source: "Cognition", message: "重新开启问题线失败")
            }
        }
    }

    func checkReentryBrief(for topicID: String) {
        guard state.cognition.settings.enabled, !state.cognition.settings.paused else { return }
        Task {
            let brief = try? await store.recordTopicOpenedForReentry(topicID: topicID)
            let updated = await store.snapshot()
            if let brief, updated.cognition.settings.enabled, !updated.cognition.settings.paused {
                reentryBriefByTopicID[topicID] = brief
            }
            if state.cognition.topicLastOpenedAt != updated.cognition.topicLastOpenedAt {
                if brief == nil { reentryBriefByTopicID.removeValue(forKey: topicID) }
                state = updated
            }
        }
    }

    func dismissReentryBrief(for topicID: String) {
        reentryBriefByTopicID.removeValue(forKey: topicID)
    }

    func openThinkingWorkspace() {
        openThinkingTabRequested = true
        openMattersSectionRequested = true
    }

    func openAboutMeWorkspace() {
        openAboutMeTabRequested = true
        openMattersSectionRequested = true
    }

    func openEvidenceRecord(id: UUID) {
        if let found = state.captures.first(where: { $0.id == id }) {
            sourceToOpen = found
        }
    }
}
