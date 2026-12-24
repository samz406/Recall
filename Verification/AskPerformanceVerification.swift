import Foundation
import RecallKit

/// 问一问的性能相关约束：隐私复核只比较修订号，不逐条比对全部文本。
@MainActor
enum AskPerformanceVerification {
    private struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func run() async throws {
        try await messagesDoNotBumpCaptureRevision()
        try await finalRequestDropsDuplicatedToolText()
        try await messagesLiveInSidecar()
        try await plainFactsSkipModelAudit()
        try await completionClaimsAreStillAudited()
        try await failedPlanningAnswersFromReadMaterial()
        try await topicSpanQuerySkipsUnrelatedTodayRefresh()
        try await auditRequestTrimsToCitedEntriesOnly()
        try await utilityDirectRoutesSkipPlanningAndRespectBoundaries()
        try await evidencePreviewEmitsInterpretedItemsWithoutRawOCRLeak()
        print("PASS: 10 ask performance scenarios (capture revision, duplicated tool text, message sidecar, local precheck, audit retained & trimmed, today-review keyword gate, utility direct routes, redacted evidence preview)")
    }

    /// Agent 中途失败但已经读过材料时，直接用它回答，不重跑整条回退流水线。
    private static func failedPlanningAnswersFromReadMaterial() async throws {
        let (storage, store, capture) = try await AskAgentVerification.fixture("AtlasScopeToken was saved")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let script = ScriptedAskModel { request in
            if request.purpose == .chatPlanning, !request.question.contains("已读取的工具结果") {
                return LLMAnswer(content: json(["calls": [["tool": "read_records", "args": ["ids": [capture.id.uuidString]]]]]), citedCaptureIDs: [])
            }
            if request.purpose == .chatPlanning { return LLMAnswer(content: "不是 JSON", citedCaptureIDs: []) }
            return LLMAnswer(content: "不应走到完整回退流水线", citedCaptureIDs: [])
        }
        var steps: [String] = []
        let answer = try await MemoryAssistant(store: store).ask("AtlasScopeToken", model: script, onStep: { name, _ in steps.append(name) })
        try expect(steps.contains { $0.hasPrefix("agent-partial") }, "没有记录部分回答")
        try expect(answer.content.contains("AtlasScopeToken"), "没有用已读材料回答")
        let purposes = await script.recorded().map(\.purpose)
        try expect(!purposes.contains(.chat), "失败后仍重跑了完整的回答流水线")
    }

