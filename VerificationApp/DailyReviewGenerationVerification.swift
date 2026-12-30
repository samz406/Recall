import RecallAppCore
import Foundation
import RecallKit

extension RecallLayoutPreviews {
    private enum DailyGenerationFailure: Error { case failed(String) }

    /// Exercise the app's real queue and store entry points, without a network service or credentials.
    private actor DailyGenerationModel: LLMResponding {
        var calls = 0
        let pauseFirst: Bool
        let invalidResponses: Int
        let overloadResponses: Int
        var waiting = false
        var waiter: CheckedContinuation<Void, Never>?
        init(pauseFirst: Bool = false, invalidResponses: Int = 0, overloadResponses: Int = 0) {
            self.pauseFirst = pauseFirst
            self.invalidResponses = invalidResponses
            self.overloadResponses = overloadResponses
        }
        func count() -> Int { calls }
        func isWaiting() -> Bool { waiting }
        func release() { waiting = false; waiter?.resume(); waiter = nil }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            // The automatic persona refresh triggered after a successful daily review reuses whatever
            // responder the app currently has; answer it without touching the review call accounting below.
            if request.purpose == .personaInsight { return LLMAnswer(content: "{\"traits\":[]}", citedCaptureIDs: []) }
            calls += 1
            if calls <= overloadResponses { throw LLMResponseFailure(reason: .service, status: 529) }
            if calls <= invalidResponses { return LLMAnswer(content: "{broken", citedCaptureIDs: []) }
            guard request.purpose == .reviewSynthesis, let context = request.context.first,
                  let docs = try JSONSerialization.jsonObject(with: Data(context.ocrText.utf8)) as? [[String: Any]],
                  let first = docs.first, let id = first["id"] as? String, let text = first["text"] as? String else {
                throw DailyGenerationFailure.failed("每日回顾请求未使用所选日期的脱敏文本")
            }
            if pauseFirst, calls == 1 {
                waiting = true
                await withCheckedContinuation { waiter = $0 }
            }
            let quote = (first["quotes"] as? [String])?.first ?? text.components(separatedBy: "\n").last!
            let item: [String: Any] = ["section": "progress", "title": "Atlas 合成分页验证完成",
                "detail": "Atlas 合成分页验证结果已记录，原始来源保留。", "owner": "unknown", "status": "completed",
                "explicitCommitment": false, "condition": NSNull(), "evidence": [["id": id, "quote": quote]]]
            let coverage = docs.map { ["id": $0["id"]!, "disposition": ($0["id"] as? String) == id ? "used" : "background"] }
            let value: [String: Any] = ["overview": "Atlas 合成分页验证结果已记录。", "items": [item], "coverage": coverage]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self), citedCaptureIDs: [])
        }
    }

    @MainActor private static func dailyGenerationFixture(savedYesterday: Bool = false,
                                                          responder: DailyGenerationModel) throws -> RecallAppModel {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        state.llmConfiguration = LLMConfiguration(provider: .openAICompatible, baseURLString: "https://synthetic.invalid/v1", model: "synthetic")
        state.llmConfiguration.credentialReference = UUID().uuidString
        state.dailySummarySettings = DailySummarySettings(isEnabled: true, hour: 0, minute: 0)
        for offset in 1...4 {
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            state.captures.append(CaptureRecord(eventTemplate: .manualMoment, createdAt: day.addingTimeInterval(43_200),
                sourceAppName: "Synthetic Notes", contentHash: "synthetic-day-\(offset)",
                ocrText: "Atlas 合成分页验证已经完成，这是第 \(offset) 天的合成记录，原始来源保留。", textOrigin: .userInput))
        }
        if savedYesterday {
            let record = state.captures[0]
            state.dailySummaries = [DailySummary(day: record.createdAt, content: "合成的已保存回顾", sourceCaptureIDs: [record.id], todos: [], generationKind: .cloud)]
        }
        return try RecallAppModel(previewState: state, dailyReviewResponder: responder)
    }
    @MainActor private static func waitForDailyGeneration(_ model: RecallAppModel, paused: DailyGenerationModel? = nil) async throws {
        for _ in 0..<600 {
            if let paused {
                if await paused.isWaiting() { return }
            } else if !model.isGeneratingDailySummary { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DailyGenerationFailure.failed("每日回顾队列未在合成验证时限内结束：\(model.tasks.first?.phase ?? "无任务")")
    }
    @MainActor static func verifyDailyReviewGeneration() async throws {
        try await verifySingleDayIsolation()
        try await verifyStaleDailyQueue()
        try await verifyFailedDailyTaskIsSuperseded()
        try await verifyFailedRegenerationCanBeRetried()
        try await verifyExplicitDailyBatch()
        try await verifyDailyBatchCancellation()
        try await verifyScheduledRefreshWhenNewRecordsArrive()
        try await verifyPrematureFailedTaskAndOverloadRetry()
        try await verifyDiagnosticLogChatQuota()
        try await verifyBackfillReviewsAndContinueChat()
        print("PASS: native daily generation saved-date skip, scheduled incremental refresh, manual isolation, deduplication, failed-task supersession, regeneration retry, date-scoped status, batch, cancellation, and chat backfill auto-continue")
    }
    @MainActor private static func verifySingleDayIsolation() async throws {
        let responder = DailyGenerationModel(pauseFirst: true)
        let model = try dailyGenerationFixture(savedYesterday: true, responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let records = model.state.captures, old = model.state.dailySummaries[0]
        model.generateScheduledDailyReview(on: old.day)
        guard model.tasks.isEmpty else { throw DailyGenerationFailure.failed("自动任务重新生成了已有回顾") }
        model.generateScheduledDailyReview(on: records[2].createdAt)
        try await waitForDailyGeneration(model, paused: responder)
        model.generateScheduledDailyReview(on: records[1].createdAt)
        // Repeated clicks on an active date must not enqueue a second regeneration of that date.
        model.generateDailyReview(on: records[2].createdAt)
        model.generateDailyReview(on: records[3].createdAt)
        guard model.dailyReviewTask(on: records[2].createdAt)?.isRunning == true,
              model.dailyReviewTask(on: records[1].createdAt) == nil else {
            throw DailyGenerationFailure.failed("其他日期页面显示了当前生成任务")
        }
        await responder.release()
        try await waitForDailyGeneration(model)
        let count = await responder.count()
        guard count == 2, model.state.dailySummaries.count == 3,
              model.state.dailySummaries.contains(where: { $0.id == old.id }),
              !model.state.dailySummaries.contains(where: { Calendar.current.isDate($0.day, inSameDayAs: records[1].createdAt) }),
              model.tasks.allSatisfy({ $0.state == .succeeded || $0.state == .partial }) else {
            throw DailyGenerationFailure.failed("单日操作继续了其他日期的自动补齐，或重复生成/覆盖已有日期：\(model.tasks.map(\.phase))")
        }
        model.generateMissedDailySummaryIfNeeded()
        guard !model.isGeneratingDailySummary else { throw DailyGenerationFailure.failed("手动完成后刷新立即重启自动补齐") }
    }
    @MainActor private static func verifyStaleDailyQueue() async throws {
        let responder = DailyGenerationModel(pauseFirst: true), external = DailyGenerationModel()
        let model = try dailyGenerationFixture(responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let records = model.state.captures
        model.generateScheduledDailyReview(on: records[2].createdAt)
        try await waitForDailyGeneration(model, paused: responder)
        model.generateScheduledDailyReview(on: records[1].createdAt)
        // Another legitimate generation saves a queued date before this queue reaches it.
        let calendar = Calendar.current, day = calendar.startOfDay(for: records[1].createdAt)
        let saved = try await model.store.generateDirectDailyReview(day: day,
            period: ReviewPeriod(start: day, end: calendar.date(byAdding: .day, value: 1, to: day)!), responder: external).summary
        await responder.release()
        try await waitForDailyGeneration(model)
        let count = await responder.count()
        guard count == 1, model.tasks.count == 1, model.state.dailySummaries.contains(where: { $0.id == saved.id }) else {
            throw DailyGenerationFailure.failed("队列执行前没有复查日期，已保存回顾被再次生成")
        }
    }
    @MainActor private static func verifyFailedDailyTaskIsSuperseded() async throws {
        let responder = DailyGenerationModel(invalidResponses: 2)
        let model = try dailyGenerationFixture(responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let day = model.state.captures[1].createdAt
        model.generateScheduledDailyReview(on: day)
        try await waitForDailyGeneration(model)
        guard let failed = model.dailyReviewTask(on: day), failed.state == .failed, model.canRetryTask(failed) else {
            throw DailyGenerationFailure.failed("失败日期没有进入可手动重试状态")
        }
        for _ in 0..<3 { model.generateScheduledDailyReview(on: day) }
        guard !model.isGeneratingDailySummary else { throw DailyGenerationFailure.failed("失败日期被自动重新排队") }

        model.generateDailyReview(on: day)
        model.generateDailyReview(on: day)
        try await waitForDailyGeneration(model)
        model.retryTask(failed.id)
        model.generateScheduledDailyReview(on: day)
        let calls = await responder.count()
        let status = model.dailyReviewTask(on: day)?.state
        guard calls == 3, model.state.dailySummaries.count == 1, model.tasks.count == 1,
              status == .succeeded || status == .partial, model.taskRetryActions[failed.id] == nil,
              !model.isGeneratingDailySummary else {
            throw DailyGenerationFailure.failed("手动补生成后旧失败仍可执行，或同日期出现多份回顾/任务")
        }
    }

    @MainActor private static func verifyFailedRegenerationCanBeRetried() async throws {
        let responder = DailyGenerationModel(invalidResponses: 2)
        let model = try dailyGenerationFixture(savedYesterday: true, responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let old = model.state.dailySummaries[0]
        model.generateDailyReview(on: old.day)
        try await waitForDailyGeneration(model)
        guard let failed = model.dailyReviewTask(on: old.day), failed.state == .failed, model.canRetryTask(failed),
              model.state.dailySummaries.first?.id == old.id else {
            throw DailyGenerationFailure.failed("重生成失败时未保留原回顾")
        }
        model.retryTask(failed.id)
        try await waitForDailyGeneration(model)
        let calls = await responder.count()
        guard calls == 3, model.state.dailySummaries.count == 1,
              model.state.dailySummaries.first?.versions?.first?.id == old.id,
              model.dailyReviewTask(on: old.day)?.state == .succeeded else {
            throw DailyGenerationFailure.failed("重试重生成任务时跳过了已有回顾的日期")
        }
    }

    @MainActor private static func verifyExplicitDailyBatch() async throws {
        let responder = DailyGenerationModel(), model = try dailyGenerationFixture(savedYesterday: true, responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let days = Array(model.state.captures.suffix(2).map(\.createdAt))
        // Compare with the saved archive version, whose ISO-8601 dates omit subseconds.
        let saved = await model.store.snapshot().dailySummaries[0]
        model.backfillDailyReviews(days + days + [saved.day])
        try await waitForDailyGeneration(model)
        let count = await responder.count()
        guard count == 2, model.state.dailySummaries.count == 3, model.state.dailySummaries.contains(saved),
              model.tasks.allSatisfy({ $0.state == .succeeded || $0.state == .partial }) else {
            throw DailyGenerationFailure.failed("批量补生成请求 \(count) 次，已保存 \(model.state.dailySummaries.count) 天，旧稿保留 \(model.state.dailySummaries.contains(saved))，任务 \(model.tasks.map(\.phase))")
        }
    }
    @MainActor private static func verifyDailyBatchCancellation() async throws {
        let responder = DailyGenerationModel(pauseFirst: true), model = try dailyGenerationFixture(responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let days = Array(model.state.captures.suffix(2).map(\.createdAt))
        model.backfillDailyReviews(days)
        try await waitForDailyGeneration(model, paused: responder)
        model.cancelDailyReview()
        await responder.release()
        try await waitForDailyGeneration(model)
        let cancelledCount = await responder.count()
        guard cancelledCount == 1, model.state.dailySummaries.isEmpty, model.tasks.count == 1,
              model.tasks.first?.state == .cancelled else { throw DailyGenerationFailure.failed("取消后继续生成批次中的其他日期") }
        if let id = model.tasks.first?.id { model.retryTask(id) }
        try await waitForDailyGeneration(model)
        guard model.state.dailySummaries.count == 1 else { throw DailyGenerationFailure.failed("取消后无法手动重试") }
    }

    @MainActor private static func verifyScheduledRefreshWhenNewRecordsArrive() async throws {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let morning = CaptureRecord(eventTemplate: .manualMoment, createdAt: yesterday.addingTimeInterval(10 * 3600),
            sourceAppName: "Synthetic Notes", contentHash: "refresh-morning",
            ocrText: "Atlas 上午完成了第一轮合成分页验证，原始来源保留。", textOrigin: .userInput)
        let afternoon = CaptureRecord(eventTemplate: .manualMoment, createdAt: yesterday.addingTimeInterval(16 * 3600),
            sourceAppName: "Synthetic Notes", contentHash: "refresh-afternoon",
            ocrText: "Atlas 下午新增了边界回归验证并全部通过，原始来源保留。", textOrigin: .userInput)
        let old = DailySummary(day: yesterday, createdAt: yesterday.addingTimeInterval(10 * 3600 + 17 * 60),
            content: "上午手动生成的合成回顾", sourceCaptureIDs: [morning.id], todos: [], generationKind: .cloud)

        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        state.llmConfiguration = LLMConfiguration(provider: .openAICompatible, baseURLString: "https://synthetic.invalid/v1", model: "synthetic")
        state.llmConfiguration.credentialReference = UUID().uuidString
        state.dailySummarySettings = DailySummarySettings(isEnabled: true, hour: 0, minute: 0, targetDay: .previousDay)
        state.captures = [morning, afternoon]
        state.dailySummaries = [old]

        // 1. 定时刷新成功纳入新增记录，保留旧版本，且不会再次自动重跑。
        let responder = DailyGenerationModel()
        let model = try RecallAppModel(previewState: state, dailyReviewResponder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        model.generateScheduledDailyReview(on: yesterday)
        try await waitForDailyGeneration(model)
        let firstCalls = await responder.count()
        guard firstCalls == 1,
              let updated = model.state.dailyReview(on: yesterday),
              updated.id != old.id,
              updated.versions?.first?.id == old.id,
              Set(updated.sourceCaptureIDs).isSuperset(of: [morning.id, afternoon.id]) else {
            throw DailyGenerationFailure.failed("定时总结到点未自动更新含新增记录的已有回顾")
        }
        model.generateScheduledDailyReview(on: yesterday)
        model.generateMissedDailySummaryIfNeeded()
        try await waitForDailyGeneration(model)
        guard await responder.count() == 1 else {
            throw DailyGenerationFailure.failed("定时刷新完成后又重复自动触发了生成")
        }

        // 2. 定时刷新失败时，保留原回顾且任务卡片支持手动重试（replacingDailyReviewID 正确匹配旧回顾）。
        let failingResponder = DailyGenerationModel(invalidResponses: 2)
        let failingModel = try RecallAppModel(previewState: state, dailyReviewResponder: failingResponder)
        defer { try? FileManager.default.removeItem(at: failingModel.storage.rootURL) }
        failingModel.generateScheduledDailyReview(on: yesterday)
        try await waitForDailyGeneration(failingModel)
        guard let failedTask = failingModel.dailyReviewTask(on: yesterday),
              failedTask.state == .failed,
              failingModel.state.dailyReview(on: yesterday)?.id == old.id,
              failingModel.canRetryTask(failedTask) else {
            throw DailyGenerationFailure.failed("定时刷新失败后未保留原回顾或任务不可手动重试")
        }
    }

    @MainActor private static func verifyPrematureFailedTaskAndOverloadRetry() async throws {
        // 1. A failed task recorded BEFORE yesterday's scheduled trigger time (e.g. Sunday 21:00 weekly backfill)
        // must not block Monday's scheduled summary in the same long-lived app session.
        let responder = DailyGenerationModel()
        let model = try dailyGenerationFixture(responder: responder)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        let yesterday = Calendar.current.startOfDay(for: model.state.captures[0].createdAt)
        var prematureFailed = RecallTaskStatus(kind: "每日回顾", target: "昨天", phase: "前置补生成失败", reviewDay: yesterday)
        prematureFailed.state = .failed
        prematureFailed.startedAt = yesterday.addingTimeInterval(21 * 3600) // Sunday 21:00 < Monday 00:00 trigger
        model.tasks = [prematureFailed]

        model.generateScheduledDailyReview(on: yesterday)
        try await waitForDailyGeneration(model)
        guard await responder.count() == 1,
              model.state.dailyReview(on: yesterday) != nil,
              let succeededTask = model.dailyReviewTask(on: yesterday),
              succeededTask.state == .succeeded || succeededTask.state == .partial else {
            throw DailyGenerationFailure.failed("早于定时点的旧失败任务阻塞了正式定时每日回顾")
        }

        // 2. Scheduled HTTP 529 overload releases attempt marker and allows scheduled retry to recover.
        let overloadResponder = DailyGenerationModel(overloadResponses: 1)
        let overloadModel = try dailyGenerationFixture(responder: overloadResponder)
        defer { try? FileManager.default.removeItem(at: overloadModel.storage.rootURL) }
        let targetDay = Calendar.current.startOfDay(for: overloadModel.state.captures[0].createdAt)
        overloadModel.generateScheduledDailyReview(on: targetDay)
        try await waitForDailyGeneration(overloadModel)
        guard overloadModel.dailyReviewTask(on: targetDay)?.state == .failed,
              !overloadModel.state.hasAttemptedDailyReview(on: targetDay) else {
            throw DailyGenerationFailure.failed("定时总结遇到 HTTP 529 过载后错误地锁定了尝试日期")
        }
    }

    @MainActor private static func verifyDiagnosticLogChatQuota() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recall-diag-quota-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let log = RecallDiagnosticLogStore(storage: storage)
        for index in 0..<194 {
            log.record(.info, source: "Chat", message: "问一问耗时", metadata: ["step": "planning-\(index)"])
        }
        for index in 0..<25 {
            log.record(.error, source: "DailySummary", message: "回顾未完成", metadata: ["attempt": "\(index)"])
        }
        let nonChatCount = log.entries.filter { $0.source != "Chat" }.count
        let chatCount = log.entries.filter { $0.source == "Chat" }.count
        guard log.entries.count == 200, nonChatCount == 25, chatCount == 175 else {
            throw DailyGenerationFailure.failed("历史 Chat 日志挤占了非 Chat 诊断记录：total=\(log.entries.count), chat=\(chatCount), nonChat=\(nonChatCount)")
        }
        for index in 0..<180 {
            log.record(.info, source: "GlobalEnter", message: "记录已写入", metadata: ["seq": "\(index)"])
        }
        let preservedChat = log.entries.filter { $0.source == "Chat" }.count
        let preservedNonChat = log.entries.filter { $0.source != "Chat" }.count
        let preservedDaily = log.entries.filter { $0.source == "DailySummary" }.count
        guard log.entries.count == 200, preservedChat == 60, preservedNonChat == 140, preservedDaily == 25 else {
            throw DailyGenerationFailure.failed("诊断日志配额控制不符合预期：chat=\(preservedChat), nonChat=\(preservedNonChat), daily=\(preservedDaily)")
        }
    }

    @MainActor private static func verifyBackfillReviewsAndContinueChat() async throws {
        actor ChatContinuationStub: LLMResponding {
            var chatCalls = 0
            func count() -> Int { chatCalls }
            func answer(to request: LLMRequest) async throws -> LLMAnswer {
                if request.purpose == .answerVerification {
                    return LLMAnswer(content: #"{"unsupported":[]}"#, citedCaptureIDs: [])
                }
                chatCalls += 1
                if request.purpose == .chatPlanning {
                    return LLMAnswer(content: #"{"answer":"补生成回顾后的自动续答结果：Atlas 合成分页验证已完成。[1]"}"#, citedCaptureIDs: [])
                }
                return LLMAnswer(content: "补生成回顾后的自动续答结果：Atlas 合成分页验证已完成。[1]", citedCaptureIDs: [])
            }
        }

        // 1. Normal completion: generates missing review, does NOT set dailyToOpen, auto-regenerates in place.
        let dailyResponder = DailyGenerationModel()
        let chatStub = ChatContinuationStub()
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        state.llmConfiguration = LLMConfiguration(provider: .openAICompatible, baseURLString: "https://synthetic.invalid/v1", model: "synthetic")
        state.llmConfiguration.credentialReference = UUID().uuidString
        let cap = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: yesterday.addingTimeInterval(43_200),
            sourceAppName: "Synthetic Notes",
            contentHash: "chat-backfill-cap",
            ocrText: "Atlas 合成分页验证已经完成，原始来源保留。",
            textOrigin: .userInput
        )
        state.captures = [cap]
        let userMsg = ConversationMessage(role: .user, content: "昨天我做了什么")
        var assistantMsg = ConversationMessage(role: .assistant, content: "昨天还没有每日回顾。", citations: [])
        assistantMsg.missingReviewDays = [yesterday]
        state.messages = [userMsg, assistantMsg]

        let model = try RecallAppModel(previewState: state, dailyReviewResponder: dailyResponder, chatResponder: chatStub)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        // Let initial chatSessions sync finish.
        for _ in 0..<50 where model.chatSessions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        model.backfillReviewsAndContinueChat(message: assistantMsg, days: [yesterday])
        guard model.pendingChatContinuation?.assistantMessageID == assistantMsg.id else {
            throw DailyGenerationFailure.failed("补生成回顾并续答未登记 pendingChatContinuation")
        }
        try await waitForDailyGeneration(model)
        for _ in 0..<200 {
            if !model.isThinking, model.state.messages.last?.content.contains("自动续答结果") == true { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard model.dailyToOpen == nil else {
            throw DailyGenerationFailure.failed("问一问等待续答期间不应误跳每日回顾详情页")
        }
        guard model.pendingChatContinuation == nil,
              model.state.messages.last?.content.contains("自动续答结果") == true else {
            throw DailyGenerationFailure.failed("补生成每日回顾完成后未在原会话自动原地重答：\(model.state.messages.last?.content ?? "nil")")
        }

        // 2. Cancelling daily review clears pendingChatContinuation and does NOT trigger regeneration.
        let pausedResponder = DailyGenerationModel(pauseFirst: true)
        let cancelChatStub = ChatContinuationStub()
        let model2 = try RecallAppModel(previewState: state, dailyReviewResponder: pausedResponder, chatResponder: cancelChatStub)
        defer { try? FileManager.default.removeItem(at: model2.storage.rootURL) }
        for _ in 0..<50 where model2.chatSessions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model2.backfillReviewsAndContinueChat(message: assistantMsg, days: [yesterday])
        try await waitForDailyGeneration(model2, paused: pausedResponder)
        model2.cancelDailyReview()
        await pausedResponder.release()
        try await waitForDailyGeneration(model2)
        try await Task.sleep(for: .milliseconds(60))
        let cancelCalls = await cancelChatStub.count()
        guard model2.pendingChatContinuation == nil, cancelCalls == 0 else {
            throw DailyGenerationFailure.failed("取消补生成回顾后未终止自动续答")
        }
    }
}
