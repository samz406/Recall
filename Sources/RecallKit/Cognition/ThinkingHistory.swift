import Foundation

/// A read-only projection. Same-topic entries are leads, never automatic verdicts.
public struct ThinkingHistory {
    public let questions: [CognitiveThread]
    public let judgments: [StanceSnapshot]
    private let records: [UUID: CaptureRecord]
    private let allViews: [StanceSnapshot]
    private let progress: [UUID: [MemoryEvidence]]
    public let ready: [StanceSnapshot]
    public let recentPractice: (thread: CognitiveThread, evidence: MemoryEvidence)?
    private let links: [[MemoryEvidence]]
    public let latestChange: (before: StanceSnapshot, after: StanceSnapshot)?

// Keep manually written thoughts visible immediately, but never ask for a same-day review.
public let routineIDs: Set<UUID>
    public let journalJudgments: [StanceSnapshot]
public let pendingQuestions: [CognitiveThread]
public let reviewCandidates: [StanceSnapshot]

private static func routine(_ stance: StanceSnapshot, records: [UUID: CaptureRecord]) -> Bool {
    guard !ThinkingAnalysis.isExplicitThinkingEntry(stance, records: records),
          stance.reviewSourceID == nil, stance.supersededBy == nil else { return false }
    let text = stance.statement.lowercased()
    let reasoning = ["我认为", "我倾向", "我判断", "因为", "代价", "风险", "假设", "预计", "取舍", "i think", "because", "trade-off", "expect"]
    let operations = ["控件", "按钮", "点选", "输入框", "弹框", "生成路径", "只用它生成", "提交代码", "编译通过", "构建成功", "单元测试通过", "build passed", "pushed to"]
    return operations.contains { text.contains($0) } && !reasoning.contains { text.contains($0) }
}

