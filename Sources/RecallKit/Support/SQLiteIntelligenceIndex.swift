import CSQLite
import Foundation

public enum SQLiteIntelligenceError: LocalizedError {
    case open(String)
    case execute(String)
    case prepare(String)

    public var errorDescription: String? {
        switch self {
        case .open(let message): "无法打开本地智能索引：\(message)"
        case .execute(let message): "无法更新本地智能索引：\(message)"
        case .prepare(let message): "无法查询本地智能索引：\(message)"
        }
    }
}

/// SQLite 是可重建的本地检索与结构化投影。
/// 数据库启用 WAL、secure_delete 和 FTS5，失败时 FileMemoryStore 会自动回退到原有内存检索。
public final class SQLiteIntelligenceIndex: @unchecked Sendable {
    public struct SyncMetrics: Sendable, Equatable {
        public var insertedRows: Int = 0
        public var deletedRows: Int = 0
        public var optimizedFTS: Bool = false
        public var truncatedWAL: Bool = false

        public var totalMutatedRows: Int { insertedRows + deletedRows }

        public init(insertedRows: Int = 0, deletedRows: Int = 0, optimizedFTS: Bool = false, truncatedWAL: Bool = false) {
            self.insertedRows = insertedRows
            self.deletedRows = deletedRows
            self.optimizedFTS = optimizedFTS
            self.truncatedWAL = truncatedWAL
        }
    }

    private var database: OpaquePointer?
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private var indexedRows: [String: [String: String]] = [:]
    private var needsLegacyDigestMigration = false
    /// Digest of the saved text already written to `capture_terms`, so a later save can skip unchanged screenshots.
    private var termDigests: [String: String] = [:]
    /// Digest of each concept's descriptor + sources already embedded into `concept_vectors`.
    private var conceptVectorDigests: [String: String] = [:]
    private var lastSyncedCaptures: [CaptureRecord]?
    private var lastSyncedEpisodes: [WorkEpisode]?
    private var lastSyncedProjects: [ProjectState]?
    private var lastSyncedUserMemories: [UserMemory]?
    private var lastSyncedInsights: [PersonalInsight]?
    private var lastSyncedInsightFeedback: [InsightFeedback]?
    private var lastSyncedLearnedRoutines: [LearnedRoutine]?
    private var lastSyncedConcepts: [ConceptNode]?
    private var lastSyncedCognitionEnabled: Bool?

