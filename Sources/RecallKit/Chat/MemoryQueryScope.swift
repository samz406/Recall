import Foundation

/// High-level memory nature filter so users can keep chats/promises, work progress, and reading notes separated.
public enum MemoryScopeCategory: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case communication
    case work
    case reference

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .communication: RecallLocalization.both("沟通与承诺", "Chats & promises")
        case .work: RecallLocalization.both("工作进展", "Work progress")
        case .reference: RecallLocalization.both("笔记与资料", "Notes & reading")
        }
    }

    public var symbol: String {
        switch self {
        case .communication: "bubble.left.and.bubble.right"
        case .work: "hammer"
        case .reference: "book.closed"
        }
    }

    func matches(appName: String?, bundleID: String?, template: CaptureEventTemplate) -> Bool {
        let app = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bundle = (bundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let haystack = app + " " + bundle
        switch self {
        case .communication:
            if [.meetingSession, .taskCommitment].contains(template) { return true }
            let keywords = ["wechat", "微信", "feishu", "飞书", "lark", "dingtalk", "钉钉", "slack", "mail", "邮件", "messages", "信息", "telegram", "discord", "teams", "zoom", "腾讯会议", "企业微信", "wecom"]
            return keywords.contains { haystack.contains($0) }
        case .reference:
            if template == .webResearchClip { return true }
            let keywords = ["为知笔记", "wiznote", "flomo", "notion", "obsidian", "bear", "notes", "备忘录", "safari", "chrome", "arc", "firefox", "edge", "kindle", "readwise", "微信读书", "weread", "preview", "预览", "typora", "logseq", "roam", "craft", "印象笔记", "evernote"]
            return keywords.contains { haystack.contains($0) }
        case .work:
            if [.workCheckpoint, .documentMilestone, .taskTransition].contains(template) { return true }
            return !Self.reference.matches(appName: appName, bundleID: bundleID, template: template)
        }
    }
}

/// An explicit UI restriction is applied before either local or model retrieval.
public struct MemoryQueryScope: Hashable, Sendable {
    public var start: Date?
    public var end: Date?
    public var topicID: String?
    public var recentDays: Int?
    public var category: MemoryScopeCategory?
    public var appName: String?
    /// Sources of the topic the user actually opened, available before ledger maintenance.
    public var topicEvidenceIDs: Set<UUID>?
    public static let all = MemoryQueryScope()
    public init(
        start: Date? = nil,
        end: Date? = nil,
        topicID: String? = nil,
        recentDays: Int? = nil,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil,
        topicEvidenceIDs: Set<UUID>? = nil
    ) {
        self.start = start
        self.end = end
        self.topicID = topicID
        self.recentDays = recentDays
        self.category = category
        let trimmedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appName = (trimmedApp?.isEmpty ?? true) ? nil : trimmedApp
        self.topicEvidenceIDs = topicID == nil ? nil : topicEvidenceIDs
    }
    public var isRestricted: Bool {
        start != nil || end != nil || topicID != nil || recentDays != nil || category != nil || appName != nil
    }
    /// Intersect the requested dates with the selected UI scope before any retrieval tool sees the archive.
    func applying(to original: RecallState, questionRange: ResolvedMemoryTimeRange?) -> RecallState {
        let selected = applying(to: original)
        guard let range = questionRange else { return selected }
        func contains(_ date: Date) -> Bool { date >= range.startDate && date < range.endDate }
        var dated = Self(start: range.startDate, end: range.endDate, category: category, appName: appName).applying(to: selected)
        dated.dailySummaries.removeAll { !contains($0.day) }
        // Legacy local reviews are independently dated and never eligible for cloud read tools.
        if category == nil && appName == nil {
            dated.dailySummaries += selected.dailySummaries.filter { $0.sourceCaptureIDs.isEmpty && contains($0.day) }
        }
        let ids = Set(dated.captures.map(\.id))
        // Ongoing multi-day claims created earlier can still be updated/cited by records in this window;
        // `selected` has already enforced privacy and topic restrictions on the full source set.
        dated.memoryKnowledge.claims = selected.memoryKnowledge.claims.compactMap { claim in
            guard contains(claim.date) else { return nil }
            let inWindow = claim.sourceIDs.filter(ids.contains)
            guard !inWindow.isEmpty else { return nil }
            var copy = claim
            copy.evidence = claim.evidence.filter { ids.contains($0.captureID) }
            return copy.evidence.isEmpty ? nil : copy
        }
        dated.reminders.removeAll { $0.sourceCaptureIDs.isEmpty ? !contains($0.createdAt) : !Set($0.sourceCaptureIDs).isSubset(of: ids) }
        if start == nil, end == nil, recentDays == nil {
            dated.messages = selected.messages
            dated.conversationSummary = selected.conversationSummary
            dated.conversationSummaryCoveredMessageCount = selected.conversationSummaryCoveredMessageCount
        }
        return dated
    }

