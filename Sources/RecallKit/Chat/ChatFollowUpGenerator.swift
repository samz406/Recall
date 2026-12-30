import Foundation

public struct ChatFollowUpSuggestion: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let prompt: String

    public init(label: String, prompt: String) {
        self.id = prompt
        self.label = label
        self.prompt = prompt
    }
}

/// Pure local deterministic follow-up suggester tailored to question intent, cited evidence type,
/// active matter statuses, and scope. Never invokes a model.
public enum ChatFollowUpGenerator {
    public static func suggestions(
        lastQuestion: String,
        lastAnswer: ConversationMessage,
        scope: MemoryQueryScope,
        matterFiles: [MatterFile],
        state: RecallState,
        askedPrompts: Set<String> = [],
        limit: Int = 2
    ) -> [ChatFollowUpSuggestion] {
        guard limit > 0,
              lastAnswer.role == .assistant,
              lastAnswer.helpful != false,
              !lastAnswer.citations.isEmpty,
              !AnswerGrounding.isFallbackReply(lastAnswer.content),
              !AnswerGrounding.isNoEvidenceReply(lastAnswer.content),
              !lastAnswer.content.hasPrefix("已记住："),
              !lastAnswer.content.hasPrefix("Remembered:") else {
            return []
        }

        let citationSet = Set(lastAnswer.citations)
        let intent = MemoryQuestionIntent(question: lastQuestion)
        let matchedMatters = matchedMatterFiles(for: citationSet, in: matterFiles)
        let isMultiTopicAnswer = matchedMatters.count >= 2 || Self.distinctTopicBulletCount(in: lastAnswer.content) >= 3
        let alreadyDiscussesBoundaries = ["边界", "待验收", "待验证", "尚未验证", "edge case", "pending verification"]
            .contains { lastAnswer.content.localizedCaseInsensitiveContains($0) }
        let isReferenceDominant = isLearningOrReferenceContext(
            question: lastQuestion,
            citationSet: citationSet,
            state: state
        )
        let hasOpenMatter = hasActiveOpenStatus(
            citationSet: citationSet,
            matchedMatters: matchedMatters,
            state: state
        )

        var pool: [ChatFollowUpSuggestion] = []

        // 1. Learning / reference / reading notes: actionable insights & synthesis, never awkward follow-up reminders.
        if isReferenceDominant {
            pool.append(ChatFollowUpSuggestion(
                label: RecallLocalization.both("提炼可直接落地的行动启发", "Extract actionable takeaways"),
                prompt: RecallLocalization.both("基于这些记录，提炼 2–3 条可以直接落地的行动启发", "Extract 2–3 concrete, actionable takeaways from these notes")
            ))
            pool.append(ChatFollowUpSuggestion(
                label: RecallLocalization.both("结合相关记录梳理核心要点", "Synthesize key points"),
                prompt: RecallLocalization.both("结合这些相关记录，帮我系统梳理核心要点与脉络", "Synthesize the core ideas and structure across these related notes")
            ))
        }

        // 2. Decision / architecture / troubleshooting: only use singular "这个方案" when answer focuses on one topic,
        //    and avoid asking about edge cases/boundaries when the answer already explicitly covered them.
        if (intent == .decision || intent == .solution) && !isMultiTopicAnswer {
            pool.append(ChatFollowUpSuggestion(
                label: RecallLocalization.both("按时间线梳理方案演变与依据", "Timeline of decision evolution"),
                prompt: RecallLocalization.both("按时间线梳理这个方案的演变过程与关键依据", "Trace how this decision or solution evolved chronologically and why")
            ))
            if !alreadyDiscussesBoundaries {
                pool.append(ChatFollowUpSuggestion(
                    label: RecallLocalization.both("还有哪些待验证的边界条件？", "Open edge cases to verify?"),
                    prompt: RecallLocalization.both("围绕这个方案还有哪些待验证的边界条件或风险？", "What edge cases or open risks remain to verify around this approach?")
                ))
            }
        }

        // 3. Cross-topic overview in global scope: drill into top matched matters by name.
        if scope.topicID == nil, matchedMatters.count >= 2, !isReferenceDominant {
            for matter in matchedMatters.prefix(2) {
                let shortTitle = clippedTitle(matter.title, limit: 16)
                pool.append(ChatFollowUpSuggestion(
                    label: RecallLocalization.both("展开看看「\(shortTitle)」的进展", "Drill into “\(shortTitle)”"),
                    prompt: RecallLocalization.both("展开看看「\(matter.title)」的具体进展与下一步", "Walk through the specific progress and next steps for “\(matter.title)”")
                ))
            }
        }

        // 4. Open / in-progress / pending / blocked matters: blockers & tomorrow follow-up reminder.
        if hasOpenMatter, !isReferenceDominant {
            let openLabel = isMultiTopicAnswer
                ? RecallLocalization.both("列出目前最急的待办与卡点", "List top urgent to-dos & blockers")
                : RecallLocalization.both("围绕这件事还有哪些待办或阻碍？", "Remaining to-dos or blockers?")
            let openPrompt = isMultiTopicAnswer
                ? RecallLocalization.both("从上面这些事项里，按优先级列出目前最急的待办与卡点", "Prioritize the most urgent to-dos and blockers across these items")
                : RecallLocalization.both("围绕这件事还有哪些待办或阻碍？", "What to-dos or blockers remain around this?")
            pool.append(ChatFollowUpSuggestion(label: openLabel, prompt: openPrompt))
            if !isMultiTopicAnswer {
                pool.append(ChatFollowUpSuggestion(
                    label: RecallLocalization.both("明早 9 点提醒我跟进", "Remind me tomorrow at 9 AM"),
                    prompt: RecallLocalization.both("明天上午 9 点提醒我跟进这件事", "Remind me tomorrow at 9 AM to follow up on this")
                ))
            }
        }

        // 5. Fallback pool for factual recall / completed summaries.
        if !isReferenceDominant && !isMultiTopicAnswer {
            pool.append(ChatFollowUpSuggestion(
                label: RecallLocalization.both("按时间线梳理关键节点", "Timeline of key milestones"),
                prompt: RecallLocalization.both("按时间先后梳理这件事的关键节点与结论", "Lay out the key milestones and conclusions in chronological order")
            ))
        }
        pool.append(ChatFollowUpSuggestion(
            label: RecallLocalization.both("只保留当前待推进的下一步", "Keep only active next steps"),
            prompt: RecallLocalization.both("只保留目前仍需推进或待验收的下一步行动清单", "List only the remaining next actions or items awaiting verification")
        ))
        pool.append(ChatFollowUpSuggestion(
            label: RecallLocalization.both("结合相关记录补充上下文", "Add more related context"),
            prompt: RecallLocalization.both("结合相关记录，还有哪些需要补充的背景或关联信息？", "What additional background or linked context exists in related records?")
        ))

        var seen: Set<String> = []
        let unique = pool.filter { seen.insert($0.prompt).inserted }
        let filtered = unique.filter { !askedPrompts.contains($0.prompt) }
        return Array(filtered.prefix(limit))
    }

