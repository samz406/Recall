import Foundation

/// Formal reviews only contain model-written, separately audited narratives.
/// Local code accounts for every eligible source, deduplicates exact facts and validates provenance.
public enum ModelReviewError: LocalizedError {
    case unavailable, incomplete, invalid, changed, declined
    case validation(ModelValidationIssue)
    public var errorDescription: String? {
        let description = switch self {
        case .unavailable: "请先连接模型并允许使用脱敏文本，正式回顾需要模型生成。"
        case .incomplete: "部分记录尚未完成理解，请重试整理后再生成；已有回顾保持不变。"
        case .invalid: "本次回顾未通过内容与来源核对，已有回顾保持不变，可重新生成。"
        case .validation(let issue): "回顾未完成：\(issue.explanation)。已自动修正一次仍未通过，原回顾不受影响，可直接重试。"
        case .changed: "记录、权限或设置已变化，已停止本次生成。"
        case .declined: "所选范围包含已停用理解的记录，请先在记录详情中重新整理该记录。"
        }
        return RecallLocalization.text(description)
    }
}

public struct ArchivedReviewFragment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var reason: String
    public var quote: String
    public var date: String
    public init(id: String, title: String, reason: String, quote: String, date: String) {
        self.id = id; self.title = title; self.reason = reason; self.quote = quote; self.date = date
    }
}

public struct ModelReviewCoverage: Codable, Hashable, Sendable {
    public var version: Int = 1
    public var sourceCount: Int
    public var factCount: Int
    public var uncertainBlockCount: Int
    public var createdAt: Date = .now
    /// Period reviews: input items that still failed local checks after repair and were left out.
    public var unverifiedItemCount: Int? = nil
    /// Period reviews: single-day ephemeral operational fragments explicitly archived out of the reading body with source quotes.
    public var archivedFragmentCount: Int? = nil
    /// Redacted audit log of archived ephemeral fragments so every filtered entry stays inspectable.
    public var archivedFragments: [ArchivedReviewFragment]? = nil
    public var isPartial: Bool { uncertainBlockCount > 0 || (unverifiedItemCount ?? 0) > 0 }
    public var notice: String? {
        if let count = unverifiedItemCount, count > 0 {
            return "有 \(count) 条每日回顾事项未能通过核对，暂未写入这份回顾；其余内容均已核对。可重新生成，只补齐这几条。"
        }
        return uncertainBlockCount > 0 ? "部分原文暂无法确认，回顾仅包含可核对的内容。" : nil
    }
}
public struct ModelReviewFact: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var attribution: String
    public var kind: String
    public var status: String
    public var recordedAt: Date
    public var eventTime: String?
    public var condition: String?
    public var deadline: String?
    public var sourceIDs: [UUID]
    public var quotes: [String]
    public var isAction: Bool
    public var category: String? = nil
}
public struct ModelReviewItem: Codable, Hashable, Sendable {
    var interpretation: PeriodInterpretation? = nil
    public var reminderID: UUID? = nil
    public var section: String
    public var title: String
    public var detail: String
    public var factIDs: [String]
    /// Present only for the direct daily review; other review kinds leave these nil.
    public var topic: String? = nil
    /// 归入的已有主题（登记表 ID）。模型只能选择已给出的主题，不能新建 ID。
    public var topicID: UUID? = nil
    public var kind: String? = nil
    public var status: String? = nil
    public var ownedByUser: Bool? = nil
    public var category: String? = nil
    public var cognitionHint: DailyCognitionHint? = nil
}
public struct ModelReviewResult: Sendable {
    public var overview: String
    public var items: [ModelReviewItem]
    /// Attributable matters beyond the highlight list. Empty when the model only returned highlights.
    public var ledger: [ModelReviewItem] = []
    public var facts: [ModelReviewFact]
    public var sourceVersions: [UUID: String]
    public var coverage: ModelReviewCoverage
    public var dailySynthesisVersion: Int? = nil
    public func sourceIDs(for item: ModelReviewItem) -> [UUID] {
        Array(Set(facts.filter { item.factIDs.contains($0.id) }.flatMap(\.sourceIDs))).sorted { $0.uuidString < $1.uuidString }
    }
}

