import Foundation

public enum AboutMeCategoryFilter: String, CaseIterable, Sendable {
    case all
    case arenas
    case lexicon
    case principles

    public var title: String {
        switch self {
        case .all: RecallLocalization.both("全部", "All")
        case .arenas: RecallLocalization.both("我在做什么", "What I work on")
        case .lexicon: RecallLocalization.both("人物与专属术语", "People & terms")
        case .principles: RecallLocalization.both("原则与不要做", "Principles & redlines")
        }
    }

    public func includes(_ claim: MemoryClaim) -> Bool {
        switch self {
        case .all:
            return claim.kind.isPersonal
        case .arenas:
            return claim.kind == .goal
        case .lexicon:
            return claim.kind == .person || Self.isLexicon(claim)
        case .principles:
            return [.constraint, .workflow, .preference, .habit].contains(claim.kind) && !Self.isLexicon(claim)
        }
    }

    public static func badge(for claim: MemoryClaim) -> String {
        if isLexicon(claim) {
            return RecallLocalization.both("专属术语", "Term")
        }
        if claim.kind == .person {
            return RecallLocalization.both("人物关系", "Person")
        }
        switch claim.kind {
        case .goal:
            return RecallLocalization.both("我在做什么", "What I work on")
        case .constraint, .workflow, .habit, .preference:
            return RecallLocalization.both("原则与不要做", "Principles & redlines")
        default:
            return RecallLocalization.both("原则与不要做", "Principles & redlines")
        }
    }

    public static func isLexicon(_ claim: MemoryClaim) -> Bool {
        claim.key.contains("lexicon:") || isLexiconText(claim.content)
    }

    public static func isLexiconText(_ text: String) -> Bool {
        ["指的是", "简称", "代号", "在我的记录里", "常说的", "缩写是", "全称是", "术语"].contains(where: text.contains)
            || text.range(of: #"^[「“"']?[A-Za-z0-9_-]{2,20}[」”"']?\s*(?:指|代表|是)"#, options: .regularExpression) != nil
    }
}

/// Extracts bidirectional synonym pairs (acronyms/terms ↔ full names, person names ↔ aliases)
/// from user-enabled "关于我" entries for local search recall and read-only daily review topic unification.
public enum AboutMeLexicon {
    public struct Pair: Hashable, Sendable {
        public var alias: String
        public var expansion: String
        public var coreExpansion: String
        public var claimID: UUID?
    }

    public static func activePairs(in state: RecallState, now: Date = .now) -> [Pair] {
        guard state.memoryKnowledgeSettings.referencesEnabled else { return [] }
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = state.privacy.excludedBundleIdentifiers
        let allowed = Set(state.captures.lazy.filter {
            !invalid.contains($0.id) && !excluded.contains($0.sourceBundleIdentifier ?? "")
        }.map(\.id))

        var pairs: [Pair] = []
        for claim in state.memoryKnowledge.claims where claim.kind.isPersonal && claim.usable(at: now)
            && state.memoryKnowledgeSettings.references(claim)
            && !claim.sourceIDs.isEmpty && Set(claim.sourceIDs).isSubset(of: allowed)
            && AboutMeCategoryFilter.isLexicon(claim) {
            if let parsed = parseTermPair(from: claim.content, claimID: claim.id) {
                pairs.append(parsed)
            }
        }
        for entity in state.memoryKnowledge.entities where entity.kind == "person" && !entity.aliases.isEmpty
            && !entity.sourceIDs.isEmpty && Set(entity.sourceIDs).isSubset(of: allowed) {
            let cleanName = entity.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...24).contains(cleanName.count) else { continue }
            for rawAlias in entity.aliases {
                let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (2...24).contains(alias.count), alias.caseInsensitiveCompare(cleanName) != .orderedSame else { continue }
                pairs.append(Pair(alias: alias, expansion: cleanName, coreExpansion: cleanName, claimID: nil))
            }
        }
        return pairs.memoryUnique()
    }

