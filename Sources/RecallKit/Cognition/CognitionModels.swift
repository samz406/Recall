import CryptoKit
import Foundation

public enum CognitionHash {
    public static func sha256(_ value: String) -> String {
        let normalized = value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// 长期关切或未决问题，可跨越多个主题。仅由本人表达或用户输入生成，资料（reference）不进入此结构。
public struct CognitiveThread: Identifiable, Codable, Hashable, Sendable {
    public enum State: String, Codable, CaseIterable, Sendable {
        case open, answered, parked, dismissed

        public var title: String {
            switch self {
            case .open: RecallLocalization.both("未决", "Open")
            case .answered: RecallLocalization.both("已有结论", "Answered")
            case .parked: RecallLocalization.both("暂缓思考", "Parked")
            case .dismissed: RecallLocalization.both("已忽略", "Dismissed")
            }
        }
    }

    public enum Origin: String, Codable, CaseIterable, Sendable {
        case statedQuestion, recurringBlocker, userAdded

        public var title: String {
            switch self {
            case .statedQuestion: RecallLocalization.both("提出的问题", "Question")
            case .recurringBlocker: RecallLocalization.both("反复受阻", "Recurring blocker")
            case .userAdded: RecallLocalization.both("主动记下", "User note")
            }
        }
    }

    public var id: UUID
    public var question: String
    public var blockerCategory: String?
    public var topicIDs: [UUID]
    public var mentionDays: [LocalDay]
    public var state: State
    public var origin: Origin
    public var resolution: String?
    public var resolutionSourceID: UUID?
    public var parkedUntil: Date?
    public var evidence: [MemoryEvidence]
    public var originSummaryIDs: [UUID]
    public var evidenceSummaryMap: [String: UUID]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        question: String,
        blockerCategory: String? = nil,
        topicIDs: [UUID] = [],
        mentionDays: [LocalDay] = [],
        state: State = .open,
        origin: Origin = .statedQuestion,
        resolution: String? = nil,
        resolutionSourceID: UUID? = nil,
        parkedUntil: Date? = nil,
        evidence: [MemoryEvidence] = [],
        originSummaryIDs: [UUID] = [],
        evidenceSummaryMap: [String: UUID] = [:],
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        self.blockerCategory = blockerCategory
        self.topicIDs = Array(Set(topicIDs)).sorted { $0.uuidString < $1.uuidString }
        self.mentionDays = Array(Set(mentionDays)).sorted { $0.sortKey < $1.sortKey }
        self.state = state
        self.origin = origin
        self.resolution = resolution
        self.resolutionSourceID = resolutionSourceID
        self.parkedUntil = parkedUntil
        self.evidence = evidence
        self.originSummaryIDs = Array(Set(originSummaryIDs)).sorted { $0.uuidString < $1.uuidString }
        self.evidenceSummaryMap = evidenceSummaryMap
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, question, blockerCategory, topicIDs, mentionDays, state, origin
        case resolution, resolutionSourceID, parkedUntil, evidence
        case originSummaryIDs, evidenceSummaryMap, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        question = try c.decode(String.self, forKey: .question)
        blockerCategory = try c.decodeIfPresent(String.self, forKey: .blockerCategory)
        topicIDs = try c.decodeIfPresent([UUID].self, forKey: .topicIDs) ?? []
        mentionDays = try c.decodeIfPresent([LocalDay].self, forKey: .mentionDays) ?? []
        state = try c.decode(State.self, forKey: .state)
        origin = try c.decode(Origin.self, forKey: .origin)
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution)
        resolutionSourceID = try c.decodeIfPresent(UUID.self, forKey: .resolutionSourceID)
        parkedUntil = try c.decodeIfPresent(Date.self, forKey: .parkedUntil)
        evidence = try c.decodeIfPresent([MemoryEvidence].self, forKey: .evidence) ?? []
        originSummaryIDs = try c.decodeIfPresent([UUID].self, forKey: .originSummaryIDs) ?? []
        evidenceSummaryMap = try c.decodeIfPresent([String: UUID].self, forKey: .evidenceSummaryMap) ?? [:]
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public var sourceIDs: [UUID] {
        var ids = Set(evidence.map(\.captureID))
        if let resolutionSourceID { ids.insert(resolutionSourceID) }
        return ids.sorted { $0.uuidString < $1.uuidString }
    }

    public func isActiveOpen(at now: Date = .now) -> Bool {
        switch state {
        case .open: return true
        case .parked:
            guard let parkedUntil else { return false }
            return parkedUntil <= now
        case .answered, .dismissed:
            return false
        }
    }

    public func daySpan(calendar: Calendar = .current) -> Int {
        let sorted = mentionDays.sorted { $0.sortKey < $1.sortKey }
        guard let first = sorted.first?.date, let last = sorted.last?.date else { return 0 }
        let d1 = calendar.startOfDay(for: first)
        let d2 = calendar.startOfDay(for: last)
        return max(0, calendar.dateComponents([.day], from: d1, to: d2).day ?? 0)
    }

    public var lastMentionDate: Date? {
        mentionDays.max(by: { $0.sortKey < $1.sortKey })?.date
    }
}

/// 用户本人对某个对象的判断、假设、决定、计划或可复用的原则/经验。
public struct StanceSnapshot: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case judgment, assumption, decision, plan, principle

