import Foundation

/// Source browsing is an identity/metadata view, not a new summary of the OCR.
/// No ranked sentence parsing, image decoding or model calls happen here.
public struct ChatSourceRow: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let app: String
    public let createdAt: Date
    public let citationNumber: Int?
    /// Safe, interpreted preview snippet (review detail, user note, or user-authored text — never raw screen OCR).
    public let snippet: String?

    public init(_ record: CaptureRecord, reviewTitle: String? = nil, reviewDetail: String? = nil, citationNumber: Int? = nil) {
        id = record.id
        createdAt = record.createdAt
        self.citationNumber = citationNumber
        app = Self.bounded(record.sourceAppName ?? "", limit: 64)
        let choices: [String?] = [
            record.correctedText,
            record.userNote,
            reviewTitle,
            record.understanding?.facts.first?.subject,
            InterpretedEvidence.readableText(record),
            Self.sanitizedWindowTitle(record.windowTitle, appName: app)
        ]
        let chosen = choices.compactMap(Self.firstNonEmptyLine).first ?? ""
        let resolvedTitle = Self.bounded(chosen, limit: 96)
        title = resolvedTitle

        let snippetChoices: [String?] = [
            reviewDetail,
            record.understanding?.facts.first?.statement,
            record.userNote,
            InterpretedEvidence.readableText(record)
        ]
        let chosenSnippet = snippetChoices
            .compactMap(Self.firstNonEmptyLine)
            .first(where: { candidate in
                let normalized = Self.bounded(candidate, limit: 140)
                return !normalized.isEmpty && normalized != resolvedTitle
            })
        snippet = chosenSnippet.map { Self.bounded($0, limit: 140) }
    }

    private static func sanitizedWindowTitle(_ raw: String?, appName: String) -> String? {
        guard let line = firstNonEmptyLine(raw) else { return nil }
        if !appName.isEmpty, line.caseInsensitiveCompare(appName) == .orderedSame { return nil }
        if LocalSummary.containsSessionPath(line) { return nil }
        return line
    }

    private static func firstNonEmptyLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let slice = String(text.prefix(384))
        for rawLine in slice.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        // Bound the input *before* trimming/counting, even for unusually large old summaries.
        let prefix = String(text.prefix(limit + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.count > limit ? String(prefix.prefix(limit)) + "…" : prefix
    }
}

public struct ChatSourcePage: Sendable {
    public static let pageSize = 20
    public let rows: [ChatSourceRow]
    public let total: Int
    public let page: Int
    public var pageCount: Int { max(1, (total + Self.pageSize - 1) / Self.pageSize) }
    public var firstPosition: Int { total == 0 ? 0 : page * Self.pageSize + 1 }
    public var lastPosition: Int { min(total, (page + 1) * Self.pageSize) }
}

/// Grouped source cluster collapsing repeated screenshots/frames of the same event or note into one readable citation entry.
public struct ChatSourceCluster: Identifiable, Sendable, Equatable {
    public var id: UUID { primaryRow.id }
    public let primaryRow: ChatSourceRow
    public let memberIDs: [UUID]
    public let citationNumbers: [Int]
    public var count: Int { memberIDs.count }
    public var isCitedInline: Bool

    public init(primaryRow: ChatSourceRow, memberIDs: [UUID], citationNumbers: [Int], isCitedInline: Bool) {
        self.primaryRow = primaryRow
        self.memberIDs = memberIDs
        self.citationNumbers = citationNumbers
        self.isCitedInline = isCitedInline
    }
}

public struct ChatSourceIndex: Sendable {
    public struct NumberedCitation: Hashable, Sendable {
        public let number: Int
        public let id: UUID

        public init(number: Int, id: UUID) {
            self.number = number
            self.id = id
        }
    }

    private let records: [UUID: CaptureRecord]
    private let reviewTitles: [UUID: String]
    private let reviewDetails: [UUID: String]

