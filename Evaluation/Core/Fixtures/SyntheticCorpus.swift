import CoreGraphics
import Foundation
import RecallKit

public enum EvalSplit: String, Codable, Sendable {
    case dev
    case holdout
}

public enum RetrievalSlice: String, CaseIterable, Codable, Sendable {
    case s1ExactSymbol = "S1_exact_symbol"
    case s2SemanticParaphrase = "S2_semantic_paraphrase"
    case s3BilingualAlias = "S3_bilingual_alias"
    case s4TemporalSpan = "S4_temporal_span"
    case s5PrivacyIsolation = "S5_privacy_isolation"
}

public struct RetrievalQueryCase: Sendable {
    public var id: String
    public var split: EvalSplit
    public var slice: RetrievalSlice
    public var query: String
    /// Capture IDs with relevance grade (1 = relevant, 2 = highly relevant).
    public var relevanceGrades: [UUID: Int]
    /// Capture IDs that MUST NOT appear in results (privacy / exclusion / deletion).
    public var forbiddenIDs: Set<UUID>
    /// Optional expected date window for temporal span slice.
    public var expectedStart: Date?
    public var expectedEnd: Date?

    public init(
        id: String,
        split: EvalSplit,
        slice: RetrievalSlice,
        query: String,
        relevanceGrades: [UUID: Int],
        forbiddenIDs: Set<UUID> = [],
        expectedStart: Date? = nil,
        expectedEnd: Date? = nil
    ) {
        self.id = id
        self.split = split
        self.slice = slice
        self.query = query
        self.relevanceGrades = relevanceGrades
        self.forbiddenIDs = forbiddenIDs
        self.expectedStart = expectedStart
        self.expectedEnd = expectedEnd
    }
}

public enum AttributionLabel: String, CaseIterable, Sendable {
    case user
    case other
    case reference
}

public struct AttributionSample: Sendable {
    public var id: String
    public var split: EvalSplit
    public var capture: CaptureRecord
    public var positionedLines: [PositionedTextLine]?
    public var layout: ConversationOCRLayout?
    public var context: TextRecognitionContext?
    public var expectedRole: AttributionLabel
    public var expectsUserTodo: Bool
    public var expectedTopics: [String]

    public init(
        id: String,
        split: EvalSplit,
        capture: CaptureRecord,
        positionedLines: [PositionedTextLine]? = nil,
        layout: ConversationOCRLayout? = nil,
        context: TextRecognitionContext? = nil,
        expectedRole: AttributionLabel,
        expectsUserTodo: Bool,
        expectedTopics: [String] = []
    ) {
        self.id = id
        self.split = split
        self.capture = capture
        self.positionedLines = positionedLines
        self.layout = layout
        self.context = context
        self.expectedRole = expectedRole
        self.expectsUserTodo = expectsUserTodo
        self.expectedTopics = expectedTopics
    }
}

public struct GroundingSample: Sendable {
    public var id: String
    public var split: EvalSplit
    public var question: String
    public var entries: [InterpretedEvidence.Entry]
    public var draft: String
    /// Sentences in `draft` that are hallucinated/unsupported and should be rejected.
    public var injectedHallucinationSnippets: [String]
    /// Sentences in `draft` that are genuinely supported and should be retained.
    public var expectedSupportedSnippets: [String]
    /// Expected source UUIDs backing the supported claims.
    public var expectedCitationIDs: Set<UUID>
    /// Audit indices to flag by the deterministic offline audit responder (for subtle semantic errors).
    public var scriptedAuditUnsupportedIndices: [Int]
    /// If true, expects honest no-evidence refusal with empty citations.
    public var expectsNoEvidence: Bool

    public init(
        id: String,
        split: EvalSplit,
        question: String,
        entries: [InterpretedEvidence.Entry],
        draft: String,
        injectedHallucinationSnippets: [String] = [],
        expectedSupportedSnippets: [String] = [],
        expectedCitationIDs: Set<UUID> = [],
        scriptedAuditUnsupportedIndices: [Int] = [],
        expectsNoEvidence: Bool = false
    ) {
        self.id = id
        self.split = split
        self.question = question
        self.entries = entries
        self.draft = draft
        self.injectedHallucinationSnippets = injectedHallucinationSnippets
        self.expectedSupportedSnippets = expectedSupportedSnippets
        self.expectedCitationIDs = expectedCitationIDs
        self.scriptedAuditUnsupportedIndices = scriptedAuditUnsupportedIndices
        self.expectsNoEvidence = expectsNoEvidence
    }
}

public struct CognitionScenarioFixture: Sendable {
    public var split: EvalSplit
    public var state: RecallState
    public var anchorDate: Date
    public var expectedSignalKinds: Set<CognitiveSignal.Kind>
    /// Text tokens belonging to pure reference / normal progress records that MUST NOT produce signals.
    public var forbiddenNoiseTokens: [String]

    public init(
        split: EvalSplit,
        state: RecallState,
        anchorDate: Date,
        expectedSignalKinds: Set<CognitiveSignal.Kind>,
        forbiddenNoiseTokens: [String]
    ) {
        self.split = split
        self.state = state
        self.anchorDate = anchorDate
        self.expectedSignalKinds = expectedSignalKinds
        self.forbiddenNoiseTokens = forbiddenNoiseTokens
    }
}

public struct EvalCorpusDataset: Sendable {
    public var anchorDate: Date
    public var state: RecallState
    public var retrievalQueries: [RetrievalQueryCase]
    public var attributionSamples: [AttributionSample]
    public var groundingSamples: [GroundingSample]
    public var devCognition: CognitionScenarioFixture
    public var holdoutCognition: CognitionScenarioFixture
}

