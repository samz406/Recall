import Foundation
import RecallKit

/// Synthetic contracts for empty period bodies, daily-review coverage before generation and version grouping.
enum PeriodReviewPresentationVerification {
    struct Failure: LocalizedError { var errorDescription: String? }
    static func expect(_ value: Bool, _ message: String) throws { if !value { throw Failure(errorDescription: message) } }

    static func run() throws {
        try emptyBody()
        try overviewPreservationAndCleanExport()
        try todayCoverage()
        try versionGroups()
        try readingDatesAndConnections()
        print("PASS: period-review presentation, date boundaries, and evidence-based connections to past reviews")
    }

    /// Built through the archive's decoder, the same path saved reports take.
    static func report(_ template: ReviewTemplate, items: [ReviewItem], period: ReviewPeriod, createdAt: Date = .now) -> WeeklyReport {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        func json<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: encoder.encode(value), options: [.fragmentsAllowed]) }
        let stamp = ISO8601DateFormatter().string(from: createdAt)
        let object: [String: Any] = ["id": UUID().uuidString, "createdAt": stamp, "updatedAt": stamp, "period": json(period),
            "template": json(template), "scope": json(ReviewScope()), "items": json(items), "sourceVersions": [Any](),
            "modelAssisted": true, "dailySynthesisVersion": PeriodReviewFromDaily.synthesisVersion, "digestTopicIDs": items.map(\.id),
            "refinementPending": false]
        return try! decoder.decode(WeeklyReport.self, from: JSONSerialization.data(withJSONObject: object))
    }
    static func item(_ section: ReviewSection, _ title: String) -> ReviewItem {
        let excerpt = ReviewExcerpt(id: UUID(), date: Calendar.current.startOfDay(for: .now).addingTimeInterval(-43_200),
                                    text: title + "的合成说明，已记录完整的验证过程。", status: .completed, sourceIDs: [UUID()])
        return ReviewItem(id: "model:" + UUID().uuidString, title: title, category: .work, section: section, previous: nil, excerpts: [excerpt],
                   featuredIDs: [excerpt.id], nextAction: nil, nextActionSourceIDs: [],
                   narrative: ReviewNarrative(title: title, summary: title + "已核对，合成验证的过程与结论均已记录。", evidenceIDs: [excerpt.id]))
    }

    static func emptyBody() throws {
        let today = Calendar.current.startOfDay(for: .now)
        let period = ReviewPeriod(start: today.addingTimeInterval(-86_400), end: today)
        let work = ReviewTemplate(kind: .project)
        let notesOnly = report(work, items: [item(.notes, "合成相关记录甲"), item(.notes, "合成相关记录乙")], period: period)
        try expect(notesOnly.hasNoBody && notesOnly.supplementaryRows.count == 2, "只有相关记录的工作回顾没有被识别为无正文")
        try expect(notesOnly.readingOverview.isEmpty, "无正文时仍显示指向“查看来源”的固定句子")
        try expect(!notesOnly.markdown.contains("查看来源"), "导出内容仍包含无效的入口说明")
        let personal = report(ReviewTemplate(kind: .personal), items: [item(.notes, "合成相关记录甲")], period: period)
        try expect(!personal.hasNoBody, "个人模板的记录被误判为无正文")
        let withBody = report(work, items: [item(.progress, "合成交付完成"), item(.notes, "合成相关记录")], period: period)
        try expect(!withBody.hasNoBody && withBody.readingOverview.contains("合成交付完成"), "有正文的回顾概览不正确")
        var edited = notesOnly; edited.editedMarkdown = "用户自己写的正文"
        try expect(!edited.hasNoBody, "用户编辑过的回顾被当作无正文")
        let error = WeeklyReviewError.noReadableContent(template: work.name, relatedCount: 2)
        try expect(error.errorDescription?.contains("2 条相关记录") == true && error.errorDescription?.contains("未保存") == true, "无正文的说明没有给出原因")
    }

    static func overviewPreservationAndCleanExport() throws {
        let today = Calendar.current.startOfDay(for: .now)
        let period = ReviewPeriod(start: today.addingTimeInterval(-7 * 86_400), end: today)
        let work = ReviewTemplate(kind: .work)
        var generated = report(work, items: [item(.progress, "完成清结算压测"), item(.notes, "外部渠道维护通知")], period: period)
        generated.modelOverview = "本周完成了清结算核心链路压测并确认性能达标，下周推进灰度切流。"
        try expect(generated.readingOverview == generated.modelOverview, "工作周报含补充记录时误将模型通顺导语降级为标题拼接")
        try expect(generated.markdown.contains("本周完成了清结算核心链路压测") && !generated.markdown.contains("外部渠道维护通知"), "导出周报丢失模型导语或混入补充记录")

        // Extractive rows export clean Markdown without internal system disclaimers
        let ex = ReviewExcerpt(id: UUID(), date: today.addingTimeInterval(-86_400), text: "已完成账务核对脚本联调并通过沙箱验证。", status: .completed, sourceIDs: [UUID()])
        let extractiveItem = ReviewItem(id: "extractive-1", title: "账务核对脚本联调", category: .work, section: .progress, previous: nil, excerpts: [ex], featuredIDs: [ex.id], nextAction: nil, nextActionSourceIDs: [])
        let extractiveReport = report(work, items: [extractiveItem], period: period)
        try expect(!extractiveReport.markdown.contains("部分小结来自明确归属的简短事实"), "导出 Markdown 仍混入系统内部说明文字")
    }

    static func todayCoverage() throws {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 11, minute: 27, second: 0, of: .now)!
        let today = calendar.startOfDay(for: now), yesterday = today.addingTimeInterval(-86_400), twoDaysAgo = today.addingTimeInterval(-2 * 86_400)
        var state = RecallState(); state.privacy.cloudUseEnabled = true
        for day in [twoDaysAgo, yesterday, today] {
            state.captures.append(CaptureRecord(eventTemplate: .manualMoment, createdAt: day.addingTimeInterval(3_600), contentHash: UUID().uuidString,
                                                ocrText: "合成记录 \(day.timeIntervalSince1970)", textOrigin: .userInput))
        }
        let reviewed = state.captures[1]
        var summary = DailySummary(day: yesterday, content: "合成回顾", sourceCaptureIDs: [reviewed.id], todos: [], generationKind: .cloud)
        summary.items = [DailySummaryItem(section: .progress, title: "合成事项", detail: reviewed.ocrText, evidenceIDs: [reviewed.id],
            knowledge: DailyItemKnowledge(topic: "合成", kind: .matter, status: "completed", ownedByUser: true, quotes: [reviewed.ocrText]))]
        state.dailySummaries = [summary]
        let period = ReviewPeriod(start: twoDaysAgo, end: now)
        let gaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: now)
        try expect(gaps.todayMissing && gaps.missingRecordedDays == [twoDaysAgo], "今天没有和过去缺失的天分开")
        try expect(gaps.allMissingDays == [twoDaysAgo, today], "补生成范围没有同时包含过去和今天")
        try expect(gaps.headline.contains("今天的记录还在进行中") && !gaps.headline.contains(Self.dayLabel(today)), "今天被当成普通缺失日展示")
        guard let trimmed = PeriodReviewFromDaily.excludingToday(period, now: now) else { throw Failure(errorDescription: "无法只回顾到昨天") }
        try expect(trimmed.start == twoDaysAgo && trimmed.end == today && trimmed.isValid, "只回顾到昨天的范围不正确")
        try expect(!PeriodReviewFromDaily.gaps(in: state, period: trimmed, now: now).todayMissing, "排除今天后仍提示今天缺失")
        try expect(PeriodReviewFromDaily.excludingToday(ReviewPeriod(start: today, end: now), now: now) == nil, "只含今天的范围被裁成空")

        // Morning review exists, then an afternoon capture arrives: todayStale triggers refresh until covered.
        let morningCap = state.captures[2]
        var morningReview = DailySummary(day: today, content: "上午回顾", sourceCaptureIDs: [morningCap.id], todos: [], generationKind: .cloud)
        morningReview.items = [DailySummaryItem(section: .progress, title: "上午事项", detail: morningCap.ocrText, evidenceIDs: [morningCap.id],
            knowledge: DailyItemKnowledge(topic: "合成上午", kind: .matter, status: "inProgress", ownedByUser: true, quotes: [morningCap.ocrText]))]
        state.dailySummaries.append(morningReview)
        let upToDateGaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: now)
        try expect(!upToDateGaps.todayMissing && !upToDateGaps.todayStale && !upToDateGaps.allMissingDays.contains(today), "今日记录已全部纳入回顾时不应再提示补齐")

        let afternoonNow = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: now)!
        let afternoonCap = CaptureRecord(eventTemplate: .manualMoment, createdAt: today.addingTimeInterval(13 * 3_600), contentHash: UUID().uuidString,
                                         ocrText: "合成下午新增记录", textOrigin: .screenOCR)
        state.captures.append(afternoonCap)
        let afternoonPeriod = ReviewPeriod(start: twoDaysAgo, end: afternoonNow)
        let staleGaps = PeriodReviewFromDaily.gaps(in: state, period: afternoonPeriod, now: afternoonNow)
        try expect(!staleGaps.todayMissing && staleGaps.todayStale && staleGaps.todayUncoveredCount == 1, "今日下午新增未覆盖记录未被识别为 todayStale")
        try expect(staleGaps.todayNeedsUpdate && staleGaps.hasActionableGaps && staleGaps.allMissingDays == [twoDaysAgo, today], "待补齐列表未包含需要增量刷新的今天")
        try expect(staleGaps.headline.contains("1 条新记录未纳入回顾"), "标题未明确提示今天新增的未整理记录数：\(staleGaps.headline)")
    }
    static func dayLabel(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN"); formatter.dateFormat = "M/d"
        return formatter.string(from: date) + "未生成"
    }

    static func versionGroups() throws {
        let today = Calendar.current.startOfDay(for: .now)
        let week = ReviewPeriod(start: today.addingTimeInterval(-7 * 86_400), end: today)
        let other = ReviewPeriod(start: today.addingTimeInterval(-14 * 86_400), end: today.addingTimeInterval(-7 * 86_400))
        let learning = ReviewTemplate(kind: .learning)
        let first = report(learning, items: [item(.progress, "合成一")], period: week, createdAt: .now.addingTimeInterval(-300))
        let second = report(learning, items: [item(.progress, "合成二")], period: week, createdAt: .now)
        let personal = report(ReviewTemplate(kind: .personal), items: [item(.progress, "合成三")], period: week, createdAt: .now.addingTimeInterval(-100))
        let older = report(learning, items: [item(.progress, "合成四")], period: other, createdAt: .now.addingTimeInterval(-50))
        let groups = ReviewVersionGroup.groups([first, personal, older, second])
        try expect(groups.count == 3, "同一时间段同一模板的回顾没有合并成一项")
        guard let group = groups.first(where: { $0.versions.contains { $0.id == first.id } }) else { throw Failure(errorDescription: "版本分组丢失") }
        try expect(group.latest.id == second.id && group.versions.map(\.id) == [second.id, first.id], "版本没有按最新在前排列")
        try expect(group.number(of: first.id) == 1 && group.number(of: second.id) == 2, "版本编号不正确")
        try expect(groups.first?.latest.id == second.id, "列表没有按每组最新版本排序")
        var scoped = second; scoped.id = UUID(); scoped.scope = ReviewScope(topicIDs: ["合成主题"])
        try expect(scoped.versionKey != second.versionKey, "不同范围的回顾被当成同一份的版本")

        // Progressive snapshots within the same Monday-start calendar week fold into one version group.
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2; cal.minimumDaysInFirstWeek = 4
        let monday = cal.dateInterval(of: .weekOfYear, for: today)!.start
        let fridaySnapshot = ReviewPeriod(start: monday, end: monday.addingTimeInterval(4 * 86_400 + 15 * 3_600), timeZoneIdentifier: cal.timeZone.identifier)
        let sundaySnapshot = ReviewPeriod(start: monday, end: monday.addingTimeInterval(6 * 86_400 + 21 * 3_600), timeZoneIdentifier: cal.timeZone.identifier)
        let r1 = report(ReviewTemplate(kind: .personal), items: [item(.progress, "周中进展")], period: fridaySnapshot, createdAt: monday.addingTimeInterval(4 * 86_400 + 15 * 3_600))
        let r2 = report(ReviewTemplate(kind: .personal), items: [item(.progress, "周末汇总")], period: sundaySnapshot, createdAt: monday.addingTimeInterval(6 * 86_400 + 21 * 3_600))
        let weeklyGroups = ReviewVersionGroup.groups([r1, r2])
        try expect(weeklyGroups.count == 1 && weeklyGroups[0].versions.count == 2 && weeklyGroups[0].latest.id == r2.id,
                   "同一自然周内不同截止时间的回顾没有聚合进同一版本组")

        // Unrelated global topic grouping changes must not invalidate saved daily-synthesized weekly reports.
        var state = RecallState()
        let cap = CaptureRecord(eventTemplate: .manualMoment, createdAt: monday.addingTimeInterval(3_600), contentHash: UUID().uuidString, ocrText: "合成主题进展已完成。", textOrigin: .userInput)
        state.captures = [cap]
        var dailyReport = r2
        dailyReport.sourceVersions = [cap.id: WeeklyReviewEngine.sourceVersion(id: cap.id, state: state)!]
        dailyReport.topicGrouping = []
        var unrelatedGroup = MemoryTopicGroup(title: "无关分组", memberIDs: ["topic:a", "topic:b"])
        unrelatedGroup.sourceIDs = [UUID()]
        state.topicGroups = [unrelatedGroup]
        try expect(WeeklyReviewEngine.sourcesUnchanged(dailyReport, in: state), "无关的全局主题分组变更误伤了已保存的周期回顾")
    }

    static func readingDatesAndConnections() throws {
        let timeZone = "Asia/Shanghai"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let previousStart = calendar.date(byAdding: .day, value: -7, to: start)!
        let currentPeriod = ReviewPeriod(start: start, end: end, timeZoneIdentifier: timeZone)
        let previousPeriod = ReviewPeriod(start: previousStart, end: start, timeZoneIdentifier: timeZone)
        try expect(calendar.isDate(currentPeriod.inclusiveEnd, inSameDayAs: start)
            && calendar.component(.month, from: previousPeriod.inclusiveEnd) == 11,
            "阅读日期包含了零点的排他结束日")
        try expect(!currentPeriod.readingLabel.contains("00:00") && !currentPeriod.readingLabel.contains("—"),
            "单日回顾仍展示精确时间或重复日期")

        let template = ReviewTemplate(kind: .personal)
        let topic = Topic(title: "合成迁移事项")
        let registry = TopicRegistry(topics: [topic])
        var currentItem = item(.progress, "合成迁移已验收")
        currentItem.reviewTopicID = topic.id
        var previousItem = item(.open, "合成迁移等待反馈")
        previousItem.reviewTopicID = topic.id
        previousItem.excerpts[0].status = .blocked
        let current = report(template, items: [currentItem, item(.open, "合成历史问题")], period: currentPeriod)
        let previous = report(template, items: [previousItem, item(.open, "合成历史问题")], period: previousPeriod)
        var invalid = previous; invalid.id = UUID(); invalid.invalidate()
        let overlap = report(template, items: [previousItem], period: currentPeriod)
        let links = PeriodReviewConnection.find(for: current, among: [invalid, overlap, previous], registry: registry)
        try expect(links.count == 2 && links.allSatisfy { $0.priorReportID == previous.id }
            && links.first?.previousStatus == .blocked && links.first?.currentStatus == .completed,
            "关联未命中稳定主题与历史同名条目，或没有保留前后记录状态")
        var stale = current; stale.invalidate()
        try expect(PeriodReviewConnection.find(for: stale, among: [previous], registry: registry).isEmpty
            && PeriodReviewConnection.find(for: current, among: [invalid, overlap], registry: registry).isEmpty,
            "来源失效或同一周期的内容进入了跨期关联")
    }
}
