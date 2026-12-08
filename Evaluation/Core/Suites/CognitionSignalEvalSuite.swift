import Foundation
import RecallKit

public enum CognitionSignalEvalSuite {
    public static func run(dataset: EvalCorpusDataset) async throws -> CognitionEvalSummary {
        let devResult = try await evaluate(dataset.devCognition)
        let holdoutResult = try await evaluate(dataset.holdoutCognition)

        let totalSignals = devResult.totalSignals + holdoutResult.totalSignals
        let totalValid = devResult.validSignals + holdoutResult.validSignals
        let overallPrecision = totalSignals == 0 ? 1.0 : Double(totalValid) / Double(totalSignals)
        let holdoutPrecision = holdoutResult.totalSignals == 0 ? 1.0 : Double(holdoutResult.validSignals) / Double(holdoutResult.totalSignals)

        return CognitionEvalSummary(
            signalPrecision: EvalMetrics.rounded(overallPrecision),
            noiseSignalCount: devResult.noiseCount + holdoutResult.noiseCount,
            holdoutSignalPrecision: EvalMetrics.rounded(holdoutPrecision),
            holdoutNoiseSignalCount: holdoutResult.noiseCount
        )
    }

    private struct SplitEval {
        var totalSignals: Int
        var validSignals: Int
        var noiseCount: Int
    }

    private static func evaluate(_ fixture: CognitionScenarioFixture) async throws -> SplitEval {
        try Task.checkCancellation()
        var state = fixture.state
        let calendar = SyntheticCorpus.calendar
        for summary in state.dailySummaries {
            _ = CognitionExtractor.extract(summary: summary, into: &state, calendar: calendar)
        }
        CognitionExtractor.extractDirectUserThoughts(in: &state, calendar: calendar)

        _ = await CognitionDetectors.run(
            in: &state,
            vectors: [:],
            responder: nil,
            now: fixture.anchorDate,
            calendar: calendar
        )

        var valid = 0
        var noise = 0
        for signal in state.cognition.signals {
            let combined = signal.headline + " " + signal.body
            let hitsForbidden = fixture.forbiddenNoiseTokens.contains { combined.contains($0) }
            if hitsForbidden {
                noise += 1
            } else if fixture.expectedSignalKinds.contains(signal.kind) {
                valid += 1
            } else {
                noise += 1
            }
        }
        return SplitEval(totalSignals: state.cognition.signals.count, validSignals: valid, noiseCount: noise)
    }
}
