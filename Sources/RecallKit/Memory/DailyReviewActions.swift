import Foundation

/// One presentation pass: model-validated rows must not be erased by legacy action heuristics.
public enum DailyReviewPresentation {
    public static func key(_ text: String) -> String {
        DailySummaryContentFormatter.cleanDisplayText(text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }
    /// The user's own "mark done" corrections that cover this item. Newest last.
    public static func manualCompletions(for item: DailySummaryItem, in state: RecallState) -> [MatterCorrection] {
        let sources = Set(item.evidenceIDs)
        guard !sources.isEmpty else { return [] }
        return state.matterCorrections.filter {
            $0.kind == .completed && !$0.isTopicCompletion && !sources.isDisjoint(with: $0.evidenceIDs)
        }
    }
    /// What the page shows. A manual completion overrides the model's status for a progress item, so the
    /// badge, the "unresolved" group and the weekly review all read the same answer. Actions already
    /// have their own completion flow and are left alone.
    public static func effectiveStatus(of item: DailySummaryItem, in state: RecallState) -> String? {
        if item.section.canonical == .progress, !manualCompletions(for: item, in: state).isEmpty { return "completed" }
        return item.knowledge?.status
    }
    /// Same item with its displayed status resolved. Only the status changes; the stored review is untouched.
    public static func resolvingStatus(_ item: DailySummaryItem, in state: RecallState) -> DailySummaryItem {
        guard let status = effectiveStatus(of: item, in: state), status != item.knowledge?.status else { return item }
        var copy = item
        copy.knowledge?.status = status
        return copy
    }
    /// A progress item the day's own record marks as blocked is an unresolved problem, not a result.
    /// This is a display split only: the stored section stays `progress`, so saved reviews, topics and
    /// reminders are unchanged and the split can be removed without a migration.
    public static func isUnresolved(_ item: DailySummaryItem) -> Bool {
        item.section.canonical == .progress && item.knowledge?.status == "blocked"
    }
    /// Splits the progress rows into results and unresolved problems, keeping their order.
    public static func splittingUnresolved(_ rows: [DailySummaryItem]) -> (progress: [DailySummaryItem], unresolved: [DailySummaryItem]) {
        (rows.filter { !isUnresolved($0) }, rows.filter(isUnresolved))
    }
    public static func action(for item: DailySummaryItem, in summary: DailySummary) -> DailySummaryTodo? {
        if let id = item.actionCandidateID, let action = summary.todos.first(where: { $0.id == id }) { return action }
        let matches = summary.todos.filter { !key(item.title).isEmpty && key($0.title) == key(item.title) }
        return matches.count == 1 ? matches[0] : nil
    }
    public static func reminder(for action: DailySummaryTodo, item: DailySummaryItem, in state: RecallState) -> ReminderCandidate? {
        state.reminders.first { $0.id == action.id } ?? state.reminders.first {
            key($0.title) == key(action.title) && !Set($0.sourceCaptureIDs).isDisjoint(with: action.sourceCaptureIDs + item.evidenceIDs)
        }
    }
    public static func liveCaptureIDs(in state: RecallState) -> Set<UUID> {
        let excluded = state.privacy.excludedBundleIdentifiers
        var ids = Set<UUID>()
        ids.reserveCapacity(state.captures.count)
        for capture in state.captures where !excluded.contains(capture.sourceBundleIdentifier ?? "") {
            ids.insert(capture.id)
        }
        return ids
    }
    public static func items(in summary: DailySummary, state: RecallState) -> [DailySummaryItem] {
        items(in: summary, state: state, liveCaptureIDs: liveCaptureIDs(in: state))
    }
    public static func items(in summary: DailySummary, state: RecallState, liveCaptureIDs live: Set<UUID>) -> [DailySummaryItem] {
        let rows = summary.modelCoverage == nil ? DailySummaryItemParser.sanitized(summary.items) : DailySummaryItemParser.modelValidated(summary.items)
        return rows.filter { item in
            guard !(key(item.title) + key(item.detail)).isEmpty, item.evidenceIDs.contains(where: live.contains) else { return false }
            guard item.section == .actions else { return true }
            guard item.knowledge?.status != "completed" else { return false }
            if let action = action(for: item, in: summary) {
                guard action.status == .pending || action.status == .inProgress else { return false }
                if let reminder = reminder(for: action, item: item, in: state), reminder.status.isHistory { return false }
            }
            return true
        }
    }
}

public enum DailyReviewActionError: LocalizedError {
    case changed
    public var errorDescription: String? { RecallLocalization.both("这条待办或来源已变化，请刷新后重试。", "This action or its sources changed. Refresh and retry.") }
}

/// Prepare notification changes before the atomic write, and reject stale saves after an await.
public struct DailyReviewActionCompletion: Equatable, Sendable {
    public let summaryID: UUID
    public let itemID: UUID
    public let actionID: UUID
    public let previousReminder: ReminderCandidate?
    public let reminder: ReminderCandidate
    public let sourceVersions: [UUID: String]
    public let completedAt: Date
    public var schedulesNextOccurrence: Bool { reminder.status == .scheduled }

