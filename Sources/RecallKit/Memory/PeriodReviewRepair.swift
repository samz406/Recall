import Foundation

struct PeriodReviewRun: Sendable {
    var metrics = DailyReviewMetrics()
    let started: Date
    let beforeCall: @Sendable () async throws -> Void
    let sourceCheck: (@Sendable () async throws -> Int)?
    let onProgress: (@Sendable (ReviewGenerationProgress) async -> Void)?
    let onMetrics: (@Sendable (DailyReviewMetrics) async -> Void)?

    mutating func publish() async {
        metrics.totalMilliseconds = Int(Date.now.timeIntervalSince(started) * 1000)
        await onMetrics?(metrics)
    }

    mutating func call(_ request: LLMRequest, detail: String, responder: any LLMResponding) async throws -> String {
        try Task.checkCancellation()
        try await checkSources()
        await onProgress?(ReviewGenerationProgress(.generating, detail: detail))
        metrics.modelCalls += 1
        let called = Date.now
        do {
            let answer = try await responder.answerCancellably(to: request)
            metrics.modelMilliseconds += Int(Date.now.timeIntervalSince(called) * 1000)
            await publish()
            await onProgress?(ReviewGenerationProgress(.checking, detail: RecallLocalization.both(
                "模型第 \(metrics.modelCalls) 次请求已返回，累计等待 \(max(1, metrics.modelMilliseconds / 1000)) 秒；正在核对来源与覆盖。",
                "Model request \(metrics.modelCalls) returned after \(max(1, metrics.modelMilliseconds / 1000))s total. Checking sources and coverage.")))
            return answer.content
        } catch {
            metrics.modelMilliseconds += Int(Date.now.timeIntervalSince(called) * 1000)
            await publish()
            throw error
        }
    }

    mutating func checkSources() async throws {
        let started = Date.now, check = sourceCheck, fallback = beforeCall
        do {
            let elapsed = try await LocalOperation.run(stage: "确认回顾来源") {
                if let check { return try await check() }
                try await fallback(); return 0
            }
            metrics.checkMilliseconds += elapsed
            metrics.sourceWaitMilliseconds += max(0, Int(Date.now.timeIntervalSince(started) * 1000) - elapsed)
        } catch {
            metrics.sourceWaitMilliseconds += Int(Date.now.timeIntervalSince(started) * 1000)
            throw error
        }
    }
}

extension PeriodReviewFromDaily {
    struct RepairOutcome: Sendable {
        var draft: Draft
        /// Inputs that still have no verified conclusion or receipt after the scoped repair.
        var unresolvedIDs: Set<String>
        var issue: ModelValidationIssue?
    }

