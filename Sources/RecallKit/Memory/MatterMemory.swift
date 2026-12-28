import Foundation
import CryptoKit

/// A user-authored update stored with its original, deletable source record.
public struct ManualMatterNote: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
    public var status: WorkEpisodeStatus
    public var eventAt: Date
    public var reviewCategory: ReviewCategory?
    public var nextAction: String?

    public init(
        title: String,
        detail: String,
        status: WorkEpisodeStatus,
        eventAt: Date,
        reviewCategory: ReviewCategory? = nil,
        nextAction: String? = nil
    ) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        self.status = status
        self.eventAt = eventAt
        self.reviewCategory = reviewCategory
        let trimmedNext = nextAction?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nextAction = (status != .completed && trimmedNext?.isEmpty == false) ? trimmedNext : nil
    }

    public var isValid: Bool {
        (3...80).contains(title.count) && title.filter { $0.isLetter || $0.isNumber }.count >= 2
            && (1...4000).contains(detail.count)
    }

    public var resolvedNextAction: String? {
        guard status != .completed else { return nil }
        return nextAction ?? Self.extractedNextAction(from: detail)
    }

    public static func extractedNextAction(from text: String) -> String? {
        let prefixes = ["下一步：", "下一步:", "下次：", "下次:", "下次从哪开始：", "下次从哪开始:", "下次接手：", "下次接手:", "接下来：", "接下来:", "Next step:", "Next:"]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in prefixes where line.lowercased().hasPrefix(prefix.lowercased()) {
                let value = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    public func capture(recordedAt: Date = .now) throws -> CaptureRecord {
        guard isValid, eventAt <= recordedAt else { throw ValidationError.invalidNote }
        var body = "事情：\(title)\n状态：\(status.manualMatterLabel)\n\(detail)"
        if let nextAction, !nextAction.isEmpty, !detail.contains(nextAction) {
            body += "\n下一步：\(nextAction)"
        }
        return CaptureRecord(eventTemplate: .workCheckpoint, createdAt: recordedAt,
            sourceAppName: "手动记录", sourceBundleIdentifier: "im.recall.app",
            windowTitle: title, contentHash: UUID().uuidString,
            ocrText: body,
            textOrigin: .userInput, manualMatter: self)
    }

    private enum ValidationError: LocalizedError {
        case invalidNote
        var errorDescription: String? { "请输入 3–80 字的事情名称、1–4000 字的具体内容，发生时间不能晚于现在。" }
    }
}

public extension WorkEpisodeStatus {
    var manualMatterLabel: String {
        switch self {
        case .explored: "仅作记录"
        case .progressed: "推进中"
        case .pending: "还没做"
        case .blocked: "卡住了"
        case .completed: "已做完"
        }
    }

    /// Choice chip label when recording progress on a topic (spec §5.2(4): 推进中 / 还没做 / 卡住了 / 做完了).
    var progressChoiceLabel: String {
        switch self {
        case .explored: RecallLocalization.both("仅作记录", "Note only")
        case .progressed: RecallLocalization.both("推进中", "In progress")
        case .pending: RecallLocalization.both("还没做", "To do")
        case .blocked: RecallLocalization.both("卡住了", "Blocked")
        case .completed: RecallLocalization.both("做完了", "Mark done")
        }
    }
}

/// User corrections are separate from captured evidence: original screenshots/text stay inspectable.
public enum MatterCorrectionKind: String, Codable, CaseIterable, Sendable {
    case notMine, completed, separate, inaccurate, eventDate
    public var title: String {
        switch self {
        case .notMine: "不是我说的"
        case .completed: "已经完成"
        case .separate: "另归为一件事"
        case .inaccurate: "结论不准确"
        case .eventDate: "更正事情发生时间"
        }
    }
}

public struct MatterCorrection: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var evidenceIDs: [UUID]
    public var kind: MatterCorrectionKind
    public var text: String
    public var eventAt: Date?
    public var createdAt: Date = .now
    /// Card actions change one topic, rather than rewriting every fact in a shared screenshot.
    public var topicID: String?
    public var isTopicCompletion: Bool { kind == .completed && topicID != nil }
    public init(evidenceIDs: [UUID], kind: MatterCorrectionKind, text: String = "", eventAt: Date? = nil, topicID: String? = nil) {
        self.evidenceIDs = evidenceIDs
        self.kind = kind
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.eventAt = eventAt
        self.topicID = topicID
    }
}