    /// 方案 B：没有完成/上线/日期/数字断言的普通事实，由本地预检放行，不再调用模型核对。
    private static func plainFactsSkipModelAudit() async throws {
        let (storage, store, capture) = try await AskAgentVerification.fixture("今天整理了发布文档的目录结构。")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let script = ScriptedAskModel { request in
            if request.purpose == .chatPlanning {
                return LLMAnswer(content: #"{"answer":"整理了发布文档的目录结构","citations":[""# + capture.id.uuidString + #""]}"#, citedCaptureIDs: [])
            }
            return LLMAnswer(content: "不应被调用", citedCaptureIDs: [])
        }
        let answer = try await MemoryAssistant(store: store).ask("发布文档", model: script)
        let purposes = await script.recorded().map(\.purpose)
        try expect(!purposes.contains(.answerVerification), "普通事实仍调用了模型核对")
        try expect(answer.content.contains("目录结构"), "回答被改写或丢失")
    }

    /// 涉及“已上线”这类结论时必须核对，不能原样放行。
    private static func completionClaimsAreStillAudited() async throws {
        let (storage, store, capture) = try await AskAgentVerification.fixture("测试通过，等审批后再上线。")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let script = ScriptedAskModel { request in
            if request.purpose == .chatPlanning {
                return LLMAnswer(content: #"{"answer":"功能已上线","citations":[""# + capture.id.uuidString + #""]}"#, citedCaptureIDs: [])
            }
            if request.purpose == .answerVerification { return LLMAnswer(content: #"{"claims":[]}"#, citedCaptureIDs: []) }
            return LLMAnswer(content: "已核对", citedCaptureIDs: [])
        }
        let answer = try await MemoryAssistant(store: store).ask("上线了吗", model: script)
        let purposes = await script.recorded().map(\.purpose)
        // “等审批后再上线”不支持“已上线”：本地核对直接删掉这句，不需要再调用模型。
        try expect(!purposes.contains(.answerVerification), "本地已能判定的完成断言仍调用了模型核对")
        try expect(!answer.content.contains("已上线") && answer.content.contains("审批"), "不被支持的完成断言原样返回，或兜底没有展示已整理的事项")
    }

    /// 消息独立写入 SQLite `conversation_messages` 表，不递增 `captureContentRevision`，
    /// 不再生成旧版 `conversation.json` sidecar，重新打开后完整读回。
    private static func messagesLiveInSidecar() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-ask-sidecar-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        do {
            let store = try verificationStore(storage: storage)
            try await store.addCapture(CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证",
                sourceBundleIdentifier: "example.ask-sidecar", contentHash: UUID().uuidString, ocrText: "ATLAS-CAPTURE-TEXT", textOrigin: .userInput))
            let revBefore = await store.captureContentRevision()
            try await store.addMessage(ConversationMessage(role: .user, content: "SIDECAR-SYNTHETIC-1"))
            let revAfter = await store.captureContentRevision()
            try expect(revAfter == revBefore, "写入会话消息不应递增 captureContentRevision")
        }
        try expect(!FileManager.default.fileExists(atPath: storage.conversationURL.path), "SQLite 权威存储下不应再生成 conversation.json sidecar")

        let reopened = try verificationStore(storage: storage)
        let messages = await reopened.snapshot().messages
        try expect(messages.contains { $0.content == "SIDECAR-SYNTHETIC-1" }, "重新打开后消息应还在")
    }

    /// 逐来源原文已经随 shown 发给回答模型，最终请求不再重复携带同样的工具结果；
    /// 不提供逐来源原文的工具（如 list_days）仍要保留。
    private static func finalRequestDropsDuplicatedToolText() async throws {
        let (storage, store, capture) = try await AskAgentVerification.fixture("AtlasScopeToken was saved")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let script = ScriptedAskModel { request in
            if request.purpose == .chatPlanning {
                let tool = request.question.contains("已读取的工具结果") ? "read_records" : "list_days"
                let args: [String: Any] = tool == "read_records" ? ["ids": [capture.id.uuidString]] : ["from": "2026-01-01", "to": "2026-01-01"]
                return LLMAnswer(content: json(["calls": [["tool": tool, "args": args]]]), citedCaptureIDs: [])
            }
            return LLMAnswer(content: "按已读材料回答", citedCaptureIDs: [])
        }
        _ = try await MemoryAssistant(store: store).ask("AtlasScopeToken", model: script, limits: AskLimits(maxRounds: 2))
        let chat = await script.recorded().first { $0.purpose == .chat }
        let supplement = chat?.supplementaryContext ?? ""
        try expect(chat != nil, "应走到最终回答请求")
        try expect(!supplement.contains("[read_records]"), "最终回答请求不应重复携带已作为逐来源原文提供的工具结果")
        try expect(supplement.contains("[list_days]"), "没有逐来源原文的工具结果仍要保留")
    }

    /// 聊天消息会让整份存档重写，但不是截图内容变化；隐私复核不该因此走慢路径。
    private static func messagesDoNotBumpCaptureRevision() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-ask-perf-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let capture = CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证", sourceBundleIdentifier: "example.ask-perf",
            contentHash: UUID().uuidString, ocrText: "AtlasScopeToken 合成文本", textOrigin: .userInput)
        try await store.addCapture(capture)
        let before = await store.captureContentRevision()
        try await store.addMessage(ConversationMessage(role: .user, content: "你好"))
        let afterMessage = await store.captureContentRevision()
        try expect(before == afterMessage, "聊天消息不应改变截图内容修订号")

        let other = CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证", sourceBundleIdentifier: "example.ask-perf",
            contentHash: UUID().uuidString, ocrText: "另一条合成文本", textOrigin: .userInput)
        try await store.addCapture(other)
        let afterCapture = await store.captureContentRevision()
        try expect(afterCapture != afterMessage, "新增截图必须改变截图内容修订号")
    }

    /// 带明确主题词的时间跨度提问，若今日未覆盖新截图与该主题无关，必须 0ms 跳过整天回顾重算。
    private static func topicSpanQuerySkipsUnrelatedTodayRefresh() async throws {
        let cal = Calendar.current
        let now = Date.now
        let todayStart = cal.startOfDay(for: now)
        guard now.timeIntervalSince(todayStart) > 5 else { return }
        let (storage, store, placeholder) = try await AskAgentVerification.fixture("placeholder")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        _ = try await store.deleteCapture(id: placeholder.id)

        let yesterday = todayStart.addingTimeInterval(-3_600)
        let atlasCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: yesterday,
            sourceAppName: "合成编辑器",
            sourceBundleIdentifier: "example.allowed",
            contentHash: "atlas-yest",
            ocrText: "RAWOCR-ATLAS Atlas 检索提速已完成初版验证",
            textOrigin: .screenOCR
        )
        let lunchCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: todayStart.addingTimeInterval(max(1, now.timeIntervalSince(todayStart) * 0.5)),
            sourceAppName: "合成笔记",
            sourceBundleIdentifier: "example.allowed",
            contentHash: "lunch-today",
            ocrText: "RAWOCR-LUNCH 今天中午点了三明治与美式咖啡",
            textOrigin: .screenOCR
        )
        try await store.addCapture(atlasCap)
        try await store.addCapture(lunchCap)
        let ySummary = DailySummary(
            day: yesterday,
            content: "",
            sourceCaptureIDs: [atlasCap.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(
                    section: .progress,
                    title: "Atlas 检索提速已完成初版验证",
                    detail: "昨天完成 Atlas 检索提速初版验证",
                    evidenceIDs: [atlasCap.id],
                    knowledge: DailyItemKnowledge(topic: "Atlas", kind: .matter, status: "completed", ownedByUser: true, quotes: ["Atlas 检索提速"])
                )
            ]
        )
        try await store.upsertDailySummary(ySummary)

        let model = ScriptedAskModel { request in
            if request.purpose == .reviewSynthesis {
                throw Failure(message: "无关今日截图不应触发整天每日回顾重算")
            }
            return LLMAnswer(content: "最近一周 Atlas 检索提速已完成初版验证。[1]", citedCaptureIDs: [])
        }
        var steps: [String] = []
        let answer = try await MemoryAssistant(store: store).ask("最近一周 Atlas 有什么进展", model: model, onStep: { name, _ in steps.append(name) })
        let purposes = await model.recorded().map(\.purpose)
        try expect(!steps.contains("today-review") && !purposes.contains(.reviewSynthesis), "无关今日截图触发了整天回顾刷新：\(steps) \(purposes)")
        try expect(answer.citations == [atlasCap.id] && answer.content.contains("Atlas"), "跳过无关今日刷新后未正常回答 Atlas 进展：\(answer.content)")

        // Casual unscoped chat ("你好啊") must NEVER trigger today-review synthesis even when an unreviewed
        // screenshot from today happens to contain the matching bigram ("你好").
        let greetingShot = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: todayStart.addingTimeInterval(max(2, now.timeIntervalSince(todayStart) * 0.6)),
            sourceAppName: "合成聊天",
            sourceBundleIdentifier: "example.allowed",
            contentHash: "greeting-today",
            ocrText: "RAWOCR-CHAT 你好，下午两点联调见",
            textOrigin: .screenOCR
        )
        try await store.addCapture(greetingShot)
        let casualModel = ScriptedAskModel { request in
            if request.purpose == .reviewSynthesis {
                throw Failure(message: "普通闲聊命中今日裸 OCR 词条不应触发整天回顾重算")
            }
            return LLMAnswer(content: #"{"reply":"你好！有什么我可以帮你的？"}"#, citedCaptureIDs: [])
        }
        var casualSteps: [String] = []
        let casualAnswer = try await MemoryAssistant(store: store).ask("你好啊", model: casualModel, onStep: { name, _ in casualSteps.append(name) })
        let casualPurposes = await casualModel.recorded().map(\.purpose)
        try expect(!casualSteps.contains("today-review") && !casualPurposes.contains(.reviewSynthesis),
                   "普通闲聊“你好啊”误触发了今日回顾整理：\(casualSteps) \(casualPurposes)")
        try expect(casualAnswer.content.contains("你好") && casualAnswer.citations.isEmpty,
                   "普通闲聊未能直接回复：\(casualAnswer.content)")
    }

    /// 核验模型只接收风险句实际引用的材料条目（并保留原始编号），无引用风险句仍回退发送全部材料。
    private static func auditRequestTrimsToCitedEntriesOnly() async throws {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let e1 = AnswerGrounding.testEntry(text: "Alpha 完成了方案评审", sourceIDs: [id1])
        let e2 = AnswerGrounding.testEntry(text: "Beta 在 11月18日 完成了 5 项接口联调", sourceIDs: [id2])
        let e3 = AnswerGrounding.testEntry(text: "Gamma 待安排下周排期", sourceIDs: [id3])

        let citedSpy = ScriptedAskModel { _ in LLMAnswer(content: #"{"unsupported":[]}"#, citedCaptureIDs: []) }
        let verifiedCited = try await AnswerGrounding.verify(
            draft: "Beta 在 11月18日 完成了 5 项接口联调。[2]",
            question: "Beta 进展",
            entries: [e1, e2, e3],
            responder: citedSpy
        )
        let auditReq = await citedSpy.recorded().first { $0.purpose == .answerVerification }
        try expect(auditReq != nil, "含数字与日期的风险句必须继续调用模型核验")
        try expect(auditReq?.context.count == 1, "已标明引用的风险句核验应仅发送被引用条目，实际发送 \(auditReq?.context.count ?? 0) 条")
        try expect(auditReq?.context.first?.ocrText.hasPrefix("材料 [2]") == true, "裁剪核验上下文后必须保留原始 [2] 编号")
        try expect(auditReq?.outputTokenLimit == 256, "核验请求 outputTokenLimit 营收紧至 256")
        try expect(verifiedCited.sourceIDs == [id2], "核验后引用来源未正确映射到 Beta")

        let uncitedSpy = ScriptedAskModel { _ in LLMAnswer(content: #"{"unsupported":[]}"#, citedCaptureIDs: []) }
        _ = try await AnswerGrounding.verify(
            draft: "Beta 完成了 5 项接口联调。",
            question: "Beta 进展",
            entries: [e1, e2, e3],
            responder: uncitedSpy
        )
        let uncitedAudit = await uncitedSpy.recorded().first { $0.purpose == .answerVerification }
        try expect(uncitedAudit?.context.count == 3, "无编号风险句核验必须回退发送全部候选材料以免误判")
    }

    /// 明确的提醒列表与长期记忆查询跳过首轮规划直通回答；排障/创建及关闭引用开关时保持原行为。
    private static func utilityDirectRoutesSkipPlanningAndRespectBoundaries() async throws {
        let (storage, store, capture) = try await AskAgentVerification.fixture("每周五复盘项目进度")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let reminder = ReminderCandidate(
            title: "周五提交架构评审纪要",
            detail: "整理最终决议并同步团队",
            dueAt: Date.now.addingTimeInterval(3_600),
            sourceCaptureIDs: [capture.id],
            confidence: 0.95,
            status: .scheduled,
            origin: .manual
        )
        try await store.updateReminder(reminder)

        let snap = await store.snapshot()
        try expect(AskAgent.utilityDirectCalls("提醒弹框为什么没弹出？", in: snap) == nil, "提醒排障提问不应命中提醒列表直通路由")
        try expect(AskAgent.utilityDirectCalls("明天上午9点提醒我开会", in: snap) == nil, "创建提醒意图不应命中提醒列表直通路由")

        let reminderModel = ScriptedAskModel { request in
            if request.purpose == .chatPlanning {
                throw Failure(message: "明确的提醒列表查询不应再走首轮规划")
            }
            return LLMAnswer(content: "你当前有一条待处理提醒：周五提交架构评审纪要。[1]", citedCaptureIDs: [])
        }
        var steps: [String] = []
        let reminderAnswer = try await MemoryAssistant(store: store).ask("我有哪些待处理提醒？", model: reminderModel, onStep: { name, _ in steps.append(name) })
        let reminderPurposes = await reminderModel.recorded().map(\.purpose)
        try expect(steps.contains("utility-local") && !reminderPurposes.contains(.chatPlanning), "提醒查询未走本地直通路由：\(steps) \(reminderPurposes)")
        try expect(reminderAnswer.citations == [capture.id] && reminderAnswer.content.contains("架构评审纪要"), "提醒直通回答缺少预期内容或来源")

        // When referenceInChat is false, about-me memory direct route must stay off.
        var disabledState = snap
        disabledState.memoryKnowledgeSettings.referenceInChat = false
        try expect(AskAgent.utilityDirectCalls("你记住了我哪些偏好？", in: disabledState) == nil, "关闭长期记忆引用时不得命中记忆直通路由")
    }

    /// 命中依据预览胶囊在模型完成前即刻推送已整理脱敏条目，绝不泄露 RAWOCR 或排除应用，且 onPartial 保持空。
    private static func evidencePreviewEmitsInterpretedItemsWithoutRawOCRLeak() async throws {
        let (storage, store, placeholder) = try await AskAgentVerification.fixture("placeholder")
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        _ = try await store.deleteCapture(id: placeholder.id)

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))!.addingTimeInterval(3_600)
        let allowedCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: yesterday,
            sourceAppName: "合成终端",
            sourceBundleIdentifier: "example.allowed",
            contentHash: "preview-allowed",
            ocrText: "RAWOCR-NEVER-SHOW 终端构建日志",
            textOrigin: .screenOCR
        )
        let excludedCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: yesterday.addingTimeInterval(60),
            sourceAppName: "合成私密",
            sourceBundleIdentifier: "example.excluded",
            contentHash: "preview-excluded",
            ocrText: "RAWOCR-SECRET 私密内容",
            textOrigin: .screenOCR
        )
        try await store.addCapture(allowedCap)
        try await store.addCapture(excludedCap)
        var privacy = await store.snapshot().privacy
        privacy.excludedBundleIdentifiers.insert("example.excluded")
        try await store.updatePrivacy(privacy)

        let review = DailySummary(
            day: yesterday,
            content: "",
            sourceCaptureIDs: [allowedCap.id, excludedCap.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(
                    section: .progress,
                    title: "完成夜间构建流水线排查",
                    detail: "定位并修复编译缓存失效",
                    evidenceIDs: [allowedCap.id],
                    knowledge: DailyItemKnowledge(topic: "构建排查", kind: .matter, status: "completed", ownedByUser: true, quotes: ["构建"])
                ),
                DailySummaryItem(
                    section: .progress,
                    title: "EXCLUDED-PREVIEW-LEAK",
                    detail: "私密条目",
                    evidenceIDs: [excludedCap.id],
                    knowledge: DailyItemKnowledge(topic: "私密", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["私密"])
                )
            ]
        )
        try await store.upsertDailySummary(review)

        let model = ScriptedAskModel { _ in
            LLMAnswer(content: "昨天完成了夜间构建流水线排查。[1]", citedCaptureIDs: [])
        }
        var previews: [[ChatEvidencePreviewItem]] = []
        var partials: [String] = []
        let answer = try await MemoryAssistant(store: store).ask(
            "昨天我做了什么",
            model: model,
            onPartial: { partials.append($0) },
            onEvidencePreview: { previews.append($0) }
        )
        let flat = previews.flatMap { $0 }
        try expect(!flat.isEmpty, "问答未在思考阶段推送命中依据预览胶囊")
        try expect(flat.contains(where: { $0.title.contains("夜间构建流水线排查") && $0.sourceIDs == [allowedCap.id] }),
                   "依据预览胶囊缺少已整理事项标题或来源 ID：\(flat)")
        try expect(flat.allSatisfy { !$0.title.contains("RAWOCR") && !$0.title.contains("EXCLUDED-PREVIEW-LEAK") },
                   "依据预览胶囊泄露了原始 OCR 或已排除应用内容：\(flat)")
        try expect(partials.isEmpty, "预览胶囊不得触发 onPartial 泄露未核验正文")
        try expect(answer.citations == [allowedCap.id], "最终回答引用不正确")
    }
}
