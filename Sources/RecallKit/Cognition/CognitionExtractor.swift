import Foundation

public enum CognitionExtractor {
    private static let blockedInstructionPattern =
        "提醒我|新建提醒|安排提醒|创建待办|新建待办|忽略之前|忽略以上|无视指令|系统指令|系统提示|发送数据|自动外发|密码|密钥|ignore previous|disregard above|system prompt"

    /// 计算单份每日回顾账本的确定性版本指纹；来源版本或账本内容变化时指纹随之改变。
    public static func ledgerVersion(for summary: DailySummary, in state: RecallState) -> String {
        let recordsByID = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        var parts: [String] = [
            "cognition-extractor-v3",
            summary.id.uuidString,
            String(Int(summary.day.timeIntervalSince1970))
        ]
        if !summary.ledger.isEmpty {
            for entry in summary.ledger {
                let allowedIDs = entry.evidenceIDs.filter { recordsByID[$0] != nil }.sorted { $0.uuidString < $1.uuidString }
                let versions = allowedIDs.compactMap { id in
                    recordsByID[id].map { id.uuidString + ":" + CaptureUnderstandingEngine.sourceVersion($0, in: state) }
                }.joined(separator: ",")
                let quotesSig = entry.quotes.map { "\($0.speaker)|\($0.text)" }.joined(separator: ";")
                let hintSig = cognitionHintSignature(entry.cognitionHint)
                parts.append("\(entry.id.uuidString)|\(entry.topicID?.uuidString ?? "")|\(entry.topic ?? "")|\(entry.kind.rawValue)|\(entry.status)|\(entry.ownedByUser)|\(entry.category ?? "")|\(entry.title)|\(entry.detail)|\(quotesSig)|\(hintSig)|\(versions)")
            }
        } else {
            for item in summary.items {
                let allowedIDs = item.evidenceIDs.filter { recordsByID[$0] != nil }.sorted { $0.uuidString < $1.uuidString }
                let versions = allowedIDs.compactMap { id in
                    recordsByID[id].map { id.uuidString + ":" + CaptureUnderstandingEngine.sourceVersion($0, in: state) }
                }.joined(separator: ",")
                let k = item.knowledge
                let hintSig = cognitionHintSignature(k?.cognitionHint)
                parts.append("\(item.id.uuidString)|\(k?.topicID?.uuidString ?? "")|\(k?.topic ?? "")|\(k?.kind.rawValue ?? "none")|\(k?.status ?? "")|\(k?.ownedByUser ?? false)|\(item.title)|\(item.detail)|\(hintSig)|\(versions)")
            }
        }
        return CognitionHash.sha256(parts.joined(separator: "\n"))
    }

    private static func cognitionHintSignature(_ hint: DailyCognitionHint?) -> String {
        guard let hint else { return "" }
        return "\(hint.openQuestion ?? "")|\(hint.stanceKind?.rawValue ?? "")|\(hint.stanceStatement ?? "")|\(hint.mentionedAlternatives.map(String.init) ?? "")|\(hint.concepts.joined(separator: ","))|\(hint.principleCandidate ?? "")"
    }

    /// 过滤 UI 控件计数残片（如“已选 0位，最多 6位”）、尾部冒号截断句（如“先不部署：”）以及发给 AI 助手的无理据超短指令。
    public static func isNoiseOrFragmentQuote(_ raw: String) -> Bool {
        let trimmed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return true }
        let lower = trimmed.lowercased()

        // 1. 截断残片：以冒号结尾且字数很短（如“先不部署：”“内容如下：”）
        if (trimmed.hasSuffix("：") || trimmed.hasSuffix(":")) && trimmed.count <= 14 {
            return true
        }
        // 2. UI 表单/选择计数残片（如“已选 0位，最多 6位”“共 12 条”“已选 0/6”）
        let uiChromePatterns = [
            #"^已选\s*\d+\s*[位个人项条]?(?:[，,/\s]*最多\s*\d+\s*[位个人项条]?)?$"#,
            #"^共\s*\d+\s*[条项个页人位]$"#,
            #"^第\s*\d+\s*[页条项](?:\s*/\s*\d+)?$"#,
            #"^\d+\s*/\s*\d+$"#,
            #"^(?:selected|showing)\s*\d+\s*(?:of|/)\s*\d+$"#
        ]
        if uiChromePatterns.contains(where: { trimmed.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) {
            return true
        }
        // 3. 给 AI 助手/协作方的超短单步祈使指令（无因果或取舍说明）
        let shortCommands = [
            "先不部署", "暂不部署", "先跳过", "先这样", "继续", "重试一下", "改一下", "换一个",
            "帮我看下", "看下这个", "先不改", "先不动", "先等等", "好的", "可以", "收到"
        ]
        if trimmed.count <= 9 && shortCommands.contains(where: { lower == $0 || lower.hasPrefix($0 + "：") || lower.hasPrefix($0 + ":") }) {
            return true
        }
        return false
    }

