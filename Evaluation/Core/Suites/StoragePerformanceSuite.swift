import Darwin
import Foundation
import RecallKit

public enum StoragePerformanceSuite {
    public static func run(recordCount: Int = 10_000) async throws -> StoragePerformanceSummary {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-eval-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anchor = SyntheticCorpus.anchorDate
        var captures: [CaptureRecord] = []
        captures.reserveCapacity(recordCount)

        // Build synthetic captures with realistic CaptureRecognition line coordinates
        for i in 0..<recordCount {
            let lineCount = (i % 4 == 0) ? 16 : 8
            var lines: [CaptureRecognition.Line] = []
            lines.reserveCapacity(lineCount)
            for l in 0..<lineCount {
                lines.append(CaptureRecognition.Line(
                    text: "Atlas synthetic line \(l) for record \(i) status OK latency \(10 + (l % 40))ms",
                    x: 0.08,
                    y: Double(l) * 0.04,
                    width: 0.78,
                    height: 0.03,
                    confidence: 0.96
                ))
            }
            captures.append(CaptureRecord(
                id: EvalFixtureID.make("perf-cap-\(i)"),
                eventTemplate: .workCheckpoint,
                createdAt: anchor.addingTimeInterval(Double(-i * 300)),
                sourceAppName: i % 2 == 0 ? "Synthetic Terminal" : "Synthetic Docs",
                sourceBundleIdentifier: i % 2 == 0 ? "com.synthetic.terminal" : "com.synthetic.docs",
                windowTitle: "Atlas Benchmark Window #\(i % 200)",
                contentHash: "perf-hash-\(i)",
                ocrText: "Atlas benchmark capture #\(i): ERR_PERF_\(i % 500) throughput stable.",
                tags: ["atlas", "perf"],
                textOrigin: .screenOCR,
                recognition: CaptureRecognition(lines: lines)
            ))
        }

        let token = "eval-mcp-token-\(UUID().uuidString)"
        var grant = MCPGrant(
            clientName: "EvalClient",
            from: anchor.addingTimeInterval(-86_400 * 120),
            through: anchor.addingTimeInterval(86_400),
            allowReviews: true,
            appIdentifiers: []
        )
        grant.token = token

        var seedState = RecallState(captures: captures)
        seedState.workflow.mcpGrant = grant

        let storage = try RecallStorage(rootURL: root)
        // Seed initial state cleanly using legacy JSON path (or migrated automatically by FileMemoryStore)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let seedData = try encoder.encode(seedState)
        try seedData.write(to: storage.stateURL, options: .atomic)

        // Pre-warm intelligence index once so we can measure cold-start reopen index sync
        do {
            let warmIndex = try SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
            try warmIndex.synchronize(with: seedState)
            warmIndex.close()
        }

        // 1. Measure cold-start FileMemoryStore decode (migration if SQLite store is active)
        // First open triggers any one-time migration; then measure true cold-start reopen!
        do {
            let initialStore = try FileMemoryStore(
                storage: storage,
                deferMaintenance: true,
                credentials: InMemoryCredentialStore()
            )
            _ = await initialStore.snapshot().captures.count
        }

        let coldStartBegin = ContinuousClock().now
        let store = try FileMemoryStore(
            storage: storage,
            deferMaintenance: true,
            credentials: InMemoryCredentialStore()
        )
        let loadedSnapshot = await store.snapshot()
        let coldStartDecodeMs = durationMillis(since: coldStartBegin)
        let footprintMB = currentPhysFootprintMB()

        // 2. Measure cold-start reopen first index synchronize rows written
        let firstSyncRows: Int
        do {
            let reopenedIndex = try SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
            let metrics = try reopenedIndex.synchronize(with: loadedSnapshot)
            firstSyncRows = metrics.totalMutatedRows
            reopenedIndex.close()
        }

        // 3. Prepare ReadOnlyMCPServer before addCapture
        let mcp = ReadOnlyMCPServer(storage: storage, token: token)
        let initReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["clientInfo": ["name": "EvalClient"]]
        ])
        _ = mcp.response(to: initReq)
        let notifReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "notifications/initialized"
        ])
        _ = mcp.response(to: notifReq)

        // 4. Measure single addCapture disk bytes written and latency
        let probeBefore = snapshotDirectoryFiles(root)
        let newCapture = CaptureRecord(
            id: EvalFixtureID.make("perf-cap-extra"),
            eventTemplate: .manualMoment,
            createdAt: anchor.addingTimeInterval(60),
            sourceAppName: "Synthetic Terminal",
            sourceBundleIdentifier: "com.synthetic.terminal",
            windowTitle: "Atlas Delta Write",
            contentHash: "perf-hash-extra",
            ocrText: "Atlas incremental save verification marker DELTA_WRITE_MARKER_77.",
            tags: ["atlas", "delta"],
            textOrigin: .userInput,
            recognition: CaptureRecognition(lines: [
                CaptureRecognition.Line(text: "Atlas incremental save verification marker", x: 0.1, y: 0.2, width: 0.7, height: 0.04, confidence: 0.99)
            ])
        )
        let addBegin = ContinuousClock().now
        try await store.addCapture(newCapture)
        let addMillis = durationMillis(since: addBegin)
        let probeAfter = snapshotDirectoryFiles(root)
        let bytesWritten = estimateBytesWritten(before: probeBefore, after: probeAfter)

        // 5. Measure MCP first request latency right after archive change
        let searchReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "search_records", "arguments": ["query": "DELTA_WRITE_MARKER_77", "limit": 5]]
        ])
        let mcpBegin = ContinuousClock().now
        _ = mcp.response(to: searchReq)
        let mcpMillis = durationMillis(since: mcpBegin)

        return StoragePerformanceSummary(
            recordCount: recordCount,
            addCaptureBytesWritten: bytesWritten,
            addCaptureMillis: EvalMetrics.rounded(addMillis, digits: 2),
            coldStartDecodeMillis: EvalMetrics.rounded(coldStartDecodeMs, digits: 2),
            coldStartFootprintMB: EvalMetrics.rounded(footprintMB, digits: 2),
            firstSyncIndexRowsWritten: firstSyncRows,
            mcpFirstRequestAfterChangeMillis: EvalMetrics.rounded(mcpMillis, digits: 2)
        )
    }

    private struct FileStatSnapshot {
        var inode: UInt64
        var size: Int64
        var mtimeSec: Int
        var mtimeNsec: Int
    }

    private static func snapshotDirectoryFiles(_ root: URL) -> [String: FileStatSnapshot] {
        var result: [String: FileStatSnapshot] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return result }
        for case let url as URL in enumerator {
            var st = stat()
            guard stat(url.path, &st) == 0, (st.st_mode & S_IFREG) != 0 else { continue }
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            result[rel] = FileStatSnapshot(
                inode: UInt64(st.st_ino),
                size: Int64(st.st_size),
                mtimeSec: Int(st.st_mtimespec.tv_sec),
                mtimeNsec: Int(st.st_mtimespec.tv_nsec)
            )
        }
        return result
    }

    private static func estimateBytesWritten(
        before: [String: FileStatSnapshot],
        after: [String: FileStatSnapshot]
    ) -> Int64 {
        var total: Int64 = 0
        for (path, now) in after {
            if path.hasSuffix(".lock") || path.hasSuffix("-shm") { continue }
            guard let prev = before[path] else {
                total += now.size
                continue
            }
            if prev.inode != now.inode {
                // Atomic file replacement (e.g., JSON rewrite) wrote the entire file.
                total += now.size
            } else if now.size > prev.size {
                // In-place append (e.g., SQLite WAL growth)
                total += (now.size - prev.size)
            } else if now.mtimeSec != prev.mtimeSec || now.mtimeNsec != prev.mtimeNsec {
                // In-place modification without growth (e.g., WAL checkpoint or page overwrite)
                total += max(4_096, abs(now.size - prev.size))
            }
        }
        return total
    }

    private static func durationMillis(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock().now - start
        return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
    }

    private static func currentPhysFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0.0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
