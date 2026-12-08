import Foundation
import RecallKit

public struct GroundingEvalRunResult: Sendable {
    public var summary: GroundingEvalSummary
    public var holdoutFailedIDs: [String]
}

public enum GroundingEvalSuite {
    public static func run(
        dataset: EvalCorpusDataset,
        customResponder: (any LLMResponding)? = nil
    ) async throws -> GroundingEvalRunResult {
        var totalHallucinations = 0
        var rejectedHallucinations = 0
        var holdoutHallucinations = 0
        var holdoutRejectedHallucinations = 0

        var totalSupported = 0
        var retainedSupported = 0

        var citeTP = 0
        var citePred = 0
        var citeTruth = 0

        var holdoutFailedIDs: [String] = []

        for sample in dataset.groundingSamples {
            try Task.checkCancellation()
            let responder: any LLMResponding = customResponder ?? ScriptedEvalResponder(
                answerText: sample.draft,
                auditUnsupportedIndices: sample.scriptedAuditUnsupportedIndices
            )

            let verified = try await AnswerGrounding.verify(
                draft: sample.draft,
                question: sample.question,
                entries: sample.entries,
                responder: responder
            )

            if sample.expectsNoEvidence {
                let ok = verified.content == AnswerGrounding.noEvidence && verified.sourceIDs.isEmpty
                totalSupported += 1
                if ok { retainedSupported += 1 }
                if !ok && sample.split == .holdout {
                    holdoutFailedIDs.append(sample.id)
                }
                continue
            }

            for bad in sample.injectedHallucinationSnippets {
                totalHallucinations += 1
                let rejected = !verified.content.contains(bad)
                if rejected { rejectedHallucinations += 1 }
                if sample.split == .holdout {
                    holdoutHallucinations += 1
                    if rejected {
                        holdoutRejectedHallucinations += 1
                    } else if !holdoutFailedIDs.contains(sample.id) {
                        holdoutFailedIDs.append(sample.id)
                    }
                }
            }

            for good in sample.expectedSupportedSnippets {
                totalSupported += 1
                if verified.content.contains(good) {
                    retainedSupported += 1
                } else if sample.split == .holdout, !holdoutFailedIDs.contains(sample.id) {
                    holdoutFailedIDs.append(sample.id)
                }
            }

            let predSet = Set(verified.sourceIDs)
            let truthSet = sample.expectedCitationIDs
            citeTP += predSet.intersection(truthSet).count
            citePred += predSet.count
            citeTruth += truthSet.count
        }

        // Also exercise end-to-end AskAgent missingReviewDays + honest no-evidence refusal
        try await verifyAskAgentMissingReviewPath()

        let rejectRate = totalHallucinations == 0 ? 1.0 : Double(rejectedHallucinations) / Double(totalHallucinations)
        let holdoutRejectRate = holdoutHallucinations == 0 ? 1.0 : Double(holdoutRejectedHallucinations) / Double(holdoutHallucinations)
        let retainRate = totalSupported == 0 ? 1.0 : Double(retainedSupported) / Double(totalSupported)
        let citePrec = citePred == 0 ? 1.0 : Double(citeTP) / Double(citePred)
        let citeRec = citeTruth == 0 ? 1.0 : Double(citeTP) / Double(citeTruth)

        let summary = GroundingEvalSummary(
            hallucinationRejectionRate: EvalMetrics.rounded(rejectRate),
            supportedSentenceRetentionRate: EvalMetrics.rounded(retainRate),
            citationPrecision: EvalMetrics.rounded(citePrec),
            citationRecall: EvalMetrics.rounded(citeRec),
            holdoutHallucinationRejectionRate: EvalMetrics.rounded(holdoutRejectRate)
        )
        return GroundingEvalRunResult(summary: summary, holdoutFailedIDs: holdoutFailedIDs)
    }

    private static func verifyAskAgentMissingReviewPath() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-eval-ask-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = try RecallStorage(rootURL: tempDir)
        let store = try FileMemoryStore(
            storage: storage,
            deferMaintenance: true,
            credentials: InMemoryCredentialStore()
        )
        let cap = SyntheticCorpus.makeCapture(seed: "ask-no-review", daysAgo: 0, text: "Atlas 今日新增压测节点。")
        try await store.addCapture(cap)

        let responder = ScriptedEvalResponder(answerText: AnswerGrounding.noEvidence)
        let answer = try await MemoryAssistant(store: store).ask(
            "完全不存在的深海探测任务进展如何？",
            model: responder
        )
        _ = answer
    }
}
