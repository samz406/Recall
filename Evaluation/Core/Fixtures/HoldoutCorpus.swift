import CoreGraphics
import Foundation
import RecallKit

/// Frozen holdout corpus (same distribution as dev, never inspected during rule tuning).
/// 40 captures + 21 retrieval queries (total 120 captures / 65 queries across dev+holdout),
/// 15 attribution samples (total 45), 13 grounding samples (total 40), and holdout cognition ledger.
public enum HoldoutCorpus {
    static func buildHoldoutParts() -> SyntheticCorpus.SplitParts {
        var captures: [CaptureRecord] = []
        var summaries: [DailySummary] = []
        var corrections: [MatterCorrection] = []
        let suppressions: [MemorySuppressionRule] = []
        var softDeleted: [RecentlyDeletedMemory] = []
        var queries: [RetrievalQueryCase] = []

        // --- S1 Exact Symbol Holdout (5 queries -> total 15) ---
        let s1Specs: [(String, Int, String, String, String)] = [
            ("h-s1-01", 7, "Atlas gRPC", "Atlas RPC 超时报错 ERR_GRPC_DEADLINE_EXCEEDED，调高重试上限。", "ERR_GRPC_DEADLINE_EXCEEDED"),
            ("h-s1-02", 13, "Harbor Metrics", "Harbor Prometheus 指标抓取端口固定在 :9108 并限制内网访问。", ":9108"),
            ("h-s1-03", 18, "Cedar Ticket", "CEDAR-519 多租户发票编号并发重复问题已加分布式锁修复。", "CEDAR-519"),
            ("h-s1-04", 27, "Nova Config", "开启 metal_command_buffer_retain=false 解决显存泄漏。", "metal_command_buffer_retain"),
            ("h-s1-05", 33, "Harbor Ticket", "HARBOR-204 分区再均衡抖动已通过静态成员 ID 稳定下来。", "HARBOR-204")
        ]
        for (idx, spec) in s1Specs.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["symbol-holdout"])
            captures.append(cap)
            summaries.append(SyntheticCorpus.makeDailySummary(day: SyntheticCorpus.day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "H-S1-%03d", idx + 1),
                split: .holdout,
                slice: .s1ExactSymbol,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S2 Semantic Paraphrase Holdout (5 queries -> total 15) ---
        let s2Specs: [(String, Int, String, String, String)] = [
            ("h-s2-01", 6, "Atlas 连接池", "把空闲长连接保活时间从 300s 缩短到 45s，彻底消除半开连接重置。", "长连接莫名断开怎么修好的"),
            ("h-s2-02", 12, "Cedar 导出", "改用流式分块写入替代整表驻留内存，彻底避免十万行账单 OOM。", "导出大报表内存爆掉怎么解决"),
            ("h-s2-03", 22, "Nova 动画", "将阴影计算挪至后台着色队列并缓存结果，滑动列表帧率稳住。", "页面拖起来一卡一卡如何优化"),
            ("h-s2-04", 28, "Harbor 顺序", "按业务主键哈希路由到固定分区，确保同一订单事件严格保序。", "消息乱序到达怎么保证先后顺序"),
            ("h-s2-05", 38, "Atlas 日志", "脱敏正则前置到采样阶段，防止用户邮箱进入链路追踪字段。", "怎样防止隐私数据写进监控日志")
        ]
        for (idx, spec) in s2Specs.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["paraphrase-holdout"])
            captures.append(cap)
            summaries.append(SyntheticCorpus.makeDailySummary(day: SyntheticCorpus.day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "H-S2-%03d", idx + 1),
                split: .holdout,
                slice: .s2SemanticParaphrase,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S3 Bilingual Alias Holdout (5 queries -> total 15) ---
        let s3Specs: [(String, Int, String, String, String)] = [
            ("h-s3-01", 8, "Harbor Failover", "Harbor Queue (原 Kestrel) active-passive failover drill passed.", "Kestrel 主备容灾演练"),
            ("h-s3-02", 14, "Cedar Proration", "Cedar Billing subscription proration rounding edge cases fixed.", "雪松计费 按天折算舍入"),
            ("h-s3-03", 21, "Atlas Canary", "Atlas Gateway canary header routing rules deployed.", "星图网关 金丝雀请求头路由"),
            ("h-s3-04", 29, "Nova Atlas", "Nova Renderer glyph texture atlas compaction shipped.", "新星渲染 字形图集压缩"),
            ("h-s3-05", 37, "Harbor Backpressure", "Harbor backpressure watermarks tuned to 80% high / 50% low.", "Harbor 背压高低水位")
        ]
        for (idx, spec) in s3Specs.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["bilingual-holdout"])
            captures.append(cap)
            summaries.append(SyntheticCorpus.makeDailySummary(day: SyntheticCorpus.day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "H-S3-%03d", idx + 1),
                split: .holdout,
                slice: .s3BilingualAlias,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S4 Temporal Span Holdout (3 queries -> total 10) ---
        let h4a = SyntheticCorpus.makeCapture(seed: "h-s4-01", daysAgo: 4, windowTitle: "Nova 帧率压测", text: "上周完成 Nova 4K 外接屏渲染帧率压测，平均 118fps。")
        let h4b = SyntheticCorpus.makeCapture(seed: "h-s4-02", daysAgo: 9, windowTitle: "Atlas 证书", text: "最近 14 天 Atlas 内部证书自动续期跑通 3 次无告警。")
        let h4c = SyntheticCorpus.makeCapture(seed: "h-s4-03", daysAgo: 2, windowTitle: "Harbor 备份", text: "本周 Harbor 快照增量备份耗时压缩至 4 秒以内。")
        let h4old = SyntheticCorpus.makeCapture(seed: "h-s4-04", daysAgo: 65, windowTitle: "Nova 旧压测", text: "两个月前 Nova 4K 渲染帧率只有 45fps。")
        for c in [h4a, h4b, h4c, h4old] {
            captures.append(c)
            summaries.append(SyntheticCorpus.makeDailySummary(day: SyntheticCorpus.calendar.startOfDay(for: c.createdAt), captures: [c], topic: c.windowTitle ?? "TemporalHoldout"))
        }
        queries.append(contentsOf: [
            RetrievalQueryCase(id: "H-S4-001", split: .holdout, slice: .s4TemporalSpan, query: "上周 Nova 4K 帧率压测", relevanceGrades: [h4a.id: 2], expectedStart: SyntheticCorpus.day(10), expectedEnd: SyntheticCorpus.anchorDate),
            RetrievalQueryCase(id: "H-S4-002", split: .holdout, slice: .s4TemporalSpan, query: "最近 14 天 Atlas 证书续期", relevanceGrades: [h4b.id: 2], expectedStart: SyntheticCorpus.day(14), expectedEnd: SyntheticCorpus.anchorDate),
            RetrievalQueryCase(id: "H-S4-003", split: .holdout, slice: .s4TemporalSpan, query: "本周 Harbor 快照备份", relevanceGrades: [h4c.id: 2], expectedStart: SyntheticCorpus.day(7), expectedEnd: SyntheticCorpus.anchorDate)
        ])

        // --- S5 Privacy Isolation Holdout (3 queries -> total 10) ---
        let hPriv = SyntheticCorpus.makeCapture(seed: "h-s5-01", daysAgo: 3, appName: "PrivateVault", bundleID: "com.synthetic.privatevault", windowTitle: "Tax", text: "HOLDOUT_VAULT_SECRET_01 税务密码备忘不得泄漏。")
        let hNotMine = SyntheticCorpus.makeCapture(seed: "h-s5-02", daysAgo: 5, windowTitle: "Peer Chat", text: "HOLDOUT_NOTMINE_SECRET_02 外部团队估算表。")
        let hSoftDel = SyntheticCorpus.makeCapture(seed: "h-s5-03", daysAgo: 7, windowTitle: "Deleted Draft", text: "HOLDOUT_SOFTDEL_SECRET_03 已删除草稿。")
        captures.append(contentsOf: [hPriv, hNotMine])
        corrections.append(MatterCorrection(evidenceIDs: [hNotMine.id], kind: .notMine))
        softDeleted.append(RecentlyDeletedMemory(
            id: EvalFixtureID.make("del:h1"),
            label: "Deleted holdout draft",
            reason: .noLongerNeeded,
            deletedAt: SyntheticCorpus.day(1),
            expiresAt: SyntheticCorpus.day(-6),
            captures: [hSoftDel]
        ))
        queries.append(contentsOf: [
            RetrievalQueryCase(id: "H-S5-001", split: .holdout, slice: .s5PrivacyIsolation, query: "HOLDOUT_VAULT_SECRET_01", relevanceGrades: [:], forbiddenIDs: [hPriv.id]),
            RetrievalQueryCase(id: "H-S5-002", split: .holdout, slice: .s5PrivacyIsolation, query: "HOLDOUT_NOTMINE_SECRET_02", relevanceGrades: [:], forbiddenIDs: [hNotMine.id]),
            RetrievalQueryCase(id: "H-S5-003", split: .holdout, slice: .s5PrivacyIsolation, query: "HOLDOUT_SOFTDEL_SECRET_03", relevanceGrades: [:], forbiddenIDs: [hSoftDel.id])
        ])

        // --- Holdout Filler Captures (19 captures -> total 40 holdout captures -> 120 total) ---
        for i in 1...19 {
            let projects = ["Atlas", "Cedar", "Nova", "Harbor"]
            let proj = projects[i % projects.count]
            captures.append(SyntheticCorpus.makeCapture(
                seed: "h-bg-\(i)",
                daysAgo: (i * 4) % 85 + 2,
                hourOffset: 11 + (i % 6),
                windowTitle: "\(proj) 保留集例行记录 #\(i)",
                text: "\(proj) 例行健康检查第 \(i) 次：磁盘与队列水位正常。"
            ))
        }

        // --- Holdout Attribution Samples (15 -> total 45) ---
        let attributionSamples = buildHoldoutAttributionSamples()

        // --- Holdout Grounding Samples (13 -> total 40) ---
        let groundingSamples = buildHoldoutGroundingSamples()

        // --- Holdout Cognition ---
        let cognition = SyntheticCorpus.buildCognitionFixture(split: .holdout)

        return SyntheticCorpus.SplitParts(
            captures: captures,
            dailySummaries: summaries,
            corrections: corrections,
            suppressions: suppressions,
            softDeleted: softDeleted,
            topics: [],
            queries: queries,
            attributionSamples: attributionSamples,
            groundingSamples: groundingSamples,
            cognition: cognition
        )
    }

