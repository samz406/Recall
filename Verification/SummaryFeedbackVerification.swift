import Foundation
import RecallKit

/// Fabricated evidence only; exercises the persisted feedback -> revision -> future context contract.
enum SummaryFeedbackVerification {
    private struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }
    private static func check(_ value: @autoclosure () -> Bool, _ text: String) throws { if !value() { throw Failure(text: text) } }
    private struct Fixture {
        var store: FileMemoryStore
        let storage: RecallStorage
        let source: CaptureRecord
        let other: CaptureRecord
        let summary: DailySummary
        var config = LLMConfiguration(provider: .openAICompatible, apiKey: "verification-placeholder")
        let privacy = PrivacySettings(cloudUseEnabled: true)
    }
    private struct Responder: LLMResponding {
        let response: String
        var audit = true
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            if request.purpose == .summaryFeedbackAudit {
                return LLMAnswer(content: "{\"addressesFeedback\":\(audit),\"supported\":true,\"preservesOthers\":true,\"correctAttribution\":true,\"preservesTime\":true,\"rulesExplicit\":true}", citedCaptureIDs: [])
            }
            return LLMAnswer(content: response, citedCaptureIDs: [])
        }
    }
    private actor FutureResponder: LLMResponding {
        var purposes: [LLMRequestPurpose] = []
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            purposes.append(request.purpose)
            if request.purpose == .summaryFeedbackAudit { return LLMAnswer(content: "{\"accepted\":true}", citedCaptureIDs: []) }
            return LLMAnswer(content: "{\"progress\":[{\"title\":\"Atlas 导出修复只完成联调\",\"detail\":\"当前尚未上线，需要保留状态边界。\",\"evidenceIndices\":[1]}],\"actions\":[],\"insights\":[]}", citedCaptureIDs: [])
        }
    }
    private static func fixture() async throws -> Fixture {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-feedback-" + UUID().uuidString))
        let store = try verificationStore(storage: storage)
        let source = CaptureRecord(eventTemplate: .workCheckpoint, sourceAppName: "测试聊天", sourceBundleIdentifier: "example.chat",
            contentHash: "feedback-fixture-a", ocrText: "[聊天·自己] Atlas 导出修复已完成上线。\n[聊天·对方] 明天核对分页边界。")
        let other = CaptureRecord(eventTemplate: .workCheckpoint, sourceAppName: "测试笔记", sourceBundleIdentifier: "example.notes",
            contentHash: "feedback-fixture-b", ocrText: "[聊天·自己] Atlas 发票下载通过空值测试。")
        let items = [DailySummaryItem(section: .progress, title: "Atlas 导出修复已上线", detail: "导出修复完成。", evidenceIDs: [source.id]),
                     DailySummaryItem(section: .progress, title: "发票下载通过空值测试", evidenceIDs: [other.id])]
        let summary = DailySummary(day: .now, content: DailySummaryItemParser.markdown(from: items), sourceCaptureIDs: [source.id, other.id], todos: [], generationKind: .cloud, items: items)
        var result = Fixture(store: store, storage: storage, source: source, other: other, summary: summary)
        try await store.addCapture(source); try await store.addCapture(other)
        try await store.updatePrivacy(result.privacy); try await store.updateLLMConfiguration(result.config)
        result.config = await store.snapshot().llmConfiguration
        try await store.upsertDailySummary(summary)
        return result
    }
    private static func response(_ f: Fixture, diagnosis: String = "expression", title: String = "Atlas 导出修复完成", corrections: [[String: Any]] = [], rules: [[String: Any]] = [], remove: Bool = false) throws -> String {
        let change: [String: Any] = ["itemID": f.summary.items[0].id.uuidString, "remove": remove, "title": title,
                                    "detail": "目前只完成联调，尚未上线。", "section": "progress", "sourceIDs": [f.source.id.uuidString]]
        let json: [String: Any] = ["diagnosis": diagnosis, "message": "已核对并调整导出修复的表述。", "changes": [change], "corrections": corrections, "rules": rules]
        return String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }
    private static func submit(_ f: Fixture, text: String) async throws -> SummaryFeedback {
        _ = try await f.store.submitSummaryFeedback(target: .daily(f.summary, item: f.summary.items[0]), text: text)
        guard let job = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取反馈任务") }
        return job
    }
    private static func apply(_ f: Fixture, job: SummaryFeedback, response: String) async throws {
        let state = await f.store.snapshot()
        let plan = try await SummaryFeedbackEngine().resolve(job, in: state, responder: Responder(response: response))
        try await f.store.finishSummaryFeedback(job, plan: plan, configuration: f.config, privacy: f.privacy)
    }
    static func run() async throws {
        try await persistenceAndRecovery()
        try await repairAndUndo()
        try await exactCorrection()
        try await scopedRules()
        try await rejectionAndRaces()
        try await deletionAndPause()
        try await periodRepair()
        try await largePeriodFeedbackAndPreLocation()
        try await supplementAndUndo()
        try await correctionChain()
        print("PASS: feedback covers durable queue, bounded patches, exact facts, scoped learning, audit rejection, concurrency, pause, deletion, large-report pre-location and undo")
    }
    private static func persistenceAndRecovery() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let first = try await f.store.submitSummaryFeedback(target: .daily(f.summary), text: "结果应当放在前面。")
        let duplicate = try await f.store.submitSummaryFeedback(target: .daily(f.summary), text: "结果应当放在前面。")
        try check(first.id == duplicate.id, "重复提交生成了两个任务")
        _ = try await f.store.claimSummaryFeedback(modelAvailable: true)
        let reopened = try verificationStore(storage: f.storage)
        try await reopened.recoverSummaryFeedbackJobs()
        let snapshot = await reopened.snapshot()
        try check(snapshot.summaryFeedback.count == 1 && snapshot.summaryFeedback[0].state == .queued && snapshot.summaryFeedback[0].lease == nil, "重启丢失任务或保留死锁租约")
        let data = try JSONEncoder().encode(RecallState())
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "summaryFeedback"); json.removeValue(forKey: "summaryFeedbackSettings")
        let legacy = try JSONDecoder().decode(RecallState.self, from: JSONSerialization.data(withJSONObject: json))
        try check(legacy.summaryFeedback.isEmpty && legacy.summaryFeedbackSettings.processingEnabled, "旧状态不能安全迁移")
    }
    private static func repairAndUndo() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let job = try await submit(f, text: "这条请改成联调完成，暂未上线。")
        try await apply(f, job: job, response: response(f))
        let after = await f.store.snapshot()
        let revised = after.dailySummaries.first { $0.id == f.summary.id }
        try check(revised?.items[0].title == "Atlas 导出修复完成" && revised?.items.contains(f.summary.items[1]) == true, "局部修订误改其他事项")
        try check(revised?.versions?.first?.items == f.summary.items && after.captures.contains(f.source), "修订没有保留原版本或篡改原始采集")
        try await f.store.withdrawSummaryFeedback(job.id)
        let restored = await f.store.snapshot()
        try check(restored.dailySummaries.first?.items == f.summary.items && restored.summaryFeedback[0].state == .withdrawn, "撤销未恢复原内容")
    }
    private static func exactCorrection() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let job = try await submit(f, text: "原记录第一句识别错了，我说的是只完成联调，尚未上线。")
        let corrections: [[String: Any]] = [["sourceID": f.source.id.uuidString, "originalQuote": "[聊天·自己] Atlas 导出修复已完成上线。", "correctedQuote": "[聊天·自己] Atlas 导出修复只完成联调，尚未上线。"]]
        try await apply(f, job: job, response: response(f, diagnosis: "facts", corrections: corrections))
        let state = await f.store.snapshot()
        let adjusted = state.correctedForAnalysis().captures.first { $0.id == f.source.id }
        try check(state.captures.contains(f.source) && adjusted?.ocrText.contains("只完成联调，尚未上线") == true && adjusted?.ocrText.contains("[聊天·对方] 明天核对分页边界。") == true, "片段纠错改了原图文字或吞掉邻近消息")
        try check(SummaryFeedbackLearning.correctionID(for: f.source.id, quote: "Atlas 导出修复只完成联调，尚未上线。", in: state) == job.id, "用户更正缺少独立来源标识")
        let safe = state.correctedForAnalysis()
        let instructions = SummaryFeedbackLearning.context(in: safe, kind: .daily)
        try check(instructions.contains("只完成联调"), "分析投影丢失了历史纠错要求，后续回顾可能重复犯错")
        let responder = FutureResponder()
        let next = try await DailySummaryGenerator().generate(day: f.summary.day, from: safe.captures,
            feedbackInstructions: instructions, responder: responder)
        let purposes = await responder.purposes
        try check(next.content.contains("只完成联调") && purposes.contains(.summaryFeedbackAudit), "后续每日回顾没有生成后核验反馈要求")
        let reloaded = try verificationStore(storage: f.storage)
        let reloadedState = await reloaded.snapshot()
        try check(reloadedState.correctedForAnalysis().captures.first { $0.id == f.source.id }?.ocrText == adjusted?.ocrText, "重启丢失事实纠错")
    }
    private static func scopedRules() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let job = try await submit(f, text: "以后每日回顾先写结果。")
        let rules: [[String: Any]] = [["kind": "outcomesFirst", "quote": "以后每日回顾先写结果", "allReviews": true]]
        try await apply(f, job: job, response: response(f, rules: rules))
        let state = await f.store.snapshot()
        try check(SummaryFeedbackLearning.context(in: state, kind: .daily).contains("先写具体结果"), "后续每日回顾没有读取偏好")
        try check(SummaryFeedbackLearning.context(in: state, kind: .period, templateID: "work").isEmpty, "单个回顾偏好泄漏至工作周报")
        let ruleID = state.summaryFeedback[0].resolution!.rules[0].id
        try await f.store.disableSummaryRule(feedbackID: job.id, ruleID: ruleID)
        let disabled = await f.store.snapshot()
        try check(SummaryFeedbackLearning.rules(in: disabled, kind: .daily).isEmpty, "停用后仍在应用规则")
    }
    private static func rejectionAndRaces() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let job = try await submit(f, text: "请改成联调完成。")
        let state = await f.store.snapshot()
        do {
            _ = try await SummaryFeedbackEngine().resolve(job, in: state, responder: Responder(response: response(f), audit: false))
            throw Failure(text: "错误接受独立核验否决的修订")
        } catch is SummaryFeedbackError {}
        do {
            let rules: [[String: Any]] = [["kind": "concise", "quote": "请改成联调完成", "allReviews": false]]
            _ = try await SummaryFeedbackEngine().resolve(job, in: state, responder: Responder(response: response(f, rules: rules)))
            throw Failure(text: "一次反馈自动升级为永久偏好")
        } catch is SummaryFeedbackError {}
        let plan = try await SummaryFeedbackEngine().resolve(job, in: state, responder: Responder(response: response(f)))
        var changed = f.summary; changed.items[0].title = "用户已经手动修改标题"
        try await f.store.upsertDailySummary(changed)
        do {
            try await f.store.finishSummaryFeedback(job, plan: plan, configuration: f.config, privacy: f.privacy)
            throw Failure(text: "过期反馈覆盖了新版本")
        } catch is SummaryFeedbackError {}
    }
    private static func deletionAndPause() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let job = try await submit(f, text: "请修改这句的结果。")
        var settings = SummaryFeedbackSettings(); settings.processingEnabled = false
        try await f.store.updateSummaryFeedbackSettings(settings)
        do { try await f.store.validateSummaryFeedbackJob(job, configuration: f.config, privacy: f.privacy); throw Failure(text: "暂停后仍允许模型请求") }
        catch is SummaryFeedbackError {}
        _ = try await f.store.moveCapturesToRecentlyDeleted(ids: [f.source.id], reason: .noLongerNeeded, suppressSimilar: false)
        let state = await f.store.snapshot()
        try check(state.summaryFeedback.isEmpty, "删除来源后残留反馈文字、快照或规则")
    }
    private static func correctionChain() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let first = try await submit(f, text: "识别错了，我说的只完成联调，尚未上线。")
        let a = "[聊天·自己] Atlas 导出修复只完成联调，尚未上线。"
        let corrections: [[String: Any]] = [["sourceID": f.source.id.uuidString, "originalQuote": "[聊天·自己] Atlas 导出修复已完成上线。", "correctedQuote": a]]
        try await apply(f, job: first, response: response(f, diagnosis: "facts", corrections: corrections))
        let state = await f.store.snapshot()
        let current = state.dailySummaries.first { $0.id == f.summary.id }!
        _ = try await f.store.submitSummaryFeedback(target: .daily(current, item: current.items[0]), text: "再纠正一下：是完成开发，尚未联调，也没有上线。")
        guard let second = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "连续更正未进入队列") }
        let correction: [[String: Any]] = [["sourceID": f.source.id.uuidString, "originalQuote": a, "correctedQuote": "[聊天·自己] Atlas 导出修复完成开发，尚未联调和上线。"]]
        let json: [String: Any] = ["diagnosis": "facts", "message": "已更正开发状态。", "corrections": correction, "rules": [],
            "changes": [["itemID": current.items[0].id.uuidString, "remove": false, "title": "Atlas 导出修复完成开发", "detail": "尚未进行联调和上线。", "section": "progress", "sourceIDs": [f.source.id.uuidString]]]]
        try await apply(f, job: second, response: String(decoding: JSONSerialization.data(withJSONObject: json), as: UTF8.self))
        let twice = await f.store.snapshot()
        try check(twice.correctedForAnalysis().captures.first { $0.id == f.source.id }?.ocrText.contains("尚未联调和上线") == true,
                  "第二次纠正不能应用在已更正的分析片段上")
        try await f.store.withdrawSummaryFeedback(first.id)
        let undone = await f.store.snapshot()
        try check(undone.summaryFeedback.allSatisfy { $0.state == .withdrawn } && undone.correctedForAnalysis().captures.first { $0.id == f.source.id }?.ocrText == f.source.ocrText,
                  "撤销前置更正后残留依赖它的错误事实")
    }
    private static func supplementAndUndo() async throws {
        let f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let text = "漏了一件事，我今天完成了 Atlas 订单接口的分页修复。"
        _ = try await f.store.submitSummaryFeedback(target: .daily(f.summary), text: text)
        guard let job = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取补记反馈") }
        let formatter = DateFormatter(); formatter.calendar = job.target.period.calendar
        formatter.timeZone = formatter.calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
        let json: [String: Any] = ["diagnosis": "omission", "message": "已保存用户补记并补入回顾。", "corrections": [], "rules": [],
            "supplement": ["title": "Atlas 订单接口分页修复", "detail": "Atlas 订单接口的分页问题已经完成修复。", "status": "completed", "quote": "我今天完成了 Atlas 订单接口的分页修复", "occurredOn": formatter.string(from: job.createdAt)],
            "changes": [["itemID": NSNull(), "remove": false, "title": "Atlas 订单接口分页修复完成", "detail": "用户补充：订单接口的分页问题已完成修复。", "section": "progress", "sourceIDs": [job.id.uuidString]]]]
        try await apply(f, job: job, response: String(decoding: JSONSerialization.data(withJSONObject: json), as: UTF8.self))
        let state = await f.store.snapshot()
        try check(state.captures.first { $0.id == job.id }?.sourceAppName == "用户反馈补记" && state.dailySummaries.first?.items.count == 3,
                  "明确补充没有保存为独立用户来源或没有加入总结")
        try await f.store.withdrawSummaryFeedback(job.id)
        let undone = await f.store.snapshot()
        try check(!undone.captures.contains { $0.id == job.id } && undone.dailySummaries.first?.items == f.summary.items,
                  "撤销补记留下了虚构的截图来源或没有恢复回顾")
    }
    private static func periodRepair() async throws {
        var f = try await fixture(); defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let source = try ManualMatterNote(title: "Atlas 发布流程改版", detail: "发布流程的步骤导航已通过验收。", status: .completed, eventAt: Date.now.addingTimeInterval(-60), reviewCategory: .work).capture()
        try await f.store.addCapture(source)
        let state = await f.store.snapshot()
        let period = ReviewPeriod(start: Calendar.current.startOfDay(for: .now), end: Date.now)
        let report = try await WeeklyReviewEngine().generate(in: state, period: period, template: ReviewTemplate(kind: .work))
        let saved = try await f.store.commitWeeklyReport(report)
        let reopened = try verificationStore(storage: f.storage)
        let reopenedState = await reopened.snapshot()
        try check(SummaryFeedbackLearning.targetIsCurrent(.period(saved), in: reopenedState), "重启重排来源字典后回顾版本指纹发生变化")
        guard let persistedBefore = reopenedState.weeklyReports.first(where: { $0.id == saved.id }) else { throw Failure(text: "重启丢失周报") }
        // This simulates a restart. Continue through the new store instead of leaving the
        // pre-restart writer active, which must now be rejected by archive conflict protection.
        f.store = reopened
        guard let row = saved.digestRows.first else { throw Failure(text: "测试缺少周报条目") }
        _ = try await f.store.submitSummaryFeedback(target: .period(saved, item: row.item), text: "标题请明确写发布流程的步骤导航。")
        guard let job = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取周报反馈") }
        let json: [String: Any] = ["diagnosis": "expression", "message": "标题已调整。", "corrections": [], "rules": [],
            "changes": [["itemID": row.id, "remove": false, "title": "发布流程的步骤导航完成验收", "detail": "发布流程的步骤导航调整已经通过验收。", "section": row.item.section.rawValue, "sourceIDs": row.item.sourceIDs.map(\.uuidString)]]]
        let response = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        try await apply(f, job: job, response: response)
        let after = await f.store.snapshot()
        try check(after.weeklyReports.first?.digestRows.contains { $0.title == "发布流程的步骤导航完成验收" } == true && after.summaryFeedback[0].weeklyBefore?.items.count == 1,
                  "周期回顾没有应用修订，或把整周材料复制到每条反馈中")
        try await f.store.withdrawSummaryFeedback(job.id)
        let undone = await f.store.snapshot()
        // The on-disk format keeps seconds. Compare the persisted version seen after restart,
        // rather than the pre-restart Date values that still contain fractional seconds.
        try check(undone.weeklyReports.first?.items == persistedBefore.items && undone.weeklyReports.first?.digestTopicIDs == persistedBefore.digestTopicIDs,
                  "增量撤销没有恢复周报原条目、顺序与精选范围")
    }

    private actor InspectingFeedbackResponder: LLMResponding {
        var calls: [(purpose: LLMRequestPurpose, contextIDs: [UUID])] = []
        let locateJSON: String
        let resolveJSON: String
        init(locateJSON: String = "{\"itemIDs\":[],\"searchTerms\":[],\"ruleOnly\":false}", resolveJSON: String) {
            self.locateJSON = locateJSON
            self.resolveJSON = resolveJSON
        }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            calls.append((request.purpose, request.context.map(\.id)))
            switch request.purpose {
            case .summaryFeedbackLocate:
                return LLMAnswer(content: locateJSON, citedCaptureIDs: [])
            case .summaryFeedbackAudit:
                return LLMAnswer(content: "{\"addressesFeedback\":true,\"supported\":true,\"preservesOthers\":true,\"correctAttribution\":true,\"preservesTime\":true,\"rulesExplicit\":true}", citedCaptureIDs: [])
            default:
                return LLMAnswer(content: resolveJSON, citedCaptureIDs: [])
            }
        }
    }

    private static func largePeriodFeedbackAndPreLocation() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let now = Date.now
        let start = Calendar.current.startOfDay(for: now)
        let period = ReviewPeriod(start: start, end: now)
        var captures: [CaptureRecord] = []
        var items: [ReviewItem] = []
        for i in 1...26 {
            let title = i == 24 ? "515976 Z舱规则统一" : (i == 25 ? "星云财务对账脚本改造" : "日常迭代事项 \(i)")
            let text = "事项 \(i)：\(title)，当前状态待确认。"
            let capture = CaptureRecord(
                eventTemplate: .workCheckpoint,
                createdAt: now.addingTimeInterval(Double(-i * 30)),
                sourceAppName: "测试记录",
                sourceBundleIdentifier: "example.work",
                contentHash: "large-period-\(i)",
                ocrText: text
            )
            try await f.store.addCapture(capture)
            captures.append(capture)
            let excerpt = ReviewExcerpt(id: UUID(), date: capture.createdAt, text: text, status: .progressed, sourceIDs: [capture.id])
            items.append(ReviewItem(
                id: "topic:large-\(i)",
                title: title,
                category: .work,
                section: .progress,
                previous: nil,
                excerpts: [excerpt],
                featuredIDs: [excerpt.id],
                nextAction: nil,
                nextActionSourceIDs: [],
                narrative: ReviewNarrative(title: title, summary: "已完成基础梳理，当前仍在核对细节与交付结果。", evidenceIDs: [excerpt.id])
            ))
        }
        let stateBeforeCommit = await f.store.snapshot()
        let versions = Dictionary(uniqueKeysWithValues: captures.compactMap { c in
            WeeklyReviewEngine.sourceVersion(id: c.id, state: stateBeforeCommit).map { (c.id, $0) }
        })
        var report = try await WeeklyReviewEngine().generate(in: stateBeforeCommit, period: period, template: ReviewTemplate(kind: .personal))
        report.items = items
        report.digestTopicIDs = items.map(\.id)
        report.sourceVersions = versions
        report.modelAssisted = true
        report.dailySynthesisVersion = 2
        let saved = try await f.store.commitWeeklyReport(report)
        try check(saved.digestRows.count == 26, "大周报构造未达到 26 条，实际 \(saved.digestRows.count)")

        // 1. Validation errors distinguish bad text from model-result invalidity.
        do {
            _ = try await f.store.submitSummaryFeedback(target: .period(saved), text: "短")
            throw Failure(text: "过短反馈未被拦截")
        } catch let error as SummaryFeedbackError {
            if case .invalidText = error {} else { throw Failure(text: "过短反馈抛出了错误类型 \(error)") }
        }

        // 2. Direct keyword match on item #25 (>20 items): submits cleanly, skips pre-location, only sends matched source.
        let target25 = items[24]
        let source25 = captures[24]
        let entryDirect = try await f.store.submitSummaryFeedback(target: .period(saved), text: "星云财务对账脚本改造其实已经全量验收通过。")
        try check(entryDirect.sourceVersions.isEmpty, "大篇幅整篇反馈提交时不应全量快照所有无关来源")
        guard let jobDirect = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取大周报反馈") }
        let directJSON: [String: Any] = [
            "diagnosis": "expression", "message": "已更新对账脚本验收状态。", "corrections": [], "rules": [],
            "changes": [["itemID": target25.id, "remove": false, "title": "星云财务对账脚本完成验收",
                         "detail": "星云财务对账脚本改造已全量验收通过并交付。", "section": "progress", "sourceIDs": [source25.id.uuidString]]]
        ]
        let directResponder = InspectingFeedbackResponder(resolveJSON: String(decoding: try JSONSerialization.data(withJSONObject: directJSON), as: UTF8.self))
        let directPlan = try await SummaryFeedbackEngine().resolve(jobDirect, in: await f.store.snapshot(), responder: directResponder)
        let directCalls = await directResponder.calls
        try check(!directCalls.contains(where: { $0.purpose == .summaryFeedbackLocate }), "本地高置信命中时不应多发预定位请求")
        let directResolveCall = directCalls.first { $0.purpose == .summaryFeedback }
        try check(directResolveCall?.contextIDs.contains(source25.id) == true && (directResolveCall?.contextIDs.count ?? 99) <= 4,
                  "大周报反馈未精准携带目标条目来源或发送了过多无关来源")
        try await f.store.finishSummaryFeedback(jobDirect, plan: directPlan, configuration: f.config, privacy: f.privacy)
        let afterDirect = await f.store.snapshot()
        try check(afterDirect.weeklyReports.first?.digestRows.contains { $0.title == "星云财务对账脚本完成验收" } == true, "大周报局部修订未生效")
        try check(afterDirect.summaryFeedback.first { $0.id == jobDirect.id }?.target.items.count == 1, "大周报应用后未裁剪无关条目快照")
        try await f.store.withdrawSummaryFeedback(jobDirect.id)

        // 3. Semantic paraphrase without literal overlap triggers Plan B directory pre-location (zero OCR), then fetches only located item #24.
        let reloadedReport = (await f.store.snapshot()).weeklyReports.first { $0.id == saved.id }!
        let target24 = items[23]
        let source24 = captures[23]
        _ = try await f.store.submitSummaryFeedback(target: .period(reloadedReport), text: "把买票改签那条改一下，分支其实已经推上去了。")
        guard let jobLocate = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取预定位反馈") }
        let locatePayload = String(decoding: try JSONSerialization.data(withJSONObject: ["itemIDs": [target24.id], "searchTerms": [], "ruleOnly": false]), as: UTF8.self)
        let locateResolveJSON: [String: Any] = [
            "diagnosis": "expression", "message": "已更新改签规则推送状态。", "corrections": [], "rules": [],
            "changes": [["itemID": target24.id, "remove": false, "title": "515976 Z舱规则统一已推送",
                         "detail": "515976 Z舱规则统一的相关分支已确认推送完成。", "section": "progress", "sourceIDs": [source24.id.uuidString]]]
        ]
        let locateResponder = InspectingFeedbackResponder(locateJSON: locatePayload, resolveJSON: String(decoding: try JSONSerialization.data(withJSONObject: locateResolveJSON), as: UTF8.self))
        let locatePlan = try await SummaryFeedbackEngine().resolve(jobLocate, in: await f.store.snapshot(), responder: locateResponder)
        let locateCalls = await locateResponder.calls
        guard let locateCall = locateCalls.first(where: { $0.purpose == .summaryFeedbackLocate }) else { throw Failure(text: "大周报无关键词命中时未触发目录预定位") }
        try check(locateCall.contextIDs.isEmpty, "目录预定位请求不应携带任何原始 OCR 证据")
        let locateResolveCall = locateCalls.first { $0.purpose == .summaryFeedback }
        try check(locateResolveCall?.contextIDs.contains(source24.id) == true && (locateResolveCall?.contextIDs.count ?? 99) == 2,
                  "预定位后应仅发送命中条目的最小化来源与反馈本身")
        try await f.store.finishSummaryFeedback(jobLocate, plan: locatePlan, configuration: f.config, privacy: f.privacy)
        let afterLocate = await f.store.snapshot()
        try check(afterLocate.weeklyReports.first?.digestRows.contains { $0.title == "515976 Z舱规则统一已推送" } == true, "预定位修订未写入周报")

        // 4. Pure global style preference on large report sends ZERO OCR captures.
        let latestReport = afterLocate.weeklyReports.first { $0.id == saved.id }!
        _ = try await f.store.submitSummaryFeedback(target: .period(latestReport), text: "以后周报都先写结果，表达尽量简洁。")
        guard let jobRule = try await f.store.claimSummaryFeedback(modelAvailable: true) else { throw Failure(text: "未领取全局偏好反馈") }
        let ruleLocatePayload = "{\"itemIDs\":[],\"searchTerms\":[],\"ruleOnly\":true}"
        let ruleResolveJSON: [String: Any] = [
            "diagnosis": "expression", "message": "已记住后续周报先写结果。", "changes": [], "corrections": [],
            "rules": [["kind": "outcomesFirst", "quote": "以后周报都先写结果", "allReviews": false]]
        ]
        let ruleResponder = InspectingFeedbackResponder(locateJSON: ruleLocatePayload, resolveJSON: String(decoding: try JSONSerialization.data(withJSONObject: ruleResolveJSON), as: UTF8.self))
        let rulePlan = try await SummaryFeedbackEngine().resolve(jobRule, in: await f.store.snapshot(), responder: ruleResponder)
        let ruleCalls = await ruleResponder.calls
        try check(ruleCalls.first(where: { $0.purpose == .summaryFeedback })?.contextIDs == [jobRule.id], "纯全局偏好反馈不应上传任何截图原文")
        try await f.store.finishSummaryFeedback(jobRule, plan: rulePlan, configuration: f.config, privacy: f.privacy)
        let afterRule = await f.store.snapshot()
        try check(SummaryFeedbackLearning.rules(in: afterRule, kind: .period, templateID: latestReport.template.id).contains { $0.kind == .outcomesFirst },
                  "大周报提交的长期偏好未生效")

        // 5. Deleting a capture referenced by a pending large whole-report feedback purges the pending feedback cleanly.
        let pendingReport = afterRule.weeklyReports.first { $0.id == saved.id }!
        let pending = try await f.store.submitSummaryFeedback(target: .period(pendingReport), text: "请核对一下整周的进展措辞。")
        _ = try await f.store.moveCapturesToRecentlyDeleted(ids: [captures[0].id], reason: .noLongerNeeded, suppressSimilar: false)
        let afterDelete = await f.store.snapshot()
        try check(!afterDelete.summaryFeedback.contains { $0.id == pending.id }, "删除来源后大周报待处理反馈快照未被清理")
    }
}
