import Foundation
import RecallKit
import SwiftUI

/// Ephemeral @MainActor presentation snapshots for the Daily / Weekly review workspace.
/// Keyed by `todayInputsRevision` so any state mutation (edit, correction, deletion, restore)
/// invalidates cached projections immediately on the next render, while switching between
/// Daily and Weekly reuses prepared presentation data in O(1).
@MainActor
final class ReviewPresentationCache {
    struct StateKey: Equatable {
        let inputsRevision: UInt64
        let language: String
    }

    struct MinuteStateKey: Equatable {
        let inputsRevision: UInt64
        let minuteBucket: Int
        let language: String
    }

    struct DailyRowMeta {
        let title: String
        let keywords: String
    }

    struct DailyListSnapshot {
        let summaries: [DailySummary]
        let byID: [UUID: DailySummary]
        let indexByID: [UUID: Int]
        let reviewDays: Set<Date>
        let rowMeta: [UUID: DailyRowMeta]
        let liveCaptureIDs: Set<UUID>
    }

    struct DailyDetailSnapshot {
        let dayTitle: String
        let updatedStamp: String
        let cleanedOverview: String?
        let rowsBySection: [DailySummarySection: [DailySummaryItem]]
        let hasRows: Bool
        let completedActions: [DailySummaryItem]
        let highlightedDetails: [UUID: AttributedString]
    }

    struct WeeklyRowMeta {
        let title: String
        let detail: String
        let warning: String?
    }

    struct WeeklyListSnapshot {
        let groups: [ReviewVersionGroup]
        let groupByReportID: [UUID: ReviewVersionGroup]
        let byID: [UUID: WeeklyReport]
        let defaultReportID: UUID?
        let rowMeta: [UUID: WeeklyRowMeta]
    }

    struct WeeklyDetailSnapshot {
        let displayName: String
        let periodLabel: String
        let glanceSentence: String?
        let refreshedPeriod: ReviewPeriod
        let gaps: PeriodReviewFromDaily.DayGaps
        let hasNoBody: Bool
        let readingOverview: String
        let readingRows: [ReviewDigestRow]
        let rowsBySection: [ReviewSection: [ReviewDigestRow]]
        let supplementaryCount: Int
        let coveredDayCount: Int
    }

    fileprivate var dailyList: (key: StateKey, snapshot: DailyListSnapshot)?
    fileprivate var dailyDetailsKey: StateKey?
    fileprivate var dailyDetails: [UUID: DailyDetailSnapshot] = [:]

    fileprivate var weeklyList: (key: StateKey, snapshot: WeeklyListSnapshot)?
    fileprivate var weeklyDetailsKey: MinuteStateKey?
    fileprivate var weeklyDetails: [UUID: WeeklyDetailSnapshot] = [:]
}

@MainActor
extension RecallAppModel {
    private var currentLanguageKey: String {
        UserDefaults.standard.string(forKey: RecallLocalization.languageKey) ?? "system"
    }

    func dailyReviewsListSnapshot() -> ReviewPresentationCache.DailyListSnapshot {
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todayInputsRevision,
            language: currentLanguageKey
        )
        if let cached = reviewPresentationCache.dailyList, cached.key == key {
            return cached.snapshot
        }
        let sorted = state.dailySummaries.sorted { $0.day > $1.day }
        var byID: [UUID: DailySummary] = [:]
        var indexByID: [UUID: Int] = [:]
        var reviewDays = Set<Date>()
        var rowMeta: [UUID: ReviewPresentationCache.DailyRowMeta] = [:]
        byID.reserveCapacity(sorted.count)
        indexByID.reserveCapacity(sorted.count)
        reviewDays.reserveCapacity(sorted.count)
        rowMeta.reserveCapacity(sorted.count)

        for (index, summary) in sorted.enumerated() {
            byID[summary.id] = summary
            indexByID[summary.id] = index
            reviewDays.insert(summary.day)
            rowMeta[summary.id] = ReviewPresentationCache.DailyRowMeta(
                title: summary.day.formatted(.dateTime.month().day().weekday()),
                keywords: Self.dailyKeywords(for: summary)
            )
        }

