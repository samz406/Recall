import CryptoKit
import Darwin
import Foundation
import RecallKit

/// Deterministic CPU, I/O, and memory footprint regression suite modeled on a multi-day
/// multi-thousand-record archive (captures with sourceMessages + understanding + recognitions,
/// thousands of understandingJobs, dozens of dailySummaries & weeklyReports, matterCorrections,
/// and an active Recovery SQLite mirror).
enum RuntimeEfficiencyVerification {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { "RuntimeEfficiencyVerification: \(message)" }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw Failure(message: message)
        }
    }

    private static func currentPhysicalFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0 + Double(duration.components.attoseconds) / 1e15
    }

    private static func makeSyntheticUnderstanding(recordID: UUID, moduleIndex: Int, createdAt: Date) throws -> CaptureUnderstanding {
        let payload: [String: Any] = [
            "processorVersion": CaptureUnderstandingEngine.version,
            "sourceVersions": [],
            "createdAt": ISO8601DateFormatter().string(from: createdAt),
            "coveredBlockCount": 2,
            "uncertainBlockCount": 0,
            "facts": [[
                "id": "fact-mod-\(moduleIndex)",
                "subject": "Atlas 模块 #\(moduleIndex) 分页核对",
                "detail": "核对分页边界与缓存一致性。",
                "kind": "event",
                "speaker": "user",
                "actor": "user",
                "status": "inProgress",
                "evidence": [[
                    "blockID": "\(recordID.uuidString):0:0",
                    "quote": "正在核对分页边界与缓存一致性"
                ]]
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CaptureUnderstanding.self, from: data)
    }

    private struct StubResponder: LLMResponding {
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            let shown = (try? JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as? [[String: Any]])?
                .compactMap { $0["id"] as? String } ?? []
            if request.purpose == .captureUnderstanding {
                let coverage = shown.map { ["blockID": $0, "disposition": "noise"] }
                let data = try JSONSerialization.data(withJSONObject: ["facts": [], "coverage": coverage], options: .sortedKeys)
                return LLMAnswer(content: String(decoding: data, as: UTF8.self), citedCaptureIDs: [])
            } else {
                let data = try JSONSerialization.data(withJSONObject: [
                    "acceptedFactIDs": [],
                    "checkedBlockIDs": shown,
                    "missedBlockIDs": []
                ], options: .sortedKeys)
                return LLMAnswer(content: String(decoding: data, as: UTF8.self), citedCaptureIDs: [])
            }
        }
    }

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-runtime-eff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let captureStride = MemoryLayout<CaptureRecord>.stride
        let anchor = Date(timeIntervalSince1970: 1_798_000_000)
        let captureCount = 2_000
        var captures: [CaptureRecord] = []
        captures.reserveCapacity(captureCount)

        for i in 0..<captureCount {
            let createdAt = anchor.addingTimeInterval(Double(-i * 180))
            let text = "[聊天·自己] Atlas 模块 #\(i % 80) 正在核对分页边界与缓存一致性（记录 \(i)）。\n[聊天·对方] 收到，请保留空页回归样本。"
            var record = CaptureRecord(
                eventTemplate: .workCheckpoint,
                createdAt: createdAt,
                sourceAppName: "Synthetic Chat",
                sourceBundleIdentifier: "com.synthetic.chat",
                windowTitle: "Atlas Session \(i % 40)",
                contentHash: "eff-hash-\(i)",
                ocrText: text,
                summary: "Atlas 模块 #\(i % 80) 分页核对",
                tags: ["atlas", "perf"],
                textOrigin: .screenOCR,
                recognition: CaptureRecognition(lines: [
                    .init(text: "Atlas 模块 #\(i % 80) 正在核对分页边界与缓存一致性（记录 \(i)）。", x: 0.1, y: 0.2, width: 0.7, height: 0.04, confidence: 0.96),
                    .init(text: "收到，请保留空页回归样本。", x: 0.1, y: 0.3, width: 0.6, height: 0.04, confidence: 0.95)
                ])
            )
            record.sourceMessages = SourceNormalizer.messages(for: record, bindings: [])
            if i >= 10 && i < 610 {
                record.understanding = try makeSyntheticUnderstanding(recordID: record.id, moduleIndex: i % 80, createdAt: createdAt)
            }
            captures.append(record)
        }

        // Populate realistic corrections, dailySummaries, weeklyReports, and understandingJobs
        var state = RecallState(captures: captures)
        state.privacy = PrivacySettings(cloudUseEnabled: true)
        state.understandingSettings.enabled = true
        state.understandingSettings.automatic = true
        state.understandingSettings.enabledSince = anchor.addingTimeInterval(-3_600)

        for i in 0..<40 {
            let target = captures[captureCount - 1 - i]
            state.matterCorrections.append(MatterCorrection(evidenceIDs: [target.id], kind: .completed, text: "历史完成事项 \(i)"))
        }

        // Fix sourceVersions on understood captures so they remain valid
        for i in 10..<610 {
            let cid = state.captures[i].id
            let sig = CaptureUnderstandingEngine.sourceVersion(state.captures[i], in: state)
            state.captures[i].understanding?.sourceVersions = [cid: sig]
        }

        let calendar = Calendar.current
        for dayIdx in 0..<45 {
            let day = calendar.startOfDay(for: anchor.addingTimeInterval(Double(-dayIdx * 86_400)))
            let src = state.captures[min(dayIdx * 20, captureCount - 1)]
            let item = DailySummaryItem(
                section: .progress,
                title: "第 \(dayIdx) 天 Atlas 阶段核对",
                detail: "完成了缓存一致性与边界样本验证。",
                evidenceIDs: [src.id],
                knowledge: DailyItemKnowledge(
                    topic: "Atlas 阶段核对",
                    kind: .matter,
                    status: "inProgress",
                    ownedByUser: true,
                    quotes: ["正在核对分页边界与缓存一致性"],
                    category: "work"
                )
            )
            var summary = DailySummary(day: day, content: "合成每日回顾 \(dayIdx)", sourceCaptureIDs: [src.id], todos: [], generationKind: .cloud, items: [item])
            summary.createdAt = day.addingTimeInterval(72_000)
            state.dailySummaries.append(summary)
        }

        // Populate 1,400 historical understanding jobs (600 completed, 800 failed) + 3 fresh queued jobs
        for i in 10..<610 {
            var job = CaptureUnderstandingJob(captureID: state.captures[i].id, now: state.captures[i].createdAt)
            job.state = .completed
            job.pageCount = 1
            job.nextPage = 1
            job.processorVersion = CaptureUnderstandingEngine.version
            job.sourceVersions = state.captures[i].understanding?.sourceVersions ?? [:]
            state.understandingJobs.append(job)
        }
        for i in 610..<1_410 {
            var job = CaptureUnderstandingJob(captureID: state.captures[i].id, now: state.captures[i].createdAt)
            job.state = .failed
            job.attempts = 3
            job.lastFailureCode = "service_error"
            job.lastFailureReason = "合成历史失败"
            state.understandingJobs.append(job)
        }
        for i in 0..<3 {
            let job = CaptureUnderstandingJob(captureID: state.captures[i].id, now: anchor)
            state.understandingJobs.append(job)
        }

        state.memoryKnowledge = MemoryKnowledgeEngine().reconcile(state, force: true, now: anchor)

        for w in 0..<24 {
            let end = anchor.addingTimeInterval(Double(-w * 3 * 86_400))
            let period = ReviewPeriod.make(.recentSeven, at: end)
            if let report = try? await WeeklyReviewEngine().generate(in: state, period: period, template: ReviewTemplate(kind: .work), now: end) {
                state.weeklyReports.append(report)
            }
        }

        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL, options: .atomic)

        let store = try verificationStore(storage: storage, deferMaintenance: false)
        try await store.updateLLMConfiguration(LLMConfiguration(provider: .openAICompatible, apiKey: "verification-placeholder"))
        // Ensure a valid SQLite mirror exists in Recovery/ just like a long-running app
        try expect(!ArchiveReliability.backups(storage).isEmpty, "测试初始化后应存在有效 Recovery SQLite 镜像")

        let loadedState = await store.snapshot()
        let clock = ContinuousClock()

        // 1. Measure unchanged MemoryKnowledgeEngine.reconcile (5x)
        let tReconcile = clock.now
        for _ in 0..<5 {
            let reconciled = MemoryKnowledgeEngine().reconcile(loadedState, now: anchor)
            try expect(reconciled.claims.count == loadedState.memoryKnowledge.claims.count, "reconcile 结果不一致")
        }
        let reconcile5Ms = ms(tReconcile.duration(to: clock.now))

        // 2. Measure 30s periodic idle enqueueCaptureUnderstanding when 0 new captures exist (5x)
        // Mark captures 3..<10 older than enabledSince so enqueue finds 0 new captures
        var tunedSettings = loadedState.understandingSettings
        tunedSettings.enabledSince = anchor.addingTimeInterval(-400) // captures 0,1,2 are within 400s and already queued
        try await store.updateCaptureUnderstandingSettings(tunedSettings)

        let tEnqueue = clock.now
        for _ in 0..<5 {
            let added = try await store.enqueueCaptureUnderstanding(now: anchor)
            try expect(added == 0, "无新记录时不应重复入队")
        }
        let enqueue5Ms = ms(tEnqueue.duration(to: clock.now))

        // 3. Measure full background understanding page cycle (claim + processPage + finish) with active SQLite mirror:
        //    First cycle warms cold post-open caches; second cycle measures steady-state multi-day runtime cost.
        let stateReady = await store.snapshot()
        let fpBefore = currentPhysicalFootprintBytes()
        let config = stateReady.llmConfiguration
        let privacy = stateReady.privacy
        let tColdCycle = clock.now
        guard let claimedCold = try await store.claimCaptureUnderstanding(now: anchor.addingTimeInterval(1)) else {
            throw Failure(message: "未能领取首条后台理解任务")
        }
        let coldOutcome = try await store.processCaptureUnderstandingPage(
            claimedCold,
            responder: StubResponder(),
            configuration: config,
            privacy: privacy
        )
        try expect(coldOutcome == .saved, "首条后台理解单页保存结果异常")
        let coldCycleMs = ms(tColdCycle.duration(to: clock.now))

        let tSteadyCycle = clock.now
        guard let claimedSteady = try await store.claimCaptureUnderstanding(now: anchor.addingTimeInterval(2)) else {
            throw Failure(message: "未能领取第二条稳态后台理解任务")
        }
        let steadyOutcome = try await store.processCaptureUnderstandingPage(
            claimedSteady,
            responder: StubResponder(),
            configuration: config,
            privacy: privacy
        )
        try expect(steadyOutcome == .saved, "稳态后台理解单页保存结果异常")
        let steadyCycleMs = ms(tSteadyCycle.duration(to: clock.now))

        // 4. Measure claim + fail cycle (simulating transient provider error every 30s)
        let tFailCycle = clock.now
        guard let claimedFail = try await store.claimCaptureUnderstanding(now: anchor.addingTimeInterval(3)) else {
            throw Failure(message: "未能领取第三条后台理解任务")
        }
        try await store.failCaptureUnderstanding(claimedFail, changed: false, error: LLMError.serviceError("503"), now: anchor.addingTimeInterval(3))
        let failCycleMs = ms(tFailCycle.duration(to: clock.now))
        let fpAfter = currentPhysicalFootprintBytes()
        let fpDeltaMB = fpAfter > fpBefore ? Double(fpAfter - fpBefore) / (1024.0 * 1024.0) : 0.0

        print(String(
            format: "PERF-AUDIT: CaptureRecord.stride=%d B | reconcile(5x)=%.1f ms | idleEnqueue(5x)=%.1f ms | coldClaim+save=%.1f ms | steadyClaim+save=%.1f ms | claim+fail=%.1f ms | footprint=%.1f MB (+%.1f MB)",
            captureStride, reconcile5Ms, enqueue5Ms, coldCycleMs, steadyCycleMs, failCycleMs,
            Double(fpAfter) / (1024.0 * 1024.0), fpDeltaMB
        ))

        // Strict target budgets that catch O(N) full-archive JSON/SHA256/backup-read churn
        try expect(captureStride <= 256, "CaptureRecord 值类型内联体积过大 (\(captureStride) B > 256 B)，会导致字典桶与拷贝碎片暴涨")
        try expect(reconcile5Ms < 35.0, "未变更归档 5 次 MemoryKnowledgeEngine.reconcile 耗时过长：\(String(format: "%.1f", reconcile5Ms)) ms")
        try expect(enqueue5Ms < 25.0, "空闲轮询 5 次 enqueueCaptureUnderstanding 耗时过长：\(String(format: "%.1f", enqueue5Ms)) ms")
        try expect(coldCycleMs < 500.0, "冷启动首条后台理解 claim+save 耗时过长：\(String(format: "%.1f", coldCycleMs)) ms")
        try expect(steadyCycleMs < 120.0, "稳态后台理解 claim+save 持久化耗时过长：\(String(format: "%.1f", steadyCycleMs)) ms")
        try expect(failCycleMs < 80.0, "单次后台理解 claim+fail 持久化耗时过长：\(String(format: "%.1f", failCycleMs)) ms")
    }
}