    public init(summaryID: UUID, itemID: UUID, state: RecallState, now: Date = .now) throws {
        guard let summary = state.dailySummaries.first(where: { $0.id == summaryID }),
              let item = DailyReviewPresentation.items(in: summary, state: state).first(where: { $0.id == itemID && $0.section == .actions }),
              let action = DailyReviewPresentation.action(for: item, in: summary), action.status == .pending || action.status == .inProgress else { throw DailyReviewActionError.changed }
        let ids = Set(action.sourceCaptureIDs + item.evidenceIDs)
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let sources = state.captures.filter { ids.contains($0.id) && !invalid.contains($0.id) && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }
        guard !ids.isEmpty, Set(sources.map(\.id)) == ids else { throw DailyReviewActionError.changed }
        self.summaryID = summaryID; self.itemID = itemID; actionID = action.id; completedAt = now
        sourceVersions = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, CaptureUnderstandingEngine.sourceVersion($0, in: state)) })
        previousReminder = DailyReviewPresentation.reminder(for: action, item: item, in: state)
        var updated = previousReminder ?? ReminderCandidate(id: action.id, title: item.title, detail: item.detail,
            sourceCaptureIDs: ids.sorted { $0.uuidString < $1.uuidString }, confidence: 1, createdAt: now, updatedAt: now,
            semanticKey: DailyReviewPresentation.key(item.title))
        updated.sourceCaptureIDs = Array(Set(updated.sourceCaptureIDs).union(ids)).sorted { $0.uuidString < $1.uuidString }
        let alreadyScheduled = updated.status == .scheduled || updated.status == .snoozed
        if alreadyScheduled && updated.recurrence != .none {
            updated = ReminderTimeline.completing(updated, now: now)
        } else {
            updated.completedAt = now; updated.updatedAt = now; updated.snoozedUntil = nil
            updated.status = .completed; updated.closedAt = now
        }
        reminder = updated
    }
}

extension FileMemoryStore {
    @discardableResult
    public func completeDailyReviewAction(_ completion: DailyReviewActionCompletion) throws -> Bool {
        guard let i = state.dailySummaries.firstIndex(where: { $0.id == completion.summaryID }),
              let j = state.dailySummaries[i].todos.firstIndex(where: { $0.id == completion.actionID }) else { throw DailyReviewActionError.changed }
        if state.dailySummaries[i].todos[j].status == .completed { return false }
        guard try DailyReviewActionCompletion(summaryID: completion.summaryID, itemID: completion.itemID, state: state, now: completion.completedAt) == completion else { throw DailyReviewActionError.changed }
        let previous = state
        state.dailySummaries[i].todos[j].status = .completed
        state.dailySummaries[i].todos[j].updatedAt = completion.completedAt
        if let r = state.reminders.firstIndex(where: { $0.id == completion.reminder.id }) { state.reminders[r] = completion.reminder }
        else { state.reminders.insert(completion.reminder, at: 0) }
        let key = completion.reminder.semanticKey.isEmpty ? DailyReviewPresentation.key(completion.reminder.title) : completion.reminder.semanticKey
        state.reminderLearningProfile.record(.completed, semanticKey: key)
        do { try persistReviewState(indexChanged: true) } catch { state = previous; throw error }
        return true
    }
}