    /// Ask only about unresolved input IDs. Accepted text is never sent through a second full
    /// synthesis, and classifications/exclusions still come from the model with verbatim evidence.
    /// A batch that still fails does not discard other verified batches: its inputs are returned as
    /// unresolved, and the caller decides whether a clearly marked partial review may be saved.
    func repairCoverage(_ original: Draft, prepared: Prepared, instructions: String, template: ReviewTemplate?,
                        detailLimit: Int, forcedIDs: Set<String> = [], rejections: [Rejection] = [], includeMissingCoverage: Bool = true,
                        run: inout PeriodReviewRun, responder: any LLMResponding) async throws -> RepairOutcome {
        var ids = forcedIDs
        if includeMissingCoverage { ids.formUnion(coverageIssueIDs(original, prepared: prepared, template: template)) }
        let known = Set(prepared.rows.map(\.id))
        guard !ids.isEmpty else { return RepairOutcome(draft: original, unresolvedIDs: [], issue: nil) }
        // Replace whole affected conclusions, never leave their text attached to fewer sources.
        ids = Self.closure(ids, items: original.items)
        let removedPrimary = original.items.contains { $0.section != "notes" && !ids.isDisjoint(with: $0.evidence.map(\.id)) }
        let rows = prepared.rows.filter { ids.contains($0.id) }
        var merged = original
        merged.items.removeAll { !ids.isDisjoint(with: $0.evidence.map(\.id)) }
        merged.coverage = (merged.coverage ?? []).filter { known.contains($0.id) && !ids.contains($0.id) }
        var unresolved: Set<String> = [], lastIssue: ModelValidationIssue?
        var addedPrimary = false
        var demotedTaint = false
        struct ExistingItemIndex: Encodable {
            var targetIndex: Int
            var section: String
            var title: String
            var topic: String?
        }
        // Bounded batches keep a long week's coverage receipt from exhausting one output.
        let batches = stride(from: 0, to: rows.count, by: 24).map { Array(rows[$0..<min($0 + 24, rows.count)]) }
        for (index, batch) in batches.enumerated() {
            let wanted = Set(batch.map(\.id))
            let subset = Prepared(
                rows: batch,
                entries: prepared.entries.filter { wanted.contains($0.key) },
                sourceVersions: prepared.sourceVersions,
                dayCount: Set(batch.map(\.date)).count,
                projectKeys: prepared.projectKeys.filter { wanted.contains($0.key) },
                projectNames: prepared.projectNames,
                ephemeralEligible: prepared.ephemeralEligible.intersection(wanted)
            )
            let existingCatalog: String = {
                guard !merged.items.isEmpty else { return "" }
                let catalog = merged.items.enumerated().map { idx, item -> ExistingItemIndex in
                    let topic = item.evidence.compactMap { prepared.entries[$0.id]?.knowledge.topic }.first
                    return ExistingItemIndex(targetIndex: idx, section: item.section, title: item.title, topic: topic)
                }
                guard let encoded = try? directReviewJSON(catalog) else { return "" }
                return "\n已保留的主线条目目录（仅供归并去重，不要重述或重复新建同类条目）：\(encoded)\n若本次输入中某条记录实质上属于上面已有条目的早期进展或补充来源（同一项目与主题），不要重复新建 items，请在可选字段 attachments 中返回 {\"targetIndex\":对应编号,\"evidence\":[{\"id\":\"输入id\",\"quoteRef\":\"title\"}]}，并在 coverage 中标为 used。"
            }()
            let question = instructions + """

            本次只补齐未通过核对的 \(batch.count) 条输入（第 \(index + 1)/\(batches.count) 组）。其余已通过的结论由程序保留，禁止重写整份回顾。
            coverage 必须恰好覆盖本次输入的每个 id。used 必须同时在本次 items.evidence 或 attachments.evidence 中引用该 id；outOfScope 或 ephemeral 仍须给出原文支持的 category/reason/quoteRef（或逐字 quote）。分类完全根据当前实际内容判断，不能沿用历史标签或为了通过检查排除工作。
            overview 返回空字符串；items 只写本次资料可支持且与已有条目不重复的完整结论，证据 id 只能来自本组，不添加新安排。优先使用 quoteRef=title/detail/q1/q2/…选择现有字段，不重复抄写原文；不能通过删除某条引用而保留仍依赖它的结论。
            """ + existingCatalog + Self.repairNotes(rejections, batch: wanted, missing: wanted.intersection(forcedIDs.union(
                includeMissingCoverage ? coverageIssueIDs(original, prepared: prepared, template: template) : [])))
            let detail = RecallLocalization.both(
                "已保留 \(merged.items.count) 项，正在补齐 \(rows.count) 条待核对输入（\(index + 1)/\(batches.count) 组）。",
                "Keeping \(merged.items.count) verified items; checking \(rows.count) unresolved inputs (batch \(index + 1)/\(batches.count)).")
            let text = try await run.call(LLMRequest(question: question,
                context: [CaptureRecord(eventTemplate: .manualMoment, contentHash: "period-coverage-repair", ocrText: try directReviewJSON(batch))],
                purpose: .reviewSynthesis, outputTokenLimit: min(8_000, max(2_000, batch.count * (detailLimit * 2 + 160)))), detail: detail, responder: responder)
            let start = Date.now
            defer { run.metrics.checkMilliseconds += Int(Date.now.timeIntervalSince(start) * 1000) }
            let decoded: Draft
            let assessment: EvidenceAssessment
            do {
                decoded = try decodeOutput(text)
                assessment = try assessEvidence(decoded, prepared: subset, itemLimit: max(batch.count, 6),
                    detailLimit: detailLimit, template: template, complete: true, allowLengthFitting: true)
            } catch is PeriodReviewOutputFailure {
                unresolved.formUnion(wanted); lastIssue = .format; continue
            } catch ModelReviewError.validation(let issue) {
                unresolved.formUnion(wanted); lastIssue = issue; continue
            }
            // Validate optional attachments against the batch rows and existing merged items.
            let subsetRows = Dictionary(uniqueKeysWithValues: subset.rows.map { ($0.id, $0) })
            var validAttachments: [(targetIndex: Int, evidence: [Draft.Evidence])] = []
            var attachedIDs = Set<String>()
            var badAttachmentIDs = Set<String>()
            for attachment in decoded.attachments ?? [] {
                guard merged.items.indices.contains(attachment.targetIndex), !attachment.evidence.isEmpty else {
                    for proof in attachment.evidence {
                        if let id = PeriodReviewEvidence.canonicalID(proof.id, rows: subsetRows) { badAttachmentIDs.insert(id) }
                    }
                    continue
                }
                var resolved: [Draft.Evidence] = []
                var validAll = true
                for proof in attachment.evidence {
                    guard let id = PeriodReviewEvidence.canonicalID(proof.id, rows: subsetRows),
                          let row = subsetRows[id],
                          let quote = PeriodReviewEvidence.quote(proof.quote, reference: proof.quoteRef, row: row) else {
                        validAll = false
                        if let id = PeriodReviewEvidence.canonicalID(proof.id, rows: subsetRows) { badAttachmentIDs.insert(id) }
                        continue
                    }
                    resolved.append(.init(id: id, quote: quote))
                }
                let combinedIDs = merged.items[attachment.targetIndex].evidence.map(\.id) + resolved.map(\.id)
                if validAll && Self.strictMixedProjectNames(for: combinedIDs, prepared: prepared).count <= 1 {
                    validAttachments.append((attachment.targetIndex, resolved))
                    attachedIDs.formUnion(resolved.map(\.id))
                } else {
                    badAttachmentIDs.formUnion(resolved.map(\.id))
                }
            }
            // Keep every verified conclusion of this batch; drop only those touching a failed input.
            var failed = assessment.unresolvedIDs
                .union(badAttachmentIDs)
                .union(coverageIssueIDs(assessment.draft, prepared: subset, template: template, additionalUsedIDs: attachedIDs))
            failed = Self.closure(failed, items: assessment.draft.items).intersection(wanted)
            var patch = assessment.draft
            patch.items.removeAll { !failed.isDisjoint(with: $0.evidence.map(\.id)) }
            patch.coverage = (patch.coverage ?? []).filter { wanted.contains($0.id) && !failed.contains($0.id) }
            if !failed.isEmpty {
                lastIssue = assessment.firstIssue ?? .importantContentMissing
                unresolved.formUnion(failed)
                await run.onProgress?(ReviewGenerationProgress(.checking, detail: RecallLocalization.both(
                    "补齐第 \(index + 1)/\(batches.count) 组后，仍有 \(failed.count)/\(batch.count) 条输入未通过核对；其余结论已保留。",
                    "After repair batch \(index + 1)/\(batches.count), \(failed.count)/\(batch.count) inputs still fail checks. Other conclusions are kept.")))
            }
            do {
                patch = try validate(patch, prepared: subset, itemLimit: max(batch.count, 6),
                                     detailLimit: detailLimit, template: template, complete: true, checkCoverage: false,
                                     allowLengthFitting: true)
            } catch ModelReviewError.validation(let issue) {
                unresolved.formUnion(wanted); lastIssue = issue; continue
            }
            for item in patch.items where item.section != "notes" { addedPrimary = true }
            let demotedInPatch = patch.items.filter { item in
                item.section == "notes" && item.evidence.allSatisfy { proof in
                    guard let entry = subset.entries[proof.id] else { return true }
                    return !entry.knowledge.ownedByUser || entry.knowledge.kind == .reference
                }
            }
            if !demotedInPatch.isEmpty,
               Self.isOverviewTainted(merged.overview, demotedItems: demotedInPatch, prepared: prepared) {
                demotedTaint = true
            }
            for (targetIndex, proofs) in validAttachments {
                let keptProofs = proofs.filter { !failed.contains($0.id) }
                guard !keptProofs.isEmpty else { continue }
                var existingPairs = Set(merged.items[targetIndex].evidence.map { $0.id + "\u{1}" + $0.quote })
                for proof in keptProofs where existingPairs.insert(proof.id + "\u{1}" + proof.quote).inserted {
                    merged.items[targetIndex].evidence.append(proof)
                }
            }
            merged.items += patch.items
            merged.coverage = (merged.coverage ?? []) + (patch.coverage ?? [])
        }
        // Preserve the model's coherent overview when repair only attached omitted evidence or added
        // notes/ephemeral receipts without replacing primary workstreams or tainting attribution.
        if merged.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || removedPrimary || addedPrimary || demotedTaint {
            merged.overview = recordOverview(merged, prepared: prepared, template: template)
        }
        return RepairOutcome(draft: merged, unresolvedIDs: unresolved, issue: lastIssue)
    }

