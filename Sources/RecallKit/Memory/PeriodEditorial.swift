import Foundation

/// Local annotations, never decoded from model output. A closed task does not prove delivery.
public struct PeriodInterpretation: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case unfinished, unconfirmed, cancelled, deferred, closed, completed, advancing, blocked
    }
    public enum Proof: String, Codable, Sendable {
        case recorded, implemented, tested, committed, released, accepted
    }
    public enum Movement: String, Codable, Sendable {
        case advances, resolves, supersedes, reopens, cancels, defers, contradicts, coexists
    }
    public enum Role: String, Codable, Sendable {
        case standard, decision, reflection, routine
    }
    public var state: State
    public var proof: Proof
    public var movement: Movement?
    public var role: Role
    public var reason: String?
    public var priority: Int
    public var project: String?
    /// Only identities corroborated by the daily ledger, never inferred from the generated prose.
    var topic: String? = nil
    var featureID: String? = nil
    var matchedGoal: Bool? = nil
    /// Set locally when the conclusion itself says a hands-on check is still outstanding. The report
    /// collects these into one checklist instead of leaving the same caveat on every item.
    var needsAcceptance: Bool? = nil
}

extension ReviewPeriod {
    var isLongReview: Bool {
        monthlyIntent == true || (calendar.dateComponents([.day], from: calendar.startOfDay(for: start),
                                 to: calendar.startOfDay(for: inclusiveEnd)).day ?? 0) >= 7
    }
    public var cognitionHeading: String {
        monthlyIntent == true ? RecallLocalization.both("认知变化与后续思考", "Cognitive shifts and reflections")
            : RecallLocalization.both("认知变化与下周值得想的事", "Cognitive Shifts & Worth Thinking About")
    }
    var editorialInstruction: String {
        isLongReview
            ? "月度或较长回顾：比较期初、期末与不同周的变化，优先持续影响、反复阻碍、关键转折和已验证的结果。区别单次尝试和持续实践，不按周拼接，不把短期样本推断为习惯。"
            : "周回顾：按项目与具体功能归并，突出本期状态变化、关键选择及原因。单次构建、无结论检查留在依据里，不罗列每日操作。"
    }
}

extension PeriodReviewFromDaily {
    private typealias Interpretation = PeriodInterpretation

    struct EditorialGoal {
        let terms: Set<String>
        let label: String
        let scope: MemoryScope
        let scopeID: String?

        static func active(in state: RecallState, period: ReviewPeriod) -> [Self] {
            let claims = state.memoryKnowledge.claims.filter {
                $0.kind == .goal && $0.explicit && state.memoryKnowledgeSettings.references($0)
                    && !state.memoryKnowledge.suppressedKeys.contains($0.key)
                    && $0.validFrom < period.end && $0.usable(at: period.inclusiveEnd)
            }
            guard !claims.isEmpty else { return [] }
            // Explicit goals are memory directives, deliberately excluded from ordinary review input.
            let invalid = Set(state.matterCorrections.filter { $0.kind == .inaccurate || $0.kind == .notMine }.flatMap(\.evidenceIDs))
            let live = Set(state.captures.filter {
                !invalid.contains($0.id) && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
            }.map(\.id))
            return claims.compactMap { claim in
                guard !claim.sourceIDs.isEmpty, Set(claim.sourceIDs).isSubset(of: live) else { return nil }
                return Self(terms: ThinkingEvidence.terms(claim.content), label: PrivacyEngine().redact(claim.content), scope: claim.scope, scopeID: claim.scopeID)
            }
        }
    }

