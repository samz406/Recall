import Foundation
import RecallKit

/// 主题列表的摘要与分组：摘要取最近一件具体事情，完成与搁置折叠。
enum TopicListVerification {
    private struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func run() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        func file(_ id: String, daysAgo: Int, status: WorkEpisodeStatus, headline: String?) -> MatterFile {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            var event = MatterEvent(id: UUID(), title: id, detail: "PR #123 修复 env=FOO 表 t_order 细节",
                recordedAt: day, eventAt: day, status: status, evidenceIDs: [UUID()], nextAction: nil)
            event.headline = headline
            return MatterFile(id: id, title: id, events: [event])
        }

        let withHeadline = TopicReading(file: file("topic:a", daysAgo: 1, status: .progressed,
            headline: "历史气泡误挂思考中表情的问题已定位并修复"))
        try expect(withHeadline.headline == "历史气泡误挂思考中表情的问题已定位并修复",
                   "摘要应使用最近事件的 headline，而不是带执行细节的 detail")

        let withoutHeadline = TopicReading(file: file("topic:b", daysAgo: 1, status: .progressed, headline: nil))
        try expect(withoutHeadline.headline.count <= 60, "没有 headline 时应回退为截断的 detail")
        try expect(!withoutHeadline.headline.isEmpty, "回退摘要不能为空")

        let groups = TopicListPresentation.group([
            file("topic:a", daysAgo: 1, status: .progressed, headline: nil),
            file("topic:b", daysAgo: 2, status: .completed, headline: nil),
            file("topic:c", daysAgo: 30, status: .progressed, headline: nil)
        ], now: now, calendar: calendar)
        try expect(groups.active.map(\.id) == ["topic:a", "topic:c"], "长期未更新仍可跟进")
        try expect(Set(groups.done.map(\.id)) == ["topic:b"], "仅已完成归入完成组")

        let sections = TopicListPresentation.sections([
            file("topic:a", daysAgo: 1, status: .progressed, headline: nil),
            file("topic:b", daysAgo: 2, status: .completed, headline: nil),
            file("topic:c", daysAgo: 30, status: .progressed, headline: nil)
        ], now: now, calendar: calendar)
        try expect(sections.active.map(\.id) == ["topic:a", "topic:c"], "sections 进行中分组错误")
        try expect(sections.dormant.isEmpty, "不因长期未更新推断搁置")
        try expect(sections.done.map(\.id) == ["topic:b"], "sections 已完成应只含完成事项")

        var prefixedEvent = MatterEvent(
            id: UUID(),
            title: "帮助入口移除",
            detail: "gf 帮助入口移除已合入 main，但线上仍是旧版本：帮助入口移除相关改动已完成，当前尚未部署生产环境。",
            recordedAt: now,
            status: .progressed,
            evidenceIDs: [UUID()]
        )
        prefixedEvent.headline = "gf 帮助入口移除已合入 main，但线上仍是旧版本"
        let timelineNode = TopicTimelineEntry(event: prefixedEvent)
        try expect(timelineNode.headline == "gf 帮助入口移除已合入 main，但线上仍是旧版本", "时间轴节点标题提取错误")
        try expect(timelineNode.body == "帮助入口移除相关改动已完成，当前尚未部署生产环境。", "时间轴节点正文未剥离重复标题前缀")

        try expect(TopicListPresentation.relativeTime(now, now: now, calendar: calendar) == "今天", "相对时间：今天")
        try expect(TopicListPresentation.relativeTime(calendar.date(byAdding: .day, value: -1, to: now)!, now: now, calendar: calendar) == "昨天", "相对时间：昨天")
        try expect(TopicListPresentation.relativeTime(calendar.date(byAdding: .day, value: -3, to: now)!, now: now, calendar: calendar) == "3 天前", "相对时间：N 天前")

        try verifyTodayPriorityAndSeparation(now: now, calendar: calendar)
        try verifyTopicReadingAnchorsAndAdaptiveFolding(now: now, calendar: calendar)
        try verifyQuietLabelsClustersAndSummaryCard(now: now, calendar: calendar)
        try verifySubmittedOrderingAndMergeSuggestions(now: now, calendar: calendar)