    /// Inputs cited together by one conclusion stand or fall together.
    static func closure(_ seed: Set<String>, items: [Draft.Item]) -> Set<String> {
        var ids = seed, expanded = true
        while expanded {
            let old = ids
            for item in items where !ids.isDisjoint(with: item.evidence.map(\.id)) { ids.formUnion(item.evidence.map(\.id)) }
            expanded = ids != old
        }
        return ids
    }

    /// Tell the model exactly which conclusion failed and why, instead of only "fix these inputs".
    /// Titles are the model's own redacted output; ids refer to the redacted rows already in this batch.
    static func repairNotes(_ rejections: [Rejection], batch: Set<String>, missing: Set<String>) -> String {
        var lines: [String] = []
        for rejection in rejections where !batch.isDisjoint(with: rejection.ids) || rejection.ids.isEmpty {
            let cited = rejection.ids.filter(batch.contains)
            let ids = cited.isEmpty ? "" : "（引用 " + cited.joined(separator: "、") + "）"
            let detail = rejection.customReason ?? "\(rejection.issue.explanation)。\(rejection.issue.repairInstruction)"
            lines.append("- 上次写在 \(rejection.section) 的“\(rejection.title)”\(ids)未通过：\(detail)")
        }
        let rejected = Set(rejections.flatMap(\.ids))
        let uncovered = missing.subtracting(rejected).sorted()
        if !uncovered.isEmpty {
            lines.append("- 以下输入上次没有对应的结论或 coverage：\(uncovered.joined(separator: "、"))。逐条核对后成文、通过 attachments 并入已有主线条目，或给出有原文依据的 outOfScope/ephemeral。")
        }
        guard !lines.isEmpty else { return "" }
        return "\n上次未通过的具体原因（逐条修正，不要重复同样的问题）：\n" + lines.prefix(24).joined(separator: "\n")
    }

