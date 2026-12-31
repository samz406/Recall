import Foundation

/// 问一问只拿模型整理过的内容当材料：每日回顾的事项、记录理解出的事实、主题与提醒，以及用户自己输入或导入的文字。
/// 屏幕 OCR 原文只用于检索定位，不发给回答模型，也不出现在回答里。
public struct InterpretedEvidence: Sendable {
    /// One readable piece of material. `id` is what the answer cites; `sourceIDs` are the records behind it.
    public struct Entry: Sendable {
        package var id: UUID
        package var day: Date
        package var label: String
        package var text: String
        package var sourceIDs: [UUID]

        package init(id: UUID, day: Date, label: String, text: String, sourceIDs: [UUID]) {
            self.id = id
            self.day = day
            self.label = label
            self.text = text
            self.sourceIDs = sourceIDs
        }

        /// The shape the answer model and the check read: a record whose text is the interpreted content.
        var record: CaptureRecord {
            CaptureRecord(id: id, eventTemplate: .dailyReview, createdAt: day, sourceAppName: label,
                          sourceBundleIdentifier: "im.recall.interpreted", contentHash: "interpreted-\(id.uuidString)", ocrText: text)
        }
    }

    let state: RecallState
    let calendar: Calendar
    private let captures: [UUID: CaptureRecord]

