import Foundation

public extension ModelReviewResult {
    func dailySummary(day: Date, now: Date = .now) -> DailySummary {
        func actionID(_ item: ModelReviewItem) -> UUID {
            MatterEvidence.eventID(source: sourceIDs(for: item).first ?? UUID(), topic: item.factIDs.sorted().joined(separator: "|"), ordinal: 0)
        }
        let values = items.compactMap { item -> DailySummaryItem? in
            guard let section = DailySummarySection(rawValue: item.section) else { return nil }
            var knowledge: DailyItemKnowledge?
            if let kind = item.kind.flatMap(DailyItemKind.init(rawValue:)) {
                let quotes = facts.filter { item.factIDs.contains($0.id) }.flatMap(\.quotes)
                knowledge = DailyItemKnowledge(topic: item.topic, kind: kind, status: item.status ?? "unknown",
                    ownedByUser: item.ownedByUser ?? false, quotes: Array(Set(quotes)).sorted(), category: item.category,
                    cognitionHint: item.cognitionHint)
                knowledge?.topicID = item.topicID
                knowledge?.reminderID = item.reminderID
                let itemSources = Set(sourceIDs(for: item))
                knowledge?.sourceVersions = Dictionary(uniqueKeysWithValues: sourceVersions.filter { itemSources.contains($0.key) }
                    .map { ($0.key.uuidString, $0.value) })
                let evidence = facts.filter { item.factIDs.contains($0.id) }
                knowledge?.explicitCommitment = item.section == "actions" && !evidence.isEmpty && evidence.allSatisfy(\.isAction)
                knowledge?.condition = evidence.compactMap(\.condition).first { !$0.isEmpty }
            }
            return DailySummaryItem(section: section, title: item.title, detail: item.detail, evidenceIDs: sourceIDs(for: item),
                actionCandidateID: section == .actions ? actionID(item) : nil, knowledge: knowledge)
        }
        let actions = items.filter { $0.section == "actions" }.map { item in
            DailySummaryTodo(id: actionID(item), title: item.title, detail: item.detail, sourceCaptureIDs: sourceIDs(for: item), priority: .normal)
        }
        var report = DailySummary(day: day, createdAt: now, content: DailySummaryItemParser.reviewedMarkdown(from: values),
            sourceCaptureIDs: Array(sourceVersions.keys).sorted { $0.uuidString < $1.uuidString },
            todos: actions, generationKind: .cloud, items: values)
        report.modelCoverage = coverage; report.modelOverview = overview
        report.items = DailySummaryItemParser.modelValidated(values); report.todos = actions
        let ledgerSource = ledger.isEmpty ? items : ledger
        var claimedHighlightIDs = Set<UUID>()
        report.ledger = ledgerSource.compactMap { item in
            guard let kind = item.kind.flatMap(DailyItemKind.init(rawValue:)) else { return nil }
            let related = facts.filter { item.factIDs.contains($0.id) }
            let quotes = related.map { fact in
                let speaker: String
                if fact.attribution.contains("speaker=user") { speaker = "user" }
                else if fact.attribution.contains("speaker=other") { speaker = "other" }
                else { speaker = "unknown" }
                return DailyLedgerQuote(text: fact.quotes.first ?? fact.detail, sourceIDs: fact.sourceIDs, speaker: speaker)
            }
            let ids = sourceIDs(for: item)
            let matchedHighlight = report.items.first { highlight in
                !claimedHighlightIDs.contains(highlight.id)
                    && highlight.section.rawValue == item.section
                    && highlight.title == item.title
                    && highlight.detail == item.detail
                    && Set(highlight.evidenceIDs) == Set(ids)
            }
            if let matchedHighlight { claimedHighlightIDs.insert(matchedHighlight.id) }
            return DailyMatterLedgerEntry(id: matchedHighlight?.id ?? UUID(), topic: item.topic, topicID: item.topicID, kind: kind, status: item.status ?? "unknown", section: item.section,
                title: item.title, detail: item.detail, ownedByUser: item.ownedByUser ?? false, quotes: quotes, evidenceIDs: ids,
                occurredAt: related.map(\.recordedAt).min(), category: item.category, cognitionHint: item.cognitionHint)
        }
        return report
    }
    func weeklyReport(period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope, in state: RecallState, now: Date = .now) -> WeeklyReport {
        let rows = items.compactMap { item -> ReviewItem? in
            guard let section = ReviewSection(rawValue: item.section) else { return nil }
            let evidence = facts.filter { item.factIDs.contains($0.id) }.sorted { $0.recordedAt < $1.recordedAt }
            let excerpts = evidence.map { fact in
                ReviewExcerpt(id: MatterEvidence.eventID(source: fact.sourceIDs.first ?? UUID(), topic: fact.id, ordinal: 0),
                    date: fact.recordedAt, text: fact.detail, status: Self.status(fact.status), sourceIDs: fact.sourceIDs,
                    eventTimeKnown: false)
            }
            let prefix = item.kind == "reference" && item.ownedByUser == false ? "reference:model:" : "model:"
            var row = ReviewItem(id: prefix + CaptureUnderstandingEngine.digest(item.section + item.title + item.factIDs.joined()),
                title: item.title, category: item.category.flatMap(ReviewCategory.init(rawValue:))
                    ?? (template.kind.requiresWorkScope ? .work : template.kind == .learning ? .learning : .unclassified),
                section: section, previous: nil, excerpts: excerpts, featuredIDs: excerpts.map(\.id), nextAction: nil, nextActionSourceIDs: [], narrative: ReviewNarrative(title: item.title, summary: item.detail, evidenceIDs: excerpts.map(\.id)))
            row.reviewTopicID = item.topicID
            row.interpretation = item.interpretation
            return row
        }
        var report = WeeklyReport(createdAt: now, updatedAt: now, period: period, template: template, scope: scope,
            items: rows, sourceVersions: sourceVersions, modelAssisted: true)
        report.modelCoverage = coverage; report.modelOverview = overview
        report.dailySynthesisVersion = dailySynthesisVersion
        report.digestTopicIDs = rows.map(\.id); report.feedbackRevision = SummaryFeedbackLearning.revision(in: state)
        report.topicGrouping = dailySynthesisVersion == nil ? state.topicGroups : nil
        return report
    }
    private static func status(_ value: String) -> WorkEpisodeStatus {
        switch value {
        case "completed": .completed
        case "pending": .pending
        case "inProgress", "progressed": .progressed
        case "blocked": .blocked
        default: .explored
        }
    }
}

