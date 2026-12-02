import Foundation

public enum AboutMeCategoryFilter: String, CaseIterable, Sendable {
    case all
    case arenas
    case principles
    case preferences
    case lexicon

    public var title: String {
        switch self {
        case .all: RecallLocalization.both("全部", "All")
        case .arenas: RecallLocalization.both("角色与主线", "Role & focus")
        case .principles: RecallLocalization.both("原则与约定", "Principles & rules")
        case .preferences: RecallLocalization.both("偏好与习惯", "Preferences & habits")
        case .lexicon: RecallLocalization.both("人物与语境", "People & terms")
        }
    }

    public func includes(_ claim: MemoryClaim) -> Bool {
        switch self {
        case .all:
            return claim.kind.isPersonal
        case .arenas:
            return claim.kind == .goal
        case .principles:
            return [.constraint, .workflow].contains(claim.kind) && !Self.isLexicon(claim)
        case .preferences:
            return [.preference, .habit].contains(claim.kind) && !Self.isLexicon(claim)
        case .lexicon:
            return claim.kind == .person || Self.isLexicon(claim)
        }
    }

    public static func badge(for claim: MemoryClaim) -> String {
        if claim.kind == .person || isLexicon(claim) {
            return RecallLocalization.both("人物与语境", "People & terms")
        }
        switch claim.kind {
        case .goal:
            return RecallLocalization.both("角色与主线", "Role & focus")
        case .constraint, .workflow:
            return RecallLocalization.both("原则与约定", "Principles & rules")
        case .habit:
            return RecallLocalization.both("做事习惯", "Work habit")
        default:
            return RecallLocalization.both("表达与偏好", "Preference")
        }
    }

    public static func isLexicon(_ claim: MemoryClaim) -> Bool {
        claim.key.contains("lexicon:")
            || ["指的是", "简称", "代号", "在我的记录里", "常说的"].contains(where: claim.content.contains)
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

    public var suggestedQuestion: String {
        RecallLocalization.both(
            "结合我之前的记录，帮我梳理下「\(title)」目前停在哪一步，并给一个最小可推进的下一步建议。",
            "Based on my records, summarize where “\(title)” stands and suggest the smallest next step to unblock it."
        )
    }
}

public struct AboutMeRhythm: Hashable, Sendable {
    public var peakWindowLabel: String?
    public var activeDays30d: Int
    public var completedTopics30d: Int
    public var reviewedDays30d: Int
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
    /// What changes in answers and reviews after the user confirms this candidate.
    public var effectLine: String?
    public var evidenceQuote: String
    public var sourceIDs: [UUID]
    public var observationIDs: [UUID]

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
        observationIDs: [UUID] = []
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
    }
}

public struct AboutMePlaybook: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var topicID: String?
    public var sourceIDs: [UUID]

    public var suggestedQuestion: String {
        RecallLocalization.both(
            "回顾一下我在「\(title)」里是怎么解决关键卡点的，提炼成以后可复用的检查清单。",
            "Review how I resolved the blockers in “\(title)” and turn it into a reusable checklist."
        )
    }
}

public struct AboutMePortrait: Sendable {
    public var narrative: String?
    public var narrativeSourceBasis: String
    public var arenas: [AboutMeArena]
    public var rhythm: AboutMeRhythm
    public var stalledTopics: [AboutMeStalledTopic]
    public var candidates: [AboutMeCandidate]
    public var contextualPatterns: [ContextualPersonaPattern]
    public var playbooks: [AboutMePlaybook]

    public var hasAnyContent: Bool {
        narrative != nil || !arenas.isEmpty || !candidates.isEmpty || !contextualPatterns.isEmpty || !playbooks.isEmpty
    }
}