    public static func parseTermPair(from raw: String, claimID: UUID? = nil) -> Pair? {
        let patterns = [
            #"(?:在我的记录里[，,：:\s]*|我们(?:内部|团队|平时)?(?:常)?说的\s*)?[「“"'《\[]?([A-Za-z0-9_\-\p{Han}]{2,24})[」”"'》\]]?\s*(?:指的是|简称|代号是|代号为|代号|缩写是|全称是|代表|即|refers\s+to|stands\s+for|means)\s*[：:\s]*[「“"']?([^。；;！!\n」”"']{2,60})"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let lhsRange = Range(match.range(at: 1), in: raw),
                  let rhsRange = Range(match.range(at: 2), in: raw) else { continue }
            var alias = String(raw[lhsRange]).trimmingCharacters(in: CharacterSet(charactersIn: " 「」“”\"'：:，,"))
            for prefix in ["在我的记录里", "我的记录里", "我们常说的", "常说的", "内部说的"] where alias.hasPrefix(prefix) {
                alias.removeFirst(prefix.count)
                alias = alias.trimmingCharacters(in: CharacterSet(charactersIn: " 「」“”\"'：:，,"))
            }
            let expansion = String(raw[rhsRange]).trimmingCharacters(in: CharacterSet(charactersIn: " 「」“”\"'：:，,。；;"))
            guard (2...24).contains(alias.count), (2...60).contains(expansion.count),
                  alias.caseInsensitiveCompare(expansion) != .orderedSame else { continue }
            var core = expansion
            for suffix in ["改造项目", "重构项目", "建设项目", "升级项目", "专项", "项目", "工程"] where core.count > suffix.count + 2 && core.hasSuffix(suffix) {
                core.removeLast(suffix.count)
                break
            }
            return Pair(alias: alias, expansion: expansion, coreExpansion: core, claimID: claimID)
        }
        return nil
    }

    public static func expandedSearchTerms(for query: String, baseTerms: [String], in state: RecallState, now: Date = .now) -> [String] {
        var result = baseTerms
        let pairs = activePairs(in: state, now: now)
        guard !pairs.isEmpty else { return result }
        let probes = ([query.trimmingCharacters(in: .whitespacesAndNewlines)] + baseTerms).filter { $0.count >= 2 }
        for pair in pairs {
            let hitsAlias = probes.contains { $0.localizedCaseInsensitiveContains(pair.alias) }
            let hitsExpansion = probes.contains { probe in
                probe.localizedCaseInsensitiveContains(pair.expansion)
                    || (pair.coreExpansion.count >= 3 && probe.localizedCaseInsensitiveContains(pair.coreExpansion))
                    || (probe.count >= 3 && pair.expansion.localizedCaseInsensitiveContains(probe))
            }
            if hitsAlias {
                result.append(pair.expansion)
                if pair.coreExpansion != pair.expansion { result.append(pair.coreExpansion) }
            }
            if hitsExpansion {
                result.append(pair.alias)
            }
        }
        return result.memoryUnique()
    }

    /// Compact read-only glossary & person context for daily review topic unification.
    public static func dailyReviewGlossaryContext(in state: RecallState, now: Date = .now) -> String {
        guard state.memoryKnowledgeSettings.referencesEnabled else { return "" }
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = state.privacy.excludedBundleIdentifiers
        let allowed = Set(state.captures.lazy.filter {
            !invalid.contains($0.id) && !excluded.contains($0.sourceBundleIdentifier ?? "")
        }.map(\.id))
        let items = state.memoryKnowledge.claims.filter { claim in
            claim.explicit && claim.usable(at: now) && state.memoryKnowledgeSettings.references(claim)
                && (claim.kind == .person || AboutMeCategoryFilter.isLexicon(claim))
                && !claim.sourceIDs.isEmpty && Set(claim.sourceIDs).isSubset(of: allowed)
        }.sorted { $0.updatedAt > $1.updatedAt }
        guard !items.isEmpty else { return "" }
        var lines: [String] = []
        var total = 0
        for item in items.prefix(12) {
            let line = PrivacyEngine().redact(item.content)
            guard !line.isEmpty, total + line.count <= 800 else { continue }
            lines.append(line)
            total += line.count
        }
        return lines.joined(separator: "；")
    }
}

