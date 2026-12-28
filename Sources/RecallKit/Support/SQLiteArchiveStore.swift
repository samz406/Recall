import CSQLite
import Foundation

public struct SQLiteArchiveValidation: Sendable, Equatable {
    public var schemaVersion: Int
    public var writeGeneration: Int64
    public var captureRevision: Int64
    public var migrationCompleted: Bool
    public var captureCount: Int
    public var hasNonEmptyAPIKey: Bool
}

public struct SQLiteArchiveLoadResult: Sendable {
    public var state: RecallState
    var conversationArchive: ConversationArchive?
    public var writeGeneration: Int64
    public var captureRevision: Int64
    public var migrationCompleted: Bool
}

public struct SQLiteArchiveRowCounts: Sendable, Equatable {
    public var captures: Int
    public var captureBodies: Int
    public var captureRecognitions: Int
    public var dailySummaries: Int
    public var weeklyReports: Int
    public var reminders: Int
    public var eventRules: Int
    public var memoryClaims: Int
    public var cognitionThreads: Int
}

/// Authoritative Schema v3 SQLite storage for Recall.
/// Hot metadata and bodies live in normalized tables; `capture_recognitions` is a cold table
/// never loaded into `RecallState` at startup and mutated only via explicit interfaces.
public final class SQLiteArchiveStore: @unchecked Sendable {
    public static let currentSchemaVersion = 3

    private let databaseURL: URL
    private let readOnly: Bool
    private var database: OpaquePointer?
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var cachedMinOrdinal: Int?

    public init(databaseURL: URL, readOnly: Bool = false) throws {
        self.databaseURL = databaseURL
        self.readOnly = readOnly
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if readOnly {
            try Self.verifySQLiteHeaderIfExists(databaseURL)
        } else if FileManager.default.fileExists(atPath: databaseURL.path) {
            try Self.verifySQLiteHeaderIfExists(databaseURL)
        }

        var pointer: OpaquePointer?
        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX)
            : (SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX)
        guard sqlite3_open_v2(databaseURL.path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw ArchiveReliabilityError.invalidArchive
        }
        database = pointer