public enum AboutMePortraitEngine {
    /// Read-only, model-free synthesis of the user's current arenas, work rhythm, candidate discoveries,
    /// contextual habits and verified playbooks. Strictly scoped to user-owned, non-excluded evidence.
    public static func build(
        in state: RecallState,
        files precomputedFiles: [MatterFile]? = nil,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> AboutMePortrait {
        let today = calendar.startOfDay(for: now)
        let cutoff30 = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let cutoff14 = calendar.date(byAdding: .day, value: -13, to: today) ?? today
        let cutoff45 = calendar.date(byAdding: .day, value: -45, to: today) ?? today

        let invalidIDs = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let allowedCaptures = state.captures.filter {
            !invalidIDs.contains($0.id) && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
        }
        let allowedIDs = Set(allowedCaptures.map(\.id))

        let rawFiles = precomputedFiles ?? MatterMemoryEngine().files(in: state)
        let ownFiles = rawFiles.filter { file in
            !file.id.hasPrefix("reference:")
                && !file.events.contains(where: \.isReference)
                && !file.evidenceIDs.isEmpty
                && Set(file.evidenceIDs).isSubset(of: allowedIDs)
        }

        // 1. Active Arenas (last 30 days)
        let arenas: [AboutMeArena] = ownFiles.compactMap { file -> (AboutMeArena, Int)? in
            let recentEvents = file.events.filter { $0.date >= cutoff30 }
            guard !recentEvents.isEmpty else { return nil }
            let days = Set(recentEvents.map { calendar.startOfDay(for: $0.date) }).count
            let recent14 = recentEvents.contains { $0.date >= cutoff14 }
            let arena = AboutMeArena(
                id: file.id,
                title: file.title,
                activeDays: days,
                eventCount: recentEvents.count,
                status: file.latest.status,
                latestDetail: file.latest.detail,
                latestDate: file.latest.date,
                isRecent14Days: recent14,
                evidenceIDs: file.evidenceIDs
            )
            let score = days * 4 + min(recentEvents.count, 6) + (recent14 ? 5 : 0) + (file.latest.status == .completed ? 1 : 2)
            return (arena, score)
        }
        .sorted { $0.1 == $1.1 ? $0.0.latestDate > $1.0.latestDate : $0.1 > $1.1 }
        .prefix(4)
        .map(\.0)

        // 2. Stalled / Blocked Topics
        let stalledTopics: [AboutMeStalledTopic] = ownFiles.compactMap { file -> AboutMeStalledTopic? in
            let lifecycle = TopicListPresentation.lifecycle(for: file, now: now, calendar: calendar, registry: state.topicRegistry)
            if [.done, .archived].contains(lifecycle) {
                return nil
            }
            guard file.latest.status != .completed else { return nil }
            let lastDay = calendar.startOfDay(for: file.latest.date)
            let idle = max(0, calendar.dateComponents([.day], from: lastDay, to: today).day ?? 0)
            let isBlocked = file.latest.status == .blocked
            guard (isBlocked && file.latest.date >= cutoff45) || ((7...45).contains(idle) && [.pending, .progressed, .blocked].contains(file.latest.status)) else {
                return nil
            }
            return AboutMeStalledTopic(
                id: file.id,
                title: file.title,
                daysIdle: idle,
                isBlocked: isBlocked,
                latestDetail: file.latest.detail,
                evidenceIDs: file.evidenceIDs
            )
        }
        .sorted { lhs, rhs in
            if lhs.isBlocked != rhs.isBlocked { return lhs.isBlocked && !rhs.isBlocked }
            return lhs.daysIdle > rhs.daysIdle
        }
        .prefix(3)
        .map { $0 }

        // 3. Objective Rhythm Mirror
        let recentOwnEvents = ownFiles.flatMap { $0.events.filter { $0.date >= cutoff30 } }
        let activeDays30d = Set(recentOwnEvents.map { calendar.startOfDay(for: $0.date) }).count
        let completedTopics30d = ownFiles.filter { $0.latest.status == .completed && $0.latest.date >= cutoff30 }.count
        let validReviews30d = state.dailySummaries.filter {
            $0.day >= cutoff30 && !$0.sourceCaptureIDs.isEmpty && Set($0.sourceCaptureIDs).isSubset(of: allowedIDs)
        }
        let reviewedDays30d = Set(validReviews30d.map { calendar.startOfDay(for: $0.day) }).count
        let peakWindow = Self.computePeakWindow(from: recentOwnEvents.compactMap(\.eventAt), fallbackCaptures: allowedCaptures.filter {
            $0.createdAt >= cutoff30 && $0.eventTemplate != .dailyReview && $0.memoryDirective == nil
        }, calendar: calendar)
        let rhythm = AboutMeRhythm(
            peakWindowLabel: peakWindow,
            activeDays30d: activeDays30d,
            completedTopics30d: completedTopics30d,
            reviewedDays30d: reviewedDays30d
        )

        // 4. Explicit & Usable Personal Claims
        let activePersonalClaims = state.memoryKnowledge.claims.filter {
            $0.kind.isPersonal && $0.scope != .conversation && $0.usable(at: now)
                && !Set($0.sourceIDs).isEmpty && Set($0.sourceIDs).isSubset(of: allowedIDs)
        }
        let explicitContents = activePersonalClaims.map(\.content)

        // 5. Contextual Persona Patterns (eliminates "近期表现不一" dead-end by keeping scene-specific & emerging patterns)
        let contextualPatterns = Self.buildContextualPatterns(
            in: state,
            allowedIDs: allowedIDs,
            explicitContents: explicitContents,
            now: now,
            calendar: calendar
        )

        // 6. Verified Playbooks (from `.experience` claims + multi-step completed own matters)
        let playbooks = Self.buildPlaybooks(
            in: state,
            ownFiles: ownFiles,
            allowedIDs: allowedIDs,
            now: now
        )

        // 7. Discovery Inbox Candidates (1-click confirmable, strictly grounded in user-owned evidence)
        let candidates = Self.buildCandidates(
            in: state,
            arenas: arenas,
            activePersonalClaims: activePersonalClaims,
            contextualPatterns: contextualPatterns,
            allowedIDs: allowedIDs,
            now: now
        )

        // 8. Synthesize Top Portrait Narrative
        let (narrative, basis) = Self.buildNarrative(
            rhythm: rhythm,
            stalledTopics: stalledTopics,
            activeClaims: activePersonalClaims
        )

        return AboutMePortrait(
            narrative: narrative,
            narrativeSourceBasis: basis,
            arenas: arenas,
            rhythm: rhythm,
            stalledTopics: stalledTopics,
            candidates: candidates,
            contextualPatterns: contextualPatterns,
            playbooks: playbooks
        )
    }

    private static func computePeakWindow(from eventDates: [Date], fallbackCaptures: [CaptureRecord], calendar: Calendar) -> String? {
        let dates = eventDates.count >= 4 ? eventDates : (eventDates + fallbackCaptures.map(\.createdAt))
        guard dates.count >= 4 else { return nil }
        var morning = 0, afternoon = 0, evening = 0
        for date in dates {
            let hour = calendar.component(.hour, from: date)
            switch hour {
            case 6..<12: morning += 1
            case 12..<18: afternoon += 1
            default: evening += 1
            }
        }
        let total = max(1, morning + afternoon + evening)
        if Double(afternoon + evening) / Double(total) >= 0.72 && evening >= morning {
            return RecallLocalization.both("多在下午与晚间推进", "Mostly afternoon & evening")
        }
        if Double(morning + afternoon) / Double(total) >= 0.72 && morning > evening {
            return RecallLocalization.both("多在上午与午后推进", "Mostly morning & afternoon")
        }
        if Double(afternoon) / Double(total) >= 0.55 {
            return RecallLocalization.both("集中在午后推进", "Focused in the afternoon")
        }
        if Double(evening) / Double(total) >= 0.5 {
            return RecallLocalization.both("常在晚间深度推进", "Deep work in the evening")
        }
        return RecallLocalization.both("全天节奏均衡", "Steady across the day")
    }

    static func buildContextualPatterns(
        in state: RecallState,
        allowedIDs: Set<UUID>,
        explicitContents: [String],
        now: Date,
        calendar: Calendar
    ) -> [ContextualPersonaPattern] {
        let today = calendar.startOfDay(for: now)
        let dismissed = Set(state.dismissedPersonaDimensions)
        let rejected = Set(state.rejectedPersonaEvidence)
        let summariesByID = Dictionary(uniqueKeysWithValues: state.dailySummaries.map { ($0.id, $0) })
        let confirmedByDim = Dictionary(uniqueKeysWithValues: state.confirmedPersonaTraits(now: now).map { ($0.dimension, $0) })

        let validObservations = state.personaTraitObservations.filter { obs in
            let days = calendar.dateComponents([.day], from: obs.day, to: today).day ?? 999
            guard (0..<PersonaProfileEngine.horizonDays).contains(days),
                  obs.confidence >= 0.6,
                  !obs.dimension.isRetired,
                  !dismissed.contains(obs.dimension),
                  !rejected.contains(PersonaProfileEngine.evidenceKey(obs)),
                  let summary = summariesByID[obs.sourceDailySummaryID],
                  !summary.sourceCaptureIDs.isEmpty,
                  Set(summary.sourceCaptureIDs).isSubset(of: allowedIDs) else { return false }
            if let sources = obs.sourceIDs, !sources.isEmpty, !Set(sources).isSubset(of: allowedIDs) { return false }
            return true
        }

        // Deduplicate same day + same dimension + same value, keeping latest created
        var dayUnique: [String: PersonaTraitObservation] = [:]
        for obs in validObservations.sorted(by: { $0.createdAt < $1.createdAt }) {
            let groupKey = "\(obs.day.timeIntervalSince1970)|\(obs.dimension.rawValue)|\(semanticHabitKey(obs))"
            dayUnique[groupKey] = obs
        }

        let grouped = Dictionary(grouping: Array(dayUnique.values)) { obs in
            "\(obs.dimension.rawValue)|\(semanticHabitKey(obs))"
        }

        var patterns: [ContextualPersonaPattern] = []
        for (key, items) in grouped {
            let independent = PersonaProfileEngine.independentDays(items)
            guard let newest = independent.max(by: { $0.day < $1.day }) else { continue }
            let lastAge = max(0, calendar.dateComponents([.day], from: newest.day, to: today).day ?? 0)
            guard lastAge <= 21 else { continue }
            let title = newest.dimension.valueTitle(newest.value)
            let guidance = newest.dimension.responseGuidance(newest.value) ?? independent.sorted { $0.day > $1.day }.compactMap(\.guidance).first
            let isConfirmed = confirmedByDim[newest.dimension]?.value == newest.value
            // Show confirmed patterns (3+ days) OR high-confidence emerging/scene-specific patterns (1-2 days)
            guard isConfirmed || independent.count >= 2 || newest.confidence >= 0.75 else { continue }

            let rawScene = independent.sorted { $0.day > $1.day }.compactMap(\.scene).first
                ?? inferredScene(for: newest, summariesByID: summariesByID)
            // Dimension titles such as "决策风格" are not situations. Prefixing them with "在" reads as broken grammar.
            let scene = rawScene == newest.dimension.title ? nil : rawScene
            let isKept = guidance.map { g in explicitContents.contains { $0.contains(g) || $0.contains(title) } }
                ?? explicitContents.contains { $0.contains(title) }

            patterns.append(ContextualPersonaPattern(
                id: key,
                dimension: newest.dimension,
                value: newest.value,
                habitTitle: title,
                scene: scene,
                responseGuidance: guidance,
                observationDays: independent.count,
                isConfirmed: isConfirmed,
                isKeptExplicitly: isKept,
                latestDay: newest.day,
                sampleQuote: newest.evidenceQuote,
                observationIDs: independent.map(\.id),
                sourceSummaryID: newest.sourceDailySummaryID
            ))
        }

        return patterns.sorted { lhs, rhs in
            if lhs.isConfirmed != rhs.isConfirmed { return lhs.isConfirmed && !rhs.isConfirmed }
            if lhs.observationDays != rhs.observationDays { return lhs.observationDays > rhs.observationDays }
            return lhs.latestDay > rhs.latestDay
        }
    }

    private static func semanticHabitKey(_ obs: PersonaTraitObservation) -> String {
        if obs.dimension.allowedValues.contains(obs.value) { return obs.value }
        let cleaned = obs.value
            .replacingOccurrences(of: "你习惯", with: "")
            .replacingOccurrences(of: "你倾向", with: "")
            .replacingOccurrences(of: "你会", with: "")
            .replacingOccurrences(of: "你", with: "")
        let norm = String(cleaned.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
        return String(norm.prefix(16))
    }

    private static func inferredScene(for obs: PersonaTraitObservation, summariesByID: [UUID: DailySummary]) -> String? {
        guard let summary = summariesByID[obs.sourceDailySummaryID] else { return obs.dimension.title }
        if let idPart = obs.evidenceID?.split(separator: "-").first.flatMap({ UUID(uuidString: String($0)) }),
           let ledger = summary.ledger.first(where: { $0.id == idPart }),
           let topic = ledger.topic?.trimmingCharacters(in: .whitespacesAndNewlines),
           (2...16).contains(topic.count) {
            return RecallLocalization.both("推进「\(topic)」时", "While working on “\(topic)”")
        }
        return obs.dimension.title
    }

    private static func buildPlaybooks(
        in state: RecallState,
        ownFiles: [MatterFile],
        allowedIDs: Set<UUID>,
        now: Date
    ) -> [AboutMePlaybook] {
        var result: [AboutMePlaybook] = []
        var coveredSubjects: Set<String> = []

        let experienceClaims = state.memoryKnowledge.claims.filter {
            $0.kind == .experience && $0.usable(at: now) && !$0.sourceIDs.isEmpty && Set($0.sourceIDs).isSubset(of: allowedIDs)
        }.sorted { $0.updatedAt > $1.updatedAt }

        for claim in experienceClaims.prefix(3) {
            let lines = claim.content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let summary = lines.count >= 2 ? (lines.first! + " → " + lines.last!) : claim.content
            coveredSubjects.insert(claim.subjectID)
            result.append(AboutMePlaybook(
                id: "exp:" + claim.id.uuidString,
                title: claim.title,
                summary: String(summary.prefix(160)),
                topicID: claim.subjectID.hasPrefix("topic:") ? claim.subjectID : nil,
                sourceIDs: claim.sourceIDs
            ))
        }

        if result.count < 3 {
            for file in ownFiles where !coveredSubjects.contains(file.id) && file.events.count >= 2 && file.latest.status == .completed {
                let firstStep = file.events.first?.detail ?? ""
                let finalStep = file.latest.detail
                let summary = firstStep != finalStep && !firstStep.isEmpty
                    ? String(firstStep.prefix(68)) + " → " + String(finalStep.prefix(84))
                    : String(finalStep.prefix(150))
                result.append(AboutMePlaybook(
                    id: "done:" + file.id,
                    title: file.title,
                    summary: summary,
                    topicID: file.id,
                    sourceIDs: file.evidenceIDs
                ))
                if result.count >= 3 { break }
            }
        }

        return result
    }

    private static func buildCandidates(
        in state: RecallState,
        arenas: [AboutMeArena],
        activePersonalClaims: [MemoryClaim],
        contextualPatterns: [ContextualPersonaPattern],
        allowedIDs: Set<UUID>,
        now: Date
    ) -> [AboutMeCandidate] {
        let dismissedKeys = Set(state.personaProfileSettings.dismissedDiscoveryKeys)
        let suppressedKeys = Set(state.memoryKnowledge.suppressedKeys)
        let existingNorms = Set(activePersonalClaims.map { MemoryDirective.normalized($0.content) })
        let existingTexts = activePersonalClaims.map(\.content)
        var candidates: [AboutMeCandidate] = []
        var seenNorms: Set<String> = []

        func appendIfNovel(_ item: AboutMeCandidate) {
            guard !dismissedKeys.contains(item.key) else { return }
            let norm = MemoryDirective.normalized(item.directiveContent)
            let titleNorm = MemoryDirective.normalized(item.title)
            guard !norm.isEmpty,
                  !existingNorms.contains(norm),
                  !existingNorms.contains(titleNorm),
                  !existingTexts.contains(where: { $0.contains(item.title) || item.directiveContent.contains($0) }),
                  seenNorms.insert(norm).inserted else { return }
            candidates.append(item)
        }

        // A. Active Focus / Mainline Candidate (solves 0-memory cold start when user already has multi-day topics)
        let hasExplicitGoal = activePersonalClaims.contains { $0.kind == .goal }
        let strongArenas = arenas.filter { $0.activeDays >= 2 || $0.eventCount >= 2 }
        if !hasExplicitGoal, !strongArenas.isEmpty {
            let names = strongArenas.prefix(3).map { "「\($0.title)」" }.joined(separator: "、")
            let totalDays = strongArenas.prefix(3).map(\.activeDays).max() ?? 2
            let content = RecallLocalization.both(
                "我目前重点推进的主线事项包括\(names)，回答和整理回顾时优先结合这些背景",
                "My primary active projects right now include \(names); prioritize this context in answers and reviews"
            )
            let key = "arena-focus:" + CaptureUnderstandingEngine.digest(strongArenas.prefix(3).map(\.id).sorted().joined(separator: "|"))
            let quote = strongArenas[0].latestDetail
            appendIfNovel(AboutMeCandidate(
                key: key,
                badge: RecallLocalization.both("角色与主线", "Role & focus"),
                kind: .goal,
                scope: .global,
                title: RecallLocalization.both("近期核心主线集中在\(names)", "Recent primary focus is on \(names)"),
                directiveContent: content,
                supportLabel: RecallLocalization.both("近 30 天跨 \(totalDays) 天推进", "Active across \(totalDays) days in last 30d"),
                effectLine: RecallLocalization.both(
                    "记住后，回答和回顾会优先结合这些主线。",
                    "Once remembered, answers and reviews will prioritize this focus."
                ),
                evidenceQuote: String(quote.prefix(140)),
                sourceIDs: Array(Set(strongArenas.prefix(3).flatMap(\.evidenceIDs)))
            ))
        }

        // B. Tentative Personal Claims extracted from Daily Reviews & Own Statements (previously hidden!)
        let tentativeClaims = state.memoryKnowledge.claims.filter { claim in
            claim.kind.isPersonal
                && claim.state == .tentative
                && claim.scope != .conversation
                && (claim.validUntil == nil || claim.validUntil! > now)
                && !suppressedKeys.contains(claim.key)
                && !claim.sourceIDs.isEmpty
                && Set(claim.sourceIDs).isSubset(of: allowedIDs)
        }.sorted { $0.updatedAt > $1.updatedAt }

        for claim in tentativeClaims.prefix(4) {
            let quote = claim.evidence.first?.quote ?? claim.content
            let days = max(1, Set(claim.evidence.map { Calendar.current.startOfDay(for: $0.recordedAt) }).count)
            appendIfNovel(AboutMeCandidate(
                key: "tentative:" + claim.id.uuidString,
                badge: AboutMeCategoryFilter.badge(for: claim),
                kind: claim.kind,
                scope: claim.scope,
                scopeID: claim.scopeID,
                title: claim.content,
                directiveContent: claim.content,
                supportLabel: RecallLocalization.both(
                    days > 1 ? "跨 \(days) 天本人记录提及" : "来自你的本人记录线索",
                    days > 1 ? "Mentioned across \(days) days" : "From your own record"
                ),
                effectLine: RecallLocalization.both(
                    "记住后，回答和回顾会参考这句话。",
                    "Once remembered, answers and reviews will use this."
                ),
                evidenceQuote: String(quote.prefix(140)),
                sourceIDs: claim.sourceIDs
            ))
        }

        // C. User's Summary Feedback Learned Rules (explicit taste from user's own corrections!)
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
                badge: RecallLocalization.both("原则与品味", "Principles & taste"),
                kind: .preference,
                scope: .global,
                title: instruction,
                directiveContent: directiveText,
                supportLabel: RecallLocalization.both("提炼自你的回顾纠错反馈", "Learned from your review corrections"),
                effectLine: RecallLocalization.both(
                    "记住后，整理和回答都会按这条处理。",
                    "Once remembered, reviews and answers will follow this."
                ),
                evidenceQuote: String((entry.note.isEmpty ? entry.rule.quote : entry.note).prefix(140)),
                sourceIDs: Array(Set(entry.sources))
            ))
        }

