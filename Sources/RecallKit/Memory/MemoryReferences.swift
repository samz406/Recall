import Foundation
import CryptoKit
import os

/// Saved subject matter can be useful without proving who acted or whether work finished.
/// This lane never creates personal preferences, commitments, or completed experiences.
public struct MemoryReferenceEngine: Sendable {
    private struct ParagraphSlice: Sendable {
        let text: String
        let ordinal: Int
        let keyHash: String
    }

    private struct ParagraphCacheStore {
        var current: [UInt64: [ParagraphSlice]] = [:]
        var backup: [UInt64: [ParagraphSlice]] = [:]
    }

    private static let paragraphCache = OSAllocatedUnfairLock(initialState: ParagraphCacheStore())
    private static let speakerPrefixRegex = try! NSRegularExpression(
        pattern: #"^\[(?:聊天·(?:自己|对方|角色未知)|内容·(?:资料|附件)|频道·[^\]]*|发言者·[^\]]*)\]\s*"#
    )
    private static let codeOrUrlRegex = try! NSRegularExpression(
        pattern: "^(?:https?://|www\\.|import |public |private |func |class |const |let )|[{}]|[\u{FFFD}]|(?:\\s[×x]\\s.*){2}"
    )
    private static let trailingTimeRegex = try! NSRegularExpression(
        pattern: #"\s\d+\s*(?:分钟|小时|秒)(?:前)?$"#
    )
    private static let gluedFragmentRegex = try! NSRegularExpression(
        pattern: "^(?:[a-z]{1,4}[\u{4e00}-\u{9fff}]|[a-z]+\\s|个[\u{4e00}-\u{9fff}])"
    )
    private static let paragraphChrome = ["通讯录", "工作台", "微盘", "智能助理", "新标签页", "所有书签", "消息 邮件 文档", "网络异常，请检查网络后再试"]
    private static let systemBanners = [
        "api error:", "safeguards flagged", "can't respond to this message",
        "overloaded_error", "rate limit exceeded", "service unavailable"
    ]
    private static let genericWindowTitles: Set<String> = [
        "google", "googlechrome", "chrome", "safari", "微信", "企业微信", "chatgpt", "claude", "flomo", "notion", "新标签页", "搜索"
    ]

    public init() {}
    public func files(in state: RecallState, excluding ownedSources: Set<UUID> = []) -> [MatterFile] {
        files(in: state, excluding: ownedSources, alreadyCorrected: false)
    }