    public init(databaseURL: URL) throws {
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let pointer { sqlite3_close(pointer) }
            throw SQLiteIntelligenceError.open(message)
        }
        database = pointer
        do {
            try execute("PRAGMA journal_mode=WAL;")
            try execute("PRAGMA synchronous=NORMAL;")
            try execute("PRAGMA secure_delete=ON;")
            // Cap WAL so reads stay in cache and deleted text does not linger.
            try execute("PRAGMA journal_size_limit=33554432;")
            try execute("PRAGMA cache_size=-8192;")
            try execute("PRAGMA mmap_size=0;")
            try execute("PRAGMA temp_store=MEMORY;")
            try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
            try execute("PRAGMA foreign_keys=ON;")
            try createSchema()
            indexedRows = try loadRowDigests()
            if indexedRows.isEmpty, try hasUnmigratedRows() {
                needsLegacyDigestMigration = true
            }
            termDigests = try loadTermDigests()
            conceptVectorDigests = try loadConceptVectorDigests()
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
            try? executeUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
            sqlite3_close(database)
            self.database = nil
        }
    }

    @discardableResult
    public func replace(with state: RecallState) throws -> SyncMetrics {
        try synchronize(with: state, force: true)
    }

    @discardableResult
    public func synchronize(with state: RecallState, force: Bool = false, purgeDeletedText: Bool = false) throws -> SyncMetrics {
        try Task.checkCancellation()
        lock.lock()
        defer { lock.unlock() }
        let previousRows = indexedRows
        let previousTerms = termDigests
        let previousConceptDigests = conceptVectorDigests
        let previousLegacyMigration = needsLegacyDigestMigration
        let effectiveForce = force || needsLegacyDigestMigration

        var metrics = SyncMetrics()
        var inTransaction = false
        var didDeleteContent = false

        func ensureTransaction() throws {
            if !inTransaction {
                try executeUnlocked("BEGIN IMMEDIATE;")
                inTransaction = true
            }
        }

        func removeMissing(_ table: String, column: String, ids: Set<String>) throws {
            let removed = (indexedRows[table] ?? [:]).keys.filter { !ids.contains($0) }
            guard !removed.isEmpty else { return }
            try ensureTransaction()
            for id in removed {
                try insert("DELETE FROM \(table) WHERE \(column) = ?;", [.text(id)])
                if table == "episodes" {
                    try insert("DELETE FROM episodes_fts WHERE episode_id = ?;", [.text(id)])
                }
                try insert("DELETE FROM index_row_digests WHERE table_name = ? AND row_id = ?;", [.text(table), .text(id)])
                indexedRows[table]?.removeValue(forKey: id)
                metrics.deletedRows += 1
                didDeleteContent = true
            }
        }

        func changed(_ table: String, column: String, id: String, digest: String) throws -> Bool {
            guard indexedRows[table]?[id] != digest else { return false }
            try ensureTransaction()
            if indexedRows[table]?[id] != nil {
                try insert("DELETE FROM \(table) WHERE \(column) = ?;", [.text(id)])
                metrics.deletedRows += 1
                didDeleteContent = true
            }
            try insert(
                "INSERT OR REPLACE INTO index_row_digests(table_name, row_id, digest) VALUES (?, ?, ?);",
                [.text(table), .text(id), .text(digest)]
            )
            indexedRows[table, default: [:]][id] = digest
            return true
        }

        do {
            if effectiveForce {
                try ensureTransaction()
                for table in ["captures_fts", "episodes_fts", "episodes", "project_states", "user_memories", "insights", "insight_feedback", "learned_routines", "index_row_digests"] {
                    try executeUnlocked("DELETE FROM \(table);")
                }
                if force {
                    for table in ["capture_terms", "capture_term_state", "concept_vectors", "concept_vector_state"] {
                        try executeUnlocked("DELETE FROM \(table);")
                    }
                    termDigests = [:]
                    conceptVectorDigests = [:]
                }
                indexedRows = [:]
                needsLegacyDigestMigration = false
                didDeleteContent = true
                lastSyncedCaptures = nil
                lastSyncedEpisodes = nil
                lastSyncedProjects = nil
                lastSyncedUserMemories = nil
                lastSyncedInsights = nil
                lastSyncedInsightFeedback = nil
                lastSyncedLearnedRoutines = nil
                lastSyncedConcepts = nil
                lastSyncedCognitionEnabled = nil
            }

            let capturesUnchanged = !effectiveForce && lastSyncedCaptures == state.captures
            if !capturesUnchanged {
                let captureIDs = Set(state.captures.map { $0.id.uuidString })
                let removedTermIDs = Set(termDigests.keys).subtracting(captureIDs)
                if !removedTermIDs.isEmpty {
                    try ensureTransaction()
                    for id in removedTermIDs {
                        try insert("DELETE FROM capture_terms WHERE capture_id = ?;", [.text(id)])
                        try insert("DELETE FROM capture_term_state WHERE capture_id = ?;", [.text(id)])
                        termDigests.removeValue(forKey: id)
                        metrics.deletedRows += 1
                        didDeleteContent = true
                    }
                }
                try removeMissing("captures_fts", column: "capture_id", ids: captureIDs)

                let candidateCaptures: [CaptureRecord]
                if !effectiveForce,
                   let prev = lastSyncedCaptures,
                   prev.count == state.captures.count,
                   zip(prev, state.captures).allSatisfy({ $0.id == $1.id }) {
                    candidateCaptures = zip(prev, state.captures).compactMap { old, cur in
                        (old == cur && termDigests[cur.id.uuidString] != nil) ? nil : cur
                    }
                } else {
                    candidateCaptures = state.captures
                }

                for capture in candidateCaptures {
                    try Task.checkCancellation()
                    let id = capture.id.uuidString
                    if try changed("captures_fts", column: "capture_id", id: id, digest: captureDigest(capture)) {
                        try insert(
                            "INSERT INTO captures_fts(capture_id, content, app_name, window_title, tags) VALUES (?, ?, ?, ?, ?);",
                            [.text(id), .text(capture.searchableText), .text(capture.sourceAppName ?? ""), .text(capture.windowTitle ?? ""), .text(capture.tags.joined(separator: " "))]
                        )
                        metrics.insertedRows += 1
                        if try writeTerms(for: capture, ensureTransaction: ensureTransaction) {
                            metrics.insertedRows += 1
                        }
                    } else if termDigests[id] == nil {
                        if try writeTerms(for: capture, ensureTransaction: ensureTransaction) {
                            metrics.insertedRows += 1
                        }
                    }
                }
            }

            if effectiveForce || lastSyncedEpisodes != state.episodes {
                try removeMissing("episodes", column: "id", ids: Set(state.episodes.map { $0.id.uuidString }))
                for episode in state.episodes {
                    try Task.checkCancellation()
                    let encoded = json(episode)
                    guard try changed("episodes", column: "id", id: episode.id.uuidString, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert("DELETE FROM episodes_fts WHERE episode_id = ?;", [.text(episode.id.uuidString)])
                    try insert(
                        "INSERT INTO episodes(id, day, started_at, ended_at, project_key, project_name, title, intent, action, outcome, next_action, status, importance, confidence, evidence_ids) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
                        [
                            .text(episode.id.uuidString), .double(episode.day.timeIntervalSince1970), .double(episode.startedAt.timeIntervalSince1970),
                            .double(episode.endedAt.timeIntervalSince1970), .text(episode.projectKey), .text(episode.projectName), .text(episode.title),
                            .text(episode.intent), .text(episode.action), .text(episode.outcome ?? ""), .text(episode.nextAction ?? ""),
                            .text(episode.status.rawValue), .double(episode.importance), .double(episode.confidence), .text(json(episode.evidenceIDs))
                        ]
                    )
                    try insert(
                        "INSERT INTO episodes_fts(episode_id, project_name, title, content) VALUES (?, ?, ?, ?);",
                        [.text(episode.id.uuidString), .text(episode.projectName), .text(episode.title), .text([episode.intent, episode.action, episode.outcome ?? "", episode.nextAction ?? ""].joined(separator: " "))]
                    )
                    metrics.insertedRows += 1
                }
            }

            if effectiveForce || lastSyncedProjects != state.projects {
                try removeMissing("project_states", column: "project_key", ids: Set(state.projects.map(\.projectKey)))
                for project in state.projects {
                    let encoded = json(project)
                    guard try changed("project_states", column: "project_key", id: project.projectKey, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert(
                        "INSERT INTO project_states(project_key, payload, updated_at) VALUES (?, ?, ?);",
                        [.text(project.projectKey), .text(encoded), .double(project.updatedAt.timeIntervalSince1970)]
                    )
                    metrics.insertedRows += 1
                }
            }

            if effectiveForce || lastSyncedUserMemories != state.userMemories {
                try removeMissing("user_memories", column: "id", ids: Set(state.userMemories.map { $0.id.uuidString }))
                for memory in state.userMemories {
                    let encoded = json(memory)
                    guard try changed("user_memories", column: "id", id: memory.id.uuidString, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert(
                        "INSERT INTO user_memories(id, memory_key, kind, status, content, confidence, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
                        [.text(memory.id.uuidString), .text(memory.key), .text(memory.kind.rawValue), .text(memory.status.rawValue), .text(memory.content), .double(memory.confidence), .text(encoded), .double(memory.updatedAt.timeIntervalSince1970)]
                    )
                    metrics.insertedRows += 1
                }
            }

            if effectiveForce || lastSyncedInsights != state.insights {
                try removeMissing("insights", column: "id", ids: Set(state.insights.map { $0.id.uuidString }))
                for insight in state.insights {
                    let encoded = json(insight)
                    guard try changed("insights", column: "id", id: insight.id.uuidString, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert(
                        "INSERT INTO insights(id, day, kind, title, detail, confidence, score, payload) VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
                        [.text(insight.id.uuidString), .double(insight.day.timeIntervalSince1970), .text(insight.kind.rawValue), .text(insight.title), .text(insight.detail), .double(insight.confidence), .double(insight.interventionScore), .text(encoded)]
                    )
                    metrics.insertedRows += 1
                }
            }

            if effectiveForce || lastSyncedInsightFeedback != state.insightFeedback {
                try removeMissing("insight_feedback", column: "id", ids: Set(state.insightFeedback.map { $0.id.uuidString }))
                for item in state.insightFeedback {
                    let encoded = json(item)
                    guard try changed("insight_feedback", column: "id", id: item.id.uuidString, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert(
                        "INSERT INTO insight_feedback(id, insight_id, kind, rating, created_at) VALUES (?, ?, ?, ?, ?);",
                        [.text(item.id.uuidString), .text(item.insightID.uuidString), .text(item.insightKind.rawValue), .text(item.rating.rawValue), .double(item.createdAt.timeIntervalSince1970)]
                    )
                    metrics.insertedRows += 1
                }
            }

            if effectiveForce || lastSyncedLearnedRoutines != state.learnedRoutines {
                try removeMissing("learned_routines", column: "id", ids: Set(state.learnedRoutines.map { $0.id.uuidString }))
                for routine in state.learnedRoutines {
                    let encoded = json(routine)
                    guard try changed("learned_routines", column: "id", id: routine.id.uuidString, digest: CaptureUnderstandingEngine.digest(encoded)) else { continue }
                    try insert(
                        "INSERT INTO learned_routines(id, routine_key, status, title, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?);",
                        [.text(routine.id.uuidString), .text(routine.key), .text(routine.status.rawValue), .text(routine.title), .text(encoded), .double(routine.updatedAt.timeIntervalSince1970)]
                    )
                    metrics.insertedRows += 1
                }
            }

            let cognitionUnchanged = !effectiveForce
                && lastSyncedCognitionEnabled == state.cognition.settings.enabled
                && lastSyncedConcepts == state.cognition.concepts
            if !cognitionUnchanged {
                if !state.cognition.settings.enabled || state.cognition.concepts.isEmpty {
                    if !conceptVectorDigests.isEmpty || !(indexedRows["concept_vectors"] ?? [:]).isEmpty {
                        try ensureTransaction()
                        try executeUnlocked("DELETE FROM concept_vectors;")
                        try executeUnlocked("DELETE FROM concept_vector_state;")
                        metrics.deletedRows += max(conceptVectorDigests.count, 1)
                        indexedRows["concept_vectors"] = [:]
                        conceptVectorDigests = [:]
                        didDeleteContent = true
                    }
                } else {
                    let liveConceptIDs = Set(state.cognition.concepts.map(\.id))
                    let removedConceptIDs = Set(conceptVectorDigests.keys).subtracting(liveConceptIDs)
                    if !removedConceptIDs.isEmpty {
                        try ensureTransaction()
                        for removedID in removedConceptIDs {
                            try insert("DELETE FROM concept_vectors WHERE concept_id = ?;", [.text(removedID)])
                            try insert("DELETE FROM concept_vector_state WHERE concept_id = ?;", [.text(removedID)])
                            conceptVectorDigests.removeValue(forKey: removedID)
                            indexedRows["concept_vectors"]?.removeValue(forKey: removedID)
                            metrics.deletedRows += 1
                            didDeleteContent = true
                        }
                    }
                    var changedConcepts: [(concept: ConceptNode, digest: String)] = []
                    for concept in state.cognition.concepts {
                        let digest = ConceptEmbeddingEngine.vectorDigest(for: concept)
                        if conceptVectorDigests[concept.id] != digest {
                            changedConcepts.append((concept, digest))
                        }
                    }
                    if !changedConcepts.isEmpty {
                        try ensureTransaction()
                        let built = ConceptEmbeddingEngine.shared.buildRawVectors(for: changedConcepts.map(\.concept))
                        let byID = Dictionary(uniqueKeysWithValues: built.map { ($0.conceptID, $0) })
                        for (concept, digest) in changedConcepts {
                            guard let record = byID[concept.id] else { continue }
                            let blob = record.vector.withUnsafeBufferPointer { Data(buffer: $0) }
                            try insert(
                                "INSERT OR REPLACE INTO concept_vectors(concept_id, source_ids, provider, dimension, vector_blob, updated_at) VALUES (?, ?, ?, ?, ?, ?);",
                                [
                                    .text(concept.id),
                                    .text(json(record.sourceIDs)),
                                    .text(record.provider),
                                    .int(Int64(record.vector.count)),
                                    .blob(blob),
                                    .double(record.updatedAt.timeIntervalSince1970)
                                ]
                            )
                            try insert(
                                "INSERT OR REPLACE INTO concept_vector_state(concept_id, digest) VALUES (?, ?);",
                                [.text(concept.id), .text(digest)]
                            )
                            conceptVectorDigests[concept.id] = digest
                            indexedRows["concept_vectors", default: [:]][concept.id] = digest
                            metrics.insertedRows += 1
                        }
                    }
                }
            }

            let shouldPurge = didDeleteContent || purgeDeletedText
            if shouldPurge {
                try ensureTransaction()
                try executeUnlocked("INSERT INTO captures_fts(captures_fts) VALUES('optimize');")
                try executeUnlocked("INSERT INTO episodes_fts(episodes_fts) VALUES('optimize');")
                metrics.optimizedFTS = true
            }

            if inTransaction {
                try executeUnlocked("COMMIT;")
                inTransaction = false
            }

            if shouldPurge {
                try executeUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
                metrics.truncatedWAL = true
            }
            lastSyncedCaptures = state.captures
            lastSyncedEpisodes = state.episodes
            lastSyncedProjects = state.projects
            lastSyncedUserMemories = state.userMemories
            lastSyncedInsights = state.insights
            lastSyncedInsightFeedback = state.insightFeedback
            lastSyncedLearnedRoutines = state.learnedRoutines
            lastSyncedConcepts = state.cognition.concepts
            lastSyncedCognitionEnabled = state.cognition.settings.enabled
            return metrics
        } catch {
            if inTransaction {
                try? executeUnlocked("ROLLBACK;")
            }
            indexedRows = previousRows
            termDigests = previousTerms
            conceptVectorDigests = previousConceptDigests
            needsLegacyDigestMigration = previousLegacyMigration
            throw error
        }
    }

    public func optimizeAndCheckpoint() throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            try executeUnlocked("INSERT INTO captures_fts(captures_fts) VALUES('optimize');")
            try executeUnlocked("INSERT INTO episodes_fts(episodes_fts) VALUES('optimize');")
            try executeUnlocked("COMMIT;")
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
        try executeUnlocked("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    private func captureDigest(_ capture: CaptureRecord) -> String {
        let projection = [
            "v1",
            capture.searchableText,
            capture.sourceAppName ?? "",
            capture.windowTitle ?? "",
            capture.tags.joined(separator: " ")
        ].joined(separator: "\u{1F}")
        return CaptureUnderstandingEngine.digest(projection)
    }

    public func searchCaptureIDs(matching query: String, limit: Int = 12) throws -> [UUID] {
        let terms = query
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split { $0.isWhitespace || $0.isPunctuation }
            .map(String.init)
            .filter { $0.count > 1 }
        guard !terms.isEmpty else { return [] }
        let ftsQuery = terms.prefix(8).map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: " OR ")
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return [] }
        var statement: OpaquePointer?
        let sql = "SELECT capture_id FROM captures_fts WHERE captures_fts MATCH ? ORDER BY rank LIMIT ?;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        bind(.text(ftsQuery), to: statement, at: 1)
        bind(.int(Int64(max(limit, 1))), to: statement, at: 2)
        var ids: [UUID] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: text)) else { continue }
            ids.append(id)
        }
        return ids
    }
}