        do {
            if readOnly {
                try executeUnlocked("PRAGMA busy_timeout = 5000;")
                try executeUnlocked("PRAGMA query_only = ON;")
                try executeUnlocked("PRAGMA cache_size = -4096;")
                try executeUnlocked("PRAGMA mmap_size = 0;")
            } else {
                try executeUnlocked("PRAGMA journal_mode = WAL;")
                try executeUnlocked("PRAGMA synchronous = FULL;")
                try executeUnlocked("PRAGMA foreign_keys = ON;")
                try executeUnlocked("PRAGMA secure_delete = ON;")
                try executeUnlocked("PRAGMA busy_timeout = 5000;")
                try executeUnlocked("PRAGMA journal_size_limit = 33554432;")
                try executeUnlocked("PRAGMA cache_size = -8192;")
                try executeUnlocked("PRAGMA mmap_size = 0;")
                try executeUnlocked("PRAGMA temp_store = MEMORY;")
                try createSchemaUnlocked()
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
            }
        } catch {
            sqlite3_close(pointer)
            database = nil
            throw error
        }
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let database {
            if !readOnly {
                try? executeUnlocked("PRAGMA wal_checkpoint(PASSIVE);")
            }
            sqlite3_close(database)
            self.database = nil
        }
    }

    // MARK: - Header & Integrity Validation

    private static let sqliteMagic = Data("SQLite format 3\0".utf8)

    public static func verifySQLiteHeaderIfExists(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ArchiveReliabilityError.missingPrimary
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ArchiveReliabilityError.invalidArchive
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        guard header.count == 16, header == sqliteMagic else {
            throw ArchiveReliabilityError.invalidArchive
        }
    }

    public static func validateDatabase(at url: URL) throws -> SQLiteArchiveValidation {
        try verifySQLiteHeaderIfExists(url)
        let store = try SQLiteArchiveStore(databaseURL: url, readOnly: true)
        defer { store.close() }
        return try store.validateIntegrity()
    }

    public func validateIntegrity() throws -> SQLiteArchiveValidation {
        lock.lock()
        defer { lock.unlock() }
        // 1. quick_check(1)
        let checkResult = try querySingleTextUnlocked("PRAGMA quick_check(1);")
        guard checkResult?.lowercased() == "ok" else {
            throw ArchiveReliabilityError.invalidArchive
        }
        // 2. archive_meta
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var stmt: OpaquePointer?
        let sql = "SELECT schema_version, write_generation, capture_revision, migration_completed FROM archive_meta WHERE id = 1;"
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw ArchiveReliabilityError.invalidArchive
        }
        let version = Int(sqlite3_column_int64(stmt, 0))
        if version > Self.currentSchemaVersion {
            throw ArchiveReliabilityError.unsupportedVersion
        }
        guard version == Self.currentSchemaVersion else {
            throw ArchiveReliabilityError.invalidArchive
        }
        let writeGen = sqlite3_column_int64(stmt, 1)
        let capRev = sqlite3_column_int64(stmt, 2)
        let completed = sqlite3_column_int64(stmt, 3) == 1
        let capCount = Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM captures;") ?? 0)

        var hasAPIKey = false
        if let llmBlob = try querySingleBlobUnlocked("SELECT payload FROM kv_settings WHERE key = ?;", [.text("llm_configuration")]),
           let cfg = try? decoder.decode(LLMConfiguration.self, from: llmBlob),
           !cfg.apiKey.isEmpty {
            hasAPIKey = true
        }

        return SQLiteArchiveValidation(
            schemaVersion: version,
            writeGeneration: writeGen,
            captureRevision: capRev,
            migrationCompleted: completed,
            captureCount: capCount,
            hasNonEmptyAPIKey: hasAPIKey
        )
    }

    // MARK: - Schema v3 Creation

    private func createSchemaUnlocked() throws {
        try executeUnlocked("""
        CREATE TABLE IF NOT EXISTS archive_meta (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            schema_version INTEGER NOT NULL,
            write_generation INTEGER NOT NULL,
            data_generation TEXT,
            capture_revision INTEGER NOT NULL,
            migration_completed INTEGER NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS kv_settings (
            key TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS event_rules (
            id TEXT PRIMARY KEY,
            ordinal INTEGER NOT NULL,
            template TEXT NOT NULL,
            is_enabled INTEGER NOT NULL,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS captures (
            id TEXT PRIMARY KEY,
            ordinal INTEGER NOT NULL,
            event_template TEXT NOT NULL,
            created_at REAL NOT NULL,
            source_app_name TEXT,
            source_bundle_id TEXT,
            window_title TEXT,
            page_url TEXT,
            image_relative_path TEXT,
            content_hash TEXT NOT NULL,
            text_origin TEXT,
            has_recognition INTEGER NOT NULL DEFAULT 0,
            keep_text_indefinitely INTEGER NOT NULL DEFAULT 0,
            is_memory_evidence_archive INTEGER NOT NULL DEFAULT 0,
            header_payload BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_captures_created ON captures(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_captures_app_time ON captures(source_bundle_id, created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_captures_hash ON captures(content_hash);

        CREATE TABLE IF NOT EXISTS capture_bodies (
            capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE,
            ocr_text TEXT NOT NULL,
            corrected_text TEXT,
            source_messages_blob BLOB
        );

        CREATE TABLE IF NOT EXISTS capture_recognitions (
            capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE,
            lines_blob BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS capture_understandings (
            capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE,
            processor_version INTEGER NOT NULL,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS understanding_jobs (
            id TEXT PRIMARY KEY,
            capture_id TEXT NOT NULL,
            state TEXT NOT NULL,
            updated_at REAL NOT NULL,
            payload BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_understanding_jobs_capture ON understanding_jobs(capture_id);

        CREATE TABLE IF NOT EXISTS daily_summaries (
            id TEXT PRIMARY KEY,
            day REAL NOT NULL,
            generation_kind TEXT NOT NULL,
            payload BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_daily_summaries_day ON daily_summaries(day DESC);

        CREATE TABLE IF NOT EXISTS weekly_reports (
            id TEXT PRIMARY KEY,
            period_start REAL NOT NULL,
            period_end REAL NOT NULL,
            payload BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_weekly_reports_start ON weekly_reports(period_start DESC);

        CREATE TABLE IF NOT EXISTS review_templates (
            id TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS review_schedules (
            id TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS review_categories (
            topic_id TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );

        CREATE TABLE IF NOT EXISTS reminders (
            id TEXT PRIMARY KEY,
            status TEXT NOT NULL,
            due_at REAL,
            payload BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_reminders_status_due ON reminders(status, due_at);

        CREATE TABLE IF NOT EXISTS episodes (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS projects (project_key TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS user_memories (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS insights (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS insight_feedback (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS learned_routines (id TEXT PRIMARY KEY, payload BLOB NOT NULL);

        CREATE TABLE IF NOT EXISTS memory_claims (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS memory_entities (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS memory_suppression_rules (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS matter_corrections (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS summary_feedback (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS topic_reviews (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS topic_groups (id TEXT PRIMARY KEY, payload BLOB NOT NULL);

        CREATE TABLE IF NOT EXISTS cognition_threads (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS cognition_stances (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS cognition_concepts (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS cognition_signals (id TEXT PRIMARY KEY, payload BLOB NOT NULL);

        CREATE TABLE IF NOT EXISTS persona_observations (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS persona_traits (dimension TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS persona_jobs (id TEXT PRIMARY KEY, payload BLOB NOT NULL);

        CREATE TABLE IF NOT EXISTS recently_deleted_memories (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS pending_file_deletions (path TEXT PRIMARY KEY);

        CREATE TABLE IF NOT EXISTS conversation_threads (
            thread_id TEXT PRIMARY KEY,
            ordinal INTEGER NOT NULL,
            is_active INTEGER NOT NULL,
            payload BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS conversation_messages (
            thread_id TEXT NOT NULL REFERENCES conversation_threads(thread_id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY(thread_id, ordinal)
        );
        """)
    }

    // MARK: - Helper Payloads for Normalized Storage

    private struct CaptureHeaderPayload: Codable {
        var isRedacted: Bool
        var summary: String?
        var tags: [String]
        var manualMatter: ManualMatterNote?
        var memoryDirective: MemoryDirective?
        var importMetadata: TextImportMetadata?
        var meetingSessionID: UUID?
        var userNote: String?
    }

    private struct MemoryKnowledgeMeta: Codable, Equatable {
        var dependencies: [MemoryDependency]
        var sourceVersions: [String: String]
        var suppressedKeys: [String]
        var updatedAt: Date?
        var organizationVersion: Int?
        var dailyFingerprint: String?
        var ledgerInputStamp: String?
        var pendingScreenshotDeletions: [String]
    }

    private struct CognitionMeta: Codable, Equatable {
        var snapshots: [CognitiveSnapshot]
        var processedLedgerVersions: [String: String]
        var refinedCandidateHashes: [String]
        var refinedPairHashes: [String]
        var verifiedStanceRelations: [VerifiedStanceRelation]
        var shownBridgeKeys: [String]
        var suppressedKeys: [String]
        var feedbackStats: [String: SignalFeedbackStats]
        var reviewResponses: [String: InsightResponse]?
        var analysis: ThinkingAnalysis?
        var presentationDates: [Date]?
        var actionEvents: [CognitionActionEvent]
        var jobs: [CognitionJob]
        var topicLastOpenedAt: [String: Date]
        var lastDetectorRunAt: Date?
        var lastProactiveNoticeWeekKey: String?
        var needsStanceShiftRefresh: Bool
        var revision: UUID
    }

    private struct MiscState: Codable {
        var pendingRecoveryCleanup: Bool?
        var conversationSummary: String?
        var conversationSummaryCoveredMessageCount: Int?
        var dailyReviewCheckpoints: [DailyReviewCheckpoint]
        var pendingDailyReviewMaintenance: [UUID]
        var dailyReviewAttemptedDays: [Date]
        var dailyReviewScheduledRefreshTriggers: [String: Date]
        var topicAliases: [String: String]
        var dismissedExperienceIDs: [String]
        var experienceHintsEnabled: Bool
        var pendingPersonaRefresh: [UUID]
        var dismissedPersonaDimensions: [PersonaDimension]
        var personaProfileRevision: UUID
        var personaProfileVersion: Int
        var rejectedPersonaEvidence: [String]
        var reviewAttemptMetrics: [ReviewAttemptMetric]
        var todayDecisions: [String: TodayDecision]?
        var dismissedTodayHints: [String: TodayHintDismissal]?
        var attentionInbox: [AttentionNotice]
        var aboutMeCleanResetVersion: Int?
    }

    private struct ConversationThreadHeader: Codable {
        var id: UUID
        var title: String
        var customTitle: String?
        var isPinned: Bool
        var topicID: String?
        var recentDays: Int?
        var lastCitedSourceIDs: [UUID]
        var conversationSummary: String?
        var coveredMessageCount: Int
        var createdAt: Date
        var updatedAt: Date
    }

    private struct ConversationMeta: Codable {
        var activeThreadID: UUID?
        var activeScope: String
        var scopes: [String: ConversationArchive.Scope]
        var activeThreadByScope: [String: UUID]
    }

    private static func memoryKnowledgeMeta(from k: MemoryKnowledge) -> MemoryKnowledgeMeta {
        MemoryKnowledgeMeta(
            dependencies: k.dependencies,
            sourceVersions: k.sourceVersions,
            suppressedKeys: k.suppressedKeys,
            updatedAt: k.updatedAt,
            organizationVersion: k.organizationVersion,
            dailyFingerprint: k.dailyFingerprint,
            ledgerInputStamp: k.ledgerInputStamp,
            pendingScreenshotDeletions: k.pendingScreenshotDeletions
        )
    }

    private static func cognitionMeta(from c: CognitionState) -> CognitionMeta {
        CognitionMeta(
            snapshots: c.snapshots,
            processedLedgerVersions: c.processedLedgerVersions,
            refinedCandidateHashes: c.refinedCandidateHashes,
            refinedPairHashes: c.refinedPairHashes,
            verifiedStanceRelations: c.verifiedStanceRelations,
            shownBridgeKeys: c.shownBridgeKeys,
            suppressedKeys: c.suppressedKeys,
            feedbackStats: c.feedbackStats,
            reviewResponses: c.reviewResponses,
            analysis: c.analysis,
            presentationDates: c.presentationDates,
            actionEvents: c.actionEvents,
            jobs: c.jobs,
            topicLastOpenedAt: c.topicLastOpenedAt,
            lastDetectorRunAt: c.lastDetectorRunAt,
            lastProactiveNoticeWeekKey: c.lastProactiveNoticeWeekKey,
            needsStanceShiftRefresh: c.needsStanceShiftRefresh,
            revision: c.revision
        )
    }

    private static func miscState(from s: RecallState) -> MiscState {
        MiscState(
            pendingRecoveryCleanup: s.pendingRecoveryCleanup,
            conversationSummary: s.conversationSummary,
            conversationSummaryCoveredMessageCount: s.conversationSummaryCoveredMessageCount,
            dailyReviewCheckpoints: s.dailyReviewCheckpoints,
            pendingDailyReviewMaintenance: s.pendingDailyReviewMaintenance,
            dailyReviewAttemptedDays: s.dailyReviewAttemptedDays,
            dailyReviewScheduledRefreshTriggers: s.dailyReviewScheduledRefreshTriggers,
            topicAliases: s.topicAliases,
            dismissedExperienceIDs: s.dismissedExperienceIDs,
            experienceHintsEnabled: s.experienceHintsEnabled,
            pendingPersonaRefresh: s.pendingPersonaRefresh,
            dismissedPersonaDimensions: s.dismissedPersonaDimensions,
            personaProfileRevision: s.personaProfileRevision,
            personaProfileVersion: s.personaProfileVersion,
            rejectedPersonaEvidence: s.rejectedPersonaEvidence,
            reviewAttemptMetrics: s.reviewAttemptMetrics,
            todayDecisions: s.todayDecisions,
            dismissedTodayHints: s.dismissedTodayHints,
            attentionInbox: s.attentionInbox,
            aboutMeCleanResetVersion: s.aboutMeCleanResetVersion
        )
    }

    // MARK: - Full Bulk Import (Fresh DB or Migration)

    /// Writes the entire initial `RecallState` (including cold `recognition` blobs) in a single transaction.
    /// Hard-asserts `state.llmConfiguration.apiKey.isEmpty`.
    func bulkWriteInitial(
        state: RecallState,
        conversationArchive: ConversationArchive?,
        markCompleted: Bool = true
    ) throws -> Int64 {
        guard state.llmConfiguration.apiKey.isEmpty else {
            throw CredentialError.unavailable
        }
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            let now = Date.now.timeIntervalSince1970
            let initialGen: Int64 = 1
            try stepUnlocked(
                "INSERT OR REPLACE INTO archive_meta(id, schema_version, write_generation, data_generation, capture_revision, migration_completed, updated_at) VALUES (1, ?, ?, ?, ?, ?, ?);",
                [
                    .int(Int64(Self.currentSchemaVersion)),
                    .int(initialGen),
                    state.dataGeneration.map { .text($0.uuidString) } ?? .null,
                    .int(1),
                    .int(markCompleted ? 1 : 0),
                    .double(now)
                ]
            )
            try writeAllKVSettingsUnlocked(from: state)

            for (idx, rule) in state.rules.enumerated() {
                try upsertRuleUnlocked(rule, ordinal: idx)
            }
            for (idx, capture) in state.captures.enumerated() {
                try upsertCaptureUnlocked(capture, ordinal: idx, writeColdRecognition: capture.recognition)
            }
            for job in state.understandingJobs { try upsertUnderstandingJobUnlocked(job) }
            for summary in state.dailySummaries { try upsertDailySummaryUnlocked(summary) }
            for report in state.weeklyReports { try upsertWeeklyReportUnlocked(report) }
            for template in state.reviewTemplates { try upsertBlobRowUnlocked("review_templates", keyCol: "id", key: template.id, value: template) }
            for schedule in state.reviewSchedules { try upsertBlobRowUnlocked("review_schedules", keyCol: "id", key: schedule.id.uuidString, value: schedule) }
            for (topicID, cat) in state.reviewCategories { try upsertBlobRowUnlocked("review_categories", keyCol: "topic_id", key: topicID, value: cat) }
            for reminder in state.reminders { try upsertReminderUnlocked(reminder) }
            for ep in state.episodes { try upsertBlobRowUnlocked("episodes", keyCol: "id", key: ep.id.uuidString, value: ep) }
            for proj in state.projects { try upsertBlobRowUnlocked("projects", keyCol: "project_key", key: proj.projectKey, value: proj) }
            for mem in state.userMemories { try upsertBlobRowUnlocked("user_memories", keyCol: "id", key: mem.id.uuidString, value: mem) }
            for ins in state.insights { try upsertBlobRowUnlocked("insights", keyCol: "id", key: ins.id.uuidString, value: ins) }
            for fb in state.insightFeedback { try upsertBlobRowUnlocked("insight_feedback", keyCol: "id", key: fb.id.uuidString, value: fb) }
            for rt in state.learnedRoutines { try upsertBlobRowUnlocked("learned_routines", keyCol: "id", key: rt.id.uuidString, value: rt) }

            for claim in state.memoryKnowledge.claims { try upsertBlobRowUnlocked("memory_claims", keyCol: "id", key: claim.id.uuidString, value: claim) }
            for entity in state.memoryKnowledge.entities { try upsertBlobRowUnlocked("memory_entities", keyCol: "id", key: entity.id, value: entity) }
            for rule in state.memorySuppressionRules { try upsertBlobRowUnlocked("memory_suppression_rules", keyCol: "id", key: rule.id.uuidString, value: rule) }
            for corr in state.matterCorrections { try upsertBlobRowUnlocked("matter_corrections", keyCol: "id", key: corr.id.uuidString, value: corr) }
            for fb in state.summaryFeedback { try upsertBlobRowUnlocked("summary_feedback", keyCol: "id", key: fb.id.uuidString, value: fb) }
            for tr in state.topicReviews { try upsertBlobRowUnlocked("topic_reviews", keyCol: "id", key: tr.id, value: tr) }
            for tg in state.topicGroups { try upsertBlobRowUnlocked("topic_groups", keyCol: "id", key: tg.id, value: tg) }

            for th in state.cognition.threads { try upsertBlobRowUnlocked("cognition_threads", keyCol: "id", key: th.id.uuidString, value: th) }
            for st in state.cognition.stances { try upsertBlobRowUnlocked("cognition_stances", keyCol: "id", key: st.id.uuidString, value: st) }
            for co in state.cognition.concepts { try upsertBlobRowUnlocked("cognition_concepts", keyCol: "id", key: co.id, value: co) }
            for sig in state.cognition.signals { try upsertBlobRowUnlocked("cognition_signals", keyCol: "id", key: sig.id.uuidString, value: sig) }

            for obs in state.personaTraitObservations { try upsertBlobRowUnlocked("persona_observations", keyCol: "id", key: obs.id.uuidString, value: obs) }
            for trait in state.personaTraits { try upsertBlobRowUnlocked("persona_traits", keyCol: "dimension", key: trait.dimension.rawValue, value: trait) }
            for job in state.personaRefreshJobs { try upsertBlobRowUnlocked("persona_jobs", keyCol: "id", key: job.id.uuidString, value: job) }

            for del in state.recentlyDeletedMemories { try upsertBlobRowUnlocked("recently_deleted_memories", keyCol: "id", key: del.id.uuidString, value: del) }
            for path in state.pendingFileDeletions ?? [] {
                try stepUnlocked("INSERT OR REPLACE INTO pending_file_deletions(path) VALUES (?);", [.text(path)])
            }
            if let conversationArchive {
                try writeConversationArchiveUnlocked(conversationArchive)
            }
            try executeUnlocked("COMMIT;")
            return initialGen
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
    }

    public func markMigrationCompleted() throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("UPDATE archive_meta SET migration_completed = 1, updated_at = \(Date.now.timeIntervalSince1970) WHERE id = 1;")
    }

    public func rowCounts() throws -> SQLiteArchiveRowCounts {
        lock.lock()
        defer { lock.unlock() }
        return SQLiteArchiveRowCounts(
            captures: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM captures;") ?? 0),
            captureBodies: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM capture_bodies;") ?? 0),
            captureRecognitions: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM capture_recognitions;") ?? 0),
            dailySummaries: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM daily_summaries;") ?? 0),
            weeklyReports: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM weekly_reports;") ?? 0),
            reminders: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM reminders;") ?? 0),
            eventRules: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM event_rules;") ?? 0),
            memoryClaims: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM memory_claims;") ?? 0),
            cognitionThreads: Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM cognition_threads;") ?? 0)
        )
    }

    // MARK: - Startup Load (Cold `capture_recognitions` NOT Loaded!)

    public func loadState() throws -> SQLiteArchiveLoadResult {
        let validation = try validateIntegrity()
        guard validation.migrationCompleted else {
            throw ArchiveReliabilityError.invalidArchive
        }

        lock.lock()
        defer { lock.unlock() }

        var state = RecallState()
        state.schemaVersion = validation.schemaVersion
        if let dg = try querySingleTextUnlocked("SELECT data_generation FROM archive_meta WHERE id = 1;"),
           let uuid = UUID(uuidString: dg) {
            state.dataGeneration = uuid
        }

        // KV settings
        let kv = try loadAllKVUnlocked()
        if let data = kv["workflow"] { state.workflow = try decode(WorkflowSettings.self, from: data) }
        if let data = kv["privacy"] { state.privacy = try decode(PrivacySettings.self, from: data) }
        if let data = kv["llm_configuration"] { state.llmConfiguration = try decode(LLMConfiguration.self, from: data) }
        if let data = kv["daily_summary_settings"] { state.dailySummarySettings = try decode(DailySummarySettings.self, from: data) }
        if let data = kv["understanding_settings"] { state.understandingSettings = try decode(CaptureUnderstandingSettings.self, from: data) }
        if let data = kv["summary_feedback_settings"] { state.summaryFeedbackSettings = try decode(SummaryFeedbackSettings.self, from: data) }
        if let data = kv["memory_knowledge_settings"] { state.memoryKnowledgeSettings = try decode(MemoryKnowledgeSettings.self, from: data) }
        if let data = kv["persona_profile_settings"] { state.personaProfileSettings = try decode(PersonaProfileSettings.self, from: data) }
        if let data = kv["attention_settings"] { state.attentionSettings = try decode(AttentionSettings.self, from: data) }
        if let data = kv["meeting_brief_settings"] { state.meetingBriefSettings = try decode(MeetingBriefSettings.self, from: data) }
        if let data = kv["cognition_settings"] { state.cognition.settings = try decode(CognitionSettings.self, from: data) }
        if let data = kv["reminder_learning_profile"] { state.reminderLearningProfile = try decode(ReminderLearningProfile.self, from: data) }
        if let data = kv["chat_feedback_profile"] { state.chatFeedbackProfile = try decode(ChatFeedbackProfile.self, from: data) }
        if let data = kv["reminder_discovery_checkpoint"] { state.reminderDiscoveryCheckpoint = try decode(ReminderDiscoveryCheckpoint.self, from: data) }
        if let data = kv["topic_registry"] { state.topicRegistry = try decode(TopicRegistry.self, from: data) }
        if let data = kv["memory_knowledge_meta"] {
            let meta = try decode(MemoryKnowledgeMeta.self, from: data)
            state.memoryKnowledge.dependencies = meta.dependencies
            state.memoryKnowledge.sourceVersions = meta.sourceVersions
            state.memoryKnowledge.suppressedKeys = meta.suppressedKeys
            state.memoryKnowledge.updatedAt = meta.updatedAt
            state.memoryKnowledge.organizationVersion = meta.organizationVersion
            state.memoryKnowledge.dailyFingerprint = meta.dailyFingerprint
            state.memoryKnowledge.ledgerInputStamp = meta.ledgerInputStamp
            state.memoryKnowledge.pendingScreenshotDeletions = meta.pendingScreenshotDeletions
        }
        if let data = kv["cognition_meta"] {
            let meta = try decode(CognitionMeta.self, from: data)
            state.cognition.snapshots = meta.snapshots
            state.cognition.processedLedgerVersions = meta.processedLedgerVersions
            state.cognition.refinedCandidateHashes = meta.refinedCandidateHashes
            state.cognition.refinedPairHashes = meta.refinedPairHashes
            state.cognition.verifiedStanceRelations = meta.verifiedStanceRelations
            state.cognition.shownBridgeKeys = meta.shownBridgeKeys
            state.cognition.suppressedKeys = meta.suppressedKeys
            state.cognition.feedbackStats = meta.feedbackStats
            state.cognition.reviewResponses = meta.reviewResponses ?? [:]
            state.cognition.analysis = meta.analysis ?? ThinkingAnalysis()
            state.cognition.presentationDates = meta.presentationDates ?? []
            state.cognition.actionEvents = meta.actionEvents
            state.cognition.jobs = meta.jobs
            state.cognition.topicLastOpenedAt = meta.topicLastOpenedAt
            state.cognition.lastDetectorRunAt = meta.lastDetectorRunAt
            state.cognition.lastProactiveNoticeWeekKey = meta.lastProactiveNoticeWeekKey
            state.cognition.needsStanceShiftRefresh = meta.needsStanceShiftRefresh
            state.cognition.revision = meta.revision
        }
        if let data = kv["misc_state"] {
            let misc = try decode(MiscState.self, from: data)
            state.pendingRecoveryCleanup = misc.pendingRecoveryCleanup
            state.conversationSummary = misc.conversationSummary
            state.conversationSummaryCoveredMessageCount = misc.conversationSummaryCoveredMessageCount
            state.dailyReviewCheckpoints = misc.dailyReviewCheckpoints
            state.pendingDailyReviewMaintenance = misc.pendingDailyReviewMaintenance
            state.dailyReviewAttemptedDays = misc.dailyReviewAttemptedDays
            state.dailyReviewScheduledRefreshTriggers = misc.dailyReviewScheduledRefreshTriggers
            state.topicAliases = misc.topicAliases
            state.dismissedExperienceIDs = misc.dismissedExperienceIDs
            state.experienceHintsEnabled = misc.experienceHintsEnabled
            state.pendingPersonaRefresh = misc.pendingPersonaRefresh
            state.dismissedPersonaDimensions = misc.dismissedPersonaDimensions
            state.personaProfileRevision = misc.personaProfileRevision
            state.personaProfileVersion = misc.personaProfileVersion
            state.rejectedPersonaEvidence = misc.rejectedPersonaEvidence
            state.reviewAttemptMetrics = misc.reviewAttemptMetrics
            state.todayDecisions = misc.todayDecisions ?? [:]
            state.dismissedTodayHints = misc.dismissedTodayHints ?? [:]
            state.attentionInbox = misc.attentionInbox
            state.aboutMeCleanResetVersion = misc.aboutMeCleanResetVersion
        }

        // Event rules
        let loadedRules: [EventRule] = try loadOrderedBlobsUnlocked("SELECT payload FROM event_rules ORDER BY ordinal ASC;")
        if !loadedRules.isEmpty { state.rules = loadedRules }

        // Captures (joined with bodies + understandings; NEVER joins capture_recognitions!)
        state.captures = try loadHotCapturesUnlocked()

        // Collections
        state.understandingJobs = try loadBlobsUnlocked("SELECT payload FROM understanding_jobs ORDER BY rowid ASC;")
        state.dailySummaries = try loadBlobsUnlocked("SELECT payload FROM daily_summaries ORDER BY rowid ASC;")
        state.weeklyReports = try loadBlobsUnlocked("SELECT payload FROM weekly_reports ORDER BY rowid ASC;")
        state.reviewTemplates = try loadBlobsUnlocked("SELECT payload FROM review_templates;")
        state.reviewSchedules = try loadBlobsUnlocked("SELECT payload FROM review_schedules;")
        state.reviewCategories = try loadKeyedBlobsUnlocked("SELECT topic_id, payload FROM review_categories;")
        state.reminders = try loadBlobsUnlocked("SELECT payload FROM reminders;")
        state.episodes = try loadBlobsUnlocked("SELECT payload FROM episodes;")
        state.projects = try loadBlobsUnlocked("SELECT payload FROM projects;")
        state.userMemories = try loadBlobsUnlocked("SELECT payload FROM user_memories;")
        state.insights = try loadBlobsUnlocked("SELECT payload FROM insights;")
        state.insightFeedback = try loadBlobsUnlocked("SELECT payload FROM insight_feedback;")
        state.learnedRoutines = try loadBlobsUnlocked("SELECT payload FROM learned_routines;")

        state.memoryKnowledge.claims = try loadBlobsUnlocked("SELECT payload FROM memory_claims;")
        state.memoryKnowledge.entities = try loadBlobsUnlocked("SELECT payload FROM memory_entities;")
        state.memorySuppressionRules = try loadBlobsUnlocked("SELECT payload FROM memory_suppression_rules;")
        state.matterCorrections = try loadBlobsUnlocked("SELECT payload FROM matter_corrections;")
        state.summaryFeedback = try loadBlobsUnlocked("SELECT payload FROM summary_feedback;")
        state.topicReviews = try loadBlobsUnlocked("SELECT payload FROM topic_reviews;")
        state.topicGroups = try loadBlobsUnlocked("SELECT payload FROM topic_groups;")

        state.cognition.threads = try loadBlobsUnlocked("SELECT payload FROM cognition_threads;")
        state.cognition.stances = try loadBlobsUnlocked("SELECT payload FROM cognition_stances;")
        state.cognition.concepts = try loadBlobsUnlocked("SELECT payload FROM cognition_concepts;")
        state.cognition.signals = try loadBlobsUnlocked("SELECT payload FROM cognition_signals;")

        state.personaTraitObservations = try loadBlobsUnlocked("SELECT payload FROM persona_observations;")
        state.personaTraits = try loadBlobsUnlocked("SELECT payload FROM persona_traits;")
        state.personaRefreshJobs = try loadBlobsUnlocked("SELECT payload FROM persona_jobs;")

        state.recentlyDeletedMemories = try loadBlobsUnlocked("SELECT payload FROM recently_deleted_memories;")
        let pendingPaths = try loadTextColumnUnlocked("SELECT path FROM pending_file_deletions;")
        state.pendingFileDeletions = pendingPaths.isEmpty ? nil : pendingPaths

        let conversationArchive = try loadConversationArchiveUnlocked(kv: kv)
        return SQLiteArchiveLoadResult(
            state: state,
            conversationArchive: conversationArchive,
            writeGeneration: validation.writeGeneration,
            captureRevision: validation.captureRevision,
            migrationCompleted: validation.migrationCompleted
        )
    }

    // MARK: - Explicit Cold Table APIs (`capture_recognitions`)

    public func loadRecognition(for captureID: UUID) throws -> CaptureRecognition? {
        lock.lock()
        defer { lock.unlock() }
        guard let blob = try querySingleBlobUnlocked(
            "SELECT lines_blob FROM capture_recognitions WHERE capture_id = ?;",
            [.text(captureID.uuidString)]
        ) else { return nil }
        return try decoder.decode(CaptureRecognition.self, from: blob)
    }

    public func setRecognition(
        _ recognition: CaptureRecognition,
        for captureID: UUID,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: false, purgeWAL: false) {
            let blob = try encoder.encode(recognition)
            try stepUnlocked(
                "INSERT OR REPLACE INTO capture_recognitions(capture_id, lines_blob) VALUES (?, ?);",
                [.text(captureID.uuidString), .blob(blob)]
            )
            try stepUnlocked(
                "UPDATE captures SET has_recognition = 1 WHERE id = ?;",
                [.text(captureID.uuidString)]
            )
        }
    }

    public func clearRecognition(
        for captureID: UUID,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: false, purgeWAL: true) {
            try stepUnlocked(
                "DELETE FROM capture_recognitions WHERE capture_id = ?;",
                [.text(captureID.uuidString)]
            )
            try stepUnlocked(
                "UPDATE captures SET has_recognition = 0 WHERE id = ?;",
                [.text(captureID.uuidString)]
            )
        }
    }

    // MARK: - Direct Fast-Path Single-Row Commits

    public func insertCapture(
        _ capture: CaptureRecord,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: true, purgeWAL: false) {
            let minOrdinal: Int
            if let cached = cachedMinOrdinal {
                minOrdinal = cached
            } else {
                minOrdinal = Int(try querySingleIntUnlocked("SELECT MIN(ordinal) FROM captures;") ?? 1)
            }
            let nextOrdinal = minOrdinal - 1
            try upsertCaptureUnlocked(capture, ordinal: nextOrdinal, writeColdRecognition: capture.recognition, isNewInsert: true)
            cachedMinOrdinal = nextOrdinal
        }
    }

    /// Project membership lives in a single KV entry. Legacy topic migrations also
    /// update the affected thread headers, without rewriting conversation messages.
    func saveProjectGrouping(
        _ registry: TopicRegistry,
        conversations: ConversationArchive?,
        changedThreads: Set<UUID>,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: false, purgeWAL: false) {
            try Task.checkCancellation()
            try upsertKVUnlocked("topic_registry", value: registry)
            if let conversations {
                try writeConversationMetaUnlocked(conversations)
                for thread in conversations.threads where changedThreads.contains(thread.id) {
                    let header = try encodeThreadHeaderUnlocked(thread)
                    try stepUnlocked("UPDATE conversation_threads SET payload = ? WHERE thread_id = ?;",
                                     [.blob(header), .text(thread.id.uuidString)])
                }
            }
        }
    }

    public func saveReviewSchedule(
        _ schedule: ReviewSchedule,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: false, purgeWAL: false) {
            try upsertBlobRowUnlocked("review_schedules", keyCol: "id", key: schedule.id.uuidString, value: schedule)
        }
    }

    func saveConversationArchive(
        _ archive: ConversationArchive,
        expectedGeneration: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try performWriteTransactionUnlocked(expectedGeneration: expectedGeneration, bumpCaptureRevision: false, purgeWAL: false) {
            try writeConversationArchiveUnlocked(archive)
        }
    }

    // MARK: - Primary-Key Incremental Diff Commit (Hashable / Equatable — Zero Unchanged JSON Encoding!)

    public func commitDiff(
        from previous: RecallState,
        to next: RecallState,
        expectedGeneration: Int64,
        recognitionClears: Set<UUID> = [],
        recognitionUpserts: [UUID: CaptureRecognition] = [:],
        bumpCaptureRevision: Bool,
        purgeDeleted: Bool
    ) throws -> Int64 {
        guard next.llmConfiguration.apiKey.isEmpty else {
            throw CredentialError.unavailable
        }
        lock.lock()
        defer { lock.unlock() }

        return try performWriteTransactionUnlocked(
            expectedGeneration: expectedGeneration,
            bumpCaptureRevision: bumpCaptureRevision,
            purgeWAL: purgeDeleted
        ) {
            if previous.dataGeneration != next.dataGeneration {
                try stepUnlocked(
                    "UPDATE archive_meta SET data_generation = ? WHERE id = 1;",
                    [next.dataGeneration.map { .text($0.uuidString) } ?? .null]
                )
            }

            // 1. KV settings (diff per independent key)
            try diffKVSettingsUnlocked(from: previous, to: next)

            // 2. Event rules
            if previous.rules != next.rules {
                try diffOrderedKeyedUnlocked(
                    table: "event_rules",
                    keyCol: "id",
                    previous: previous.rules,
                    next: next.rules,
                    idOf: { $0.id.uuidString },
                    upsert: { rule, idx in try upsertRuleUnlocked(rule, ordinal: idx) }
                )
            }

            // 3. Captures (Equatable/Hashable diff by UUID — cold `recognition` is NEVER inferred by diff!)
            try diffCapturesUnlocked(
                previous: previous.captures,
                next: next.captures,
                recognitionUpserts: recognitionUpserts,
                recognitionClears: recognitionClears
            )

            // 4. Independent keyed tables
            try diffKeyedUnlocked("understanding_jobs", keyCol: "id", previous: previous.understandingJobs, next: next.understandingJobs, idOf: { $0.id.uuidString }, upsert: { try upsertUnderstandingJobUnlocked($0) })
            try diffKeyedUnlocked("daily_summaries", keyCol: "id", previous: previous.dailySummaries, next: next.dailySummaries, idOf: { $0.id.uuidString }, upsert: { try upsertDailySummaryUnlocked($0) })
            try diffKeyedUnlocked("weekly_reports", keyCol: "id", previous: previous.weeklyReports, next: next.weeklyReports, idOf: { $0.id.uuidString }, upsert: { try upsertWeeklyReportUnlocked($0) })
            try diffKeyedUnlocked("review_templates", keyCol: "id", previous: previous.reviewTemplates, next: next.reviewTemplates, idOf: \.id, upsert: { try upsertBlobRowUnlocked("review_templates", keyCol: "id", key: $0.id, value: $0) })
            try diffKeyedUnlocked("review_schedules", keyCol: "id", previous: previous.reviewSchedules, next: next.reviewSchedules, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("review_schedules", keyCol: "id", key: $0.id.uuidString, value: $0) })
            if previous.reviewCategories != next.reviewCategories {
                try diffDictionaryUnlocked("review_categories", keyCol: "topic_id", previous: previous.reviewCategories, next: next.reviewCategories)
            }
            try diffKeyedUnlocked("reminders", keyCol: "id", previous: previous.reminders, next: next.reminders, idOf: { $0.id.uuidString }, upsert: { try upsertReminderUnlocked($0) })

            try diffKeyedUnlocked("episodes", keyCol: "id", previous: previous.episodes, next: next.episodes, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("episodes", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("projects", keyCol: "project_key", previous: previous.projects, next: next.projects, idOf: \.projectKey, upsert: { try upsertBlobRowUnlocked("projects", keyCol: "project_key", key: $0.projectKey, value: $0) })
            try diffKeyedUnlocked("user_memories", keyCol: "id", previous: previous.userMemories, next: next.userMemories, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("user_memories", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("insights", keyCol: "id", previous: previous.insights, next: next.insights, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("insights", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("insight_feedback", keyCol: "id", previous: previous.insightFeedback, next: next.insightFeedback, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("insight_feedback", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("learned_routines", keyCol: "id", previous: previous.learnedRoutines, next: next.learnedRoutines, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("learned_routines", keyCol: "id", key: $0.id.uuidString, value: $0) })

            try diffKeyedUnlocked("memory_claims", keyCol: "id", previous: previous.memoryKnowledge.claims, next: next.memoryKnowledge.claims, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("memory_claims", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("memory_entities", keyCol: "id", previous: previous.memoryKnowledge.entities, next: next.memoryKnowledge.entities, idOf: \.id, upsert: { try upsertBlobRowUnlocked("memory_entities", keyCol: "id", key: $0.id, value: $0) })
            try diffKeyedUnlocked("memory_suppression_rules", keyCol: "id", previous: previous.memorySuppressionRules, next: next.memorySuppressionRules, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("memory_suppression_rules", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("matter_corrections", keyCol: "id", previous: previous.matterCorrections, next: next.matterCorrections, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("matter_corrections", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("summary_feedback", keyCol: "id", previous: previous.summaryFeedback, next: next.summaryFeedback, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("summary_feedback", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("topic_reviews", keyCol: "id", previous: previous.topicReviews, next: next.topicReviews, idOf: \.id, upsert: { try upsertBlobRowUnlocked("topic_reviews", keyCol: "id", key: $0.id, value: $0) })
            try diffKeyedUnlocked("topic_groups", keyCol: "id", previous: previous.topicGroups, next: next.topicGroups, idOf: \.id, upsert: { try upsertBlobRowUnlocked("topic_groups", keyCol: "id", key: $0.id, value: $0) })

            try diffKeyedUnlocked("cognition_threads", keyCol: "id", previous: previous.cognition.threads, next: next.cognition.threads, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("cognition_threads", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("cognition_stances", keyCol: "id", previous: previous.cognition.stances, next: next.cognition.stances, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("cognition_stances", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("cognition_concepts", keyCol: "id", previous: previous.cognition.concepts, next: next.cognition.concepts, idOf: \.id, upsert: { try upsertBlobRowUnlocked("cognition_concepts", keyCol: "id", key: $0.id, value: $0) })
            try diffKeyedUnlocked("cognition_signals", keyCol: "id", previous: previous.cognition.signals, next: next.cognition.signals, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("cognition_signals", keyCol: "id", key: $0.id.uuidString, value: $0) })

            try diffKeyedUnlocked("persona_observations", keyCol: "id", previous: previous.personaTraitObservations, next: next.personaTraitObservations, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("persona_observations", keyCol: "id", key: $0.id.uuidString, value: $0) })
            try diffKeyedUnlocked("persona_traits", keyCol: "dimension", previous: previous.personaTraits, next: next.personaTraits, idOf: { $0.dimension.rawValue }, upsert: { try upsertBlobRowUnlocked("persona_traits", keyCol: "dimension", key: $0.dimension.rawValue, value: $0) })
            try diffKeyedUnlocked("persona_jobs", keyCol: "id", previous: previous.personaRefreshJobs, next: next.personaRefreshJobs, idOf: { $0.id.uuidString }, upsert: { try upsertBlobRowUnlocked("persona_jobs", keyCol: "id", key: $0.id.uuidString, value: $0) })

            try diffNonEquatableKeyedUnlocked("recently_deleted_memories", keyCol: "id", previous: previous.recentlyDeletedMemories, next: next.recentlyDeletedMemories, idOf: { $0.id.uuidString })

            let prevPaths = Set(previous.pendingFileDeletions ?? [])
            let nextPaths = Set(next.pendingFileDeletions ?? [])
            if prevPaths != nextPaths {
                for removed in prevPaths.subtracting(nextPaths) {
                    try stepUnlocked("DELETE FROM pending_file_deletions WHERE path = ?;", [.text(removed)])
                }
                for added in nextPaths.subtracting(prevPaths) {
                    try stepUnlocked("INSERT OR REPLACE INTO pending_file_deletions(path) VALUES (?);", [.text(added)])
                }
            }
        }
    }

    // MARK: - SQLite Online Backup (`sqlite3_backup`)

    public func backup(to destinationURL: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let sourceDB = database else { throw ArchiveReliabilityError.invalidArchive }
        var destDB: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(destinationURL.path, &destDB, flags, nil) == SQLITE_OK, let destDB else {
            if let destDB { sqlite3_close(destDB) }
            throw ArchiveReliabilityError.invalidBackup
        }
        defer { sqlite3_close(destDB) }

        guard let backupHandle = sqlite3_backup_init(destDB, "main", sourceDB, "main") else {
            throw ArchiveReliabilityError.invalidBackup
        }
        let stepRC = sqlite3_backup_step(backupHandle, -1)
        let finishRC = sqlite3_backup_finish(backupHandle)
        guard stepRC == SQLITE_DONE, finishRC == SQLITE_OK else {
            throw ArchiveReliabilityError.invalidBackup
        }
        var err: UnsafeMutablePointer<CChar>?
        _ = sqlite3_exec(destDB, "PRAGMA journal_mode=DELETE;", nil, nil, &err)
        if let err { sqlite3_free(err) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }

    public func checkpointTruncate() throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // MARK: - Fast Read-Only Queries for MCP & CLI

    public func readWriteGeneration() throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let gen = try querySingleIntUnlocked("SELECT write_generation FROM archive_meta WHERE id = 1;") else {
            throw ArchiveReliabilityError.invalidArchive
        }
        return gen
    }

    public func readWorkflowSettings() throws -> WorkflowSettings {
        lock.lock()
        defer { lock.unlock() }
        guard let blob = try querySingleBlobUnlocked("SELECT payload FROM kv_settings WHERE key = ?;", [.text("workflow")]) else {
            return WorkflowSettings()
        }
        return try decoder.decode(WorkflowSettings.self, from: blob)
    }

    public func readPrivacySettings() throws -> PrivacySettings {
        lock.lock()
        defer { lock.unlock() }
        guard let blob = try querySingleBlobUnlocked("SELECT payload FROM kv_settings WHERE key = ?;", [.text("privacy")]) else {
            return PrivacySettings()
        }
        return try decoder.decode(PrivacySettings.self, from: blob)
    }

    public func readInvalidCorrectionCaptureIDs() throws -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        let corrections: [MatterCorrection] = try loadBlobsUnlocked("SELECT payload FROM matter_corrections;")
        return Set(corrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
    }

    /// Reads a single hot capture (with body) by ID for O(1) MCP `get_record_excerpt`.
    public func readHotCapture(id: UUID) throws -> CaptureRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return nil }
        let sql = """
        SELECT c.id, c.event_template, c.created_at, c.source_app_name, c.source_bundle_id,
               c.window_title, c.page_url, c.image_relative_path, c.content_hash, c.text_origin,
               c.has_recognition, c.keep_text_indefinitely, c.is_memory_evidence_archive, c.header_payload,
               b.ocr_text, b.corrected_text, b.source_messages_blob,
               u.payload
        FROM captures c
        INNER JOIN capture_bodies b ON b.capture_id = c.id
        LEFT JOIN capture_understandings u ON u.capture_id = c.id
        WHERE c.id = ?
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        bind(.text(id.uuidString), to: stmt, at: 1)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return try decodeHotCaptureRowUnlocked(stmt)
    }

    /// Targeted range/app-filtered read of hot captures for MCP `search_records` without decoding the whole archive.
    public func readHotCapturesInRange(
        from: Date,
        through: Date,
        appIdentifiers: Set<String>,
        excludedBundles: Set<String>,
        invalidIDs: Set<UUID>,
        candidateIDs: Set<UUID>? = nil,
        searchSubstring: String? = nil,
        limit: Int
    ) throws -> [CaptureRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return [] }
        var sql = """
        SELECT c.id, c.event_template, c.created_at, c.source_app_name, c.source_bundle_id,
               c.window_title, c.page_url, c.image_relative_path, c.content_hash, c.text_origin,
               c.has_recognition, c.keep_text_indefinitely, c.is_memory_evidence_archive, c.header_payload,
               b.ocr_text, b.corrected_text, b.source_messages_blob,
               u.payload
        FROM captures c
        INNER JOIN capture_bodies b ON b.capture_id = c.id
        LEFT JOIN capture_understandings u ON u.capture_id = c.id
        WHERE c.created_at >= ? AND c.created_at <= ?
          AND c.is_memory_evidence_archive = 0
          AND c.event_template != ?
        """
        var params: [SQLiteParam] = [
            .double(from.timeIntervalSince1970),
            .double(through.timeIntervalSince1970),
            .text(CaptureEventTemplate.dailyReview.rawValue)
        ]
        if let candidateIDs, !candidateIDs.isEmpty {
            let placeholders = Array(repeating: "?", count: candidateIDs.count).joined(separator: ",")
            sql += " AND c.id IN (\(placeholders))"
            for id in candidateIDs { params.append(.text(id.uuidString)) }
        }
        sql += " ORDER BY c.created_at DESC;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, param) in params.enumerated() { bind(param, to: stmt, at: Int32(offset + 1)) }

        var matched: [CaptureRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idStr = columnText(stmt, 0), let id = UUID(uuidString: idStr), invalidIDs.contains(id) {
                continue
            }
            let bundle = columnText(stmt, 4) ?? ""
            if excludedBundles.contains(bundle) { continue }
            if !appIdentifiers.isEmpty && !appIdentifiers.contains(bundle) { continue }

            // Fast pre-filter on body text before decoding header/messages JSON
            if let needle = searchSubstring, !needle.isEmpty {
                let body = columnText(stmt, 15) ?? columnText(stmt, 14) ?? ""
                let record = try decodeHotCaptureRowUnlocked(stmt)
                guard record.memoryDirective == nil, record.isMemoryEvidenceArchive != true else { continue }
                if body.localizedCaseInsensitiveContains(needle) || record.searchableText.localizedCaseInsensitiveContains(needle) {
                    matched.append(record)
                    if matched.count >= limit { break }
                }
            } else {
                let record = try decodeHotCaptureRowUnlocked(stmt)
                guard record.memoryDirective == nil, record.isMemoryEvidenceArchive != true else { continue }
                matched.append(record)
                if matched.count >= limit { break }
            }
        }
        return matched
    }

    public func readDailySummariesInRange(from: Date, through: Date) throws -> [DailySummary] {
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT payload FROM daily_summaries WHERE day >= ? AND day <= ? ORDER BY day DESC;"
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        bind(.double(from.timeIntervalSince1970), to: stmt, at: 1)
        bind(.double(through.timeIntervalSince1970), to: stmt, at: 2)
        var result: [DailySummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let blob = columnBlob(stmt, 0) else { continue }
            result.append(try decoder.decode(DailySummary.self, from: blob))
        }
        return result
    }

    public func readDailySummary(id: UUID) throws -> DailySummary? {
        lock.lock()
        defer { lock.unlock() }
        guard let blob = try querySingleBlobUnlocked("SELECT payload FROM daily_summaries WHERE id = ?;", [.text(id.uuidString)]) else {
            return nil
        }
        return try decoder.decode(DailySummary.self, from: blob)
    }

    private func decodeHotCaptureRowUnlocked(_ stmt: OpaquePointer) throws -> CaptureRecord {
        guard let idText = columnText(stmt, 0), let id = UUID(uuidString: idText),
              let tmplRaw = columnText(stmt, 1), let tmpl = CaptureEventTemplate(rawValue: tmplRaw),
              let hash = columnText(stmt, 8),
              let headerData = columnBlob(stmt, 13),
              let ocrText = columnText(stmt, 14) else {
            throw ArchiveReliabilityError.invalidArchive
        }
        let header = try decoder.decode(CaptureHeaderPayload.self, from: headerData)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        let textOrigin = columnText(stmt, 9).flatMap(CaptureTextOrigin.init(rawValue:))
        let hasRec = sqlite3_column_int64(stmt, 10) != 0
        let keepIndef = sqlite3_column_int64(stmt, 11) != 0 ? true : nil
        let isEvidenceArchive = sqlite3_column_int64(stmt, 12) != 0 ? true : nil
        let sourceMsgs: [SourceMessage]? = try columnBlob(stmt, 16).map { try decoder.decode([SourceMessage].self, from: $0) }
        let understanding: CaptureUnderstanding? = try columnBlob(stmt, 17).map { try decoder.decode(CaptureUnderstanding.self, from: $0) }

        var record = CaptureRecord(
            id: id,
            eventTemplate: tmpl,
            createdAt: createdAt,
            sourceAppName: columnText(stmt, 3),
            sourceBundleIdentifier: columnText(stmt, 4),
            windowTitle: columnText(stmt, 5),
            imageRelativePath: columnText(stmt, 7),
            contentHash: hash,
            isRedacted: header.isRedacted,
            ocrText: ocrText,
            summary: header.summary,
            tags: header.tags,
            textOrigin: textOrigin,
            manualMatter: header.manualMatter,
            memoryDirective: header.memoryDirective,
            isMemoryEvidenceArchive: isEvidenceArchive,
            recognition: nil,
            hasRecognition: hasRec,
            understanding: understanding
        )
        record.pageURL = columnText(stmt, 6)
        record.keepTextIndefinitely = keepIndef
        record.correctedText = columnText(stmt, 15)
        record.sourceMessages = sourceMsgs
        record.importMetadata = header.importMetadata
        record.meetingSessionID = header.meetingSessionID
        record.userNote = header.userNote
        return record
    }

    public func readCaptureDateSummary() throws -> (captureCount: Int, earliestCapture: Date?, latestCapture: Date?, dailySummaryCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        let capCount = Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM captures;") ?? 0)
        let sumCount = Int(try querySingleIntUnlocked("SELECT COUNT(*) FROM daily_summaries;") ?? 0)
        var earliest: Date?
        var latest: Date?
        if let database {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(database, "SELECT MIN(created_at), MAX(created_at) FROM captures;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    if sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                        earliest = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
                    }
                    if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
                        latest = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                    }
                }
            }
        }
        return (capCount, earliest, latest, sumCount)
    }

    public func loadBatchRecognitions(for captureIDs: [UUID]) throws -> [UUID: CaptureRecognition] {
        guard !captureIDs.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return [:] }
        var result: [UUID: CaptureRecognition] = [:]
        var stmt: OpaquePointer?
        let sql = "SELECT lines_blob FROM capture_recognitions WHERE capture_id = ?;"
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for id in captureIDs {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bind(.text(id.uuidString), to: stmt, at: 1)
            if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_blob(stmt, 0) {
                let len = Int(sqlite3_column_bytes(stmt, 0))
                let data = Data(bytes: ptr, count: len)
                if let rec = try? decoder.decode(CaptureRecognition.self, from: data) {
                    result[id] = rec
                }
            }
        }
        return result
    }

    // MARK: - Internal Transaction & Diff Machinery

    private func performWriteTransactionUnlocked(
        expectedGeneration: Int64,
        bumpCaptureRevision: Bool,
        purgeWAL: Bool,
        body: () throws -> Void
    ) throws -> Int64 {
        guard !readOnly else { throw ArchiveReliabilityError.invalidArchive }
        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            let currentGen = try querySingleIntUnlocked("SELECT write_generation FROM archive_meta WHERE id = 1;")
            guard currentGen == expectedGeneration else {
                try? executeUnlocked("ROLLBACK;")
                throw ArchiveReliabilityError.changedExternally
            }
            try body()
            let nextGen = expectedGeneration + 1
            let now = Date.now.timeIntervalSince1970
            if bumpCaptureRevision {
                try stepUnlocked(
                    "UPDATE archive_meta SET write_generation = ?, capture_revision = capture_revision + 1, updated_at = ? WHERE id = 1;",
                    [.int(nextGen), .double(now)]
                )
            } else {
                try stepUnlocked(
                    "UPDATE archive_meta SET write_generation = ?, updated_at = ? WHERE id = 1;",
                    [.int(nextGen), .double(now)]
                )
            }
            try executeUnlocked("COMMIT;")
            if purgeWAL {
                try executeUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
            }
            return nextGen
        } catch let err as ArchiveReliabilityError {
            try? executeUnlocked("ROLLBACK;")
            throw err
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func writeAllKVSettingsUnlocked(from state: RecallState) throws {
        guard state.llmConfiguration.apiKey.isEmpty else { throw CredentialError.unavailable }
        try upsertKVUnlocked("workflow", value: state.workflow)
        try upsertKVUnlocked("privacy", value: state.privacy)
        try upsertKVUnlocked("llm_configuration", value: state.llmConfiguration)
        try upsertKVUnlocked("daily_summary_settings", value: state.dailySummarySettings)
        try upsertKVUnlocked("understanding_settings", value: state.understandingSettings)
        try upsertKVUnlocked("summary_feedback_settings", value: state.summaryFeedbackSettings)
        try upsertKVUnlocked("memory_knowledge_settings", value: state.memoryKnowledgeSettings)
        try upsertKVUnlocked("persona_profile_settings", value: state.personaProfileSettings)
        try upsertKVUnlocked("attention_settings", value: state.attentionSettings)
        try upsertKVUnlocked("meeting_brief_settings", value: state.meetingBriefSettings)
        try upsertKVUnlocked("cognition_settings", value: state.cognition.settings)
        try upsertKVUnlocked("reminder_learning_profile", value: state.reminderLearningProfile)
        try upsertKVUnlocked("chat_feedback_profile", value: state.chatFeedbackProfile)
        try upsertKVUnlocked("reminder_discovery_checkpoint", value: state.reminderDiscoveryCheckpoint)
        try upsertKVUnlocked("topic_registry", value: state.topicRegistry)
        try upsertKVUnlocked("memory_knowledge_meta", value: Self.memoryKnowledgeMeta(from: state.memoryKnowledge))
        try upsertKVUnlocked("cognition_meta", value: Self.cognitionMeta(from: state.cognition))
        try upsertKVUnlocked("misc_state", value: Self.miscState(from: state))
    }

    private func diffKVSettingsUnlocked(from prev: RecallState, to next: RecallState) throws {
        guard next.llmConfiguration.apiKey.isEmpty else { throw CredentialError.unavailable }
        try upsertKVIfEncodedChangedUnlocked("workflow", prev: prev.workflow, next: next.workflow)
        if prev.privacy != next.privacy { try upsertKVUnlocked("privacy", value: next.privacy) }
        if prev.llmConfiguration != next.llmConfiguration { try upsertKVUnlocked("llm_configuration", value: next.llmConfiguration) }
        if prev.dailySummarySettings != next.dailySummarySettings { try upsertKVUnlocked("daily_summary_settings", value: next.dailySummarySettings) }
        if prev.understandingSettings != next.understandingSettings { try upsertKVUnlocked("understanding_settings", value: next.understandingSettings) }
        if prev.summaryFeedbackSettings != next.summaryFeedbackSettings { try upsertKVUnlocked("summary_feedback_settings", value: next.summaryFeedbackSettings) }
        if prev.memoryKnowledgeSettings != next.memoryKnowledgeSettings { try upsertKVUnlocked("memory_knowledge_settings", value: next.memoryKnowledgeSettings) }
        if prev.personaProfileSettings != next.personaProfileSettings { try upsertKVUnlocked("persona_profile_settings", value: next.personaProfileSettings) }
        if prev.attentionSettings != next.attentionSettings { try upsertKVUnlocked("attention_settings", value: next.attentionSettings) }
        if prev.meetingBriefSettings != next.meetingBriefSettings { try upsertKVUnlocked("meeting_brief_settings", value: next.meetingBriefSettings) }
        if prev.cognition.settings != next.cognition.settings { try upsertKVUnlocked("cognition_settings", value: next.cognition.settings) }
        if prev.reminderLearningProfile != next.reminderLearningProfile { try upsertKVUnlocked("reminder_learning_profile", value: next.reminderLearningProfile) }
        if prev.chatFeedbackProfile != next.chatFeedbackProfile { try upsertKVUnlocked("chat_feedback_profile", value: next.chatFeedbackProfile) }
        if prev.reminderDiscoveryCheckpoint != next.reminderDiscoveryCheckpoint { try upsertKVUnlocked("reminder_discovery_checkpoint", value: next.reminderDiscoveryCheckpoint) }
        if prev.topicRegistry != next.topicRegistry { try upsertKVUnlocked("topic_registry", value: next.topicRegistry) }

        let prevMK = Self.memoryKnowledgeMeta(from: prev.memoryKnowledge)
        let nextMK = Self.memoryKnowledgeMeta(from: next.memoryKnowledge)
        if prevMK != nextMK { try upsertKVUnlocked("memory_knowledge_meta", value: nextMK) }

        let prevCog = Self.cognitionMeta(from: prev.cognition)
        let nextCog = Self.cognitionMeta(from: next.cognition)
        if prevCog != nextCog { try upsertKVUnlocked("cognition_meta", value: nextCog) }

        let prevMisc = Self.miscState(from: prev)
        let nextMisc = Self.miscState(from: next)
        try upsertKVIfEncodedChangedUnlocked("misc_state", prev: prevMisc, next: nextMisc)
    }

    private func upsertKVUnlocked<T: Encodable>(_ key: String, value: T) throws {
        let data = try encoder.encode(value)
        try stepUnlocked("INSERT OR REPLACE INTO kv_settings(key, payload) VALUES (?, ?);", [.text(key), .blob(data)])
    }

    private func upsertKVIfEncodedChangedUnlocked<T: Encodable>(_ key: String, prev: T, next: T) throws {
        let prevData = try encoder.encode(prev)
        let nextData = try encoder.encode(next)
        if prevData != nextData {
            try stepUnlocked("INSERT OR REPLACE INTO kv_settings(key, payload) VALUES (?, ?);", [.text(key), .blob(nextData)])
        }
    }

    private func diffCapturesUnlocked(
        previous: [CaptureRecord],
        next: [CaptureRecord],
        recognitionUpserts: [UUID: CaptureRecognition],
        recognitionClears: Set<UUID>
    ) throws {
        if recognitionUpserts.isEmpty && recognitionClears.isEmpty {
            if previous == next { return }
            if previous.count == next.count && zip(previous, next).allSatisfy({ $0.id == $1.id }) {
                for (idx, cap) in next.enumerated() where previous[idx] != cap {
                    let existingOrd = try querySingleIntUnlocked("SELECT ordinal FROM captures WHERE id = ?;", [.text(cap.id.uuidString)])
                    try upsertCaptureUnlocked(cap, ordinal: Int(existingOrd ?? Int64(idx)), writeColdRecognition: nil)
                }
                return
            }
        }
        let prevMap = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let nextIDs = Set(next.map(\.id))

        // Delete removed captures (ON DELETE CASCADE removes capture_bodies, capture_recognitions, capture_understandings)
        for prev in previous where !nextIDs.contains(prev.id) {
            try stepUnlocked("DELETE FROM captures WHERE id = ?;", [.text(prev.id.uuidString)])
        }

        // Upsert only new or modified captures (Swift Hashable/Equatable check — zero JSON encoding for unchanged rows!)
        var minExistingOrdinal: Int?
        for (idx, cap) in next.enumerated() {
            if let old = prevMap[cap.id] {
                if old != cap {
                    let existingOrd = try querySingleIntUnlocked("SELECT ordinal FROM captures WHERE id = ?;", [.text(cap.id.uuidString)])
                    try upsertCaptureUnlocked(cap, ordinal: Int(existingOrd ?? Int64(idx)), writeColdRecognition: recognitionUpserts[cap.id])
                } else if let rec = recognitionUpserts[cap.id] {
                    let blob = try encoder.encode(rec)
                    try stepUnlocked("INSERT OR REPLACE INTO capture_recognitions(capture_id, lines_blob) VALUES (?, ?);", [.text(cap.id.uuidString), .blob(blob)])
                    try stepUnlocked("UPDATE captures SET has_recognition = 1 WHERE id = ?;", [.text(cap.id.uuidString)])
                }
            } else {
                let ord: Int
                if idx == 0 {
                    let currentMin = try minExistingOrdinal ?? Int(querySingleIntUnlocked("SELECT MIN(ordinal) FROM captures;") ?? 1)
                    ord = currentMin - 1
                    minExistingOrdinal = ord
                } else {
                    ord = idx
                }
                let coldRec = recognitionUpserts[cap.id] ?? cap.recognition
                try upsertCaptureUnlocked(cap, ordinal: ord, writeColdRecognition: coldRec)
            }
        }

        // Explicit cold recognition clears (never inferred by diff!)
        for id in recognitionClears where nextIDs.contains(id) {
            try stepUnlocked("DELETE FROM capture_recognitions WHERE capture_id = ?;", [.text(id.uuidString)])
            try stepUnlocked("UPDATE captures SET has_recognition = 0 WHERE id = ?;", [.text(id.uuidString)])
        }
    }

    private func upsertCaptureUnlocked(_ capture: CaptureRecord, ordinal: Int, writeColdRecognition: CaptureRecognition?, isNewInsert: Bool = false) throws {
        let header = CaptureHeaderPayload(
            isRedacted: capture.isRedacted,
            summary: capture.summary,
            tags: capture.tags,
            manualMatter: capture.manualMatter,
            memoryDirective: capture.memoryDirective,
            importMetadata: capture.importMetadata,
            meetingSessionID: capture.meetingSessionID,
            userNote: capture.userNote
        )
        let headerBlob = try encoder.encode(header)
        let idStr = capture.id.uuidString
        let hasRec = (writeColdRecognition != nil) || capture.hasRecognition

        // Use INSERT ... ON CONFLICT DO UPDATE (never INSERT OR REPLACE!) so ON DELETE CASCADE
        // does NOT silently wipe `capture_recognitions` when updating a hot header column!
        try stepUnlocked(
            """
            INSERT INTO captures(
                id, ordinal, event_template, created_at, source_app_name, source_bundle_id,
                window_title, page_url, image_relative_path, content_hash, text_origin,
                has_recognition, keep_text_indefinitely, is_memory_evidence_archive, header_payload
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                ordinal = excluded.ordinal,
                event_template = excluded.event_template,
                created_at = excluded.created_at,
                source_app_name = excluded.source_app_name,
                source_bundle_id = excluded.source_bundle_id,
                window_title = excluded.window_title,
                page_url = excluded.page_url,
                image_relative_path = excluded.image_relative_path,
                content_hash = excluded.content_hash,
                text_origin = excluded.text_origin,
                has_recognition = excluded.has_recognition,
                keep_text_indefinitely = excluded.keep_text_indefinitely,
                is_memory_evidence_archive = excluded.is_memory_evidence_archive,
                header_payload = excluded.header_payload;
            """,
            [
                .text(idStr),
                .int(Int64(ordinal)),
                .text(capture.eventTemplate.rawValue),
                .double(capture.createdAt.timeIntervalSince1970),
                capture.sourceAppName.map(SQLiteParam.text) ?? .null,
                capture.sourceBundleIdentifier.map(SQLiteParam.text) ?? .null,
                capture.windowTitle.map(SQLiteParam.text) ?? .null,
                capture.pageURL.map(SQLiteParam.text) ?? .null,
                capture.imageRelativePath.map(SQLiteParam.text) ?? .null,
                .text(capture.contentHash),
                capture.textOrigin.map { .text($0.rawValue) } ?? .null,
                .int(hasRec ? 1 : 0),
                .int(capture.keepTextIndefinitely == true ? 1 : 0),
                .int(capture.isMemoryEvidenceArchive == true ? 1 : 0),
                .blob(headerBlob)
            ]
        )

        let sourceMessagesBlob: SQLiteParam
        if let msgs = capture.sourceMessages {
            sourceMessagesBlob = .blob(try encoder.encode(msgs))
        } else {
            sourceMessagesBlob = .null
        }
        try stepUnlocked(
            "INSERT OR REPLACE INTO capture_bodies(capture_id, ocr_text, corrected_text, source_messages_blob) VALUES (?, ?, ?, ?);",
            [
                .text(idStr),
                .text(capture.ocrText),
                capture.correctedText.map(SQLiteParam.text) ?? .null,
                sourceMessagesBlob
            ]
        )

        if let rec = writeColdRecognition {
            let recBlob = try encoder.encode(rec)
            try stepUnlocked(
                "INSERT OR REPLACE INTO capture_recognitions(capture_id, lines_blob) VALUES (?, ?);",
                [.text(idStr), .blob(recBlob)]
            )
        }

        if let und = capture.understanding {
            let undBlob = try encoder.encode(und)
            try stepUnlocked(
                "INSERT OR REPLACE INTO capture_understandings(capture_id, processor_version, payload) VALUES (?, ?, ?);",
                [.text(idStr), .int(Int64(und.processorVersion)), .blob(undBlob)]
            )
        } else if !isNewInsert {
            try stepUnlocked("DELETE FROM capture_understandings WHERE capture_id = ?;", [.text(idStr)])
        }
    }

    private func loadHotCapturesUnlocked() throws -> [CaptureRecord] {
        guard let database else { return [] }
        let sql = """
        SELECT c.id, c.event_template, c.created_at, c.source_app_name, c.source_bundle_id,
               c.window_title, c.page_url, c.image_relative_path, c.content_hash, c.text_origin,
               c.has_recognition, c.keep_text_indefinitely, c.is_memory_evidence_archive, c.header_payload,
               b.ocr_text, b.corrected_text, b.source_messages_blob,
               u.payload
        FROM captures c
        INNER JOIN capture_bodies b ON b.capture_id = c.id
        LEFT JOIN capture_understandings u ON u.capture_id = c.id
        ORDER BY c.ordinal ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        var result: [CaptureRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idText = columnText(stmt, 0), let id = UUID(uuidString: idText),
                  let tmplRaw = columnText(stmt, 1), let tmpl = CaptureEventTemplate(rawValue: tmplRaw),
                  let hash = columnText(stmt, 8),
                  let headerData = columnBlob(stmt, 13),
                  let ocrText = columnText(stmt, 14) else {
                throw ArchiveReliabilityError.invalidArchive
            }
            let header = try decoder.decode(CaptureHeaderPayload.self, from: headerData)
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            let textOrigin = columnText(stmt, 9).flatMap(CaptureTextOrigin.init(rawValue:))
            let hasRec = sqlite3_column_int64(stmt, 10) != 0
            let keepIndef = sqlite3_column_int64(stmt, 11) != 0 ? true : nil
            let isEvidenceArchive = sqlite3_column_int64(stmt, 12) != 0 ? true : nil
            let sourceMsgs: [SourceMessage]? = try columnBlob(stmt, 16).map { try decoder.decode([SourceMessage].self, from: $0) }
            let understanding: CaptureUnderstanding? = try columnBlob(stmt, 17).map { try decoder.decode(CaptureUnderstanding.self, from: $0) }

            var record = CaptureRecord(
                id: id,
                eventTemplate: tmpl,
                createdAt: createdAt,
                sourceAppName: columnText(stmt, 3),
                sourceBundleIdentifier: columnText(stmt, 4),
                windowTitle: columnText(stmt, 5),
                imageRelativePath: columnText(stmt, 7),
                contentHash: hash,
                isRedacted: header.isRedacted,
                ocrText: ocrText,
                summary: header.summary,
                tags: header.tags,
                textOrigin: textOrigin,
                manualMatter: header.manualMatter,
                memoryDirective: header.memoryDirective,
                isMemoryEvidenceArchive: isEvidenceArchive,
                recognition: nil, // Cold table: intentionally nil on startup!
                hasRecognition: hasRec,
                understanding: understanding
            )
            record.pageURL = columnText(stmt, 6)
            record.keepTextIndefinitely = keepIndef
            record.correctedText = columnText(stmt, 15)
            record.sourceMessages = sourceMsgs
            record.importMetadata = header.importMetadata
            record.meetingSessionID = header.meetingSessionID
            record.userNote = header.userNote
            result.append(record)
        }
        return result
    }

    private func upsertRuleUnlocked(_ rule: EventRule, ordinal: Int) throws {
        let blob = try encoder.encode(rule)
        try stepUnlocked(
            "INSERT OR REPLACE INTO event_rules(id, ordinal, template, is_enabled, payload) VALUES (?, ?, ?, ?, ?);",
            [.text(rule.id.uuidString), .int(Int64(ordinal)), .text(rule.template.rawValue), .int(rule.isEnabled ? 1 : 0), .blob(blob)]
        )
    }

    private func upsertUnderstandingJobUnlocked(_ job: CaptureUnderstandingJob) throws {
        let blob = try encoder.encode(job)
        try stepUnlocked(
            "INSERT OR REPLACE INTO understanding_jobs(id, capture_id, state, updated_at, payload) VALUES (?, ?, ?, ?, ?);",
            [.text(job.id.uuidString), .text(job.captureID.uuidString), .text(job.state.rawValue), .double(job.updatedAt.timeIntervalSince1970), .blob(blob)]
        )
    }

    private func upsertDailySummaryUnlocked(_ summary: DailySummary) throws {
        let blob = try encoder.encode(summary)
        try stepUnlocked(
            "INSERT OR REPLACE INTO daily_summaries(id, day, generation_kind, payload) VALUES (?, ?, ?, ?);",
            [.text(summary.id.uuidString), .double(summary.day.timeIntervalSince1970), .text(summary.generationKind.rawValue), .blob(blob)]
        )
    }

    private func upsertWeeklyReportUnlocked(_ report: WeeklyReport) throws {
        let blob = try encoder.encode(report)
        try stepUnlocked(
            "INSERT OR REPLACE INTO weekly_reports(id, period_start, period_end, payload) VALUES (?, ?, ?, ?);",
            [.text(report.id.uuidString), .double(report.period.start.timeIntervalSince1970), .double(report.period.end.timeIntervalSince1970), .blob(blob)]
        )
    }

    private func upsertReminderUnlocked(_ reminder: ReminderCandidate) throws {
        let blob = try encoder.encode(reminder)
        try stepUnlocked(
            "INSERT OR REPLACE INTO reminders(id, status, due_at, payload) VALUES (?, ?, ?, ?);",
            [.text(reminder.id.uuidString), .text(reminder.status.rawValue), reminder.dueAt.map { .double($0.timeIntervalSince1970) } ?? .null, .blob(blob)]
        )
    }

    private func upsertBlobRowUnlocked<T: Encodable>(_ table: String, keyCol: String, key: String, value: T) throws {
        let blob = try encoder.encode(value)
        try stepUnlocked("INSERT OR REPLACE INTO \(table)(\(keyCol), payload) VALUES (?, ?);", [.text(key), .blob(blob)])
    }

    private func encodeThreadHeaderUnlocked(_ thread: ConversationArchive.Thread) throws -> Data {
        let header = ConversationThreadHeader(
            id: thread.id,
            title: thread.title,
            customTitle: thread.customTitle,
            isPinned: thread.isPinned,
            topicID: thread.topicID,
            recentDays: thread.recentDays,
            lastCitedSourceIDs: thread.lastCitedSourceIDs,
            conversationSummary: thread.conversationSummary,
            coveredMessageCount: thread.coveredMessageCount,
            createdAt: thread.createdAt,
            updatedAt: thread.updatedAt
        )
        return try encoder.encode(header)
    }

    private func writeConversationMetaUnlocked(_ archive: ConversationArchive) throws {
        let meta = ConversationMeta(
            activeThreadID: archive.activeThreadID,
            activeScope: archive.activeScope,
            scopes: archive.scopes,
            activeThreadByScope: archive.activeThreadByScope
        )
        try upsertKVUnlocked("conversation_meta", value: meta)
    }

    private func writeConversationArchiveUnlocked(_ archive: ConversationArchive) throws {
        try writeConversationMetaUnlocked(archive)

        try executeUnlocked("DELETE FROM conversation_messages;")
        try executeUnlocked("DELETE FROM conversation_threads;")
        for (idx, thread) in archive.threads.enumerated() {
            let headerBlob = try encodeThreadHeaderUnlocked(thread)
            try stepUnlocked(
                "INSERT INTO conversation_threads(thread_id, ordinal, is_active, payload) VALUES (?, ?, ?, ?);",
                [.text(thread.id.uuidString), .int(Int64(idx)), .int(thread.id == archive.activeThreadID ? 1 : 0), .blob(headerBlob)]
            )
            for (mIdx, message) in thread.messages.enumerated() {
                let msgBlob = try encoder.encode(message)
                try stepUnlocked(
                    "INSERT INTO conversation_messages(thread_id, ordinal, payload) VALUES (?, ?, ?);",
                    [.text(thread.id.uuidString), .int(Int64(mIdx)), .blob(msgBlob)]
                )
            }
        }
    }

    private func loadConversationArchiveUnlocked(kv: [String: Data]) throws -> ConversationArchive? {
        guard let metaData = kv["conversation_meta"] else { return nil }
        let meta = try decoder.decode(ConversationMeta.self, from: metaData)
        var archive = ConversationArchive()
        archive.activeThreadID = meta.activeThreadID
        archive.activeScope = meta.activeScope
        archive.scopes = meta.scopes
        archive.activeThreadByScope = meta.activeThreadByScope

        let headers: [ConversationThreadHeader] = try loadOrderedBlobsUnlocked("SELECT payload FROM conversation_threads ORDER BY ordinal ASC;")
        var messagesByThread: [String: [ConversationMessage]] = [:]
        if let database {
            var stmt: OpaquePointer?
            let sql = "SELECT thread_id, payload FROM conversation_messages ORDER BY thread_id ASC, ordinal ASC;"
            if sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let tid = columnText(stmt, 0), let blob = columnBlob(stmt, 1) else { continue }
                    let msg = try decoder.decode(ConversationMessage.self, from: blob)
                    messagesByThread[tid, default: []].append(msg)
                }
            }
        }
        archive.threads = headers.map { h in
            ConversationArchive.Thread(
                id: h.id,
                title: h.title,
                customTitle: h.customTitle,
                isPinned: h.isPinned,
                topicID: h.topicID,
                recentDays: h.recentDays,
                messages: messagesByThread[h.id.uuidString] ?? [],
                lastCitedSourceIDs: h.lastCitedSourceIDs,
                conversationSummary: h.conversationSummary,
                coveredMessageCount: h.coveredMessageCount,
                createdAt: h.createdAt,
                updatedAt: h.updatedAt
            )
        }
        return archive
    }

    // MARK: - Generic Collection Diff Helpers

    private func diffKeyedUnlocked<T: Equatable>(
        _ table: String,
        keyCol: String,
        previous: [T],
        next: [T],
        idOf: (T) -> String,
        upsert: (T) throws -> Void
    ) throws {
        if previous == next { return }
        if previous.count == next.count && zip(previous, next).allSatisfy({ idOf($0) == idOf($1) }) {
            for idx in next.indices where previous[idx] != next[idx] {
                try upsert(next[idx])
            }
            return
        }
        let prevMap = Dictionary(previous.map { (idOf($0), $0) }, uniquingKeysWith: { _, last in last })
        let nextKeys = Set(next.map(idOf))
        for (key, _) in prevMap where !nextKeys.contains(key) {
            try stepUnlocked("DELETE FROM \(table) WHERE \(keyCol) = ?;", [.text(key)])
        }
        for item in next {
            let key = idOf(item)
            if let old = prevMap[key], old == item { continue }
            try upsert(item)
        }
    }

    private func diffOrderedKeyedUnlocked<T: Equatable>(
        table: String,
        keyCol: String,
        previous: [T],
        next: [T],
        idOf: (T) -> String,
        upsert: (T, Int) throws -> Void
    ) throws {
        if previous == next { return }
        let prevMap = Dictionary(previous.enumerated().map { (idOf($0.element), ($0.offset, $0.element)) }, uniquingKeysWith: { _, last in last })
        let nextKeys = Set(next.map(idOf))
        for (key, _) in prevMap where !nextKeys.contains(key) {
            try stepUnlocked("DELETE FROM \(table) WHERE \(keyCol) = ?;", [.text(key)])
        }
        for (idx, item) in next.enumerated() {
            let key = idOf(item)
            if let (oldIdx, oldVal) = prevMap[key], oldIdx == idx, oldVal == item { continue }
            try upsert(item, idx)
        }
    }

    private func diffNonEquatableKeyedUnlocked<T: Encodable>(
        _ table: String,
        keyCol: String,
        previous: [T],
        next: [T],
        idOf: (T) -> String
    ) throws {
        if previous.isEmpty && next.isEmpty { return }
        let prevMap = Dictionary(previous.map { (idOf($0), $0) }, uniquingKeysWith: { _, last in last })
        let nextKeys = Set(next.map(idOf))
        for (key, _) in prevMap where !nextKeys.contains(key) {
            try stepUnlocked("DELETE FROM \(table) WHERE \(keyCol) = ?;", [.text(key)])
        }
        for item in next {
            let key = idOf(item)
            let nextBlob = try encoder.encode(item)
            if let old = prevMap[key], let oldBlob = try? encoder.encode(old), oldBlob == nextBlob { continue }
            try stepUnlocked("INSERT OR REPLACE INTO \(table)(\(keyCol), payload) VALUES (?, ?);", [.text(key), .blob(nextBlob)])
        }
    }

    private func diffDictionaryUnlocked<T: Equatable & Encodable>(
        _ table: String,
        keyCol: String,
        previous: [String: T],
        next: [String: T]
    ) throws {
        for key in previous.keys where next[key] == nil {
            try stepUnlocked("DELETE FROM \(table) WHERE \(keyCol) = ?;", [.text(key)])
        }
        for (key, value) in next {
            if previous[key] == value { continue }
            try upsertBlobRowUnlocked(table, keyCol: keyCol, key: key, value: value)
        }
    }

    // MARK: - Low-Level SQLite Helpers

    private enum SQLiteParam {
        case text(String)
        case int(Int64)
        case double(Double)
        case blob(Data)
        case null
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func executeUnlocked(_ sql: String) throws {
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            if let error { sqlite3_free(error) }
            throw ArchiveReliabilityError.invalidArchive
        }
    }

    private func stepUnlocked(_ sql: String, _ params: [SQLiteParam]) throws {
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, param) in params.enumerated() {
            bind(param, to: stmt, at: Int32(offset + 1))
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ArchiveReliabilityError.invalidArchive
        }
    }

    private func bind(_ param: SQLiteParam, to stmt: OpaquePointer, at index: Int32) {
        switch param {
        case .text(let s):
            _ = s.withCString { sqlite3_bind_text(stmt, index, $0, -1, Self.transient) }
        case .int(let v):
            sqlite3_bind_int64(stmt, index, v)
        case .double(let v):
            sqlite3_bind_double(stmt, index, v)
        case .blob(let d):
            _ = d.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(d.count), Self.transient)
            }
        case .null:
            sqlite3_bind_null(stmt, index)
        }
    }

    private func querySingleIntUnlocked(_ sql: String, _ params: [SQLiteParam] = []) throws -> Int64? {
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, param) in params.enumerated() { bind(param, to: stmt, at: Int32(offset + 1)) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    private func querySingleTextUnlocked(_ sql: String, _ params: [SQLiteParam] = []) throws -> String? {
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, param) in params.enumerated() { bind(param, to: stmt, at: Int32(offset + 1)) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnText(stmt, 0)
    }

    private func querySingleBlobUnlocked(_ sql: String, _ params: [SQLiteParam] = []) throws -> Data? {
        guard let database else { throw ArchiveReliabilityError.invalidArchive }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, param) in params.enumerated() { bind(param, to: stmt, at: Int32(offset + 1)) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnBlob(stmt, 0)
    }

    private func loadAllKVUnlocked() throws -> [String: Data] {
        guard let database else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT key, payload FROM kv_settings;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        var result: [String: Data] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let key = columnText(stmt, 0), let blob = columnBlob(stmt, 1) else { continue }
            result[key] = blob
        }
        return result
    }

    private func loadBlobsUnlocked<T: Decodable>(_ sql: String) throws -> [T] {
        try loadOrderedBlobsUnlocked(sql)
    }

    private func loadOrderedBlobsUnlocked<T: Decodable>(_ sql: String) throws -> [T] {
        guard let database else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        var result: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let blob = columnBlob(stmt, 0) else { continue }
            result.append(try decoder.decode(T.self, from: blob))
        }
        return result
    }

    private func loadKeyedBlobsUnlocked<T: Decodable>(_ sql: String) throws -> [String: T] {
        guard let database else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        var result: [String: T] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let key = columnText(stmt, 0), let blob = columnBlob(stmt, 1) else { continue }
            result[key] = try decoder.decode(T.self, from: blob)
        }
        return result
    }

    private func loadTextColumnUnlocked(_ sql: String) throws -> [String] {
        guard let database else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveReliabilityError.invalidArchive
        }
        defer { sqlite3_finalize(stmt) }
        var result: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = columnText(stmt, 0) { result.append(text) }
        }
        return result
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func columnBlob(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, index))
        guard len > 0 else { return Data() }
        guard let ptr = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: ptr, count: len)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}
