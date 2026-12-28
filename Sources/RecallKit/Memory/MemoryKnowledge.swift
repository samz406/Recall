import Foundation
import CryptoKit
import os

enum RecallHex {
    private static let digits: [UInt8] = Array("0123456789abcdef".utf8)

    static func encode(_ digest: SHA256Digest) -> String {
        String(unsafeUninitializedCapacity: 64) { buffer in
            var offset = 0
            for byte in digest {
                buffer[offset] = digits[Int(byte >> 4)]
                buffer[offset + 1] = digits[Int(byte & 0x0F)]
                offset += 2
            }
            return 64
        }
    }

    static func sha256(utf8 text: String) -> String {
        var copy = text
        let digest = copy.withUTF8 { buf in
            var hasher = SHA256()
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buf))
            return hasher.finalize()
        }
        return encode(digest)
    }
}

public enum MemoryScope: String, Codable, CaseIterable, Sendable {
    case global, work, personal, learning, project, conversation
    public var title: String {
        switch self {
        case .global: "所有场景"
        case .work: "工作"
        case .personal: "生活"
        case .learning: "学习"
        case .project: "指定主题"
        case .conversation: "本次会话"
        }
    }
}

public enum MemoryClaimKind: String, Codable, CaseIterable, Sendable {
    case event, preference, goal, constraint, habit, workflow, action, experience, person, reference
    public var title: String {
        switch self {
        case .event: "事项进展"
        case .preference: "表达偏好"
        case .goal: "目标"
        case .constraint: "约定与边界"
        case .habit: "本人陈述的习惯"
        case .workflow: "工作方式"
        case .action: "待确认行动"
        case .experience: "历史经验"
        case .person: "人物与关系"
        case .reference: "记录线索"
        }
    }
    public var isPersonal: Bool { ![.event, .action, .experience, .reference].contains(self) }
}

public enum MemoryClaimState: String, Codable, CaseIterable, Sendable {
    case active, tentative, conflicted, superseded, retracted, expired
    public var title: String {
        switch self {
        case .active: "正在使用"
        case .tentative: "仅作线索"
        case .conflicted: "说法有变化"
        case .superseded: "已被新约定替代"
        case .retracted: "已停用"
        case .expired: "已过期"
        }
    }
}

public struct MemoryDirective: Codable, Hashable, Sendable {
    public var content: String
    public var key: String
    public var kind: MemoryClaimKind
    public var scope: MemoryScope
    public var scopeID: String?
    public var replacesPrevious: Bool
    public var validUntil: Date?
    public var scopeExplicitlySet: Bool? = nil
    public init(content: String, key: String, kind: MemoryClaimKind = .preference, scope: MemoryScope = .global,
                scopeID: String? = nil, replacesPrevious: Bool = true, validUntil: Date? = nil) {
        self.content = content; self.key = key; self.kind = kind; self.scope = scope
        self.scopeID = scopeID; self.replacesPrevious = replacesPrevious
        self.validUntil = validUntil
    }
    public static func fromUserInput(_ text: String) -> MemoryDirective? {
        let trimmed = AboutMeStatementNormalizer.cleanUserStatement(text)
        guard (2...800).contains(trimmed.count) else { return nil }
        if let parsed = parse(trimmed) { return parsed }
        if let parsedWithPrefix = parse("记住：" + trimmed) {
            return enrichExplicitKind(parsedWithPrefix, raw: trimmed)
        }
        var fallback = MemoryDirective(content: trimmed, key: "explicit:" + normalized(trimmed), kind: .constraint, scope: MemoryPersonalization.inferredScope(trimmed))
        fallback = enrichExplicitKind(fallback, raw: trimmed)
        return fallback
    }
    private static func enrichExplicitKind(_ directive: MemoryDirective, raw: String) -> MemoryDirective {
        var copy = directive
        let content = copy.content
        if ["指的是", "简称", "代号", "在我的记录里", "常说的"].contains(where: content.contains) {
            copy.kind = .preference
            copy.key = "lexicon:" + normalized(content)
        } else if ["正在开发", "正在做", "正在推进", "核心的角色", "主线项目", "重点推进", "负责", "我是", "我的角色"].contains(where: content.contains) {
            copy.kind = .goal
            copy.key = "goal:" + normalized(content)
        } else if ["原则", "红线", "底线", "雷区", "千万不要", "禁止", "反感", "讨厌", "绝不"].contains(where: content.contains) {
            copy.kind = .constraint
            copy.key = "principle:" + normalized(content)
        } else if copy.kind == .constraint && ["我习惯", "我通常", "每次", "排查", "讨论"].contains(where: raw.contains) {
            copy.kind = .habit
            copy.key = "habit:" + normalized(content)
        }
        return copy
    }
    /// Only explicitly requested memory operations are parsed here. Observed page text never calls this path.
    public static func parse(_ text: String, conversationID: UUID? = nil) -> MemoryDirective? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (5...800).contains(text.count), text.range(of: #"^(?:请)?(?:记住[：:，,\s]?|以后|今后|从现在起|这次|本次)"#, options: .regularExpression) != nil,
              !["如果", "假如", "比如", "例如", "他说", "她说", "文中", "请问"].contains(where: text.contains) else { return nil }
        let explicitRemember = text.hasPrefix("记住") || text.hasPrefix("请记住")
        guard explicitRemember || ["简洁", "详细", "篇幅", "少换行", "精简", "简短", "正式", "自然", "语气", "口吻", "中文", "英文", "只写工作", "私人", "老规矩"].contains(where: text.contains) else { return nil }
        var content = text.replacingOccurrences(of: #"^(?:请)?记住[：:，,\s]*"#, with: "", options: .regularExpression)
        content = AboutMeStatementNormalizer.cleanUserStatement(content)
        let oneTurn = content.hasPrefix("这次") || content.hasPrefix("本次")
        if !oneTurn, AboutMeStatementNormalizer.validationFailureReason(for: content) != nil { return nil }
        let scope: MemoryScope = oneTurn ? .conversation :
            (content.contains("周报") || content.contains("工作总结") ? .work :
             (content.contains("学习") ? .learning : MemoryPersonalization.inferredScope(content)))
        let key: String
        let kind: MemoryClaimKind
        if let name = personName(in: content) { key = "person:" + normalized(name) + (content.contains("生日") ? ":birthday" : ":relationship"); kind = .person }
        else if ["我的目标", "我要成为", "长期目标"].contains(where: content.contains) { key = "goal:" + normalized(content); kind = .goal }
        else if ["我每天", "我每周", "我通常", "我习惯"].contains(where: content.contains) { key = "habit:" + normalized(content); kind = .habit }
        else if ["私人", "生活内容", "工作内容", "只写工作", "个人内容"].contains(where: content.contains) { key = "review-content"; kind = .constraint }
        else if ["简洁", "详细", "篇幅", "少换行", "精简", "简短"].contains(where: content.contains) { key = "response-length"; kind = .preference }
        else if ["配色", "蓝色", "绿色", "森林绿", "主题色"].contains(where: content.contains) { key = "appearance-colors"; kind = .preference }
        else if ["正式", "自然", "语气", "口吻"].contains(where: content.contains) { key = "response-tone"; kind = .preference }
        else if ["中文", "英文", "语言"].contains(where: content.contains) { key = "response-language"; kind = .preference }
        else if ["先", "后", "老规矩", "步骤"].contains(where: content.contains) { key = "workflow:" + normalized(content); kind = .workflow }
        else { key = "explicit:" + normalized(content); kind = .constraint }
        var directive = MemoryDirective(content: content, key: key, kind: kind, scope: scope,
            scopeID: oneTurn ? conversationID?.uuidString : nil)
        if let context = MemoryPersonalization.namedContext(content), !oneTurn {
            directive.scope = .project; directive.scopeID = context.id
        }
        if ["所有对话", "所有项目", "任何场景", "全局"].contains(where: content.contains) {
            directive.scope = .global; directive.scopeID = nil; directive.scopeExplicitlySet = true
        }
        // A dated request is not a permanent preference even when introduced by “记住”.
        if !oneTurn && MemoryPersonalization.isTemporary(content) {
            let now = Date.now
            let calendar = Calendar.current
            if content.contains("本周") || content.contains("这周") {
                var week = calendar; week.firstWeekday = 2
                directive.validUntil = week.dateInterval(of: .weekOfYear, for: now)?.end
            } else if content.contains("本月") || content.contains("这月") {
                directive.validUntil = calendar.dateInterval(of: .month, for: now)?.end
            } else {
                directive.validUntil = calendar.date(byAdding: .day, value: content.contains("明天") ? 2 : 1, to: calendar.startOfDay(for: now))
            }
        }
        if !oneTurn {
            directive = enrichExplicitKind(directive, raw: content)
        }
        return directive
    }
    private static let excludedPersonNames: Set<String> = ["我", "本人", "我们", "用户", "大家", "团队", "公司", "项目", "系统", "记录"]
    private static let personNameRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:我的)?(?:女儿|儿子|妻子|爱人|丈夫|同事|朋友|上级|搭档|导师)(?:叫|是)[：:]?([\p{Han}A-Za-z]{2,16})"#),
        try! NSRegularExpression(pattern: #"^([\p{Han}A-Za-z]{2,16}?)(?:的生日是|生日是|是我的(?:女儿|儿子|妻子|爱人|丈夫|同事|朋友|搭档))"#),
        try! NSRegularExpression(pattern: #"^([\p{Han}A-Za-z]{2,12}?)(?:主要负责|平时负责|目前负责|负责|分管|主抓|主要盯|对接)"#)
    ]
    static func normalized(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    public static func personName(in text: String) -> String? {
        let nsRange = NSRange(text.startIndex..., in: text)
        for regex in personNameRegexes {
            guard let match = regex.firstMatch(in: text, range: nsRange),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let candidate = String(text[range])
            if !excludedPersonNames.contains(candidate), !candidate.hasPrefix("在我的"), !candidate.hasPrefix("我的") {
                return candidate
            }
        }
        return nil
    }
}

public struct MemoryEvidence: Codable, Hashable, Sendable {
    public var captureID: UUID
    public var fragment: Int
    public var quote: String
    public var speaker: String
    public var sourceVersion: String
    public var recordedAt: Date
    public var eventAt: Date?
    public var sourceApp: String?
    public var sourceBundle: String?
    public var correctedBy: UUID? = nil
}

public struct MemoryClaim: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var key: String
    public var subjectID: String
    public var title: String
    public var content: String
    public var kind: MemoryClaimKind
    public var state: MemoryClaimState
    public var scope: MemoryScope
    public var scopeID: String?
    public var evidence: [MemoryEvidence]
    public var dependencies: [UUID]
    public var supersedes: [UUID]
    public var status: WorkEpisodeStatus?
    public var resultStatus: WorkEpisodeStatus?
    public var nextAction: String?
    public var headline: String? = nil
    public var validFrom: Date
    public var validUntil: Date?
    public var updatedAt: Date
    public var explicit: Bool
    public var sourceIDs: [UUID] { Array(Set(evidence.map(\.captureID))).sorted { $0.uuidString < $1.uuidString } }
    public var date: Date { evidence.compactMap(\.eventAt).min() ?? evidence.map(\.recordedAt).min() ?? validFrom }
    public func usable(at now: Date = .now) -> Bool { state == .active && (validUntil == nil || validUntil! > now) }
}

public struct MemoryEntity: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var aliases: [String]
    public var kind: String
    public var sourceIDs: [UUID]
    public init(id: String, name: String, aliases: [String], kind: String, sourceIDs: [UUID]) {
        self.id = id; self.name = name; self.aliases = aliases; self.kind = kind; self.sourceIDs = sourceIDs
    }
}

