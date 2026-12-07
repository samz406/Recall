# Recall 持续认知服务实现方案（Memory 4.0 / 5.0）

> 状态：已全部实现（覆盖 P0–P3 核心逻辑、UI 工作区与合成验证）。日期：2026-12-07。

## 0. 结论

Recall 目前已经覆盖 Memory 1.0 到 3.0：显式采集、FTS 检索，以及每日账本、主题和周期回顾。它让人觉得“不够吸引人”，原因不在回顾做得不够多，而在缺少两样东西：

1. **一个会随时间变化的认知模型**。它以“问题、观点、概念、目标”为单位，不再以“事项”为单位。
2. **一个面向未来的输出单元：认知信号**。信号在合适的时机出现，形式是一个可以回答的问题；用户的回答又成为新记录，形成飞轮。

实现上，在每日回顾账本之上增加一层**认知层**，尽量复用已有的主题登记表、`MemoryClaim` 状态机、`AttentionBudget` 和 `PersonaRefreshJob` 式的后台任务。先做本地就能计算、误报低的两个检测器，即“长期未决问题”和“目标与注意力偏离”；之后再做观点变化、跨领域联系和“值得检验的问题”。

两个关键判断：

- **数据来源决定了上限。** Recall 的采集由用户触发、比较稀疏，记录的多半是“看到了什么、做了什么”，很少是“我怎么想”。如果不补充“想法”的输入，观点变化和盲区检测都会很弱。所以本方案包含一项产品改动：用户可以直接回答 Recall 提出的问题，也可以“记下一个想法或问题”。这两种都是用户明确触发的高质量记录。
- **吸取已有的教训。** 14 维人格画像的后台轮询已经停用（[RecallAppModel.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallApp/RecallAppModel.swift#L3063-L3067)），说明“推断你是什么样的人”很容易变成噪音。认知层只处理具体内容（问题、观点、概念、目标），**不对人格下结论**。

## 1. 可复用的现有能力

| 已有能力 | 位置 | 在认知层中的角色 |
|---|---|---|
| `DailyMatterLedgerEntry`（topicID、kind、status、ownedByUser、按说话人区分的 quotes、evidenceIDs、category） | [DailySummary.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/DailySummary.swift#L497-L528) | 认知层唯一的主输入，已经过归属核对和逐字引用 |
| `TopicRegistry`（稳定 ID、生命周期、项目层级） | [TopicRegistry.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TopicRegistry.swift) | 问题线挂接到主题；主题从 dormant 回到 active 时触发“重新进入简报” |
| `MemoryClaim` 的 conflicted / superseded 状态与 evidence | [MemoryKnowledge.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/MemoryKnowledge.swift#L181-L205) | 观点变化的版本机制 |
| 已确认的 `goal` 类 claim、“关于我” | [AboutMePortrait.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/AboutMePortrait.swift) | “目标与注意力偏离”里的声明一侧 |
| `AboutMeStalledTopic` / `AboutMeArena` | 同上 | 已有停滞检测的雏形，升级为问题线 |
| `PersonalInsight` + `InsightFeedback`（连续两次负反馈后抑制） | [PersonalIntelligenceModels.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Domain/PersonalIntelligenceModels.swift) | 信号的反馈与抑制规则 |
| `AttentionBudget` / `attentionInbox`（每天最多 2 条主动提醒） | [AttentionBudget.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Reminders/AttentionBudget.swift) | 所有主动推送的统一出口 |
| `PersonaRefreshJob` 模式（队列、取消时保留检查点、重试、来源变化后拒绝提交） | [PersonaProfileStore.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/PersonaProfileStore.swift) | 认知分析任务的模板 |
| `MemoryReadTools` | [MemoryReadTools.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Chat/MemoryReadTools.swift#L159-L167) | 为问一问增加读取认知层的工具 |
| `SQLiteIntelligenceIndex`（可重建的投影） | [SQLiteIntelligenceIndex.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/SQLiteIntelligenceIndex.swift) | 存放向量和概念索引 |
| `LocalModelDiscovery`（只探测本机回环地址上的 Ollama / LM Studio） | [LocalModelDiscovery.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Chat/LocalModelDiscovery.swift) | 不出本机的模型与向量路径 |

## 2. 目标架构

```mermaid
flowchart TD
    A["显式记录 / 记下想法 / 回答问题"] --> B["每日回顾账本 DailyMatterLedgerEntry"]
    B --> C["认知抽取（增量，本地优先）"]
    C --> D1["问题线 Thread"]
    C --> D2["观点快照 Stance"]
    C --> D3["概念 Concept + 向量"]
    G["已确认目标 goal claim"] --> E
    D1 --> E["检测器（每周 + 事件触发）"]
    D2 --> E
    D3 --> E
    E --> F["认知信号 CognitiveSignal"]
    F --> H1["思考页"]
    F --> H2["今天页：最多 1 张卡片"]
    F --> H3["周期回顾：认知变化栏目"]
    F --> H4["问一问：认知读取工具"]
    F --> H5["主动通知（默认关闭，经 AttentionBudget）"]
    H1 --> I["用户回应：有启发 / 已经知道 / 不准确 / 回答"]
    I -->|回答写回为记录| A
    I -->|反馈调节阈值与抑制| E
```

分层原则：**账本负责事实，认知层只做派生**。认知层里的每个对象都能从账本完整重建，删除来源时级联撤回。

## 3. 新增领域模型

新建目录 `Sources/RecallKit/Cognition/`。新增状态以可选字段挂在 `RecallState` 上，用 `decodeIfPresent` 保证旧存档可以无损解码。

```swift
/// 长期关切或未决问题。可以跨越多个主题。
public struct CognitiveThread: Identifiable, Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case open, answered, parked, dismissed }
    public enum Origin: String, Codable, Sendable { case statedQuestion, recurringBlocker, userAdded }
    public var id: UUID
    public var question: String              // 规范化后的问题表述，≤ 60 字
    public var topicIDs: [UUID]
    public var mentionDays: [LocalDay]       // 去重后的提及日期
    public var state: State
    public var origin: Origin
    public var resolution: String?           // 用户写下的结论（来自用户输入）
    public var parkedUntil: Date?
    public var evidence: [MemoryEvidence]    // 复用现有证据结构，只收 speaker == user
}

/// 用户本人对某个对象的判断、计划、假设或决定。
public struct StanceSnapshot: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case judgment, assumption, decision, plan }
    public var id: UUID
    public var subjectKey: String            // 概念 ID 或 topic:<UUID>
    public var statement: String
    public var kind: Kind
    public var certainty: String?            // “肯定 / 倾向 / 怀疑”，只取原文措辞
    public var day: LocalDay
    public var evidence: [MemoryEvidence]
    public var supersededBy: UUID?           // 用户确认“我改变了想法”后填写
    public var changeReason: String?         // 用户写下的改变原因
}

/// 概念节点。向量只存在 SQLite 投影里，可以重建。
public struct ConceptNode: Identifiable, Codable, Hashable, Sendable {
    public var id: String                    // concept:<规范键>
    public var label: String
    public var aliases: [String]
    public var topicIDs: [UUID]
    public var categories: [String]          // work / personal / learning
    public var firstSeen: LocalDay
    public var lastSeen: LocalDay
}

/// 认知层唯一对外的输出单元。
public struct CognitiveSignal: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case openLoop, recurringBlocker, attentionDrift, stanceShift,
             bridge, untestedAssumption, reentryBrief
    }
    public enum State: String, Codable, Sendable { case new, seen, helpful, known, inaccurate, dismissed, answered }
    public var id: UUID
    public var kind: Kind
    public var headline: String              // ≤ 40 字
    public var body: String                  // ≤ 120 字，必须含具体日期或数字
    public var question: String              // 邀请用户思考的问题
    public var evidence: [MemoryEvidence]
    public var counterEvidence: [MemoryEvidence]
    public var threadIDs: [UUID]
    public var stanceIDs: [UUID]
    public var score: Double
    public var inputStamp: String            // 来源版本摘要；不一致时撤回
    public var createdAt: Date
    public var expiresAt: Date
    public var state: State
}

public struct CognitionSettings: Codable, Hashable, Sendable {
    public var enabled = false               // 默认关闭
    public var paused = false
    public var modelRefinement = false       // 本地或云端模型精炼，默认关闭
    public var proactiveNotifications = false
    public var weeklySignalLimit = 3
    public var disabledKinds: [CognitiveSignal.Kind] = []
}

public struct CognitionState: Codable, Sendable {
    public var threads: [CognitiveThread] = []
    public var stances: [StanceSnapshot] = []
    public var concepts: [ConceptNode] = []
    public var signals: [CognitiveSignal] = []
    public var snapshots: [CognitiveSnapshot] = []          // 月度认知快照，见 5.B
    public var processedLedgerVersions: [UUID: String] = [:] // dailySummaryID → 账本版本
    public var suppressedKeys: [String] = []                 // 只存哈希，不存原文
    public var feedbackStats: [String: SignalFeedbackStats] = [:]
    public var jobs: [CognitionJob] = []
    public var settings = CognitionSettings()
}
```

## 4. 认知抽取管线

### 4.1 触发

- 每日回顾保存成功后，在 [DirectDailyReviewStore.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Support/DirectDailyReviewStore.swift) 里为该 summary 入队一个 `CognitionJob(summaryID, ledgerVersion)`。做法与 persona 的任务队列相同：账本版本没变就不重复处理。
- 检测器每周运行一次（复用每分钟检查的 `weeklyScheduleTimer`）；遇到主题生命周期变化、用户打开主题等事件时也会运行。
- 设置里提供“重新分析”，从全部账本重建认知层。

### 4.2 第一步：本地确定性抽取（始终可用）

输入只取 `ownedByUser == true`、`kind ∈ {matter, preference, agreement}` 的账本条目，并且只用 `speaker == "user"` 的引用。`reference` 类只能参与概念抽取，作为“资料线索”，**不能**生成观点、假设或问题线。这延续了 [memory-architecture.md](file:///Users/lilin/dev/source_code/local_assistant/docs/memory-architecture.md) 里已有的归属边界。

| 产物 | 本地线索（初版规则，后续可以由模型替换） |
|---|---|
| 问题线候选 | 引用含“怎么 / 如何 / 为什么 / 是否 / 要不要 / 还没想清楚 / 不确定 / 卡在 / ？” |
| 阻塞候选 | 条目状态为 blocked，或引用含“因为……没法 / 等…… / 依赖” |
| 观点快照 | “我认为 / 我觉得 / 应该 / 不应该 / 其实 / 原来 / 决定 / 放弃 / 改为” |
| 假设 | “应该会 / 大概 / 估计 / 肯定能 / 假设 / 前提是” |
| 概念 | 主题名、条目标题中的名词短语，以及“关于我”术语表中的用户别名 |

### 4.3 第二步：归并

- 问题线：同一 topicID 下优先合并；跨主题时用向量相似度（达到阈值）或 `QuestionTerms` 词项重叠来合并。合并只改变归属，原始证据全部保留。
- 概念：按规范键和别名合并；不会自动合并两个不同的身份（与 `MemoryEntity` 的原则一致）。

### 4.4 第三步：可选的模型精炼

只有 `settings.modelRefinement == true`，并且满足以下任一条件时才运行：

- 使用本机回环地址上的模型（Ollama / LM Studio）；
- 使用云端模型，并同时满足现有的三个条件：已选择模型、隐私设置允许云端使用、Keychain 中有凭据。

输入经过最小化处理：每次最多 40 条候选，每条引用不超过 200 字，并经过 `PrivacyEngine().redact`。**不发送** OCR 全文、截图、persona 特征或其他主题的原文。模型输出 JSON，包括规范化的问题、观点主体、新旧观点的关系（same / refine / reverse / unrelated）、问题是否已被后续条目回答。本地沿用周期回顾已经验证过的做法：每个输出都必须引用输入 ID，逐字引用要能核对。核对失败就丢弃这条输出；模型调用失败时保留本地结果。

### 4.5 向量

- 首选 `NLContextualEmbedding`：macOS 14 自带、在设备上运行，与当前 `.macOS(.v14)` 的部署目标一致。**它的中文效果需要先做评测**，见第 9 节 P2。
- 备选：通过回环地址调用本机 Ollama 的嵌入模型。
- 回退：使用 FTS5 和词项重叠。
- 向量只写入 SQLite 投影，随来源删除，可以从账本重建，不进入 JSON 状态和备份。

## 5. 五类能力的具体实现

每个检测器都遵循同一套写法：**描述记录，不断言现实；给出证据；用提问代替结论**。现有规则“记录缺失不推断停滞”继续有效，所以文案一律写成“记录里……”。

### A. 长期未解决的问题（openLoop / recurringBlocker）：P0，本地

- **规则**：问题线处于 `open` 状态；在不少于 3 个不同的日子被提到；时间跨度不少于 14 天；最近 45 天内仍出现过；之后没有完成状态或“决定 / 结论 / 定了”一类的条目与它相连。
- **评分**：`log(提及天数) × 跨度权重 × (受阻 ? 1.3 : 1) × (与已确认目标相关 ? 1.5 : 1)`。
- **反复出现的阻塞**：同一类阻塞原因出现在不少于 2 个主题里，就生成 `recurringBlocker`。
- **示例**：“Recall 怎么更吸引人”这个问题，你在 11/02、11/15、12/01 都提到过，记录里还没有结论。上次停在“回顾功能偏向过去”。→ 问题：**现在缺的是信息、一个决定，还是时间？**
- **用户动作**：写下当前结论（→ answered）/ 先放一放（→ parked，30 天内不再提）/ 转成提醒 / 这不是问题（→ dismissed，记录抑制键）。

### B. 动态用户模型：目标与注意力偏离（attentionDrift）：P0，本地

这是 Memory 4.0 的核心，即“理解自己正在发生的变化”。

- **声明一侧**：已确认的 `goal` 类 claim，以及用户在主题登记表中标记为主线的项目。
- **观察一侧**：每周按主题、项目和类别统计账本条目数与活跃天数。因为采集由用户触发，界面上一律称为“记录分布”，不说成“时间分配”。
- **规则**：与目标相关的记录占比比 4 周基线下降 50% 以上；或者某个目标 14 天没有任何记录，而其他主题明显增长。
- **示例**：你在 10 月说主线是“Recall 发布”。近两周记录里它占 6%，之前是 35%；增长最多的是“家装”。→ 问题：**这是有意调整重心，还是被挤占了？**
- **用户动作**：更新目标（生成新的 goal directive，沿用 `MemoryClaim` 的 supersede 机制替代旧目标）/ 保持不变 / 忽略。
- **月度认知快照** `CognitiveSnapshot`：每月生成一次很小的派生快照，内容包括记录分布前 5 名、新增和退出的关注、问题线的新增与解决数量、观点变化次数。“关于我”页面展示**本月与上月的差异**，不展示静态画像。

### C. 观念变化（stanceShift）：P1

- 同一 `subjectKey` 有新的观点快照时，与最近一条旧快照比较。本地先用否定词或相反线索筛出候选，再由模型判断两者的关系，判断时必须同时引用两边的原文。没有模型时，只展示时间线，不判定关系。
- 只有 refine 和 reverse 两种关系，并且两边都是用户本人的话时，才会显示。
- **示例**：11/03 你写“本地模型不够用，必须上云”；12/02 你写“本地模型足够做每日整理”。→ 问题：**是什么让你改变了判断？**
- 用户确认“确实改变了想法”后，旧快照标记 `supersededBy`，并可以写下改变原因。主题详情页增加“观点演进”时间线，也就是**决策日志**。这一步产生的原因文本，是整个系统里价值最高的数据之一。

### D. 跨领域未建立的联系（bridge）：P2

- **候选对**：概念 a 和 b 分别属于不同项目或不同类别；向量余弦相似度达到阈值 θ；从未在同一天的账本或同一主题里同时出现；两者最近 60 天都还在活跃。
- **排序**：相似度 × 两侧新近度 × 新颖度（以前没有展示过）。
- **生成**：模型给出一句假设，例如“X 里的……可能可以用在 Y 的……”，必须分别引用两侧各一条原文，由本地核对。没有模型时使用模板：“这两件事用到了相近的概念：……”。
- **频率**：每周最多 1 条。反馈直接调整 θ。坦白说，这一类误报率最高，所以放在后面做。

### E. 认知盲区，改为“值得检验的问题”（untestedAssumption）：P3

不对用户下“你有盲区”的判断，只针对有证据的具体模式提问：

1. **未检验的假设**：某条假设快照已超过 14 天，相关主题有进展，但之后没有证实或否定它的记录。→ “你当时假设‘用户会每天打开回顾’，后来验证过吗？”
2. **决策没有备选**：有决定类快照，但所在问题线里没有提到任何备选方案。频率很低，必须有模型参与。
3. **反复出现的同类阻塞**：复用 A 的 recurringBlocker，追问根本原因。
4. **单一来源**：某条问题线的全部证据都来自同一个 `sourceBundle`。→ “这个问题只在一个地方讨论过。”

### F. 主动发现机会（Memory 5.0 的交付方式）：P1 起

信号要在**用户即将行动的时刻**出现，而不是按固定时间推送：

- **重新进入简报（reentryBrief）**：主题从 dormant 变回 active，或者用户隔了 7 天以上再次打开某个主题时，展示四项内容：上次停在哪里、仍未决的问题、之前的观点、可能相关的另一个主题。全部在本地完成。
- **周期回顾的“下周值得想的事”**：从本周信号中取分数最高的 3 条，在本地拼成文字，不增加模型调用。
- **会议简报**：已有的 [MeetingBrief.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Reminders/MeetingBrief.swift) 附上与该人物或主题相关的未决问题线。

## 6. 呈现与交互

| 出口 | 内容 | 默认 |
|---|---|---|
| 新增“思考”页（放在记忆区） | 三栏：仍在想的问题、正在变化的（偏离与观点）、可能的联系。每张卡片包含证据（可以展开到原始记录）、“为什么给我看这个”和动作按钮 | 认知层开启后显示 |
| 今天页 | 最多 1 张“今天值得想一下”的卡片，分数达标才出现 | 开启 |
| 周期回顾 | 可选栏目“认知变化”，由信号在本地生成 | 关闭，模板中勾选后启用 |
| 问一问 | 新增工具 `get_open_threads`、`get_stance_history(subject)`、`get_attention_shift(period)`、`get_signals` | 随认知层开启 |
| 主动通知 | `AttentionNotice.Kind` 增加 `.cognition`；每周最多 1 条；超出预算的进入收件箱 | **关闭** |

**回答闭环（飞轮）**：卡片上的“回答这个问题”会打开输入框，内容保存为一条用户文本记录（来源标记为用户输入，并关联 threadID 或 signalID）。下一次每日回顾会读到它，问题线可能因此变成 answered，观点也会新增一条快照。另外，在“记录此刻”窗口增加“记下一个想法 / 问题”，由用户明确触发，符合项目不变式。

## 7. 质量控制与反馈

- **准入门槛**：至少 2 条独立来源（不同的 captureID，去重后计）；至少跨 2 天（观点变化只需要 2 条快照）；涉及个人的内容，证据必须全部是用户本人的话；如果存在反证，必须展示在 `counterEvidence` 里。
- **四种反馈**：
  - 有启发：增加这类信号的权重。
  - **已经知道**：说明判断准确但没有价值，提高新颖度门槛。
  - 不准确：同一主体连续两次不准确就抑制，沿用现有规则。
  - 不想看这类：关闭这一类。
- **自动降频**：某一类信号累计不少于 8 条、“有启发”的比例低于 25% 时，自动降低频率，并在设置里说明原因。
- **过期撤回**：信号保存 `inputStamp`。任何证据被删除、编辑或被应用排除后，信号就会撤回（接入 `MemoryDependency` 的级联撤回）。
- **成功指标**（只在本地统计，不上报）：每周“被回答或被采取行动”的信号数量，作为北极星指标；另外看有启发率和回答率，都在设置的诊断信息里展示给用户。

## 8. 隐私与项目不变式

| 不变式 / 约束 | 落实方式 |
|---|---|
| 用户明确触发 | 不新增任何采集；认知层只读已有的账本；整个功能默认关闭，首次开启时说明会分析什么；“记下想法”和“回答问题”都是用户的主动输入 |
| 敏感数据最小化 | 默认完全在本地运行；模型精炼需要单独开关，并且满足现有云端的三个条件；每次最多 40 条、每条不超过 200 字并已脱敏；不发送 OCR 全文、截图和 persona；联系类信号只发送概念标签和两侧各一条引用 |
| 可删除、可追溯 | 每个问题线、观点和信号都带证据，并接入级联删除；删除信号只记录哈希抑制键，不残留原文；提供“清除认知数据”；可以从账本完整重建 |
| 暂停 / 关闭 / 删除 / 失败回退 | 暂停时停止任务、保留数据；关闭时停止任务，可选清除数据；模型失败时回退到本地检测器；任务最多重试 3 次，取消时保留检查点（照搬 persona 任务） |
| OCR 视为不可信 | 只使用经过归属核对的账本；标签复用 `PersonaDimension.sanitizedLabel` 的指令过滤；不执行引用中的任何要求 |
| 不自动外发、不执行未确认的外部动作 | “转成提醒”仍然走现有的候选 → 用户确认 → 通知授权流程 |

## 9. 分期路线

| 阶段 | 范围 | 主要改动 | 验收（RecallVerifier，全部使用合成账本） |
|---|---|---|---|
| **P0**（约 2 周） | 认知层骨架、长期未决问题、反复阻塞、目标偏离、只读的“思考”页、回答闭环、开关和清除 | 新增 `Cognition/CognitionModels.swift`、`CognitionExtractor.swift`、`CognitionDetectors.swift`、`CognitionStore.swift`；修改 `Storage.swift`（可选字段）、`DirectDailyReviewStore.swift`（入队）、删除级联；新增 `Views/ThinkingView.swift` | 同一个问题跨 3 天、16 天时生成信号；只有 2 天时不生成；后续有完成记录时不生成；删除一条来源后信号撤回；`reference` 不生成问题线；功能关闭时不运行任何任务；旧存档可以解码 |
| **P1**（约 2 周） | 观点快照与变化、决策日志、重新进入简报、问一问的 4 个工具 | `MemoryReadTools` 增加工具；在 `TopicRegistry` 的生命周期推断中加入触发点；主题详情增加“观点演进” | 用户本人前后相反的两句话生成 stanceShift；一方是资料或对方时不生成；确认后旧快照被替代；生成期间来源发生变化时拒绝提交（沿用 persona 的校验） |
| **P2**（2–3 周） | 概念与向量索引、跨领域联系、可选的模型精炼 | 新增 `ConceptIndex.swift`（SQLite 投影）；扩展 `LLMRequest.purpose` | **先评测**：用合成的中文概念对检查 `NLContextualEmbedding` 的区分度，不合格就只用模型或词项；模型输出中引用无法核对的条目被丢弃；未开启模型精炼时没有任何网络调用 |
| **P3**（约 2 周） | 值得检验的问题、周期回顾的认知栏目、主动通知、月度快照的差异对比 | `AttentionBudget` 增加 kind；周期回顾模板增加栏目 | 每周主动通知不超过上限；超出预算的进入收件箱；连续负反馈后抑制；快照可以重建并可以删除 |

每个阶段结束都要运行 `swift build --jobs 1` 和 `swift run RecallVerifier`。涉及 UI 和通知的部分，需要在装有完整 Xcode 的环境中另外做手动验收。

## 10. 风险与对策

| 风险 | 对策 |
|---|---|
| “星座效应”：模型写出放之四海而皆准的话 | 必须引用原文，并写出具体日期或数字；一律用提问的形式；用“已经知道”的反馈压低平庸的信号 |
| 数据稀疏，检测器没有东西可报 | 设置准入门槛；数据不足时显示“再记录约 N 天后可用”，不硬凑信号；靠回答飞轮补充“想法”类数据 |
| 让人有被监视、被评判的感觉 | 默认关闭、默认不推送；不谈人格；语气是邀请用户思考，而不是诊断 |
| 把资料或对方的观点当成用户本人的观点 | 只使用 `speaker == user` 的引用；沿用现有的归属边界；模型输出由本地再次核对 |
| 中文向量质量未知 | P2 开始前先评测；有回退路径；联系类信号放在最后上线 |
| 与“记录缺失不推断停滞”冲突 | 文案限定为“记录里”；不把没有记录解释成现实中没有进展 |
| 成本与性能 | 增量处理（按账本版本做检查点）；检测器每周运行；模型只做小批量精炼 |

## 11. 建议的第一步

先做 P0 中的**长期未决问题和目标偏离**，加上**回答闭环**。这一步全部在本地完成，不需要新的模型调用，也最能检验核心假设：“用过去的信息改善未来的思考”是否真的比“更好的回顾”更吸引人。可以用两到三周的个人使用数据来看“有启发率”和“回答率”，再决定是否继续投入观点变化和跨领域联系。
