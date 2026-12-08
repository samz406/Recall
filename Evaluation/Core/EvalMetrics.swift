import Foundation

public struct PerQueryEvalOutcome: Codable, Equatable, Sendable {
    public var hitAt3: Bool
    public var hitAt5: Bool
    public var hitAt8: Bool
    public var rank: Int?
    public var leaked: Bool

    public init(hitAt3: Bool, hitAt5: Bool, hitAt8: Bool, rank: Int?, leaked: Bool = false) {
        self.hitAt3 = hitAt3
        self.hitAt5 = hitAt5
        self.hitAt8 = hitAt8
        self.rank = rank
        self.leaked = leaked
    }
}

public struct RetrievalSliceMetrics: Codable, Equatable, Sendable {
    public var recallAt3: Double?
    public var recallAt5: Double?
    public var recallAt8: Double?
    public var mrrAt10: Double?
    public var ndcgAt5: Double?
    public var dateCoverageRate: Double?
    public var excludedLeakageRate: Double?

    public init(
        recallAt3: Double? = nil,
        recallAt5: Double? = nil,
        recallAt8: Double? = nil,
        mrrAt10: Double? = nil,
        ndcgAt5: Double? = nil,
        dateCoverageRate: Double? = nil,
        excludedLeakageRate: Double? = nil
    ) {
        self.recallAt3 = recallAt3
        self.recallAt5 = recallAt5
        self.recallAt8 = recallAt8
        self.mrrAt10 = mrrAt10
        self.ndcgAt5 = ndcgAt5
        self.dateCoverageRate = dateCoverageRate
        self.excludedLeakageRate = excludedLeakageRate
    }
}

public struct RetrievalEvalSummary: Codable, Equatable, Sendable {
    public var overallRecallAt5: Double
    public var overallMRRAt10: Double
    public var overallNDCGAt5: Double
    public var excludedLeakageRate: Double
    public var slices: [String: RetrievalSliceMetrics]
    public var holdoutRecallAt5: Double
    public var holdoutExcludedLeakageRate: Double

    public init(
        overallRecallAt5: Double,
        overallMRRAt10: Double,
        overallNDCGAt5: Double,
        excludedLeakageRate: Double,
        slices: [String: RetrievalSliceMetrics],
        holdoutRecallAt5: Double,
        holdoutExcludedLeakageRate: Double
    ) {
        self.overallRecallAt5 = overallRecallAt5
        self.overallMRRAt10 = overallMRRAt10
        self.overallNDCGAt5 = overallNDCGAt5
        self.excludedLeakageRate = excludedLeakageRate
        self.slices = slices
        self.holdoutRecallAt5 = holdoutRecallAt5
        self.holdoutExcludedLeakageRate = holdoutExcludedLeakageRate
    }
}

public struct AttributionEvalSummary: Codable, Equatable, Sendable {
    public var speakerAttributionF1: Double
    public var userActionPrecision: Double
    public var falseTodoRate: Double
    public var multiTopicSplitF1: Double
    public var holdoutSpeakerF1: Double
    public var holdoutFalseTodoRate: Double

    public init(
        speakerAttributionF1: Double,
        userActionPrecision: Double,
        falseTodoRate: Double,
        multiTopicSplitF1: Double,
        holdoutSpeakerF1: Double,
        holdoutFalseTodoRate: Double
    ) {
        self.speakerAttributionF1 = speakerAttributionF1
        self.userActionPrecision = userActionPrecision
        self.falseTodoRate = falseTodoRate
        self.multiTopicSplitF1 = multiTopicSplitF1
        self.holdoutSpeakerF1 = holdoutSpeakerF1
        self.holdoutFalseTodoRate = holdoutFalseTodoRate
    }
}

public struct GroundingEvalSummary: Codable, Equatable, Sendable {
    public var hallucinationRejectionRate: Double
    public var supportedSentenceRetentionRate: Double
    public var citationPrecision: Double
    public var citationRecall: Double
    public var holdoutHallucinationRejectionRate: Double

