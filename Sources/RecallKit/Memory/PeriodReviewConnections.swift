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

    /// Compare recorded states across non-overlapping periods. Older reports
    /// without stable topic IDs can match by an exact title within the same scope.
    public static func find(for report: WeeklyReport, among reports: [WeeklyReport], registry: TopicRegistry) -> [Self] {
        guard report.isReadable, report.editedMarkdown == nil else { return [] }
        let prior = reports.filter {
            $0.isReadable && $0.editedMarkdown == nil && $0.period.end <= report.period.start
        }
        let newestPerPeriod = ReviewVersionGroup.groups(prior).map(\.latest).sorted {
            $0.period.end == $1.period.end ? $0.createdAt > $1.createdAt : $0.period.end > $1.period.end
        }
        let candidates = newestPerPeriod.prefix(12).map { prior in
            (report: prior, items: comparableItems(prior))
        }
        guard !candidates.isEmpty else { return [] }
        var result: [Self] = []
        var seen: Set<String> = []
        for current in comparableItems(report) {
            let topic = topicID(current, registry: registry)
            let title = current.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, seen.insert(topic ?? title).inserted else { continue }
            for candidate in candidates {
                let sameScope = report.template.id == candidate.report.template.id && report.scope == candidate.report.scope
                let matches = candidate.items.filter { item in
                    let previousTopic = topicID(item, registry: registry)
                    if let topic, let previousTopic { return topic == previousTopic }
                    return sameScope && current.category == item.category
                        && title == item.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard matches.count == 1, let previous = matches.first else { continue }
                result.append(Self(
                    id: current.id, currentTitle: current.displayTitle, priorTitle: previous.displayTitle,
                    priorReportID: candidate.report.id, priorPeriod: candidate.report.period,
                    priorReportTitle: candidate.report.displayName,
                    currentStatus: latestStatus(current), previousStatus: latestStatus(previous),
                    currentSection: current.section, previousSection: previous.section,
                    currentSectionTitle: report.heading(current.section), previousSectionTitle: candidate.report.heading(previous.section)
                ))
                break
            }
            if result.count == 4 { break }
        }
        return result
    }

    private static func comparableItems(_ report: WeeklyReport) -> [ReviewItem] {
        report.readingRows.filter { !$0.isSourceOnly && $0.item.section != .notes }.map(\.item)
    }

    private static func topicID(_ item: ReviewItem, registry: TopicRegistry) -> String? {
        if let id = item.reviewTopicID { return registry.canonicalID("topic:" + id.uuidString) }
        guard item.id.hasPrefix("topic:") else { return nil }
        return registry.resolvedTopic(id: item.id).map { "topic:" + $0.id.uuidString }
    }

    private static func latestStatus(_ item: ReviewItem) -> WorkEpisodeStatus? {
        item.excerpts.max(by: { $0.date < $1.date })?.status
    }
}
