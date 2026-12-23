import Foundation

/// Bounded, structured reasons explaining why an Ask answer was unhelpful.
/// Never stores free-form executable prompt text.
public enum ChatFeedbackReason: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case tooVerbose
    case tooBrief
    case irrelevantSources
    case missingInfo
    case unclearConclusion
    case inaccurateFact

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tooVerbose: RecallLocalization.both("太长/啰嗦", "Too verbose")
        case .tooBrief: RecallLocalization.both("不够详细", "Too brief")
        case .irrelevantSources: RecallLocalization.both("引用无关", "Irrelevant sources")
        case .missingInfo: RecallLocalization.both("漏了信息", "Missing info")
        case .unclearConclusion: RecallLocalization.both("结论不清", "Unclear conclusion")
        case .inaccurateFact: RecallLocalization.both("事实/状态不准", "Inaccurate fact")
        }
    }
}

/// Bounded, declarative presentation & grounding policies learned from Ask feedback.
/// Never executable prompts; explicit user settings in "关于我" always take precedence.
public enum ChatFeedbackRuleKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case concise
    case detailed
    case conclusionFirst
    case strictEvidence
    case thoroughCoverage

    public var id: String { rawValue }

    public var badgeTitle: String {
        switch self {
        case .concise: RecallLocalization.both("反馈偏好：更精简", "Learned: concise")
        case .detailed: RecallLocalization.both("反馈偏好：更详细", "Learned: detailed")
        case .conclusionFirst: RecallLocalization.both("反馈偏好：先给结论", "Learned: conclusion first")
        case .strictEvidence: RecallLocalization.both("反馈偏好：严格核对来源", "Learned: strict grounding")
        case .thoroughCoverage: RecallLocalization.both("反馈偏好：全面覆盖细节", "Learned: thorough coverage")
        }
    }

    public var title: String {
        switch self {
        case .concise: RecallLocalization.both("回答更精简", "Keep answers concise")
        case .detailed: RecallLocalization.both("适当展开细节", "Include more detail")
        case .conclusionFirst: RecallLocalization.both("先给核心结论", "Lead with the conclusion")
        case .strictEvidence: RecallLocalization.both("严格核对来源与状态边界", "Strict source & status grounding")
        case .thoroughCoverage: RecallLocalization.both("优先补齐关键细节与节点", "Prioritize complete coverage")
        }
    }

    public var instruction: String {
        switch self {
        case .concise:
            RecallLocalization.both(
                "回答尽量精简：先用 1 句话给出总览结论，再用简短要点（每条 1 句话）呈现核心事实，不重复同义边界说明，不堆砌琐碎技术细节",
                "Keep answers concise: lead with a 1-sentence takeaway followed by brief single-sentence bullets without repetition or minor trivia"
            )
        case .detailed:
            RecallLocalization.both(
                "回答适当展开关键背景、过程与具体细节，不要过度压缩",
                "Expand on key background, steps, and details rather than over-compressing"
            )
        case .conclusionFirst:
            RecallLocalization.both(
                "先用一句话给出清晰的核心结论，再分点展开对应依据",
                "Lead with a clear one-sentence conclusion before supporting bullet points"
            )
        case .strictEvidence:
            RecallLocalization.both(
                "只引用与问题直接相关的记录，严格区分已完成、进行中与线索，不相关内容宁缺毋滥",
                "Cite only directly relevant records and preserve strict status boundaries without padding"
            )
        case .thoroughCoverage:
            RecallLocalization.both(
                "作答前尽量核对同一主题下的关键节点、遗漏线索与最新进展，再合并归纳",
                "Check all key milestones and related records for the topic before summarizing"
            )
        }
    }

    /// Maps into `MemoryPersonalization.preferenceSlot` so explicit "关于我" settings win on conflict.
    public var preferenceSlot: String {
        switch self {
        case .concise, .detailed: "response-length"
        case .conclusionFirst: "response-conclusion-first"
        case .strictEvidence: "chat-strict-evidence"
        case .thoroughCoverage: "chat-thorough-coverage"
        }
    }
}

