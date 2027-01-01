import Foundation
import RecallKit

enum ChatSourceIndexVerification {
    struct Failure: LocalizedError { var errorDescription: String? }
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(errorDescription: message) }
    }
    static func run() async throws {
        try citationsAndPages()
        try largeArchive()
        try await cancellation()
        try citationLinksAndNumbering()
        try await sourceClusteringAndContiguousRenumbering()
        try sourceTitleSanitization()
        try await offlineModeSanitization()
        print("PASS: 7 chat-source suites (citation identity/order, bounded pages/search, large OCR archive and cancellation, citation links & fixed numbering, source clustering & contiguous renumbering, screenOCR title sanitization, offline InterpretedEvidence formatting)")
    }
    static func records(_ count: Int) -> [CaptureRecord] {
        let text = String(repeating: "合成原始记录保留完整证据，不应在打开来源列表时重新概括。", count: 500)
        return (0..<count).map { i in
            CaptureRecord(
                eventTemplate: .manualMoment,
                sourceAppName: i.isMultiple(of: 2) ? "Synthetic Browser" : "Synthetic Chat",
                sourceBundleIdentifier: "synthetic.app",
                windowTitle: "合成来源 \(i)",
                contentHash: "source-\(i)",
                ocrText: text
            )
        }
    }
    private static func citationsAndPages() throws {
        var records = Self.records(452); records[451].windowTitle = "Needle 最后一条来源"
        let index = ChatSourceIndex(captures: records), ids = records.map(\.id)
        try expect(index.availableIDs([ids[4], UUID(), ids[1], ids[4]]) == [ids[4], ids[1]], "引用顺序、去重或删除过滤不正确")
        let first = try index.page(citations: ids)
        try expect(first.rows.count == 20 && first.total == 452 && first.pageCount == 23 && first.rows.map(\.id) == Array(ids.prefix(20)), "首次加载不受页数限制或漏了来源")
        let last = try index.page(citations: ids, page: 999)
        try expect(last.page == 22 && last.rows.count == 12 && last.lastPosition == 452, "无法查看末页来源")
        let search = try index.page(citations: ids, search: "needle")
        try expect(search.total == 1 && search.rows.first?.id == ids[451], "搜索只覆盖当前页")
        let app = try index.page(citations: ids, search: "browser")
        try expect(app.total == 226 && app.rows.count == 20, "应用筛选丢失或一次加载全部")
        let empty = try index.page(citations: [], page: Int.max)
        try expect(empty.total == 0 && empty.firstPosition == 0 && empty.rows.isEmpty, "空列表页边界不正确")
        var long = records[0]; long.windowTitle = String(repeating: "长标题", count: 10_000)
        let bounded = try ChatSourceIndex(captures: [long]).page(citations: [long.id])
        try expect(bounded.rows[0].title.count <= 97 && index.record(id: ids[0])?.ocrText == records[0].ocrText, "列表标题不受限或改写了原始证据")
        var corrected = records[0]; corrected.windowTitle = "更正前的旧窗口标题"; corrected.correctedText = "用户修正后的来源标题"
        let correctedPage = try ChatSourceIndex(captures: [corrected]).page(citations: [corrected.id])
        try expect(correctedPage.rows[0].title == "用户修正后的来源标题", "来源预览仍使用更正前的标题")
    }
    private static func largeArchive() throws {
        let records = Self.records(6_351), started = Date.now
        let index = ChatSourceIndex(captures: records), ids = Array(records.suffix(452).map(\.id))
        let built = Date.now
        var total = 0
        for page in 0..<23 {
            let result = try index.page(citations: ids, page: page)
            try expect(result.rows.count <= 20, "列表无界创建条目")
            total += result.rows.count
        }
        try expect(total == 452, "分页未完整保留所有来源")
        print("PERF: chat-source 6351-record index \(Int(built.timeIntervalSince(started) * 1000)) ms; 452 sources across 23 pages \(Int(Date.now.timeIntervalSince(built) * 1000)) ms (synthetic, not a device latency guarantee)")
    }
    private static func cancellation() async throws {
        let records = Self.records(500), index = ChatSourceIndex(captures: records), ids = records.map(\.id)
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try index.page(citations: ids, search: "Browser")
        }
        task.cancel()
        do { _ = try await task.value; throw Failure(errorDescription: "关闭或更换查询后搜索没有取消") }
        catch is CancellationError {}
    }

    private static func citationLinksAndNumbering() throws {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let content = "完成了方案对齐 [1]，并核对了[外链测试](https://evil.example/phish)与版本记录 [2]，忽略越界 [9]。"
        let paragraphs = ChatResponseFormatter().attributedParagraphs(content, citations: [id1, id2])
        try expect(paragraphs.count == 1, "段落解析数量不正确")
        let runs = paragraphs[0].runs.compactMap { run -> (String, URL)? in
            guard let link = run.link else { return nil }
            return (String(paragraphs[0][run.range].characters), link)
        }
        try expect(runs.count == 2, "外部不可信链接未被剥离或引用链接数量不符：\(runs)")
        try expect(runs[0].0 == "[1]" && EvidenceLinkRouter.captureID(runs[0].1) == id1, "引用 [1] 链接未绑定到第一条来源")
        try expect(runs[1].0 == "[2]" && EvidenceLinkRouter.captureID(runs[1].1) == id2, "引用 [2] 链接未绑定到第二条来源")
        try expect(runs.allSatisfy { $0.1.scheme == "recall" }, "正文仍存在非 recall:// 链接")

        // Delete source #1 and verify #2/#3 retain their original numbers [2], [3].
        let r2 = CaptureRecord(eventTemplate: .manualMoment, sourceAppName: "Notes", windowTitle: "来源二", contentHash: "r2", ocrText: "第二条", textOrigin: .userInput)
        let r3 = CaptureRecord(eventTemplate: .manualMoment, sourceAppName: "Notes", windowTitle: "来源三", contentHash: "r3", ocrText: "第三条", textOrigin: .userInput)
        let index = ChatSourceIndex(captures: [r2, r3])
        let citations = [id1, r2.id, r3.id]
        let numbered = index.numberedEntries(for: citations)
        try expect(numbered.count == 3 && numbered[0].number == 1 && numbered[0].record == nil, "已删除首条来源未保留原序号占位")
        try expect(numbered[1].number == 2 && numbered[1].id == r2.id && numbered[2].number == 3 && numbered[2].id == r3.id, "删除首条来源后剩余编号发生移位")
        let page = try index.page(citations: citations)
        try expect(page.rows.map(\.citationNumber) == [2, 3], "分页结果未保留原始引用编号 [2]、[3]：\(page.rows.map(\.citationNumber))")
        let explicitPage = try index.page(numberedCitations: [
            ChatSourceIndex.NumberedCitation(number: 3, id: r3.id)
        ])
        try expect(explicitPage.rows.first?.citationNumber == 3 && explicitPage.rows.first?.id == r3.id, "弹窗分页未保留指定引用编号")
        _ = id3
    }

    private static func sourceClusteringAndContiguousRenumbering() async throws {
        // 1. Multiple screenshots under one interpreted entry must not cause inline citation gaps like [1], [7].
        let a1 = UUID(), a2 = UUID(), a3 = UUID(), a4 = UUID()
        let b1 = UUID(), b2 = UUID()
        let entryA = AnswerGrounding.testEntry(text: "为知笔记：借鉴 Agent 遇到问题立即转向。", sourceIDs: [a1, a2, a3, a4])
        let entryB = AnswerGrounding.testEntry(text: "Recall 周回顾已完成本地验证，待真机验收。", sourceIDs: [b1, b2])
        let silent = ScriptedNoopVerifier()
        for text in ["支付模块已经上线了吗？", "计划明天上线支付模块"] {
            let check = try await AnswerGrounding.verify(
                draft: "支付模块已上线[1]。", question: "支付模块的状态",
                entries: [AnswerGrounding.testEntry(text: text, sourceIDs: [a1])], responder: silent)
            try expect(check.removedCount > 0, "提问和计划不能作为已上线的证据")
        }
        let verified = try await AnswerGrounding.verify(
            draft: "- **个人成长**：借鉴 Agent 遇到问题立即转向。[1]\n\n- **周回顾**：已完成本地验证，待真机验收。[2]",
            question: "梳理核心结论",
            entries: [entryA, entryB],
            responder: silent
        )
        try expect(verified.content.contains("[1]") && verified.content.contains("[2]") && !verified.content.contains("[5]"),
                   "多截图事项重排后出现跳号：\(verified.content)")
        try expect(verified.sourceIDs.prefix(2) == [a1, b1] && Set(verified.sourceIDs) == Set([a1, a2, a3, a4, b1, b2]),
                   "重排后主引用未前置或丢失了同事项追溯来源：\(verified.sourceIDs)")

        // 2. Same-event/note captures collapse into one cluster (eliminating duplicate twin capsules) & include safe snippet.
        let now = Date.now
        let wiz1 = CaptureRecord(id: a1, eventTemplate: .enterKeyTrigger, createdAt: now, sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "w1", ocrText: "RAW-WIZ-1", textOrigin: .screenOCR)
        let wiz2 = CaptureRecord(id: a2, eventTemplate: .enterKeyTrigger, createdAt: now.addingTimeInterval(-30), sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "w2", ocrText: "RAW-WIZ-2", textOrigin: .screenOCR)
        let wiz3 = CaptureRecord(id: a3, eventTemplate: .enterKeyTrigger, createdAt: now.addingTimeInterval(-60), sourceAppName: "为知笔记", sourceBundleIdentifier: "wiz", contentHash: "w3", ocrText: "RAW-WIZ-3", textOrigin: .screenOCR)
        let recB = CaptureRecord(id: b1, eventTemplate: .enterKeyTrigger, createdAt: now.addingTimeInterval(-120), sourceAppName: "Recall", sourceBundleIdentifier: "recall", contentHash: "rb1", ocrText: "RAW-REC-1", textOrigin: .screenOCR)
        let review = DailySummary(
            day: Calendar.current.startOfDay(for: now),
            content: "",
            sourceCaptureIDs: [a1, a2, a3, b1],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(section: .progress, title: "我开始借鉴 Agent 遇到问题后立即转向的处理方式", detail: "把注意力放回当前步骤，减少反复自责", evidenceIDs: [a1, a2, a3]),
                DailySummaryItem(section: .progress, title: "Recall 周回顾改造", detail: "离线回归通过，待真机界面验收", evidenceIDs: [b1])
            ]
        )
        let index = ChatSourceIndex(captures: [wiz1, wiz2, wiz3, recB], reviews: [review])
        let citedNums = ChatSourceIndex.inlineCitationNumbers(in: "成长结论 [1]\n周回顾结论 [2]")
        let clusters = index.clusters(for: [a1, b1, a2, a3], citedNumbers: citedNums)
        try expect(clusters.count == 2, "同标题同应用的 3 条为知笔记应聚合为 1 组，总计 2 组：\(clusters.count)")
        try expect(clusters[0].count == 3 && Set(clusters[0].memberIDs) == Set([a1, a2, a3]), "为知笔记来源簇成员未完整聚合")
        try expect(clusters[0].primaryRow.snippet?.contains("减少反复自责") == true, "安全摘要 snippet 未从回顾 detail 透出")
        try expect(clusters[1].primaryRow.citationNumber == 2 && clusters[1].primaryRow.title == "Recall 周回顾改造", "第二组引用序号或标题错位")

        // 3. Middle-dot bullet formatting normalizes `· 主题：结论 [1]` with bold lead-in label & clickable citation.
        let formatted = ChatResponseFormatter().attributedParagraphs("· 个人成长主线：减少反刍并主动换路径。[1]", citations: [a1])
        try expect(formatted.count == 1, "中点列表段落解析失败")
        let plain = String(formatted[0].characters)
        try expect(plain.hasPrefix("• 个人成长主线："), "中点列表未规范化为标准圆点列表：\(plain)")
        try expect(formatted[0].runs.contains { $0.link != nil && String(formatted[0][$0.range].characters) == "[1]" }, "中点列表末尾引用链接丢失")
    }

    private struct ScriptedNoopVerifier: LLMResponding {
        func answer(to request: LLMRequest) async throws -> LLMAnswer {
            LLMAnswer(content: #"{"unsupported":[]}"#, citedCaptureIDs: [])
        }
    }

    private static func sourceTitleSanitization() throws {
        let rawOCR = "RAWOCR-NOISE-LINE-SHOULD-NEVER-SHOW 侧栏按钮 菜单 09:41"
        let screenCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            sourceAppName: "Synthetic Terminal",
            sourceBundleIdentifier: "synthetic.term",
            windowTitle: nil,
            contentHash: "raw-ocr-only",
            ocrText: rawOCR,
            summary: "RAWOCR-SUMMARY-SHOULD-NOT-SHOW",
            textOrigin: .screenOCR
        )
        let noReviewRow = ChatSourceRow(screenCap)
        try expect(noReviewRow.title.isEmpty, "纯 screenOCR 无回顾时不应暴露原始屏幕 OCR 或 summary：\(noReviewRow.title)")

        let sessionPathCap = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            sourceAppName: "Orca",
            sourceBundleIdentifier: "synthetic.orca",
            windowTitle: "moxt/1026/5d7d5332-9df",
            contentHash: "session-path-window",
            ocrText: rawOCR,
            textOrigin: .screenOCR
        )
        try expect(ChatSourceRow(sessionPathCap).title.isEmpty, "引用标题未过滤会话路径窗口名：\(ChatSourceRow(sessionPathCap).title)")
        var sameAppWindowCap = sessionPathCap
        sameAppWindowCap.windowTitle = "Orca"
        try expect(ChatSourceRow(sameAppWindowCap).title.isEmpty, "引用标题未去除与应用名重复的窗口名")
        sameAppWindowCap.userNote = "人工改套餐档位报错 503"
        try expect(ChatSourceRow(sameAppWindowCap).title == "人工改套餐档位报错 503", "引用标题未优先展示用户备注")

        let item = DailySummaryItem(
            section: .progress,
            title: "完成 Atlas 检索链路优化",
            detail: "补充单元测试并通过构建",
            evidenceIDs: [screenCap.id]
        )
        let review = DailySummary(day: .now, content: "", sourceCaptureIDs: [screenCap.id], todos: [], generationKind: .cloud, items: [item])
        let indexWithReview = ChatSourceIndex(captures: [screenCap], reviews: [review])
        let reviewedRow = indexWithReview.row(for: screenCap.id, citationNumber: 1)
        try expect(reviewedRow?.title == "完成 Atlas 检索链路优化" && reviewedRow?.citationNumber == 1, "存在关联每日回顾事项时未优先展示回顾标题")
    }

    private static func offlineModeSanitization() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-offline-chat-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)

        var privacy = await store.snapshot().privacy
        privacy.cloudUseEnabled = false
        try await store.updatePrivacy(privacy)

        let day = Calendar.current.startOfDay(for: .now).addingTimeInterval(3_600)
        let reviewedShot = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: day,
            sourceAppName: "Synthetic IDE",
            sourceBundleIdentifier: "synthetic.ide",
            contentHash: "offline-reviewed",
            ocrText: "RAWOCR-SECRET-OFFLINE-LEAK Phoenix 发版清单核对",
            summary: "RAWOCR-SUMMARY-LEAK",
            textOrigin: .screenOCR
        )
        try await store.addCapture(reviewedShot)
        let review = DailySummary(
            day: day,
            content: "",
            sourceCaptureIDs: [reviewedShot.id],
            todos: [],
            generationKind: .cloud,
            items: [
                DailySummaryItem(
                    section: .progress,
                    title: "核对 Phoenix 发版清单",
                    detail: "确认回滚预案已补齐",
                    evidenceIDs: [reviewedShot.id],
                    knowledge: DailyItemKnowledge(topic: "Phoenix", kind: .matter, status: "inProgress", ownedByUser: true, quotes: ["Phoenix 发版清单"])
                )
            ]
        )
        try await store.upsertDailySummary(review)

        let answer = try await MemoryAssistant(store: store).ask("Phoenix 发版清单情况如何")
        try expect(answer.content.contains("核对 Phoenix 发版清单"), "离线模式未输出已整理回顾事项：\(answer.content)")
        try expect(!answer.content.contains("RAWOCR-SECRET-OFFLINE-LEAK"), "离线模式泄露了原始屏幕 OCR：\(answer.content)")
        try expect(!answer.content.contains("实际发生时间未确认") && !answer.content.contains("历史记录，不能当作当前状态"), "离线模式泄露了给大模型看的内部系统批注：\(answer.content)")
        try expect(answer.citations == [reviewedShot.id], "离线模式引用来源未回到原记录：\(answer.citations)")

        // Pure unreviewed screenOCR record in offline mode: no raw OCR leaked, reports missingReviewDays & citations.
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))!.addingTimeInterval(3_600)
        let unreviewedShot = CaptureRecord(
            eventTemplate: .enterKeyTrigger,
            createdAt: yesterday,
            sourceAppName: "Synthetic Browser",
            sourceBundleIdentifier: "synthetic.browser",
            contentHash: "offline-unreviewed",
            ocrText: "RAWOCR-UNREVIEWED-ZEPHYR 机密未整理截图内容",
            textOrigin: .screenOCR
        )
        try await store.addCapture(unreviewedShot)
        let uncoveredAnswer = try await MemoryAssistant(store: store).ask("ZEPHYR 截图记录情况")
        try expect(!uncoveredAnswer.content.contains("机密未整理截图内容"), "离线模式对未整理截图泄露了原始屏幕文字：\(uncoveredAnswer.content)")
        try expect(uncoveredAnswer.citations == [unreviewedShot.id], "离线模式未整理截图未保留可点击原图引用：\(uncoveredAnswer.citations)")
        try expect((uncoveredAnswer.missingReviewDays ?? []).count == 1, "离线模式未整理截图未填充 missingReviewDays")
    }
}