        // D. Unkept Contextual Behavioral Insights (including 2-day or scene-specific insights!)
        for pattern in contextualPatterns where !pattern.isKeptExplicitly {
            guard let guidance = pattern.responseGuidance else { continue }
            let directiveText = RecallLocalization.both("以后回答时\(guidance)。", "In future answers: \(guidance).")
            let key = "pattern:" + CaptureUnderstandingEngine.digest("\(pattern.dimension.rawValue)|\(pattern.value)")
            let summarySources = state.dailySummaries.first(where: { $0.id == pattern.sourceSummaryID })?.sourceCaptureIDs ?? []
            appendIfNovel(AboutMeCandidate(
                key: key,
                badge: RecallLocalization.both("做事与沟通方式", "Work & style"),
                kind: .preference,
                scope: .global,
                title: pattern.habitTitle,
                directiveContent: directiveText,
                supportLabel: patternSupportLabel(pattern),
                effectLine: RecallLocalization.both(
                    "记住后，回答时会：\(guidance)",
                    "Once remembered, answers will: \(guidance)"
                ),
                evidenceQuote: pattern.sampleQuote,
                sourceIDs: summarySources.filter(allowedIDs.contains),
                observationIDs: pattern.observationIDs
            ))
        }

        return Array(candidates.prefix(5))
    }

    private static func patternSupportLabel(_ pattern: ContextualPersonaPattern) -> String {
        let scene = pattern.scene?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let days = pattern.observationDays
        let dayText = RecallLocalization.both("近 30 天有 \(days) 天体现", "Seen on \(days)d in the last 30")
        if scene.isEmpty {
            return RecallLocalization.both("\(pattern.dimension.title) · \(dayText)", dayText)
        }
        return RecallLocalization.both("\(pattern.dimension.title) · \(scene) · \(dayText)", "\(scene) · \(dayText)")
    }

    /// One sentence for the portrait. Confirmed memories win. Inferred focus and habits stay in the
    /// review list, so the summary does not repeat them or glue a dimension name into "在…".
    private static func buildNarrative(
        rhythm: AboutMeRhythm,
        stalledTopics: [AboutMeStalledTopic],
        activeClaims: [MemoryClaim]
    ) -> (String?, String) {
        let preferred = activeClaims.first { $0.kind == .goal && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? activeClaims.first {
                [.constraint, .workflow, .preference, .habit].contains($0.kind)
                    && !AboutMeCategoryFilter.isLexicon($0)
                    && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        let sentence = preferred.map { punctuated($0.content) }
            ?? activitySentence(activeDays: rhythm.activeDays30d, stalledCount: stalledTopics.count)

        guard let sentence, !sentence.isEmpty else {
            return (nil, RecallLocalization.both("尚无足够记录生成画像", "Not enough records yet"))
        }

        var basisParts: [String] = []
        if rhythm.reviewedDays30d > 0 {
            basisParts.append(RecallLocalization.both("\(rhythm.reviewedDays30d) 天每日回顾", "\(rhythm.reviewedDays30d) daily reviews"))
        } else if rhythm.activeDays30d > 0 {
            basisParts.append(RecallLocalization.both("\(rhythm.activeDays30d) 天事项记录", "\(rhythm.activeDays30d) active days"))
        }
        if !activeClaims.isEmpty {
            basisParts.append(RecallLocalization.both("\(activeClaims.count) 条明确记忆", "\(activeClaims.count) saved memories"))
        }
        let basis = basisParts.isEmpty
            ? RecallLocalization.both("基于本地有效记录实时合成", "Synthesized locally from valid records")
            : RecallLocalization.both("基于近 30 天 " + basisParts.joined(separator: " 与 ") + " 合成", "Based on " + basisParts.joined(separator: " & "))

        return (sentence, basis)
    }

    private static func punctuated(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if ["。", ".", "！", "!", "？", "?"].contains(where: trimmed.hasSuffix) { return trimmed }
        return trimmed + "。"
    }

    private static func activitySentence(activeDays: Int, stalledCount: Int) -> String? {
        if activeDays > 0 && stalledCount > 0 {
            return RecallLocalization.both(
                "近 30 天你有 \(activeDays) 天在推进事项，当前有 \(stalledCount) 个卡点可以先处理。",
                stalledCount == 1
                    ? "Active on \(activeDays) of the last 30 days. One bottleneck is ready to look at."
                    : "Active on \(activeDays) of the last 30 days. \(stalledCount) bottlenecks are ready to look at."
            )
        }
        if activeDays > 0 {
            return RecallLocalization.both(
                "近 30 天你有 \(activeDays) 天在推进事项，目前没有积压卡点。",
                "Active on \(activeDays) of the last 30 days, with nothing stalled."
            )
        }
        guard stalledCount > 0 else { return nil }
        return RecallLocalization.both(
            "当前有 \(stalledCount) 个卡点可以先处理。",
            stalledCount == 1 ? "One bottleneck is ready to look at." : "\(stalledCount) bottlenecks are ready to look at."
        )
    }
}
