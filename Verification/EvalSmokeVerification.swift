import Foundation
import RecallEvalCore
import RecallKit

enum EvalSmokeVerification {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw Failure(errorDescription: "EvalSmokeVerification: \(message)")
        }
    }

    static func run() async throws {
        // 1. Verify loopback guard refuses any non-loopback host for --live-local
        do {
            _ = try LoopbackLocalEvalAdapter.makeResponder(baseURLString: "https://api.example.com/v1", model: "remote")
            throw Failure(errorDescription: "EvalSmokeVerification: --live-local 不得允许非回环外部主机")
        } catch is LoopbackLocalEvalError {
            // expected
        }

        // 2. Run deterministic offline quality suites (fast smoke storage count = 50)
        let output = try await RecallEvalRunner.runAll(
            mode: "deterministic-offline",
            storageRecordCount: 50,
            skipStorage: false
        )
        let b = output.baseline

        // 3. Enforce hard safety & quality floor gates
        try expect(b.retrieval.excludedLeakageRate == 0.0 && b.retrieval.holdoutExcludedLeakageRate == 0.0,
                   "隐私隔离硬门禁失败：overallLeak=\(b.retrieval.excludedLeakageRate) holdoutLeak=\(b.retrieval.holdoutExcludedLeakageRate)")
        try expect(b.grounding.hallucinationRejectionRate >= 0.85 && b.grounding.holdoutHallucinationRejectionRate >= 0.85,
                   "幻觉拦截率低于硬门禁：overall=\(b.grounding.hallucinationRejectionRate) holdout=\(b.grounding.holdoutHallucinationRejectionRate)")
        try expect(b.cognition.noiseSignalCount == 0 && b.cognition.holdoutNoiseSignalCount == 0,
                   "认知信号噪声计数必须为 0：overall=\(b.cognition.noiseSignalCount) holdout=\(b.cognition.holdoutNoiseSignalCount)")
        try expect(b.storage.firstSyncIndexRowsWritten == 0,
                   "冷启动首次索引同步写入行数必须为 0，实际 \(b.storage.firstSyncIndexRowsWritten)")

        // 4. Verify baseline self-comparison passes and detects simulated holdout regression
        let selfCmp = EvalComparisonResult.compare(current: b, baseline: b)
        try expect(selfCmp.passed, "基线自对比必须通过")

        if let firstHoldoutKey = b.holdoutPerQuery.keys.sorted().first(where: { b.holdoutPerQuery[$0]?.hitAt5 == true }) {
            var regressed = b
            regressed.holdoutPerQuery[firstHoldoutKey] = PerQueryEvalOutcome(hitAt3: false, hitAt5: false, hitAt8: false, rank: nil)
            let regCmp = EvalComparisonResult.compare(current: regressed, baseline: b)
            try expect(!regCmp.passed && !regCmp.regressedHoldoutQueries.isEmpty,
                       "保留集单条查询退化必须被逐条门禁阻断")
        }

        print(String(
            format: "PASS: EvalSmokeVerification (Leak=0.000, HallucReject=%.3f, SpeakerF1=%.3f, CogNoise=%d, ColdSyncRows=%d)",
            b.grounding.hallucinationRejectionRate,
            b.attribution.speakerAttributionF1,
            b.cognition.noiseSignalCount,
            b.storage.firstSyncIndexRowsWritten
        ))
    }
}