/// Minimal, privacy-preserving record of an explicit Ask thumbs-up / thumbs-down submission.
/// Stores zero question text, zero answer body, and zero raw OCR.
public struct ChatAnswerFeedbackEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var messageID: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var helpful: Bool
    public var reasons: [ChatFeedbackReason]
    public var citedSourceIDs: [UUID]
    public var topicID: String?
    public var answerLength: Int
    public var hadConclusionLead: Bool

    public init(
        messageID: UUID,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        helpful: Bool,
        reasons: [ChatFeedbackReason] = [],
        citedSourceIDs: [UUID] = [],
        topicID: String? = nil,
        answerLength: Int = 0,
        hadConclusionLead: Bool = false
    ) {
        self.id = messageID
        self.messageID = messageID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.helpful = helpful
        self.reasons = helpful ? [] : Array(reasons.memoryUnique())
        self.citedSourceIDs = Array(citedSourceIDs.memoryUnique().prefix(20))
        self.topicID = topicID
        self.answerLength = max(0, answerLength)
        self.hadConclusionLead = hadConclusionLead
    }
}

public struct ChatFeedbackSettings: Codable, Equatable, Sendable {
    public var learningEnabled: Bool = true
    public var disabledRules: [ChatFeedbackRuleKind] = []

    public init(learningEnabled: Bool = true, disabledRules: [ChatFeedbackRuleKind] = []) {
        self.learningEnabled = learningEnabled
        self.disabledRules = disabledRules
    }
}

public struct ChatFeedbackProfile: Codable, Equatable, Sendable {
    public static let maxEntries = 200

    public var settings: ChatFeedbackSettings = ChatFeedbackSettings()
    public var entries: [ChatAnswerFeedbackEntry] = []

    public init(settings: ChatFeedbackSettings = ChatFeedbackSettings(), entries: [ChatAnswerFeedbackEntry] = []) {
        self.settings = settings
        self.entries = entries
    }

    public mutating func record(
        messageID: UUID,
        helpful: Bool?,
        reasons: [ChatFeedbackReason] = [],
        citedSourceIDs: [UUID] = [],
        topicID: String? = nil,
        answerLength: Int = 0,
        hadConclusionLead: Bool = false,
        now: Date = .now
    ) {
        guard let helpful else {
            entries.removeAll { $0.messageID == messageID }
            return
        }
        let cleanedReasons = helpful ? [] : Array(reasons.memoryUnique())
        let cleanedSources = Array(citedSourceIDs.memoryUnique().prefix(20))
        if let index = entries.firstIndex(where: { $0.messageID == messageID }) {
            entries[index].helpful = helpful
            entries[index].reasons = cleanedReasons
            if !cleanedSources.isEmpty { entries[index].citedSourceIDs = cleanedSources }
            if let topicID { entries[index].topicID = topicID }
            if answerLength > 0 { entries[index].answerLength = answerLength }
            entries[index].hadConclusionLead = hadConclusionLead
            entries[index].updatedAt = now
        } else {
            entries.append(ChatAnswerFeedbackEntry(
                messageID: messageID,
                createdAt: now,
                updatedAt: now,
                helpful: helpful,
                reasons: cleanedReasons,
                citedSourceIDs: cleanedSources,
                topicID: topicID,
                answerLength: answerLength,
                hadConclusionLead: hadConclusionLead
            ))
        }
        if entries.count > Self.maxEntries {
            entries.sort { $0.updatedAt < $1.updatedAt }
            entries = Array(entries.suffix(Self.maxEntries))
        }
    }

    public mutating func removeEntry(messageID: UUID) {
        entries.removeAll { $0.messageID == messageID }
    }

    public mutating func purgeSources(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for index in entries.indices {
            entries[index].citedSourceIDs.removeAll { ids.contains($0) }
        }
    }

    public mutating func clearEntries() {
        entries = []
    }

    public mutating func setRuleDisabled(_ kind: ChatFeedbackRuleKind, disabled: Bool) {
        if disabled {
            if !settings.disabledRules.contains(kind) {
                settings.disabledRules.append(kind)
            }
        } else {
            settings.disabledRules.removeAll { $0 == kind }
        }
    }
}

public struct ChatLearnedRule: Equatable, Identifiable, Sendable {
    public var id: String { kind.rawValue }
    public var kind: ChatFeedbackRuleKind
    public var supportCount: Int
    public var isDisabled: Bool

    public init(kind: ChatFeedbackRuleKind, supportCount: Int, isDisabled: Bool = false) {
        self.kind = kind
        self.supportCount = supportCount
        self.isDisabled = isDisabled
    }
}