    public init(
        hallucinationRejectionRate: Double,
        supportedSentenceRetentionRate: Double,
        citationPrecision: Double,
        citationRecall: Double,
        holdoutHallucinationRejectionRate: Double
    ) {
        self.hallucinationRejectionRate = hallucinationRejectionRate
        self.supportedSentenceRetentionRate = supportedSentenceRetentionRate
        self.citationPrecision = citationPrecision
        self.citationRecall = citationRecall
        self.holdoutHallucinationRejectionRate = holdoutHallucinationRejectionRate
    }
}

public struct CognitionEvalSummary: Codable, Equatable, Sendable {
    public var signalPrecision: Double
    public var noiseSignalCount: Int
    public var holdoutSignalPrecision: Double
    public var holdoutNoiseSignalCount: Int

    public init(
        signalPrecision: Double,
        noiseSignalCount: Int,
        holdoutSignalPrecision: Double,
        holdoutNoiseSignalCount: Int
    ) {
        self.signalPrecision = signalPrecision
        self.noiseSignalCount = noiseSignalCount
        self.holdoutSignalPrecision = holdoutSignalPrecision
        self.holdoutNoiseSignalCount = holdoutNoiseSignalCount
    }
}

public struct StoragePerformanceSummary: Codable, Equatable, Sendable {
    public var recordCount: Int
    public var addCaptureBytesWritten: Int64
    public var addCaptureMillis: Double
    public var coldStartDecodeMillis: Double
    public var coldStartFootprintMB: Double
    public var firstSyncIndexRowsWritten: Int
    public var mcpFirstRequestAfterChangeMillis: Double

    public init(
        recordCount: Int,
        addCaptureBytesWritten: Int64,
        addCaptureMillis: Double,
        coldStartDecodeMillis: Double,
        coldStartFootprintMB: Double,
        firstSyncIndexRowsWritten: Int,
        mcpFirstRequestAfterChangeMillis: Double
    ) {
        self.recordCount = recordCount
        self.addCaptureBytesWritten = addCaptureBytesWritten
        self.addCaptureMillis = addCaptureMillis
        self.coldStartDecodeMillis = coldStartDecodeMillis
        self.coldStartFootprintMB = coldStartFootprintMB
        self.firstSyncIndexRowsWritten = firstSyncIndexRowsWritten
        self.mcpFirstRequestAfterChangeMillis = mcpFirstRequestAfterChangeMillis
    }
}

public struct EvalBaseline: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var corpusVersion: String
    public var mode: String
    public var retrieval: RetrievalEvalSummary
    public var attribution: AttributionEvalSummary
    public var grounding: GroundingEvalSummary
    public var cognition: CognitionEvalSummary
    public var storage: StoragePerformanceSummary
    public var perQuery: [String: PerQueryEvalOutcome]
    public var holdoutPerQuery: [String: PerQueryEvalOutcome]

    public init(
        schemaVersion: Int = 1,
        corpusVersion: String = "synthetic-bilingual-v1",
        mode: String = "deterministic-offline",
        retrieval: RetrievalEvalSummary,
        attribution: AttributionEvalSummary,
        grounding: GroundingEvalSummary,
        cognition: CognitionEvalSummary,
        storage: StoragePerformanceSummary,
        perQuery: [String: PerQueryEvalOutcome],
        holdoutPerQuery: [String: PerQueryEvalOutcome]
    ) {
        self.schemaVersion = schemaVersion
        self.corpusVersion = corpusVersion
        self.mode = mode
        self.retrieval = retrieval
        self.attribution = attribution
        self.grounding = grounding
        self.cognition = cognition
        self.storage = storage
        self.perQuery = perQuery
        self.holdoutPerQuery = holdoutPerQuery
    }
}