        public var title: String {
            switch self {
            case .judgment: RecallLocalization.both("判断", "Judgment")
            case .assumption: RecallLocalization.both("假设", "Assumption")
            case .decision: RecallLocalization.both("决定", "Decision")
            case .plan: RecallLocalization.both("计划", "Plan")
            case .principle: RecallLocalization.both("原则与经验", "Principle / Lesson")
            }
        }
    }

    public var id: UUID
    public var subjectKey: String
    public var subjectLabel: String
    public var topicID: UUID?
    public var statement: String
    public var kind: Kind
    public var certainty: String?
    public var hasAlternatives: Bool
    public var alternativesVerifiedByModel: Bool?
    public var day: LocalDay
    public var evidence: [MemoryEvidence]
    public var originSummaryIDs: [UUID]
    public var supersededBy: UUID?
    public var changeReason: String?
    public var changeReasonSourceID: UUID?
    public var verifiedAt: Date?
    public var verificationNote: String?
    /// Only an explicit retrospective links an outcome to a judgment. No copied note text.
    public var reviewSourceID: UUID? = nil
    public var deferredUntil: Date? = nil
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        subjectKey: String,
        subjectLabel: String,
        topicID: UUID? = nil,
        statement: String,
        kind: Kind,
        certainty: String? = nil,
        hasAlternatives: Bool = false,
        alternativesVerifiedByModel: Bool? = nil,
        day: LocalDay,
        evidence: [MemoryEvidence],
        originSummaryIDs: [UUID] = [],
        supersededBy: UUID? = nil,
        changeReason: String? = nil,
        changeReasonSourceID: UUID? = nil,
        verifiedAt: Date? = nil,
        verificationNote: String? = nil,
        deferredUntil: Date? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.subjectKey = subjectKey
        self.subjectLabel = String(subjectLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        self.topicID = topicID
        self.statement = String(statement.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        self.kind = kind
        self.certainty = certainty
        self.hasAlternatives = hasAlternatives
        self.alternativesVerifiedByModel = alternativesVerifiedByModel
        self.day = day
        self.evidence = evidence
        self.originSummaryIDs = Array(Set(originSummaryIDs)).sorted { $0.uuidString < $1.uuidString }
        self.supersededBy = supersededBy
        self.changeReason = changeReason
        self.changeReasonSourceID = changeReasonSourceID
        self.verifiedAt = verifiedAt
        self.verificationNote = verificationNote
        self.deferredUntil = deferredUntil
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, subjectKey, subjectLabel, topicID, statement, kind
        case certainty, hasAlternatives, alternativesVerifiedByModel
        case day, evidence, originSummaryIDs
        case supersededBy, changeReason, changeReasonSourceID
        case verifiedAt, verificationNote, reviewSourceID, deferredUntil, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        subjectKey = try c.decode(String.self, forKey: .subjectKey)
        subjectLabel = try c.decode(String.self, forKey: .subjectLabel)
        topicID = try c.decodeIfPresent(UUID.self, forKey: .topicID)
        statement = try c.decode(String.self, forKey: .statement)
        kind = try c.decode(Kind.self, forKey: .kind)
        certainty = try c.decodeIfPresent(String.self, forKey: .certainty)
        hasAlternatives = try c.decodeIfPresent(Bool.self, forKey: .hasAlternatives) ?? false
        alternativesVerifiedByModel = try c.decodeIfPresent(Bool.self, forKey: .alternativesVerifiedByModel)
        day = try c.decode(LocalDay.self, forKey: .day)
        evidence = try c.decodeIfPresent([MemoryEvidence].self, forKey: .evidence) ?? []
        originSummaryIDs = try c.decodeIfPresent([UUID].self, forKey: .originSummaryIDs) ?? []
        supersededBy = try c.decodeIfPresent(UUID.self, forKey: .supersededBy)
        changeReason = try c.decodeIfPresent(String.self, forKey: .changeReason)
        changeReasonSourceID = try c.decodeIfPresent(UUID.self, forKey: .changeReasonSourceID)
        verifiedAt = try c.decodeIfPresent(Date.self, forKey: .verifiedAt)
        reviewSourceID = try c.decodeIfPresent(UUID.self, forKey: .reviewSourceID)
        deferredUntil = try c.decodeIfPresent(Date.self, forKey: .deferredUntil)
        verificationNote = try c.decodeIfPresent(String.self, forKey: .verificationNote)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    public func isDeferred(at now: Date = .now) -> Bool {
        deferredUntil.map { $0 > now } ?? false
    }

    public var sourceIDs: [UUID] {
        var ids = Set(evidence.map(\.captureID))
        if let changeReasonSourceID { ids.insert(changeReasonSourceID) }
        return ids.sorted { $0.uuidString < $1.uuidString }
    }
}

/// 概念节点。向量仅存在 SQLite 可重建投影里，不写入 JSON 存档与备份。
public struct ConceptNode: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var aliases: [String]
    public var topicIDs: [UUID]
    public var projectIDs: [UUID]
    public var categories: [String]
    public var firstSeen: LocalDay
    public var lastSeen: LocalDay
    public var evidence: [MemoryEvidence]
    public var originSummaryIDs: [UUID]
    public var evidenceSummaryMap: [String: UUID]

    public init(
        id: String,
        label: String,
        aliases: [String] = [],
        topicIDs: [UUID] = [],
        projectIDs: [UUID] = [],
        categories: [String] = [],
        firstSeen: LocalDay,
        lastSeen: LocalDay,
        evidence: [MemoryEvidence] = [],
        originSummaryIDs: [UUID] = [],
        evidenceSummaryMap: [String: UUID] = [:]
    ) {
        self.id = id
        self.label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        self.aliases = Array(Set(aliases)).sorted()
        self.topicIDs = Array(Set(topicIDs)).sorted { $0.uuidString < $1.uuidString }
        self.projectIDs = Array(Set(projectIDs)).sorted { $0.uuidString < $1.uuidString }
        self.categories = Array(Set(categories)).sorted()
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.evidence = evidence
        self.originSummaryIDs = Array(Set(originSummaryIDs)).sorted { $0.uuidString < $1.uuidString }
        self.evidenceSummaryMap = evidenceSummaryMap
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, aliases, topicIDs, projectIDs, categories
        case firstSeen, lastSeen, evidence, originSummaryIDs, evidenceSummaryMap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        topicIDs = try c.decodeIfPresent([UUID].self, forKey: .topicIDs) ?? []
        projectIDs = try c.decodeIfPresent([UUID].self, forKey: .projectIDs) ?? []
        categories = try c.decodeIfPresent([String].self, forKey: .categories) ?? []
        firstSeen = try c.decode(LocalDay.self, forKey: .firstSeen)
        lastSeen = try c.decode(LocalDay.self, forKey: .lastSeen)
        evidence = try c.decodeIfPresent([MemoryEvidence].self, forKey: .evidence) ?? []
        originSummaryIDs = try c.decodeIfPresent([UUID].self, forKey: .originSummaryIDs) ?? []
        evidenceSummaryMap = try c.decodeIfPresent([String: UUID].self, forKey: .evidenceSummaryMap) ?? [:]
    }

    public var sourceIDs: [UUID] {
        Array(Set(evidence.map(\.captureID))).sorted { $0.uuidString < $1.uuidString }
    }
}

