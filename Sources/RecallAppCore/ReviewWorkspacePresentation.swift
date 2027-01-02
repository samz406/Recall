import Foundation
import RecallKit
import SwiftUI

/// Ephemeral @MainActor presentation snapshots for the Daily / Weekly review workspace.
/// Keyed by `todaySourceRevision` so any state mutation (edit, correction, deletion, restore)
/// invalidates cached projections immediately on the next render, while switching between
/// Daily and Weekly reuses prepared presentation data in O(1).
@MainActor
package final class ReviewPresentationCache {
    package struct StateKey: Equatable {
        package let inputsRevision: UInt64
        package let language: String
    }

    package struct MinuteStateKey: Equatable {
        package let inputsRevision: UInt64
        package let minuteBucket: Int
        package let language: String
    }

    package struct DailyRowMeta {
        package let title: String
        package let keywords: String
    }

    package struct DailyListSnapshot {
        package let summaries: [DailySummary]
        package let byID: [UUID: DailySummary]
        package let indexByID: [UUID: Int]
        package let reviewDays: Set<Date>
        package let recordedDays: Set<Date>
        package let recordCountsByDay: [Date: Int]
        package let eligibleCaptureIDsByDay: [Date: Set<UUID>]
        package let rowMeta: [UUID: DailyRowMeta]
        package let liveCaptureIDs: Set<UUID>
    }

    package struct DailyDetailSnapshot {
        package let dayTitle: String
        package let updatedStamp: String
        package let cleanedOverview: String?
        package let changes: [UUID: String]
        package let rowsBySection: [DailySummarySection: [DailySummaryItem]]
        package let hasRows: Bool
        package let completedActions: [DailySummaryItem]
        package let additionalLedgerEntries: [DailyMatterLedgerEntry]
        package let highlightedDetails: [UUID: AttributedString]
        package let liveEvidenceCounts: [UUID: Int]
        package let uncoveredCaptureCount: Int
    }

    package struct WeeklyRowMeta {
        package let title: String
        package let detail: String
        package let warning: String?

        init(report: WeeklyReport, number: Int, count: Int) {
            title = report.period.compactLabel
            let suffix = count > 1 ? RecallLocalization.both(" · 第 \(number)/\(count) 版", " · v\(number)/\(count)") : ""
            detail = report.displayName + suffix
            if !report.isReadable {
                warning = RecallLocalization.both("待更新", "Needs update")
            } else if !report.hasReadableBody {
                warning = RecallLocalization.both("无正文", "No body")
            } else {
                warning = nil
            }
        }
    }

    package struct WeeklyListSnapshot {
        package let groups: [ReviewVersionGroup]
        package let groupByReportID: [UUID: ReviewVersionGroup]
        package let byID: [UUID: WeeklyReport]
        package let defaultReportID: UUID?
        package let rowMeta: [UUID: WeeklyRowMeta]

        /// Keep grouping and batch operations on the latest report. Only the active row follows the reader.
        package func row(for group: ReviewVersionGroup, selectedID: UUID?) -> (report: WeeklyReport, meta: WeeklyRowMeta) {
            let latest = group.latest
            let count = group.versions.count
            if let selectedID, selectedID != latest.id, groupByReportID[selectedID]?.id == group.id,
               let report = byID[selectedID], let number = group.number(of: selectedID) {
                return (report, WeeklyRowMeta(report: report, number: number, count: count))
            }
            return (latest, rowMeta[latest.id] ?? WeeklyRowMeta(report: latest, number: count, count: count))
        }
    }

    package struct WeeklyDetailSnapshot {
        package let displayName: String
        package let glanceSentence: String?
        package let refreshedPeriod: ReviewPeriod
        package let gaps: PeriodReviewFromDaily.DayGaps
        package let hasNoBody: Bool
        package let readingOverview: String
        package let readingRows: [ReviewDigestRow]
        package let rowsBySection: [ReviewSection: [ReviewDigestRow]]
        package let collapsedReferenceRows: [ReviewDigestRow]
        package let supplementaryCount: Int
        package let coveredDayCount: Int
        package let relatedReviews: [PeriodReviewConnection]
    }

    fileprivate struct WeeklyBodySnapshot {
        let displayName: String
        let glanceSentence: String?
        let hasNoBody: Bool
        let readingOverview: String
        let readingRows: [ReviewDigestRow]
        let rowsBySection: [ReviewSection: [ReviewDigestRow]]
        let collapsedReferenceRows: [ReviewDigestRow]
        let supplementaryCount: Int
        let coveredDayCount: Int
        let relatedReviews: [PeriodReviewConnection]
    }

    fileprivate var dailyList: (key: StateKey, snapshot: DailyListSnapshot)?
    fileprivate var dailyDetailsKey: StateKey?
    fileprivate var dailyDetails: [UUID: DailyDetailSnapshot] = [:]

    fileprivate var weeklyList: (key: StateKey, snapshot: WeeklyListSnapshot)?
    fileprivate var weeklyBodiesKey: StateKey?
    fileprivate var weeklyBodies: [UUID: WeeklyBodySnapshot] = [:]
    fileprivate var weeklyConnectionIndex: PeriodReviewConnection.Index?
    fileprivate var weeklyDetailsKey: MinuteStateKey?
    fileprivate var weeklyDetails: [UUID: WeeklyDetailSnapshot] = [:]
}