/// Saved-text lookup. Built when a screenshot's text is stored, then reused by 问一问.
public struct CaptureTextIndex: Sendable {
    private let index: SQLiteIntelligenceIndex
    package init(index: SQLiteIntelligenceIndex) { self.index = index }
    public func ids(matching terms: [String], start: Date? = nil, end: Date? = nil, limit: Int = 80) -> [UUID] {
        (try? index.captureIDs(matchingTerms: terms, start: start, end: end, limit: limit)) ?? []
    }
}

extension SQLiteIntelligenceIndex {
    /// Capture IDs whose saved text contains the question terms. The terms were stored when the text was saved.
    public func captureIDs(matchingTerms terms: [String], start: Date? = nil, end: Date? = nil, limit: Int = 80) throws -> [UUID] {
        let lookup = QuestionTerms.termLookup(terms)
        guard !lookup.groups.isEmpty || !lookup.words.isEmpty else { return [] }
        let startValue = start?.timeIntervalSince1970
        let endValue = end?.timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        var matched: [String: Double] = [:]
        func absorb(_ rows: [String: Double]) {
            for (id, created) in rows { matched[id] = created }
        }
        for group in lookup.groups {
            absorb(try intersectTerms(group, start: startValue, end: endValue))
        }
        for word in lookup.words {
            absorb(try posting(word, start: startValue, end: endValue))
        }
        if matched.isEmpty && lookup.words.isEmpty {
            for pair in QuestionTerms.fallbackPairs(terms) {
                absorb(try posting(pair, start: startValue, end: endValue))
            }
        }
        return matched.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(max(limit, 1))
            .compactMap { UUID(uuidString: $0.key) }
    }

