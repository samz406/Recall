import Foundation

public struct LocalDay: Codable, Hashable, Sendable {
    public var year: Int, month: Int, day: Int
    public var timeZoneIdentifier: String
    public init(_ date: Date = .now, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        year = c.year!; month = c.month!; day = c.day!; timeZoneIdentifier = timeZone.identifier
    }
    public var date: Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        return c.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }
    public var label: String {
        let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .none
        formatter.locale = RecallLocalization.locale
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier)
        return formatter.string(from: date) + " · " + timeZoneIdentifier
    }
    public var sortKey: Int { year * 10_000 + month * 100 + day }
}
public struct TextImportMetadata: Codable, Hashable, Sendable {
    public var source: String
    public var author: String?
    public var occurredAt: Date?
    public var importedAt: Date
    public var meetingSessionID: UUID?
    public var topicID: String? = nil
    public init(source: String, author: String? = nil, occurredAt: Date? = nil, importedAt: Date = .now, meetingSessionID: UUID? = nil) {
        self.source = source; self.author = author; self.occurredAt = occurredAt; self.importedAt = importedAt; self.meetingSessionID = meetingSessionID
    }
}
public struct MeetingSession: Identifiable, Codable, Hashable, Sendable {
    public var id = UUID()
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public init(title: String, startedAt: Date = .now) { self.title = title; self.startedAt = startedAt }
}
public struct IdentityBinding: Identifiable, Codable, Hashable, Sendable {
    public var id = UUID()
    public var bundleIdentifier: String
    public var windowTitle: String
    public var sender: String
    public var confirmedAt: Date = .now
    public init(bundleIdentifier: String, windowTitle: String, sender: String) {
        self.bundleIdentifier = bundleIdentifier; self.windowTitle = windowTitle; self.sender = sender
    }
}
public struct MCPGrant: Codable, Hashable, Sendable {
    public var token: String
    public var clientName: String
    public var from: Date
    public var through: Date
    public var allowReviews: Bool
    public var appIdentifiers: Set<String>
    public init(clientName: String, from: Date, through: Date, allowReviews: Bool = true, appIdentifiers: Set<String> = []) {
        token = UUID().uuidString + UUID().uuidString
        self.clientName = clientName; self.from = from; self.through = through; self.allowReviews = allowReviews; self.appIdentifiers = appIdentifiers
    }
}
public struct WorkflowSettings: Codable, Hashable, Sendable {
    public var onboardingCompleted = false
    public var identityBindings: [IdentityBinding] = []
    public var meetings: [MeetingSession] = []
    public var mcpGrant: MCPGrant?
    public var linkedTopics: [String: String]?
    public init() {}
}
public enum WorkflowError: LocalizedError {
    case invalid, changed, denied
    public var errorDescription: String? {
        RecallLocalization.text(self == .invalid ? "请填写完整内容。" : self == .changed ? "来源已变化，请重新打开后重试。" : "未授权访问此内容。")
    }
}
public extension ReminderStatus {
    var isAction: Bool { self == .planned || self == .scheduled || self == .snoozed }
    var needsNotification: Bool { self == .scheduled || self == .snoozed }
}
public extension FileMemoryStore {
    func linkReference(_ captureID: UUID, to topicID: String?) throws {
        guard let record = state.captures.first(where: { $0.id == captureID }),
              record.memoryDirective == nil, record.isMemoryEvidenceArchive != true,
              !state.privacy.excludedBundleIdentifiers.contains(record.sourceBundleIdentifier ?? ""),
              !state.matterCorrections.contains(where: {
                  ($0.kind == .inaccurate || $0.kind == .notMine) && $0.evidenceIDs.contains(captureID)
              }) else { throw WorkflowError.changed }
        var workflow = state.workflow
        var links = workflow.linkedTopics ?? [:]
        let live = Set(state.captures.map { $0.id.uuidString })
        links = links.filter { live.contains($0.key) }
        links[captureID.uuidString] = topicID
        workflow.linkedTopics = links
        try updateWorkflow(workflow)
    }