@MainActor
extension RecallAppModel {
    private var currentLanguageKey: String {
        UserDefaults.standard.string(forKey: RecallLocalization.languageKey) ?? "system"
    }

    package func dailyReviewsListSnapshot() -> ReviewPresentationCache.DailyListSnapshot {
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todaySourceRevision,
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
        let calendar = Calendar.current
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        var correctedDates: [UUID: Date] = [:]
        for correction in state.matterCorrections where !correction.isTopicCompletion && correction.kind == .eventDate {
            if let date = correction.eventAt {
                for id in correction.evidenceIDs { correctedDates[id] = date }
            }
        }
        var eligibleCaptureIDsByDay: [Date: Set<UUID>] = [:]
        for capture in state.captures {
            guard live.contains(capture.id),
                  !invalid.contains(capture.id),
                  capture.eventTemplate != .dailyReview,
                  capture.memoryDirective == nil,
                  capture.isMemoryEvidenceArchive != true else { continue }
            let body = capture.correctedText ?? capture.ocrText
            let hasBody = body.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            let hasNote = capture.userNote?.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
            guard hasBody || hasNote else { continue }
            let bucket = calendar.startOfDay(for: correctedDates[capture.id] ?? capture.createdAt)
            eligibleCaptureIDsByDay[bucket, default: []].insert(capture.id)
        }
        let recordedDays = Set(eligibleCaptureIDsByDay.keys)
        let recordCountsByDay = eligibleCaptureIDsByDay.mapValues(\.count)

        let snapshot = ReviewPresentationCache.DailyListSnapshot(
            summaries: sorted,
            byID: byID,
            indexByID: indexByID,
            reviewDays: reviewDays,
            recordedDays: recordedDays,
            recordCountsByDay: recordCountsByDay,
            eligibleCaptureIDsByDay: eligibleCaptureIDsByDay,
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

    // Compare only unambiguous, owned items from adjacent local days.
    private func dayChanges(_ rows: [DailySummaryItem], summary: DailySummary,
                            summaries: [DailySummary], live: Set<UUID>) -> [UUID: String] {
        let calendar = Calendar.current
        guard let day = calendar.date(byAdding: .day, value: -1, to: summary.day),
              let prior = summaries.first(where: { calendar.isDate($0.day, inSameDayAs: day) }) else { return [:] }
        let labels = [
            "blocked": RecallLocalization.both("受阻", "Blocked"),
            "pending": RecallLocalization.both("待处理", "Pending"),
            "progressed": RecallLocalization.both("推进中", "In progress"),
            "waiting": RecallLocalization.both("等待中", "Waiting"),
            "completed": RecallLocalization.both("已完成", "Done")
        ]
        func keyed(_ items: [DailySummaryItem]) -> [String: [DailySummaryItem]] {
            var result = [String: [DailySummaryItem]]()
            for row in items where row.section == .progress && !row.evidenceIDs.isEmpty && row.evidenceIDs.allSatisfy(live.contains) {
                let item = DailyReviewPresentation.resolvingStatus(row, in: state)
                guard let info = item.knowledge, info.ownedByUser, labels[info.status] != nil else { continue }
                let topic = info.topicID?.uuidString ?? DailyKnowledgeEngine.topicKey(info.topic ?? "")
                let feature = LocalBriefing.feature(item.title, topic: info.topic)
                guard !topic.isEmpty, !feature.isEmpty else { continue }
                result[topic + "|" + feature, default: []].append(item)
            }
            return result
        }
        let previous = keyed(DailyReviewPresentation.items(in: prior, state: state, liveCaptureIDs: live))
        var changes = [UUID: String]()
        for (key, group) in keyed(rows) where group.count == 1 {
            guard let old = previous[key], old.count == 1,
                  let before = old[0].knowledge.flatMap({ labels[$0.status] }),
                  let after = group[0].knowledge.flatMap({ labels[$0.status] }),
                  before != after, Set(old[0].evidenceIDs).isDisjoint(with: group[0].evidenceIDs) else { continue }
            changes[group[0].id] = RecallLocalization.both("较前一天  ", "Previous day  ") + before + " → " + after
        }
        return changes
    }

    func dailySummaryDetailSnapshot(for summary: DailySummary) -> ReviewPresentationCache.DailyDetailSnapshot {
        let listSnapshot = dailyReviewsListSnapshot()
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todaySourceRevision,
            language: currentLanguageKey
        )
        if reviewPresentationCache.dailyDetailsKey == key,
           let cached = reviewPresentationCache.dailyDetails[summary.id] {
            return cached
        }

        let live = listSnapshot.liveCaptureIDs
        let rows = DailyReviewPresentation.items(in: summary, state: state, liveCaptureIDs: live)
        let changes = dayChanges(rows, summary: summary, summaries: listSnapshot.summaries, live: live)
        var rowsBySection: [DailySummarySection: [DailySummaryItem]] = [:]
        for section in DailySummarySection.displaySections {
            let filtered = rows.filter { $0.section == section }
            if !filtered.isEmpty {
                rowsBySection[section] = filtered.filter { changes[$0.id] != nil } + filtered.filter { changes[$0.id] == nil }
            }
        }

        let completed: [DailySummaryItem] = summary.items.compactMap { original in
            guard original.section == .actions, original.evidenceIDs.contains(where: live.contains) else { return nil }
            let isCompleted: Bool
            if original.knowledge?.status == "completed" {
                isCompleted = true
            } else if let action = DailyReviewPresentation.action(for: original, in: summary) {
                if action.status == .completed {
                    isCompleted = true
                } else if let reminder = DailyReviewPresentation.reminder(for: action, item: original, in: state),
                          reminder.status == .completed {
                    isCompleted = true
                } else {
                    isCompleted = false
                }
            } else {
                isCompleted = false
            }
            guard isCompleted else { return nil }
            var item = original
            item.title = DailySummaryContentFormatter.cleanDisplayText(item.title).trimmingCharacters(in: .whitespacesAndNewlines)
            item.detail = DailySummaryContentFormatter.cleanDisplayText(item.detail).trimmingCharacters(in: .whitespacesAndNewlines)
            return item
        }

        var highlighted: [UUID: AttributedString] = [:]
        var liveEvidenceCounts: [UUID: Int] = [:]
        highlighted.reserveCapacity(rows.count + completed.count)
        liveEvidenceCounts.reserveCapacity(rows.count + completed.count)
        for item in rows {
            if !item.detail.isEmpty { highlighted[item.id] = ReviewTextHighlight.attributed(item.detail) }
            liveEvidenceCounts[item.id] = Set(item.evidenceIDs.filter(live.contains)).count
        }
        for item in completed {
            if !item.detail.isEmpty && highlighted[item.id] == nil {
                highlighted[item.id] = ReviewTextHighlight.attributed(item.detail)
            }
            if liveEvidenceCounts[item.id] == nil {
                liveEvidenceCounts[item.id] = Set(item.evidenceIDs.filter(live.contains)).count
            }
        }

        let shownItems = rows + completed
        let additionalLedgerEntries: [DailyMatterLedgerEntry] = summary.ledger.compactMap { original in
            guard original.evidenceIDs.contains(where: live.contains),
                  !DailyReviewPresentation.key(original.title).isEmpty,
                  !shownItems.contains(where: { DailySummary.ledgerEntry(original, matches: $0) }) else { return nil }
            var entry = original
            entry.title = DailySummaryContentFormatter.cleanDisplayText(entry.title).trimmingCharacters(in: .whitespacesAndNewlines)
            entry.detail = DailySummaryContentFormatter.cleanDisplayText(entry.detail).trimmingCharacters(in: .whitespacesAndNewlines)
            return entry
        }
        for entry in additionalLedgerEntries where !entry.detail.isEmpty && highlighted[entry.id] == nil {
            highlighted[entry.id] = ReviewTextHighlight.attributed(entry.detail)
        }

        let summaryDay = Calendar.current.startOfDay(for: summary.day)
        let eligibleToday = listSnapshot.eligibleCaptureIDsByDay[summaryDay] ?? []
        let coveredIDs = Set(summary.sourceCaptureIDs)
        let uncoveredCaptureCount = eligibleToday.subtracting(coveredIDs).count

        let cleanedOverview: String?
        if let overview = summary.modelOverview, !overview.isEmpty {
            cleanedOverview = DailySummaryContentFormatter.cleanDisplayText(overview)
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
            changes: changes,
            rowsBySection: rowsBySection,
            hasRows: !rows.isEmpty,
            completedActions: completed,
            additionalLedgerEntries: additionalLedgerEntries,
            highlightedDetails: highlighted,
            liveEvidenceCounts: liveEvidenceCounts,
            uncoveredCaptureCount: uncoveredCaptureCount
        )
        reviewPresentationCache.dailyDetailsKey = key
        reviewPresentationCache.dailyDetails[summary.id] = detail
        return detail
    }

    package func weeklyReviewsListSnapshot() -> ReviewPresentationCache.WeeklyListSnapshot {
        let key = ReviewPresentationCache.StateKey(
            inputsRevision: todaySourceRevision,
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
            rowMeta[latest.id] = ReviewPresentationCache.WeeklyRowMeta(
                report: latest, number: group.versions.count, count: group.versions.count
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

    package func weeklyReportDetailSnapshot(for report: WeeklyReport, now: Date = .now) -> ReviewPresentationCache.WeeklyDetailSnapshot {
        let stateKey = ReviewPresentationCache.StateKey(
            inputsRevision: todaySourceRevision,
            language: currentLanguageKey
        )
        if reviewPresentationCache.weeklyBodiesKey != stateKey {
            reviewPresentationCache.weeklyBodiesKey = stateKey
            reviewPresentationCache.weeklyBodies.removeAll(keepingCapacity: true)
            reviewPresentationCache.weeklyConnectionIndex = PeriodReviewConnection.Index(
                reports: state.weeklyReports,
                registry: state.topicRegistry
            )
        }

        let minuteKey = ReviewPresentationCache.MinuteStateKey(
            inputsRevision: todaySourceRevision,
            minuteBucket: Int(now.timeIntervalSince1970 / 60),
            language: currentLanguageKey
        )
        if reviewPresentationCache.weeklyDetailsKey != minuteKey {
            reviewPresentationCache.weeklyDetailsKey = minuteKey
            reviewPresentationCache.weeklyDetails.removeAll(keepingCapacity: true)
        }
        if let cached = reviewPresentationCache.weeklyDetails[report.id] {
            return cached
        }

        let body: ReviewPresentationCache.WeeklyBodySnapshot
        if let cachedBody = reviewPresentationCache.weeklyBodies[report.id] {
            body = cachedBody
        } else {
            let glanceSentence = LocalBriefing.glance(report.period, in: state)?.sentence
            let digest = report.digestRows
            let separatesSupplementary = report.separatesSupplementaryRecords
            let readingRows = digest.filter { $0.item.interpretation?.role != .routine && (!separatesSupplementary || !$0.isSupplement) }
            let supplementaryCount = digest.count - readingRows.count
            let hasNoBody = report.isReadable && report.editedMarkdown == nil && readingRows.isEmpty

            let readingOverview: String
            if !report.isReadable {
                readingOverview = ""
            } else if supplementaryCount == 0 {
                readingOverview = DailySummaryContentFormatter.cleanDisplayText(report.overview)
            } else if readingRows.isEmpty {
                readingOverview = ""
            } else {
                let suppRows = digest.filter { $0.item.interpretation?.role == .routine || (separatesSupplementary && $0.isSupplement) }
                if let modelText = report.modelOverview?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !modelText.isEmpty,
                   !suppRows.contains(where: { !$0.item.title.isEmpty && modelText.contains($0.item.title) }) {
                    readingOverview = DailySummaryContentFormatter.cleanDisplayText(modelText)
                } else {
                    readingOverview = PeriodReviewFromDaily.naturalOverview(Array(readingRows.prefix(3).map(\.title)))
                }
            }

            let hasCustomNotesHeading = report.template.headings[ReviewSection.notes.rawValue]?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let primaryRows = readingRows.filter { !($0.item.section == .notes && $0.isSourceOnly) }
            let shouldCollapseReferences = !separatesSupplementary && !hasCustomNotesHeading && !primaryRows.isEmpty
            let collapsedReferenceRows = shouldCollapseReferences
                ? readingRows.filter { $0.item.section == .notes && $0.isSourceOnly }
                : []
            let mainRows = shouldCollapseReferences ? primaryRows : readingRows

            var rowsBySection: [ReviewSection: [ReviewDigestRow]] = [:]
            for section in report.template.sections {
                let items = mainRows.filter { $0.item.section == section }
                if !items.isEmpty {
                    rowsBySection[section] = items
                }
            }

            if reviewPresentationCache.weeklyConnectionIndex == nil {
                reviewPresentationCache.weeklyConnectionIndex = PeriodReviewConnection.Index(
                    reports: state.weeklyReports,
                    registry: state.topicRegistry
                )
            }
            let related = reviewPresentationCache.weeklyConnectionIndex!.find(for: report)
            let builtBody = ReviewPresentationCache.WeeklyBodySnapshot(
                displayName: report.displayName,
                glanceSentence: glanceSentence,
                hasNoBody: hasNoBody,
                readingOverview: readingOverview,
                readingRows: readingRows,
                rowsBySection: rowsBySection,
                collapsedReferenceRows: collapsedReferenceRows,
                supplementaryCount: supplementaryCount,
                coveredDayCount: report.coveredDayCount,
                relatedReviews: related
            )
            reviewPresentationCache.weeklyBodies[report.id] = builtBody
            body = builtBody
        }

        let refreshed = Self.refreshedPeriod(for: report, now: now)
        let gaps = PeriodReviewFromDaily.gaps(in: state, period: refreshed, now: now)

        let detail = ReviewPresentationCache.WeeklyDetailSnapshot(
            displayName: body.displayName,
            glanceSentence: body.glanceSentence,
            refreshedPeriod: refreshed,
            gaps: gaps,
            hasNoBody: body.hasNoBody,
            readingOverview: body.readingOverview,
            readingRows: body.readingRows,
            rowsBySection: body.rowsBySection,
            collapsedReferenceRows: body.collapsedReferenceRows,
            supplementaryCount: body.supplementaryCount,
            coveredDayCount: body.coveredDayCount,
            relatedReviews: body.relatedReviews
        )
        reviewPresentationCache.weeklyDetails[report.id] = detail
        return detail
    }

    private static func refreshedPeriod(for report: WeeklyReport, now: Date) -> ReviewPeriod {
        let todayStart = report.period.calendar.startOfDay(for: now)
        guard report.period.end > todayStart, report.period.end < now else { return report.period }
        var candidate = report.period
        candidate.end = now
        return candidate.isValid ? candidate : report.period
    }

    private static func dailyKeywords(for summary: DailySummary) -> String {
        var seen = Set<String>()
        var words: [String] = []
        for item in summary.items where item.section.canonical == .progress {
            let rawWord = item.knowledge?.topic ?? item.title
            let word = DailySummaryContentFormatter.cleanDisplayText(rawWord).trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty, seen.insert(word).inserted {
                words.append(word)
                if words.count == 2 { break }
            }
        }
        return words.isEmpty ? "查看当天回顾" : words.joined(separator: " · ")
    }

    func resolveTopicFileID(topicID: UUID?, topicName: String?) -> String? {
        let lookup = matterFileLookupTable()
        if let topicID {
            let directID = "topic:" + topicID.uuidString
            if let file = lookup[directID] { return file.id }
        }
        if let topicName {
            let trimmed = topicName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if let registered = state.topicRegistry.topic(forName: trimmed) {
                    let regID = "topic:" + registered.id.uuidString
                    if let file = lookup[regID] { return file.id }
                }
                let canonical = "topic:" + DailyKnowledgeEngine.canonicalKey(trimmed, aliases: state.topicAliases)
                if let file = lookup[canonical] { return file.id }
                let targetKey = DailyKnowledgeEngine.topicKey(trimmed)
                return lookup["title:" + targetKey]?.id
            }
        }
        return nil
    }
}