    private func writeTerms(for capture: CaptureRecord, ensureTransaction: () throws -> Void) throws -> Bool {
        let id = capture.id.uuidString
        let searchable = [capture.searchableText, capture.pageURL ?? "", capture.summary ?? "", capture.sourceAppName ?? "", capture.windowTitle ?? "", capture.tags.joined(separator: " ")]
            .joined(separator: " ")
        let digest = CaptureUnderstandingEngine.digest(searchable)
        guard termDigests[id] != digest else { return false }
        try ensureTransaction()
        try insert("DELETE FROM capture_terms WHERE capture_id = ?;", [.text(id)])
        let created = capture.createdAt.timeIntervalSince1970
        let terms = QuestionTerms.documentTerms(searchable)
        if !terms.isEmpty {
            guard let database else { throw SQLiteIntelligenceError.open("database closed") }
            var statement: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO capture_terms(term, capture_id, created_at) VALUES (?, ?, ?);"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            for term in terms {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                bind(.text(term), to: statement, at: 1)
                bind(.text(id), to: statement, at: 2)
                bind(.double(created), to: statement, at: 3)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw SQLiteIntelligenceError.execute(String(cString: sqlite3_errmsg(database)))
                }
            }
        }
        try insert(
            "INSERT OR REPLACE INTO capture_term_state(capture_id, digest) VALUES (?, ?);",
            [.text(id), .text(digest)]
        )
        termDigests[id] = digest
        return true
    }

    private func posting(_ term: String, start: Double?, end: Double?) throws -> [String: Double] {
        var sql = "SELECT capture_id, created_at FROM capture_terms WHERE term = ?"
        var values: [SQLiteValue] = [.text(term)]
        if let start { sql += " AND created_at >= ?"; values.append(.double(start)) }
        if let end { sql += " AND created_at <= ?"; values.append(.double(end)) }
        sql += " ORDER BY created_at DESC LIMIT 4000;"
        return try rows(sql, values)
    }

    private func intersectTerms(_ terms: [String], start: Double?, end: Double?) throws -> [String: Double] {
        guard let first = terms.first else { return [:] }
        var current = try posting(first, start: start, end: end)
        for term in terms.dropFirst() {
            guard !current.isEmpty else { break }
            let next = try posting(term, start: start, end: end)
            current = current.filter { next[$0.key] != nil }
        }
        return current
    }

    private func rows(_ sql: String, _ values: [SQLiteValue]) throws -> [String: Double] {
        guard let database else { return [:] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() { bind(value, to: statement, at: Int32(offset + 1)) }
        var result: [String: Double] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            result[String(cString: text)] = sqlite3_column_double(statement, 1)
        }
        return result
    }

    private func loadTermDigests() throws -> [String: String] {
        guard let database else { return [:] }
        var statement: OpaquePointer?
        let sql = "SELECT capture_id, digest FROM capture_term_state;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let digest = sqlite3_column_text(statement, 1) else { continue }
            result[String(cString: id)] = String(cString: digest)
        }
        return result
    }

    private func loadConceptVectorDigests() throws -> [String: String] {
        guard let database else { return [:] }
        var statement: OpaquePointer?
        let sql = "SELECT concept_id, digest FROM concept_vector_state;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let digest = sqlite3_column_text(statement, 1) else { continue }
            result[String(cString: id)] = String(cString: digest)
        }
        return result
    }

    private func loadRowDigests() throws -> [String: [String: String]] {
        guard let database else { return [:] }
        var statement: OpaquePointer?
        let sql = "SELECT table_name, row_id, digest FROM index_row_digests;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        var result: [String: [String: String]] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let tablePtr = sqlite3_column_text(statement, 0),
                  let rowPtr = sqlite3_column_text(statement, 1),
                  let digestPtr = sqlite3_column_text(statement, 2) else { continue }
            result[String(cString: tablePtr), default: [:]][String(cString: rowPtr)] = String(cString: digestPtr)
        }
        return result
    }

    private func hasUnmigratedRows() throws -> Bool {
        guard let database else { return false }
        for table in ["captures_fts", "episodes", "project_states", "user_memories", "insights", "insight_feedback", "learned_routines"] {
            var statement: OpaquePointer?
            let sql = "SELECT 1 FROM \(table) LIMIT 1;"
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            if sqlite3_step(statement) == SQLITE_ROW {
                return true
            }
        }
        return false
    }

    private func createSchema() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS index_row_digests(table_name TEXT NOT NULL, row_id TEXT NOT NULL, digest TEXT NOT NULL, PRIMARY KEY(table_name, row_id));
        CREATE VIRTUAL TABLE IF NOT EXISTS captures_fts USING fts5(capture_id UNINDEXED, content, app_name, window_title, tags, tokenize='unicode61');
        CREATE TABLE IF NOT EXISTS episodes(id TEXT PRIMARY KEY, day REAL, started_at REAL, ended_at REAL, project_key TEXT, project_name TEXT, title TEXT, intent TEXT, action TEXT, outcome TEXT, next_action TEXT, status TEXT, importance REAL, confidence REAL, evidence_ids TEXT);
        CREATE VIRTUAL TABLE IF NOT EXISTS episodes_fts USING fts5(episode_id UNINDEXED, project_name, title, content, tokenize='unicode61');
        CREATE TABLE IF NOT EXISTS project_states(project_key TEXT PRIMARY KEY, payload TEXT NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS user_memories(id TEXT PRIMARY KEY, memory_key TEXT UNIQUE, kind TEXT, status TEXT, content TEXT, confidence REAL, payload TEXT, updated_at REAL);
        CREATE TABLE IF NOT EXISTS insights(id TEXT PRIMARY KEY, day REAL, kind TEXT, title TEXT, detail TEXT, confidence REAL, score REAL, payload TEXT);
        CREATE TABLE IF NOT EXISTS insight_feedback(id TEXT PRIMARY KEY, insight_id TEXT, kind TEXT, rating TEXT, created_at REAL);
        CREATE TABLE IF NOT EXISTS learned_routines(id TEXT PRIMARY KEY, routine_key TEXT UNIQUE, status TEXT, title TEXT, payload TEXT, updated_at REAL);
        CREATE TABLE IF NOT EXISTS capture_terms(term TEXT NOT NULL, capture_id TEXT NOT NULL, created_at REAL NOT NULL, PRIMARY KEY(term, capture_id));
        CREATE INDEX IF NOT EXISTS capture_terms_lookup ON capture_terms(term, created_at);
        CREATE TABLE IF NOT EXISTS capture_term_state(capture_id TEXT PRIMARY KEY, digest TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS concept_vectors(concept_id TEXT PRIMARY KEY, source_ids TEXT NOT NULL, provider TEXT NOT NULL, dimension INTEGER NOT NULL, vector_blob BLOB NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS concept_vector_state(concept_id TEXT PRIMARY KEY, digest TEXT NOT NULL);
        """)
    }

    public func loadConceptVectors() -> [String: ConceptVectorRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let database else { return [:] }
        var statement: OpaquePointer?
        let sql = "SELECT concept_id, source_ids, provider, dimension, vector_blob, updated_at FROM concept_vectors;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [:] }
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var output: [String: ConceptVectorRecord] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(statement, 0),
                  let srcPtr = sqlite3_column_text(statement, 1),
                  let provPtr = sqlite3_column_text(statement, 2) else { continue }
            let conceptID = String(cString: idPtr)
            let srcJSON = String(cString: srcPtr)
            let provider = String(cString: provPtr)
            let dim = Int(sqlite3_column_int64(statement, 3))
            let byteCount = Int(sqlite3_column_bytes(statement, 4))
            guard dim > 0, byteCount == dim * MemoryLayout<Float>.stride,
                  let blobPtr = sqlite3_column_blob(statement, 4) else { continue }
            var floats = Array(repeating: Float(0), count: dim)
            _ = floats.withUnsafeMutableBytes { dest in
                memcpy(dest.baseAddress, blobPtr, byteCount)
            }
            let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
            let sourceIDs = (try? decoder.decode([UUID].self, from: Data(srcJSON.utf8))) ?? []
            output[conceptID] = ConceptVectorRecord(
                conceptID: conceptID,
                sourceIDs: sourceIDs,
                provider: provider,
                vector: floats,
                updatedAt: updatedAt
            )
        }
        return output
    }

    public func clearConceptVectors() throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("DELETE FROM concept_vectors;")
        try executeUnlocked("DELETE FROM concept_vector_state;")
        indexedRows["concept_vectors"] = [:]
        conceptVectorDigests = [:]
        lastSyncedConcepts = nil
        lastSyncedCognitionEnabled = nil
    }

    private func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked(sql)
    }

    private func executeUnlocked(_ sql: String) throws {
        guard let database else { throw SQLiteIntelligenceError.open("database closed") }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(error)
            throw SQLiteIntelligenceError.execute(message)
        }
    }

    private func insert(_ sql: String, _ values: [SQLiteValue]) throws {
        guard let database else { throw SQLiteIntelligenceError.open("database closed") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteIntelligenceError.prepare(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() { bind(value, to: statement, at: Int32(offset + 1)) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SQLiteIntelligenceError.execute(String(cString: sqlite3_errmsg(database)))
        }
    }

    private func bind(_ value: SQLiteValue, to statement: OpaquePointer, at index: Int32) {
        switch value {
        case .text(let text):
            _ = text.withCString { pointer in
                sqlite3_bind_text(statement, index, pointer, -1, Self.transient)
            }
        case .double(let value): sqlite3_bind_double(statement, index, value)
        case .int(let value): sqlite3_bind_int64(statement, index, value)
        case .blob(let data):
            _ = data.withUnsafeBytes { raw in
                sqlite3_bind_blob(statement, index, raw.baseAddress, Int32(data.count), Self.transient)
            }
        }
    }

    private func json<T: Encodable>(_ value: T) -> String {
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

private enum SQLiteValue {
    case text(String)
    case double(Double)
    case int(Int64)
    case blob(Data)
}