    func updateWorkflow(_ workflow: WorkflowSettings) throws {
        let before = state; state.workflow = workflow
        if before.workflow.identityBindings != workflow.identityBindings {
            var changed = Set<UUID>()
            for i in state.captures.indices {
                let messages = SourceNormalizer.messages(for: state.captures[i], bindings: workflow.identityBindings)
                let previousMessages = SourceNormalizer.messages(for: before.captures[i], bindings: before.workflow.identityBindings)
                if previousMessages != messages {
                    state.captures[i].sourceMessages = messages; state.captures[i].understanding = nil; changed.insert(state.captures[i].id)
                }
            }
            state.invalidateMemoryOutputs(sourceIDs: changed)
        }
        do { try persistReviewState() } catch { state = before; throw error }
    }
    @discardableResult func addToToday(id: UUID, now: Date = .now, timeZone: TimeZone = .current) throws -> Bool {
        guard let i = state.reminders.firstIndex(where: { $0.id == id }), state.reminders[i].status == .proposed else { return false }
        let row = state.reminders[i]
        let allowed = Set(EvidenceAccess.records(state).map(\.id))
        guard Set(row.sourceCaptureIDs).isSubset(of: allowed) else { throw WorkflowError.changed }
        let before = state
        state.reminders[i].status = .planned; state.reminders[i].acceptedAt = now
        state.reminders[i].plannedForDay = LocalDay(now, timeZone: timeZone)
        state.reminders[i].scheduledAt = nil; state.reminders[i].dueAt = nil; state.reminders[i].updatedAt = now
        do { try persistReviewState() } catch { state = before; throw error }
        return true
    }
    func undoAddToToday(id: UUID, acceptedAt: Date) throws {
        guard let i = state.reminders.firstIndex(where: { $0.id == id && $0.status == .planned && $0.acceptedAt == acceptedAt && $0.updatedAt == acceptedAt }) else { throw WorkflowError.changed }
        let before = state
        state.reminders[i].status = .proposed; state.reminders[i].acceptedAt = nil; state.reminders[i].plannedForDay = nil; state.reminders[i].updatedAt = .now
        do { try persistReviewState() } catch { state = before; throw error }
    }
    @discardableResult func saveText(_ text: String, title: String?, metadata: TextImportMetadata? = nil, recordedAt: Date = .now) throws -> CaptureRecord {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 250_000 else { throw WorkflowError.invalid }
        let safe = PrivacyEngine().redact(clean)
        guard recordedAt <= Date.now else { throw WorkflowError.invalid }
        var record = CaptureRecord(eventTemplate: .manualMoment, createdAt: recordedAt,
            sourceAppName: metadata?.source ?? "Recall", sourceBundleIdentifier: "im.recall.text",
            windowTitle: title, imageRelativePath: nil, contentHash: CaptureUnderstandingEngine.digest(safe),
            isRedacted: safe != clean, ocrText: safe, summary: title, tags: [], textOrigin: metadata == nil ? .userInput : .importedText)
        record.importMetadata = metadata; record.meetingSessionID = metadata?.meetingSessionID
        let before = state; state.captures.append(record)
        do { try persistReviewState(indexChanged: true) } catch { state = before; throw error }
        return record
    }
    @discardableResult func deleteMeeting(id: UUID) throws -> RecentlyDeletedMemory? {
        let ids = Set(state.captures.filter { $0.meetingSessionID == id }.map(\.id))
        if !ids.isEmpty { return try moveCapturesToRecentlyDeleted(ids: ids, reason: .noLongerNeeded, suppressSimilar: false) }
        var workflow = state.workflow; workflow.meetings.removeAll { $0.id == id }; try updateWorkflow(workflow); return nil
    }
}
