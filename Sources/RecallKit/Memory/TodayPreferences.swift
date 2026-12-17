import Foundation

/// Local, reversible decisions on a single occurrence. No record text, URL or goal is copied.
public enum TodayChoice: String, Codable, Sendable {
    case finished, milestone, tomorrow, nextWeek, parked, dropped, prefer, demote, reset, restore
}
struct TodayDecision: Codable, Equatable, Sendable {
    var sources: Set<UUID>
    var topicHash: String
    var disposition: TodayChoice?
    var until: LocalDay?
    var vote: TodayChoice?
    var updated: Date
    var completionHour: Int?
}

extension LocalBriefing.ResumeItem {
    var decisionKey: String {
        CognitionHash.sha256(id + "|" + evidenceIDs.map(\.uuidString).sorted().joined(separator: ","))
    }
    var topicHash: String { CognitionHash.sha256(topicID ?? topicTitle ?? id) }
    public var compactTitle: String {
        var text = nextAction ?? title
        if let topic = topicTitle, text.hasPrefix(topic) {
            let rest = text.dropFirst(topic.count).trimmingCharacters(in: CharacterSet(charactersIn: " ·:：-，"))
            if !rest.isEmpty { text = rest } else { text = compactContext }
        } else if let topic = topicTitle {
            text = LocalBriefing.trimmingSharedPrefix(text, against: topic)
        }
        return LocalBriefing.shortText(text)
    }
}

extension LocalBriefing {
    /// Drops a repeated lead-in (4+ identical leading characters) plus the connector after it,
    /// keeping the incremental part. Never empties the text.
    static func trimmingSharedPrefix(_ text: String, against reference: String?) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reference = reference?.trimmingCharacters(in: .whitespacesAndNewlines), !reference.isEmpty else { return text }
        let shared = zip(body, reference).prefix { $0 == $1 }.count
        guard shared >= 4, shared < body.count else { return text }
        let rest = String(body.dropFirst(shared))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ·:：-—，,、；;。").union(.whitespacesAndNewlines))
        return rest.count >= 2 ? rest : text
    }
}

/// Local, reversible "not relevant" feedback for one hint paired with one focus topic.
/// Only a hash key, evidence IDs and a timestamp are stored; no hint or record text.
struct TodayHintDismissal: Codable, Equatable, Sendable {
    var sources: Set<UUID>
    var updated: Date
}

extension LocalBriefing {
    static func hintDismissalKey(_ hint: Hint, focus: ResumeItem?) -> String {
        CognitionHash.sha256(hint.id + "|" + (focus?.topicHash ?? "") + "|" + hint.sources.map(\.uuidString).sorted().joined(separator: ","))
    }
}

extension FileMemoryStore {
    public func updateToday(_ item: LocalBriefing.ResumeItem, choice: TodayChoice,
                            now: Date = .now, calendar: Calendar = .current) throws {
        let live = Set(EvidenceAccess.records(state).map(\.id))
        var decisions = state.todayDecisions
        guard Self.applyToday(item, choice: choice, to: &decisions, live: live, now: now, calendar: calendar) else {
            throw CocoaError(.fileNoSuchFile)
        }
        state.todayDecisions = decisions
        try persistReviewState(invalidateAnalysis: false)
    }

    /// Applies one choice to many items with a single write. Returns how many items changed.
    @discardableResult
    public func updateToday(_ items: [LocalBriefing.ResumeItem], choice: TodayChoice,
                            now: Date = .now, calendar: Calendar = .current) throws -> Int {
        let live = Set(EvidenceAccess.records(state).map(\.id))
        var decisions = state.todayDecisions
        let changed = items.filter { Self.applyToday($0, choice: choice, to: &decisions, live: live, now: now, calendar: calendar) }.count
        guard changed > 0 else { throw CocoaError(.fileNoSuchFile) }
        state.todayDecisions = decisions
        try persistReviewState(invalidateAnalysis: false)
        return changed
    }

    /// Stops following every listed "worth checking" item in one write.
    @discardableResult
    public func dismissTodayChecks(_ items: [LocalBriefing.ResumeItem], now: Date = .now, calendar: Calendar = .current) throws -> Int {
        try updateToday(items, choice: .dropped, now: now, calendar: calendar)
    }

    @discardableResult
    public func restoreTodayChecks(_ items: [LocalBriefing.ResumeItem], now: Date = .now, calendar: Calendar = .current) throws -> Int {
        try updateToday(items, choice: .restore, now: now, calendar: calendar)
    }

    public func dismissTodayHint(_ hint: LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?, now: Date = .now) throws {
        let ids = Set(hint.sources)
        guard ids.isSubset(of: Set(EvidenceAccess.records(state).map(\.id))) else { throw CocoaError(.fileNoSuchFile) }
        state.dismissedTodayHints[LocalBriefing.hintDismissalKey(hint, focus: focus)] = TodayHintDismissal(sources: ids, updated: now)
        try persistReviewState(invalidateAnalysis: false)
    }

    public func restoreTodayHint(_ hint: LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?) throws {
        state.dismissedTodayHints[LocalBriefing.hintDismissalKey(hint, focus: focus)] = nil
        try persistReviewState(invalidateAnalysis: false)
    }

    private static func applyToday(_ item: LocalBriefing.ResumeItem, choice: TodayChoice, to decisions: inout [String: TodayDecision],
                                   live: Set<UUID>, now: Date, calendar: Calendar) -> Bool {
        let ids = Set(item.evidenceIDs)
        guard item.kind == .openMatter || item.kind == .waitingOnOthers, !ids.isEmpty, ids.isSubset(of: live) else { return false }
        let key = item.decisionKey
        var decision = decisions[key] ?? TodayDecision(sources: ids, topicHash: item.topicHash, updated: now)
        decision.updated = now
        switch choice {
        case .prefer, .demote, .reset:
            decision.vote = choice == .reset ? nil : choice
        default:
            decision.disposition = choice == .restore ? nil : choice
            decision.until = nil
            decision.completionHour = [.finished, .milestone].contains(choice) ? calendar.component(.hour, from: now) : nil
            if choice == .tomorrow || choice == .nextWeek {
                let days = choice == .tomorrow ? 1 : 7 - ((calendar.component(.weekday, from: now) + 5) % 7)
                let date = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) ?? now
                decision.until = LocalDay(date, timeZone: calendar.timeZone)
            }
        }
        decisions[key] = decision.vote == nil && decision.disposition == nil ? nil : decision
        return true
    }
}

extension TodayDecision {
    func isHidden(now: Date, calendar: Calendar) -> Bool {
        guard disposition != nil else { return false }
        guard let until else { return true }
        return LocalDay(now, timeZone: calendar.timeZone).sortKey < until.sortKey
    }
}

extension LocalBriefing.ResumeItem {
    public var compactContext: String {
        let source = LocalBriefing.shortText(fullDetail)
        let cleaned = source.components(separatedBy: CharacterSet(charactersIn: "。；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { sentence in
                !sentence.isEmpty && sentence != nextAction && sentence != topicTitle &&
                !["新增行数", "SQLite dylib", "目标版本警告", "构建警告未"].contains(where: sentence.contains)
            }
        let first = cleaned.first ?? LocalBriefing.shortText(title)
        let trimmed = LocalBriefing.trimmingSharedPrefix(first, against: topicTitle)
        return trimmed == first ? LocalBriefing.trimmingSharedPrefix(first, against: title) : trimmed
    }
}