    func files(in state: RecallState, excluding ownedSources: Set<UUID> = [], alreadyCorrected: Bool) -> [MatterFile] {
        let safe = alreadyCorrected ? state : state.correctedForAnalysis()
        let retired = Set(state.memoryKnowledge.claims.filter {
            $0.kind == .reference && !$0.usable()
        }.flatMap(\.sourceIDs))
        var names: [String: String] = [:]
        var events: [String: [UUID: MatterEvent]] = [:]
        let originals = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0.createdAt) })
        let eventDateCorrections = MemoryKnowledgeEngine.groupCorrectionsByCaptureID(
            state.matterCorrections.filter { $0.kind == .eventDate }
        )
        let calendar = Calendar.current
        let refNamespace = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        for source in safe.captures {
            guard !retired.contains(source.id), source.memoryDirective == nil,
                  source.manualMatter == nil, source.eventTemplate != .dailyReview,
                  !state.privacy.excludedBundleIdentifiers.contains(source.sourceBundleIdentifier ?? "") else { continue }
            if let understood = source.understanding {
                for fact in understood.facts where !fact.isPersonalEvent {
                    let key = "reference:" + Self.hash(fact.subject)
                    names[key] = fact.subject
                    var event = MatterEvent(id: fact.eventID, title: fact.subject,
                        detail: fact.statement, recordedAt: originals[source.id] ?? source.createdAt,
                        eventAt: fact.explicitEventDate, status: .explored, evidenceIDs: fact.sourceIDs)
                    event.isReference = true
                    if var previous = events[key]?[fact.eventID] {
                        previous.evidenceIDs = Array(Set(previous.evidenceIDs + fact.sourceIDs))
                        previous.recordedAt = min(previous.recordedAt, event.recordedAt)
                        events[key]?[fact.eventID] = previous
                    } else { events[key, default: [:]][fact.eventID] = event }
                }
                continue
            }
            guard !ownedSources.contains(source.id) else { continue }
            let paragraphs = Self.cachedParagraphs(for: source)
            guard paragraphs.reduce(0, { $0 + $1.text.count }) >= 100 else { continue }
            let title = Self.title(source, paragraphs: paragraphs.map(\.text))
            let identity = (source.sourceBundleIdentifier ?? source.sourceAppName ?? "") + ":" + title
            let key = "reference:" + Self.hash(identity)
            names[key] = title
            let day = calendar.startOfDay(for: source.createdAt).timeIntervalSince1970
            let correctedEventAt = eventDateCorrections[source.id]?.last?.eventAt
            for paragraph in paragraphs {
                let id = MatterEvidence.eventID(source: refNamespace,
                    topic: key + ":" + String(day) + ":" + paragraph.keyHash, ordinal: 0)
                if var previous = events[key]?[id] {
                    previous.evidenceIDs.append(source.id)
                    if source.createdAt < previous.date {
                        previous.recordedAt = originals[source.id] ?? source.createdAt
                        previous.eventAt = correctedEventAt
                    }
                    events[key]?[id] = previous
                } else {
                    var event = MatterEvent(id: id, title: title, detail: paragraph.text,
                        recordedAt: originals[source.id] ?? source.createdAt,
                        eventAt: correctedEventAt,
                        status: .explored, evidenceIDs: [source.id])
                    event.sequence = paragraph.ordinal; event.isReference = true
                    events[key, default: [:]][id] = event
                }
            }
        }
        return events.compactMap { key, rows in
            let ordered = rows.values.sorted { a, b in
                if a.date != b.date { return a.date < b.date }
                return a.sequence == b.sequence ? a.id.uuidString < b.id.uuidString : a.sequence < b.sequence
            }
            return ordered.isEmpty ? nil : MatterFile(id: key, title: names[key] ?? "保存的内容", events: ordered)
        }.sorted { $0.latest.date > $1.latest.date }
    }
    private static func hash(_ text: String) -> String {
        RecallHex.sha256(utf8: text)
    }
    private static func cachedParagraphs(for source: CaptureRecord) -> [ParagraphSlice] {
        let gen = source._contentGeneration
        let hit: [ParagraphSlice]? = paragraphCache.withLock { store in
            if let v = store.current[gen] { return v }
            if let v = store.backup[gen] { store.current[gen] = v; return v }
            return nil
        }
        if let hit { return hit }
        let computed = paragraphs(source.ocrText)
        paragraphCache.withLock { store in
            if store.current.count >= 8_192 {
                store.backup = store.current
                store.current.removeAll(keepingCapacity: true)
            }
            store.current[gen] = computed
        }
        return computed
    }
    private static func paragraphs(_ raw: String) -> [ParagraphSlice] {
        var result: [ParagraphSlice] = [], budget = 0
        for (index, line) in raw.components(separatedBy: .newlines).enumerated() {
            var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            text = speakerPrefixRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
            guard !text.hasPrefix("[内容·系统]"), !text.hasPrefix("[内容·片段]"),
                  (16...2200).contains(text.count),
                  !text.hasSuffix("…"), !text.hasSuffix("..."), !text.hasSuffix(".."),
                  !isLikelyTruncatedFragment(text) else { continue }
            var letterCount = 0
            var cjkCount = 0
            for ch in text {
                if ch.isLetter { letterCount += 1 }
                if ch.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) { cjkCount += 1 }
            }
            guard letterCount >= 10, (cjkCount >= 10 || letterCount >= 40) else { continue }
            let lower = text.lowercased()
            guard !paragraphChrome.contains(where: text.contains),
                  !systemBanners.contains(where: lower.contains),
                  codeOrUrlRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil,
                  (text.count >= 24 || text.contains(where: { "，。；：,.;:!?！？".contains($0) })) else { continue }
            guard budget + text.count <= 6500 else { continue }
            result.append(ParagraphSlice(text: text, ordinal: index, keyHash: hash(MatterEvidence.key(text)))); budget += text.count
            if result.count == 6 { break }
        }
        return result
    }
    private static func isLikelyTruncatedFragment(_ text: String) -> Bool {
        guard let last = text.last else { return true }
        let completeEnding = "。！？.!?”」』》）)".contains(last)
            || (last.isNumber && text.contains(where: { "。！？.!?".contains($0) }))
        if !completeEnding { return true }
        let nsRange = NSRange(text.startIndex..., in: text)
        if trailingTimeRegex.firstMatch(in: text, range: nsRange) != nil {
            return true
        }
        if gluedFragmentRegex.firstMatch(in: text, range: nsRange) != nil {
            return true
        }
        return false
    }
    private static func title(_ source: CaptureRecord, paragraphs: [String]) -> String {
        let window = (source.windowTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if (4...96).contains(window.count), window != source.sourceAppName,
           !genericWindowTitles.contains(MatterEvidence.key(window)), !window.contains("…"), !window.contains(".."), !window.contains("|"), !window.contains("×") { return window }
        if let heading = paragraphs.first(where: { (12...70).contains($0.count) && !$0.contains("…") && !$0.contains("..") }) { return heading }
        // A neutral source label deliberately makes no claim about the user's actions.
        return "保存的内容 · " + (source.sourceAppName ?? "本地记录")
    }
}