/// 认知层对外的唯一输出单元。所有信号描述“记录里”的现象，附原文依据，并给出克制的判断抓手或可回答的问题。
public struct CognitiveSignal: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case openLoop
        case recurringBlocker
        case architecturalChurn
        case discovery
        case principleCandidate
        case attentionDrift
        case stanceShift
        case bridge
        case untestedAssumption
        case reentryBrief

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .openLoop: RecallLocalization.both("长期未决的问题", "Long-open question")
            case .recurringBlocker: RecallLocalization.both("反复出现的受阻", "Recurring blocker")
            case .discovery: RecallLocalization.both("从记录中发现", "From your notes")
            case .architecturalChurn: RecallLocalization.both("多次修改", "Recurring rework")
            case .principleCandidate: RecallLocalization.both("可沉淀的原则与经验", "Principle / lesson to keep")
            case .attentionDrift: RecallLocalization.both("重心与记录分布变化", "Focus & record shift")
            case .stanceShift: RecallLocalization.both("观点或判断变化", "Stance shift")
            case .bridge: RecallLocalization.both("跨领域潜在联系", "Cross-domain bridge")
            case .untestedAssumption: RecallLocalization.both("值得检验的前提", "Assumption worth testing")
            case .reentryBrief: RecallLocalization.both("重新进入简报", "Re-entry brief")
            }
        }

        public var symbol: String {
            switch self {
            case .openLoop: "questionmark.bubble"
            case .recurringBlocker: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90"
            case .discovery: "lightbulb"
            case .architecturalChurn: "arrow.triangle.2.circlepath.circle"
            case .principleCandidate: "bookmark.circle"
            case .attentionDrift: "safari"
            case .stanceShift: "arrow.left.arrow.right"
            case .bridge: "point.3.connected.trianglepath.dotted"
            case .untestedAssumption: "checklist.checked"
            case .reentryBrief: "arrow.uturn.forward.circle"
            }
        }

        public var column: ThinkingColumn {
            switch self {
            case .openLoop, .recurringBlocker, .architecturalChurn, .untestedAssumption: .openQuestions
            case .attentionDrift, .stanceShift: .shifting
            case .principleCandidate, .bridge, .discovery, .reentryBrief: .connections
            }
        }
    }

    public enum ThinkingColumn: String, Codable, CaseIterable, Sendable {
        case openQuestions
        case shifting
        case connections

        public var title: String {
            switch self {
            case .openQuestions: RecallLocalization.both("待收敛与深想", "Needs Convergence")
            case .shifting: RecallLocalization.both("重心与判断演进", "Shifts & Evolution")
            case .connections: RecallLocalization.both("可沉淀与关联", "Lessons & Bridges")
            }
        }
    }

    public enum State: String, Codable, CaseIterable, Sendable {
        case new, seen, helpful, known, inaccurate, dismissed, answered
    }

    public enum StanceRelation: String, Codable, Sendable {
        case same, refine, reverse, unrelated

        public var title: String {
            switch self {
            case .same: RecallLocalization.both("一致", "Consistent")
            case .refine: RecallLocalization.both("细化与修正", "Refined")
            case .reverse: RecallLocalization.both("转向相反判断", "Reversed")
            case .unrelated: RecallLocalization.both("不同层面", "Unrelated")
            }
        }
    }

    public var id: UUID
    public var kind: Kind
    public var subkind: String?
    public var subjectKey: String
    public var headline: String
    public var body: String
    public var question: String
    public var whyShown: String
    public var evidence: [MemoryEvidence]
    public var counterEvidence: [MemoryEvidence]
    public var threadIDs: [UUID]
    public var stanceIDs: [UUID]
    public var conceptIDs: [String]
    public var topicIDs: [UUID]
    public var topicLabels: [String]
    public var targetGoalClaimID: UUID?
    public var stanceRelation: StanceRelation?
    public var suggestedPrinciple: String?
    public var suggestedPrincipleKind: MemoryClaimKind?
    public var score: Double
    public var inputStamp: String
    public var createdAt: Date
    public var expiresAt: Date
    public var state: State
    public var answeredCaptureID: UUID?
    public var presentedAt: Date? = nil
    public var deferredUntil: Date? = nil
    public var discoverySummaryIDs: [UUID]? = nil
    public var insight: ThinkingInsight? = nil

    public init(
        id: UUID = UUID(),
        kind: Kind,
        subkind: String? = nil,
        subjectKey: String,
        headline: String,
        body: String,
        question: String,
        whyShown: String,
        evidence: [MemoryEvidence],
        counterEvidence: [MemoryEvidence] = [],
        threadIDs: [UUID] = [],
        stanceIDs: [UUID] = [],
        conceptIDs: [String] = [],
        topicIDs: [UUID] = [],
        topicLabels: [String] = [],
        targetGoalClaimID: UUID? = nil,
        stanceRelation: StanceRelation? = nil,
        suggestedPrinciple: String? = nil,
        suggestedPrincipleKind: MemoryClaimKind? = nil,
        score: Double,
        inputStamp: String,
        createdAt: Date = .now,
        expiresAt: Date,
        state: State = .new,
        answeredCaptureID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.subkind = subkind
        self.subjectKey = subjectKey
        self.headline = String(headline.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        self.body = String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        self.question = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
        self.whyShown = String(whyShown.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        self.evidence = evidence
        self.counterEvidence = counterEvidence
        self.threadIDs = threadIDs
        self.stanceIDs = stanceIDs
        self.conceptIDs = conceptIDs
        self.topicIDs = topicIDs
        self.topicLabels = topicLabels
        self.targetGoalClaimID = targetGoalClaimID
        self.stanceRelation = stanceRelation
        self.suggestedPrinciple = suggestedPrinciple
        self.suggestedPrincipleKind = suggestedPrincipleKind
        self.score = score
        self.inputStamp = inputStamp
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = state
        self.answeredCaptureID = answeredCaptureID
    }

    private enum CodingKeys: String, CodingKey {
        case discoverySummaryIDs, id, kind, subkind, subjectKey, headline, body, question, whyShown
        case evidence, counterEvidence, threadIDs, stanceIDs, conceptIDs, topicIDs, topicLabels
        case targetGoalClaimID, stanceRelation, suggestedPrinciple, suggestedPrincipleKind
        case score, inputStamp, createdAt, expiresAt, state, answeredCaptureID, presentedAt, deferredUntil, insight
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        subkind = try c.decodeIfPresent(String.self, forKey: .subkind)
        subjectKey = try c.decode(String.self, forKey: .subjectKey)
        headline = try c.decode(String.self, forKey: .headline)
        body = try c.decode(String.self, forKey: .body)
        question = try c.decode(String.self, forKey: .question)
        whyShown = try c.decode(String.self, forKey: .whyShown)
        evidence = try c.decodeIfPresent([MemoryEvidence].self, forKey: .evidence) ?? []
        counterEvidence = try c.decodeIfPresent([MemoryEvidence].self, forKey: .counterEvidence) ?? []
        threadIDs = try c.decodeIfPresent([UUID].self, forKey: .threadIDs) ?? []
        stanceIDs = try c.decodeIfPresent([UUID].self, forKey: .stanceIDs) ?? []
        conceptIDs = try c.decodeIfPresent([String].self, forKey: .conceptIDs) ?? []
        topicIDs = try c.decodeIfPresent([UUID].self, forKey: .topicIDs) ?? []
        topicLabels = try c.decodeIfPresent([String].self, forKey: .topicLabels) ?? []
        targetGoalClaimID = try c.decodeIfPresent(UUID.self, forKey: .targetGoalClaimID)
        stanceRelation = try c.decodeIfPresent(StanceRelation.self, forKey: .stanceRelation)
        suggestedPrinciple = try c.decodeIfPresent(String.self, forKey: .suggestedPrinciple)
        suggestedPrincipleKind = try c.decodeIfPresent(MemoryClaimKind.self, forKey: .suggestedPrincipleKind)
        score = try c.decode(Double.self, forKey: .score)
        inputStamp = try c.decode(String.self, forKey: .inputStamp)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        expiresAt = try c.decode(Date.self, forKey: .expiresAt)
        state = try c.decode(State.self, forKey: .state)
        discoverySummaryIDs = try c.decodeIfPresent([UUID].self, forKey: .discoverySummaryIDs)
        insight = try c.decodeIfPresent(ThinkingInsight.self, forKey: .insight)
        presentedAt = try c.decodeIfPresent(Date.self, forKey: .presentedAt)
        deferredUntil = try c.decodeIfPresent(Date.self, forKey: .deferredUntil)
        answeredCaptureID = try c.decodeIfPresent(UUID.self, forKey: .answeredCaptureID)
    }

    public var sourceIDs: [UUID] {
        var ids = Set(evidence.map(\.captureID)).union(counterEvidence.map(\.captureID))
        if let answeredCaptureID { ids.insert(answeredCaptureID) }
        return ids.sorted { $0.uuidString < $1.uuidString }
    }

    public func isVisible(at now: Date = .now) -> Bool {
        guard expiresAt > now, (deferredUntil ?? .distantPast) <= now else { return false }
        switch state {
        case .new, .seen, .helpful:
            return true
        case .known, .inaccurate, .dismissed, .answered:
            return false
        }
    }
}

/// 关注重心滚动快照（近 30 天 vs 前 30 天）：只存记录分布与认知变化计数，用于「思考」页展示近期重心变化。
public struct CognitiveSnapshot: Identifiable, Codable, Hashable, Sendable {
    public static let rollingCurrentKey = "rolling:30d:current"
    public static let rollingPreviousKey = "rolling:30d:previous"

    public struct DistributionEntry: Codable, Hashable, Sendable {
        public var key: String
        public var title: String
        public var category: String?
        public var entryCount: Int
        public var activeDays: Int
        public var share: Double
        public var lastActiveDay: Date?
        public var subtopics: [String]
        public var targetTopicID: String?
        public var isProjectGroup: Bool
        public var isCompleted: Bool

        public init(
            key: String,
            title: String,
            category: String? = nil,
            entryCount: Int,
            activeDays: Int,
            share: Double,
            lastActiveDay: Date? = nil,
            subtopics: [String] = [],
            targetTopicID: String? = nil,
            isProjectGroup: Bool = false,
            isCompleted: Bool = false
        ) {
            self.key = key
            self.title = title
            self.category = category
            self.entryCount = entryCount
            self.activeDays = activeDays
            self.share = share
            self.lastActiveDay = lastActiveDay
            self.subtopics = subtopics
            self.targetTopicID = targetTopicID
            self.isProjectGroup = isProjectGroup
            self.isCompleted = isCompleted
        }

        private enum CodingKeys: String, CodingKey {
            case key, title, category, entryCount, activeDays, share
            case lastActiveDay, subtopics, targetTopicID, isProjectGroup, isCompleted
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            title = try c.decode(String.self, forKey: .title)
            category = try c.decodeIfPresent(String.self, forKey: .category)
            entryCount = try c.decode(Int.self, forKey: .entryCount)
            activeDays = try c.decode(Int.self, forKey: .activeDays)
            share = try c.decode(Double.self, forKey: .share)
            lastActiveDay = try c.decodeIfPresent(Date.self, forKey: .lastActiveDay)
            subtopics = try c.decodeIfPresent([String].self, forKey: .subtopics) ?? []
            targetTopicID = try c.decodeIfPresent(String.self, forKey: .targetTopicID)
            isProjectGroup = try c.decodeIfPresent(Bool.self, forKey: .isProjectGroup) ?? false
            isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        }
    }

    public var id: String { monthKey }
    public var monthKey: String
    public var topDistributions: [DistributionEntry]
    public var allShares: [String: Double]
    public var allEntryCounts: [String: Int]
    public var recordedDays: Int
    public var totalEntryCount: Int
    public var windowStart: Date?
    public var windowEnd: Date?
    public var windowDays: Int
    public var addedFocuses: [String]
    public var droppedFocuses: [String]
    public var newThreadCount: Int
    public var resolvedThreadCount: Int
    public var stanceShiftCount: Int
    public var sourceIDs: [UUID]
    public var createdAt: Date

    public var isRollingWindow: Bool {
        monthKey == Self.rollingCurrentKey || monthKey == Self.rollingPreviousKey
    }

    public init(
        monthKey: String,
        topDistributions: [DistributionEntry],
        allShares: [String: Double] = [:],
        allEntryCounts: [String: Int] = [:],
        recordedDays: Int = 0,
        totalEntryCount: Int = 0,
        windowStart: Date? = nil,
        windowEnd: Date? = nil,
        windowDays: Int = 30,
        addedFocuses: [String] = [],
        droppedFocuses: [String] = [],
        newThreadCount: Int = 0,
        resolvedThreadCount: Int = 0,
        stanceShiftCount: Int = 0,
        sourceIDs: [UUID] = [],
        createdAt: Date = .now
    ) {
        self.monthKey = monthKey
        self.topDistributions = Array(topDistributions.prefix(5))
        self.allShares = allShares
        self.allEntryCounts = allEntryCounts
        self.recordedDays = recordedDays
        self.totalEntryCount = totalEntryCount
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.windowDays = windowDays
        self.addedFocuses = addedFocuses
        self.droppedFocuses = droppedFocuses
        self.newThreadCount = newThreadCount
        self.resolvedThreadCount = resolvedThreadCount
        self.stanceShiftCount = stanceShiftCount
        self.sourceIDs = Array(Set(sourceIDs)).sorted { $0.uuidString < $1.uuidString }
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case monthKey, topDistributions, allShares, allEntryCounts
        case recordedDays, totalEntryCount, windowStart, windowEnd, windowDays
        case addedFocuses, droppedFocuses, newThreadCount, resolvedThreadCount, stanceShiftCount
        case sourceIDs, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        monthKey = try c.decode(String.self, forKey: .monthKey)
        topDistributions = try c.decodeIfPresent([DistributionEntry].self, forKey: .topDistributions) ?? []
        allShares = try c.decodeIfPresent([String: Double].self, forKey: .allShares) ?? [:]
        allEntryCounts = try c.decodeIfPresent([String: Int].self, forKey: .allEntryCounts) ?? [:]
        recordedDays = try c.decodeIfPresent(Int.self, forKey: .recordedDays) ?? 0
        totalEntryCount = try c.decodeIfPresent(Int.self, forKey: .totalEntryCount) ?? 0
        windowStart = try c.decodeIfPresent(Date.self, forKey: .windowStart)
        windowEnd = try c.decodeIfPresent(Date.self, forKey: .windowEnd)
        windowDays = try c.decodeIfPresent(Int.self, forKey: .windowDays) ?? 30
        addedFocuses = try c.decodeIfPresent([String].self, forKey: .addedFocuses) ?? []
        droppedFocuses = try c.decodeIfPresent([String].self, forKey: .droppedFocuses) ?? []
        newThreadCount = try c.decodeIfPresent(Int.self, forKey: .newThreadCount) ?? 0
        resolvedThreadCount = try c.decodeIfPresent(Int.self, forKey: .resolvedThreadCount) ?? 0
        stanceShiftCount = try c.decodeIfPresent(Int.self, forKey: .stanceShiftCount) ?? 0
        sourceIDs = try c.decodeIfPresent([UUID].self, forKey: .sourceIDs) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
    }
}

public struct CognitiveSnapshotDiff: Equatable, Sendable {
    public struct ShareDelta: Equatable, Hashable, Identifiable, Sendable {
        public var id: String { key }
        public var key: String
        public var title: String
        public var currentShare: Double
        public var previousShare: Double
        public var delta: Double
        public var entryCount: Int
        public var activeDays: Int
        public var previousEntryCount: Int
        public var isNew: Bool
        public var subtopics: [String]
        public var targetTopicID: String?
        public var isProjectGroup: Bool

        public init(
            key: String,
            title: String,
            currentShare: Double,
            previousShare: Double,
            delta: Double,
            entryCount: Int = 0,
            activeDays: Int = 0,
            previousEntryCount: Int = 0,
            isNew: Bool = false,
            subtopics: [String] = [],
            targetTopicID: String? = nil,
            isProjectGroup: Bool = false
        ) {
            self.key = key
            self.title = title
            self.currentShare = currentShare
            self.previousShare = previousShare
            self.delta = delta
            self.entryCount = entryCount
            self.activeDays = activeDays
            self.previousEntryCount = previousEntryCount
            self.isNew = isNew
            self.subtopics = subtopics
            self.targetTopicID = targetTopicID
            self.isProjectGroup = isProjectGroup
        }
    }

    public var current: CognitiveSnapshot
    public var previous: CognitiveSnapshot?
    public var shareDeltas: [ShareDelta]

    public init(current: CognitiveSnapshot, previous: CognitiveSnapshot?) {
        self.current = current
        self.previous = previous
        let prevByKey = Dictionary(uniqueKeysWithValues: (previous?.topDistributions ?? []).map { ($0.key, $0) })
        self.shareDeltas = current.topDistributions.map { item in
            let prevShare = previous?.allShares[item.key] ?? prevByKey[item.key]?.share ?? 0
            let prevCount = previous?.allEntryCounts[item.key] ?? prevByKey[item.key]?.entryCount ?? 0
            return ShareDelta(
                key: item.key,
                title: item.title,
                currentShare: item.share,
                previousShare: prevShare,
                delta: item.share - prevShare,
                entryCount: item.entryCount,
                activeDays: item.activeDays,
                previousEntryCount: prevCount,
                isNew: previous != nil && prevCount == 0,
                subtopics: item.subtopics,
                targetTopicID: item.targetTopicID,
                isProjectGroup: item.isProjectGroup
            )
        }
    }
}

/// 写入当下的纯本地即时认知回响（不调模型、不发通知、不占打扰预算）。
public struct CognitionEcho: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case priorStanceContrast(StanceSnapshot)
        case relatedOpenQuestion(CognitiveThread)
    }

    public var id: UUID
    public var kind: Kind
    public var triggerRecordID: UUID
    public var message: String
    public var actionTitle: String
    public var sourceIDs: [UUID]

    public init(
        id: UUID = UUID(),
        kind: Kind,
        triggerRecordID: UUID,
        message: String,
        actionTitle: String,
        sourceIDs: [UUID]
    ) {
        self.id = id
        self.kind = kind
        self.triggerRecordID = triggerRecordID
        self.message = message
        self.actionTitle = actionTitle
        self.sourceIDs = Array(Set(sourceIDs)).sorted { $0.uuidString < $1.uuidString }
    }
}

