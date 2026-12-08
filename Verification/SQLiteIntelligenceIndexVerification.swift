import Foundation
import RecallKit

enum SQLiteIntelligenceIndexVerification {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw Failure(errorDescription: "SQLiteIntelligenceIndexVerification: \(message)")
        }
    }

    static func run() throws {
        try coldStartNoRewriteAndZeroWALDelta()
        try deletionLeavesZeroResidueInIndexAndWAL()
        print("PASS: SQLiteIntelligenceIndex cold-start zero-rewrite (2,000 rows) & zero-residue FTS optimize/WAL truncation")
    }

    private static func coldStartNoRewriteAndZeroWALDelta() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-index-p1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("recall-intelligence.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let anchor = Date(timeIntervalSince1970: 1_796_000_000)

        var captures: [CaptureRecord] = []
        captures.reserveCapacity(2_000)
        for i in 0..<2_000 {
            captures.append(CaptureRecord(
                eventTemplate: .manualMoment,
                createdAt: anchor.addingTimeInterval(Double(-i * 120)),
                sourceAppName: i % 2 == 0 ? "Synthetic Terminal" : "Synthetic Docs",
                sourceBundleIdentifier: i % 2 == 0 ? "com.synthetic.terminal" : "com.synthetic.docs",
                windowTitle: "Atlas Ticket #\(i)",
                contentHash: "hash-p1-\(i)",
                ocrText: "Atlas synthetic benchmark capture \(i): ERR_SYNC_\(i) latency 42ms verified.",
                tags: ["atlas", "bench\(i % 10)"],
                textOrigin: .screenOCR
            ))
        }
        let state = RecallState(captures: captures)

        do {
            let index = try SQLiteIntelligenceIndex(databaseURL: dbURL)
            let initialMetrics = try index.synchronize(with: state)
            try expect(initialMetrics.insertedRows >= 2_000, "初次同步应写入 2000 条记录，实际 \(initialMetrics.insertedRows)")
            index.close()
        }

        // 模拟进程重启：重新打开索引并同步未变化的 2,000 条记录
        let reopened = try SQLiteIntelligenceIndex(databaseURL: dbURL)
        defer { reopened.close() }
        let walSizeBefore = fileSize(walURL)
        let restartMetrics = try reopened.synchronize(with: state)
        let walSizeAfter = fileSize(walURL)

        try expect(restartMetrics.insertedRows == 0 && restartMetrics.deletedRows == 0,
                   "重启后无变化同步不得重写任何行，实际 inserted=\(restartMetrics.insertedRows) deleted=\(restartMetrics.deletedRows)")
        try expect(walSizeAfter <= walSizeBefore,
                   "重启无变化同步 WAL 不得增长：before=\(walSizeBefore) after=\(walSizeAfter)")

        // 修改 1 条记录时仅更新该条
        var mutatedState = state
        mutatedState.captures[0].ocrText = "Atlas synthetic benchmark capture 0: UPDATED_TOKEN_9911."
        let deltaMetrics = try reopened.synchronize(with: mutatedState)
        try expect(deltaMetrics.insertedRows <= 2 && deltaMetrics.deletedRows <= 2,
                   "单条修改只应增量更新该条记录，实际 inserted=\(deltaMetrics.insertedRows) deleted=\(deltaMetrics.deletedRows)")
        let found = try reopened.searchCaptureIDs(matching: "UPDATED_TOKEN_9911", limit: 5)
        try expect(found.contains(mutatedState.captures[0].id), "增量更新后的新文本应可被 FTS5 检索到")
    }

    private static func deletionLeavesZeroResidueInIndexAndWAL() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-index-purge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("recall-intelligence.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let secretToken = "UNIQUE_DELETE_SENTINEL_ZXQ948271"

        let kept = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: Date(timeIntervalSince1970: 1_796_000_000),
            sourceAppName: "Synthetic Notes",
            windowTitle: "Keep Window",
            contentHash: "keep-hash",
            ocrText: "Keep normal Atlas record for verification."
        )
        let doomed = CaptureRecord(
            eventTemplate: .manualMoment,
            createdAt: Date(timeIntervalSince1970: 1_796_000_100),
            sourceAppName: "Synthetic Notes",
            windowTitle: "Doomed Window",
            contentHash: "doomed-hash",
            ocrText: "Confidential synthetic marker \(secretToken) must vanish completely."
        )

        let index = try SQLiteIntelligenceIndex(databaseURL: dbURL)
        try index.synchronize(with: RecallState(captures: [kept, doomed]))
        let beforeSearch = try index.searchCaptureIDs(matching: secretToken, limit: 5)
        try expect(beforeSearch.contains(doomed.id), "删除前应能检索到目标标记")

        let metrics = try index.synchronize(with: RecallState(captures: [kept]), purgeDeletedText: true)
        try expect(metrics.deletedRows >= 1 && metrics.optimizedFTS && metrics.truncatedWAL,
                   "删除记录后应执行 FTS optimize 与 WAL 截断")
        index.close()

        let needle = Data(secretToken.utf8)
        let dbBytes = try Data(contentsOf: dbURL)
        try expect(dbBytes.range(of: needle) == nil, "删除并 optimize 后主索引库文件仍残留已删文本字节")
        if FileManager.default.fileExists(atPath: walURL.path) {
            let walBytes = try Data(contentsOf: walURL)
            try expect(walBytes.range(of: needle) == nil, "删除并 checkpoint 后 WAL 文件仍残留已删文本字节")
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }
}
