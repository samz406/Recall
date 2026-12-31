import Foundation

/// Keep quotes verbatim for provenance. Clean only the derived display text.
public enum ThinkingEvidence {
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func display(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^\s*(?:#{1,6}\s+|>\s*|[-*]\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[*]+|__+|[~]{2}|[\x{0060}\x{200B}\x{FEFF}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func readable(_ text: String) -> Bool {
        isClean(display(text))
    }

    private static func isClean(_ s: String) -> Bool {
        return !CognitionExtractor.isNoiseOrFragmentQuote(s)
            && !CognitionExtractor.containsPromptInjection(s)
            && !matches(s, #"[�□]|[\p{Han}]\s*[Y丫]了?[、，,]\s*[\p{Han}]|(?:[，,：:、（(]|\.{3}|…|[，,]\s*(目前|但是|因为|以及|其中|同时|然后))$"#)
    }

    static func likelyReply(_ s: String) -> Bool {
        matches(s, #"^(?:我觉得你|我认为你|我建议你|建议你|你可以先|你需要|你们实际|你提到|你的.{1,12}(?:什么|如何|怎样)|如果你愿意|作为一个?AI|根据你|以下是|原文|引用|作者[说：:]|文章[中里]|对方认为|I recommend you|you should|as an AI)"#)
    }

    static func temporary(_ s: String) -> Bool {
        matches(s, #"(?:^|[：:，,。])\s*(?:(?:麻烦|请|你|再|顺便|帮我|给我|一起|直接|先|能不能|能否)\s*)*(?:看[一下]+|看看|改掉|改下|改一下|提交|合并一下|跑一下|重试(?!后(?:仍|依然|成功|失败|通过|发现))|翻译一下|帮我|生成一下|检查下|分析下|总结下|确认下|发给我)|(?:这样|这个方案|这个实现方案|一起改|可以了|改完|做好|完成了)(?:是否)?(?:可行|可以|行|好吗|了|掉)?[吗么呢]?[？?]$|^(?:please|can you|could you)\s+(?:check|review|fix|merge|send|run)\b"#)
    }

    static func acceptable(_ text: String) -> Bool {
        let s = display(text)
        return isClean(s) && !likelyReply(s) && !temporary(s)
    }

    static func key(_ ev: MemoryEvidence) -> String {
        "wrong-author|\(ev.captureID.uuidString)|\(display(ev.quote).prefix(120))"
    }

    static func owns(_ text: String, record: CaptureRecord) -> Bool {
        if record.textOrigin == .userInput, record.tags.contains("cognition"),
           let note = record.manualMatter?.detail {
            return !text.isEmpty && PrivacyEngine().redact(note).contains(text) && !CognitionExtractor.containsPromptInjection(text)
        }
        guard acceptable(text) else { return false }
        let raw = record.searchableText
        guard CognitionRefiner.matchesVerbatim(quote: text, in: raw) else { return false }
        let roles = #"(?im)^\s*(?:assistant|chatgpt|ai|助手|助理|引用|作者|资料|user|用户|我|you)\s*[:：]"#
        guard matches(raw, roles) else { return true }
        // If a transcript has role labels, the nearest preceding label must identify the user.
        let compact = text.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !compact.isEmpty else { return false }
        var mine = false
        var block = ""
        var found = false
        for line in raw.components(separatedBy: .newlines) {
            if matches(line, roles) {
                mine = matches(line, #"^\s*(?:user|用户|我|you)\s*[:：]"#)
                block = ""
            }
            block += line.components(separatedBy: .whitespaces).joined()
            if block.contains(compact) {
                if !mine { return false }
                found = true
                block = ""
            } else if block.count > compact.count {
                block = String(block.suffix(compact.count))
            }
        }
        return found
    }

    static func personal(_ ev: MemoryEvidence, records: [UUID: CaptureRecord], cognition: CognitionState) -> Bool {
        guard ev.speaker == "user", let record = records[ev.captureID],
              !cognition.isSuppressed(subjectKey: key(ev)) else { return false }
        return owns(ev.quote, record: record)
    }

    static func terms(_ text: String) -> Set<String> {
        let generic: Set<String> = ["问题","结果","一个","记录","这个","如果","是否","还是","应该","可以","现在","我觉","觉得","认为","目前","不同","使用","需要","可能","方案","已经","出现","没有","进行","如何","什么","怎么","the","and","for","with"]
        return Set(QuestionTerms.topicTerms(text).filter {
            $0.count >= 2 && $0.contains(where: { $0.isLetter }) && !generic.contains($0)
                && !CognitionExtractor.isGenericProcessConcept($0)
        })
    }

    /// Words that appear in nearly every technical note and say nothing about the subject.
    private static let commonTechnicalWords = ["大模型", "模型", "接口", "页面", "功能", "优化", "系统", "工具", "内容", "数据", "代码", "界面", "应用", "服务", "项目", "开发", "测试", "设计", "逻辑"]

    /// Terms left after removing generic technical words, so they cannot match on their own.
    static func distinctiveTerms(_ text: String) -> Set<String> {
        var stripped = text
        for word in commonTechnicalWords { stripped = stripped.replacingOccurrences(of: word, with: " ") }
        return terms(stripped)
    }

    static func distinctiveOverlap(_ lhs: String, _ rhs: String) -> Int {
        distinctiveTerms(lhs).intersection(distinctiveTerms(rhs)).count
    }

    static func related(_ lhs: String, _ rhs: String) -> Bool {
        let common = terms(lhs).intersection(terms(rhs))
        return common.count >= 2 || common.contains { $0.count >= 4 }
    }

    static func localConnection(_ signal: CognitiveSignal) -> Bool {
        let items = signal.evidence
        guard items.count >= 2 else { return false }
        // QuestionTerms removes query boilerplate such as 状态, which also splits concrete
        // subjects like 状态栏. Require the same literal subject in every independent record.
        if signal.kind == .architecturalChurn, signal.topicIDs.count == 1,
           Set(items.map(\.captureID)).count >= 3, let label = signal.topicLabels.first {
            let subject = String(label.prefix(3))
            if subject.count == 3, subject.range(of: #"^\p{Han}{3}$"#, options: .regularExpression) != nil,
               !CognitionExtractor.isGenericProcessConcept(subject),
               items.allSatisfy({ $0.quote.contains(subject) }) { return true }
        }
        let sets = items.map { terms($0.quote) }
        var connected: Set<Int> = [0]
        var pending = [0]
        while let i = pending.popLast() {
            for j in items.indices where !connected.contains(j) && items[i].captureID != items[j].captureID {
                let common = sets[i].intersection(sets[j])
                if common.count >= 2 || common.contains(where: { $0.count >= 4 }) {
                    connected.insert(j)
                    pending.append(j)
                }
            }
        }
        return connected.count == items.count
    }

    static func validDecision(_ text: String) -> Bool {
        !matches(text, #"^(?:如何|为什么|怎样|能否|是否)|[?？]$"#)
            && !matches(text, #"(?:不再是孤立|让.{0,18}不再|取决于|决定因素|决定了)"#)
    }
}

extension ThinkingEvidence {
    static func isCurrent(_ signal: CognitiveSignal, in state: RecallState,
                          records: [UUID: CaptureRecord], now: Date, calendar: Calendar) -> Bool {
        let cognition = state.cognition
        guard !cognition.isSuppressed(subjectKey: signal.connectionKey),
              !cognition.isSuppressed(subjectKey: signal.analysisKey) else { return false }
        for ev in signal.evidence + signal.counterEvidence {
            guard let source = records[ev.captureID],
                  !cognition.isSuppressed(subjectKey: key(ev)) else { return false }
            if ev.speaker == "user" {
                guard owns(ev.quote, record: source) else { return false }
            } else {
                guard signal.kind == .bridge, ev.speaker == "reference", readable(ev.quote),
                      CognitionRefiner.matchesVerbatim(quote: ev.quote, in: source.searchableText) else { return false }
            }
        }
        guard let latest = signal.evidence.map({ $0.eventAt ?? $0.recordedAt }).max(),
              calendar.startOfDay(for: latest) <= calendar.startOfDay(for: now) else { return false }
        let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: latest),
                                          to: calendar.startOfDay(for: now)).day ?? 0
        if signal.kind == .discovery && age > 14 { return false }
        if signal.kind != .principleCandidate && !signal.stanceIDs.isEmpty {
            for view in cognition.stances where signal.stanceIDs.contains(view.id) {
                if !cognition.analysis.permits(view, records: records) { return false }
            }
        }
        for ev in signal.evidence where ev.speaker == "user" {
            if cognition.analysis.labels[ThinkingAnalysis.key(ev)]?.personal == false { return false }
        }
        if signal.kind == .bridge { return age <= 14 }
        if signal.kind == .openLoop {
            guard age <= 21, let id = signal.threadIDs.first,
                  let thread = cognition.threads.first(where: { $0.id == id }),
                  thread.isActiveOpen(at: now), acceptable(thread.question),
                  thread.origin == .userAdded || thread.evidence.allSatisfy(cognition.analysis.permitsQuestion),
                  !CognitionDetectors.hasSubsequentCompletion(for: thread, in: state, calendar: calendar) else { return false }
        }
        if signal.kind == .untestedAssumption {
            if cognition.stances.contains(where: { signal.stanceIDs.contains($0.id) && ($0.reviewSourceID != nil || $0.verifiedAt != nil) }) { return false }
        }
        guard [.architecturalChurn, .recurringBlocker, .openLoop, .discovery].contains(signal.kind) else { return true }
        if signal.kind == .architecturalChurn {
            guard age <= 7, !signal.body.contains("仍未收敛"), !signal.headline.hasPrefix("高频返工"), !signal.body.contains("without converging") else { return false }
        }
        if signal.kind == .recurringBlocker && age > 14 { return false }
        for id in signal.topicIDs {
            if let topic = state.topicRegistry.topic(id: id), topic.lifecycle == .done || topic.lifecycle == .archived { return false }
        }
        for summary in state.dailySummaries where summary.day >= calendar.startOfDay(for: latest) && summary.day <= now {
            for entry in summary.ledger where entry.ownedByUser && entry.kind == .matter {
                let sameID = entry.topicID.map { signal.topicIDs.contains($0) }
                let same = sameID ?? (entry.topic.map { signal.topicLabels.contains($0) } ?? false)
                guard same, (entry.occurredAt ?? summary.day) >= latest,
                      entry.evidenceIDs.contains(where: { records[$0] != nil }) else { continue }
                let relevant = signal.evidence.contains { ev in
                    entry.evidenceIDs.contains(ev.captureID) || ThinkingEvidence.related(ev.quote, entry.detail)
                }
                guard relevant else { continue }
                if CognitionExtractor.isCompletedStatus(entry.status) { return false }
                for q in entry.quotes where q.speaker == "user" && CognitionExtractor.isResolutionStatement(q.text) {
                    if q.sourceIDs.contains(where: { id in
                        guard let record = records[id] else { return false }
                        return owns(q.text, record: record)
                    }) { return false }
                }
            }
        }
        return true
    }

    /// Recheck old snapshots before any automated model request. No recapture or wholesale rebuild.
    static func audit(_ state: inout RecallState) -> Bool {
        let snapshot = state
        let old = snapshot.cognition
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        func trusted(_ ev: MemoryEvidence) -> Bool {
            guard personal(ev, records: records, cognition: old), let source = records[ev.captureID] else { return false }
            return ev.sourceVersion == CaptureUnderstandingEngine.sourceVersion(source, in: snapshot)
        }
        var migratedQuestions: [(question: String, stance: StanceSnapshot, evidence: MemoryEvidence)] = []
        let discarded = Set(old.stances.filter { stance in
            let allTrusted = stance.evidence.allSatisfy(trusted)
            if !allTrusted { return true }
            let isExplicitOrReviewed = stance.reviewSourceID != nil || ThinkingAnalysis.isExplicitThinkingEntry(stance, records: records)
            if !isExplicitOrReviewed && stance.kind != .principle {
                if isExplicitReflectionQuestion(stance.statement),
                   let primary = stance.evidence.first,
                   let extracted = CognitionExtractor.extractQuestion(from: stance.statement, topicTitle: stance.subjectLabel) {
                    migratedQuestions.append((extracted, stance, primary))
                    return true
                }
                if !plausibleView(stance.statement) {
                    return true
                }
            }
            if !stance.originSummaryIDs.isEmpty && !acceptable(stance.statement) {
                return true
            }
            if stance.kind == .decision && !validDecision(stance.statement) {
                return true
            }
            return false
        }.map(\.id))
        var ignored = Set<UUID>()
        var retained: [CognitiveThread] = []
        for var thread in old.threads {
            let verified = thread.evidence.filter { ev in
                trusted(ev) && (thread.origin != .statedQuestion || !editorialActivity(ev.quote))
            }
            let invalidQuestion = thread.origin == .statedQuestion && !acceptable(thread.question)
            if verified.count != thread.evidence.count || invalidQuestion {
                ignored.insert(thread.id)
                guard !verified.isEmpty else { continue }
                if thread.origin == .statedQuestion {
                    guard let replacement = verified.compactMap({
                        CognitionExtractor.extractQuestion(from: $0.quote, topicTitle: nil)
                    }).first else { continue }
                    thread.question = replacement
                }
                thread.evidence = verified
                let keys = Set(verified.map { CognitionState.evidenceSummaryKey($0) })
                thread.evidenceSummaryMap = thread.evidenceSummaryMap.filter { keys.contains($0.key) }
                thread.originSummaryIDs = Array(Set(thread.evidenceSummaryMap.values))
                thread.mentionDays = Array(Set(verified.map { LocalDay($0.eventAt ?? $0.recordedAt) }))
                    .sorted { $0.sortKey < $1.sortKey }
            }
            retained.append(thread)
        }
        guard !discarded.isEmpty || !ignored.isEmpty else { return false }
        state.cognition.stances.removeAll { discarded.contains($0.id) }
        state.cognition.threads = retained
        for item in migratedQuestions {
            let sourceIDs = Set(item.stance.sourceIDs)
            let alreadyTracked = state.cognition.threads.contains { !sourceIDs.isDisjoint(with: $0.sourceIDs) }
            guard !alreadyTracked else { continue }
            CognitionExtractor.mergeThread(
                question: item.question,
                origin: .userAdded,
                blockerCategory: nil,
                topicUUID: item.stance.topicID,
                day: item.stance.day,
                evidence: item.evidence,
                summaryID: item.stance.originSummaryIDs.first,
                now: item.stance.createdAt,
                into: &state.cognition
            )
        }
        state.cognition.verifiedStanceRelations.removeAll { discarded.contains($0.oldStanceID) || discarded.contains($0.newStanceID) }
        for i in state.cognition.stances.indices {
            if let id = state.cognition.stances[i].supersededBy, discarded.contains(id) {
                state.cognition.stances[i].supersededBy = nil
                state.cognition.stances[i].changeReason = nil
                state.cognition.stances[i].changeReasonSourceID = nil
            }
        }
        state.cognition.signals.removeAll {
            !discarded.isDisjoint(with: $0.stanceIDs) || !ignored.isDisjoint(with: $0.threadIDs)
        }
        state.cognition.revision = UUID()
        return true
    }
}

extension CognitiveSignal {
    var connectionKey: String {
        "unrelated|" + evidence.map { ThinkingEvidence.key($0) }.sorted().joined(separator: "|")
    }

    var analysisKey: String {
        "insight-v1|\(kind.rawValue)|\(inputStamp)|\(connectionKey)"
    }
}

extension ThinkingEvidence {
    static func cleanNotices(_ state: inout RecallState) {
        let ids = Set(state.cognition.signals.map(\.id))
        state.attentionInbox.removeAll { item in
            guard item.kind == .cognition, let id = item.signalID else { return false }
            return !ids.contains(id)
        }
    }
}