/// 重新打开搁置或间隔 >= 7 天未看的主题时，纯本地生成的承接简报。
public struct ReentryBrief: Equatable, Identifiable, Sendable {
    public var id: UUID { topicID }
    public var topicID: UUID
    public var topicTitle: String
    public var idleDays: Int
    public var previousVisit: Date? = nil
    public var lastStoppedSummary: String
    public var lastStoppedDate: Date?
    public var openThreads: [CognitiveThread]
    public var priorStances: [StanceSnapshot]
    public var relatedTopicTitle: String?
    public var relatedTopicID: String?
    public var relatedReason: String?
    public var sourceIDs: [UUID]

    public init(
        topicID: UUID,
        topicTitle: String,
        idleDays: Int,
        lastStoppedSummary: String,
        lastStoppedDate: Date?,
        openThreads: [CognitiveThread],
        priorStances: [StanceSnapshot],
        relatedTopicTitle: String? = nil,
        relatedTopicID: String? = nil,
        relatedReason: String? = nil,
        sourceIDs: [UUID] = []
    ) {
        self.topicID = topicID
        self.topicTitle = topicTitle
        self.idleDays = idleDays
        self.lastStoppedSummary = lastStoppedSummary
        self.lastStoppedDate = lastStoppedDate
        self.openThreads = openThreads
        self.priorStances = priorStances
        self.relatedTopicTitle = relatedTopicTitle
        self.relatedTopicID = relatedTopicID
        self.relatedReason = relatedReason
        self.sourceIDs = sourceIDs
    }
}

public enum SignalFeedbackChoice: String, Codable, CaseIterable, Sendable {
    case helpful
    case known
    case inaccurate
    case unrelated, lessOften
    case disableKind
    case dismiss

    public var title: String {
        switch self {
        case .helpful: RecallLocalization.both("有启发", "Helpful")
        case .known: RecallLocalization.both("已经知道", "Already knew")
        case .inaccurate: RecallLocalization.both("不准确", "Inaccurate")
        case .unrelated: RecallLocalization.both("这些记录没有关联", "Unrelated records")
        case .lessOften: RecallLocalization.both("少推荐这类", "Show fewer like this")
        case .disableKind: RecallLocalization.both("不想看这类", "Hide this kind")
        case .dismiss: RecallLocalization.both("忽略", "Dismiss")
        }
    }
}