        let live = DailyReviewPresentation.liveCaptureIDs(in: state)
        let snapshot = ReviewPresentationCache.DailyListSnapshot(
            summaries: sorted,
            byID: byID,
            indexByID: indexByID,
            reviewDays: reviewDays,
            rowMeta: rowMeta,
            liveCaptureIDs: live
        )
        reviewPresentationCache.dailyList = (key, snapshot)
        if reviewPresentationCache.dailyDetailsKey != key {
            reviewPresentationCache.dailyDetailsKey = key
            reviewPresentationCache.dailyDetails.removeAll(keepingCapacity: true)
        }
        return snapshot
    }

    func dailySummaryDetailSnapshot(for summary: DailySummary) -> ReviewPresentationCache.DailyDetailSnapshot {
        let listSnapshot = dailyReviewsListSnapshot()
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todayInputsRevision,
            language: currentLanguageKey
        )
        if reviewPresentationCache.dailyDetailsKey == key,
           let cached = reviewPresentationCache.dailyDetails[summary.id] {
            return cached
        }

        let live = listSnapshot.liveCaptureIDs
        let rows = DailyReviewPresentation.items(in: summary, state: state, liveCaptureIDs: live)
        var rowsBySection: [DailySummarySection: [DailySummaryItem]] = [:]
        for section in DailySummarySection.displaySections {
            let filtered = rows.filter { $0.section == section }
            if !filtered.isEmpty {
                rowsBySection[section] = filtered
            }
        }

        let completed = summary.items.filter { item in
            guard item.section == .actions, item.evidenceIDs.contains(where: live.contains) else { return false }
            if item.knowledge?.status == "completed" { return true }
            if let action = DailyReviewPresentation.action(for: item, in: summary) {
                if action.status == .completed { return true }
                if let reminder = DailyReviewPresentation.reminder(for: action, item: item, in: state),
                   reminder.status == .completed {
                    return true
                }
            }
            return false
        }

        var highlighted: [UUID: AttributedString] = [:]
        highlighted.reserveCapacity(rows.count + completed.count)
        for item in rows where !item.detail.isEmpty {
            highlighted[item.id] = ReviewTextHighlight.attributed(item.detail)
        }
        for item in completed where !item.detail.isEmpty && highlighted[item.id] == nil {
            highlighted[item.id] = ReviewTextHighlight.attributed(item.detail)
        }

        let cleanedOverview: String?
        if let overview = summary.modelOverview, !overview.isEmpty {
            cleanedOverview = DailySummaryContentFormatter.removingMarkdownEmphasisMarkers(
                from: DailySummaryContentFormatter.removingCitationMarkers(from: overview)
            )
        } else {
            cleanedOverview = nil
        }

        let detail = ReviewPresentationCache.DailyDetailSnapshot(
            dayTitle: summary.day.formatted(.dateTime.month().day().weekday()),
            updatedStamp: RecallLocalization.text("更新于 ")
                + summary.createdAt.formatted(date: .omitted, time: .shortened)
                + " · "
                + RecallLocalization.text("已保存"),
            cleanedOverview: cleanedOverview,
            rowsBySection: rowsBySection,
            hasRows: !rows.isEmpty,
            completedActions: completed,
            highlightedDetails: highlighted
        )
        reviewPresentationCache.dailyDetailsKey = key
        reviewPresentationCache.dailyDetails[summary.id] = detail
        return detail
    }

    func weeklyReviewsListSnapshot() -> ReviewPresentationCache.WeeklyListSnapshot {
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todayInputsRevision,
            language: currentLanguageKey
        )
        if let cached = reviewPresentationCache.weeklyList, cached.key == key {
            return cached.snapshot
        }

        let reports = state.weeklyReports
        let groups = ReviewVersionGroup.groups(reports)
        var groupByReportID: [UUID: ReviewVersionGroup] = [:]
        var byID: [UUID: WeeklyReport] = [:]
        var rowMeta: [UUID: ReviewPresentationCache.WeeklyRowMeta] = [:]
        byID.reserveCapacity(reports.count)
        groupByReportID.reserveCapacity(reports.count)
        rowMeta.reserveCapacity(groups.count)

        for report in reports {
            byID[report.id] = report
        }
        for group in groups {
            for version in group.versions {
                groupByReportID[version.id] = group
            }
            let latest = group.latest
            let versionSuffix = group.versions.count > 1
                ? RecallLocalization.both(" · 第 \(group.versions.count) 版", " · v\(group.versions.count)")
                : ""
            let warning: String?
            if !latest.isReadable {
                warning = "待更新"
            } else if !latest.hasReadableBody {
                warning = RecallLocalization.both("无正文", "No body")
            } else {
                warning = nil
            }
            rowMeta[latest.id] = ReviewPresentationCache.WeeklyRowMeta(
                title: latest.displayName,
                detail: latest.period.label + versionSuffix,
                warning: warning
            )
        }

        let defaultReportID = reports.first(where: \.isReadable)?.id ?? reports.first?.id
        let snapshot = ReviewPresentationCache.WeeklyListSnapshot(
            groups: groups,
            groupByReportID: groupByReportID,
            byID: byID,
            defaultReportID: defaultReportID,
            rowMeta: rowMeta
        )
        reviewPresentationCache.weeklyList = (key, snapshot)
        return snapshot
    }

    func weeklyReportDetailSnapshot(for report: WeeklyReport, now: Date = .now) -> ReviewPresentationCache.WeeklyDetailSnapshot {
        let key = ReviewPresentationCache.MinuteStateKey(
            inputsRevision: todayInputsRevision,
            minuteBucket: Int(now.timeIntervalSince1970 / 60),
            language: currentLanguageKey
        )
        if reviewPresentationCache.weeklyDetailsKey != key {
            reviewPresentationCache.weeklyDetailsKey = key
            reviewPresentationCache.weeklyDetails.removeAll(keepingCapacity: true)
        }
        if let cached = reviewPresentationCache.weeklyDetails[report.id] {
            return cached
        }

        let refreshed = Self.refreshedPeriod(for: report, now: now)
        let gaps = PeriodReviewFromDaily.gaps(in: state, period: refreshed, now: now)
        let glanceSentence = LocalBriefing.glance(report.period, in: state)?.sentence

        let digest = report.digestRows
        let separatesSupplementary = report.separatesSupplementaryRecords
        let readingRows = separatesSupplementary ? digest.filter { $0.item.section != .notes } : digest
        let supplementaryCount = separatesSupplementary ? (digest.count - readingRows.count) : 0
        let hasNoBody = report.isReadable && report.editedMarkdown == nil && readingRows.isEmpty

        let readingOverview: String
        if !report.isReadable {
            readingOverview = ""
        } else if supplementaryCount > 0 {
            let titles = readingRows.prefix(3).map(\.title)
            readingOverview = titles.isEmpty
                ? ""
                : RecallLocalization.both("本期重点：", "Period highlights: ") + titles.joined(separator: "；") + "。"
        } else {
            readingOverview = report.overview
        }

        var rowsBySection: [ReviewSection: [ReviewDigestRow]] = [:]
        for section in report.template.sections {
            let items = readingRows.filter { $0.item.section == section }
            if !items.isEmpty {
                rowsBySection[section] = items
            }
        }

        let detail = ReviewPresentationCache.WeeklyDetailSnapshot(
            displayName: report.displayName,
            periodLabel: report.period.label,
            glanceSentence: glanceSentence,
            refreshedPeriod: refreshed,
            gaps: gaps,
            hasNoBody: hasNoBody,
            readingOverview: readingOverview,
            readingRows: readingRows,
            rowsBySection: rowsBySection,
            supplementaryCount: supplementaryCount,
            coveredDayCount: report.coveredDayCount
        )
        reviewPresentationCache.weeklyDetails[report.id] = detail
        return detail
    }

    private static func refreshedPeriod(for report: WeeklyReport, now: Date) -> ReviewPeriod {
        let todayStart = report.period.calendar.startOfDay(for: now)
        guard report.period.end > todayStart, report.period.end < now else { return report.period }
        let candidate = ReviewPeriod(start: report.period.start, end: now, timeZoneIdentifier: report.period.timeZoneIdentifier)
        return candidate.isValid ? candidate : report.period
    }

    private static func dailyKeywords(for summary: DailySummary) -> String {
        var seen = Set<String>()
        var words: [String] = []
        for item in summary.items where item.section.canonical == .progress {
            let word = item.knowledge?.topic ?? item.title
            if !word.isEmpty, seen.insert(word).inserted {
                words.append(word)
                if words.count == 2 { break }
            }
        }
        return words.isEmpty ? "查看当天回顾" : words.joined(separator: " · ")
    }
}