    public init(in state: RecallState, now: Date = .now, calendar: Calendar = .current) {
        let live = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        records = live

        guard state.cognition.settings.enabled else {
            questions = []
            routineIDs = []
            journalJudgments = []
            pendingQuestions = []
            reviewCandidates = []
            allViews = []
            ready = []
            links = []
            recentPractice = nil
            progress = [:]
            judgments = []
            latestChange = nil
            return
        }
        var versions: [UUID: String] = [:]
        func current(_ evidence: [MemoryEvidence]) -> Bool {
            !evidence.isEmpty && evidence.allSatisfy { ev in
                guard ThinkingEvidence.personal(ev, records: live, cognition: state.cognition), let record = live[ev.captureID] else { return false }
                if versions[record.id] == nil {
                    versions[record.id] = CaptureUnderstandingEngine.sourceVersion(record, in: state)
                }
                return ev.sourceVersion == versions[record.id]
            }
        }
        let confirmedLinks = state.cognition.signals.filter { signal in
            signal.kind == .discovery && signal.insight != nil && signal.isVisible(at: now)
                && !state.cognition.settings.disabledKinds.contains(signal.kind)
                && ThinkingEvidence.isCurrent(signal, in: state, records: live, now: now, calendar: calendar)
                && current(signal.evidence)
        }.map(\.evidence)
        links = confirmedLinks
        questions = state.cognition.threads.compactMap { original -> CognitiveThread? in
            var thread = original
            if thread.origin == .statedQuestion {
                thread.evidence = thread.evidence.filter { ev in
                    if ev.captureID == thread.resolutionSourceID || live[ev.captureID]?.tags.contains(CognitionThoughtInput.Mode.thoughtOrStance.rawValue) == true { return true }
                    return state.cognition.analysis.permitsQuestion(ev)
                }
                thread.mentionDays = Array(Set(thread.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }))
                    .sorted { $0.sortKey < $1.sortKey }
                if thread.mentionDays.count >= 2 && thread.state == .open && CognitionDetectors.hasSubsequentCompletion(for: thread, in: state, calendar: calendar) { return nil }
            }
            return thread
        }.filter {
            $0.origin != .recurringBlocker && $0.state != .dismissed
                && ($0.origin == .userAdded || ($0.mentionDays.count >= 2 && ThinkingEvidence.acceptable($0.question)))
                && $0.sourceIDs.allSatisfy { live[$0] != nil } && current($0.evidence)
        }.sorted {
            if $0.isActiveOpen(at: now) != $1.isActiveOpen(at: now) { return $0.isActiveOpen(at: now) }
            if $0.mentionDays.count != $1.mentionDays.count { return $0.mentionDays.count > $1.mentionDays.count }
            return $0.updatedAt > $1.updatedAt
        }
        pendingQuestions = questions.filter { $0.isActiveOpen(at: now) }
        let today = calendar.startOfDay(for: now)
        let views = state.cognition.stances.filter {
            $0.kind != .principle && $0.day.date <= today && state.cognition.analysis.permits($0, records: live)
                && (ThinkingAnalysis.isExplicitThinkingEntry($0, records: live) || $0.reviewSourceID != nil || ThinkingEvidence.acceptable($0.statement))
                && ($0.kind != .decision || ThinkingEvidence.validDecision($0.statement))
                && $0.sourceIDs.allSatisfy { live[$0] != nil } && current($0.evidence)
        }
        allViews = views
        let byID = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        recentPractice = questions.compactMap { thread -> (thread: CognitiveThread, evidence: MemoryEvidence)? in
            guard thread.isActiveOpen(at: now), thread.mentionDays.count >= 2, let note = thread.evidence.filter({ ev in
                live[ev.captureID]?.tags.contains(CognitionThoughtInput.Mode.thoughtOrStance.rawValue) == true
                    && (ev.eventAt ?? ev.recordedAt) >= cutoff && (ev.eventAt ?? ev.recordedAt) <= now
                    && ThinkingEvidence.display(ev.quote) != ThinkingEvidence.display(thread.question)
            }).max(by: { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }) else { return nil }
            return (thread, note)
        }.max { ($0.evidence.eventAt ?? $0.evidence.recordedAt) < ($1.evidence.eventAt ?? $1.evidence.recordedAt) }
        latestChange = views.compactMap { old -> (before: StanceSnapshot, after: StanceSnapshot)? in
            guard let id = old.supersededBy, let new = byID[id], new.day.date >= cutoff,
                  new.day.sortKey > old.day.sortKey, new.statement != old.statement else { return nil }
            return (old, new)
        }.max { $0.after.day.sortKey < $1.after.day.sortKey }
        let past = views.filter { $0.day.date < today }.sorted {
            if ($0.reviewSourceID == nil) != ($1.reviewSourceID == nil) { return $0.reviewSourceID == nil }
            if $0.day.sortKey != $1.day.sortKey { return $0.day.sortKey > $1.day.sortKey }
            return $0.id.uuidString < $1.id.uuidString
        }
        judgments = past
        let todayNotes = views.filter { $0.day.date == today && ThinkingAnalysis.isExplicitThinkingEntry($0, records: live) }
        let routineSet = Set(past.filter { Self.routine($0, records: live) }.map(\.id))
        routineIDs = routineSet
        journalJudgments = todayNotes + past
        let evidence = Self.indexProgress(past: past, views: views, state: state, records: live,
                                          links: confirmedLinks, now: now)
        progress = evidence
        func latestProgress(_ stance: StanceSnapshot) -> Date {
            guard let ev = evidence[stance.id]?.last else { return .distantPast }
            return ev.eventAt ?? ev.recordedAt
        }
        ready = past.filter { $0.reviewSourceID == nil && evidence[$0.id]?.isEmpty == false }
            .sorted { latestProgress($0) > latestProgress($1) }
            let mature = calendar.date(byAdding: .day, value: -7, to: today) ?? today
            reviewCandidates = past.filter {
                $0.reviewSourceID == nil && $0.verifiedAt == nil && !$0.isDeferred(at: now)
                    && ($0.day.date <= mature || evidence[$0.id]?.isEmpty == false || $0.deferredUntil != nil)
                    && !routineSet.contains($0.id)
            }.sorted { latestProgress($0) > latestProgress($1) }
    }

    static func permits(_ stance: StanceSnapshot, in state: RecallState) -> Bool {
        let live = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        return state.cognition.analysis.permits(stance, records: live) && !stance.evidence.isEmpty && stance.sourceIDs.allSatisfy { live[$0] != nil }
            && stance.evidence.allSatisfy { ev in
                guard ThinkingEvidence.personal(ev, records: live, cognition: state.cognition), let record = live[ev.captureID] else { return false }
                return ev.sourceVersion == CaptureUnderstandingEngine.sourceVersion(record, in: state)
            }
    }

    public func review(for stance: StanceSnapshot) -> CaptureRecord? {
        guard let id = stance.reviewSourceID, let record = records[id],
              (record.tags.contains(CognitionThoughtInput.Mode.decisionReview.rawValue) || record.tags.contains(CognitionThoughtInput.Mode.signalAnswer.rawValue)) else { return nil }
        return record
    }

    public func related(to thread: CognitiveThread) -> [StanceSnapshot] {
        let topics = Set(thread.topicIDs)
        let sourceIDs = Set(thread.sourceIDs)
        let relatedIDs = Self.linkedIDs(sourceIDs, links: links)
        guard let start = thread.mentionDays.min(by: { $0.sortKey < $1.sortKey }) else { return [] }
        return allViews.filter {
            $0.day.sortKey >= start.sortKey && sourceIDs.isDisjoint(with: $0.sourceIDs)
                && ((!relatedIDs.isDisjoint(with: $0.sourceIDs))
                    || ($0.topicID.map(topics.contains) == true && ThinkingEvidence.related(thread.question, $0.statement)))
        }.sorted { $0.day.sortKey < $1.day.sortKey }
    }

    public struct Step: Identifiable {
        public let evidence: MemoryEvidence
        public let label: String
        public let text: String
        public var id: String { evidence.captureID.uuidString + "|" + text }
        var date: Date { evidence.eventAt ?? evidence.recordedAt }
    }

    public func timeline(_ thread: CognitiveThread) -> [Step] {
        var steps: [Step] = []
        let ordered = thread.evidence.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
        for (index, item) in ordered.enumerated() {
            let note = records[item.captureID]?.tags.contains(CognitionThoughtInput.Mode.thoughtOrStance.rawValue) == true
            let label = index == 0 ? RecallLocalization.both("最初的问题", "Initial question")
                : (note ? RecallLocalization.both("我的想法", "My thought") : RecallLocalization.both("再次提及", "Revisited"))
            steps.append(Step(evidence: item, label: label, text: ThinkingEvidence.display(item.quote)))
        }
        let linked = related(to: thread)
        let changed = Set(linked.compactMap(\.supersededBy))
        for stance in linked {
            guard let ev = stance.evidence.first else { continue }
            let label = changed.contains(stance.id) ? RecallLocalization.both("观点变化", "Changed view") : stance.kind.title
            steps.append(Step(evidence: ev, label: label, text: ThinkingEvidence.display(stance.statement)))
        }
        var seen = Set<String>()
        return steps.sorted { $0.date < $1.date }.filter { seen.insert($0.id).inserted }
    }

    public func followUps(for stance: StanceSnapshot) -> [MemoryEvidence] {
        progress[stance.id] ?? []
    }

    private static func linkedIDs(_ sources: Set<UUID>, links: [[MemoryEvidence]]) -> Set<UUID> {
        var ids = Set<UUID>()
        for group in links where group.contains(where: { sources.contains($0.captureID) }) {
            ids.formUnion(group.map(\.captureID))
        }
        return ids.subtracting(sources)
    }

    private static func indexProgress(past: [StanceSnapshot], views: [StanceSnapshot], state: RecallState,
                                      records: [UUID: CaptureRecord], links: [[MemoryEvidence]], now: Date) -> [UUID: [MemoryEvidence]] {
        guard !past.isEmpty else { return [:] }
        let topics = Set(past.compactMap(\.topicID))
        var byTopic: [UUID: [MemoryEvidence]] = [:]
        let privacy = PrivacyEngine()
        for summary in state.dailySummaries where summary.day <= now {
            for entry in summary.ledger where entry.ownedByUser && entry.kind == .matter {
                guard let topic = entry.topicID, topics.contains(topic) else { continue }
                let date = entry.occurredAt ?? summary.day
                guard date <= now else { continue }
                for quote in entry.quotes where quote.speaker == "user" {
                    guard quote.sourceIDs.allSatisfy({ records[$0] != nil }),
                          let id = quote.sourceIDs.first(where: { id in
                              guard let source = records[id], entry.evidenceIDs.contains(id),
                                    !source.tags.contains(CognitionThoughtInput.Mode.decisionReview.rawValue) else { return false }
                              return ThinkingEvidence.owns(quote.text, record: source)
                          }), let source = records[id] else { continue }
                    let ev = MemoryEvidence(captureID: id, fragment: 0,
                        quote: privacy.redact(String(quote.text.prefix(200))), speaker: "user",
                        sourceVersion: CaptureUnderstandingEngine.sourceVersion(source, in: state),
                        recordedAt: source.createdAt, eventAt: date,
                        sourceApp: source.sourceAppName, sourceBundle: source.sourceBundleIdentifier)
                    if !state.cognition.isSuppressed(subjectKey: ThinkingEvidence.key(ev)),
                       !ThinkingEvidence.editorialActivity(ev.quote),
                       state.cognition.analysis.labels[ThinkingAnalysis.key(ev)]?.personal != false {
                        byTopic[topic, default: []].append(ev)
                    }
                }
            }
        }
        for view in views {
            if let id = view.topicID { byTopic[id, default: []].append(contentsOf: view.evidence) }
        }
        var termsByQuote: [String: Set<String>] = [:]
        func terms(_ quote: String) -> Set<String> {
            if let existing = termsByQuote[quote] { return existing }
            let extracted = ThinkingEvidence.terms(quote)
            termsByQuote[quote] = extracted
            return extracted
        }
        var result: [UUID: [MemoryEvidence]] = [:]
        let byID = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for stance in past {
            var seen = Set(stance.sourceIDs)
            var candidates = stance.topicID.flatMap { byTopic[$0] } ?? []
            let confirmed = stance.supersededBy.flatMap { byID[$0] }?.evidence ?? []
            candidates.append(contentsOf: confirmed)
            let linked = linkedIDs(seen, links: links)
            candidates.append(contentsOf: links.flatMap { $0 }.filter { linked.contains($0.captureID) })
            let original = DailyKnowledgeEngine.topicKey(stance.statement)
            let originalTerms = terms(stance.statement)
            let later = candidates.filter { ev in
                guard LocalDay(ev.eventAt ?? ev.recordedAt).sortKey > stance.day.sortKey,
                      !seen.contains(ev.captureID), ev.captureID != stance.reviewSourceID,
                      DailyKnowledgeEngine.topicKey(ev.quote) != original else { return false }
                let shared = originalTerms.intersection(terms(ev.quote))
                guard linked.contains(ev.captureID) || confirmed.contains(ev) || shared.count >= 2 || shared.contains(where: { $0.count >= 4 }) else { return false }
                return seen.insert(ev.captureID).inserted
            }
            result[stance.id] = later.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
        }
        return result
    }
}
