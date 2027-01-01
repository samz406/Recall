import Foundation

extension LocalBriefing.ResumeItem {
    /// Unified blocked predicate shared by badge counts, first-screen visibility, and card actions.
    public var isBlocked: Bool {
        status == .blocked || stage == .blocked
    }

    /// Plain-language system rationale explaining why this item appeared in "这几件做完了吗？".
    public func checkReason(now: Date = .now, calendar: Calendar = .current) -> String {
        let age = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
        if kind == .waitingOnOthers {
            if age > 0 {
                return RecallLocalization.both("系统判断：\(age) 天未见对方新进展，建议确认是否已闭环", "System note: no update from others for \(age)d — check if closed")
            }
            return RecallLocalization.both("系统判断：等待结果已较久，建议确认是否已闭环", "System note: waiting for a while — check if closed")
        }
        if stage == .unconfirmed {
            if age >= 2 {
                return RecallLocalization.both("系统判断：\(age) 天前记录且未见明确结果，建议确认现状", "System note: logged \(age)d ago with no clear outcome — check status")
            }
            return RecallLocalization.both("系统判断：上次记录未见明确结果，建议确认现状", "System note: last record had no clear outcome — check status")
        }
        if stage == .validation && age >= 3 {
            return RecallLocalization.both("系统判断：待验收已 \(age) 天无新进展，建议结案", "System note: in verification for \(age)d with no updates — ready to close?")
        }
        if stage == .local && age >= 3 {
            return RecallLocalization.both("系统判断：本地提交已 \(age) 天无后续，建议结案", "System note: committed locally \(age)d ago with no follow-up — ready to close?")
        }
        if age >= 1 {
            return RecallLocalization.both("系统判断：\(age) 天无新进展，建议结案", "System note: \(age)d with no new progress — ready to close?")
        }
        return RecallLocalization.both("系统判断：久未更新，建议确认是否已结案", "System note: stale item — check if it can be closed")
    }
}

extension LocalBriefing {
    public enum Moment: Sendable, Equatable {
        case morning, working, evening
        static func at(_ hour: Int) -> Self { hour < 11 ? .morning : hour < 18 ? .working : .evening }
    }

    public enum Stage: String, Sendable {
        case blocked, validation, development, local, unconfirmed, pending, ongoing, waiting, condition, running
        public var title: String {
            switch self {
            case .blocked: RecallLocalization.both("卡住了", "Blocked")
            case .validation: RecallLocalization.both("待验收", "Verify")
            case .development: RecallLocalization.both("待开发", "To build")
            case .local: RecallLocalization.both("本地提交", "Committed locally")
            case .unconfirmed: RecallLocalization.both("未确认", "Unconfirmed")
            case .pending: RecallLocalization.both("待处理", "To do")
            case .ongoing: RecallLocalization.both("推进中", "In progress")
            case .waiting: RecallLocalization.both("等回复", "Reply")
            case .condition: RecallLocalization.both("等外部条件", "Dependency")
            case .running: RecallLocalization.both("任务运行中", "Running")
            }
        }
    }

