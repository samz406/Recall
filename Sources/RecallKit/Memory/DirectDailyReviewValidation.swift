import Foundation

extension DirectDailyReviewEngine {
    func matched(_ item: DailyReviewDraft.Item, documents: [String: DailyReviewDocument]) -> [DailyReviewProof] {
        item.evidence.flatMap { evidence -> [DailyReviewProof] in
            guard let doc = documents[evidence.id] else { return [] }
            return doc.proofs.filter { $0.text.contains(evidence.quote) }.map { proof in
                var p = proof
                if p.speaker == .user && !p.isReference {
                    p.delegated = proof.delegated || ReviewRequest.delegated(evidence.quote, source: proof.text)
                }
                p.text = evidence.quote
                return p
            }
        }
    }

    func isProgress(_ item: DailyReviewDraft.Item, documents: [String: DailyReviewDocument]) -> Bool {
        item.section == "progress" && matched(item, documents: documents).contains { !$0.isReference }
    }

    func progressKey(_ item: DailyReviewDraft.Item) -> String {
        DailyReviewPresentation.key(Self.cleanTopic(item.topic) ?? item.title)
    }

    func promoteProgress(in draft: inout DailyReviewDraft, documents: [String: DailyReviewDocument]) throws {
        let limit = 7
        let visibleProgress = draft.items.filter { isProgress($0, documents: documents) }
        var topics = Set(visibleProgress.map(progressKey))
        let additional = (draft.ledger ?? []).filter { isProgress($0, documents: documents) && topics.insert(progressKey($0)).inserted }
        if draft.items.count == limit, visibleProgress.isEmpty, !additional.isEmpty {
            let displaced = draft.items.removeLast()
            try validateItem(displaced, documents: documents)
            draft.ledger?.append(displaced)
        }
        draft.items.append(contentsOf: additional.prefix(limit - draft.items.count))
    }