public struct MatterEvent: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var recordedAt: Date
    public var eventAt: Date?
    public var status: WorkEpisodeStatus
    public var evidenceIDs: [UUID]
    public var nextAction: String?
    /// 每日回顾写下的“具体事情”标题，列表摘要优先用它，而不是带执行细节的 detail。
    public var headline: String? = nil
    /// Verbatim source quotes. Empty for events that were not projected from a daily review.
    public var quotes: [String] = []
    public var sequence: Int = 0
    public var resultStatus: WorkEpisodeStatus? = nil
    public var isReference = false
    public var date: Date { eventAt ?? recordedAt }
    public init(id: UUID, title: String, detail: String, recordedAt: Date, eventAt: Date? = nil, status: WorkEpisodeStatus, evidenceIDs: [UUID], nextAction: String? = nil) {
        self.id = id; self.title = title; self.detail = detail; self.recordedAt = recordedAt
        self.eventAt = eventAt; self.status = status; self.evidenceIDs = evidenceIDs
        self.nextAction = nextAction
    }
}

public struct MatterFile: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var events: [MatterEvent]
    public var latest: MatterEvent { events[events.count - 1] }
    public init(id: String, title: String, events: [MatterEvent]) {
        precondition(!events.isEmpty, "A matter needs at least one evidence-backed event")
        self.id = id; self.title = title; self.events = events
    }
    public var evidenceIDs: [UUID] { Array(Set(events.flatMap(\.evidenceIDs))).sorted { $0.uuidString < $1.uuidString } }
    public var resumeProgress: MatterEvent {
        if latest.status == .pending, latest.nextAction == nil,
           let actual = events.last(where: { $0.status == .progressed || $0.status == .completed || $0.status == .blocked }) {
            return actual
        }
        return latest
    }
    public var resumeNextAction: String? {
        latest.nextAction ?? (latest.status == .pending && resumeProgress.id != latest.id ? latest.detail : nil)
    }
    public var resumeText: String {
        resumeProgress.detail
    }
    /// An old open or unresolved record is not evidence that the user is still working on it today.
    /// Retain its history while moving it out of the default recent-progress list after 14 days.
    public func needsStatusUpdate(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        let cutoff = calendar.date(byAdding: .day, value: -14, to: calendar.startOfDay(for: now)) ?? now
        return latest.status != .completed && calendar.startOfDay(for: latest.date) <= cutoff
    }
}

public extension WorkEpisodeStatus {
    var isOpenMatter: Bool { self == .progressed || self == .pending || self == .blocked }

    var matterLabel: String {
        switch self {
        case .completed: "已做完"
        case .progressed: "推进中"
        case .pending: "还没做"
        case .blocked: "卡住了"
        case .explored: "相关记录"
        }
    }
}

public struct MatterReview: Identifiable, Sendable {
    public var id: String { matter.id }
    public var matter: MatterFile
    public var previous: MatterEvent?
    public var changes: [MatterEvent]
}

public struct ExperienceHint: Identifiable, Sendable {
    /// Dismiss the historical result, not just its pairing with one current topic.
    public var id: String {
        let text = past.detail.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "experience:" + RecallHex.sha256(utf8: text)
    }
    public var currentID: String
    public var past: MatterEvent
    public var matchingTerms: [String]
    public init(currentID: String, past: MatterEvent, matchingTerms: [String]) {
        self.currentID = currentID; self.past = past; self.matchingTerms = matchingTerms
    }
    public func isDismissed(using ids: [String]) -> Bool {
        ids.contains(id) || ids.contains { $0.hasSuffix(":" + past.id.uuidString) }
    }
}

public struct MatterMemoryEngine: Sendable {
    public init() {}

