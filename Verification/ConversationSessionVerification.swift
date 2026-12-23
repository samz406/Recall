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

        // 会话重命名（后续追加消息不覆盖、清空恢复默认标题）、置顶排序、正文全文搜索与无损撤销删除（含会话级 MemoryClaim 恢复）。
        try await reopened.renameConversation(id: sessionA, customTitle: "季度架构复盘专场")
        try await reopened.addMessage(ConversationMessage(role: .user, content: "追加问题不应覆盖自定义标题，包含正文关键词 PhoenixAnchor"))
        let afterRenameSessions = await reopened.conversationSessions()
        let renamedA = afterRenameSessions.first { $0.id == sessionA }
        try expect(renamedA?.title == "季度架构复盘专场" && renamedA?.hasCustomTitle == true,
                   "重命名未生效或被后续消息覆盖：\(String(describing: renamedA?.title))")

        // 正文搜索：标题与范围均不含 PhoenixAnchor，但消息正文命中并返回上下文片段。
        let bodyMatch = renamedA?.matches(query: "PhoenixAnchor", scopeLabel: "全部记忆")
        try expect(bodyMatch?.matched == true && bodyMatch?.bodySnippet?.contains("PhoenixAnchor") == true,
                   "历史对话正文搜索未命中或未返回片段：\(String(describing: bodyMatch))")
        let titleMatch = renamedA?.matches(query: "季度架构", scopeLabel: "全部记忆")
        try expect(titleMatch?.matched == true && titleMatch?.bodySnippet == nil,
                   "命中标题时不应额外生成正文片段")

        // 清空自定义标题恢复默认自动标题。
        try await reopened.renameConversation(id: sessionA, customTitle: "   ")
        let restoredTitleA = await reopened.conversationSessions().first { $0.id == sessionA }
        try expect(restoredTitleA?.title == "第二个独立话题" && restoredTitleA?.hasCustomTitle == false,
                   "清空自定义标题后未恢复自动标题：\(String(describing: restoredTitleA?.title))")

        // 置顶排序：旧会话 sessionB 置顶后应排在更新的 sessionA 前面，且重开存档后保留。
        try await reopened.setConversationPinned(id: sessionB, isPinned: true)
        let pinnedOrder = await reopened.conversationSessions()
        try expect(pinnedOrder.first?.id == sessionB && pinnedOrder.first?.isPinned == true,
                   "置顶会话未排在列表首位")
        let reopenedAfterPin = try verificationStore(storage: storage)
        let persistedPin = await reopenedAfterPin.conversationSessions()
        try expect(persistedPin.first?.id == sessionB && persistedPin.first?.isPinned == true,
                   "重开存档后丢失了会话置顶状态")

        // 删除会话并无损撤销：连带过期的会话级 MemoryClaim 必须一并恢复。
        _ = try await reopenedAfterPin.selectConversationSession(id: sessionA)
        let undoSnapshot = try await reopenedAfterPin.deleteConversationCapturingUndo(id: sessionA)
        try expect(undoSnapshot != nil, "删除会话未返回撤销快照")
        let snapAfterDelete = await reopenedAfterPin.snapshot()
        let prefAfterDelete = PersonalMemoryContext.text(in: snapAfterDelete, question: "整理进展", conversationID: sessionA)
        try expect(!prefAfterDelete.contains("简短"), "删除会话后其会话级指令未停用")
        let sessionsAfterDelete = await reopenedAfterPin.conversationSessions()
        try expect(!(sessionsAfterDelete.contains { $0.id == sessionA }), "删除会话后仍出现在列表中")

        if let undoSnapshot {
            try await reopenedAfterPin.restoreDeletedConversation(undoSnapshot)
        }
        let restoredSessions = await reopenedAfterPin.conversationSessions()
        let snapAfterUndo = await reopenedAfterPin.snapshot()
        let prefAfterUndo = PersonalMemoryContext.text(in: snapAfterUndo, question: "整理进展", conversationID: sessionA)
        try expect(restoredSessions.contains { $0.id == sessionA && $0.isActive },
                   "撤销删除后未恢复原会话及其活跃状态")
        try expect(snapAfterUndo.messages.contains { $0.content.contains("PhoenixAnchor") },
                   "撤销删除后未完整恢复消息内容")
        try expect(prefAfterUndo.contains("简短"),
                   "撤销删除会话后未恢复其会话级 MemoryClaim")

        // 动态追问推荐器（ChatFollowUpGenerator）场景验证。
        try verifyFollowUpSuggestions()

        print("PASS: pure user sessions preserve messages across scope changes, isolate conversation directives, support /compact, edit-resend, partial-stop preservation, rename/pin/body-search/undo-delete, and dynamic follow-up suggestions")
    }

    private static func verifyFollowUpSuggestions() throws {
        let now = Date.now
        let refCapID = UUID()
        let openCapID = UUID()
        let decisionCapID = UUID()
        let topic2CapID = UUID()

        var state = RecallState()
        let review = DailySummary(
            day: now,
            content: "",
            sourceCaptureIDs: [refCapID, openCapID, decisionCapID],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(
                    section: .insights,
                    title: "研读组织变革与能力网络",
                    detail: "摘录了团队协作演进观点",
                    evidenceIDs: [refCapID],
                    knowledge: DailyItemKnowledge(topic: "组织变革", kind: .reference, status: "completed", ownedByUser: true, quotes: ["组织变革"])
                ),
                DailySummaryItem(
                    section: .progress,
                    title: "推进 Nova 存储索引迁移",
                    detail: "待完成边界压测",
                    evidenceIDs: [openCapID],
                    knowledge: DailyItemKnowledge(topic: "Nova存储迁移", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["存储索引"])
                )
            ]
        )
        state.dailySummaries = [review]

        let openMatter = MatterFile(
            id: "topic:nova-storage",
            title: "Nova存储迁移",
            events: [MatterEvent(id: UUID(), title: "Nova存储迁移", detail: "推进索引迁移，待边界压测", recordedAt: now, status: .progressed, evidenceIDs: [openCapID])]
        )
        let secondMatter = MatterFile(
            id: "topic:atlas-search",
            title: "Atlas检索提速",
            events: [MatterEvent(id: UUID(), title: "Atlas检索提速", detail: "等待缓存失效方案确认", recordedAt: now, status: .blocked, evidenceIDs: [topic2CapID])]
        )

        // 1. Learning / reference question: actionable takeaways, never "明早 9 点提醒我跟进".
        let refAnswer = ConversationMessage(role: .assistant, content: "最近研读了组织变革相关笔记。[1]", citations: [refCapID])
        let refSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "最近学了哪些管理知识笔记？",
            lastAnswer: refAnswer,
            scope: .all,
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(refSuggestions.contains { $0.label.contains("行动启发") || $0.label.contains("核心要点") },
                   "学习/资料类提问未推荐行动启发或核心要点追问：\(refSuggestions)")
        try expect(!refSuggestions.contains { $0.label.contains("提醒") },
                   "学习/资料类提问不应突兀推荐明早 9 点提醒：\(refSuggestions)")

        // 2. Open / in-progress matter: blockers + tomorrow reminder.
        let openAnswer = ConversationMessage(role: .assistant, content: "Nova 存储迁移正在推进中。[1]", citations: [openCapID])
        let openSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "Nova 存储迁移现在进展怎样？",
            lastAnswer: openAnswer,
            scope: MemoryQueryScope(topicID: openMatter.id, topicEvidenceIDs: [openCapID]),
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(openSuggestions.contains { $0.label.contains("待办") || $0.label.contains("阻碍") }
                   && openSuggestions.contains { $0.label.contains("明早 9 点提醒") },
                   "推进中事项未推荐待办/阻碍与跟进提醒：\(openSuggestions)")

        // 3. Decision / solution question: timeline of evolution & edge cases.
        let decisionAnswer = ConversationMessage(role: .assistant, content: "最终决定采用分层索引方案。[1]", citations: [decisionCapID])
        let decisionSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "当时为什么决定采用这个方案？",
            lastAnswer: decisionAnswer,
            scope: .all,
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(decisionSuggestions.contains { $0.label.contains("方案演变") }
                   && decisionSuggestions.contains { $0.label.contains("边界条件") },
                   "决策类问题未推荐方案演变与边界条件追问：\(decisionSuggestions)")

        // 4. Cross-topic global overview hitting 2+ matters: dynamic topic drill-down.
        let overviewAnswer = ConversationMessage(role: .assistant, content: "本周推进了 Nova 和 Atlas 两项工作。[1][2]", citations: [openCapID, topic2CapID])
        let overviewSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "总结本周进展",
            lastAnswer: overviewAnswer,
            scope: .all,
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(overviewSuggestions.contains { $0.prompt.contains("Nova存储迁移") || $0.prompt.contains("Atlas检索提速") },
                   "跨主题盘点未生成带主题名的动态展开追问：\(overviewSuggestions)")

        // 5. Multi-topic answer that already discusses boundaries must not emit singular "这个方案" or redundant boundary follow-up,
        //    and disliked answers suppress follow-up chips so they don't compete with troubleshooting controls.
        let multiTopicWithBoundary = ConversationMessage(
            role: .assistant,
            content: "- **个人成长**：减少反刍。[1]\n- **周回顾**：已完成离线验证，待验收。[2]\n- **当前边界**：离线结果不能替代真机界面验收。[3]",
            citations: [refCapID, openCapID, topic2CapID]
        )
        let multiSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "为什么这样定方案？",
            lastAnswer: multiTopicWithBoundary,
            scope: .all,
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(!multiSuggestions.contains { $0.label.contains("方案演变") || $0.label.contains("边界条件") },
                   "多主题且已含边界说明的回答不应再推单数方案/重复边界追问：\(multiSuggestions)")

        var dislikedAnswer = decisionAnswer
        dislikedAnswer.helpful = false
        let dislikedSuggestions = ChatFollowUpGenerator.suggestions(
            lastQuestion: "当时为什么决定采用这个方案？",
            lastAnswer: dislikedAnswer,
            scope: .all,
            matterFiles: [openMatter, secondMatter],
            state: state
        )
        try expect(dislikedSuggestions.isEmpty, "已点踩的回答不应继续展示追问气泡：\(dislikedSuggestions)")

        // 6. Cross-topic shift detection & MemoryQueryScope category/app filtering.
        let priorHistory = [
            ConversationMessage(role: .user, content: "我答应了谁什么事？"),
            ConversationMessage(role: .assistant, content: "在当前范围内，没有找到能确认是你本人作出的承诺。")
        ]
        try expect(AskAgent.isTopicShift(question: "总结一下 Recall 周回顾改造进展", history: priorHistory),
                   "无重叠词的跨话题新问题应识别为 topic shift 以防串味")
        try expect(!AskAgent.isTopicShift(question: "具体说说这件事", history: priorHistory),
                   "包含指代词的追问不应误判为跨话题")

        let wizCap = CaptureRecord(id: UUID(), eventTemplate: .manualMoment, createdAt: now, sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "cat-wiz", ocrText: "读书反思笔记", textOrigin: .userInput)
        let codeCap = CaptureRecord(id: UUID(), eventTemplate: .manualMoment, createdAt: now, sourceAppName: "Xcode", sourceBundleIdentifier: "xcode", contentHash: "cat-code", ocrText: "Recall 周回顾代码改造", textOrigin: .userInput)
        let chatCap = CaptureRecord(id: UUID(), eventTemplate: .taskCommitment, createdAt: now, sourceAppName: "微信", sourceBundleIdentifier: "wechat", contentHash: "cat-chat", ocrText: "周五前把方案发你", textOrigin: .userInput)
        let mixedReview = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "",
            sourceCaptureIDs: [wizCap.id, codeCap.id, chatCap.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(section: .progress, title: "读书反思", detail: "减少反刍", evidenceIDs: [wizCap.id], knowledge: DailyItemKnowledge(topic: "成长", kind: .reference, status: "done", ownedByUser: true, quotes: ["读书反思笔记"])),
                DailySummaryItem(section: .progress, title: "Recall 周回顾改造", detail: "已完成合入", evidenceIDs: [codeCap.id], knowledge: DailyItemKnowledge(topic: "Recall", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["Recall 周回顾代码改造"])),
                DailySummaryItem(section: .progress, title: "周五前发方案", detail: "微信约定", evidenceIDs: [chatCap.id], knowledge: DailyItemKnowledge(topic: "协作", kind: .agreement, status: "pending", ownedByUser: true, quotes: ["周五前把方案发你"]))
            ]
        )
        let mixedState = RecallState(captures: [wizCap, codeCap, chatCap], dailySummaries: [mixedReview])
        let workScoped = MemoryQueryScope(category: .work).applying(to: mixedState)
        try expect(workScoped.captures.map(\.id).contains(codeCap.id) && !workScoped.captures.map(\.id).contains(wizCap.id),
                   "工作进展筛选未剔除为知笔记资料记录")
        try expect(workScoped.dailySummaries.first?.items.map(\.title) == ["Recall 周回顾改造"],
                   "工作进展筛选未过滤每日回顾中的非工作事项")
        let refScoped = MemoryQueryScope(category: .reference).applying(to: mixedState)
        try expect(refScoped.captures.map(\.id) == [wizCap.id], "笔记与资料筛选未准确命中为知笔记记录")
        let commScoped = MemoryQueryScope(category: .communication).applying(to: mixedState)
        try expect(commScoped.captures.map(\.id) == [chatCap.id], "沟通与承诺筛选未准确命中微信承诺记录")
        let appScoped = MemoryQueryScope(appName: "Xcode").applying(to: mixedState)
        try expect(appScoped.captures.map(\.id) == [codeCap.id], "按应用筛选未准确限定到 Xcode 记录")

        // 7. Generic overlap noise filtering in isTopicShift, auto work-vs-reference split, and actionable bullet extractor.
        let genericPrior = [
            ConversationMessage(role: .user, content: "Atlas 方案为什么这样设计？"),
            ConversationMessage(role: .assistant, content: "Atlas 方案最终选择了轻量本地索引。")
        ]
        try expect(AskAgent.isTopicShift(question: "Nova 方案最近有什么优化？", history: genericPrior),
                   "仅共享泛词（如“方案”）的不同主题应正确识别为跨话题切换")

        try expect(AskAgent.prefersWorkOverReference(question: "总结本周进展"),
                   "工作进展提问应自动优先工作与承诺事项")
        try expect(!AskAgent.prefersWorkOverReference(question: "最近学了哪些管理笔记？"),
                   "明确询问学习/笔记时不得降权资料记录")

        let ref2 = CaptureRecord(id: UUID(), eventTemplate: .webResearchClip, createdAt: now, sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "r2-auto", ocrText: "读书笔记二", textOrigin: .userInput)
        let ref3 = CaptureRecord(id: UUID(), eventTemplate: .webResearchClip, createdAt: now, sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "r3-auto", ocrText: "读书笔记三", textOrigin: .userInput)
        let ref4 = CaptureRecord(id: UUID(), eventTemplate: .webResearchClip, createdAt: now, sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "r4-auto", ocrText: "读书笔记四", textOrigin: .userInput)
        let autoSplitReview = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "",
            sourceCaptureIDs: [wizCap.id, ref2.id, ref3.id, ref4.id, codeCap.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(section: .progress, title: "读书反思一", detail: "笔记一", evidenceIDs: [wizCap.id], knowledge: DailyItemKnowledge(topic: "成长", kind: .reference, status: "done", ownedByUser: true, quotes: ["读书反思笔记"])),
                DailySummaryItem(section: .progress, title: "读书反思二", detail: "笔记二", evidenceIDs: [ref2.id], knowledge: DailyItemKnowledge(topic: "成长", kind: .reference, status: "done", ownedByUser: true, quotes: ["读书笔记二"])),
                DailySummaryItem(section: .progress, title: "读书反思三", detail: "笔记三", evidenceIDs: [ref3.id], knowledge: DailyItemKnowledge(topic: "成长", kind: .reference, status: "done", ownedByUser: true, quotes: ["读书笔记三"])),
                DailySummaryItem(section: .progress, title: "读书反思四", detail: "笔记四", evidenceIDs: [ref4.id], knowledge: DailyItemKnowledge(topic: "成长", kind: .reference, status: "done", ownedByUser: true, quotes: ["读书笔记四"])),
                DailySummaryItem(section: .progress, title: "Recall 周回顾改造", detail: "已完成合入，待验收", evidenceIDs: [codeCap.id], knowledge: DailyItemKnowledge(topic: "Recall", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["Recall 周回顾代码改造"]))
            ]
        )
        let autoState = RecallState(captures: [wizCap, ref2, ref3, ref4, codeCap], dailySummaries: [autoSplitReview])
        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "yyyy-MM-dd"
        let todayStr = dayFmt.string(from: now)
        let workOverview = MemoryReadTools(state: autoState, preferWorkOverReference: true).call(name: "get_overview", args: ["from": todayStr, "to": todayStr])
        try expect(workOverview.entries.first?.sourceIDs == [codeCap.id], "工作进展提问的概览检索应将工作事项排在资料笔记之前")
        try expect(workOverview.entries.filter { $0.label == "每日回顾·资料线索" }.count <= 2, "存在工作事项时应限制资料线索条数避免淹没工作进展")

        let actionableMsg = ConversationMessage(
            role: .assistant,
            content: "核心进展如下：\n- **个人成长**：已完成阶段总结。[1]\n- **周回顾**：本地已提交，真实模型与 macOS 界面待验收。[2]\n- **每日回顾**：旧回顾仍需重新生成才会应用新规则。[3]",
            citations: [wizCap.id, codeCap.id, chatCap.id]
        )
        let extractedActions = ChatActionableExtractor.extract(from: actionableMsg, limit: 2)
        try expect(extractedActions.count == 2 && extractedActions[0].sourceIDs == [codeCap.id] && extractedActions[1].sourceIDs == [chatCap.id],
                   "应从回答要点中准确提取 2 条待跟进/待验收行动项并绑定对应来源：\(extractedActions)")
    }
}