    func restoringPreviousProgress(in draft: DailyReviewDraft, documents: [DailyReviewDocument],
                                   input: DailyReviewInput) throws -> (DailyReviewDraft, [DailyReviewDocument]) {
        guard !input.previousProgress.isEmpty else { return (draft, documents) }
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        let progress = draft.allItems.filter { isProgress($0, documents: byID) }.map { item in
            (key: progressKey(item), title: DailyReviewPresentation.key(item.title), proofs: matched(item, documents: byID))
        }
        // A final pass may only have the reduced material. Match older quotes against the full day's prepared sources.
        let originalByID = Dictionary(uniqueKeysWithValues: input.documents.map { ($0.id, $0) })
        var restored: [DailyReviewDraft.Item] = []
        for previous in input.previousProgress {
            try Task.checkCancellation()
            guard let knowledge = previous.knowledge else { continue }
            let sourceIDs = Set(previous.evidenceIDs)
            let title = DailyReviewPresentation.key(previous.title)
            let topic = DailyReviewPresentation.key(Self.cleanTopic(knowledge.topic) ?? previous.title)
            let represented = progress.contains { current in
                if (!topic.isEmpty && current.key == topic) || (!title.isEmpty && current.title == title) { return true }
                return current.proofs.contains { proof in
                    !proof.isReference && proof.sourceIDs.contains(where: sourceIDs.contains) && knowledge.quotes.contains { quote in
                        quote.count >= 4 && (proof.text.contains(quote) || (proof.text.count >= 8 && quote.contains(proof.text)))
                    }
                }
            }
            guard !represented,
                  let evidence = restoredEvidence(quotes: knowledge.quotes, sourceIDs: sourceIDs, input: input) else { continue }
            let restoredHint = knowledge.cognitionHint
            let restoredStance: DailyReviewDraft.StanceDraft? = {
                guard let kind = restoredHint?.stanceKind, let stmt = restoredHint?.stanceStatement else { return nil }
                return DailyReviewDraft.StanceDraft(
                    kind: kind.rawValue,
                    statement: stmt,
                    mentionedAlternatives: restoredHint?.mentionedAlternatives,
                    reviewable: restoredHint?.reviewable
                )
            }()
            let item = DailyReviewDraft.Item(section: "progress", title: clean(previous.title), detail: clean(previous.detail),
                owner: knowledge.ownedByUser ? .user : .unknown, status: UnderstandingStatus(rawValue: knowledge.status) ?? .unknown,
                explicitCommitment: false, condition: knowledge.condition, evidence: evidence, topic: knowledge.topic,
                kind: knowledge.kind.rawValue, category: knowledge.category,
                openQuestion: restoredHint?.openQuestion,
                stance: restoredStance,
                concepts: (restoredHint?.concepts.isEmpty == false) ? restoredHint?.concepts : nil,
                principleCandidate: restoredHint?.principleCandidate)
            // Recheck the same attribution and structure rules as a fresh row. Historical progress carries no reminder link.
            if isProgress(item, documents: originalByID), (try? validateItem(item, documents: originalByID)) != nil {
                restored.append(normalized(item, documents: originalByID))
            }
        }
        guard !restored.isEmpty else { return (draft, documents) }
        let used = Set(restored.flatMap { $0.evidence.map(\.id) })
        let sources = documents + input.documents.filter { used.contains($0.id) && byID[$0.id] == nil }
        var result = draft
        result.ledger = (draft.ledger ?? []) + restored
        try promoteProgress(in: &result, documents: Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) }))
        let coverage = Dictionary(uniqueKeysWithValues: draft.coverage.map { ($0.id, $0.disposition) })
        result.coverage = sources.map { .init(id: $0.id, disposition: used.contains($0.id) ? "used" : coverage[$0.id] ?? "uncertain") }
        result.localUncertainCount = result.coverage.filter { $0.disposition == "uncertain" }.count
        try validate(result, documents: sources, final: true)
        return (result, sources)
    }

    func restoredEvidence(quotes: [String], sourceIDs: Set<UUID>, input: DailyReviewInput) -> [DailyReviewDraft.Evidence]? {
        let documents = input.documents.filter { doc in doc.proofs.contains { $0.sourceIDs.contains(where: sourceIDs.contains) } }
        var evidence: [DailyReviewDraft.Evidence] = []
        var verified = Set<UUID>()
        for quote in quotes {
            guard (4...180).contains(quote.count) else { return nil }
            var seen = Set<UUID>()
            for doc in documents {
                let matched = Set(doc.proofs.filter { $0.text.contains(quote) }.flatMap(\.sourceIDs))
                guard matched.isSubset(of: input.recordIDs) else { continue }
                let cited = matched.intersection(sourceIDs)
                guard !cited.isSubset(of: seen) else { continue }
                seen.formUnion(cited)
                evidence.append(.init(id: doc.id, quote: quote))
            }
            guard !seen.isEmpty else { return nil }
            verified.formUnion(seen)
        }
        guard verified == sourceIDs, (1...8).contains(evidence.count) else { return nil }
        return evidence
    }

    func validate(_ draft: DailyReviewDraft, documents: [DailyReviewDocument], final: Bool) throws {
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        let ids = Set(byID.keys)
        guard draft.overview.count <= 160, (final || draft.overview.isEmpty), draft.items.count <= (final ? 7 : 16) else { throw ModelReviewError.validation(.structure) }
        guard draft.coverage.count == ids.count, Set(draft.coverage.map(\.id)) == ids,
              draft.coverage.allSatisfy({ ["used", "background", "uncertain"].contains($0.disposition) }) else { throw ModelReviewError.validation(.coverage) }
        let rows = draft.allItems
        for item in rows { try validateItem(item, documents: byID) }
        let used = Set(rows.flatMap { $0.evidence.map(\.id) })
        guard draft.coverage.allSatisfy({ $0.disposition != "used" || used.contains($0.id) }) else { throw ModelReviewError.validation(.coverage) }
    }

    func validateItem(_ item: DailyReviewDraft.Item, documents: [String: DailyReviewDocument]) throws {
        guard ["progress", "actions", "insights"].contains(item.section), (3...70).contains(item.title.count),
              (8...300).contains(item.detail.count), item.title != item.detail else { throw ModelReviewError.validation(.narrative) }
        guard !item.evidence.isEmpty, item.evidence.count <= 8, item.evidence.allSatisfy({ e in
            (4...180).contains(e.quote.count) && documents[e.id]?.proofs.contains { $0.text.contains(e.quote) } == true
        }) else { throw ModelReviewError.validation(.evidence) }
        let proofs = matched(item, documents: documents)
        let hasUserProof = Self.isOwnedByUser(.user, proofs: proofs)
        if item.owner == .user && !hasUserProof { throw ModelReviewError.validation(.attribution) }
        if !hasUserProof && (Self.claimsFirstPersonAction(item.title) || Self.claimsFirstPersonAction(item.detail)) {
            throw ModelReviewError.validation(.attribution)
        }
        if item.section == "actions" {
            guard (item.kind == nil || item.kind == "matter"), item.owner == .user, item.status == .pending, item.explicitCommitment, item.condition?.isEmpty ?? true,
                  proofs.contains(where: \.allowsAction),
                  !proofs.contains(where: { $0.status == .completed || $0.status == .cancelled }) else { throw ModelReviewError.validation(.actionState) }
        }
    }

    /// Local-only hint for the repair prompt so the model knows which items failed validation and why.
    func validationRepairHint(for draft: DailyReviewDraft, issue: ModelValidationIssue,
                              documents: [DailyReviewDocument]) -> String? {
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        var notes: [String] = []
        for item in draft.allItems {
            let title = PrivacyEngine().redact(item.title.isEmpty ? "未命名条目" : item.title)
            let reason: String?
            switch issue {
            case .actionState:
                guard item.section == "actions" else { continue }
                let proofs = matched(item, documents: byID)
                if proofs.contains(where: { $0.status == .completed || $0.status == .cancelled }) {
                    reason = "来源证据已标记为完成或取消"
                } else if item.owner != .user || (item.kind != nil && item.kind != "matter") {
                    reason = "owner 必须为 user 且 kind 必须为 matter"
                } else if !(item.condition?.isEmpty ?? true) {
                    reason = "带有前置条件（condition 非空），不属于无条件待办"
                } else if item.status != .pending || !item.explicitCommitment {
                    reason = "status 必须为 pending 且 explicitCommitment 为 true"
                } else if !proofs.contains(where: \.allowsAction) {
                    reason = "来源为屏幕文本/工具记录或分组小结（actionAllowed=false），无本人明确待办原话"
                } else {
                    reason = nil
                }
            case .narrative:
                if !["progress", "actions", "insights"].contains(item.section) {
                    reason = "section 必须为 progress、actions 或 insights"
                } else if !(3...70).contains(item.title.count) {
                    reason = "title 长度须在 3–70 字之间（当前 \(item.title.count) 字）"
                } else if !(8...300).contains(item.detail.count) {
                    reason = "detail 长度须在 8–300 字之间（当前 \(item.detail.count) 字）"
                } else if item.title == item.detail {
                    reason = "title 与 detail 完全相同，正文须补充实际变化、结果或限制"
                } else {
                    reason = nil
                }
            case .evidence:
                let valid = !item.evidence.isEmpty && item.evidence.count <= 8 && item.evidence.allSatisfy { e in
                    (4...180).contains(e.quote.count) && byID[e.id]?.proofs.contains { $0.text.contains(e.quote) } == true
                }
                reason = valid ? nil : "evidence 缺少逐字匹配输入原文/quotes 的引用（4–180字）"
            case .attribution:
                let proofs = matched(item, documents: byID)
                let hasUserProof = Self.isOwnedByUser(.user, proofs: proofs)
                if item.owner == .user && !hasUserProof {
                    reason = "引用的证据不含本人原话，owner 不能为 user"
                } else if !hasUserProof && (Self.claimsFirstPersonAction(item.title) || Self.claimsFirstPersonAction(item.detail)) {
                    reason = "无本人原话支撑，标题和正文不得以“我”作动作主语"
                } else {
                    reason = nil
                }
            default:
                reason = nil
            }
            if let reason {
                notes.append("条目「\(title)」：\(reason)")
                if notes.count >= 3 { break }
            }
        }
        guard !notes.isEmpty else { return nil }
        let suffix = issue == .actionState ? "请将它们改写为 progress（保留真实进展与状态）或移出 actions。" : "请逐条修正上述问题。"
        return "具体违规：" + notes.joined(separator: "；") + "。" + suffix
    }

    /// Selective item-level repair for larger batches (`documents.count >= 6`): keeps all validated highlights
    /// untouched in memory and asks the model to repair only the failing item(s) over their referenced documents.
    /// Returns `nil` when scoped repair is not applicable so the caller falls back to full-batch repair.
    func attemptPartialRepair(draft: DailyReviewDraft, issue: ModelValidationIssue, documents: [DailyReviewDocument],
                              final: Bool, instructions: String, summaryRule: String,
                              beforeCall: @escaping @Sendable () async throws -> Void,
                              onProgress: (@Sendable (ReviewGenerationProgress) async -> Void)?,
                              responder: any LLMResponding) async throws -> DailyReviewDraft? {
        guard documents.count >= 6 else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        var validHighlights: [DailyReviewDraft.Item] = []
        var failedHighlights: [DailyReviewDraft.Item] = []
        for item in draft.items {
            if (try? validateItem(item, documents: byID)) != nil {
                validHighlights.append(item)
            } else {
                failedHighlights.append(item)
            }
        }
        guard !validHighlights.isEmpty, !failedHighlights.isEmpty else { return nil }
        let affectedIDs = Set(failedHighlights.flatMap { $0.evidence.map(\.id) }).intersection(Set(byID.keys))
        guard !affectedIDs.isEmpty, affectedIDs.count < documents.count else { return nil }
        let affectedDocs = documents.filter { affectedIDs.contains($0.id) }
        guard !affectedDocs.isEmpty else { return nil }

        try Task.checkCancellation(); try await beforeCall()
        await onProgress?(ReviewGenerationProgress(.generating, detail: "已保留 \(validHighlights.count) 项已核对内容，仅局部修正 \(failedHighlights.count) 项。"))
        let detail = validationRepairHint(for: draft, issue: issue, documents: documents)
        let keptTitles = validHighlights.prefix(7).map { PrivacyEngine().redact($0.title) }.joined(separator: "、")
        let scopeNote = """
        \n本次只局部修正未通过校验的 \(failedHighlights.count) 条条目（其余 \(validHighlights.count) 条已核对重点「\(keptTitles)」由程序保留，禁止重写它们）。
        仅根据本次提供的 \(affectedDocs.count) 份材料返回修正后的条目；overview 返回空字符串，items 最多 \(failedHighlights.count) 项。
        本地校验发现：\(issue.explanation)。\(issue.repairInstruction)\(detail.map { " " + $0 } ?? "") 仅修正该问题，返回完整 JSON。
        """
        let patchBody = try directReviewJSON(affectedDocs.map(\.wire))
        let patchContext = CaptureRecord(eventTemplate: .manualMoment, contentHash: "direct-daily-repair", ocrText: patchBody)
        let tokenLimit = min(6_000, max(2_000, failedHighlights.count * 1_000))
        let answer = try await responder.answerCancellably(to: LLMRequest(
            question: instructions + summaryRule + scopeNote,
            context: [patchContext],
            purpose: .reviewSynthesis,
            outputTokenLimit: tokenLimit
        ))
        let decoded: DailyReviewDraft
        do {
            decoded = try decodeDraft(answer.content)
        } catch is DailyDraftDecodeFailure {
            throw ModelReviewError.validation(.format)
        }
        let sanitizedPatch: DailyReviewDraft
        do {
            sanitizedPatch = try sanitized(decoded, documents: affectedDocs, final: false, demoteOwnership: true)
        } catch ModelReviewError.validation(.evidence), ModelReviewError.validation(.narrative) {
            // All failed items were dropped after repair: keep the already-validated highlights cleanly.
            sanitizedPatch = DailyReviewDraft(overview: "", items: [], ledger: nil, coverage: [])
        }
        // Validate every repaired item against the affected documents; completed/cancelled actionState still throws.
        for item in sanitizedPatch.items {
            try validateItem(item, documents: byID)
        }
        let validLedger = (draft.ledger ?? []).filter { (try? validateItem($0, documents: byID)) != nil }
            + (sanitizedPatch.ledger ?? []).filter { (try? validateItem($0, documents: byID)) != nil }
        let limit = final ? 7 : 16
        var seenItems = Set<DailyReviewDraft.Item>()
        let mergedHighlights = (validHighlights + sanitizedPatch.items).filter { seenItems.insert($0).inserted }
        var merged = DailyReviewDraft(
            overview: Self.fittedOverview(clean(draft.overview), final: final && mergedHighlights.contains { $0.section != "actions" }),
            items: Array(mergedHighlights.prefix(limit)),
            ledger: nil,
            coverage: []
        )
        let extraLedger = (Array(mergedHighlights.dropFirst(limit)) + validLedger).filter { seenItems.insert($0).inserted }
        merged.ledger = extraLedger.isEmpty ? nil : extraLedger
        if final { try promoteProgress(in: &merged, documents: byID) }
        let used = Set(merged.allItems.flatMap { $0.evidence.map(\.id) })
        let dispositions = Dictionary(grouping: draft.coverage, by: \.id)
        merged.coverage = documents.map { doc in
            if used.contains(doc.id) { return .init(id: doc.id, disposition: "used") }
            let declared = dispositions[doc.id] ?? []
            let background = !declared.isEmpty && declared.allSatisfy { $0.disposition == "background" }
            return .init(id: doc.id, disposition: background ? "background" : "uncertain")
        }
        merged.localUncertainCount = merged.coverage.filter { $0.disposition == "uncertain" }.count
        try validate(merged, documents: documents, final: final)
        return merged
    }

    /// Ensure validated progress from intermediate batches is not wiped out when the final synthesis omits a topic
    /// or drops items during repair. Only topics/sources absent from the final draft are rescued into `ledger` and promoted.
    func preservingSummaryProgress(in draft: DailyReviewDraft, summaries: [DailyReviewDocument]) throws -> DailyReviewDraft {
        let byID = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0) })
        let existing = draft.allItems.map { item in
            (key: progressKey(item), title: DailyReviewPresentation.key(item.title), proofs: matched(item, documents: byID))
        }
        let candidates = summaries.enumerated()
            .sorted { lhs, rhs in lhs.element.lastSeen == rhs.element.lastSeen ? lhs.offset > rhs.offset : lhs.element.lastSeen > rhs.element.lastSeen }
            .map(\.element)
        var rescuedKeys = Set<String>()
        var rescued: [DailyReviewDraft.Item] = []
        for doc in candidates {
            guard let item = doc.summaryItem, isProgress(item, documents: byID),
                  (try? validateItem(item, documents: byID)) != nil else { continue }
            let key = progressKey(item)
            let title = DailyReviewPresentation.key(item.title)
            let itemSources = Set(doc.proofs.filter { !$0.isReference }.flatMap(\.sourceIDs))
            let represented = existing.contains { current in
                if (!key.isEmpty && current.key == key) || (!title.isEmpty && current.title == title) { return true }
                return !itemSources.isEmpty && current.proofs.contains { proof in
                    !proof.isReference && proof.sourceIDs.contains(where: itemSources.contains) && doc.proofs.contains { candidate in
                        candidate.text.count >= 4 && (proof.text.contains(candidate.text) || (proof.text.count >= 8 && candidate.text.contains(proof.text)))
                    }
                }
            }
            guard !represented else { continue }
            if !key.isEmpty && !rescuedKeys.insert(key).inserted { continue }
            rescued.append(item)
        }
        guard !rescued.isEmpty else { return draft }
        let order = Dictionary(uniqueKeysWithValues: summaries.enumerated().map { ($0.element.id, $0.offset) })
        rescued.sort { (order[$0.evidence.first?.id ?? ""] ?? 0) < (order[$1.evidence.first?.id ?? ""] ?? 0) }
        var result = draft
        result.ledger = (draft.ledger ?? []) + rescued
        try promoteProgress(in: &result, documents: byID)
        let used = Set(result.allItems.flatMap { $0.evidence.map(\.id) })
        let coverage = Dictionary(uniqueKeysWithValues: draft.coverage.map { ($0.id, $0.disposition) })
        result.coverage = summaries.map { doc in
            .init(id: doc.id, disposition: used.contains(doc.id) ? "used" : coverage[doc.id] ?? "uncertain")
        }
        result.localUncertainCount = result.coverage.filter { $0.disposition == "uncertain" }.count
        try validate(result, documents: summaries, final: true)
        return result
    }
}
