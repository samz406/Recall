# Recall 持续认知服务（Memory 4.0 / 5.0）下一阶段优化方案

> 状态：待实施设计文档（基于 [cognitive-service-plan.md](file:///Users/lilin/dev/source_code/local_assistant/docs/cognitive-service-plan.md) 首版落地代码的审视与演进方案）。
> 日期：2026-12-07

## 0. 概览与优先级

首版实现已经跑通了「每日回顾账本 → 认知抽取 → 六类检测器 → 思考页 / 今天页 / 问一问 / 回答飞轮」的完整闭环。但在**几千条记录的大档案规模**与**跨月长期使用**场景下，当前实现在**增量一致性、计算开销、信号召回精度、飞轮交互阻力**四个维度仍有 8 项明确的优化空间。

| 优先级 | 编号 | 优化项 | 解决的核心问题 | 涉及模块 |
|---|---|---|---|---|
| **P0（一致性与性能）** | 1 | 模型精炼配对去重与核验关系持久化 | 消除同一主题多条观点的重复请求；防止周配额满时丢失模型已核验的 `stanceShift` | `CognitionModels` / `CognitionRefiner` / `CognitionStore` |
| **P0（一致性与性能）** | 2 | 每日回顾重生成时的旧账本贡献撤回 | 解决 `DailySummary` 重跑或纠正后认知层“只增不减”、残留旧观点的问题 | `CognitionModels` / `CognitionExtractor` / `CognitionStore` |
| **P0（一致性与性能）** | 3 | 概念向量增量入库与检测器共享快照 | 消除新增 1 个概念即全库重算 `NLContextualEmbedding` 及检测器重复扫全库的开销 | `ConceptIndex` / `SQLiteIntelligenceIndex` / `CognitionDetectors` |
| **P0（一致性与性能）** | 4 | 主题合并（`saveTopicGroup`）联动迁移认知引用 | 合并同源主题后自动归并 `topicID` 与 `subjectKey`，串起合并前后的观点演进 | `Storage` / `CognitionModels` |
| **P1（质量与检索）** | 5 | 借力「每日回顾」顺带抽取认知线索（零额外请求） | 弥补纯关键词正则漏判隐含决策、误收细碎疑问及泛化概念词的短板 | `DailySummary` / `DirectDailyReview` / `CognitionExtractor` |
| **P1（质量与检索）** | 6 | 「问一问」元认知问题本地直通路由 | 问未决问题、观点变化、重心偏移时跳过首轮规划请求，降低延迟并提升命中率 | `AskAgent` / `MemoryReadTools` |
| **P2（交互与时机）** | 7 | 思考卡片原地快答 & 转提醒取消无残留 | 去掉必须弹窗才能回答的阻力；取消提醒时间弹窗时不再残留 `.proposed` 待确认项 | `ThinkingView` / `CognitionAppModel` / `Storage` |
| **P2（交互与时机）** | 8 | 写入当下的即时认知回响（In-the-Moment Echo） | 记想法或手写进展保存瞬间，纯本地比对历史相反前提与关联未决问题并给出轻量提示 | `CognitionDetectors` / `CognitionAppModel` / `ThinkingView` |

---

## 一、工程一致性与大档案性能优化（P0）

### 1. 模型精炼配对去重与核验关系持久化

#### 现状问题
- **重复请求**：[CognitionRefiner.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionRefiner.swift#L90-L92) 的 `buildBatch` 中写了 `guard !alreadyRefined.contains(hash) || sorted.count >= 2`，导致只要同一主题有 `>= 2` 条观点快照，每次运行都会把这批旧快照再次发给模型。
- **结果易失**：[CognitionStore.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionStore.swift#L150-L152) 中模型返回的 `verifiedRelations` 与 `verifiedDecisionAlternatives` 仅保存在当次函数局部变量里。若当周因 `weeklySignalLimit` 配额已满未能生成信号，下周定时运行检测器时就会丢失模型核验结论。
- **未接通的问题解答对**：`RefinementResult.answeredThreadPairs` 已定义字段，但尚未接入提示词核验与问题线状态更新。

#### 实现方法
1. **扩展 `CognitionState` 持久化字段**（在 [CognitionModels.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionModels.swift) 中均使用 `decodeIfPresent` 默认空集合，保持旧存档兼容）：
   - 新增 `public var verifiedStanceRelations: [VerifiedStanceRelation] = []`（上限保留最近 300 对）。
   - 新增 `public var refinedPairHashes: [String] = []`（记录已送检过的 `SHA256("pair|\(oldID)|\(newID)|\(oldQuoteHash)|\(newQuoteHash)")`）。
   - 在 `StanceSnapshot` 增加可选 `public var alternativesVerifiedByModel: Bool? = nil`。
2. **修正 `CognitionRefiner.buildBatch` 去重逻辑**：
   - 对单个 `thread` 或 `decision` 快照：严格按 `!alreadyRefined.contains(candidateHash)` 过滤。
   - 对同一 `subjectKey` 下的观点序列：仅当最新一条快照与前一条有效快照组成的 `pairHash` **不在** `refinedPairHashes` 中时，才把这两条快照成对放入 `batch`。
3. **接通 `answeredThreadPairs` 与级联清理**：
   - 在 `refineBatch` JSON 结构中增加可选 `"threadResolutions": [{"threadID": "t:<UUID>", "resolvedByID": "s:<UUID>", "threadQuote": "...", "resolutionQuote": "..."}]`，本地逐字核对两侧 `quote` 且确认 `resolvedBy` 日期不早于 `thread` 最后提及日后，将 `CognitiveThread` 更新为 `.answered`。
   - 在 `CognitionState.invalidateSources(_:)` 中，当任意 `StanceSnapshot` 因源记录删除被移除时，同步清理引用了该 `stanceID` 的 `verifiedStanceRelations`。
4. **检测器读取持久化关系**：
   - [CognitionDetectors.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionDetectors.swift#L428-L440) 的 `detectStanceShifts` 直接合并读取 `state.cognition.verifiedStanceRelations`，不再依赖当次是否刚跑过模型。

---

### 2. 每日回顾重生成时的旧账本贡献撤回

#### 现状问题
- 在 [CognitionStore.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionStore.swift#L76-L80) 中，当某天的 `DailySummary` 重新生成或被用户通过回顾纠错修订（`ledgerVersion` 变化，但底层 `CaptureRecord` 仍存在）时，直接执行 `CognitionExtractor.extract(summary:into:)` 只会追加新条目，不会撤回旧版 `summary` 曾写入的 `StanceSnapshot`、`CognitiveThread.evidence` 或 `ConceptNode.evidence`。

#### 实现方法
1. **为证据与快照记录来源回顾标识**：
   - 在 `CognitiveThread`、`StanceSnapshot`、`ConceptNode` 中增加可选的 `public var originSummaryIDs: [UUID] = []`（或按单条证据映射 `evidenceSummaryMap: [String: UUID]`，键为 `"\(captureID)|\(fragment)"`）。
2. **重抽前先按 `summary.id` 精准剥离旧贡献**：
   - 在 `CognitionState` 新增 `mutating func retractLedgerContributions(of summaryID: UUID)`：
     - 移除仅由该 `summaryID` 产出的 `StanceSnapshot`（保留用户通过 `submitCognitionThought` 直接创建的快照）；
     - 从 `CognitiveThread` 与 `ConceptNode` 中剔除属于该 `summaryID` 的旧证据，重算 `mentionDays` / `firstSeen` / `lastSeen`，若证据为空则移除该节点；
     - 移除引用了已失效 `threadID` / `stanceID` 的未处理 `CognitiveSignal`。
3. **重跑顺序**：
   - 在 `processCognition` 中检测到某份 `summary` 的 `processedLedgerVersions[id] != nil && processedLedgerVersions[id] != newVersion` 时，先调用 `state.cognition.retractLedgerContributions(of: summary.id)`，再调用 `CognitionExtractor.extract(summary:into:)`。

---

### 3. 概念向量增量入库与检测器共享上下文快照

#### 现状问题
- **向量全量重算**：[SQLiteIntelligenceIndex.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/SQLiteIntelligenceIndex.swift#L165-L176) 只要发现 `changedConcepts` 非空，就会对 `state.cognition.concepts` **全量概念**重新调用 `NLContextualEmbedding` 以计算语料均值中心化。当概念数增长到几百上千个时，单次保存会产生明显的 CPU 尖峰。
- **检测器重复遍历**：[CognitionDetectors.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionDetectors.swift#L4-L13) 的 `inputStamp` 每次调用都重新执行 `EvidenceAccess.records(state)` 并建字典；`updateMonthlySnapshots`、`detectAttentionDrift`、`detectUntestedAssumptions`、`buildReentryBrief` 各自重复遍历 `dailySummaries` 调用 `collectUserLedgerEntries`。

#### 实现方法
1. **SQLite 存原始单位向量，读取时内存中心化**：
   - 修改 [ConceptIndex.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/ConceptIndex.swift#L106)：新增 `buildRawVectors(for changedConcepts: [ConceptNode])`，**仅对新增或文本变化的概念**运行 `NLContextualEmbedding` 并存入 `concept_vectors`（`provider = "nl-contextual-raw"`）。
   - 在 `SQLiteIntelligenceIndex.synchronize` 中只计算和 `INSERT OR REPLACE` 发生变化的 `changedConcepts`，复杂度从 $O(N_{\text{all}})$ 降为 $O(N_{\text{delta}})$。
   - 在 `CognitionDetectors.run` / `buildReentryBrief` 读取 `loadConceptVectors()` 后，在内存中一次性对所有同源向量求均值并中心化归一化（1,000 个 512 维 Float 向量内存中心化耗时 `< 1 ms`）。
2. **引入 `DetectorContext` 单次预计算**：
   - 在 `CognitionDetectors` 内定义内部结构体 `DetectorContext`：
     ```swift
     struct DetectorContext {
         let allowedRecords: [UUID: CaptureRecord]
         let allowedIDs: Set<UUID>
         let sourceVersions: [UUID: String]
         let userEntries: [UserEntryRow]
         let centeredVectors: [String: ConceptVectorRecord]
     }
     ```
   - `CognitionDetectors.run` 入口只构建一次 `DetectorContext` 并传给 `pruneStaleSignals` 与全部 6 个子检测器；`inputStamp(for:using:)` 直接查 `context.sourceVersions`，把全库字典构建次数从几十次降为 **1 次**。

---

### 4. 主题合并（`saveTopicGroup`）联动迁移认知引用

#### 现状问题
- [Storage.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/Storage.swift#L975-L1035) 在用户合并主题（`saveTopicGroup`）时更新了 `topicAliases`、`topicRegistry` 和 `topicGroups`，但未调用 `state.cognition.mergeTopicReferences(from:into:)`。合并前分属两个主题的观点快照无法自动归入同一 `subjectKey` 进行前后演化对比。

#### 实现方法
- 在 `Storage.swift` 的 `saveTopicGroup` 中（第 1026 行 `primaryTopic` 确定后）：
  1. 遍历所有被合并的 `memberFiles`，通过 `state.topicRegistry.resolvedTopic(for: file)` 解析出除 `primaryTopic.id` 之外的所有成员 `UUID`。
  2. 对每个成员 `memberUUID` 调用 `state.cognition.mergeTopicReferences(from: memberUUID, into: primaryTopic.id)`。
  3. 在 `mergeTopicReferences` 内补充去重：若迁移 `subjectKey` 后同一天出现规范化内容完全相同的两条 `StanceSnapshot`，合并其 `evidence`；同时标记需在下次后台刷新时重跑 `detectStanceShifts`，让合并后浮现的前后观点变化立即生效。

---

## 二、认知信号质量与检索深度优化（P1）

### 5. 借力「每日回顾」顺带抽取认知线索（零额外模型请求）

#### 现状问题
- [CognitionExtractor.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/CognitionExtractor.swift#L325-L445) 纯靠关键词词表抽问题、判断与概念：
  - 不含显式标记词的真实决策或路线转向（如 *“本地量化还是掉字，先切回云端方案”*）容易漏抽；
  - 临时性操作小疑问（如 *“这个间距设 12 还是 16？”*）容易混进长期问题线；
  - 从标题分词抽出的概念容易带入“页面调整”“问题修复”等通用过程词，降低 `bridge` 的跨界启发质量。

#### 实现方法
1. **扩展每日账本可选认知字段**（保持 JSON 向后兼容）：
   - 在 [DailySummary.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/DailySummary.swift#L497) 的 `DailyMatterLedgerEntry`（及 `DailyItemKnowledge`）新增轻量可选元数据 `public var cognitionHint: DailyCognitionHint? = nil`：
     ```swift
     public struct DailyCognitionHint: Codable, Hashable, Sendable {
         /// 仅当该事项包含跨天值得持续追问的未决核心问题时填写（<=50字），琐碎单步操作留空
         public var openQuestion: String?
         /// 仅当包含我明确作出的判断、前提假设或路线取舍时填写：judgment | assumption | decision
         public var stanceKind: StanceSnapshot.Kind?
         public var stanceStatement: String?
         public var mentionedAlternatives: Bool?
         /// 1–2 个去除了“修复/优化/推进”等通用动词后的领域专有概念名（如“稀疏激活”“注意力预算”）
         public var concepts: [String]
     }
     ```
2. **顺带在 `DirectDailyReview` 单次请求中产出**：
   - 在 [DirectDailyReview.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/DirectDailyReview.swift#L328) 提示词中增加两行约束：当且仅当 `owner == "user"` 且确有跨日未决问题或实质判断/假设时填写可选字段 `openQuestion` / `stance` / `concepts`；所有字段仍须受该条目已通过核验的逐字 `evidence` 支撑，不增加任何额外模型调用。
3. **抽取器优先读结构化 `cognitionHint`，离线回退关键词规则**：
   - `CognitionExtractor.extract` 遇到带 `cognitionHint` 的账本条目时直接采用已提纯的问题、判断和专有概念（同样经过 `containsPromptInjection` 过滤）；
   - 只有在旧历史账本（`cognitionHint == nil`）或纯离线本地回顾模式下，才回退到现有的正则启发式，并在概念切词器中加入通用过程停用词表（`调整 / 修复 / 优化 / 更新 / 记录 / 整理 / 测试 / 推进 / 处理`）。

---

### 6. 「问一问」元认知问题本地直通路由

#### 现状问题
- 在 [AskAgent.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Chat/AskAgent.swift#L88-L114) 中，“总结本周进展”有本地直通路由，直接调 `get_overview` 后进入流式作答；但当用户问 *“我一直没解决的问题有哪些？”*、*“我对本地模型的看法是怎么变的？”*、*“最近我的重心偏离目标了吗？”* 时：
  1. `preliminary` 预检索不查 `state.cognition`；
  2. 必须先花一轮 `.chatPlanning` 模型请求去挑选 `get_open_threads` / `get_stance_history` / `get_attention_shift`。

#### 实现方法
1. **新增元认知意图识别器 `cognitionDirectCalls(_ question: String, in state: RecallState)`**（放在 `AskAgent.swift`）：
   - 当 `state.cognition.settings.enabled` 为真且非多轮改写追问（`!metaFollowUp`）时，用高精度意图模式匹配：
     - 含 `未决 / 一直没解决 / 悬而未决 / 卡了很久 / 还在想的问题` → 直通调用 `[("get_open_threads", [:])]`（若含具体主题词则附 `query`）；
     - 含 `看法变化 / 观念变化 / 想法怎么变 / 判断变化 / 以前怎么看 / 观点演进` → 提取主题词 `subject`，直通调用 `[("get_stance_history", ["subject": subject]), ("search_records", ["query": subject])]`；
     - 含 `重心偏移 / 注意力偏离 / 目标偏离 / 记录分布变化` → 直通调用 `[("get_attention_shift", [:]), ("get_memories", [:])]`；
     - 含 `认知盲区 / 待验证的假设 / 跨领域联系 / 思考信号` → 直通调用 `[("get_signals", [:])]`。
2. **有结果直通作答，无结果平滑回退规划器**：
   - 若直通工具返回的 `reading.shown` 非空，直接设 `forceAnswer = true` 进入最终流式生成（省掉一整轮 planning RTT）；若为空（例如用户刚开启认知层尚无信号），不直接报无证据，而是保持 `forceAnswer = false` 平滑回退到原有的全文检索 + planning 路径。

---

## 三、交互飞轮与主动时机优化（P2）

### 7. 思考卡片原地快答 & “转成提醒”取消无残留

#### 现状问题
- **回答阻力偏高**：[ThinkingView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallApp/Views/ThinkingView.swift#L360-L400) 点击「回答这个问题」会弹出独立模态 Sheet，打断视线扫读。
- **提醒取消残留**：[CognitionAppModel.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallApp/CognitionAppModel.swift#L166-L176) 的 `convertSignalToReminder` 先调用 `store.proposeReminderFromSignal` 把 `.proposed` 候选写入磁盘，再打开 `ReminderScheduleSheet`；如果用户点取消关闭弹窗，提醒页仍会残留一条未确认候选。

#### 实现方法
1. **卡片内联展开快答（Inline Quick Answer）**：
   - 在 `CognitiveSignalCard` 内增加 `@State private var isReplyingInline = false` 与 `@State private var inlineText = ""`。
   - 点击「回答这个问题 / 确认改变并记原因 / 更新目标」时，直接在卡片底部平滑展开单框编辑器（支持 `⌘↩` 快捷提交和「取消」收起），保留右上角「展开大窗口编辑」按钮给长文输入。
2. **转提醒改为内存草稿，确认时才落盘**：
   - 查看 [Storage.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/Storage.swift#L2361-L2367) 可知，`store.updateReminder(_:)` 对尚未存在于 `state.reminders` 的 `id` 会自动执行 `insert(reminder, at: 0)`。
   - 因此在 `CognitionAppModel.convertSignalToReminder(_ signal:)` 中，**不再提前写库**，而是直接在内存构造 `ReminderCandidate(status: .proposed, semanticKey: "cognition-signal:" + signal.id.uuidString, ...)` 赋给 `model.reminderDraft`。
   - 当用户在 `ReminderScheduleSheet` 中点击确认并完成 `approveReminder` 落盘时，再检测到 `semanticKey.hasPrefix("cognition-signal:")` 记录一次 `.convertedToReminder` 北极星行动事件；若用户直接关掉弹窗，磁盘零写入、零残留。

---

### 8. 写入当下的即时认知回响（In-the-Moment Echo）

#### 现状问题
- 目前的主动承接主要发生在「打开闲置 `>= 7` 天的主题详情页」或「每周定时检测」。当用户主动写下一条新想法（`ThoughtComposerSheet`）或手写一条主题进展（`QuickProgressSheet`）时，即使这条新内容刚好与 3 周前的某个假设相反，或者回应了某条悬置已久的问题线，保存当下也没有即时反馈。

#### 实现方法
1. **纯本地毫秒级回响匹配 `CognitionDetectors.instantEcho(for record: CaptureRecord, in state: RecallState) -> CognitionEcho?`**：
   - 仅在 `state.cognition.settings.isRunningAllowed` 且 `record.textOrigin == .userInput` 时运行，纯内存比对（不调模型、不发通知、不占打扰预算）：
     - **关联未决问题**：新记录所属主题或核心词命中某条 `open` 且跨度 `>= 7` 天的 `CognitiveThread` → 返回 `.relatedOpenQuestion(thread)`（附一键操作：「顺手标记该问题已有结论」）。
     - **与历史判断/假设反差**：新记录与同一主题下 `>= 7` 天前的某条 `StanceSnapshot` 命中 `detectLocalStanceRelation`（`reverse` 或 `refine`），或包含验证词命中未验证的 `.assumption` → 返回 `.priorStanceContrast(oldStance)`（附一键操作：「将旧假设标记为已验证 / 已更新」）。
2. **非打断式呈现**：
   - 在 `RecallAppModel` 保存手写进展或想法成功后，若 `instantEcho` 返回非空，通过现有的轻量提示条（`noticeMessage` 或底部可自动收起的 `EchoToastBanner`，8 秒无操作自动淡出）展示一句克制的回响，例如：
     > *“已保存。记录里你在 11/18 曾假设「新用户每天都会点开回顾」，这条新进展是否已验证该前提？ [标记已验证] [忽略]”*
   - 既完全遵循**用户明确触发**不变式，又把认知服务真正嵌入了用户思考发生的当下。

---

## 四、不变式核对与实施验收清单

以上 8 项优化均严格遵守 `AGENTS.md` 中的三条项目不变式与开发约束：
- **用户明确触发**：不增加任何后台自动采集或未授权外发；“即时认知回响”仅在用户主动提交手写记录后做纯本地比对；“转成提醒”改为仅在用户点击确认时间后才落盘和请求通知授权。
- **敏感数据最小化**：配对哈希去重进一步减少了可选模型精炼的调用频次与发送量；借力每日回顾顺带抽取认知线索不增加任何额外云端请求；概念向量继续 100% 隔离在本地 SQLite 投影中。
- **结果可删除与可追溯**：新增的 `verifiedStanceRelations` 与 `originSummaryIDs` 均接入源记录删除、应用排除及每日回顾重生成的级联撤回链路。

### 建议实施顺序与自动验证用例（`RecallVerifier`）

1. **第一批（实施 1、2、3、4）**：
   - 在 [CognitionVerification.swift](file:///Users/lilin/dev/source_code/local_assistant/Verification/CognitionVerification.swift) 新增用例：
     - 同一主题 2 条快照跑完一次精炼后，第二次 `buildBatch` 返回空批次（零重复请求），且当周配额满时下周仍能凭持久化的 `verifiedStanceRelations` 产出 `stanceShift`；
     - 某日 `DailySummary` 重新生成并将某条目改为 `reference` 后，此前由该日生成的 `StanceSnapshot` 自动撤回；
     - 增量新增 1 个概念节点时，既有概念的 SQLite 向量行不重算，且检索相似度保持一致；
     - 调用 `saveTopicGroup` 合并两个主题后，原本分属两主题的相反观点能自动串成同一主题下的 `stanceShift`。
2. **第二批（实施 5、6）**：
   - 验证带 `cognitionHint` 的账本条目在不包含“我认为/怎么”关键词时也能准确生成观点快照与专有概念，且通用动词不再生成概念节点；
   - 验证「问一问」提问“我一直没解决的问题有哪些”在认知层开启时直接命中本地 `get_open_threads`，规划模型调用次数为 0。
3. **第三批（实施 7、8）**：
   - 验证“转成提醒”未确认前 `state.reminders` 不新增记录，确认后才落盘并计入行动指标；
   - 验证手写一条与历史假设相反的进展后，`instantEcho` 纯本地返回对应的历史假设引用，且源记录删除后回响立即消失。
   - 每批完成后执行 `swift build --jobs 1` 与 `swift run RecallVerifier`，并在完整 Xcode 环境下手动核验卡片原地快答和回响条交互。