public struct SignalFeedbackStats: Codable, Hashable, Sendable {
    public var shownCount = 0
    public var reducedFrequency: Bool? = nil
    public var helpfulCount = 0
    public var knownCount = 0
    public var inaccurateCount = 0
    public var dismissedCount = 0
    public var answeredCount = 0
    /// 仅存 SHA-256 哈希键，避免删除原文后残留文本。
    public var consecutiveInaccurateBySubjectHash: [String: Int] = [:]

    public init() {}

    public var ratedCount: Int {
        helpfulCount + knownCount + inaccurateCount + dismissedCount + answeredCount
    }

    public var positiveCount: Int {
        helpfulCount + answeredCount
    }

    public var helpfulRate: Double? {
        guard ratedCount > 0 else { return nil }
        return Double(positiveCount) / Double(ratedCount)
    }

    /// 累计评价不少于 8 条且「有启发 / 已回答」比例低于 25% 时自动降频。
    public var isAutoThrottled: Bool {
        guard ratedCount >= 8, let rate = helpfulRate else { return false }
        return rate < 0.25
    }

    public var scoreBoost: Double {
        let up = min(0.32, Double(positiveCount) * 0.08)
        let down = min(0.30, Double(inaccurateCount + dismissedCount) * 0.06)
        return up - down
    }

    /// 「已经知道」反馈提高新颖度 / 相似度门槛。
    public var noveltyThresholdDelta: Double {
        min(0.12, Double(knownCount) * 0.03)
    }
}

/// 仅记录时间戳与类型，不存任何文本，用于统计最近 7 天北极星指标。
public struct CognitionActionEvent: Codable, Hashable, Identifiable, Sendable {
    public enum ActionKind: String, Codable, Sendable {
        case answered, convertedToReminder, updatedGoal, confirmedStanceShift, helpful, promotedPrinciple
    }
    public var id: UUID
    public var action: ActionKind
    public var signalKind: CognitiveSignal.Kind
    public var createdAt: Date

    public init(id: UUID = UUID(), action: ActionKind, signalKind: CognitiveSignal.Kind, createdAt: Date = .now) {
        self.id = id
        self.action = action
        self.signalKind = signalKind
        self.createdAt = createdAt
    }
}

/// 主动思考台实时检索到的本地历史对照（纯本地毫秒级，零网络调用）。
public struct ThoughtReflectionContext: Equatable, Sendable {
    public struct HistoricalHit: Identifiable, Equatable, Sendable {
        public var id: String { "\(evidence.captureID.uuidString)|\(evidence.fragment)" }
        public var topicTitle: String?
        public var evidence: MemoryEvidence
        public var matchReason: String

        public init(topicTitle: String?, evidence: MemoryEvidence, matchReason: String) {
            self.topicTitle = topicTitle
            self.evidence = evidence
            self.matchReason = matchReason
        }
    }

    public struct TopicAnchor: Identifiable, Equatable, Sendable {
        public var id: UUID
        public var title: String
        public var lastSummary: String
        public var lastDate: Date?
        public var statusLabel: String

        public init(id: UUID, title: String, lastSummary: String, lastDate: Date?, statusLabel: String) {
            self.id = id
            self.title = title
            self.lastSummary = lastSummary
            self.lastDate = lastDate
            self.statusLabel = statusLabel
        }
    }

    public var query: String
    public var matchingPrinciples: [MemoryClaim]
    public var relatedTopics: [TopicAnchor]
    public var relatedThreads: [CognitiveThread]
    public var relatedStances: [StanceSnapshot]
    public var relatedEvidences: [HistoricalHit]

    public init(
        query: String,
        matchingPrinciples: [MemoryClaim] = [],
        relatedTopics: [TopicAnchor] = [],
        relatedThreads: [CognitiveThread] = [],
        relatedStances: [StanceSnapshot] = [],
        relatedEvidences: [HistoricalHit] = []
    ) {
        self.query = query
        self.matchingPrinciples = matchingPrinciples
        self.relatedTopics = relatedTopics
        self.relatedThreads = relatedThreads
        self.relatedStances = relatedStances
        self.relatedEvidences = relatedEvidences
    }

    public var isEmpty: Bool {
        matchingPrinciples.isEmpty && relatedTopics.isEmpty && relatedThreads.isEmpty && relatedStances.isEmpty && relatedEvidences.isEmpty
    }
}

/// 用户明确点击「对照历史推演 / 挑刺」后生成的结构化反馈（模型输出须逐字核对历史依据，离线或失败时自动回退本地对照）。
public struct ThoughtCritiqueResult: Equatable, Sendable {
    public var summary: String
    public var tensionOrBlindSpot: String
    public var suggestedNextStep: String
    public var citedQuotes: [String]
    public var usedModel: Bool

    public init(
        summary: String,
        tensionOrBlindSpot: String,
        suggestedNextStep: String,
        citedQuotes: [String] = [],
        usedModel: Bool = false
    ) {
        self.summary = summary
        self.tensionOrBlindSpot = tensionOrBlindSpot
        self.suggestedNextStep = suggestedNextStep
        self.citedQuotes = citedQuotes
        self.usedModel = usedModel
    }
}

public struct CognitionDiagnostics: Equatable, Sendable {
    public var weeklyActedOrAnsweredCount: Int
    public var helpfulRate: Double?
    public var answerRate: Double?
    public var totalRatedCount: Int
    public var openThreadCount: Int
    public var answeredThreadCount: Int
    public var stanceCount: Int
    public var conceptCount: Int
    public var activeSignalCount: Int
    public var throttledKinds: [(kind: CognitiveSignal.Kind, reason: String)]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.weeklyActedOrAnsweredCount == rhs.weeklyActedOrAnsweredCount
            && lhs.helpfulRate == rhs.helpfulRate
            && lhs.answerRate == rhs.answerRate
            && lhs.totalRatedCount == rhs.totalRatedCount
            && lhs.openThreadCount == rhs.openThreadCount
            && lhs.answeredThreadCount == rhs.answeredThreadCount
            && lhs.stanceCount == rhs.stanceCount
            && lhs.conceptCount == rhs.conceptCount
            && lhs.activeSignalCount == rhs.activeSignalCount
            && lhs.throttledKinds.map(\.kind) == rhs.throttledKinds.map(\.kind)
    }
}

public struct CognitionSettings: Codable, Hashable, Sendable {
    public var enabled = false
    public var onboardingAcknowledged = false
    public var paused = false
    public var activeDiscovery = false
    public var modelRefinement = false
    public var proactiveNotifications = false
    public var includeInPeriodReview = false
    public var weeklySignalLimit = 3
    public var bridgeSimilarityThreshold = 0.78
    public var disabledKinds: [CognitiveSignal.Kind] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, onboardingAcknowledged, paused, modelRefinement, activeDiscovery
        case proactiveNotifications, includeInPeriodReview, weeklySignalLimit
        case bridgeSimilarityThreshold, disabledKinds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        onboardingAcknowledged = try c.decodeIfPresent(Bool.self, forKey: .onboardingAcknowledged) ?? false
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        activeDiscovery = try c.decodeIfPresent(Bool.self, forKey: .activeDiscovery) ?? false
        modelRefinement = try c.decodeIfPresent(Bool.self, forKey: .modelRefinement) ?? false
        proactiveNotifications = try c.decodeIfPresent(Bool.self, forKey: .proactiveNotifications) ?? false
        includeInPeriodReview = try c.decodeIfPresent(Bool.self, forKey: .includeInPeriodReview) ?? false
        weeklySignalLimit = min(max(try c.decodeIfPresent(Int.self, forKey: .weeklySignalLimit) ?? 3, 1), 10)
        bridgeSimilarityThreshold = min(max(try c.decodeIfPresent(Double.self, forKey: .bridgeSimilarityThreshold) ?? 0.78, 0.55), 0.95)
        disabledKinds = try c.decodeIfPresent([CognitiveSignal.Kind].self, forKey: .disabledKinds) ?? []
    }

    public var isRunningAllowed: Bool {
        enabled && !paused
    }
}

public struct CognitionJob: Identifiable, Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case queued, running, completed, failed, insufficientEvidence
    }

    public var id: UUID
    public var summaryID: UUID
    public var ledgerVersion: String
    public var status: Status
    public var attempts: Int
    public var failure: String?
    public var retryAt: Date?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        summaryID: UUID,
        ledgerVersion: String,
        status: Status = .queued,
        attempts: Int = 0,
        failure: String? = nil,
        retryAt: Date? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.summaryID = summaryID
        self.ledgerVersion = ledgerVersion
        self.status = status
        self.attempts = attempts
        self.failure = failure
        self.retryAt = retryAt
        self.updatedAt = updatedAt
    }
}

