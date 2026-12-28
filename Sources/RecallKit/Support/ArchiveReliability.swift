import Foundation
import CryptoKit
import Darwin
import os

public enum ArchiveReliabilityError: LocalizedError {
    case busy, changedExternally, invalidBackup, invalidArchive, missingPrimary, unsupportedVersion
    public var errorDescription: String? {
        switch self {
        case .invalidArchive: RecallLocalization.both("本地档案结构不完整，原始文件已保留。", "The local archive is incomplete. The original file is preserved.")
        case .missingPrimary: RecallLocalization.both("原始档案缺失，请从已校验的备份恢复。", "The primary archive is missing. Restore a verified backup.")
        case .busy: RecallLocalization.both("记忆库正被另一项操作使用，请稍后重试。", "The archive is busy. Please retry shortly.")
        case .changedExternally: RecallLocalization.both("本地档案已发生变化。请重新打开应用，以免覆盖新记录。", "The archive changed outside this operation. Reopen Recall to avoid overwriting newer records.")
        case .invalidBackup: RecallLocalization.both("备份校验失败，原始文件未修改。", "Backup validation failed. The original file was not changed.")
        case .unsupportedVersion: RecallLocalization.both("此记忆库来自更新版本，请更新 Recall 后再打开。", "This archive requires a newer version of Recall.")
        }
    }
}

public struct ArchiveBackup: Identifiable, Sendable, Equatable {
    public var id: String
    public var createdAt: Date
    public var captureCount: Int
    public init(id: String, createdAt: Date, captureCount: Int) {
        self.id = id; self.createdAt = createdAt; self.captureCount = captureCount
    }
}

/// One verified mirror, not an accumulating history of deleted personal data.
/// Primary writes remain atomic. A failed mirror never turns a committed record into a failed save.
public enum ArchiveReliability {
    private struct VerifiedMirrorStamp: Equatable, Sendable {
        let fileName: String
        let fileSize: Int
        let modTime: Date
    }

    private static let verifiedMirrorCache = OSAllocatedUnfairLock<[String: VerifiedMirrorStamp]>(initialState: [:])

    public static func digest(_ data: Data) -> String { RecallHex.encode(SHA256.hash(data: data)) }