public struct TopicReviewPoint: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
    public var section: String
    public var sourceIDs: [UUID]
}
public struct TopicModelReview: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var overview: String
    public var points: [TopicReviewPoint]
    public var sourceVersions: [UUID: String]
    public var coverage: ModelReviewCoverage
    public var inputFingerprint: String? = nil
    public init(topicID: String, result: ModelReviewResult, now: Date = .now) {
        id = topicID; createdAt = now; overview = result.overview; sourceVersions = result.sourceVersions; coverage = result.coverage
        points = result.items.map { TopicReviewPoint(title: $0.title, detail: $0.detail, section: $0.section, sourceIDs: result.sourceIDs(for: $0)) }
    }
    public func sourcesUnchanged(in state: RecallState) -> Bool {
        !sourceVersions.isEmpty && sourceVersions.allSatisfy { id, version in
            WeeklyReviewEngine.sourceVersion(id: id, state: state) == version
                && state.captures.contains { $0.id == id && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }
        }
    }
}

extension FileMemoryStore {
    public func commitTopicReview(_ report: TopicModelReview) throws {
        try Task.checkCancellation()
        guard report.sourcesUnchanged(in: state) else { throw ModelReviewError.changed }
        let before = state
        state.topicReviews.removeAll { $0.id == report.id }; state.topicReviews.append(report)
        do { try Task.checkCancellation(); try persistReviewState() } catch { state = before; throw error }
    }
}