    public struct Hint: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var text: String
        public var sources: [UUID]
    }

    public static func shortText(_ text: String) -> String {
        let cleaned = text.replacingOccurrences(of: #"(?i)(?:commit\s*)?\b(?=[a-f0-9]*[0-9])(?=[a-f0-9]*[a-f])[a-f0-9]{7,40}\b"#,
                                                 with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? text : cleaned
    }

    static func aiConversation(_ record: CaptureRecord) -> Bool {
        let surface = [record.sourceBundleIdentifier, record.sourceAppName, record.windowTitle].compactMap { $0 }.joined(separator: " ")
        return surface.range(of: #"(?i)chatgpt|openai|claude|anthropic|gemini|grok|copilot|codex|deepseek|通义千问|豆包|文心一言|kimi|chatbox|cursor|\borca\b|perplexity|build agents|AI 助手"#, options: .regularExpression) != nil
    }

    static func assistantRequest(_ text: String) -> Bool {
        text.range(of: #"(?i)(?:向|让|问|请|等|等待|交给|ask |wait for )\s*(?:AI|助手|ChatGPT|Claude|Gemini|Grok|Codex|Orca|DeepSeek|Copilot)|(?:相关问题|相关事项)$|^(?:请你|帮我|麻烦你)(?:分析|修改|翻译|生成|看看)"#, options: .regularExpression) != nil
    }

    private static let genuineBlockerPattern = #"阻塞|阻碍|受阻|卡住|卡在|失败|报错|异常|超时|拒绝|无法|不能|不可用|不支持|无权限|权限不足|缺少|缺失|依赖未|冲突|崩溃|挂了|断开|未通过|不通过|打回|拦截|\b(?:403|404|500|502|503|504)\b|command not found|permission denied|\berror\b|\bfail(?:ed|ure)?\b|\bblocked\b|\btimeout\b|\bdenied\b"#

    private static let nonBlockerPendingPattern = #"尚未出现实现结果|尚未实现|尚未进入.{0,8}开发|尚未开始|待开发|弹出确认提示|等待确认是否继续"#

    private static let nonBlockerProgressPattern = #"进入研究阶段|调研中|研究中|排查中|分析中|讨论中|方案阶段|未核实|待核实|待验收|待验证|待确认|结果未确认|尚未确认|未见(?:完成|实现)?结果"#

    /// Tightens AI-assigned "blocked" statuses so research, unverified results, unstarted work, or routine
    /// confirmation prompts do not trigger red "卡住了" alarms. Explicit user-authored manual notes are always respected.
    public static func effectiveStatus(rawStatus: String, text: String, isManualNote: Bool) -> String {
        guard rawStatus == "blocked", !isManualNote else { return rawStatus }
        if text.range(of: genuineBlockerPattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return "blocked"
        }
        if text.range(of: nonBlockerPendingPattern, options: .regularExpression) != nil {
            return "pending"
        }
        if text.range(of: nonBlockerProgressPattern, options: .regularExpression) != nil {
            return "progressed"
        }
        return "blocked"
    }

    static func classify(_ status: String, _ text: String) -> Stage {
        if status == "blocked" { return .blocked }
        if status == "waiting" {
            if text.range(of: "构建中|队列中|部署中|任务已启动|正在运行|running job", options: .regularExpression) != nil { return .running }
            if text.range(of: "权限|授权|依赖|凭证|外部条件|审批", options: .regularExpression) != nil { return .condition }
            return .waiting
        }
        if text.range(of: "待验收|待实测|仍需验收|待核对原型|待上线验证|尚待线上验证|待浏览器验证|仍需实际听感|待验证|未核实|待核实", options: .regularExpression) != nil { return .validation }
        if text.range(of: "已本地提交|已在本地提交|已形成本地提交|本地已提交|本地提交完成", options: .regularExpression) != nil,
           text.range(of: "已推送|已合并|已上线", options: .regularExpression) == nil { return .local }
        if text.range(of: "结果未确认|尚未确认|未见完成记录|未单独确认|缺少.{0,6}回执|没有后续.{0,6}回执|尚无回执|不确定是否|尚无明确", options: .regularExpression) != nil { return .unconfirmed }
        if text.range(of: "待开发|尚未进入.{0,8}开发|尚未实现|尚未编码|代码未改|尚未进入代码", options: .regularExpression) != nil { return .development }
        return status == "pending" ? .pending : .ongoing
    }

    /// Narrow, evidence-backed suggestions are UI text only, never written as user commitments.
    static func suggestion(_ item: ResumeItem) -> String {
        if let step = item.nextAction { return shortText(step) }
        let subject = item.topicTitle ?? shortText(item.title)
        switch item.stage {
        case .local: return RecallLocalization.both("先核对远端提交，再决定是否推进发布", "Check the remote commit before planning a release")
        case .validation: return RecallLocalization.both("核对「\(subject)」的验收结果", "Check acceptance for \(subject)")
        case .development: return RecallLocalization.both("确认「\(subject)」的开发范围与起点", "Confirm where to start implementing \(subject)")
        case .blocked: return RecallLocalization.both("确认「\(subject)」的阻碍是否已解除", "Check whether \(subject) is still blocked")
        case .unconfirmed: return RecallLocalization.both("核对「\(subject)」的最新状态", "Check the status of \(subject)")
        case .pending: return RecallLocalization.both("继续推进「\(subject)」", "Continue working on \(subject)")
        default: return RecallLocalization.both("接着处理「\(subject)」", "Resume \(subject)")
        }
    }

    struct Ranking {
        var goals: [PeriodReviewFromDaily.EditorialGoal]
        var moment: Moment
        var history: [String: [TodayDecision]]
        let today: Date
        let calendar: Calendar
        let now: Date
        init(state: RecallState, now: Date, calendar: Calendar, allowed: Set<UUID>) {
            self.calendar = calendar
            self.now = now
            today = calendar.startOfDay(for: now)
            moment = Moment.at(calendar.component(.hour, from: now))
            goals = PeriodReviewFromDaily.EditorialGoal.active(in: state, period: ReviewPeriod(start: today, end: now.addingTimeInterval(1), timeZoneIdentifier: calendar.timeZone.identifier))
            let recent = state.todayDecisions.values.filter {
                $0.updated <= now && now.timeIntervalSince($0.updated) < 56 * 86400 && $0.sources.isSubset(of: allowed)
            }
            history = Dictionary(grouping: recent, by: \.topicHash)
        }

        func scored(_ original: ResumeItem, decision: TodayDecision?) -> ResumeItem {
            var item = original
            item.vote = decision?.vote
            let days = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: item.date), to: today).day ?? 0)
            var score = max(0, 7 - days)
            var reasons: [String] = []
            if item.hasUserNextStep { reasons.append(RecallLocalization.both("你亲自留了下一步", "You pinned this next step")) }
            if item.status == .blocked { reasons.append(RecallLocalization.both("有阻碍需要确认", "A blocker was recorded")) }
            if item.stage == .validation || item.stage == .local {
                score += 4
                reasons.append(RecallLocalization.both("已有成果可核对", "There is a concrete result to check"))
            }
            if item.nextAction != nil { score += 2 }
            if !goals.isEmpty {
                let terms = ThinkingEvidence.terms([item.topicTitle ?? "", item.title, item.fullDetail].joined(separator: " "))
                let matched = goals.contains { goal in
                    switch goal.scope {
                    case .global: break
                    case .project:
                        guard let id = goal.scopeID, item.topicID == id || item.topicID == "topic:" + id else { return false }
                    case .conversation: return false
                    default: guard item.category == goal.scope.rawValue else { return false }
                    }
                    let matches = terms.intersection(goal.terms)
                    return matches.count >= 2 || matches.contains { $0.count >= 4 }
                }
                if matched {
                    score += 15
                    reasons.append(RecallLocalization.both("与已记录的长期目标相关", "Related to a saved goal"))
                }
            }
            let observations = history[item.topicHash] ?? []
            let completions = observations.filter { event in event.completionHour.map { Moment.at($0) == moment } == true }
            if Set(completions.map { calendar.startOfDay(for: $0.updated) }).count >= 3 {
                score += 5
                reasons.append(RecallLocalization.both("你在这个时段多次完成同主题事项", "You often finish this topic around this time"))
            }
            // A repeated explicit dismissal is a weak, reversible preference. Never hide a new task.
            if item.vote == nil, !item.hasUserNextStep, !item.isBlocked {
                let dismissedDays = Set(observations.compactMap { event -> Date? in
                    guard event.disposition == .dropped, now.timeIntervalSince(event.updated) < 21 * 86400 else { return nil }
                    return calendar.startOfDay(for: event.updated)
                })
                if dismissedDays.count >= 2 { score -= min(6, dismissedDays.count * 2) }
            }
            let learned = observations.reduce(0) { $0 + ($1.vote == .prefer ? 1 : $1.vote == .demote ? -1 : 0) }
            score += min(8, max(-8, learned * 2))
            if item.vote == .prefer || (learned > 0 && item.vote != .demote) { reasons.append(RecallLocalization.both("你倾向优先处理这类事", "You preferred this topic")) }
            if item.vote == .prefer { score += 35 }
            if item.vote == .demote { score -= 35 }
            if moment == .evening && item.stage == .validation { score += 3 }
            if moment == .morning && item.nextAction != nil { score += 3 }
            if reasons.isEmpty {
                reasons.append(item.nextAction != nil ? RecallLocalization.both("已有明确下一步", "Next step recorded") :
                    RecallLocalization.both("上次进展仍可接续", "Recent work you can resume"))
            }
            item.reason = reasons.prefix(2).joined(separator: " · ")
            item.score = score
            return item
        }
    }

    static func precedes(_ a: ResumeItem, _ b: ResumeItem) -> Bool {
        // Keep explicit pins, due reminders and blockers protected. Feedback can reorder ordinary work.
        let left = min(a.priorityRank, 3), right = min(b.priorityRank, 3)
        if left != right { return left < right }
        if a.kind == .dueReminder && b.kind == .dueReminder && a.date != b.date { return a.date < b.date }
        let sa = a.score + (a.priorityRank == 3 ? 9 : 0)
        let sb = b.score + (b.priorityRank == 3 ? 9 : 0)
        if sa != sb { return sa > sb }
        if a.date != b.date { return a.date > b.date }
        return a.id < b.id
    }
}