/// 用户主动记下的想法、问题，或对某条认知信号的回答。始终由用户明确输入产生。
public struct CognitionThoughtInput: Sendable {
    public enum Mode: String, Codable, Sendable {
        case openQuestion
        case thoughtOrStance
        case signalAnswer
        case stanceChangeConfirmation
        case decisionReview
    }

    public var mode: Mode
    public var text: String
    public var topicTitle: String?
    public var topicID: UUID?
    public var threadID: UUID?
    public var signalID: UUID?
    public var oldStanceID: UUID?
    public var newStanceID: UUID?

    public init(
        mode: Mode,
        text: String,
        topicTitle: String? = nil,
        topicID: UUID? = nil,
        threadID: UUID? = nil,
        signalID: UUID? = nil,
        oldStanceID: UUID? = nil,
        newStanceID: UUID? = nil
    ) {
        self.mode = mode
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.topicTitle = topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.topicID = topicID
        self.threadID = threadID
        self.signalID = signalID
        self.oldStanceID = oldStanceID
        self.newStanceID = newStanceID
    }
}

public struct ExcludedThinkingQuote: Identifiable, Codable, Hashable, Sendable {
    public var key: String
    public var captureID: UUID
    public var snippet: String
    public var excludedAt: Date

    public var id: String { key }

    public init(key: String, captureID: UUID, snippet: String, excludedAt: Date = .now) {
        self.key = key
        self.captureID = captureID
        self.snippet = String(snippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.excludedAt = excludedAt
    }
}

public struct CognitionState: Codable, Sendable {
    public var threads: [CognitiveThread] = []
    public var stances: [StanceSnapshot] = []
    public var concepts: [ConceptNode] = []
    public var signals: [CognitiveSignal] = []
    public var snapshots: [CognitiveSnapshot] = []
    public var processedLedgerVersions: [String: String] = [:]
    public var refinedCandidateHashes: [String] = []
    public var refinedPairHashes: [String] = []
    public var verifiedStanceRelations: [VerifiedStanceRelation] = []
    public var shownBridgeKeys: [String] = []
    public var goalReviewAfter: [UUID: Date] = [:]
    public var suppressedKeys: [String] = []
    public var excludedQuotes: [ExcludedThinkingQuote] = []
    var reviewResponses: [String: InsightResponse] = [:]
    public var feedbackStats: [String: SignalFeedbackStats] = [:]
    public var actionEvents: [CognitionActionEvent] = []
    public var jobs: [CognitionJob] = []
    public var topicLastOpenedAt: [String: Date] = [:]
    public var analysis = ThinkingAnalysis()
    public var lastDetectorRunAt: Date?
    public var lastProactiveNoticeWeekKey: String?
    /// Keep the daily cap when a displayed card is withdrawn or the user rebuilds.
    var presentationDates: [Date] = []
    public var needsStanceShiftRefresh = false
    public var revision = UUID()
    public var settings = CognitionSettings()

    public init() {}

    public static func evidenceSummaryKey(_ evidence: MemoryEvidence) -> String {
        "\(evidence.captureID.uuidString)|\(evidence.fragment)"
    }

    private enum CodingKeys: String, CodingKey {
        case threads, stances, concepts, signals, snapshots
        case processedLedgerVersions, refinedCandidateHashes, refinedPairHashes, verifiedStanceRelations
        case goalReviewAfter, shownBridgeKeys, suppressedKeys, excludedQuotes, reviewResponses, feedbackStats, actionEvents, jobs
        case analysis, topicLastOpenedAt, lastDetectorRunAt, lastProactiveNoticeWeekKey, presentationDates
        case needsStanceShiftRefresh, revision, settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threads = try c.decodeIfPresent([CognitiveThread].self, forKey: .threads) ?? []
        stances = try c.decodeIfPresent([StanceSnapshot].self, forKey: .stances) ?? []
        concepts = try c.decodeIfPresent([ConceptNode].self, forKey: .concepts) ?? []
        signals = try c.decodeIfPresent([CognitiveSignal].self, forKey: .signals) ?? []
        snapshots = try c.decodeIfPresent([CognitiveSnapshot].self, forKey: .snapshots) ?? []
        processedLedgerVersions = try c.decodeIfPresent([String: String].self, forKey: .processedLedgerVersions) ?? [:]
        refinedCandidateHashes = try c.decodeIfPresent([String].self, forKey: .refinedCandidateHashes) ?? []
        refinedPairHashes = try c.decodeIfPresent([String].self, forKey: .refinedPairHashes) ?? []
        verifiedStanceRelations = try c.decodeIfPresent([VerifiedStanceRelation].self, forKey: .verifiedStanceRelations) ?? []
        shownBridgeKeys = try c.decodeIfPresent([String].self, forKey: .shownBridgeKeys) ?? []
        goalReviewAfter = try c.decodeIfPresent([UUID: Date].self, forKey: .goalReviewAfter) ?? [:]
        suppressedKeys = try c.decodeIfPresent([String].self, forKey: .suppressedKeys) ?? []
        excludedQuotes = try c.decodeIfPresent([ExcludedThinkingQuote].self, forKey: .excludedQuotes) ?? []
        reviewResponses = try c.decodeIfPresent([String: InsightResponse].self, forKey: .reviewResponses) ?? [:]
        feedbackStats = try c.decodeIfPresent([String: SignalFeedbackStats].self, forKey: .feedbackStats) ?? [:]
        actionEvents = try c.decodeIfPresent([CognitionActionEvent].self, forKey: .actionEvents) ?? []
        jobs = try c.decodeIfPresent([CognitionJob].self, forKey: .jobs) ?? []
        topicLastOpenedAt = try c.decodeIfPresent([String: Date].self, forKey: .topicLastOpenedAt) ?? [:]
        analysis = try c.decodeIfPresent(ThinkingAnalysis.self, forKey: .analysis) ?? ThinkingAnalysis()
        lastDetectorRunAt = try c.decodeIfPresent(Date.self, forKey: .lastDetectorRunAt)
        presentationDates = try c.decodeIfPresent([Date].self, forKey: .presentationDates) ?? []
        lastProactiveNoticeWeekKey = try c.decodeIfPresent(String.self, forKey: .lastProactiveNoticeWeekKey)
        needsStanceShiftRefresh = try c.decodeIfPresent(Bool.self, forKey: .needsStanceShiftRefresh) ?? false
        revision = try c.decodeIfPresent(UUID.self, forKey: .revision) ?? UUID()
        settings = try c.decodeIfPresent(CognitionSettings.self, forKey: .settings) ?? CognitionSettings()
    }

    public func isSuppressed(subjectKey: String) -> Bool {
        suppressedKeys.contains(CognitionHash.sha256(subjectKey))
    }

    public mutating func suppress(subjectKey: String) {
        let hash = CognitionHash.sha256(subjectKey)
        if !suppressedKeys.contains(hash) {
            suppressedKeys.append(hash)
        }
    }

    public mutating func unsuppress(subjectKey: String) {
        let hash = CognitionHash.sha256(subjectKey)
        suppressedKeys.removeAll { $0 == hash }
    }

    /// 删除源记录或应用被排除时，级联撤回依赖它的认知对象，不残留任何原文片段。
    public mutating func invalidateSources(_ sourceIDs: Set<UUID>) {
        guard !sourceIDs.isEmpty else { return }
        var changed = false

        let count = reviewResponses.count
        reviewResponses = reviewResponses.filter { $0.value.sources.isDisjoint(with: sourceIDs) }
        if reviewResponses.count != count { changed = true }
        analysis.invalidate(sourceIDs)
        // 1. 信号：只要依赖了被删来源，直接撤回（避免 headline/body 残留已删记录的文字）
        let priorSignalCount = signals.count
        signals.removeAll { !Set($0.sourceIDs).isDisjoint(with: sourceIDs) }
        if signals.count != priorSignalCount { changed = true }

        // 2. 问题线：剔除被删证据；若回答来源被删则退回 open；若无剩余证据则整条移除
        var updatedThreads: [CognitiveThread] = []
        for var thread in threads {
            let hadOverlap = !Set(thread.sourceIDs).isDisjoint(with: sourceIDs)
            if hadOverlap {
                changed = true
                let removedKeys = Set(thread.evidence.filter { sourceIDs.contains($0.captureID) }.map(Self.evidenceSummaryKey))
                thread.evidence.removeAll { sourceIDs.contains($0.captureID) }
                for key in removedKeys { thread.evidenceSummaryMap.removeValue(forKey: key) }
                if let resID = thread.resolutionSourceID, sourceIDs.contains(resID) {
                    thread.resolution = nil
                    thread.resolutionSourceID = nil
                    if thread.state == .answered { thread.state = .open }
                }
                let remainingDays = Array(Set(thread.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }))
                    .sorted { $0.sortKey < $1.sortKey }
                thread.mentionDays = remainingDays
            }
            if !thread.evidence.isEmpty {
                updatedThreads.append(thread)
            }
        }
        threads = updatedThreads
        let survivingThreadIDs = Set(threads.map(\.id))