    public init(captures: [CaptureRecord], reviews: [DailySummary] = []) {
        records = Dictionary(captures.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var titles: [UUID: String] = [:]
        var details: [UUID: String] = [:]
        for review in reviews.sorted(by: { $0.day < $1.day }) {
            for entry in review.ledger {
                let text = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = entry.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                for id in entry.evidenceIDs {
                    if !text.isEmpty { titles[id] = text }
                    if !detail.isEmpty { details[id] = detail }
                }
            }
            for item in review.items {
                let text = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                for id in item.evidenceIDs {
                    if !text.isEmpty { titles[id] = text }
                    if !detail.isEmpty { details[id] = detail }
                }
            }
        }
        reviewTitles = titles
        reviewDetails = details
    }

    public func record(id: UUID) -> CaptureRecord? { records[id] }
    public func reviewTitle(for id: UUID) -> String? { reviewTitles[id] }

    public func row(for id: UUID, citationNumber: Int? = nil) -> ChatSourceRow? {
        records[id].map { ChatSourceRow($0, reviewTitle: reviewTitles[id], reviewDetail: reviewDetails[id], citationNumber: citationNumber) }
    }

    /// Parses inline `[n]` citation numbers referenced in an assistant message body.
    public static func inlineCitationNumbers(in content: String) -> Set<Int> {
        Set(AnswerGrounding.citationNumbers(content))
    }

    /// Clusters citations by event/note identity (`title + app`, or `app + day` when untitled) so repeated frames
    /// from the same note/event never appear as duplicate twin capsules. Cited clusters are always ordered first.
    public func clusters(for citations: [UUID], citedNumbers: Set<Int>? = nil) -> [ChatSourceCluster] {
        let entries = numberedEntries(for: citations).compactMap { entry -> ChatSourceRow? in
            guard entry.record != nil else { return nil }
            return row(for: entry.id, citationNumber: entry.number)
        }
        guard !entries.isEmpty else { return [] }
        let calendar = Calendar.current
        var grouped: [ChatSourceCluster] = []
        var keyToIndex: [String: Int] = [:]

        for row in entries {
            let num = row.citationNumber ?? 0
            let rowIsCited = citedNumbers.map { $0.contains(num) } ?? true
            let normalizedTitle = row.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedApp = row.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key: String
            if !normalizedTitle.isEmpty {
                key = "t:\(normalizedTitle)|a:\(normalizedApp)"
            } else {
                let dayKey = Int(calendar.startOfDay(for: row.createdAt).timeIntervalSince1970)
                key = "d:\(dayKey)|a:\(normalizedApp)"
            }
            if let idx = keyToIndex[key] {
                var existing = grouped[idx]
                var members = existing.memberIDs
                if !members.contains(row.id) { members.append(row.id) }
                var numbers = existing.citationNumbers
                if num > 0 && !numbers.contains(num) { numbers.append(num) }
                // Prefer an inline-cited row as primary so the capsule badge matches the inline [n] marker.
                let primary = (!existing.isCitedInline && rowIsCited) ? row : existing.primaryRow
                existing = ChatSourceCluster(
                    primaryRow: primary,
                    memberIDs: members,
                    citationNumbers: numbers,
                    isCitedInline: existing.isCitedInline || rowIsCited
                )
                grouped[idx] = existing
            } else {
                keyToIndex[key] = grouped.count
                grouped.append(ChatSourceCluster(
                    primaryRow: row,
                    memberIDs: [row.id],
                    citationNumbers: num > 0 ? [num] : [],
                    isCitedInline: rowIsCited
                ))
            }
        }

        if let citedNumbers, !citedNumbers.isEmpty {
            let cited = grouped.filter(\.isCitedInline)
            let supporting = grouped.filter { !$0.isCitedInline }
            return cited + supporting
        }
        return grouped
    }

    /// Keep citation order, remove duplicates and references whose sources are no longer permitted.
    public func availableIDs(_ citations: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return citations.filter { records[$0] != nil && seen.insert($0).inserted }
    }

    /// Preserves each citation's 1-based position from `citations` even if earlier records were deleted.
    public func numberedEntries(for citations: [UUID]) -> [(number: Int, id: UUID, record: CaptureRecord?)] {
        var seen = Set<UUID>()
        var result: [(number: Int, id: UUID, record: CaptureRecord?)] = []
        result.reserveCapacity(citations.count)
        for (index, id) in citations.enumerated() where seen.insert(id).inserted {
            result.append((number: index + 1, id: id, record: records[id]))
        }
        return result
    }

    public func page(citations: [UUID], search: String = "", page: Int = 0) throws -> ChatSourcePage {
        let numbered = numberedEntries(for: citations)
            .filter { $0.record != nil }
            .map { NumberedCitation(number: $0.number, id: $0.id) }
        return try self.page(numberedCitations: numbered, search: search, page: page)
    }

    public func page(numberedCitations: [(number: Int, id: UUID)], search: String = "", page: Int = 0) throws -> ChatSourcePage {
        try self.page(
            numberedCitations: numberedCitations.map { NumberedCitation(number: $0.number, id: $0.id) },
            search: search,
            page: page
        )
    }

    public func page(numberedCitations: [NumberedCitation], search: String = "", page: Int = 0) throws -> ChatSourcePage {
        try Task.checkCancellation()
        var seen = Set<UUID>()
        let available = numberedCitations.filter { records[$0.id] != nil && seen.insert($0.id).inserted }
        let query = String(search.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
        let selected: [NumberedCitation]
        if query.isEmpty {
            selected = available
        } else {
            selected = try available.filter { item in
                try Task.checkCancellation()
                guard let row = row(for: item.id, citationNumber: item.number) else { return false }
                return row.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || row.app.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        let lastPage = max(0, (selected.count - 1) / ChatSourcePage.pageSize)
        let current = min(max(0, page), lastPage), start = current * ChatSourcePage.pageSize
        let visible = selected.dropFirst(start).prefix(ChatSourcePage.pageSize)
        let rows = try visible.compactMap { item -> ChatSourceRow? in
            try Task.checkCancellation()
            return row(for: item.id, citationNumber: item.number)
        }
        return ChatSourcePage(rows: rows, total: selected.count, page: current)
    }
}