    public func files(in state: RecallState, calendar: Calendar = .current) -> [MatterFile] {
        let base = MemoryKnowledgeEngine().files(in: state) ?? sourceFiles(in: state, calendar: calendar)
        let manual = Set(state.captures.compactMap { $0.manualMatter == nil ? nil : $0.id })
        let arranged = state.topicRegistry.arranging(base, manual: manual)
        return MemoryTopicGroup.applying(state.topicGroups, to: arranged)
            .map { state.applyingTopicCompletion(to: $0) }
    }

    /// Structured days contribute review matters. Days without a review keep observed evidence.
    /// A handwritten note is included on every day, and the same topic is not counted twice on one day.
    func sourceFiles(in state: RecallState, calendar: Calendar = .current, alreadyCorrected: Bool = false) -> [MatterFile] {
        let daily = DailyKnowledgeEngine()
        let structured = daily.structuredDays(in: state, calendar: calendar)
        let captures = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        let aliases = state.topicAliases
        func manual(_ event: MatterEvent) -> Bool {
            event.evidenceIDs.contains { id in captures[id]?.textOrigin == .userInput && captures[id]?.manualMatter != nil }
        }
        var reviewedAt: [String: [Date: Date]] = [:]
        if !state.dailySummaries.isEmpty {
            for entry in daily.entries(in: state) where entry.knowledge.kind == .matter && entry.knowledge.ownedByUser {
                guard let title = entry.knowledge.topic else { continue }
                let date = entry.sources.compactMap { captures[$0]?.createdAt }.min() ?? entry.summary.day
                let key = DailyKnowledgeEngine.topicKey(title), day = calendar.startOfDay(for: date)
                reviewedAt[key, default: [:]][day] = max(reviewedAt[key]?[day] ?? .distantPast, entry.summary.createdAt)
            }
        }
        // 分桶用规范键（含别名映射）；主题 ID 优先取登记表里的稳定 ID。
        func bucketKey(_ title: String) -> String { DailyKnowledgeEngine.canonicalKey(title, aliases: aliases) }
        func fileID(_ key: String, title: String) -> String {
            state.topicRegistry.topic(forName: title).map { "topic:" + $0.id.uuidString } ?? "topic:" + key
        }
        var buckets: [String: (title: String, events: [MatterEvent], latest: Date)] = [:]
        func add(_ file: MatterFile, fromReview: Bool) {
            let key = bucketKey(file.title)
            guard !key.isEmpty else { return }
            var bucket = buckets[key] ?? (file.title, [], .distantPast)
            // 显示名取最新一天的说法，不受遍历顺序影响。
            if fromReview, bucket.latest <= file.latest.date {
                bucket.title = file.title
                bucket.latest = file.latest.date
            }
            for event in file.events {
                let day = calendar.startOfDay(for: event.date)
                if !fromReview && !manual(event) && structured.contains(day) { continue }
                // A pre-review note is part of that day's account. Keep its sources and
                // any omitted user text without counting the topic twice. Notes saved after
                // generation are genuinely new progress and remain separate events.
                if !fromReview && manual(event), let index = bucket.events.lastIndex(where: { review in
                    calendar.isDate(review.date, inSameDayAs: day)
                        && (Set(event.evidenceIDs).isSubset(of: Set(review.evidenceIDs)) || event.recordedAt <= (reviewedAt[key]?[day] ?? .distantPast))
                }) {
                    bucket.events[index].evidenceIDs = Array(Set(bucket.events[index].evidenceIDs + event.evidenceIDs)).sorted { $0.uuidString < $1.uuidString }
                    if !bucket.events[index].detail.contains(event.detail) && !bucket.events[index].quotes.contains(where: { $0.contains(event.detail) }) {
                        bucket.events[index].detail += "\n" + event.detail
                        bucket.events[index].quotes.append(event.detail)
                    }
                    if bucket.events[index].status.isOpenMatter, bucket.events[index].nextAction == nil, let next = event.nextAction {
                        bucket.events[index].nextAction = next
                    }
                    continue
                }
                bucket.events.append(event)
            }
            if !bucket.events.isEmpty { buckets[key] = bucket }
        }
        for file in daily.matterFiles(in: state) { add(file, fromReview: true) }
        for file in observedFiles(in: state, calendar: calendar, alreadyCorrected: alreadyCorrected) { add(file, fromReview: false) }
        return buckets.map { key, value in
            let ordered = value.events.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
                return $0.sequence == $1.sequence ? $0.id.uuidString < $1.id.uuidString : $0.sequence < $1.sequence
            }
            return state.applyingTopicCompletion(to: MatterFile(id: fileID(key, title: value.title), title: value.title, events: ordered))
        }.sorted { $0.latest.date == $1.latest.date ? $0.id < $1.id : $0.latest.date > $1.latest.date }
    }

    func sourceReferences(in state: RecallState, calendar: Calendar = .current, alreadyCorrected: Bool = false) -> [MatterFile] {
        let daily = DailyKnowledgeEngine()
        let structured = daily.structuredDays(in: state, calendar: calendar)
        let fromReview = daily.referenceFiles(in: state)
        let legacy = MemoryReferenceEngine().files(in: state, excluding: Set(fromReview.flatMap(\.evidenceIDs)), alreadyCorrected: alreadyCorrected)
        let older = legacy.compactMap { file -> MatterFile? in
            let events = file.events.filter { !structured.contains(calendar.startOfDay(for: $0.date)) }
            guard !events.isEmpty else { return nil }
            return MatterFile(id: file.id, title: file.title, events: events)
        }
        return fromReview + older
    }

    private struct ObservedEventDedupKey: Hashable {
        let status: WorkEpisodeStatus
        let resultStatus: WorkEpisodeStatus?
        let detailKey: String
        let nextActionKey: String
        let eventAt: Date?
    }

    func observedFiles(in state: RecallState, calendar: Calendar = .current, alreadyCorrected: Bool = false) -> [MatterFile] {
        let safe = alreadyCorrected ? state : state.correctedForAnalysis()
        let captured = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        var correctionsByCapture: [UUID: [MatterCorrection]] = [:]
        for correction in state.matterCorrections where !correction.isTopicCompletion {
            for id in correction.evidenceIDs {
                correctionsByCapture[id, default: []].append(correction)
            }
        }
        var episodeNameByCapture: [UUID: String] = [:]
        for episode in safe.episodes {
            for id in episode.evidenceIDs where episodeNameByCapture[id] == nil {
                episodeNameByCapture[id] = episode.projectName
            }
        }
        var groups: [String: [MatterEvent]] = [:]
        var precomputedKeys: [UUID: (detailKey: String, nextActionKey: String)] = [:]
        var names: [String: String] = [:]
        var seen: Set<String> = []
        // Manual updates use the user's explicit subject and status, not action-word guesses.
        // Apply the same exclusions and corrections as automatically extracted evidence.
        for record in safe.captures {
            guard record.textOrigin == .userInput, let note = record.manualMatter, note.isValid else { continue }
            let corrections = correctionsByCapture[record.id] ?? []
            let renamed = corrections.last { $0.kind == .separate && !$0.text.isEmpty }
            let title = renamed?.text ?? note.title
            let key = (renamed == nil ? "topic:" : "user:") + MatterEvidence.key(title)
            let isCompleted = corrections.contains { $0.kind == .completed }
            let detail = isCompleted ? "用户已标记完成：\(title)" : note.detail
            let event = MatterEvent(id: record.id, title: title, detail: detail,
                recordedAt: captured[record.id]?.createdAt ?? record.createdAt,
                eventAt: corrections.last { $0.kind == .eventDate }?.eventAt ?? note.eventAt,
                status: isCompleted ? .completed : note.status,
                evidenceIDs: [record.id],
                nextAction: isCompleted ? nil : note.resolvedNextAction)
            groups[key, default: []].append(event)
            names[key] = title
        }
        // Old episodes are topic hints only. Their clipped action/outcome and inferred status
        // must never bypass the same evidence gate applied to newly captured records.
        for record in safe.captures where record.memoryDirective == nil {
                let id = record.id
                if record.manualMatter != nil && record.textOrigin == .userInput { continue }
                let proposed = episodeNameByCapture[id] ?? record.windowTitle ?? ""
                let corrections = correctionsByCapture[id] ?? []
                let separated = corrections.last { $0.kind == .separate && !$0.text.isEmpty }
                if let understood = record.understanding {
                    for fact in understood.facts where fact.isPersonalEvent {
                        let title = separated?.text ?? fact.subject
                        if separated == nil && (fact.eventStatus == .explored || DailyKnowledgeEngine.isMetaActivityTopic(title)) {
                            continue
                        }
                        let key = (separated == nil ? "topic:" : "user:") + MatterEvidence.key(title)
                        var event = MatterEvent(id: fact.eventID, title: title, detail: fact.readableDetail,
                            recordedAt: captured[id]?.createdAt ?? record.createdAt,
                            eventAt: corrections.last { $0.kind == .eventDate }?.eventAt ?? fact.explicitEventDate,
                            status: corrections.contains { $0.kind == .completed } ? .completed : fact.eventStatus, evidenceIDs: fact.sourceIDs,
                            nextAction: fact.isUserAction ? fact.detail : nil)
                        event.sequence = groups[key]?.count ?? 0
                        groups[key, default: []].append(event); names[key] = title
                    }
                    continue
                }
                for entry in MatterEvidence.entries(in: record,
                    proposedTitle: separated?.text ?? proposed, userNamed: separated != nil) {
                    let tKey = entry.titleKey.isEmpty ? MatterEvidence.key(entry.title) : entry.titleKey
                    let key = (separated == nil ? "topic:" : "user:") + tKey
                    guard seen.insert(key + ":" + id.uuidString + ":" + String(entry.ordinal)).inserted else { continue }
                    let eventDate = corrections.last(where: { $0.kind == .eventDate })?.eventAt
                    let recordedAt = captured[id]?.createdAt ?? record.createdAt
                    let completed = corrections.contains { $0.kind == .completed }
                    let evID = entry.defaultEventID ?? MatterEvidence.eventID(source: id, topic: key, ordinal: entry.ordinal)
                    let detailText = completed ? "用户已标记完成：\(entry.title)" : entry.detail
                    let nextText = completed ? nil : entry.nextAction
                    var event = MatterEvent(id: evID, title: entry.title,
                        detail: detailText,
                        recordedAt: recordedAt, eventAt: eventDate,
                        status: completed ? .completed : entry.status, evidenceIDs: [id],
                        nextAction: nextText)
                    event.sequence = entry.ordinal; event.resultStatus = entry.resultStatus
                    if !completed && !entry.detailKey.isEmpty {
                        precomputedKeys[evID] = (entry.detailKey, entry.nextActionKey)
                    }
                    groups[key, default: []].append(event)
                    names[key] = entry.title
                }
        }
        return groups.map { key, events in
            let ordered = events.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
                return $0.sequence == $1.sequence ? $0.id.uuidString < $1.id.uuidString : $0.sequence < $1.sequence
            }
            var changes: [MatterEvent] = []
            var changeIndexByKey: [ObservedEventDedupKey: Int] = [:]
            for event in ordered {
                // Repeated screenshots add sources, not progress. Preserve the first occurrence
                // so rereading an old result doesn't manufacture a change in this week's review.
                if !event.evidenceIDs.contains(where: { captured[$0]?.manualMatter != nil }) {
                    let cachedKeys = precomputedKeys[event.id]
                    let dedupKey = ObservedEventDedupKey(
                        status: event.status,
                        resultStatus: event.resultStatus,
                        detailKey: cachedKeys?.detailKey ?? MatterEvidence.key(event.detail),
                        nextActionKey: cachedKeys?.nextActionKey ?? MatterEvidence.key(event.nextAction ?? ""),
                        eventAt: event.eventAt
                    )
                    if let index = changeIndexByKey[dedupKey] {
                        changes[index].evidenceIDs = Array(Set(changes[index].evidenceIDs + event.evidenceIDs))
                            .sorted { $0.uuidString < $1.uuidString }
                        continue
                    }
                    changeIndexByKey[dedupKey] = changes.count
                    changes.append(event)
                } else {
                    changes.append(event)
                }
            }
            return MatterFile(id: key, title: names[key] ?? key, events: changes)
        }.sorted { $0.latest.date == $1.latest.date ? $0.id < $1.id : $0.latest.date > $1.latest.date }
    }

    public func weeklyReview(files: [MatterFile], endingAt end: Date = .now, calendar: Calendar = .current) -> [MatterReview] {
        let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: end)) ?? end
        return files.compactMap { file in
            let changes = file.events.filter { $0.date >= start && $0.date <= end && $0.status != .explored }
            guard !changes.isEmpty else { return nil }
            return MatterReview(matter: file, previous: file.events.last { $0.date < start }, changes: changes)
        }
    }

    /// Historical results require a concrete shared subject and independent sources. No invented analogy.
    public func experiences(for current: MatterFile, in files: [MatterFile]) -> [ExperienceHint] {
        guard current.latest.status.isOpenMatter else { return [] }
        return files.filter { $0.id != current.id }.compactMap { file -> ExperienceHint? in
            guard let feature = TopicMatch.feature(current.title, file.title),
                  let event = file.events.last(where: { $0.status == .completed }),
                  event.date < current.latest.date,
                  Set(event.evidenceIDs).isDisjoint(with: current.evidenceIDs),
                  event.detail != current.latest.detail else { return nil }
            return ExperienceHint(currentID: current.id, past: event, matchingTerms: [feature])
        }.sorted { $0.past.date > $1.past.date }
    }

    public static func subjectTerms(_ text: String) -> Set<String> {
        let ignored: Set<String> = ["完成", "处理", "问题", "今天", "项目", "工作", "继续", "最近", "之前", "什么", "哪些", "时候", "怎么", "为什么", "上次", "事情", "结果", "是否", "已经", "做了"]
        var terms: Set<String> = []
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let chars = Array(word)
            if chars.contains(where: { $0.unicodeScalars.contains { $0.value > 0x3400 } }) {
                if chars.count > 1 {
                    for i in 0..<(chars.count - 1) {
                        let part = String(chars[i...i + 1])
                        if !ignored.contains(part) { terms.insert(part) }
                    }
                }
            } else if word.count >= 3 { terms.insert(String(word)) }
        }
        return terms
    }


}