public struct MemoryDependency: Codable, Hashable, Sendable {
    public var outputID: UUID
    public var kind: String
    public var sourceIDs: [UUID]
    public var claimIDs: [UUID]
}

public struct MemoryKnowledge: Codable, Sendable {
    public var claims: [MemoryClaim] = []
    public var entities: [MemoryEntity] = []
    public var dependencies: [MemoryDependency] = []
    public var sourceVersions: [String: String] = [:]
    public var suppressedKeys: [String] = []
    public var updatedAt: Date?
    /// Parser changes must also re-evaluate unchanged historical sources.
    public var organizationVersion: Int?
    /// Digest of the structured daily reviews this ledger was derived from.
    public var dailyFingerprint: String?
    /// Cheap identity of the captures, corrections and daily reviews this ledger was built from.
    /// Chat compares this instead of re-encoding every screenshot on each question.
    public var ledgerInputStamp: String?
    public var pendingScreenshotDeletions: [String] = []
    public init() {}
}

public struct MemoryKnowledgeSettings: Codable, Hashable, Sendable {
    public var automaticOrganization = true
    public var retainExplicitMemories = true
    public var automaticTopicSummaries: Bool? = nil
    public var referenceInChat: Bool? = nil
    public var disabledClaimKeys: [String]? = nil
    public var responsePreferences: ResponseStylePreferences? = nil
    public var referencesEnabled: Bool { referenceInChat ?? true }
    public var effectiveResponsePreferences: ResponseStylePreferences {
        get { responsePreferences ?? ResponseStylePreferences() }
        set { responsePreferences = newValue.isEmpty ? nil : newValue }
    }
    public func references(_ claim: MemoryClaim) -> Bool {
        referencesEnabled && !(disabledClaimKeys ?? []).contains(claim.key)
    }
    public init() {}
}

