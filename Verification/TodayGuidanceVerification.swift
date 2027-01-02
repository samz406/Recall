import Foundation
import RecallKit

/// Purely synthetic histories and an isolated archive. No system notifications or real user data.
enum TodayGuidanceVerification {
    private struct Failure: LocalizedError { var errorDescription: String? }
    private static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(errorDescription: why) }
    }

    static func run() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 14))!
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: now)! }
        var state = RecallState()
        let alpha = Topic(title: "Alpha", isProject: true)
        let beta = Topic(title: "Beta", isProject: true)
        let sound = Topic(title: "语音合成质量", parentID: alpha.id)
        let reader = Topic(title: "阅读器", parentID: beta.id)
        state.topicRegistry = TopicRegistry(topics: [alpha, beta, sound, reader])
        @discardableResult
        func row(_ topic: Topic, _ title: String, _ detail: String, _ status: String, _ date: Date, app: String = "Editor") -> CaptureRecord {
            let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: date, sourceAppName: app,
                contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
            state.captures.append(source)
            var info = DailyItemKnowledge(topic: topic.title, kind: .matter, status: status, ownedByUser: true, quotes: [detail])
            info.topicID = topic.id
            let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [source.id], knowledge: info)
            if let i = state.dailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: date) }) {
                state.dailySummaries[i].items.append(item)
                state.dailySummaries[i].sourceCaptureIDs.append(source.id)
            } else {
                state.dailySummaries.append(DailySummary(day: calendar.startOfDay(for: date), content: detail,
                    sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item]))
            }
            return source
        }
        row(reader, "阅读器查词待开发", "还需实现查词。", "pending", day(-2))
        row(reader, "阅读器查词已完成", "查词功能已交付。", "completed", day(-1))
        row(reader, "阅读器缓存待验收", "缓存替换逻辑待验收。", "progressed", day(-1))
        row(reader, "阅读器录音", "录音功能正在调试。", "progressed", day(-1))
        row(sound, "语音合成质量待验收", "语音合成质量待验收。", "progressed", day(-1))
        row(Topic(title: "助手咨询"), "向 Gemini 询问相关事项", "等待 ChatGPT", "waiting", now, app: "ChatGPT")
        row(Topic(title: "权限"), "申请临时权限", "等待授权", "waiting", now)
        row(Topic(title: "旧任务"), "登录测试", "远端结果未确认", "pending", day(-1))
        row(Topic(title: "旧发布"), "校对版本", "此前已有初稿。", "progressed", day(-8))
        row(Topic(title: "运行"), "流水线", "构建中", "waiting", now)
        func overview(_ value: RecallState, _ at: Date) -> LocalBriefing.TodayOverviewData {
            LocalBriefing.todayOverviewData(in: value, matters: [], now: at, calendar: calendar)
        }
        let data = overview(state, now)
        try check(data.brief.actionItems.count == 3 && !data.brief.actionItems.contains { $0.title.contains("查词") }, "同主题跨天状态与独立事项发生混淆")
        try check(Set(data.brief.waitingItems.map(\.stage)) == [.condition, .running], "错误等待项或遗漏外部任务")
        try check(data.brief.checks.count == 2 && data.brief.checks.contains { $0.stage == .unconfirmed }, "未确认或长期无更新的记录进入了行动队列")
        try check(data.hints.contains { $0.id == "shared" && $0.sources.count == 2 }, "跨项目线索没有两份独立依据")
        try check(data.moment == .working && overview(state, now.addingTimeInterval(-6 * 3600)).moment == .morning &&
                  overview(state, now.addingTimeInterval(6 * 3600)).moment == .evening, "未按用户时区切换概览")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        _ = try await store.remember(MemoryDirective(content: "我的目标是改善语音合成质量", key: "goal:audio", kind: .goal, scope: .global), now: day(-4))
        let ranked = overview(await store.snapshot(), now)
        guard let audio = ranked.brief.actionItems.first, let recording = ranked.brief.actionItems.first(where: { $0.title.contains("录音") }) else {
            throw Failure(errorDescription: "待办缺失")
        }
        try check(audio.reason.contains("长期目标") && audio.suggestedAction.contains("验收"), "缺失目标排序、推荐理由或下一步")
        try await store.updateToday(recording, choice: .prefer, now: now, calendar: calendar)
        try await store.updateToday(audio, choice: .tomorrow, now: now, calendar: calendar)
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let saved = await reopened.snapshot()
        try check(overview(saved, now).brief.setAside.first?.id == audio.id && overview(saved, day(1)).brief.actionItems.count == 3, "今天隐藏跨日未恢复")
        try check(overview(saved, day(1)).brief.actionItems.first?.id == recording.id, "推荐偏好重启丢失")
        try await reopened.updateToday(recording, choice: .reset, now: now, calendar: calendar)
        try await reopened.updateToday(recording, choice: .finished, now: now, calendar: calendar)
        let after = await reopened.snapshot()
        try check(overview(after, now).brief.actionItems.map(\.title) == ["阅读器缓存待验收"] &&
                  after.topicRegistry.topic(id: reader.id)?.manualLifecycle == nil, "完成一项误关主题")
        var regenerated = after
        if let di = regenerated.dailySummaries.firstIndex(where: { $0.items.contains { $0.title == "阅读器录音" } }),
           let ri = regenerated.dailySummaries[di].items.firstIndex(where: { $0.title == "阅读器录音" }),
           let extra = regenerated.captures.first(where: { $0.createdAt < now && $0.memoryDirective == nil && !recording.evidenceIDs.contains($0.id) }) {
            regenerated.dailySummaries[di].items[ri].evidenceIDs.append(extra.id)
            let refreshed = overview(regenerated, now).brief
            try check(refreshed.setAside.contains { $0.id == recording.id }, "重新整理旧证据不应复活已完成的分支")
            let fresh = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: now.addingTimeInterval(10),
                                      contentHash: UUID().uuidString, ocrText: "录音有新进展", textOrigin: .userInput)
            regenerated.captures.append(fresh)
            regenerated.dailySummaries[di].items[ri].evidenceIDs.append(fresh.id)
            try check(overview(regenerated, now.addingTimeInterval(20)).brief.actionItems.contains { $0.id == recording.id },
                      "完成后的新进展应允许重新展示")
        }
        try await reopened.updateToday(recording, choice: .restore, now: now, calendar: calendar)
        try check(overview(await reopened.snapshot(), now).brief.actionItems.count == 2, "恢复单项失败")
        try await reopened.updateToday(recording, choice: .nextWeek, now: now, calendar: calendar)
        let later = await reopened.snapshot()
        try check(overview(later, day(1)).brief.setAside.count == 1 &&
                  overview(later, day(2)).brief.setAside.isEmpty, "下周一恢复时间错误")
        let quote = "我更看重语音合成质量，应该用耳机对比实际听感。"
        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: day(-12), contentHash: UUID().uuidString,
                                   ocrText: quote, textOrigin: .userInput)
        var personal = saved
        personal.captures.append(source)
        personal.cognition.settings.enabled = true
        let raw: [String: Any] = ["captureID": source.id.uuidString, "quote": quote, "fragment": 0, "speaker": "user",
            "recordedAt": source.createdAt.timeIntervalSinceReferenceDate, "sourceVersion": CaptureUnderstandingEngine.sourceVersion(source, in: personal)]
        let proof = try JSONDecoder().decode(MemoryEvidence.self, from: JSONSerialization.data(withJSONObject: raw))
        personal.cognition.stances = [.init(subjectKey: "audio", subjectLabel: "语音合成质量", statement: quote,
            kind: .principle, day: LocalDay(source.createdAt), evidence: [proof])]
        try await reopened.updateToday(audio, choice: .restore, now: now, calendar: calendar)
        var active = await reopened.snapshot()
        active.cognition = personal.cognition
        active.captures.append(source)
        try check(overview(active, now).hints.contains { $0.id == "past" && $0.sources == [source.id] }, "历史原则没有关联到当前事项")
        active.captures.removeAll { $0.id == source.id }
        try check(!overview(active, now).hints.contains { $0.id == "past" }, "已删除的认知依据仍在概览展示")
        for i in 1...3 {
            let note = try ManualMatterNote(title: "阅读器", detail: "上一阶段的工作记录", status: .progressed,
                                             eventAt: day(-i)).capture(recordedAt: day(-i))
            try await reopened.addCapture(note)
            var historical = recording
            historical.id += "-stage-\(i)"
            historical.evidenceIDs = [note.id]
            try await reopened.updateToday(historical, choice: .milestone, now: day(-i), calendar: calendar)
        }
        let learned = await reopened.snapshot()
        try check(overview(learned, now).brief.actionItems.contains { $0.reason.contains("这个时段") }, "未按不同日期学习完成习惯")
        try check(!overview(learned, now.addingTimeInterval(6 * 3600)).brief.actionItems.contains { $0.reason.contains("这个时段") }, "工作时段习惯误用到晚上")
        _ = try await reopened.deleteCapture(id: recording.evidenceIDs[0])
        try check(!overview(await reopened.snapshot(), now).brief.setAside.contains { $0.id == recording.id }, "删除来源后仍有暂放条目")
        try await commitments(now: now)
        try await overviewImprovements(now: now, calendar: calendar)
        try await todayInteractionAndBlockerTightening(now: now, calendar: calendar)
        print("PASS: Today guidance, independent status, evidence, goals, local choices, archive reopen, time windows and commitment attribution")
    }

    /// Cross-day dedupe, batch check dismissal, cross-column changes, generic-word hints and hint dismissal. Synthetic data only.
    private static func overviewImprovements(now: Date, calendar: Calendar) async throws {
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: now)! }
        var state = RecallState()
        let gamma = Topic(title: "Gamma", isProject: true)
        let delta = Topic(title: "Delta", isProject: true)
        let echo = Topic(title: "Echo", isProject: true)
        state.topicRegistry = TopicRegistry(topics: [gamma, delta, echo])
        @discardableResult
        func row(_ topic: Topic, _ title: String, _ detail: String, _ status: String, _ date: Date) -> CaptureRecord {
            let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: date, sourceAppName: "Editor",
                contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
            state.captures.append(source)
            var info = DailyItemKnowledge(topic: topic.title, kind: .matter, status: status, ownedByUser: true, quotes: [detail])
            info.topicID = topic.id
            let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [source.id], knowledge: info)
            if let i = state.dailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: date) }) {
                state.dailySummaries[i].items.append(item)
                state.dailySummaries[i].sourceCaptureIDs.append(source.id)
            } else {
                state.dailySummaries.append(DailySummary(day: calendar.startOfDay(for: date), content: detail,
                    sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item]))
            }
            return source
        }
        row(gamma, "Gamma 初稿梳理", "大模型接口初稿已梳理。", "progressed", day(-3))
        row(gamma, "Gamma 联调推进", "大模型接口联调推进中。", "progressed", day(-1))
        row(delta, "Delta 查词功能", "查词功能调试中。", "progressed", day(-1))
        row(delta, "Delta 缓存功能", "缓存功能调试中。", "progressed", day(-1))
        row(echo, "Echo 发布完成", "发布已完成。", "completed", day(-1))
        for n in 1...4 { row(Topic(title: "Old\(n)"), "旧事项 \(n)", "结果未确认", "pending", day(-1)) }
        func overview(_ value: RecallState) -> LocalBriefing.TodayOverviewData {
            LocalBriefing.todayOverviewData(in: value, matters: [], now: now, calendar: calendar)
        }
        let data = overview(state)
        let gammaItems = (data.brief.actionItems + data.brief.checks).filter { $0.topicTitle == "Gamma" }
        try check(gammaItems.count == 1 && gammaItems[0].title.contains("联调"), "跨日单线同主题没有由最新进展接替")
        try check(data.brief.actionItems.filter { $0.topicTitle == "Delta" }.count == 2, "同日多分支子项被误合并")
        try check(data.sameTopicExtraCount.values.contains(1) || data.collapsedActionItems.filter { $0.topicTitle == "Delta" }.count == 1,
                  "首屏队列没有按主题去重")
        try check(data.changes.first == "Echo 发布完成" && !data.changes.contains("Gamma 联调推进") && !data.changes.contains("Delta 查词功能"), "关键变化没有保留成果并去除左栏重复项")
        var withoutDone = state
        withoutDone.dailySummaries[withoutDone.dailySummaries.count - 1].items.removeAll { $0.knowledge?.status == "completed" || $0.title.contains("缓存") }
        try check(overview(withoutDone).changes.isEmpty && overview(withoutDone).reviewID != nil, "无成果时没有降级为最近回顾入口")

        // Closed outcome phrasing vs unfinished caveat filtering
        try check(LocalBriefing.isSelfContainedCompletedOutcome(title: "合成进度条去掉百分比并修正步数显示", detail: "已合入主干。", status: "progressed"),
                  "纯闭环结果句未被识别为已完结")
        try check(!LocalBriefing.isSelfContainedCompletedOutcome(title: "合成开关功能合并并部署生产，功能开关仍关闭", detail: "", status: "progressed"),
                  "含未完结转折尾巴的记录被误判为已完结")
        try check(!LocalBriefing.isSelfContainedCompletedOutcome(title: "合成问题已定位并修复", detail: "", status: "blocked"),
                  "受阻状态不应被判定为自动完结")
        var closedFilterState = state
        func addHistorical(_ topicName: String, _ title: String, _ detail: String, _ date: Date) {
            let topic = Topic(title: topicName)
            let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: date, sourceAppName: "Editor",
                contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
            closedFilterState.captures.append(source)
            var info = DailyItemKnowledge(topic: topic.title, kind: .matter, status: "progressed", ownedByUser: true, quotes: [detail])
            info.topicID = topic.id
            let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [source.id], knowledge: info)
            closedFilterState.dailySummaries.append(DailySummary(day: calendar.startOfDay(for: date), content: detail,
                sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item]))
        }
        addHistorical("FixClosedA", "合成气泡异常问题已定位并修复", "定位状态判断分支并完成修复。", day(-20))
        addHistorical("FixClosedB", "合成主题配色优化完成五处改动并通过测试", "五处样式统一且单测通过。", day(-22))
        addHistorical("FixCaveatA", "合成开关功能合并并部署生产，功能开关仍关闭", "生产环境默认未开启。", day(-18))
        addHistorical("FixCaveatB", "合成骨架方案已完成改造，动画效果待核验", "还需确认帧率表现。", day(-16))
        let closedFilterOverview = overview(closedFilterState)
        let allActiveAndChecks = closedFilterOverview.brief.actionItems + closedFilterOverview.brief.checks
        try check(!allActiveAndChecks.contains { $0.topicTitle == "FixClosedA" || $0.topicTitle == "FixClosedB" },
                  "标题已明确闭环且无遗留尾巴的历史进展仍掉入了待续或待核对列表")
        try check(!allActiveAndChecks.contains { $0.topicTitle == "FixCaveatA" || $0.topicTitle == "FixCaveatB" },
                  "超过 10 天没有新记录的系统待确认事项应退出今天")
        addHistorical("RecentCaveat", "服务升级完成但仍待验收", "还需核验升级结果。", day(-9))
        try check(overview(closedFilterState).brief.checks.contains { $0.topicTitle == "RecentCaveat" },
                  "冷却期内仍需验收的事项应保留")

        let checks = data.brief.checks
        try check(checks.count >= 4, "待核对数量不足以验证批量收起")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let quote = "我更看重大模型接口优化，应该先对比实际结果。"
        let origin = CaptureRecord(eventTemplate: .manualMoment, createdAt: day(-12), contentHash: UUID().uuidString,
                                   ocrText: quote, textOrigin: .userInput)
        state.captures.append(origin)
        state.cognition.settings.enabled = true
        let raw: [String: Any] = ["captureID": origin.id.uuidString, "quote": quote, "fragment": 0, "speaker": "user",
            "recordedAt": origin.createdAt.timeIntervalSinceReferenceDate, "sourceVersion": CaptureUnderstandingEngine.sourceVersion(origin, in: state)]
        let proof = try JSONDecoder().decode(MemoryEvidence.self, from: JSONSerialization.data(withJSONObject: raw))
        state.cognition.stances = [.init(subjectKey: "model", subjectLabel: "大模型接口", statement: quote,
            kind: .principle, day: LocalDay(origin.createdAt), evidence: [proof])]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())

        try check(await store.dismissTodayChecks(checks, now: now, calendar: calendar) == checks.count, "批量收起数量不符")
        let dismissed = overview(await store.snapshot())
        try check(dismissed.brief.checks.isEmpty && dismissed.brief.setAside.count >= checks.count, "批量收起后仍有待核对或未进入已处理")
        try await store.restoreTodayChecks(checks, now: now, calendar: calendar)
        try check(overview(await store.snapshot()).brief.checks.count == checks.count, "批量撤销没有恢复全部待核对")
        try await store.updateToday(checks[0], choice: .dropped, now: now, calendar: calendar)
        try await store.updateToday(checks[0], choice: .restore, now: now, calendar: calendar)
        try check(overview(await store.snapshot()).brief.checks.count == checks.count, "单条恢复失败")

        // 大模型/接口 are generic: a stance sharing only those words must not attach to the focus.
        try check(!overview(await store.snapshot()).hints.contains { $0.id == "past" }, "泛技术词误触发历史想法")
        var anchored = state
        let focusTitle = data.brief.actionItems.first?.topicTitle ?? "Gamma"
        anchored.cognition.stances[0].subjectLabel = focusTitle
        anchored.cognition.stances[0].subjectKey = focusTitle.lowercased()
        try encoder.encode(anchored).write(to: storage.stateURL)
        let second = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        // Cognition is injected in memory, as above; the store only owns captures and the dismissal record.
        func current() async -> LocalBriefing.TodayOverviewData {
            var active = await second.snapshot()
            active.cognition = anchored.cognition
            return overview(active)
        }
        let shown = await current()
        guard let hint = shown.hints.first(where: { $0.id == "past" }) else { throw Failure(errorDescription: "主题重合的历史想法没有展示") }
        let focus = shown.brief.actionItems.first
        try await second.dismissTodayHint(hint, focus: focus, now: now)
        try check(!(await current()).hints.contains { $0.id == "past" }, "不相关没有立即隐藏")
        try await second.restoreTodayHint(hint, focus: focus)
        try check((await current()).hints.contains { $0.id == "past" }, "撤销不相关没有恢复提示")
        try await second.dismissTodayHint(hint, focus: focus, now: now)
        func dismissalCount(_ value: RecallState) throws -> Int {
            let json = try JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any]
            return (json?["dismissedTodayHints"] as? [String: Any])?.count ?? 0
        }
        try check(try dismissalCount(await second.snapshot()) == 1, "忽略记录没有落盘")
        _ = try await second.deleteCapture(id: origin.id)
        try check(try dismissalCount(await second.snapshot()) == 0, "删除来源后忽略记录没有清理")
    }

    private static func commitments(now: Date) async throws {
        var state = RecallState()
        func chat(_ channel: String, _ app: String, kind: String = "commitment", status: String = "pending", seconds: Double) throws {
            var r = CaptureRecord(eventTemplate: .manualMoment, createdAt: now.addingTimeInterval(seconds), sourceAppName: app,
                windowTitle: channel, contentHash: UUID().uuidString, ocrText: "我会确认接口定义", textOrigin: .screenOCR)
            let fact: [String: Any] = ["id": "x", "subject": "确认接口定义", "detail": "我会确认接口定义", "kind": kind,
                "status": status, "actor": "other", "speaker": "other", "evidence": [["blockID": r.id.uuidString + ":0:0", "quote": "我会确认接口定义"]]]
            let payload: [String: Any] = ["processorVersion": CaptureUnderstandingEngine.version, "sourceVersions": [r.id.uuidString, CaptureUnderstandingEngine.sourceVersion(r, in: state)],
                "createdAt": now.timeIntervalSinceReferenceDate, "facts": [fact], "coveredBlockCount": 1, "uncertainBlockCount": 0]
            r.understanding = try JSONDecoder().decode(CaptureUnderstanding.self, from: JSONSerialization.data(withJSONObject: payload))
            state.captures.append(r)
        }
        try chat("A", "Chat", seconds: -100)
        try chat("A", "Chat", status: "completed", seconds: -80)
        try chat("B", "Chat", seconds: -60)
        try chat("C", "Chat", kind: "request", seconds: -30)
        try chat("工作", "ChatGPT", seconds: -20)
        try check(LocalBriefing.commitments(in: state, now: now).map(\.counterpart) == ["B"], "跨会话串项或错误承诺归属")
        try chat("A", "Chat", seconds: -5)
        try check(LocalBriefing.commitments(in: state, now: now).map(\.counterpart) == ["A", "B"], "历史结案覆盖新承诺")
    }

    /// Verifies tightened AI blocker gate, manual completion closing same-day multi-branch topics,
    /// reversible one-click unblock, and inline progress superseding without duplicates. Synthetic data only.
    private static func todayInteractionAndBlockerTightening(now: Date, calendar: Calendar) async throws {
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: now)! }
        var state = RecallState()
        let cleanup = Topic(title: "磁盘清理合成主题", isProject: true)
        let research = Topic(title: "代理通信研究主题", isProject: true)
        let verify = Topic(title: "短信推送优化主题", isProject: true)
        let unstarted = Topic(title: "日志同步需求主题", isProject: true)
        let realBlock = Topic(title: "发布运价校验主题", isProject: true)
        state.topicRegistry = TopicRegistry(topics: [cleanup, research, verify, unstarted, realBlock])

        @discardableResult
        func row(_ topic: Topic, _ title: String, _ detail: String, _ status: String, _ date: Date) -> CaptureRecord {
            let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: date, sourceAppName: "Editor",
                contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
            state.captures.append(source)
            var info = DailyItemKnowledge(topic: topic.title, kind: .matter, status: status, ownedByUser: true, quotes: [detail])
            info.topicID = topic.id
            let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [source.id], knowledge: info)
            if let i = state.dailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: date) }) {
                state.dailySummaries[i].items.append(item)
                state.dailySummaries[i].sourceCaptureIDs.append(source.id)
            } else {
                state.dailySummaries.append(DailySummary(day: calendar.startOfDay(for: date), content: detail,
                    sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item]))
            }
            return source
        }

        // Same-day multi-branch topic: one real failure blocker + one unrelated sub-item on the same day.
        row(cleanup, "目录删除失败", "执行目录清理失败，权限不足导致无法删除。", "blocked", day(-2))
        row(cleanup, "旧配置核对", "旧配置目录正在整理中。", "progressed", day(-2))
        // False-positive AI "blocked" items that must be downgraded calmly.
        row(research, "代理通信机制研究", "代理通信机制进入研究阶段。", "blocked", day(-2))
        row(verify, "推送结果核实", "改造通过测试但推送结果未核实。", "blocked", day(-2))
        row(unstarted, "操作日志需求", "操作日志需求尚未出现实现结果。", "blocked", day(-2))
        row(Topic(title: "交互提示主题"), "确认提示", "执行删除时终端因文件数较多弹出确认提示。", "blocked", day(-2))
        // Genuine external failure blocker that must remain blocked.
        row(realBlock, "发布运价校验", "改期受历史运价匹配失败阻塞。", "blocked", day(-2))

        func overview(_ value: RecallState) -> LocalBriefing.TodayOverviewData {
            LocalBriefing.todayOverviewData(in: value, matters: [], now: now, calendar: calendar)
        }

        let initial = overview(state)
        let blockedTopics = Set(initial.brief.actionItems.filter { $0.status == .blocked }.compactMap(\.topicTitle))
        try check(blockedTopics == ["磁盘清理合成主题", "发布运价校验主题"],
                  "AI 误标受阻未收紧或误伤真实阻塞，实际受阻：\(blockedTopics)")
        let verifyItem = initial.brief.actionItems.first { $0.topicTitle == "短信推送优化主题" }
        try check(verifyItem?.stage == .validation && verifyItem?.status != .blocked,
                  "未核实事项应归为待验收而非卡住了")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())

        // 1. One-click unblock on a multi-branch blocked item immediately removes blocked state & is reversible.
        guard let blockedCleanup = overview(await store.snapshot()).brief.actionItems.first(where: {
            $0.topicTitle == "磁盘清理合成主题" && $0.status == .blocked
        }) else {
            throw Failure(errorDescription: "缺少多分支受阻测试项")
        }
        try await store.updateToday(blockedCleanup, choice: .unblock, now: now, calendar: calendar)
        let afterUnblock = overview(await store.snapshot())
        let unblockedItem = afterUnblock.brief.actionItems.first { $0.id == blockedCleanup.id }
        try check(unblockedItem != nil && unblockedItem?.status == .progressed && unblockedItem?.stage != .blocked,
                  "一键解除阻碍后卡片仍保持受阻状态")
        // Survives archive reopen and reverses cleanly.
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let afterReopen = overview(await reopened.snapshot()).brief.actionItems.first { $0.id == blockedCleanup.id }
        try check(afterReopen?.status == .progressed, "解除阻碍状态重启后丢失")
        try await reopened.updateToday(blockedCleanup, choice: .restoreBlocker, now: now, calendar: calendar)
        let afterUndoUnblock = overview(await reopened.snapshot()).brief.actionItems.first { $0.id == blockedCleanup.id }
        try check(afterUndoUnblock?.status == .blocked, "撤销解除阻碍后未恢复受阻状态")

        // 2. Inline progress update supersedes the old multi-branch card without duplicating or harming sibling branch,
        //    and deleting the manual note restores the original card.
        let revisionBeforeProgress = await reopened.currentArchiveRevision()
        let progressRecord = try await reopened.addManualMatter(
            ManualMatterNote(title: "磁盘清理合成主题", detail: "已解决权限并删完大目录，下一步检查残留。", status: .progressed, eventAt: now),
            superseding: blockedCleanup, now: now
        )
        let revisionAfterProgress = await reopened.currentArchiveRevision()
        try check(revisionAfterProgress == (revisionBeforeProgress &+ 1), "原地更新进展和替换旧卡片应共用一次存储提交")
        let afterInline = overview(await reopened.snapshot()).brief.actionItems.filter { $0.topicTitle == "磁盘清理合成主题" }
        try check(!afterInline.contains { $0.id == blockedCleanup.id }, "原地更新进展后旧受阻子项仍重复出现")
        try check(afterInline.contains { $0.fullDetail.contains("下一步检查残留") } && afterInline.contains { $0.title.contains("旧配置核对") },
                  "原地更新进展未展示新进展或误伤同日另一子项")
        _ = try await reopened.deleteCapture(id: progressRecord.id)
        let afterDeleteNote = overview(await reopened.snapshot()).brief.actionItems.filter { $0.topicTitle == "磁盘清理合成主题" }
        try check(afterDeleteNote.contains { $0.id == blockedCleanup.id }, "删除原地进展记录后旧卡片未自动恢复")

        // 3. Explicit manual "做完了" note closes all earlier slices under a same-day multi-branch topic,
        //    and deleting that completion note restores them.
        let doneRecord = try await reopened.addManualMatter(
            ManualMatterNote(title: "磁盘清理合成主题", detail: "已完成。", status: .completed, eventAt: now),
            now: now
        )
        let afterManualDone = overview(await reopened.snapshot()).brief.actionItems.filter { $0.topicTitle == "磁盘清理合成主题" }
        try check(afterManualDone.isEmpty, "手动记下“做完了”后，同主题多分支旧卡片仍残留在今天概览")
        _ = try await reopened.deleteCapture(id: doneRecord.id)
        let afterDeleteDone = overview(await reopened.snapshot()).brief.actionItems.filter { $0.topicTitle == "磁盘清理合成主题" }
        try check(afterDeleteDone.count == 2, "删除手动完成记录后，原主题未完成项未恢复")

        // 4. User-authored manual "卡住了" note is always respected regardless of text phrasing.
        _ = try await reopened.addManualMatter(
            ManualMatterNote(title: "手工卡住主题", detail: "方案讨论中先记一下", status: .blocked, eventAt: now),
            now: now
        )
        let manualBlocked = overview(await reopened.snapshot()).brief.actionItems.first { $0.topicTitle == "手工卡住主题" }
        try check(manualBlocked?.status == .blocked, "用户手动标记的卡住了被错误降级")

        // 5. Concise headline strips deep filesystem container paths, filler prefixes, and long clauses cleanly.
        let pathHeadline = LocalBriefing.conciseHeadline("目前进入 WPS Office 的 Group Containers/UBF8T346G9.Office/SolutionPackages 后执行目录删除，终端弹出确认提示")
        try check(!pathHeadline.contains("Group Containers/") && pathHeadline.contains("SolutionPackages") && pathHeadline.count <= 37,
                  "精炼标题未压缩冗长路径或超长截断异常：\(pathHeadline)")
        let urlHeadline = LocalBriefing.conciseHeadline("核对 https://example.com/a/b/c 验收页")
        try check(urlHeadline.contains("https://example.com/a/b/c"), "精炼标题误截断了 URL：\(urlHeadline)")

        // 6. Blocked badge parity: multiple blocked items (even in the same topic) are never folded out of collapsedActionItems.
        var parityState = RecallState()
        let sharedTopic = Topic(title: "共享阻塞合成主题", isProject: true)
        parityState.topicRegistry = TopicRegistry(topics: [sharedTopic])
        func addParityRow(_ title: String, _ detail: String, _ status: String, _ date: Date) {
            let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: date, sourceAppName: "Editor",
                contentHash: UUID().uuidString, ocrText: detail, textOrigin: .userInput)
            parityState.captures.append(source)
            var info = DailyItemKnowledge(topic: sharedTopic.title, kind: .matter, status: status, ownedByUser: true, quotes: [detail])
            info.topicID = sharedTopic.id
            let item = DailySummaryItem(section: .progress, title: title, detail: detail, evidenceIDs: [source.id], knowledge: info)
            if let i = parityState.dailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: date) }) {
                parityState.dailySummaries[i].items.append(item)
                parityState.dailySummaries[i].sourceCaptureIDs.append(source.id)
            } else {
                parityState.dailySummaries.append(DailySummary(day: calendar.startOfDay(for: date), content: detail,
                    sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item]))
            }
        }
        addParityRow("接口鉴权失败", "调用外部接口返回 403 权限不足导致阻塞。", "blocked", day(-1))
        addParityRow("数据库迁移冲突", "脚本执行报错冲突无法继续。", "blocked", day(-1))
        addParityRow("文档整理", "接口文档正在整理。", "progressed", day(-1))
        addParityRow("旧发布核对", "此前版本更新已推进。", "progressed", day(-8))
        let parityOverview = LocalBriefing.todayOverviewData(in: parityState, matters: [], now: now, calendar: calendar, collapsedMatterLimit: 1)
        let fullBlocked = parityOverview.brief.actionItems.filter(\.isBlocked).count
        let visibleBlocked = parityOverview.collapsedActionItems.filter(\.isBlocked).count
        try check(fullBlocked == 2 && visibleBlocked == 2,
                  "首屏折叠隐藏了阻塞项，导致徽标数(\(fullBlocked))与展示数(\(visibleBlocked))不一致")

        // 7. Check rationale explains why each item is in "这几件做完了吗？" in plain language, and "还在做" (keepOpen) returns it to active reversibly.
        guard let staleCheck = parityOverview.brief.checks.first else {
            throw Failure(errorDescription: "缺少 8 天无更新的待确认测试项")
        }
        let reason = staleCheck.checkReason(now: now, calendar: calendar)
        try check(reason.contains("8 天") && !reason.contains("系统判断") && !reason.contains("建议结案"),
                  "待确认判断依据应保持自然事实表达：\(reason)")

        let parityRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parityRoot) }
        let parityStorage = try RecallStorage(rootURL: parityRoot)
        try encoder.encode(parityState).write(to: parityStorage.stateURL)
        let parityStore = try FileMemoryStore(storage: parityStorage, deferMaintenance: true, credentials: InMemoryCredentialStore())

        try await parityStore.updateToday(staleCheck, choice: .keepOpen, now: now, calendar: calendar)
        let afterKeepOpen = LocalBriefing.todayOverviewData(in: await parityStore.snapshot(), matters: [], now: now, calendar: calendar)
        try check(afterKeepOpen.brief.checks.isEmpty && afterKeepOpen.brief.actionItems.contains { $0.id == staleCheck.id },
                  "点击「还在做」后事项未从待确认移回活跃列表")
        let parityReopened = try FileMemoryStore(storage: parityStorage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let afterKeepOpenReopen = LocalBriefing.todayOverviewData(in: await parityReopened.snapshot(), matters: [], now: now, calendar: calendar)
        try check(afterKeepOpenReopen.brief.actionItems.contains { $0.id == staleCheck.id }, "「还在做」选择重启后丢失")
        try await parityReopened.updateToday(staleCheck, choice: .restore, now: now, calendar: calendar)
        let afterUndoKeepOpen = LocalBriefing.todayOverviewData(in: await parityReopened.snapshot(), matters: [], now: now, calendar: calendar)
        try check(afterUndoKeepOpen.brief.checks.contains { $0.id == staleCheck.id }, "撤销「还在做」未恢复回待确认队列")

        // 8. Inbox dismissal undo restores AttentionNotice cleanly.
        try await parityReopened.updateAttentionSettings(limit: 0)
        let notice = AttentionNotice(kind: .dailyReview, title: "合成收件箱测试", body: "用于验证撤回")
        _ = try await parityReopened.admitAttention(notice, now: now)
        try await parityReopened.dismissAttention([notice.id])
        try check((await parityReopened.snapshot()).attentionInbox.isEmpty, "收件箱清除失败")
        try await parityReopened.restoreAttention([notice])
        try check((await parityReopened.snapshot()).attentionInbox.contains { $0.id == notice.id }, "撤销收件箱移除失败")
    }
}
