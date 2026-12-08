import Foundation

public struct PortableJSONExportReport: Sendable, Equatable {
    public var outputURL: URL
    public var captureCount: Int
    public var byteCount: Int64
    public var includedRecognitions: Int
}

public enum SQLiteArchiveMigration {
    public static let placeholderJSONData = Data(#"{"schemaVersion":3,"captures":[]}"#.utf8)

    private struct PlaceholderProbe: Decodable {
        var schemaVersion: Int?
        var captures: [EmptyItem]?
        struct EmptyItem: Decodable {}
    }

    /// Returns true if the file at `url` is the schemaVersion=3 downgrade-protection placeholder.
    public static func isPlaceholderJSON(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value <= 512,
              let data = try? Data(contentsOf: url),
              let probe = try? JSONDecoder().decode(PlaceholderProbe.self, from: data),
              probe.schemaVersion == SQLiteArchiveStore.currentSchemaVersion,
              probe.captures?.isEmpty == true else {
            return false
        }
        return true
    }

    public static func writePlaceholderJSON(to url: URL) throws {
        try placeholderJSONData.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Migrates a decoded legacy `RecallState` (already credential-migrated so `apiKey.isEmpty`)
    /// into `recall.sqlite` atomically via `recall.sqlite.migrating`, verifies row counts across
    /// all core tables, builds the first SQLite recovery mirror, quarantines legacy JSON files
    /// into `Recovery/pre-sqlite-migration/`, and leaves a schemaVersion=3 placeholder JSON.
    static func migrate(
        state: RecallState,
        conversationArchive: ConversationArchive?,
        storage: RecallStorage
    ) throws -> (store: SQLiteArchiveStore, writeGeneration: Int64) {
        guard state.llmConfiguration.apiKey.isEmpty else {
            throw CredentialError.unavailable
        }
        let fm = FileManager.default
        let migratingURL = storage.rootURL.appendingPathComponent("recall.sqlite.migrating")

        func cleanupMigratingArtifacts() {
            for suffix in ["", "-wal", "-shm"] {
                let u = URL(fileURLWithPath: migratingURL.path + suffix)
                if fm.fileExists(atPath: u.path) { try? fm.removeItem(at: u) }
            }
        }
        cleanupMigratingArtifacts()

        do {
            let tempStore = try SQLiteArchiveStore(databaseURL: migratingURL, readOnly: false)
            let gen = try tempStore.bulkWriteInitial(
                state: state,
                conversationArchive: conversationArchive,
                markCompleted: false
            )

            // Verify row counts match source state 100% before committing migration
            let counts = try tempStore.rowCounts()
            let expectedRecognitions = state.captures.filter { $0.recognition != nil }.count
            guard counts.captures == state.captures.count,
                  counts.captureBodies == state.captures.count,
                  counts.captureRecognitions == expectedRecognitions,
                  counts.dailySummaries == state.dailySummaries.count,
                  counts.weeklyReports == state.weeklyReports.count,
                  counts.reminders == state.reminders.count,
                  counts.eventRules == state.rules.count,
                  counts.memoryClaims == state.memoryKnowledge.claims.count,
                  counts.cognitionThreads == state.cognition.threads.count else {
                tempStore.close()
                cleanupMigratingArtifacts()
                throw ArchiveReliabilityError.invalidArchive
            }

            try tempStore.markMigrationCompleted()
            try tempStore.checkpointTruncate()
            tempStore.close()

            // Remove stale -wal/-shm sidecars of migrating DB before atomic rename
            for suffix in ["-wal", "-shm"] {
                let side = URL(fileURLWithPath: migratingURL.path + suffix)
                if fm.fileExists(atPath: side.path) { try? fm.removeItem(at: side) }
            }

            // If a half-written primary DB existed (migration_completed == 0), replace it atomically
            for suffix in ["-wal", "-shm"] {
                let oldSide = URL(fileURLWithPath: storage.primaryDatabaseURL.path + suffix)
                if fm.fileExists(atPath: oldSide.path) { try? fm.removeItem(at: oldSide) }
            }
            if fm.fileExists(atPath: storage.primaryDatabaseURL.path) {
                try fm.removeItem(at: storage.primaryDatabaseURL)
            }
            try fm.moveItem(at: migratingURL, to: storage.primaryDatabaseURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.primaryDatabaseURL.path)

            let liveStore = try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: false)

            // Build first verified SQLite mirror and drop legacy JSON mirrors
            _ = try? ArchiveReliability.refreshSQLiteMirror(from: liveStore, storage: storage)

            // Quarantine legacy JSON files into Recovery/pre-sqlite-migration/
            let quarantineDir = storage.legacyMigrationDirectoryURL
            try fm.createDirectory(at: quarantineDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for legacyURL in [storage.stateURL, storage.reviewSchedulesURL, storage.conversationURL] {
                guard fm.fileExists(atPath: legacyURL.path) else { continue }
                if legacyURL == storage.stateURL, isPlaceholderJSON(at: legacyURL) { continue }
                let dest = quarantineDir.appendingPathComponent(legacyURL.lastPathComponent)
                if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
                try fm.moveItem(at: legacyURL, to: dest)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            }

            // Write schemaVersion=3 downgrade-protection placeholder at recall-state.json
            try writePlaceholderJSON(to: storage.stateURL)

            return (liveStore, gen)
        } catch {
            cleanupMigratingArtifacts()
            throw error
        }
    }

    /// Removes `Recovery/pre-sqlite-migration/` immediately (called on any deletion or after 7 days).
    public static func purgeLegacyMigrationDirectory(storage: RecallStorage) {
        let dir = storage.legacyMigrationDirectoryURL
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Automatically removes quarantined pre-migration JSON files after 7 days.
    public static func purgeExpiredLegacyMigrationIfNeeded(storage: RecallStorage, now: Date = .now) {
        let dir = storage.legacyMigrationDirectoryURL
        guard FileManager.default.fileExists(atPath: dir.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: dir.path),
              let mtime = attrs[.modificationDate] as? Date else { return }
        if now.timeIntervalSince(mtime) >= 7 * 86_400 {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Explicit Portable JSON Export (Phase 3c, with 4-piece control contract)

    /// Exports an authoritative SQLite archive to a standalone portable JSON file.
    /// - Strictly asserts `apiKey.isEmpty` and excludes credentials.
    /// - Reads cold `capture_recognitions` in batches of 200 and checks `Task.checkCancellation()`.
    /// - Writes to `<output>.part` first and atomically moves into place; removes `.part` on cancel or failure.
    public static func exportPortableJSON(
        storage: RecallStorage,
        to outputURL: URL,
        includeColdRecognitions: Bool = true,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> PortableJSONExportReport {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: storage.primaryDatabaseURL.path) else {
            throw ArchiveReliabilityError.missingPrimary
        }

        let reader = try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: true)
        defer { reader.close() }
        var loaded = try reader.loadState()
        guard loaded.state.llmConfiguration.apiKey.isEmpty else {
            throw CredentialError.unavailable
        }
        // Double-enforce zero credential leakage in export
        loaded.state.llmConfiguration.apiKey = ""
        loaded.state.schemaVersion = 2

        let total = loaded.state.captures.count
        var loadedRecognitions = 0
        if includeColdRecognitions && total > 0 {
            let batchSize = 200
            for start in stride(from: 0, to: total, by: batchSize) {
                try Task.checkCancellation()
                let end = min(start + batchSize, total)
                let batchIDs = loaded.state.captures[start..<end].compactMap { $0.hasRecognition ? $0.id : nil }
                if !batchIDs.isEmpty {
                    let recs = try reader.loadBatchRecognitions(for: batchIDs)
                    for idx in start..<end {
                        if let rec = recs[loaded.state.captures[idx].id] {
                            loaded.state.captures[idx].recognition = rec
                            loadedRecognitions += 1
                        }
                    }
                }
                onProgress?(end, total)
            }
        } else {
            onProgress?(total, total)
        }

        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(loaded.state)

        let partURL = outputURL.appendingPathExtension("part")
        let fm = FileManager.default
        var targetIsDir: ObjCBool = false
        if fm.fileExists(atPath: outputURL.path, isDirectory: &targetIsDir), targetIsDir.boolValue {
            throw CocoaError(.fileWriteUnknown)
        }
        var partIsDir: ObjCBool = false
        if fm.fileExists(atPath: partURL.path, isDirectory: &partIsDir) {
            if partIsDir.boolValue { throw CocoaError(.fileWriteUnknown) }
            try? fm.removeItem(at: partURL)
        }
        do {
            try Task.checkCancellation()
            try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: partURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partURL.path)
            try Task.checkCancellation()
            if fm.fileExists(atPath: outputURL.path) {
                try fm.removeItem(at: outputURL)
            }
            try fm.moveItem(at: partURL, to: outputURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outputURL.path)
        } catch {
            if fm.fileExists(atPath: partURL.path) { try? fm.removeItem(at: partURL) }
            throw error
        }

        return PortableJSONExportReport(
            outputURL: outputURL,
            captureCount: total,
            byteCount: Int64(data.count),
            includedRecognitions: loadedRecognitions
        )
    }
}