public struct MemoryKnowledgeEngine: Sendable {
    /// 8: single-day ephemeral browsing/exploration and meta-activity container topics sink to references
    /// unless corroborated across days or backed by explicit user intent.
    /// 7: topic completion preserves original content; personal updates retain factual history.
    /// 6: one activation rule at merge time. Durable wording only shortens the day requirement,
    /// people expire, and days without a structured review stay in the topic list.
    public static let organizationVersion = 9
    static func withdrawnSourceIDs(from previous: MemoryKnowledge, to current: MemoryKnowledge)
        -> (all: Set<UUID>, mandatory: Set<UUID>) {
        let states = Dictionary(uniqueKeysWithValues: current.claims.map { ($0.id, $0.state) })
        let suppressed = Set(current.suppressedKeys)
        var all = Set<UUID>(), mandatory = Set<UUID>()
        for claim in previous.claims where claim.state == .active && !claim.kind.isPersonal {
            let state = states[claim.id]
            guard state != .active else { continue }
            let mustInvalidate = claim.explicit || suppressed.contains(claim.key) || state == .retracted || state == .expired
            for ev in claim.evidence {
                all.insert(ev.captureID)
                if mustInvalidate { mandatory.insert(ev.captureID) }
            }
        }
        return (all, mandatory)
    }
    private struct SourceSnapshot: Encodable, Equatable {
        var text: String
        var recordedAt: Date
        var title: String?
        var origin: CaptureTextOrigin?
        var app: String?
        var bundle: String?
        var note: ManualMatterNote?
        var directive: MemoryDirective?
        var correctedText: String?
        var understanding: CaptureUnderstanding?
        var sourceMessages: [SourceMessage]?
        // Optional and omitted when nil, so existing source versions keep their hash.
        var userNote: String?
        var pageURL: String?
    }
    public init() {}
    public func canonicalConsolidation(day: Date, state: RecallState, fallback: IntelligenceConsolidation,
                                       calendar: Calendar = .current) -> IntelligenceConsolidation {
        var result = fallback
        let files = MatterMemoryEngine().observedFiles(in: state)
        let sources = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        let episodes: [WorkEpisode] = files.flatMap { file in
            file.events.filter { calendar.isDate($0.date, inSameDayAs: day) }.map { event in
                WorkEpisode(id: event.id, day: day, startedAt: event.date, endedAt: event.date,
                    projectKey: file.id, projectName: file.title, title: file.title, intent: file.title,
                    action: event.detail, outcome: event.resultStatus == .completed || event.status == .completed ? event.detail : nil,
                    nextAction: event.nextAction, status: event.status, importance: event.status == .blocked ? 0.9 : 0.8,
                    confidence: 0.8, sourceApps: event.evidenceIDs.compactMap { sources[$0]?.sourceAppName }.memoryUnique(), evidenceIDs: event.evidenceIDs)
            }
        }
        result.episodes = episodes
        result.projectStates = files.map { file in
            ProjectState(projectKey: file.id, displayName: file.title, currentState: file.latest.detail,
                nextAction: file.latest.nextAction, blockers: file.latest.status == .blocked ? [file.latest.detail] : [],
                evidenceIDs: file.evidenceIDs, confidence: 0.8, lastActiveAt: file.latest.date)
        }
        let knowledge = reconcile(state)
        result.memories = knowledge.claims.filter { $0.kind.isPersonal && $0.scope == .global && $0.usable() }.map { claim in
            let kind: UserMemoryKind
            switch claim.kind {
            case .goal: kind = .goal
            case .constraint: kind = .constraint
            case .habit: kind = .habit
            case .workflow: kind = .workflowLesson
            default: kind = .preference
            }
            return UserMemory(id: claim.id, key: claim.key, kind: kind, content: claim.content,
                confidence: 0.8, status: .confirmed, evidenceIDs: claim.sourceIDs, createdAt: claim.validFrom, updatedAt: claim.updatedAt)
        }
        var progressKeys: Set<String> = []
        let progress = episodes.reversed().filter { [.completed, .progressed].contains($0.status) || $0.outcome != nil }
            .filter { progressKeys.insert($0.projectKey).inserted }
        let open = episodes.filter { [.pending, .blocked].contains($0.status) && $0.nextAction != nil }
        result.briefing.headline = files.filter { calendar.isDate($0.latest.date, inSameDayAs: day) }.map(\.title).prefix(3).joined(separator: "；")
        result.briefing.progress = progress.map { BriefingItem(title: $0.projectName, detail: $0.outcome ?? $0.action, confidence: 0.8, evidenceIDs: $0.evidenceIDs) }
        result.briefing.openLoops = open.map { BriefingItem(title: $0.projectName, detail: $0.nextAction ?? $0.action, confidence: 0.8, evidenceIDs: $0.evidenceIDs) }
        result.briefing.nextActions = Array(result.briefing.openLoops.prefix(3))
        result.briefing.episodeIDs = episodes.map(\.id)
        // Heuristic OCR-density insights must not override independently checked semantics.
        let understoodIDs = Set(state.captures.filter { $0.understanding != nil }.map(\.id))
        result.insights.removeAll { !Set($0.evidenceIDs).isDisjoint(with: understoodIDs) }
        result.briefing.insights.removeAll { !Set($0.evidenceIDs).isDisjoint(with: understoodIDs) }
        return result
    }
    private struct VersionMemoKey: Hashable {
        let generation: UInt64
        let hasUnderstanding: Bool
        let correctionsDigest: UInt64
    }

    private struct VersionMemoStore {
        var entries: [VersionMemoKey: String] = [:]
        var backup: [VersionMemoKey: String] = [:]
    }

    private static let versionMemo = OSAllocatedUnfairLock(initialState: VersionMemoStore())
    private static let snapshotEncoderLock = OSAllocatedUnfairLock<JSONEncoder>(uncheckedState: {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }())