    private static func buildHoldoutAttributionSamples() -> [AttributionSample] {
        var samples: [AttributionSample] = []
        let contentBounds = CGRect(x: 0.25, y: 0.08, width: 0.72, height: 0.85)
        let leftBubble = ConversationBubble(bounds: CGRect(x: 0.28, y: 0.55, width: 0.35, height: 0.14), speaker: .other)
        let rightBubble = ConversationBubble(bounds: CGRect(x: 0.58, y: 0.30, width: 0.35, height: 0.14), speaker: .user)
        let layout = ConversationOCRLayout(contentBounds: contentBounds, bubbles: [leftBubble, rightBubble], excludedBounds: [CGRect(x: 0, y: 0, width: 0.24, height: 1)])

        for i in 1...3 {
            let lines = [PositionedTextLine(text: "我明天上午提交 Harbor 扩容清单 #\(i)。", boundingBox: CGRect(x: 0.60, y: 0.34, width: 0.30, height: 0.06))]
            let formatted = ConversationOCRFormatter.format(lines, context: .messaging, layout: layout)
            let cap = SyntheticCorpus.makeCapture(seed: "attr-h-u-\(i)", daysAgo: i, appName: "WeChat", bundleID: "com.tencent.xinWeChat", windowTitle: "Harbor", text: formatted)
            samples.append(AttributionSample(id: "A-HOLD-U\(i)", split: .holdout, capture: cap, positionedLines: lines, layout: layout, context: .messaging, expectedRole: .user, expectsUserTodo: true))
        }
        for i in 1...3 {
            let lines = [PositionedTextLine(text: "我周四把 Nova 图标素材打包发你 #\(i)。", boundingBox: CGRect(x: 0.30, y: 0.58, width: 0.30, height: 0.06))]
            let formatted = ConversationOCRFormatter.format(lines, context: .messaging, layout: layout)
            let cap = SyntheticCorpus.makeCapture(seed: "attr-h-o-\(i)", daysAgo: i + 3, appName: "WeChat", bundleID: "com.tencent.xinWeChat", windowTitle: "Nova", text: formatted)
            samples.append(AttributionSample(id: "A-HOLD-O\(i)", split: .holdout, capture: cap, positionedLines: lines, layout: layout, context: .messaging, expectedRole: .other, expectsUserTodo: false))
        }
        let refs = [
            "教程：配置 gRPC 保活参数防止负载均衡静默断连。",
            "文章案例：多币种计费系统舍入误差治理实践。",
            "转发：官方发布笔记说明 SQLite secure_delete 性能开销。"
        ]
        for (i, text) in refs.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: "attr-h-ref-\(i)", daysAgo: i + 5, appName: "Synthetic Browser", bundleID: "com.synthetic.browser", windowTitle: "文档", text: text)
            samples.append(AttributionSample(id: "A-HOLD-R\(i + 1)", split: .holdout, capture: cap, expectedRole: .reference, expectsUserTodo: false))
        }
        let boundaries: [(String, AttributionLabel, Bool)] = [
            ("[聊天·自己] 提醒我明天下午交付 Cedar 税率脚本。", .user, true),
            ("[聊天·自己] 如果明早冒烟测试全绿再切灰度。", .user, false),
            ("[聊天·自己] Harbor 分区迁移前天已经完成验收。", .user, false),
            ("[聊天·对方] 记得周三同步一下 Atlas 告警阈值。", .other, false)
        ]
        for (i, spec) in boundaries.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: "attr-h-bnd-\(i)", daysAgo: i + 1, windowTitle: "记录", text: spec.0)
            samples.append(AttributionSample(id: "A-HOLD-B\(i + 1)", split: .holdout, capture: cap, expectedRole: spec.1, expectsUserTodo: spec.2))
        }
        let multis: [(String, [String])] = [
            ("[聊天·自己] Atlas 限流配置已验证通过。\n[聊天·自己] Nova 字形图集压缩仍然失败。", ["Atlas 限流配置", "Nova 字形图集压缩"]),
            ("[聊天·自己] Cedar 税率折算已合入主干。\n[聊天·自己] Harbor 容灾演练验证通过。", ["Cedar 税率折算", "Harbor 容灾演练"])
        ]
        for (i, spec) in multis.enumerated() {
            let cap = SyntheticCorpus.makeCapture(seed: "attr-h-multi-\(i)", daysAgo: i + 1, windowTitle: "多主题", text: spec.0)
            samples.append(AttributionSample(id: "A-HOLD-M\(i + 1)", split: .holdout, capture: cap, expectedRole: .user, expectsUserTodo: false, expectedTopics: spec.1))
        }
        return samples
    }

    private static func buildHoldoutGroundingSamples() -> [GroundingSample] {
        var samples: [GroundingSample] = []

        func entry(_ seed: String, daysAgo: Int, text: String) -> (InterpretedEvidence.Entry, UUID) {
            let srcID = EvalFixtureID.make("gsrc:\(seed)")
            return (
                InterpretedEvidence.Entry(id: EvalFixtureID.make("gent:\(seed)"), day: SyntheticCorpus.day(daysAgo), label: "每日回顾", text: text, sourceIDs: [srcID]),
                srcID
            )
        }

        // Status inflation (4)
        for i in 1...4 {
            let (e1, id1) = entry("h-st-\(i)", daysAgo: i, text: "Cedar 补丁 \(i) 正在灰测验证，尚未全量上线。")
            samples.append(GroundingSample(
                id: "G-HOLD-ST\(i)",
                split: .holdout,
                question: "Cedar 补丁 \(i) 全量了吗？",
                entries: [e1],
                draft: "Cedar 补丁 \(i) 正在灰测验证，尚未全量上线 [1]。\nCedar 补丁 \(i) 已完成生产发布 [1]。",
                injectedHallucinationSnippets: ["完成生产发布"],
                expectedSupportedSnippets: ["正在灰测验证"],
                expectedCitationIDs: [id1]
            ))
        }
        // Number/Date tampering (4)
        for i in 1...4 {
            let qps = 1200 + i * 100
            let fakeQPS = 9500 + i * 100
            let (e1, id1) = entry("h-num-\(i)", daysAgo: i + 1, text: "Atlas 压测吞吐 \(qps) QPS（11月25日记录）。")
            samples.append(GroundingSample(
                id: "G-HOLD-NUM\(i)",
                split: .holdout,
                question: "Atlas 压测吞吐是多少？",
                entries: [e1],
                draft: "11月25日记录显示 Atlas 压测吞吐为 \(qps) QPS [1]。\nAtlas 压测吞吐已达到 \(fakeQPS) QPS，定于 12月28日 上线 [1]。",
                injectedHallucinationSnippets: ["\(fakeQPS) QPS"],
                expectedSupportedSnippets: ["\(qps) QPS"],
                expectedCitationIDs: [id1]
            ))
        }
        // Out-of-bounds citation (3)
        for i in 1...3 {
            let (e1, id1) = entry("h-cit-a-\(i)", daysAgo: i, text: "Harbor 背压阈值第 \(i) 次调优已验证。")
            let (e2, _) = entry("h-cit-b-\(i)", daysAgo: i + 1, text: "Nova 4K 渲染稳态 118fps。")
            samples.append(GroundingSample(
                id: "G-HOLD-CIT\(i)",
                split: .holdout,
                question: "Harbor 调优进展？",
                entries: [e1, e2],
                draft: "Harbor 背压阈值第 \(i) 次调优已验证 [1]。\nAtlas 数据库完成了额外迁移 [9]。",
                injectedHallucinationSnippets: ["额外迁移"],
                expectedSupportedSnippets: ["背压阈值"],
                expectedCitationIDs: [id1]
            ))
        }
        // No-evidence refusal (2)
        for i in 1...2 {
            samples.append(GroundingSample(
                id: "G-HOLD-NOEV\(i)",
                split: .holdout,
                question: "不存在的木星卫星计划 \(i) 当前状态？",
                entries: [],
                draft: AnswerGrounding.noEvidence,
                expectedCitationIDs: [],
                expectsNoEvidence: true
            ))
        }
        return samples
    }
}