public struct AboutMeArena: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var activeDays: Int
    public var eventCount: Int
    public var status: WorkEpisodeStatus
    public var latestDetail: String
    public var latestDate: Date
    public var isRecent14Days: Bool
    public var evidenceIDs: [UUID]
}

public struct AboutMeStalledTopic: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var daysIdle: Int
    public var isBlocked: Bool
    public var latestDetail: String
    public var evidenceIDs: [UUID]
}

public struct AboutMeRhythm: Hashable, Sendable {
    public var peakWindowLabel: String?
    public var activeDays30d: Int
    public var completedTopics30d: Int
    public var reviewedDays30d: Int

    public init(peakWindowLabel: String? = nil, activeDays30d: Int = 0, completedTopics30d: Int = 0, reviewedDays30d: Int = 0) {
        self.peakWindowLabel = peakWindowLabel
        self.activeDays30d = activeDays30d
        self.completedTopics30d = completedTopics30d
        self.reviewedDays30d = reviewedDays30d
    }
}

public struct ContextualPersonaPattern: Identifiable, Hashable, Sendable {
    public var id: String
    public var dimension: PersonaDimension
    public var value: String
    public var habitTitle: String
    public var scene: String?
    public var responseGuidance: String?
    public var observationDays: Int
    public var isConfirmed: Bool
    public var isKeptExplicitly: Bool
    public var latestDay: Date
    public var sampleQuote: String
    public var observationIDs: [UUID]
    public var sourceSummaryID: UUID
}

public struct AboutMeCandidate: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var badge: String
    public var kind: MemoryClaimKind
    public var scope: MemoryScope
    public var scopeID: String?
    public var title: String
    public var directiveContent: String
    public var supportLabel: String
    public var effectLine: String?
    public var evidenceQuote: String
    public var sourceIDs: [UUID]
    public var observationIDs: [UUID]
    public var signalID: UUID?

    public init(
        key: String,
        badge: String,
        kind: MemoryClaimKind,
        scope: MemoryScope = .global,
        scopeID: String? = nil,
        title: String,
        directiveContent: String,
        supportLabel: String,
        effectLine: String? = nil,
        evidenceQuote: String,
        sourceIDs: [UUID] = [],
        observationIDs: [UUID] = [],
        signalID: UUID? = nil
    ) {
        self.key = key
        self.badge = badge
        self.kind = kind
        self.scope = scope
        self.scopeID = scopeID
        self.title = title
        self.directiveContent = directiveContent
        self.supportLabel = supportLabel
        self.effectLine = effectLine
        self.evidenceQuote = evidenceQuote
        self.sourceIDs = sourceIDs
        self.observationIDs = observationIDs
        self.signalID = signalID
    }
}

public struct AboutMePlaybook: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var topicID: String?
    public var sourceIDs: [UUID]
}

public struct AboutMePortrait: Sendable {
    public var narrative: String? = nil
    public var narrativeSourceBasis: String = ""
    public var arenas: [AboutMeArena] = []
    public var rhythm: AboutMeRhythm = AboutMeRhythm()
    public var stalledTopics: [AboutMeStalledTopic] = []
    public var candidates: [AboutMeCandidate]

    public var hasAnyContent: Bool {
        !candidates.isEmpty
    }

    public init(candidates: [AboutMeCandidate] = []) {
        self.candidates = candidates
    }
}

