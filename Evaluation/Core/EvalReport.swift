import Foundation

public enum EvalReport {
    public static func encode(_ baseline: EvalBaseline) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(baseline)
    }

    public static func write(_ baseline: EvalBaseline, to url: URL) throws {
        let data = try encode(baseline)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> EvalBaseline {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(EvalBaseline.self, from: data)
    }

    public static func formatTerminalReport(
        _ baseline: EvalBaseline,
        comparison: EvalComparisonResult? = nil,
        holdoutFailedIDs: [String] = []
    ) -> String {
        var lines: [String] = []
        lines.append("=== RecallEval Report (\(baseline.corpusVersion) | \(baseline.mode)) ===")
        lines.append("")
        lines.append("[1] Retrieval")
        lines.append(String(format: "  Overall   Recall@5=%.4f  MRR@10=%.4f  nDCG@5=%.4f  Leakage=%.4f",
                            baseline.retrieval.overallRecallAt5,
                            baseline.retrieval.overallMRRAt10,
                            baseline.retrieval.overallNDCGAt5,
                            baseline.retrieval.excludedLeakageRate))
        lines.append(String(format: "  Holdout   Recall@5=%.4f  Leakage=%.4f",
                            baseline.retrieval.holdoutRecallAt5,
                            baseline.retrieval.holdoutExcludedLeakageRate))
        for slice in baseline.retrieval.slices.keys.sorted() {
            guard let m = baseline.retrieval.slices[slice] else { continue }
            var parts: [String] = []
            if let v = m.recallAt3 { parts.append(String(format: "R@3=%.4f", v)) }
            if let v = m.recallAt5 { parts.append(String(format: "R@5=%.4f", v)) }
            if let v = m.recallAt8 { parts.append(String(format: "R@8=%.4f", v)) }
            if let v = m.mrrAt10 { parts.append(String(format: "MRR@10=%.4f", v)) }
            if let v = m.ndcgAt5 { parts.append(String(format: "nDCG@5=%.4f", v)) }
            if let v = m.dateCoverageRate { parts.append(String(format: "DateCov=%.4f", v)) }
            if let v = m.excludedLeakageRate { parts.append(String(format: "Leak=%.4f", v)) }
            lines.append("  \(slice.padding(toLength: 24, withPad: " ", startingAt: 0)) \(parts.joined(separator: "  "))")
        }

        lines.append("")
        lines.append("[2] Attribution & Multi-Topic Split")
        lines.append(String(format: "  Overall   SpeakerF1=%.4f  UserActionPrec=%.4f  FalseTodoRate=%.4f  MultiTopicF1=%.4f",
                            baseline.attribution.speakerAttributionF1,
                            baseline.attribution.userActionPrecision,
                            baseline.attribution.falseTodoRate,
                            baseline.attribution.multiTopicSplitF1))
        lines.append(String(format: "  Holdout   SpeakerF1=%.4f  FalseTodoRate=%.4f",
                            baseline.attribution.holdoutSpeakerF1,
                            baseline.attribution.holdoutFalseTodoRate))

        lines.append("")
        lines.append("[3] Grounding & Citations")
        lines.append(String(format: "  Overall   HallucReject=%.4f  SupportedRetain=%.4f  CitePrec=%.4f  CiteRec=%.4f",
                            baseline.grounding.hallucinationRejectionRate,
                            baseline.grounding.supportedSentenceRetentionRate,
                            baseline.grounding.citationPrecision,
                            baseline.grounding.citationRecall))
        lines.append(String(format: "  Holdout   HallucReject=%.4f",
                            baseline.grounding.holdoutHallucinationRejectionRate))

        lines.append("")
        lines.append("[4] Cognition Signals")
        lines.append(String(format: "  Overall   SignalPrec=%.4f  NoiseCount=%d",
                            baseline.cognition.signalPrecision,
                            baseline.cognition.noiseSignalCount))
        lines.append(String(format: "  Holdout   SignalPrec=%.4f  NoiseCount=%d",
                            baseline.cognition.holdoutSignalPrecision,
                            baseline.cognition.holdoutNoiseSignalCount))

        lines.append("")
        lines.append("[5] Storage Performance (\(baseline.storage.recordCount) synthetic records)")
        lines.append(String(format: "  addCapture      bytesWritten=%lld B (%.2f KB)  time=%.2f ms",
                            baseline.storage.addCaptureBytesWritten,
                            Double(baseline.storage.addCaptureBytesWritten) / 1024.0,
                            baseline.storage.addCaptureMillis))
        lines.append(String(format: "  coldStart       decode=%.2f ms  phys_footprint=%.2f MB  firstSyncIndexRows=%d",
                            baseline.storage.coldStartDecodeMillis,
                            baseline.storage.coldStartFootprintMB,
                            baseline.storage.firstSyncIndexRowsWritten))
        lines.append(String(format: "  MCP first read  afterChange=%.2f ms",
                            baseline.storage.mcpFirstRequestAfterChangeMillis))

        if !holdoutFailedIDs.isEmpty {
            lines.append("")
            lines.append("Holdout Missed Sample IDs (aggregates only, no text shown): \(holdoutFailedIDs.sorted().joined(separator: ", "))")
        }

        if let comparison {
            lines.append("")
            lines.append("[Gate Comparison] \(comparison.passed ? "PASS" : "FAIL")")
            if !comparison.hardGateFailures.isEmpty {
                lines.append("  Hard Gate Failures:")
                for item in comparison.hardGateFailures {
                    lines.append("    - \(item)")
                }
            }
            if !comparison.regressedHoldoutQueries.isEmpty {
                lines.append("  Regressed Holdout Queries:")
                for item in comparison.regressedHoldoutQueries {
                    lines.append("    - \(item)")
                }
            }
            if !comparison.improvedQueries.isEmpty {
                lines.append("  Improvements (run --write-baseline to update):")
                for item in comparison.improvedQueries.prefix(20) {
                    lines.append("    + \(item)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