    /// Only match a concrete feature within one project. Never use a project ID by itself.
    private static func featureKey(_ row: Row, hint: String?) -> String? {
        let topic = DailyKnowledgeEngine.topicKey(row.topic ?? "")
        let project = DailyKnowledgeEngine.topicKey(row.project ?? "")
        let title = DailyKnowledgeEngine.topicKey(row.title)
        let hint = DailyKnowledgeEngine.topicKey(hint ?? "")
        if hint.count >= 3, hint != project, title.contains(hint), hint != topic, !title.contains("版本"), !title.contains("二次"), title.rangeOfCharacter(from: .decimalDigits) == nil {
            return hint
        }
        let stem = title
            .replacingOccurrences(of: #"^(?:我将|计划|实施|完成|推进|修复|决定|已完成)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?:已完成|已解决|已修复|已提交|已发布生产|已发布|已上线|已切换|尚未完成|待实现|待处理|受阻|暂缓|已取消|完成|提交|上线|发布|优化中|进行中|已通过验收|验收通过|测试通过|已恢复|重新打开|再次受阻|仍受阻|已实现)+$"#,
                                  with: "", options: .regularExpression)
        guard stem.count >= 3, stem != project else { return nil }
        return stem
    }

    private static func contains(_ text: String, _ cues: [String]) -> Bool {
        cues.contains { text.localizedCaseInsensitiveContains($0) }
    }

    private static let unresolvedProblemCues = [
        "持续失败", "持续超时", "连接超时", "无法产出", "无法归因", "无法恢复", "尚无修复", "尚未修复", "未见修复",
        "尚未定位", "未定位", "没有原因定位", "未能定位", "仍无法", "没有修复结果", "尚无修复结果"
    ]

    private static func stateFor(_ row: Row) -> Interpretation.State {
        let text = row.title + " " + row.detail
        if row.status == "cancelled" || contains(text, ["已取消该事项", "决定取消计划", "放弃该方案"]) { return .cancelled }
        if contains(text, ["主动结项", "先不再处理", "暂不继续处理", "不再跟进", "停止跟进", "手动结项", "手动标记完成"]) { return .closed }
        if row.status == "deferred" || contains(text, ["暂缓开发", "暂缓处理", "决定暂缓", "决定延期", "已搁置", "暂时搁置"]) { return .deferred }
        if row.status == "blocked" { return .blocked }
        if row.status == "completed" { return .completed }
        if contains(text, ["受阻", "仍阻塞", "阻碍上线", "授权过期", "无法发布", "依赖未解除"]) { return .blocked }
        // A concrete unresolved problem stays in "open" even when its status field is unknown.
        // A later fix in the same text ("已修复") means the problem is no longer open.
        if contains(text, Self.unresolvedProblemCues), !contains(text, ["已修复", "已解决", "已恢复"]) { return .blocked }
        if contains(text, ["尚未合并", "尚未推送", "尚未部署", "尚未发布", "仍未完成", "尚未实现", "仍需处理"]) { return .unfinished }
        if ["inProgress", "progressed"].contains(row.status) { return .advancing }
        if contains(text, ["未单独确认", "缺少回执", "缺少提交回执", "尚无回执", "没有后续提交回执", "未见回执", "没有完成证据", "没有后续记录", "暂无记录", "未见结果", "不确定是否", "缺少证据"]) { return .unconfirmed }
        if row.status == "pending" { return .unfinished }
        return .unconfirmed
    }

