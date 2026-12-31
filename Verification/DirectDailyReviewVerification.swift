import Foundation
import RecallKit

/// The same store entry point used by the app, with synthetic records and no network.
enum DirectDailyReviewVerification {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw ModelReviewVerification.Failure(message: message) }
    }
    actor MetricsLog {
        var values: [DailyReviewMetrics] = []
        func add(_ value: DailyReviewMetrics) { values.append(value) }
        func all() -> [DailyReviewMetrics] { values }
    }
    actor Model: LLMResponding {
        let mode: String
        var requests: [LLMRequest] = []
        var active = 0, peak = 0, blocked = false
        var waiter: CheckedContinuation<Void, Never>?
        let hook: (@Sendable () async throws -> Void)?
        init(_ mode: String = "valid", hook: (@Sendable () async throws -> Void)? = nil) { self.mode = mode; self.hook = hook }
        func log() -> [LLMRequest] { requests }
        func maximumActive() -> Int { peak }
        func isBlocked() -> Bool { blocked }
        func release() { waiter?.resume(); waiter = nil }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request); let ordinal = requests.count
            active += 1; peak = max(peak, active)
            defer { active -= 1 }
            guard request.purpose == .reviewSynthesis, request.context.count == 1,
                  request.context[0].imageRelativePath == nil, request.recentMessages.isEmpty else {
                throw ModelReviewVerification.Failure(message: "每日回顾仍调用逐条理解/审核，或附带多余数据")
            }
            if ordinal == 1 { try await hook?() }
            if mode == "pause", !blocked {
                blocked = true
                // Deliberately ignore cancellation; a late answer must still be discarded.
                await withCheckedContinuation { waiter = $0 }
            } else { try await Task.sleep(for: .milliseconds(25)) }
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let final = request.question.contains("生成最终回顾，")
            if mode == "fail-final", final { throw LLMResponseFailure(reason: .service) }
            if mode == "overload-529" { throw LLMResponseFailure(reason: .service, status: 529) }
            if mode == "service-200" { throw LLMResponseFailure(reason: .service, status: 200, serviceCode: 1008) }
            if mode == "auth-401" { throw LLMResponseFailure(reason: .authentication, status: 401) }
            if mode == "rate" { throw LLMResponseFailure(reason: .rateLimited) }
            if mode == "rate-429" { throw LLMResponseFailure(reason: .rateLimited, status: 429) }
            if mode == "offline" { throw URLError(.notConnectedToInternet) }
            if mode == "capacity", docs.count > 2 { throw LLMResponseFailure(reason: .contextLimit) }
            if mode == "bad-json" || (mode == "repair-json" && ordinal == 1) { return LLMAnswer(content: "{broken", citedCaptureIDs: []) }
            let selected = docs.last!, id = selected["id"] as! String
            let text = selected["text"] as! String
            let quote = String(((selected["quotes"] as? [String])?.last ?? text.components(separatedBy: "\n").last!).suffix(100))
            let badOwner = mode == "other-once" && ordinal == 1
            let action = mode == "action" || badOwner
            var item: [String: Any] = ["section": action ? "actions" : "progress", "title": action ? "补齐 Atlas 边界验证" : "Atlas 分页边界结果已记录",
                "detail": action ? "补齐边界用例后提交评审，保留本人明确的未完成承诺。" : "本期分页边界验证已记录，保留原始来源和最终状态。",
                "owner": action ? "user" : "unknown", "status": action ? "pending" : "completed",
                "explicitCommitment": action, "condition": NSNull(), "evidence": [["id": id, "quote": quote]]]
            if mode == "request" || mode == "own-step" {
                // Deliberately omit the request prefix: local validation needs the source line.
                let fragment = mode == "request" ? "检查 Atlas 日志" : "结果我来复核"
                item["section"] = "actions"; item["owner"] = "user"; item["status"] = "pending"
                item["explicitCommitment"] = true
                item["title"] = mode == "request" ? "我承诺检查 Atlas 日志" : "我将复核 Atlas 结果"
                item["detail"] = "我承诺稍后处理 Atlas 这项任务。"
                item["evidence"] = [["id": id, "quote": fragment]]
            }
            if mode == "reading" {
                item["kind"] = "reference"; item["title"] = "我查阅了 Atlas 运维笔记"
                item["detail"] = "笔记介绍了日志轮转策略。这些是所读资料的观点，不作为我已掌握或实践的结论。"
                item["status"] = "pending"; item["explicitCommitment"] = true
            }
            if mode == "ack" || mode == "started" {
                item["owner"] = "user"; item["status"] = "inProgress"; item["title"] = "已请求检查 Atlas 日志"
                item["detail"] = "针对 Atlas 日志发出了检查请求。"
                item["evidence"] = [["id": id, "quote": "帮我检查 Atlas 日志"], ["id": id, "quote": quote]]
            }
            if mode == "repair-proof", ordinal == 1 { item["evidence"] = [["id": id, "quote": "原文不存在的伪造句子"]] }
            let coverage = docs.map { doc in ["id": doc["id"]!, "disposition": (doc["id"] as! String) == id ? "used" : mode == "uncertain" ? "uncertain" : "background"] }
            let value: [String: Any] = ["overview": final ? "本期记录了 Atlas 分页边界验证的进展。" : "", "items": [item], "coverage": coverage]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self), citedCaptureIDs: [])
        }
    }
    static func run() async throws {
        try await normalDayIsOneCall()
        try await cachedUnderstandingIsOptional()
        try await exactDuplicatesKeepAllSources()
        try await explicitActionAndStableID()
        try await requestOwnershipAndWording()
        try await othersAndReferencesAreNotMyActions()
        try await unknownSpeakerCannotClaimFirstPersonNarrative()
        try await unmarkedScreenActionRoleAndFallbackDemotion()
        try await knownCompletionCannotBecomeAction()
        try await unmarkedScreenActionStateRecoversWithoutDroppingDay()
        try await overlongOrMalformedNarrativeRecoversWithoutDroppingDay()
        try await forgivingDraftDecodeAndMissingReviewScan()
        try await summaryQuoteRefAndPartialRepair()
        try await targetedRepairs()
        try await ledgerProgressReachesTheReview()
        try await knownTopicsReachTheNextReview()
        try await incompleteRegenerationUsesSameDayEvidence()
        try await previousProgressRespectsCurrentEvidence()
        try await ledgerSurvivesProviderCapacityFallback()
        try await multiBatchSummaryQuotesAndOmittedProgressSurvive()
        try await boundedParallelBatchesAndFullTail()
        try await restartResumesBatches()
        try await capacityFallback()
        try await cancellationDiscardsLateAnswer()
        try await sourceAndPrivacyRaces()
        try await failuresKeepOldReview()
        try await failedScheduleRequiresExplicitRetry()
        try await sameDateHasOneActiveGeneration()
        try await checkpointsWithdrawWithSources()
        try await maintenanceAndMigration()
        try await ledgerSyncAndTopicScopedFeedback()
        try await transientNetworkAndCorrectionReleaseAttempt()
        try await nonScheduledFailureAndTransientServiceOverload()
        try await scheduledRefreshUpdatesOnceWhenNewRecordsArrive()
        try await scheduleTargetDayCalculation()
        print("PASS: direct daily reviews recover same-day progress in one call, preserve current evidence and actions, and retain group provenance")
    }
    static func generate(_ f: ModelReviewVerification.Fixture, model: Model, store: FileMemoryStore? = nil,
                         limits: DailyReviewLimits = DailyReviewLimits(), metrics: MetricsLog? = nil,
                         policy: DailyReviewGenerationPolicy = .replaceExisting) async throws -> DirectDailyReviewOutcome {
        try await (store ?? f.store).generateDirectDailyReview(day: f.records[0].createdAt, period: f.period, responder: model,
            policy: policy, limits: limits, onMetrics: { await metrics?.add($0) })
    }
    static func normalDayIsOneCall() async throws {
        let f = try await ModelReviewVerification.fixture(count: 36, raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let model = Model(), log = MetricsLog()
        let output = try await generate(f, model: model, metrics: log)
        let requests = await model.log(), state = await f.store.snapshot(), metrics = await log.all()
        try expect(requests.count == 1 && output.metrics.modelCalls == 1 && output.metrics.sourceCount == 36,
            "普通每日回顾没有收敛到一次模型调用")
        try expect(state.understandingJobs.isEmpty && state.captures.allSatisfy { $0.understanding == nil }
            && state.dailyReviewCheckpoints.isEmpty, "每日回顾仍强制逐条理解或保存不必要检查点")
        try expect(Set(output.summary.sourceCaptureIDs) == Set(f.records.map(\.id)) && output.summary.generationKind == .cloud,
            "一次生成漏掉范围内来源或退回本地摘要")
        try expect(metrics.count == 1 && metrics[0].modelCalls == 1 && metrics[0].inputBytes > 0
            && metrics[0].totalMilliseconds >= metrics[0].modelMilliseconds, "调用数和耗时没有按实际请求记录")
    }
    static func cachedUnderstandingIsOptional() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        _ = try await f.store.prepareModelReview(period: f.period, responder: ModelReviewVerification.Model())
        let model = Model(), output = try await generate(f, model: model)
        let calls = await model.log()
        try expect(calls.count == 1 && output.metrics.reusedRecords == 1 && calls[0].context[0].ocrText.contains("understood"),
            "有效的已有理解没有复用，或又请求了一次模型理解")
    }
    static func exactDuplicatesKeepAllSources() async throws {
        let f = try await ModelReviewVerification.fixture(count: 6, raw: true,
            text: "[聊天·自己] Atlas 同一个分页结果已经完成，原始记录保持不变。")
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let model = Model(), output = try await generate(f, model: model)
        let calls = await model.log()
        let docs = try JSONSerialization.jsonObject(with: Data(calls[0].context[0].ocrText.utf8)) as! [[String: Any]]
        try expect(docs.count == 1 && output.summary.sourceCaptureIDs.count == 6
            && output.summary.items[0].evidenceIDs.count == 6, "重复截图没有在调用前合并，或合并丢失来源")
    }
    static func explicitActionAndStableID() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true, text: "[聊天·自己] Atlas 的边界验证交给我，明早给评审。")
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let first = try await generate(f, model: Model("action")), second = try await generate(f, model: Model("action"))
        try expect(first.summary.todos.count == 1 && first.summary.todos[0].id == second.summary.todos[0].id,
            "明确承诺被关键词拦截，或重复生成丢失行动身份")
    }
    static func requestOwnershipAndWording() async throws {
        let mixed = "[聊天·自己] 你帮我检查 Atlas 日志，结果我来复核。"
        let cases = [
            ("request", mixed), ("own-step", mixed),
            ("ack", "[聊天·自己] 帮我检查 Atlas 日志。\n[聊天·对方] 收到。"),
            ("started", "[聊天·自己] 帮我检查 Atlas 日志。\n[聊天·对方] 已开始检查日志。"),
            ("reading", "[内容·资料] Atlas 运维笔记介绍了日志轮转策略。")
        ]
        for (mode, text) in cases {
            let f = try await ModelReviewVerification.fixture(raw: true, text: text)
            defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
            let output = try await generate(f, model: Model(mode))
            let summary = output.summary
            guard let item = summary.items.first, let row = summary.ledger.first else {
                throw ModelReviewVerification.Failure(message: "缺少每日回顾条目或账本")
            }
            try expect(output.metrics.modelCalls == 1 && item.title == row.title && item.knowledge?.status == row.status,
                "表述清理触发了重试，或重点与账本不一致")
            if mode == "own-step" {
                try expect(item.section == .actions && summary.todos.map(\.title) == ["复核 Atlas 结果"]
                    && item.knowledge?.quotes == ["结果我来复核"], "委托句中的本人后续行动丢失或引文被改写")
                continue
            }
            try expect(summary.todos.isEmpty && item.section == .progress && item.knowledge?.explicitCommitment == false
                && row.status == (mode == "started" ? "inProgress" : "unknown"), "误挂待办或仅凭收到就判定已开始")
            if mode == "request" {
                let state = await f.store.snapshot()
                try expect(item.title == "已请求检查 Atlas 日志" && state.reminders.isEmpty
                    && item.knowledge?.quotes == ["检查 Atlas 日志"], "截短的委托引文被当成个人任务")
            }
            if mode == "reading" {
                try expect(item.title == "阅读 Atlas 运维笔记" && item.detail == "笔记介绍了日志轮转策略。",
                    "阅读标题或独立免责套话未清理")
            }
        }
    }
    static func othersAndReferencesAreNotMyActions() async throws {
        for text in ["[聊天·对方] Atlas 的边界验证交给我，明早给评审。", "[聊天·自己] [内容·资料] Atlas 的边界验证交给我，明早给评审。"] {
            let f = try await ModelReviewVerification.fixture(raw: true, text: text)
            defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
            let model = Model("other-once"), output = try await generate(f, model: model)
            let calls = await model.log()
            try expect(output.summary.todos.isEmpty && calls.count == 2 && calls[1].question.contains("归属"),
                "对方或引用内容被生成为本人待办，或没有定向修正")
        }
    }
    static func knownCompletionCannotBecomeAction() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        _ = try await f.store.prepareModelReview(period: f.period, responder: ModelReviewVerification.Model())
        let old = try await ReviewRecoveryVerification.baseline(f), model = Model("action")
        do { _ = try await generate(f, model: model); throw ModelReviewVerification.Failure(message: "已核对完成状态被重新变成待办") }
        catch let error as ModelReviewError { guard case .validation(.actionState) = error else { throw error } }
        let state = await f.store.snapshot(), calls = await model.log()
        try expect(calls.count == 2 && state.dailySummaries.contains { $0.id == old.id }, "行动修正无界重试或覆盖旧回顾")
    }
    static func targetedRepairs() async throws {
        for mode in ["repair-json", "repair-proof"] {
            let f = try await ModelReviewVerification.fixture(raw: true)
            defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
            let model = Model(mode); _ = try await generate(f, model: model)
            let calls = await model.log()
            try expect(calls.count == 2 && calls[1].question.contains("本地校验发现"), "本地校验失败没有限次定向修正")
        }
    }
    private actor CompletenessModel: LLMResponding {
        enum Mode { case ledger, onlyAction, empty, updatedCedar, providerCapacity, renamedTopic }
        static let cedarUpdate = "Cedar 验收的部署后验证已经完成，所有合成用例已通过。"
        static let records = [
            (topic: "Nova 导出", quote: "Nova 导出已合并，批量写入的回归用例已经通过。", section: "progress", status: "completed"),
            (topic: "Cedar 验收", quote: "Cedar 验收在沙盒跑通，部署后的验证尚未进行。", section: "progress", status: "inProgress"),
            (topic: "Birch 对账", quote: "Birch 对账由我明早核对并发给评审。", section: "actions", status: "pending"),
            (topic: "Moss 回归", quote: "Moss 回归的通过依赖启用合成缓存的实验开关。", section: "insights", status: "unknown")
        ]
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let grouped = docs.allSatisfy { ($0["basis"] as? String) == "summary" }
            if mode == .providerCapacity, !grouped, docs.count > 2 { throw LLMResponseFailure(reason: .contextLimit) }
            let rows = Self.records.compactMap { record -> [String: Any]? in
                guard let document = docs.first(where: { doc in
                    ((doc["quotes"] as? [String]) ?? [doc["text"] as! String]).contains { $0.contains(record.quote) }
                }) else { return nil }
                return ["section": record.section, "title": record.topic + "状态已记录", "detail": record.quote,
                    "topic": record.topic, "kind": "matter", "owner": "user", "status": record.status,
                    "explicitCommitment": record.section == "actions", "condition": NSNull(),
                    "evidence": [["id": document["id"]!, "quote": record.quote]]]
            }
            let onlyAction = mode == .onlyAction || mode == .updatedCedar || mode == .renamedTopic
            let action = rows.first { ($0["section"] as? String) == "actions" }
            var items = mode == .empty ? [] : (action ?? (onlyAction ? nil : rows.first)).map { [$0] } ?? []
            var ledger = onlyAction || mode == .empty ? [] : rows
            if mode == .ledger {
                var invalid = rows[0]
                invalid["title"] = "无依据的合成进展"
                invalid["evidence"] = [["id": docs[0]["id"]!, "quote": "原始材料中不存在的文字"]]
                ledger.append(invalid)
            }
            if mode == .renamedTopic, let doc = docs.first(where: { ($0["text"] as! String).contains(Self.records[0].quote) }) {
                items.append(["section": "progress", "title": "批量导出能力已合并", "detail": Self.records[0].quote,
                    "topic": "批量导出能力", "kind": "matter", "owner": "user", "status": "completed",
                    "explicitCommitment": false, "condition": NSNull(),
                    "evidence": [["id": doc["id"]!, "quote": Self.records[0].quote]]])
            }
            if mode == .updatedCedar, let doc = docs.first(where: { ($0["text"] as! String).contains(Self.cedarUpdate) }) {
                items.append(["section": "progress", "title": "Cedar 部署验收已完成", "detail": Self.cedarUpdate,
                    "topic": "Cedar 验收", "kind": "matter", "owner": "user", "status": "completed",
                    "explicitCommitment": false, "condition": NSNull(), "evidence": [["id": doc["id"]!, "quote": Self.cedarUpdate]]])
            }
            let coverage = (onlyAction ? Array(docs.dropLast()) : docs).map { ["id": $0["id"]!, "disposition": "used"] }
            let answer: [String: Any] = ["overview": "Nova 已合并，Cedar 完成沙盒验收。", "items": items, "ledger": ledger, "coverage": coverage]
            return LLMAnswer(content: try ReviewRecoveryVerification.json(answer), citedCaptureIDs: [])
        }
    }
    private static func completenessFixture(long: Bool = false) async throws -> ModelReviewVerification.Fixture {
        let fixture = try await ModelReviewVerification.fixture(count: CompletenessModel.records.count, raw: true)
        for (source, record) in zip(fixture.records, CompletenessModel.records) {
            let filler = long ? String(repeating: "用于容量验证的合成材料。", count: 100) + "\n" : ""
            try await fixture.store.correctCaptureText(source.id, text: filler + "[聊天·自己] " + record.quote)
        }
        return fixture
    }
    private static func ledgerProgressReachesTheReview() async throws {
        let fixture = try await completenessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let output = try await fixture.store.generateDirectDailyReview(day: fixture.records[0].createdAt,
            period: fixture.period, responder: CompletenessModel(.ledger))
        let state = await fixture.store.snapshot()
        let visible = DailyReviewPresentation.items(in: output.summary, state: state)
        try expect(output.metrics.modelCalls == 1 && visible.filter { $0.section == .progress }.map(\.knowledge?.topic) == ["Nova 导出", "Cedar 验收"],
            "仅有行动重点时，没有在一次请求内恢复已核对的两条主线进展")
        try expect(visible.count == 3 && output.summary.todos.count == 1 && output.summary.ledger.count == 4
            && output.summary.modelCoverage?.isPartial == false && output.summary.content.contains("部署后的验证尚未进行"),
            "整理进展时丢失验证限制、重复条目，或把事项清单的引用当成未覆盖")
    }
    /// 同一天重做回顾时，上一次得到的主题名与已有项目名要进入提示词；只传名字，不传原文；
    /// 同时被晋升门降级的单日纯观察（如 Moss 回归）不应挤占已有主题名额。
    private static func knownTopicsReachTheNextReview() async throws {
        let fixture = try await completenessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let day = fixture.records[0].createdAt
        _ = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period, responder: CompletenessModel(.ledger))
        _ = try await fixture.store.createProject(title: "Nova 核心迭代")
        let state = await fixture.store.snapshot()
        let names = DailyKnowledgeEngine().recentTopicNames(in: state, now: fixture.period.end)
        try expect(names.contains("Nova 导出"), "最近主题名没有包含刚生成的主题")
        try expect(!names.contains("Moss 回归"), "单日纯观察 insights（unknown）不应晋升为主题并挤占名额")

        let rerun = CompletenessModel(.ledger)
        _ = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period, responder: rerun)
        let calls = await rerun.log()
        try expect(calls.contains { $0.question.contains("Nova 导出") }, "重做回顾时没有把已有主题名传给模型")
        try expect(calls.contains { $0.question.contains("Nova 核心迭代") }, "重做回顾时没有把已有项目名传给模型")
        try expect(calls.allSatisfy { !$0.question.contains("Moss 回归") }, "被降级的噪音主题不应进入已有主题提示词")
        try expect(calls.allSatisfy { !$0.question.contains(fixture.records[0].ocrText) }, "已有主题段落带上了原文")
    }

    private static func incompleteRegenerationUsesSameDayEvidence() async throws {
        let fixture = try await completenessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let day = fixture.records[0].createdAt
        var legacy = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.onlyAction)).summary
        try expect(legacy.items.map(\.section) == [.actions] && legacy.modelOverview?.isEmpty == true
            && legacy.modelCoverage?.uncertainBlockCount == 3, "遗漏或未核验的材料被误判为背景，或概览写了正文没有的进展")
        let detailed = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.ledger)).summary
        legacy.createdAt = detailed.createdAt.addingTimeInterval(1)
        legacy.versions = [DailyReviewVersion(summary: detailed)]
        try await fixture.store.upsertDailySummary(legacy)

        let incomplete = CompletenessModel(.onlyAction)
        let recovered = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period, responder: incomplete)
        let progress = recovered.summary.items.filter { $0.section == .progress }
        let state = await fixture.store.snapshot(), calls = await incomplete.log()
        try expect(recovered.metrics.modelCalls == 1 && calls.count == 1 && progress.map(\.evidenceIDs) == fixture.records.prefix(2).map { [$0.id] },
            "仅返回待办时没有在一次请求内从当天原文恢复进展")
        try expect(state.dailySummaries.first?.id == recovered.summary.id && recovered.summary.versions?.map(\.id) == [legacy.id, detailed.id]
            && recovered.summary.todos.map(\.id) == legacy.todos.map(\.id) && recovered.summary.modelCoverage?.uncertainBlockCount == 1
            && recovered.summary.content.contains("部署后的验证尚未进行"), "重生成未保存完整有效的正文，或破坏了历史和待办")
        try expect(calls.allSatisfy { !$0.question.contains(progress[0].title) }, "旧回顾的文字被送进了模型请求")

        let emptyDraft = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period, responder: CompletenessModel(.empty))
        try expect(emptyDraft.metrics.modelCalls == 1 && emptyDraft.summary.items.map(\.section) == [.progress, .progress]
            && emptyDraft.summary.todos.isEmpty && emptyDraft.summary.versions?.first?.id == recovered.summary.id,
            "模型返回了有效但空的草稿时，未保存仍能核对的进展，或重新生成了旧待办")
    }
    private static func previousProgressRespectsCurrentEvidence() async throws {
        let fixture = try await completenessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let day = fixture.records[0].createdAt
        var old = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.ledger)).summary

        // Keep the historical quote in the edited source to prove matching text alone cannot restore it.
        let changed = fixture.records[0]
        try await fixture.store.correctCaptureText(changed.id, text: "[聊天·自己] " + CompletenessModel.records[0].quote + "\n后来回滚了该改动。")
        let update = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: fixture.records[3].createdAt.addingTimeInterval(1),
            sourceAppName: "合成测试", sourceBundleIdentifier: "example.synthetic-review", contentHash: "cedar-deployed",
            ocrText: "[聊天·自己] " + CompletenessModel.cedarUpdate, textOrigin: .userInput)
        try await fixture.store.addCapture(update)
        try await fixture.store.upsertDailySummary(old)
        let regenerated = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.updatedCedar)).summary
        let progress = regenerated.items.filter { $0.section == .progress }
        try expect(progress.count == 1 && progress.first?.knowledge?.status == "completed" && progress.first?.evidenceIDs == [update.id],
            "历史恢复采用了已编辑来源的旧结论，或覆盖了同主题的新结果")

        let cedar = old.items.firstIndex { $0.knowledge?.topic == "Cedar 验收" }!
        old.items[cedar].knowledge?.quotes.append("原始记录里不存在的第二条引文")
        try await fixture.store.upsertDailySummary(old)
        let unverifiable = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.onlyAction)).summary
        try expect(unverifiable.items.map(\.section) == [.actions] && unverifiable.modelCoverage?.isPartial == true,
            "恢复沿用了未能完整核对引文的历史条目，或把未确认材料算成已覆盖")
        try await renamedTopicDoesNotResurrectOldSnapshot()
    }
    /// 模型把同一批来源换了主题名与标题重新归纳时，历史里的旧条目不能被当成“缺失”再恢复成并列的一条。
    private static func renamedTopicDoesNotResurrectOldSnapshot() async throws {
        let fixture = try await completenessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let day = fixture.records[0].createdAt
        let old = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.ledger)).summary
        try await fixture.store.upsertDailySummary(old)
        let renamed = try await fixture.store.generateDirectDailyReview(day: day, period: fixture.period,
            responder: CompletenessModel(.renamedTopic)).summary
        let nova = renamed.items.filter { $0.section == .progress && $0.evidenceIDs.contains(fixture.records[0].id) }
        try expect(nova.count == 1 && nova.first?.title.contains("批量导出") == true,
            "同一来源换了主题名后，旧版进展被恢复成并列的第二条")
    }
    private static func ledgerSurvivesProviderCapacityFallback() async throws {
        let fixture = try await completenessFixture(long: true)
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let model = CompletenessModel(.providerCapacity)
        let output = try await fixture.store.generateDirectDailyReview(day: fixture.records[0].createdAt, period: fixture.period, responder: model)
        let calls = await model.log()
        try expect(calls.count == 4 && output.summary.items.filter { $0.section == .progress }.count == 2
            && output.summary.ledger.first { $0.topic == "Moss 回归" }?.evidenceIDs == [fixture.records[3].id],
            "容量拆分丢失了分组清单的事项，或最终清单未恢复原始记录的引用")

        let grouped = CompletenessModel(.onlyAction)
        let recovered = try await fixture.store.generateDirectDailyReview(day: fixture.records[0].createdAt,
            period: fixture.period, responder: grouped, limits: DailyReviewLimits(inputBytes: 14_000))
        let requests = await grouped.log()
        try expect(requests.count > 1 && requests.last?.context[0].ocrText.contains("Nova 导出") == false
            && recovered.summary.items.filter { $0.section == .progress }.map(\.evidenceIDs) == fixture.records.prefix(2).map { [$0.id] },
            "最后一轮材料省略了旧进展时，未能从分组前的原文恢复并保存进展")
    }
    private actor SummaryConsolidationModel: LLMResponding {
        var requests: [LLMRequest] = []
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let isSummaryRound = docs.allSatisfy { ($0["basis"] as? String) == "summary" }
            if !isSummaryRound {
                var items: [[String: Any]] = []
                for doc in docs {
                    let id = doc["id"] as! String
                    let text = doc["text"] as! String
                    if text.contains("Atlas 夜间网关") {
                        items.append(["section": "progress", "title": "完成环境凌晨 Atlas 网关异常归因",
                            "detail": "确认凌晨异常主体为 Atlas 会话续期与下游超时，查询链路未见熔断。",
                            "topic": "Atlas 夜间网关超时事件", "kind": "matter", "owner": "unknown", "status": "completed",
                            "explicitCommitment": false, "condition": NSNull(),
                            "evidence": [["id": id, "quote": "Atlas 夜间网关主体为会话续期超时"]]])
                    }
                    if text.contains("Build complete") {
                        // Model normalizes fullwidth OCR punctuation `！ （42.10s）` to `! (42.10s)`
                        items.append(["section": "progress", "title": "完成 Cedar 分支同步并通过构建",
                            "detail": "主分支拉取后本地编译通过，验证耗时正常。",
                            "topic": "Cedar 本地构建验证", "kind": "matter", "owner": "user", "status": "completed",
                            "explicitCommitment": false, "condition": NSNull(),
                            "evidence": [["id": id, "quote": "Build complete! (42.10s)"]]])
                    }
                    if text.contains("Nova 模板通知") {
                        items.append(["section": "progress", "title": "Nova 模板通知修复已提交",
                            "detail": "空字段整段裁剪并补充编码兜底，48 个合成用例通过。",
                            "topic": "Nova 模板通知字段裁剪", "kind": "matter", "owner": "user", "status": "inProgress",
                            "explicitCommitment": false, "condition": NSNull(),
                            "evidence": [["id": id, "quote": "Nova 模板通知空字段整段裁剪"]]])
                    }
                    if text.contains("先补一份状态迁移脚本") {
                        items.append(["section": "actions", "title": "编写 Birch 异常记录状态迁移脚本",
                            "detail": "核实记录快照状态后编写异常批次迁移脚本。",
                            "topic": "Birch 异常记录状态修复", "kind": "matter", "owner": "user", "status": "pending",
                            "explicitCommitment": true, "condition": NSNull(),
                            "evidence": [["id": id, "quote": "先补一份状态迁移脚本"]]])
                    }
                }
                let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                let draft: [String: Any] = ["overview": "", "items": items, "coverage": coverage]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])
            }
            // Final consolidation over `basis == "summary"`:
            // 1. Quotes `summary.text` prose instead of `quotes` for Atlas, AND overclaims `owner: "user"` on `unknown` proof;
            // 2. Keeps the Birch `actions` item verbatim;
            // 3. Completely omits `Cedar 本地构建验证` and `Nova 模板通知字段裁剪` from `items` and `ledger`!
            let atlasDoc = docs.first { ($0["text"] as! String).contains("Atlas 网关异常归因") }!
            let birchDoc = docs.first { ($0["text"] as! String).contains("状态迁移脚本") }!
            let finalItems: [[String: Any]] = [
                ["section": "progress", "title": "Atlas 夜间网关超时已完成归因",
                 "detail": "确认凌晨异常为 Atlas 会话续期及下游超时，查询链路未发生熔断。",
                 "topic": "Atlas 夜间网关超时事件", "kind": "matter", "owner": "user", "status": "completed",
                 "explicitCommitment": false, "condition": NSNull(),
                 "evidence": [["id": atlasDoc["id"]!, "quote": "确认凌晨异常主体为 Atlas 会话续期与下游超时"]]],
                ["section": "actions", "title": "编写 Birch 异常记录状态迁移脚本",
                 "detail": "核实记录快照状态后编写异常批次迁移脚本。",
                 "topic": "Birch 异常记录状态修复", "kind": "matter", "owner": "user", "status": "pending",
                 "explicitCommitment": true, "condition": NSNull(),
                 "evidence": [["id": birchDoc["id"]!, "quote": "先补一份状态迁移脚本"]]]
            ]
            let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
            let draft: [String: Any] = [
                "overview": "完成 Atlas 夜间网关排查、Cedar 构建验证与 Nova 模板修复。",
                "items": finalItems,
                "coverage": coverage
            ]
            return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])
        }
    }
    private static func multiBatchSummaryQuotesAndOmittedProgressSurvive() async throws {
        try expect(DirectDailyReviewEngine.verbatimFragment(matching: "Build complete! (42.10s)", in: "日志输出：Build complete！ （42.10s）") == "Build complete！ （42.10s）",
            "OCR 全角标点与空格差异没有还原成逐字原文片段")
        try expect(DirectDailyReviewEngine.verbatimFragment(matching: "伪造句子", in: "日志输出：Build complete！ （42.10s）") == nil,
            "不存在的句子被误还原为原文片段")

        let fixture = try await ModelReviewVerification.fixture(count: 4, raw: true)
        defer { try? FileManager.default.removeItem(at: fixture.storage.rootURL) }
        let samples = [
            "[聊天·角色未知] Atlas 夜间网关主体为会话续期超时，查询链路正常。",
            "Build complete！ （42.10s）",
            "[聊天·自己] Nova 模板通知空字段整段裁剪，48 个合成用例通过。",
            "[聊天·自己] 先补一份状态迁移脚本"
        ]
        for (index, (record, sample)) in zip(fixture.records, samples).enumerated() {
            let filler = String(repeating: "第\(index)组上下文记录材料。", count: 90) + "\n"
            try await fixture.store.correctCaptureText(record.id, text: filler + sample)
        }
        let responder = SummaryConsolidationModel()
        let outcome = try await fixture.store.generateDirectDailyReview(
            day: fixture.records[0].createdAt,
            period: fixture.period,
            responder: responder,
            limits: DailyReviewLimits(inputBytes: 11_000, concurrency: 2)
        )
        let calls = await responder.log()
        let summaryCalls = calls.filter { $0.question.contains("分组小结（basis=summary）") }
        let progressTopics = Set(outcome.summary.items.filter { $0.section == .progress }.compactMap { $0.knowledge?.topic })
        try expect(calls.contains { $0.question.contains("未完成环节和我的明确待办") }, "分组仍使用旧待办说明")
        try expect(summaryCalls.count == 1, "分组汇总因引文落在小结文本或归属降级而重复调用模型，或未附带 summary 引用说明")
        try expect(progressTopics == ["Atlas 夜间网关超时事件", "Cedar 本地构建验证", "Nova 模板通知字段裁剪"],
            "分组汇总丢失了前序批次已核实的不同主题进展: \(progressTopics)")
        try expect(outcome.summary.todos.count == 1 && outcome.summary.modelOverview?.isEmpty == false
            && outcome.summary.modelCoverage?.uncertainBlockCount == 0,
            "分组汇总清空了概览、丢失待办，或把已核实分组误标成 uncertain")
    }
    static func largeFixture() async throws -> ModelReviewVerification.Fixture {
        let f = try await ModelReviewVerification.fixture(count: 4, raw: true)
        for (index, source) in f.records.enumerated() {
            let text = "[聊天·自己] Atlas 第 \(index) 组：" + String(repeating: "分页边界的合成记录正文。", count: 220) + "\n[聊天·自己] 第 \(index) 组文末尾部用例已经验收。"
            try await f.store.correctCaptureText(source.id, text: text)
        }
        return f
    }
    static func boundedParallelBatchesAndFullTail() async throws {
        let f = try await largeFixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let model = Model(), output = try await generate(f, model: model, limits: DailyReviewLimits(inputBytes: 18_000, concurrency: 2))
        let calls = await model.log(), peak = await model.maximumActive()
        let bodies = calls.map { $0.context[0].ocrText }.joined()
        try expect(peak == 2 && output.metrics.modelCalls == calls.count && calls.count > 1,
            "超量分组没有并发两组，或调用计数不准确")
        for i in 0..<4 { try expect(bodies.contains("第 \(i) 组文末尾部用例"), "长记录末尾被截掉") }
        try expect(Set(output.summary.sourceCaptureIDs) == Set(f.records.map(\.id)), "分组遗漏了原始来源")
    }
    static func restartResumesBatches() async throws {
        let f = try await largeFixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let old = try await ReviewRecoveryVerification.baseline(f)
        do { _ = try await generate(f, model: Model("fail-final"), limits: DailyReviewLimits(inputBytes: 18_000)); throw ModelReviewVerification.Failure(message: "综合失败被当作成功") }
        catch is LLMResponseFailure { }
        let before = await f.store.snapshot()
        try expect(!before.dailyReviewCheckpoints.isEmpty && before.dailySummaries.contains { $0.id == old.id }, "分组未保存断点或先删除旧稿")
        let reopened = try verificationStore(storage: f.storage), model = Model()
        let output = try await generate(f, model: model, store: reopened, limits: DailyReviewLimits(inputBytes: 18_000))
        let calls = await model.log()
        try expect(output.metrics.cacheHits > 0 && calls.count == 1, "重启重试又重新请求已完成的分组")
        // Simulate an idle app with expired checkpoints still on disk, before maintenance.
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var archive = try JSONSerialization.jsonObject(with: encoder.encode(before)) as! [String: Any]
        var checkpoints = archive["dailyReviewCheckpoints"] as! [[String: Any]]
        for i in checkpoints.indices { checkpoints[i]["createdAt"] = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-8 * 86_400)) }
        archive["dailyReviewCheckpoints"] = checkpoints
        for suffix in ["", "-wal", "-shm"] {
            let dbFile = URL(fileURLWithPath: f.storage.primaryDatabaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: dbFile.path) { try? FileManager.default.removeItem(at: dbFile) }
        }
        try JSONSerialization.data(withJSONObject: archive).write(to: f.storage.stateURL)
        let expired = try verificationStore(storage: f.storage), fresh = Model()
        let regenerated = try await generate(f, model: fresh, store: expired, limits: DailyReviewLimits(inputBytes: 18_000))
        try expect(regenerated.metrics.cacheHits == 0 && regenerated.metrics.modelCalls > 1, "过期检查点仍被复用")
    }
    static func capacityFallback() async throws {
        let f = try await largeFixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let model = Model("capacity"), output = try await generate(f, model: model)
        try expect(output.metrics.modelCalls > 1 && output.summary.sourceCaptureIDs.count == 4,
            "服务端容量更小时没有拆分恢复或丢失来源")
    }
    static func cancellationDiscardsLateAnswer() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let old = try await ReviewRecoveryVerification.baseline(f), model = Model("pause"), completion = ReviewCancellationVerification.Completion()
        let work = Task {
            do { _ = try await generate(f, model: model); await completion.finish() }
            catch { await completion.finish(error) }
        }
        let blocked = await ReviewCancellationVerification.until { await model.isBlocked() }
        work.cancel()
        let ended = await ReviewCancellationVerification.until { await completion.value().0 }
        await model.release(); await work.value
        let state = await f.store.snapshot(), result = await completion.value(), calls = await model.log()
        try expect(blocked && ended && result.1 && calls.count == 1 && state.dailySummaries.contains { $0.id == old.id },
            "新链路取消失效、迟到结果保存或触发额外请求")
    }
    static func sourceAndPrivacyRaces() async throws {
        for mode in ["privacy", "edit", "delete"] {
            let f = try await ModelReviewVerification.fixture(raw: true)
            defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
            let model = Model(hook: {
                if mode == "privacy" { try await f.store.updatePrivacy(PrivacySettings(cloudUseEnabled: false)) }
                else if mode == "edit" { try await f.store.correctCaptureText(f.records[0].id, text: "[聊天·自己] 原文已更正，不采用旧稿。") }
                else { _ = try await f.store.deleteCapture(id: f.records[0].id) }
            })
            do { _ = try await generate(f, model: model); throw ModelReviewVerification.Failure(message: "来源或许可变化后仍保存旧回答") }
            catch let error as ModelReviewError { guard case .changed = error else { throw error } }
            let state = await f.store.snapshot(), calls = await model.log()
            try expect(state.dailySummaries.isEmpty && calls.count == 1, "失效回答被保存或继续发送材料")
        }
    }
    static func failuresKeepOldReview() async throws {
        for mode in ["bad-json", "rate"] {
            let f = try await ModelReviewVerification.fixture(raw: true)
            defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
            let old = try await ReviewRecoveryVerification.baseline(f), model = Model(mode), metrics = MetricsLog()
            do { _ = try await generate(f, model: model, metrics: metrics); throw ModelReviewVerification.Failure(message: "失败结果被保存") }
            catch is ModelReviewError { } catch is LLMResponseFailure { }
            let state = await f.store.snapshot(), calls = await model.log(), measured = await metrics.all()
            try expect(state.dailySummaries.contains { $0.id == old.id } && calls.count == (mode == "rate" ? 1 : 2)
                && measured.count == 1 && measured[0].modelCalls == calls.count, "失败覆盖旧稿、无界重试或丢失统计")
        }
    }
    static func failedScheduleRequiresExplicitRetry() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        try await f.store.updateDailySummarySettings(DailySummarySettings(isEnabled: true))
        let broken = Model("bad-json")
        do {
            _ = try await generate(f, model: broken, policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "无效回顾被保存")
        } catch let error as ModelReviewError {
            guard case .validation = error else { throw error }
        }
        let failedCalls = await broken.log()
        try expect(failedCalls.count == 2, "格式修复不应超过一次")

        let reopened = try verificationStore(storage: f.storage, deferMaintenance: true)
        let retry = Model()
        do {
            _ = try await generate(f, model: retry, store: reopened, policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "重启后自动重跑了失败日期")
        } catch DailyReviewSkipped.alreadyAttempted { }
        let retried = try await generate(f, model: retry, store: reopened, policy: .fillMissing)
        do {
            _ = try await generate(f, model: retry, store: reopened, policy: .fillMissing)
            throw ModelReviewVerification.Failure(message: "补生成覆盖了已保存回顾")
        } catch DailyReviewSkipped.alreadySaved { }
        let calls = await retry.log(), after = await reopened.snapshot()
        try expect(calls.count == 1 && after.dailySummaries == [retried.summary], "同一天重启、手动重试后存在重复请求或重复回顾")
        print("PASS: failed automatic daily review stays paused across reopen, and an explicit retry fills it once")
    }

    static func sameDateHasOneActiveGeneration() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let duplicate = Model()
        let first = Model(hook: {
            do {
                _ = try await generate(f, model: duplicate, policy: .fillMissing)
                throw ModelReviewVerification.Failure(message: "同一天同时启动了两次生成")
            } catch DailyReviewSkipped.inProgress { }
        })
        let saved = try await generate(f, model: first, policy: .fillMissing)
        let duplicateCalls = await duplicate.log(), after = await f.store.snapshot()
        try expect(duplicateCalls.isEmpty && after.dailySummaries == [saved.summary], "重复请求发送模型调用或写入了第二份回顾")
    }

    static func checkpointsWithdrawWithSources() async throws {
        let f = try await largeFixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        do { _ = try await generate(f, model: Model("fail-final"), limits: DailyReviewLimits(inputBytes: 18_000)) }
        catch is LLMResponseFailure { }
        _ = try await f.store.deleteCapture(id: f.records[0].id)
        let afterDelete = await f.store.snapshot()
        let encoded = String(decoding: try JSONEncoder().encode(afterDelete.dailyReviewCheckpoints), as: UTF8.self)
        try expect(!encoded.contains(f.records[0].id.uuidString), "删除来源后仍留有该来源的回顾检查点")
        var configuration = afterDelete.llmConfiguration; configuration.model = "another-synthetic-model"
        try await f.store.updateLLMConfiguration(configuration)
        let afterConfig = await f.store.snapshot()
        try expect(afterConfig.dailyReviewCheckpoints.isEmpty, "更换模型后仍复用旧模型的检查点")
    }
    static func maintenanceAndMigration() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let before = await f.store.snapshot(), output = try await generate(f, model: Model())
        let pending = await f.store.snapshot(), dirty = await f.store.memoryIndexNeedsRebuild()
        try expect(pending.pendingDailyReviewMaintenance.contains(output.summary.id) && pending.episodes == before.episodes && dirty,
            "保存回顾仍同步运行全量归并，或未标记后台索引维护")
        try await f.store.organizeMemory()
        let completed = await f.store.snapshot()
        try expect(completed.pendingDailyReviewMaintenance.isEmpty && completed.dailySummaries.contains { $0.id == output.summary.id },
            "后台维护没有完成或删除了新回顾")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RecallState())) as! [String: Any]
        object.removeValue(forKey: "dailyReviewCheckpoints"); object.removeValue(forKey: "pendingDailyReviewMaintenance")
        object.removeValue(forKey: "dailyReviewAttemptedDays")
        object.removeValue(forKey: "dailyReviewScheduledRefreshTriggers")
        let restored = try JSONDecoder().decode(RecallState.self, from: JSONSerialization.data(withJSONObject: object))
        try expect(restored.dailyReviewCheckpoints.isEmpty && restored.pendingDailyReviewMaintenance.isEmpty
            && restored.dailyReviewAttemptedDays.isEmpty && restored.dailyReviewScheduledRefreshTriggers.isEmpty, "旧数据无法兼容新链路")
    }

    static func ledgerSyncAndTopicScopedFeedback() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let srcA = f.records[0]
        let srcB = f.records.count > 1 ? f.records[1] : srcA
        let day = Calendar.current.startOfDay(for: srcA.createdAt)
        let olderDay = Calendar.current.date(byAdding: .day, value: -2, to: day)!
        let itemA = DailySummaryItem(
            section: .progress,
            title: "Atlas 分页边界验证完成",
            detail: "已完成 Atlas 分页边界用例验证。",
            evidenceIDs: [srcA.id],
            knowledge: DailyItemKnowledge(topic: "Atlas 分页边界", kind: .matter, status: "completed", ownedByUser: true, quotes: ["分页边界"])
        )
        let itemB = DailySummaryItem(
            section: .progress,
            title: "Beta 缓存配置调整",
            detail: "更新了 Beta 缓存 TTL 参数。",
            evidenceIDs: [srcB.id],
            knowledge: DailyItemKnowledge(topic: "Beta 缓存配置", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["缓存配置"])
        )
        var summary = DailySummary(
            day: olderDay,
            content: DailySummaryItemParser.reviewedMarkdown(from: [itemA, itemB]),
            sourceCaptureIDs: Array(Set([srcA.id, srcB.id])),
            todos: [],
            generationKind: .cloud,
            items: [itemA, itemB]
        )
        summary.modelCoverage = try JSONDecoder().decode(
            ModelReviewCoverage.self,
            from: Data("{\"version\":1,\"sourceCount\":2,\"factCount\":2,\"uncertainBlockCount\":0,\"createdAt\":0}".utf8)
        )
        summary.modelOverview = "当天推进了 Atlas 分页边界验证。"
        summary.ledger = [
            DailyMatterLedgerEntry(id: itemA.id, topic: "Atlas 分页边界", kind: .matter, status: "completed", section: "progress",
                title: itemA.title, detail: itemA.detail, ownedByUser: true,
                quotes: [DailyLedgerQuote(text: "分页边界", sourceIDs: [srcA.id], speaker: "user")],
                evidenceIDs: [srcA.id], occurredAt: olderDay),
            // Intentionally give itemB's ledger entry an independent UUID to test legacy matching too.
            DailyMatterLedgerEntry(topic: "Beta 缓存配置", kind: .matter, status: "inProgress", section: "progress",
                title: itemB.title, detail: itemB.detail, ownedByUser: true,
                quotes: [DailyLedgerQuote(text: "缓存配置", sourceIDs: [srcB.id], speaker: "user")],
                evidenceIDs: [srcB.id], occurredAt: olderDay)
        ]
        var newerSummary = DailySummary(day: day, content: "## 当天进展\n\n- 较新的一天", sourceCaptureIDs: [srcA.id], todos: [], generationKind: .cloud)
        newerSummary.modelCoverage = try JSONDecoder().decode(
            ModelReviewCoverage.self,
            from: Data("{\"version\":1,\"sourceCount\":1,\"factCount\":1,\"uncertainBlockCount\":0,\"createdAt\":0}".utf8)
        )
        try await f.store.upsertDailySummary(summary)
        try await f.store.upsertDailySummary(newerSummary)

        // 1) Deleting Beta removes it from both items and ledger, while preserving overview that only mentions Atlas.
        guard let deletedB = try await f.store.removeDailySummaryItem(summaryID: summary.id, itemID: itemB.id, reason: .noLongerNeeded) else {
            throw ModelReviewVerification.Failure(message: "无法删除单条总结项")
        }
        let afterDeleteB = await f.store.snapshot()
        let updatedSummary = afterDeleteB.dailySummaries.first { $0.id == summary.id }!
        try expect(updatedSummary.items.count == 1 && updatedSummary.ledger.count == 1, "单条删除未同步移除 ledger 条目")
        try expect(!DailyKnowledgeEngine().matterFiles(in: afterDeleteB).contains { $0.title == "Beta 缓存配置" }, "单条删除后主题仍从 ledger 复活")
        try expect(updatedSummary.modelOverview == "当天推进了 Atlas 分页边界验证。", "删除无关条目不应清空整篇概览")

        // Restore Beta and then delete Atlas (which IS mentioned in overview).
        _ = try await f.store.restoreRecentlyDeleted(id: deletedB.id)
        let afterRestore = await f.store.snapshot()
        try expect(afterRestore.dailySummaries.first { $0.id == summary.id }?.ledger.count == 2, "恢复单条删除后未恢复 ledger")

        guard let deletedA = try await f.store.removeDailySummaryItem(summaryID: summary.id, itemID: itemA.id, reason: .inaccurate) else {
            throw ModelReviewVerification.Failure(message: "无法删除 Atlas 条目")
        }
        let afterDeleteA = await f.store.snapshot()
        try expect(afterDeleteA.dailySummaries.first { $0.id == summary.id }?.modelOverview == nil, "删除概览提及的条目时未清理概览")
        _ = try await f.store.restoreRecentlyDeleted(id: deletedA.id)

        // 2) Feedback on an item updates ledger, keeps chronological sort order, and allows topic-scoped daily rules.
        let beforeFeedback = await f.store.snapshot()
        let liveOlder = beforeFeedback.dailySummaries.first { $0.id == summary.id }!
        let target = SummaryFeedbackTarget.daily(liveOlder, item: liveOlder.items[0])
        try expect(target.topicID != nil, "每日回顾单条反馈未写入 topicID")
        _ = try await f.store.submitSummaryFeedback(target: target, text: "以后这个项目先写结果，并且把这条改为已完成联调。")
        guard let job = try await f.store.claimSummaryFeedback(modelAvailable: true) else {
            throw ModelReviewVerification.Failure(message: "未能领取每日回顾反馈任务")
        }
        let feedbackResponder = FixedFeedbackResponder(
            proposal: """
            {"diagnosis":"expression","message":"已调整表述并记住该项目的写法偏好。","changes":[{"itemID":"\(liveOlder.items[0].id.uuidString)","remove":false,"title":"Atlas 分页边界已完成联调","detail":"已完成 Atlas 分页边界联调，待上线验证。","section":"progress","sourceIDs":["\(srcA.id.uuidString)"]}],"corrections":[],"rules":[{"kind":"outcomesFirst","quote":"以后这个项目先写结果","reviewKind":"daily","allReviews":false}]}
            """
        )
        let currentState = await f.store.snapshot()
        let plan = try await SummaryFeedbackEngine().resolve(job, in: currentState, responder: feedbackResponder)
        try await f.store.finishSummaryFeedback(job, plan: plan, configuration: currentState.llmConfiguration, privacy: currentState.privacy)
        let afterFeedback = await f.store.snapshot()
        try expect(afterFeedback.dailySummaries.first?.day == day, "修改较早日期回顾后破坏了日期降序排列")
        let revised = afterFeedback.dailySummaries.first { $0.id == summary.id }!
        try expect(revised.ledger.contains { $0.title == "Atlas 分页边界已完成联调" }, "反馈修改条目后未同步更新 ledger")
        try expect(SummaryFeedbackLearning.context(in: afterFeedback, kind: .daily).contains("先写具体结果"), "每日回顾未加载单主题范围的反馈规则")
    }

    private actor FixedFeedbackResponder: LLMResponding {
        let proposal: String
        init(proposal: String) { self.proposal = proposal }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            if request.purpose == .summaryFeedbackAudit {
                return LLMAnswer(content: "{\"addressesFeedback\":true,\"supported\":true,\"preservesOthers\":true,\"correctAttribution\":true,\"preservesTime\":true,\"rulesExplicit\":true}", citedCaptureIDs: [])
            }
            return LLMAnswer(content: proposal, citedCaptureIDs: [])
        }
    }

    static func transientNetworkAndCorrectionReleaseAttempt() async throws {
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        try await f.store.updateDailySummarySettings(DailySummarySettings(isEnabled: true))
        do {
            _ = try await generate(f, model: Model("offline"), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "断网时不应保存回顾")
        } catch is URLError { }
        let afterOffline = await f.store.snapshot()
        try expect(!afterOffline.hasAttemptedDailyReview(on: f.records[0].createdAt), "瞬态断网错误不应永久锁定自动补生成日期")
        let outcome = try await generate(f, model: Model(), policy: .scheduled)
        try expect(!outcome.summary.items.isEmpty, "恢复联网后自动补生成应成功")
        let afterSuccess = await f.store.snapshot()
        try expect(afterSuccess.hasAttemptedDailyReview(on: f.records[0].createdAt), "成功生成后应记录已尝试日期")

        try await f.store.saveMatterCorrection(MatterCorrection(evidenceIDs: [f.records[0].id], kind: .notMine))
        let afterCorrection = await f.store.snapshot()
        try expect(!afterCorrection.hasAttemptedDailyReview(on: f.records[0].createdAt), "排除来源后应释放当天尝试标记以便重算")
    }

    static func nonScheduledFailureAndTransientServiceOverload() async throws {
        // 1. A non-scheduled failure (e.g. manual generation or Sunday 21:00 weekly backfill)
        // must never mark the day as already attempted for the scheduled daily review.
        let f = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        try await f.store.updateDailySummarySettings(DailySummarySettings(isEnabled: true))
        do {
            _ = try await generate(f, model: Model("bad-json"), policy: .fillMissing)
            throw ModelReviewVerification.Failure(message: "非定时补生成坏 JSON 不应保存回顾")
        } catch let error as ModelReviewError {
            guard case .validation = error else { throw error }
        }
        let afterBackfillFail = await f.store.snapshot()
        try expect(!afterBackfillFail.hasAttemptedDailyReview(on: f.records[0].createdAt),
            "非定时补生成失败不应污染 dailyReviewAttemptedDays 导致正式定时总结被跳过")
        let scheduledAfterBackfill = try await generate(f, model: Model(), policy: .scheduled)
        try expect(!scheduledAfterBackfill.summary.items.isEmpty, "前置补生成失败后，正式定时总结仍应正常生成")

        // 2. Scheduled HTTP 529 / 429 overload releases the attempt marker so scheduled retry can recover,
        // whereas HTTP 200 business error or HTTP 401 auth error stays locked to avoid infinite retries.
        let f2 = try await ModelReviewVerification.fixture(raw: true)
        defer { try? FileManager.default.removeItem(at: f2.storage.rootURL) }
        try await f2.store.updateDailySummarySettings(DailySummarySettings(isEnabled: true))
        for mode in ["overload-529", "rate-429"] {
            do {
                _ = try await generate(f2, model: Model(mode), policy: .scheduled)
                throw ModelReviewVerification.Failure(message: "\(mode) 不应保存回顾")
            } catch is LLMResponseFailure { }
            let afterTransient = await f2.store.snapshot()
            try expect(!afterTransient.hasAttemptedDailyReview(on: f2.records[0].createdAt),
                "定时总结遇到 \(mode) 瞬态服务过载时应释放尝试标记以便自动重试")
        }
        let recovered = try await generate(f2, model: Model(), policy: .scheduled)
        try expect(!recovered.summary.items.isEmpty, "服务过载恢复后定时总结应能成功生成")

        for mode in ["service-200", "auth-401"] {
            let f3 = try await ModelReviewVerification.fixture(raw: true)
            defer { try? FileManager.default.removeItem(at: f3.storage.rootURL) }
            try await f3.store.updateDailySummarySettings(DailySummarySettings(isEnabled: true))
            do {
                _ = try await generate(f3, model: Model(mode), policy: .scheduled)
                throw ModelReviewVerification.Failure(message: "\(mode) 不应保存回顾")
            } catch is LLMResponseFailure { }
            let afterPersistent = await f3.store.snapshot()
            try expect(afterPersistent.hasAttemptedDailyReview(on: f3.records[0].createdAt),
                "非瞬态错误 \(mode) 应保持已尝试锁定，避免无限自动重试")
        }
    }

    static func scheduleTargetDayCalculation() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0, minute: 0))!
        let tuesday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 0, minute: 0))!
        let wedMorning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 0))!
        let tueEvening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 21, minute: 5))!

        let prevEvening = DailySummarySettings(isEnabled: true, hour: 21, minute: 0, targetDay: .previousDay)
        try expect(wedMorning >= prevEvening.scheduledTriggerDate(forTargetDay: monday, calendar: calendar), "早间检查应判定前天（周一）已到触发时间")
        try expect(wedMorning < prevEvening.scheduledTriggerDate(forTargetDay: tuesday, calendar: calendar), "前一天模式在周三早间不应提前触发周二")

        let sameEvening = DailySummarySettings(isEnabled: true, hour: 21, minute: 0, targetDay: .sameDay)
        try expect(tueEvening >= sameEvening.scheduledTriggerDate(forTargetDay: tuesday, calendar: calendar), "当天模式在 21:05 应立即触发当天汇总")

        let legacy = try JSONDecoder().decode(DailySummarySettings.self, from: Data("{\"isEnabled\":true,\"hour\":0,\"minute\":5}".utf8))
        try expect(legacy.resolvedTargetDay == .previousDay, "旧配置缺少 targetDay 时应安全回退为前一天")
    }

    static func scheduledRefreshUpdatesOnceWhenNewRecordsArrive() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-scheduled-refresh-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let period = ReviewPeriod(start: yesterday, end: today, timeZoneIdentifier: calendar.timeZone.identifier)

        let morningCapture = CaptureRecord(
            eventTemplate: .workCheckpoint,
            createdAt: yesterday.addingTimeInterval(10 * 3600),
            sourceAppName: "Synthetic Notes",
            sourceBundleIdentifier: "example.notes",
            contentHash: UUID().uuidString,
            ocrText: "[聊天·自己] 上午完成了 Atlas 分页边界用例整理并提交记录。",
            textOrigin: .userInput
        )
        let afternoonCapture = CaptureRecord(
            eventTemplate: .workCheckpoint,
            createdAt: yesterday.addingTimeInterval(16 * 3600),
            sourceAppName: "Synthetic Notes",
            sourceBundleIdentifier: "example.notes",
            contentHash: UUID().uuidString,
            ocrText: "[聊天·自己] 下午补充了 Atlas 导出回归验证，确认边界条件全部通过。",
            textOrigin: .userInput
        )
        let earlySummary = DailySummary(
            day: yesterday,
            createdAt: yesterday.addingTimeInterval(10 * 3600 + 17 * 60),
            content: "上午手动生成的合成回顾",
            sourceCaptureIDs: [morningCapture.id],
            todos: [],
            generationKind: .cloud
        )

        var initial = RecallState()
        initial.privacy.cloudUseEnabled = true
        initial.llmConfiguration = LLMConfiguration(provider: .openAICompatible, baseURLString: "https://synthetic.invalid/v1", model: "synthetic")
        initial.llmConfiguration.credentialReference = UUID().uuidString
        initial.dailySummarySettings = DailySummarySettings(isEnabled: true, hour: 0, minute: 0, targetDay: .previousDay)
        initial.captures = [morningCapture]
        initial.dailySummaries = [earlySummary]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(initial).write(to: storage.stateURL)

        let store = try verificationStore(storage: storage, deferMaintenance: true)
        // 1. 没有新增记录时，定时总结不重复执行。
        do {
            _ = try await store.generateDirectDailyReview(day: yesterday, period: period, responder: Model(), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "没有新增记录时，定时总结错误地重跑了已有回顾")
        } catch DailyReviewSkipped.alreadySaved { }

        // 2. 下午新增了一条未纳入记录：瞬态断网应释放刷新尝试，联网后自动更新一次并保留旧版本。
        try await store.addCapture(afternoonCapture)
        do {
            _ = try await store.generateDirectDailyReview(day: yesterday, period: period, responder: Model("offline"), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "断网时不应保存刷新回顾")
        } catch is URLError { }

        let refreshed = try await store.generateDirectDailyReview(day: yesterday, period: period, responder: Model(), policy: .scheduled)
        try expect(
            Set(refreshed.summary.sourceCaptureIDs).isSuperset(of: [morningCapture.id, afternoonCapture.id]),
            "定时刷新后的回顾未纳入新增记录"
        )
        try expect(refreshed.summary.versions?.first?.id == earlySummary.id, "定时刷新未保留之前的历史版本")

        // 3. 更新完成后（哪怕随后又新增记录），同一触发点不再重复自动更新。
        let lateCapture = CaptureRecord(
            eventTemplate: .workCheckpoint,
            createdAt: yesterday.addingTimeInterval(23 * 3600),
            sourceAppName: "Synthetic Notes",
            sourceBundleIdentifier: "example.notes",
            contentHash: UUID().uuidString,
            ocrText: "[聊天·自己] 深夜补充记录，同一触发点不应反复自动刷新。",
            textOrigin: .userInput
        )
        try await store.addCapture(lateCapture)
        do {
            _ = try await store.generateDirectDailyReview(day: yesterday, period: period, responder: Model(), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "同一触发点自动更新一次后仍反复重跑")
        } catch is DailyReviewSkipped { }

        // 4. 若定时刷新遇到非瞬态失败（坏 JSON），保留旧回顾且重启后不自动无限重试。
        let failStorage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-scheduled-refresh-fail-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: failStorage.rootURL) }
        var failState = initial
        failState.captures = [morningCapture, afternoonCapture]
        try encoder.encode(failState).write(to: failStorage.stateURL)
        let failStore = try verificationStore(storage: failStorage, deferMaintenance: true)
        do {
            _ = try await failStore.generateDirectDailyReview(day: yesterday, period: period, responder: Model("bad-json"), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "坏 JSON 刷新不应成功")
        } catch let error as ModelReviewError {
            guard case .validation = error else { throw error }
        }
        let reopened = try verificationStore(storage: failStorage, deferMaintenance: true)
        let reopenedState = await reopened.snapshot()
        try expect(reopenedState.dailyReview(on: yesterday)?.id == earlySummary.id, "刷新失败时未保留原回顾")
        do {
            _ = try await reopened.generateDirectDailyReview(day: yesterday, period: period, responder: Model(), policy: .scheduled)
            throw ModelReviewVerification.Failure(message: "非瞬态失败的定时刷新在重启后又自动重跑")
        } catch DailyReviewSkipped.alreadyAttempted { }
        print("PASS: scheduled daily review refreshes once when newer uncovered records arrive, preserves old versions, retries transient network errors and avoids infinite retries")
    }

    private actor UnknownSpeakerFirstPersonModel: LLMResponding {
        let stubborn: Bool
        var calls = 0
        var questions: [String] = []
        init(stubborn: Bool) { self.stubborn = stubborn }
        func stats() -> (Int, [String]) { (calls, questions) }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            calls += 1
            questions.append(request.question)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let id = docs[0]["id"] as! String
            let detail = (calls == 1 || stubborn)
                ? "强更前需要验证最新上传包。我按群内提供的下载地址完成核验，反馈下载结果为 3.5.0 且生单正常；随后相关人员开始配置强更。"
                : "强更前需要验证最新上传包。群内提供下载地址后，相关人员完成核验并反馈下载结果为 3.5.0 且生单正常，随后启动强更配置。"
            let item: [String: Any] = [
                "section": "progress",
                "title": "合成客户端 3.5 包核验并启动强更",
                "detail": detail,
                "topic": "合成客户端 3.5 强更",
                "kind": "reference",
                "category": "work",
                "owner": "unknown",
                "status": "inProgress",
                "explicitCommitment": false,
                "condition": NSNull(),
                "evidence": [["id": id, "quote": "下载后是 3.5.0 的包且生单正常"]]
            ]
            let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
            let value: [String: Any] = ["overview": "记录了 3.5 包验证与强更配置。", "items": [item], "coverage": coverage]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self), citedCaptureIDs: [])
        }
    }

    static func unknownSpeakerCannotClaimFirstPersonNarrative() async throws {
        try expect(DirectDailyReviewEngine.claimsFirstPersonAction("我按群内提供的下载地址完成核验，反馈正常。"), "未拦截以“我”作主语的正文")
        try expect(DirectDailyReviewEngine.claimsFirstPersonAction("当天上午我复核了配置并通知上线。"), "未拦截句中以“我”作主语的正文")
        try expect(DirectDailyReviewEngine.claimsFirstPersonAction("I verified the Android package and reported success."), "未拦截英文第一人称归属")
        try expect(!DirectDailyReviewEngine.claimsFirstPersonAction("群内询问“我在应用市场下载吗？”，随后反馈下载结果为 3.5.0。"), "引号内原话被误判为第一人称动作")
        try expect(!DirectDailyReviewEngine.claimsFirstPersonAction("笔记介绍了日志策略。这些是所读资料的观点，不作为我已掌握或实践的结论。"), "免责声明被误判为第一人称动作")
        try expect(!DirectDailyReviewEngine.claimsFirstPersonAction("推进自我复盘并遵循我国行业规范。"), "包含“自我/我国”的普通词汇被误判")
        try expect(!DirectDailyReviewEngine.claimsFirstPersonAction("群内提供下载地址后，有成员反馈下载结果为 3.5.0 且生单正常。"), "中性表述被误判")

        let unknownChat = "[聊天·角色未知] 这是刚上传的最新包，需要验证下。\n[聊天·角色未知] 下载后是 3.5.0 的包且生单正常\n[聊天·角色未知] 开始配置强更了"
        let f = try await ModelReviewVerification.fixture(raw: true, text: unknownChat)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let repairModel = UnknownSpeakerFirstPersonModel(stubborn: false)
        let repaired = try await f.store.generateDirectDailyReview(day: f.records[0].createdAt, period: f.period, responder: repairModel)
        let (repairCalls, questions) = await repairModel.stats()
        try expect(repairCalls == 2 && questions[1].contains("不得以“我”作动作主语"), "无本人证据时正文写“我”没有触发归属定向修正")
        try expect(repaired.summary.items.count == 1 && !DirectDailyReviewEngine.claimsFirstPersonAction(repaired.summary.items[0].detail),
                   "修正后的无本人证据条目仍包含第一人称动作表述")

        let stubbornModel = UnknownSpeakerFirstPersonModel(stubborn: true)
        do {
            _ = try await f.store.generateDirectDailyReview(day: f.records[0].createdAt, period: f.period, responder: stubbornModel)
            throw ModelReviewVerification.Failure(message: "重试后仍强写“我”的无本人证据条目不应通过校验")
        } catch let error as ModelReviewError {
            guard case .validation = error else { throw error }
        }
    }

    private actor UnmarkedScreenActionModel: LLMResponding {
        enum Mode { case rawUnmarkedStubborn, multiBatchSummaryStubborn, conditionalActionStubborn }
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let isSummaryRound = docs.allSatisfy { ($0["basis"] as? String) == "summary" }
            let final = request.question.contains("生成最终回顾，")
            switch mode {
            case .rawUnmarkedStubborn:
                let noteDoc = docs.first { ($0["text"] as! String).contains("下午核对配置参数") }!
                let chatDoc = docs.first { ($0["text"] as! String).contains("本地联调") }!
                let items: [[String: Any]] = [
                    ["section": "actions", "title": "核对 Atlas 导出配置参数",
                     "detail": "记录在备忘录中的待跟进事项，下午需要核对配置参数。",
                     "topic": "Atlas 导出配置", "kind": "matter", "owner": "user", "status": "pending",
                     "explicitCommitment": true, "condition": NSNull(),
                     "evidence": [["id": noteDoc["id"]!, "quote": "Atlas 导出任务待跟进，下午核对配置参数。"]]],
                    ["section": "progress", "title": "Atlas 导出接口完成本地联调",
                     "detail": "已完成 Atlas 导出接口的本地联调验证。",
                     "topic": "Atlas 导出接口", "kind": "matter", "owner": "user", "status": "completed",
                     "explicitCommitment": false, "condition": NSNull(),
                     "evidence": [["id": chatDoc["id"]!, "quote": "Atlas 导出接口已完成本地联调。"]]]
                ]
                let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                let draft: [String: Any] = ["overview": "Atlas 导出接口已完成本地联调，配置参数待核对。", "items": items, "coverage": coverage]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])

            case .multiBatchSummaryStubborn:
                if !isSummaryRound {
                    var items: [[String: Any]] = []
                    for doc in docs {
                        let id = doc["id"] as! String
                        let text = doc["text"] as! String
                        if text.contains("核对配置参数") {
                            items.append(["section": "progress", "title": "Atlas 导出配置待核对",
                                "detail": "备忘录记录了 Atlas 导出任务待跟进，下午需核对配置参数。",
                                "topic": "Atlas 导出配置", "kind": "matter", "owner": "user", "status": "inProgress",
                                "explicitCommitment": false, "condition": NSNull(),
                                "evidence": [["id": id, "quote": "Atlas 导出任务待跟进，下午核对配置参数。"]]])
                        }
                        if text.contains("菜单发布完成") {
                            items.append(["section": "progress", "title": "Cedar 菜单发布完成",
                                "detail": "Cedar 菜单变更已完成发布并确认生效。",
                                "topic": "Cedar 菜单发布", "kind": "matter", "owner": "user", "status": "completed",
                                "explicitCommitment": false, "condition": NSNull(),
                                "evidence": [["id": id, "quote": "Cedar 菜单发布完成并确认生效。"]]])
                        }
                    }
                    let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                    let draft: [String: Any] = ["overview": "", "items": items, "coverage": coverage]
                    return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])
                }
                let noteDoc = docs.first { ($0["text"] as! String).contains("Atlas 导出配置") }!
                let cedarDoc = docs.first { ($0["text"] as! String).contains("Cedar 菜单发布") }!
                let items: [[String: Any]] = [
                    ["section": "actions", "title": "核对 Atlas 导出配置参数",
                     "detail": "备忘录记录下午需要核对 Atlas 导出配置参数。",
                     "topic": "Atlas 导出配置", "kind": "matter", "owner": "user", "status": "pending",
                     "explicitCommitment": true, "condition": NSNull(),
                     "evidence": [["id": noteDoc["id"]!, "quote": "Atlas 导出任务待跟进，下午核对配置参数。"]]],
                    ["section": "progress", "title": "Cedar 菜单发布完成",
                     "detail": "Cedar 菜单变更已完成发布并确认生效。",
                     "topic": "Cedar 菜单发布", "kind": "matter", "owner": "user", "status": "completed",
                     "explicitCommitment": false, "condition": NSNull(),
                     "evidence": [["id": cedarDoc["id"]!, "quote": "Cedar 菜单发布完成并确认生效。"]]]
                ]
                let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                let draft: [String: Any] = ["overview": final ? "完成 Cedar 菜单发布，Atlas 导出配置待核对。" : "", "items": items, "coverage": coverage]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])

            case .conditionalActionStubborn:
                let doc = docs[0], id = doc["id"] as! String
                let items: [[String: Any]] = [
                    ["section": "actions", "title": "提交 Atlas 导出配置变更",
                     "detail": "如果验证通过后再提交 Atlas 导出配置变更。",
                     "topic": "Atlas 导出配置", "kind": "matter", "owner": "user", "status": "pending",
                     "explicitCommitment": true, "condition": "如果验证通过",
                     "evidence": [["id": id, "quote": "如果验证通过我就提交 Atlas 导出配置变更。"]]]
                ]
                let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                let draft: [String: Any] = ["overview": "Atlas 导出配置变更待验证通过后提交。", "items": items, "coverage": coverage]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])
            }
        }
    }

    private static func screenFixture(texts: [String], app: String = "备忘录", bundle: String = "com.apple.Notes") async throws -> ModelReviewVerification.Fixture {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-screen-daily-" + UUID().uuidString))
        let store = try verificationStore(storage: storage)
        let now = Date.now
        var records: [CaptureRecord] = []
        for (i, text) in texts.enumerated() {
            let date = now.addingTimeInterval(-Double(texts.count - i) * 3)
            let source = CaptureRecord(
                eventTemplate: .enterKeyTrigger,
                createdAt: date,
                sourceAppName: app,
                sourceBundleIdentifier: bundle,
                contentHash: UUID().uuidString,
                ocrText: text,
                textOrigin: .screenOCR
            )
            try await store.addCapture(source)
            records.append(source)
        }
        try await store.updatePrivacy(PrivacySettings(cloudUseEnabled: true))
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, model: "synthetic", apiKey: "verification-placeholder"))
        return ModelReviewVerification.Fixture(
            storage: storage,
            store: store,
            period: ReviewPeriod(start: now.addingTimeInterval(-Double(texts.count) * 4 - 10), end: now),
            records: records
        )
    }

    static func unmarkedScreenActionStateRecoversWithoutDroppingDay() async throws {
        // 1. Single-batch unmarked screen OCR (`actionAllowed == false`) wrongly placed in `actions`:
        // wire metadata must expose `actionAllowed: false`, repair must name the offending item,
        // and even a stubborn second attempt must demote it to `progress` rather than failing the whole day.
        let rawFixture = try await screenFixture(texts: [
            "Atlas 导出任务待跟进，下午核对配置参数。",
            "[聊天·自己] Atlas 导出接口已完成本地联调。"
        ])
        defer { try? FileManager.default.removeItem(at: rawFixture.storage.rootURL) }
        let rawModel = UnmarkedScreenActionModel(.rawUnmarkedStubborn)
        let rawOutcome = try await rawFixture.store.generateDirectDailyReview(
            day: rawFixture.records[0].createdAt, period: rawFixture.period, responder: rawModel
        )
        let rawCalls = await rawModel.log()
        try expect(rawCalls.count == 2, "屏幕文本误放 actions 应先触发一次定向修正再降级")
        try expect(rawCalls[0].context[0].ocrText.contains("\"actionAllowed\":false"), "raw 输入未向模型暴露 actionAllowed=false")
        try expect(rawCalls[1].question.contains("核对 Atlas 导出配置参数"), "actionState 修正提示未指明具体违规条目")
        try expect(rawOutcome.summary.todos.isEmpty && rawOutcome.summary.items.count == 2
            && rawOutcome.summary.items.allSatisfy { $0.section == .progress },
            "重试后未将 actionAllowed=false 的屏幕条目安全降级为 progress，或错误生成了待办")

        // 2. Multi-batch final consolidation (`basis == "summary"`) promoting an unmarked-screen summary
        // item into `actions` must expose `actionAllowed=false` on the summary wire and recover cleanly.
        let fillerA = String(repeating: "第一组备忘录工作记录背景材料。", count: 100) + "\n"
        let fillerB = String(repeating: "第二组发布确认工作记录背景材料。", count: 100) + "\n"
        let multiFixture = try await screenFixture(texts: [
            fillerA + "Atlas 导出任务待跟进，下午核对配置参数。",
            fillerB + "Cedar 菜单发布完成并确认生效。"
        ])
        defer { try? FileManager.default.removeItem(at: multiFixture.storage.rootURL) }
        let multiModel = UnmarkedScreenActionModel(.multiBatchSummaryStubborn)
        let multiOutcome = try await multiFixture.store.generateDirectDailyReview(
            day: multiFixture.records[0].createdAt, period: multiFixture.period, responder: multiModel,
            limits: DailyReviewLimits(inputBytes: 11_000, concurrency: 2)
        )
        let multiCalls = await multiModel.log()
        let summaryCalls = multiCalls.filter { $0.question.contains("分组小结（basis=summary）") }
        try expect(summaryCalls.count == 2 && summaryCalls[0].context[0].ocrText.contains("actionAllowed=false"),
            "分组小结未暴露 actionAllowed=false，或未进行定向修正")
        try expect(multiOutcome.summary.todos.isEmpty && multiOutcome.summary.items.count == 2
            && multiOutcome.summary.items.allSatisfy { $0.section == .progress },
            "分组汇总阶段误把 actionAllowed=false 条目写成 actions 时，未安全降级导致整天失败")

        // 3. Conditional user `actions` item stubbornly kept in `actions` on repair demotes to `progress`
        // while keeping the condition instead of dropping the whole day.
        let condFixture = try await ModelReviewVerification.fixture(raw: true, text: "[聊天·自己] 如果验证通过我就提交 Atlas 导出配置变更。")
        defer { try? FileManager.default.removeItem(at: condFixture.storage.rootURL) }
        let condModel = UnmarkedScreenActionModel(.conditionalActionStubborn)
        let condOutcome = try await condFixture.store.generateDirectDailyReview(
            day: condFixture.records[0].createdAt, period: condFixture.period, responder: condModel
        )
        let condCalls = await condModel.log()
        try expect(condCalls.count == 2 && condOutcome.summary.todos.isEmpty
            && condOutcome.summary.items.first?.section == .progress
            && condOutcome.summary.items.first?.knowledge?.condition == "如果验证通过",
            "带前置条件的待办在修正后未安全降级为 progress 或丢失条件")
    }

    private actor NarrativeEdgeModel: LLMResponding {
        enum Mode { case overlongDetailAndTitle, oneDuplicateNarrativeStubborn, allBrokenNarrativeStubborn }
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let doc0 = docs[0]["id"] as! String
            let doc1 = (docs.count > 1 ? docs[1] : docs[0])["id"] as! String
            let items: [[String: Any]]
            switch mode {
            case .overlongDetailAndTitle:
                let longDetail = String(repeating: "完成 Atlas 网关域名切换与配置中心地址更新，预发及业务服务均已重启核验通过。", count: 9) + "后续继续跟踪剩余依赖服务。"
                let longTitle = "完成 Atlas 网关域名切换、配置中心地址更新、认证授权验证与多套环境业务服务重启后的全面链路核验与回归确认记录"
                items = [[
                    "section": "open",
                    "title": longTitle,
                    "detail": longDetail,
                    "topic": "Atlas 网关域名切换", "kind": "matter", "owner": "user", "status": "inProgress",
                    "explicitCommitment": false, "condition": NSNull(),
                    "evidence": [["id": doc0, "quote": "Atlas 网关域名切换配置中心地址已更新并重启验证。"]]
                ]]
            case .oneDuplicateNarrativeStubborn:
                items = [
                    ["section": "progress", "title": "Atlas 网关域名切换完成配置核验",
                     "detail": "已完成配置中心地址更新并重启业务服务验证通过。",
                     "topic": "Atlas 网关域名切换", "kind": "matter", "owner": "user", "status": "completed",
                     "explicitCommitment": false, "condition": NSNull(),
                     "evidence": [["id": doc0, "quote": "Atlas 网关域名切换配置中心地址已更新并重启验证。"]]],
                    ["section": "progress", "title": "Nova 配置字段缺失待前端补齐",
                     "detail": "Nova 配置字段缺失待前端补齐",
                     "topic": "Nova 配置需求", "kind": "matter", "owner": "user", "status": "blocked",
                     "explicitCommitment": false, "condition": NSNull(),
                     "evidence": [["id": doc1, "quote": "Nova 配置字段缺失导致联调阻塞。"]]]
                ]
            case .allBrokenNarrativeStubborn:
                items = [[
                    "section": "progress", "title": "Nova 配置字段缺失待前端补齐",
                    "detail": "Nova 配置字段缺失待前端补齐",
                    "topic": "Nova 配置需求", "kind": "matter", "owner": "user", "status": "blocked",
                    "explicitCommitment": false, "condition": NSNull(),
                    "evidence": [["id": doc0, "quote": "Atlas 网关域名切换配置中心地址已更新并重启验证。"]]
                ]]
            }
            let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
            let draft: [String: Any] = ["overview": "完成 Atlas 网关域名切换并跟进 Nova 配置联调。", "items": items, "coverage": coverage]
            return LLMAnswer(content: try ReviewRecoveryVerification.json(draft), citedCaptureIDs: [])
        }
    }

    static func overlongOrMalformedNarrativeRecoversWithoutDroppingDay() async throws {
        // 1. Overlong detail (>300 chars), overlong title (>70 chars), and alias section ("open")
        // are cleanly trimmed/normalized in 1 call without failing the whole day.
        let longFixture = try await screenFixture(texts: ["[聊天·自己] Atlas 网关域名切换配置中心地址已更新并重启验证。"])
        defer { try? FileManager.default.removeItem(at: longFixture.storage.rootURL) }
        let longModel = NarrativeEdgeModel(.overlongDetailAndTitle)
        let longOutcome = try await longFixture.store.generateDirectDailyReview(
            day: longFixture.records[0].createdAt, period: longFixture.period, responder: longModel
        )
        let longCalls = await longModel.log()
        try expect(longCalls.count == 1 && longOutcome.summary.items.count == 1,
            "超长正文/标题或别名 section 不应触发重试或导致整天失败")
        let savedItem = longOutcome.summary.items[0]
        try expect(savedItem.section == .progress && (3...70).contains(savedItem.title.count)
            && (8...300).contains(savedItem.detail.count) && savedItem.detail.hasSuffix("。"),
            "超长正文/标题未在句界内安全裁剪: title=\(savedItem.title.count), detail=\(savedItem.detail.count)")

        // 2. When 1 highlight stubbornly repeats title == detail alongside another valid highlight,
        // attempt 0 sends a targeted narrative repair hint, and attempt 1 drops only the broken highlight.
        let mixedFixture = try await screenFixture(texts: [
            "[聊天·自己] Atlas 网关域名切换配置中心地址已更新并重启验证。",
            "[聊天·自己] Nova 配置字段缺失导致联调阻塞。"
        ])
        defer { try? FileManager.default.removeItem(at: mixedFixture.storage.rootURL) }
        let mixedModel = NarrativeEdgeModel(.oneDuplicateNarrativeStubborn)
        let mixedOutcome = try await mixedFixture.store.generateDirectDailyReview(
            day: mixedFixture.records[0].createdAt, period: mixedFixture.period, responder: mixedModel
        )
        let mixedCalls = await mixedModel.log()
        try expect(mixedCalls.count == 2 && mixedCalls[1].question.contains("Nova 配置字段缺失待前端补齐"),
            "narrative 修正提示未指明具体重复/残缺条目")
        try expect(mixedOutcome.summary.items.count == 1 && mixedOutcome.summary.items[0].title == "Atlas 网关域名切换完成配置核验",
            "单条标题正文重复在修正后未隔离丢弃，导致整天失败")

        // 3. If every highlight has broken narrative after repair, still fail with .narrative rather than saving empty review.
        let allBrokenFixture = try await screenFixture(texts: ["[聊天·自己] Atlas 网关域名切换配置中心地址已更新并重启验证。"])
        defer { try? FileManager.default.removeItem(at: allBrokenFixture.storage.rootURL) }
        let allBrokenModel = NarrativeEdgeModel(.allBrokenNarrativeStubborn)
        do {
            _ = try await allBrokenFixture.store.generateDirectDailyReview(
                day: allBrokenFixture.records[0].createdAt, period: allBrokenFixture.period, responder: allBrokenModel
            )
            throw ModelReviewVerification.Failure(message: "全部条目 narrative 均损坏时不应保存空回顾")
        } catch let error as ModelReviewError {
            guard case .validation(.narrative) = error else { throw error }
        }
    }

    private actor ForgivingDecodeModel: LLMResponding {
        enum Mode { case quirksSuccess, missingTitleOnce }
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let id = docs[0]["id"] as! String
            switch mode {
            case .quirksSuccess:
                // Deliberate transport & optional-field quirks: trailing commas, null overview/coverage,
                // malformed topicID/reminderID, snake_case status, missing explicitCommitment, and a bad ledger entry.
                let json = """
                ```json
                {
                  "overview": null,
                  "items": [
                    {
                      "section": "progress",
                      "title": "Atlas 网关配置已更新并重启",
                      "detail": "已完成 Atlas 网关配置中心地址更新并重启业务服务核验通过。",
                      "topic": "Atlas 网关域名切换",
                      "topicID": "not-a-valid-uuid",
                      "reminderID": "",
                      "kind": "matter",
                      "category": "work",
                      "owner": "user",
                      "status": "in_progress",
                      "evidence": {"id": "\(id)", "quote": "Atlas 网关域名切换配置中心地址已更新并重启验证。"},
                    },
                  ],
                  "ledger": [
                    {"section": "progress", "detail": "缺少 title 的损坏账本条目"},
                  ],
                  "coverage": null,
                }
                ```
                """
                return LLMAnswer(content: json, citedCaptureIDs: [])
            case .missingTitleOnce:
                if requests.count == 1 {
                    let broken = """
                    {"overview":"概要","items":[{"section":"progress","detail":"已完成 Atlas 网关配置中心地址更新。","owner":"user","status":"completed","evidence":[{"id":"\(id)","quote":"Atlas 网关域名切换配置中心地址已更新并重启验证。"}]}],"coverage":[]}
                    """
                    return LLMAnswer(content: broken, citedCaptureIDs: [])
                }
                let fixed = """
                {"overview":"Atlas 网关配置更新完成。","items":[{"section":"progress","title":"Atlas 网关配置完成更新","detail":"已完成 Atlas 网关配置中心地址更新并重启验证。","owner":"user","status":"completed","explicitCommitment":false,"evidence":[{"id":"\(id)","quote":"Atlas 网关域名切换配置中心地址已更新并重启验证。"}]}],"coverage":[{"id":"\(id)","disposition":"used"}]}
                """
                return LLMAnswer(content: fixed, citedCaptureIDs: [])
            }
        }
    }

    static func forgivingDraftDecodeAndMissingReviewScan() async throws {
        // 1. Harmless JSON quirks (trailing commas, null overview/coverage, bad optional UUIDs, status aliases, bad ledger row)
        // recover in a single call without failing `.format`.
        let f1 = try await screenFixture(texts: ["[聊天·自己] Atlas 网关域名切换配置中心地址已更新并重启验证。"])
        defer { try? FileManager.default.removeItem(at: f1.storage.rootURL) }
        let m1 = ForgivingDecodeModel(.quirksSuccess)
        let o1 = try await f1.store.generateDirectDailyReview(day: f1.records[0].createdAt, period: f1.period, responder: m1)
        let calls1 = await m1.log()
        try expect(calls1.count == 1 && o1.summary.items.count == 1
            && o1.summary.items[0].knowledge?.status == "inProgress"
            && o1.summary.items[0].knowledge?.topicID == nil
            && o1.summary.items[0].knowledge?.reminderID == nil,
            "宽容解码未能吸收尾随逗号、非法可选 UUID、状态别名或坏 ledger 条目")

        // 2. Missing required field on `items` reports exact field path in the `.format` repair prompt and recovers.
        let f2 = try await screenFixture(texts: ["[聊天·自己] Atlas 网关域名切换配置中心地址已更新并重启验证。"])
        defer { try? FileManager.default.removeItem(at: f2.storage.rootURL) }
        let m2 = ForgivingDecodeModel(.missingTitleOnce)
        let o2 = try await f2.store.generateDirectDailyReview(day: f2.records[0].createdAt, period: f2.period, responder: m2)
        let calls2 = await m2.log()
        try expect(calls2.count == 2 && calls2[1].question.contains("title") && o2.summary.items.count == 1,
            "必填字段缺失时未在 format 修正提示中指出具体字段或未成功恢复")

        // 3. LocalBriefing.missingReview surfaces an earlier missing day (within 3 days) even when yesterday already has a review.
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: today)!
        let capYesterday = CaptureRecord(eventTemplate: .enterKeyTrigger, createdAt: yesterday.addingTimeInterval(36_000),
            sourceAppName: "Synthetic", contentHash: "y-cap", ocrText: "昨天的记录正文", textOrigin: .screenOCR)
        let capTwoDaysAgo = CaptureRecord(eventTemplate: .enterKeyTrigger, createdAt: twoDaysAgo.addingTimeInterval(36_000),
            sourceAppName: "Synthetic", contentHash: "t2-cap", ocrText: "前天的记录正文", textOrigin: .screenOCR)
        var state = RecallState(captures: [capTwoDaysAgo, capYesterday])
        state.dailySummaries = [
            DailySummary(day: yesterday, content: "昨日回顾", sourceCaptureIDs: [capYesterday.id], todos: [], generationKind: .cloud)
        ]
        let brief = LocalBriefing.todayBrief(in: state, matters: [], now: today.addingTimeInterval(40_000))
        try expect(brief.missingReview.map { cal.isDate($0.day, inSameDayAs: twoDaysAgo) } == true,
            "昨天已有回顾时，前天缺失的每日回顾未在今天概览中被检出")
    }

    private actor PartialAndQuoteRefModel: LLMResponding {
        enum Mode { case summaryQuoteRef, partialRepair8Docs }
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let isSummaryRound = docs.allSatisfy { ($0["basis"] as? String) == "summary" }
            let final = request.question.contains("生成最终回顾，")
            switch mode {
            case .summaryQuoteRef:
                if !isSummaryRound {
                    let items: [[String: Any]] = docs.compactMap { doc in
                        let id = doc["id"] as! String, text = doc["text"] as! String
                        if text.contains("域名切换完成") {
                            return ["section": "progress", "title": "Atlas 域名切换完成", "detail": "Atlas 域名切换已完成并重启服务。",
                                "topic": "Atlas 域名切换", "kind": "matter", "owner": "user", "status": "completed",
                                "explicitCommitment": false, "condition": NSNull(),
                                "evidence": [["id": id, "quote": "Atlas 域名切换完成并验证通过。"]]]
                        }
                        if text.contains("索引重构通过") {
                            return ["section": "progress", "title": "Nova 索引重构通过", "detail": "Nova 索引重构已通过本地回归测试。",
                                "topic": "Nova 索引重构", "kind": "matter", "owner": "user", "status": "completed",
                                "explicitCommitment": false, "condition": NSNull(),
                                "evidence": [["id": id, "quote": "Nova 索引重构通过全部本地回归。"]]]
                        }
                        return nil
                    }
                    let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                    return LLMAnswer(content: try ReviewRecoveryVerification.json(["overview": "", "items": items, "coverage": coverage]), citedCaptureIDs: [])
                }
                // Final round cites ONLY `quoteRef: "q1"` (no copied quote string!).
                let items: [[String: Any]] = docs.map { doc in
                    let id = doc["id"] as! String, text = doc["text"] as! String
                    let isAtlas = text.contains("Atlas 域名切换")
                    return ["section": "progress",
                            "title": isAtlas ? "Atlas 域名切换完成验证" : "Nova 索引重构完成验证",
                            "detail": isAtlas ? "已完成 Atlas 域名切换并重启核验通过。" : "已完成 Nova 索引重构并通过全部本地回归。",
                            "topic": isAtlas ? "Atlas 域名切换" : "Nova 索引重构",
                            "kind": "matter", "owner": "user", "status": "completed",
                            "explicitCommitment": false, "condition": NSNull(),
                            "evidence": [["id": id, "quoteRef": "q1"]]]
                }
                let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
                let out: [String: Any] = ["overview": final ? "完成 Atlas 域名切换与 Nova 索引重构验证。" : "", "items": items, "coverage": coverage]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(out), citedCaptureIDs: [])

            case .partialRepair8Docs:
                if requests.count == 1 {
                    // 6 valid progress items + 1 unmarked-screen item wrongly placed in `actions`.
                    var items: [[String: Any]] = []
                    for doc in docs {
                        let id = doc["id"] as! String, text = doc["text"] as! String
                        if text.contains("屏幕待核对配置") {
                            items.append(["section": "actions", "title": "核对屏幕配置参数",
                                "detail": "备忘录记录了下午需要核对屏幕配置参数。",
                                "topic": "配置参数核对", "kind": "matter", "owner": "user", "status": "pending",
                                "explicitCommitment": true, "condition": NSNull(),
                                "evidence": [["id": id, "quote": "屏幕待核对配置参数需要下午确认。"]]])
                        } else if text.contains("背景日志") {
                            continue
                        } else {
                            let line = text.components(separatedBy: "\n").last ?? text
                            let cleanQuote = line.replacingOccurrences(of: "[聊天·自己] ", with: "")
                            items.append(["section": "progress", "title": String(cleanQuote.prefix(16)),
                                "detail": cleanQuote + "结果已记录。",
                                "topic": String(cleanQuote.prefix(10)), "kind": "matter", "owner": "user", "status": "completed",
                                "explicitCommitment": false, "condition": NSNull(),
                                "evidence": [["id": id, "quote": cleanQuote]]])
                        }
                    }
                    let coverage = docs.map { ["id": $0["id"]!, "disposition": ($0["text"] as! String).contains("背景日志") ? "background" : "used"] as [String: Any] }
                    let out: [String: Any] = ["overview": "完成六项核心模块验证，另有一项配置待核对。", "items": items, "coverage": coverage]
                    return LLMAnswer(content: try ReviewRecoveryVerification.json(out), citedCaptureIDs: [])
                }
                // Scoped repair call: returns ONLY the 1 repaired item for the 1 affected doc.
                let doc = docs[0], id = doc["id"] as! String
                let fixed: [String: Any] = [
                    "overview": "",
                    "items": [[
                        "section": "progress", "title": "屏幕配置参数待下午确认",
                        "detail": "备忘录中记录屏幕待核对配置参数需要下午确认。",
                        "topic": "配置参数核对", "kind": "matter", "owner": "user", "status": "unknown",
                        "explicitCommitment": false, "condition": NSNull(),
                        "evidence": [["id": id, "quote": "屏幕待核对配置参数需要下午确认。"]]
                    ]],
                    "coverage": [["id": id, "disposition": "used"]]
                ]
                return LLMAnswer(content: try ReviewRecoveryVerification.json(fixed), citedCaptureIDs: [])
            }
        }
    }

    static func summaryQuoteRefAndPartialRepair() async throws {
        // 1. Multi-batch `basis == "summary"` supports `quoteRef: "q1"` without copying quote text, resolving verbatim in 1 summary call.
        let fillerA = String(repeating: "第一组网关变更记录背景材料。", count: 100) + "\n"
        let fillerB = String(repeating: "第二组索引重构记录背景材料。", count: 100) + "\n"
        let qf = try await screenFixture(texts: [
            fillerA + "[聊天·自己] Atlas 域名切换完成并验证通过。",
            fillerB + "[聊天·自己] Nova 索引重构通过全部本地回归。"
        ])
        defer { try? FileManager.default.removeItem(at: qf.storage.rootURL) }
        let qm = PartialAndQuoteRefModel(.summaryQuoteRef)
        let qo = try await qf.store.generateDirectDailyReview(
            day: qf.records[0].createdAt, period: qf.period, responder: qm,
            limits: DailyReviewLimits(inputBytes: 11_000, concurrency: 2)
        )
        let qCalls = await qm.log()
        let qSummaryCalls = qCalls.filter { $0.question.contains("quoteRef=") }
        try expect(qSummaryCalls.count == 1 && qo.summary.items.count == 2
            && qo.summary.items.allSatisfy { ($0.knowledge?.quotes.isEmpty == false) },
            "分组汇总未支持 quoteRef 无抄写还原逐字引文，或触发了多余重试")

        // 2. Partial item-level repair on an 8-document day sends ONLY the 1 affected document with bounded token budget,
        // and merges the repaired item back with all 6 pre-validated highlights untouched.
        let texts = (1...6).map { "[聊天·自己] 模块\($0)核心链路升级已完成并验证通过。" } + [
            "屏幕待核对配置参数需要下午确认。",
            "无关的背景日志输出行。"
        ]
        let pf = try await screenFixture(texts: texts)
        defer { try? FileManager.default.removeItem(at: pf.storage.rootURL) }
        let pm = PartialAndQuoteRefModel(.partialRepair8Docs)
        let po = try await pf.store.generateDirectDailyReview(day: pf.records[0].createdAt, period: pf.period, responder: pm)
        let pCalls = await pm.log()
        try expect(pCalls.count == 2, "局部修复应仅发 1 次增量修复请求")
        let repairDocs = try JSONSerialization.jsonObject(with: Data(pCalls[1].context[0].ocrText.utf8)) as! [[String: Any]]
        try expect(repairDocs.count == 1 && (pCalls[1].outputTokenLimit ?? 99_999) <= 6_000,
            "局部修复未收敛到受影响文档或未缩减输出预算：docs=\(repairDocs.count), limit=\(String(describing: pCalls[1].outputTokenLimit))")
        try expect(po.summary.items.count == 7 && po.summary.todos.isEmpty
            && po.summary.items.contains { $0.title == "屏幕配置参数待下午确认" },
            "局部修复未保留已通过的 6 条重点或未合并修复后的条目")
    }

    private actor StubbornScreenActionModel: LLMResponding {
        var requests: [LLMRequest] = []
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let docs = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let id = docs[0]["id"] as! String
            let items: [[String: Any]] = [
                [
                    "section": "actions",
                    "title": "整理 Atlas 跨仓暂缓清单",
                    "detail": "屏幕上记录了 Atlas 跨仓暂缓清单的待跟进事项。",
                    "topic": "Atlas 竞品原型",
                    "kind": "matter",
                    "category": "work",
                    "owner": "user",
                    "status": "pending",
                    "explicitCommitment": true,
                    "condition": NSNull(),
                    "evidence": [["id": id, "quote": "TODO：整理 Atlas 跨仓暂缓清单"]]
                ],
                [
                    "section": "progress",
                    "title": "Atlas 合成校验已通过",
                    "detail": "Atlas 合成校验运行通过并保留了本地记录。",
                    "topic": "Atlas 竞品原型",
                    "kind": "matter",
                    "category": "work",
                    "owner": "user",
                    "status": "completed",
                    "explicitCommitment": false,
                    "condition": NSNull(),
                    "stance": [
                        "kind": "judgment",
                        "statement": "你要批评，用你一百力气优化好，我觉得可以砍掉这个吧。",
                        "mentionedAlternatives": false
                    ],
                    "evidence": [["id": id, "quote": "Atlas 合成校验运行通过"]]
                ]
            ]
            let coverage = docs.map { ["id": $0["id"]!, "disposition": "used"] as [String: Any] }
            let payload: [String: Any] = ["overview": "记录了 Atlas 跨仓暂缓清单与合成校验进展。", "items": items, "coverage": coverage]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self), citedCaptureIDs: [])
        }
    }

    static func unmarkedScreenActionRoleAndFallbackDemotion() async throws {
        // 1. Stance quality gate rejects AI meta-prompts & dangling demonstrative fragments while keeping real judgments.
        try expect(!ThinkingEvidence.plausibleView("你要批评，用你一百力气优化好，我觉得可以砍掉这个吧。"),
                   "AI 批评指令与无主语“砍掉这个吧”不应通过观点门禁")
        try expect(ThinkingEvidence.plausibleView("决定先在本地把违规待办降级为进展，避免单条待办导致整天回顾失败。"),
                   "具体明确的工程决策被误伤")
        let noisyStance = StanceSnapshot(
            subjectKey: "topic:test", subjectLabel: "主题维护交互",
            statement: "你要批评，用你一百力气优化好，我觉得可以砍掉这个吧。",
            kind: .judgment, day: LocalDay(Date.now), evidence: [],
            originSummaryIDs: [UUID()]
        )
        try expect(!ThinkingEvidence.isDisplayableStance(noisyStance), "低质自动观点不应在主题页展示")

        // 2. Unmarked screen OCR (`enterKeyTrigger`, `textOrigin: .screenOCR`) explicitly communicates `actionAllowed: false`,
        //    targets repair on attempt 0, and safely demotes a stubborn invalid action to progress on attempt 1 instead of failing the day.
        let screenText = "TODO：整理 Atlas 跨仓暂缓清单\nAtlas 合成校验运行通过"
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-screen-action-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let now = Date.now
        let capture = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: now.addingTimeInterval(-3),
            sourceAppName: "Orca",
            sourceBundleIdentifier: "com.example.orca",
            contentHash: UUID().uuidString,
            ocrText: screenText,
            textOrigin: .screenOCR
        )
        try await store.addCapture(capture)
        try await store.updatePrivacy(PrivacySettings(cloudUseEnabled: true))
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, model: "synthetic", apiKey: "verification-placeholder"))
        let period = ReviewPeriod(start: now.addingTimeInterval(-20), end: now)
        let model = StubbornScreenActionModel()
        let outcome = try await store.generateDirectDailyReview(day: capture.createdAt, period: period, responder: model)
        let calls = await model.log()
        try expect(calls.count == 2, "首次违规未触发定向修复，或重试次数超限")
        try expect(calls[0].context[0].ocrText.contains(#""actionAllowed":false"#),
                   "屏幕 OCR 原文未向模型明确传递 actionAllowed=false")
        try expect(calls[1].question.contains("整理 Atlas 跨仓暂缓清单") && calls[1].question.contains("actionAllowed=false"),
                   "二次修复指令未指出具体违规条目和 actionAllowed=false 原因")
        try expect(outcome.summary.todos.isEmpty && outcome.summary.items.count == 2,
                   "二次兜底未将屏幕 OCR 违规待办安全降级为进展，导致整天回顾丢失或误建待办")
        try expect(outcome.summary.items.allSatisfy { $0.knowledge?.cognitionHint?.stanceStatement == nil },
                   "低质 AI 指令残片仍写入了每日回顾的 stance 线索")
    }
}