    public func applying(to original: RecallState) -> RecallState {
        if let days = recentDays {
            let now = Date.now
            let first = Calendar.current.date(byAdding: .day, value: -(max(1, days) - 1), to: Calendar.current.startOfDay(for: now)) ?? now
            return Self(
                start: first,
                end: now,
                topicID: topicID,
                category: category,
                appName: appName,
                topicEvidenceIDs: topicEvidenceIDs
            ).applying(to: original)
        }
        guard isRestricted else { return original }
        var state = original
        let topicSources: Set<UUID>? = topicID.map { id in
            Set(original.memoryKnowledge.claims.filter { $0.subjectID == id || ($0.scope == .project && $0.scopeID == id) }.flatMap(\.sourceIDs))
                .union(topicEvidenceIDs ?? [])
                .union(original.topicGroups.filter { $0.id == id }.flatMap { group in
                    original.memoryKnowledge.claims.filter { group.memberIDs.contains($0.subjectID) }.flatMap(\.sourceIDs)
                })
        }
        let categoryIndex = category.map { _ in Self.buildCategorySourceIndex(in: original) }
        state.captures = original.captures.filter { record in
            if let start, record.createdAt < start { return false }
            if let end, record.createdAt >= end { return false }
            if let topicSources, !topicSources.contains(record.id) { return false }
            if let appName {
                let matchesApp = record.sourceAppName?.localizedCaseInsensitiveCompare(appName) == .orderedSame
                guard matchesApp else { return false }
            }
            if let category, let index = categoryIndex {
                guard Self.matches(record: record, category: category, index: index) else { return false }
            }
            return true
        }
        let ids = Set(state.captures.map(\.id))
        state.dailySummaries = original.dailySummaries.compactMap { $0.scoping(to: ids, category: category) }
        state.episodes.removeAll { !Set($0.evidenceIDs).isSubset(of: ids) }
        state.userMemories.removeAll { !Set($0.evidenceIDs).isSubset(of: ids) }
        state.memoryKnowledge.claims.removeAll { claim in
            guard !claim.sourceIDs.isEmpty, Set(claim.sourceIDs).isSubset(of: ids) else { return true }
            if let category {
                switch category {
                case .reference:
                    return claim.kind != .reference && !claim.kind.isPersonal
                case .work:
                    return claim.kind == .reference
                case .communication:
                    return claim.kind == .reference
                }
            }
            return false
        }
        state.memoryKnowledge.entities = state.memoryKnowledge.entities.compactMap { entity in
            var copy = entity; copy.sourceIDs = copy.sourceIDs.filter(ids.contains)
            return copy.sourceIDs.isEmpty ? nil : copy
        }
        state.cognition.threads = state.cognition.threads.compactMap { thread in
            var copy = thread
            copy.evidence = thread.evidence.filter { ids.contains($0.captureID) }
            return copy.evidence.isEmpty ? nil : copy
        }
        state.cognition.stances.removeAll { $0.sourceIDs.isEmpty || !Set($0.sourceIDs).isSubset(of: ids) }
        state.cognition.concepts = state.cognition.concepts.compactMap { concept in
            var copy = concept
            copy.evidence = concept.evidence.filter { ids.contains($0.captureID) }
            return copy.evidence.isEmpty ? nil : copy
        }
        state.cognition.signals.removeAll { $0.sourceIDs.isEmpty || !Set($0.sourceIDs).isSubset(of: ids) }
        state.cognition.snapshots.removeAll { $0.sourceIDs.isEmpty || !Set($0.sourceIDs).isSubset(of: ids) }
        if start != nil || end != nil {
            state.conversationSummary = nil
            state.messages = []
        } else {
            let filteredMessages = original.messages.filter { $0.citations.isEmpty || Set($0.citations).isSubset(of: ids) }
            state.messages = filteredMessages
            if filteredMessages.count != original.messages.count {
                state.conversationSummary = nil
                state.conversationSummaryCoveredMessageCount = 0
            }
        }
        return state
    }