/// Immediate, bounded retry guidance passed when regenerating an answer the user rated unhelpful.
public struct ChatRetryFeedback: Equatable, Sendable {
    public var reasons: [ChatFeedbackReason]
    public var deprioritizedSourceIDs: Set<UUID>
    /// Sources explicitly excluded by the user for this retry; strictly omitted from retrieval in this retry pass.
    public var excludedSourceIDs: Set<UUID>
    public var guidanceText: String

    public init(
        reasons: [ChatFeedbackReason],
        deprioritizedSourceIDs: Set<UUID>,
        excludedSourceIDs: Set<UUID> = [],
        guidanceText: String
    ) {
        self.reasons = reasons
        self.deprioritizedSourceIDs = deprioritizedSourceIDs
        self.excludedSourceIDs = excludedSourceIDs
        self.guidanceText = guidanceText
    }
}

public struct ChatFeedbackSummary: Equatable, Sendable {
    public var helpfulCount: Int
    public var unhelpfulCount: Int
    public var learnedRules: [ChatLearnedRule]
    public var boostedSourceCount: Int
    public var deprioritizedSourceCount: Int

    public var activeRuleCount: Int { learnedRules.filter { !$0.isDisabled }.count }
    public var totalFeedbackCount: Int { helpfulCount + unhelpfulCount }
}

/// Deterministic, zero-network feedback learning engine for 问一问 (Ask).
public enum ChatFeedbackLearning {
    private static let conciseCharacterThreshold = 280
    private static let detailedCharacterThreshold = 650

