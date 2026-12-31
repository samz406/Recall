import Foundation

/// Stage-2 lightweight editorial consolidation for dense or cross-section-duplicated period reviews.
/// Operates strictly over already-verified Stage-1 items (a few KB), can merge overlapping items and
/// polish prose/overview, and enforces a 100% lossless index mapping back to verified evidence.
/// Any failure or contract violation falls back gracefully to the verified Stage-1 draft.
extension PeriodReviewFromDaily {
    struct PolishInputItem: Encodable, Sendable {
        var index: Int
        var section: String
        var project: String?
        var topic: String?
        var title: String
        var detail: String
        var isSourceOnly: Bool
        var daySpan: Int
    }

    struct PolishInput: Encodable, Sendable {
        var overview: String
        var items: [PolishInputItem]
    }

    struct PolishOutput: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            var section: String
            var title: String
            var detail: String
            var sourceIndices: [Int]
        }
        var overview: String
        var items: [Item]
    }

    static func hasCrossSectionTopicOverlap(_ draft: Draft, prepared: Prepared) -> Bool {
        var sectionsByTopic: [String: Set<String>] = [:]
        for item in draft.items {
            for proof in item.evidence {
                guard let entry = prepared.entries[proof.id] else { continue }
                let key: String? = entry.knowledge.topicID.map { "id:" + $0.uuidString }
                    ?? entry.knowledge.topic.flatMap {
                        let normalized = DailyKnowledgeEngine.topicKey($0)
                        return normalized.isEmpty ? nil : "name:" + normalized
                    }
                if let key {
                    sectionsByTopic[key, default: []].insert(item.section)
                }
            }
        }
        return sectionsByTopic.values.contains { $0.count >= 2 }
    }

    static func shouldPolish(_ draft: Draft, prepared: Prepared) -> Bool {
        guard prepared.dayCount >= 2, draft.items.count >= 2 else { return false }
        return draft.items.count >= 14 || hasCrossSectionTopicOverlap(draft, prepared: prepared)
    }

    func polishDraftIfNeeded(
        _ draft: Draft,
        prepared: Prepared,
        template: ReviewTemplate?,
        period: ReviewPeriod,
        itemLimit: Int,
        detailLimit: Int,
        checkCoverage: Bool,
        run: inout PeriodReviewRun,
        responder: any LLMResponding
    ) async throws -> Draft {
        guard Self.shouldPolish(draft, prepared: prepared) else { return draft }
        func isSourceOnly(_ item: Draft.Item) -> Bool {
            item.evidence.allSatisfy { proof in
                guard let entry = prepared.entries[proof.id] else { return true }
                return !entry.knowledge.ownedByUser || entry.knowledge.kind == .reference
            }
        }
        func projectKey(of item: Draft.Item) -> String? {
            let keys = Set(item.evidence.compactMap { prepared.projectKeys[$0.id] })
            return keys.count == 1 ? keys.first : nil
        }
        func topicKeys(of item: Draft.Item) -> Set<String> {
            Set(item.evidence.compactMap { proof -> String? in
                guard let entry = prepared.entries[proof.id] else { return nil }
                if let tid = entry.knowledge.topicID { return "id:" + tid.uuidString }
                if let name = entry.knowledge.topic {
                    let k = DailyKnowledgeEngine.topicKey(name)
                    return k.isEmpty ? nil : "name:" + k
                }
                return nil
            })
        }

        let inputItems = draft.items.enumerated().map { idx, item -> PolishInputItem in
            let pKey = projectKey(of: item)
            let days = Set(item.evidence.compactMap { prepared.entries[$0.id]?.summary.day })
            let topic = item.evidence.compactMap { prepared.entries[$0.id]?.knowledge.topic }.first
            return PolishInputItem(
                index: idx,
                section: item.section,
                project: pKey.flatMap { prepared.projectNames[$0] },
                topic: topic,
                title: item.title,
                detail: item.detail,
                isSourceOnly: isSourceOnly(item),
                daySpan: max(1, days.count)
            )
        }
        let body: String
        do {
            body = try directReviewJSON(PolishInput(overview: draft.overview, items: inputItems))
        } catch {
            return draft
        }
        let templateName = PrivacyEngine().redact(template?.name ?? "周期回顾")
        let personalBalanceHint = template?.kind == .personal
            ? "这是个人周期回顾，overview 须自然兼顾工作交付、家庭健康/运动与学习认知等主要维度，不要只罗列单一项目的开发子项。"
            : "overview 须自然概括本期核心交付、关键阻碍与已明确安排。"
        let prompt = """
        对已核对的“\(templateName)”初稿做编辑级去重合并与润色。输入 JSON 中每条都已经过逐字来源校验，禁止编造新事实、新数字、新完成状态或新承诺。只返回规定 JSON。
        \(period.editorialInstruction)
        不合并不同版本的状态，不把主动结项写成技术解决，不改写决策理由。资料不得作为本人行动或判断的依据。
        核心任务：
        1. 合并跨栏目或同栏目重复：同一主题在 progress 与 plans/notes 复述同一件事或同一验收尾巴时，合并为一条写清期末最终状态与剩余边界（仅当确有独立下阶段排期时才保留简洁 plans，绝不重复背景）。
        2. 归并同项目琐碎微决定：同一 project 下的零散小确认或子项可并入对应项目主线条目，减少平铺碎片；但严禁合并不同 project（如不同产品/仓库），也严禁把无关的外部阅读资料（isSourceOnly=true）与本人行动硬拼。
        3. 零丢失约束：输入的每个 index（0 到 \(draft.items.count - 1)）必须恰好出现在某条输出项的 sourceIndices 中，不能静默丢弃任何条目。
        4. 去审计免责腔：删除“现有记录未提供…因此只能确认…不能据此认定…”等机械判词，直接简短陈述已确认事实与具体未完成边界；notes 严禁使用“我将…”等计划句式。
        5. \(personalBalanceHint) overview 写成 1–2 句自然连贯的本期概括（不超过 160 字，不要以“本期重点：”开头或用分号机械罗列标题）；每条标题 3–70 字，detail 12–\(detailLimit) 字，section 只能是 progress/open/plans/notes。
        输出格式：{"overview":"连贯概括","items":[{"section":"progress","title":"简洁标题","detail":"精炼正文","sourceIndices":[0,3]}]}
        """
        let text: String
        do {
            let context = CaptureRecord(eventTemplate: .manualMoment, contentHash: "period-editorial-polish", ocrText: body)
            text = try await run.call(
                LLMRequest(
                    question: prompt,
                    context: [context],
                    purpose: .reviewSynthesis,
                    outputTokenLimit: min(12_000, max(3_000, draft.items.count * 260))
                ),
                detail: RecallLocalization.both(
                    "正在对 \(draft.items.count) 项已核对结论做跨栏目去重与可读性精炼。",
                    "Deduplicating and polishing \(draft.items.count) verified conclusions."
                ),
                responder: responder
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Graceful fallback: keep the verified Stage-1 draft whenever polish fails.
            return draft
        }

        let checking = Date.now
        defer { run.metrics.checkMilliseconds += Int(Date.now.timeIntervalSince(checking) * 1000) }
        guard let output = decodePolishOutput(text), !output.items.isEmpty else {
            return draft
        }

        var covered = Set<Int>()
        var mergedItems: [Draft.Item] = []
        mergedItems.reserveCapacity(output.items.count)
        for item in output.items {
            let uniqueIndices = Array(Set(item.sourceIndices)).sorted()
            guard !uniqueIndices.isEmpty,
                  uniqueIndices.allSatisfy({ draft.items.indices.contains($0) }) else {
                return draft
            }
            guard covered.isDisjoint(with: uniqueIndices) else { return draft }
            covered.formUnion(uniqueIndices)

            let sources = uniqueIndices.map { draft.items[$0] }
            let hasOwned = sources.contains { !isSourceOnly($0) }
            let hasSourceOnly = sources.contains { isSourceOnly($0) }
            if hasOwned && hasSourceOnly {
                // Only allow merging a source-only item into a user-owned item if they share a project or topic.
                let ownedProjects = Set(sources.filter { !isSourceOnly($0) }.compactMap(projectKey(of:)))
                let ownedTopics = sources.filter { !isSourceOnly($0) }.reduce(into: Set<String>()) { $0.formUnion(topicKeys(of: $1)) }
                let allSourceOnlyRelated = sources.filter { isSourceOnly($0) }.allSatisfy { refItem in
                    let refProject = projectKey(of: refItem)
                    let refTopics = topicKeys(of: refItem)
                    return (refProject != nil && ownedProjects.contains(refProject!))
                        || !refTopics.isDisjoint(with: ownedTopics)
                }
                guard allSourceOnlyRelated else { return draft }
            }

            var combinedEvidence: [Draft.Evidence] = []
            var seenPairs = Set<String>()
            for source in sources {
                for proof in source.evidence where seenPairs.insert(proof.id + "\u{1}" + proof.quote).inserted {
                    combinedEvidence.append(proof)
                }
            }
            guard !combinedEvidence.isEmpty,
                  Self.strictMixedProjectNames(for: combinedEvidence.map(\.id), prepared: prepared).count <= 1 else {
                return draft
            }
            mergedItems.append(Draft.Item(section: item.section, title: item.title, detail: item.detail, evidence: combinedEvidence,
                                          feature: sources.count == 1 ? sources.first?.feature : nil,
                                          acceptancePending: sources.contains { $0.acceptancePending == true } ? true : nil))
        }

        // Strict lossless contract: every Stage-1 item index must be accounted for.
        guard covered.count == draft.items.count else {
            return draft
        }

        let polishedOverview = DailySummaryContentFormatter.cleanDisplayText(output.overview)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = Draft(
            overview: polishedOverview.isEmpty ? draft.overview : polishedOverview,
            items: mergedItems,
            coverage: draft.coverage
        )
        do {
            return try validate(
                candidate,
                prepared: prepared,
                itemLimit: itemLimit,
                detailLimit: detailLimit,
                template: template,
                complete: true,
                checkCoverage: checkCoverage,
                allowLengthFitting: true
            )
        } catch {
            return draft
        }
    }

    private func decodePolishOutput(_ text: String) -> PolishOutput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        var start: Int?, depth = 0, quoted = false, escaped = false
        var ranges: [Range<Int>] = []
        for (i, byte) in bytes.enumerated() {
            if depth > 0 && quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if depth > 0 && byte == 34 { quoted = true; continue }
            if byte == 123 {
                if depth == 0 { start = i }
                depth += 1
            } else if byte == 125, depth > 0 {
                depth -= 1
                if depth == 0, let begin = start { ranges.append(begin..<(i + 1)) }
            }
        }
        guard ranges.count == 1 else { return nil }
        let data = Data(bytes[ranges[0]])
        return try? JSONDecoder().decode(PolishOutput.self, from: data)
    }
}