public struct MemoryOrganizationSummary: Sendable {
    public var records: Int
    public var textRecords: Int
    public var attributedRecords: Int
    public var matters: Int
    public var references: Int
    public var agreements: Int
    public var people: Int
    public var experiences: Int
    public init() {
        records = 0; textRecords = 0; attributedRecords = 0; matters = 0
        references = 0; agreements = 0; people = 0; experiences = 0
    }
    public init(state: RecallState) {
        records = state.captures.count
        textRecords = state.captures.filter { $0.ocrText.contains { !$0.isWhitespace } }.count
        attributedRecords = state.captures.filter { $0.textOrigin == .userInput || $0.ocrText.contains("[聊天·自己]") }.count
        let active = state.memoryKnowledge.claims.filter { $0.usable() }
        matters = Set(active.filter { $0.kind == .event }.map(\.subjectID)).count
        references = Set(active.filter { $0.kind == .reference }.map(\.subjectID)).count
        agreements = active.filter { $0.kind.isPersonal && $0.kind != .person && $0.scope != .conversation }.count
        people = Set(active.filter { $0.kind == .person }.map(\.subjectID)).count
        experiences = active.filter { $0.kind == .experience }.count
    }
    public var message: String {
        "已检查 \(records) 条记录（\(textRecords) 条含文字），整理出 \(matters) 个本人事项、\(references) 个记录主题、\(agreements) 条约定、\(people) 个人物线索和 \(experiences) 项历史经验。"
    }
}

public struct ReviewRecordCoverage: Sendable {
    public let totalRecords: Int
    public let periodRecords: Int
    public let textRecords: Int
    public let latestRecordAt: Date?
    init(totalRecords: Int, periodRecords: Int, textRecords: Int, latestRecordAt: Date?) {
        self.totalRecords = totalRecords; self.periodRecords = periodRecords
        self.textRecords = textRecords; self.latestRecordAt = latestRecordAt
    }
    public init(state: RecallState, period: ReviewPeriod) {
        let sources = state.correctedForAnalysis().captures.filter {
            $0.memoryDirective == nil && $0.eventTemplate != .dailyReview
                && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
        }
        totalRecords = sources.count
        let within = sources.filter { period.contains($0.createdAt) }
        periodRecords = within.count
        textRecords = within.filter { $0.ocrText.contains { !$0.isWhitespace } }.count
        latestRecordAt = sources.map(\.createdAt).max()
    }
}