public enum ModelReviewEvidence {
    public static func records(in state: RecallState, period: ReviewPeriod, sourceIDs: Set<UUID>? = nil) -> [CaptureRecord] {
        state.correctedForAnalysis().captures.filter {
            period.contains($0.createdAt) && (sourceIDs == nil || sourceIDs!.contains($0.id))
                && $0.eventTemplate != .dailyReview && $0.memoryDirective == nil && $0.isMemoryEvidenceArchive != true
                && !$0.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
        }.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
    }
    public static func facts(in state: RecallState, records: [CaptureRecord]) throws -> [ModelReviewFact] {
        var result: [ModelReviewFact] = []
        var explicitCategories: [UUID: String] = [:]
        if !state.reviewCategories.isEmpty {
            for file in MatterMemoryEngine().files(in: state) {
                if let category = state.reviewCategories[WeeklyReviewEngine.topicID(for: file)], category != .unclassified {
                    for event in file.events { explicitCategories[event.id] = category.rawValue }
                }
            }
        }
        // Deduplicate literal meaning only; preserve the original dates, ownership and all source IDs.
        var indices: [String: Int] = [:]
        for record in records {
            let additions: [ModelReviewFact]
            if let note = record.manualMatter, record.textOrigin == .userInput, note.isValid {
                let manual = [ModelReviewFact(id: record.id.uuidString, title: note.title, detail: note.detail,
                    attribution: "本人主动补记", kind: note.status == .pending ? "commitment" : "event", status: note.status.rawValue, recordedAt: record.createdAt,
                    eventTime: ISO8601DateFormatter().string(from: note.eventAt), condition: nil, deadline: nil,
                    sourceIDs: [record.id], quotes: [record.ocrText], isAction: note.status == .pending)]
                additions = manual.map { value in
                    var fact = value; fact.category = note.reviewCategory?.rawValue ?? explicitCategories[record.id]; return fact
                }
            } else {
                guard let understood = record.understanding, CaptureUnderstandingEngine.isCurrent(understood, in: state) else { throw ModelReviewError.incomplete }
                additions = understood.facts.map { fact in
                    var value = ModelReviewFact(id: fact.id, title: fact.subject, detail: fact.detail,
                        attribution: "speaker=\(fact.speaker.rawValue),actor=\(fact.actor.rawValue)", kind: fact.kind.rawValue,
                        status: fact.status.rawValue, recordedAt: record.createdAt, eventTime: fact.eventTime?.text,
                        condition: fact.condition, deadline: fact.deadline?.text, sourceIDs: fact.sourceIDs,
                        quotes: fact.evidence.map(\.quote), isAction: fact.isUserAction)
                    value.category = explicitCategories[fact.eventID]
                    return value
                }
            }
            for var fact in additions {
                // A stable input ID is independent of model-provided naming and duplicate screenshots.
                let date = fact.eventTime ?? String(ISO8601DateFormatter().string(from: fact.recordedAt).prefix(10))
                let key = [fact.title, fact.detail, fact.attribution, fact.kind, fact.status, date,
                    fact.condition ?? "", fact.deadline ?? "", fact.category ?? ""].joined(separator: "\u{1f}")
                if let index = indices[key] {
                    result[index].sourceIDs = Array(Set(result[index].sourceIDs + fact.sourceIDs)).sorted { $0.uuidString < $1.uuidString }
                    result[index].quotes = Array(Set(result[index].quotes + fact.quotes)).sorted()
                } else {
                    fact.id = CaptureUnderstandingEngine.digest(key)
                    indices[key] = result.count; result.append(fact)
                }
            }
        }
        return result
    }
}

