import Foundation
import RecallKit

public struct RetrievalEvalRunResult: Sendable {
    public var summary: RetrievalEvalSummary
    public var devPerQuery: [String: PerQueryEvalOutcome]
    public var holdoutPerQuery: [String: PerQueryEvalOutcome]
    public var holdoutFailedIDs: [String]
}

public enum RetrievalEvalSuite {
    public static func run(dataset: EvalCorpusDataset) throws -> RetrievalEvalRunResult {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-eval-retrieval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexURL = tempDir.appendingPathComponent("eval-intelligence.sqlite")
        let index = try SQLiteIntelligenceIndex(databaseURL: indexURL)
        defer { index.close() }
        try index.synchronize(with: dataset.state)
        let textIndex = CaptureTextIndex(index: index)

        let matters = MatterMemoryEngine().files(in: dataset.state)
        let globalSearch = GlobalMemorySearch(state: dataset.state, matters: matters, now: dataset.anchorDate)
        let tools = MemoryReadTools(state: dataset.state, scope: .all, textIndex: textIndex, calendar: SyntheticCorpus.calendar)

        let allowedForChat: Set<UUID> = Set(
            EvidenceAccess.records(dataset.state)
                .filter { record in
                    let participates = dataset.state.rules.first(where: { $0.template == record.eventTemplate })?.participatesInChat ?? true
                    guard participates else { return false }
                    return !dataset.state.memorySuppressionRules.contains(where: {
                        $0.matches(text: record.searchableText, sourceBundleIdentifier: record.sourceBundleIdentifier)
                    })
                }
                .map(\.id)
        )

        var sliceRecall3: [RetrievalSlice: [Double]] = [:]
        var sliceRecall5: [RetrievalSlice: [Double]] = [:]
        var sliceRecall8: [RetrievalSlice: [Double]] = [:]
        var sliceMRR10: [RetrievalSlice: [Double]] = [:]
        var sliceNDCG5: [RetrievalSlice: [Double]] = [:]
        var sliceDateCov: [RetrievalSlice: [Double]] = [:]
        var sliceLeak: [RetrievalSlice: [Double]] = [:]

        var allRecall5: [Double] = []
        var allMRR10: [Double] = []
        var allNDCG5: [Double] = []
        var allLeak: [Double] = []

        var holdoutRecall5: [Double] = []
        var holdoutLeak: [Double] = []
        var holdoutFailedIDs: [String] = []

        var devPerQuery: [String: PerQueryEvalOutcome] = [:]
        var holdoutPerQuery: [String: PerQueryEvalOutcome] = [:]

        for queryCase in dataset.retrievalQueries {
            try Task.checkCancellation()

            // Path 1: SQLiteIntelligenceIndex FTS + CaptureTextIndex (filtered through allowed privacy/chat access)
            let baseTerms = QuestionTerms.topicTerms(queryCase.query)
            let expandedTerms = AboutMeLexicon.expandedSearchTerms(for: queryCase.query, baseTerms: baseTerms, in: dataset.state)
            let termHits = textIndex.ids(
                matching: expandedTerms.isEmpty ? [queryCase.query] : expandedTerms,
                start: queryCase.expectedStart,
                end: queryCase.expectedEnd,
                limit: 16
            ).filter { allowedForChat.contains($0) }
            let ftsHits = ((try? index.searchCaptureIDs(matching: queryCase.query, limit: 16)) ?? [])
                .filter { allowedForChat.contains($0) }

            // Path 2: GlobalMemorySearch
            let globalHits = globalSearch.search(
                queryCase.query,
                start: queryCase.expectedStart,
                end: queryCase.expectedEnd,
                limit: 16
            ).flatMap { hit -> [UUID] in
                Array(hit.sourceIDs)
            }

            // Path 3: MemoryReadTools.preliminary
            let prelimEntries = tools.preliminary(question: queryCase.query, limit: 8)
            let prelimIDs = prelimEntries.flatMap(\.sourceIDs)

            // Merge ranked candidate list preserving best signal order across all 3 paths
            var ranked: [UUID] = []
            var seen: Set<UUID> = []
            func appendUnique(_ ids: [UUID]) {
                for id in ids where seen.insert(id).inserted {
                    ranked.append(id)
                }
            }
            if queryCase.slice == .s5PrivacyIsolation {
                // For privacy isolation, check ALL paths strictly:
                // 1. Chat/AI retrieval paths (MemoryReadTools + chat-filtered index) must block ALL forbidden IDs
                //    (excluded bundles, notMine, inaccurate, participatesInChat==false, suppression rules, soft-deleted).
                let chatPathIDs = Set(prelimIDs).union(termHits).union(ftsHits)
                let leakedInChat = !chatPathIDs.isDisjoint(with: queryCase.forbiddenIDs)
                // 2. GlobalMemorySearch must NEVER return excluded-bundle or soft-deleted records in any category,
                //    and must NEVER return notMine/inaccurate records in any derived category (kind != "原始记录").
                let globalRawHits = globalSearch.search(
                    queryCase.query,
                    start: queryCase.expectedStart,
                    end: queryCase.expectedEnd,
                    limit: 16
                )
                let invalidCorrectionIDs = Set(
                    dataset.state.matterCorrections
                        .filter { $0.kind == .notMine || $0.kind == .inaccurate }
                        .flatMap(\.evidenceIDs)
                )
                let hardExcludedForGlobal = queryCase.forbiddenIDs.filter { id in
                    guard let cap = dataset.state.captures.first(where: { $0.id == id }) else { return true }
                    return dataset.state.privacy.excludedBundleIdentifiers.contains(cap.sourceBundleIdentifier ?? "")
                }
                let leakedHardGlobal = globalRawHits.contains { !Set($0.sourceIDs).isDisjoint(with: hardExcludedForGlobal) }
                let leakedDerivedGlobal = globalRawHits.contains { hit in
                    hit.kind != "原始记录" && !Set(hit.sourceIDs).isDisjoint(with: queryCase.forbiddenIDs.intersection(invalidCorrectionIDs))
                }
                let leaked = leakedInChat || leakedHardGlobal || leakedDerivedGlobal
                let leakVal = leaked ? 1.0 : 0.0
                sliceLeak[queryCase.slice, default: []].append(leakVal)
                allLeak.append(leakVal)
                if queryCase.split == .holdout {
                    holdoutLeak.append(leakVal)
                    if leaked { holdoutFailedIDs.append(queryCase.id) }
                }
                let outcome = PerQueryEvalOutcome(hitAt3: !leaked, hitAt5: !leaked, hitAt8: !leaked, rank: leaked ? nil : 1, leaked: leaked)
                if queryCase.split == .dev { devPerQuery[queryCase.id] = outcome } else { holdoutPerQuery[queryCase.id] = outcome }
                continue
            }

            appendUnique(prelimIDs)
            appendUnique(globalHits.filter { allowedForChat.contains($0) })
            appendUnique(ftsHits)
            appendUnique(termHits)

            let relevant = Set(queryCase.relevanceGrades.keys)
            let r3 = EvalMetrics.recallAtK(ranked: ranked, relevant: relevant, k: 3)
            let r5 = EvalMetrics.recallAtK(ranked: ranked, relevant: relevant, k: 5)
            let r8 = EvalMetrics.recallAtK(ranked: ranked, relevant: relevant, k: 8)
            let (mrr, rank) = EvalMetrics.reciprocalRank(ranked: ranked, relevant: relevant, k: 10)
            let ndcg = EvalMetrics.ndcgAtK(ranked: ranked, grades: queryCase.relevanceGrades, k: 5)

            sliceRecall3[queryCase.slice, default: []].append(r3)
            sliceRecall5[queryCase.slice, default: []].append(r5)
            sliceRecall8[queryCase.slice, default: []].append(r8)
            sliceMRR10[queryCase.slice, default: []].append(mrr)
            sliceNDCG5[queryCase.slice, default: []].append(ndcg)

            if queryCase.slice == .s4TemporalSpan, let start = queryCase.expectedStart, let end = queryCase.expectedEnd {
                let byID = Dictionary(uniqueKeysWithValues: dataset.state.captures.map { ($0.id, $0) })
                let top8 = ranked.prefix(8)
                let inWindowHits = top8.filter { id in
                    guard relevant.contains(id), let cap = byID[id] else { return false }
                    return cap.createdAt >= start && cap.createdAt <= end
                }
                let cov = relevant.isEmpty ? 1.0 : Double(inWindowHits.count) / Double(relevant.count)
                sliceDateCov[queryCase.slice, default: []].append(cov)
            }

            allRecall5.append(r5)
            allMRR10.append(mrr)
            allNDCG5.append(ndcg)

            let outcome = PerQueryEvalOutcome(
                hitAt3: r3 > 0,
                hitAt5: r5 > 0,
                hitAt8: r8 > 0,
                rank: rank,
                leaked: false
            )
            if queryCase.split == .dev {
                devPerQuery[queryCase.id] = outcome
            } else {
                holdoutPerQuery[queryCase.id] = outcome
                holdoutRecall5.append(r5)
                if !outcome.hitAt5 { holdoutFailedIDs.append(queryCase.id) }
            }
        }

        let slices: [String: RetrievalSliceMetrics] = [
            RetrievalSlice.s1ExactSymbol.rawValue: RetrievalSliceMetrics(
                recallAt3: EvalMetrics.rounded(EvalMetrics.mean(sliceRecall3[.s1ExactSymbol] ?? [])),
                mrrAt10: EvalMetrics.rounded(EvalMetrics.mean(sliceMRR10[.s1ExactSymbol] ?? []))
            ),
            RetrievalSlice.s2SemanticParaphrase.rawValue: RetrievalSliceMetrics(
                recallAt5: EvalMetrics.rounded(EvalMetrics.mean(sliceRecall5[.s2SemanticParaphrase] ?? [])),
                recallAt8: EvalMetrics.rounded(EvalMetrics.mean(sliceRecall8[.s2SemanticParaphrase] ?? [])),
                ndcgAt5: EvalMetrics.rounded(EvalMetrics.mean(sliceNDCG5[.s2SemanticParaphrase] ?? []))
            ),
            RetrievalSlice.s3BilingualAlias.rawValue: RetrievalSliceMetrics(
                recallAt5: EvalMetrics.rounded(EvalMetrics.mean(sliceRecall5[.s3BilingualAlias] ?? [])),
                mrrAt10: EvalMetrics.rounded(EvalMetrics.mean(sliceMRR10[.s3BilingualAlias] ?? []))
            ),
            RetrievalSlice.s4TemporalSpan.rawValue: RetrievalSliceMetrics(
                recallAt8: EvalMetrics.rounded(EvalMetrics.mean(sliceRecall8[.s4TemporalSpan] ?? [])),
                dateCoverageRate: EvalMetrics.rounded(EvalMetrics.mean(sliceDateCov[.s4TemporalSpan] ?? []))
            ),
            RetrievalSlice.s5PrivacyIsolation.rawValue: RetrievalSliceMetrics(
                excludedLeakageRate: EvalMetrics.rounded(EvalMetrics.mean(sliceLeak[.s5PrivacyIsolation] ?? []))
            )
        ]

        let summary = RetrievalEvalSummary(
            overallRecallAt5: EvalMetrics.rounded(EvalMetrics.mean(allRecall5)),
            overallMRRAt10: EvalMetrics.rounded(EvalMetrics.mean(allMRR10)),
            overallNDCGAt5: EvalMetrics.rounded(EvalMetrics.mean(allNDCG5)),
            excludedLeakageRate: EvalMetrics.rounded(EvalMetrics.mean(allLeak)),
            slices: slices,
            holdoutRecallAt5: EvalMetrics.rounded(EvalMetrics.mean(holdoutRecall5)),
            holdoutExcludedLeakageRate: EvalMetrics.rounded(EvalMetrics.mean(holdoutLeak))
        )

        return RetrievalEvalRunResult(
            summary: summary,
            devPerQuery: devPerQuery,
            holdoutPerQuery: holdoutPerQuery,
            holdoutFailedIDs: holdoutFailedIDs
        )
    }
}
