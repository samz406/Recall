import Foundation

public enum WeeklyRating: String, Codable, CaseIterable, Sendable {
    case important, unimportant, incorrect
    public var title: String {
        switch self {
        case .important: RecallLocalization.both("重要", "Important")
        case .unimportant: RecallLocalization.both("不重要", "Less important")
        case .incorrect: RecallLocalization.both("判断错误", "Incorrect")
        }
    }
}

public extension WeeklyReport {
    var usesWeeklyBrief: Bool {
        isReadable && editedMarkdown == nil && template.kind == .personal && !period.isLongReview
            && template.sections == ReviewSection.allCases && template.headings.isEmpty
            && dailySynthesisVersion != nil && !items.isEmpty && !sourceVersions.isEmpty
    }

    func readingMarkdown(in state: RecallState, full: Bool = false) -> String {
        guard usesWeeklyBrief else { return markdown(in: state) }
        if full {
            let base = markdown(in: state)
            let appendix = supplementaryMarkdown
            guard !appendix.isEmpty else { return base }
            return base + "\n\n## " + RecallLocalization.both("补充记录", "Additional records") + "\n\n" + appendix
        }
        let brief = WeeklyBrief(report: self, in: state)
        let body = brief.lines.isEmpty ? RecallLocalization.both("本期只有补充记录或已隐藏事项。", "Only supplementary or hidden items this week.") : brief.markdown
        return "# \(displayName)\n\n\(period.label)\n\n" + body
    }
}

extension FileMemoryStore {
    public func rateWeeklyItem(reportID: UUID, itemID: String, rating: WeeklyRating?) throws {
        guard let index = state.weeklyReports.firstIndex(where: { $0.id == reportID }),
              state.weeklyReports[index].usesWeeklyBrief,
              state.weeklyReports[index].items.contains(where: { $0.id == itemID }) else {
            throw WeeklyReviewError.changedSources
        }
        let before = state
        var ratings = state.weeklyReports[index].weeklyRatings ?? [:]
        ratings[itemID] = rating
        state.weeklyReports[index].weeklyRatings = ratings.isEmpty ? nil : ratings
        do { try persistReviewState(invalidateAnalysis: false) }
        catch { state = before; throw error }
    }
}