        print("PASS: topic list presentation, Today urgency ordering/separation, TopicReading anchors/folding, submitted-state ordering and merge suggestions")
    }

    private static func verifyTodayPriorityAndSeparation(now: Date, calendar: Calendar) throws {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today)!
        let threeDaysAgo = calendar.date(byAdding: .day, value: -3, to: today)!

        var webProof = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: twoDaysAgo,
            sourceAppName: "Browser",
            sourceBundleIdentifier: "example.browser",
            windowTitle: "Cedar PR",
            contentHash: "cedar-1",
            ocrText: "Cedar 群组校验上限规则受阻",
            textOrigin: .userInput
        )
        webProof.pageURL = "https://code.example.invalid/pr/42"

        let plainProof = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: yesterday,
            sourceAppName: "Terminal",
            sourceBundleIdentifier: "example.term",
            windowTitle: "Nova",
            contentHash: "nova-1",
            ocrText: "Nova 图表边界 PR #108 已合入",
            textOrigin: .userInput
        )

        let nextStepNote = ManualMatterNote(
            title: "Atlas 问答改造",
            detail: "昨天已完成改造提交，界面交互待核验。",
            status: .pending,
            eventAt: threeDaysAgo,
            nextAction: "验收 Atlas 问答的新界面"
        )
        let nextStepCapture = try nextStepNote.capture(recordedAt: threeDaysAgo)

        func summaryItem(_ title: String, _ detail: String, status: String, topic: String, sourceID: UUID, section: DailySummarySection = .progress) -> DailySummaryItem {
            DailySummaryItem(
                section: section,
                title: title,
                detail: detail,
                evidenceIDs: [sourceID],
                knowledge: DailyItemKnowledge(topic: topic, kind: .matter, status: status, ownedByUser: true, quotes: [])
            )
        }

        let dueReminder = ReminderCandidate(
            title: "提交本周里程碑同步",
            detail: "下午两点前发出",
            dueAt: now.addingTimeInterval(-600),
            sourceCaptureIDs: [plainProof.id],
            confidence: 1,
            status: .scheduled
        )

        var state = RecallState(
            captures: [webProof, plainProof, nextStepCapture],
            reminders: [dueReminder],
            dailySummaries: [
                DailySummary(
                    day: twoDaysAgo,
                    content: "",
                    sourceCaptureIDs: [webProof.id],
                    todos: [],
                    generationKind: .cloud,
                    items: [
                        summaryItem("等待确认伙伴选择上限规则", "后端接口契约尚未对齐，推进卡住。", status: "blocked", topic: "Cedar 群组校验", sourceID: webProof.id),
                        summaryItem("开始阅读第三章", "整理了前两节摘要。", status: "pending", topic: "每周阅读笔记", sourceID: webProof.id)
                    ]
                ),
                DailySummary(
                    day: yesterday,
                    content: "",
                    sourceCaptureIDs: [plainProof.id],
                    todos: [],
                    generationKind: .cloud,
                    items: [
                        summaryItem("PR #108 已完成边界用例核对", "单测通过，继续收尾。", status: "progressed", topic: "Nova 图表边界", sourceID: plainProof.id),
                        summaryItem("发版开关清理已合入主干", "等待运维批次发布上线。", status: "waiting", topic: "Atlas 发版开关清理", sourceID: plainProof.id),
                        DailySummaryItem(section: .insights, title: "下午编码更集中", detail: "单纯观察现象不应进入接着干", evidenceIDs: [plainProof.id],
                                         knowledge: DailyItemKnowledge(topic: "节奏观察", kind: .matter, status: "pending", ownedByUser: true, quotes: []))
                    ]
                )
            ]
        )

        // Add an unreviewed day record? Note yesterday already has a review; verify strict 5-tier priority first.
        let matters = MatterMemoryEngine().files(in: state, calendar: calendar)
        let brief = LocalBriefing.todayBrief(in: state, matters: matters, now: now, calendar: calendar, matterLimit: 10)
        try expect(brief.actionItems.count == 5, "应包含 1 条留话下一步 + 1 条到期提醒 + 3 条未闭环事项（过滤掉 waiting 与 insights）")
        try expect(brief.actionItems[0].hasUserNextStep && brief.actionItems[0].nextAction == "验收 Atlas 问答的新界面",
                   "本人明确留下的下一步必须排在第一位（即使记录于 3 天前）")
        try expect(brief.actionItems[1].kind == .dueReminder && brief.actionItems[1].title == "提交本周里程碑同步",
                   "到期提醒应排在第二优先级")
        try expect(brief.actionItems[2].status == .blocked && brief.actionItems[2].topicTitle == "Cedar 群组校验",
                   "2 天前卡住了的事项必须排在昨天普通推进中事项前面")
        try expect(brief.actionItems[2].savedPageURL == "https://code.example.invalid/pr/42",
                   "有本地已保存网页地址时应透出 savedPageURL")
        try expect(brief.actionItems[3].status == .pending && brief.actionItems[3].topicTitle == "每周阅读笔记",
                   "还没做应排在推进中之前")
        try expect(brief.actionItems[4].status == .progressed && brief.actionItems[4].topicTitle == "Nova 图表边界",
                   "推进中应排在最后")
        try expect(brief.actionItems[4].savedPageURL == nil && brief.actionItems[4].referenceToken == "PR #108",
                   "无网页地址但含 PR 编号时应提取本地编号供复制，且不伪造 URL")
        try expect(brief.waitingItems.count == 1 && brief.waitingItems[0].topicTitle == "Atlas 发版开关清理",
                   "等待外部结果的事项应剥离到 waitingItems 独立区")

        // Verify missing review is separated to missingReview (and placed at the end of resume(), never above open matters).
        state.dailySummaries.removeAll { calendar.isDate($0.day, inSameDayAs: yesterday) }
        let briefWithMissing = LocalBriefing.todayBrief(in: state, matters: matters, now: now, calendar: calendar)
        try expect(briefWithMissing.missingReview?.recordCount == 1 && briefWithMissing.missingReview?.title.contains("1 条记录") == true,
                   "缺一天回顾应单独输出当日记录条数")
        try expect(!briefWithMissing.actionItems.contains { $0.kind == .missingReview },
                   "缺一天回顾不应混入动手队列 actionItems")
        let legacyResume = LocalBriefing.resume(in: state, matters: matters, now: now, calendar: calendar)
        try expect(legacyResume.last?.kind == .missingReview && legacyResume.first?.kind != .missingReview,
                   "resume() 中缺回顾提示应沉到底部而非压在待办前面")
    }

    private static func verifyTopicReadingAnchorsAndAdaptiveFolding(now: Date, calendar: Calendar) throws {
        func makeEvent(daysAgo: Int, headline: String, detail: String, status: WorkEpisodeStatus = .progressed, next: String? = nil) -> MatterEvent {
            let d = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            var e = MatterEvent(id: UUID(), title: "Atlas 发版开关清理", detail: detail, recordedAt: d, eventAt: d, status: status, evidenceIDs: [UUID()], nextAction: next)
            e.headline = headline
            return e
        }

        // 2 events, no cross-day summary, no explicit nextAction -> openNextAction must stay nil ("无据留白") and history stays expanded (<= 3).
        let twoEvents = MatterFile(
            id: "topic:atlas-flag",
            title: "Atlas 发版开关清理",
            events: [
                makeEvent(daysAgo: 4, headline: "提交清理 PR", detail: "提交清理 PR：完成代码删除并提测"),
                makeEvent(daysAgo: 1, headline: "PR 已合入主干", detail: "PR 已合入主干：当时生产环境仍运行旧版本")
            ]
        )
        let readingTwo = TopicReading(file: twoEvents)
        try expect(!readingTwo.collapsesHistoryByDefault, "无跨日小结且记录 ≤ 3 条时不应默认折叠历史")
        try expect(readingTwo.openNextAction == nil, "无明确下一步依据时必须留白，不能编造套话")
        try expect(readingTwo.lastConfirmedAnchor(now: now, calendar: calendar).contains("最后确认"), "现在段落必须包含最后确认日期锚点")
        try expect(!readingTwo.currentStatusSummary.hasPrefix("PR 已合入主干：PR 已合入主干"), "现在段落正文不应重复拼接标题前缀")

        // 4 events -> collapsesHistoryByDefault becomes true; explicit nextAction -> surfaced with provenance.
        let fourEvents = MatterFile(
            id: "topic:atlas-flag",
            title: "Atlas 发版开关清理",
            events: [
                makeEvent(daysAgo: 6, headline: "梳理开关依赖", detail: "盘点旧开关引用"),
                makeEvent(daysAgo: 4, headline: "提交清理 PR", detail: "完成代码移除"),
                makeEvent(daysAgo: 2, headline: "通过代码评审", detail: "合入主分支"),
                makeEvent(daysAgo: 1, headline: "等待核对线上版本", detail: "下一步：确认生产环境部署结果", status: .pending)
            ]
        )
        let readingFour = TopicReading(file: fourEvents)
        try expect(readingFour.collapsesHistoryByDefault, "记录超过 3 条时应默认折叠更早记录")
        try expect(readingFour.openNextAction == "确认生产环境部署结果", "记录中明确写出的下一步应被准确提取")
    }

    private static func verifyQuietLabelsClustersAndSummaryCard(now: Date, calendar: Calendar) throws {
        func makeFile(_ id: String, title: String, daysAgo: Int, status: WorkEpisodeStatus, headline: String? = nil, detail: String = "常规推进记录") -> MatterFile {
            let d = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            var e = MatterEvent(id: UUID(), title: title, detail: detail, recordedAt: d, eventAt: d, status: status, evidenceIDs: [UUID()])
            e.headline = headline
            return MatterFile(id: id, title: title, events: [e])
        }

        // 1. Objective quiet-period indicator: active >= 7 days shows label; < 7 days or non-active stays nil.
        let quietActive = makeFile("topic:q1", title: "提醒弹框修复与真实验收", daysAgo: 7, status: .progressed)
        let recentActive = makeFile("topic:q2", title: "概览明细弹框", daysAgo: 2, status: .progressed)
        try expect(TopicListPresentation.quietActiveLabel(for: quietActive, lifecycle: .active, now: now, calendar: calendar) == "7 天无新记录",
                   "满 7 天无新记录的进行中主题应给出客观提示")
        try expect(TopicListPresentation.quietActiveLabel(for: recentActive, lifecycle: .active, now: now, calendar: calendar) == nil,
                   "不足 7 天的进行中主题不应触发无新记录提示")
        try expect(TopicListPresentation.quietActiveLabel(for: quietActive, lifecycle: .dormant, now: now, calendar: calendar) == nil,
                   "已搁置主题不应重复触发无新记录提示")

        // 2. Local project cluster suggestions: groups shared prefix & matches existing project.
        let existingProject = Topic(title: "Recall 优化", isProject: true)
        let registry = TopicRegistry(topics: [existingProject])
        let files = [
            makeFile("topic:g1", title: "Gmaker 交付体验走查", daysAgo: 1, status: .progressed),
            makeFile("topic:g2", title: "Gmaker 桌面端本地预览", daysAgo: 1, status: .pending),
            makeFile("topic:g3", title: "Gmaker 桌面系统能力", daysAgo: 1, status: .progressed),
            makeFile("topic:r1", title: "Recall 概览明细弹框模糊", daysAgo: 0, status: .progressed)
        ]
        let clusters = TopicListPresentation.suggestedProjectClusters(from: files, registry: registry)
        try expect(clusters.contains(where: { $0.existingProjectID == existingProject.id && $0.files.count == 1 }),
                   "应识别出未归入但与已有项目同前缀的主题")
        try expect(clusters.contains(where: { $0.existingProjectID == nil && $0.suggestedProjectTitle == "Gmaker" && $0.files.count == 3 }),
                   "应将共享 Gmaker 前缀的多个未归入主题聚为候选项目")

        // 3. Summary card conciseStatusLine, blockerReason, and redundant first-sentence dedup.
        let blockedFile = makeFile(
            "topic:b1",
            title: "套餐模型档位限制",
            daysAgo: 0,
            status: .blocked,
            headline: "后台人工调整用户套餐的诉求仍受服务故障阻碍",
            detail: "后台人工调整用户套餐的诉求仍受服务故障阻碍。需求是在后台用户详情中增加人工修改套餐能力。后续会话多次因模型服务返回 503 而中断，未见功能实现。"
        )
        let blockedReading = TopicReading(file: blockedFile)
        try expect(!blockedReading.conciseStatusLine.isEmpty, "摘要卡现状不能为空")
        try expect(blockedReading.blockerReason?.contains("503") == true, "卡住主题应提取包含具体阻碍原因的句子")
        try expect(blockedReading.timelineEntries.first?.body.hasPrefix("需求是在后台用户详情中") == true,
                   "时间线正文应去除与标题重复的首句")
        try expect(blockedReading.suggestedPrompts(for: blockedFile).first == "这件事卡在哪？",
                   "卡住主题的首条建议问题应简洁直指卡点")
    }

    private static func verifySubmittedOrderingAndMergeSuggestions(now: Date, calendar: Calendar) throws {
        func makeFile(_ id: String, title: String, daysAgo: Int, status: WorkEpisodeStatus, headline: String, detail: String, nextAction: String? = nil) -> MatterFile {
            let d = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            var e = MatterEvent(id: UUID(), title: title, detail: detail, recordedAt: d, eventAt: d, status: status, evidenceIDs: [UUID()], nextAction: nextAction)
            e.headline = headline
            return MatterFile(id: id, title: title, events: [e])
        }

        // 1. Submitted/handed-off detection vs active hands-on work.
        let submittedPR = makeFile("topic:pr", title: "引擎选择移除", daysAgo: 1, status: .progressed,
            headline: "提交移除创建游戏引擎选择的 PR #214", detail: "已提交 PR #214，等待评审合入")
        let handsOn = makeFile("topic:work", title: "检索索引优化", daysAgo: 2, status: .progressed,
            headline: "正在重构倒排索引写入链路", detail: "已完成第一阶段拆分，继续推进批量写入")
        let blockedOld = makeFile("topic:blocked", title: "网关超时排查", daysAgo: 9, status: .blocked,
            headline: "下游依赖权限仍受阻", detail: "等待网关权限修复，服务持续报错")
        let pendingRecent = makeFile("topic:pending", title: "补齐边界单测", daysAgo: 3, status: .pending,
            headline: "还没补齐空值边界单测", detail: "本周补齐边界用例")
        let quietItem = makeFile("topic:quiet", title: "旧文档整理", daysAgo: 10, status: .progressed,
            headline: "整理了前两章目录", detail: "目录结构已草拟")

        try expect(TopicListPresentation.isSubmittedWaiting(submittedPR), "已提交 PR 且无本地待办的主题应识别为已提交态")
        try expect(!TopicListPresentation.isSubmittedWaiting(handsOn), "正在推进的手头开发不应误判为已提交态")
        try expect(!TopicListPresentation.isSubmittedWaiting(blockedOld), "卡住的主题不应误判为已提交态")

        // 2. Active priority ordering + 7+ day quiet split (blocked stays in focused even if >= 7d).
        let ordered = TopicListPresentation.orderedActive([submittedPR, quietItem, handsOn, pendingRecent, blockedOld], now: now, calendar: calendar)
        try expect(ordered.focused.map(\.id) == ["topic:blocked", "topic:pending", "topic:work", "topic:pr"],
                   "进行中聚焦段排序应遵循：卡住/下一步 > 还没做 > 推进中 > 已提交，实际：\(ordered.focused.map(\.id))")
        try expect(ordered.quiet.map(\.id) == ["topic:quiet"],
                   "7–13 天无新记录且无卡点/下一步的活跃主题应分入 quiet 段")

        // 2b. Workspace auto-cooling: 7+ day quiet unpinned/unblocked topics cool into shelved bucket,
        // while pinned or blocked topics remain in active bucket without mutating underlying lifecycle.
        var pinnedRegistry = TopicRegistry()
        pinnedRegistry.setPinned(quietItem.id, true)
        let quietUnpinned = makeFile("topic:quiet-2", title: "旧方案调研", daysAgo: 12, status: .progressed,
            headline: "记录了两套调研思路", detail: "方案对比记录")
        let doneItem = makeFile("topic:done", title: "日志清理上线", daysAgo: 1, status: .completed,
            headline: "日志清理已上线", detail: "已完成验证")
        let cooledBuckets = TopicListPresentation.workspaceBuckets(
            [submittedPR, quietItem, quietUnpinned, handsOn, blockedOld, doneItem],
            registry: pinnedRegistry,
            now: now,
            calendar: calendar
        )
        try expect(cooledBuckets.active.map(\.id).contains(quietItem.id), "置顶的 7 天以上未更新主题应保留在跟进中")
        try expect(cooledBuckets.active.map(\.id).contains(blockedOld.id), "卡住的 7 天以上主题应保留在跟进中")
        try expect(!cooledBuckets.active.map(\.id).contains(quietUnpinned.id), "未置顶且未受阻的 7 天以上主题应自动降温移出跟进中")
        try expect(cooledBuckets.shelved.map(\.id) == [quietUnpinned.id] && cooledBuckets.cooledIDs == [quietUnpinned.id],
                   "自动降温主题应进入先放下分组并标记 cooledIDs")
        try expect(cooledBuckets.done.map(\.id) == [doneItem.id], "已完成主题应留在已完成分组")

        // 3. Local similar-topic merge suggestions (shared terms suggest merge; project-prefix-only or work/personal mismatch does not).
        let simA = makeFile("topic:sim-a", title: "半马比赛配速方案", daysAgo: 2, status: .progressed, headline: "整理半马配速", detail: "半马比赛配速计划")
        let simB = makeFile("topic:sim-b", title: "半马比赛配速与赛前训练", daysAgo: 4, status: .progressed, headline: "补充训练", detail: "赛前训练安排")
        let prefixOnly = makeFile("topic:gmaker-1", title: "Gmaker 桌面端本地预览", daysAgo: 1, status: .progressed, headline: "预览", detail: "本地预览")
        let prefixOther = makeFile("topic:gmaker-2", title: "Gmaker 交付体验走查", daysAgo: 1, status: .progressed, headline: "走查", detail: "体验走查")
        let emptyState = RecallState()
        let suggestion = TopicListPresentation.suggestedMergePartner(for: simA, in: [simA, simB, prefixOnly, prefixOther], state: emptyState)
        try expect(suggestion?.partner.id == "topic:sim-b", "高相似标题应触发本地合并建议")
        let noPrefixMerge = TopicListPresentation.suggestedMergePartner(for: prefixOnly, in: [prefixOnly, prefixOther], state: emptyState)
        try expect(noPrefixMerge == nil, "仅共享项目前缀的不同模块主题不应误推为重复合并")

        let group = MemoryTopicGroup(title: simA.title, memberIDs: [simA.id, simB.id])
        let combined = MemoryTopicGroup.applying([group], to: [simA, simB])[0]
        var mergedState = emptyState
        mergedState.topicGroups = [group]
        let staleFiles = [simA, simB, combined]
        try expect(TopicListPresentation.suggestedMergePartner(for: simA, in: staleFiles, state: mergedState) == nil,
                   "保存后即使旧列表还没刷新，被合并的主题也不能再次发起建议")
        try expect(TopicListPresentation.suggestedMergePartner(for: combined, in: staleFiles, state: mergedState) == nil,
                   "合并后的主题不能再建议合并自己的旧成员")
        let third = makeFile("topic:sim-c", title: "半马比赛配速记录", daysAgo: 1, status: .progressed, headline: "记录配速", detail: "半马比赛配速记录")
        try expect(TopicListPresentation.suggestedMergePartner(for: combined, in: staleFiles + [third], state: mergedState)?.partner.id == third.id,
                   "已合并主题应仍能和未合并的独立主题追加合并")
    }
}