    private static func matchedMatterFiles(for citationSet: Set<UUID>, in matterFiles: [MatterFile]) -> [MatterFile] {
        matterFiles
            .compactMap { file -> (file: MatterFile, hits: Int)? in
                let hits = file.evidenceIDs.reduce(into: 0) { count, id in
                    if citationSet.contains(id) { count += 1 }
                }
                guard hits > 0 else { return nil }
                return (file, hits)
            }
            .sorted { lhs, rhs in
                if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
                if lhs.file.latest.status.isOpenMatter != rhs.file.latest.status.isOpenMatter {
                    return lhs.file.latest.status.isOpenMatter
                }
                return lhs.file.latest.date > rhs.file.latest.date
            }
            .map(\.file)
    }

    private static func isLearningOrReferenceContext(
        question: String,
        citationSet: Set<UUID>,
        state: RecallState
    ) -> Bool {
        let learningKeywords = ["学了", "学习", "笔记", "读了", "阅读", "书", "观点", "资料", "研读", "文章", "课程", "管理知识", "book", "notes", "learned", "reading", "article"]
        if learningKeywords.contains(where: { question.localizedCaseInsensitiveContains($0) }) {
            return true
        }
        var referenceCount = 0
        var workCount = 0
        for review in state.dailySummaries {
            for item in review.items where !Set(item.evidenceIDs).isDisjoint(with: citationSet) {
                if item.knowledge?.kind == .reference { referenceCount += 1 }
                else if item.knowledge?.kind == .matter || item.knowledge?.kind == .agreement { workCount += 1 }
            }
            for entry in review.ledger where !Set(entry.evidenceIDs).isDisjoint(with: citationSet) {
                if entry.kind == .reference { referenceCount += 1 }
                else if entry.kind == .matter || entry.kind == .agreement { workCount += 1 }
            }
        }
        for claim in state.memoryKnowledge.claims where claim.usable() && !Set(claim.sourceIDs).isDisjoint(with: citationSet) {
            if claim.kind == .reference { referenceCount += 1 }
            else if claim.kind == .event || claim.kind == .action { workCount += 1 }
        }
        return referenceCount > 0 && referenceCount >= workCount
    }

