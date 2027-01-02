import Foundation

/// Local, reversible decisions on a single occurrence. No record text, URL or goal is copied.
public enum TodayChoice: String, Codable, Sendable {
    case finished, milestone, tomorrow, nextWeek, parked, dropped, prefer, demote, reset, restore, unblock, restoreBlocker, keepOpen
}
struct TodayDecision: Codable, Equatable, Sendable {
    var sources: Set<UUID>
    var topicHash: String
    var disposition: TodayChoice?
    var until: LocalDay?
    var vote: TodayChoice?
    var updated: Date
    var completionHour: Int?
    /// Set when the user explicitly marks a blocked Today card as unblocked without leaving a note.
    var unblockedAt: Date? = nil
    /// Live capture ID of a user-authored ManualMatterNote that updated/replaced this card.
    var supersededBy: UUID? = nil
    /// Set when the user clicks "还没完" on a check item to bring it back to Today's active list for the day.
    var keptOpenDay: LocalDay? = nil

    var isEmpty: Bool {
        vote == nil && disposition == nil && unblockedAt == nil && supersededBy == nil && keptOpenDay == nil
    }
}

extension LocalBriefing.ResumeItem {
    var decisionKey: String {
        inheritedDecisionKey ?? CognitionHash.sha256(id + "|" + evidenceIDs.map(\.uuidString).sorted().joined(separator: ","))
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

    /// Scannable headline for Today cards: strips raw multi-segment file paths and filler lead-ins,
    /// then trims overly long old-archive sentences at a clean clause boundary so users read it in 1 second.
    public var displayHeadline: String {
        let base = hasUserNextStep ? (nextAction.map(LocalBriefing.shortText) ?? compactTitle) : compactTitle
        let candidate = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = LocalBriefing.shortText(title)
        return LocalBriefing.conciseHeadline(candidate.isEmpty ? fallback : candidate)
    }
}

extension LocalBriefing {
    /// Strips long filesystem path prefixes (leaving the readable leaf component), removes filler lead-ins,
    /// and cuts overly long headlines cleanly on a clause boundary without fabricating meaning.
    public static func conciseHeadline(_ text: String, limit: Int = 36) -> String {
        var cleaned = shortText(text)
        // Compress 3+ segment file paths (not URLs) like "Group Containers/UBF8T346G9.Office/SolutionPackages" -> "SolutionPackages"
        if !cleaned.contains("://") {
            cleaned = cleaned.replacingOccurrences(
                of: #"(?:/|(?:[A-Za-z0-9._-]+(?:\s+[A-Za-z0-9._-]+)?/))(?:[A-Za-z0-9._-]+/)+([A-Za-z0-9._-]+)"#,
                with: "$1",
                options: .regularExpression
            )
        }
        let strippedLead = cleaned.replacingOccurrences(
            of: #"^(?:目前|当前|关于|针对|需要确认|请确认|继续推进)\s*"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if strippedLead.count >= 4 {
            cleaned = strippedLead
        }
        cleaned = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。；，.;,").union(.whitespacesAndNewlines))
        guard cleaned.count > limit else { return cleaned }
        let head = String(cleaned.prefix(limit))
        if let cutoff = head.lastIndex(where: { "，。；！？、,.;!?— ".contains($0) }),
           cleaned.distance(from: cleaned.startIndex, to: cutoff) >= 12 {
            return String(head[head.startIndex..<cutoff])
                .trimmingCharacters(in: CharacterSet(charactersIn: "，。；！？、,.;!?— ").union(.whitespacesAndNewlines)) + "…"
        }
        return String(cleaned.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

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
        let live = EvidenceAccess.liveIDs(Set(item.evidenceIDs), in: state)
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
        let live = EvidenceAccess.liveIDs(Set(items.flatMap(\.evidenceIDs)), in: state)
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
        guard ids == EvidenceAccess.liveIDs(ids, in: state) else { throw CocoaError(.fileNoSuchFile) }
        state.dismissedTodayHints[LocalBriefing.hintDismissalKey(hint, focus: focus)] = TodayHintDismissal(sources: ids, updated: now)
        try persistReviewState(invalidateAnalysis: false)
    }

    public func restoreTodayHint(_ hint: LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?) throws {
        state.dismissedTodayHints[LocalBriefing.hintDismissalKey(hint, focus: focus)] = nil
        try persistReviewState(invalidateAnalysis: false)
    }

    /// Links an older Today card to a newly saved user progress note so multi-branch topics
    /// cleanly replace the updated card without duplicating it. Reverts automatically if that note is deleted.
    public func supersedeToday(_ item: LocalBriefing.ResumeItem, by captureID: UUID, now: Date = .now) throws {
        guard linkTodayProgress(item, by: captureID, now: now) else { return }
        try persistReviewState(invalidateAnalysis: false)
    }

    /// Mutate in the caller's transaction, including the inline progress save.
    func linkTodayProgress(_ item: LocalBriefing.ResumeItem, by captureID: UUID, now: Date) -> Bool {
        let ids = Set(item.evidenceIDs)
        let required = ids.union([captureID])
        guard item.kind == .openMatter || item.kind == .waitingOnOthers,
              !ids.isEmpty, EvidenceAccess.liveIDs(required, in: state) == required else { return false }
        let key = item.decisionKey
        var decision = state.todayDecisions[key] ?? TodayDecision(sources: ids, topicHash: item.topicHash, updated: now)
        decision.updated = now
        decision.supersededBy = captureID
        state.todayDecisions[key] = decision
        return true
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
        case .unblock:
            decision.unblockedAt = now
        case .restoreBlocker:
            decision.unblockedAt = nil
        case .keepOpen:
            decision.disposition = nil
            decision.until = nil
            decision.keptOpenDay = LocalDay(now, timeZone: calendar.timeZone)
        default:
            decision.disposition = choice == .restore ? nil : choice
            decision.until = nil
            decision.keptOpenDay = nil
            decision.completionHour = [.finished, .milestone].contains(choice) ? calendar.component(.hour, from: now) : nil
            if choice == .tomorrow || choice == .nextWeek {
                let days = choice == .tomorrow ? 1 : 7 - ((calendar.component(.weekday, from: now) + 5) % 7)
                let date = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) ?? now
                decision.until = LocalDay(date, timeZone: calendar.timeZone)
            }
        }
        decisions[key] = decision.isEmpty ? nil : decision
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