    init(state: RecallState, calendar: Calendar = .current) {
        self.state = state
        self.calendar = calendar
        captures = Dictionary(state.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Text the user typed, imported, selected or corrected reads cleanly. Raw screen OCR does not.
    static func readableText(_ record: CaptureRecord) -> String? {
        if let corrected = record.correctedText, !corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return corrected }
        switch record.textOrigin {
        case .userInput, .importedText, .selectedText: return record.ocrText
        case .screenOCR, nil: return nil
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "completed", "done": "已完成"
        case "inProgress": "进行中"
        case "pending": "待处理"
        case "blocked": "受阻"
        case "cancelled": "已取消"
        default: "状态未明"
        }
    }

    /// Truncates interpreted text cleanly at sentence/clause/word boundaries so fallback lists never end mid-word ("Gm...").
    public static func cleanClip(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 1, trimmed.count > limit else { return trimmed }
        let prefix = String(trimmed.prefix(limit))
        let minKeep = max(12, Int(Double(limit) * 0.6))
        let strongBreaks: Set<Character> = ["。", "！", "？", "\n", "；", ";", "!", "?"]
        if let idx = prefix.lastIndex(where: { strongBreaks.contains($0) }),
           prefix.distance(from: prefix.startIndex, to: idx) >= minKeep {
            return String(prefix[...idx]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let softBreaks: Set<Character> = ["，", ",", "、", "：", ":", " ", "）", ")"]
        if let idx = prefix.lastIndex(where: { softBreaks.contains($0) }),
           prefix.distance(from: prefix.startIndex, to: idx) >= minKeep {
            let cut = String(prefix[..<idx]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、：:；;")))
            if !cut.isEmpty { return cut + "…" }
        }
        return String(trimmed.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Joins an optional title and detail without producing "X：X" duplication.
    public static func composeTitleAndDetail(title: String, detail: String, topic: String? = nil) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTopic = topic?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normTitle = cleanTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let normDetail = cleanDetail.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let head: String
        if !cleanTopic.isEmpty, !cleanTitle.localizedCaseInsensitiveContains(cleanTopic) {
            head = "[\(cleanTopic)] \(cleanTitle)"
        } else {
            head = cleanTitle
        }
        if cleanDetail.isEmpty || normDetail == normTitle {
            return head
        }
        if !normTitle.isEmpty, normDetail.hasPrefix(normTitle) {
            return (!cleanTopic.isEmpty && !cleanDetail.localizedCaseInsensitiveContains(cleanTopic))
                ? "[\(cleanTopic)] \(cleanDetail)"
                : cleanDetail
        }
        return head.isEmpty ? cleanDetail : "\(head)：\(cleanDetail)"
    }

    /// The entries of one saved review: highlighted items first, then the day's other matters/agreements,
    /// followed by structured reference/reading notes from the review ledger so study materials and non-highlighted
    /// records remain answerable without exposing raw OCR.
    /// When `coreOnly` is true (used for long multi-week spans), auxiliary reference fragments are omitted unless
    /// a day has no core items at all.
    func entries(of review: DailySummary, budget: Int, coreOnly: Bool = false) -> [Entry] {
        let day = calendar.startOfDay(for: review.day)
        var result: [Entry] = []
        var titles: Set<String> = []
        var used = 0
        func add(id: UUID, topic: String?, title: String, detail: String, status: String?, kind: DailyItemKind?, sourceIDs: [UUID]) {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !sourceIDs.isEmpty, titles.insert(title).inserted else { return }
            var text = Self.composeTitleAndDetail(title: title, detail: detail, topic: topic)
            if let status { text += "（" + Self.statusLabel(status) + "）" }
            text = Self.cleanClip(PrivacyEngine().redact(text), limit: 600)
            guard used + text.count <= budget || result.isEmpty else { return }
            used += text.count
            let label = kind == .reference ? "每日回顾·资料线索" : "每日回顾"
            result.append(Entry(id: id, day: day, label: label, text: text, sourceIDs: sourceIDs))
        }
        if coreOnly {
            let primaryItems = review.items.filter { $0.knowledge?.kind != .reference }
            let chosenItems = primaryItems.isEmpty ? review.items : primaryItems
            for item in chosenItems {
                add(id: item.id, topic: item.knowledge?.topic, title: item.title, detail: item.detail,
                    status: item.knowledge?.status, kind: item.knowledge?.kind, sourceIDs: item.evidenceIDs)
            }
            if result.isEmpty {
                for entry in review.ledger where entry.kind == .matter || entry.kind == .agreement {
                    add(id: entry.id, topic: entry.topic, title: entry.title, detail: entry.detail,
                        status: entry.status, kind: entry.kind, sourceIDs: entry.evidenceIDs)
                }
            }
            return result
        }
        for item in review.items {
            add(id: item.id, topic: item.knowledge?.topic, title: item.title, detail: item.detail,
                status: item.knowledge?.status, kind: item.knowledge?.kind, sourceIDs: item.evidenceIDs)
        }
        for entry in review.ledger where entry.kind == .matter || entry.kind == .agreement {
            add(id: entry.id, topic: entry.topic, title: entry.title, detail: entry.detail,
                status: entry.status, kind: entry.kind, sourceIDs: entry.evidenceIDs)
        }
        for entry in review.ledger where entry.kind == .reference || entry.kind == .preference {
            add(id: entry.id, topic: entry.topic, title: entry.title, detail: entry.detail,
                status: entry.status, kind: entry.kind, sourceIDs: entry.evidenceIDs)
        }
        return result
    }

    /// A single record's own interpretation: current understanding facts, or text the user wrote. Nil means only raw OCR exists.
    func entry(for record: CaptureRecord) -> Entry? {
        let day = calendar.startOfDay(for: record.createdAt)
        let label = record.sourceAppName ?? "记录"
        if let understood = record.understanding, isCurrent(understood) {
            let primary = understood.facts.filter { $0.kind != .reference }
            let chosen = primary.isEmpty ? understood.facts : primary
            let facts = chosen.prefix(8).map { "- " + $0.statement }
            if !facts.isEmpty {
                return Entry(id: record.id, day: day, label: label, text: PrivacyEngine().redact(String(facts.joined(separator: "\n").prefix(600))), sourceIDs: [record.id])
            }
        }
        guard let text = Self.readableText(record)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return Entry(id: record.id, day: day, label: label, text: PrivacyEngine().redact(String(text.prefix(600))), sourceIDs: [record.id])
    }

    /// Records first map to review entries that cite them, then to their own interpretation.
    /// Records with neither are returned as uncovered, so the answer can say which days still need a review.
    func entries(forRecords ids: [UUID], reviews: [DailySummary]) -> (entries: [Entry], uncovered: [CaptureRecord]) {
        var result: [Entry] = []
        var seen: Set<UUID> = []
        var uncovered: [CaptureRecord] = []
        let reviewEntries = reviews.flatMap { entries(of: $0, budget: .max) }
        for id in ids {
            let citing = reviewEntries.filter { $0.sourceIDs.contains(id) }
            if !citing.isEmpty {
                for entry in citing where seen.insert(entry.id).inserted { result.append(entry) }
                continue
            }
            guard let record = captures[id] else { continue }
            if let own = entry(for: record) {
                if seen.insert(own.id).inserted { result.append(own) }
            } else {
                uncovered.append(record)
            }
        }
        return (result, uncovered)
    }

    private func isCurrent(_ result: CaptureUnderstanding) -> Bool {
        guard result.processorVersion == CaptureUnderstandingEngine.version, !result.sourceVersions.isEmpty else { return false }
        return result.sourceVersions.allSatisfy { id, signature in
            captures[id].map { CaptureUnderstandingEngine.eligible($0, in: state) && CaptureUnderstandingEngine.sourceVersion($0, in: state) == signature } ?? false
        }
    }

    /// Collapses twin entries produced when a `MemoryClaim` mirrors a `DailySummaryItem` over the same source records.
    static func deduplicate(_ entries: [Entry]) -> [Entry] {
        var kept: [Entry] = []
        for candidate in entries where !kept.contains(where: { isDuplicate(candidate, of: $0) }) {
            kept.append(candidate)
        }
        return kept
    }

    static func isDuplicate(_ candidate: Entry, of existing: Entry) -> Bool {
        if candidate.id == existing.id { return true }
        let rawA = normalizedFingerprint(candidate.text, stripLeadingTopic: false)
        let rawB = normalizedFingerprint(existing.text, stripLeadingTopic: false)
        if !rawA.isEmpty, rawA == rawB { return true }
        let coreA = normalizedFingerprint(candidate.text, stripLeadingTopic: true)
        let coreB = normalizedFingerprint(existing.text, stripLeadingTopic: true)
        if !coreA.isEmpty, coreA == coreB { return true }
        guard candidate.day == existing.day,
              !Set(candidate.sourceIDs).isDisjoint(with: existing.sourceIDs) else { return false }
        let compareA = coreA.isEmpty ? rawA : coreA
        let compareB = coreB.isEmpty ? rawB : coreB
        guard compareA.count >= 14, compareB.count >= 14 else { return false }
        if compareA.contains(compareB) || compareB.contains(compareA) { return true }
        return compareA.count >= 24 && compareB.count >= 24 && compareA.prefix(24) == compareB.prefix(24)
    }

    private static func normalizedFingerprint(_ text: String, stripLeadingTopic: Bool) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        body = body.replacingOccurrences(of: #"（(?:已完成|进行中|待处理|受阻|已取消|状态未明)）$"#, with: "", options: .regularExpression)
        if body.hasSuffix("…") { body.removeLast() }
        if stripLeadingTopic {
            body = body.replacingOccurrences(of: #"^[\[\【][^\]\】]{1,30}[\]\】]\s*"#, with: "", options: .regularExpression)
            if let colon = body.firstIndex(where: { $0 == "：" || $0 == ":" }),
               body.distance(from: body.startIndex, to: colon) <= 24 {
                let tail = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if tail.count >= 12 { body = tail }
            }
        }
        return body.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }
}