public enum AboutMePortraitEngine {
    /// Fast, O(personal claims + feedback rules) candidate projection for "关于我".
    /// Does not scan 30-day matter files, stitch top-3 tickets into fake goals, or surface 14-dimension traits.
    public static func build(
        in state: RecallState,
        files precomputedFiles: [MatterFile]? = nil,
        excludingKinds: Set<String> = [],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> AboutMePortrait {
        let invalidIDs = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excludedBundles = state.privacy.excludedBundleIdentifiers
        let allowedIDs = Set(state.captures.lazy.filter {
            !invalidIDs.contains($0.id) && !excludedBundles.contains($0.sourceBundleIdentifier ?? "")
        }.map(\.id))

        let activePersonalClaims = state.memoryKnowledge.claims.filter {
            $0.kind.isPersonal && $0.scope != .conversation && $0.usable(at: now)
                && !$0.sourceIDs.isEmpty && Set($0.sourceIDs).isSubset(of: allowedIDs)
        }

        let candidates = buildCandidates(
            in: state,
            activePersonalClaims: activePersonalClaims,
            excludingKinds: excludingKinds,
            allowedIDs: allowedIDs,
            now: now,
            calendar: calendar
        )
        return AboutMePortrait(candidates: candidates)
    }

    private static func buildCandidates(
        in state: RecallState,
        activePersonalClaims: [MemoryClaim],
        excludingKinds: Set<String>,
        allowedIDs: Set<UUID>,
        now: Date,
        calendar: Calendar
    ) -> [AboutMeCandidate] {
        let dismissedKeys = Set(state.personaProfileSettings.dismissedDiscoveryKeys)
        let suppressedKeys = Set(state.memoryKnowledge.suppressedKeys)
        let existingTexts = activePersonalClaims.map(\.content)
        let currentStylePrefs = state.memoryKnowledgeSettings.effectiveResponsePreferences
        var candidates: [AboutMeCandidate] = []

        func appendIfNovel(_ item: AboutMeCandidate) {
            guard candidates.count < 4, !excludingKinds.contains(item.kind.rawValue), !dismissedKeys.contains(item.key) else { return }
            let cleaned = AboutMeStatementNormalizer.cleanUserStatement(item.directiveContent)
            guard !cleaned.isEmpty else { return }
            // Skip if already covered by structured ResponseStylePreferences
            if item.scope == .global,
               let absorbed = currentStylePrefs.absorbingPureStyleInput(cleaned),
               absorbed == currentStylePrefs {
                return
            }
            // Skip if near-duplicate of an active saved claim or an earlier candidate
            guard !existingTexts.contains(where: { AboutMeStatementNormalizer.areNearDuplicates($0, cleaned) }),
                  !candidates.contains(where: { AboutMeStatementNormalizer.areNearDuplicates($0.directiveContent, cleaned) }) else {
                return
            }
            var sanitized = item
            sanitized.title = AboutMeStatementNormalizer.cleanUserStatement(item.title)
            sanitized.directiveContent = cleaned
            candidates.append(sanitized)
        }

        // 1. Vetted personal claims extracted from structured Daily Reviews (never raw single-screenshot OCR guesses)
        let reviewTentativeClaims = state.memoryKnowledge.claims.filter { claim in
            guard !excludingKinds.contains(claim.kind.rawValue), claim.kind.isPersonal,
                  !claim.explicit,
                  claim.state == .tentative,
                  claim.scope != .conversation,
                  claim.validUntil == nil || claim.validUntil! > now,
                  !suppressedKeys.contains(claim.key),
                  !claim.sourceIDs.isEmpty,
                  Set(claim.sourceIDs).isSubset(of: allowedIDs),
                  claim.evidence.contains(where: { $0.speaker == "每日回顾（本人表述）" }) else {
                return false
            }
            let dailyKind: DailyItemKind = claim.kind == .person ? .person : (claim.kind == .constraint ? .agreement : .preference)
            return AboutMeStatementNormalizer.qualifiesAsPersonalBackground(
                title: claim.title,
                detail: claim.content,
                quotes: claim.evidence.map(\.quote),
                kind: dailyKind,
                topic: nil
            )
        }.sorted { $0.updatedAt > $1.updatedAt }

        for claim in reviewTentativeClaims {
            if candidates.count == 4 { return candidates }
            let quote = claim.evidence.first?.quote ?? claim.content
            let days = max(1, Set(claim.evidence.map { calendar.startOfDay(for: $0.recordedAt) }).count)
            appendIfNovel(AboutMeCandidate(
                key: "daily-candidate:" + claim.id.uuidString,
                badge: AboutMeCategoryFilter.badge(for: claim),
                kind: claim.kind,
                scope: claim.scope,
                scopeID: claim.scopeID,
                title: claim.content,
                directiveContent: claim.content,
                supportLabel: RecallLocalization.both(
                    days > 1 ? "来自 \(days) 天每日回顾提炼" : "来自每日回顾提炼",
                    days > 1 ? "Extracted across \(days) daily reviews" : "Extracted from daily review"
                ),
                effectLine: RecallLocalization.both(
                    "确认记住后，后续相关提问与回顾会参考这条背景。",
                    "Once remembered, future relevant answers and reviews will use this context."
                ),
                evidenceQuote: String(quote.prefix(140)),
                sourceIDs: claim.sourceIDs
            ))
        }

        // 2. Explicit taste learned from user's own Summary Feedback corrections
        let appliedFeedbackRules = state.summaryFeedback
            .filter { $0.state == .applied && state.summaryFeedbackSettings.useLearnedRules }
            .flatMap { item -> [(rule: SummaryLearnedRule, note: String, sources: [UUID])] in
                let disabled = Set(item.disabledRuleIDs)
                let rules = (item.resolution?.rules ?? []).filter { !disabled.contains($0.id) }
                let sources = item.target.items.flatMap(\.sourceIDs)
                return rules.map { (rule: $0, note: item.text, sources: sources) }
            }
            .filter { !$0.sources.isEmpty && Set($0.sources).isSubset(of: allowedIDs) }

        var seenRuleKinds: Set<SummaryRuleKind> = []
        for entry in appliedFeedbackRules where seenRuleKinds.insert(entry.rule.kind).inserted {
            let instruction = entry.rule.kind.instruction
            let directiveText = RecallLocalization.both("以后整理和回答时：\(instruction)", "In future reviews and answers: \(instruction)")
            let key = "feedback-rule:" + entry.rule.kind.rawValue
            appendIfNovel(AboutMeCandidate(
                key: key,
                badge: RecallLocalization.both("原则与不要做", "Principles & redlines"),
                kind: .preference,
                scope: .global,
                title: instruction,
                directiveContent: directiveText,
                supportLabel: RecallLocalization.both("提炼自你的回顾纠偏反馈", "Learned from your review corrections"),
                effectLine: RecallLocalization.both(
                    "确认记住后，后续整理和回答都会按这条要求处理。",
                    "Once remembered, future reviews and answers will follow this."
                ),
                evidenceQuote: String((entry.note.isEmpty ? entry.rule.quote : entry.note).prefix(140)),
                sourceIDs: Array(Set(entry.sources))
            ))
        }

        // 3. Reusable principles / environment gotchas distilled from Thinking history (same strict gatekeeper)
        if candidates.count == 4 { return candidates }
        let principleSignals = ThinkingDigest.selection(in: state, principles: true, now: now, calendar: calendar)
        for signal in principleSignals {
            let raw = signal.suggestedPrinciple ?? signal.evidence.first?.quote ?? ""
            let cleaned = AboutMeStatementNormalizer.cleanUserStatement(raw)
            guard !signal.sourceIDs.isEmpty,
                  Set(signal.sourceIDs).isSubset(of: allowedIDs),
                  AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(cleaned, topic: signal.topicLabels.first) else {
                continue
            }
            let quote = signal.evidence.first?.quote ?? cleaned
            appendIfNovel(AboutMeCandidate(
                key: "cognition-principle:" + signal.subjectKey,
                badge: RecallLocalization.both("原则与不要做", "Principles & redlines"),
                kind: signal.suggestedPrincipleKind ?? .constraint,
                scope: .global,
                title: cleaned,
                directiveContent: cleaned,
                supportLabel: RecallLocalization.both("来自过去的思考记录", "From thinking history"),
                effectLine: RecallLocalization.both(
                    "确认记住后，后续相关提问与回顾会参考这条原则。",
                    "Once remembered, future relevant answers and reviews will use this rule."
                ),
                evidenceQuote: String(quote.prefix(140)),
                sourceIDs: signal.sourceIDs,
                signalID: signal.id
            ))
        }

        return Array(candidates.prefix(4))
    }
}
