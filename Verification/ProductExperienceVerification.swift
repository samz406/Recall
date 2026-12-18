import Foundation
import RecallKit

enum ProductExperienceVerification {
    struct Failure: LocalizedError { var errorDescription: String? }
    static func expect(_ value: Bool, _ message: String) throws { if !value { throw Failure(errorDescription: message) } }
    static func run() async throws {
        try contentBoundaries()
        try monthlyCalendar()
        try groupingAndClusters()
        try await mergeLifecycle()
        try await mergeLargeArchivePerformance()
        try await searchLifecycle()
        try await dailyVersionsAndActions()
        try legacyDecoding()
        try await realPhases()
        try todayOverviewAndCardSummaryPerformance()
    }
    static func note(_ title: String, date: Date = .now, category: ReviewCategory = .work) throws -> CaptureRecord {
        try ManualMatterNote(title: title, detail: title + "已完成具体方案并保存可核验的结果。", status: .completed,
            eventAt: date, reviewCategory: category).capture(recordedAt: date)
    }
    static func contentBoundaries() throws {
        let complete = ["发布发生于 19:48", "https://example.invalid/a:b", "请检查（时间 19:48）的回执", "设计文档.md §1.2：补充索引",
                        "完成 Atlas 账单校验后提交到仓库"]
        for text in complete {
            try expect(ReviewContentQuality.titleAndDetail(text) == [text], "时间、URL、路径或完整行动被冒号切断：" + text)
        }
        let split = ReviewContentQuality.titleAndDetail("账单导出：分页边界已验证")
        try expect(split == ["账单导出", "分页边界已验证"], "明确标题与说明没有分开")
        let subjects = ["Atlas 账单", "Nova 清单", "Orion 导出", "Cedar 登录", "Maple 索引"]
        for subject in subjects {
            for suffix in ["已经完成并通过验证", "尚未完成，需核对否定状态", "将于 19:48 继续", "已取消，不应再安排"] {
                let sentence = subject + suffix
                guard let repaired = DailySummaryItemParser.sanitized([DailySummaryItem(section: .progress, title: subject, detail: sentence)]).first else { throw Failure(errorDescription: "完整进展被误过滤：" + sentence) }
                try expect(repaired.title == sentence && repaired.detail.isEmpty, "旧版前缀重复修复丢失了完整句意")
            }
        }
        let rejected = ["主线方法论与实际节奏高度同构", "心理熵升高", "记录密度说明偏好", "流水线已经稳定，可当固定工艺", "多次打开说明心理负担"]
        for title in rejected {
            for detail in ["来源只有重复截图", "来自文章观点", "来自助手提议", "没有独立记录"] {
                try expect(!ReviewContentQuality.usefulInsight(title: title, detail: detail), "无依据规律仍进入值得留意")
            }
        }
        let nonActions = ["发布日期：2026年9月18日", "提交记录：abc123", "网络异常，请检查网络后再试", "Leader 的目标不是完成任务", "下一步是修复"]
        for title in nonActions {
            for prefix in ["", "[聊天·角色未知] ", "[聊天·资料] "] {
                let record = CaptureRecord(eventTemplate: .manualMoment, contentHash: UUID().uuidString, ocrText: prefix + title)
                try expect(ReminderExtractor().candidates(from: [record], existing: []).isEmpty, "元数据或泛指残句成为待办：" + title)
            }
        }
        let item = DailySummaryItem(section: .progress, title: "**修复分页** [16]", detail: "保留 19:48 与 §1.2", evidenceIDs: [UUID()])
        guard let clean = DailySummaryItemParser.sanitized([item]).first else { throw Failure(errorDescription: "格式清理后条目丢失") }
        try expect(!clean.title.contains("**") && !clean.title.contains("[16]") && clean.detail.contains("19:48"), "标记清理破坏正文")
        try expect(ReviewContentQuality.usefulInsight(title: "账单重试条件发生变化", detail: "相同请求先失败，修复游标后通过；两条独立记录可核对。"), "具体变化被一并屏蔽")
        print("PASS: product content cases cover complete titles, duplication, metadata actions and unsupported insights")
    }
    static func monthlyCalendar() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2028, month: 3, day: 1, hour: 12))!
        let feb = ReviewPeriod.make(.previousMonth, at: now, calendar: calendar)
        try expect(feb.isValid && calendar.dateComponents([.day], from: feb.start, to: feb.end).day == 29, "完整月遗漏闰日")
        let current = ReviewPeriod.make(.currentMonth, at: now, calendar: calendar)
        try expect(current.start == feb.end && current.end == now && !feb.contains(current.start), "月份半开边界重复")
        var plan = ReviewSchedule(template: ReviewTemplate(kind: .personal)); plan.monthDay = 1
        plan.timeZoneIdentifier = "Asia/Shanghai"; plan.hour = 10; plan.periodKind = .previousMonth
        let next = plan.nextTrigger(after: now)!
        try expect(calendar.component(.month, from: next) == 4 && calendar.component(.day, from: next) == 1, "每月计划仍按星期计算")
        plan.nextRunAt = now.addingTimeInterval(-3600)
        try expect(plan.period(at: now) == feb, "月度计划范围不是完整上月")
        plan.monthDay = 31; try expect(!plan.isValid, "不可每月执行的日期未被拒绝")
    }
    static func groupingAndClusters() throws {
        let a = try note("Atlas 接口修复"), b = try note("Atlas 联调验证", date: .now.addingTimeInterval(-1))
        let files = MatterMemoryEngine().files(in: RecallState(captures: [a, b]))
        let group = MemoryTopicGroup(title: "Atlas 接口交付", memberIDs: files.map(\.id))
        let combined = MemoryTopicGroup.applying([group], to: files)
        try expect(combined.count == 1 && combined[0].evidenceIDs.count == 2 && combined[0].events.count == 2, "合并丢失来源或进展")
        try expect(MemoryTopicGroup.applying([], to: files).count == 2, "撤销无法恢复主题")
        var same = a; same.id = UUID(); same.createdAt = a.createdAt.addingTimeInterval(20)
        let clusters = TimelineRecordCluster.make([a, same, b], enabled: true)
        try expect(clusters.count == 2 && clusters.flatMap(\.records).count == 3, "折叠相同记录误删除原文")
        try expect(TimelineRecordCluster.make([a, same], enabled: false).count == 2, "关闭折叠后记录未恢复")
    }
    static func makeStore(_ state: RecallState) throws -> FileMemoryStore {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("Recall-product-" + UUID().uuidString))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        return try verificationStore(storage: storage)
    }
    static func mergeLifecycle() async throws {
        let a = try note("Atlas 接口修复"), b = try note("Atlas 联调验证")
        let store = try makeStore(RecallState(captures: [a, b]))
        let original = await store.snapshot()
        let files = MatterMemoryEngine().files(in: original)
        let group = MemoryTopicGroup(title: "Atlas 接口交付", memberIDs: files.map(\.id))
        let saved = try await store.saveTopicGroup(group)
        let merged = await store.snapshot()
        try expect(MatterMemoryEngine().files(in: merged).count == 1 && merged.captures.map(\.ocrText) == original.captures.map(\.ocrText), "持久化合并改写原文")
        try expect(saved.file.id == group.id && Set(saved.file.evidenceIDs) == [a.id, b.id]
                   && saved.state.topicGroups == merged.topicGroups, "保存成功应立即返回已提交的合并内容")
        do {
            try await store.saveTopicGroup(MemoryTopicGroup(title: group.title, memberIDs: files.map(\.id)))
            throw Failure(errorDescription: "旧入口重复合并已被归组的成员")
        } catch WeeklyReviewError.changedSources { }
        let afterDuplicate = await store.snapshot()
        try expect(afterDuplicate.topicGroups == merged.topicGroups, "重复合并失败后原合并应该保持不变")
        let cache = MemoryWorkspaceCache(), first = try await cache.prepare(in: original), second = try await cache.prepare(in: merged)
        try expect(first.revision != second.revision && second.matters.count == 1, "合并没有失效工作区缓存")
        let lookup = MemoryRetrievalEngine().plan(question: "Atlas 接口交付的进展是什么", state: merged, fallback: [])
        try expect(Set(lookup.sourceIDs.values.flatMap { $0 }).isSuperset(of: [a.id, b.id]), "合并后的主题名未检索原始成员")
        try await store.undoTopicGroup(group.id)
        let undone = await store.snapshot()
        try expect(undone.topicGroups.isEmpty && MatterMemoryEngine().files(in: undone).count == 2, "撤销合并没有持久化")
        let life = try note("周末植物记录", category: .personal)
        try await store.saveTopicGroup(group)
        if let deletion = try await store.moveCapturesToRecentlyDeleted(ids: Set([a.id, b.id]), reason: .noLongerNeeded, suppressSimilar: false) {
            let deleted = await store.snapshot()
            try expect(deleted.topicGroups.isEmpty, "删除全部来源后仍保留孤立的主题名称")
            _ = try await store.restoreRecentlyDeleted(id: deletion.id)
            let restored = await store.snapshot()
            try expect(restored.topicGroups.count == 1 && MatterMemoryEngine().files(in: restored).count == 1, "恢复记录丢失原主题分组")
        }
        let mixedStore = try makeStore(RecallState(captures: [a, life]))
        let mixed = await mixedStore.snapshot(), ids = MatterMemoryEngine().files(in: mixed).map(\.id)
        do { try await mixedStore.saveTopicGroup(.init(title: "混合主题", memberIDs: ids)); throw Failure(errorDescription: "工作与生活被合并进入工作模板") }
        catch WeeklyReviewError.noWorkScope { }

        // Allow merging a third topic into an already-merged group, allow work + learning merge, and keep real title aliases synced.
        let c = try note("Atlas 接口文档学习", category: .learning)
        try await store.addCapture(c)
        let beforeChain = await store.snapshot()
        let chainFiles = MatterMemoryEngine().files(in: beforeChain)
        try expect(chainFiles.count == 2 && chainFiles.contains { $0.id.hasPrefix("group:") }, "应包含已合并组与新增学习主题")
        let chained = MemoryTopicGroup(title: "Atlas 接口全流程", memberIDs: chainFiles.map(\.id))
        try await store.saveTopicGroup(chained)
        let afterChain = await store.snapshot()
        try expect(afterChain.topicGroups.count == 1 && MatterMemoryEngine().files(in: afterChain).count == 1,
                   "应支持向已合并主题继续追加合并，且允许工作与学习主题合并")
        try expect(afterChain.topicAliases[DailyKnowledgeEngine.topicKey("Atlas 接口文档学习")] != nil
                   && !afterChain.topicAliases.keys.contains(where: { UUID(uuidString: $0) != nil }),
                   "合并别名应记录真实标题规范键而非 UUID 字符串")
        try await store.undoTopicGroup(chained.id)
        let afterUndoChain = await store.snapshot()
        try expect(afterUndoChain.topicGroups.isEmpty && MatterMemoryEngine().files(in: afterUndoChain).count == 3,
                   "拆分追加合并后的主题应完整恢复 3 个独立主题并清理对应别名")
    }
    static func mergeLargeArchivePerformance() async throws {
        let f = try StartupLoadingVerification.fixture(count: 2_500)
        defer { try? FileManager.default.removeItem(at: f.storage.rootURL) }
        let store = try verificationStore(storage: f.storage, deferMaintenance: true)
        let a = try note("Atlas 合并性能甲")
        let b = try note("Atlas 合并性能乙")
        try await store.addCapture(a)
        try await store.addCapture(b)
        try await store.organizeMemory(force: true)
        let before = await store.snapshot()
        let targets = MatterMemoryEngine().files(in: before).filter { $0.title == "Atlas 合并性能甲" || $0.title == "Atlas 合并性能乙" }
        try expect(targets.count == 2, "大档案合并性能测试缺少目标主题")
        let revBefore = await store.captureContentRevision()
        let group = MemoryTopicGroup(title: "Atlas 合并性能总览", memberIDs: targets.map(\.id))
        let clock = ContinuousClock()
        let mergeStart = clock.now
        let saved = try await store.saveTopicGroup(group)
        let mergeElapsed = mergeStart.duration(to: clock.now)
        let undoStart = clock.now
        try await store.undoTopicGroup(saved.file.id)
        let undoElapsed = undoStart.duration(to: clock.now)
        let revAfter = await store.captureContentRevision()
        try expect(revAfter == revBefore, "合并或撤销主题不应改写原始截图修订号")
        try expect(mergeElapsed < .seconds(2), "大档案合并主题耗时过长：\(mergeElapsed)")
        try expect(undoElapsed < .seconds(2), "大档案撤销合并耗时过长：\(undoElapsed)")
        print("PERF: merge topic on 2502 synthetic records \(mergeElapsed); undo \(undoElapsed)")
    }
    static func searchLifecycle() async throws {
        let source = try note("Atlas 账单验收")
        var state = RecallState(captures: [source])
        state.dailySummaries = [DailySummary(day: source.createdAt, content: "", sourceCaptureIDs: [source.id], todos: [], generationKind: .localFallback,
            items: [.init(section: .progress, title: "Atlas 账单验收", evidenceIDs: [source.id])])]
        state.reminders = [.init(title: "Atlas 账单复核", detail: "具体事项", sourceCaptureIDs: [source.id], confidence: 1)]
        let report = try await WeeklyReviewEngine().generate(in: state, period: ReviewPeriod.make(.recentSeven), template: ReviewTemplate(kind: .personal))
        state.weeklyReports = [report]
        let files = MatterMemoryEngine().files(in: state), index = GlobalMemorySearch(state: state, matters: files)
        let result = index.search("Atlas 账单")
        try expect(Set(result.map(\.kind)).isSuperset(of: ["原始记录", "记忆主题", "每日回顾", "周期回顾", "提醒"]), "全局搜索缺少类型")
        try expect(index.search("Atlas", start: Date.now.addingTimeInterval(100)).isEmpty && index.search("Atlas", app: "不存在的应用").isEmpty, "日期或来源过滤失效")
        state.captures = []
        let deleted = GlobalMemorySearch(state: state, matters: files)
        try expect(deleted.search("Atlas").isEmpty, "已删除来源的派生结果仍能搜索")
    }
    static func dailyVersionsAndActions() async throws {
        let source = try note("Atlas 账单验收"), actionID = UUID()
        let action = DailySummaryTodo(id: actionID, title: "复核 Atlas 账单", detail: "核对具体验收结果", sourceCaptureIDs: [source.id], priority: .normal)
        let old = DailySummary(day: source.createdAt, content: "", sourceCaptureIDs: [source.id], todos: [action], generationKind: .localFallback,
            items: [.init(section: .actions, title: action.title, evidenceIDs: [source.id], actionCandidateID: actionID)])
        let store = try makeStore(RecallState(captures: [source], dailySummaries: [old]))
        var newer = old; newer.id = UUID(); newer.createdAt = Date.now.addingTimeInterval(1)
        let consolidation = PersonalIntelligenceEngine().consolidate(day: source.createdAt, records: [source])
        try await store.commitDailySummary(newer, consolidation: consolidation)
        var snapshot = await store.snapshot()
        try expect(snapshot.dailySummaries[0].versions?.first?.id == old.id, "重新生成丢失旧版本")
        let reminder = ReminderCandidate(id: actionID, title: action.title, detail: action.detail, sourceCaptureIDs: [source.id], confidence: 1, status: .completed)
        try await store.updateReminder(reminder, learningProfile: ReminderLearningProfile())
        snapshot = await store.snapshot()
        try expect(snapshot.dailySummaries.first?.todos.first?.status == .completed, "完成提醒后回顾仍计作待办")
    }
    static func legacyDecoding() throws {
        let state = try JSONDecoder().decode(RecallState.self, from: Data("{}".utf8))
        try expect(state.topicGroups.isEmpty, "旧存档缺新字段无法读取")
        let schedule = ReviewSchedule(template: ReviewTemplate(kind: .personal))
        let decoded = try JSONDecoder().decode(ReviewSchedule.self, from: JSONEncoder().encode(schedule))
        try expect(decoded.monthDay == nil && decoded.isValid, "旧每周计划失效")
    }
    actor Phases { var values: [String] = []; func add(_ value: String) { values.append(value) } }
    static func realPhases() async throws {
        let source = try note("Atlas 账单验收"), phases = Phases()
        _ = try await WeeklyReviewEngine().generate(in: RecallState(captures: [source]), period: ReviewPeriod.make(.recentSeven), template: ReviewTemplate(kind: .personal),
            onPhase: { await phases.add($0) })
        let values = await phases.values
        try expect(values == ["整理主题变化", "核验来源"], "本地生成伪装为已经调用模型")
    }
    static func todayOverviewAndCardSummaryPerformance() throws {
        let now = Date.now
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var captures: [CaptureRecord] = []
        captures.reserveCapacity(2_000)
        for i in 0..<2_000 {
            let offsetSeconds = Double((i % 5) * 86_400 + i)
            let createdAt = today.addingTimeInterval(-offsetSeconds)
            let bundle = i == 0 ? "synthetic.revocable" : "synthetic.app"
            let prNumber = 100 + (i % 50)
            let record = CaptureRecord(
                eventTemplate: .manualMoment,
                createdAt: createdAt,
                sourceAppName: "Synthetic App",
                sourceBundleIdentifier: bundle,
                windowTitle: "Synthetic Window \(i % 20)",
                contentHash: "perf-hash-\(i)",
                ocrText: "[聊天·自己] 合成背景记录 \(i) PR #\(prNumber)，用于验证批量摘要与理解校验性能。",
                textOrigin: .screenOCR
            )
            captures.append(record)
        }

        let isoFormatter = ISO8601DateFormatter()
        var state = RecallState(captures: captures)
        for idx in 0..<30 {
            let id = captures[idx].id
            let sig = CaptureUnderstandingEngine.sourceVersion(captures[idx], in: state)
            let isIOwe = idx.isMultiple(of: 2)
            let payload: [String: Any] = [
                "processorVersion": CaptureUnderstandingEngine.version,
                "sourceVersions": [id.uuidString, sig],
                "createdAt": isoFormatter.string(from: captures[idx].createdAt),
                "coveredBlockCount": 1,
                "uncertainBlockCount": 0,
                "facts": [[
                    "id": "fact-\(idx)",
                    "subject": "合成承诺事项 \(idx)",
                    "detail": "验证批量当前性校验",
                    "kind": "commitment",
                    "speaker": isIOwe ? "user" : "other",
                    "actor": isIOwe ? "user" : "other",
                    "status": "pending",
                    "evidence": [["blockID": "\(id.uuidString):0:0", "quote": "合成背景记录"]]
                ]]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            captures[idx].understanding = try decoder.decode(CaptureUnderstanding.self, from: data)
        }
        state.captures = captures

        let openItems: [DailySummaryItem] = (0..<16).map { idx in
            DailySummaryItem(
                section: .progress,
                title: "合成推进事项 \(idx) 提交 PR #\(200 + idx)",
                detail: "合成推进事项 \(idx)：已完成第 \(idx) 阶段联调，尚待线上验证。",
                evidenceIDs: [captures[idx].id],
                knowledge: DailyItemKnowledge(
                    topic: "合成主题\(idx)",
                    kind: .matter,
                    status: idx < 2 ? "blocked" : (idx < 6 ? "pending" : "inProgress"),
                    ownedByUser: true,
                    quotes: ["合成背景记录"]
                )
            )
        }
        state.dailySummaries = [
            DailySummary(
                day: today.addingTimeInterval(-86_400),
                content: "",
                sourceCaptureIDs: Array(captures.prefix(16).map(\.id)),
                todos: [],
                generationKind: .cloud,
                items: openItems
            )
        ]
        let matters = DailyKnowledgeEngine().matterFiles(in: state)
        state.topicRegistry = TopicRegistry.migrated(from: state, now: now)

        let start = ContinuousClock().now
        let overview = LocalBriefing.todayOverviewData(in: state, matters: matters, now: now, calendar: calendar)
        let elapsedMs = start.duration(to: ContinuousClock().now).components.attoseconds / 1_000_000_000_000_000
            + start.duration(to: ContinuousClock().now).components.seconds * 1_000

        let collapsedExpected = LocalBriefing.todayBrief(in: state, matters: matters, now: now, calendar: calendar, matterLimit: 5)
        let expandedExpected = LocalBriefing.todayBrief(in: state, matters: matters, now: now, calendar: calendar, matterLimit: 40)
        let iOweExpected = LocalBriefing.commitments(in: state, now: now).filter { $0.direction == .iOwe }

        try expect(overview.collapsedActionItems == collapsedExpected.actionItems, "折叠队列必须与 matterLimit=5 结果完全一致")
        try expect(overview.brief == expandedExpected, "展开队列与等待事项必须与完整 TodayBrief 一致")
        try expect(overview.iOweCommitments == iOweExpected && !overview.iOweCommitments.isEmpty, "单遍承诺提取必须与独立 commitments 一致")
        try expect(overview.collapsedActionItems.count == 5 && overview.brief.actionItems.count == 16, "展开前后待续事项数量应分别为 5 与 16")
        try expect(elapsedMs < 1_000, "2000 条记录与 30 条理解校验下 Today 概览计算耗时异常：\(elapsedMs) ms")

        for file in matters {
            let full = TopicReading(file: file, review: nil)
            let fast = TopicReading.cardSummary(for: file, review: nil)
            try expect(fast.headline == full.headline && fast.timelineCount == full.timelineEntries.count, "轻量主题卡片摘要必须与完整 TopicReading 一致")
        }
        let sections = TopicListPresentation.sections(matters, now: now, calendar: calendar, registry: state.topicRegistry)
        try expect(sections.active.count == matters.count, "批量主题生命周期分组数量不一致")

        // Deleting or excluding a source immediately withdraws both its open matter and its understood commitment.
        state.privacy.excludedBundleIdentifiers = ["synthetic.revocable"]
        let afterExclude = LocalBriefing.todayOverviewData(in: state, matters: matters, now: now, calendar: calendar)
        try expect(!afterExclude.brief.actionItems.contains { $0.evidenceIDs.contains(captures[0].id) }, "排除来源应用后待续事项未立即撤回")
        try expect(!afterExclude.iOweCommitments.contains { $0.sourceID == captures[0].id }, "排除来源应用后承诺事项未立即撤回")
        print("PASS: today-overview single-pass projection, 5->16 instant expand slice, card summaries and source exclusion (\(elapsedMs) ms over 2000 synthetic captures)")
    }
}
