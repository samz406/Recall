import Foundation
import RecallKit

/// Synthetic multi-project week. Frequent Atlas updates must not crowd out one-off work,
/// unlabelled work, or a daily reading item missing from its background ledger.
enum PeriodReviewCoverageVerification {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(errorDescription: message) }
    }
    private static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return value
    }
    private static func day(_ offset: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 19 + offset))!
    }
    private static var period: ReviewPeriod { ReviewPeriod(start: day(0), end: day(7), timeZoneIdentifier: "Asia/Shanghai") }

    private static func fixture() -> RecallState {
        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        for offset in 0..<5 {
            var items: [DailySummaryItem] = [], ledger: [DailyMatterLedgerEntry] = [], sources: [UUID] = []
            func append(_ topic: String, category: String?, highlightOnly: Bool = false, detail: String? = nil) {
                let text = detail ?? "\(topic)已核对第\(offset + 1)天的结果，保留边界条件且尚未发布。"
                let proofTexts: [String] = topic.hasPrefix("Vega") ? [text] + (1...6).map { "完整引用第\($0)段：Vega 边界条件与验证结果已经保留。" } + ["合成联络地址 fake.person@example.test"] : [text]
                let capture = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: day(offset).addingTimeInterval(36_000),
                    sourceAppName: "Synthetic Notes", contentHash: UUID().uuidString, ocrText: proofTexts.joined(separator: "\n"))
                state.captures.append(capture); sources.append(capture.id)
                let knowledge = DailyItemKnowledge(topic: topic, kind: .matter, status: "inProgress", ownedByUser: true,
                    quotes: proofTexts, category: category)
                let item = DailySummaryItem(section: .progress, title: topic + "已有验证进展", detail: text,
                    evidenceIDs: [capture.id], knowledge: knowledge)
                items.append(item)
                if !highlightOnly {
                    ledger.append(DailyMatterLedgerEntry(topic: topic, kind: .matter, status: "inProgress", section: "progress",
                        title: item.title, detail: text, ownedByUser: true,
                        quotes: proofTexts.map { DailyLedgerQuote(text: $0, sourceIDs: [capture.id], speaker: "user") },
                        evidenceIDs: [capture.id], occurredAt: capture.createdAt, category: category))
                }
            }
            // Fifteen Atlas entries versus seven other independent workstreams.
            for part in 0..<3 { append("Atlas 核心模块\(part + 1)", category: "work") }
            if offset == 1 { append("Nova 跑步活动接口", category: nil) }
            else { append("Nova 独立交付\(offset + 1)", category: "work") }
            if offset == 0 {
                append("Vega 地区列表", category: "personal")
                append("Lyra 前台权限", category: "learning", highlightOnly: true)
                append("LIFE-SYNTHETIC 合成家庭记录", category: "personal", detail: "陪同家人参加聚会，安排了餐食与往返行程。")
                append("LEARNING-SYNTHETIC 合成练习记录", category: "learning", detail: "完成了英语口语跟读练习，保留发音笔记。")
                append("Orion 待核对分类", category: "work", detail: "Orion 邻居聚会的出行与餐食已经安排，属于私人活动。")
                // Old daily items without semantic metadata stay visible as source-bound notes.
                let capture = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: day(offset).addingTimeInterval(40_000),
                    contentHash: UUID().uuidString, ocrText: "Cetus 服务公告：服务端将在维护窗口停用部分入口，需另行核实。")
                state.captures.append(capture); sources.append(capture.id)
                items.append(DailySummaryItem(section: .insights, title: "Cetus 服务维护公告", detail: capture.ocrText, evidenceIDs: [capture.id]))
            }
            var review = DailySummary(day: day(offset), content: "合成的每日回顾", sourceCaptureIDs: sources,
                todos: [], generationKind: .cloud, items: items)
            // Keep the archive's local day rather than the CI host's default timezone.
            review.day = day(offset); review.items = items; review.ledger = ledger; state.dailySummaries.append(review)
        }
        return state
    }

    private actor Model: LLMResponding {
        enum Mode { case complete, omitOnce, alwaysOmit, falseReceipt, unsupportedExclusion, invalidExclusion, referenceAsProgress, referenceAsPlan, completedAsPlan
            case wrapped, trailingComma, singleEvidence, missingCoverage, missingDetail, ambiguous, truncated }
        let mode: Mode
        var requests: [LLMRequest] = []
        init(_ mode: Mode = .complete) { self.mode = mode }
        func log() -> [LLMRequest] { requests }
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            requests.append(request)
            let rows = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
            let target: String? = request.question.contains("模板“我的一周”") ? nil : request.question.contains("模板“学习回顾”") ? "learning" : "work"
            var groups: [String: [[String: Any]]] = [:], coverage: [[String: Any]] = []
            for row in rows {
                let topic = row["topic"] as? String ?? (row["title"] as! String), id = row["id"] as! String
                // This synthetic model judges the fixture's actual subject, never the saved category.
                let actual = topic.hasPrefix("LIFE-") || topic.hasPrefix("Orion") ? "personal" : topic.hasPrefix("LEARNING-") ? "learning" : "work"
                if let target, actual != target {
                    coverage.append(["id": id, "disposition": "outOfScope", "category": actual,
                        "reason": mode == .invalidExclusion && topic.hasPrefix("Orion") ? "" : "原文记录的是其他用途的具体经历，不属于当前模板",
                        "quote": row["detail"]!])
                    continue
                }
                if mode == .unsupportedExclusion, topic.hasPrefix("Nova") {
                    coverage.append(["id": id, "disposition": "outOfScope", "category": "personal",
                        "reason": "尝试没有来源支持的排除", "quote": "没有出现在输入原文中的虚构引用"])
                    continue
                }
                let omitted = topic.hasPrefix("Nova") && (mode == .alwaysOmit || (mode == .omitOnce && requests.count == 1))
                if omitted { continue }
                coverage.append(["id": id, "disposition": "used", "category": actual])
                if mode == .falseReceipt, topic.hasPrefix("Nova") { continue }
                groups[topic.hasPrefix("Atlas") ? "Atlas 核心功能" : topic, default: []].append(row)
            }
            let completedAsPlan = mode == .completedAsPlan
            let referenceSection = mode == .referenceAsPlan ? "plans" : mode == .referenceAsProgress ? "progress" : "notes"
            let items = groups.keys.sorted().map { key -> [String: Any] in
                let reference = groups[key]!.allSatisfy { ($0["kind"] as? String)?.contains("reference") == true }
                let section = reference ? referenceSection : completedAsPlan && key.hasPrefix("Nova") ? "plans" : "progress"
                return ["section": section, "title": key + (reference ? "相关信息已记录" : "已完成阶段核对"),
                 "detail": reference ? "记录谈及服务维护安排，尚未核实实际影响，不表示用户已经完成该工作。" : key + "的验证结果已记录，边界条件保留，生产发布仍待确认。",
                 "evidence": groups[key]!.map { ["id": $0["id"]!, "quote": $0["title"]!] }]
            }
            let overview = mode == .referenceAsProgress || mode == .referenceAsPlan ? "用户已完成所有维护，后续工作已明确由用户处理。" : groups.isEmpty ? "所选内容中没有符合当前模板的事项。" : "各条事项的进展与当前状态均已按用途整理。"
            var value: [String: Any] = ["overview": overview,
                "items": items, "coverage": coverage]
            if mode == .missingCoverage && requests.count == 1 { value.removeValue(forKey: "coverage") }
            if mode == .missingDetail {
                var broken = items
                broken[0].removeValue(forKey: "detail"); broken[0]["synthetic-private-field"] = "must not enter diagnostics"
                value["items"] = broken
            }
            if mode == .singleEvidence {
                value["overview"] = NSNull()
                value["items"] = items.map { item -> [String: Any] in
                    var result = item
                    if let proof = item["evidence"] as? [[String: Any]], proof.count == 1 { result["evidence"] = proof[0] }
                    return result
                }
            }
            var text = String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
            if mode == .wrapped { text = "说明 {not-json}\n```json\n{\"result\":" + text + "}\n```\n结束 {ignored}" }
            if mode == .trailingComma { text = String(text.dropLast()) + ",}" }
            if mode == .ambiguous { text += "\n另一个版本\n" + text }
            if mode == .truncated { text = String(text.dropLast(10)) }
            return LLMAnswer(content: text, citedCaptureIDs: [])
        }
    }

    static func run() async throws {
        let state = fixture(), engine = PeriodReviewFromDaily()
        let prepared = try engine.prepare(in: state, period: period, template: ReviewTemplate(kind: .work))
        try expect(prepared.itemCount == 26 && prepared.dayCount == 5, "周报未合并完整账本和展示条目，或产生重复输入：\(prepared.itemCount)")
        try expect(prepared.titles().contains("Vega 地区列表") && prepared.titles().contains("Lyra 前台权限"), "缺失分类或只在每日展示中的事项在模型前消失")
        let gaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: period.end)
        try expect(gaps.reviewedDayCount == 5, "周期统计没有使用档案所在时区的每日回顾")
        for length in ReviewLength.allCases {
            var template = ReviewTemplate(kind: .work); template.length = length
            let probe = Model()
            let generated = try await engine.generate(in: state, period: period, template: template, responder: probe)
            let report = generated.draft.weeklyReport(period: period, template: template, scope: ReviewScope(), in: state)
            let requests = await probe.log(), sent = requests[0].context.map(\.ocrText).joined()
            try expect(requests.count == 1 && requests[0].purpose == .reviewSynthesis, "正常周报应由模型汇总每日回顾，而非本地摘句或先取前五条")
            try expect(sent.contains("LIFE-SYNTHETIC") && sent.contains("LEARNING-SYNTHETIC") && sent.contains("完整引用第6段"),
                "模型前仍按类别排除内容，或截掉第四条之后的引用")
            try expect(!sent.contains("fake.person@example.test"), "完整读取时漏掉文本脱敏")
            try expect(report.modelAssisted && report.dailySynthesisVersion == PeriodReviewFromDaily.synthesisVersion,
                "完整周期总结缺少模型或版本标记")
            try expect(report.items.count == 9 && report.digestRows.count == 9 && report.coveredDayCount == 5,
                "显示层仍裁掉第五项之后的独立工作，或遗漏记录日")
            try expect(report.markdown.contains("Vega") && report.markdown.contains("Lyra") && !report.markdown.contains("Orion") && !report.markdown.contains("LIFE-SYNTHETIC") && !report.markdown.contains("LEARNING-SYNTHETIC"), "模型分类后的事项或排除结果没有正确呈现")
            try expect(report.markdown.contains("Nova 跑步活动接口"), "带生活关键词的实际工作仍被本地规则排除")
            try expect(report.items.first(where: { $0.title.hasPrefix("Cetus") })?.section == .notes,
                "旧每日条目没有进入周报，或未知归属被升级为本人工作成果")
            let atlas = report.items.first { $0.title.hasPrefix("Atlas") }!
            try expect(atlas.excerpts.count == 15, "合并同一项目时只保留六或八条来源，导致前几天的内容丢失")
            let reopened = try JSONDecoder().decode(WeeklyReport.self, from: JSONEncoder().encode(report))
            try expect(reopened.digestRows.count == 9 && reopened.markdown == report.markdown,
                "重启或导出后重新套用旧的重点数量限制")
        }
        let repairing = Model(.omitOnce)
        let repaired = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: repairing)
        let repairedCalls = await repairing.log().count
        try expect(repairedCalls == 2 && repaired.draft.items.count == 9, "遗漏工作主线没有触发补齐与重新核对")
        let repairRows = try JSONSerialization.jsonObject(with: Data((await repairing.log())[1].context[0].ocrText.utf8)) as! [[String: Any]]
        try expect(repairRows.count == 5 && repairRows.allSatisfy { ($0["topic"] as? String)?.hasPrefix("Nova") == true },
            "补齐遗漏仍然把已通过的整周内容重新发给模型")
        // Persistent omissions keep the verified majority as an explicitly partial review: failed
        // inputs are counted, never claimed, and no conclusion is attached to them.
        for mode in [Model.Mode.alwaysOmit, .falseReceipt, .unsupportedExclusion, .invalidExclusion] {
            let partial = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: Model(mode)).draft
            let report = partial.weeklyReport(period: period, template: ReviewTemplate(kind: .work), scope: ReviewScope(), in: state)
            let failedRows = mode == .invalidExclusion ? "Orion" : "Nova"
            try expect((partial.coverage.unverifiedItemCount ?? 0) > 0 && partial.coverage.isPartial && partial.coverage.notice != nil
                && report.modelCoverage?.notice?.contains("未能通过核对") == true
                && !partial.items.contains { $0.title.hasPrefix(failedRows) } && partial.items.contains { $0.title.hasPrefix("Atlas") },
                "遗漏、假覆盖回执或无依据排除被当作完整周报保存，或丢掉了已核对的其他工作：\(mode)")
        }
        // A review missing most of its inputs is not saved, even as partial.
        var mostlyNova = state
        for index in mostlyNova.dailySummaries.indices {
            for row in mostlyNova.dailySummaries[index].ledger.indices { mostlyNova.dailySummaries[index].ledger[row].topic = "Nova 合成\(index)-\(row)" }
            for item in mostlyNova.dailySummaries[index].items.indices { mostlyNova.dailySummaries[index].items[item].knowledge?.topic = "Nova 合成\(index)-\(item)" }
        }
        do {
            _ = try await engine.generate(in: mostlyNova, period: period, template: ReviewTemplate(kind: .work), responder: Model(.alwaysOmit))
            throw Failure(errorDescription: "大部分事项未通过核对时仍保存了部分周报")
        } catch ModelReviewError.validation { }
        try await verifyAttributionRecovery(state, engine: engine)
        try await verifyDailySourceWithdrawal(state, engine: engine)
        try await verifyOutputRecovery(state, engine: engine)
        try await verifyLargeArchivePreflight(state, engine: engine)
        try await verifyModelClassification(state, engine: engine)
        try await verifyStructuralFilters(state, engine: engine)
        try await verifyLiveCompletionTopicAliasAndMainlineOrdering(engine: engine)
        try await verifyWeeklyQualityImprovements(engine: engine)
        // A selected mislabelled topic is not filtered with its historical personal category.
        let file = DailyKnowledgeEngine().matterFiles(in: state).first { $0.title == "Vega 地区列表" }!
        let scope = ReviewScope(topicIDs: [WeeklyReviewEngine.topicID(for: file)])
        let scoped = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .project), scope: scope,
            topicKeys: [DailyKnowledgeEngine.topicKey(file.title)], responder: Model())
        try expect(scoped.draft.items.count == 1 && scoped.draft.items[0].title.hasPrefix("Vega"), "指定误分类工作主题的范围没有传入模型准备过程")
        var changed = state
        changed.dailySummaries[0].items[0].detail += "更正后的每日展示内容。"
        try expect(DailyKnowledgeEngine().fingerprint(in: state, includingHighlights: true) != DailyKnowledgeEngine().fingerprint(in: changed, includingHighlights: true),
            "生成中每日展示内容变化没有进入并发校验")
        print("PASS: complete period synthesis covers all daily ledger/reading items and workstreams, model classification, >5 rendered/exported items, 15 merged sources, omission repair/rejection and scoped mislabelled topics and fully model-led classification")
    }

    private static func verifyLiveCompletionTopicAliasAndMainlineOrdering(engine: PeriodReviewFromDaily) async throws {
        var state = RecallState()
        state.privacy.cloudUseEnabled = true
        let canonicalTopic = Topic(id: UUID(), title: "二代清结算网关改造", aliases: ["R2 网关联调"])
        state.topicRegistry = TopicRegistry(topics: [canonicalTopic])

        let remID = UUID()
        let d1 = day(0), d2 = day(1), d3 = day(2)
        let cap1 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(3_600), contentHash: "sync-1", ocrText: "推进 R2 网关联调第一阶段")
        let cap2 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d2.addingTimeInterval(3_600), contentHash: "sync-2", ocrText: "完成二代清结算网关压测校验")
        let cap3 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d3.addingTimeInterval(3_600), contentHash: "sync-3", ocrText: "周五前补齐压测报告归档")
        state.captures = [cap1, cap2, cap3]
        state.reminders = [
            ReminderCandidate(id: remID, title: "补齐压测报告归档", detail: "", dueAt: d3.addingTimeInterval(7_200), sourceCaptureIDs: [cap3.id], confidence: 1.0, status: .completed)
        ]

        func makeDay(_ d: Date, cap: CaptureRecord, topic: String, status: String, rem: UUID? = nil) -> DailySummary {
            let itemTitle = topic + "事项记录"
            var k = DailyItemKnowledge(topic: topic, kind: .matter, status: status, ownedByUser: true, quotes: [cap.ocrText], category: "work")
            k.reminderID = rem
            let item = DailySummaryItem(section: rem == nil ? .progress : .actions, title: itemTitle, detail: cap.ocrText, evidenceIDs: [cap.id], knowledge: k)
            var s = DailySummary(day: d, content: cap.ocrText, sourceCaptureIDs: [cap.id], todos: [], generationKind: .cloud, items: [item])
            s.day = d
            s.items = [item]
            s.ledger = [DailyMatterLedgerEntry(topic: topic, kind: .matter, status: status, section: rem == nil ? "progress" : "actions", title: itemTitle, detail: cap.ocrText, ownedByUser: true, quotes: [DailyLedgerQuote(text: cap.ocrText, sourceIDs: [cap.id], speaker: "user")], evidenceIDs: [cap.id], occurredAt: cap.createdAt, category: "work")]
            return s
        }
        state.dailySummaries = [
            makeDay(d1, cap: cap1, topic: "R2 网关联调", status: "inProgress"),
            makeDay(d2, cap: cap2, topic: "二代清结算网关改造", status: "inProgress"),
            makeDay(d3, cap: cap3, topic: "压测报告归档", status: "pending", rem: remID)
        ]

        let prepared = try engine.prepare(in: state, period: period, template: ReviewTemplate(kind: .work))
        try expect(prepared.titles().filter({ $0 == "二代清结算网关改造" }).count == 2, "跨日曾用名主题未通过 TopicRegistry 归一为标准主题名")

        actor MainlineProbe: LLMResponding {
            var seenStatusByTitle: [String: String] = [:]
            func statuses() -> [String: String] { seenStatusByTitle }
            func answer(to request: LLMRequest) async throws -> LLMAnswer {
                let rows = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
                for r in rows {
                    if let t = r["title"] as? String, let st = r["status"] as? String {
                        seenStatusByTitle[t] = st
                    }
                }
                let gatewayRows = rows.filter { ($0["topic"] as? String) == "二代清结算网关改造" }
                let archiveRows = rows.filter { ($0["topic"] as? String) == "压测报告归档" }
                // Deliberately emit the 1-day minor item FIRST and also misplace the completed reminder into "plans"
                let out: [String: Any] = [
                    "overview": "本周推进二代清结算网关改造压测并完成报告归档。",
                    "items": [
                        [
                            "section": "progress",
                            "title": "单日核对记录",
                            "detail": "推进网关联调第一阶段并记录初步参数。",
                            "evidence": [["id": gatewayRows[0]["id"]!, "quote": gatewayRows[0]["title"]!]]
                        ],
                        [
                            "section": "progress",
                            "title": "连续推进二代清结算网关改造与压测",
                            "detail": "跨两天完成网关联调与压测校验，性能指标达标。",
                            "evidence": gatewayRows.map { ["id": $0["id"]!, "quote": $0["title"]!] }
                        ],
                        [
                            "section": "plans",
                            "title": "补齐压测报告归档",
                            "detail": "周五前补齐压测报告归档并同步团队。",
                            "evidence": archiveRows.map { ["id": $0["id"]!, "quote": $0["title"]!] }
                        ]
                    ],
                    "coverage": rows.map { ["id": $0["id"]!, "disposition": "used", "category": "work"] }
                ]
                return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
            }
        }

        let probe = MainlineProbe()
        let generated = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: probe)
        let statuses = await probe.statuses()
        try expect(statuses["压测报告归档事项记录"] == "completed", "已在提醒中完成的待办未在周报准备时同步为 completed")
        try expect(!generated.draft.items.contains(where: { $0.section == "plans" }), "已完成的提醒仍留在了周报的后续安排中")
        try expect(generated.draft.overview == "本周推进二代清结算网关改造压测并完成报告归档。", "已完成待办降级时误破坏了模型生成的通顺周报导语")
        let progressItems = generated.draft.items.filter { $0.section == "progress" }
        try expect(progressItems.first?.title == "连续推进二代清结算网关改造与压测", "跨多日核心主线未能优先排在单日零星事项之前")
    }

    private static func verifyLargeArchivePreflight(_ fixture: RecallState, engine: PeriodReviewFromDaily) async throws {
        var state = fixture
        // Persist this fixture as a current model-validated daily review. Legacy insight cleanup
        // intentionally removes its synthetic announcement; that migration is not this benchmark.
        for i in state.dailySummaries.indices {
            let marker: [String: Any] = ["version": 1, "sourceCount": state.dailySummaries[i].sourceCaptureIDs.count,
                "factCount": state.dailySummaries[i].items.count, "uncertainBlockCount": 0, "createdAt": Date.now.timeIntervalSinceReferenceDate]
            state.dailySummaries[i].modelCoverage = try JSONDecoder().decode(ModelReviewCoverage.self,
                from: JSONSerialization.data(withJSONObject: marker))
        }
        let decoy = String(repeating: "合成的范围外历史记录，不属于这次周报。", count: 80)
        for i in state.captures.count..<6_333 {
            state.captures.append(CaptureRecord(eventTemplate: .workCheckpoint, createdAt: period.start.addingTimeInterval(-100_000),
                contentHash: "synthetic-outside-\(i)", ocrText: decoy))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("period-preflight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = try RecallStorage(rootURL: root)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(state).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let snapshot = await store.snapshot()
        // DailySummary decodes in the archive host's local calendar. Keep this storage/performance
        // fixture in that same calendar; the separate in-memory tests exercise Asia/Shanghai scope.
        let archiveStart = Calendar.current.startOfDay(for: period.start)
        let archivePeriod = ReviewPeriod(start: archiveStart, end: archiveStart.addingTimeInterval(7 * 86_400),
            timeZoneIdentifier: Calendar.current.timeZone.identifier)
        let started = Date.now
        let prepared = try engine.prepare(in: snapshot, period: archivePeriod, template: ReviewTemplate(kind: .work))
        for _ in 0..<3 { try await store.validateDailyDerivedReview(snapshot) }
        let elapsed = Date.now.timeIntervalSince(started)
        try expect(prepared.itemCount == 26 && prepared.sourceVersions.count == fixture.captures.count && elapsed < 10,
            "6,333 条档案准备异常：\(prepared.itemCount) 项、\(prepared.sourceVersions.count)/\(fixture.captures.count) 来源、\(elapsed)s")
        var unrelated = snapshot
        unrelated.captures.append(CaptureRecord(eventTemplate: .workCheckpoint, contentHash: "unrelated", ocrText: "另一条无关新记录"))
        try await store.validateDailyDerivedReview(unrelated)
        var displayOnly = snapshot
        displayOnly.captures[0].summary = "后台更新的展示摘要，不改变原文或理解。"
        displayOnly.captures[0].tags = ["合成展示标签"]
        try await store.validateDailyDerivedReview(displayOnly)
        for mutation in 0..<3 {
            var changed = snapshot
            if mutation == 0 { changed.dailySummaries[0].items[0].detail += "修正每日展示结论。" }
            if mutation == 1 { changed.captures[0].ocrText += "来源已经更正。" }
            if mutation == 2 { changed.captures.removeFirst() }
            do {
                try await store.validateDailyDerivedReview(changed)
                throw Failure(errorDescription: "快速核对漏掉每日内容、原文修改或来源删除")
            } catch ModelReviewError.changed { }
        }
        let generated = try await engine.generate(in: snapshot, period: archivePeriod, template: ReviewTemplate(kind: .work), responder: Model())
        let report = generated.draft.weeklyReport(period: archivePeriod, template: ReviewTemplate(kind: .work), scope: ReviewScope(), in: snapshot)
        let saved = try await store.commitWeeklyReportMeasured(report)
        let after = await store.snapshot()
        let dbSize = (try? FileManager.default.attributesOfItem(atPath: storage.primaryDatabaseURL.path)[.size] as? NSNumber)?.intValue ?? 0
        try expect(saved.metrics.sourceCheckMilliseconds < 2_500 && saved.metrics.totalMilliseconds < 15_000
            && dbSize > 10_000_000 && saved.metrics.archiveBytes > 0 && saved.metrics.archiveBytes < 2_000_000,
            "实际大档案保存仍重建整库知识或未测量完整持久化：dbSize=\(dbSize) \(saved.metrics.diagnosticMetadata)")
        try expect(after.captures == snapshot.captures && after.dailySummaries == snapshot.dailySummaries
            && saved.report.digestRows.count == 9 && saved.report.readingRows.count == 8
            && saved.report.supplementaryRows.count == 1 && saved.report.supplementaryMarkdown.contains("Cetus")
            && !saved.report.markdown.contains("Cetus"), "保存或正文简化丢掉了来源，或把补充记录继续混入工作周报")
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let reopenedReport = await reopened.snapshot().weeklyReports.first { $0.id == saved.report.id }
        try expect(reopenedReport?.markdown == saved.report.markdown
            && reopenedReport?.supplementaryMarkdown == saved.report.supplementaryMarkdown, "大档案重启后丢掉正文或来源记录")
        print("PASS: 6,333-record archive prepares/checks in \(Int(elapsed * 1000))ms and commits a real \(saved.metrics.archiveBytes)-byte archive in \(saved.metrics.totalMilliseconds)ms (sources \(saved.metrics.sourceCheckMilliseconds), encode \(saved.metrics.encodeMilliseconds), write \(saved.metrics.writeMilliseconds)); sources, notes and reopen remain intact")
    }

    private static func verifyOutputRecovery(_ state: RecallState, engine: PeriodReviewFromDaily) async throws {
        for mode in [Model.Mode.wrapped, .trailingComma, .singleEvidence] {
            let probe = Model(mode)
            let generated = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: probe)
            let calls = await probe.log().count
            try expect(calls == 1 && generated.draft.items.count == 9, "JSON 包装或单条字段形态仍触发整周重跑或丢失内容")
        }
        let withoutCoverage = Model(.missingCoverage)
        let repaired = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: withoutCoverage)
        let requests = await withoutCoverage.log()
        let sizes = try requests.map { try (JSONSerialization.jsonObject(with: Data($0.context[0].ocrText.utf8)) as! [Any]).count }
        try expect(sizes == [26, 24, 2] && repaired.draft.items.count >= 9,
            "缺少核对回执没有分组由模型补齐所有输入，或再次丢弃第五项之后的事项")
        for mode in [Model.Mode.missingDetail, .ambiguous, .truncated] {
            let probe = Model(mode)
            do {
                _ = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: probe)
                throw Failure(errorDescription: "缺少事实字段、多个报告或被截断的回答仍被保存")
            } catch let error as PeriodReviewOutputFailure {
                let calls = await probe.log().count
                try expect(calls == 2 && !error.detail.contains("synthetic-private"), "格式失败未封顶或泄露模型字段")
                if mode == .missingDetail { try expect(error.reason == .missingField && error.field.contains("detail"), "格式失败没有定位必需字段") }
                if mode == .ambiguous { try expect(error.reason == .ambiguous, "两个完整模型版本被静默选取") }
            }
        }
        print("PASS: period output recovery accepts wrappers/singleton evidence/trailing commas in one call, patches only five omitted inputs or bounded 24+2 coverage batches, and rejects missing fields, ambiguity and truncation with safe diagnostics")
    }
    private static func verifyAttributionRecovery(_ state: RecallState, engine: PeriodReviewFromDaily) async throws {
        for mode in [Model.Mode.referenceAsProgress, .referenceAsPlan] {
            let probe = Model(mode)
            let generated = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: probe)
            let result = generated.draft
            let report = result.weeklyReport(period: period, template: ReviewTemplate(kind: .work), scope: ReviewScope(), in: state)
            guard let sourceItem = result.items.first(where: { $0.title.hasPrefix("Cetus") }),
                  let note = report.digestRows.first(where: { $0.item.title.hasPrefix("Cetus") }) else {
                throw Failure(errorDescription: "归属不明的来源内容在恢复时丢失")
            }
            let log = await probe.log()
            try expect(log.count == 1 && generated.metrics.modelCalls == 1, "来源条目的栏目不一致仍触发整份周报二次生成")
            try expect(sourceItem.section == "notes" && sourceItem.kind == "reference" && sourceItem.ownedByUser == false
                && note.item.section == .notes && note.action == nil, "来源记录变成了用户成果或个人待办")
            try expect(note.isSourceOnly && !note.title.hasPrefix("相关记录：") && !note.summary.hasPrefix("来源记录提到：")
                && report.supplementaryMarkdown.contains("（资料记录）") && !report.markdown.contains("Cetus")
                && !report.overview.contains("用户已完成"),
                "来源记录仍带机械前缀、缺少资料标识，或概览仍声称归属不明的事情由用户完成")
            let facts = result.facts.filter { sourceItem.factIDs.contains($0.id) }
            try expect(!facts.isEmpty && facts.allSatisfy { $0.kind == "reference" && !$0.isAction && $0.attribution == "speaker=unknown" },
                "底层来源仍被记录为本人行动或确定他人身份")
            try expect(report.digestRows.count == 9 && report.items.first(where: { $0.title.hasPrefix("Atlas") })?.section == .progress,
                "恢复来源记录时丢掉其他工作或把已确认的工作也降级")
            let reopened = try JSONDecoder().decode(WeeklyReport.self, from: JSONEncoder().encode(report))
            try expect(reopened.markdown == report.markdown && reopened.supplementaryMarkdown == report.supplementaryMarkdown,
                "重启后来源限定丢失")
            var personal = report; personal.template = ReviewTemplate(kind: .personal)
            try expect(personal.markdown.contains("Cetus"), "工作正文简化错误地删掉了个人回顾的学习或资料内容")
            var customized = report; customized.template.headings["notes"] = "我保留的背景"
            try expect(customized.markdown.contains("Cetus"), "用户明确自定义的背景栏目被擅自隐藏")
        }
        var delegated = state
        for index in delegated.dailySummaries.indices {
            var day = delegated.dailySummaries[index]
            for row in day.ledger.indices where day.ledger[row].topic?.hasPrefix("Nova") == true {
                day.ledger[row].title = "已请求检查 Nova 边界条件"
            }
            for item in day.items.indices where day.items[item].knowledge?.topic?.hasPrefix("Nova") == true {
                day.items[item].title = "已请求检查 Nova 边界条件"
            }
            delegated.dailySummaries[index] = day
        }
        let requests = try await engine.generate(in: delegated, period: period, template: ReviewTemplate(kind: .work),
            responder: Model(.completedAsPlan))
        let requestRows = requests.draft.items.filter { $0.title.hasPrefix("Nova") }
        try expect(!requestRows.isEmpty && requestRows.allSatisfy { $0.section == "notes" },
            "周期回顾将委托他人执行的进展重新列为个人计划")
        // A model may still file a finished item under "plans". It is kept as a record, not a pending
        // plan, without failing the whole period or paying for another model call.
        var finished = state
        for index in finished.dailySummaries.indices {
            for row in finished.dailySummaries[index].ledger.indices where finished.dailySummaries[index].ledger[row].topic?.hasPrefix("Nova") == true {
                finished.dailySummaries[index].ledger[row].status = "completed"
            }
            for item in finished.dailySummaries[index].items.indices where finished.dailySummaries[index].items[item].knowledge?.topic?.hasPrefix("Nova") == true {
                finished.dailySummaries[index].items[item].knowledge?.status = "completed"
            }
        }
        let completedProbe = Model(.completedAsPlan)
        let completed = try await engine.generate(in: finished, period: period, template: ReviewTemplate(kind: .work), responder: completedProbe)
        let nova = completed.draft.items.filter { $0.title.hasPrefix("Nova") }, completedCalls = await completedProbe.log().count
        try expect(completedCalls == 1 && !nova.isEmpty && nova.allSatisfy { $0.section == "notes" }
            && !completed.draft.items.contains { $0.section == "plans" } && completed.draft.items.count == 9,
            "已完成事项被写进后续安排时，整份周期回顾失败、重复请求或仍显示为待办安排")
        print("PASS: period attribution recovery keeps unknown/reference progress and plans as source-qualified notes in one model call, with no personal action or unsafe overview and no loss after export/reopen")
    }

    private static func verifyDailySourceWithdrawal(_ state: RecallState, engine: PeriodReviewFromDaily) async throws {
        let generated = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work), responder: Model())
        let report = generated.draft.weeklyReport(period: period, template: ReviewTemplate(kind: .work), scope: ReviewScope(), in: state)
        let directive = MemoryDirective.parse("记住：以后回答简洁一点")!
        let seed = CaptureRecord(eventTemplate: .manualMoment, contentHash: "synthetic-policy", ocrText: directive.content,
            textOrigin: .userInput, memoryDirective: directive)
        guard var claim = MemoryKnowledgeEngine().reconcile(RecallState(captures: [seed]), force: true).claims.first,
              let source = state.captures.first(where: { $0.ocrText.hasPrefix("Cetus") }) else {
            throw Failure(errorDescription: "无法建立合成来源撤回测试")
        }
        claim.kind = .reference; claim.state = .active; claim.validUntil = nil
        claim.evidence[0].captureID = source.id; claim.evidence[0].quote = source.ocrText
        claim.evidence[0].sourceVersion = MemoryKnowledgeEngine.version(of: source)
        var live = state; live.memoryKnowledge.claims = [claim]
        try expect(WeeklyReviewEngine.sourcesUnchanged(report, in: live), "快速校验拒绝了未变的有效来源")
        for mutation in 0..<5 {
            var changed = live
            switch mutation {
            case 0: changed.memoryKnowledge.claims[0].state = .retracted
            case 1: changed.memoryKnowledge.claims[0].validUntil = .now.addingTimeInterval(-1)
            case 2: changed.memoryKnowledge.suppressedKeys = [claim.key]
            case 3: changed.captures.removeAll { $0.id == source.id }
            default:
                let index = changed.captures.firstIndex { $0.id == source.id }!
                changed.captures[index].ocrText += "修改后的来源。"
            }
            try expect(!WeeklyReviewEngine.sourcesUnchanged(report, in: changed), "快速校验绕过了来源撤回、到期、停用、删除或更正")
        }
        var withdrawn = live
        withdrawn.memoryKnowledge.claims[0].state = .retracted
        let index = withdrawn.captures.firstIndex { $0.id == source.id }!
        withdrawn.captures[index].ocrText += "编辑不代表恢复使用。"
        var rebuilt = report
        rebuilt.sourceVersions[source.id] = WeeklyReviewEngine.sourceVersion(id: source.id, state: withdrawn)
        try expect(!WeeklyReviewEngine.sourcesUnchanged(rebuilt, in: withdrawn), "来源编辑或重建版本号自动恢复了明确撤回的资料")
        print("PASS: daily-derived source validation respects live reference evidence, retraction, expiry, suppression, deletion and correction without rebuilding unrelated knowledge")
    }

    private static func verifyModelClassification(_ state: RecallState, engine: PeriodReviewFromDaily) async throws {
        let workInput = try engine.prepare(in: state, period: period, template: ReviewTemplate(kind: .work))
        for kind in ReviewTemplateKind.allCases {
            let input = try engine.prepare(in: state, period: period, template: ReviewTemplate(kind: kind))
            try expect(input.itemCount == workInput.itemCount && input.titles() == workInput.titles(),
                "不同模板在调用模型前筛出了不同的每日内容")
        }
        let probe = Model()
        let personal = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .personal), responder: probe).draft
        let report = personal.weeklyReport(period: period, template: ReviewTemplate(kind: .personal), scope: ReviewScope(), in: state)
        try expect(report.items.count == 12 && report.items.first(where: { $0.title.hasPrefix("Vega") })?.category == .work
            && report.items.first(where: { $0.title.hasPrefix("Orion") })?.category == .personal,
            "模型对错误的历史标签作出纠正后，本地仍拒绝结果或沿用旧类别")
        let learning = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .learning), responder: Model()).draft
        try expect(learning.items.count == 1 && learning.items[0].title.hasPrefix("LEARNING-SYNTHETIC"),
            "学习回顾没有由模型从全量输入中决定范围")
        let emptyWork = try await engine.generate(in: state, period: period, template: ReviewTemplate(kind: .work),
            topicKeys: [DailyKnowledgeEngine.topicKey("LIFE-SYNTHETIC 合成家庭记录")], responder: Model()).draft
        try expect(emptyWork.items.isEmpty, "仅含生活的范围应交给模型判断无工作，不应本地猜测或凑工作条目")
    }

    private static func verifyStructuralFilters(_ state: RecallState, engine: PeriodReviewFromDaily) async throws {
        var safe = state
        let ids = Array(safe.captures.prefix(3).map(\.id))
        safe.captures[0].sourceBundleIdentifier = "synthetic.excluded"
        safe.privacy.excludedBundleIdentifiers.insert("synthetic.excluded")
        safe.matterCorrections.append(MatterCorrection(evidenceIDs: [ids[1]], kind: .inaccurate))
        safe.captures.removeAll { $0.id == ids[2] }
        let probe = Model()
        let result = try await engine.generate(in: safe, period: period, template: ReviewTemplate(kind: .work), responder: probe).draft
        try expect(ids.allSatisfy { result.sourceVersions[$0] == nil }, "模型主导业务分类时，已删除、失效或隐私排除的来源仍被发送")
        var blocked = state; blocked.privacy.cloudUseEnabled = false
        let noCloud = Model()
        do {
            _ = try await engine.generate(in: blocked, period: period, template: ReviewTemplate(kind: .work), responder: noCloud)
            throw Failure(errorDescription: "云端文本关闭后仍生成周期回顾")
        } catch ModelReviewError.unavailable { }
        let calls = await noCloud.log().count
        try expect(calls == 0, "未授权时仍调用模型")
    }

    /// Verify all six weekly-summary quality upgrades end to end with synthetic fixtures:
    /// 1) same-day highlight+ledger dedup while keeping fingerprint sensitivity;
    /// 2) cross-project mashup rejection & repair split + project-clustered ordering;
    /// 3) repair `attachments` merging omitted rows into existing items without losing coherent overview;
    /// 4) strict `ephemeral` gate (accepts transient noise, rejects lazy drops of health/deliverables);
    /// 5) demoted plan title prefix cleanup + untainted overview preservation + superseded-plan absorption;
    /// 6) personal balanced fallback overview & separated reference section in exported Markdown.
    private static func verifyWeeklyQualityImprovements(engine: PeriodReviewFromDaily) async throws {
        var state = RecallState()
        state.privacy.cloudUseEnabled = true

        let projAlpha = Topic(id: UUID(), title: "AlphaProj", isProject: true)
        let projBeta = Topic(id: UUID(), title: "BetaProj", isProject: true)
        let topicAlphaUI = Topic(id: UUID(), title: "AlphaProj 界面重构", parentID: projAlpha.id)
        let topicAlphaCore = Topic(id: UUID(), title: "AlphaProj 主题维护", parentID: projAlpha.id)
        let topicBetaDesktop = Topic(id: UUID(), title: "BetaProj 桌面端", parentID: projBeta.id)
        state.topicRegistry = TopicRegistry(topics: [projAlpha, projBeta, topicAlphaUI, topicAlphaCore, topicBetaDesktop])

        let d1 = day(0), d2 = day(1), d3 = day(2)
        func addCap(_ d: Date, _ hash: String, _ text: String) -> CaptureRecord {
            let cap = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d.addingTimeInterval(3_600), contentHash: hash, ocrText: text)
            state.captures.append(cap)
            return cap
        }
        let cAlphaCoreEarly = addCap(d1, "q-ac-1", "提出 AlphaProj 主题维护六项建议，待实现")
        let cAlphaCoreDone = addCap(d3, "q-ac-2", "AlphaProj 主题维护六项优化完成提交并通过检查")
        let cAlphaUI = addCap(d2, "q-au-1", "AlphaProj 界面重构首屏收敛提交推送")
        let cBetaDesktop = addCap(d2, "q-bd-1", "BetaProj 桌面端侧栏改造完成合并")
        let cHealth = addCap(d1, "q-health-1", "高热就医判断肺炎并输液后居家观察")
        let cLearning = addCap(d2, "q-learn-1", "完成认知归档三十个月整理并提交仓库")
        let cNoise = addCap(d2, "q-noise-1", "浏览器页面返回 403 且目标服务不明")
        let cRef = addCap(d3, "q-ref-1", "外部阅读资料谈及多渠道网关隔离隐私边界")
        let cRefPlan = addCap(d3, "q-ref-plan-1", "外部建议把来源弹框改为要点摘录与缩略图核对")

        func mkEntry(topic: Topic?, topicName: String?, kind: DailyItemKind, status: String, section: String,
                     title: String, detail: String, owned: Bool, category: String, cap: CaptureRecord) -> (DailySummaryItem, DailyMatterLedgerEntry) {
            var k = DailyItemKnowledge(topic: topicName ?? topic?.title, kind: kind, status: status, ownedByUser: owned, quotes: [cap.ocrText], category: category)
            k.topicID = topic?.id
            let item = DailySummaryItem(section: DailySummarySection(rawValue: section) ?? .progress, title: title, detail: detail, evidenceIDs: [cap.id], knowledge: k)
            let ledger = DailyMatterLedgerEntry(topic: topicName ?? topic?.title, topicID: topic?.id, kind: kind, status: status, section: section,
                title: title, detail: detail, ownedByUser: owned,
                quotes: [DailyLedgerQuote(text: cap.ocrText, sourceIDs: [cap.id], speaker: owned ? "user" : "unknown")],
                evidenceIDs: [cap.id], occurredAt: cap.createdAt, category: category)
            return (item, ledger)
        }

        // Day 1: AlphaCore early proposal (also add slightly differently worded highlight on SAME capture to test same-day dedup!) + Health
        let (aCore1Item, aCore1Ledger) = mkEntry(topic: topicAlphaCore, topicName: nil, kind: .matter, status: "pending", section: "actions",
            title: "实施 AlphaProj 主题维护六项优化", detail: "提出 AlphaProj 主题维护六项建议，待实现。", owned: true, category: "work", cap: cAlphaCoreEarly)
        var aCore1AltHighlight = aCore1Item
        aCore1AltHighlight.id = UUID()
        aCore1AltHighlight.title = "AlphaProj 主题维护提出六项建议"
        aCore1AltHighlight.detail = "记录了 AlphaProj 主题维护六项优化建议与待办。"
        let (healthItem, healthLedger) = mkEntry(topic: nil, topicName: "家庭健康观察", kind: .matter, status: "inProgress", section: "progress",
            title: "高热肺炎输液后居家观察", detail: "高热就医判断肺炎并输液后居家观察。", owned: true, category: "personal", cap: cHealth)
        var sum1 = DailySummary(day: d1, content: "d1", sourceCaptureIDs: [cAlphaCoreEarly.id, cHealth.id], todos: [], generationKind: .cloud, items: [aCore1AltHighlight, healthItem])
        sum1.day = d1; sum1.items = [aCore1AltHighlight, healthItem]; sum1.ledger = [aCore1Ledger, healthLedger]

        // Day 2: AlphaUI + BetaDesktop + Learning + Transient 403 noise
        let (aUIItem, aUILedger) = mkEntry(topic: topicAlphaUI, topicName: nil, kind: .matter, status: "completed", section: "progress",
            title: "AlphaProj 界面重构首屏完成提交", detail: "AlphaProj 界面重构首屏收敛提交推送。", owned: true, category: "work", cap: cAlphaUI)
        let (bDeskItem, bDeskLedger) = mkEntry(topic: topicBetaDesktop, topicName: nil, kind: .matter, status: "completed", section: "progress",
            title: "BetaProj 桌面端侧栏改造合入", detail: "BetaProj 桌面端侧栏改造完成合并。", owned: true, category: "work", cap: cBetaDesktop)
        let (learnItem, learnLedger) = mkEntry(topic: nil, topicName: "长期认知归档", kind: .matter, status: "completed", section: "progress",
            title: "完成三十个月认知归档入仓", detail: "完成认知归档三十个月整理并提交仓库。", owned: true, category: "learning", cap: cLearning)
        let (noiseItem, noiseLedger) = mkEntry(topic: nil, topicName: "浏览器 403 报错", kind: .reference, status: "unknown", section: "insights",
            title: "浏览器页面返回 403", detail: "浏览器页面返回 403 且目标服务不明。", owned: false, category: "work", cap: cNoise)
        var sum2 = DailySummary(day: d2, content: "d2", sourceCaptureIDs: [cAlphaUI.id, cBetaDesktop.id, cLearning.id, cNoise.id], todos: [], generationKind: .cloud,
            items: [aUIItem, bDeskItem, learnItem, noiseItem])
        sum2.day = d2; sum2.items = [aUIItem, bDeskItem, learnItem, noiseItem]; sum2.ledger = [aUILedger, bDeskLedger, learnLedger, noiseLedger]

        // Day 3: AlphaCore completed + Reference article + Reference suggestion
        let (aCore2Item, aCore2Ledger) = mkEntry(topic: topicAlphaCore, topicName: nil, kind: .matter, status: "completed", section: "progress",
            title: "AlphaProj 主题维护六项优化完成", detail: "AlphaProj 主题维护六项优化完成提交并通过检查。", owned: true, category: "work", cap: cAlphaCoreDone)
        let (refItem, refLedger) = mkEntry(topic: nil, topicName: "多渠道网关资料", kind: .reference, status: "unknown", section: "insights",
            title: "多渠道网关隔离隐私边界资料", detail: "外部阅读资料谈及多渠道网关隔离隐私边界。", owned: false, category: "learning", cap: cRef)
        let (refPlanItem, refPlanLedger) = mkEntry(topic: nil, topicName: "来源弹框改版建议", kind: .reference, status: "unknown", section: "insights",
            title: "来源弹框改为要点摘录建议", detail: "外部建议把来源弹框改为要点摘录与缩略图核对。", owned: false, category: "work", cap: cRefPlan)
        var sum3 = DailySummary(day: d3, content: "d3", sourceCaptureIDs: [cAlphaCoreDone.id, cRef.id, cRefPlan.id], todos: [], generationKind: .cloud,
            items: [aCore2Item, refItem, refPlanItem])
        sum3.day = d3; sum3.items = [aCore2Item, refItem, refPlanItem]; sum3.ledger = [aCore2Ledger, refLedger, refPlanLedger]

        state.dailySummaries = [sum1, sum2, sum3]

        // 1) Same-day highlight+ledger semantic dedup (9 unique records, not 10) + fingerprint still observes highlight edit.
        let prepared = try engine.prepare(in: state, period: period, template: ReviewTemplate(kind: .personal))
        try expect(prepared.itemCount == 9, "同日同源同主题的 highlight 与 ledger 未合并去重：\(prepared.itemCount)")
        var editedState = state
        editedState.dailySummaries[0].items[0].detail += "用户补充更正。"
        try expect(DailyKnowledgeEngine().fingerprint(in: state, includingHighlights: true)
            != DailyKnowledgeEngine().fingerprint(in: editedState, includingHighlights: true),
            "同日合并后修改每日展示内容未触发指纹更新")

        // 2) End-to-end test:
        //    - Pass 1: omits `cAlphaCoreEarly` (to test `attachments` merge in pass 2!),
        //              returns a coherent overview, marks `cNoise` as `ephemeral`,
        //              misplaces `cRefPlan` as `plans` with `"我将把来源弹框改为要点摘录"` (tests prefix cleanup & untainted overview!),
        //              and keeps a stale `plans` item on `topicAlphaCore` alongside completed `progress`? (tested separately below).
        //    - Pass 2 (`repairCoverage`): receives existing catalog and attaches `cAlphaCoreEarly` via `attachments` without duplicating items!
        actor QualityProbe: LLMResponding {
            enum Scenario { case attachAndEphemeral, crossProjectMashup, lazyEphemeralHealth, stalePlanAndBalancedFallback }
            let scenario: Scenario
            var requests: [LLMRequest] = []
            init(_ scenario: Scenario) { self.scenario = scenario }
            func log() -> [LLMRequest] { requests }
            func answer(to request: LLMRequest) async throws -> LLMAnswer {
                requests.append(request)
                let rows = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
                func idOf(_ substr: String) -> String? {
                    rows.first { ($0["title"] as? String)?.contains(substr) == true || ($0["detail"] as? String)?.contains(substr) == true }?["id"] as? String
                }
                if scenario == .attachAndEphemeral {
                    if requests.count == 1 {
                        let aCoreDone = idOf("六项优化完成")!
                        let aUI = idOf("界面重构")!
                        let bDesk = idOf("桌面端侧栏")!
                        let health = idOf("肺炎并输液")!
                        let learn = idOf("三十个月")!
                        let noise = idOf("403")!
                        let ref = idOf("多渠道网关")!
                        let refPlan = idOf("要点摘录")!
                        // Deliberately omit `cAlphaCoreEarly` so repair runs and attaches it!
                        let out: [String: Any] = [
                            "overview": "本周推进 AlphaProj 与 BetaProj 交付，完成认知归档，并处理高热肺炎输液观察。",
                            "items": [
                                ["section": "progress", "title": "AlphaProj 主题维护完成六项优化", "detail": "AlphaProj 主题维护六项优化完成提交并通过检查。", "evidence": [["id": aCoreDone, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "AlphaProj 界面重构首屏完成提交", "detail": "AlphaProj 界面重构首屏收敛提交推送。", "evidence": [["id": aUI, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "BetaProj 桌面端侧栏改造合入", "detail": "BetaProj 桌面端侧栏改造完成合并。", "evidence": [["id": bDesk, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "家庭健康经历包含高热肺炎输液观察", "detail": "高热就医判断肺炎并输液后居家观察。", "evidence": [["id": health, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "长期认知归档完成三十个月整理", "detail": "完成认知归档三十个月整理并提交仓库。", "evidence": [["id": learn, "quoteRef": "detail"]]],
                                ["section": "notes", "title": "多渠道网关资料强调用网关隔离隐私", "detail": "外部阅读资料谈及多渠道网关隔离隐私边界。", "evidence": [["id": ref, "quoteRef": "detail"]]],
                                ["section": "plans", "title": "我将把来源弹框改为要点摘录", "detail": "外部建议把来源弹框改为要点摘录与缩略图核对。", "evidence": [["id": refPlan, "quoteRef": "detail"]]]
                            ],
                            "coverage": [
                                ["id": aCoreDone, "disposition": "used", "category": "work"],
                                ["id": aUI, "disposition": "used", "category": "work"],
                                ["id": bDesk, "disposition": "used", "category": "work"],
                                ["id": health, "disposition": "used", "category": "personal"],
                                ["id": learn, "disposition": "used", "category": "learning"],
                                ["id": noise, "disposition": "ephemeral", "category": "work", "reason": "单次不明目标的瞬时 403 报错碎片", "quoteRef": "detail"],
                                ["id": ref, "disposition": "used", "category": "learning"],
                                ["id": refPlan, "disposition": "used", "category": "work"]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    } else {
                        // Repair call: attach the omitted early AlphaCore row to targetIndex 0!
                        let earlyID = rows[0]["id"] as! String
                        let out: [String: Any] = [
                            "overview": "",
                            "items": [],
                            "attachments": [
                                ["targetIndex": 0, "evidence": [["id": earlyID, "quoteRef": "title"]]]
                            ],
                            "coverage": [
                                ["id": earlyID, "disposition": "used", "category": "work"]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    }
                } else if scenario == .crossProjectMashup {
                    if requests.count == 1 {
                        let aCoreEarly = idOf("六项建议")!
                        let aCoreDone = idOf("六项优化完成")!
                        let aUI = idOf("界面重构")!
                        let bDesk = idOf("桌面端侧栏")!
                        let health = idOf("肺炎并输液")!
                        let learn = idOf("三十个月")!
                        let noise = idOf("403")!
                        let ref = idOf("多渠道网关")!
                        let refPlan = idOf("要点摘录")!
                        // Deliberately mash AlphaUI + BetaDesktop into ONE cross-project item!
                        let out: [String: Any] = [
                            "overview": "本周推进各条项目主线并兼顾家庭健康与认知归档。",
                            "items": [
                                ["section": "progress", "title": "AlphaProj 界面重构并完成 BetaProj 桌面端", "detail": "合并 AlphaProj 界面重构首屏收敛与 BetaProj 桌面端侧栏改造。", "evidence": [["id": aUI, "quoteRef": "detail"], ["id": bDesk, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "AlphaProj 主题维护完成六项优化", "detail": "AlphaProj 主题维护六项优化完成提交并通过检查。", "evidence": [["id": aCoreEarly, "quoteRef": "title"], ["id": aCoreDone, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "家庭健康经历包含高热肺炎输液观察", "detail": "高热就医判断肺炎并输液后居家观察。", "evidence": [["id": health, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "长期认知归档完成三十个月整理", "detail": "完成认知归档三十个月整理并提交仓库。", "evidence": [["id": learn, "quoteRef": "detail"]]],
                                ["section": "notes", "title": "多渠道网关资料强调用网关隔离隐私", "detail": "外部阅读资料谈及多渠道网关隔离隐私边界。", "evidence": [["id": ref, "quoteRef": "detail"]]],
                                ["section": "notes", "title": "来源弹框改为要点摘录建议", "detail": "外部建议把来源弹框改为要点摘录与缩略图核对。", "evidence": [["id": refPlan, "quoteRef": "detail"]]]
                            ],
                            "coverage": [
                                ["id": aCoreEarly, "disposition": "used", "category": "work"],
                                ["id": aCoreDone, "disposition": "used", "category": "work"],
                                ["id": aUI, "disposition": "used", "category": "work"],
                                ["id": bDesk, "disposition": "used", "category": "work"],
                                ["id": health, "disposition": "used", "category": "personal"],
                                ["id": learn, "disposition": "used", "category": "learning"],
                                ["id": noise, "disposition": "ephemeral", "category": "work", "reason": "单次不明目标的瞬时 403 报错碎片", "quoteRef": "detail"],
                                ["id": ref, "disposition": "used", "category": "learning"],
                                ["id": refPlan, "disposition": "used", "category": "work"]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    } else {
                        let aUI = idOf("界面重构")!
                        let bDesk = idOf("桌面端侧栏")!
                        let out: [String: Any] = [
                            "overview": "",
                            "items": [
                                ["section": "progress", "title": "AlphaProj 界面重构首屏完成提交", "detail": "AlphaProj 界面重构首屏收敛提交推送。", "evidence": [["id": aUI, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "BetaProj 桌面端侧栏改造合入", "detail": "BetaProj 桌面端侧栏改造完成合并。", "evidence": [["id": bDesk, "quoteRef": "detail"]]]
                            ],
                            "coverage": [
                                ["id": aUI, "disposition": "used", "category": "work"],
                                ["id": bDesk, "disposition": "used", "category": "work"]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    }
                } else if scenario == .lazyEphemeralHealth {
                    // Lazy model tries to mark real health event as ephemeral! Local guard must reject it.
                    let out: [String: Any] = [
                        "overview": "本周推进项目开发。",
                        "items": rows.compactMap { row -> [String: Any]? in
                            let detail = row["detail"] as! String
                            if detail.contains("肺炎") || detail.contains("403") { return nil }
                            let isRef = (row["kind"] as! String).contains("reference")
                            return ["section": isRef ? "notes" : "progress", "title": row["title"]!, "detail": detail, "evidence": [["id": row["id"]!, "quoteRef": "detail"]]]
                        },
                        "coverage": rows.map { row -> [String: Any] in
                            let detail = row["detail"] as! String
                            if detail.contains("肺炎") {
                                return ["id": row["id"]!, "disposition": "ephemeral", "category": "personal", "reason": "尝试偷懒过滤健康事件", "quoteRef": "detail"]
                            }
                            if detail.contains("403") {
                                return ["id": row["id"]!, "disposition": "ephemeral", "category": "work", "reason": "单次不明目标的瞬时 403 报错碎片", "quoteRef": "detail"]
                            }
                            return ["id": row["id"]!, "disposition": "used", "category": "work"]
                        }
                    ]
                    return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                } else {
                    // stalePlanAndBalancedFallback:
                    // Emits BOTH completed `progress` and stale earlier `plans` on `topicAlphaCore`,
                    // AND returns empty overview while demoting a reference item so `recordOverview` runs
                    // category-balanced fallback on `.personal` through the real generation pipeline!
                    let aCoreEarly = idOf("六项建议")!
                    let aCoreDone = idOf("六项优化完成")!
                    let aUI = idOf("界面重构")!
                    let bDesk = idOf("桌面端侧栏")!
                    let health = idOf("肺炎并输液")!
                    let learn = idOf("三十个月")!
                    let noise = idOf("403")!
                    let ref = idOf("多渠道网关")!
                    let refPlan = idOf("要点摘录")!
                    let out: [String: Any] = [
                        "overview": "",
                        "items": [
                            ["section": "progress", "title": "AlphaProj 主题维护完成六项优化", "detail": "AlphaProj 主题维护六项优化完成提交并通过检查。", "evidence": [["id": aCoreDone, "quoteRef": "detail"]]],
                            ["section": "plans", "title": "实施 AlphaProj 主题维护六项优化", "detail": "提出 AlphaProj 主题维护六项建议，待实现。", "evidence": [["id": aCoreEarly, "quoteRef": "detail"]]],
                            ["section": "progress", "title": "AlphaProj 界面重构首屏完成提交", "detail": "AlphaProj 界面重构首屏收敛提交推送。", "evidence": [["id": aUI, "quoteRef": "detail"]]],
                            ["section": "progress", "title": "BetaProj 桌面端侧栏改造合入", "detail": "BetaProj 桌面端侧栏改造完成合并。", "evidence": [["id": bDesk, "quoteRef": "detail"]]],
                            ["section": "progress", "title": "家庭健康经历包含高热肺炎输液观察", "detail": "高热就医判断肺炎并输液后居家观察。", "evidence": [["id": health, "quoteRef": "detail"]]],
                            ["section": "progress", "title": "长期认知归档完成三十个月整理", "detail": "完成认知归档三十个月整理并提交仓库。", "evidence": [["id": learn, "quoteRef": "detail"]]],
                            ["section": "notes", "title": "多渠道网关资料强调用网关隔离隐私", "detail": "外部阅读资料谈及多渠道网关隔离隐私边界。", "evidence": [["id": ref, "quoteRef": "detail"]]],
                            ["section": "plans", "title": "我将把来源弹框改为要点摘录", "detail": "外部建议把来源弹框改为要点摘录与缩略图核对。", "evidence": [["id": refPlan, "quoteRef": "detail"]]]
                        ],
                        "coverage": [
                            ["id": aCoreEarly, "disposition": "used", "category": "work"],
                            ["id": aCoreDone, "disposition": "used", "category": "work"],
                            ["id": aUI, "disposition": "used", "category": "work"],
                            ["id": bDesk, "disposition": "used", "category": "work"],
                            ["id": health, "disposition": "used", "category": "personal"],
                            ["id": learn, "disposition": "used", "category": "learning"],
                            ["id": noise, "disposition": "ephemeral", "category": "work", "reason": "单次不明目标的瞬时 403 报错碎片", "quoteRef": "detail"],
                            ["id": ref, "disposition": "used", "category": "learning"],
                            ["id": refPlan, "disposition": "used", "category": "work"]
                        ]
                    ]
                    return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                }
            }
        }

        let personalTemplate = ReviewTemplate(kind: .personal)

        // Scenario A: repair attachments + ephemeral noise + demoted plan title cleanup + untainted overview + Markdown separation
        let attachProbe = QualityProbe(.attachAndEphemeral)
        let attachRes = try await engine.generate(in: state, period: period, template: personalTemplate, responder: attachProbe)
        let attachLogs = await attachProbe.log()
        try expect(attachLogs.count == 2 && attachLogs[1].question.contains("已保留的主线条目目录"),
            "补齐请求未附带已保留条目目录供 attachments 归并")
        try expect(attachRes.draft.items.count == 7,
            "补齐 attachments 仍重复新建了条目，或误丢了其他条目：\(attachRes.draft.items.count)")
        let mergedAlphaCore = attachRes.draft.items.first { $0.title.contains("主题维护完成六项优化") }
        try expect(mergedAlphaCore?.factIDs.count == 2, "补齐的早期证据未并入已有主线条目")
        try expect(attachRes.draft.overview == "本周推进 AlphaProj 与 BetaProj 交付，完成认知归档，并处理高热肺炎输液观察。",
            "未受污染的连贯导语在补齐或无关资料降级时被机械覆盖：\(attachRes.draft.overview)")
        try expect(attachRes.draft.coverage.archivedFragmentCount == 1 && !attachRes.draft.coverage.isPartial,
            "瞬时 403 碎片未正常记为已归档折叠或被误标为 partial")
        try expect(attachRes.draft.coverage.archivedFragments?.count == 1
            && attachRes.draft.coverage.archivedFragments?.first?.reason.contains("403") == true
            && attachRes.draft.coverage.archivedFragments?.first?.quote.contains("403") == true,
            "已折叠碎片缺少可追溯的标题/原因/原文明细")
        let demotedRefPlan = attachRes.draft.items.first { $0.title.contains("来源弹框") }
        try expect(demotedRefPlan?.section == "notes" && demotedRefPlan?.title == "来源弹框改为要点摘录",
            "降级进 notes 的计划条目仍残留“我将把…”承诺前缀：\(demotedRefPlan?.title ?? "nil")")
        let personalReport = attachRes.draft.weeklyReport(period: period, template: personalTemplate, scope: ReviewScope(), in: state)
        try expect(personalReport.markdown.contains("## 留存的资料与参考")
            && personalReport.markdown.contains("- **多渠道网关资料强调用网关隔离隐私**：")
            && !personalReport.markdown.contains("（资料记录）"),
            "个人周报导出 Markdown 未将纯资料记录渲染为紧凑列表或仍重复拼接“（资料记录）”后缀")

        // Scenario B: Cross-project mashup rejected & split + project-clustered ordering
        let mashupProbe = QualityProbe(.crossProjectMashup)
        let mashupRes = try await engine.generate(in: state, period: period, template: personalTemplate, responder: mashupProbe)
        let mashupLogs = await mashupProbe.log()
        try expect(mashupLogs.count == 2 && mashupLogs[1].question.contains("AlphaProj") && mashupLogs[1].question.contains("BetaProj"),
            "跨不同项目硬拼条目未被本地校验拦截并点名项目拆开")
        let progressTitles = mashupRes.draft.items.filter { $0.section == "progress" }.map(\.title)
        let alphaIndices = progressTitles.enumerated().filter { $0.element.contains("AlphaProj") }.map(\.offset)
        try expect(alphaIndices.count == 2 && abs(alphaIndices[0] - alphaIndices[1]) == 1,
            "同项目子主题在栏目内未相邻聚拢排列：\(progressTitles)")

        // Scenario C: Lazy model trying to drop health event as `ephemeral` is rejected (marked unverified, never archived as ephemeral)
        let lazyProbe = QualityProbe(.lazyEphemeralHealth)
        let lazyRes = try await engine.generate(in: state, period: period, template: personalTemplate, responder: lazyProbe)
        try expect(lazyRes.draft.coverage.unverifiedItemCount == 1 && lazyRes.draft.coverage.archivedFragmentCount == 1,
            "健康就医事件未被本地防偷懒门禁拦下，被允许当成 ephemeral 丢弃")

        // Scenario D: Stale pre-completion plan on same topicID absorbed into completed progress + balanced personal fallback overview
        let staleProbe = QualityProbe(.stalePlanAndBalancedFallback)
        let staleRes = try await engine.generate(in: state, period: period, template: personalTemplate, responder: staleProbe)
        try expect(!staleRes.draft.items.contains(where: { $0.section == "plans" }),
            "已被后期 completed 进展覆盖的同主题早期计划未被自动折叠合并")
        let absorbedAlpha = staleRes.draft.items.first { $0.title.contains("主题维护完成六项优化") }
        try expect(absorbedAlpha?.factIDs.count == 2, "折叠旧计划时丢失了早期证据来源")
        try expect(staleRes.draft.overview.contains("AlphaProj")
            && staleRes.draft.overview.contains("肺炎")
            && staleRes.draft.overview.contains("认知归档"),
            "个人模板兜底导语未能均衡纳入工作、健康生活与学习认知主线：\(staleRes.draft.overview)")

        // Scenario E: Local dev-tool workspace receipt attribution + weak project prefix inference (empty TopicRegistry) + Stage-2 editorial polish & lossless fallback
        let devCap = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(3_600),
            sourceAppName: "Terminal", sourceBundleIdentifier: "com.apple.Terminal",
            contentHash: "dev-receipt-1", ocrText: "统一设置页拆分完成，提交 e6c200c 并推送 origin/main", textOrigin: .screenOCR)
        let devProposalCap = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(4_000),
            sourceAppName: "Orca", sourceBundleIdentifier: "app.orca.desktop",
            contentHash: "dev-proposal-1", ocrText: "来源弹框改为要点摘录，当前只有设计建议，尚无实现", textOrigin: .screenOCR)
        let slackCap = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(4_400),
            sourceAppName: "Slack", sourceBundleIdentifier: "com.tinyspeck.slackmacgap",
            contentHash: "slack-1", ocrText: "同事说已提交 e6c200c 并推送 origin/main", textOrigin: .screenOCR)
        try expect(DirectDailyReviewEngine.isLocalWorkspaceExecutionReceipt(source: devCap, text: devCap.ocrText),
            "本机终端中的明确 commit/push 执行回执未被识别为工作区回执")
        try expect(DirectDailyReviewEngine.isLocalWorkspaceExecutionReceipt(source: devCap, text: "五类认知演化档案新增13份Markdown并提交私有仓库main"),
            "提交私有仓库main 与新增多份 Markdown 未被识别为工作区回执")
        try expect(DirectDailyReviewEngine.isLocalWorkspaceExecutionReceipt(source: devCap, text: "主题筛选与下沉机制修改11个文件并补充回归验证"),
            "明确修改文件数的本地代码改动未被识别为工作区回执")
        try expect(!DirectDailyReviewEngine.isLocalWorkspaceExecutionReceipt(source: devProposalCap, text: devProposalCap.ocrText),
            "仅含设计建议且尚无实现的内容被误识别为执行回执")
        try expect(!DirectDailyReviewEngine.isLocalWorkspaceExecutionReceipt(source: slackCap, text: slackCap.ocrText),
            "聊天工具 Slack 中的他人消息被误识别为本机工作区执行回执")

        var optState = RecallState()
        optState.privacy.cloudUseEnabled = true
        // Deliberately EMPTY TopicRegistry to test automatic weak project prefix inference (OmegaApp vs DeltaKit)
        let o1 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(3_600),
            sourceAppName: "Cursor", sourceBundleIdentifier: "com.todesktop.230313mzl4w4u92",
            contentHash: "opt-o1", ocrText: "OmegaApp 侧栏改造提交 e6c200c 并推送 origin/main", textOrigin: .screenOCR)
        let o2 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d2.addingTimeInterval(3_600),
            sourceAppName: "Terminal", sourceBundleIdentifier: "com.apple.Terminal",
            contentHash: "opt-o2", ocrText: "OmegaApp 打包脚本仍待补充实机验收", textOrigin: .screenOCR)
        let k1 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d1.addingTimeInterval(7_200),
            sourceAppName: "Terminal", sourceBundleIdentifier: "com.apple.Terminal",
            contentHash: "opt-k1", ocrText: "DeltaKit 索引重构测试通过", textOrigin: .screenOCR)
        let k2 = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d2.addingTimeInterval(7_200),
            sourceAppName: "Terminal", sourceBundleIdentifier: "com.apple.Terminal",
            contentHash: "opt-k2", ocrText: "DeltaKit 检索缓存优化完成合并", textOrigin: .screenOCR)
        optState.captures = [o1, o2, k1, k2]

        // Notice o1 is saved in DailySummary as legacy `ownedByUser = false, kind = .reference`!
        // `prepare` must rescue it into user-owned `matter` because it is a Cursor commit/push receipt.
        let (o1i, o1l) = mkEntry(topic: nil, topicName: "OmegaApp 侧栏改造", kind: .reference, status: "completed", section: "progress",
            title: "OmegaApp 侧栏改造完成提交", detail: o1.ocrText, owned: false, category: "work", cap: o1)
        let (k1i, k1l) = mkEntry(topic: nil, topicName: "DeltaKit 索引重构", kind: .matter, status: "completed", section: "progress",
            title: "DeltaKit 索引重构测试通过", detail: k1.ocrText, owned: true, category: "work", cap: k1)
        let (o2i, o2l) = mkEntry(topic: nil, topicName: "OmegaApp 打包验收", kind: .matter, status: "inProgress", section: "progress",
            title: "OmegaApp 打包脚本待实机验收", detail: o2.ocrText, owned: true, category: "work", cap: o2)
        let (k2i, k2l) = mkEntry(topic: nil, topicName: "DeltaKit 检索缓存", kind: .matter, status: "completed", section: "progress",
            title: "DeltaKit 检索缓存优化完成", detail: k2.ocrText, owned: true, category: "work", cap: k2)
        var os1 = DailySummary(day: d1, content: "os1", sourceCaptureIDs: [o1.id, k1.id], todos: [], generationKind: .cloud, items: [o1i, k1i])
        os1.day = d1; os1.items = [o1i, k1i]; os1.ledger = [o1l, k1l]
        var os2 = DailySummary(day: d2, content: "os2", sourceCaptureIDs: [o2.id, k2.id], todos: [], generationKind: .cloud, items: [o2i, k2i])
        os2.day = d2; os2.items = [o2i, k2i]; os2.ledger = [o2l, k2l]
        optState.dailySummaries = [os1, os2]

        actor OptProbe: LLMResponding {
            enum Mode { case polishMerge, polishBadDropFallback, inferredSubmoduleMergeAndOverlongRepair }
            let mode: Mode
            var requests: [LLMRequest] = []
            init(_ mode: Mode) { self.mode = mode }
            func log() -> [LLMRequest] { requests }
            func answer(to request: LLMRequest) async throws -> LLMAnswer {
                requests.append(request)
                if request.question.contains("编辑级去重合并与润色") {
                    if mode == .polishBadDropFallback {
                        // Intentionally omit index 2 to verify lossless guard falls back to Stage-1!
                        let bad: [String: Any] = [
                            "overview": "残缺润色",
                            "items": [
                                ["section": "progress", "title": "合并后仅保留部分条目", "detail": "故意漏掉索引以测试零丢失回退。", "sourceIndices": [0, 1]]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: bad), as: UTF8.self), citedCaptureIDs: [])
                    }
                    // Merge overlapping OmegaApp progress(0) + plans(1) into one clean item, keep DeltaKit(2) intact
                    let polished: [String: Any] = [
                        "overview": "本周完成 OmegaApp 侧栏提交与打包准备，并推进 DeltaKit 索引及缓存优化。",
                        "items": [
                            ["section": "progress", "title": "OmegaApp 侧栏提交并推进打包验收", "detail": "完成侧栏改造提交推送，打包脚本待实机验收。", "sourceIndices": [0, 1]],
                            ["section": "progress", "title": "DeltaKit 索引重构与检索缓存均完成", "detail": "索引重构测试通过，检索缓存优化完成合并。", "sourceIndices": [2]]
                        ]
                    ]
                    return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: polished), as: UTF8.self), citedCaptureIDs: [])
                }
                let rows = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
                func idOf(_ s: String) -> String? {
                    rows.first { ($0["title"] as? String)?.contains(s) == true || ($0["detail"] as? String)?.contains(s) == true }?["id"] as? String
                }
                if mode == .inferredSubmoduleMergeAndOverlongRepair {
                    if requests.count == 1 {
                        let o1id = idOf("侧栏改造")!, o2id = idOf("打包")!, k1id = idOf("索引重构")!, k2id = idOf("检索缓存")!
                        // 1) Merging rows with different weak inferred prefixes (e.g. Gmaker + gf/Lite) must NOT false-fail!
                        // 2) An overlong detail (> 180 chars) must receive exact length diagnostics in repair!
                        let overlong = String(repeating: "检索缓存优化完成合并并验证通过，", count: 14) // 224 chars > 180
                        let out: [String: Any] = [
                            "overview": "本周推进项目交付与缓存优化。",
                            "items": [
                                ["section": "progress", "title": "OmegaApp 侧栏改造与关联子模块联动提交", "detail": "OmegaApp 侧栏改造提交 e6c200c 并推送 origin/main，同步完成关联索引测试。", "evidence": [["id": o1id, "quoteRef": "detail"], ["id": k1id, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "OmegaApp 打包脚本待实机验收", "detail": "OmegaApp 打包脚本仍待补充实机验收。", "evidence": [["id": o2id, "quoteRef": "detail"]]],
                                ["section": "progress", "title": "DeltaKit 检索缓存优化完成", "detail": overlong, "evidence": [["id": k2id, "quoteRef": "detail"]]]
                            ],
                            "coverage": rows.map { ["id": $0["id"]!, "disposition": "used", "category": "work"] }
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    } else {
                        let k2id = idOf("检索缓存")!
                        let out: [String: Any] = [
                            "overview": "",
                            "items": [
                                ["section": "progress", "title": "DeltaKit 检索缓存优化完成", "detail": "DeltaKit 检索缓存优化完成合并并验证通过。", "evidence": [["id": k2id, "quoteRef": "detail"]]]
                            ],
                            "coverage": [
                                ["id": k2id, "disposition": "used", "category": "work"]
                            ]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
                    }
                }
                // Stage-1 emits overlapping `progress` + `plans` on `OmegaApp 打包验收` (cross-section topic overlap triggers Stage-2!)
                let o1id = idOf("侧栏改造")!, o2id = idOf("打包")!, k1id = idOf("索引重构")!, k2id = idOf("检索缓存")!
                let out: [String: Any] = [
                    "overview": "初稿概览。",
                    "items": [
                        ["section": "progress", "title": "OmegaApp 侧栏提交并记录打包待验收", "detail": "完成侧栏改造提交推送，打包脚本待实机验收。", "evidence": [["id": o1id, "quoteRef": "detail"], ["id": o2id, "quoteRef": "detail"]]],
                        ["section": "plans", "title": "完成 OmegaApp 打包脚本实机验收", "detail": "后续需要补充 OmegaApp 打包脚本的实机验收。", "evidence": [["id": o2id, "quoteRef": "detail"]]],
                        ["section": "progress", "title": "DeltaKit 索引重构与缓存优化完成", "detail": "索引重构测试通过，检索缓存优化完成合并。", "evidence": [["id": k1id, "quoteRef": "detail"], ["id": k2id, "quoteRef": "detail"]]]
                    ],
                    "coverage": rows.map { ["id": $0["id"]!, "disposition": "used", "category": "work"] }
                ]
                return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
            }
        }

        // E1: Weak inferred prefixes never false-fail valid submodule merges, Cursor receipt `o1` is rescued as user-owned `progress`,
        //     and overlong `detail` gets exact char-count diagnostics in repair and recovers in 1 call!
        let inferredProbe = OptProbe(.inferredSubmoduleMergeAndOverlongRepair)
        let inferredRes = try await engine.generate(in: optState, period: period, template: personalTemplate, responder: inferredProbe)
        let inferredLogs = await inferredProbe.log()
        try expect(inferredLogs.count == 2 && inferredLogs[1].question.contains("超过 180 字上限"),
            "超长 detail 未向补齐请求给出精确字数超限提示，或弱前缀误伤了合法合并")
        let rescuedOmega = inferredRes.draft.items.first { $0.title.contains("侧栏改造") }
        try expect(rescuedOmega?.section == "progress" && rescuedOmega?.ownedByUser == true && rescuedOmega?.kind != "reference",
            "历史每日回顾中的 Cursor 提交回执未被救回为本人进展")

        // E2: Cross-section evidence subset dedup absorbs redundant `plans` citing `o2` already inside `progress`!
        let subsetProbe = OptProbe(.polishMerge)
        let subsetRes = try await engine.generate(in: optState, period: period, template: personalTemplate, responder: subsetProbe)
        try expect(subsetRes.draft.items.count == 2 && !subsetRes.draft.items.contains(where: { $0.section == "plans" }),
            "同证据子集跨栏目重复未在局部去重或 Stage-2 合并中消除：\(subsetRes.draft.items.count)")

        // E3: Stage-2 triggers on cross-section topic overlap (distinct rows sharing same topic across progress+plans) and falls back cleanly on index loss!
        var overlapState = optState
        let o2PlanCap = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: d2.addingTimeInterval(9_000),
            sourceAppName: "Terminal", sourceBundleIdentifier: "com.apple.Terminal",
            contentHash: "opt-o2-plan", ocrText: "下周安排 OmegaApp 打包脚本真机验收", textOrigin: .screenOCR)
        overlapState.captures.append(o2PlanCap)
        let (o2pi, o2pl) = mkEntry(topic: nil, topicName: "OmegaApp 打包验收", kind: .matter, status: "pending", section: "actions",
            title: "安排 OmegaApp 打包脚本真机验收", detail: o2PlanCap.ocrText, owned: true, category: "work", cap: o2PlanCap)
        overlapState.dailySummaries[1].items.append(o2pi)
        overlapState.dailySummaries[1].ledger.append(o2pl)
        overlapState.dailySummaries[1].sourceCaptureIDs.append(o2PlanCap.id)

        actor PolishOverlapProbe: LLMResponding {
            let dropIndex: Bool
            var requests: [LLMRequest] = []
            init(dropIndex: Bool) { self.dropIndex = dropIndex }
            func log() -> [LLMRequest] { requests }
            func answer(to request: LLMRequest) async throws -> LLMAnswer {
                requests.append(request)
                if request.question.contains("编辑级去重合并与润色") {
                    if dropIndex {
                        let bad: [String: Any] = [
                            "overview": "残缺润色",
                            "items": [["section": "progress", "title": "故意漏索引的润色条目", "detail": "故意漏掉原索引以验证安全回退。", "sourceIndices": [0, 1]]]
                        ]
                        return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: bad), as: UTF8.self), citedCaptureIDs: [])
                    }
                    let good: [String: Any] = [
                        "overview": "本周完成 OmegaApp 侧栏提交并推进打包验收，同步交付 DeltaKit 索引与缓存优化。",
                        "items": [
                            ["section": "progress", "title": "OmegaApp 侧栏提交并推进打包真机验收", "detail": "侧栏改造已提交推送，打包脚本待下周真机验收。", "sourceIndices": [0, 1]],
                            ["section": "progress", "title": "DeltaKit 索引重构与检索缓存均完成", "detail": "索引重构测试通过，检索缓存优化完成合并。", "sourceIndices": [2]]
                        ]
                    ]
                    return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: good), as: UTF8.self), citedCaptureIDs: [])
                }
                let rows = try JSONSerialization.jsonObject(with: Data(request.context[0].ocrText.utf8)) as! [[String: Any]]
                func idOf(_ s: String) -> String? {
                    rows.first { ($0["title"] as? String)?.contains(s) == true || ($0["detail"] as? String)?.contains(s) == true }?["id"] as? String
                }
                let o1id = idOf("侧栏改造")!, o2id = idOf("仍待补充")!, o2pid = idOf("真机验收")!, k1id = idOf("索引重构")!, k2id = idOf("检索缓存")!
                let out: [String: Any] = [
                    "overview": "初稿概览。",
                    "items": [
                        ["section": "progress", "title": "OmegaApp 侧栏提交与打包进展", "detail": "侧栏提交推送，打包脚本仍待补充实机验收。", "evidence": [["id": o1id, "quoteRef": "detail"], ["id": o2id, "quoteRef": "detail"]]],
                        ["section": "plans", "title": "下周完成 OmegaApp 打包真机验收", "detail": "下周安排 OmegaApp 打包脚本真机验收。", "evidence": [["id": o2pid, "quoteRef": "detail"]]],
                        ["section": "progress", "title": "DeltaKit 索引重构与缓存优化完成", "detail": "索引重构测试通过，检索缓存优化完成合并。", "evidence": [["id": k1id, "quoteRef": "detail"], ["id": k2id, "quoteRef": "detail"]]]
                    ],
                    "coverage": rows.map { ["id": $0["id"]!, "disposition": "used", "category": "work"] }
                ]
                return LLMAnswer(content: String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), citedCaptureIDs: [])
            }
        }
        let goodPolish = PolishOverlapProbe(dropIndex: false)
        let goodPolishRes = try await engine.generate(in: overlapState, period: period, template: personalTemplate, responder: goodPolish)
        let goodPolishCalls = await goodPolish.log().count
        try expect(goodPolishCalls == 2 && goodPolishRes.draft.items.count == 2
            && goodPolishRes.draft.items.first(where: { $0.title.contains("OmegaApp") })?.factIDs.count == 3
            && goodPolishRes.draft.overview.contains("DeltaKit"),
            "二阶段编辑去重未合并跨栏目重复条目、未保留全部证据或未更新导语")

        let badPolish = PolishOverlapProbe(dropIndex: true)
        let badPolishRes = try await engine.generate(in: overlapState, period: period, template: personalTemplate, responder: badPolish)
        let badPolishCalls = await badPolish.log().count
        try expect(badPolishCalls == 2 && badPolishRes.draft.items.count == 3 && badPolishRes.draft.overview == "初稿概览。",
            "二阶段编辑润色丢索引时未安全回退至一阶段已核对初稿")

        print("PASS: weekly quality improvements verified (same-day dedup, cross-project split & clustering, weak project inference, dev-tool receipt rescue, repair attachments, strict ephemeral gate & audit payload, demoted-plan title hygiene, superseded-plan absorption, Stage-2 lossless polish & fallback, balanced overview & compact reference Markdown)")
    }

}