    /// Detects whether an assistant answer already opened with a concise conclusion paragraph.
    public static func hasConclusionLead(_ content: String) -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return !firstLine.isEmpty && firstLine.count <= 110 && !firstLine.hasPrefix("-") && !firstLine.hasPrefix("•")
    }

    /// Computes all candidate learned rules (including ones currently disabled by the user for inspection in Settings).
    public static func derivedRules(in profile: ChatFeedbackProfile) -> [ChatLearnedRule] {
        guard !profile.entries.isEmpty else { return [] }

        var verboseScore = 0
        var verboseLatest: Date = .distantPast
        var briefScore = 0
        var briefLatest: Date = .distantPast
        var conclusionScore = 0
        var strictEvidenceScore = 0
        var thoroughCoverageScore = 0

        var conciseLikes = 0
        var conciseDislikes = 0
        var detailedLikes = 0
        var detailedDislikes = 0

        for entry in profile.entries {
            if entry.helpful {
                if entry.answerLength > 0 && entry.answerLength <= conciseCharacterThreshold {
                    conciseLikes += 1
                } else if entry.answerLength >= detailedCharacterThreshold {
                    detailedLikes += 1
                }
            } else {
                if entry.answerLength > 0 && entry.answerLength <= conciseCharacterThreshold {
                    conciseDislikes += 1
                } else if entry.answerLength >= detailedCharacterThreshold {
                    detailedDislikes += 1
                }
                for reason in entry.reasons {
                    switch reason {
                    case .tooVerbose:
                        verboseScore += 1
                        if entry.updatedAt > verboseLatest { verboseLatest = entry.updatedAt }
                    case .tooBrief:
                        briefScore += 1
                        if entry.updatedAt > briefLatest { briefLatest = entry.updatedAt }
                    case .unclearConclusion:
                        conclusionScore += 1
                    case .irrelevantSources, .inaccurateFact:
                        strictEvidenceScore += 1
                    case .missingInfo:
                        thoroughCoverageScore += 1
                    }
                }
            }
        }

        let disabled = Set(profile.settings.disabledRules)
        var rules: [ChatLearnedRule] = []

        // Length slot: explicit negative reason tags win; otherwise repeated positive length pattern gently calibrates.
        if verboseScore > 0 || briefScore > 0 {
            if verboseScore > briefScore || (verboseScore == briefScore && verboseLatest >= briefLatest) {
                rules.append(ChatLearnedRule(kind: .concise, supportCount: verboseScore, isDisabled: disabled.contains(.concise)))
            } else {
                rules.append(ChatLearnedRule(kind: .detailed, supportCount: briefScore, isDisabled: disabled.contains(.detailed)))
            }
        } else if conciseLikes >= 2, conciseLikes > conciseDislikes, conciseLikes > detailedLikes {
            rules.append(ChatLearnedRule(kind: .concise, supportCount: conciseLikes, isDisabled: disabled.contains(.concise)))
        } else if detailedLikes >= 2, detailedLikes > detailedDislikes, detailedLikes > conciseLikes {
            rules.append(ChatLearnedRule(kind: .detailed, supportCount: detailedLikes, isDisabled: disabled.contains(.detailed)))
        }

        if conclusionScore > 0 {
            rules.append(ChatLearnedRule(kind: .conclusionFirst, supportCount: conclusionScore, isDisabled: disabled.contains(.conclusionFirst)))
        }
        if strictEvidenceScore > 0 {
            rules.append(ChatLearnedRule(kind: .strictEvidence, supportCount: strictEvidenceScore, isDisabled: disabled.contains(.strictEvidence)))
        }
        if thoroughCoverageScore > 0 {
            rules.append(ChatLearnedRule(kind: .thoroughCoverage, supportCount: thoroughCoverageScore, isDisabled: disabled.contains(.thoroughCoverage)))
        }

        return rules
    }

    /// Active rules ready to inject into Ask prompting, respecting global pause, per-rule disables, and explicit "关于我" overrides.
    public static func activeRules(
        in profile: ChatFeedbackProfile,
        excludingSlots: Set<String> = []
    ) -> [ChatLearnedRule] {
        guard profile.settings.learningEnabled else { return [] }
        return derivedRules(in: profile).filter { rule in
            !rule.isDisabled && !excludingSlots.contains(rule.kind.preferenceSlot)
        }
    }

    /// Bounded per-source ranking bias in [-6, +4]. Never deletes or hides sole matching evidence; only adjusts ranking.
    public static func sourceBias(
        in profile: ChatFeedbackProfile,
        deprioritizedSourceIDs: Set<UUID> = []
    ) -> [UUID: Int] {
        var scores: [UUID: Int] = [:]
        if profile.settings.learningEnabled {
            for entry in profile.entries where !entry.citedSourceIDs.isEmpty {
                let delta: Int
                if entry.helpful {
                    delta = 2
                } else if entry.reasons.contains(.irrelevantSources) || entry.reasons.contains(.inaccurateFact) {
                    delta = -3
                } else {
                    delta = -1
                }
                for sourceID in entry.citedSourceIDs {
                    scores[sourceID, default: 0] += delta
                }
            }
            for (sourceID, value) in scores {
                let clamped = max(-6, min(4, value))
                if clamped == 0 {
                    scores.removeValue(forKey: sourceID)
                } else {
                    scores[sourceID] = clamped
                }
            }
        }
        for sourceID in deprioritizedSourceIDs {
            scores[sourceID] = max(-8, (scores[sourceID] ?? 0) - 6)
        }
        return scores
    }

    /// Computes aggregate ranking delta for an interpreted entry covering one or more capture IDs.
    public static func entryBias(sourceIDs: [UUID], sourceBias: [UUID: Int]) -> Int {
        guard !sourceIDs.isEmpty, !sourceBias.isEmpty else { return 0 }
        var total = 0
        var matched = 0
        for id in sourceIDs {
            if let delta = sourceBias[id] {
                total += delta
                matched += 1
            }
        }
        guard matched > 0 else { return 0 }
        return max(-6, min(4, Int((Double(total) / Double(matched)).rounded())))
    }

    /// Builds immediate retry guidance when regenerating an assistant message that was marked unhelpful
    /// or when the user explicitly excludes one or more cited sources for this retry.
    public static func retryFeedback(
        for message: ConversationMessage,
        in profile: ChatFeedbackProfile,
        explicitlyExcludedSourceIDs: Set<UUID> = []
    ) -> ChatRetryFeedback? {
        let hasExplicitExclusions = !explicitlyExcludedSourceIDs.isEmpty
        guard hasExplicitExclusions || profile.settings.learningEnabled else { return nil }
        let entry = profile.entries.first { $0.messageID == message.id }
        let isDisliked = message.helpful == false || entry?.helpful == false
        guard hasExplicitExclusions || isDisliked else { return nil }

        var reasons = (message.feedbackReasons ?? entry?.reasons ?? []).memoryUnique()
        if hasExplicitExclusions && !reasons.contains(.irrelevantSources) {
            reasons.append(.irrelevantSources)
        }
        var directives: [String] = []
        var deprioritized: Set<UUID> = explicitlyExcludedSourceIDs

        if hasExplicitExclusions {
            directives.append(RecallLocalization.both(
                "用户已手动排除部分不相关引用来源，本次严格忽略被排除的记录，仅依据剩余直接相关的记录作答。",
                "The user explicitly excluded irrelevant sources; strictly ignore them and answer only from the remaining relevant records."
            ))
        }

        for reason in reasons {
            switch reason {
            case .tooVerbose:
                directives.append(RecallLocalization.both(
                    "上一版回答偏冗长，本次请大幅精简：先用 1 句话总结核心结论，再列出最多 3–5 条精简要点（每条 1 句话，使用 `- **主题**：结论` 格式，禁止不同要点重复同类说明，省去琐碎技术细节）。",
                    "The previous answer was too verbose; keep this version tightly concise: lead with a 1-sentence summary followed by at most 3–5 brief bullets without repetition or minor trivia."
                ))
            case .tooBrief:
                directives.append(RecallLocalization.both(
                    "上一版回答不够详细，本次请补充关键背景、过程节点与具体细节。",
                    "The previous answer was too brief; expand on key background, steps, and details."
                ))
            case .irrelevantSources:
                directives.append(RecallLocalization.both(
                    "上一版引用了相关性不足的记录，本次请优先核对与问题直接相关的记录，剔除无关线索。",
                    "The previous answer cited irrelevant sources; prioritize directly relevant records and drop unrelated noise."
                ))
                if !hasExplicitExclusions {
                    deprioritized.formUnion(message.citations)
                    if let entry { deprioritized.formUnion(entry.citedSourceIDs) }
                }
            case .missingInfo:
                directives.append(RecallLocalization.both(
                    "上一版遗漏了关键信息，本次请更全面地核对同主题记录与时间线后再归纳。",
                    "The previous answer missed key information; check related records thoroughly before summarizing."
                ))
            case .unclearConclusion:
                directives.append(RecallLocalization.both(
                    "上一版结论不够清晰，本次请先用一句话明确给出结论，再分点列出依据。",
                    "The previous conclusion was unclear; lead with a clear one-sentence takeaway followed by bullet points."
                ))
            case .inaccurateFact:
                directives.append(RecallLocalization.both(
                    "上一版存在事实或状态偏差，本次请逐条核对来源原文，严格保留已完成/进行中/线索边界。",
                    "The previous answer had factual/status inaccuracies; verify each claim against sources and keep status boundaries strict."
                ))
                deprioritized.formUnion(message.citations)
                if let entry { deprioritized.formUnion(entry.citedSourceIDs) }
            }
        }

        if directives.isEmpty {
            directives.append(RecallLocalization.both(
                "用户对上一版回答不满意，本次请重新核对直接相关的记录，采用更清晰准确的结构作答。",
                "The user rated the previous answer unhelpful; re-verify directly relevant records and present a clearer, more accurate response."
            ))
        }

        let header = RecallLocalization.both(
            "本次重新回答的纠偏要求（仅指导表达与核对，不作为新事实依据）：\n",
            "Retry guidance based on user feedback (guides presentation & verification only, never new facts):\n"
        )
        let body = directives.map { "- " + $0 }.joined(separator: "\n")
        return ChatRetryFeedback(
            reasons: reasons,
            deprioritizedSourceIDs: deprioritized,
            excludedSourceIDs: explicitlyExcludedSourceIDs,
            guidanceText: header + body
        )
    }

    public static func promptBlock(for rules: [ChatLearnedRule]) -> String {
        guard !rules.isEmpty else { return "" }
        let header = RecallLocalization.both(
            "从用户历史「问一问」赞/踩反馈学到的回答偏好（当次提问和「关于我」明确设定优先；不作为事实依据）：\n",
            "Answer preferences learned from prior Ask thumbs-up/down feedback (explicit prompt & About Me settings take precedence; never factual evidence):\n"
        )
        return header + rules.map { "- " + $0.kind.instruction }.joined(separator: "\n")
    }

    public static func summary(in profile: ChatFeedbackProfile) -> ChatFeedbackSummary {
        let helpful = profile.entries.filter(\.helpful).count
        let unhelpful = profile.entries.count - helpful
        let rules = derivedRules(in: profile)
        let bias = sourceBias(in: profile)
        return ChatFeedbackSummary(
            helpfulCount: helpful,
            unhelpfulCount: unhelpful,
            learnedRules: rules,
            boostedSourceCount: bias.values.filter { $0 > 0 }.count,
            deprioritizedSourceCount: bias.values.filter { $0 < 0 }.count
        )
    }
}
