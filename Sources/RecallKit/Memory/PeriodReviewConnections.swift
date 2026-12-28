import Foundation

public struct PeriodReviewConnection: Identifiable, Sendable {
    public let id: String
    public let currentTitle: String
    public let priorTitle: String
    public let priorReportID: UUID
    public let priorPeriod: ReviewPeriod
    public let priorReportTitle: String
    public let currentStatus: WorkEpisodeStatus?
    public let previousStatus: WorkEpisodeStatus?
    public let currentSection: ReviewSection
    public let previousSection: ReviewSection
    public let currentSectionTitle: String
    public let previousSectionTitle: String

    /// Pre-indexed comparable items across all readable weekly reports for a given state revision,
    /// avoiding repeated `ReviewDigest.rows` evaluation across 12 candidate reports on every render.
    package struct Index: Sendable {
        fileprivate struct PreparedItem: Sendable {
            let item: ReviewItem
            let topic: String?
            let trimmedTitle: String
            let status: WorkEpisodeStatus?
        }

        fileprivate struct PreparedReport: Sendable {
            let report: WeeklyReport
            let items: [PreparedItem]
        }

        private let latestReadableGroups: [WeeklyReport]
        private var preparedByReportID: [UUID: [PreparedItem]] = [:]
        private let registry: TopicRegistry

        package init(reports: [WeeklyReport], registry: TopicRegistry) {
            self.registry = registry
            let readableUnedited = reports.filter { $0.isReadable && $0.editedMarkdown == nil }
            self.latestReadableGroups = ReviewVersionGroup.groups(readableUnedited).map(\.latest).sorted {
                $0.period.end == $1.period.end ? $0.createdAt > $1.createdAt : $0.period.end > $1.period.end
            }
        }

        private mutating func preparedItems(for report: WeeklyReport) -> [PreparedItem] {
            if let hit = preparedByReportID[report.id] { return hit }
            let built = PeriodReviewConnection.comparableItems(report).map { item in
                PreparedItem(
                    item: item,
                    topic: PeriodReviewConnection.topicID(item, registry: registry),
                    trimmedTitle: item.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    status: PeriodReviewConnection.latestStatus(item)
                )
            }
            preparedByReportID[report.id] = built
            return built
        }

        package mutating func find(for report: WeeklyReport) -> [PeriodReviewConnection] {
            guard report.isReadable, report.editedMarkdown == nil else { return [] }
            var candidates: [PreparedReport] = []
            candidates.reserveCapacity(12)
            for candidate in latestReadableGroups where candidate.period.end <= report.period.start {
                candidates.append(PreparedReport(report: candidate, items: preparedItems(for: candidate)))
                if candidates.count == 12 { break }
            }
            guard !candidates.isEmpty else { return [] }
            let currentItems = preparedItems(for: report)
            var result: [PeriodReviewConnection] = []
            var seen: Set<String> = []
            for current in currentItems {
                guard !current.trimmedTitle.isEmpty, seen.insert(current.topic ?? current.trimmedTitle).inserted else { continue }
                for candidate in candidates {
                    let sameScope = report.template.id == candidate.report.template.id && report.scope == candidate.report.scope
                    var matched: PreparedItem?
                    var matchCount = 0
                    for prev in candidate.items {
                        let isMatch: Bool
                        if let topic = current.topic, let previousTopic = prev.topic {
                            isMatch = (topic == previousTopic)
                        } else {
                            isMatch = sameScope && current.item.category == prev.item.category && current.trimmedTitle == prev.trimmedTitle
                        }
                        if isMatch {
                            matchCount += 1
                            matched = prev
                            if matchCount > 1 { break }
                        }
                    }
                    guard matchCount == 1, let previous = matched else { continue }
                    result.append(PeriodReviewConnection(
                        id: current.item.id,
                        currentTitle: current.item.displayTitle,
                        priorTitle: previous.item.displayTitle,
                        priorReportID: candidate.report.id,
                        priorPeriod: candidate.report.period,
                        priorReportTitle: candidate.report.displayName,
                        currentStatus: current.status,
                        previousStatus: previous.status,
                        currentSection: current.item.section,
                        previousSection: previous.item.section,
                        currentSectionTitle: report.heading(current.item.section),
                        previousSectionTitle: candidate.report.heading(previous.item.section)
                    ))
                    break
                }
                if result.count == 4 { break }
            }
            return result
        }
    }

    /// Compare recorded states across non-overlapping periods. Older reports
    /// without stable topic IDs can match by an exact title within the same scope.
    public static func find(for report: WeeklyReport, among reports: [WeeklyReport], registry: TopicRegistry) -> [Self] {
        var index = Index(reports: reports, registry: registry)
        return index.find(for: report)
    }

    fileprivate static func comparableItems(_ report: WeeklyReport) -> [ReviewItem] {
        report.readingRows.filter { !$0.isSourceOnly && $0.item.section != .notes }.map(\.item)
    }

    fileprivate static func topicID(_ item: ReviewItem, registry: TopicRegistry) -> String? {
        if let id = item.reviewTopicID { return registry.canonicalID("topic:" + id.uuidString) }
        guard item.id.hasPrefix("topic:") else { return nil }
        return registry.resolvedTopic(id: item.id).map { "topic:" + $0.id.uuidString }
    }

    fileprivate static func latestStatus(_ item: ReviewItem) -> WorkEpisodeStatus? {
        item.excerpts.max(by: { $0.date < $1.date })?.status
    }
}