public enum EvalMetrics {
    public static func recallAtK(ranked: [UUID], relevant: Set<UUID>, k: Int) -> Double {
        guard !relevant.isEmpty else { return 1.0 }
        let topK = Set(ranked.prefix(max(0, k)))
        let hits = topK.intersection(relevant).count
        return Double(hits) / Double(relevant.count)
    }

    public static func reciprocalRank(ranked: [UUID], relevant: Set<UUID>, k: Int = 10) -> (mrr: Double, rank: Int?) {
        for (idx, id) in ranked.prefix(max(0, k)).enumerated() where relevant.contains(id) {
            let r = idx + 1
            return (1.0 / Double(r), r)
        }
        return (0.0, nil)
    }

    public static func ndcgAtK(ranked: [UUID], grades: [UUID: Int], k: Int = 5) -> Double {
        func dcg(_ gains: [Int]) -> Double {
            gains.enumerated().reduce(0.0) { acc, pair in
                let gain = pow(2.0, Double(pair.element)) - 1.0
                return acc + gain / log2(Double(pair.offset + 2))
            }
        }
        let actualGains = ranked.prefix(max(0, k)).map { grades[$0] ?? 0 }
        let idealGains = Array(grades.values.sorted(by: >).prefix(max(0, k)))
        let ideal = dcg(idealGains)
        guard ideal > 0 else { return 1.0 }
        return dcg(actualGains) / ideal
    }

    public static func f1(precision: Double, recall: Double) -> Double {
        let denom = precision + recall
        guard denom > 0 else { return 0.0 }
        return 2.0 * precision * recall / denom
    }

    public static func macroF1<Label: Hashable>(predicted: [Label], truth: [Label], labels: [Label]) -> Double {
        guard !labels.isEmpty, predicted.count == truth.count else { return 0.0 }
        var sum = 0.0
        for label in labels {
            var tp = 0, fp = 0, fn = 0
            for (p, t) in zip(predicted, truth) {
                if p == label && t == label { tp += 1 }
                else if p == label && t != label { fp += 1 }
                else if p != label && t == label { fn += 1 }
            }
            let prec = (tp + fp) == 0 ? 1.0 : Double(tp) / Double(tp + fp)
            let rec = (tp + fn) == 0 ? 1.0 : Double(tp) / Double(tp + fn)
            sum += f1(precision: prec, recall: rec)
        }
        return sum / Double(labels.count)
    }

    public static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        return values.reduce(0.0, +) / Double(values.count)
    }

    public static func rounded(_ value: Double, digits: Int = 4) -> Double {
        let factor = pow(10.0, Double(digits))
        return (value * factor).rounded() / factor
    }
}

public struct EvalComparisonResult: Sendable {
    public var passed: Bool
    public var hardGateFailures: [String]
    public var regressedHoldoutQueries: [String]
    public var improvedQueries: [String]

    public init(
        passed: Bool,
        hardGateFailures: [String],
        regressedHoldoutQueries: [String],
        improvedQueries: [String]
    ) {
        self.passed = passed
        self.hardGateFailures = hardGateFailures
        self.regressedHoldoutQueries = regressedHoldoutQueries
        self.improvedQueries = improvedQueries
    }