public extension RecallState {
    /// A completion applies to the evidence the user saw. New evidence can reopen the topic.
    /// 旧主题 ID（topic:key）归一为登记表里的稳定 ID；没有登记表时原样返回。
    func canonicalTopicID(_ id: String) -> String { topicRegistry.canonicalID(id) }

    func applyingTopicCompletion(to file: MatterFile) -> MatterFile {
        var result = file
        if !topicRegistry.topics.isEmpty,
           let registered = topicRegistry.resolvedTopic(for: file),
           registered.aliases.contains(where: { DailyKnowledgeEngine.topicKey($0) == DailyKnowledgeEngine.topicKey(file.title) }) {
            result.title = registered.title
        }
        guard matterCorrections.last(where: {
            $0.isTopicCompletion && canonicalTopicID($0.topicID ?? "") == canonicalTopicID(file.id)
                && Set(file.evidenceIDs).isSubset(of: Set($0.evidenceIDs))
                && file.latest.recordedAt <= $0.createdAt
        }) != nil else { return result }
        let index = result.events.count - 1
        result.events[index].status = .completed
        result.events[index].resultStatus = .completed
        result.events[index].nextAction = nil
        return result
    }

    /// Corrections invalidate derived claims, not original records. Call before inference/retrieval.
    func correctedForAnalysis() -> RecallState {
        var result = self
        let sourceCorrections = matterCorrections.filter { !$0.isTopicCompletion }
        let correctionsByCapture = MemoryKnowledgeEngine.groupCorrectionsByCaptureID(sourceCorrections)
        let invalid = Set(matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = privacy.excludedBundleIdentifiers
        var usable = Set<UUID>()
        usable.reserveCapacity(captures.count)
        for capture in captures where !invalid.contains(capture.id) && !excluded.contains(capture.sourceBundleIdentifier ?? "") {
            usable.insert(capture.id)
        }
        var projectedCaptures: [CaptureRecord] = []
        projectedCaptures.reserveCapacity(captures.count)
        for capture in captures where !invalid.contains(capture.id) {
            projectedCaptures.append(applyingAnalysisEdits(capture, usable: usable, matchingCorrections: correctionsByCapture[capture.id] ?? []))
        }
        result.captures = projectedCaptures
        let touched = Set(correctionsByCapture.keys)
        if !matterCorrections.isEmpty {
            let cutoff = matterCorrections.map(\.createdAt).max() ?? .distantPast
            result.messages.removeAll { $0.createdAt <= cutoff }
            let removedCount = messages.count - result.messages.count
            result.conversationSummaryCoveredMessageCount = max(0, (conversationSummaryCoveredMessageCount ?? 0) - removedCount)
        }
        if !invalid.isEmpty {
            result.episodes.removeAll { $0.evidenceIDs.contains(where: invalid.contains) }
        }
        if !touched.isEmpty {
            result.projects.removeAll { $0.evidenceIDs.contains(where: touched.contains) }
            result.userMemories.removeAll { $0.evidenceIDs.contains(where: touched.contains) }
            result.insights.removeAll { $0.evidenceIDs.contains(where: touched.contains) }
            result.dailySummaries.removeAll { summary in
                summary.sourceCaptureIDs.contains { cid in
                    (correctionsByCapture[cid] ?? []).contains { $0.createdAt >= summary.createdAt }
                }
            }
            for i in result.episodes.indices {
                guard result.episodes[i].evidenceIDs.contains(where: touched.contains) else { continue }
                let evSet = Set(result.episodes[i].evidenceIDs)
                let corrections = sourceCorrections.filter { $0.evidenceIDs.contains(where: evSet.contains) }
                if let eventDate = corrections.last(where: { $0.kind == .eventDate })?.eventAt {
                    result.episodes[i].startedAt = eventDate
                    result.episodes[i].endedAt = eventDate
                    result.episodes[i].day = Calendar.current.startOfDay(for: eventDate)
                }
                if let separated = corrections.last(where: { $0.kind == .separate }), !separated.text.isEmpty {
                    result.episodes[i].projectKey = "user:" + separated.text.lowercased().filter { $0.isLetter || $0.isNumber }
                    result.episodes[i].projectName = separated.text
                    result.episodes[i].title = separated.text
                }
                if corrections.contains(where: { $0.kind == .completed }) {
                    result.episodes[i].status = .completed
                    result.episodes[i].nextAction = nil
                    result.episodes[i].outcome = "用户已标记完成：" + result.episodes[i].projectName
                }
            }
        }
        return result
    }

    /// The same per-record overlay `correctedForAnalysis` applies, for the few captures a question actually used.
    func analysisCaptures(for ids: Set<UUID>) -> [UUID: CaptureRecord] {
        guard !ids.isEmpty else { return [:] }
        let sourceCorrections = matterCorrections.filter { !$0.isTopicCompletion }
        let correctionsByCapture = MemoryKnowledgeEngine.groupCorrectionsByCaptureID(sourceCorrections)
        let invalid = Set(matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = privacy.excludedBundleIdentifiers
        var usable = Set<UUID>()
        usable.reserveCapacity(captures.count)
        for capture in captures where !invalid.contains(capture.id) && !excluded.contains(capture.sourceBundleIdentifier ?? "") {
            usable.insert(capture.id)
        }
        var prepared: [UUID: CaptureRecord] = [:]
        prepared.reserveCapacity(ids.count)
        for capture in captures where ids.contains(capture.id) && !invalid.contains(capture.id) {
            prepared[capture.id] = applyingAnalysisEdits(capture, usable: usable, matchingCorrections: correctionsByCapture[capture.id] ?? [])
        }
        return prepared
    }

    private func applyingAnalysisEdits(_ capture: CaptureRecord, usable: Set<UUID>, matchingCorrections corrections: [MatterCorrection]) -> CaptureRecord {
        var result = SummaryFeedbackLearning.adjusted(capture, in: self).scopingUnderstanding(to: usable)
        guard !corrections.isEmpty else { return result }
        if let eventDate = corrections.last(where: { $0.kind == .eventDate })?.eventAt {
            result.createdAt = eventDate
        }
        if let completed = corrections.last(where: { $0.kind == .completed }) {
            result.ocrText = "[聊天·自己] 我已完成：" + (completed.text.isEmpty ? "此条记录关联的事项" : completed.text)
            result.summary = result.ocrText
        }
        if let separated = corrections.last(where: { $0.kind == .separate }), !separated.text.isEmpty {
            result.windowTitle = separated.text
        }
        return result
    }
}

public enum MemoryQuestionIntent: String, Sendable {
    case overview, solution, decision, status, change, recall
    public init(question: String) {
        if ["为什么", "为何", "决定", "选择", "结论", "原因", "依据", "理由", "取舍", "方案", "策略"].contains(where: question.contains) { self = .decision }
        else if ["怎么解决", "如何解决", "解决办法", "上次怎么", "经验"].contains(where: question.contains) { self = .solution }
        else if ["完成了吗", "做完", "后来", "进展", "现在怎样", "当前状态", "待办", "阻碍", "卡在", "还差"].contains(where: question.contains) { self = .status }
        else if ["变化", "相比", "不同"].contains(where: question.contains) { self = .change }
        else if ["做了哪些", "做了什么", "有哪些事情", "干了什么", "干了哪些", "回顾", "总结"].contains(where: question.contains) { self = .overview }
        else { self = .recall }
    }
    public var guidance: String {
        switch self {
        case .overview: "按事项列出该时段内有证据的活动，每项一句并附来源。把同一事项的多条记录合并。区分完成、推进和浏览。只看到界面、分支或资料时，放到「浏览线索」，不要描述为本人完成的工作。缺少记录时简短说明。"
        case .solution: "优先给出过去有结果支持的方法、适用条件与来源；不要把提议当成验证成功。"
        case .decision: "先直接提炼记录里已明确写出的关键结论、目标方案、参数设定与原因依据并附来源；未在记录中写明的理由或后续结果简短点明边界即可，不要推测。"
        case .status: "按先后证据说明已记录的进展、当前停留在哪一步以及明确待办或阻碍；没有后续证据时简短点明，不能推断已完成或停滞。"
        case .change: "比较不同时段的具体事实；只有单侧证据时说明无法比较。"
        case .recall: "直接回答问题，区分本人、对方与助手的话；不确定时说明证据边界。"
        }
    }
}

public struct MemoryEvidenceSelector: Sendable {
    public init() {}
    public func select(_ records: [CaptureRecord], question: String, limit: Int = 12) -> [CaptureRecord] {
        guard limit > 0 else { return [] }
        let intent = MemoryQuestionIntent(question: question)
        let terms = Set(QuestionTerms.topicTerms(question)).union(MatterMemoryEngine.subjectTerms(QuestionTerms.stripped(question)))
        var hashes: Set<String> = []
        let unique = records.filter {
            let content = $0.ocrText.hasPrefix("记录时间：") ? $0.ocrText.split(separator: "\n").dropFirst().joined(separator: "\n") : $0.ocrText
            let key = content.lowercased().filter { !$0.isWhitespace }
            return hashes.insert(key).inserted
        }
        let ranked = unique.sorted { a, b in
            func relevance(_ item: CaptureRecord) -> Int {
                let text = item.ocrText + (item.windowTitle ?? "") + item.tags.joined()
                let matches = terms.filter { text.localizedCaseInsensitiveContains($0) }.count
                let result = ["验证通过", "已完成", "决定", "原因", "结论"].contains(where: text.contains)
                return matches * 4 + ((intent == .solution || intent == .decision) && result ? 1 : 0)
            }
            let left = relevance(a), right = relevance(b)
            return left == right ? a.createdAt > b.createdAt : left > right
        }
        // Reserve both ends of a relevant subject's timeline, then fill by relevance.
        var selected: [CaptureRecord] = []
        if [.status, .change, .decision].contains(intent), let anchor = ranked.first {
            let subject = MatterMemoryEngine.subjectTerms(anchor.windowTitle ?? anchor.summary ?? "")
            let related = ranked.filter { item in
                item.id == anchor.id || subject.filter { item.ocrText.localizedCaseInsensitiveContains($0) }.count >= 2
            }.sorted { $0.createdAt < $1.createdAt }
            if let first = related.first { selected.append(first) }
            if let last = related.last, last.id != selected.first?.id { selected.append(last) }
        }
        var ids = Set(selected.map(\.id))
        for record in ranked where selected.count < limit {
            if ids.insert(record.id).inserted { selected.append(record) }
        }
        return Array(selected.prefix(limit))
    }
}

