import AppKit
import Foundation
import Observation
import RecallKit

/// Isolated streaming state observed exclusively by the active chat response bubble,
/// so token-by-token updates never trigger `RecallAppModel.objectWillChange` across
/// unrelated tabs or message history rows.
@Observable
@MainActor
package final class ChatStreamState {
    var isThinking = false
    var typingMessageContent = ""
    /// Redacted interpreted memory previews located for the in-flight turn (never raw screen OCR).
    var evidencePreviews: [ChatEvidencePreviewItem] = []

    package init() {}
}

/// Captures a failed in-flight chat turn so the conversation timeline always renders an inline
/// recovery card with a one-click retry button instead of silently vanishing into blank space.
package struct FailedChatTurn: Equatable, Identifiable, Sendable {
    package var id: UUID
    package var userMessageID: UUID
    package var question: String
    package var reason: String
    package var skipPersonalContext: Bool
    package var retryFeedback: ChatRetryFeedback?
    package var priorRevisions: [ConversationMessageRevision]

    package init(
        id: UUID = UUID(),
        userMessageID: UUID,
        question: String,
        reason: String,
        skipPersonalContext: Bool = false,
        retryFeedback: ChatRetryFeedback? = nil,
        priorRevisions: [ConversationMessageRevision] = []
    ) {
        self.id = id
        self.userMessageID = userMessageID
        self.question = question
        self.reason = reason
        self.skipPersonalContext = skipPersonalContext
        self.retryFeedback = retryFeedback
        self.priorRevisions = priorRevisions
    }
}

/// Owns conversation session state, chat scope, streaming output, and chat-continuation queues.
@Observable
@MainActor
package final class ChatSessionController {
    package let streamState = ChatStreamState()
    var chatStatusMessage: String?
    var chatScope = MemoryQueryScope.all
    var chatSessions: [ConversationSessionSummary] = []
    var chatEvidenceCount: Int?
    var deletedConversationUndo: DeletedConversationUndoSnapshot?
    var pendingChatContinuation: RecallAppModel.PendingChatContinuation?
    var failedAskTurn: FailedChatTurn?

    @ObservationIgnored var chatTask: Task<Void, Never>?
    @ObservationIgnored var chatRequestID = UUID()
    @ObservationIgnored let chatResponderOverride: (any LLMResponding)?

    package init(chatResponderOverride: (any LLMResponding)? = nil) {
        self.chatResponderOverride = chatResponderOverride
    }
}

@MainActor
extension RecallAppModel {
    func applyRestoredChatScope(
        topicID: String?,
        recentDays: Int?,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil
    ) {
        if let topicID {
            let evidenceIDs = matterFiles.first(where: { $0.id == topicID }).map { Set($0.evidenceIDs) }
            chatScope = MemoryQueryScope(topicID: topicID, category: category, appName: appName, topicEvidenceIDs: evidenceIDs)
        } else {
            chatScope = MemoryQueryScope(recentDays: recentDays, category: category, appName: appName)
        }
    }

    package func startTopicConversation(_ topicID: String) {
        guard let file = matterFiles.first(where: { $0.id == topicID }) else { return }
        chatScope = MemoryQueryScope(topicID: topicID, topicEvidenceIDs: Set(file.evidenceIDs))
        openAskRequested = true
        ask(
            RecallLocalization.both(
                "梳理一下“\(file.title)”最近的进展和当前状态。",
                "Summarize the recent progress and current status of “\(file.title)”."
            ),
            startingNewSession: true
        )
    }

