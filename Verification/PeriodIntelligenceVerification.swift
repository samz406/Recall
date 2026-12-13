import Foundation
import RecallKit

/// Production synthesis with deliberately poor model grouping, plus a separate, local-only
/// longitudinal fixture. No personal records, service calls or system credentials.
enum PeriodIntelligenceVerification {
    private struct Failure: LocalizedError { var errorDescription: String? }
    private static func check(_ pass: Bool, _ message: String) throws {
        if !pass { throw Failure(errorDescription: message) }
    }
    private static func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: .now))!
    }

    private actor Probe: LLMResponding {
        var instructions = ""
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            if request.question.contains("编辑级去重") { return LLMAnswer(content: "{}", citedCaptureIDs: []) }
            instructions = request.question
            let rows = try JSONDecoder().decode([Input].self, from: Data(request.context[0].ocrText.utf8))
            var items: [[String: Any]] = [], receipts: [[String: Any]] = []
            for row in rows {
                var section = "progress"
                if row.status == "pending" { section = "plans" }
                if row.title.contains("感悟") || row.status == "blocked" { section = "notes" }
                if row.status == "unknown" { section = "open" }
                items.append(["section": section, "title": row.title, "detail": row.detail,
                    "evidence": [["id": row.id, "quoteRef": "detail"]]])
                receipts.append(["id": row.id, "disposition": "used", "category": "work"])
            }
            let result: [String: Any] = ["overview": "本期重点：例行构建成功；故障已解决。", "items": items, "coverage": receipts]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self), citedCaptureIDs: [])
        }
        struct Input: Decodable { let id, title, detail, status: String }
    }

    @discardableResult
    private static func add(_ offset: Int, _ topic: String, _ title: String, _ detail: String, _ status: String,
                            to state: inout RecallState, speaker: String = "user") -> CaptureRecord {
        let at = day(offset).addingTimeInterval(3600)
        let record = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: at, sourceAppName: "Synthetic",
                                   contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
        let action = status == "pending"
        let entry = DailyMatterLedgerEntry(topic: topic, kind: .matter, status: status, section: action ? "actions" : "progress",
            title: title, detail: detail, ownedByUser: true,
            quotes: [.init(text: detail, sourceIDs: [record.id], speaker: speaker)], evidenceIDs: [record.id], occurredAt: at,
            category: "work", cognitionHint: DailyCognitionHint(concepts: ["反馈延迟"]))
        let knowledge = DailyItemKnowledge(topic: topic, kind: .matter, status: status, ownedByUser: true, quotes: [detail], category: "work")
        let item = DailySummaryItem(section: action ? .actions : .progress, title: title, detail: detail, evidenceIDs: [record.id], knowledge: knowledge)
        if let i = state.dailySummaries.firstIndex(where: { $0.day == day(offset) }) {
            state.dailySummaries[i].items.append(item)
            state.dailySummaries[i].ledger.append(entry)
            state.dailySummaries[i].sourceCaptureIDs.append(record.id)
        } else {
            var summary = DailySummary(day: day(offset), content: detail, sourceCaptureIDs: [record.id], todos: [],
                                       generationKind: .cloud, items: [item])
            summary.ledger = [entry]
            state.dailySummaries.append(summary)
        }
        state.captures.append(record)
        return record
    }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        _ = try await store.remember(MemoryDirective(content: "我的目标是改善语音合成质量", key: "goal:audio",
                                                     kind: .goal, scope: .global), now: day(-12))
        var state = await store.snapshot()
        state.privacy.cloudUseEnabled = true
        add(-6, "Aster 阅读", "实施语音合成质量优化", "我计划完成语音合成质量优化的实施工作。", "pending", to: &state)
        add(-5, "Aster 阅读", "阅读导航待实现", "我计划单独实施阅读导航并核对滚动位置。", "pending", to: &state)
        add(-4, "Aster 阅读", "语音合成质量优化已提交", "语音合成质量优化已提交，尚未发布到生产。", "completed", to: &state)
        add(-4, "Aster 阅读", "模拟器暂缓", "考虑到当前用途有限，我决定暂缓开发模拟器。", "pending", to: &state)
        add(-4, "Aster 阅读", "旧接口停用", "旧接口跟进事项手动标记完成，暂不继续处理。", "completed", to: &state)
        add(-4, "Aster 阅读", "网络接口状态检查", "本机执行了网络接口状态检查，暂无更多记录。", "completed", to: &state)
        add(-4, "Aster 阅读", "远端提交未确认", "本地有一份修订，缺少提交回执，尚未确认。", "unknown", to: &state)
        add(-4, "Aster 阅读", "旧版插件已取消", "我已取消该事项，暂时保留原版本的设置。", "cancelled", to: &state)
        add(-4, "Orbit 发布", "迁移任务受阻", "迁移依赖的资源尚未清理，当前发布受阻。", "blocked", to: &state)
        add(-4, "Orbit 发布", "输入控制感悟", "我重新理解了应该如何减少输入过程的干扰。", "completed", to: &state)
        add(-4, "Orbit 发布", "构建脚本已完成", "构建脚本已经完成，已交给同事进行核对。", "completed", to: &state)
        add(-4, "Orbit 发布", "构建脚本受阻", "构建脚本依赖未解除，已记录详细错误信息。", "blocked", to: &state)
        let weekly = ReviewPeriod(start: day(-7), end: day(0))
        let probe = Probe()
        let template = ReviewTemplate(kind: .personal)
        func generate(_ state: RecallState, _ period: ReviewPeriod) async throws -> WeeklyReport {
            let generated = try await PeriodReviewFromDaily().generate(in: state, period: period, template: template, responder: probe)
            return generated.draft.weeklyReport(period: period, template: template, scope: ReviewScope(), in: state)
        }
        let report = try await generate(state, weekly)
        try check(await probe.instructions.contains("周回顾："), "周回顾漏掉周期约束")
        let audio = report.items.first { $0.title.contains("合成质量") }
        try check(audio?.sourceIDs.count == 2 && audio?.interpretation?.proof == .committed && audio?.section == .progress,
                  "旧计划没有合并，或提交被夸大为发布")
        try check(report.items.filter { $0.section == .plans }.map(\.title) == ["阅读导航待实现"], "同主题独立功能被覆盖，或生成虚假待办")
        try check(report.items.contains { $0.interpretation?.state == .unconfirmed && $0.title.contains("远端") && $0.section == .notes },
                  "未知状态被当成待办")
        try check(report.items.contains { $0.interpretation?.movement == .contradicts && $0.sourceIDs.count == 2 }, "同日矛盾按随机顺序覆盖")
        try check(report.items.contains { $0.interpretation?.state == .deferred && $0.interpretation?.reason == "考虑到当前用途有限" }
                  && report.items.contains { $0.interpretation?.state == .cancelled }
                  && report.items.contains { $0.interpretation?.state == .closed }, "停止、暂缓与取消未区分")
        try check(report.markdown.contains("重要决定与取舍") && report.markdown.contains("我的认识变化")
                  && !report.markdown.contains("网络接口状态检查") && !report.overview.contains("本期重点")
                  && report.items.contains { $0.section == .open && $0.title.contains("迁移") }, "导语、分栏或操作噪音处理错误")
        state.memoryKnowledgeSettings.disabledClaimKeys = state.memoryKnowledge.claims.map(\.key)
        let without = try await generate(state, weekly)
        let baseline = without.items.first { $0.title.contains("合成质量") }?.interpretation?.priority ?? 0
        try check(audio?.interpretation?.priority == baseline + 25, "目标权重未生效或忽略了禁用设置")
        _ = try await generate(state, .init(start: day(-28), end: day(0)))
        try check(await probe.instructions.contains("月度或较长回顾"), "月度回顾漏掉跨周比较要求")
        let restored = try JSONDecoder().decode(WeeklyReport.self, from: JSONEncoder().encode(report))
        try check(restored.markdown == report.markdown, "重启后栏目变化")
        try await verifyBrief(report, in: state)
        try await verifyLens()
        print("PASS: feature evolution, competing statuses, decisions, goal ranking, time horizons, behavioral evidence and reversible feedback")
    }

    private static func verifyBrief(_ original: WeeklyReport, in snapshot: RecallState) async throws {
        guard let prototype = original.items.first(where: { $0.title.contains("合成质量") }),
              let thought = original.items.first(where: { $0.interpretation?.role == .reflection }),
              let blocked = original.items.first(where: { $0.section == .open }) else {
            throw Failure(errorDescription: "周回顾夹具没有准备好")
        }
        var report = original
        var rows = [thought, blocked]
        for index in 0..<50 {
            var item = prototype
            item.id = "sample-\(index)"
            let name = ["Atlas", "River", "Orchid", "North", "Summit"][index % 5]
            item.interpretation?.project = name
            item.reviewTopicID = nil
            item.title = index < 10 ? "\(name) 仓库同步与构建 \(index)" : "\(name) 第 \(index) 组声道输出完成"
            let body = "第 \(index) 组声道输出已提交，切换声道时保留当前播放位置，保留手动选择和错误恢复入口。已经对短音频、连续播放和中断重连分别进行了检查。尚未发布到生产。"
            item.narrative = ReviewNarrative(title: item.title, summary: body, evidenceIDs: item.featuredIDs)
            rows.append(item)
        }
        let favoredTopic = UUID()
        rows[2].reviewTopicID = favoredTopic
        report.items = rows
        report.digestTopicIDs = rows.map(\.id)
        var state = snapshot
        state.weeklyReports = [report]
        let brief = WeeklyBrief(report: report, in: state)
        let included = brief.groups.flatMap(\.rows)
        try check(included.count == 52 && Set(included.map(\.id)).count == 52 && brief.groups.count <= 7,
                  "主题聚合丢失详情或把同一产品拆成多组")
        try check((800...1200).contains(brief.markdown.count) && !brief.markdown.contains("仓库同步")
                  && brief.markdown.contains("尚未发布到生产") && brief.lines.contains { $0.kind == .thought },
                  "高密度周报超出预算、操作回执挤掉思考或遗漏关键限制")
        try check(brief.lines.filter { $0.kind == .question }.count == 1
                  && brief.lines.filter { $0.kind == .action }.flatMap(\.rows).count == 1,
                  "追问或行动建议未绑定有效事项")
        try check(report.readingMarkdown(in: state).contains(brief.markdown)
                  && report.readingMarkdown(in: state, full: true).contains("仓库同步"), "导出不能切换到完整周报")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        try await store.rateWeeklyItem(reportID: report.id, itemID: thought.id, rating: .incorrect)
        try await store.rateWeeklyItem(reportID: report.id, itemID: blocked.id, rating: .unimportant)
        try await store.rateWeeklyItem(reportID: report.id, itemID: "sample-0", rating: .important)
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let after = await reopened.snapshot()
        guard var revised = after.weeklyReports.first else { throw Failure(errorDescription: "未能恢复反馈") }
        let reranked = WeeklyBrief(report: revised, in: after)
        let ids = reranked.lines.flatMap(\.rows).map(\.id)
        try check(!ids.contains(thought.id) && !ids.contains(blocked.id) && ids.first == "sample-0"
                  && revised.items.count == 52, "重启后排序、判断纠错或原始材料保留失败")
        var next = report
        next.id = UUID()
        next.period = ReviewPeriod(start: day(0), end: day(7))
        next.items = Array(rows[12...13])
        next.items[1].reviewTopicID = favoredTopic
        next.digestTopicIDs = next.items.map(\.id)
        let beforeVote = WeeklyBrief(report: next, in: state)
        let afterVote = WeeklyBrief(report: next, in: after)
        try check(beforeVote.groups.first?.rows.first?.id == "sample-10" &&
                  afterVote.groups.first?.rows.first?.id == "sample-11", "同一主题的偏好未影响下一周")
        try await reopened.rateWeeklyItem(reportID: report.id, itemID: thought.id, rating: nil)
        let restored = await reopened.snapshot()
        try check(restored.weeklyReports.first?.weeklyRatings?[thought.id] == nil, "未能撤销重要性反馈")
        revised.editedMarkdown = "保留我的编辑"
        try check(!revised.usesWeeklyBrief && revised.readingMarkdown(in: after) == "保留我的编辑", "摘要覆盖了人工编辑")
        revised.invalidate()
        try check(revised.weeklyRatings == nil && WeeklyBrief(report: revised, in: after).groups.isEmpty,
                  "失效周报仍显示反馈或原来的依据")
    }

    private static func verifyLens() async throws {
        var state = RecallState()
        state.cognition.settings.enabled = true
        state.cognition.settings.weeklySignalLimit = 8
        let statement = "我更看重缩短反馈延迟，每次都应该先做小规模实验。"
        let record = add(-22, "实验方法", "实验方法原则", statement, "completed", to: &state)
        add(-15, "实验方法", "小规模实验", "我完成了缩短反馈延迟的小规模实验，记录了结果。", "completed", to: &state)
        add(-5, "实验方法", "小规模复测", "我又做了缩短反馈延迟的小规模实验，比较了前后差异。", "completed", to: &state)
        add(-6, "实验方法", "实验工具", "我完成了缩短反馈延迟的小规模实验工具的开发。", "completed", to: &state)
        add(-4, "实验方法", "预期实验", "我打算下次做了小规模实验再测量反馈延迟。", "pending", to: &state)
        add(-3, "实验方法", "未执行实验", "我没有执行缩短反馈延迟的小规模实验，保留了原来的流程。", "progressed", to: &state)
        add(-2, "课程设计", "课程反馈", "我记录了学员作业的反馈延迟，准备调整课程的节奏。", "completed", to: &state)
        add(-1, "实验方法", "助手执行", "我完成了缩短反馈延迟的小规模实验，并修改了验证流程。", "completed", to: &state, speaker: "assistant")
        let data: [String: Any] = ["captureID": record.id.uuidString, "fragment": 0, "quote": statement, "speaker": "user",
            "sourceVersion": CaptureUnderstandingEngine.sourceVersion(record, in: state),
            "recordedAt": record.createdAt.timeIntervalSinceReferenceDate]
        let evidence = try JSONDecoder().decode(MemoryEvidence.self, from: JSONSerialization.data(withJSONObject: data))
        state.cognition.stances = [StanceSnapshot(subjectKey: "experiment", subjectLabel: "实验方法", statement: statement,
                                                  kind: .principle, day: LocalDay(record.createdAt), evidence: [evidence])]
        let lens = PersonalReviewLens(in: state)
        try check(lens.profile.first?.isValue == true && lens.profile.first?.actions.count == 2
                  && lens.profile.first?.counterexamples.count == 1, "计划、助手回复或反例被误算作行为")
        try check(lens.practices.contains { $0.actions.count == 2 && $0.counterexamples.count == 1 }
                  && lens.insights.contains { $0.kind == .recurring && $0.body.contains("12 周") && $0.body.contains("4 周") },
                  "长期行为记录、反例或四周和十二周对照缺失")
        guard let card = lens.insights.first(where: { $0.kind == .connection }) else { throw Failure(errorDescription: "跨主题共同概念缺失") }
        try check(lens.insights.contains { $0.kind == .recurring } && lens.insights.contains { $0.kind == .practice }, "跨周或实践线索缺失")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        try await store.rateReviewInsight(card, vote: .inaccurate)
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        var saved = await reopened.snapshot()
        try check(PersonalReviewLens(in: saved).hidden.contains { $0.id == card.id }, "负反馈没有跨重启生效")
        saved.cognition.invalidateSources(Set(card.evidence.map(\.captureID)))
        try check(PersonalReviewLens(in: saved).hidden.isEmpty, "删除依据后仍保留反馈")
        try await reopened.rateReviewInsight(card, vote: .observe)
        try check(PersonalReviewLens(in: await reopened.snapshot()).insights.first?.vote == .observe, "反馈没有调整排序")
        state.captures.removeAll { $0.id == record.id }
        try check(PersonalReviewLens(in: state).profile.isEmpty, "删除来源后档案残留")
        state.cognition.settings.paused = true
        try check(PersonalReviewLens(in: state).insights.isEmpty, "暂停后仍生成观察")
    }
}
