import Foundation

public enum EvidenceAccess {
    public static func permits(_ review: DailySummary, in state: RecallState, allowedIDs: Set<UUID>) -> Bool {
        guard !review.items.isEmpty, !review.sourceCaptureIDs.isEmpty, Set(review.sourceCaptureIDs).isSubset(of: allowedIDs) else { return false }
        let records = Dictionary(uniqueKeysWithValues: records(state).map { ($0.id, $0) })
        return review.items.allSatisfy { item in
            guard !item.evidenceIDs.isEmpty, Set(item.evidenceIDs).isSubset(of: allowedIDs), let versions = item.knowledge?.sourceVersions else { return false }
            return item.evidenceIDs.allSatisfy { id in records[id].map { versions[id.uuidString] == CaptureUnderstandingEngine.sourceVersion($0, in: state) } == true }
        }
    }

    private static func allowed(_ record: CaptureRecord, invalid: Set<UUID>, excluded: Set<String>) -> Bool {
        !invalid.contains(record.id) && !excluded.contains(record.sourceBundleIdentifier ?? "")
            && record.memoryDirective == nil && record.isMemoryEvidenceArchive != true && record.eventTemplate != .dailyReview
    }

    public static func records(_ state: RecallState) -> [CaptureRecord] {
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        return state.captures.filter { allowed($0, invalid: invalid, excluded: state.privacy.excludedBundleIdentifiers) }
    }

    /// For a row action, validate only its sources and stop as soon as all are accounted for.
    static func liveIDs(_ requested: Set<UUID>, in state: RecallState) -> Set<UUID> {
        guard !requested.isEmpty else { return [] }
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        var result = Set<UUID>()
        for record in state.captures where requested.contains(record.id) {
            if allowed(record, invalid: invalid, excluded: state.privacy.excludedBundleIdentifiers) {
                result.insert(record.id)
                if result.count == requested.count { break }
            }
        }
        return result
    }
}
public enum EvidenceLinkRouter {
    public static func captureID(_ url: URL) -> UUID? {
        guard url.scheme == "recall", url.host == "capture", url.query == nil, url.fragment == nil,
              url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }
    public static func link(_ id: UUID) -> String { "recall://capture/" + id.uuidString }
}
public struct EvidenceExport: Sendable {
    public let markdown: String
    public let sourceVersions: [UUID: String]
    public let messageID: UUID
    public let messageVersion: String
}
public enum EvidenceExportBuilder {
    public static func answer(_ message: ConversationMessage, state: RecallState, now: Date = .now) throws -> EvidenceExport {
        guard message.role == .assistant, !message.citations.isEmpty else { throw WorkflowError.invalid }
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        guard message.citations.allSatisfy({ records[$0] != nil }) else { throw WorkflowError.changed }
        let saved = state.messages.first { $0.id == message.id }
        guard saved?.content == message.content, saved?.citations == message.citations else { throw WorkflowError.changed }
        // Unversioned historical answers remain readable but must be regenerated before source export.
        guard let expectedVersions = message.sourceVersions,
              message.citations.allSatisfy({ id in expectedVersions[id.uuidString] == records[id].map { CaptureUnderstandingEngine.sourceVersion($0, in: state) } }) else { throw WorkflowError.changed }
        var reviewQuotes: [UUID: [String]] = [:]
        for summary in state.dailySummaries.sorted(by: { $0.day < $1.day }) {
            for row in summary.ledger {
                let quotes = row.quotes.map(\.text)
                guard !quotes.isEmpty else { continue }
                for id in row.evidenceIDs { reviewQuotes[id, default: []].append(contentsOf: quotes) }
            }
            for item in summary.items {
                guard let quotes = item.knowledge?.quotes, !quotes.isEmpty else { continue }
                for id in item.evidenceIDs { reviewQuotes[id, default: []].append(contentsOf: quotes) }
            }
        }
        var versions: [UUID: String] = [:]
        var sections = ["# Recall", publicText(message.content), "## " + RecallLocalization.text("回答依据"),
            RecallLocalization.text("以下来源支持整段回答，不表示每句话都有单独核验。")]
        for id in message.citations {
            guard let record = records[id] else { throw WorkflowError.changed }
            versions[id] = CaptureUnderstandingEngine.sourceVersion(record, in: state)
            let label = escape(publicText(record.sourceAppName ?? "Record"))
            let date = ISO8601DateFormatter().string(from: record.createdAt)
            let rawExcerpt: String
            if record.correctedText != nil
                || record.textOrigin == .userInput
                || record.textOrigin == .importedText
                || record.textOrigin == .selectedText {
                rawExcerpt = record.correctedText ?? record.ocrText
            } else if let clean = SourceEvidenceExcerpt.text(
                for: record,
                quotes: reviewQuotes[id] ?? [],
                context: message.content,
                limit: 360
            ) {
                rawExcerpt = clean
            } else {
                rawExcerpt = record.ocrText
            }
            let quote = publicText(rawExcerpt).prefix(360)
            sections.append("- **\(label)** · \(date)\n\n" + quote.components(separatedBy: .newlines).map { "> " + escape($0) }.joined(separator: "\n"))
        }
        sections.append("---\n" + RecallLocalization.text("创建时间") + ": " + ISO8601DateFormatter().string(from: now))
        return EvidenceExport(markdown: sections.joined(separator: "\n\n"), sourceVersions: versions, messageID: message.id, messageVersion: messageVersion(message))
    }
    public static func validate(_ export: EvidenceExport, state: RecallState) -> Bool {
        guard let message = state.messages.first(where: { $0.id == export.messageID }), messageVersion(message) == export.messageVersion else { return false }
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        return export.sourceVersions.allSatisfy { id, version in records[id].map { CaptureUnderstandingEngine.sourceVersion($0, in: state) == version } == true }
    }
    private static func messageVersion(_ message: ConversationMessage) -> String {
        CaptureUnderstandingEngine.digest(message.content + "\n" + message.citations.map(\.uuidString).joined(separator: ","))
    }
    static func publicText(_ text: String) -> String {
        PrivacyEngine().redact(text)
            .replacingOccurrences(of: #"(?i)file://[^\s<>)]*"#, with: "[local path omitted]", options: .regularExpression)
            .replacingOccurrences(of: #"/(?:Users|home|private|workspace|var)/[^\s<>)]*"#, with: "[local path omitted]", options: .regularExpression)
    }
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]").replacingOccurrences(of: "`", with: "\\`")
    }
}