    func setChatScope(_ scope: MemoryQueryScope) {
        guard !isThinking else { return }
        chatScope = scope
        guard !startsSeparateDiscussion else { return }
        Task {
            do {
                try await store.updateConversationScope(
                    topicID: scope.topicID,
                    recentDays: scope.recentDays,
                    category: scope.category,
                    appName: scope.appName
                )
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "更新检索范围失败")
            }
        }
    }

    func startNewChat() {
        startsSeparateDiscussion = false
        pendingReflection = nil
        reflectionChat = nil
        pendingChatContinuation = nil
        chatController.failedAskTurn = nil
        chatTask?.cancel()
        chatTask = nil
        chatRequestID = UUID()
        isThinking = false
        chatStatusMessage = nil
        typingMessageContent = ""
        chatController.streamState.evidencePreviews = []
        chatEvidenceCount = nil
        chatScope = .all
        state.messages = []
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        Task {
            do {
                _ = try await store.startNewConversation(topicID: nil, recentDays: nil)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "新建对话失败")
            }
        }
    }

    func selectChatSession(_ session: ConversationSessionSummary) {
        guard !isThinking else { return }
        startsSeparateDiscussion = false
        pendingReflection = nil
        reflectionChat = nil
        pendingChatContinuation = nil
        chatController.failedAskTurn = nil
        Task {
            do {
                let restored = try await store.selectConversationSession(id: session.id)
                applyRestoredChatScope(
                    topicID: restored.topicID,
                    recentDays: restored.recentDays,
                    category: restored.category,
                    appName: restored.appName
                )
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "切换历史对话失败")
            }
        }
    }

    func deleteChatSession(_ session: ConversationSessionSummary) {
        guard !isThinking else { return }
        pendingChatContinuation = nil
        chatController.failedAskTurn = nil
        Task {
            do {
                let undoSnapshot = try await store.deleteConversationCapturingUndo(id: session.id)
                let active = await store.activeConversationState()
                applyRestoredChatScope(
                    topicID: active.topicID,
                    recentDays: active.recentDays,
                    category: active.category,
                    appName: active.appName
                )
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                deletedConversationUndo = undoSnapshot
            } catch {
                recordError(error, source: "Chat", message: "删除历史对话失败")
            }
        }
    }

    func undoDeleteChatSession() {
        guard let snapshot = deletedConversationUndo, !isThinking else { return }
        deletedConversationUndo = nil
        Task {
            do {
                try await store.restoreDeletedConversation(snapshot)
                let active = await store.activeConversationState()
                applyRestoredChatScope(
                    topicID: active.topicID,
                    recentDays: active.recentDays,
                    category: active.category,
                    appName: active.appName
                )
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "恢复已删除对话失败")
            }
        }
    }

    func dismissDeletedConversationUndo() {
        deletedConversationUndo = nil
    }

    func renameChatSession(_ session: ConversationSessionSummary, customTitle: String?) {
        Task {
            do {
                try await store.renameConversation(id: session.id, customTitle: customTitle)
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "重命名历史对话失败")
            }
        }
    }

    func togglePinChatSession(_ session: ConversationSessionSummary) {
        Task {
            do {
                try await store.setConversationPinned(id: session.id, isPinned: !session.isPinned)
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "更新对话置顶状态失败")
            }
        }
    }

    func openAskWithPrompt(_ prompt: String, topicID: String? = nil) {
        pendingReflection = nil
        if let topicID {
            startTopicConversation(topicID)
        }
        pendingChatDraft = prompt
        openAskRequested = true
    }

    func regenerateChatAnswer(
        _ message: ConversationMessage,
        skipPersonalContext: Bool = false,
        excludingSourceIDs: Set<UUID> = []
    ) {
        guard !isThinking else { return }
        Task {
            do {
                guard let context = try await store.prepareRegenerationContext(
                    removingAssistantMessageID: message.id,
                    explicitlyExcludedSourceIDs: excludingSourceIDs
                ) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(
                    context.question,
                    skipPersonalContext: skipPersonalContext,
                    retryFeedback: skipPersonalContext ? nil : context.retryFeedback,
                    priorRevisions: context.preservedRevisions
                )
            } catch {
                recordError(error, source: "Chat", message: "准备重新回答失败")
            }
        }
    }

    func switchChatAnswerVersion(_ message: ConversationMessage, toIndex index: Int) {
        guard !isThinking else { return }
        Task {
            do {
                if try await store.switchAssistantMessageVersion(messageID: message.id, toIndex: index) {
                    state = await store.snapshot()
                }
            } catch {
                recordError(error, source: "Chat", message: "切换回答版本失败")
            }
        }
    }

    func openActionableReminderDraft(title: String, detail: String, sourceCaptureIDs: [UUID]) {
        let preferredHour = state.reminderLearningProfile.preferredHour
        let dueAt = ReminderSnoozeOption.tomorrow.date(preferredHour: preferredHour)
        let semanticKey = String(
            title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
        reminderDraft = ReminderCandidate(
            id: UUID(),
            title: String(title.prefix(80)),
            detail: String(detail.prefix(240)),
            dueAt: dueAt,
            sourceCaptureIDs: sourceCaptureIDs,
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: .none,
            semanticKey: semanticKey
        )
    }

    func broadenScopeAndRegenerate(_ message: ConversationMessage) {
        guard !isThinking else { return }
        pendingChatContinuation = nil
        chatScope = .all
        Task {
            do {
                try await store.updateConversationScope(topicID: nil, recentDays: nil, category: nil, appName: nil)
                guard let context = try await store.prepareRegenerationContext(removingAssistantMessageID: message.id) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(
                    context.question,
                    retryFeedback: context.retryFeedback,
                    priorRevisions: context.preservedRevisions
                )
            } catch {
                recordError(error, source: "Chat", message: "切换范围并重查失败")
            }
        }
    }

    func editAndResendChatQuestion(_ message: ConversationMessage, newQuestion: String) {
        let trimmed = newQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        Task {
            do {
                guard try await store.prepareEditResend(fromUserMessageID: message.id) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(trimmed)
            } catch {
                recordError(error, source: "Chat", message: "编辑并重发失败")
            }
        }
    }

    func ask(
        _ question: String,
        startingNewSession: Bool = false,
        skipPersonalContext: Bool = false,
        retryFeedback: ChatRetryFeedback? = nil,
        priorRevisions: [ConversationMessageRevision] = []
    ) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let isClear = ChatCommand.parse(question) == .clear
        let isCompact = ChatCommand.compactFocus(question) != nil
        guard isClear || !isThinking else { return }
        let reflection = pendingReflection
        pendingReflection = nil
        let fromThinking = reflection?.prompt == question && !ChatCommand.isCommandInput(question)
        let startingNewSession = startingNewSession || fromThinking || (startsSeparateDiscussion && !isClear)
        startsSeparateDiscussion = false
        if startingNewSession || isClear { reflectionChat = nil }
        if fromThinking { chatScope = .all }
        chatTask?.cancel()
        chatController.failedAskTurn = nil
        let requestID = UUID()
        chatRequestID = requestID
        typingMessageContent = ""
        chatController.streamState.evidencePreviews = []
        chatEvidenceCount = nil
        chatStatusMessage = isCompact
            ? RecallLocalization.both("正在压缩当前对话上下文…", "Compacting conversation context…")
            : RecallLocalization.both("正在理解这个问题…", "Reading the question…")
        let userMessage = ConversationMessage(role: .user, content: question)
        if fromThinking, let reflection { reflectionChat = (userMessage.id, reflection.target) }
        let isCommand = ChatCommand.isCommandInput(question)
        let isSystemCommand = isCommand && !ChatReminderParser.isSlashRemindCommand(question)
        let requestScope = chatScope
        if isClear { state.messages = [] }
        if !isSystemCommand {
            if startingNewSession {
                state.messages = [userMessage]
                state.conversationSummary = nil
                state.conversationSummaryCoveredMessageCount = 0
            } else {
                state.messages.append(userMessage)
            }
        }
        isThinking = true
        chatTask = Task {
            do {
                if startingNewSession {
                    _ = try await store.startNewConversation(
                        topicID: requestScope.topicID,
                        recentDays: requestScope.recentDays,
                        category: requestScope.category,
                        appName: requestScope.appName
                    )
                } else {
                    try? await store.updateConversationScope(
                        topicID: requestScope.topicID,
                        recentDays: requestScope.recentDays,
                        category: requestScope.category,
                        appName: requestScope.appName
                    )
                }
                _ = try await assistant.ask(
                    question,
                    userMessage: userMessage,
                    scope: requestScope,
                    onUserMessageSaved: { [weak self] in
                        guard let self else { return }
                        let sessions = await self.store.conversationSessions()
                        if isClear {
                            let snapshot = await self.store.snapshot()
                            guard !Task.isCancelled, self.chatRequestID == requestID else { return }
                            self.state = snapshot
                            self.chatSessions = sessions
                        } else {
                            let convo = await self.store.activeConversationMessagesSnapshot()
                            guard !Task.isCancelled, self.chatRequestID == requestID else { return }
                            self.state.messages = convo.messages
                            self.state.conversationSummary = convo.summary
                            self.state.conversationSummaryCoveredMessageCount = convo.coveredMessageCount
                            self.chatSessions = sessions
                        }
                    },
                    onRetrievalWarning: { [weak self] in
                        self?.recordDiagnostic(.warning, source: "Memory", message: "语义补查未完成，已使用本地检索结果")
                    },
                    onEvidenceReady: { [weak self] count in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.chatEvidenceCount = count
                    },
                    onStatus: { [weak self] text in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.chatStatusMessage = text
                    },
                    model: chatResponderOverride,
                    onPartial: { [weak self] text in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.typingMessageContent = text
                    },
                    onStep: { [weak self] name, ms in
                        let isReason = name.hasPrefix("grounding:") || name.hasPrefix("agent-fallback:")
                        self?.recordDiagnostic(isReason ? .warning : .info, source: "Chat", message: isReason ? "问一问回退原因" : "问一问耗时", metadata: ["step": name, "ms": "\(ms)"])
                    },
                    onEvidencePreview: { [weak self] items in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.chatController.streamState.evidencePreviews = items
                    },
                    scheduleReminder: { [weak self] candidate in
                        guard let self else { return ReminderCreationError.scheduleSaveFailed.localizedDescription }
                        return await self.scheduleReminderFromChat(candidate)
                    },
                    cancelScheduledReminder: { [weak self] candidate in
                        await self?.cancelChatReminderSchedule(candidate)
                    },
                    skipPersonalContext: skipPersonalContext,
                    retryFeedback: retryFeedback,
                    priorRevisions: priorRevisions
                )
                let snapshot = await store.snapshot()
                let sessions = await store.conversationSessions()
                guard !Task.isCancelled, chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                typingMessageContent = ""
                chatController.streamState.evidencePreviews = []
                state = snapshot
                chatSessions = sessions
                if chatRequestID == requestID { chatTask = nil }
            } catch is CancellationError {
                guard chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                chatController.streamState.evidencePreviews = []
                chatTask = nil
            } catch {
                guard !Task.isCancelled, chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                typingMessageContent = ""
                chatController.streamState.evidencePreviews = []
                chatTask = nil
                recordDiagnostic(.error, source: "Chat", message: "问一问请求失败", metadata: ["error": recallSafeErrorCode(error)])
                let readableReason = Self.userFacingAskFailureReason(error)
                noticeMessage = readableReason
                if isSystemCommand {
                    state.messages.append(ConversationMessage(role: .system, content: "命令执行失败，请重试。"))
                } else {
                    chatController.failedAskTurn = FailedChatTurn(
                        userMessageID: userMessage.id,
                        question: question,
                        reason: readableReason,
                        skipPersonalContext: skipPersonalContext,
                        retryFeedback: retryFeedback,
                        priorRevisions: priorRevisions
                    )
                }
            }
        }
    }

    func retryFailedChatTurn() {
        guard !isThinking, let failed = chatController.failedAskTurn else { return }
        chatController.failedAskTurn = nil
        Task {
            do {
                _ = try await store.prepareEditResend(fromUserMessageID: failed.userMessageID)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                // Even if the message was not yet persisted, fall back cleanly to resending.
                state.messages.removeAll { $0.id == failed.userMessageID }
            }
            ask(
                failed.question,
                skipPersonalContext: failed.skipPersonalContext,
                retryFeedback: failed.retryFeedback,
                priorRevisions: failed.priorRevisions
            )
        }
    }

    func dismissFailedChatTurn() {
        chatController.failedAskTurn = nil
    }

    private static func userFacingAskFailureReason(_ error: Error) -> String {
        if let llmError = error as? LLMError {
            switch llmError {
            case let .serviceError(message):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return String(trimmed.prefix(120)) }
            case .missingAPIKey:
                return RecallLocalization.both("尚未配置模型 API Key，请在设置中配置后重试。", "Model API key is not configured. Add it in Settings and retry.")
            case .invalidBaseURL:
                return RecallLocalization.both("模型地址无效，请在设置中检查模型连接后重试。", "Invalid model endpoint. Check model settings and retry.")
            case .invalidResponse:
                return RecallLocalization.both("模型返回格式异常，请稍后重试。", "Unexpected response format from the model. Please retry.")
            }
        }
        if error is CredentialError {
            return RecallLocalization.both("模型凭据不可用，请在设置中检查 API Key 后重试。", "Model credentials unavailable. Check your API key in Settings and retry.")
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return RecallLocalization.both("模型响应超时，请点击重试。", "Model request timed out. Tap Retry to try again.")
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                return RecallLocalization.both("无法连接到模型服务，请检查网络或本机模型服务后重试。", "Could not connect to the model service. Check your network or local server and retry.")
            default:
                break
            }
        }
        return RecallLocalization.both("未能完成本次回答，请检查模型连接或点击重试。", "Couldn't complete this answer. Check your model connection or retry.")
    }

    func scheduleReminderFromChat(_ reminder: ReminderCandidate) async -> String? {
        do {
            let granted = try await reminderCreationScheduler.requestAuthorization()
            reminderNotificationsAllowed = granted
            guard granted else {
                return ReminderNotificationError.authorizationRequired.errorDescription
                    ?? RecallLocalization.both("系统通知未授权，尚未安排提醒。", "System notifications are not authorized.")
            }
            try await reminderCreationScheduler.schedule(reminder)
            return nil
        } catch {
            recordError(error, source: "Reminders", message: "问一问安排提醒通知失败")
            return (error as? ReminderNotificationError)?.errorDescription
                ?? (error as? ReminderCreationError)?.errorDescription
                ?? ReminderCreationError.scheduleSaveFailed.localizedDescription
        }
    }

    func cancelChatReminderSchedule(_ reminder: ReminderCandidate) {
        reminderCreationScheduler.cancel(reminder)
        notificationScheduler.cancel(reminder)
    }

    func undoChatReminder(id: UUID) {
        Task {
            do {
                if let existing = state.reminders.first(where: { $0.id == id }) {
                    reminderCreationScheduler.cancel(existing)
                    notificationScheduler.cancel(existing)
                }
                try await store.removeReminders(ids: Set([id]))
                await refresh()
                noticeMessage = RecallLocalization.both("已撤销定时提醒。", "Reminder undone.")
            } catch {
                recordError(error, source: "Reminders", message: "撤销问一问提醒失败")
            }
        }
    }

    func confirmChatReminderDraft(
        _ attachment: ChatReminderAttachment,
        sourceCaptureIDs: [UUID],
        dueAt: Date? = nil,
        recurrence: ReminderRecurrence? = nil
    ) {
        let targetDue = dueAt ?? attachment.dueAt
        let targetRecurrence = recurrence ?? attachment.recurrence
        if let existing = state.reminders.first(where: { $0.id == attachment.reminderID }) {
            guard targetDue > Date.now else {
                reminderDraft = existing
                noticeMessage = RecallLocalization.both("预设时间已过，请选择新的提醒时间。", "The prefilled time has passed; choose a new time.")
                return
            }
            approveReminder(existing, dueAt: targetDue, recurrence: targetRecurrence)
        } else {
            let fallbackDue = targetDue > Date.now
                ? targetDue
                : ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour)
            let rebuilt = rebuiltChatReminderCandidate(from: attachment, dueAt: fallbackDue, recurrence: targetRecurrence, sourceCaptureIDs: sourceCaptureIDs)
            if targetDue > Date.now {
                approveReminder(rebuilt, dueAt: targetDue, recurrence: targetRecurrence)
            } else {
                reminderDraft = rebuilt
            }
        }
    }

    func editChatReminder(_ attachment: ChatReminderAttachment, sourceCaptureIDs: [UUID]) {
        if let existing = state.reminders.first(where: { $0.id == attachment.reminderID }) {
            reminderDraft = existing
        } else {
            let fallbackDue = attachment.dueAt > Date.now
                ? attachment.dueAt
                : ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour)
            reminderDraft = rebuiltChatReminderCandidate(
                from: attachment,
                dueAt: fallbackDue,
                recurrence: attachment.recurrence,
                sourceCaptureIDs: sourceCaptureIDs
            )
        }
    }

    private func rebuiltChatReminderCandidate(
        from attachment: ChatReminderAttachment,
        dueAt: Date,
        recurrence: ReminderRecurrence,
        sourceCaptureIDs: [UUID]
    ) -> ReminderCandidate {
        let semanticKey = String(
            attachment.title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
        return ReminderCandidate(
            id: attachment.reminderID,
            title: attachment.title,
            detail: attachment.detail,
            dueAt: dueAt,
            sourceCaptureIDs: sourceCaptureIDs,
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: recurrence,
            semanticKey: semanticKey
        )
    }

    package func stopChat() {
        pendingChatContinuation = nil
        chatController.failedAskTurn = nil
        let partial = typingMessageContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastUser = state.messages.last(where: { $0.role == .user })
        chatRequestID = UUID()
        chatTask?.cancel(); chatTask = nil
        isThinking = false; chatStatusMessage = nil; typingMessageContent = ""; chatController.streamState.evidencePreviews = []
        if !partial.isEmpty {
            let suffix = RecallLocalization.both("\n\n*（已停止生成）*", "\n\n*(Stopped generating)*")
            let preserved = ConversationMessage(role: .assistant, content: partial + suffix)
            if state.messages.last(where: { $0.role != .system })?.role == .user {
                state.messages.append(preserved)
            }
            noticeMessage = RecallLocalization.both("已停止生成，保留了已输出内容", "Stopped generating; partial answer kept")
            Task {
                _ = try? await store.cancelCurrentGeneration(preservingReply: preserved, fallbackUserMessage: lastUser)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            }
        } else {
            noticeMessage = RecallLocalization.both("已停止回答", "Stopped answering")
            Task {
                _ = try? await store.cancelCurrentGeneration()
            }
        }
    }

    func rateChatMessage(_ message: ConversationMessage, helpful: Bool) {
        Task {
            do {
                let nextHelpful: Bool? = message.helpful == helpful ? nil : helpful
                try await store.rateMessage(id: message.id, helpful: nextHelpful)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Chat", message: "保存回答反馈失败")
            }
        }
    }

    func toggleChatFeedbackReason(_ message: ConversationMessage, reason: ChatFeedbackReason) {
        Task {
            do {
                var reasons = message.feedbackReasons ?? []
                if let index = reasons.firstIndex(of: reason) {
                    reasons.remove(at: index)
                } else {
                    reasons.append(reason)
                }
                try await store.rateMessage(id: message.id, helpful: false, reasons: reasons)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Chat", message: "保存反馈原因失败")
            }
        }
    }

    func simplifyDislikedAnswer(_ message: ConversationMessage, isLatestAssistant: Bool = true) {
        guard !isThinking else { return }
        _ = isLatestAssistant
        Task {
            var reasons = message.feedbackReasons ?? []
            if !reasons.contains(.tooVerbose) {
                reasons.append(.tooVerbose)
                try? await store.rateMessage(id: message.id, helpful: false, reasons: reasons)
                state = await store.snapshot()
            }
            // Always regenerate in-place carrying ALL selected feedback reasons (e.g. tooVerbose + irrelevantSources)
            // instead of injecting a synthetic follow-up bubble that locks in prior irrelevant citations.
            regenerateChatAnswer(message)
        }
    }

    func updateChatFeedbackSettings(_ settings: ChatFeedbackSettings) {
        Task {
            do {
                try await store.updateChatFeedbackSettings(settings)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Chat", message: "更新问一问反馈学习设置失败")
            }
        }
    }

    func toggleChatFeedbackRule(_ kind: ChatFeedbackRuleKind, disabled: Bool) {
        var settings = state.chatFeedbackProfile.settings
        if disabled {
            if !settings.disabledRules.contains(kind) {
                settings.disabledRules.append(kind)
            }
        } else {
            settings.disabledRules.removeAll { $0 == kind }
        }
        updateChatFeedbackSettings(settings)
    }

    func clearChatFeedbackLearning() {
        Task {
            do {
                try await store.clearChatFeedbackLearning()
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已清空问一问反馈学习记录", "Cleared Ask feedback learning records")
            } catch {
                recordError(error, source: "Chat", message: "清空问一问反馈学习失败")
            }
        }
    }

    func setMemoryReference(_ claim: MemoryClaim, enabled: Bool) {
        var settings = state.memoryKnowledgeSettings
        var keys = Set(settings.disabledClaimKeys ?? [])
        if enabled { keys.remove(claim.key) } else { keys.insert(claim.key) }
        settings.disabledClaimKeys = keys.sorted()
        updateMemorySettings(settings)
    }


    package func backfillReviewsAndContinueChat(message: ConversationMessage, days: [Date]) {
        let calendar = Calendar.current
        let missing = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= Date.now && state.dailyReview(on: $0) == nil }
        guard !missing.isEmpty else { return }
        guard state.allowsModelTextProcessing else { noticeMessage = "请先连接本机模型或允许云端模型使用，再补生成这些天的每日回顾。"; return }
        let immediateSessionID = chatSessions.first(where: { $0.isActive })?.id
        let placeholderID = immediateSessionID ?? UUID()
        pendingChatContinuation = PendingChatContinuation(
            sessionID: placeholderID,
            assistantMessageID: message.id,
            days: missing
        )
        if immediateSessionID == nil {
            Task {
                let realID = await store.activeConversationState().sessionID
                if let current = self.pendingChatContinuation,
                   current.sessionID == placeholderID,
                   current.assistantMessageID == message.id {
                    self.pendingChatContinuation = PendingChatContinuation(
                        sessionID: realID,
                        assistantMessageID: current.assistantMessageID,
                        days: current.days
                    )
                }
            }
        }
        backfillDailyReviews(Array(missing))
    }

    func cancelPendingChatContinuation() {
        pendingChatContinuation = nil
    }

    func remainingDays(for pending: PendingChatContinuation) -> Int {
        let calendar = Calendar.current
        let remaining = pending.days.filter { day in
            state.dailyReview(on: day) == nil
                && (generatingDailyReviewDay.map { calendar.isDate($0, inSameDayAs: day) } == true
                    || pendingDailySummaries.contains { calendar.isDate($0.day, inSameDayAs: day) })
        }
        return max(1, remaining.count)
    }

    func continuePendingChatIfReady() {
        guard let pending = pendingChatContinuation, !isGeneratingDailySummary, !isGeneratingWeeklyReview else { return }
        let calendar = Calendar.current
        let waiting = pendingDailySummaries.contains { item in pending.days.contains { calendar.isDate($0, inSameDayAs: item.day) } }
        guard !waiting else { return }
        pendingChatContinuation = nil
        let generatedCount = pending.days.filter { state.dailyReview(on: $0) != nil }.count
        guard generatedCount > 0 else {
            noticeMessage = RecallLocalization.both(
                "每日回顾未能生成，未自动重新回答；请稍后重试。",
                "Daily reviews could not be generated; auto-continuation cancelled."
            )
            return
        }
        Task {
            let liveSession = await store.activeConversationState()
            let liveState = await store.snapshot()
            guard liveSession.sessionID == pending.sessionID,
                  let target = liveState.messages.first(where: { $0.id == pending.assistantMessageID && $0.role == .assistant }) else {
                return
            }
            self.state = liveState
            self.regenerateChatAnswer(target)
        }
    }

}