    private static func hasActiveOpenStatus(
        citationSet: Set<UUID>,
        matchedMatters: [MatterFile],
        state: RecallState
    ) -> Bool {
        if matchedMatters.contains(where: { $0.latest.status.isOpenMatter }) {
            return true
        }
        let openStatuses: Set<String> = ["inProgress", "pending", "blocked", "progressed"]
        for review in state.dailySummaries {
            for item in review.items where !Set(item.evidenceIDs).isDisjoint(with: citationSet) {
                if let status = item.knowledge?.status, openStatuses.contains(status) { return true }
            }
            for entry in review.ledger where !Set(entry.evidenceIDs).isDisjoint(with: citationSet) {
                if openStatuses.contains(entry.status) { return true }
            }
        }
        for claim in state.memoryKnowledge.claims where claim.usable() && !Set(claim.sourceIDs).isDisjoint(with: citationSet) {
            if let status = claim.status, status.isOpenMatter { return true }
        }
        return false
    }

    private static func distinctTopicBulletCount(in content: String) -> Int {
        var labels = Set<String>()
        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: #"^(?:[-*•·▪]|\d+[.、])\s*(?:\*\*)?([^：:。！？!?\n]{2,18})(?:\*\*)?[：:]"#, options: .regularExpression) else {
                continue
            }
            let prefix = String(trimmed[range])
            labels.insert(prefix)
        }
        return labels.count
    }

    private static func clippedTitle(_ title: String, limit: Int) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }
}

/// Deterministic, zero-network actionable bullet item extracted from an assistant answer so users can
/// turn a specific finding (e.g. pending verification / follow-up) into a reminder draft in one click.
public struct ChatActionableItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let title: String
    public let detail: String
    public let sourceIDs: [UUID]

    public init(label: String, title: String, detail: String, sourceIDs: [UUID]) {
        self.id = title
        self.label = label
        self.title = title
        self.detail = detail
        self.sourceIDs = sourceIDs
    }
}

public enum ChatActionableExtractor {
    private static let actionKeywords = [
        "待验收", "待验证", "待处理", "待确认", "待办", "待推进", "需要", "仍需", "尚未", "还没", "还未",
        "跟进", "重新生成", "下一步", "卡点", "阻碍", "todo", "pending", "follow up", "needs verification"
    ]

    public static func extract(from message: ConversationMessage, limit: Int = 2) -> [ChatActionableItem] {
        guard limit > 0,
              message.role == .assistant,
              message.helpful != false,
              message.reminderAttachment == nil,
              !message.citations.isEmpty,
              !AnswerGrounding.isFallbackReply(message.content),
              !AnswerGrounding.isNoEvidenceReply(message.content),
              !message.content.hasPrefix("已记住："),
              !message.content.hasPrefix("Remembered:") else {
            return []
        }

        var items: [ChatActionableItem] = []
        var seenTitles = Set<String>()
        for rawLine in message.content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let bulletRange = trimmed.range(of: #"^(?:[-*•·▪]|\d+[.、])\s+"#, options: .regularExpression) else {
                continue
            }
            let body = String(trimmed[bulletRange.upperBound...])
            guard actionKeywords.contains(where: { body.localizedCaseInsensitiveContains($0) }) else { continue }

            let citedNums = AnswerGrounding.citationNumbers(body)
            let citedIDs = citedNums.compactMap { num -> UUID? in
                guard num >= 1, num <= message.citations.count else { return nil }
                return message.citations[num - 1]
            }.memoryUnique()
            let sources = citedIDs.isEmpty ? Array(message.citations.prefix(2)) : citedIDs

            let cleaned = body
                .replacingOccurrences(of: #"\[\d+\]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 6 else { continue }

            let title: String
            let detail: String
            if let colonRange = cleaned.range(of: #"^([^：:]{2,18})[：:]\s*"#, options: .regularExpression) {
                let prefix = String(cleaned[colonRange]).trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
                let rest = String(cleaned[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let actionableClause = Self.actionableClause(in: rest) ?? rest
                let combined = "\(prefix)：\(actionableClause)"
                title = combined.count > 44 ? String(combined.prefix(44)) + "…" : combined
                detail = cleaned
            } else {
                let actionableClause = Self.actionableClause(in: cleaned) ?? cleaned
                title = actionableClause.count > 44 ? String(actionableClause.prefix(44)) + "…" : actionableClause
                detail = cleaned
            }

            guard seenTitles.insert(title).inserted else { continue }
            let shortLabel = title.count > 22 ? String(title.prefix(22)) + "…" : title
            items.append(ChatActionableItem(label: shortLabel, title: title, detail: detail, sourceIDs: sources))
            if items.count >= limit { break }
        }
        return items
    }

    private static func actionableClause(in text: String) -> String? {
        let clauses = text
            .components(separatedBy: CharacterSet(charactersIn: "；;。！？!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return clauses.first(where: { clause in
            actionKeywords.contains { clause.localizedCaseInsensitiveContains($0) }
        })
    }
}