    private static func hashCorrectionsDigest(_ data: Data) -> UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            h ^= UInt64(byte)
            h &*= 1_099_511_628_211
        }
        return h == 0 ? 1 : h
    }

    public static func version(of capture: CaptureRecord, corrections: [MatterCorrection] = []) -> String {
        if corrections.isEmpty {
            return version(of: capture, matchingCorrections: [])
        }
        var matching: [MatterCorrection] = []
        let targetID = capture.id
        for item in corrections where item.evidenceIDs.contains(targetID) {
            matching.append(item)
        }
        return version(of: capture, matchingCorrections: matching)
    }

    static func version(of capture: CaptureRecord, matchingCorrections: [MatterCorrection]) -> String {
        let hasUnderstanding = capture.understanding != nil
        let encodedChanges: Data
        let corrDigest: UInt64
        if matchingCorrections.isEmpty {
            encodedChanges = Data("[]".utf8)
            corrDigest = 0
        } else {
            encodedChanges = snapshotEncoderLock.withLock { (try? $0.encode(matchingCorrections)) ?? Data() }
            corrDigest = hashCorrectionsDigest(encodedChanges)
        }
        let key = VersionMemoKey(
            generation: hasUnderstanding ? capture._contentGeneration : capture._rawSourceGeneration,
            hasUnderstanding: hasUnderstanding,
            correctionsDigest: corrDigest
        )
        let cached: String? = versionMemo.withLock { store in
            if let hit = store.entries[key] { return hit }
            if let hit = store.backup[key] {
                store.entries[key] = hit
                return hit
            }
            return nil
        }
        if let cached { return cached }

        let snapshot = sourceSnapshot(capture)
        let source = snapshotEncoderLock.withLock { (try? $0.encode(snapshot)) ?? Data(capture.ocrText.utf8) }
        var hasher = SHA256()
        hasher.update(data: source)
        hasher.update(data: encodedChanges)
        let computed = RecallHex.encode(hasher.finalize())
        versionMemo.withLock { store in
            if store.entries.count >= 8_192 {
                store.backup = store.entries
                store.entries.removeAll(keepingCapacity: true)
            }
            store.entries[key] = computed
        }
        return computed
    }

    static func groupCorrectionsByCaptureID(_ corrections: [MatterCorrection]) -> [UUID: [MatterCorrection]] {
        guard !corrections.isEmpty else { return [:] }
        var grouped: [UUID: [MatterCorrection]] = [:]
        for item in corrections {
            for id in item.evidenceIDs {
                grouped[id, default: []].append(item)
            }
        }
        return grouped
    }

    private static func sourceSnapshot(_ capture: CaptureRecord) -> SourceSnapshot {
        SourceSnapshot(text: capture.ocrText, recordedAt: capture.createdAt, title: capture.windowTitle,
            origin: capture.textOrigin, app: capture.sourceAppName, bundle: capture.sourceBundleIdentifier,
            note: capture.manualMatter, directive: capture.memoryDirective, correctedText: capture.correctedText, understanding: capture.understanding,
            sourceMessages: capture.sourceMessages, userNote: capture.userNote, pageURL: capture.pageURL)
    }

    /// The same content that version() hashes, compared without serializing it on every preflight.
    /// Background display tags/summaries do not invalidate an unchanged daily source.
    static func sameSourceContent(_ lhs: CaptureRecord, _ rhs: CaptureRecord) -> Bool {
        sourceSnapshot(lhs) == sourceSnapshot(rhs) && lhs.eventTemplate == rhs.eventTemplate
            && lhs.isMemoryEvidenceArchive == rhs.isMemoryEvidenceArchive
    }

    public func sourcesUsable(_ ids: Set<UUID>, in state: RecallState) -> Bool {
        sourcesUsable(ids, in: state, knowledge: reconcile(state))
    }

    /// Daily-derived reports already have authoritative, quoted daily facts. Validate withdrawal
    /// and live evidence only for their dependencies; do not discover/rebuild the entire ledger
    /// merely to save or open one report. Legacy reports keep the full reconciliation path.
    struct SourceUsabilityIndex {
        let retiredReferences: Set<UUID>
        let active: Set<UUID>

        init(knowledge: MemoryKnowledge, now: Date = .now) {
            var retired = Set<UUID>()
            var act = Set<UUID>()
            for claim in knowledge.claims {
                if claim.usable(at: now) {
                    for ev in claim.evidence { act.insert(ev.captureID) }
                } else if claim.kind == .reference {
                    for ev in claim.evidence { retired.insert(ev.captureID) }
                }
            }
            self.retiredReferences = retired
            self.active = act
        }
    }

    func dailyReviewSourcesUsable(
        _ ids: Set<UUID>,
        in state: RecallState,
        knowledge: MemoryKnowledge? = nil,
        capturesByID: [UUID: CaptureRecord]? = nil,
        usabilityIndex: SourceUsabilityIndex? = nil
    ) -> Bool {
        let sources: [UUID: CaptureRecord]
        if let capturesByID {
            var matched: [UUID: CaptureRecord] = [:]
            matched.reserveCapacity(ids.count)
            for id in ids {
                if let record = capturesByID[id] { matched[id] = record }
            }
            sources = matched
        } else {
            sources = Dictionary(uniqueKeysWithValues: state.captures.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        }
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        guard sources.count == ids.count, ids.isDisjoint(with: invalid),
              sources.values.allSatisfy({ !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }) else { return false }
        let suppressed = Set(state.memoryKnowledge.suppressedKeys)
        if let usabilityIndex {
            guard ids.isDisjoint(with: usabilityIndex.retiredReferences) else { return false }
            return sourcesUsable(ids, in: state, knowledge: knowledge ?? state.memoryKnowledge, capturesByID: capturesByID, usabilityIndex: usabilityIndex)
        }
        let withdrawn = state.memoryKnowledge.claims.filter {
            $0.kind == .reference && ($0.state == .retracted || suppressed.contains($0.key))
        }.flatMap { $0.evidence.map(\.captureID) }
        guard ids.isDisjoint(with: withdrawn) else { return false }
        if let knowledge { return sourcesUsable(ids, in: state, knowledge: knowledge, capturesByID: capturesByID, usabilityIndex: nil) }
        let directives = Set(sources.values.filter { $0.memoryDirective != nil }.map(\.id))
        let relevant = state.memoryKnowledge.claims.filter { claim in
            (claim.kind == .reference || claim.evidence.contains { directives.contains($0.captureID) })
                && claim.evidence.contains { ids.contains($0.captureID) }
        }
        if relevant.isEmpty { return directives.isEmpty }
        let analysis = state.analysisCaptures(for: ids)
        let correctionsByCapture = Self.groupCorrectionsByCaptureID(state.matterCorrections)
        var versions: [UUID: String] = [:], active = Set<UUID>(), retired = Set<UUID>()
        for claim in relevant {
            let usable = claim.usable() && !suppressed.contains(claim.key)
            for evidence in claim.evidence where ids.contains(evidence.captureID) {
                let id = evidence.captureID
                guard let source = analysis[id] else { continue }
                if versions[id] == nil {
                    versions[id] = Self.version(of: source, matchingCorrections: correctionsByCapture[id] ?? [])
                }
                guard evidence.sourceVersion == versions[id] else { continue }
                if usable { active.insert(id) }
                else if claim.kind == .reference { retired.insert(id) }
            }
        }
        return ids.allSatisfy { !retired.contains($0) && (!directives.contains($0) || active.contains($0)) }
    }

    /// `knowledge` must be `reconcile(state)` for this exact state; callers checking several
    /// reports against one state compute it once because reconciling scans the whole archive.
    public func sourcesUsable(_ ids: Set<UUID>, in state: RecallState, knowledge: MemoryKnowledge) -> Bool {
        sourcesUsable(ids, in: state, knowledge: knowledge, capturesByID: nil, usabilityIndex: nil)
    }

    func sourcesUsable(
        _ ids: Set<UUID>,
        in state: RecallState,
        knowledge: MemoryKnowledge,
        capturesByID: [UUID: CaptureRecord]?,
        usabilityIndex: SourceUsabilityIndex? = nil
    ) -> Bool {
        let sources = capturesByID ?? Dictionary(state.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let idx = usabilityIndex ?? SourceUsabilityIndex(knowledge: knowledge)
        return ids.allSatisfy { id in
            guard let record = sources[id], !idx.retiredReferences.contains(id) else { return false }
            return record.memoryDirective == nil || idx.active.contains(id)
        }
    }
    public func cloudEligibleClaims(in state: RecallState) -> [MemoryClaim] {
        let allowed = Set(state.captures.filter {
            !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
        }.map(\.id))
        let knowledge = reconcile(state)
        guard knowledge.organizationVersion == Self.organizationVersion else { return [] }
        return knowledge.claims.filter { $0.usable() && !$0.sourceIDs.isEmpty && Set($0.sourceIDs).isSubset(of: allowed) }
    }
    private struct ClaimIDCacheStore {
        var current: [String: UUID] = [:]
        var backup: [String: UUID] = [:]
    }

    private static let claimIDCache = OSAllocatedUnfairLock(initialState: ClaimIDCacheStore())
    private static let claimNamespace = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static func id(_ text: String) -> UUID {
        let hit: UUID? = claimIDCache.withLock { store in
            if let v = store.current[text] { return v }
            if let v = store.backup[text] { store.current[text] = v; return v }
            return nil
        }
        if let hit { return hit }
        let computed = MatterEvidence.eventID(source: claimNamespace, topic: text, ordinal: 0)
        claimIDCache.withLock { store in
            if store.current.count >= 16_384 {
                store.backup = store.current
                store.current.removeAll(keepingCapacity: true)
            }
            store.current[text] = computed
        }
        return computed
    }

    /// One source ledger for reviews, chat, and the topic browser. Explicit deletion is reconciled even while paused.
    public func reconcile(_ state: RecallState, force: Bool = false, now: Date = .now, allowNew: Bool = true) -> MemoryKnowledge {
        let stamp = Self.inputStamp(for: state)
        var result = state.memoryKnowledge
        let outdated = result.organizationVersion != Self.organizationVersion
        if !force, !outdated, let storedStamp = result.ledgerInputStamp, !storedStamp.isEmpty, storedStamp == stamp {
            var didExpire = false
            for i in result.claims.indices {
                if let until = result.claims[i].validUntil, until <= now, result.claims[i].state != .expired {
                    result.claims[i].state = .expired
                    didExpire = true
                }
            }
            if didExpire {
                result.dependencies = dependencies(in: state, claims: result.claims)
            }
            return result
        }
        let daily = DailyKnowledgeEngine()
        var safe = state.correctedForAnalysis()
        safe.captures.removeAll { state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }
        let sources = Dictionary(uniqueKeysWithValues: safe.captures.map { ($0.id, $0) })
        let originals = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0.createdAt) })
        let correctionsByCapture = Self.groupCorrectionsByCaptureID(state.matterCorrections)
        let versions = Dictionary(uniqueKeysWithValues: safe.captures.map {
            ($0.id.uuidString, Self.version(of: $0, matchingCorrections: correctionsByCapture[$0.id] ?? []))
        })
        // A new or regenerated structured daily review changes what the ledger derives without touching any screenshot.
        let dailyFingerprint = daily.fingerprint(in: safe)
        let changed = outdated || versions != result.sourceVersions || dailyFingerprint != result.dailyFingerprint
        result.claims = result.claims.compactMap { old in
            var claim = old
            claim.evidence.removeAll { evidence in
                sources[evidence.captureID] == nil || versions[evidence.captureID.uuidString] != evidence.sourceVersion
            }
            guard !claim.evidence.isEmpty else { return nil }
            if let until = claim.validUntil, until <= now { claim.state = .expired }
            return claim
        }
        guard force || (allowNew && state.memoryKnowledgeSettings.automaticOrganization && changed) else {
            result.entities = result.entities.compactMap { old in
                var entity = old
                entity.sourceIDs.removeAll { sources[$0] == nil }
                return entity.sourceIDs.isEmpty ? nil : entity
            }
            result.dependencies = dependencies(in: state, claims: result.claims)
            if !changed { result.ledgerInputStamp = stamp }
            return result
        }
        var candidates: [MemoryClaim] = []
        let hasAppliedFeedback = state.summaryFeedback.contains { $0.state == .applied }
        func proof(_ record: CaptureRecord, quote: String, ordinal: Int, speaker: String, eventAt: Date? = nil) -> MemoryEvidence {
            let recorded = originals[record.id] ?? record.createdAt
            let correctedID = hasAppliedFeedback ? SummaryFeedbackLearning.correctionID(for: record.id, quote: quote, in: state) : nil
            return MemoryEvidence(captureID: record.id, fragment: ordinal, quote: quote, speaker: speaker,
                sourceVersion: versions[record.id.uuidString] ?? "", recordedAt: recorded, eventAt: eventAt,
                sourceApp: record.sourceAppName, sourceBundle: record.sourceBundleIdentifier,
                correctedBy: correctedID)
        }
        func claim(key: String, subject: String, title: String, content: String, kind: MemoryClaimKind,
                   scope: MemoryScope = .global, scopeID: String? = nil, evidence: [MemoryEvidence],
                   status: WorkEpisodeStatus? = nil, resultStatus: WorkEpisodeStatus? = nil,
                   nextAction: String? = nil, headline: String? = nil, explicit: Bool = false) -> MemoryClaim {
            let first = evidence.map(\.recordedAt).min() ?? now
            let identifier = Self.id(key)
            return MemoryClaim(id: identifier, key: identifier.uuidString, subjectID: subject, title: title, content: content, kind: kind,
                state: .active, scope: scope, scopeID: scopeID, evidence: evidence, dependencies: [], supersedes: [],
                status: status, resultStatus: resultStatus, nextAction: nextAction, headline: headline, validFrom: first,
                validUntil: nil, updatedAt: evidence.map(\.recordedAt).max() ?? now, explicit: explicit)
        }
        var factAccum: [UUID: UnderstoodFact] = [:]
        var collidedFactIDs = Set<UUID>()
        for capture in safe.captures {
            guard let und = capture.understanding else { continue }
            for fact in und.facts {
                let eid = fact.eventID
                if factAccum[eid] != nil {
                    factAccum[eid]!.evidence.append(contentsOf: fact.evidence)
                    collidedFactIDs.insert(eid)
                } else {
                    factAccum[eid] = fact
                }
            }
        }
        for eid in collidedFactIDs {
            if var merged = factAccum[eid] {
                merged.evidence = Array(Set(merged.evidence)).sorted {
                    $0.blockID == $1.blockID ? $0.quote < $1.quote : $0.blockID < $1.blockID
                }
                factAccum[eid] = merged
            }
        }
        let understoodFacts = factAccum
        let calendar = Calendar.current
        let structuredDays = daily.structuredDays(in: safe, calendar: calendar)
        let files = MatterMemoryEngine().sourceFiles(in: safe, calendar: calendar, alreadyCorrected: true)
        let references = MatterMemoryEngine().sourceReferences(in: safe, calendar: calendar, alreadyCorrected: true)
        let oldAliasesByEntityID = Dictionary(result.entities.map { ($0.id, $0.aliases) }, uniquingKeysWith: { first, _ in first })
        let contextEntities = (files + references).map { file in
            MemoryEntity(id: file.id, name: file.title, aliases: oldAliasesByEntityID[file.id] ?? [], kind: "topic", sourceIDs: file.evidenceIDs)
        } + result.entities.filter { $0.id.hasPrefix("context:") }
        var namedContexts: [String: (name: String, sources: Set<UUID>)] = [:]
        func rememberContext(_ target: (id: String, name: String)?, sourceID: UUID) {
            guard let target, target.id.hasPrefix("context:") else { return }
            var value = namedContexts[target.id] ?? (target.name, Set<UUID>())
            value.sources.insert(sourceID); namedContexts[target.id] = value
        }
        var topicCompletionsByTopic: [String: [MatterCorrection]] = [:]
        var completedSourceCorrectionByCapture: [UUID: MatterCorrection] = [:]
        for corr in state.matterCorrections {
            if corr.isTopicCompletion {
                let canon = state.canonicalTopicID(corr.topicID ?? "")
                topicCompletionsByTopic[canon, default: []].append(corr)
            } else if corr.kind == .completed {
                for id in corr.evidenceIDs {
                    completedSourceCorrectionByCapture[id] = corr
                }
            }
        }
        for file in files {
            let fileEvidenceSet = Set(file.evidenceIDs)
            let topicCompletions = topicCompletionsByTopic[file.id] ?? []
            for event in file.events {
                let isLatestCompleted = event.id == file.latest.id && event.status == .completed
                let evidence = event.evidenceIDs.compactMap { sourceID -> MemoryEvidence? in
                    guard let source = sources[sourceID] else { return nil }
                    if isLatestCompleted,
                       let correction = topicCompletions.last(where: {
                           $0.evidenceIDs.contains(sourceID)
                               && fileEvidenceSet.isSubset(of: Set($0.evidenceIDs))
                               && event.recordedAt <= $0.createdAt
                       }) {
                        var evidence = proof(source, quote: "用户已标记完成：" + correction.text, ordinal: event.sequence, speaker: "用户更正", eventAt: event.eventAt)
                        evidence.correctedBy = correction.id
                        return evidence
                    }
                    if !event.quotes.isEmpty {
                        let quote = event.quotes.first { source.ocrText.contains($0) } ?? event.quotes[0]
                        return proof(source, quote: quote, ordinal: event.sequence, speaker: "每日回顾（本人事项）", eventAt: event.eventAt)
                    }
                    if structuredDays.contains(calendar.startOfDay(for: event.date)) {
                        return proof(source, quote: event.detail, ordinal: event.sequence, speaker: "每日回顾（本人事项）", eventAt: event.eventAt)
                    }
                    if let fact = understoodFacts[event.id],
                       let quoted = fact.evidence.first(where: { $0.blockID.hasPrefix(sourceID.uuidString) }) {
                        return proof(source, quote: quoted.quote, ordinal: event.sequence,
                            speaker: "本人陈述，非独立验证", eventAt: event.eventAt)
                    }
                    let ordinal = RecordedText.segments(in: source).first { $0.text == event.detail }?.ordinal ?? event.sequence
                    var evidence = proof(source, quote: event.detail, ordinal: ordinal, speaker: "自己", eventAt: event.eventAt)
                    if let correction = completedSourceCorrectionByCapture[sourceID] {
                        evidence.correctedBy = correction.id
                        evidence.speaker = "用户更正"
                        evidence.quote = correction.text.isEmpty ? "用户已标记完成" : correction.text
                    }
                    return evidence
                }
                let key = "event:" + file.id + ":" + event.id.uuidString
                candidates.append(claim(key: key, subject: file.id, title: file.title, content: event.detail,
                    kind: .event, scope: .project, scopeID: file.id, evidence: evidence,
                    status: event.status, resultStatus: event.resultStatus, nextAction: event.nextAction, headline: event.headline))
            }
        }
        for file in references {
            for event in file.events {
                let evidence = event.evidenceIDs.compactMap { id -> MemoryEvidence? in
                    guard let source = sources[id] else { return nil }
                    if !event.quotes.isEmpty {
                        let quote = event.quotes.first { source.ocrText.contains($0) } ?? event.quotes[0]
                        return proof(source, quote: quote, ordinal: event.sequence, speaker: "每日回顾（资料，非本人事项）", eventAt: nil)
                    }
                    if structuredDays.contains(calendar.startOfDay(for: event.date)) {
                        return proof(source, quote: event.detail, ordinal: event.sequence, speaker: "每日回顾（资料，非本人事项）", eventAt: nil)
                    }
                    if let fact = understoodFacts[event.id],
                       let quoted = fact.evidence.first(where: { $0.blockID.hasPrefix(id.uuidString) }) {
                        return proof(source, quote: quoted.quote, ordinal: event.sequence,
                            speaker: fact.speaker == .other ? "对方陈述" : "角色未知", eventAt: nil)
                    }
                    guard source.ocrText.contains(event.detail) else { return nil }
                    return proof(source, quote: event.detail, ordinal: event.sequence,
                        speaker: "保存的内容，非本人行动结论", eventAt: event.eventAt)
                }
                candidates.append(claim(key: "reference:" + file.id + ":" + event.id.uuidString,
                    subject: file.id, title: file.title, content: event.detail, kind: .reference,
                    evidence: evidence, status: .explored))
            }
        }
        let cueKinds: [(MemoryClaimKind, [String])] = [
            (.preference, ["我喜欢", "我更喜欢", "我不喜欢", "我不再喜欢", "我一直喜欢", "我长期偏好", "我偏好"]),
            (.goal, ["我的目标", "长期目标", "我要成为"]),
            (.constraint, ["我不能", "我的限制", "我要求"]),
            (.habit, ["我通常", "我习惯", "我每天", "我每周"]),
            (.workflow, ["我以后", "我下次", "老规矩"])
        ]
        for source in safe.captures.sorted(by: { $0.createdAt < $1.createdAt }) {
            if let directive = source.memoryDirective {
                let (scope, scopeID) = MemoryPersonalization.effectiveScopeID(directive, entities: contextEntities)
                rememberContext(MemoryPersonalization.namedContext(directive.content), sourceID: source.id)
                let key = "personal:\(scope.rawValue):\(scopeID ?? ""):\(directive.key):\(source.id.uuidString)"
                candidates.append(claim(key: key, subject: "user", title: directive.content, content: directive.content,
                    kind: directive.kind, scope: scope, scopeID: scopeID,
                    evidence: [proof(source, quote: directive.content, ordinal: 0, speaker: "本人明确要求")], explicit: true))
                candidates[candidates.count - 1].validUntil = directive.validUntil
                if let name = MemoryDirective.personName(in: directive.content) { candidates[candidates.count - 1].subjectID = "person:" + MemoryDirective.normalized(name) }
                else if directive.kind == .person { candidates[candidates.count - 1].subjectID = "person-record:" + source.id.uuidString }
                continue
            }
            guard !structuredDays.contains(calendar.startOfDay(for: source.createdAt)) else { continue }
            for hit in Self.cachedPersonalCueHits(in: source, cueKinds: cueKinds) {
                let target = MemoryPersonalization.context(hit.text, entities: contextEntities)
                rememberContext(target, sourceID: source.id)
                let scope = target == nil ? MemoryPersonalization.inferredScope(hit.text) : .project
                let key = "personal:observed:\(scope.rawValue):\(target?.id ?? ""):\(hit.kind.rawValue):\(MemoryDirective.normalized(hit.text))"
                candidates.append(claim(key: key, subject: "user", title: hit.text, content: hit.text, kind: hit.kind,
                    scope: scope, scopeID: target?.id,
                    evidence: [proof(source, quote: hit.text, ordinal: hit.ordinal, speaker: "自己")]))
                if let name = hit.personName { candidates[candidates.count - 1].subjectID = "person:" + MemoryDirective.normalized(name) }
            }
        }
        if !structuredDays.isEmpty { candidates += daily.personalClaims(in: safe, now: now) }
        let oldClaimsByID = Dictionary(result.claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let retractedClaims = result.claims.filter { $0.state == .retracted }
        // Repeated observations are one assertion with more sources, never independent confirmations.
        let grouped = Dictionary(grouping: candidates, by: \.key)
        var merged: [MemoryClaim] = grouped.values.compactMap { values in
            guard var first = values.first else { return nil }
            var seen: Set<String> = []
            first.evidence = values.flatMap(\.evidence).filter { seen.insert($0.captureID.uuidString + ":" + String($0.fragment)).inserted }
            first.updatedAt = first.evidence.map(\.recordedAt).max() ?? first.updatedAt
            first.validFrom = first.evidence.map(\.recordedAt).min() ?? first.validFrom
            if first.kind.isPersonal && !first.explicit {
                // Repeated captures in one day do not provide long-term corroboration.
                let days = Set(first.evidence.map { calendar.startOfDay(for: $0.recordedAt) })
                let contexts = Set(first.evidence.compactMap { evidence -> String? in
                    guard let source = sources[evidence.captureID], let title = source.windowTitle, !title.isEmpty else { return nil }
                    return (source.sourceBundleIdentifier ?? "") + ":" + title
                })
                let handwritten = first.evidence.contains { sources[$0.captureID]?.textOrigin == .userInput }
                let spoken = handwritten || first.evidence.contains { evidence in
                    ["自己", "用户更正", "本人明确要求", "本人明确承诺", "每日回顾（本人表述）", "每日回顾（本人事项）"].contains(evidence.speaker)
                        || evidence.speaker.contains("本人")
                }
                let text = ([first.content] + first.evidence.map(\.quote)).joined(separator: "\n")
                let durable = MemoryPersonalization.durableCue(text)
                let active = handwritten || (days.count >= 2 && contexts.count >= 2) || (durable && spoken && days.count >= 1 && contexts.count >= 1)
                first.state = active ? .active : .tentative
                first.validUntil = calendar.date(byAdding: .day, value: first.kind == .goal ? 30 : 180, to: first.updatedAt)
            }
            if let until = first.validUntil, until <= now { first.state = .expired }
            let old = oldClaimsByID[first.id] ?? retractedClaims.first {
                $0.kind == first.kind && $0.content == first.content && !Set($0.sourceIDs).isDisjoint(with: first.sourceIDs)
            }
            if let old, old.state == .retracted || (first.explicit && old.state == .expired) {
                first.state = old.state; first.validUntil = old.validUntil
            }
            return first
        }
        // Only a newer explicit instruction in the same scope replaces an old instruction.
        let directives = Dictionary(grouping: safe.captures.filter { $0.memoryDirective != nil }) { source in
            let d = source.memoryDirective!
            let (scope, scopeID) = MemoryPersonalization.effectiveScopeID(d, entities: contextEntities)
            return "\(scope.rawValue):\(scopeID ?? ""):\(d.key)"
        }
        for records in directives.values {
            guard let latest = records.max(by: { $0.createdAt < $1.createdAt }) else { continue }
            guard latest.memoryDirective?.replacesPrevious == true else { continue }
            let olderIDs = Set(records.filter { $0.id != latest.id }.map(\.id))
            let oldClaims = merged.filter { !$0.sourceIDs.allSatisfy({ !olderIDs.contains($0) }) && !$0.sourceIDs.contains(latest.id) }
            for i in merged.indices where merged[i].explicit {
                if merged[i].sourceIDs.contains(latest.id) { merged[i].supersedes = oldClaims.map(\.id) }
                else if oldClaims.contains(where: { $0.id == merged[i].id }) && merged[i].state == .active { merged[i].state = .superseded }
            }
        }
        // Contradictions are local to the same subject and context. A work preference
        // must never conflict with an unrelated project or life preference.
        let observed = merged.indices.filter { merged[$0].kind == .preference && !merged[$0].explicit && [.active, .tentative].contains(merged[$0].state) }
        for i in observed {
            guard let object = MemoryPersonalization.polarityObject(merged[i].content) else { continue }
            if observed.contains(where: { j in
                j != i && merged[j].scope == merged[i].scope && merged[j].scopeID == merged[i].scopeID
                    && MemoryPersonalization.polarityObject(merged[j].content) == object
                    && MemoryPersonalization.isNegative(merged[j].content) != MemoryPersonalization.isNegative(merged[i].content)
            }) { merged[i].state = .conflicted }
        }
        // A later explicit correction can retire matching observations without
        // suppressing every preference or every fact from the same screenshot.
        for i in merged.indices where !merged[i].explicit && merged[i].kind == .preference {
            guard let object = MemoryPersonalization.polarityObject(merged[i].content),
                  let replacement = merged.first(where: {
                      $0.explicit && $0.usable(at: now) && $0.scope == merged[i].scope && $0.scopeID == merged[i].scopeID
                          && $0.updatedAt >= merged[i].updatedAt && MemoryPersonalization.polarityObject($0.content) == object
                  }) else { continue }
            let retiredID = merged[i].id
            merged[i].state = .superseded
            if let j = merged.firstIndex(where: { $0.id == replacement.id }), !merged[j].supersedes.contains(retiredID) { merged[j].supersedes.append(retiredID) }
        }
        let activeIDs = Set(merged.map(\.id))
        for file in files {
            guard let resultEvent = file.events.last(where: { $0.status == .completed || $0.resultStatus == .completed }),
                  file.events.contains(where: { $0.id != resultEvent.id && $0.status == .blocked }),
                  file.events.contains(where: { $0.id != resultEvent.id && $0.status == .progressed && $0.date <= resultEvent.date }) else { continue }
            let supporting = merged.filter { $0.subjectID == file.id && $0.kind == .event && $0.date <= resultEvent.date }
            var experience = claim(key: "experience:" + file.id, subject: file.id, title: file.title,
                content: supporting.map(\.content).memoryUnique().joined(separator: "\n"), kind: .experience,
                scope: .project, scopeID: file.id, evidence: supporting.flatMap(\.evidence), status: .completed)
            experience.dependencies = supporting.map(\.id).filter(activeIDs.contains)
            merged.append(experience)
        }
        let rebuiltIDs = Set(merged.map(\.id))
        // Keep live-source tombstones so another rebuild cannot bypass a stopped reference.
        merged += result.claims.filter {
            $0.kind == .reference && result.suppressedKeys.contains($0.key) && !rebuiltIDs.contains($0.id)
        }
        result.claims = merged.filter { !$0.evidence.isEmpty }.map { original in
            var claim = original
            if result.suppressedKeys.contains(claim.key) { claim.state = .retracted }
            return claim
        }
            .sorted { $0.date == $1.date ? $0.key < $1.key : $0.date > $1.date }
        let oldEntities = Dictionary(uniqueKeysWithValues: result.entities.map { ($0.id, $0) })
        result.entities = (files + references).map { file in
            MemoryEntity(id: file.id, name: file.title, aliases: oldEntities[file.id]?.aliases ?? [], kind: "topic", sourceIDs: file.evidenceIDs)
        }
        for (id, value) in namedContexts where !result.entities.contains(where: { $0.id == id }) {
            result.entities.append(MemoryEntity(id: id, name: value.name, aliases: oldEntities[id]?.aliases ?? [], kind: "topic", sourceIDs: Array(value.sources).sorted { $0.uuidString < $1.uuidString }))
        }
        let people = Dictionary(grouping: result.claims.filter { $0.kind == .person && !AboutMeCategoryFilter.isLexicon($0) }, by: \.subjectID)
        for (key, items) in people {
            guard let first = items.first,
                  let extractedName = MemoryDirective.personName(in: first.content) ?? (first.title.count <= 16 ? first.title : nil) else { continue }
            result.entities.append(MemoryEntity(id: key, name: extractedName,
                aliases: oldEntities[key]?.aliases ?? [], kind: "person", sourceIDs: items.flatMap(\.sourceIDs).memoryUnique()))
        }
        result.sourceVersions = versions; result.updatedAt = now; result.organizationVersion = Self.organizationVersion
        result.dailyFingerprint = dailyFingerprint
        result.ledgerInputStamp = stamp
        result.dependencies = dependencies(in: state, claims: result.claims)
        return result
    }

    private struct PersonalCueHit: Sendable {
        let text: String
        let ordinal: Int
        let kind: MemoryClaimKind
        let personName: String?
    }

    private struct PersonalCueCacheStore {
        var current: [UInt64: [PersonalCueHit]] = [:]
        var backup: [UInt64: [PersonalCueHit]] = [:]
    }

    private static let personalCueCache = OSAllocatedUnfairLock(initialState: PersonalCueCacheStore())
    private static let personalCueRejectTokens = ["如果", "例如", "比如", "他说", "她说", "文章", "？", "?", "吗"]

    private static func cachedPersonalCueHits(in source: CaptureRecord, cueKinds: [(MemoryClaimKind, [String])]) -> [PersonalCueHit] {
        let gen = source._contentGeneration
        let hit: [PersonalCueHit]? = personalCueCache.withLock { store in
            if let v = store.current[gen] { return v }
            if let v = store.backup[gen] { store.current[gen] = v; return v }
            return nil
        }
        if let hit { return hit }
        var hits: [PersonalCueHit] = []
        for segment in RecordedText.segments(in: source) where segment.speaker == .user {
            if let normalized = source.understanding,
               !normalized.facts.contains(where: { $0.isPersonalEvent && $0.evidence.contains(where: { $0.quote.contains(segment.text) }) }) { continue }
            let text = segment.text
            guard (5...220).contains(text.count), !MemoryPersonalization.isTemporary(text),
                  !personalCueRejectTokens.contains(where: text.contains) else { continue }
            let person = MemoryDirective.personName(in: text)
            let kind: MemoryClaimKind? = person != nil ? .person : cueKinds.first { $0.1.contains(where: text.contains) }?.0
            guard let kind else { continue }
            hits.append(PersonalCueHit(text: text, ordinal: segment.ordinal, kind: kind, personName: person))
        }
        let computedHits = hits
        personalCueCache.withLock { store in
            if store.current.count >= 8_192 {
                store.backup = store.current
                store.current.removeAll(keepingCapacity: true)
            }
            store.current[gen] = computedHits
        }
        return computedHits
    }

    private struct CaptureStampEntry: Sendable {
        let idString: String
        let bytes: [UInt8]
    }

    private struct CaptureStampCacheStore {
        var current: [UInt64: CaptureStampEntry] = [:]
        var backup: [UInt64: CaptureStampEntry] = [:]
    }

    private static let captureStampCache = OSAllocatedUnfairLock(initialState: CaptureStampCacheStore())

    private static func serializedStampEntry(for capture: CaptureRecord) -> CaptureStampEntry {
        let gen = capture._contentGeneration
        let hit: CaptureStampEntry? = captureStampCache.withLock { store in
            if let v = store.current[gen] { return v }
            if let v = store.backup[gen] { store.current[gen] = v; return v }
            return nil
        }
        if let hit { return hit }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(192)
        func appendField(_ text: String) {
            bytes.append(contentsOf: text.utf8)
            bytes.append(0x1F)
        }
        let idStr = capture.id.uuidString
        appendField(idStr)
        appendField(capture.contentHash)
        appendField(String(capture.ocrText.utf8.count))
        appendField(String(capture.createdAt.timeIntervalSince1970))
        appendField(capture.windowTitle ?? "")
        appendField(capture.textOrigin?.rawValue ?? "")
        appendField(capture.sourceBundleIdentifier ?? "")
        appendField(capture.correctedText ?? "")
        appendField(capture.isMemoryEvidenceArchive == true ? "1" : "0")
        if let note = capture.manualMatter {
            appendField(note.title); appendField(note.detail); appendField(note.status.rawValue); appendField(String(note.eventAt.timeIntervalSince1970))
        }
        if let directive = capture.memoryDirective {
            appendField(directive.content); appendField(directive.key); appendField(directive.scope.rawValue); appendField(directive.scopeID ?? "")
        }
        if let understanding = capture.understanding {
            appendField(String(understanding.processorVersion))
            for fact in understanding.facts {
                appendField(fact.id); appendField(fact.subject); appendField(fact.detail); appendField(fact.status.rawValue); appendField(fact.speaker.rawValue)
            }
        }
        for message in capture.sourceMessages ?? [] {
            appendField(message.speaker.rawValue); appendField(String(message.text.utf8.count))
        }
        let entry = CaptureStampEntry(idString: idStr, bytes: bytes)
        captureStampCache.withLock { store in
            if store.current.count >= 8_192 {
                store.backup = store.current
                store.current.removeAll(keepingCapacity: true)
            }
            store.current[gen] = entry
        }
        return entry
    }

    /// Identity of the inputs `reconcile` reads. Hashes the short fields already stored on each capture
    /// (content hash, corrections, understanding facts, daily-review text) and does not re-encode screenshot OCR.
    public static func inputStamp(for state: RecallState) -> String {
        var hasher = SHA256()
        let sep: [UInt8] = [0x1F]
        func feed(_ text: String) {
            var copy = text
            copy.withUTF8 { buf in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(buf))
            }
            sep.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        }
        feed(String(organizationVersion))
        feed(state.memoryKnowledgeSettings.automaticOrganization ? "1" : "0")
        feed(state.privacy.excludedBundleIdentifiers.sorted().joined(separator: "\u{1}"))
        var entries: [CaptureStampEntry] = []
        entries.reserveCapacity(state.captures.count)
        for capture in state.captures {
            entries.append(serializedStampEntry(for: capture))
        }
        entries.sort { $0.idString < $1.idString }
        for entry in entries {
            entry.bytes.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        }
        for correction in state.matterCorrections.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            feed(correction.id.uuidString); feed(correction.kind.rawValue); feed(correction.text)
            feed(correction.topicID ?? "")
            feed(correction.evidenceIDs.map(\.uuidString).joined(separator: ","))
            feed(correction.eventAt.map { String($0.timeIntervalSince1970) } ?? "")
        }
        for entry in state.summaryFeedback.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where entry.state == .applied {
            feed(entry.id.uuidString); feed(entry.text)
            for change in entry.resolution?.corrections ?? [] { feed(change.originalQuote); feed(change.correctedQuote); feed(change.sourceID.uuidString) }
        }
        for summary in state.dailySummaries.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            feed(summary.id.uuidString); feed(String(summary.day.timeIntervalSince1970))
            for item in summary.items {
                feed(item.title); feed(item.detail)
                feed(item.knowledge?.quotes.joined(separator: "\n") ?? "")
                feed(item.knowledge?.topic ?? "")
            }
            for row in summary.ledger {
                feed(row.title); feed(row.detail); feed(row.topic ?? ""); feed(row.quotes.map(\.text).joined(separator: "\n"))
            }
        }
        return RecallHex.encode(hasher.finalize())
    }

    public func dependencies(in state: RecallState, claims: [MemoryClaim]) -> [MemoryDependency] {
        // Source → claim positions, so each output looks up its claims instead of scanning every claim.
        var claimsBySource: [UUID: [Int]] = [:]
        for (index, claim) in claims.enumerated() {
            var seenSources = Set<UUID>()
            for ev in claim.evidence where seenSources.insert(ev.captureID).inserted {
                claimsBySource[ev.captureID, default: []].append(index)
            }
        }
        func link(_ id: UUID, _ kind: String, _ sources: [UUID]) -> MemoryDependency {
            let positions = Set(sources.flatMap { claimsBySource[$0] ?? [] }).sorted()
            return MemoryDependency(outputID: id, kind: kind, sourceIDs: sources, claimIDs: positions.map { claims[$0].id })
        }
        var links: [MemoryDependency] = []
        for summary in state.dailySummaries { links.append(link(summary.id, "daily", summary.sourceCaptureIDs)) }
        for report in state.weeklyReports { links.append(link(report.id, "weekly", Array(report.sourceIDs))) }
        for reminder in state.reminders { links.append(link(reminder.id, "reminder", reminder.sourceCaptureIDs)) }
        for message in state.messages where message.role == .assistant { links.append(link(message.id, "answer", message.citations)) }
        return links
    }

    public func files(in state: RecallState) -> [MatterFile]? {
        guard state.memoryKnowledge.updatedAt != nil,
              state.memoryKnowledge.organizationVersion == Self.organizationVersion else { return nil }
        if let storedStamp = state.memoryKnowledge.ledgerInputStamp {
            guard storedStamp == Self.inputStamp(for: state) else { return nil }
        } else {
            let safe = state.correctedForAnalysis()
            guard state.memoryKnowledge.dailyFingerprint == DailyKnowledgeEngine().fingerprint(in: safe),
                  state.memoryKnowledge.sourceVersions == Dictionary(uniqueKeysWithValues: safe.captures.filter {
                      !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
                  }.map {
                      ($0.id.uuidString, Self.version(of: $0, corrections: state.matterCorrections))
                  }) else { return nil }
        }
        let groups = Dictionary(grouping: state.memoryKnowledge.claims.filter { $0.kind == .event && $0.usable() }, by: \.subjectID)
        var files: [MatterFile] = []
        for (key, claims) in groups {
            var events: [MatterEvent] = []
            for claim in claims {
                let recordedAt = claim.evidence.map(\.recordedAt).min() ?? claim.validFrom
                let eventAt = claim.evidence.compactMap(\.eventAt).min()
                let status: WorkEpisodeStatus = claim.status ?? .explored
                var event = MatterEvent(id: claim.id, title: claim.title, detail: claim.content,
                    recordedAt: recordedAt, eventAt: eventAt, status: status,
                    evidenceIDs: claim.sourceIDs, nextAction: claim.nextAction)
                let restoredQuotes = claim.evidence
                    .filter { $0.speaker != "自己" && $0.speaker != "用户更正" }
                    .map { $0.quote.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0 != claim.content }
                    .memoryUnique()
                if !restoredQuotes.isEmpty {
                    event.quotes = restoredQuotes
                }
                if let headline = claim.headline?.trimmingCharacters(in: .whitespacesAndNewlines), !headline.isEmpty {
                    event.headline = headline
                } else if claim.evidence.contains(where: { $0.speaker.hasPrefix("每日回顾") }) {
                    if let sep = claim.content.firstIndex(of: "：") {
                        let head = String(claim.content[..<sep]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !head.isEmpty { event.headline = head }
                    } else {
                        let trimmed = claim.content.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { event.headline = trimmed }
                    }
                }
                event.resultStatus = claim.resultStatus
                event.sequence = claim.evidence.first?.fragment ?? 0
                events.append(event)
            }
            events.sort { a, b in a.date == b.date ? a.sequence < b.sequence : a.date < b.date }
            if let last = events.last { files.append(MatterFile(id: key, title: last.title, events: events)) }
        }
        files.sort { $0.latest.date > $1.latest.date }
        return files
    }
}

// Stable, order-preserving deduplication shared by the memory pipeline.
extension Array where Element: Hashable {
    func memoryUnique() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