    func recordOverview(_ draft: Draft, prepared: Prepared, template: ReviewTemplate? = nil, alreadyRanked: Bool = false) -> String {
        func isSourceOnly(_ item: Draft.Item) -> Bool {
            item.evidence.allSatisfy { evidence in
                guard let entry = prepared.entries[evidence.id] else { return true }
                return !entry.knowledge.ownedByUser || entry.knowledge.kind == .reference
            }
        }
        let categoryByRowID = Dictionary((draft.coverage ?? []).compactMap { receipt -> (String, String)? in
            guard let category = receipt.category else { return nil }
            return (receipt.id, category)
        }, uniquingKeysWith: { first, _ in first })
        func category(of item: Draft.Item) -> String {
            let counts = item.evidence.compactMap { categoryByRowID[$0.id] ?? prepared.entries[$0.id]?.knowledge.category }
            if counts.contains("personal") { return "personal" }
            if counts.contains("learning") { return "learning" }
            if counts.contains("work") { return "work" }
            return "unclassified"
        }
        func rankScore(_ item: Draft.Item) -> (sectionRank: Int, daySpan: Int, statusRank: Int, sourceCount: Int) {
            let sectionRank: Int = switch item.section {
            case "progress": 3
            case "plans": 2
            case "open": 1
            default: 0
            }
            var days = Set<Date>()
            var bestStatus = 0
            for proof in item.evidence {
                guard let entry = prepared.entries[proof.id] else { continue }
                days.insert(entry.summary.day)
                let rank: Int = switch entry.knowledge.status {
                case "completed", "blocked": 3
                case "inProgress", "progressed": 2
                case "pending": 1
                default: 0
                }
                if rank > bestStatus { bestStatus = rank }
            }
            return (sectionRank, days.count, bestStatus, item.evidence.count)
        }
        let primaryItems = draft.items.filter { $0.section != "notes" && !isSourceOnly($0) }
        let base = primaryItems.isEmpty || alreadyRanked ? draft.items : primaryItems
        let ranked = alreadyRanked ? base : base.enumerated().sorted { lhs, rhs in
            let l = rankScore(lhs.element), r = rankScore(rhs.element)
            if l.sectionRank != r.sectionRank { return l.sectionRank > r.sectionRank }
            if l.daySpan != r.daySpan { return l.daySpan > r.daySpan }
            if l.statusRank != r.statusRank { return l.statusRank > r.statusRank }
            if l.sourceCount != r.sourceCount { return l.sourceCount > r.sourceCount }
            return lhs.offset < rhs.offset
        }.map(\.element)

        // For personal weekly reviews ("我的一周"), balance work, personal life/health, and learning
        // headlines instead of filling the entire 140-char overview with one project's dev items.
        let ordered: [Draft.Item]
        if template?.kind == .personal {
            var buckets: [String: [Draft.Item]] = [:]
            for item in ranked { buckets[category(of: item), default: []].append(item) }
            var picked: [Draft.Item] = []
            var pickedKeys = Set<String>()
            func take(_ key: String, max count: Int) {
                guard var list = buckets[key] else { return }
                var taken = 0
                while !list.isEmpty && taken < count {
                    let next = list.removeFirst()
                    let sig = next.section + "|" + next.title
                    if pickedKeys.insert(sig).inserted {
                        picked.append(next)
                        taken += 1
                    }
                }
                buckets[key] = list
            }
            take("work", max: 2)
            take("personal", max: 1)
            take("learning", max: 1)
            for item in ranked {
                let sig = item.section + "|" + item.title
                if pickedKeys.insert(sig).inserted { picked.append(item) }
            }
            ordered = picked
        } else {
            ordered = ranked
        }

        var headlines: [String] = []
        // Use short, complete statements for the local fallback. Never clip a negative
        // condition, and never give first-person attribution to reference material.
        let maxHeadlines = template?.kind == .personal ? 4 : 5
        for item in ordered {
            if headlines.count >= maxHeadlines { break }
            let sourceOnly = isSourceOnly(item)
            var title = sourceOnly ? item.title + RecallLocalization.both("（资料）", " (source)") : item.title
            if alreadyRanked && !sourceOnly {
                let concise = item.detail.count <= 48 && item.detail.hasSuffix("。")
                if concise && ThinkingEvidence.related(item.title, item.detail) { title = item.detail }
                else if item.section == "plans" && !title.hasPrefix("我") {
                    title = RecallLocalization.both("接下来计划", "Next, I plan to ") + title
                }
            }
            if (headlines + [title]).joined(separator: "；").count > 140 {
                if headlines.isEmpty { headlines.append(String(title.prefix(136))) }
                continue
            }
            headlines.append(title)
        }
        return Self.naturalOverview(headlines)
    }
}
