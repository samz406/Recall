import Foundation
import RecallKit

public struct EvalRunOutput: Sendable {
    public var baseline: EvalBaseline
    public var holdoutFailedIDs: [String]
}

public enum RecallEvalRunner {
    public static func runAll(
        mode: String = "deterministic-offline",
        storageRecordCount: Int = 10_000,
        skipStorage: Bool = false,
        customGroundingResponder: (any LLMResponding)? = nil
    ) async throws -> EvalRunOutput {
        let dataset = SyntheticCorpus.buildFullDataset()

        let retrieval = try RetrievalEvalSuite.run(dataset: dataset)
        let attribution = try AttributionEvalSuite.run(dataset: dataset)
        let grounding = try await GroundingEvalSuite.run(dataset: dataset, customResponder: customGroundingResponder)
        let cognition = try await CognitionSignalEvalSuite.run(dataset: dataset)

        let storage: StoragePerformanceSummary
        if skipStorage {
            storage = StoragePerformanceSummary(
                recordCount: 0,
                addCaptureBytesWritten: 0,
                addCaptureMillis: 0,
                coldStartDecodeMillis: 0,
                coldStartFootprintMB: 0,
                firstSyncIndexRowsWritten: 0,
                mcpFirstRequestAfterChangeMillis: 0
            )
        } else {
            storage = try await StoragePerformanceSuite.run(recordCount: storageRecordCount)
        }

        let baseline = EvalBaseline(
            schemaVersion: 1,
            corpusVersion: "synthetic-bilingual-v1",
            mode: mode,
            retrieval: retrieval.summary,
            attribution: attribution.summary,
            grounding: grounding.summary,
            cognition: cognition,
            storage: storage,
            perQuery: retrieval.devPerQuery,
            holdoutPerQuery: retrieval.holdoutPerQuery
        )

        let failedIDs = Array(Set(retrieval.holdoutFailedIDs + attribution.holdoutFailedIDs + grounding.holdoutFailedIDs)).sorted()
        return EvalRunOutput(baseline: baseline, holdoutFailedIDs: failedIDs)
    }
}