    private static func proofFor(_ row: Row) -> Interpretation.Proof {
        let text = (row.title + " " + row.detail).replacingOccurrences(
            of: #"(?:并未|尚未|还没|没有|未能|未|无法|是否|等待|计划|待|并非|并不)[^，。；、\n]*"#, with: "", options: .regularExpression)
        if contains(text, ["验收通过", "已通过验收", "用户已确认通过"]) { return .accepted }
        if contains(text, ["已上线", "已发布生产", "生产部署成功", "已部署到生产"]) { return .released }
        if contains(text, ["已提交", "已推送", "完成提交"]) { return .committed }
        if contains(text, ["测试通过", "检查通过", "通过本地验证"]) { return .tested }
        if contains(text, ["已实现", "完成开发", "已完成开发"]) { return .implemented }
        return .recorded
    }

    static func cleanProse(_ detail: String) -> String {
        // Remove only an exact editorial tail. Never delete a concrete negative or qualification.
        let shorter = detail.replacingOccurrences(
            of: #"[，。；](?:完整实现结果未单独确认|没有后续故障闭环|暂不能视为已通过原型验收|没有后续提交回执|也没有后续故障闭环|暂无更多记录|尚未记录落实行动|尚未形成专项实践记录|尚未证明已在项目中实践|没有后续实践记录|尚无后续记录|尚未记录具体行动)[。]?$"#,
            with: "。", options: .regularExpression)
        return shorter.count >= 12 && ReviewDigest.readable(shorter) ? shorter : detail
    }

    private static let acceptanceCues = ["待实机验收", "待点按验收", "待人工验收", "尚未验收", "待验收", "未完成验收", "仍需实机验证", "待新构建安装后确认"]

    /// True when the text names an outstanding acceptance step. Text that also reports a passed
    /// acceptance, or that negates the cue, does not count.
    static func needsAcceptance(_ text: String) -> Bool {
        guard contains(text, acceptanceCues) else { return false }
        return !contains(text, ["验收通过", "已通过验收", "已完成验收", "无需验收"])
    }

    private static func rationale(_ text: String) -> String? {
        for clause in text.components(separatedBy: CharacterSet(charactersIn: "。！？；\n")) {
            for marker in ["因为", "原因是", "为了", "考虑到", "以便", "避免", "受限于"] {
                guard let range = clause.range(of: marker) else { continue }
                let phrase = clause[range.lowerBound...].prefix { $0 != "，" && $0 != "," }
                if (6...100).contains(phrase.count) { return String(phrase) }
            }
        }
        return nil
    }

    private struct FeatureIndex {
        let rows: [String: Row]
        let prepared: Prepared
        init(_ prepared: Prepared) {
            self.prepared = prepared
            rows = Dictionary(uniqueKeysWithValues: prepared.rows.map { ($0.id, $0) })
        }
        func owned(_ item: Draft.Item) -> [Row] {
            var seen = Set<String>()
            return item.evidence.compactMap { proof -> Row? in
                guard seen.insert(proof.id).inserted, let entry = prepared.entries[proof.id],
                      entry.knowledge.ownedByUser, entry.knowledge.kind != .reference else { return nil }
                return rows[proof.id]
            }.sorted { $0.date < $1.date }
        }
        func key(_ item: Draft.Item) -> String? {
            let evidence = owned(item)
            let keys = evidence.compactMap { row -> String? in
                let entry = prepared.entries[row.id]?.knowledge
                if let reminder = entry?.reminderID { return "reminder:" + reminder.uuidString }
                guard let feature = PeriodReviewFromDaily.featureKey(row, hint: item.feature) else { return nil }
                let topic = entry?.topicID?.uuidString ?? DailyKnowledgeEngine.topicKey(row.topic ?? "")
                let project = prepared.projectKeys[row.id] ?? ""
                let anchor = [project, topic].filter { !$0.isEmpty }.joined(separator: "|")
                guard !anchor.isEmpty else { return nil }
                return anchor + "|" + feature
            }
            guard keys.count == evidence.count, Set(keys).count == 1 else { return nil }
            return keys.first
        }
        func groups(_ draft: Draft) -> [[Draft.Item]] {
            var groups: [[Draft.Item]] = [], positions: [String: Int] = [:]
            for item in draft.items {
                let identity = key(item)
                if let identity, let index = positions[identity] {
                    groups[index].append(item)
                } else {
                    if let identity { positions[identity] = groups.count }
                    groups.append([item])
                }
            }
            return groups
        }
    }

    /// Collapse only strictly older, matching plans before deciding whether a second model
    /// pass is needed. A pending reminder or a sibling feature remains a separate issue.
    static func reconcilingSupersededPlans(_ draft: Draft, prepared: Prepared) -> Draft {
        let index = FeatureIndex(prepared)
        var result = draft
        result.items = index.groups(draft).flatMap { group -> [Draft.Item] in
            guard group.count > 1, let target = group.firstIndex(where: { $0.section == "progress" }),
                  let latest = index.owned(group[target]).last, stateFor(latest) == .completed,
                  group.indices.allSatisfy({ i in
                      i == target || (group[i].section == "plans" && (index.owned(group[i]).last?.date ?? latest.date) < latest.date)
                  }) else { return group }
            var item = group[target]
            item.evidence = group.flatMap(\.evidence)
            return [item]
        }
        return result
    }

    /// A stale "unconfirmed" or "unfinished" progress snapshot of a topic is folded into a strictly
    /// later completed or advancing item of the same topic. Without this, an old "not yet verified"
    /// line stays beside the later result and the review contradicts itself. The proof list is a
    /// union, so nothing is lost. Same-day items and different topics are never merged.
    static func foldingStaleSnapshots(_ draft: Draft, prepared: Prepared) -> Draft {
        let index = FeatureIndex(prepared)
        func topicKey(_ item: Draft.Item) -> String? {
            let rows = index.owned(item)
            guard !rows.isEmpty else { return nil }
            let keys = Set(rows.map { row -> String in
                if let id = prepared.entries[row.id]?.knowledge.topicID { return "id:" + id.uuidString }
                return "key:" + DailyKnowledgeEngine.topicKey(row.topic ?? "")
            })
            guard keys.count == 1, let key = keys.first, key != "key:" else { return nil }
            return key
        }
        func lastRow(_ item: Draft.Item) -> Row? { index.owned(item).last }
        var absorbed: [Int: [Draft.Evidence]] = [:], dropped = Set<Int>()
        for (i, old) in draft.items.enumerated() where old.section == "progress" {
            guard let key = topicKey(old), let oldLast = lastRow(old),
                  [.unconfirmed, .unfinished].contains(stateFor(oldLast)) else { continue }
            let target = draft.items.indices.filter { j in
                guard j != i, !dropped.contains(j), draft.items[j].section == "progress",
                      topicKey(draft.items[j]) == key, let last = lastRow(draft.items[j]) else { return false }
                return last.date > oldLast.date && [.completed, .advancing].contains(stateFor(last))
            }.max { (lastRow(draft.items[$0])?.date ?? "") < (lastRow(draft.items[$1])?.date ?? "") }
            guard let target else { continue }
            absorbed[target, default: []] += old.evidence
            dropped.insert(i)
        }
        guard !dropped.isEmpty else { return draft }
        var result = draft
        result.items = draft.items.enumerated().compactMap { i, item in
            if dropped.contains(i) { return nil }
            guard let extra = absorbed[i] else { return item }
            var merged = item
            var seen = Set(item.evidence.map { $0.id + "\u{1}" + $0.quote })
            merged.evidence += extra.filter { seen.insert($0.id + "\u{1}" + $0.quote).inserted }
            return merged
        }
        return result
    }

    /// Reconcile after validation and optional polishing. The proof list is a union, including
    /// older steps. Same-day contradictions are not ordered by UUID or input position.
    func edited(_ draft: Draft, prepared: Prepared, period: ReviewPeriod, template: ReviewTemplate?,
                goals: [EditorialGoal], detailLimit: Int) -> (Draft, [PeriodInterpretation]) {
        let index = FeatureIndex(prepared)
        let groups = index.groups(draft)
        func owned(_ item: Draft.Item) -> [Row] { index.owned(item) }
        var output = draft
        output.items = []
        var annotations: [Interpretation] = []
        var refresh = draft.overview.isEmpty || draft.overview.hasPrefix("本期重点") || draft.overview.contains("；")
        for group in groups {
            let ordered = group.sorted { (owned($0).last?.date ?? "") < (owned($1).last?.date ?? "") }
            guard var item = ordered.last else { continue }
            var seen = Set<String>()
            item.evidence = ordered.flatMap(\.evidence).filter { seen.insert($0.id + "\u{1}" + $0.quote).inserted }
            let own = owned(item)
            guard let last = own.last else {
                output.items.append(item)
                annotations.append(.init(state: .unconfirmed, proof: .recorded, role: .standard, priority: 0))
                continue
            }
            let finalRows = own.filter { $0.date == last.date }
            let states = Set(finalRows.map(Self.stateFor))
            var state = Self.stateFor(last)
            let single = index.key(item) != nil || own.count == 1
            let history = own.filter { $0.date < last.date }
            let text = last.title + " " + last.detail
            let combined = own.map { $0.title + " " + $0.detail }.joined(separator: " ")
            let hasAction = finalRows.contains { row in
                guard let e = prepared.entries[row.id] else { return false }
                return (e.knowledge.explicitCommitment == true || e.knowledge.reminderID != nil || e.item.section.canonical == .actions)
                    && !ReviewRequest.delegated(e)
            }
            var movement: Interpretation.Movement?
            if single && states.subtracting([.unconfirmed]).count > 1 && !states.isDisjoint(with: [.completed, .cancelled, .closed, .deferred]) {
                state = .unconfirmed
                movement = .contradicts
            } else if !single {
                movement = .coexists
                state = states.count == 1 ? state : .unconfirmed
            } else if state == .deferred { movement = .defers }
            else if state == .cancelled { movement = .cancels }
            else if Self.contains(text, ["切换至", "切换为", "改用", "替换为", "取代"]) { movement = .supersedes }
            else if !history.isEmpty {
                if state == .completed { movement = .resolves }
                else if history.contains(where: { Self.stateFor($0) == .completed }) && [.blocked, .unfinished].contains(state) {
                    movement = .reopens
                } else { movement = .advances }
            }

            let originalSection = item.section
            if movement == .contradicts {
                item.section = "notes"
                item.title = String((last.topic ?? last.title).prefix(55)) + "的状态有分歧"
                item.detail = RecallLocalization.both("同一天的记录给出了不同状态，相关依据可供核对。", "Reports on the same day differ. Check the source records.")
            } else if single {
                switch state {
                case .cancelled, .deferred, .closed:
                    item.section = "notes"
                    if ReviewDigest.meaningfulTitle(last.title) { item.title = last.title }
                    if (12...detailLimit).contains(last.detail.count), ReviewDigest.readable(last.detail) { item.detail = last.detail }
                case .blocked: item.section = "open"
                case .completed, .advancing:
                    if item.section != "notes" || Self.proofFor(last) != .recorded { item.section = "progress" }
                case .unconfirmed:
                    if item.section == "plans" || item.section == "open" { item.section = "notes" }
                case .unfinished:
                    if hasAction { item.section = "plans" }
                    else if item.section == "plans" { item.section = "open" }
                }
            } else if item.section == "plans" && !hasAction {
                item.section = "notes"
            }
            if ordered.count > 1, movement == .reopens || movement == .supersedes || movement == .advances
                || (movement == .resolves && history.contains(where: { Self.stateFor($0) == .blocked })) {
                if let prior = ordered.dropLast().last(where: { (owned($0).last?.date ?? last.date) < last.date }) {
                    let before = "此前，" + prior.title + "。"
                    if before.count + item.detail.count <= detailLimit && !item.detail.contains(prior.title) {
                        item.detail = before + item.detail
                    }
                }
            }
            item.detail = Self.cleanProse(item.detail)
            let decision = [.closed, .cancelled, .deferred].contains(state) || (movement == .supersedes && Self.rationale(last.detail) != nil)
                || Self.contains(text, ["决定采用", "我决定", "决定改用", "最终选择", "决定暂缓", "明确选择", "选定", "决定不再"])
            let attributed = template?.kind == .personal && text.contains("我") && finalRows.contains { row in
                guard let source = prepared.entries[row.id] else { return false }
                let ids = Set(source.sources)
                return source.summary.ledger.contains { entry in
                    entry.ownedByUser && entry.kind != .reference && entry.quotes.contains {
                        $0.speaker == "user" && !$0.text.isEmpty && !ids.isDisjoint(with: $0.sourceIDs)
                            && (row.detail.contains($0.text) || ThinkingEvidence.related($0.text, row.detail))
                    }
                }
            }
            let reflection = attributed && (Self.contains(text, ["我开始意识到", "我重新理解", "我开始借鉴", "我原来以为", "我过去认为", "我不再认为", "我以前觉得", "我以前认为", "我改变了", "我意识到", "我开始反思", "我原以为", "我更看重"])
                || text.range(of: #"我(?:把|将).{1,25}重新理解为|我(?:形成了|总结出).{0,15}(?:认识|方法|原则)"#, options: .regularExpression) != nil)
            let routine = own.allSatisfy { row in
                Self.contains(row.title, ["构建成功", "构建启动", "成功构建", "本地启动", "网络接口状态检查", "检查网络接口", "仓库同步", "拉取最新代码", "多轮同步与构建", "同步并构建", "构建并启动", "拉取并构建", "本地编译通过", "例行测试通过"])
                    && !Self.contains(row.title + row.detail, ["阻塞", "失败", "已修复", "已推送", "已上线", "发布生产", "决定", "合并请求", "首次通过"])
            }
            var role: Interpretation.Role = .standard
            if decision && movement != .contradicts && item.section != "open" && item.section != "plans" { role = .decision }
            else if reflection && template?.kind == .personal && !["plans", "open"].contains(item.section)
                && movement != .contradicts && Self.proofFor(last) == .recorded { role = .reflection }
            else if routine && !hasAction && ![.blocked, .unfinished].contains(state) { role = .routine }
            if role == .decision || role == .reflection { item.section = "notes" }
            let reason = role == .decision ? Self.rationale(last.detail) : nil
            let terms = goals.isEmpty ? Set<String>() : ThinkingEvidence.terms(combined)
            let goalMatch = goals.contains { goal in
                switch goal.scope {
                case .conversation: return false
                case .project:
                    guard let scope = goal.scopeID, own.contains(where: { row in
                        guard let id = prepared.entries[row.id]?.knowledge.topicID else { return false }
                        return scope == id.uuidString || scope == "topic:" + id.uuidString
                    }) else { return false }
                case .global: break
                default: guard own.contains(where: { $0.category == goal.scope.rawValue }) else { return false }
                }
                let shared = terms.intersection(goal.terms)
                return shared.count >= 2 || shared.contains { $0.count >= 4 }
            }
            let days = Set(own.map(\.date)).count
            var score = goalMatch ? 25 : 0
            score += state == .completed || Self.proofFor(last) == .released ? 20 : 0
            score += reflection ? 20 : 0
            score += decision || days > 1 ? 15 : 0
            score += state == .blocked ? 10 : 0
            score += hasAction ? 10 : 0
            if period.isLongReview {
                let weeks = Set(own.compactMap { row -> Date? in
                    guard let date = prepared.entries[row.id]?.summary.day else { return nil }
                    return period.calendar.dateInterval(of: .weekOfYear, for: date)?.start
                })
                score += min(15, max(0, weeks.count - 1) * 5)
            } else {
                score += min(10, (days - 1) * 2)
            }
            if role == .routine { score = -100 }
            let titleMentioned = group.contains { draft.overview.contains($0.title) }
            if movement == .contradicts || [.closed, .deferred, .cancelled].contains(state)
                || (titleMentioned && (role == .routine || group.count > 1 || originalSection != item.section)) {
                refresh = true
            }
            let projects = Set(own.compactMap(\.project))
            let topics = Set(own.compactMap(\.topic))
            annotations.append(.init(state: state, proof: Self.proofFor(last), movement: movement, role: role,
                                     reason: reason, priority: score, project: projects.count == 1 ? projects.first : nil,
                                     topic: topics.count == 1 ? topics.first : nil,
                                     featureID: index.key(item).map { CognitionHash.sha256($0) },
                                     matchedGoal: goalMatch,
                                     needsAcceptance: item.acceptancePending == true || Self.needsAcceptance(item.title + " " + item.detail) ? true : nil))
            output.items.append(item)
        }
        if refresh {
            var primary = output
            var seen = Set<String>()
            // Delivered results lead the headline. A blocker or environment fault must not outrank them
            // just because it spans several days or carries the "blocked" bonus.
            func headlineRank(_ i: Int) -> Int { output.items[i].section == "progress" ? 0 : 1 }
            primary.items = output.items.indices.sorted {
                if headlineRank($0) != headlineRank($1) { return headlineRank($0) < headlineRank($1) }
                return annotations[$0].priority == annotations[$1].priority ? $0 < $1 : annotations[$0].priority > annotations[$1].priority
            }.compactMap { i in
                guard annotations[i].role != .routine, annotations[i].state != .closed,
                      !owned(output.items[i]).isEmpty else { return nil }
                if let project = annotations[i].project, !seen.insert(project).inserted { return nil }
                return output.items[i]
            }
            output.overview = recordOverview(primary, prepared: prepared, template: template, alreadyRanked: true)
        }
        return (output, annotations)
    }
}

public extension PeriodReviewFromDaily {
    static func naturalOverview(_ titles: [String]) -> String {
        let sentences = titles.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "。；. \n")) }.filter { !$0.isEmpty }
        return sentences.joined(separator: RecallLocalization.both("。", ". ")) + (sentences.isEmpty ? "" : RecallLocalization.both("。", "."))
    }
}