        // 3. 观点快照：若证据与被删来源重叠则移除（快照 statement 来自该来源原文）
        for i in stances.indices {
            if let id = stances[i].reviewSourceID, sourceIDs.contains(id) {
                stances[i].reviewSourceID = nil
                changed = true
            }
        }
        let removedStanceIDs = Set(stances.filter { !Set($0.sourceIDs).isDisjoint(with: sourceIDs) }.map(\.id))
        if !removedStanceIDs.isEmpty {
            changed = true
            stances.removeAll { removedStanceIDs.contains($0.id) }
            for i in stances.indices {
                if let sup = stances[i].supersededBy, removedStanceIDs.contains(sup) {
                    stances[i].supersededBy = nil
                    stances[i].changeReason = nil
                    stances[i].changeReasonSourceID = nil
                }
            }
        }
        let survivingStanceIDs = Set(stances.map(\.id))
        let priorRelationsCount = verifiedStanceRelations.count
        verifiedStanceRelations.removeAll { rel in
            removedStanceIDs.contains(rel.oldStanceID)
                || removedStanceIDs.contains(rel.newStanceID)
                || !survivingStanceIDs.contains(rel.oldStanceID)
                || !survivingStanceIDs.contains(rel.newStanceID)
        }
        if verifiedStanceRelations.count != priorRelationsCount { changed = true }

        // 4. 概念节点：剔除被删证据，无证据剩余则移除
        var updatedConcepts: [ConceptNode] = []
        for var concept in concepts {
            if !Set(concept.sourceIDs).isDisjoint(with: sourceIDs) {
                changed = true
                let removedKeys = Set(concept.evidence.filter { sourceIDs.contains($0.captureID) }.map(Self.evidenceSummaryKey))
                concept.evidence.removeAll { sourceIDs.contains($0.captureID) }
                for key in removedKeys { concept.evidenceSummaryMap.removeValue(forKey: key) }
                let days = concept.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }.sorted { $0.sortKey < $1.sortKey }
                if let first = days.first, let last = days.last {
                    concept.firstSeen = first
                    concept.lastSeen = last
                }
            }
            if !concept.evidence.isEmpty {
                updatedConcepts.append(concept)
            }
        }
        concepts = updatedConcepts
        let survivingConceptIDs = Set(concepts.map(\.id))

        // 清理悬空信号引用
        signals.removeAll { signal in
            (!signal.threadIDs.isEmpty && Set(signal.threadIDs).isDisjoint(with: survivingThreadIDs))
                || (!signal.stanceIDs.isEmpty && !Set(signal.stanceIDs).isSubset(of: survivingStanceIDs))
                || (!signal.conceptIDs.isEmpty && !Set(signal.conceptIDs).isSubset(of: survivingConceptIDs))
        }

        let priorExcludedCount = excludedQuotes.count
        excludedQuotes.removeAll { sourceIDs.contains($0.captureID) }
        if excludedQuotes.count != priorExcludedCount { changed = true }

        // 5. 月度快照：凡涉及被删来源的月份移除，下次检测器按最新账本重建
        let priorSnapshotCount = snapshots.count
        snapshots.removeAll { !Set($0.sourceIDs).isDisjoint(with: sourceIDs) }
        if snapshots.count != priorSnapshotCount { changed = true }

