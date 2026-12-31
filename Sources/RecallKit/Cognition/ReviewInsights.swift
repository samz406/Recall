import Foundation

public enum ReviewInsightVote: String, Codable, CaseIterable, Sendable {
    case accurate, plausible, inaccurate, observe

    public var title: String {
        switch self {
        case .accurate: RecallLocalization.both("很准确", "Accurate")
        case .plausible: RecallLocalization.both("有点道理", "Plausible")
        case .inaccurate: RecallLocalization.both("不符合我", "Doesn't fit")
        case .observe: RecallLocalization.both("继续观察", "Keep watching")
        }
    }
    var priority: Int {
        switch self { case .accurate: 3; case .observe: 2; case .plausible: 1; case .inaccurate: -1 }
    }
}

struct InsightResponse: Codable, Equatable, Sendable {
    let vote: ReviewInsightVote
    let sources: Set<UUID>
    let summaries: Set<UUID>
}

public struct ReviewInsight: Sendable, Identifiable {
    public enum Kind: String, Sendable { case connection, recurring, practice, shift }
    public let id: String
    public let kind: Kind
    public let title: String
    public let body: String
    public let evidence: [MemoryEvidence]
    public let vote: ReviewInsightVote?
    let summaries: Set<UUID>
}

public struct PersonalReviewLens: Sendable {
    public struct Profile: Identifiable, Sendable {
        public let id: String
        public let subject: String
        public let history: [StanceSnapshot]
        public let actions: [MemoryEvidence]
        public let counterexamples: [MemoryEvidence]
        public let isValue: Bool
    }
    public struct Practice: Identifiable, Sendable {
        public let id: String
        public let subject: String
        public let actions: [MemoryEvidence]
        public let counterexamples: [MemoryEvidence]
    }
    public var practices: [Practice] = []
    public var profile: [Profile] = []
    public var insights: [ReviewInsight] = []
    public var hidden: [ReviewInsight] = []

    private struct Event {
        let topic: String
        let label: String
        let evidence: MemoryEvidence
        let summary: UUID
        let concepts: Set<String>
        let action: Bool
        let contrary: Bool
        var date: Date { evidence.eventAt ?? evidence.recordedAt }
    }

