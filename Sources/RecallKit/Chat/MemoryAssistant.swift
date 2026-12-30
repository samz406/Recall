import Foundation

public final class MemoryAssistant: Sendable {
    private let store: FileMemoryStore
    private let searchEngine: MemorySearchEngine
    private let privacyEngine: PrivacyEngine
    private let contextManager: ConversationContextManager
    private let timeRangeResolver: MemoryTimeRangeResolver

    public init(
        store: FileMemoryStore,
        searchEngine: MemorySearchEngine = MemorySearchEngine(),
        privacyEngine: PrivacyEngine = PrivacyEngine(),
        contextManager: ConversationContextManager = ConversationContextManager(),
        timeRangeResolver: MemoryTimeRangeResolver = MemoryTimeRangeResolver()
    ) {
        self.store = store
        self.searchEngine = searchEngine
        self.privacyEngine = privacyEngine
        self.contextManager = contextManager
        self.timeRangeResolver = timeRangeResolver
    }

    @discardableResult
    public func ask(
        _ question: String,
        userMessage: ConversationMessage? = nil,
        scope: MemoryQueryScope = .all,
        onUserMessageSaved: (@MainActor @Sendable () async -> Void)? = nil,
        onRetrievalWarning: (@MainActor @Sendable () -> Void)? = nil,
        onEvidenceReady: (@MainActor @Sendable (Int) -> Void)? = nil,
        onStatus: (@MainActor @Sendable (String) -> Void)? = nil,
        model: (any LLMResponding)? = nil,
        onPartial: (@MainActor @Sendable (String) -> Void)? = nil,
        onStep: (@MainActor @Sendable (String, Int) -> Void)? = nil,
        onEvidencePreview: (@MainActor @Sendable ([ChatEvidencePreviewItem]) -> Void)? = nil,
        scheduleReminder: (@Sendable (ReminderCandidate) async throws -> String?)? = nil,
        cancelScheduledReminder: (@Sendable (ReminderCandidate) async -> Void)? = nil,
        limits: AskLimits = .standard,
        skipPersonalContext: Bool = false,
        retryFeedback: ChatRetryFeedback? = nil,
        priorRevisions: [ConversationMessageRevision] = []
    ) async throws -> ConversationMessage {
        try Task.checkCancellation()
        if ChatCommand.parse(question) == .clear {
            let result = try await store.clearConversation()
            await onUserMessageSaved?()
            return result
        }
        if let compactFocus = ChatCommand.compactFocus(question) {
            let result = try await compactSession(
                focus: compactFocus,
                model: model,
                onStatus: onStatus
            )
            await onUserMessageSaved?()
            return result
        }
        let conversation = await store.conversationSnapshotWithRevision()
        let sessionID = await store.activeConversationState().sessionID
        try Task.checkCancellation()
        let originalState = conversation.state
        let originalCaptureRevision = conversation.captureRevision
        if ChatCommand.isCommandInput(question), !ChatReminderParser.isSlashRemindCommand(question) {
            let result = ConversationMessage(role: .system, content: "未识别的命令或参数。输入 / 查看可用命令；清空会话请发送 /clear，压缩上下文请发送 /compact，创建提醒可使用 /remind。")
            try await store.addMessage(result, inConversation: conversation.id)
            await onUserMessageSaved?()
            return result
        }
        let userMessage = userMessage ?? ConversationMessage(role: .user, content: question)
        try await store.addMessage(userMessage, inConversation: conversation.id)
        await onUserMessageSaved?()
        try Task.checkCancellation()
        let recentCitedSources = await store.lastCitedSourceIDs()
        if let reminderIntent = ChatReminderParser.parse(
            question,
            in: originalState,
            scope: scope,
            previousSourceIDs: recentCitedSources
        ) {
            let answer = try await handleReminderIntent(
                reminderIntent,
                conversationID: conversation.id,
                topicID: scope.topicID,
                scheduleReminder: scheduleReminder,
                cancelScheduledReminder: cancelScheduledReminder
            )
            return answer
        }
        if let command = MemoryManagementCommand.parse(question) {
            let result = try await store.applyMemoryCommand(command)
            let answer = ConversationMessage(role: .assistant, content: result)
            try await store.addMessage(answer, inConversation: conversation.id)
            return answer
        }
        if var directive = MemoryDirective.parse(question, conversationID: sessionID) {
            if directive.scope == .global, directive.scopeExplicitlySet != true, let topicID = scope.topicID {
                directive.scope = .project; directive.scopeID = topicID
            }
            let savedStatement: String
            let citationIDs: [UUID]
            if directive.scope == .conversation {
                let record = try await store.remember(directive)
                savedStatement = directive.content
                citationIDs = [record.id]
            } else {
                let outcome = try await store.saveRefinedPersonalMemory(
                    content: directive.content,
                    scope: directive.scope,
                    scopeID: directive.scopeID,
                    validUntil: directive.validUntil,
                    absorbPureStylePreferences: false,
                    responder: model
                )
                if case .saved(let statement, _, _, _, _, let sourceID) = outcome {
                    savedStatement = statement
                    citationIDs = sourceID.map { [$0] } ?? []
                } else {
                    savedStatement = directive.content
                    citationIDs = []
                }
            }
            let includesTask = ["解释", "分析", "总结", "写一", "帮我", "告诉", "查一下", "看看", "怎么", "什么", "聊聊"].contains(where: question.contains)
            if directive.scope != .conversation || !includesTask {
                let settings = await store.snapshot().memoryKnowledgeSettings
                let usage = settings.referencesEnabled ? "后续相关回答会参考。" : "目前已暂停参考，可在设置中恢复。"
                let answer = ConversationMessage(role: .assistant,
                    content: "已记住：" + savedStatement + "\n适用范围：" + directive.scope.title + "。" + usage + "可在‘记忆 → 关于我’修改或停止使用。",
                    citations: citationIDs)
                try await store.addMessage(answer, inConversation: conversation.id)
                return answer
            }
        }
        if let reply = ConversationalReply.reply(to: question) {
            let answer = ConversationMessage(role: .assistant, content: reply, citations: [])
            try await store.addMessage(answer, inConversation: conversation.id)
            return answer
        }
        let questionRange = timeRangeResolver.resolve(question)
        if CommitmentAnswer.matches(question) {
            let answer = try await store.answerCommitments(in: scope, range: questionRange, conversationID: conversation.id)
            await onEvidenceReady?(answer.citations.count)
            return answer
        }
        let clock = ContinuousClock()
        await refreshTodayReviewIfNeeded(
            question: question,
            scope: scope,
            questionRange: questionRange,
            originalState: originalState,
            model: model,
            clock: clock,
            onStatus: onStatus,
            onStep: onStep
        )
        try Task.checkCancellation()
        let refreshedConversation = await store.conversationSnapshotWithRevision()
        let activeOriginalState = refreshedConversation.state
        let activeCaptureRevision = refreshedConversation.captureRevision
        let analysisStarted = clock.now
        let textIndex = await store.captureTextIndex()
        let fullState = await store.preparedForChat()
        await onStep?("analysis", Self.milliseconds(from: analysisStarted, clock: clock))
        var uiState = scope.applying(to: fullState)
        var state = scope.applying(to: fullState, questionRange: questionRange)
        if let excluded = retryFeedback?.excludedSourceIDs, !excluded.isEmpty {
            func stripExcluded(from target: inout RecallState) {
                target.captures.removeAll { excluded.contains($0.id) }
                let remainingIDs = Set(target.captures.map(\.id))
                target.dailySummaries = target.dailySummaries.compactMap { $0.scoping(to: remainingIDs, category: scope.category) }
                target.memoryKnowledge.claims.removeAll { $0.sourceIDs.isEmpty || !Set($0.sourceIDs).isSubset(of: remainingIDs) }
                target.episodes.removeAll { !Set($0.evidenceIDs).isSubset(of: remainingIDs) }
                target.userMemories.removeAll { !Set($0.evidenceIDs).isSubset(of: remainingIDs) }
            }
            stripExcluded(from: &uiState)
            stripExcluded(from: &state)
        }
        uiState.messages.removeAll { $0.id == userMessage.id }
        state.messages.removeAll { $0.id == userMessage.id }
        let isDatedMemoryInquiry = AskAgent.overviewArguments(question, now: .now, calendar: .current) != nil
            || AskAgent.datedSpanArguments(question, now: .now, calendar: .current) != nil
        if scope.topicID != nil, questionRange != nil, isDatedMemoryInquiry {
            let rangedParticipating = EvidenceAccess.records(state).filter { record in
                state.rules.first { $0.template == record.eventTemplate }?.participatesInChat ?? true
            }
            if rangedParticipating.isEmpty {
                let topicParticipating = EvidenceAccess.records(uiState).filter { record in
                    uiState.rules.first { $0.template == record.eventTemplate }?.participatesInChat ?? true
                }
                if let latest = topicParticipating.max(by: { $0.createdAt < $1.createdAt }) {
                    let formatter = DateFormatter()
                    formatter.dateFormat = RecallLocalization.both("M月d日", "MMM d")
                    let latestDay = formatter.string(from: latest.createdAt)
                    let note = RecallLocalization.both(
                        "该时段内没有找到这个主题的记录（此主题最近一条相关记录在 \(latestDay)，可去掉具体日期直接追问当前进展）。",
                        "No records for this topic were found in that period (the latest record on this topic is from \(latestDay); ask without a date filter to review progress)."
                    )
                    var answer = ConversationMessage(role: .assistant, content: note, citations: [])
                    if scope.isRestricted { answer.suggestsBroadeningScope = true }
                    try await store.addAnswer(answer, inConversation: conversation.id, topicID: scope.topicID)
                    return answer
                }
            }
        }
        if let answer = try await cloudAgentAnswer(
            question: question, conversationID: conversation.id, sessionID: sessionID, userMessageID: userMessage.id, scope: scope,
            fullState: fullState, state: uiState, originalState: activeOriginalState, originalCaptureRevision: activeCaptureRevision, textIndex: textIndex,
            model: model, limits: limits, skipPersonalContext: skipPersonalContext, retryFeedback: retryFeedback, priorRevisions: priorRevisions,
            onPartial: onPartial, onStatus: onStatus, onStep: onStep, onEvidencePreview: onEvidencePreview, onRetrievalWarning: onRetrievalWarning, onEvidenceReady: onEvidenceReady
        ) { return answer }
        let retrievalStarted = clock.now

        let scopedSessionHistory = Self.scopedDialogueHistory(
            from: fullState.messages.filter { $0.id != userMessage.id },
            scope: scope,
            allowedCaptureIDs: Set(state.captures.map(\.id))
        )
        let resolvedQuestion = retrievalText(for: question, history: scopedSessionHistory.messages)
        let retrievalText: String
        if let days = scope.recentDays, timeRangeResolver.resolve(resolvedQuestion) == nil {
            retrievalText = "最近\(max(1, days))天，" + resolvedQuestion
        } else { retrievalText = resolvedQuestion }
        let timeRange = timeRangeResolver.resolve(retrievalText)
        let intent = MemoryQuestionIntent(question: question)
        // 检索与排序是纯值计算，放到后台执行器，避免大存档时卡住界面。
        let retrievalState = state
        let work: @Sendable () async -> RetrieveOutcome = { [self] in
            await retrieve(question: question, retrievalText: retrievalText, timeRange: timeRange, intent: intent,
                           state: retrievalState, originalState: originalState, conversationID: sessionID, textIndex: textIndex)
        }
        let retrievalOutcome = await Task.detached(priority: .userInitiated, operation: work).value
        await onStep?("retrieval", Self.milliseconds(from: retrievalStarted, clock: clock))
        await onEvidenceReady?(retrievalOutcome.plan.evidence.count)
        var retrieval = retrievalOutcome.plan
        let annotated = retrievalOutcome.annotated
        let textMatchIDs = retrievalOutcome.textMatchIDs
        if retrieval.needsSemanticLookup, state.isModelReady {
            do {
                let responder = (try await store.modelResponder())
                let ids = try await MemorySemanticLookup().topics(for: retrievalText, in: state, responder: responder, knowledge: state.memoryKnowledge, alreadyCorrected: true)
                if !ids.isEmpty {
                    retrieval = MemoryRetrievalEngine().plan(question: retrievalText, state: state, fallback: annotated,
                        conversationID: sessionID, limit: contextManager.maxEvidenceRecords, resolvedEntityIDs: ids, trustLedger: true, alreadyCorrected: true, textMatchIDs: textMatchIDs)
                    await onEvidenceReady?(retrieval.evidence.count)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { await onRetrievalWarning?() }
        }
        let selectedEvidence = retrieval.evidence
        let existingSummary = scopedSessionHistory.droppedAny ? nil : fullState.conversationSummary
        let existingCovered = scopedSessionHistory.droppedAny ? 0 : (fullState.conversationSummaryCoveredMessageCount ?? 0)
        let plan = contextManager.plan(
            history: scopedSessionHistory.messages,
            existingSummary: existingSummary,
            coveredMessageCount: existingCovered,
            retrievedEvidence: selectedEvidence, question: retrievalText
        )
        if !scopedSessionHistory.droppedAny,
           (plan.rollingSummary != fullState.conversationSummary || plan.coveredMessageCount != (fullState.conversationSummaryCoveredMessageCount ?? 0)) {
            let delta = max(0, originalState.messages.count - scopedSessionHistory.messages.count)
            try await store.updateConversationSummary(plan.rollingSummary, coveredMessageCount: plan.coveredMessageCount + delta, inConversation: conversation.id)
        }
        try Task.checkCancellation()
        guard await store.conversationSnapshot().id == conversation.id else { throw CancellationError() }

        // 对时间范围概览问题，当前检索到的时间线是唯一事实来源。
        // 不带入先前助手的结论，避免旧的“没有记忆”回答被模型机械复述。
        let fallbackPersonal = skipPersonalContext
            ? PersonalMemorySelection(text: "", claimIDs: [], personaDimensions: [], sourceIDs: [])
            : PersonalMemoryContext.resolve(
                in: state,
                question: retrievalText,
                topicIDs: Set([scope.topicID].compactMap { $0 }),
                conversationID: sessionID,
                includesObservations: state.allowsModelTextProcessing,
                includeChatFeedback: true
            )
        let basePreferences: String? = if skipPersonalContext {
            nil
        } else if !fallbackPersonal.text.isEmpty {
            fallbackPersonal.text
        } else {
            retrieval.preferences
        }
        let combinedPreferences = [basePreferences, retryFeedback?.guidanceText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let effectivePreferences: String? = combinedPreferences.isEmpty ? nil : combinedPreferences
        let requiresFreshEvidenceTurn = timeRange != nil
        let request = LLMRequest(
            question: question,
            context: plan.evidence,
            conversationSummary: requiresFreshEvidenceTurn ? nil : plan.rollingSummary,
            supplementaryContext: effectivePreferences,
            recentMessages: requiresFreshEvidenceTurn ? [] : plan.recentMessages
        )
        let response: LLMAnswer
        var localMissingReviewDays: [Date] = []

        switch state.allowsModelTextProcessing ? state.llmConfiguration.provider : .localOnly {
        case .localOnly:
            let recordIDs = plan.evidence.flatMap { retrieval.sourceIDs[$0.id] ?? [$0.id] }.memoryUnique()
            let extracted = InterpretedEvidence(state: state).entries(forRecords: recordIDs, reviews: state.dailySummaries)
            var entries = extracted.entries
            var uncovered: [CaptureRecord] = []
            for record in extracted.uncovered {
                // Legacy manual text fixtures without textOrigin/screenshot/OCR recognition stay readable offline,
                // while all screenOCR / screenshot captures remain strictly unexpanded.
                if record.textOrigin == nil, record.imageRelativePath == nil, !record.hadRecognitionData,
                   record.eventTemplate == .manualMoment {
                    let clean = privacyEngine.redact(
                        String(ExtractiveMemoryResponder.stripInternalAnnotations(record.correctedText ?? record.ocrText).prefix(600))
                    )
                    if !clean.isEmpty {
                        entries.append(InterpretedEvidence.Entry(
                            id: record.id,
                            day: Calendar.current.startOfDay(for: record.createdAt),
                            label: record.sourceAppName ?? "记录",
                            text: clean,
                            sourceIDs: [record.id]
                        ))
                        continue
                    }
                }
                uncovered.append(record)
            }
            let summariesByID = Dictionary(
                state.dailySummaries.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for item in plan.evidence where item.sourceBundleIdentifier == "im.recall.daily-summary" {
                guard let summary = summariesByID[item.id] else { continue }
                let structured = InterpretedEvidence(state: state).entries(of: summary, budget: 2_000)
                if !structured.isEmpty {
                    for entry in structured where !entries.contains(where: { $0.id == entry.id }) {
                        entries.append(entry)
                    }
                } else {
                    let body = privacyEngine.redact(String(summary.content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600)))
                    guard !body.isEmpty, !entries.contains(where: { $0.id == summary.id }) else { continue }
                    let sources = summary.sourceCaptureIDs.isEmpty ? [summary.id] : summary.sourceCaptureIDs
                    entries.append(InterpretedEvidence.Entry(
                        id: summary.id,
                        day: Calendar.current.startOfDay(for: summary.day),
                        label: "每日回顾",
                        text: body,
                        sourceIDs: sources
                    ))
                }
            }
            let claimsByID = Dictionary(
                state.memoryKnowledge.claims.filter { $0.usable() }.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for item in plan.evidence where item.sourceBundleIdentifier == "im.recall.memory-claim" {
                guard let sources = retrieval.sourceIDs[item.id], !sources.isEmpty,
                      !entries.contains(where: { $0.id == item.id }) else { continue }
                let cleanText: String
                let entryDay: Date
                let entryLabel: String
                if let claim = claimsByID[item.id] {
                    let title = claim.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let body = claim.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    var composed = (!title.isEmpty && !body.localizedCaseInsensitiveContains(title))
                        ? "[\(title)] \(body)"
                        : (body.isEmpty ? title : body)
                    if let nextAction = claim.nextAction?.trimmingCharacters(in: .whitespacesAndNewlines), !nextAction.isEmpty {
                        composed += RecallLocalization.both("（后续行动：\(nextAction)）", " (Next: \(nextAction))")
                    }
                    cleanText = privacyEngine.redact(String(composed.prefix(600)))
                    entryDay = Calendar.current.startOfDay(for: claim.date)
                    entryLabel = claim.kind.title
                } else {
                    cleanText = privacyEngine.redact(String(ExtractiveMemoryResponder.stripInternalAnnotations(item.ocrText).prefix(600)))
                    entryDay = Calendar.current.startOfDay(for: item.createdAt)
                    entryLabel = item.sourceAppName ?? "主题"
                }
                guard !cleanText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                entries.append(InterpretedEvidence.Entry(
                    id: item.id,
                    day: entryDay,
                    label: entryLabel,
                    text: cleanText,
                    sourceIDs: sources
                ))
            }
            entries = Array(InterpretedEvidence.deduplicate(entries).prefix(30))
            let uncoveredDays = Array(Set(uncovered.map { Calendar.current.startOfDay(for: $0.createdAt) })).sorted()
            if !entries.isEmpty {
                localMissingReviewDays = uncoveredDays
                response = ExtractiveMemoryResponder().answer(to: question, entries: entries, missingReviewDays: uncoveredDays)
            } else if !uncovered.isEmpty {
                localMissingReviewDays = uncoveredDays
                let formatter = DateFormatter()
                formatter.dateFormat = RecallLocalization.both("M月d日", "MMM d")
                let list = uncoveredDays.map { formatter.string(from: $0) }.joined(separator: RecallLocalization.both("、", ", "))
                let note = RecallLocalization.both(
                    "命中的记录分布在 \(list)，目前都还是尚未生成每日回顾的屏幕截图。本地离线模式下不直接展开原始屏幕文字；你可以点击下方来源查看原图，或在开启模型后补生成每日回顾。",
                    "Matching records on \(list) are screen captures without a daily review yet. Raw screen text is not expanded in offline mode; open the sources below or enable a model to generate daily reviews."
                )
                response = LLMAnswer(content: note, citedCaptureIDs: uncovered.map(\.id).memoryUnique())
            } else {
                response = ExtractiveMemoryResponder().answer(to: question, entries: [])
            }
        case .openAICompatible, .anthropicCompatible:
            // Same rule as the agent: only interpreted items go to the model, never raw screen text.
            let recordIDs = plan.evidence.flatMap { retrieval.sourceIDs[$0.id] ?? [$0.id] }.memoryUnique()
            var entries = InterpretedEvidence(state: state).entries(forRecords: recordIDs, reviews: state.dailySummaries).entries
            for item in plan.evidence where item.sourceBundleIdentifier == "im.recall.memory-claim" {
                guard let sources = retrieval.sourceIDs[item.id], !sources.isEmpty,
                      !entries.contains(where: { $0.id == item.id }) else { continue }
                entries.append(InterpretedEvidence.Entry(
                    id: item.id,
                    day: Calendar.current.startOfDay(for: item.createdAt),
                    label: item.sourceAppName ?? "主题",
                    text: privacyEngine.redact(String(item.ocrText.prefix(600))),
                    sourceIDs: sources
                ))
            }
            entries = Array(entries.prefix(30))
            // A missing credential is reported even when there is nothing to send.
            let base = if let model { model } else { try await store.modelResponder() }
            if entries.isEmpty { response = LLMAnswer(content: AnswerGrounding.noEvidence, citedCaptureIDs: []); break }
            let beforeCloud = await store.snapshot()
            guard state.allowsModelTextProcessing, beforeCloud.allowsModelTextProcessing else {
                throw LLMError.serviceError("请先在设置中启用本机模型或允许云端模型使用。")
            }
            guard beforeCloud.privacy.excludedBundleIdentifiers == state.privacy.excludedBundleIdentifiers,
                  beforeCloud.memoryKnowledgeSettings == state.memoryKnowledgeSettings,
                  Set(state.captures.map(\.id)).isSubset(of: Set(beforeCloud.captures.map(\.id))),
                  beforeCloud.matterCorrections.map(\.id) == state.matterCorrections.map(\.id),
                  SummaryFeedbackLearning.revision(in: beforeCloud) == SummaryFeedbackLearning.revision(in: state),
                  beforeCloud.memoryKnowledge.suppressedKeys == state.memoryKnowledge.suppressedKeys else {
                throw LLMError.serviceError("记忆或隐私设置已更新，请重新提问。")
            }
            guard beforeCloud.llmConfiguration == state.llmConfiguration else { throw CredentialError.unavailable }
            let safeSummary = request.conversationSummary.map(privacyEngine.redact)
            let safeRecentMessages = request.recentMessages.map { message in
                var copy = message
                copy.content = privacyEngine.redact(copy.content)
                return copy
            }
            let cloudRequest = LLMRequest(
                question: question + "\n\n" + AskAgent.answerRules,
                context: entries.map(\.record),
                conversationSummary: safeSummary,
                supplementaryContext: request.supplementaryContext.map(privacyEngine.redact),
                recentMessages: safeRecentMessages,
                outputTokenLimit: 3_000
            )
            let modelStarted = clock.now
            let responder = LiveMemoryResponder(base: base, store: store, original: originalState, originalCaptureRevision: originalCaptureRevision)
            let cloudAnswer = try await responder.answerCancellably(to: cloudRequest)
            await onStep?("model", Self.milliseconds(from: modelStarted, clock: clock))
            let checked = try await AnswerGrounding.verify(draft: cloudAnswer.content, question: question, entries: entries, responder: responder, onStatus: onStatus)
            response = LLMAnswer(content: checked.content, citedCaptureIDs: checked.sourceIDs)
        }

        let latestState = await store.snapshot()
        guard latestState.allowsModelTextProcessing == state.allowsModelTextProcessing,
              latestState.privacy.excludedBundleIdentifiers == state.privacy.excludedBundleIdentifiers,
              latestState.llmConfiguration == state.llmConfiguration,
              latestState.matterCorrections.map(\.id) == originalState.matterCorrections.map(\.id),
              SummaryFeedbackLearning.revision(in: latestState) == SummaryFeedbackLearning.revision(in: originalState),
              Set(state.captures.map(\.id)).isSubset(of: Set(latestState.captures.map(\.id))) else {
            throw LLMError.serviceError("记忆已更正或删除，请重新提问以使用最新内容。")
        }
        let activePreferenceSources = skipPersonalContext ? [] : retrieval.preferenceSourceIDs
        let usedSourceIDs = Set(plan.evidence.flatMap { retrieval.sourceIDs[$0.id] ?? [$0.id] } + activePreferenceSources)
        let legacyIDs = Set(state.dailySummaries.filter { $0.sourceCaptureIDs.isEmpty }.map(\.id)).intersection(usedSourceIDs)
        guard legacyIDs.isSubset(of: Set(latestState.dailySummaries.map(\.id))) else { throw LLMError.serviceError("历史回顾已更新，请重新提问。") }
        let currentSources = latestState.analysisCaptures(for: usedSourceIDs)
        let changedSource = state.captures.contains { source in
            guard usedSourceIDs.contains(source.id) else { return false }
            guard let current = currentSources[source.id] else { return true }
            return MemoryKnowledgeEngine.version(of: source, corrections: state.matterCorrections)
                != MemoryKnowledgeEngine.version(of: current, corrections: latestState.matterCorrections)
        }
        let personalBefore = fullState.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.usable() }
        let personalAfter = latestState.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.usable() }
        guard !changedSource, state.memoryKnowledgeSettings == latestState.memoryKnowledgeSettings,
              Set(personalBefore.map(\.id)) == Set(personalAfter.map(\.id)),
              state.memoryKnowledge.suppressedKeys == latestState.memoryKnowledge.suppressedKeys,
              MemoryKnowledgeEngine().sourcesUsable(Set(activePreferenceSources), in: latestState, knowledge: latestState.memoryKnowledge) else {
            throw LLMError.serviceError("记忆或约定已更新，请重新提问以使用最新内容。")
        }
        let formattedContent = ChatResponseFormatter().format(response.content)
        let citations = response.citedCaptureIDs.flatMap { id in retrieval.sourceIDs[id] ?? [id] }.memoryUnique()
        var assistantMessage = ConversationMessage(role: .assistant, content: formattedContent, citations: citations)
        if !localMissingReviewDays.isEmpty {
            assistantMessage.missingReviewDays = localMissingReviewDays
        }
        if scope.isRestricted && citations.isEmpty && localMissingReviewDays.isEmpty {
            assistantMessage.suggestsBroadeningScope = true
        }
        if !skipPersonalContext,
           response.content != AnswerGrounding.noEvidence,
           !AnswerGrounding.isNoEvidenceReply(response.content),
           !AnswerGrounding.isFallbackReply(response.content),
           !citations.isEmpty {
            if !fallbackPersonal.claimIDs.isEmpty { assistantMessage.appliedMemoryClaimIDs = fallbackPersonal.claimIDs }
            if !fallbackPersonal.personaDimensions.isEmpty { assistantMessage.appliedPersonaDimensions = fallbackPersonal.personaDimensions }
            if !fallbackPersonal.appliedStyleBadges.isEmpty { assistantMessage.appliedStyleBadges = fallbackPersonal.appliedStyleBadges }
        }
        if scope.topicID == nil, AskAgent.isTopicShift(question: question, history: scopedSessionHistory.messages) {
            assistantMessage.startedNewTopic = true
        }
        if !priorRevisions.isEmpty {
            var versions = Array(priorRevisions.suffix(4))
            versions.append(assistantMessage.asRevision())
            assistantMessage.revisions = versions
            assistantMessage.activeRevisionIndex = versions.count - 1
        }
        try Task.checkCancellation()
        try await store.addAnswer(assistantMessage, inConversation: conversation.id, topicID: scope.topicID)
        return assistantMessage
    }

    private func cloudAgentAnswer(
        question: String,
        conversationID: UUID,
        sessionID: UUID,
        userMessageID: UUID,
        scope: MemoryQueryScope,
        fullState: RecallState,
        state: RecallState,
        originalState: RecallState,
        originalCaptureRevision: UInt64,
        textIndex: CaptureTextIndex?,
        model: (any LLMResponding)?,
        limits: AskLimits,
        skipPersonalContext: Bool,
        retryFeedback: ChatRetryFeedback?,
        priorRevisions: [ConversationMessageRevision],
        onPartial: (@MainActor @Sendable (String) -> Void)?,
        onStatus: (@MainActor @Sendable (String) -> Void)?,
        onStep: (@MainActor @Sendable (String, Int) -> Void)?,
        onEvidencePreview: (@MainActor @Sendable ([ChatEvidencePreviewItem]) -> Void)?,
        onRetrievalWarning: (@MainActor @Sendable () -> Void)?,
        onEvidenceReady: (@MainActor @Sendable (Int) -> Void)?
    ) async throws -> ConversationMessage? {
        let live = await store.snapshot()
        guard live.allowsModelTextProcessing,
              model != nil || live.llmConfiguration.hasCredential else { return nil }
        guard live.privacy.excludedBundleIdentifiers == originalState.privacy.excludedBundleIdentifiers,
              live.memoryKnowledgeSettings == originalState.memoryKnowledgeSettings,
              Set(originalState.captures.map(\.id)).isSubset(of: Set(live.captures.map(\.id))),
              live.matterCorrections.map(\.id) == originalState.matterCorrections.map(\.id),
              SummaryFeedbackLearning.revision(in: live) == SummaryFeedbackLearning.revision(in: originalState),
              live.memoryKnowledge.suppressedKeys == originalState.memoryKnowledge.suppressedKeys else {
            throw LLMError.serviceError("记忆或隐私设置已更新，请重新提问。")
        }
        guard live.llmConfiguration == originalState.llmConfiguration else { throw CredentialError.unavailable }
        let rawHistory = fullState.messages.filter { $0.id != userMessageID }
        let scopedHistory = Self.scopedDialogueHistory(
            from: rawHistory,
            scope: scope,
            allowedCaptureIDs: Set(state.captures.map(\.id))
        )
        var effectiveSummary = scopedHistory.droppedAny ? nil : fullState.conversationSummary
        var effectiveCovered = scopedHistory.droppedAny ? 0 : min(max(fullState.conversationSummaryCoveredMessageCount ?? 0, 0), scopedHistory.messages.count)
        if !scopedHistory.droppedAny, scopedHistory.messages.count - effectiveCovered > contextManager.maxRecentMessages {
            let rolled = contextManager.plan(
                history: scopedHistory.messages,
                existingSummary: effectiveSummary,
                coveredMessageCount: effectiveCovered,
                retrievedEvidence: [],
                question: question
            )
            effectiveSummary = rolled.rollingSummary
            effectiveCovered = rolled.coveredMessageCount
            let delta = max(0, originalState.messages.count - scopedHistory.messages.count)
            try? await store.updateConversationSummary(rolled.rollingSummary, coveredMessageCount: rolled.coveredMessageCount + delta, inConversation: conversationID)
        }
        let previousSources = await store.lastCitedSourceIDs()
        let outcome: AskTranscript
        do {
            let base = if let model { model } else { try await store.modelResponder() }
            let responder = LiveMemoryResponder(base: base, store: store, original: originalState, originalCaptureRevision: originalCaptureRevision)
            outcome = try await AskAgent.answer(
                question: question, conversationID: sessionID, scoped: state, scope: scope, textIndex: textIndex, responder: responder,
                history: scopedHistory.messages, conversationSummary: effectiveSummary, coveredMessageCount: effectiveCovered,
                previousSourceIDs: previousSources, limits: limits, skipPersonalContext: skipPersonalContext, retryFeedback: retryFeedback,
                onPartial: onPartial, onStatus: onStatus, onStep: onStep, onEvidencePreview: onEvidencePreview
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await onRetrievalWarning?()
            return nil
        }
        await onEvidenceReady?(outcome.citations.count)
        let latestState = await store.snapshot()
        guard latestState.allowsModelTextProcessing == originalState.allowsModelTextProcessing,
              latestState.privacy.excludedBundleIdentifiers == originalState.privacy.excludedBundleIdentifiers,
              latestState.llmConfiguration == originalState.llmConfiguration,
              latestState.matterCorrections.map(\.id) == originalState.matterCorrections.map(\.id),
              SummaryFeedbackLearning.revision(in: latestState) == SummaryFeedbackLearning.revision(in: originalState),
              Set(state.captures.map(\.id)).isSubset(of: Set(latestState.captures.map(\.id))) else {
            throw LLMError.serviceError("记忆已更正或删除，请重新提问以使用最新内容。")
        }
        let usedSourceIDs = Set(outcome.inspectedSourceIDs)
        let legacyIDs = Set(state.dailySummaries.filter { $0.sourceCaptureIDs.isEmpty }.map(\.id)).intersection(usedSourceIDs)
        guard legacyIDs.isSubset(of: Set(latestState.dailySummaries.map(\.id))) else { throw LLMError.serviceError("历史回顾已更新，请重新提问。") }
        let currentSources = latestState.analysisCaptures(for: usedSourceIDs)
        let changedSource = state.captures.contains { source in
            guard usedSourceIDs.contains(source.id) else { return false }
            guard let current = currentSources[source.id] else { return true }
            return MemoryKnowledgeEngine.version(of: source, corrections: state.matterCorrections)
                != MemoryKnowledgeEngine.version(of: current, corrections: latestState.matterCorrections)
        }
        let personalBefore = fullState.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.usable() }
        let personalAfter = latestState.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.usable() }
        guard !changedSource, state.memoryKnowledgeSettings == latestState.memoryKnowledgeSettings,
              Set(personalBefore.map(\.id)) == Set(personalAfter.map(\.id)),
              state.memoryKnowledge.suppressedKeys == latestState.memoryKnowledge.suppressedKeys else {
            throw LLMError.serviceError("记忆或约定已更新，请重新提问以使用最新内容。")
        }
        guard await store.conversationSnapshot().id == conversationID else { throw CancellationError() }
        var message = ConversationMessage(role: .assistant, content: ChatResponseFormatter().format(outcome.content), citations: outcome.citations.memoryUnique())
        if !outcome.missingReviewDays.isEmpty { message.missingReviewDays = outcome.missingReviewDays.sorted() }
        if scope.isRestricted && message.citations.isEmpty && (message.missingReviewDays?.isEmpty ?? true) && !outcome.isDirectReply {
            message.suggestsBroadeningScope = true
        }
        if !outcome.appliedClaimIDs.isEmpty { message.appliedMemoryClaimIDs = outcome.appliedClaimIDs }
        if !outcome.appliedPersonaDimensions.isEmpty { message.appliedPersonaDimensions = outcome.appliedPersonaDimensions }
        if !outcome.appliedStyleBadges.isEmpty { message.appliedStyleBadges = outcome.appliedStyleBadges }
        if outcome.didShiftTopic { message.startedNewTopic = true }
        if !priorRevisions.isEmpty {
            var versions = Array(priorRevisions.suffix(4))
            versions.append(message.asRevision())
            message.revisions = versions
            message.activeRevisionIndex = versions.count - 1
        }
        try Task.checkCancellation()
        try await store.addAnswer(message, inConversation: conversationID, topicID: scope.topicID)
        return message
    }

    /// 过滤当前 Session 中超出显式检索范围的助手结论，同时完整保留用户提问与同范围内的助手回复（解决选最近 N 天导致多轮上下文全丢的问题）。
    private static func scopedDialogueHistory(
        from messages: [ConversationMessage],
        scope: MemoryQueryScope,
        allowedCaptureIDs: Set<UUID>
    ) -> (messages: [ConversationMessage], droppedAny: Bool) {
        guard scope.isRestricted else { return (messages, false) }
        let hasDateBound = scope.start != nil || scope.end != nil || scope.recentDays != nil
        var dropped = false
        let kept = messages.filter { message in
            switch message.role {
            case .user, .system:
                return true
            case .assistant:
                if message.citations.isEmpty {
                    if hasDateBound {
                        dropped = true
                        return false
                    }
                    return true
                }
                let inScope = Set(message.citations).isSubset(of: allowedCaptureIDs)
                if !inScope { dropped = true }
                return inScope
            }
        }
        return (kept, dropped)
    }

    private func compactSession(
        focus: String,
        model: (any LLMResponding)?,
        onStatus: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> ConversationMessage {
        let snapshot = await store.conversationSnapshotWithRevision()
        let state = snapshot.state
        let existingSummary = state.conversationSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExistingSummary = !(existingSummary?.isEmpty ?? true)
        let allDialogue = state.messages.filter { $0.role == .user || $0.role == .assistant }

        guard !allDialogue.isEmpty else {
            let notice = ConversationMessage(
                role: .system,
                content: RecallLocalization.both("当前会话还没有可压缩的对话内容。", "There are no messages to compact in this session yet.")
            )
            try await store.addMessage(notice, inConversation: snapshot.id)
            return notice
        }

        let covered = hasExistingSummary
            ? min(max(state.conversationSummaryCoveredMessageCount ?? 0, 0), state.messages.count)
            : 0
        let rawUncompacted = Array(state.messages[covered...].filter { $0.role == .user || $0.role == .assistant })
        let recompactWithFocus = rawUncompacted.isEmpty && !focus.isEmpty
        let uncompacted = recompactWithFocus ? allDialogue : rawUncompacted
        let baseSummary = recompactWithFocus ? nil : existingSummary

        guard !uncompacted.isEmpty else {
            let notice = ConversationMessage(
                role: .system,
                content: RecallLocalization.both("当前会话上下文已是最新压缩状态，无需重复压缩。", "Conversation context is already compacted.")
            )
            try await store.addMessage(notice, inConversation: snapshot.id)
            try await store.updateConversationSummary(existingSummary, coveredMessageCount: state.messages.count + 1)
            return notice
        }

        let fallbackSummary = contextManager.buildCompactSummary(
            existingSummary: baseSummary,
            messages: uncompacted,
            focus: focus
        )

        var chosenSummary = fallbackSummary
        if state.allowsModelTextProcessing,
           (model != nil || state.llmConfiguration.hasCredential) {
            await onStatus?(RecallLocalization.both("正在压缩当前对话上下文…", "Compacting conversation context…"))
            do {
                let base = if let model { model } else { try await store.modelResponder() }
                let responder = LiveMemoryResponder(
                    base: base,
                    store: store,
                    original: state,
                    originalCaptureRevision: snapshot.captureRevision
                )
                let redactedTurns = uncompacted.map { msg -> String in
                    let prefix = msg.role == .user ? "用户" : "助手"
                    return "\(prefix)：\(privacyEngine.redact(msg.content.bounded(to: 600)))"
                }.joined(separator: "\n")
                let priorBlock = baseSummary.map { "已有摘要：\n\(privacyEngine.redact($0.bounded(to: 1_000)))\n\n" } ?? ""
                let focusRule = focus.isEmpty ? "" : "\n重点保留方向：\(privacyEngine.redact(focus.bounded(to: 120)))。"
                let prompt = """
                请将以下当前会话的历史对话压缩成一份紧凑的上下文摘要（不超过 350 字，使用简明要点列表）。
                要求：保留用户的核心问题意图、已确认的事实结论（含关键时间/事项名）以及尚未解决的追问焦点；只做客观归纳，不编造对话以外的内容，不输出额外寒暄。\(focusRule)

                \(priorBlock)新增对话：
                \(redactedTurns)
                """
                let response = try await responder.answerCancellably(
                    to: LLMRequest(
                        question: prompt,
                        context: [],
                        purpose: .chat,
                        outputTokenLimit: 600,
                        reducesReasoning: true
                    )
                )
                let cleaned = privacyEngine.redact(AnswerGrounding.stripThinking(response.content))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    chosenSummary = cleaned.bounded(to: 1_800)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 自动回退到本地确定性压缩摘要，保证 /compact 始终可用。
                chosenSummary = fallbackSummary
            }
        }

        return try await store.compactConversation(
            summary: chosenSummary,
            compactedCount: uncompacted.count,
            inConversation: snapshot.id
        )
    }

    private func handleReminderIntent(
        _ intent: ChatReminderIntent,
        conversationID: UUID,
        topicID: String?,
        scheduleReminder: (@Sendable (ReminderCandidate) async throws -> String?)?,
        cancelScheduledReminder: (@Sendable (ReminderCandidate) async -> Void)?
    ) async throws -> ConversationMessage {
        let semanticKey = String(
            intent.title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
        var candidate = ReminderCandidate(
            title: intent.title,
            detail: intent.detail,
            dueAt: intent.dueAt,
            sourceCaptureIDs: intent.sourceCaptureIDs,
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: intent.recurrence,
            semanticKey: semanticKey
        )
        // Persist durable proposed record first so notification permission denial or failure never loses user input.
        try await store.updateReminder(candidate)

        let formattedDue = intent.dueAt.formatted(date: .abbreviated, time: .shortened)
        let recurrenceSuffix = intent.recurrence == .none ? "" : RecallLocalization.both("（\(intent.recurrence.title)）", " (\(intent.recurrence.title))")

        if intent.hasExplicitTime {
            var notificationIssue: String?
            if let scheduleReminder {
                let scheduledCandidate = ReminderTimeline.rescheduling(candidate, dueAt: intent.dueAt, recurrence: intent.recurrence)
                do {
                    notificationIssue = try await scheduleReminder(scheduledCandidate)
                } catch {
                    notificationIssue = error.localizedDescription
                }
                if notificationIssue == nil {
                    candidate = scheduledCandidate
                    var profile = await store.snapshot().reminderLearningProfile
                    profile.record(.confirmed(hour: Calendar.current.component(.hour, from: intent.dueAt)), semanticKey: semanticKey)
                    do {
                        try await store.updateReminder(candidate, learningProfile: profile)
                    } catch {
                        await cancelScheduledReminder?(scheduledCandidate)
                        throw error
                    }
                }
            } else {
                notificationIssue = RecallLocalization.both("系统通知尚未安排，已保存在‘待确认’。", "Notifications are not scheduled yet; saved under To confirm.")
            }

            let content: String
            if let issue = notificationIssue {
                content = RecallLocalization.both(
                    "已将提醒「\(intent.title)」保存到**待确认**（预设时间：\(formattedDue)\(recurrenceSuffix)）。\(issue)",
                    "Saved reminder “\(intent.title)” to **To confirm** (\(formattedDue)\(recurrenceSuffix)). \(issue)"
                )
            } else {
                content = RecallLocalization.both(
                    "已为你安排定时提醒：**\(intent.title)**，将在 **\(formattedDue)**\(recurrenceSuffix) 通知你。你可以直接点击下方按钮改时间或撤销。",
                    "Scheduled reminder **\(intent.title)** for **\(formattedDue)**\(recurrenceSuffix). Use the controls below to reschedule or undo."
                )
            }

            var message = ConversationMessage(
                role: .assistant,
                content: content,
                citations: intent.sourceCaptureIDs
            )
            message.reminderAttachment = ChatReminderAttachment(
                reminderID: candidate.id,
                title: candidate.title,
                detail: candidate.detail,
                dueAt: intent.dueAt,
                recurrence: intent.recurrence,
                mode: .scheduledDirectly,
                notificationIssue: notificationIssue
            )
            try await store.addAnswer(message, inConversation: conversationID, topicID: topicID)
            return message
        } else {
            let content = RecallLocalization.both(
                "已为你准备好提醒草稿：**\(intent.title)**。未识别到具体时间点，已先预填 **\(formattedDue)**\(recurrenceSuffix)，点击下方确认即可生效，也可直接调整时间。",
                "Prepared reminder draft **\(intent.title)**. Pick or confirm a time below (prefilled **\(formattedDue)**\(recurrenceSuffix)) to schedule it."
            )
            var message = ConversationMessage(
                role: .assistant,
                content: content,
                citations: intent.sourceCaptureIDs
            )
            message.reminderAttachment = ChatReminderAttachment(
                reminderID: candidate.id,
                title: candidate.title,
                detail: candidate.detail,
                dueAt: intent.dueAt,
                recurrence: intent.recurrence,
                mode: .needsTimeConfirmation,
                notificationIssue: nil
            )
            try await store.addAnswer(message, inConversation: conversationID, topicID: topicID)
            return message
        }
    }

    private static func milliseconds(from start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let parts = start.duration(to: clock.now).components
        return Int(truncatingIfNeeded: parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    /// When a cloud question covers today and today has unorganized screen captures (either no review yet, or newer captures
    /// after an earlier review today), refreshes today's structured daily review first so mid-day summaries never miss today.
    /// Any model/validation failure degrades silently to existing reviews rather than blocking the chat turn.
    private func refreshTodayReviewIfNeeded(
        question: String,
        scope: MemoryQueryScope,
        questionRange: ResolvedMemoryTimeRange?,
        originalState: RecallState,
        model: (any LLMResponding)?,
        clock: ContinuousClock,
        onStatus: (@MainActor @Sendable (String) -> Void)?,
        onStep: (@MainActor @Sendable (String, Int) -> Void)?
    ) async {
        let now = Date.now
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        if let scopeEnd = scope.end, scopeEnd <= todayStart { return }
        if let questionRange, questionRange.endDate <= todayStart { return }

        let live = await store.snapshot()
        guard live.allowsModelTextProcessing,
              model != nil || live.llmConfiguration.hasCredential,
              live.privacy.excludedBundleIdentifiers == originalState.privacy.excludedBundleIdentifiers,
              live.llmConfiguration == originalState.llmConfiguration,
              live.matterCorrections.map(\.id) == originalState.matterCorrections.map(\.id) else { return }

        let windowStart = max(todayStart, max(scope.start ?? todayStart, questionRange?.startDate ?? todayStart))
        let windowEnd = min(now, min(scope.end ?? now, questionRange?.endDate ?? now))
        guard windowStart < windowEnd else { return }

        let prepared = live.correctedForAnalysis()
        let coveredIDs = Set(live.dailyReview(on: todayStart, calendar: calendar)?.sourceCaptureIDs ?? [])
        let interpreter = InterpretedEvidence(state: prepared, calendar: calendar)
        let topicSources: Set<UUID>? = scope.topicID.map { id in
            Set(prepared.memoryKnowledge.claims.filter { $0.subjectID == id || ($0.scope == .project && $0.scopeID == id) }.flatMap(\.sourceIDs))
                .union(scope.topicEvidenceIDs ?? [])
                .union(prepared.topicGroups.filter { $0.id == id }.flatMap { group in
                    prepared.memoryKnowledge.claims.filter { group.memberIDs.contains($0.subjectID) }.flatMap(\.sourceIDs)
                })
        }
        let uncoveredToday = EvidenceAccess.records(prepared).filter { record in
            let participates = prepared.rules.first { $0.template == record.eventTemplate }?.participatesInChat ?? true
            guard participates,
                  record.createdAt >= windowStart,
                  record.createdAt < windowEnd,
                  !record.searchableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !coveredIDs.contains(record.id),
                  topicSources == nil || topicSources!.contains(record.id) else { return false }
            return interpreter.entry(for: record) == nil
        }
        guard !uncoveredToday.isEmpty else { return }

        let isBroadOverview = AskAgent.overviewArguments(question, now: now, calendar: calendar) != nil
        let isDatedMemorySpan = AskAgent.datedSpanArguments(question, now: now, calendar: calendar) != nil
        let isScopedMemoryInquiry = (scope.topicID != nil || scope.start != nil || scope.recentDays != nil)
            && AskAgent.hasMemorySpanCue(question)
        // Never hijack unscoped general conversation (e.g. "你好啊", "帮我写段 Swift") into a blocking
        // full-day daily-review synthesis just because a raw OCR screenshot today contains a common word.
        guard isBroadOverview || isDatedMemorySpan || isScopedMemoryInquiry else { return }

        if !isBroadOverview && scope.topicID == nil {
            let baseTerms = QuestionTerms.topicTerms(question)
            let genericOverviewWords: Set<String> = [
                "总结", "回顾", "汇总", "概览", "事情", "工作", "日常", "近期", "最近",
                "summary", "recap", "overview"
            ]
            let specificTerms = baseTerms.filter { term in
                !term.allSatisfy(\.isNumber) && !genericOverviewWords.contains(term.lowercased())
            }
            if !specificTerms.isEmpty {
                let expandedTerms = AboutMeLexicon.expandedSearchTerms(for: question, baseTerms: specificTerms, in: prepared)
                guard !expandedTerms.isEmpty else { return }
                let matchedToday: Bool
                if let textIndex = await store.captureTextIndex() {
                    let ids = Set(textIndex.ids(matching: expandedTerms, start: windowStart, end: windowEnd, limit: 20))
                    matchedToday = uncoveredToday.contains { ids.contains($0.id) }
                } else {
                    matchedToday = uncoveredToday.contains { record in
                        expandedTerms.contains { record.searchableText.localizedCaseInsensitiveContains($0) }
                    }
                }
                guard matchedToday else { return }
            }
        }

        do {
            try Task.checkCancellation()
            let responder = if let model { model } else { try await store.modelResponder() }
            await onStatus?(RecallLocalization.both("正在整理今日最新记录…", "Organizing today's latest records…"))
            let started = clock.now
            let period = ReviewPeriod(start: todayStart, end: windowEnd, timeZoneIdentifier: calendar.timeZone.identifier)
            _ = try await store.generateDirectDailyReview(
                day: todayStart,
                period: period,
                responder: responder,
                policy: .replaceExisting,
                expectedConfiguration: live.llmConfiguration,
                expectedPrivacy: live.privacy
            )
            await onStep?("today-review", Self.milliseconds(from: started, clock: clock))
        } catch {
            if !ModelCallCancellation.isCancellation(error) {
                await onStep?("today-review-fallback", 0)
            }
        }
    }

    /// Date and correction notes are for the model. Only the records that will actually be sent are copied.
    private func annotateForChat(_ capture: CaptureRecord, originals: RecallState) -> CaptureRecord {
        guard originals.captures.contains(where: { $0.id == capture.id }) else { return capture }
        var copy = capture
        let originalDate = originals.captures.first { $0.id == capture.id }?.createdAt ?? capture.createdAt
        let explicitDate = originals.matterCorrections.last { $0.kind == .eventDate && $0.evidenceIDs.contains(capture.id) }?.eventAt
        let dateNote = explicitDate.map { "用户确认发生时间：\($0.formatted())" } ?? "实际发生时间未确认，不能把记录时间当作发生时间。"
        let originalText = originals.captures.first { $0.id == capture.id }?.ocrText ?? capture.ocrText
        let correctionNote = SummaryFeedbackLearning.adjusted(capture, in: originals).ocrText != originalText ? "含用户反馈更正；原始截图文字仍保留在时间线。\n" : ""
        copy.ocrText = correctionNote + "记录时间：\(originalDate.formatted())；\(dateNote)\n" + copy.ocrText
        return copy
    }

    private func retrievalText(for question: String, history: [ConversationMessage]) -> String {
        let followUpMarkers = ["之前", "刚才", "上面", "前面", "继续", "这个", "那个", "它", "他", "她"]
        guard followUpMarkers.contains(where: question.contains),
              let previousQuestion = history.last(where: { $0.role == .user })?.content else {
            return question
        }
        return "\(previousQuestion) \(question)"
    }

    private func makeSearchableEvidence(from summary: DailySummary) -> CaptureRecord {
        let todoText = summary.todos.map { "\($0.title)：\($0.detail)" }.joined(separator: "\n")
        let governedContent = summary.items.isEmpty ? summary.content : DailySummaryItemParser.markdown(from: summary.items)
        let provenance = summary.sourceCaptureIDs.isEmpty ? "历史总结（未关联原始来源，内容仍需核实）" : "每日总结（派生内容，可查原始来源）"
        let text = [provenance, governedContent, todoText].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return CaptureRecord(
            id: summary.id,
            eventTemplate: .dailyReview,
            createdAt: summary.day,
            sourceAppName: "每日总结",
            sourceBundleIdentifier: "im.recall.daily-summary",
            contentHash: "daily-summary-\(summary.id.uuidString)",
            ocrText: text,
            summary: String(governedContent.prefix(300)),
            tags: ["每日总结"]
        )
    }

    private func makeSearchableEvidence(from episode: WorkEpisode) -> CaptureRecord {
        let text = [
            "项目：\(episode.projectName)",
            "事项：\(episode.title)",
            "目标：\(episode.intent)",
            "行动：\(episode.action)",
            episode.outcome.map { "结果：\($0)" },
            episode.nextAction.map { "下一步：\($0)" }
        ]
        .compactMap { $0 }
        .joined(separator: "\n")
        return CaptureRecord(
            id: episode.id,
            eventTemplate: .taskTransition,
            createdAt: episode.startedAt,
            sourceAppName: "工作片段",
            sourceBundleIdentifier: "im.recall.work-episode",
            contentHash: "work-episode-\(episode.id.uuidString)",
            ocrText: text,
            summary: episode.title,
            tags: [episode.projectName, episode.status.rawValue]
        )
    }

    private func makeSearchableEvidence(from memory: UserMemory) -> CaptureRecord {
        CaptureRecord(
            id: memory.id,
            eventTemplate: .manualMoment,
            createdAt: memory.updatedAt,
            sourceAppName: "长期记忆",
            sourceBundleIdentifier: "im.recall.user-memory",
            contentHash: "user-memory-\(memory.id.uuidString)",
            ocrText: "\(memory.kind.title)：\(memory.content)\n置信度：\(Int(memory.confidence * 100))%",
            summary: memory.content,
            tags: [memory.kind.title]
        )
    }

    /// 多日概览先保证日期覆盖：每个有记录的日期优先取每日总结，没有总结才取原始记录；
    /// 剩余名额再按检索得分补充原始证据，避免最近一天独占整个上下文。
    private func selectTemporalEvidence(
        from ranked: [CaptureRecord],
        limit: Int,
        calendar: Calendar = .current
    ) -> [CaptureRecord] {
        guard limit > 0 else { return [] }
        let grouped = Dictionary(grouping: ranked) { calendar.startOfDay(for: $0.createdAt) }
        let availableDays = grouped.keys.sorted(by: >)
        let coveredDays = evenlySpacedDays(from: availableDays, limit: limit)
        var selected: [CaptureRecord] = []
        var selectedIDs: Set<UUID> = []

        for day in coveredDays {
            let records = (grouped[day] ?? []).sorted { left, right in
                if left.eventTemplate == .dailyReview, right.eventTemplate != .dailyReview { return true }
                if left.eventTemplate != .dailyReview, right.eventTemplate == .dailyReview { return false }
                return left.createdAt > right.createdAt
            }
            if let anchor = records.first, selectedIDs.insert(anchor.id).inserted {
                selected.append(anchor)
            }
        }
        for record in ranked where selected.count < limit {
            if selectedIDs.insert(record.id).inserted { selected.append(record) }
        }
        return selected
    }

    private func evenlySpacedDays(from days: [Date], limit: Int) -> [Date] {
        guard days.count > limit, limit > 1 else { return Array(days.prefix(limit)) }
        return (0..<limit).map { index in
            let position = Double(index) * Double(days.count - 1) / Double(limit - 1)
            return days[Int(position.rounded())]
        }
    }

    private func claimsEvidenceIsEmpty(_ answer: String) -> Bool {
        let normalized = answer.replacingOccurrences(of: " ", with: "").lowercased()
        let emptyEvidencePhrases = [
            "记忆证据为空", "没有可用的记忆", "没有任何可用的记忆",
            "没有可用记忆", "没有相关的记忆", "没有相关记忆",
            "没有在本地记忆中找到", "无法回答这个问题"
        ]
        return emptyEvidencePhrases.contains { normalized.contains($0) }
    }

}

enum ConversationalReply {
    static func reply(to question: String) -> String? {
        let normalized = question
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
        switch normalized {
        case "hello", "hi", "hey", "hiya", "yo", "你好", "您好", "嗨", "哈喽", "在吗", "在么":
            return RecallLocalization.both(
                "你好。要查某天的记录、某件事的进展，或某段原文，直接说时间和关键词。",
                "Hello. To look something up, give me a date and a keyword."
            )
        case "谢谢", "感谢", "thanks", "thank you", "thx":
            return RecallLocalization.both(
                "不客气。需要查记录的话，说时间和关键词就行。",
                "You're welcome. A date and a keyword are enough when you want records."
            )
        case "你是谁", "who are you":
            return RecallLocalization.both(
                "我是 Recall。我可以根据你保存的本地记录回答；查具体事情时，先告诉我时间或关键词。",
                "I'm Recall. I can answer from the records saved on this Mac. For a specific event, start with a date or keyword."
            )
        default:
            return nil
        }
    }
}

/// 问一问的本地检索：筛选可参与问答的记录、按时间范围与词条索引取候选、按天或按相关性挑选。
/// 只读值计算，不含界面状态，可以在任意执行器上运行。
private struct RetrieveOutcome: Sendable {
    var plan: MemoryRetrievalPlan
    var annotated: [CaptureRecord]
    var textMatchIDs: (@Sendable ([String], Date?, Date?) -> [UUID])?
}

extension MemoryAssistant {
    private func retrieve(question: String, retrievalText: String, timeRange: ResolvedMemoryTimeRange?,
                          intent: MemoryQuestionIntent, state: RecallState, originalState: RecallState,
                          conversationID: UUID, textIndex: CaptureTextIndex?) async -> RetrieveOutcome {
        let participating = state.captures.filter { capture in
            let participates = state.rules.first(where: { $0.template == capture.eventTemplate })?.participatesInChat ?? true
            return participates && !state.privacy.excludedBundleIdentifiers.contains(capture.sourceBundleIdentifier ?? "")
        }
        let recordsAllowedInChat = participating.filter { capture in
            guard let timeRange else { return true }
            return capture.createdAt >= timeRange.startDate && capture.createdAt <= timeRange.endDate
        }
        let allowedIDs = Set(participating.map(\.id))
        let summaryEvidence = state.dailySummaries.filter {
            ($0.sourceCaptureIDs.isEmpty && state.matterCorrections.isEmpty) || (!$0.sourceCaptureIDs.isEmpty && Set($0.sourceCaptureIDs).isSubset(of: allowedIDs))
        }.map(makeSearchableEvidence)
        let episodeEvidence = state.episodes.filter { !$0.evidenceIDs.isEmpty && Set($0.evidenceIDs).isSubset(of: allowedIDs) }.map(makeSearchableEvidence)
        let durableMemoryEvidence = state.userMemories
            .filter { memory in
                state.memoryKnowledgeSettings.referencesEnabled && !memory.evidenceIDs.isEmpty && Set(memory.evidenceIDs).isSubset(of: allowedIDs) && (memory.status == .confirmed || (memory.status == .proposed && memory.confidence >= 0.75))
            }
            .map(makeSearchableEvidence)
        let searchableEvidence = recordsAllowedInChat + summaryEvidence + episodeEvidence + (timeRange == nil ? durableMemoryEvidence : [])
        // 多日概览靠日期覆盖，不靠“总结本周”这类词去扫每张截图的全文。
        let query = MemorySearchQuery(
            text: timeRange != nil && intent == .overview ? "" : retrievalText,
            startDate: timeRange?.startDate,
            endDate: timeRange?.endDate
        )
        // 多日问题必须先看到范围内的全部候选，再做按天覆盖；若提前截断，
        // 高频的今天记录仍会把较早日期挤出候选集。范围外的截图已经在上面排除。
        let searchLimit = timeRange == nil ? 64 : max(searchableEvidence.count, 1)
        // 截图文字在保存时已经写入词条索引。有索引时只取出命中的记录，不再逐条读全文。
        let results: [MemorySearchResult]
        let indexedIDs: [UUID]
        if let textIndex, !query.text.isEmpty {
            let derived = summaryEvidence + episodeEvidence + (timeRange == nil ? durableMemoryEvidence : [])
            let derivedResults = searchEngine.search(query, in: derived, limit: searchLimit)
            let terms = QuestionTerms.topicTerms(query.text)
            let matchLimit = timeRange == nil ? 80 : 400
            let ids = textIndex.ids(matching: terms, start: timeRange?.startDate, end: timeRange?.endDate, limit: matchLimit)
            let allowedByID = Dictionary(uniqueKeysWithValues: recordsAllowedInChat.map { ($0.id, $0) })
            let candidates = ids.compactMap { allowedByID[$0] }
            let captureResults = searchEngine.search(query, in: candidates, limit: searchLimit)
            var best: [UUID: MemorySearchResult] = [:]
            for result in derivedResults + captureResults {
                if best[result.capture.id]?.score ?? -1 < result.score { best[result.capture.id] = result }
            }
            results = best.values.sorted { lhs, rhs in
                lhs.score == rhs.score ? lhs.capture.createdAt > rhs.capture.createdAt : lhs.score > rhs.score
            }.prefix(searchLimit).map { $0 }
            indexedIDs = []
        } else {
            results = searchEngine.search(query, in: searchableEvidence, limit: searchLimit)
            indexedIDs = timeRange == nil ? await store.indexedCaptureIDs(matching: retrievalText, limit: 8) : []
        }
        let indexed = indexedIDs.compactMap { id in recordsAllowedInChat.first(where: { $0.id == id }) }
        var seen: Set<UUID> = []
        let relevantResults = timeRange != nil && intent != .overview
            ? results.filter { !$0.matchedTerms.isEmpty }
            : results
        let ranked = (indexed + relevantResults.map(\.capture)).filter { seen.insert($0.id).inserted }
        let retrieved = if let timeRange {
            selectTemporalEvidence(
                from: ranked,
                limit: min(max(timeRange.requestedDayCount * 2, 8), contextManager.maxEvidenceRecords)
            )
        } else {
            MemoryEvidenceSelector().select(ranked, question: retrievalText, limit: 12)
        }
        let annotated = retrieved.map { annotateForChat($0, originals: originalState) }
        let textMatchIDs: (@Sendable ([String], Date?, Date?) -> [UUID])?
        if let textIndex {
            textMatchIDs = { terms, start, end in textIndex.ids(matching: terms, start: start, end: end, limit: 40) }
        } else {
            textMatchIDs = nil
        }
        let plan = MemoryRetrievalEngine().plan(question: retrievalText, state: state, fallback: annotated,
            conversationID: conversationID, limit: contextManager.maxEvidenceRecords, trustLedger: true, alreadyCorrected: true, textMatchIDs: textMatchIDs)

        return RetrieveOutcome(plan: plan, annotated: annotated, textMatchIDs: textMatchIDs)
    }
}
