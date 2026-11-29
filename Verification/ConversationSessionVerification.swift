import Foundation
import RecallKit

/// 每个主题与多会话线程管理：作用域隔离、新建归档、历史切换、单条删除、原地重答与迟到写入丢弃。
enum ConversationSessionVerification {
    private struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func run() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-session-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)

        try await store.addMessage(ConversationMessage(role: .user, content: "全局问题"))
        try await store.activateSession(topicID: "topic:alpha")
        let afterSwitch = await store.snapshot().messages
        try expect(afterSwitch.isEmpty, "切到主题会话后不应看到全局消息")
        try await store.addMessage(ConversationMessage(role: .user, content: "主题问题"))
        try await store.activateSession(topicID: nil)
        let back = await store.snapshot().messages
        try expect(back.contains { $0.content == "全局问题" }, "切回全局会话应恢复原消息")
        try expect(!back.contains { $0.content == "主题问题" }, "主题消息不应带进全局会话")

        try await store.activateSession(topicID: "topic:alpha")
        let restored = await store.snapshot().messages
        try expect(restored.contains { $0.content == "主题问题" }, "切回主题会话应恢复原消息")

        try await store.deleteSession(topicID: "topic:alpha")
        try await store.activateSession(topicID: "topic:alpha")
        let afterDelete = await store.snapshot().messages
        try expect(afterDelete.isEmpty, "删除主题会话后不应恢复旧消息")

        // 在途回答不能写进切换后的会话：用旧会话身份写入必须被丢弃。
        let stale = await store.conversationSnapshot().id
        try await store.activateSession(topicID: nil)
        let current = await store.conversationSnapshot().id
        await store.recordAnswerCitations([UUID()], inConversation: stale, topicID: nil)
        let afterStale = await store.lastCitedSourceIDs()
        try expect(afterStale.isEmpty, "切走后的回答写回了新会话")
        await store.recordAnswerCitations([UUID()], inConversation: current, topicID: nil)
        let afterCurrent = await store.lastCitedSourceIDs()
        try expect(afterCurrent.count == 1, "当前会话的回答引用没有写回")

        // 多会话线程管理：新建对话保留旧线程、可切回、可原地准备重新回答、可删除单条历史会话。
        try await store.addMessage(ConversationMessage(role: .assistant, content: "全局第一轮回答"))
        let sessionsBeforeNew = await store.conversationSessions()
        try expect(sessionsBeforeNew.count == 1 && sessionsBeforeNew[0].title == "全局问题", "首条消息没有生成会话摘要标题")
        let firstThreadID = sessionsBeforeNew[0].id

        _ = try await store.startNewConversation(topicID: nil)
        let freshMessages = await store.snapshot().messages
        let afterNewSessions = await store.conversationSessions()
        try expect(freshMessages.isEmpty, "新建对话后当前消息未清空")
        try expect(afterNewSessions.contains { $0.id == firstThreadID }, "新建对话丢失了此前的历史对话")

        try await store.addMessage(ConversationMessage(role: .user, content: "第二个独立话题"))
        let badReply = ConversationMessage(role: .assistant, content: "不满意的旧回答")
        try await store.addMessage(badReply)
        let twoSessions = await store.conversationSessions()
        try expect(twoSessions.count == 2, "新增对话线程未进入历史列表")

        let regenQuestion = try await store.prepareRegeneration(removingAssistantMessageID: badReply.id)
        let messagesAfterPrepare = await store.snapshot().messages
        try expect(regenQuestion == "第二个独立话题" && !messagesAfterPrepare.contains { $0.id == badReply.id },
                   "重新回答前未移除旧失败轮次")
        try await store.addMessage(ConversationMessage(role: .user, content: regenQuestion ?? ""))
        try await store.addMessage(ConversationMessage(role: .assistant, content: "重新生成后的回答"))

        let selectedTopic = try await store.selectConversation(id: firstThreadID)
        let switchedBackMessages = await store.snapshot().messages
        try expect(selectedTopic == nil && switchedBackMessages.contains { $0.content == "全局第一轮回答" },
                   "切回历史对话未恢复第一条会话内容")

        let reopened = try verificationStore(storage: storage)
        let reopenedSessions = await reopened.conversationSessions()
        try expect(reopenedSessions.count == 2, "重新打开存档后丢失了多会话历史")
        try await reopened.deleteConversation(id: firstThreadID)
        let remaining = await reopened.conversationSessions()
        try expect(remaining.count == 1 && remaining[0].title == "第二个独立话题", "删除当前历史对话后未切回剩余会话")

        // 纯 Session 语义：同一 Session 内切换检索范围不切走消息；新建对话默认回到全局范围；切回旧 Session 恢复其范围与会话级偏好。
        let sessionA = await reopened.activeConversationState().sessionID
        let directive = MemoryDirective.parse("本次对话回答尽量简短", conversationID: sessionA)
        try expect(directive?.scope == .conversation, "未解析出会话级指令")
        if let directive { _ = try await reopened.remember(directive) }
        try await reopened.updateConversationScope(topicID: "topic:beta", recentDays: nil)
        let afterScopeChange = await reopened.activeConversationState()
        let messagesAfterScopeChange = await reopened.snapshot().messages
        try expect(afterScopeChange.sessionID == sessionA && afterScopeChange.topicID == "topic:beta",
                   "当前 Session 更新检索范围后丢失了范围或错误切换了 Session")
        try expect(messagesAfterScopeChange.contains { $0.content == "第二个独立话题" },
                   "同一 Session 内切换检索范围误清空了当前聊天记录")

        // 默认从主题态新建对话：新 Session 应回到全部记忆（topicID == nil），且不覆盖旧 Session。
        let sessionB = try await reopened.startNewConversation()
        let stateB = await reopened.activeConversationState()
        let messagesB = await reopened.snapshot().messages
        try expect(sessionB != sessionA && stateB.topicID == nil && stateB.recentDays == nil && messagesB.isEmpty,
                   "新建对话未回到干净的全部记忆空白 Session")
        try await reopened.updateConversationScope(topicID: nil, recentDays: 7)
        try await reopened.addMessage(ConversationMessage(role: .user, content: "最近七天会话提问"))
        try await reopened.addMessage(ConversationMessage(role: .assistant, content: "最近七天会话回答"))

        let restoredA = try await reopened.selectConversationSession(id: sessionA)
        let restoredStateA = await reopened.activeConversationState()
        let snapA = await reopened.snapshot()
        try expect(restoredA.topicID == "topic:beta" && restoredStateA.sessionID == sessionA,
                   "切回旧 Session 未恢复其持久化的主题范围与 Session ID")
        let prefInA = PersonalMemoryContext.text(in: snapA, question: "整理进展", conversationID: sessionA)
        let prefInB = PersonalMemoryContext.text(in: snapA, question: "整理进展", conversationID: sessionB)
        try expect(prefInA.contains("简短") && !prefInB.contains("简短"),
                   "会话级偏好在切走再切回后失效，或泄漏到了其他 Session")

        // /compact 上下文压缩：保留完整消息记录可回看，推进压缩游标，并在云端异常时回退本地压缩。
        let assistant = MemoryAssistant(store: reopened)
        let compactReceipt = try await assistant.ask("/compact 保留重新生成结论")
        let afterCompact = await reopened.snapshot()
        try expect(compactReceipt.role == .system && compactReceipt.content.contains("压缩"),
                   "/compact 未返回压缩回执：\(compactReceipt.content)")
        try expect(afterCompact.messages.contains { $0.content == "第二个独立话题" }
                   && afterCompact.messages.contains { $0.content == "重新生成后的回答" },
                   "/compact 误删了聊天记录原文")
        try expect((afterCompact.conversationSummary ?? "").contains("第二个独立话题")
                   && afterCompact.conversationSummaryCoveredMessageCount == afterCompact.messages.count,
                   "/compact 未生成摘要或未推进已覆盖消息游标")

        // 用户提问编辑并重发：原地截断该条提问及后续轮次，保留前序对话与同一 Session 身份。
        let secondQ = ConversationMessage(role: .user, content: "初版追问措辞")
        let secondA = ConversationMessage(role: .assistant, content: "基于初版措辞的回答")
        try await reopened.addMessage(secondQ)
        try await reopened.addMessage(secondA)
        let didPrepareEdit = try await reopened.prepareEditResend(fromUserMessageID: secondQ.id)
        let afterEditPrepare = await reopened.snapshot()
        let stateAfterEdit = await reopened.activeConversationState()
        try expect(didPrepareEdit && stateAfterEdit.sessionID == sessionA, "编辑重发准备失败或误切换了 Session")
        try expect(afterEditPrepare.messages.contains { $0.content == "第二个独立话题" }
                   && !afterEditPrepare.messages.contains { $0.id == secondQ.id }
                   && !afterEditPrepare.messages.contains { $0.id == secondA.id },
                   "编辑重发未精确截断目标轮次或误伤了前序轮次")
        try await reopened.addMessage(ConversationMessage(role: .user, content: "修订后的追问措辞"))

        // 停止生成保留已输出流式正文，并阻断旧运行时会话的迟到写入。
        let staleGenerationID = await reopened.conversationSnapshot().id
        let partialReply = ConversationMessage(role: .assistant, content: "流式输出到一半的结论\n\n*（已停止生成）*")
        let preserved = try await reopened.cancelCurrentGeneration(preservingReply: partialReply)
        await reopened.recordAnswerCitations([UUID()], inConversation: staleGenerationID, topicID: "topic:beta")
        let afterCancel = await reopened.snapshot()
        let citationsAfterCancel = await reopened.lastCitedSourceIDs()
        try expect(preserved && afterCancel.messages.last?.id == partialReply.id, "中断生成未保留已输出的流式回复")
        try expect(citationsAfterCancel.isEmpty, "中断后的迟到引用仍写回了当前会话")

        print("PASS: pure user sessions preserve messages across scope changes, isolate conversation directives, support /compact, edit-resend, and partial-stop preservation")
    }
}