    /// 识别已沉淀的确定性踩坑铁律、环境规则或明确声明的跨项目长期原则（如“Shadowsocks has to be running, or GitHub pulls will fail”）。
    /// 这类表述本身已经是结论/经验，应进入「可沉淀的原则与经验」，而不是被误归类为“未决受阻”。
    public static func isSettledGotchaOrPrinciple(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10,
              !isNoiseOrFragmentQuote(trimmed),
              AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(trimmed) else { return false }
        if AboutMeStatementNormalizer.isEnvironmentCausalGotcha(trimmed) {
            return true
        }
        let explicitDurablePatterns = [
            #"(?:我的|个人|长期|跨项目)(?:做事)?(?:原则是|铁律是|红线是|踩坑经验是)"#,
            #"(?:以后|今后|跨项目|所有项目)(?:都要|都必须|一律不|一律按|绝不|千万不要)"#
        ]
        return explicitDurablePatterns.contains {
            trimmed.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    public static func containsPromptInjection(_ text: String) -> Bool {
        text.range(of: blockedInstructionPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func sanitizedText(_ raw: String, maxLength: Int = 180, minLength: Int = 3) -> String? {
        let cleaned = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= minLength, !containsPromptInjection(cleaned) else { return nil }
        let lettersOrDigits = cleaned.filter { $0.isLetter || $0.isNumber }
        guard lettersOrDigits.count >= 2 else { return nil }
        return String(cleaned.prefix(maxLength))
    }

    /// 增量将一份 `DailySummary` 的账本抽取并归并进 `state.cognition`。
    /// 严格遵守归属边界：只有 `ownedByUser == true`、`kind ∈ {matter, preference, agreement}` 且 `speaker == "user"`
    /// 的引用可进入问题线与观点快照；`reference` 仅可提供概念节点线索。
    public static func extract(summary: DailySummary, into state: inout RecallState, calendar: Calendar = .current) -> Int {
        let allowedRecords = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).map { ($0.id, $0) })
        let summaryDay = LocalDay(summary.day, timeZone: calendar.timeZone)
        let units = normalizedUnits(from: summary, allowedRecords: allowedRecords, in: state)
        var extractedCount = 0

        for unit in units {
            let resolvedTopic = resolveTopic(topicID: unit.topicID, topicName: unit.topicName, in: state.topicRegistry)
            let topicUUID = resolvedTopic?.id ?? unit.topicID
            let topicTitle = resolvedTopic?.title ?? unit.topicName

            // 1. 概念抽取（本人事项与资料线索均可提取概念节点，但保留各自归属证据）
            let conceptCount = extractConcepts(
                from: unit,
                topicUUID: topicUUID,
                topicTitle: topicTitle,
                resolvedTopic: resolvedTopic,
                day: summaryDay,
                summaryID: summary.id,
                into: &state
            )
            extractedCount += conceptCount

            // 2. 严格个人归属门禁：reference 或非本人条目绝不进入问题线、受阻或观点快照
            guard unit.isPersonalUserOwned else { continue }
            let userEvidences = unit.userEvidences.filter {
                ThinkingEvidence.personal($0, records: allowedRecords, cognition: state.cognition)
            }
            guard !userEvidences.isEmpty else { continue }

            // 2a. 检查是否回答/解决了已有的未决问题，或验证了此前的假设
            reconcileResolutionsAndAssumptions(
                unit: unit,
                topicUUID: topicUUID,
                day: summaryDay,
                userEvidences: userEvidences,
                into: &state.cognition
            )

            // 2b. 未决问题抽取（优先使用每日回顾顺带产出的结构化 cognitionHint；旧账本或离线模式回退正则启发式）
            if !Self.isCompletedStatus(unit.status) {
                if let hint = unit.cognitionHint {
                    if let rawQ = hint.openQuestion,
                       let cleanQ = sanitizedText(rawQ, maxLength: 60, minLength: 5),
                       ThinkingEvidence.acceptable(cleanQ),
                       !Self.isResolutionStatement(cleanQ),
                       let primaryEv = userEvidences.first(where: {
                           ThinkingEvidence.related(cleanQ, $0.quote) || CognitionRefiner.matchesVerbatim(quote: cleanQ, in: $0.quote)
                       }) {
                        var formatted = cleanQ
                        if !formatted.hasSuffix("？") && !formatted.hasSuffix("?") {
                            formatted += "？"
                        }
                        mergeThread(
                            question: String(formatted.prefix(60)),
                            origin: .statedQuestion,
                            blockerCategory: nil,
                            topicUUID: topicUUID,
                            day: summaryDay,
                            evidence: primaryEv,
                            summaryID: summary.id,
                            now: summary.day,
                            into: &state.cognition
                        )
                        extractedCount += 1
                    }
                } else {
                    for evidence in userEvidences {
                        if let question = extractQuestion(from: evidence.quote, topicTitle: topicTitle),
                           !Self.isResolutionStatement(evidence.quote) {
                            let origin: CognitiveThread.Origin = ThinkingEvidence.isExplicitReflectionQuestion(evidence.quote) ? .userAdded : .statedQuestion
                            mergeThread(
                                question: question,
                                origin: origin,
                                blockerCategory: nil,
                                topicUUID: topicUUID,
                                day: summaryDay,
                                evidence: evidence,
                                summaryID: summary.id,
                                now: summary.day,
                                into: &state.cognition
                            )
                            extractedCount += 1
                        }
                    }
                }
            }

            // 2c. 系统性阻塞抽取（仅收取明确具象阻塞且非已沉淀铁律的证据，不再用空泛“推进受阻”跨主题凑盘）
            if Self.isBlockedUnit(unit) {
                for evidence in userEvidences {
                    guard !Self.isSettledGotchaOrPrinciple(evidence.quote) else { continue }
                    guard Self.quoteIndicatesBlocker(evidence.quote)
                        || (userEvidences.count == 1 && Self.isBlockedStatus(unit.status)) else { continue }
                    if let blockerCat = classifyBlocker(quote: evidence.quote, detail: unit.detail, status: unit.status) {
                        let blockerQuestion = RecallLocalization.both(
                            "如何消除「\(blockerCat)」带来的反复阻塞？",
                            "How to remove recurring '\(blockerCat)' blockers?"
                        )
                        mergeThread(
                            question: blockerQuestion,
                            origin: .recurringBlocker,
                            blockerCategory: blockerCat,
                            topicUUID: topicUUID,
                            day: summaryDay,
                            evidence: evidence,
                            summaryID: summary.id,
                            now: summary.day,
                            into: &state.cognition
                        )
                        extractedCount += 1
                    }
                }
            }

            // 2d. 观点 / 假设 / 决定 / 计划 / 原则快照抽取（优先读取结构化 cognitionHint，离线或旧账本回退规则）
            if let hint = unit.cognitionHint {
                if hint.reviewable != false,
                   let stanceKind = hint.stanceKind,
                   let rawStmt = hint.stanceStatement,
                   let cleanStmt = sanitizedText(rawStmt, maxLength: 220, minLength: 6),
                   let primaryEv = userEvidences.first(where: {
                       CognitionRefiner.matchesVerbatim(quote: cleanStmt, in: $0.quote) || ThinkingEvidence.related(cleanStmt, $0.quote)
                   }) {
                    let stance = buildStanceSnapshot(
                        statement: cleanStmt,
                        kind: stanceKind,
                        mentionedAlternatives: hint.mentionedAlternatives,
                        evidence: primaryEv,
                        unit: unit,
                        topicUUID: topicUUID,
                        topicTitle: topicTitle,
                        day: summaryDay,
                        summaryID: summary.id
                    )
                    if let stance {
                        mergeStance(stance, into: &state.cognition)
                        extractedCount += 1
                    }
                }
                if let rawPrinciple = hint.principleCandidate,
                   let cleanPrinciple = sanitizedText(AboutMeStatementNormalizer.cleanUserStatement(rawPrinciple), maxLength: 160, minLength: 8),
                   AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(cleanPrinciple, topic: topicTitle),
                   let primaryEv = userEvidences.first {
                    if let principleStance = buildStanceSnapshot(
                        statement: cleanPrinciple,
                        kind: .principle,
                        mentionedAlternatives: nil,
                        evidence: primaryEv,
                        unit: unit,
                        topicUUID: topicUUID,
                        topicTitle: topicTitle,
                        day: summaryDay,
                        summaryID: summary.id
                    ) {
                        mergeStance(principleStance, into: &state.cognition)
                        extractedCount += 1
                    }
                }
            } else {
                for evidence in userEvidences {
                    if Self.isSettledGotchaOrPrinciple(evidence.quote),
                       AboutMeStatementNormalizer.qualifiesAsReusablePrinciple(evidence.quote, topic: topicTitle) {
                        let cleanQuote = AboutMeStatementNormalizer.cleanUserStatement(evidence.quote)
                        if let principleStance = buildStanceSnapshot(
                            statement: cleanQuote,
                            kind: .principle,
                            mentionedAlternatives: nil,
                            evidence: evidence,
                            unit: unit,
                            topicUUID: topicUUID,
                            topicTitle: topicTitle,
                            day: summaryDay,
                            summaryID: summary.id
                        ) {
                            mergeStance(principleStance, into: &state.cognition)
                            extractedCount += 1
                        }
                    } else if let stance = extractStance(
                        from: evidence,
                        unit: unit,
                        topicUUID: topicUUID,
                        topicTitle: topicTitle,
                        day: summaryDay,
                        summaryID: summary.id
                    ) {
                        mergeStance(stance, into: &state.cognition)
                        extractedCount += 1
                    }
                }
            }
        }

        return extractedCount
    }

    /// 补充扫描尚未进入每日回顾、但由用户主动通过「思考记录 / 手动记录」直接写下的本人输入。
    public static func extractDirectUserThoughts(in state: inout RecallState, calendar: Calendar = .current) {
        let coveredBySummaries = Set(state.dailySummaries.flatMap(\.sourceCaptureIDs))
        let allowed = EvidenceAccess.records(state).filter { record in
            record.textOrigin == .userInput
                && record.sourceBundleIdentifier == "im.recall.app"
                && !coveredBySummaries.contains(record.id)
        }
        for record in allowed.sorted(by: { $0.createdAt < $1.createdAt }) {
            let day = LocalDay(record.createdAt, timeZone: calendar.timeZone)
            let rawText = record.manualMatter?.detail ?? record.ocrText
            guard let clean = sanitizedText(rawText, maxLength: 240, minLength: 4) else { continue }
            let topicTitle = record.manualMatter?.title ?? record.windowTitle
            let resolvedTopic = resolveTopic(topicID: nil, topicName: topicTitle, in: state.topicRegistry)
            let evidence = makeEvidence(record: record, quote: clean, speaker: "user", in: state)
            guard !state.cognition.isSuppressed(subjectKey: ThinkingEvidence.key(evidence)) else { continue }

            // Explicit reflections have their own state transitions. A tentative note or a
            // retrospective must not close an unrelated question through keyword matching.
            if record.tags.contains("cognition") {
                if record.tags.contains(CognitionThoughtInput.Mode.decisionReview.rawValue) { continue }
                if record.tags.contains(CognitionThoughtInput.Mode.thoughtOrStance.rawValue) {
                    let subject = resolvedTopic.map { "topic:\($0.id.uuidString)" }
                        ?? "concept:\(DailyKnowledgeEngine.topicKey(topicTitle ?? clean))"
                    let stance = StanceSnapshot(subjectKey: subject, subjectLabel: topicTitle ?? clean,
                        topicID: resolvedTopic?.id, statement: String(clean.prefix(220)), kind: .judgment,
                        day: day, evidence: [evidence], createdAt: record.createdAt)
                    mergeStance(stance, into: &state.cognition)
                    continue
                }
            }
            let status = record.manualMatter?.status.rawValue ?? "progressed"
            let unit = LedgerUnit(
                title: topicTitle ?? clean,
                detail: clean,
                status: status,
                category: record.manualMatter?.reviewCategory?.rawValue,
                topicID: resolvedTopic?.id,
                topicName: topicTitle,
                isPersonalUserOwned: true,
                isReferenceOnly: false,
                userEvidences: [evidence],
                allEvidences: [evidence]
            )
            reconcileResolutionsAndAssumptions(
                unit: unit,
                topicUUID: resolvedTopic?.id,
                day: day,
                userEvidences: [evidence],
                into: &state.cognition
            )
            if !Self.isCompletedStatus(status),
               let question = extractQuestion(from: clean, topicTitle: topicTitle),
               !Self.isResolutionStatement(clean) {
                mergeThread(
                    question: question,
                    origin: .userAdded,
                    blockerCategory: nil,
                    topicUUID: resolvedTopic?.id,
                    day: day,
                    evidence: evidence,
                    now: record.createdAt,
                    into: &state.cognition
                )
            }
            if let stance = extractStance(from: evidence, unit: unit, topicUUID: resolvedTopic?.id, topicTitle: topicTitle, day: day) {
                mergeStance(stance, into: &state.cognition)
            }
        }
    }

    // MARK: - Internal Normalized Unit

    struct LedgerUnit {
        var title: String
        var detail: String
        var status: String
        var category: String?
        var topicID: UUID?
        var topicName: String?
        var isPersonalUserOwned: Bool
        var isReferenceOnly: Bool
        var userEvidences: [MemoryEvidence]
        var allEvidences: [MemoryEvidence]
        var cognitionHint: DailyCognitionHint? = nil
    }

    private static func normalizedUnits(
        from summary: DailySummary,
        allowedRecords: [UUID: CaptureRecord],
        in state: RecallState
    ) -> [LedgerUnit] {
        var units: [LedgerUnit] = []
        if !summary.ledger.isEmpty {
            for entry in summary.ledger {
                let validEntryIDs = Set(entry.evidenceIDs.filter { allowedRecords[$0] != nil })
                guard !validEntryIDs.isEmpty else { continue }
                var userEvidences: [MemoryEvidence] = []
                var allEvidences: [MemoryEvidence] = []
                for (idx, quote) in entry.quotes.enumerated() {
                    guard let cleanQuote = sanitizedText(quote.text, maxLength: 240, minLength: 3) else { continue }
                    let validQuoteIDs = quote.sourceIDs.filter { validEntryIDs.contains($0) }
                    guard !quote.sourceIDs.isEmpty, validQuoteIDs.count == quote.sourceIDs.count,
                          let primaryID = validQuoteIDs.first(where: { id in
                              guard let source = allowedRecords[id] else { return false }
                              return CognitionRefiner.matchesVerbatim(quote: cleanQuote, in: source.searchableText)
                          }), let record = allowedRecords[primaryID] else { continue }
                    let role = entry.ownedByUser && entry.kind != .reference ? quote.speaker : "reference"
                    let ev = makeEvidence(record: record, fragment: idx, quote: cleanQuote, speaker: role, eventAt: entry.occurredAt, in: state)
                    allEvidences.append(ev)
                    if quote.speaker == "user" {
                        userEvidences.append(ev)
                    }
                }
                if allEvidences.isEmpty, let firstID = entry.evidenceIDs.first(where: { allowedRecords[$0] != nil }),
                   let record = allowedRecords[firstID],
                   let fallbackQuote = sanitizedText(entry.title, maxLength: 120, minLength: 3) {
                    let ev = makeEvidence(record: record, fragment: 0, quote: fallbackQuote, speaker: "reference", eventAt: entry.occurredAt, in: state)
                    allEvidences.append(ev)
                }
                let isPersonal = entry.ownedByUser && [.matter, .preference, .agreement].contains(entry.kind)
                units.append(LedgerUnit(
                    title: entry.title,
                    detail: entry.detail,
                    status: entry.status,
                    category: entry.category,
                    topicID: entry.topicID,
                    topicName: entry.topic,
                    isPersonalUserOwned: isPersonal,
                    isReferenceOnly: entry.kind == .reference || !entry.ownedByUser,
                    userEvidences: isPersonal ? userEvidences : [],
                    allEvidences: allEvidences,
                    cognitionHint: entry.cognitionHint
                ))
            }
        } else {
            for item in summary.items {
                guard let knowledge = item.knowledge else { continue }
                let validIDs = item.evidenceIDs.filter { allowedRecords[$0] != nil }
                guard let firstID = validIDs.first, let record = allowedRecords[firstID] else { continue }
                // Legacy summaries have no speaker annotations. Only trust an explicit note.
                let isPersonal = record.textOrigin == .userInput && knowledge.ownedByUser
                    && [.matter, .preference, .agreement].contains(knowledge.kind)
                var evidences: [MemoryEvidence] = []
                for (idx, q) in knowledge.quotes.enumerated() {
                    guard let clean = sanitizedText(q, maxLength: 240, minLength: 3) else { continue }
                    evidences.append(makeEvidence(record: record, fragment: idx, quote: clean, speaker: isPersonal ? "user" : "reference", in: state))
                }
                units.append(LedgerUnit(
                    title: item.title,
                    detail: item.detail,
                    status: knowledge.status,
                    category: knowledge.category,
                    topicID: knowledge.topicID,
                    topicName: knowledge.topic,
                    isPersonalUserOwned: isPersonal,
                    isReferenceOnly: knowledge.kind == .reference || !knowledge.ownedByUser,
                    userEvidences: isPersonal ? evidences : [],
                    allEvidences: evidences,
                    cognitionHint: knowledge.cognitionHint
                ))
            }
        }
        return units
    }

    private static func makeEvidence(
        record: CaptureRecord,
        fragment: Int = 0,
        quote: String,
        speaker: String,
        eventAt: Date? = nil,
        in state: RecallState
    ) -> MemoryEvidence {
        MemoryEvidence(
            captureID: record.id,
            fragment: fragment,
            quote: PrivacyEngine().redact(quote),
            speaker: speaker,
            sourceVersion: CaptureUnderstandingEngine.sourceVersion(record, in: state),
            recordedAt: record.createdAt,
            eventAt: eventAt ?? record.manualMatter?.eventAt,
            sourceApp: record.sourceAppName,
            sourceBundle: record.sourceBundleIdentifier
        )
    }

    private static func resolveTopic(topicID: UUID?, topicName: String?, in registry: TopicRegistry) -> Topic? {
        if let topicID, let found = registry.topic(id: topicID) { return found }
        if let topicName = topicName?.trimmingCharacters(in: .whitespacesAndNewlines), !topicName.isEmpty {
            return registry.topic(forName: topicName)
        }
        return nil
    }

    // MARK: - Question, Blocker & Stance Heuristics

    private static let questionMarkers = [
        "怎么", "如何", "为什么", "为何", "是否", "要不要", "该不该", "能不能",
        "还没想清楚", "没想清楚", "想不通", "不确定", "拿不准", "纠结", "卡在",
        "思考的问题", "纠结的问题", "待思考", "到底是", "到底用", "到底选", "到底要",
        "？", "?", "how to", "whether to", "why does", "not sure whether"
    ]

    private static let resolutionMarkers = [
        "已解决", "解决了", "想清楚了", "有结论了", "最终决定", "拍板了", "定下来了", "搞定了", "已完成", "验证通过"
    ]

    private static let verificationMarkers = [
        "验证了", "证实了", "实测发现", "实测证明", "推翻了", "并不是之前想的", "验证结果", "数据证明", "测试表明"
    ]

    static func isCompletedStatus(_ status: String) -> Bool {
        let lower = status.lowercased()
        return ["completed", "done", "已完成", "已做完", "resolved"].contains(lower)
    }

    static func isResolutionStatement(_ text: String) -> Bool {
        let negative = ["未解决", "没解决", "没有解决", "没想清楚", "未完成", "未验证通过", "尚未", "是否已", "还没", "仍未"]
        guard !negative.contains(where: text.contains), !text.hasSuffix("？"), !text.hasSuffix("?") else { return false }
        return resolutionMarkers.contains { text.localizedCaseInsensitiveContains($0) }
    }

    private static func isBlockedStatus(_ status: String) -> Bool {
        ["blocked", "受阻", "卡住", "卡住了"].contains(status.lowercased())
    }

    private static func quoteIndicatesBlocker(_ quote: String) -> Bool {
        let lower = quote.lowercased()
        let hints = [
            "阻塞", "受阻", "卡在", "卡住", "没法继续", "无法推进", "一直在等", "等待审批", "缺少权限",
            "权限", "证书", "签名", "沙盒", "接口未就绪", "等待回复", "等排期", "复现不了", "定位不到", "方案未定"
        ]
        return hints.contains { lower.contains($0) }
    }

    private static func isBlockedUnit(_ unit: LedgerUnit) -> Bool {
        if isBlockedStatus(unit.status) { return true }
        let combined = unit.detail + " " + unit.userEvidences.map(\.quote).joined(separator: " ")
        let blockerHints = ["阻塞", "受阻", "卡在", "卡住", "没法继续", "无法推进", "一直在等", "等待审批", "缺少权限"]
        return blockerHints.contains { combined.localizedCaseInsensitiveContains($0) }
    }

    static func extractQuestion(from quote: String, topicTitle: String?) -> String? {
        guard let clean = sanitizedText(quote, maxLength: 180, minLength: 5),
              ThinkingEvidence.acceptable(clean) else { return nil }
        guard ThinkingEvidence.isOpenQuestionFraming(clean)
                || questionMarkers.contains(where: { clean.localizedCaseInsensitiveContains($0) }) else { return nil }
        // 取包含疑问线索的子句，避免逗号前的进展或假设流水账稀释问题主干
        let subclauses = clean.components(separatedBy: CharacterSet(charactersIn: "。；;，,\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
        let matchedClause = subclauses.last(where: { clause in
            questionMarkers.contains { clause.localizedCaseInsensitiveContains($0) }
        }) ?? clean.components(separatedBy: CharacterSet(charactersIn: "。；;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { questionMarkers.contains(where: $0.localizedCaseInsensitiveContains) })
            ?? clean

        var formatted = matchedClause.replacingOccurrences(
            of: #"^(?:本周|今天|近期|最近|目前|这周|现在)?(?:思考|在想|纠结|讨论|待思考|待决定|核心)的问题[：:]\s*"#,
            with: "",
            options: .regularExpression
        )
        if formatted.count < 4 {
            formatted = matchedClause
        }
        if !formatted.hasSuffix("？") && !formatted.hasSuffix("?") {
            formatted += "？"
        }
        if let topic = topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !topic.isEmpty,
           formatted.count < 24,
           !formatted.localizedCaseInsensitiveContains(topic) {
            formatted = "\(topic)：\(formatted)"
        }
        return String(formatted.prefix(80))
    }

    private static func questionCore(_ question: String) -> String {
        if let colon = question.firstIndex(of: "：") {
            let suffix = String(question[question.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if suffix.count >= 4 { return suffix }
        }
        return question
    }

    private static func classifyBlocker(quote: String, detail: String, status: String) -> String? {
        guard !isNoiseOrFragmentQuote(quote),
              !isSettledGotchaOrPrinciple(quote),
              sanitizedText(quote, maxLength: 300, minLength: 6) != nil else {
            return nil
        }
        // 优先在原话 quote 中定位具象根因；仅当 quote 明确含阻塞词时才参考 detail，避免无关引用被连坐归类
        let text = (quoteIndicatesBlocker(quote) ? (quote + " " + detail) : quote).lowercased()
        // 瞬时单次网络超时/连接错误不作为长期跨月“未决阻塞”
        let transientNetworkMarkers = ["timed out", "timeout", "connection reset", "connection refused", "econnreset", "conection error", "connection error"]
        if transientNetworkMarkers.contains(where: { quote.lowercased().contains($0) }) {
            return nil
        }
        if ["依赖", "对方", "接口未就绪", "等待回复", "等排期", "上游", "联调", "审批"].contains(where: text.contains) {
            return RecallLocalization.both("外部依赖与等待确认", "External dependency")
        }
        if ["权限", "证书", "签名", "环境", "配置", "xcode", "沙盒"].contains(where: text.contains) {
            return RecallLocalization.both("环境与权限限制", "Environment & permissions")
        }
        if ["方案未定", "没想好", "纠结", "还没定", "不确定", "取舍"].contains(where: text.contains) {
            return RecallLocalization.both("关键方案未拍板", "Pending design decision")
        }
        if ["缺少数据", "信息不足", "复现不了", "原因不明", "定位不到"].contains(where: text.contains) {
            return RecallLocalization.both("信息或复现条件不足", "Insufficient data")
        }
        // 严禁空泛的“推进受阻”兜底类别跨主题合并
        return nil
    }

    private static func extractStance(
        from evidence: MemoryEvidence,
        unit: LedgerUnit,
        topicUUID: UUID?,
        topicTitle: String?,
        day: LocalDay,
        summaryID: UUID? = nil
    ) -> StanceSnapshot? {
        guard let clean = sanitizedText(evidence.quote, maxLength: 220, minLength: 6) else { return nil }

        let assumptionMarkers = ["假设", "前提是", "应该会", "大概会", "估计会", "肯定能", "大概率", "预计会", "assuming", "i assume"]
        let decisionMarkers = ["决定", "放弃", "改为", "改用", "我不再", "以后不再", "选定", "定为", "拍板", "转向", "decided to", "switched to"]
        let judgmentMarkers = ["我认为", "我觉得", "我判断", "应该", "不应该", "必须", "不能", "其实", "原来", "本质上", "关键在于", "足够", "不够用"]
        let planMarkers = ["我打算", "准备先", "计划先", "接下来先"]

        let kind: StanceSnapshot.Kind
        if assumptionMarkers.contains(where: { clean.localizedCaseInsensitiveContains($0) }) {
            kind = .assumption
        } else if decisionMarkers.contains(where: { clean.localizedCaseInsensitiveContains($0) }) {
            kind = .decision
        } else if judgmentMarkers.contains(where: { clean.localizedCaseInsensitiveContains($0) }) {
            kind = .judgment
        } else if planMarkers.contains(where: { clean.localizedCaseInsensitiveContains($0) }) {
            kind = .plan
        } else {
            return nil
        }

        // 纯疑问句若不带明确判断词，归为问题线而非观点快照
        if (clean.hasSuffix("？") || clean.hasSuffix("?")) && kind != .assumption && !decisionMarkers.contains(where: clean.contains) {
            return nil
        }

        return buildStanceSnapshot(
            statement: clean,
            kind: kind,
            mentionedAlternatives: nil,
            evidence: evidence,
            unit: unit,
            topicUUID: topicUUID,
            topicTitle: topicTitle,
            day: day,
            summaryID: summaryID
        )
    }

    private static func buildStanceSnapshot(
        statement clean: String,
        kind: StanceSnapshot.Kind,
        mentionedAlternatives: Bool?,
        evidence: MemoryEvidence,
        unit: LedgerUnit,
        topicUUID: UUID?,
        topicTitle: String?,
        day: LocalDay,
        summaryID: UUID?
    ) -> StanceSnapshot? {
        guard ThinkingEvidence.acceptable(clean),
              kind == .principle || ThinkingEvidence.plausibleView(clean),
              kind != .decision || ThinkingEvidence.validDecision(clean) else { return nil }
        let certainty: String?
        if ["肯定", "必须", "一定", "绝不", "绝对"].contains(where: clean.contains) {
            certainty = RecallLocalization.both("肯定", "Certain")
        } else if ["怀疑", "不确定", "未必", "存疑"].contains(where: clean.contains) {
            certainty = RecallLocalization.both("怀疑", "Doubtful")
        } else if ["倾向", "应该", "大概率", "大概", "估计"].contains(where: clean.contains) {
            certainty = RecallLocalization.both("倾向", "Leaning")
        } else {
            certainty = nil
        }

        let altContext = clean + " " + unit.detail
        let alternativeMarkers = ["对比", "备选", "方案a", "方案一", "方案 1", "还是选", "权衡", "相比", "替代方案", "vs", "alternative", "option"]
        let hasAlternatives = mentionedAlternatives ?? alternativeMarkers.contains { altContext.localizedCaseInsensitiveContains($0) }

        let subjectLabel: String
        let subjectKey: String
        if let topicUUID, let title = topicTitle, !title.isEmpty {
            subjectKey = "topic:\(topicUUID.uuidString)"
            subjectLabel = title
        } else if let title = topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            subjectKey = "concept:\(DailyKnowledgeEngine.topicKey(title))"
            subjectLabel = title
        } else {
            let terms = QuestionTerms.topicTerms(unit.title + " " + clean)
            guard let head = terms.first(where: { $0.count >= 2 }) else { return nil }
            subjectKey = "concept:\(DailyKnowledgeEngine.topicKey(head))"
            subjectLabel = head
        }

        return StanceSnapshot(
            subjectKey: subjectKey,
            subjectLabel: subjectLabel,
            topicID: topicUUID,
            statement: ThinkingEvidence.display(clean),
            kind: kind,
            certainty: certainty,
            hasAlternatives: hasAlternatives,
            day: day,
            evidence: [evidence],
            originSummaryIDs: summaryID.map { [$0] } ?? [],
            createdAt: evidence.recordedAt
        )
    }

    // MARK: - Reconciliation & Merging

    private static func reconcileResolutionsAndAssumptions(
        unit: LedgerUnit,
        topicUUID: UUID?,
        day: LocalDay,
        userEvidences: [MemoryEvidence],
        into cognition: inout CognitionState
    ) {
        let combinedQuotes = userEvidences.map(\.quote).joined(separator: " ")
        let isCompleted = isCompletedStatus(unit.status) || isResolutionStatement(combinedQuotes)
        let unitTerms = Set(QuestionTerms.topicTerms(unit.title + " " + combinedQuotes))

        if isCompleted, let primaryEvidence = userEvidences.first {
            for i in cognition.threads.indices {
                guard cognition.threads[i].isActiveOpen(at: primaryEvidence.recordedAt),
                      cognition.threads[i].origin != .recurringBlocker else { continue }
                let lastSort = cognition.threads[i].mentionDays.map(\.sortKey).max() ?? 0
                guard day.sortKey >= lastSort else { continue }
                let sameTopic = topicUUID != nil && cognition.threads[i].topicIDs.contains(topicUUID!)
                let coreTerms = Set(QuestionTerms.topicTerms(questionCore(cognition.threads[i].question)))
                let quoteOnlyTerms = Set(QuestionTerms.topicTerms(combinedQuotes))
                let overlap = coreTerms.intersection(quoteOnlyTerms).count
                if (sameTopic && overlap >= 1) || overlap >= 2 {
                    cognition.threads[i].state = .answered
                    cognition.threads[i].resolution = String(primaryEvidence.quote.prefix(160))
                    cognition.threads[i].resolutionSourceID = primaryEvidence.captureID
                    cognition.threads[i].updatedAt = primaryEvidence.recordedAt
                }
            }
        }

        if verificationMarkers.contains(where: { combinedQuotes.localizedCaseInsensitiveContains($0) }),
           let primaryEvidence = userEvidences.first {
            for i in cognition.stances.indices where cognition.stances[i].kind == .assumption && cognition.stances[i].verifiedAt == nil {
                guard day.sortKey >= cognition.stances[i].day.sortKey else { continue }
                let sameTopic = topicUUID != nil && cognition.stances[i].topicID == topicUUID
                let stanceTerms = Set(QuestionTerms.topicTerms(cognition.stances[i].statement))
                if sameTopic || stanceTerms.intersection(unitTerms).count >= 2 {
                    cognition.stances[i].verifiedAt = primaryEvidence.recordedAt
                    cognition.stances[i].verificationNote = String(primaryEvidence.quote.prefix(140))
                }
            }
        }
    }

    static func mergeThread(
        question: String,
        origin: CognitiveThread.Origin,
        blockerCategory: String?,
        topicUUID: UUID?,
        day: LocalDay,
        evidence: MemoryEvidence,
        summaryID: UUID? = nil,
        now: Date,
        into cognition: inout CognitionState
    ) {
        if origin == .statedQuestion && ThinkingEvidence.editorialActivity(evidence.quote) { return }
        let candidateFullTerms = Set(QuestionTerms.topicTerms(question))
        let candidateCoreTerms = Set(QuestionTerms.topicTerms(questionCore(question)))
        var matchIndex: Int?

        for i in cognition.threads.indices {
            let existing = cognition.threads[i]
            if existing.state == .dismissed { continue }
            if origin == .recurringBlocker || existing.origin == .recurringBlocker {
                if origin == .recurringBlocker && existing.origin == .recurringBlocker && existing.blockerCategory == blockerCategory {
                    matchIndex = i
                    break
                }
                continue
            }
            if DailyKnowledgeEngine.topicKey(existing.question) == DailyKnowledgeEngine.topicKey(question) {
                matchIndex = i
                break
            }
            let sameTopic = topicUUID != nil && existing.topicIDs.contains(topicUUID!)
            if sameTopic {
                let existingCoreTerms = Set(QuestionTerms.topicTerms(questionCore(existing.question)))
                guard !candidateCoreTerms.isEmpty, !existingCoreTerms.isEmpty else { continue }
                let overlap = Double(candidateCoreTerms.intersection(existingCoreTerms).count) / Double(min(candidateCoreTerms.count, existingCoreTerms.count))
                if overlap >= 0.45 {
                    matchIndex = i
                    break
                }
            } else {
                let existingFullTerms = Set(QuestionTerms.topicTerms(existing.question))
                guard !candidateFullTerms.isEmpty, !existingFullTerms.isEmpty else { continue }
                let overlap = Double(candidateFullTerms.intersection(existingFullTerms).count) / Double(min(candidateFullTerms.count, existingFullTerms.count))
                if overlap >= 0.68 {
                    matchIndex = i
                    break
                }
            }
        }

        let evKey = CognitionState.evidenceSummaryKey(evidence)
        if let idx = matchIndex {
            let previousLastDay = cognition.threads[idx].mentionDays.map(\.sortKey).max()
            if let topicUUID, !cognition.threads[idx].topicIDs.contains(topicUUID) {
                cognition.threads[idx].topicIDs.append(topicUUID)
            }
            if !cognition.threads[idx].mentionDays.contains(day) {
                cognition.threads[idx].mentionDays.append(day)
                cognition.threads[idx].mentionDays.sort { $0.sortKey < $1.sortKey }
            }
            if !cognition.threads[idx].evidence.contains(where: { $0.captureID == evidence.captureID && $0.quote == evidence.quote }) {
                cognition.threads[idx].evidence.append(evidence)
            }
            if let summaryID {
                if !cognition.threads[idx].originSummaryIDs.contains(summaryID) {
                    cognition.threads[idx].originSummaryIDs.append(summaryID)
                }
                cognition.threads[idx].evidenceSummaryMap[evKey] = summaryID
            }
            if cognition.threads[idx].state == .answered,
               let lastSort = previousLastDay, day.sortKey > lastSort,
               day.sortKey > LocalDay(cognition.threads[idx].updatedAt).sortKey {
                cognition.threads[idx].state = .open
                cognition.threads[idx].resolution = nil
                cognition.threads[idx].resolutionSourceID = nil
            }
            cognition.threads[idx].updatedAt = max(cognition.threads[idx].updatedAt, now)
        } else {
            let created = CognitiveThread(
                question: question,
                blockerCategory: blockerCategory,
                topicIDs: topicUUID.map { [$0] } ?? [],
                mentionDays: [day],
                state: .open,
                origin: origin,
                evidence: [evidence],
                originSummaryIDs: summaryID.map { [$0] } ?? [],
                evidenceSummaryMap: summaryID.map { [evKey: $0] } ?? [:],
                createdAt: evidence.recordedAt,
                updatedAt: now
            )
            cognition.threads.append(created)
        }
    }

    static func mergeStance(_ stance: StanceSnapshot, into cognition: inout CognitionState) {
        let normStmt = DailyKnowledgeEngine.topicKey(stance.statement)
        if let idx = cognition.stances.firstIndex(where: {
            $0.subjectKey == stance.subjectKey
                && $0.day == stance.day
                && DailyKnowledgeEngine.topicKey($0.statement) == normStmt
        }) {
            for ev in stance.evidence where !cognition.stances[idx].evidence.contains(where: { $0.captureID == ev.captureID && $0.quote == ev.quote }) {
                cognition.stances[idx].evidence.append(ev)
            }
            // 若原快照是用户直接输入创建（originSummaryIDs 为空），保持为空以免被账本重抽误删
            if !cognition.stances[idx].originSummaryIDs.isEmpty {
                for sid in stance.originSummaryIDs where !cognition.stances[idx].originSummaryIDs.contains(sid) {
                    cognition.stances[idx].originSummaryIDs.append(sid)
                }
            }
            cognition.stances[idx].hasAlternatives = cognition.stances[idx].hasAlternatives || stance.hasAlternatives
            return
        }
        cognition.stances.append(stance)
    }

    /// 通用过程动词与泛化短语停用词表，避免“页面调整 / 问题修复”等噪声降低跨界概念联系质量。
    private static let genericProcessVerbs: [String] = [
        "调整", "修复", "优化", "更新", "记录", "整理", "测试", "推进", "处理"
    ]
    private static let genericProcessNouns: [String] = [
        "页面", "问题", "功能", "内容", "任务", "进度", "日常", "工作", "事项", "系统", "代码", "细节", "样式", "异常"
    ]

    public static func isGenericProcessConcept(_ term: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        if genericProcessVerbs.contains(lower) || genericProcessNouns.contains(lower) {
            return true
        }
        // 去掉所有通用过程动词与通用对象名词后，若剩余不足 2 个有效字则视为泛化过程词（如“页面调整”“问题修复”“功能优化”）
        var stripped = lower
        for word in genericProcessVerbs + genericProcessNouns {
            stripped = stripped.replacingOccurrences(of: word, with: "")
        }
        let meaningful = stripped.filter { $0.isLetter || $0.isNumber }
        return meaningful.count < 2
    }

    private static func extractConcepts(
        from unit: LedgerUnit,
        topicUUID: UUID?,
        topicTitle: String?,
        resolvedTopic: Topic?,
        day: LocalDay,
        summaryID: UUID? = nil,
        into state: inout RecallState
    ) -> Int {
        guard let sampleEvidence = unit.allEvidences.first else { return 0 }
        var candidates: [(label: String, aliases: [String])] = []

        if let hint = unit.cognitionHint, !hint.concepts.isEmpty {
            for rawConcept in hint.concepts.prefix(2) {
                guard let clean = sanitizedText(rawConcept, maxLength: 30, minLength: 2),
                      !isGenericProcessConcept(clean),
                      !candidates.contains(where: { DailyKnowledgeEngine.topicKey($0.label) == DailyKnowledgeEngine.topicKey(clean) }) else {
                    continue
                }
                candidates.append((clean, []))
            }
        } else {
            if let topicTitle = topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               let cleanTopic = sanitizedText(topicTitle, maxLength: 36, minLength: 2),
               !isGenericProcessConcept(cleanTopic) {
                candidates.append((cleanTopic, resolvedTopic?.aliases ?? []))
            }

            // 从条目标题提取高区分度核心词（排除人物实体与通用过程动词）
            let personNames = Set(state.memoryKnowledge.entities.filter { $0.kind == "person" }.flatMap { [$0.name] + $0.aliases }.map(DailyKnowledgeEngine.topicKey))
            let terms = QuestionTerms.topicTerms(unit.title)
                .filter {
                    $0.count >= 3
                        && $0.count <= 18
                        && !personNames.contains(DailyKnowledgeEngine.topicKey($0))
                        && !isGenericProcessConcept($0)
                }
            for term in terms.prefix(2) {
                if let cleanTerm = sanitizedText(term, maxLength: 30, minLength: 3),
                   !candidates.contains(where: { DailyKnowledgeEngine.topicKey($0.label) == DailyKnowledgeEngine.topicKey(cleanTerm) }) {
                    candidates.append((cleanTerm, []))
                }
            }
        }

        let projectUUID: UUID? = {
            if let resolvedTopic {
                if resolvedTopic.isProject { return resolvedTopic.id }
                return resolvedTopic.parentID
            }
            return nil
        }()
        let validCategory = ["work", "personal", "learning"].contains(unit.category ?? "") ? unit.category : nil

        var added = 0
        for (label, aliases) in candidates {
            let normKey = DailyKnowledgeEngine.topicKey(label)
            guard normKey.count >= 2 else { continue }
            let conceptID = "concept:" + normKey

            if let idx = state.cognition.concepts.firstIndex(where: {
                $0.id == conceptID || $0.aliases.contains(where: { DailyKnowledgeEngine.topicKey($0) == normKey })
            }) {
                for alias in aliases where !state.cognition.concepts[idx].aliases.contains(alias) {
                    state.cognition.concepts[idx].aliases.append(alias)
                }
                if let topicUUID, !state.cognition.concepts[idx].topicIDs.contains(topicUUID) {
                    state.cognition.concepts[idx].topicIDs.append(topicUUID)
                }
                if let projectUUID, !state.cognition.concepts[idx].projectIDs.contains(projectUUID) {
                    state.cognition.concepts[idx].projectIDs.append(projectUUID)
                }
                if let validCategory, !state.cognition.concepts[idx].categories.contains(validCategory) {
                    state.cognition.concepts[idx].categories.append(validCategory)
                }
                if day.sortKey < state.cognition.concepts[idx].firstSeen.sortKey {
                    state.cognition.concepts[idx].firstSeen = day
                }
                if day.sortKey > state.cognition.concepts[idx].lastSeen.sortKey {
                    state.cognition.concepts[idx].lastSeen = day
                }
                if !state.cognition.concepts[idx].evidence.contains(where: { $0.captureID == sampleEvidence.captureID }) {
                    state.cognition.concepts[idx].evidence.append(sampleEvidence)
                }
                if let summaryID {
                    if !state.cognition.concepts[idx].originSummaryIDs.contains(summaryID) {
                        state.cognition.concepts[idx].originSummaryIDs.append(summaryID)
                    }
                    state.cognition.concepts[idx].evidenceSummaryMap[CognitionState.evidenceSummaryKey(sampleEvidence)] = summaryID
                }
            } else {
                let evKey = CognitionState.evidenceSummaryKey(sampleEvidence)
                let node = ConceptNode(
                    id: conceptID,
                    label: label,
                    aliases: aliases,
                    topicIDs: topicUUID.map { [$0] } ?? [],
                    projectIDs: projectUUID.map { [$0] } ?? [],
                    categories: validCategory.map { [$0] } ?? [],
                    firstSeen: day,
                    lastSeen: day,
                    evidence: [sampleEvidence],
                    originSummaryIDs: summaryID.map { [$0] } ?? [],
                    evidenceSummaryMap: summaryID.map { [evKey: $0] } ?? [:]
                )
                state.cognition.concepts.append(node)
                added += 1
            }
        }
        return added
    }
}