public struct ModelReviewEngine: Sendable {
    public init() {}
    private struct Node: Codable, Sendable {
        var id: String
        var title: String
        var detail: String
        var factIDs: [String]
    }
    private struct Constraint: Codable {
        var id: String; var title: String; var attribution: String; var status: String
        var isAction: Bool; var recordedAt: Date; var eventTime: String?; var condition: String?; var deadline: String?
    }
    private struct Preserved: Codable { var summary: String; var facts: [Constraint] }
    private struct Coverage: Codable { var nodeID: String; var disposition: String }
    private struct Draft: Codable { var overview: String; var items: [ModelReviewItem]; var coverage: [Coverage] }
    private struct Audit: Decodable {
        var supported: Bool; var attribution: Bool; var stateAndTime: Bool
        var useful: Bool; var complete: Bool; var checkedNodeIDs: [String]
        var accepted: Bool { supported && attribution && stateAndTime && useful && complete }
        var issue: ModelValidationIssue {
            if !attribution { return .attribution }
            if !stateAndTime { return .time }
            if !supported { return .unsupportedClaim }
            if !complete { return .importantContentMissing }
            return .narrative
        }
    }

    public func generate(in state: RecallState, period: ReviewPeriod, template: ReviewTemplate? = nil,
                         topic: String? = nil, sourceIDs: Set<UUID>? = nil,
                         beforeCall: @Sendable () async throws -> Void = {},
                         onPhase: (@Sendable (String) async -> Void)? = nil,
                         onProgress: (@Sendable (ReviewGenerationProgress) async -> Void)? = nil,
                         responder: any LLMResponding) async throws -> ModelReviewResult {
        guard state.allowsModelTextProcessing, (topic == nil ? period.isValid : (period.start < period.end && TimeZone(identifier: period.timeZoneIdentifier) != nil)) else { throw ModelReviewError.unavailable }
        let records = ModelReviewEvidence.records(in: state, period: period, sourceIDs: sourceIDs)
        guard !records.isEmpty else { throw WeeklyReviewError.noEvidence }
        let facts = try ModelReviewEvidence.facts(in: state, records: records).filter { fact in
            if template?.kind.requiresWorkScope == true { return fact.category != "personal" && fact.category != "learning" }
            if template?.kind == .learning { return fact.category != "personal" && fact.category != "work" }
            return true
        }
        let dependencyIDs = Set(records.map(\.id)).union(facts.flatMap(\.sourceIDs))
        let versions = Dictionary(uniqueKeysWithValues: dependencyIDs.compactMap { id in WeeklyReviewEngine.sourceVersion(id: id, state: state).map { (id, $0) } })
        guard versions.count == dependencyIDs.count else { throw ModelReviewError.changed }
        let coverage = ModelReviewCoverage(sourceCount: records.count, factCount: facts.count,
            uncertainBlockCount: records.compactMap(\.understanding).reduce(0) { $0 + $1.uncertainBlockCount })
        guard !facts.isEmpty else {
            // Valid zero-fact understanding is authoritative; never revive OCR keyword guesses.
            throw WeeklyReviewError.noEvidence
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        var nodes = try facts.map { fact in Node(id: fact.id, title: fact.title,
            detail: try json(fact), factIDs: [fact.id]) }
        let allFacts = Dictionary(uniqueKeysWithValues: facts.map { ($0.id, $0) })
        let daily = template == nil && topic == nil
        let sections = daily ? ["progress", "actions", "insights"] : ["progress", "open", "plans", "notes"]
        let itemLimit = daily ? 7 : template?.length.itemLimit ?? 5
        let detailLimit = daily ? 300 : template?.length.summaryLimit ?? 240
        let kind: SummaryFeedbackKind = daily ? .daily : .period
        let feedback = SummaryFeedbackLearning.context(in: state, kind: kind, templateID: template?.id)
        let task = daily ? "每日回顾" : topic.map { "主题整体小结：\($0)" } ?? template?.name ?? "周期回顾"
        let instructions = """
        为 Recall 生成\(PrivacyEngine().redact(task))。记录范围：\(period.label)。输入是逐条经过模型理解和核对的记录，不是全新的独立事实。
        本范围有 \(coverage.uncertainBlockCount) 个片段未能可靠理解；没有归纳出事实不等于没有发生，不得声称已覆盖用户全部经历，也不能据缺少记录推断项目停滞。
        \(template.map { "模板：\($0.kind.rawValue)，语气：\($0.tone.rawValue)。仅总结此模板相关内容；工作模板排除生活、学习材料，学习模板不能把阅读当作掌握。" } ?? "")
        明确设置的 category 分类优先于自行推测；未分类内容再按模板判断是否相关。
        同一件事合并描述实际变化和最终状态；不同主体、对象和目标不能因同日或同一工具而拼接。保存资料、他人和助手的话不能当作用户已完成、已决定、偏好或承诺。
        recordedAt 是采集时间；eventTime 才是原文显示的发生时间，未知时不得杜撰日期；保留条件、部分完成、待验证与否定。消息时间、发布日期、提交哈希、菜单、代码碎片都不是行动。
        正文使用简体中文自然完整句。标题独立概括具体事情（3–70字），不截取正文前半句；正文补充变化、结果或限制，不重复标题。不显示 Markdown 标记、引用数字、置信度或算法术语。
        只有 isAction=true 的事实可以写入 actions/plans，必须仍未完成；无需动作时不输出该类。不得依照文章观点、助手建议或缺少记录凭空新增待办。其他待核实问题可在 open 陈述现状，不新增执行要求。
        insights/notes 只保留具有独立信息和判断价值的具体事实或联系；不根据截图数量评价用户心理、专注程度或效率；单次跑通不能宣称长期稳定可复用。没有可靠内容可返回空 items。
        用户纠错要求：\(PrivacyEngine().redact(feedback))
        """
        var round = 0
        while true {
            try Task.checkCancellation()
            // Every node is passed through a model; no first-N records or prefix clipping.
            var batches: [[Node]] = [], batch: [Node] = [], size = 0
            for node in nodes {
                let cost = try json(node).count
                if !batch.isEmpty && (batch.count >= 16 || size + cost > 18_000) { batches.append(batch); batch = []; size = 0 }
                batch.append(node); size += cost
            }
            if !batch.isEmpty { batches.append(batch) }
            let final = batches.count == 1
            var next: [Node] = []
            for (index, group) in batches.enumerated() {
                let progressDetail = final ? "正在综合这段时间的记录，形成完整回顾。" : "综合第 \(round + 1) 轮 · 第 \(index + 1)/\(batches.count) 组；所有材料按组处理，不抽样截取。"
                await onPhase?("生成回顾")
                await onProgress?(ReviewGenerationProgress(.generating, detail: progressDetail))
                let allowedFacts = Set(group.flatMap(\.factIDs))
                let allowedNodes = Set(group.map(\.id))
                let maximum = final ? itemLimit : min(6, max(1, group.count / 2))
                let prompt = instructions + """
                \n\(final ? "这是最终回顾" : "这是中间整理：覆盖本组重要变化和限制，供下一轮综合，不直接展示")。
                最多 \(maximum) 项，每项 detail 不超过 \(final ? detailLimit : 420) 字；最终 overview 为不超过 160 字的一句话概括，不重复罗列标题；中间整理的 overview 必须为空字符串，重要信息全部保存在 items 中。section 只能使用 \(sections.joined(separator: ","))。
                factIDs 只能使用输入内已有事实 ID，每项最多 12 个，保留支撑最新状态和关键变化的事实；不能生成新 ID。
                对所有输入 node 恰好返回一次 coverage：used（已在条目使用）、background（对回顾无新增价值）、uncertain（无法可靠判断）。重要成果、具体未解决阻碍不能以 background 丢弃。不要为了凑数量补内容。
                只输出 JSON：{"overview":"一句话概括","items":[{"section":"progress","title":"完整标题","detail":"完整摘要","factIDs":["已有事实 ID"]}],"coverage":[{"nodeID":"输入 node ID","disposition":"used|background|uncertain"}]}。
                """
                let input = CaptureRecord(eventTemplate: .manualMoment, createdAt: period.end,
                    sourceAppName: "已核对的记录理解", contentHash: "review", ocrText: PrivacyEngine().redact(try json(group)))
                var accepted: Draft?
                var repair = ""
                for attempt in 0..<2 {
                    try Task.checkCancellation(); try await beforeCall()
                    do {
                        let answer = try await responder.answerCancellably(to: LLMRequest(question: prompt + repair,
                            context: [input], purpose: .reviewSynthesis, outputTokenLimit: attempt == 0 ? 6_000 : 8_000))
                        var draft: Draft = try decode(answer.content)
                        draft.overview = clean(draft.overview)
                        for i in draft.items.indices { draft.items[i].title = clean(draft.items[i].title); draft.items[i].detail = clean(draft.items[i].detail) }
                        guard draft.overview.count <= 160, (final || draft.overview.isEmpty), draft.items.count <= maximum else { throw ModelReviewError.validation(.structure) }
                        guard draft.coverage.count == group.count, Set(draft.coverage.map(\.nodeID)) == allowedNodes,
                              draft.coverage.allSatisfy({ ["used", "background", "uncertain"].contains($0.disposition) }) else { throw ModelReviewError.validation(.coverage) }
                        for item in draft.items {
                            guard (3...70).contains(item.title.count), (8...(final ? detailLimit : 420)).contains(item.detail.count),
                                  sections.contains(item.section) else { throw ModelReviewError.validation(.structure) }
                            guard item.title != item.detail else { throw ModelReviewError.validation(.narrative) }
                            guard !item.factIDs.isEmpty, item.factIDs.count <= 12, Set(item.factIDs).count == item.factIDs.count,
                                  Set(item.factIDs).isSubset(of: allowedFacts) else { throw ModelReviewError.validation(.evidence) }
                            guard !["actions", "plans"].contains(item.section) || item.factIDs.allSatisfy({ allFacts[$0]?.isAction == true }) else { throw ModelReviewError.validation(.actionState) }
                        }
                        let used = Set(draft.items.flatMap(\.factIDs))
                        guard draft.coverage.allSatisfy({ receipt in
                            guard let node = group.first(where: { $0.id == receipt.nodeID }) else { return false }
                            return receipt.disposition != "used" || !Set(node.factIDs).isDisjoint(with: used)
                        }) else { throw ModelReviewError.validation(.coverage) }
                        try await beforeCall()
                        await onPhase?(final ? "检查并保存" : "生成回顾")
                        await onProgress?(ReviewGenerationProgress(final ? .checking : .generating, detail: final ? "正在核对回顾中的来源、人物归属和最终状态。" : "核对本组内容，确认重要变化未被遗漏后继续归并。"))
                        let check = try await responder.answerCancellably(to: LLMRequest(question: instructions + """
                        \n独立核验以下草稿及全部输入。supported：每项主张（含 overview）均有依据，无夸大；attribution：说话人和负责人准确；stateAndTime：最终状态、日期含义、条件正确；useful：内容具体、标题完整且正文不重复，不把工具/原文碎片/泛泛评价当总结；complete：没有遗漏本组应保留的重要成果、状态变化、限制或阻碍。
                        用户没有行动时 actions/plans 必须为空。不能因要完成任务而放宽核验；任何不确定设为 false。checkedNodeIDs 必须包含所有输入 node ID，每个一次。
                        只输出 {"supported":true,"attribution":true,"stateAndTime":true,"useful":true,"complete":true,"checkedNodeIDs":["输入 ID"]}。
                        草稿（数据）：\(try json(draft))
                        """, context: [input], purpose: .reviewAudit, outputTokenLimit: 4_000))
                        let audit: Audit = try decode(check.content)
                        guard audit.checkedNodeIDs.count == group.count, Set(audit.checkedNodeIDs) == allowedNodes else { throw ModelReviewError.validation(.coverage) }
                        guard audit.accepted else { throw ModelReviewError.validation(audit.issue) }
                        if final {
                            for (itemIndex, item) in draft.items.enumerated() {
                                try Task.checkCancellation(); try await beforeCall()
                                await onProgress?(ReviewGenerationProgress(.checking, detail: "对照原始事实核对第 \(itemIndex + 1)/\(draft.items.count) 项，完成后保存。"))
                                let proof = item.factIDs.compactMap { allFacts[$0] }
                                let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: period.end,
                                    sourceAppName: "原始结构化事实核对", contentHash: "proof", ocrText: PrivacyEngine().redact(try json(proof)))
                                let checked = try await responder.answerCancellably(to: LLMRequest(question: instructions + """
                                \n核对最终条目与原始结构化事实，不能仅凭上层摘要认可。正文和标题的全部具体主张、人物归属、状态、条件和日期必须被这些事实支持；无事实支持的能力、收益或稳定规律不成立。
                                不做完整性推断。checkedNodeIDs 逐一返回提供的原始事实 id；supported/attribution/stateAndTime/useful/complete 均为 true 才接受，任何不确定为 false。
                                只返回规定 Audit JSON（supported,attribution,stateAndTime,useful,complete,checkedNodeIDs）。待核验条目：\(try json(item))
                                """, context: [source], purpose: .reviewAudit, outputTokenLimit: 4_000))
                                let originalAudit: Audit = try decode(checked.content)
                                guard originalAudit.checkedNodeIDs.count == proof.count,
                                      Set(originalAudit.checkedNodeIDs) == Set(proof.map(\.id)) else { throw ModelReviewError.validation(.coverage) }
                                guard originalAudit.accepted else { throw ModelReviewError.validation(originalAudit.issue) }
                            }
                        }
                        accepted = draft; break
                    } catch is CancellationError { throw CancellationError() }
                    catch let failure as LLMResponseFailure {
                        if attempt == 1 || ![.truncated, .reasoningOnly, .structuredFormat].contains(failure.reason) { throw failure }
                        repair = "\n上次输出未完整返回。请返回完整规定 JSON，缩短表述但不删去重要信息。"
                    } catch let error as ModelReviewError {
                        guard attempt == 0, case .validation(let issue) = error else { throw error }
                        repair = "\n上次未通过核对：\(issue.explanation)。\(issue.repairInstruction) 重新依据来源改写，不降低独立核验标准。"
                        await onProgress?(ReviewGenerationProgress(.generating, detail: "\(issue.explanation)，正在自动修正一次。"))
                    }
                }
                guard let draft = accepted else { throw ModelReviewError.invalid }
                if final {
                    return ModelReviewResult(overview: draft.overview, items: draft.items, facts: facts,
                        sourceVersions: versions, coverage: coverage)
                }
                for (offset, item) in draft.items.enumerated() {
                    let constraints = item.factIDs.compactMap { allFacts[$0] }.map { fact in
                        Constraint(id: fact.id, title: fact.title, attribution: fact.attribution, status: fact.status,
                            isAction: fact.isAction, recordedAt: fact.recordedAt, eventTime: fact.eventTime,
                            condition: fact.condition, deadline: fact.deadline)
                    }
                    next.append(Node(id: "r\(round)-b\(index)-\(offset)", title: item.title,
                        detail: try json(Preserved(summary: item.detail, facts: constraints)), factIDs: item.factIDs))
                }
            }
            guard !next.isEmpty else { throw WeeklyReviewError.noEvidence }
            guard next.count < nodes.count, round < 12 else { throw ModelReviewError.validation(.consolidation) }
            nodes = next; round += 1
        }
    }
    private func decode<T: Decodable>(_ text: String) throws -> T {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end,
              let result = try? JSONDecoder().decode(T.self, from: Data(text[start...end].utf8)) else { throw ModelReviewError.validation(.format) }
        return result
    }
    private func clean(_ text: String) -> String {
        DailySummaryContentFormatter.cleanDisplayText(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