extension LocalBriefing {
    package static func feature(_ title: String, topic: String?) -> String {
        let key = DailyKnowledgeEngine.topicKey(title)
        let name = DailyKnowledgeEngine.topicKey(topic ?? "")
        let stem = key.replacingOccurrences(of: #"^(?:我将|计划|实施|推进|完成|修复)|(?:已完成|已提交|已发布|已上线|已修复|待验收|待处理|已取消|进行中|待实现|受阻|暂缓|待开发|已解决|已合并|仍未完成)+$"#, with: "", options: .regularExpression)
        return stem.isEmpty ? name : stem
    }
}

extension LocalBriefing.TodayOverviewData {
    mutating func addContext(in state: RecallState, records: [CaptureRecord], now: Date, calendar: Calendar) {
        let live = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let today = calendar.startOfDay(for: now)
        let latest = state.dailySummaries.filter { $0.day <= now }.max { $0.day < $1.day }
        if let latest {
            reviewID = latest.id
            var seen = Set<String>()
            let entries = latest.items.filter { row in
                guard let info = row.knowledge, info.ownedByUser, info.kind != .reference, !row.evidenceIDs.isEmpty,
                      row.evidenceIDs.allSatisfy({ live[$0] != nil }), !LocalBriefing.assistantRequest(row.title)
                else { return false }
                if row.title.range(of: "例行构建|本地构建成功|成功构建启动|网络接口状态检查|仓库同步完成", options: .regularExpression) != nil,
                   !row.title.contains("失败"), info.status != "blocked" { return false }
                return ["completed", "progressed", "inProgress", "blocked"].contains(info.status)
            }
            // Finished work always reads as a result. Open work already on the left is not repeated on the right.
            let visible = collapsedActionItems.filter { $0.kind == .openMatter }
            func repeatsVisibleItem(_ row: DailySummaryItem) -> Bool {
                let name = DailyKnowledgeEngine.topicKey(row.title)
                guard !name.isEmpty else { return false }
                return visible.contains { item in
                    let sameTopic = row.knowledge?.topicID.map { item.topicID?.hasSuffix($0.uuidString) == true } == true ||
                        (row.knowledge?.topic).map { !$0.isEmpty && DailyKnowledgeEngine.topicKey($0) == DailyKnowledgeEngine.topicKey(item.topicTitle ?? "") } == true
                    let other = DailyKnowledgeEngine.topicKey(item.title)
                    return sameTopic && !other.isEmpty && (name == other || name.contains(other) || other.contains(name))
                }
            }
            for row in entries.filter({ $0.knowledge?.status == "completed" }) + entries.filter({ $0.knowledge?.status != "completed" && !repeatsVisibleItem($0) }) {
                let title = LocalBriefing.shortText(row.title)
                guard seen.insert(DailyKnowledgeEngine.topicKey(row.knowledge?.topic ?? title)).inserted else { continue }
                changes.append(title)
                if changes.count == 3 { break }
            }
        }
        // Only compare independent, registered projects. Two labels alone do not prove a pattern.
        let candidates = brief.actionItems + brief.checks
        let registry = state.topicRegistry
        for stage in [LocalBriefing.Stage.validation, .local, .development] {
            var projects: [String] = [], sources: [UUID] = []
            for item in candidates where item.stage == stage {
                guard let parent = registry.resolvedTopic(id: item.topicID ?? "", fallbackTitle: item.topicTitle)?.parentID,
                      let project = registry.topic(id: parent), project.isProject,
                      !projects.contains(project.title), let id = item.evidenceIDs.first, !sources.contains(id) else { continue }
                projects.append(project.title)
                sources.append(id)
            }
            guard projects.count >= 2 else { continue }
            let names = projects.prefix(3).joined(separator: "、")
            let question = stage == .validation ? RecallLocalization.both("能否共用一份验收清单？", "Could a shared acceptance checklist help?") :
                RecallLocalization.both("是否有可以共用的下一步？", "Could these share a next step?")
            hints.append(.init(id: "shared", title: RecallLocalization.both("跨项目线索", "Across projects"),
                text: RecallLocalization.both("\(names) 都有「\(stage.title)」的记录。", "\(names) share the stage “\(stage.title)”. ") + question, sources: Array(sources.prefix(3))))
            break
        }
        defer {
            hints.removeAll { state.dismissedTodayHints[LocalBriefing.hintDismissalKey($0, focus: brief.actionItems.first)] != nil }
        }
        guard state.cognition.settings.isRunningAllowed, !state.cognition.settings.disabledKinds.contains(.bridge),
              let focus = brief.actionItems.first else { return }
        let text = [focus.topicTitle ?? "", focus.title, focus.fullDetail].joined(separator: " ")
        let summaries = Set(state.dailySummaries.map(\.id))
        for stance in state.cognition.stances.sorted(by: { $0.day.sortKey > $1.day.sortKey }).prefix(160) {
            guard stance.day.date < today, stance.supersededBy == nil,
                  stance.kind == .principle || state.cognition.analysis.permits(stance, records: live),
                  !stance.evidence.isEmpty, Set(stance.originSummaryIDs).isSubset(of: summaries),
                  ThinkingEvidence.acceptable(stance.statement),
                  anchoredToFocus(stance, focus: focus, text: text),
                  stance.evidence.allSatisfy({ ev in
                      guard let record = live[ev.captureID], ev.recordedAt < today, !focus.evidenceIDs.contains(ev.captureID),
                            state.cognition.analysis.labels[ThinkingAnalysis.key(ev)]?.personal != false,
                            ThinkingEvidence.personal(ev, records: live, cognition: state.cognition) else { return false }
                      return ev.sourceVersion == CaptureUnderstandingEngine.sourceVersion(record, in: state)
                  }) else { continue }
            let subject = focus.topicTitle ?? focus.title
            let quote = PrivacyEngine().redact(stance.statement)
            hints.append(.init(id: "past", title: RecallLocalization.both("之前的想法 · ", "Earlier thought · ") + stance.day.date.formatted(date: .abbreviated, time: .omitted),
                text: RecallLocalization.both("「\(quote)」这对现在的「\(subject)」还适用吗？", "“\(quote)” Does this still apply to \(subject)?"),
                sources: stance.evidence.map(\.captureID)))
            break
        }
    }
}

extension LocalBriefing.TodayOverviewData {
    /// A past thought is only offered when it is about the focus topic itself, or shares at least two
    /// distinctive domain words with it. Generic technical words never count.
    fileprivate func anchoredToFocus(_ stance: StanceSnapshot, focus: LocalBriefing.ResumeItem, text: String) -> Bool {
        let label = DailyKnowledgeEngine.topicKey(stance.subjectLabel)
        let names = [focus.topicTitle, focus.title].compactMap { $0 }.map(DailyKnowledgeEngine.topicKey).filter { !$0.isEmpty }
        if ThinkingEvidence.distinctiveTerms(stance.subjectLabel).count > 0, label.count >= 2,
           names.contains(where: { $0.contains(label) || label.contains($0) }) { return true }
        return ThinkingEvidence.distinctiveOverlap(stance.statement, text) >= 2
    }
}
