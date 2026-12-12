import Foundation

/// A read-only projection. Same-topic entries are leads, never automatic verdicts.
public struct ThinkingHistory {
    public let questions: [CognitiveThread]
    public let judgments: [StanceSnapshot]
    private let records: [UUID: CaptureRecord]
    private let snapshot: RecallState
    public let latestChange: (before: StanceSnapshot, after: StanceSnapshot)?

    public init(in state: RecallState, now: Date = .now, calendar: Calendar = .current) {
        let live = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        records = live
        snapshot = state
        guard state.cognition.settings.enabled else {
            questions = []
            judgments = []
            latestChange = nil
            return
        }
        var versions: [UUID: String] = [:]
        func current(_ evidence: [MemoryEvidence]) -> Bool {
            !evidence.isEmpty && evidence.allSatisfy { ev in
                guard ev.speaker == "user", let record = live[ev.captureID] else { return false }
                if versions[record.id] == nil {
                    versions[record.id] = CaptureUnderstandingEngine.sourceVersion(record, in: state)
                }
                return ev.sourceVersion == versions[record.id]
            }
        }
        questions = state.cognition.threads.filter {
            $0.origin != .recurringBlocker && $0.state != .dismissed
                && $0.sourceIDs.allSatisfy { live[$0] != nil } && current($0.evidence)
        }.sorted {
            if $0.isActiveOpen(at: now) != $1.isActiveOpen(at: now) { return $0.isActiveOpen(at: now) }
            if $0.mentionDays.count != $1.mentionDays.count { return $0.mentionDays.count > $1.mentionDays.count }
            return $0.updatedAt > $1.updatedAt
        }
        let today = calendar.startOfDay(for: now)
        let views = state.cognition.stances.filter {
            $0.kind != .principle && $0.day.date <= today
                && $0.sourceIDs.allSatisfy { live[$0] != nil } && current($0.evidence)
        }
        let byID = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        latestChange = views.compactMap { old -> (before: StanceSnapshot, after: StanceSnapshot)? in
            guard let id = old.supersededBy, let new = byID[id], new.day.date >= cutoff,
                  new.day.sortKey > old.day.sortKey, new.statement != old.statement else { return nil }
            return (old, new)
        }.max { $0.after.day.sortKey < $1.after.day.sortKey }
        judgments = views.filter { $0.day.date < today }.sorted {
            if ($0.reviewSourceID == nil) != ($1.reviewSourceID == nil) { return $0.reviewSourceID == nil }
            if $0.day.sortKey != $1.day.sortKey { return $0.day.sortKey > $1.day.sortKey }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func permits(_ stance: StanceSnapshot, in state: RecallState) -> Bool {
        let live = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        return !stance.evidence.isEmpty && stance.sourceIDs.allSatisfy { live[$0] != nil }
            && stance.evidence.allSatisfy { ev in
                guard ev.speaker == "user", let record = live[ev.captureID] else { return false }
                return ev.sourceVersion == CaptureUnderstandingEngine.sourceVersion(record, in: state)
            }
    }

    public func review(for stance: StanceSnapshot) -> CaptureRecord? {
        guard let id = stance.reviewSourceID, let record = records[id],
              record.tags.contains(CognitionThoughtInput.Mode.decisionReview.rawValue) else { return nil }
        return record
    }

    public func related(to thread: CognitiveThread) -> [StanceSnapshot] {
        let topics = Set(thread.topicIDs)
        guard !topics.isEmpty, let start = thread.mentionDays.first else { return [] }
        return judgments.filter {
            $0.day.sortKey >= start.sortKey && $0.topicID.map(topics.contains) == true
                && Set($0.sourceIDs).isDisjoint(with: thread.sourceIDs)
        }.sorted { $0.day.sortKey < $1.day.sortKey }
    }

    public func followUps(for stance: StanceSnapshot) -> [MemoryEvidence] {
        guard snapshot.cognition.settings.enabled else { return [] }
        var found: [MemoryEvidence] = []
        var seen = Set(stance.sourceIDs)
        if let id = stance.reviewSourceID { seen.insert(id) }
        if let topic = stance.topicID {
            for summary in snapshot.dailySummaries where LocalDay(summary.day).sortKey > stance.day.sortKey {
                for entry in summary.ledger where entry.topicID == topic && entry.ownedByUser && entry.kind == .matter {
                    let date = entry.occurredAt ?? summary.day
                    guard LocalDay(date).sortKey > stance.day.sortKey else { continue }
                    for quote in entry.quotes where quote.speaker == "user" {
                        guard !quote.sourceIDs.isEmpty, quote.sourceIDs.allSatisfy({ records[$0] != nil }),
                              let id = quote.sourceIDs.first, let source = records[id],
                              !CognitionExtractor.isNoiseOrFragmentQuote(quote.text),
                              CognitionRefiner.matchesVerbatim(quote: quote.text, in: source.searchableText),
                              seen.insert(id).inserted else { continue }
                        found.append(MemoryEvidence(captureID: id, fragment: 0,
                            quote: PrivacyEngine().redact(String(quote.text.prefix(180))), speaker: "user",
                            sourceVersion: CaptureUnderstandingEngine.sourceVersion(source, in: snapshot),
                            recordedAt: source.createdAt, eventAt: date,
                            sourceApp: source.sourceAppName, sourceBundle: source.sourceBundleIdentifier))
                    }
                }
            }
        }
        for other in judgments where other.day.sortKey > stance.day.sortKey
            && (other.id == stance.supersededBy || (stance.topicID != nil && other.topicID == stance.topicID)) {
            for ev in other.evidence where seen.insert(ev.captureID).inserted { found.append(ev) }
        }
        return found.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
    }
}