    private struct CategorySourceIndex {
        var communicationIDs: Set<UUID> = []
        var workIDs: Set<UUID> = []
        var referenceIDs: Set<UUID> = []
    }

    private static func buildCategorySourceIndex(in state: RecallState) -> CategorySourceIndex {
        var index = CategorySourceIndex()
        for review in state.dailySummaries {
            for item in review.items {
                switch item.knowledge?.kind {
                case .agreement: index.communicationIDs.formUnion(item.evidenceIDs)
                case .reference: index.referenceIDs.formUnion(item.evidenceIDs)
                case .matter: index.workIDs.formUnion(item.evidenceIDs)
                default: break
                }
            }
            for entry in review.ledger {
                switch entry.kind {
                case .agreement: index.communicationIDs.formUnion(entry.evidenceIDs)
                case .reference: index.referenceIDs.formUnion(entry.evidenceIDs)
                case .matter: index.workIDs.formUnion(entry.evidenceIDs)
                default: break
                }
            }
        }
        for claim in state.memoryKnowledge.claims where claim.usable() {
            switch claim.kind {
            case .reference: index.referenceIDs.formUnion(claim.sourceIDs)
            case .event, .action, .experience: index.workIDs.formUnion(claim.sourceIDs)
            default: break
            }
        }
        return index
    }

    private static func matches(record: CaptureRecord, category: MemoryScopeCategory, index: CategorySourceIndex) -> Bool {
        let hasCommitmentFact = record.understanding?.facts.contains { $0.kind == .commitment || $0.kind == .request } ?? false
        let hasReferenceFact = record.understanding?.facts.contains { $0.kind == .reference } ?? false
        let hasWorkFact = record.understanding?.facts.contains { $0.kind != .reference } ?? false

        switch category {
        case .communication:
            return index.communicationIDs.contains(record.id)
                || hasCommitmentFact
                || category.matches(appName: record.sourceAppName, bundleID: record.sourceBundleIdentifier, template: record.eventTemplate)
        case .reference:
            return index.referenceIDs.contains(record.id)
                || (hasReferenceFact && !hasWorkFact)
                || category.matches(appName: record.sourceAppName, bundleID: record.sourceBundleIdentifier, template: record.eventTemplate)
        case .work:
            if index.workIDs.contains(record.id) { return true }
            if index.referenceIDs.contains(record.id) && !index.workIDs.contains(record.id) { return false }
            return category.matches(appName: record.sourceAppName, bundleID: record.sourceBundleIdentifier, template: record.eventTemplate)
        }
    }
}

extension DailySummary {
    /// Retains only structured items and ledger entries whose own evidence is completely within `allowedIDs`
    /// and (when specified) aligned with the requested `MemoryScopeCategory`.
    func scoping(to allowedIDs: Set<UUID>, category: MemoryScopeCategory? = nil) -> DailySummary? {
        guard !sourceCaptureIDs.isEmpty else { return nil }
        if category == nil && Set(sourceCaptureIDs).isSubset(of: allowedIDs) { return self }
        func matchesCategory(_ kind: DailyItemKind?) -> Bool {
            guard let category else { return true }
            switch category {
            case .communication:
                return kind == .agreement || kind == nil
            case .reference:
                return kind == .reference || kind == nil
            case .work:
                return kind == .matter || kind == nil
            }
        }
        let keptItems = items.filter {
            !$0.evidenceIDs.isEmpty && Set($0.evidenceIDs).isSubset(of: allowedIDs) && matchesCategory($0.knowledge?.kind)
        }
        let keptLedger = ledger.filter {
            !$0.evidenceIDs.isEmpty && Set($0.evidenceIDs).isSubset(of: allowedIDs) && matchesCategory($0.kind)
        }
        let keptTodos = todos.filter { !$0.sourceCaptureIDs.isEmpty && Set($0.sourceCaptureIDs).isSubset(of: allowedIDs) }
        guard !keptItems.isEmpty || !keptLedger.isEmpty else { return nil }
        var copy = self
        copy.items = keptItems
        copy.ledger = keptLedger
        copy.todos = keptTodos
        copy.content = DailySummaryItemParser.markdown(from: keptItems)
        copy.briefing = nil
        copy.versions = nil
        copy.sourceCaptureIDs = (keptItems.flatMap(\.evidenceIDs) + keptLedger.flatMap(\.evidenceIDs) + keptTodos.flatMap(\.sourceCaptureIDs)).memoryUnique()
        return copy
    }
}
