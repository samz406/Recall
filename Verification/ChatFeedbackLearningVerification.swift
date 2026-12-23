import Foundation
import RecallKit

/// End-to-end offline verification for 问一问 (Ask) feedback learning, source reranking, retry guidance, pause/disable, and deletion.
@MainActor
enum ChatFeedbackLearningVerification {
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ModelReviewVerification.Failure(message: message) }
    }

    static func run() async throws {
        try await persistenceAndWithdrawal()
        try explicitAboutMePrecedenceAndPauseControls()
        try sourceBiasReordersWithoutDroppingSoleEvidence()
        try await regenerationInjectsRetryFeedbackAndRespectsSkipPersonal()
        try await explicitSourceExclusionFiltersRetryEvenWhenLearningPaused()
        try await deletionAndClearCleanup()
        print("PASS: 6 chat-feedback-learning scenarios (persistence/withdrawal, precedence/pause, source reranking, retry injection, explicit source exclusion, deletion/clear)")
    }

    private final class CapturingResponder: LLMResponding, @unchecked Sendable {
        var requests: [LLMRequest] = []
        let replyText: String

        init(replyText: String) {
            self.replyText = replyText
        }

        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            if request.purpose == .chatPlanning {
                return LLMAnswer(content: #"{"action":"answer","text":"\#(replyText) [1]","citations":[]}"#, citedCaptureIDs: [])
            }
            return LLMAnswer(content: replyText + " [1]", citedCaptureIDs: [])
        }
    }

    private static func persistenceAndWithdrawal() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-chat-fb-persist-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)

        let sourceID = UUID()
        let user = ConversationMessage(role: .user, content: "合成问题：最近有什么进展")
        let answer = ConversationMessage(role: .assistant, content: String(repeating: "这是一段较长的合成回答内容。", count: 40), citations: [sourceID])
        try await store.addMessage(user)
        try await store.addMessage(answer)
        try await store.rateMessage(id: answer.id, helpful: false, reasons: [.tooVerbose, .irrelevantSources])

        let reopened = try verificationStore(storage: storage)
        let state = await reopened.snapshot()
        try expect(state.messages.last?.helpful == false, "点踩状态必须持久化")
        try expect(state.messages.last?.feedbackReasons == [.tooVerbose, .irrelevantSources], "负反馈原因标签必须持久化")
        try expect(state.chatFeedbackProfile.entries.count == 1, "问一问反馈学习档案必须记录提交条目")

        let rules = ChatFeedbackLearning.activeRules(in: state.chatFeedbackProfile)
        try expect(rules.contains(where: { $0.kind == .concise }), "偏冗长反馈必须学习出精简规则")
        try expect(rules.contains(where: { $0.kind == .strictEvidence }), "引用无关反馈必须学习出严格核对来源规则")
        let bias = ChatFeedbackLearning.sourceBias(in: state.chatFeedbackProfile)
        try expect((bias[sourceID] ?? 0) < 0, "被标记引用无关的来源应获得负向排序权重")

        // Withdrawing feedback (clicking dislike again -> nil) removes entry, rules, and bias.
        try await reopened.rateMessage(id: answer.id, helpful: nil)
        let afterWithdraw = await reopened.snapshot()
        try expect(afterWithdraw.chatFeedbackProfile.entries.isEmpty, "取消赞/踩后必须立即撤销对应的反馈学习记录")
        try expect(ChatFeedbackLearning.activeRules(in: afterWithdraw.chatFeedbackProfile).isEmpty, "撤销后不应残留已学规则")
        try expect(ChatFeedbackLearning.sourceBias(in: afterWithdraw.chatFeedbackProfile).isEmpty, "撤销后不应残留来源权重调整")
    }

    private static func explicitAboutMePrecedenceAndPauseControls() throws {
        var state = RecallState()
        let msgID = UUID()
        state.chatFeedbackProfile.record(
            messageID: msgID,
            helpful: false,
            reasons: [.tooVerbose, .unclearConclusion],
            citedSourceIDs: [UUID()],
            answerLength: 800
        )

        // Review context (includeChatFeedback: false) must stay isolated from Ask feedback rules.
        let reviewPersonal = PersonalMemoryContext.resolve(in: state, question: "本周总结", includeChatFeedback: false)
        try expect(reviewPersonal.text.isEmpty && reviewPersonal.appliedStyleBadges.isEmpty, "回顾场景不得混入问一问反馈学习规则")

        // Ask context includes both learned rules.
        let askPersonal = PersonalMemoryContext.resolve(in: state, question: "帮我查进展", includeChatFeedback: true)
        try expect(askPersonal.text.contains("精简") && askPersonal.text.contains("先用一句话"), "问一问应注入从反馈学到的边界规则")
        try expect(askPersonal.appliedStyleBadges.count == 2, "已生效的反馈偏好应对用户透明展示")

        // Explicit "关于我" ResponseStylePreferences wins on conflicting slot ("response-length").
        state.memoryKnowledgeSettings.responsePreferences = ResponseStylePreferences(length: .detailed)
        let withExplicit = PersonalMemoryContext.resolve(in: state, question: "帮我查进展", includeChatFeedback: true)
        try expect(withExplicit.text.contains("展开背景"), "显式关于我偏好必须保留")
        try expect(!withExplicit.appliedStyleBadges.contains(ChatFeedbackRuleKind.concise.badgeTitle), "显式关于我篇幅设定必须覆盖冲突的反馈学习规则")
        try expect(withExplicit.appliedStyleBadges.contains(ChatFeedbackRuleKind.conclusionFirst.badgeTitle), "不冲突的反馈学习规则应继续生效")

        // Individual rule disable.
        state.chatFeedbackProfile.setRuleDisabled(.conclusionFirst, disabled: true)
        let afterRuleDisable = PersonalMemoryContext.resolve(in: state, question: "帮我查进展", includeChatFeedback: true)
        try expect(!afterRuleDisable.appliedStyleBadges.contains(ChatFeedbackRuleKind.conclusionFirst.badgeTitle), "停用单条规则后应立即失效")

        // Global pause disables all learned rules and source bias.
        state.chatFeedbackProfile.setRuleDisabled(.conclusionFirst, disabled: false)
        state.chatFeedbackProfile.settings.learningEnabled = false
        try expect(ChatFeedbackLearning.activeRules(in: state.chatFeedbackProfile).isEmpty, "关闭反馈学习总开关后不应返回任何活跃规则")
        try expect(ChatFeedbackLearning.sourceBias(in: state.chatFeedbackProfile).isEmpty, "关闭反馈学习总开关后不应返回任何来源权重")
    }

    private static func sourceBiasReordersWithoutDroppingSoleEvidence() throws {
        let now = Date.now
        let sourceA = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: now,
            sourceAppName: "合成记录",
            sourceBundleIdentifier: "example.chat-feedback",
            contentHash: "hash-a",
            ocrText: "合成事项：Orion 发布检查方案 A 已整理",
            textOrigin: .userInput
        )
        let sourceB = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: now.addingTimeInterval(-60),
            sourceAppName: "合成记录",
            sourceBundleIdentifier: "example.chat-feedback",
            contentHash: "hash-b",
            ocrText: "合成事项：Orion 发布检查方案 B 已整理",
            textOrigin: .userInput
        )
        let summary = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "Orion 发布检查",
            sourceCaptureIDs: [sourceA.id, sourceB.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(section: .progress, title: "Orion 发布检查方案 A", detail: "Orion 发布检查方案 A 已整理", evidenceIDs: [sourceA.id]),
                DailySummaryItem(section: .progress, title: "Orion 发布检查方案 B", detail: "Orion 发布检查方案 B 已整理", evidenceIDs: [sourceB.id])
            ]
        )

        var state = RecallState(captures: [sourceA, sourceB], dailySummaries: [summary])
        // Without feedback, A is newer so A ranks first.
        let baseline = MemoryReadTools(state: state).preliminary(question: "Orion 发布检查方案", limit: 4)
        try expect(baseline.first?.sourceIDs == [sourceA.id], "无反馈时较新的匹配记录 A 应排在前面")

        // Dislike A as irrelevant and like B -> B should overtake A in both MemoryReadTools and MemoryRetrievalEngine.
        state.chatFeedbackProfile.record(messageID: UUID(), helpful: false, reasons: [ChatFeedbackReason.irrelevantSources], citedSourceIDs: [sourceA.id])
        state.chatFeedbackProfile.record(messageID: UUID(), helpful: true, citedSourceIDs: [sourceB.id])

        let rerankedTools = MemoryReadTools(state: state).preliminary(question: "Orion 发布检查方案", limit: 4)
        try expect(rerankedTools.first?.sourceIDs == [sourceB.id], "反馈学习后，被点赞来源 B 应在 MemoryReadTools 中排到被点踩来源 A 前面")

        let plan = MemoryRetrievalEngine().plan(question: "Orion 发布检查方案", state: state, fallback: [sourceA, sourceB])
        let orderedRaw = plan.evidence.flatMap { plan.sourceIDs[$0.id] ?? [$0.id] }
        let idxA = orderedRaw.firstIndex(of: sourceA.id)
        let idxB = orderedRaw.firstIndex(of: sourceB.id)
        try expect(idxB != nil && (idxA == nil || idxB! < idxA!), "反馈学习后，MemoryRetrievalEngine 也应把 B 排在 A 之前")

        // Even with maximum negative penalty, a sole matching record is never silently dropped.
        var soleState = RecallState(captures: [sourceA], dailySummaries: [
            DailySummary(
                day: Calendar.current.startOfDay(for: now),
                content: "Orion 发布检查",
                sourceCaptureIDs: [sourceA.id],
                todos: [],
                generationKind: .cloud,
                items: [DailySummaryItem(section: .progress, title: "Orion 发布检查方案 A", detail: "Orion 发布检查方案 A 已整理", evidenceIDs: [sourceA.id])]
            )
        ])
        soleState.chatFeedbackProfile.record(messageID: UUID(), helpful: false, reasons: [ChatFeedbackReason.irrelevantSources], citedSourceIDs: [sourceA.id])
        soleState.chatFeedbackProfile.record(messageID: UUID(), helpful: false, reasons: [ChatFeedbackReason.inaccurateFact], citedSourceIDs: [sourceA.id])
        let soleResults = MemoryReadTools(state: soleState, deprioritizedSourceIDs: [sourceA.id]).preliminary(question: "Orion 发布检查方案", limit: 4)
        try expect(soleResults.contains(where: { $0.sourceIDs.contains(sourceA.id) }), "负向排序权重不得静默隐藏唯一匹配的事实来源")
    }

    private static func regenerationInjectsRetryFeedbackAndRespectsSkipPersonal() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-chat-fb-retry-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }

        let now = Date.now
        let sourceA = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: now,
            sourceAppName: "合成记录",
            sourceBundleIdentifier: "example.chat-feedback",
            contentHash: "retry-hash-a",
            ocrText: "合成记录：Vega 模块完成了接口联调",
            textOrigin: .userInput
        )
        let summary = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "Vega 联调",
            sourceCaptureIDs: [sourceA.id],
            todos: [],
            generationKind: .cloud,
            items: [DailySummaryItem(section: .progress, title: "Vega 模块完成接口联调", detail: "Vega 模块已完成接口联调，待验收。", evidenceIDs: [sourceA.id])]
        )
        var initial = RecallState(captures: [sourceA], dailySummaries: [summary])
        initial.privacy.cloudUseEnabled = true
        initial.llmConfiguration.provider = .openAICompatible
        initial.llmConfiguration.baseURLString = "https://example.invalid/v1"
        initial.llmConfiguration.model = "synthetic-model"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(initial).write(to: storage.stateURL)

        let store = try verificationStore(storage: storage)
        let user = ConversationMessage(role: .user, content: "Vega 模块现在什么进展？")
        let badAnswer = ConversationMessage(role: .assistant, content: "很长的旧回答内容。", citations: [sourceA.id])
        try await store.addMessage(user)
        try await store.addMessage(badAnswer)
        try await store.rateMessage(id: badAnswer.id, helpful: false, reasons: [.tooVerbose, .irrelevantSources])

        let context = try await store.prepareRegenerationContext(removingAssistantMessageID: badAnswer.id)
        try expect(context?.question == user.content, "prepareRegenerationContext 必须返回原问题")
        try expect(context?.retryFeedback?.deprioritizedSourceIDs.contains(sourceA.id) == true, "引用无关重答时应临时降权上一轮引用的来源")
        try expect(context?.retryFeedback?.guidanceText.contains("偏冗长") == true, "重答纠偏提示应包含用户选择的负反馈原因")

        let assistant = MemoryAssistant(store: store)
        let responderWithFeedback = CapturingResponder(replyText: "Vega 已完成接口联调，目前待验收。")
        let retried = try await assistant.ask(
            context!.question,
            model: responderWithFeedback,
            retryFeedback: context?.retryFeedback
        )
        let firstSupplementary = responderWithFeedback.requests.first?.supplementaryContext ?? ""
        try expect(firstSupplementary.contains("偏冗长"), "重答请求必须把负反馈纠偏要求传递给模型")
        try expect(firstSupplementary.contains("精简"), "重答请求应同时携带从历史反馈学到的边界规则")
        try expect(retried.appliedStyleBadges?.contains(ChatFeedbackRuleKind.concise.badgeTitle) == true, "重答结果应透明标注应用的反馈偏好")

        // When skipPersonalContext is true (不带个人偏好重答), learned feedback rules must not be injected.
        let responderNeutral = CapturingResponder(replyText: "Vega 已完成接口联调。")
        let neutral = try await assistant.ask(
            "Vega 模块现在什么进展？",
            model: responderNeutral,
            skipPersonalContext: true
        )
        let neutralSupplementary = responderNeutral.requests.first?.supplementaryContext ?? ""
        try expect(!neutralSupplementary.contains("赞/踩反馈学到的回答偏好"), "不带个人偏好重答时不得注入反馈学习规则")
        try expect(neutral.appliedStyleBadges == nil, "不带个人偏好重答时不应标注偏好徽章")
    }

    private static func explicitSourceExclusionFiltersRetryEvenWhenLearningPaused() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-chat-fb-exclude-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }

        let now = Date.now
        let noisy = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: now,
            sourceAppName: "为知笔记",
            sourceBundleIdentifier: "example.wiz",
            contentHash: "exclude-noisy",
            ocrText: "Orion 个人感悟笔记：减少反刍",
            textOrigin: .userInput
        )
        let relevant = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: now.addingTimeInterval(-60),
            sourceAppName: "Xcode",
            sourceBundleIdentifier: "example.xcode",
            contentHash: "exclude-relevant",
            ocrText: "Orion 模块完成了核心接口联调，待验收",
            textOrigin: .userInput
        )
        let summary = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "Orion 进展",
            sourceCaptureIDs: [noisy.id, relevant.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(section: .progress, title: "Orion 个人感悟笔记", detail: "减少反刍与焦虑", evidenceIDs: [noisy.id]),
                DailySummaryItem(section: .progress, title: "Orion 接口联调", detail: "完成核心接口联调，待验收。", evidenceIDs: [relevant.id])
            ]
        )
        var initial = RecallState(captures: [noisy, relevant], dailySummaries: [summary])
        initial.privacy.cloudUseEnabled = true
        initial.llmConfiguration.provider = .openAICompatible
        initial.llmConfiguration.baseURLString = "https://example.invalid/v1"
        initial.llmConfiguration.model = "synthetic-model"
        initial.chatFeedbackProfile.settings.learningEnabled = false
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(initial).write(to: storage.stateURL)

        let store = try verificationStore(storage: storage)
        let user = ConversationMessage(role: .user, content: "Orion 现在什么进展？")
        let badAnswer = ConversationMessage(role: .assistant, content: "包含无关笔记的回答。", citations: [noisy.id, relevant.id])
        try await store.addMessage(user)
        try await store.addMessage(badAnswer)

        // Even with learning paused, explicit user exclusion must build retryFeedback and omit excluded sources.
        let context = try await store.prepareRegenerationContext(
            removingAssistantMessageID: badAnswer.id,
            explicitlyExcludedSourceIDs: [noisy.id]
        )
        try expect(context?.retryFeedback?.excludedSourceIDs == [noisy.id], "手动排除来源重答必须携带 excludedSourceIDs")

        let assistant = MemoryAssistant(store: store)
        let responder = CapturingResponder(replyText: "Orion 已完成接口联调，目前待验收。")
        let retried = try await assistant.ask(
            context!.question,
            model: responder,
            retryFeedback: context?.retryFeedback,
            priorRevisions: context?.preservedRevisions ?? []
        )
        try expect(!retried.citations.contains(noisy.id), "手动排除的不相关来源不得再出现在重答引用中：\(retried.citations)")
        try expect(retried.citations.contains(relevant.id), "未被排除的相关来源必须保留在重答结果中：\(retried.citations)")
        try expect(retried.versionCount == 2 && retried.activeVersionIndex == 1, "原地重答必须保留上一版形成 < 1 / 2 > 版本历史")

        // Switch back to v1 and confirm persistence, then switch to v2 and verify deleting noisy capture purges v1 safely.
        let switchedToV1 = try await store.switchAssistantMessageVersion(messageID: retried.id, toIndex: 0)
        try expect(switchedToV1, "应支持切回上一版回答进行对比")
        let reopened = try verificationStore(storage: storage)
        let afterSwitch = await reopened.snapshot().messages.first { $0.id == retried.id }
        try expect(afterSwitch?.activeVersionIndex == 0 && afterSwitch?.content == badAnswer.content, "切换回答版本后必须持久生效")

        _ = try await reopened.switchAssistantMessageVersion(messageID: retried.id, toIndex: 1)
        _ = try await reopened.deleteCapture(id: noisy.id)
        let afterDelete = await reopened.snapshot().messages.first { $0.id == retried.id }
        try expect(afterDelete?.revisions == nil, "删除旧版本引用的原始记录后，不得在版本历史中残留已删证据")
    }

    private static func deletionAndClearCleanup() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-chat-fb-clean-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)

        let source = CaptureRecord(
            id: UUID(),
            eventTemplate: .manualMoment,
            createdAt: .now,
            sourceAppName: "合成记录",
            sourceBundleIdentifier: "example.chat-feedback",
            contentHash: "clean-hash",
            ocrText: "待删除的合成记录",
            textOrigin: .userInput
        )
        try await store.addCapture(source)
        let user = ConversationMessage(role: .user, content: "合成问题")
        let answer = ConversationMessage(role: .assistant, content: "合成回答", citations: [source.id])
        try await store.addMessage(user)
        try await store.addMessage(answer)
        try await store.rateMessage(id: answer.id, helpful: true)

        _ = try await store.deleteCapture(id: source.id)
        let afterDelete = await store.snapshot()
        let remainingSources = afterDelete.chatFeedbackProfile.entries.flatMap(\.citedSourceIDs)
        try expect(!remainingSources.contains(source.id), "删除来源记录时必须同步清理反馈学习中对应的来源引用")

        try await store.clearChatFeedbackLearning()
        let reopened = try verificationStore(storage: storage)
        let afterClear = await reopened.snapshot()
        try expect(afterClear.chatFeedbackProfile.entries.isEmpty, "清空反馈学习记录后必须清空全部反馈条目并持久化")
    }
}
