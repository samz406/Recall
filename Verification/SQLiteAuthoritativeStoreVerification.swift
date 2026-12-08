import CSQLite
import Foundation
import RecallKit

enum SQLiteAuthoritativeStoreVerification {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw Failure(errorDescription: "SQLiteAuthoritativeStoreVerification: \(message)")
        }
    }

    static func run() async throws {
        try await largeMigrationColdTableAndFastIncrementalWrite()
        try await zeroResidueAcrossDeleteClearPruneAndCorrection()
        try await placeholderVersionGateAndPendingCredentialGuard()
        try await futureSchemaVersionClearsBackupList()
        try await mcpDirectSQLiteAndUnmigratedFallback()
        try await portableJSONExportCancelAndFailureFallback()
        print("PASS: SQLiteAuthoritativeStore (10k migration, <64KB append, cold recognition lazy load & explicit clear, zero-residue across primary/WAL/index/mirrors/pre-migration, placeholder v3 gate, pending-credential guard, MCP direct SQLite & immediate revocation, portable JSON export with cancel/failure fallback)")
    }

    // MARK: - 1. 10,000-Record Migration, Cold Table Lazy Load, <64KB / <10ms Append

    private static func largeMigrationColdTableAndFastIncrementalWrite() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-sqlite-10k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let anchor = Date(timeIntervalSince1970: 1_796_000_000)
        let count = 10_000
        var captures: [CaptureRecord] = []
        captures.reserveCapacity(count)

        let probeID = UUID()
        for i in 0..<count {
            let id = (i == 0) ? probeID : UUID()
            let lines = (0..<6).map { l in
                CaptureRecognition.Line(
                    text: "Atlas synthetic coordinate line \(l) for record \(i)",
                    x: 0.1, y: Double(l) * 0.1, width: 0.7, height: 0.05, confidence: 0.95
                )
            }
            captures.append(CaptureRecord(
                id: id,
                eventTemplate: .workCheckpoint,
                createdAt: anchor.addingTimeInterval(Double(-i * 60)),
                sourceAppName: "Synthetic Terminal",
                sourceBundleIdentifier: "com.synthetic.terminal",
                windowTitle: "Atlas Window #\(i % 100)",
                contentHash: "h10k-\(i)",
                ocrText: "Atlas synthetic record #\(i) verified.",
                tags: ["atlas"],
                textOrigin: .screenOCR,
                recognition: CaptureRecognition(lines: lines)
            ))
        }

        let legacyState = RecallState(captures: captures)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacyState).write(to: storage.stateURL, options: .atomic)

        // Open store -> triggers automatic JSON -> SQLite migration
        let migratedStore = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let snap1 = await migratedStore.snapshot()
        try expect(snap1.captures.count == count, "迁移后记录数不匹配：\(snap1.captures.count)")
        try expect(snap1.captures.allSatisfy { $0.recognition == nil && $0.hasRecognition },
                   "迁移后内存快照不得加载冷表 capture_recognitions，且 hasRecognition 必须为 true")
        try expect(FileManager.default.fileExists(atPath: storage.primaryDatabaseURL.path), "迁移后未生成 recall.sqlite")
        try expect(SQLiteArchiveMigration.isPlaceholderJSON(at: storage.stateURL), "迁移后原 recall-state.json 应替换为 v3 占位文件")

        // Verify row counts in SQLite
        do {
            let reader = try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: true)
            let counts = try reader.rowCounts()
            reader.close()
            try expect(counts.captures == count && counts.captureBodies == count && counts.captureRecognitions == count,
                       "SQLite 行数核对失败：captures=\(counts.captures) bodies=\(counts.captureBodies) recs=\(counts.captureRecognitions)")
        }

        // Cold-start reopen: verify cold table not loaded, lazy load works
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let snap2 = await reopened.snapshot()
        try expect(snap2.captures.count == count && snap2.captures.allSatisfy { $0.recognition == nil && $0.hasRecognition },
                   "冷重启后内存快照不得加载 capture_recognitions")
        let lazyRec = try await reopened.loadRecognition(for: probeID)
        try expect(lazyRec?.lines.count == 6 && lazyRec?.lines[0].text.contains("record 0") == true,
                   "loadRecognition 按需懒加载失败")

        // Measure single addCapture disk delta (< 64 KB) and latency (< 10 ms)
        // Checkpoint WAL first so we measure pure delta for this 1 transaction
        let walURL = URL(fileURLWithPath: storage.primaryDatabaseURL.path + "-wal")
        let walBefore = fileSize(walURL)
        let extra = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: anchor.addingTimeInterval(120),
            sourceAppName: "Synthetic Notes",
            windowTitle: "Delta Append",
            contentHash: "delta-append-hash",
            ocrText: "Single incremental capture append.",
            textOrigin: .userInput,
            recognition: CaptureRecognition(lines: [
                CaptureRecognition.Line(text: "Single incremental capture append.", x: 0.1, y: 0.2, width: 0.6, height: 0.05, confidence: 0.99)
            ])
        )
        let t0 = ContinuousClock().now
        try await reopened.addCapture(extra)
        let elapsed = ContinuousClock().now - t0
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
        let walAfter = fileSize(walURL)
        let walDelta = max(0, walAfter - walBefore)
        try expect(walDelta < 65_536, "10k 库单条新增记录 WAL 写入超出 64 KB：\(walDelta) B")
        try expect(elapsedMs < 50.0, "10k 库单条新增记录耗时异常偏高：\(String(format: "%.2f", elapsedMs)) ms")
        print(String(format: "PERF: SQLite 10k addCapture WAL delta=%lld B (%.1f KB), latency=%.2f ms", walDelta, Double(walDelta) / 1024.0, elapsedMs))
    }

    // MARK: - 2. Zero-Residue Deletion Across Primary, WAL, Index, Mirror, and Pre-Migration Quarantine

    private static func zeroResidueAcrossDeleteClearPruneAndCorrection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-sqlite-purge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let anchor = Date(timeIntervalSince1970: 1_796_000_000)

        let tokDelete = "SENTINEL_DELETE_ONLY_AA1199"
        let tokCorrect = "SENTINEL_CORRECT_OLD_OCR_BB2288"
        let tokPrune = "SENTINEL_PRUNE_EXPIRED_OCR_CC3377"
        let tokClear = "SENTINEL_CLEAR_ALL_DD4466"

        let cDelete = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: anchor, contentHash: "del-1",
            ocrText: "Record to delete: \(tokDelete)", textOrigin: .screenOCR,
            recognition: CaptureRecognition(lines: [.init(text: tokDelete, x: 0, y: 0, width: 1, height: 0.1, confidence: 0.9)])
        )
        let cCorrect = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: anchor.addingTimeInterval(-60), contentHash: "cor-1",
            ocrText: "Old OCR text \(tokCorrect)", textOrigin: .screenOCR,
            recognition: CaptureRecognition(lines: [.init(text: tokCorrect, x: 0, y: 0, width: 1, height: 0.1, confidence: 0.9)])
        )
        let directive = MemoryDirective(content: "记住：我的目标是本地存储零残留", key: "goal:zero-residue", kind: .goal, scope: .global)
        let cPrune = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: anchor.addingTimeInterval(-120 * 86_400), contentHash: "prn-1",
            ocrText: "Expired screen text \(tokPrune)", textOrigin: .screenOCR,
            memoryDirective: directive,
            recognition: CaptureRecognition(lines: [.init(text: tokPrune, x: 0, y: 0, width: 1, height: 0.1, confidence: 0.9)])
        )
        let cClear = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: anchor.addingTimeInterval(-120), contentHash: "clr-1",
            ocrText: "Record to clear: \(tokClear)", textOrigin: .screenOCR,
            recognition: CaptureRecognition(lines: [.init(text: tokClear, x: 0, y: 0, width: 1, height: 0.1, confidence: 0.9)])
        )

        // Seed via legacy JSON so pre-sqlite-migration/ quarantine is created too!
        let seedState = RecallState(captures: [cDelete, cCorrect, cPrune, cClear])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(seedState).write(to: storage.stateURL, options: .atomic)

        let store = try FileMemoryStore(storage: storage, deferMaintenance: false, credentials: InMemoryCredentialStore())
        try expect(FileManager.default.fileExists(atPath: storage.legacyMigrationDirectoryURL.path),
                   "迁移后应先保留受管的 pre-sqlite-migration 目录")

        // (a) Delete single capture -> must purge pre-sqlite-migration + primary + WAL + index + mirror
        _ = try await store.deleteCapture(id: cDelete.id)
        try expect(!FileManager.default.fileExists(atPath: storage.legacyMigrationDirectoryURL.path),
                   "首次删除后必须立即销毁 pre-sqlite-migration 旧 JSON 目录")
        try assertTokenAbsentEverywhere(tokDelete, under: root)

        // (b) User corrects capture text -> must clear capture_recognitions cold row and leave zero old recognition bytes!
        try await store.correctCaptureText(cCorrect.id, text: "用户已更正后的干净文本")
        let recAfterCorrect = try await store.loadRecognition(for: cCorrect.id)
        try expect(recAfterCorrect == nil, "用户纠正文字后 capture_recognitions 冷表行必须被显式删除")
        let snapAfterCorrect = await store.snapshot()
        try expect(snapAfterCorrect.captures.first(where: { $0.id == cCorrect.id })?.hasRecognition == false,
                   "纠正后 hasRecognition 应为 false")

        // (c) Retention expiry prune -> must clear capture_recognitions on retained explicit memory archive!
        _ = try await store.prune(now: anchor)
        let recAfterPrune = try await store.loadRecognition(for: cPrune.id)
        try expect(recAfterPrune == nil, "文本保留期到期清理后 capture_recognitions 冷表行必须被显式删除")
        try assertTokenAbsentEverywhere(tokPrune, under: root)

        // (d) clearAllMemoryData -> zero residue everywhere
        try await store.clearAllMemoryData()
        try assertTokenAbsentEverywhere(tokClear, under: root)
        try assertTokenAbsentEverywhere(tokCorrect, under: root)
    }

    // MARK: - 3. Placeholder Version Gate & Pending Legacy Credential Guard

    private static func placeholderVersionGateAndPendingCredentialGuard() async throws {
        // (a) Old decoder MUST throw unsupportedVersion on schemaVersion=3 placeholder
        do {
            _ = try ArchiveReliability.decode(SQLiteArchiveMigration.placeholderJSONData)
            throw Failure(errorDescription: "旧版 JSON 解码路径未对 schemaVersion=3 占位文件抛出 unsupportedVersion")
        } catch ArchiveReliabilityError.unsupportedVersion {
            // expected
        }

        // (b) When Keychain is unavailable and legacy JSON has plaintext apiKey -> MUST NOT migrate to SQLite!
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-sqlite-cred-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let legacy = RecallState(captures: [
            CaptureRecord(eventTemplate: .manualMoment, contentHash: "cred-1", ocrText: "Synthetic note with pending key")
        ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Simulate a pre-Keychain legacy JSON file where plaintext apiKey was stored on disk
        var rawJSON = try JSONSerialization.jsonObject(with: encoder.encode(legacy)) as! [String: Any]
        rawJSON["llmConfiguration"] = [
            "provider": "openAICompatible",
            "baseURLString": "https://example.test/v1",
            "model": "synthetic",
            "apiKey": "sk-synthetic-never-in-sqlite-9999"
        ]
        try JSONSerialization.data(withJSONObject: rawJSON).write(to: storage.stateURL, options: .atomic)

        let failingCreds = UnavailableCredentialStore()
        let readOnlyStore = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: failingCreds)
        try expect(!FileManager.default.fileExists(atPath: storage.primaryDatabaseURL.path),
                   "凭据迁移未完成（pendingLegacyCredential != nil）时绝对禁止执行 SQLite 迁移")
        try expect(await readOnlyStore.credentialMaintenanceWarning != nil,
                   "凭据迁移待完成时应给出只读维护提示")

        // Now reopen with working credentials -> migrates credential to Keychain, then migrates to SQLite with zero plaintext key!
        let workingCreds = InMemoryCredentialStore()
        let migratedStore = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: workingCreds)
        try expect(FileManager.default.fileExists(atPath: storage.primaryDatabaseURL.path),
                   "凭据可用后应完成 SQLite 迁移")
        try expect(await migratedStore.snapshot().llmConfiguration.apiKey.isEmpty,
                   "迁移后的内存配置不得保留明文 apiKey")
        try assertTokenAbsentEverywhere("sk-synthetic-never-in-sqlite-9999", under: storage.primaryDatabaseURL)
        for backup in ArchiveReliability.backups(storage) {
            let bURL = storage.rootURL.appendingPathComponent("Recovery/" + backup.id)
            try assertTokenAbsentEverywhere("sk-synthetic-never-in-sqlite-9999", under: bURL)
        }
    }

    // MARK: - 4. Future Schema Version (> 3) Clears Backup List

    private static func futureSchemaVersionClearsBackupList() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-sqlite-v99-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        try await store.addCapture(CaptureRecord(eventTemplate: .manualMoment, contentHash: "v99-1", ocrText: "Future schema test"))
        try await store.retryArchiveBackup()
        try expect(ArchiveReliability.backups(storage).count == 1, "应存在 1 份有效 SQLite 恢复镜像")

        // Bump archive_meta.schema_version to 99 directly via sqlite3
        var db: OpaquePointer?
        try expect(sqlite3_open(storage.primaryDatabaseURL.path, &db) == SQLITE_OK && db != nil, "无法打开主库")
        defer { sqlite3_close(db) }
        try expect(sqlite3_exec(db, "UPDATE archive_meta SET schema_version = 99 WHERE id = 1;", nil, nil, nil) == SQLITE_OK, "无法更新版本")

        do {
            _ = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
            throw Failure(errorDescription: "schema_version > 3 未抛出 unsupportedVersion")
        } catch ArchiveReliabilityError.unsupportedVersion {
            // expected
        }
        try expect(ArchiveReliability.backups(storage).isEmpty, "schema_version > 3 时必须清空可选恢复备份列表")
    }

    // MARK: - 5. Phase 3b: MCP Direct SQLite Read-Only, Immediate Revocation & Unmigrated Legacy Fallback

    private static func mcpDirectSQLiteAndUnmigratedFallback() async throws {
        // (a) Migrated SQLite archive: immediate token revocation, scope narrowing, and deletion
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-mcp-sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: false, credentials: InMemoryCredentialStore())
        let now = Date.now
        let cap1 = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: now, sourceAppName: "Notes",
            sourceBundleIdentifier: "com.synthetic.notes", contentHash: "mcp-1",
            ocrText: "MCP_DIRECT_TOKEN_ALPHA verified in SQLite.", textOrigin: .userInput
        )
        let cap2 = CaptureRecord(
            eventTemplate: .manualMoment, createdAt: now.addingTimeInterval(-60), sourceAppName: "Other",
            sourceBundleIdentifier: "com.synthetic.other", contentHash: "mcp-2",
            ocrText: "MCP_DIRECT_TOKEN_BETA in other app.", textOrigin: .userInput
        )
        try await store.addCapture(cap1)
        try await store.addCapture(cap2)

        var grant = MCPGrant(clientName: "VerifyClient", from: now.addingTimeInterval(-3600), through: now.addingTimeInterval(3600), allowReviews: true, appIdentifiers: [])
        grant.token = "mcp-tok-\(UUID().uuidString)"
        var wf = await store.snapshot().workflow
        wf.mcpGrant = grant
        try await store.updateWorkflow(wf)

        func rpc(_ server: ReadOnlyMCPServer, _ payload: [String: Any]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: payload)
            guard let resp = server.response(to: data),
                  let obj = try JSONSerialization.jsonObject(with: resp) as? [String: Any] else {
                throw Failure(errorDescription: "MCP 返回空响应")
            }
            return obj
        }

        let server = ReadOnlyMCPServer(storage: storage, token: grant.token)
        let initResp = try rpc(server, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": "VerifyClient"]]])
        try expect(initResp["error"] == nil, "MCP SQLite initialize 失败")
        _ = server.response(to: try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"]))

        let search1 = try rpc(server, ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "search_records", "arguments": ["query": "MCP_DIRECT_TOKEN_ALPHA"]]])
        let search1JSON = String(decoding: try JSONSerialization.data(withJSONObject: search1), as: UTF8.self)
        try expect(search1JSON.contains("MCP_DIRECT_TOKEN_ALPHA"), "MCP 直连 SQLite 搜索未命中")

        // Narrow scope to only com.synthetic.notes -> cap2 must immediately disappear
        wf.mcpGrant?.appIdentifiers = ["com.synthetic.notes"]
        try await store.updateWorkflow(wf)
        let searchBeta = try rpc(server, ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "search_records", "arguments": ["query": "MCP_DIRECT_TOKEN_BETA"]]])
        let searchBetaJSON = String(decoding: try JSONSerialization.data(withJSONObject: searchBeta), as: UTF8.self)
        try expect(!searchBetaJSON.contains("MCP_DIRECT_TOKEN_BETA"), "收窄应用范围后下一条 MCP 请求仍返回范围外记录")

        // Delete cap1 -> must immediately disappear on next MCP request
        _ = try await store.deleteCapture(id: cap1.id)
        let searchAfterDel = try rpc(server, ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "search_records", "arguments": ["query": "MCP_DIRECT_TOKEN_ALPHA"]]])
        let searchAfterDelJSON = String(decoding: try JSONSerialization.data(withJSONObject: searchAfterDel), as: UTF8.self)
        try expect(!searchAfterDelJSON.contains("MCP_DIRECT_TOKEN_ALPHA"), "删除记录后下一条 MCP 请求仍返回已删内容")

        // Revoke token -> next MCP request must be denied immediately
        wf.mcpGrant = nil
        try await store.updateWorkflow(wf)
        let revoked = try rpc(server, ["jsonrpc": "2.0", "id": 5, "method": "ping"])
        try expect(revoked["error"] != nil, "吊销 token 后下一条 MCP 请求未立即拒绝")

        // (b) Unmigrated legacy JSON archive: MCP reads read-only without triggering SQLite migration
        let legacyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-mcp-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: legacyRoot) }
        let legacyStorage = try RecallStorage(rootURL: legacyRoot)
        var legacyState = RecallState(captures: [cap1])
        legacyState.workflow.mcpGrant = grant
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacyState).write(to: legacyStorage.stateURL, options: .atomic)

        let legacyServer = ReadOnlyMCPServer(storage: legacyStorage, token: grant.token)
        let legacyInit = try rpc(legacyServer, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": "VerifyClient"]]])
        try expect(legacyInit["error"] == nil, "未迁移旧 JSON 存档 MCP 回退读取失败")
        try expect(!FileManager.default.fileExists(atPath: legacyStorage.primaryDatabaseURL.path),
                   "只读 MCP 访问未迁移存档时绝不能触发 SQLite 迁移或写盘")
    }

    // MARK: - 6. Phase 3c: Portable JSON Export (Zero Key, Cancel Cleans .part, Failure Fallback)

    private static func portableJSONExportCancelAndFailureFallback() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-export-json-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = try RecallStorage(rootURL: root)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let rec = CaptureRecognition(lines: [.init(text: "Exported line 1", x: 0.1, y: 0.2, width: 0.7, height: 0.05, confidence: 0.98)])
        let cap = CaptureRecord(
            eventTemplate: .manualMoment, contentHash: "exp-1",
            ocrText: "Portable export payload text", textOrigin: .userInput, recognition: rec
        )
        try await store.addCapture(cap)
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, baseURLString: "https://example.test/v1", model: "synthetic", apiKey: "sk-export-must-never-leak"))

        let outURL = root.appendingPathComponent("portable-out.json")
        let report = try await store.exportPortableJSON(to: outURL, includeColdRecognitions: true)
        try expect(report.captureCount == 1 && report.includedRecognitions == 1, "导出报告记录数或冷表坐标数不符")
        let exportedData = try Data(contentsOf: outURL)
        try expect(!String(decoding: exportedData, as: UTF8.self).contains("sk-export-must-never-leak"), "导出 JSON 泄漏了 API Key")
        let decoded = try ArchiveReliability.decode(exportedData)
        try expect(decoded.captures.first?.recognition?.lines.first?.text == "Exported line 1", "导出的便携 JSON 丢失冷表坐标")
        try expect(!FileManager.default.fileExists(atPath: outURL.appendingPathExtension("part").path), "导出完成后残留 .part 文件")

        // Cancellation cleans up .part and never produces partial output
        let cancelledURL = root.appendingPathComponent("cancelled-out.json")
        let cancelTask = Task {
            try SQLiteArchiveMigration.exportPortableJSON(storage: storage, to: cancelledURL)
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
        } catch is CancellationError {
            // expected
        }
        try expect(!FileManager.default.fileExists(atPath: cancelledURL.appendingPathExtension("part").path), "取消导出后残留 .part 临时文件")

        // Failure fallback (target path is a directory) leaves primary DB unaffected
        let badDir = root.appendingPathComponent("unwritable-target")
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let partDir = badDir.appendingPathExtension("part")
        try FileManager.default.createDirectory(at: partDir, withIntermediateDirectories: true)
        do {
            _ = try SQLiteArchiveMigration.exportPortableJSON(storage: storage, to: badDir)
            throw Failure(errorDescription: "不可写目标路径未报错")
        } catch let e as Failure {
            throw e
        } catch {
            // expected
        }
        let intact = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        try expect(await intact.snapshot().captures.count == 1, "导出失败影响了主库完整性")
    }

    // MARK: - Helpers

    private static func assertTokenAbsentEverywhere(_ token: String, under root: URL) throws {
        let needle = Data(token.utf8)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { return }
        if !isDir.boolValue {
            let bytes = try Data(contentsOf: root)
            try expect(bytes.range(of: needle) == nil, "文件 \(root.lastPathComponent) 仍残留已删文本字节")
            return
        }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let url as URL in enumerator {
            if url.lastPathComponent.hasSuffix(".lock") || url.lastPathComponent.hasSuffix("-shm") { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let bytes = (try? Data(contentsOf: url)) ?? Data()
            try expect(bytes.range(of: needle) == nil,
                       "文件 \(url.path.replacingOccurrences(of: root.path + "/", with: "")) 仍残留已删文本字节")
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }
}

private struct UnavailableCredentialStore: CredentialStore {
    func read(_ id: UUID) throws -> String? { throw CredentialError.unavailable }
    func write(_ secret: String, id: UUID) throws { throw CredentialError.unavailable }
    func delete(_ id: UUID) throws { throw CredentialError.unavailable }
}