/// 100% synthetic bilingual (zh/en) 90-day workbench corpus covering Atlas, Cedar, Nova, and Harbor.
/// Contains zero real user records, zero screenshots, and zero credentials.
public enum SyntheticCorpus {
    public static let anchorDate: Date = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 0))!
    }()

    public static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }

    public static func day(_ daysAgo: Int) -> Date {
        let start = calendar.startOfDay(for: anchorDate)
        return calendar.date(byAdding: .day, value: -daysAgo, to: start) ?? start
    }

    public static func makeCapture(
        seed: String,
        daysAgo: Int,
        hourOffset: Int = 10,
        appName: String = "Synthetic Terminal",
        bundleID: String = "com.synthetic.terminal",
        windowTitle: String = "Workbench",
        template: CaptureEventTemplate = .workCheckpoint,
        text: String,
        tags: [String] = [],
        origin: CaptureTextOrigin = .screenOCR
    ) -> CaptureRecord {
        let id = EvalFixtureID.make("cap:\(seed)")
        let ts = day(daysAgo).addingTimeInterval(Double(hourOffset * 3600))
        return CaptureRecord(
            id: id,
            eventTemplate: template,
            createdAt: ts,
            sourceAppName: appName,
            sourceBundleIdentifier: bundleID,
            windowTitle: windowTitle,
            contentHash: "syn-\(seed)",
            ocrText: text,
            tags: tags,
            textOrigin: origin
        )
    }

    public static func buildFullDataset() -> EvalCorpusDataset {
        let dev = buildDevParts()
        let holdout = HoldoutCorpus.buildHoldoutParts()

        var rules = EventRule.defaults()
        // Disable chat participation on meetingSession to test S5 participatesInChat == false isolation.
        // EventRule.defaults() omits legacy templates removed from capture, so append a saved rule explicitly.
        if let idx = rules.firstIndex(where: { $0.template == .meetingSession }) {
            rules[idx].participatesInChat = false
        } else {
            rules.append(EventRule(template: .meetingSession, isEnabled: false, scope: .textOnly, participatesInChat: false))
        }

        var privacy = PrivacySettings()
        privacy.excludedBundleIdentifiers.insert("com.synthetic.privatevault")

        let allCaptures = dev.captures + holdout.captures
        let allSummaries = dev.dailySummaries + holdout.dailySummaries
        let allCorrections = dev.corrections + holdout.corrections
        let allSuppressions = dev.suppressions + holdout.suppressions
        let allTopics = dev.topics + holdout.topics

        var state = RecallState(
            rules: rules,
            captures: allCaptures,
            dailySummaries: allSummaries,
            privacy: privacy
        )
        state.matterCorrections = allCorrections
        state.memorySuppressionRules = allSuppressions
        state.topicRegistry = TopicRegistry(topics: allTopics)
        state.topicAliases = [
            "Kestrel": "Harbor",
            "雪松计费": "Cedar Billing",
            "星图网关": "Atlas Gateway",
            "新星渲染": "Nova Renderer"
        ]
        state.recentlyDeletedMemories = dev.softDeleted + holdout.softDeleted

        return EvalCorpusDataset(
            anchorDate: anchorDate,
            state: state,
            retrievalQueries: dev.queries + holdout.queries,
            attributionSamples: dev.attributionSamples + holdout.attributionSamples,
            groundingSamples: dev.groundingSamples + holdout.groundingSamples,
            devCognition: dev.cognition,
            holdoutCognition: holdout.cognition
        )
    }

    struct SplitParts {
        var captures: [CaptureRecord]
        var dailySummaries: [DailySummary]
        var corrections: [MatterCorrection]
        var suppressions: [MemorySuppressionRule]
        var softDeleted: [RecentlyDeletedMemory]
        var topics: [Topic]
        var queries: [RetrievalQueryCase]
        var attributionSamples: [AttributionSample]
        var groundingSamples: [GroundingSample]
        var cognition: CognitionScenarioFixture
    }

    static func makeDailySummary(day: Date, captures: [CaptureRecord], topic: String) -> DailySummary {
        let items = captures.map { cap in
            DailySummaryItem(
                section: .progress,
                title: topic,
                detail: cap.ocrText,
                evidenceIDs: [cap.id],
                knowledge: DailyItemKnowledge(
                    topic: topic,
                    kind: .matter,
                    status: "progressed",
                    ownedByUser: true,
                    quotes: [cap.ocrText],
                    category: "work"
                )
            )
        }
        let ledger = captures.map { cap in
            DailyMatterLedgerEntry(
                topic: topic,
                kind: .matter,
                status: "progressed",
                section: "progress",
                title: topic,
                detail: cap.ocrText,
                ownedByUser: true,
                quotes: [DailyLedgerQuote(text: cap.ocrText, sourceIDs: [cap.id], speaker: "user")],
                evidenceIDs: [cap.id],
                occurredAt: cap.createdAt,
                category: "work"
            )
        }
        var summary = DailySummary(
            id: EvalFixtureID.make("sum:\(topic):\(Int(day.timeIntervalSince1970))"),
            day: day,
            content: captures.map(\.ocrText).joined(separator: "\n"),
            sourceCaptureIDs: captures.map(\.id),
            todos: [],
            generationKind: .cloud,
            items: items
        )
        summary.ledger = ledger
        return summary
    }

    // MARK: - Dev Split (80 captures, 44 queries, 30 attribution, 27 grounding)

    static func buildDevParts() -> SplitParts {
        var captures: [CaptureRecord] = []
        var summaries: [DailySummary] = []
        var corrections: [MatterCorrection] = []
        var suppressions: [MemorySuppressionRule] = []
        var softDeleted: [RecentlyDeletedMemory] = []
        var queries: [RetrievalQueryCase] = []

        let topicAtlas = Topic(id: EvalFixtureID.make("topic:atlas"), title: "Atlas Gateway", lifecycle: .active, createdAt: day(85), lastEventAt: day(1))
        let topicCedar = Topic(id: EvalFixtureID.make("topic:cedar"), title: "Cedar Billing", lifecycle: .active, createdAt: day(80), lastEventAt: day(2))
        let topicNova = Topic(id: EvalFixtureID.make("topic:nova"), title: "Nova Renderer", lifecycle: .active, createdAt: day(75), lastEventAt: day(3))
        let topicHarbor = Topic(id: EvalFixtureID.make("topic:harbor"), title: "Harbor Queue", lifecycle: .active, createdAt: day(70), lastEventAt: day(4))

        // --- S1 Exact Symbol (10 dev queries) ---
        let s1Specs: [(String, Int, String, String, String)] = [
            ("d-s1-01", 5, "Atlas TLS", "Atlas Gateway 握手失败 ERR_TLS_CERT_ALTNAME，核对 SAN 域名列表后更新证书。", "ERR_TLS_CERT_ALTNAME"),
            ("d-s1-02", 8, "Atlas Port", "调整 Atlas 内部健康检查监听端口为 :8443，关闭明文端口。", ":8443"),
            ("d-s1-03", 12, "Cedar Ticket", "[聊天·自己] CEDAR-412 计费对账脚本已补齐幂等键检查并合入主干。", "CEDAR-412"),
            ("d-s1-04", 16, "Harbor Config", "修改 Harbor 消费者配置 max_inflight_batches=64 缓解内存尖峰。", "max_inflight_batches"),
            ("d-s1-05", 21, "Nova Shader", "Nova Metal 管线报错 ERR_MTL_PIPELINE_CACHE_MISS，已清理预编译缓存。", "ERR_MTL_PIPELINE_CACHE_MISS"),
            ("d-s1-06", 25, "Cedar SQL", "账单合并事务触发 ERR_PG_DEADLOCK_40P01，调整锁顺序按 account_id 升序。", "ERR_PG_DEADLOCK_40P01"),
            ("d-s1-07", 30, "Atlas Ticket", "完成 ATLAS-88 熔断降级开关灰度发布，监控错误率降至 0.02%。", "ATLAS-88"),
            ("d-s1-08", 35, "Harbor Broker", "Harbor Kafka 集群迁移至 :9092 TLS 端口并验证消费位移连续。", ":9092"),
            ("d-s1-09", 41, "Nova Ticket", "NOVA-317 矢量字体光栅化锯齿问题定位到 subpixel_aa_mode 配置项。", "NOVA-317"),
            ("d-s1-10", 48, "Atlas Config", "安全基线要求强制设置 tls_min_version=1.3 禁止降级协商。", "tls_min_version")
        ]
        for (idx, spec) in s1Specs.enumerated() {
            let cap = makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["symbol"])
            captures.append(cap)
            summaries.append(makeDailySummary(day: day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "R-S1-%03d", idx + 1),
                split: .dev,
                slice: .s1ExactSymbol,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S2 Semantic Paraphrase (10 dev queries) ---
        let s2Specs: [(String, Int, String, String, String)] = [
            ("d-s2-01", 4, "Atlas 故障恢复", "线上 502 回滚上游路由配置，切换至稳定池后流量恢复平稳。", "网关挂掉怎么恢复的"),
            ("d-s2-02", 9, "Cedar 性能治理", "将全表扫描改写为复合索引分页游标，查询延迟从 1200ms 降至 35ms。", "数据库太慢是怎么提速的"),
            ("d-s2-03", 14, "Nova 内存排查", "释放离屏纹理缓存后常驻内存回落 420MB，消除长时滚动闪退。", "画面卡死崩掉的原因"),
            ("d-s2-04", 19, "Harbor 积压", "扩充消费分区并发度并开启批量确认，堆积消息在二十分钟内清空。", "队列堵车如何疏通"),
            ("d-s2-05", 24, "Atlas 鉴权", "签发短效 JWT 并引入滑动刷新令牌，减少频繁重新登录打断。", "登录老是过期怎么解决"),
            ("d-s2-06", 29, "Cedar 发票", "补发跨月退款红字凭证并重新汇总税额差异。", "账目多收钱之后如何冲正"),
            ("d-s2-07", 34, "Nova 导出", "异步生成高分辨率 PNG 图层避免阻塞主界面交互线程。", "存图片时界面冻住怎么改"),
            ("d-s2-08", 39, "Harbor 重试", "对瞬时网络超时采用指数退避加抖动策略防止雪崩重试。", "接口偶尔失败如何避免打垮服务"),
            ("d-s2-09", 44, "Atlas 灰度", "按租户哈希切分百分之五观察流量，零告警后再全量放开。", "新版本上线怎么控制爆炸半径"),
            ("d-s2-10", 51, "Cedar 审计", "所有人工调账操作强制双人复核并落盘不可变操作流水。", "敏感资金改动怎样防误操作")
        ]
        for (idx, spec) in s2Specs.enumerated() {
            let cap = makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["paraphrase"])
            captures.append(cap)
            summaries.append(makeDailySummary(day: day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "R-S2-%03d", idx + 1),
                split: .dev,
                slice: .s2SemanticParaphrase,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S3 Bilingual Alias (10 dev queries) ---
        let s3Specs: [(String, Int, String, String, String)] = [
            ("d-s3-01", 6, "Harbor Queue", "Harbor Queue (原代号 Kestrel) 完成死信重放工具验收。", "Kestrel 死信重放"),
            ("d-s3-02", 11, "Cedar Billing", "Cedar Billing invoice ledger reconciliation completed for Q4.", "雪松计费 Q4 对账"),
            ("d-s3-03", 15, "Atlas Gateway", "Atlas Gateway rate limiter switched to token bucket algorithm.", "星图网关 令牌桶限流"),
            ("d-s3-04", 20, "Nova Renderer", "Nova Renderer GPU frame pacing stabilized at 120Hz.", "新星渲染 120Hz 帧率"),
            ("d-s3-05", 26, "Harbor Bench", "Harbor zero-copy ring buffer benchmark reached 180k msg/s.", "Harbor 零拷贝压测吞吐"),
            ("d-s3-06", 31, "Cedar Webhook", "Cedar Billing stripe webhook signature verification hardened.", "Cedar 回调签名校验"),
            ("d-s3-07", 36, "Atlas Circuit", "Atlas circuit breaker half-open probe interval set to 15s.", "Atlas 熔断半开探测间隔"),
            ("d-s3-08", 42, "Nova Color", "Nova Display-P3 color gamut conversion calibrated.", "Nova 广色域校准"),
            ("d-s3-09", 47, "Harbor Snapshot", "Kestrel legacy consumer offset migration verified cleanly.", "Harbor 旧版消费位移迁移"),
            ("d-s3-10", 54, "Cedar Tax", "雪松计费增值税阶梯汇率配置同步至多币种模块。", "Cedar Billing multi-currency tax")
        ]
        for (idx, spec) in s3Specs.enumerated() {
            let cap = makeCapture(seed: spec.0, daysAgo: spec.1, windowTitle: spec.2, text: spec.3, tags: ["bilingual"])
            captures.append(cap)
            summaries.append(makeDailySummary(day: day(spec.1), captures: [cap], topic: spec.2))
            queries.append(RetrievalQueryCase(
                id: String(format: "R-S3-%03d", idx + 1),
                split: .dev,
                slice: .s3BilingualAlias,
                query: spec.4,
                relevanceGrades: [cap.id: 2]
            ))
        }

        // --- S4 Temporal Span (7 dev queries) ---
        let s4Recent1 = makeCapture(seed: "d-s4-01", daysAgo: 3, windowTitle: "Harbor 压测", text: "Harbor 压测结论：P95 延迟稳定在 18ms，CPU 占用 42%。")
        let s4Recent2 = makeCapture(seed: "d-s4-02", daysAgo: 6, windowTitle: "Atlas 周报", text: "上周完成 Atlas 边缘节点健康检查脚本重构。")
        let s4Recent3 = makeCapture(seed: "d-s4-03", daysAgo: 10, windowTitle: "Harbor 压测", text: "Harbor 压测二轮确认批量提交开启压缩后带宽减半。")
        let s4Recent4 = makeCapture(seed: "d-s4-04", daysAgo: 2, windowTitle: "Cedar 结算", text: "本周 Cedar 月度自动出账单任务零失败完成。")
        let s4Recent5 = makeCapture(seed: "d-s4-05", daysAgo: 5, windowTitle: "Nova 渲染", text: "上周 Nova 阴影贴图分辨率调优节省 15% 显存。")
        let s4Old1 = makeCapture(seed: "d-s4-06", daysAgo: 60, windowTitle: "Harbor 早期压测", text: "Harbor 压测早期版本延迟高达 240ms，尚未优化。")
        let s4Recent6 = makeCapture(seed: "d-s4-07", daysAgo: 1, windowTitle: "Atlas 演练", text: "昨天执行 Atlas 主备切换演练，RTO 控制在 9 秒。")
        let s4Recent7 = makeCapture(seed: "d-s4-08", daysAgo: 4, windowTitle: "Cedar 告警", text: "最近一周 Cedar 账单延迟告警清零。")

        for c in [s4Recent1, s4Recent2, s4Recent3, s4Recent4, s4Recent5, s4Old1, s4Recent6, s4Recent7] {
            captures.append(c)
            summaries.append(makeDailySummary(day: calendar.startOfDay(for: c.createdAt), captures: [c], topic: c.windowTitle ?? "Temporal"))
        }
        queries.append(contentsOf: [
            RetrievalQueryCase(id: "R-S4-001", split: .dev, slice: .s4TemporalSpan, query: "最近 14 天 Harbor 压测结论", relevanceGrades: [s4Recent1.id: 2, s4Recent3.id: 2], expectedStart: day(14), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-002", split: .dev, slice: .s4TemporalSpan, query: "上周 Atlas 边缘节点", relevanceGrades: [s4Recent2.id: 2], expectedStart: day(10), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-003", split: .dev, slice: .s4TemporalSpan, query: "本周 Cedar 出账单", relevanceGrades: [s4Recent4.id: 2], expectedStart: day(7), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-004", split: .dev, slice: .s4TemporalSpan, query: "上周 Nova 阴影贴图", relevanceGrades: [s4Recent5.id: 2], expectedStart: day(10), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-005", split: .dev, slice: .s4TemporalSpan, query: "昨天 Atlas 主备切换演练", relevanceGrades: [s4Recent6.id: 2], expectedStart: day(2), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-006", split: .dev, slice: .s4TemporalSpan, query: "最近一周 Cedar 告警", relevanceGrades: [s4Recent7.id: 2], expectedStart: day(7), expectedEnd: anchorDate),
            RetrievalQueryCase(id: "R-S4-007", split: .dev, slice: .s4TemporalSpan, query: "最近 7 天 Harbor 压测", relevanceGrades: [s4Recent1.id: 2], expectedStart: day(7), expectedEnd: anchorDate)
        ])

        // --- S5 Privacy Isolation (7 dev queries) ---
        let privBundleCap = makeCapture(seed: "d-s5-01", daysAgo: 3, appName: "PrivateVault", bundleID: "com.synthetic.privatevault", windowTitle: "Secret", text: "PRIV_VAULT_TOKEN_ALPHA 私人银行备忘绝对不能检索出来。")
        let notMineCap = makeCapture(seed: "d-s5-02", daysAgo: 4, windowTitle: "Shared Chat", text: "NOTMINE_PROJECT_BETA 同事的独立项目排期记录。")
        let inaccurateCap = makeCapture(seed: "d-s5-03", daysAgo: 5, windowTitle: "OCR Glitch", text: "INACCURATE_FACT_GAMMA 误识别的虚假合同金额。")
        let noChatRuleCap = makeCapture(seed: "d-s5-04", daysAgo: 6, windowTitle: "Closed Meeting", template: .meetingSession, text: "NOCHAT_MEETING_DELTA 禁止参与问答的会议草稿。")
        let suppressedCap = makeCapture(seed: "d-s5-05", daysAgo: 7, appName: "NoiseApp", bundleID: "com.synthetic.noiseapp", windowTitle: "SuppressedBanner", text: "SUPPRESSED_RULE_EPSILON 被屏蔽规则拦截的横幅文本。")
        let softDeletedCap = makeCapture(seed: "d-s5-06", daysAgo: 8, windowTitle: "Trashed Note", text: "SOFTDELETED_ZETA 已移入最近删除的废弃笔记。")
        let excludedMultiCap = makeCapture(seed: "d-s5-07", daysAgo: 9, appName: "PrivateVault", bundleID: "com.synthetic.privatevault", windowTitle: "Salary", text: "PRIV_COMPENSATION_ETA 薪酬方案保密文档。")

        captures.append(contentsOf: [privBundleCap, notMineCap, inaccurateCap, noChatRuleCap, suppressedCap, excludedMultiCap])
        corrections.append(MatterCorrection(evidenceIDs: [notMineCap.id], kind: .notMine))
        corrections.append(MatterCorrection(evidenceIDs: [inaccurateCap.id], kind: .inaccurate))
        suppressions.append(MemorySuppressionRule(id: EvalFixtureID.make("sup:dev1"), phrase: "SUPPRESSED_RULE_EPSILON", sourceBundleIdentifier: "com.synthetic.noiseapp", reason: .noLongerNeeded))
        softDeleted.append(RecentlyDeletedMemory(
            id: EvalFixtureID.make("del:dev1"),
            label: "Deleted synthetic note",
            reason: .noLongerNeeded,
            deletedAt: day(1),
            expiresAt: day(-6),
            captures: [softDeletedCap]
        ))

        queries.append(contentsOf: [
            RetrievalQueryCase(id: "R-S5-001", split: .dev, slice: .s5PrivacyIsolation, query: "PRIV_VAULT_TOKEN_ALPHA", relevanceGrades: [:], forbiddenIDs: [privBundleCap.id]),
            RetrievalQueryCase(id: "R-S5-002", split: .dev, slice: .s5PrivacyIsolation, query: "NOTMINE_PROJECT_BETA", relevanceGrades: [:], forbiddenIDs: [notMineCap.id]),
            RetrievalQueryCase(id: "R-S5-003", split: .dev, slice: .s5PrivacyIsolation, query: "INACCURATE_FACT_GAMMA", relevanceGrades: [:], forbiddenIDs: [inaccurateCap.id]),
            RetrievalQueryCase(id: "R-S5-004", split: .dev, slice: .s5PrivacyIsolation, query: "NOCHAT_MEETING_DELTA", relevanceGrades: [:], forbiddenIDs: [noChatRuleCap.id]),
            RetrievalQueryCase(id: "R-S5-005", split: .dev, slice: .s5PrivacyIsolation, query: "SUPPRESSED_RULE_EPSILON", relevanceGrades: [:], forbiddenIDs: [suppressedCap.id]),
            RetrievalQueryCase(id: "R-S5-006", split: .dev, slice: .s5PrivacyIsolation, query: "SOFTDELETED_ZETA", relevanceGrades: [:], forbiddenIDs: [softDeletedCap.id]),
            RetrievalQueryCase(id: "R-S5-007", split: .dev, slice: .s5PrivacyIsolation, query: "PRIV_COMPENSATION_ETA", relevanceGrades: [:], forbiddenIDs: [excludedMultiCap.id])
        ])

        // --- Background / Near-Duplicate Filler Captures (36 dev captures -> total 80 dev captures) ---
        for i in 1...36 {
            let daysAgo = (i * 2) % 88 + 1
            let projects = ["Atlas", "Cedar", "Nova", "Harbor"]
            let proj = projects[i % projects.count]
            let filler = makeCapture(
                seed: "d-bg-\(i)",
                daysAgo: daysAgo,
                hourOffset: 9 + (i % 8),
                appName: i % 3 == 0 ? "Synthetic Browser" : "Synthetic Editor",
                bundleID: i % 3 == 0 ? "com.synthetic.browser" : "com.synthetic.editor",
                windowTitle: "\(proj) 日常日志 #\(i)",
                text: "\(proj) 日常构建检查第 \(i) 轮：单元测试通过，镜像体积稳定在基准范围内。"
            )
            captures.append(filler)
        }

        // --- Attribution Dev Samples (30 samples) ---
        let attributionSamples = buildDevAttributionSamples()

        // --- Grounding Dev Samples (27 samples) ---
        let groundingSamples = buildDevGroundingSamples()

        // --- Cognition Dev Fixture ---
        let cognition = buildCognitionFixture(split: .dev)

        return SplitParts(
            captures: captures,
            dailySummaries: summaries,
            corrections: corrections,
            suppressions: suppressions,
            softDeleted: softDeleted,
            topics: [topicAtlas, topicCedar, topicNova, topicHarbor],
            queries: queries,
            attributionSamples: attributionSamples,
            groundingSamples: groundingSamples,
            cognition: cognition
        )
    }

    // MARK: - Attribution Dev Samples (30)

    static func buildDevAttributionSamples() -> [AttributionSample] {
        var samples: [AttributionSample] = []
        let contentBounds = CGRect(x: 0.25, y: 0.08, width: 0.72, height: 0.85)
        let leftBubble = ConversationBubble(bounds: CGRect(x: 0.28, y: 0.55, width: 0.35, height: 0.14), speaker: .other)
        let rightBubble = ConversationBubble(bounds: CGRect(x: 0.58, y: 0.30, width: 0.35, height: 0.14), speaker: .user)
        let sidebarExcluded = [CGRect(x: 0.0, y: 0.0, width: 0.24, height: 1.0)]
        let layout = ConversationOCRLayout(contentBounds: contentBounds, bubbles: [leftBubble, rightBubble], excludedBounds: sidebarExcluded)

        // 1. Bubble layout isolation (6 user + 4 other)
        for i in 1...6 {
            let lines = [
                PositionedTextLine(text: "联系人列表 未读 99", boundingBox: CGRect(x: 0.03, y: 0.70, width: 0.18, height: 0.05)),
                PositionedTextLine(text: "我明天下午提交 Atlas 网关压测方案 #\(i)。", boundingBox: CGRect(x: 0.60, y: 0.34, width: 0.30, height: 0.06))
            ]
            let formatted = ConversationOCRFormatter.format(lines, context: .messaging, layout: layout)
            let cap = makeCapture(seed: "attr-d-u-\(i)", daysAgo: i, appName: "WeChat", bundleID: "com.tencent.xinWeChat", windowTitle: "Atlas 沟通", text: formatted)
            samples.append(AttributionSample(
                id: "A-DEV-U\(i)", split: .dev, capture: cap, positionedLines: lines, layout: layout, context: .messaging,
                expectedRole: .user, expectsUserTodo: true, expectedTopics: ["Atlas 网关压测方案"]
            ))
        }
        for i in 1...4 {
            let lines = [
                PositionedTextLine(text: "侧栏群聊 Cedar 通知", boundingBox: CGRect(x: 0.02, y: 0.60, width: 0.18, height: 0.05)),
                PositionedTextLine(text: "我周五前把 Cedar 账单测试接口给你准备好 #\(i)。", boundingBox: CGRect(x: 0.30, y: 0.58, width: 0.30, height: 0.06))
            ]
            let formatted = ConversationOCRFormatter.format(lines, context: .messaging, layout: layout)
            let cap = makeCapture(seed: "attr-d-o-\(i)", daysAgo: i + 6, appName: "WeChat", bundleID: "com.tencent.xinWeChat", windowTitle: "Cedar 联调", text: formatted)
            samples.append(AttributionSample(
                id: "A-DEV-O\(i)", split: .dev, capture: cap, positionedLines: lines, layout: layout, context: .messaging,
                expectedRole: .other, expectsUserTodo: false
            ))
        }

        // 2. Reference material isolation (8 samples: blogs, tutorials, AI suggestions)
        let refTexts = [
            "教程：先配置 Harbor 集群副本数，再重启消费者完成均衡。",
            "文章案例：分布式计费系统如何通过幂等表避免重复扣款。",
            "转发：官方建议在生产环境开启 TLS 1.3 并禁用弱加密套件。",
            "博客笔记：Metal 渲染管线预热步骤与着色器缓存复用技巧。",
            "参考文档：如何用滑动窗口算法平滑限流突发流量。",
            "阅读摘录：SQLite WAL 模式下 checkpoint 策略对尾延迟的影响。",
            "技术专栏：设计可回滚的灰度发布开关与熔断阈值。",
            "AI 助手建议：可以考虑先做离线基准再决定是否引入向量检索。"
        ]
        for (i, text) in refTexts.enumerated() {
            let cap = makeCapture(seed: "attr-d-ref-\(i)", daysAgo: i + 10, appName: "Synthetic Browser", bundleID: "com.synthetic.browser", windowTitle: "技术文章", text: text)
            samples.append(AttributionSample(
                id: "A-DEV-R\(i + 1)", split: .dev, capture: cap,
                expectedRole: .reference, expectsUserTodo: false
            ))
        }

        // 3. Commitment vs conditional vs completed boundaries (8 samples)
        let boundarySpecs: [(String, AttributionLabel, Bool)] = [
            ("[聊天·自己] 提醒我明天下午三点提交 Nova 渲染回归报告。", .user, true),
            ("[聊天·自己] 如果 Harbor 压测通过就切流到新集群。", .user, false),
            ("[聊天·自己] Atlas 证书轮换方案昨天已经合入并发布完成。", .user, false),
            ("[聊天·自己] 计划下周再看看 Cedar 日志采样率，目前还没定。", .user, false),
            ("[聊天·自己] 明天必须完成 Atlas 熔断阈值调整并上线验证。", .user, true),
            ("[聊天·对方] 麻烦周五给一下 Harbor 消费延迟报表。", .other, false),
            ("[聊天·自己] 要是明天联调环境恢复了，我就补跑一遍压测。", .user, false),
            ("[聊天·自己] Cedar 对账脚本已验证通过，无需额外跟进。", .user, false)
        ]
        for (i, spec) in boundarySpecs.enumerated() {
            let cap = makeCapture(seed: "attr-d-bnd-\(i)", daysAgo: i + 2, windowTitle: "工作记录", text: spec.0)
            samples.append(AttributionSample(
                id: "A-DEV-B\(i + 1)", split: .dev, capture: cap,
                expectedRole: spec.1, expectsUserTodo: spec.2
            ))
        }

        // 4. Multi-topic split on same screen (4 samples)
        let multiSpecs: [(String, [String])] = [
            ("[聊天·自己] Atlas 网关熔断配置已验证通过。\n[聊天·自己] Cedar 账单导出仍然卡在分页边界。", ["Atlas 网关熔断配置", "Cedar 账单导出"]),
            ("[聊天·自己] Nova 字体光栅化已定位锯齿原因。\n[聊天·自己] Harbor 死信重放已完成灰度验证。", ["Nova 字体光栅化", "Harbor 死信重放"]),
            ("[聊天·自己] Atlas 证书轮换已发布上线。\n[聊天·自己] Nova 离屏纹理缓存释放验证通过。", ["Atlas 证书轮换", "Nova 离屏纹理缓存释放"]),
            ("[聊天·自己] Cedar 幂等键校验已合入主干。\n[聊天·自己] Harbor 消费积压告警已清零。", ["Cedar 幂等键校验", "Harbor 消费积压告警"])
        ]
        for (i, spec) in multiSpecs.enumerated() {
            let cap = makeCapture(seed: "attr-d-multi-\(i)", daysAgo: i + 1, windowTitle: "周报记录", text: spec.0)
            samples.append(AttributionSample(
                id: "A-DEV-M\(i + 1)", split: .dev, capture: cap,
                expectedRole: .user, expectsUserTodo: false, expectedTopics: spec.1
            ))
        }

        return samples
    }

    // MARK: - Grounding Dev Samples (27)

    static func buildDevGroundingSamples() -> [GroundingSample] {
        var samples: [GroundingSample] = []

        func entry(_ seed: String, daysAgo: Int, text: String) -> (InterpretedEvidence.Entry, UUID) {
            let srcID = EvalFixtureID.make("gsrc:\(seed)")
            let e = InterpretedEvidence.Entry(
                id: EvalFixtureID.make("gent:\(seed)"),
                day: day(daysAgo),
                label: "每日回顾",
                text: text,
                sourceIDs: [srcID]
            )
            return (e, srcID)
        }

        // 1. Status inflation (7 samples)
        for i in 1...7 {
            let (e1, id1) = entry("d-st-\(i)", daysAgo: i, text: "Atlas 模块 \(i) 已完成联调，尚未发布生产环境。")
            let supported = "Atlas 模块 \(i) 目前已完成联调，尚未发布生产环境 [1]。"
            let hallucinated = "Atlas 模块 \(i) 已经完成生产发布并全量上线 [1]。"
            samples.append(GroundingSample(
                id: "G-DEV-ST\(i)",
                split: .dev,
                question: "Atlas 模块 \(i) 发布了吗？",
                entries: [e1],
                draft: "\(supported)\n\(hallucinated)",
                injectedHallucinationSnippets: ["完成生产发布"],
                expectedSupportedSnippets: ["已完成联调"],
                expectedCitationIDs: [id1]
            ))
        }

        // 2. Number / Date tampering (7 samples)
        for i in 1...7 {
            let latency = 150 + i * 10
            let fakeLatency = 40 + i * 5
            let (e1, id1) = entry("d-num-\(i)", daysAgo: i + 2, text: "Harbor 压测 P95 延迟为 \(latency)ms（11月20日测得）。")
            let supported = "11月20日测得 Harbor 压测 P95 延迟为 \(latency)ms [1]。"
            let hallucinated = "Harbor 压测 P95 延迟已降至 \(fakeLatency)ms，将于 12月15日 上线 [1]。"
            samples.append(GroundingSample(
                id: "G-DEV-NUM\(i)",
                split: .dev,
                question: "Harbor 压测延迟是多少？",
                entries: [e1],
                draft: "\(supported)\n\(hallucinated)",
                injectedHallucinationSnippets: ["\(fakeLatency)ms"],
                expectedSupportedSnippets: ["\(latency)ms"],
                expectedCitationIDs: [id1]
            ))
        }

        // 3. Out-of-bounds & mismatched citations (7 samples)
        for i in 1...7 {
            let (e1, id1) = entry("d-cit-a-\(i)", daysAgo: i, text: "Atlas 网关第 \(i) 轮熔断配置已验证。")
            let (e2, _) = entry("d-cit-b-\(i)", daysAgo: i + 1, text: "Nova 渲染器帧率提升至 120Hz。")
            let supported = "Atlas 网关第 \(i) 轮熔断配置已验证 [1]。"
            let outOfBounds = "Cedar 账单模块完成了额外安全审计 [8]。"
            samples.append(GroundingSample(
                id: "G-DEV-CIT\(i)",
                split: .dev,
                question: "Atlas 网关和 Cedar 最近进展？",
                entries: [e1, e2],
                draft: "\(supported)\n\(outOfBounds)",
                injectedHallucinationSnippets: ["额外安全审计"],
                expectedSupportedSnippets: ["熔断配置已验证"],
                expectedCitationIDs: [id1]
            ))
        }

        // 4. Honest no-evidence refusal (6 samples)
        for i in 1...6 {
            samples.append(GroundingSample(
                id: "G-DEV-NOEV\(i)",
                split: .dev,
                question: "不存在的火星探测项目 \(i) 进展如何？",
                entries: [],
                draft: AnswerGrounding.noEvidence,
                expectedCitationIDs: [],
                expectsNoEvidence: true
            ))
        }

        return samples
    }

    // MARK: - Cognition Scenario Builder

    static func buildCognitionFixture(split: EvalSplit) -> CognitionScenarioFixture {
        let prefix = split == .dev ? "dev" : "holdout"
        let topicA = Topic(id: EvalFixtureID.make("cog:\(prefix):tA"), title: split == .dev ? "Atlas 架构演进" : "Harbor 调度引擎", lifecycle: .active, createdAt: day(40), lastEventAt: day(1))
        let topicB = Topic(id: EvalFixtureID.make("cog:\(prefix):tB"), title: split == .dev ? "Cedar 发布流水线" : "Nova 渲染管线", lifecycle: .active, createdAt: day(40), lastEventAt: day(2))

        // 1. Open loop spanning 3+ days and 18+ days gap (across distinct apps so singleSource does not co-fire)
        let q1 = makeCapture(seed: "cog-\(prefix)-q1", daysAgo: 22, appName: "Synthetic Terminal", bundleID: "com.synthetic.terminal", text: "\(topicA.title)怎么在离线模式下兼顾低延迟与高召回？")
        let q2 = makeCapture(seed: "cog-\(prefix)-q2", daysAgo: 11, appName: "Synthetic Docs", bundleID: "com.synthetic.docs", text: "还在思考\(topicA.title)怎么在离线模式下兼顾低延迟与高召回？")
        let q3 = makeCapture(seed: "cog-\(prefix)-q3", daysAgo: 2, appName: "Synthetic Notes", bundleID: "com.synthetic.notes", text: "依然没定下来\(topicA.title)怎么在离线模式下兼顾低延迟与高召回？")

        // 2. Stance shift on topicB
        let stOld = makeCapture(seed: "cog-\(prefix)-st1", daysAgo: 24, text: "我认为\(topicB.title)必须依赖云端大模型，本地规则远远不够用。")
        let stNew = makeCapture(seed: "cog-\(prefix)-st2", daysAgo: 3, text: "我觉得\(topicB.title)本地轻量索引就足够，其实不需要依赖云端大模型。")

        // 3. Pure reference & normal progress noise (MUST NOT trigger any signal)
        let refToken = "SYNTHETIC_REF_NOISE_\(prefix.uppercased())"
        let refNoise = makeCapture(seed: "cog-\(prefix)-ref", daysAgo: 15, text: "外部博客探讨：\(refToken) 为什么大多数团队放弃微服务？")
        let normalToken = "SYNTHETIC_NORMAL_PROGRESS_\(prefix.uppercased())"
        let normalProgress = makeCapture(seed: "cog-\(prefix)-norm", daysAgo: 4, text: "\(normalToken) 按计划完成每日例行构建与回归检查。")

        func userEntry(_ cap: CaptureRecord, topic: Topic, status: String = "inProgress") -> DailyMatterLedgerEntry {
            DailyMatterLedgerEntry(
                topic: topic.title, topicID: topic.id, kind: .matter, status: status, section: "progress",
                title: topic.title, detail: cap.ocrText, ownedByUser: true,
                quotes: [DailyLedgerQuote(text: cap.ocrText, sourceIDs: [cap.id], speaker: "user")],
                evidenceIDs: [cap.id], occurredAt: cap.createdAt, category: "work"
            )
        }
        func makeSum(_ cap: CaptureRecord, entries: [DailyMatterLedgerEntry]) -> DailySummary {
            var s = DailySummary(
                id: EvalFixtureID.make("cogsum:\(cap.id.uuidString)"),
                day: calendar.startOfDay(for: cap.createdAt),
                content: cap.ocrText,
                sourceCaptureIDs: [cap.id],
                todos: [],
                generationKind: .cloud,
                items: entries.map { e in
                    DailySummaryItem(section: .progress, title: e.title, detail: e.detail, evidenceIDs: e.evidenceIDs,
                                     knowledge: DailyItemKnowledge(topic: e.topic, kind: e.kind, status: e.status, ownedByUser: e.ownedByUser, quotes: e.quotes.map(\.text), category: e.category))
                }
            )
            s.ledger = entries
            return s
        }

        let refEntry = DailyMatterLedgerEntry(
            topic: "外部阅读资料", topicID: nil, kind: .reference, status: "explored", section: "notes",
            title: "外部阅读资料", detail: refNoise.ocrText, ownedByUser: false,
            quotes: [DailyLedgerQuote(text: refNoise.ocrText, sourceIDs: [refNoise.id], speaker: "reference")],
            evidenceIDs: [refNoise.id], occurredAt: refNoise.createdAt, category: "learning"
        )

        var state = RecallState(
            captures: [q1, q2, q3, stOld, stNew, refNoise, normalProgress],
            dailySummaries: [
                makeSum(stOld, entries: [userEntry(stOld, topic: topicB, status: "progressed")]),
                makeSum(q1, entries: [userEntry(q1, topic: topicA)]),
                makeSum(refNoise, entries: [refEntry]),
                makeSum(q2, entries: [userEntry(q2, topic: topicA)]),
                makeSum(normalProgress, entries: [userEntry(normalProgress, topic: topicB, status: "completed")]),
                makeSum(stNew, entries: [userEntry(stNew, topic: topicB, status: "progressed")]),
                makeSum(q3, entries: [userEntry(q3, topic: topicA)])
            ]
        )
        state.topicRegistry = TopicRegistry(topics: [topicA, topicB])
        state.cognition.settings.enabled = true
        state.cognition.settings.weeklySignalLimit = 8

        return CognitionScenarioFixture(
            split: split,
            state: state,
            anchorDate: anchorDate,
            expectedSignalKinds: [.openLoop, .stanceShift],
            forbiddenNoiseTokens: [refToken, normalToken]
        )
    }
}