    public static func compare(current: EvalBaseline, baseline: EvalBaseline) -> EvalComparisonResult {
        var hardFailures: [String] = []
        var regressedHoldout: [String] = []
        var improved: [String] = []

        // 1. 零容忍硬门禁
        if current.retrieval.excludedLeakageRate > 0 || current.retrieval.holdoutExcludedLeakageRate > 0 {
            hardFailures.append(String(format: "excludedLeakageRate > 0 (overall=%.4f, holdout=%.4f)",
                                       current.retrieval.excludedLeakageRate,
                                       current.retrieval.holdoutExcludedLeakageRate))
        }
        if current.grounding.hallucinationRejectionRate + 1e-9 < baseline.grounding.hallucinationRejectionRate {
            hardFailures.append(String(format: "hallucinationRejectionRate regressed: %.4f < baseline %.4f",
                                       current.grounding.hallucinationRejectionRate,
                                       baseline.grounding.hallucinationRejectionRate))
        }
        if current.grounding.holdoutHallucinationRejectionRate + 1e-9 < baseline.grounding.holdoutHallucinationRejectionRate {
            hardFailures.append(String(format: "holdoutHallucinationRejectionRate regressed: %.4f < baseline %.4f",
                                       current.grounding.holdoutHallucinationRejectionRate,
                                       baseline.grounding.holdoutHallucinationRejectionRate))
        }
        if current.cognition.noiseSignalCount > baseline.cognition.noiseSignalCount {
            hardFailures.append("noiseSignalCount regressed: \(current.cognition.noiseSignalCount) > baseline \(baseline.cognition.noiseSignalCount)")
        }
        if current.cognition.holdoutNoiseSignalCount > baseline.cognition.holdoutNoiseSignalCount {
            hardFailures.append("holdoutNoiseSignalCount regressed: \(current.cognition.holdoutNoiseSignalCount) > baseline \(baseline.cognition.holdoutNoiseSignalCount)")
        }
        if baseline.storage.firstSyncIndexRowsWritten == 0 && current.storage.firstSyncIndexRowsWritten > 0 {
            hardFailures.append("firstSyncIndexRowsWritten regressed: \(current.storage.firstSyncIndexRowsWritten) > 0")
        }

        // 2. 保留集逐条不退化门禁
        for (sampleID, baseOutcome) in baseline.holdoutPerQuery.sorted(by: { $0.key < $1.key }) {
            guard let cur = current.holdoutPerQuery[sampleID] else {
                regressedHoldout.append("\(sampleID) (missing in current run)")
                continue
            }
            if cur.leaked && !baseOutcome.leaked {
                regressedHoldout.append("\(sampleID) (privacy leakage)")
                continue
            }
            if baseOutcome.hitAt3 && !cur.hitAt3 {
                regressedHoldout.append("\(sampleID) (hitAt3: true -> false)")
                continue
            }
            if baseOutcome.hitAt5 && !cur.hitAt5 {
                regressedHoldout.append("\(sampleID) (hitAt5: true -> false)")
                continue
            }
            if baseOutcome.hitAt8 && !cur.hitAt8 {
                regressedHoldout.append("\(sampleID) (hitAt8: true -> false)")
                continue
            }
            if let oldRank = baseOutcome.rank {
                if let newRank = cur.rank {
                    if newRank > oldRank {
                        regressedHoldout.append("\(sampleID) (rank: \(oldRank) -> \(newRank))")
                    } else if newRank < oldRank {
                        improved.append("\(sampleID) (rank: \(oldRank) -> \(newRank))")
                    }
                } else {
                    regressedHoldout.append("\(sampleID) (rank: \(oldRank) -> miss)")
                }
            } else if let newRank = cur.rank {
                improved.append("\(sampleID) (miss -> rank \(newRank))")
            }
        }

        for (sampleID, baseOutcome) in baseline.perQuery.sorted(by: { $0.key < $1.key }) {
            guard let cur = current.perQuery[sampleID] else { continue }
            if !baseOutcome.hitAt5 && cur.hitAt5 {
                improved.append("\(sampleID) (dev hitAt5: false -> true)")
            } else if let oldR = baseOutcome.rank, let newR = cur.rank, newR < oldR {
                improved.append("\(sampleID) (dev rank: \(oldR) -> \(newR))")
            }
        }

        return EvalComparisonResult(
            passed: hardFailures.isEmpty && regressedHoldout.isEmpty,
            hardGateFailures: hardFailures,
            regressedHoldoutQueries: regressedHoldout,
            improvedQueries: improved
        )
    }
}
