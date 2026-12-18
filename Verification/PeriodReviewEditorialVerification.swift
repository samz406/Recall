import Foundation
import RecallKit

/// Synthetic weekly-review fixtures for the editorial pass: unresolved problems stay open, the headline
/// leads with delivered work, and a stale "unconfirmed" snapshot never sits beside a later result.
/// No personal records, service calls or system credentials.
enum PeriodReviewEditorialVerification {
    private struct Failure: LocalizedError { var errorDescription: String? }
    private static func check(_ pass: Bool, _ message: String) throws {
        if !pass { throw Failure(errorDescription: message) }
    }
    private static func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: .now))!
    }

    /// Sections follow the row status, except that a detail marked as an old snapshot is a progress line.
    private actor Probe: LLMResponding {
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            if request.question.contains("编辑级去重") { return LLMAnswer(content: "{}", citedCaptureIDs: []) }
            let rows = try JSONDecoder().decode([Input].self, from: Data(request.context[0].ocrText.utf8))
            var items: [[String: Any]] = [], receipts: [[String: Any]] = []
            for row in rows {
                var section = "progress"
                if row.status == "pending" { section = "plans" }
                if row.status == "unknown" { section = "open" }
                if row.detail.contains("旧快照") { section = "progress" }
                var item: [String: Any] = ["section": section, "title": row.title, "detail": row.detail,
                    "evidence": [["id": row.id, "quoteRef": "detail"]]]
                // The model flags the pending check itself; the prose carries no acceptance wording.
                if row.title.contains("圆角") { item["acceptancePending"] = true }
                items.append(item)
                receipts.append(["id": row.id, "disposition": "used", "category": "work"])
            }
            // A semicolon in the overview makes the local editorial pass rewrite it.
            let result: [String: Any] = ["overview": "本期重点：甲；乙。", "items": items, "coverage": receipts]
            return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self), citedCaptureIDs: [])
        }
        struct Input: Decodable { let id, title, detail, status: String }
    }

    private static func add(_ offset: Int, _ topic: String, _ title: String, _ detail: String, _ status: String,
                            to state: inout RecallState) {
        let at = day(offset).addingTimeInterval(3600)
        let record = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: at, sourceAppName: "Synthetic",
                                   contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
        let entry = DailyMatterLedgerEntry(topic: topic, kind: .matter, status: status, section: "progress",
            title: title, detail: detail, ownedByUser: true,
            quotes: [.init(text: detail, sourceIDs: [record.id], speaker: "user")], evidenceIDs: [record.id], occurredAt: at,
            category: "work", cognitionHint: DailyCognitionHint(concepts: []))
        let knowledge = DailyItemKnowledge(topic: topic, kind: .matter, status: status, ownedByUser: true, quotes: [detail], category: "work")
        let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [record.id], knowledge: knowledge)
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
    }

    /// The daily page splits blocked progress into its own group without changing what is stored.
    private static func verifyUnresolvedSplit() throws {
        func item(_ section: DailySummarySection, _ title: String, _ status: String?) -> DailySummaryItem {
            var knowledge: DailyItemKnowledge?
            if let status { knowledge = DailyItemKnowledge(topic: title, kind: .matter, status: status, ownedByUser: true, quotes: [title], category: "work") }
            return DailySummaryItem(section: section, title: title, detail: "用于拆分验证的合成条目。", evidenceIDs: [UUID()], knowledge: knowledge)
        }
        let done = item(.progress, "已完成的事", "completed")
        let blocked = item(.progress, "受阻的事", "blocked")
        let legacy = item(.progress, "没有结构化状态的旧条目", nil)
        let action = item(.actions, "受阻状态的待办", "blocked")
        let headline = item(.headline, "旧版头条里受阻的事", "blocked")
        let split = DailyReviewPresentation.splittingUnresolved([done, blocked, legacy, action, headline])
        try check(split.unresolved.map(\.title) == ["受阻的事", "旧版头条里受阻的事"], "受阻的进展没有拆到“尚未解决”，或误拆了待办")
        try check(split.progress.map(\.title) == ["已完成的事", "没有结构化状态的旧条目", "受阻状态的待办"],
                  "拆分改变了其余条目的顺序或把旧条目误判为未解决")
        try check(blocked.section == .progress && DailyReviewPresentation.isUnresolved(blocked), "拆分不应改动存储的栏目")
    }

    /// A manual "done" is a status overlay: the page, the unresolved group and the weekly review agree, it
    /// can be taken back, and it never queues the day for regeneration.
    private static func verifyManualCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        var draft = await store.snapshot()
        add(-1, "网关巡检", "网关巡检持续失败", "巡检任务持续失败，尚无修复结果。", "blocked", to: &draft)
        add(-1, "反馈学习", "赞踩接入反馈学习链路", "赞踩已接入来源重排。", "inProgress", to: &draft)
        for capture in draft.captures { try await store.addCapture(capture) }
        try await store.upsertDailySummary(draft.dailySummaries[0])
        let state = await store.snapshot()
        let summary = state.dailySummaries[0]
        let items = DailyReviewPresentation.items(in: summary, state: state)
        let blocked = items.first { $0.title.contains("网关") }!
        let running = items.first { $0.title.contains("赞踩") }!

        try check(DailyReviewPresentation.effectiveStatus(of: blocked, in: state) == "blocked", "没有人工标记时状态被改动")
        try check(DailyReviewPresentation.splittingUnresolved(items).unresolved.count == 1, "受阻条目没有进入未解决分组")

        let attemptedBefore = state.hasAttemptedDailyReview(on: summary.day)
        try await store.saveMatterCorrection(MatterCorrection(evidenceIDs: blocked.evidenceIDs, kind: .completed))
        let after = await store.snapshot()
        let shown = DailyReviewPresentation.items(in: after.dailySummaries[0], state: after)
        let resolved = shown.map { DailyReviewPresentation.resolvingStatus($0, in: after) }
        try check(resolved.first { $0.title.contains("网关") }?.knowledge?.status == "completed", "标记完成后状态没有变化")
        try check(resolved.first { $0.title.contains("赞踩") }?.knowledge?.status == "inProgress", "标记一条影响了其他条目")
        try check(DailyReviewPresentation.splittingUnresolved(resolved).unresolved.isEmpty, "标记完成后仍留在未解决分组")
        try check(after.dailySummaries[0].items.first { $0.title.contains("网关") }?.knowledge?.status == "blocked",
                  "标记完成不应改写已保存的回顾")
        try check(after.hasAttemptedDailyReview(on: summary.day) == attemptedBefore, "标记完成不应改变当天回顾的生成记录")

        let manual = DailyReviewPresentation.manualCompletions(for: blocked, in: after)
        try check(manual.count == 1 && DailyReviewPresentation.manualCompletions(for: running, in: after).isEmpty,
                  "人工完成记录没有按来源准确定位")
        for correction in manual { try await store.removeMatterCorrection(id: correction.id) }
        let undone = await store.snapshot()
        try check(DailyReviewPresentation.effectiveStatus(of: blocked, in: undone) == "blocked"
                  && DailyReviewPresentation.splittingUnresolved(
                    DailyReviewPresentation.items(in: undone.dailySummaries[0], state: undone)).unresolved.count == 1,
                  "改回未完成后状态没有恢复")
    }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        var state = await store.snapshot()
        state.privacy.cloudUseEnabled = true

        // A multi-day gateway fault with an unknown status, and a single delivered feature.
        add(-3, "模型网关", "模型网关持续失败", "多次模型请求持续失败，尚无修复结果。", "unknown", to: &state)
        add(-2, "模型网关", "模型网关持续失败", "巡检任务仍然持续失败，任务无法产出。", "unknown", to: &state)
        add(-2, "反馈学习", "赞踩接入反馈学习链路", "赞踩已接入来源重排与规则管理，编译校验通过。", "completed", to: &state)
        // A stale snapshot of one topic, later superseded by a result of the same topic.
        add(-3, "概览导航", "概览导航消歧尚未确认", "导航消歧的旧快照：改动是否合入尚未确认。", "pending", to: &state)
        add(-1, "概览导航", "概览导航消歧已推送主分支", "导航消歧改动已提交并推送到远端主分支。", "completed", to: &state)
        // Same topic on the same day is never folded away.
        add(-1, "提醒回顾", "提醒回顾切换抖动尚未定位", "切换时出现抖动，目前没有原因定位。", "unknown", to: &state)

        // One conclusion still waits for a hands-on check; another already passed acceptance.
        add(-2, "弹窗改版", "弹窗高度调整已完成", "弹窗高度随内容调整，构建通过，待实机验收。", "completed", to: &state)
        add(-1, "设置开关", "设置开关调整已完成", "设置开关改完，实机验收通过。", "completed", to: &state)

        add(-1, "卡片样式", "卡片圆角调整已完成", "卡片圆角改为 12，编译通过。", "completed", to: &state)

        let period = ReviewPeriod(start: day(-7), end: day(0))
        let template = ReviewTemplate(kind: .personal)
        let generated = try await PeriodReviewFromDaily().generate(in: state, period: period, template: template, responder: Probe())
        let report = generated.draft.weeklyReport(period: period, template: template, scope: ReviewScope(), in: state)

        let gateway = report.items.first { $0.title.contains("模型网关") }
        try check(gateway?.section == .open, "持续失败且无修复的问题没有留在“尚未解决”")
        try check(report.items.contains { $0.title.contains("抖动") && $0.section == .open },
                  "没有原因定位的问题被降级为经历")
        try check(!report.items.contains { $0.title.contains("消歧尚未确认") },
                  "旧的“尚未确认”快照与后期结果并列出现")
        let pushed = report.items.first { $0.title.contains("已推送主分支") }
        try check(pushed?.sourceIDs.count == 2 && pushed?.section == .progress, "旧快照的依据没有并入后期结果")
        try check(report.overview.contains("赞踩") || report.overview.contains("推送"), "概括没有先写交付结果")
        try check(!report.overview.hasPrefix("模型网关"), "概括被持续故障排到交付之前")

        try check(report.markdown.contains("## 待验收清单") && report.markdown.contains("- [ ] 弹窗高度调整已完成"),
                  "待验收事项没有汇总成清单")
        try check(report.markdown.contains("- [ ] 卡片圆角调整已完成"), "模型标记的待验收事项没有进入清单")
        try check(!report.markdown.contains("- [ ] 设置开关调整已完成"), "已通过验收的事项被列入待验收清单")
        try check(!report.markdown.contains("- [ ] 赞踩"), "没有验收要求的事项被列入清单")
        let restored = try JSONDecoder().decode(WeeklyReport.self, from: JSONEncoder().encode(report))
        try check(restored.markdown == report.markdown, "待验收清单在存档往返后变化")
        let legacy = #"{"state":"completed","proof":"recorded","role":"standard","priority":0}"#
        try check((try? JSONDecoder().decode(PeriodInterpretation.self, from: Data(legacy.utf8))) != nil,
                  "没有验收字段的旧存档无法解码")

        // Raw history without a later result stays visible.
        var alone = state
        alone.dailySummaries.removeAll { $0.day == day(-1) }
        alone.captures.removeAll { $0.createdAt >= day(-1) }
        let kept = try await PeriodReviewFromDaily().generate(in: alone, period: period, template: template, responder: Probe())
        let keptReport = kept.draft.weeklyReport(period: period, template: template, scope: ReviewScope(), in: alone)
        try check(keptReport.items.contains { $0.title.contains("消歧尚未确认") }, "没有后期结果时，旧快照被误删")
        try verifyUnresolvedSplit()
        try await verifyManualCompletion()
        print("PASS: weekly editorial keeps unresolved problems open, leads with delivery and folds stale snapshots")
    }
}