/// A local reading projection. The full ledger and coverage audit stay intact.
public struct WeeklyBrief: Sendable {
    public struct Group: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let rows: [ReviewDigestRow]
    }
    public struct Line: Identifiable, Sendable {
        public enum Kind: Sendable { case thought, change, decision, observation, action, question }
        public let id: String
        public let kind: Kind
        public let heading: String
        public let text: String
        public let rows: [ReviewDigestRow]
        public let insight: ReviewInsight?
        public let goal: String?
        public var markdown: String { "## " + heading + "\n\n" + text }
    }
    public private(set) var lines: [Line] = []
    public private(set) var groups: [Group] = []
    public var markdown: String { lines.map(\.markdown).joined(separator: "\n\n") }

    private struct Candidate {
        let row: ReviewDigestRow
        let project: String?
        let key: String
        let score: Int
        let goal: String?
        let eligible: Bool
        let date: Date
        var role: PeriodInterpretation.Role? { row.item.interpretation?.role }
        var state: PeriodInterpretation.State? { row.item.interpretation?.state }
    }

    private static func preferenceKey(_ item: ReviewItem) -> String? {
        if let id = item.reviewTopicID { return "topic:" + id.uuidString }
        if let key = item.interpretation?.featureID { return "feature:" + key }
        guard let topic = item.interpretation?.topic, topic.count >= 3 else { return nil }
        return "subject:" + DailyKnowledgeEngine.topicKey((item.interpretation?.project ?? "") + "|" + topic)
    }

    private static func learnedWeights(_ report: WeeklyReport, in state: RecallState) -> [String: Int] {
        var result: [String: Int] = [:]
        let start = report.period.calendar.date(byAdding: .day, value: -84, to: report.period.start) ?? report.period.start
        let prior = state.weeklyReports.filter {
            $0.usesWeeklyBrief && $0.scope == report.scope && $0.period.end <= report.period.start && $0.period.start >= start
        }
        // Cap influence across versions. "Incorrect" is not a dislike of an entire topic.
        for group in ReviewVersionGroup.groups(prior) {
            var week: [String: Int] = [:]
            for version in group.versions {
                guard let ratings = version.weeklyRatings else { continue }
                for item in version.items {
                    guard let vote = ratings[item.id], vote != .incorrect,
                          let key = preferenceKey(item), week[key] == nil else { continue }
                    week[key] = vote == .important ? 14 : -14
                }
            }
            for (key, value) in week { result[key, default: 0] += value }
        }
        return result.mapValues { min(28, max(-28, $0)) }
    }

    private static func matchGoal(_ row: ReviewDigestRow, goals: [PeriodReviewFromDaily.EditorialGoal]) -> String? {
        guard !goals.isEmpty, !row.isSourceOnly else { return nil }
        let terms = ThinkingEvidence.terms(row.title + " " + row.summary)
        for goal in goals {
            switch goal.scope {
            case .global: break
            case .project:
                guard let id = row.item.reviewTopicID?.uuidString, goal.scopeID == id || goal.scopeID == "topic:" + id else { continue }
            case .conversation: continue
            default: guard goal.scope.rawValue == row.item.category.rawValue else { continue }
            }
            let common = goal.terms.intersection(terms)
            if common.count >= 2 || common.contains(where: { $0.count >= 4 }) { return goal.label }
        }
        return nil
    }

    /// A repeated product prefix is a reading heading only. It never joins evidence or transfers state.
    private static func prefix(_ text: String) -> String? {
        if let english = PeriodReviewFromDaily.leadingProjectPrefix(in: text) { return english }
        guard let range = text.range(of: #"^(?!我|本周|今天|完成|修复|更新|新增|开发)\p{Han}{2,8}?(?:阅读器|编辑器|客户端|小程序|助手|应用|平台|系统|工具|项目)"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    private static func rank(_ rows: [ReviewDigestRow], report: WeeklyReport, state: RecallState) -> [Candidate] {
        let weights = learnedWeights(report, in: state)
        let goals = PeriodReviewFromDaily.EditorialGoal.active(in: state, period: report.period)
        let prefixes = Dictionary(grouping: rows.compactMap { Self.prefix($0.title) },
                                  by: { $0.lowercased() })
        var candidates: [Candidate] = []
        for row in rows {
            let item = row.item
            let note = item.interpretation
            let vote = report.weeklyRatings?[item.id]
            let topic = item.reviewTopicID.flatMap { state.topicRegistry.topic(id: $0) }
            let parent = topic?.parentID.flatMap { state.topicRegistry.topic(id: $0) }
            let prefix = Self.prefix(row.title)
            let inferred = prefix.flatMap { prefixes[$0.lowercased()] }.flatMap { $0.count > 1 ? $0.first : nil }
            let project = parent.map { PrivacyEngine().redact($0.title) } ?? note?.project ?? inferred
            let label = project ?? note?.topic
            let key: String
            if let parent { key = "project:" + parent.id.uuidString }
            else if let project { key = "group:" + DailyKnowledgeEngine.topicKey(project) }
            else if let topicID = item.reviewTopicID { key = "topic:" + topicID.uuidString }
            else if let label { key = "label:" + DailyKnowledgeEngine.topicKey(label) }
            else { key = item.id }
            let goal = matchGoal(row, goals: goals)
            var score = note?.priority ?? item.importance * 4
            if note?.matchedGoal == true { score -= 25 }
            if goal != nil { score += 25 }
            if let identity = preferenceKey(item) { score += weights[identity] ?? 0 }
            if note?.role == .reflection { score += 18 }
            if note?.role == .decision { score += 12 }
            if note?.proof == .released || note?.proof == .accepted { score += 15 }
            if note?.movement == .reopens || note?.movement == .supersedes { score += 12 }
            if row.item.section == .open { score += 10 }
            if note?.state == .unconfirmed && note?.role == .standard { score -= 12 }
            if note?.proof == .tested || note?.proof == .committed { score -= 7 }
            let routine = note?.role == .routine || (note?.role != .reflection && note?.role != .decision && isReceipt(row))
            if routine { score -= 80 }
            if vote == .important { score += 300 }
            let eligible = vote == .important || (vote == nil && !routine && !row.isSourceOnly && note?.movement != .contradicts)
            candidates.append(Candidate(row: row, project: label, key: key, score: score, goal: goal,
                                        eligible: eligible, date: item.excerpts.map(\.date).max() ?? .distantPast))
        }
        return candidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.row.id < $1.row.id
        }
    }

    private static func isReceipt(_ row: ReviewDigestRow) -> Bool {
        let text = row.title
        guard text.range(of: #"同步与构建|构建(?:成功|通过|完成|并|启动|$)|本地构建|同步并|仓库同步|拉取(?:代码|最新|远端)|测试通过|回归通过|编译|仓库巡检|提交本地|git pull|git push"#, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        return text.range(of: #"受阻|失败|修复|首次|回滚|故障|恢复|上线|投产|发布|决定|重构|新增|改造"#, options: .regularExpression) == nil
            && row.item.section != .open && row.item.section != .plans
    }

    private static func groupTitle(_ row: Candidate) -> String {
        if row.row.isSourceOnly { return RecallLocalization.both("资料与参考", "References") }
        if let label = row.project, !label.isEmpty { return label }
        switch row.role {
        case .reflection: return RecallLocalization.both("我的思考", "Reflections")
        case .decision: return RecallLocalization.both("决定与取舍", "Decisions")
        default: return row.row.title
        }
    }

    private static func groups(_ ranked: [Candidate]) -> [Group] {
        var order: [String] = []
        var buckets: [String: [Candidate]] = [:]
        for entry in ranked {
            let key = entry.row.isSourceOnly ? "references" : entry.key
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(entry)
        }
        return order.compactMap { key in
            guard let entries = buckets[key], let first = entries.first else { return nil }
            let ordered = entries.sorted {
                $0.date == $1.date ? $0.row.id < $1.row.id : $0.date > $1.date
            }
            return Group(id: key, title: groupTitle(first), rows: ordered.map(\.row))
        }
    }

    private static func suggestion(_ entry: Candidate) -> String? {
        let row = entry.row
        guard !row.isSourceOnly, entry.role != .routine, entry.role != .reflection,
              let state = entry.state, ![.completed, .closed, .deferred, .cancelled, .unconfirmed].contains(state),
              row.item.interpretation?.movement != .coexists else { return nil }
        if row.item.section == .plans { return row.action ?? row.title }
        if state == .blocked {
            return RecallLocalization.both("「\(row.title)」先确认阻塞条件有没有变化，再决定是否继续。",
                                           "Check whether the blocker for “\(row.title)” still holds before resuming.")
        }
        if state == .unfinished && row.item.section == .open {
            return RecallLocalization.both("核对「\(row.title)」最近的结果，明确还差哪一步。",
                                           "Check the latest outcome for “\(row.title)” and identify the next step.")
        }
        return nil
    }

    private static func question(_ entry: Candidate) -> String {
        let topic = entry.row.title
        let text = topic + " " + entry.row.summary
        if entry.goal != nil && entry.role != .reflection &&
            text.range(of: #"开发|实现|上线|搭建|重构|增加.{0,6}功能"#, options: .regularExpression) != nil {
            return RecallLocalization.both("「\(topic)」之后，你实际使用它做过什么？哪一次体验最能说明它对目标有帮助？",
                                           "After “\(topic)”, when did you use it and what changed for your goal?")
        }
        if entry.role == .reflection {
            if let goal = entry.goal, goal.count <= 50 {
                return RecallLocalization.both("把「\(topic)」用到「\(goal)」上，下周你愿意先试哪一步？",
                                               "How could you apply “\(topic)” to “\(goal)” next week?")
            }
            return RecallLocalization.both("「\(topic)」下次遇到类似的事，你会具体改变哪一步？",
                                           "“\(topic)” — what would you do differently next time?")
        }
        if entry.goal != nil {
            return RecallLocalization.both("「\(topic)」带来了什么实际变化，能说明你更接近自己的目标了？",
                                           "What changed after “\(topic)” that indicates progress toward your goal?")
        }
        if entry.role == .decision {
            return RecallLocalization.both("做出「\(topic)」这个选择时，哪个前提最值得再核对一次？",
                                           "Which assumption behind “\(topic)” is worth revisiting?")
        }
        if entry.state == .blocked {
            return RecallLocalization.both("「\(topic)」如果暂时无法解除这个限制，还有哪条路可试？",
                                           "What other route could you try while “\(topic)” remains blocked?")
        }
        return RecallLocalization.both("回看「\(topic)」，哪个结果最值得在下周验证？",
                                       "Looking back at “\(topic)”, which outcome would you check next week?")
    }

    public init(report: WeeklyReport, in state: RecallState) {
        guard report.usesWeeklyBrief else { return }
        let ranked = Self.rank(report.digestRows, report: report, state: state)
        groups = Self.groups(ranked)
        let selected = ranked.filter(\.eligible)
        guard !selected.isEmpty else { return }

        // Budget complete statements, including headings and suggestions. Never clip a qualification.
        let limit = report.template.length == .brief ? 800 : 1200
        let suppressed = Set(ranked.filter { report.weeklyRatings?[$0.row.id] == .incorrect ||
            report.weeklyRatings?[$0.row.id] == .unimportant }.flatMap { $0.row.item.sourceIDs })
        var extras: [Line] = []
        var question: Line?
        if state.cognition.settings.isRunningAllowed &&
            (report.template.includesCognition || state.cognition.settings.includeInPeriodReview) {
            let lens = PersonalReviewLens(in: state, report: report)
            for insight in lens.insights where extras.count < 2 {
                let ids = Set(insight.evidence.map(\.captureID))
                guard ids.isDisjoint(with: suppressed) else { continue }
                let body = insight.body
                guard body.count <= 240 else { continue }
                let heading = RecallLocalization.both("待核对 · ", "For review · ") + insight.title
                let line = Line(id: insight.id, kind: .observation, heading: heading, text: body,
                                rows: [], insight: insight, goal: nil)
                if body.hasSuffix("？") || body.hasSuffix("?") {
                    if question == nil {
                        question = Line(id: insight.id, kind: .question, heading: heading, text: body,
                                        rows: [], insight: insight, goal: nil)
                    }
                } else {
                    extras.append(line)
                }
            }
        }
        if question == nil, let seed = selected.first(where: { $0.goal != nil && $0.role == .reflection })
            ?? selected.first(where: { $0.role == .reflection })
            ?? selected.first(where: { $0.goal != nil }) ?? selected.first(where: { !$0.row.isSourceOnly }) {
            question = Line(id: "question", kind: .question, heading: RecallLocalization.both("留给自己的问题", "A question for you"),
                            text: Self.question(seed), rows: [seed.row], insight: nil, goal: seed.goal)
        }
        var suggestions: [String] = [], actionRows: [ReviewDigestRow] = []
        var projects = Set<String>()
        for entry in selected where suggestions.count < 3 {
            guard let action = Self.suggestion(entry), !suggestions.contains(action),
                  action.count <= 100, projects.insert(entry.key).inserted else { continue }
            suggestions.append(action)
            actionRows.append(entry.row)
        }
        if !suggestions.isEmpty {
            let text = suggestions.map { "• " + $0 }.joined(separator: "\n")
            extras.append(Line(id: "actions", kind: .action, heading: RecallLocalization.both("下周可以试试", "Ideas for next week"),
                               text: text, rows: actionRows, insight: nil, goal: nil))
        }
        if let question { extras.append(question) }
        var remaining = limit
        var tail: [Line] = []
        for line in extras.reversed() where line.markdown.count + 2 <= remaining - limit / 2 {
            remaining -= line.markdown.count + 2
            tail.insert(line, at: 0)
        }

        // Give each distinct topic a first turn before a busy project can occupy a second paragraph.
        var buckets: [String: [Candidate]] = [:]
        var order: [String] = []
        let actionIDs = Set(tail.filter { $0.kind == .action }.flatMap { $0.rows.map(\.id) })
        for entry in selected {
            if actionIDs.contains(entry.row.id) && entry.row.item.section == .plans { continue }
            let key: String
            switch entry.role {
            case .reflection: key = "thoughts"
            case .decision: key = "decisions"
            default: key = entry.key
            }
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(entry)
        }
        var lead: [Line] = []
        // Reject the old title concatenation, and never re-introduce hidden claims via the overview.
        if report.weeklyRatings?.isEmpty != false, let overview = report.modelOverview, (24...145).contains(overview.count),
           !overview.contains("；"), !overview.contains("本期重点"),
           !ranked.contains(where: { overview.contains($0.row.title) }) {
            let related = selected.filter { ThinkingEvidence.related($0.row.title + $0.row.summary, overview) }
            if !related.isEmpty {
                let line = Line(id: "lead", kind: .change, heading: RecallLocalization.both("这一周", "This week"),
                                text: overview, rows: Array(related.prefix(3)).map(\.row), insight: nil, goal: nil)
                remaining -= line.markdown.count + 2
                lead.append(line)
            }
        }
        var built: [String: Line] = [:]
        var used = Set<String>()
        for round in 0..<8 {
            for key in order {
                guard let entries = buckets[key], round < entries.count else { continue }
                if round >= 3 && remaining <= limit - 800 { break }
                let entry = entries[round]
                let row = entry.row
                let heading: String
                let kind: Line.Kind
                switch entry.role {
                case .reflection:
                    heading = RecallLocalization.both("我的认识变化", "Changes in my thinking")
                    kind = .thought
                case .decision:
                    heading = RecallLocalization.both("决定与取舍", "Decisions and tradeoffs")
                    kind = .decision
                default:
                    heading = Self.groupTitle(entry)
                    kind = .change
                }
                let prior = built[key]
                let summary = PeriodReviewFromDaily.cleanProse(row.summary)
                let signature = key + "|" + MatterEvidence.key(summary.isEmpty ? row.title : summary)
                guard !used.contains(signature) else { continue }
                let statement = summary.isEmpty ? row.title : summary
                // Never strip the subject from a detail which depends on its heading.
                let title = row.title.hasPrefix(heading) ? String(row.title.dropFirst(heading.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ·：:-")) : row.title
                let standalone = title.isEmpty || statement.contains(title) || entry.role == .reflection
                    || (statement.hasPrefix(heading) && ThinkingEvidence.related(statement, title))
                let text = standalone ? statement : title + RecallLocalization.both("。", ". ") + statement
                let cost = text.count + (prior == nil ? heading.count + 7 : 2)
                guard cost <= remaining, prior != nil || built.count < 8 else { continue }
                remaining -= cost
                used.insert(signature)
                let combined = prior.map { $0.text + "\n\n" + text } ?? text
                built[key] = Line(id: "main:" + key, kind: kind, heading: heading, text: combined,
                                  rows: (prior?.rows ?? []) + [row], insight: nil, goal: prior?.goal ?? entry.goal)
            }
        }
        lines = lead + order.compactMap { built[$0] } + tail
    }
}