    /// Rebuild from personal quotes, never from prior AI summaries or votes. The archive is a
    /// projection, so source correction, deletion and reattribution also withdraw its conclusions.
    public init(in state: RecallState, report: WeeklyReport? = nil, now: Date = .now) {
        let settings = state.cognition.settings
        guard settings.isRunningAllowed else { return }
        if let report {
            guard report.isReadable, report.editedMarkdown == nil, report.template.kind == .personal,
                  report.template.includesCognition || settings.includeInPeriodReview else { return }
        }
        let end = min(now, report?.period.inclusiveEnd ?? now)
        var calendar = report?.period.calendar ?? Calendar.current
        calendar.firstWeekday = 2
        let anchor = calendar.startOfDay(for: report?.period.start ?? end)
        let recent = calendar.date(byAdding: .day, value: -84, to: anchor) ?? anchor
        let fourWeeks = calendar.date(byAdding: .day, value: -28, to: anchor) ?? anchor
        let previousFour = calendar.date(byAdding: .day, value: -56, to: anchor) ?? anchor
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        let summaryIDs = Set(state.dailySummaries.map(\.id))
        let included = report?.sourceIDs
        func inPeriod(_ ev: MemoryEvidence) -> Bool {
            guard let report else { return (ev.eventAt ?? ev.recordedAt) >= recent }
            return report.period.contains(ev.eventAt ?? ev.recordedAt) && included?.contains(ev.captureID) == true
        }
        func matches(_ id: UUID?) -> Bool {
            guard let report, report.scope.useSelectedTopics else { return true }
            guard let id else { return false }
            return report.scope.topicIDs.contains("topic:" + id.uuidString) || report.scope.topicIDs.contains(id.uuidString)
        }
        var versions: [UUID: String] = [:]
        func valid(_ ev: MemoryEvidence) -> Bool {
            guard let record = records[ev.captureID], ev.recordedAt <= end, (ev.eventAt ?? ev.recordedAt) <= end,
                  ThinkingEvidence.personal(ev, records: records, cognition: state.cognition),
                  state.cognition.analysis.labels[ThinkingAnalysis.key(ev)]?.personal != false else { return false }
            if versions[record.id] == nil { versions[record.id] = CaptureUnderstandingEngine.sourceVersion(record, in: state) }
            return ev.sourceVersion == versions[record.id]
        }
        let stances = state.cognition.stances.filter { stance in
            matches(stance.topicID) && stance.day.date <= end && !stance.evidence.isEmpty
                && Set(stance.originSummaryIDs).isSubset(of: summaryIDs)
                && stance.evidence.allSatisfy(valid)
                && (stance.kind == .principle || state.cognition.analysis.permits(stance, records: records))
                && (ThinkingAnalysis.isExplicitThinkingEntry(stance, records: records) || stance.reviewSourceID != nil || ThinkingEvidence.acceptable(stance.statement))
        }
        var events: [Event] = []
        let privacy = PrivacyEngine()
        var seen = Set<String>()
        var coveredDays = Set<Date>()
        for summary in state.dailySummaries where summary.day <= end {
            if report != nil && summary.day < recent { continue }
            if summary.day >= recent && summary.day < anchor && summary.sourceCaptureIDs.contains(where: { records[$0] != nil }) {
                coveredDays.insert(calendar.startOfDay(for: summary.day))
            }
            for row in summary.ledger where row.ownedByUser && row.kind == .matter && matches(row.topicID) {
                guard let label = row.topic, !label.isEmpty, !row.evidenceIDs.isEmpty,
                      row.evidenceIDs.allSatisfy({ records[$0] != nil }) else { continue }
                let topic = row.topicID?.uuidString ?? DailyKnowledgeEngine.topicKey(label)
                let date = row.occurredAt ?? summary.day
                guard date <= end, report.map({ date < $0.period.end }) ?? true else { continue }
                for (index, quote) in row.quotes.enumerated() where quote.speaker == "user" {
                    guard !quote.sourceIDs.isEmpty, quote.sourceIDs.allSatisfy({ records[$0] != nil }),
                          let id = quote.sourceIDs.first(where: { row.evidenceIDs.contains($0) }),
                          let record = records[id], record.createdAt <= end,
                          !ThinkingEvidence.editorialActivity(quote.text) else { continue }
                    if let included, date >= (report?.period.start ?? recent), !included.contains(id) { continue }
                    let text = privacy.redact(quote.text)
                    let version = versions[id] ?? CaptureUnderstandingEngine.sourceVersion(record, in: state)
                    versions[id] = version
                    let ev = MemoryEvidence(captureID: id, fragment: index, quote: text, speaker: "user",
                        sourceVersion: version, recordedAt: record.createdAt, eventAt: date,
                        sourceApp: record.sourceAppName, sourceBundle: record.sourceBundleIdentifier)
                    guard valid(ev), seen.insert(topic + "|" + id.uuidString + "|" + text).inserted else { continue }
                    let concepts = Set((row.cognitionHint?.concepts ?? []).filter {
                        $0.count >= 2 && text.contains($0) && !CognitionExtractor.isGenericProcessConcept($0)
                    })
                    let future = text.range(of: #"我(?:计划|打算|准备|会|将|希望)|下次|明天|[?？]"#, options: .regularExpression) != nil
                    let contrary = !future && text.range(of: #"没有做到|未能坚持|没能做到|又放弃了|没有执行|并未实践|没坚持|未执行|没有尝试"#, options: .regularExpression) != nil
                    let performed = text.range(of: #"我(?:今天|这次|已经|实际|终于|又|本周|昨天|坚持|主动|先|开始)*.{0,22}(?:做了|试了|用了|执行了|完成了|练习了|验证了|实践了|坚持了|跑了|尝试了|记录了|做完|已完成)"#, options: .regularExpression) != nil
                    // A tool release is evidence of development, not of practising the activity it supports.
                    let toolWork = text.range(of: #"(?:开发|重构|修复|调试|实现|上线|构建|部署|代码提交|功能测试|仓库同步)|(?:功能|插件|客户端|工具|模块)(?:的)?(?:改造|优化|升级|迭代|更新)"#, options: .regularExpression) != nil
                    let action = !toolWork && !future && !contrary && performed && ["completed", "progressed", "inProgress"].contains(row.status)
                        && text.range(of: #"没有|并未|还没|未完成|无法|没做|假如|如果|打算|准备|计划|希望|想要|应该|尝试去|预计|将要"#, options: .regularExpression) == nil
                    events.append(Event(topic: topic, label: privacy.redact(label), evidence: ev, summary: summary.id,
                                        concepts: concepts, action: action, contrary: contrary))
                }
            }
        }
        events.sort { $0.date == $1.date ? $0.evidence.captureID.uuidString < $1.evidence.captureID.uuidString : $0.date < $1.date }
        var cards: [ReviewInsight] = []
        var keys = Set<String>()
        func add(_ kind: ReviewInsight.Kind, _ subject: String, _ title: String, _ body: String,
                 _ evidence: [MemoryEvidence], _ summaries: Set<UUID>) {
            guard evidence.contains(where: inPeriod), Set(evidence.map(\.captureID)).count >= 2 else { return }
            let id = CognitionHash.sha256("period|\(kind.rawValue)|" + subject)
            guard keys.insert(id).inserted else { return }
            let vote = state.cognition.reviewResponses[id]?.vote
            cards.append(.init(id: id, kind: kind, title: title, body: body, evidence: evidence,
                               vote: vote, summaries: summaries))
        }
        let grouped = Dictionary(grouping: events, by: \.topic)
        let archive = Dictionary(grouping: stances, by: { ($0.topicID?.uuidString ?? "") + "|" + $0.subjectKey })
        for (key, group) in archive {
            let history = group.sorted { $0.day == $1.day ? $0.createdAt < $1.createdAt : $0.day.sortKey < $1.day.sortKey }
            guard let last = history.last else { continue }
            let topic = last.topicID?.uuidString ?? DailyKnowledgeEngine.topicKey(last.subjectLabel)
            let later = (grouped[topic] ?? []).filter {
                ($0.action || $0.contrary) && !last.sourceIDs.contains($0.evidence.captureID)
                    && calendar.startOfDay(for: $0.date) > calendar.startOfDay(for: last.day.date)
                    && ThinkingEvidence.related(last.statement, $0.evidence.quote)
            }
            let positive = later.filter(\.action).map(\.evidence)
            let counter = later.filter(\.contrary).map(\.evidence)
            let value = last.kind == .principle || last.statement.range(of: #"我(?:更看重|重视|坚持的原则|最在意|更在意|最看重)|对我来说.{0,12}更重要"#, options: .regularExpression) != nil
            let subject = privacy.redact(last.subjectLabel)
            profile.append(.init(id: key, subject: subject, history: history, actions: positive, counterexamples: counter, isValue: value))
            if let previous = history.last(where: { $0.supersededBy == last.id }), !settings.disabledKinds.contains(.stanceShift) {
                add(.shift, key + last.statement, subject,
                    RecallLocalization.both("此前「\(previous.statement)」。后来「\(last.statement)」。",
                                            "Earlier “\(previous.statement)”. Later “\(last.statement)”."),
                    previous.evidence + last.evidence, Set(previous.originSummaryIDs + last.originSummaryIDs))
            }
            if !later.isEmpty, !settings.disabledKinds.contains(.discovery), later.contains(where: { inPeriod($0.evidence) }) {
                let days = Set(positive.map { calendar.startOfDay(for: $0.eventAt ?? $0.recordedAt) }).count
                let title = RecallLocalization.both("从想法到行动 · ", "From thought to action · ") + subject
                let text = RecallLocalization.both("你曾写下「\(last.statement)」。后来有 \(days) 天提到相关实践，另有 \(counter.count) 条相反线索。哪些经历真正改变了你的做法？",
                    "You wrote “\(last.statement)”. Later notes mention related practice on \(days) days and \(counter.count) contrary examples. What changed in practice?")
                add(.practice, key + last.statement, title, text, last.evidence + later.map(\.evidence),
                    Set(last.originSummaryIDs + later.map(\.summary)))
            }
        }
        profile.sort { ($0.history.last?.day.date ?? .distantPast) > ($1.history.last?.day.date ?? .distantPast) }
        if report == nil && !settings.disabledKinds.contains(.discovery) {
            for (topic, history) in grouped {
                let actions = history.filter(\.action)
                let counter = history.filter(\.contrary)
                guard let last = actions.last, Set((actions + counter).map { calendar.startOfDay(for: $0.date) }).count > 1 else { continue }
                practices.append(Practice(id: topic, subject: last.label,
                                          actions: actions.map(\.evidence), counterexamples: counter.map(\.evidence)))
            }
            practices.sort { ($0.actions.last?.recordedAt ?? .distantPast) > ($1.actions.last?.recordedAt ?? .distantPast) }
        }

        // Reuse existing evidence-checked semantic bridges. No new model calls, no unscoped history.
        if let report, !settings.disabledKinds.contains(.bridge) {
            for signal in state.cognition.signals where signal.kind == .bridge && signal.isVisible(at: now) {
                guard signal.createdAt <= now, signal.topicIDs.count >= 2,
                      signal.topicIDs.allSatisfy({ matches($0) }),
                      signal.evidence.allSatisfy(valid), signal.evidence.allSatisfy({ ev in
                          let date = ev.eventAt ?? ev.recordedAt
                          return date >= recent && (date < report.period.start || inPeriod(ev))
                      }), ThinkingDigest.quality(signal, now: now) >= ThinkingDigest.threshold,
                      ThinkingEvidence.localConnection(signal) else { continue }
                add(.connection, signal.id.uuidString, privacy.redact(signal.headline), privacy.redact(signal.body),
                    signal.evidence, [])
            }
        }
        var concepts: [String: [Event]] = [:]
        for event in events where event.date >= recent {
            for concept in event.concepts { concepts[concept, default: []].append(event) }
        }
        if !settings.disabledKinds.contains(.bridge) {
            for (concept, matches) in concepts {
                let topics = Set(matches.map(\.topic)).sorted()
                guard topics.count >= 2, let current = matches.last(where: { inPeriod($0.evidence) }),
                      let other = matches.last(where: { $0.topic != current.topic && $0.evidence.captureID != current.evidence.captureID }) else { continue }
                guard concept.count >= 4 || ThinkingEvidence.related(current.evidence.quote, other.evidence.quote) else { continue }
                let pair = [current, other]
                let prompt: String
                if current.contrary != other.contrary && (current.action || other.action) {
                    let example = current.action ? current : other
                    let counter = current.action ? other : current
                    prompt = RecallLocalization.both("你在「\(example.label)」记录了实践，在「\(counter.label)」提到没有做到。围绕「\(concept)」，两次的条件有什么不同？",
                        "You recorded action in “\(example.label)” and a setback in “\(counter.label)”. What conditions differed around “\(concept)”?")
                } else {
                    prompt = RecallLocalization.both("「\(current.label)」和「\(other.label)」都提到了「\(concept)」。两处的做法可以互相借鉴吗？",
                        "“\(current.label)” and “\(other.label)” both mention “\(concept)”. Could an approach transfer?")
                }
                add(.connection, pair.map(\.topic).sorted().joined(separator: "|") + "|" + concept,
                    RecallLocalization.both("共同线索 · ", "Shared idea · ") + concept,
                    prompt, pair.map(\.evidence), Set(pair.map(\.summary)))
            }
        }
        if !settings.disabledKinds.contains(.discovery) {
            for (topic, entries) in grouped {
                let active = entries.filter { $0.date >= recent && $0.action }
                let weeks = Dictionary(grouping: active) { calendar.dateInterval(of: .weekOfYear, for: $0.date)?.start ?? $0.date }
                guard weeks.count >= 2, let last = active.last(where: { inPeriod($0.evidence) }) else { continue }
                let samples = weeks.keys.sorted().compactMap { weeks[$0]?.last }
                guard Set(samples.map(\.evidence.captureID)).count == weeks.count else { continue }
                let days = Set(active.map { calendar.startOfDay(for: $0.date) })
                func count(_ start: Date, _ end: Date) -> String {
                    let covered = coveredDays.union(days).filter { $0 >= start && $0 < end }
                    guard !covered.isEmpty else { return RecallLocalization.both("缺少日报", "no daily coverage") }
                    return "\(days.intersection(covered).count)/\(covered.count)"
                }
                let current = Set(active.filter { $0.date >= (report?.period.start ?? anchor) }.map { calendar.startOfDay(for: $0.date) }).count
                let four = count(fourWeeks, anchor), prior = count(previousFour, fourWeeks), twelve = count(recent, anchor)
                let label = report == nil ? RecallLocalization.both("今天", "Today") : RecallLocalization.both("本期", "This period")
                add(.recurring, topic, RecallLocalization.both("行为记录 · ", "Practice · ") + last.label,
                    RecallLocalization.both("\(label)有 \(current) 天提到实际行动。此前 4 周 \(four)，再往前 4 周 \(prior)，此前 12 周合计 \(twelve)（行动记录天数 / 有日报天数）。",
                        "\(label): \(current) days with recorded actions. Prior 4 weeks \(four), preceding 4 weeks \(prior), prior 12 weeks \(twelve) (action days / days with daily reviews)."),
                    active.map(\.evidence), Set(active.map(\.summary)))
            }
        }
        cards.sort {
            let a = $0.vote?.priority ?? 0, b = $1.vote?.priority ?? 0
            if a != b { return a > b }
            let left = $0.evidence.map { $0.eventAt ?? $0.recordedAt }.max() ?? .distantPast
            let right = $1.evidence.map { $0.eventAt ?? $0.recordedAt }.max() ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
        hidden = cards.filter { $0.vote == .inaccurate }
        insights = Array(cards.filter { $0.vote != .inaccurate }.prefix(settings.weeklySignalLimit))
    }
}

extension FileMemoryStore {
    public func rateReviewInsight(_ insight: ReviewInsight, vote: ReviewInsightVote?) throws {
        guard state.cognition.settings.isRunningAllowed else { return }
        let sources = Set(insight.evidence.map(\.captureID))
        guard sources.isSubset(of: Set(EvidenceAccess.records(state).map(\.id))),
              insight.summaries.isSubset(of: Set(state.dailySummaries.map(\.id))) else { return }
        let before = state
        state.cognition.reviewResponses[insight.id] = vote.map {
            InsightResponse(vote: $0, sources: sources, summaries: insight.summaries)
        }
        state.cognition.revision = UUID()
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = before; throw error }
    }
}