public extension ReviewDigestRow {
    var isSupplement: Bool {
        item.interpretation?.role == .routine || (item.section == .notes && item.interpretation?.role != .decision)
    }

    var decisionReason: String? {
        guard let reason = item.interpretation?.reason, !summary.contains(reason) else { return nil }
        return RecallLocalization.both("选择依据 · ", "Reason · ") + reason
    }
}

public extension WeeklyReport {
    struct ReadingGroup: Identifiable {
        public let id: String
        public let title: String
        public let symbol: String
        public let rows: [ReviewDigestRow]
    }

    /// The app and export share the same partition. Existing custom headings take precedence.
    func readingGroups(_ rows: [ReviewDigestRow], section: ReviewSection) -> [ReadingGroup] {
        var groups: [ReadingGroup] = []
        let custom = template.headings[section.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let split = custom?.isEmpty != false
        var regular: [ReviewDigestRow] = [], decisions: [ReviewDigestRow] = [], reflections: [ReviewDigestRow] = []
        for row in rows where row.item.section == section {
            switch split ? row.item.interpretation?.role : nil {
            case .decision: decisions.append(row)
            case .reflection: reflections.append(row)
            default: regular.append(row)
            }
        }
        if !regular.isEmpty {
            groups.append(.init(id: section.rawValue, title: heading(section), symbol: section.symbol, rows: regular))
        }
        if !decisions.isEmpty {
            groups.append(.init(id: "decisions", title: RecallLocalization.both("重要决定与取舍", "Decisions and tradeoffs"),
                                symbol: "arrow.triangle.branch", rows: decisions))
        }
        if !reflections.isEmpty {
            groups.append(.init(id: "reflections", title: RecallLocalization.both("我的认识变化", "Changes in my thinking"),
                                symbol: "lightbulb", rows: reflections))
        }
        return groups
    }
}
