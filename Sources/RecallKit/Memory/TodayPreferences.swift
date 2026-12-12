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
        }
        return LocalBriefing.shortText(text)
    }
}

extension FileMemoryStore {
    public func updateToday(_ item: LocalBriefing.ResumeItem, choice: TodayChoice,
                            now: Date = .now, calendar: Calendar = .current) throws {
        let ids = Set(item.evidenceIDs)
        guard item.kind == .openMatter || item.kind == .waitingOnOthers,
              !ids.isEmpty, ids.isSubset(of: Set(EvidenceAccess.records(state).map(\.id))) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var decisions = state.todayDecisions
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
        state.todayDecisions = decisions
        try persistReviewState(invalidateAnalysis: false)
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
        return cleaned.first ?? LocalBriefing.shortText(title)
    }
}
