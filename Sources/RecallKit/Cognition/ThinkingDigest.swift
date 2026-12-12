import Foundation

/// Presentation rules shared by Thinking and Today. The detector's raw score is a
/// within-category priority, not a confidence or a probability.
public enum ThinkingDigest {
    public static let threshold = 80
    public static let dailyLimit = 3

    public static func quality(_ signal: CognitiveSignal, now: Date = .now) -> Int {
        let records = Set(signal.evidence.map(\.captureID))
        let quotes = Set(signal.evidence.map { DailyKnowledgeEngine.topicKey($0.quote) }.filter { !$0.isEmpty })
        let dates = signal.evidence.map { $0.eventAt ?? $0.recordedAt }
        let days = Set(dates.map { LocalDay($0) })
        guard signal.kind != .principleCandidate, signal.kind != .reentryBrief,
              records.count >= 2, !quotes.isEmpty, !signal.body.isEmpty, !signal.question.isEmpty,
              let last = dates.max() else { return 0 }
        let related = Set(signal.topicIDs).count > 1 || signal.conceptIDs.count > 1
        let contrast = related || signal.stanceRelation != nil || !signal.counterEvidence.isEmpty
            || signal.targetGoalClaimID != nil || signal.kind == .attentionDrift
        let novelty = quotes.count == 1 ? 10 : (contrast ? 25 : 20)
        let relevance = signal.targetGoalClaimID != nil || !signal.threadIDs.isEmpty || !signal.stanceIDs.isEmpty ? 20 : 16
        let evidence = min(20, 10 + 2 * min(3, records.count) + 2 * min(2, days.count))
        let insight = contrast || days.count >= 3 || signal.kind == .untestedAssumption ? 15 : 10
        let age = max(0, now.timeIntervalSince(last)) / 86_400
        let timing = age <= 7 ? 10 : (age <= 30 ? 7 : 2)
        let action = signal.question.count >= 10 && signal.question != signal.headline ? 10 : 5
        return novelty + relevance + evidence + insight + timing + action
    }

    public static func selection(in state: RecallState, principles: Bool = false,
                                 now: Date = .now, calendar: Calendar = .current) -> [CognitiveSignal] {
        let cognition = state.cognition
        guard cognition.settings.enabled, !cognition.signals.isEmpty else { return [] }
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        let shown = cognition.signals.filter { signal in
            signal.kind != .principleCandidate && signal.presentedAt.map { calendar.isDate($0, inSameDayAs: now) } == true
        }
        let pinned = Set(shown.map(\.id))
        let presentations = cognition.presentationDates.filter { calendar.isDate($0, inSameDayAs: now) }
        var slots = max(0, dailyLimit - max(presentations.count, shown.count))
        var versions: [UUID: String] = [:]
        var candidates: [(signal: CognitiveSignal, score: Int)] = []
        for signal in cognition.signals {
            guard signal.isVisible(at: now), (signal.kind == .principleCandidate) == principles,
                  signal.kind != .reentryBrief, CognitionDetectors.passesAdmissionGates(signal, in: state),
                  signal.sourceIDs.allSatisfy({ records[$0] != nil }) else { continue }
            let points = quality(signal, now: now)
            if !principles {
                guard points >= threshold, signal.presentedAt == nil || signal.deferredUntil != nil || pinned.contains(signal.id) else { continue }
            }
            let ids = Set((signal.evidence + signal.counterEvidence).map(\.captureID))
            for id in ids where versions[id] == nil {
                if let record = records[id] { versions[id] = CaptureUnderstandingEngine.sourceVersion(record, in: state) }
            }
            guard CognitionDetectors.inputStamp(for: Array(ids), versions: versions) == signal.inputStamp else { continue }
            candidates.append((signal, points))
        }
        candidates.sort { a, b in
            if pinned.contains(a.signal.id) != pinned.contains(b.signal.id) { return pinned.contains(a.signal.id) }
            if a.score != b.score { return a.score > b.score }
            if a.signal.score != b.signal.score { return a.signal.score > b.signal.score }
            return a.signal.id.uuidString < b.signal.id.uuidString
        }
        if principles { return candidates.map { $0.signal } }
        var result: [CognitiveSignal] = []
        for (signal, _) in candidates {
            guard result.count < dailyLimit else { break }
            if !pinned.contains(signal.id) {
                guard slots > 0, !result.contains(where: {
                    $0.subjectKey == signal.subjectKey || $0.inputStamp == signal.inputStamp
                }) else { continue }
                slots -= 1
            }
            result.append(signal)
        }
        return result
    }

    public static func focusSummary(_ diff: CognitiveSnapshotDiff) -> String? {
        guard let lead = diff.shareDeltas.max(by: { $0.currentShare < $1.currentShare }) else { return nil }
        let label = lead.title
        let top = RecallLocalization.both("近 30 天，记录最多的是「\(label)」，分布在 \(lead.activeDays) 天。",
                                         "Over 30 days, “\(label)” appeared most often, on \(lead.activeDays) days.")
        guard let previous = diff.previous, previous.recordedDays >= 3, diff.current.recordedDays >= 3,
              let change = diff.shareDeltas.filter({ $0.activeDays >= 2 }).max(by: { abs($0.delta) < abs($1.delta) }),
              abs(change.delta) >= 0.03 else { return top }
        let old = Int((change.previousShare * 100).rounded())
        let new = Int((change.currentShare * 100).rounded())
        let comparison = RecallLocalization.both("「\(change.title)」的记录占比从 \(old)% 变为 \(new)%。",
                                                "“\(change.title)” went from \(old)% to \(new)% of records.")
        let prompt = change.isNew
            ? RecallLocalization.both("这是一个新方向，还是原来的事情换了名字？", "Is this a new direction or a new name for ongoing work?")
            : RecallLocalization.both("对照一下这两个月的目标，这个变化符合你的预期吗？", "Does that match the priorities you set for these two months?")
        return top + " " + comparison + " " + prompt
    }
}