    private static func digestFile(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            var eof = false
            try autoreleasepool {
                if let chunk = try handle.read(upToCount: 131_072), !chunk.isEmpty {
                    hasher.update(data: chunk)
                } else {
                    eof = true
                }
            }
            if eof { break }
        }
        return RecallHex.encode(hasher.finalize())
    }
    private struct Skipped: Decodable { init(from decoder: Decoder) throws {} }
    private struct Header: Decodable {
        var schemaVersion: Int?
        var captures: [Skipped]?
        enum CodingKeys: String, CodingKey { case schemaVersion, captures }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try? container.decode(Int.self, forKey: .schemaVersion)
            captures = try? container.decode([Skipped].self, forKey: .captures)
        }
    }
    public static func decode(_ data: Data) throws -> RecallState {
        // Check the format before RecallState's compatibility decoder converts a future schema
        // into a generic source-change error. The recovery page needs the explicit upgrade reason.
        // A header decode avoids building two full object graphs of a large archive.
        let header = try? JSONDecoder().decode(Header.self, from: data)
        if let version = header?.schemaVersion, !(1...2).contains(version) {
            throw ArchiveReliabilityError.unsupportedVersion
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(RecallState.self, from: data)
        guard (1...2).contains(state.schemaVersion) else { throw ArchiveReliabilityError.unsupportedVersion }
        guard header?.captures != nil,
              Set(state.captures.map(\.id)).count == state.captures.count,
              Set(state.messages.map(\.id)).count == state.messages.count,
              Set(state.reminders.map(\.id)).count == state.reminders.count,
              Set(state.rules.map(\.id)).count == state.rules.count,
              Set(state.dailySummaries.map(\.id)).count == state.dailySummaries.count,
              Set(state.weeklyReports.map(\.id)).count == state.weeklyReports.count else { throw ArchiveReliabilityError.invalidArchive }
        return state
    }
    static func directory(_ storage: RecallStorage) -> URL { storage.rootURL.appendingPathComponent("Recovery", isDirectory: true) }
    static func exclusive<T>(_ storage: RecallStorage, _ work: () throws -> T) throws -> T {
        let path = storage.rootURL.appendingPathComponent("archive.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw ArchiveReliabilityError.busy }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw ArchiveReliabilityError.busy }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try work()
    }
    @discardableResult
    static func write(_ data: Data, storage: RecallStorage, expectedDigest: String? = nil, requireMissing: Bool = false) throws -> Bool {
        try exclusive(storage) {
            if requireMissing, FileManager.default.fileExists(atPath: storage.stateURL.path) { throw ArchiveReliabilityError.changedExternally }
            if let expectedDigest {
                let existing = try Data(contentsOf: storage.stateURL)
                guard digest(existing) == expectedDigest else { throw ArchiveReliabilityError.changedExternally }
            }
            let folder = directory(storage)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Invalidate the old mirror BEFORE replacing primary. A crash can never offer a pre-deletion backup.
            for url in try managedMirrors(storage) { try FileManager.default.removeItem(at: url) }
            try data.write(to: storage.stateURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.stateURL.path)
            let backup = folder.appendingPathComponent("latest-" + digest(data) + ".json")
            do {
                try data.write(to: backup, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                return true
            } catch { return false }
        }
    }
    static func managedMirrors(_ storage: RecallStorage) throws -> [URL] {
        let folder = directory(storage)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let values = try folder.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw ArchiveReliabilityError.invalidBackup }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter {
                $0.lastPathComponent.hasPrefix("latest-")
                    && ($0.pathExtension == "sqlite" || $0.pathExtension == "json")
            }
    }

    static func hasValidSQLiteMirror(_ storage: RecallStorage) -> Bool {
        guard let mirrors = try? managedMirrors(storage) else { return false }
        return mirrors.contains { url in
            guard url.pathExtension == "sqlite" else { return false }
            if let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
               vals.isSymbolicLink != true,
               let size = vals.fileSize,
               let mtime = vals.contentModificationDate {
                let stamp = VerifiedMirrorStamp(fileName: url.lastPathComponent, fileSize: size, modTime: mtime)
                let cached = verifiedMirrorCache.withLock { $0[url.path] == stamp }
                if cached { return true }
            }
            return (try? checkedSQLiteBackup(url)) != nil
        }
    }

    /// Removes all managed mirrors (both `.sqlite` and legacy `.json`) inside `Recovery/`.
    static func removeAllMirrors(_ storage: RecallStorage) throws {
        let mirrors = try managedMirrors(storage)
        verifiedMirrorCache.withLock { cache in
            for url in mirrors { cache.removeValue(forKey: url.path) }
        }
        for url in mirrors {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Builds a fresh, checksum-verified `Recovery/latest-<sha256>.sqlite` mirror via `sqlite3_backup`.
    /// Removes older mirrors before finalizing so a crash can never leave pre-deletion mirrors behind.
    @discardableResult
    static func refreshSQLiteMirror(from store: SQLiteArchiveStore, storage: RecallStorage) throws -> Bool {
        let folder = directory(storage)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tempURL = folder.appendingPathComponent("tmp-\(UUID().uuidString).sqlite")
        defer {
            if fm.fileExists(atPath: tempURL.path) { try? fm.removeItem(at: tempURL) }
        }
        do {
            try store.backup(to: tempURL)
            let hash = try digestFile(at: tempURL)
            let targetURL = folder.appendingPathComponent("latest-\(hash).sqlite")
            try removeAllMirrors(storage)
            if fm.fileExists(atPath: targetURL.path) { try fm.removeItem(at: targetURL) }
            try fm.moveItem(at: tempURL, to: targetURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            if let vals = try? targetURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
               let size = vals.fileSize,
               let mtime = vals.contentModificationDate {
                let stamp = VerifiedMirrorStamp(fileName: targetURL.lastPathComponent, fileSize: size, modTime: mtime)
                verifiedMirrorCache.withLock { $0[targetURL.path] = stamp }
            }
            return true
        } catch {
            return false
        }
    }

    public static func backups(_ storage: RecallStorage) -> [ArchiveBackup] {
        // Version gate: if primary DB is from a newer schema version, never offer downgrade backups.
        if FileManager.default.fileExists(atPath: storage.primaryDatabaseURL.path) {
            do {
                _ = try SQLiteArchiveStore.validateDatabase(at: storage.primaryDatabaseURL)
            } catch ArchiveReliabilityError.unsupportedVersion {
                return []
            } catch {
                // Corrupt primary DB: proceed to list valid backups.
            }
        }
        return ((try? managedMirrors(storage)) ?? []).compactMap { url -> ArchiveBackup? in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if url.pathExtension == "sqlite" {
                guard let validation = try? checkedSQLiteBackup(url),
                      validation.migrationCompleted,
                      !validation.hasNonEmptyAPIKey else { return nil }
                return ArchiveBackup(id: url.lastPathComponent, createdAt: date, captureCount: validation.captureCount)
            } else {
                guard let data = try? checkedBackup(url),
                      let state = try? decode(data),
                      state.llmConfiguration.apiKey.isEmpty else { return nil }
                return ArchiveBackup(id: url.lastPathComponent, createdAt: date, captureCount: state.captures.count)
            }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private static func checkedBackup(_ url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw ArchiveReliabilityError.invalidBackup }
        let data = try Data(contentsOf: url)
        guard url.lastPathComponent == "latest-" + digest(data) + ".json" else { throw ArchiveReliabilityError.invalidBackup }
        return data
    }

    private static func checkedSQLiteBackup(_ url: URL) throws -> SQLiteArchiveValidation {
        let vals = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard vals.isSymbolicLink != true else {
            verifiedMirrorCache.withLock { _ = $0.removeValue(forKey: url.path) }
            throw ArchiveReliabilityError.invalidBackup
        }
        let hash = try digestFile(at: url)
        guard url.lastPathComponent == "latest-" + hash + ".sqlite" else {
            verifiedMirrorCache.withLock { _ = $0.removeValue(forKey: url.path) }
            throw ArchiveReliabilityError.invalidBackup
        }
        let validation = try SQLiteArchiveStore.validateDatabase(at: url)
        guard !validation.hasNonEmptyAPIKey, validation.migrationCompleted else {
            verifiedMirrorCache.withLock { _ = $0.removeValue(forKey: url.path) }
            throw ArchiveReliabilityError.invalidBackup
        }
        if let size = vals.fileSize, let mtime = vals.contentModificationDate {
            let stamp = VerifiedMirrorStamp(fileName: url.lastPathComponent, fileSize: size, modTime: mtime)
            verifiedMirrorCache.withLock { $0[url.path] = stamp }
        }
        return validation
    }

    /// User-initiated only. Damaged bytes are isolated before replacement; no blank archive fallback.
    public static func restore(_ backup: ArchiveBackup, storage: RecallStorage) throws {
        try exclusive(storage) {
            let fm = FileManager.default
            guard backup.id == URL(fileURLWithPath: backup.id).lastPathComponent,
                  try managedMirrors(storage).contains(where: { $0.lastPathComponent == backup.id }) else { throw ArchiveReliabilityError.invalidBackup }
            let backupURL = directory(storage).appendingPathComponent(backup.id)
            let damaged = storage.rootURL.appendingPathComponent("Damaged Archives", isDirectory: true)
            try fm.createDirectory(at: damaged, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            if backupURL.pathExtension == "sqlite" {
                _ = try checkedSQLiteBackup(backupURL)
                let batchID = UUID().uuidString
                var isolatedPrimary: [(from: URL, to: URL)] = []
                for suffix in ["", "-wal", "-shm"] {
                    let src = URL(fileURLWithPath: storage.primaryDatabaseURL.path + suffix)
                    guard fm.fileExists(atPath: src.path) else { continue }
                    let dst = damaged.appendingPathComponent(batchID + ".sqlite" + suffix)
                    try fm.moveItem(at: src, to: dst)
                    isolatedPrimary.append((from: src, to: dst))
                }
                do {
                    let staging = storage.rootURL.appendingPathComponent("recall.sqlite.restoring")
                    if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) }
                    try fm.copyItem(at: backupURL, to: staging)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
                    try fm.moveItem(at: staging, to: storage.primaryDatabaseURL)
                    try SQLiteArchiveMigration.writePlaceholderJSON(to: storage.stateURL)
                    for stale in [storage.reviewSchedulesURL, storage.conversationURL] where fm.fileExists(atPath: stale.path) {
                        try? fm.removeItem(at: stale)
                    }
                } catch {
                    for pair in isolatedPrimary where !fm.fileExists(atPath: pair.from.path) {
                        try? fm.moveItem(at: pair.to, to: pair.from)
                    }
                    throw error
                }
            } else {
                let data = try checkedBackup(backupURL)
                let state = try decode(data)
                guard state.llmConfiguration.apiKey.isEmpty else { throw ArchiveReliabilityError.invalidBackup }
                var isolatedJSON: URL?
                if fm.fileExists(atPath: storage.stateURL.path) {
                    let destination = damaged.appendingPathComponent(UUID().uuidString + ".bin")
                    try fm.moveItem(at: storage.stateURL, to: destination)
                    isolatedJSON = destination
                }
                // Remove any broken recall.sqlite* so the restored JSON becomes authoritative and re-migrates cleanly.
                let batchID = UUID().uuidString
                for suffix in ["", "-wal", "-shm"] {
                    let src = URL(fileURLWithPath: storage.primaryDatabaseURL.path + suffix)
                    if fm.fileExists(atPath: src.path) {
                        try? fm.moveItem(at: src, to: damaged.appendingPathComponent(batchID + ".sqlite" + suffix))
                    }
                }
                do {
                    try data.write(to: storage.stateURL, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.stateURL.path)
                    if fm.fileExists(atPath: storage.reviewSchedulesURL.path) {
                        try fm.removeItem(at: storage.reviewSchedulesURL)
                    }
                } catch {
                    if let isolatedJSON, !fm.fileExists(atPath: storage.stateURL.path) {
                        try? fm.moveItem(at: isolatedJSON, to: storage.stateURL)
                    }
                    throw error
                }
            }
        }
    }

    /// Remove application-managed legacy copies, pre-migration quarantine, and damaged archives when content is withdrawn.
    static func discardHistory(_ storage: RecallStorage) throws {
        SQLiteArchiveMigration.purgeLegacyMigrationDirectory(storage: storage)
        for url in try FileManager.default.contentsOfDirectory(at: storage.rootURL, includingPropertiesForKeys: nil) {
            if url.lastPathComponent == "Damaged Archives" || (url.lastPathComponent.hasPrefix("recall-state.backup-") && url.pathExtension == "json") {
                try FileManager.default.removeItem(at: url)
            }
        }
    }
}