        if changed {
            revision = UUID()
        }
    }

    /// 某日 `DailySummary` 重新生成或被用户纠错修订时，先精准撤回旧版账本曾写入的认知贡献，
    /// 再重新抽取新版账本，保留用户通过直接思考输入创建的快照与已回答信号。
    public mutating func retractLedgerContributions(of summaryID: UUID) {
        let count = reviewResponses.count
        reviewResponses = reviewResponses.filter { !$0.value.summaries.contains(summaryID) }
        var changed = count != reviewResponses.count

        // 1. 观点快照：仅移除完全由该 summaryID 产出的快照（保留 originSummaryIDs 为空的用户直接输入快照）
        var removedStanceIDs = Set<UUID>()
        var updatedStances: [StanceSnapshot] = []
        for var stance in stances {
            guard stance.originSummaryIDs.contains(summaryID) else {
                updatedStances.append(stance)
                continue
            }
            changed = true
            let remaining = stance.originSummaryIDs.filter { $0 != summaryID }
            if remaining.isEmpty {
                removedStanceIDs.insert(stance.id)
            } else {
                stance.originSummaryIDs = remaining
                updatedStances.append(stance)
            }
        }
        stances = updatedStances
        if !removedStanceIDs.isEmpty {
            for i in stances.indices {
                if let sup = stances[i].supersededBy, removedStanceIDs.contains(sup) {
                    stances[i].supersededBy = nil
                    stances[i].changeReason = nil
                    stances[i].changeReasonSourceID = nil
                }
            }
            verifiedStanceRelations.removeAll { rel in
                removedStanceIDs.contains(rel.oldStanceID) || removedStanceIDs.contains(rel.newStanceID)
            }
        }
        let survivingStanceIDs = Set(stances.map(\.id))

        // 2. 问题线：剔除属于该 summaryID 的旧证据并重算 mentionDays；证据为空则移除该节点
        var updatedThreads: [CognitiveThread] = []
        for var thread in threads {
            let belongsToSummary = thread.originSummaryIDs.contains(summaryID)
                || thread.evidenceSummaryMap.values.contains(summaryID)
            if belongsToSummary {
                changed = true
                if !thread.evidenceSummaryMap.isEmpty {
                    thread.evidence.removeAll { thread.evidenceSummaryMap[Self.evidenceSummaryKey($0)] == summaryID }
                    thread.evidenceSummaryMap = thread.evidenceSummaryMap.filter { $0.value != summaryID }
                } else if Set(thread.originSummaryIDs) == [summaryID] {
                    thread.evidence.removeAll()
                }
                thread.originSummaryIDs.removeAll { $0 == summaryID }
                thread.mentionDays = Array(Set(thread.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }))
                    .sorted { $0.sortKey < $1.sortKey }
            }
            if !thread.evidence.isEmpty {
                updatedThreads.append(thread)
            }
        }
        threads = updatedThreads
        let survivingThreadIDs = Set(threads.map(\.id))

        // 3. 概念节点：剔除属于该 summaryID 的旧证据并重算 firstSeen / lastSeen；证据为空则移除
        var updatedConcepts: [ConceptNode] = []
        for var concept in concepts {
            let belongsToSummary = concept.originSummaryIDs.contains(summaryID)
                || concept.evidenceSummaryMap.values.contains(summaryID)
            if belongsToSummary {
                changed = true
                if !concept.evidenceSummaryMap.isEmpty {
                    concept.evidence.removeAll { concept.evidenceSummaryMap[Self.evidenceSummaryKey($0)] == summaryID }
                    concept.evidenceSummaryMap = concept.evidenceSummaryMap.filter { $0.value != summaryID }
                } else if Set(concept.originSummaryIDs) == [summaryID] {
                    concept.evidence.removeAll()
                }
                concept.originSummaryIDs.removeAll { $0 == summaryID }
                let days = concept.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }.sorted { $0.sortKey < $1.sortKey }
                if let first = days.first, let last = days.last {
                    concept.firstSeen = first
                    concept.lastSeen = last
                }
            }
            if !concept.evidence.isEmpty {
                updatedConcepts.append(concept)
            }
        }
        concepts = updatedConcepts
        let survivingConceptIDs = Set(concepts.map(\.id))

        // 4. 移除引用了已失效 threadID / stanceID / conceptID 的未处理信号
        let priorSignals = signals.count
        signals.removeAll { signal in
            if signal.discoverySummaryIDs?.contains(summaryID) == true { return true }
            guard signal.state != .answered else { return false }
            return (!signal.threadIDs.isEmpty && !Set(signal.threadIDs).isSubset(of: survivingThreadIDs))
                || (!signal.stanceIDs.isEmpty && !Set(signal.stanceIDs).isSubset(of: survivingStanceIDs))
                || (!signal.conceptIDs.isEmpty && !Set(signal.conceptIDs).isSubset(of: survivingConceptIDs))
        }
        if signals.count != priorSignals { changed = true }

        if changed {
            revision = UUID()
        }
    }

    public mutating func removeTopicReferences(topicUUID: UUID) {
        for i in threads.indices {
            threads[i].topicIDs.removeAll { $0 == topicUUID }
        }
        for i in stances.indices where stances[i].topicID == topicUUID {
            stances[i].topicID = nil
        }
        for i in concepts.indices {
            concepts[i].topicIDs.removeAll { $0 == topicUUID }
        }
        for i in signals.indices {
            signals[i].topicIDs.removeAll { $0 == topicUUID }
        }
        signals.removeAll { $0.kind == .reentryBrief && $0.subjectKey == "topic:\(topicUUID.uuidString)" }
        topicLastOpenedAt.removeValue(forKey: topicUUID.uuidString)
        revision = UUID()
    }

    public mutating func mergeTopicReferences(from sourceUUID: UUID, into targetUUID: UUID) {
        guard sourceUUID != targetUUID else { return }
        let sourceKey = "topic:\(sourceUUID.uuidString)"
        let targetKey = "topic:\(targetUUID.uuidString)"
        for i in threads.indices where threads[i].topicIDs.contains(sourceUUID) {
            threads[i].topicIDs.removeAll { $0 == sourceUUID }
            if !threads[i].topicIDs.contains(targetUUID) { threads[i].topicIDs.append(targetUUID) }
        }
        for i in stances.indices where stances[i].topicID == sourceUUID || stances[i].subjectKey == sourceKey {
            stances[i].topicID = targetUUID
            if stances[i].subjectKey == sourceKey {
                stances[i].subjectKey = targetKey
            }
        }
        // 迁移 subjectKey 后，若同一天出现规范化内容完全相同的观点快照，合并其 evidence 与元数据
        var dedupedStances: [StanceSnapshot] = []
        var idRemap: [UUID: UUID] = [:]
        for stance in stances {
            let normStmt = DailyKnowledgeEngine.topicKey(stance.statement)
            if let existingIdx = dedupedStances.firstIndex(where: {
                $0.subjectKey == stance.subjectKey
                    && $0.day == stance.day
                    && DailyKnowledgeEngine.topicKey($0.statement) == normStmt
            }) {
                for ev in stance.evidence where !dedupedStances[existingIdx].evidence.contains(where: { $0.captureID == ev.captureID && $0.quote == ev.quote }) {
                    dedupedStances[existingIdx].evidence.append(ev)
                }
                if !dedupedStances[existingIdx].originSummaryIDs.isEmpty {
                    let mergedOrigins = Array(Set(dedupedStances[existingIdx].originSummaryIDs + stance.originSummaryIDs))
                        .sorted { $0.uuidString < $1.uuidString }
                    dedupedStances[existingIdx].originSummaryIDs = mergedOrigins
                }
                dedupedStances[existingIdx].hasAlternatives = dedupedStances[existingIdx].hasAlternatives || stance.hasAlternatives
                if dedupedStances[existingIdx].alternativesVerifiedByModel == nil {
                    dedupedStances[existingIdx].alternativesVerifiedByModel = stance.alternativesVerifiedByModel
                }
                if dedupedStances[existingIdx].reviewSourceID == nil {
                    dedupedStances[existingIdx].reviewSourceID = stance.reviewSourceID
                }
                if dedupedStances[existingIdx].verifiedAt == nil {
                    dedupedStances[existingIdx].verifiedAt = stance.verifiedAt
                    dedupedStances[existingIdx].verificationNote = stance.verificationNote
                }
                idRemap[stance.id] = dedupedStances[existingIdx].id
            } else {
                dedupedStances.append(stance)
            }
        }
        stances = dedupedStances
        if !idRemap.isEmpty {
            for i in stances.indices {
                if let sup = stances[i].supersededBy, let mapped = idRemap[sup] {
                    stances[i].supersededBy = mapped
                }
            }
            for i in verifiedStanceRelations.indices {
                if let mapped = idRemap[verifiedStanceRelations[i].oldStanceID] {
                    verifiedStanceRelations[i].oldStanceID = mapped
                }
                if let mapped = idRemap[verifiedStanceRelations[i].newStanceID] {
                    verifiedStanceRelations[i].newStanceID = mapped
                }
            }
            verifiedStanceRelations.removeAll { $0.oldStanceID == $0.newStanceID }
            for i in signals.indices {
                signals[i].stanceIDs = signals[i].stanceIDs.map { idRemap[$0] ?? $0 }.memoryUnique()
            }
        }

        for i in concepts.indices where concepts[i].topicIDs.contains(sourceUUID) {
            concepts[i].topicIDs.removeAll { $0 == sourceUUID }
            if !concepts[i].topicIDs.contains(targetUUID) { concepts[i].topicIDs.append(targetUUID) }
        }
        for i in signals.indices where signals[i].topicIDs.contains(sourceUUID) {
            signals[i].topicIDs.removeAll { $0 == sourceUUID }
            if !signals[i].topicIDs.contains(targetUUID) { signals[i].topicIDs.append(targetUUID) }
        }
        topicLastOpenedAt.removeValue(forKey: sourceUUID.uuidString)
        needsStanceShiftRefresh = true
        revision = UUID()
    }

    /// 清除全部认知派生数据，保留用户的认知设置开关。
    public mutating func clearDerivedData(keepSuppressedKeys: Bool = false) {
        threads = []
        stances = []
        concepts = []
        signals = []
        snapshots = []
        processedLedgerVersions = [:]
        refinedCandidateHashes = []
        refinedPairHashes = []
        verifiedStanceRelations = []
        shownBridgeKeys = []
        if !keepSuppressedKeys {
            goalReviewAfter = [:]
        suppressedKeys = []
            excludedQuotes = []
            presentationDates = []
            reviewResponses = [:]
            feedbackStats = [:]
            actionEvents = []
        }
        jobs = []
        topicLastOpenedAt = [:]
        analysis = ThinkingAnalysis()
        lastDetectorRunAt = nil
        lastProactiveNoticeWeekKey = nil
        needsStanceShiftRefresh = false
        revision = UUID()
    }

    public func diagnostics(now: Date = .now) -> CognitionDiagnostics {
        let sevenDaysAgo = now.addingTimeInterval(-7 * 86_400)
        let weeklyCount = actionEvents.filter { $0.createdAt >= sevenDaysAgo }.count
        var totalRated = 0
        var totalPositive = 0
        var totalShown = 0
        var totalAnswered = 0
        var throttled: [(CognitiveSignal.Kind, String)] = []
        for kind in CognitiveSignal.Kind.allCases {
            let stats = feedbackStats[kind.rawValue] ?? SignalFeedbackStats()
            totalRated += stats.ratedCount
            totalPositive += stats.positiveCount
            totalShown += max(stats.shownCount, stats.ratedCount)
            totalAnswered += stats.answeredCount
            if stats.isAutoThrottled {
                let pct = Int(((stats.helpfulRate ?? 0) * 100).rounded())
                let reason = RecallLocalization.both(
                    "累计评价 \(stats.ratedCount) 条，有启发比例 \(pct)%（低于 25%），已自动减半展示频率",
                    "Rated \(stats.ratedCount) times with \(pct)% helpful (<25%); frequency automatically halved"
                )
                throttled.append((kind, reason))
            }
        }
        let helpfulRate = totalRated > 0 ? Double(totalPositive) / Double(totalRated) : nil
        let answerRate = totalShown > 0 ? Double(totalAnswered) / Double(totalShown) : nil
        return CognitionDiagnostics(
            weeklyActedOrAnsweredCount: weeklyCount,
            helpfulRate: helpfulRate,
            answerRate: answerRate,
            totalRatedCount: totalRated,
            openThreadCount: threads.filter { $0.isActiveOpen(at: now) }.count,
            answeredThreadCount: threads.filter { $0.state == .answered }.count,
            stanceCount: stances.count,
            conceptCount: concepts.count,
            activeSignalCount: signals.filter { $0.isVisible(at: now) }.count,
            throttledKinds: throttled
        )
    }
}