public extension CognitiveSignal {
    /// Distinguish recorded facts from a possible explanation and a question that tests it.
    var reflection: (interpretation: String, prompt: String) {
        let ordered = evidence.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
        let first = String((ordered.first?.quote ?? "").prefix(36))
        let last = String((ordered.last?.quote ?? "").prefix(36))
        let subject = topicLabels.first ?? headline
        let idea: String
        var prompt = question
        switch kind {
        case .architecturalChurn:
            let counts = ordered.reduce(into: [String: Set<UUID>]()) { counts, item in
                for term in QuestionTerms.topicTerms(item.quote) where (3...18).contains(term.count)
                    && !CognitionExtractor.isGenericProcessConcept(term) && term.contains(where: { $0.isLetter }) {
                    counts[term, default: []].insert(item.captureID)
                }
            }
            let shared = counts.filter { $0.value.count >= 2 }.sorted {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                if $0.key.count != $1.key.count { return $0.key.count > $1.key.count }
                return $0.key < $1.key
            }.first
            if let shared {
                idea = RecallLocalization.both("有 \(shared.value.count) 条记录都提到「\(shared.key)」。先对照每次修改前后的预期结果。若同一条件反复失效，可以把它写成回归用例。",
                                              "“\(shared.key)” appears in \(shared.value.count) records. Compare the intended outcomes and turn a recurring failure into a regression test.")
            } else {
                idea = RecallLocalization.both("把「\(first)」和「\(last)」放在一起看。若两次修改都影响同一条验收条件，先把它写成回归用例，能帮你区分旧问题复发和新需求。",
                                          "Compare “\(first)” with “\(last)”. If both touch the same acceptance criterion, a regression test could separate recurring defects from new requirements.")
            }
            prompt = RecallLocalization.both("如果只能为「\(subject)」保留一条长期有效的验收标准，你会选哪条？", "Which single acceptance criterion should outlast the next change to “\(subject)”?")
        case .recurringBlocker:
            idea = RecallLocalization.both("几件事卡在相似的环节，可能缺少同一个前置条件。先找一次顺利通过的记录，看当时提前准备了什么。", "These cases may share a prerequisite. Compare them with one that went smoothly and check what was ready earlier.")
        case .openLoop:
            idea = counterEvidence.isEmpty
                ? RecallLocalization.both("最近一次你写到「\(last)」。如果再花一周收集资料仍不会改变选择，下一步或许可以先做一次小试验。", "Your latest note was “\(last)”. If another week of reading would not change the choice, a small test may help.")
                : RecallLocalization.both("另有一条进展「\(String(counterEvidence[0].quote.prefix(42)))」。它可能已经回答了问题的一部分。", "A later note, “\(String(counterEvidence[0].quote.prefix(42)))”, may already answer part of this.")
            prompt = RecallLocalization.both("今天再看，哪一条新证据会让你改变选择？", "What new evidence would change your choice today?")
        case .attentionDrift:
            idea = RecallLocalization.both("阶段收尾和记录习惯变化都可能造成这种差异。先核对最近一次实际交付，记录占比只能反映你记下了什么。", "A milestone or a change in note-taking may explain this. Check the latest outcome before inferring effort from record share.")
            prompt = RecallLocalization.both("如果下个月保持这种分布，哪个长期目标最需要你重新安排？", "If this pattern continued for a month, which long-term goal would need a new plan?")
        case .stanceShift:
            idea = stanceRelation == .reverse
                ? RecallLocalization.both("这两次判断看起来方向相反。先核对当时的目标和约束是否相同，情境不同可能让两种选择都成立。", "These positions look opposed. Different goals or constraints could make both choices reasonable.")
                : RecallLocalization.both("后一次表述可能补充了早先判断的适用条件。可以把两个情境分开，看看各自适合哪种选择。", "The later view may clarify where the earlier one applies. Compare the conditions for each choice.")
            prompt = RecallLocalization.both("回到第一次做决定的情境，你还会采用现在的做法吗？", "Would you make today's choice under the original conditions?")
        case .bridge:
            idea = RecallLocalization.both("「\(first)」和「\(last)」可以互相参照。先找出两边共同的限制，再试着把一边的做法移到另一边。", "Compare “\(first)” and “\(last)”. Identify a shared constraint before transferring a solution.")
            prompt = RecallLocalization.both("两边最关键的差异是什么？它会让这个类比失效吗？", "Which difference could break this analogy?")
        case .untestedAssumption:
            if subkind == "noAlternatives" {
                idea = RecallLocalization.both("可以先定一个切换条件。这样即使已经投入了时间，也能判断什么时候值得换方案。", "Define a switch point now so past effort does not decide whether you change course.")
                break
            }
            idea = subkind == "singleSource"
                ? RecallLocalization.both("这些记录来自同一个应用。它们可能有不同的信息源，可以先查一查有没有独立的反例。", "Repeated mentions may come from a single source. Look for an independent counterexample.")
                : RecallLocalization.both("后续记录提到「\(last)」。它能提供核对线索，但还需要和当初预期的结果逐项比较。", "A later record says “\(last)”. Compare it with the original prediction before drawing a conclusion.")
        case .principleCandidate, .reentryBrief:
            idea = ""
        }
        return (idea, prompt)
    }
}
