# Recall「今天 · 概览」体验优化改动方案

日期：2026-12-17  
范围：`TodayWorkspaceView`、`ProductComponents`、`RecallRootView`、`LocalBriefing`、`TodayGuidance`、`TodayPreferences`、`ThinkingEvidence`、`RecallVerifier`

---

## 1. 背景与设计目标

「今天 · 概览」的核心定位是**基于本地记忆证据的十秒上下文接续台**（早间快速起步、日间切换接续、晚间轻量收尾），而非需要用户做繁琐 GTD 分类的传统待办软件。

基于产品体验走查，当前页面在真实高频使用中暴露出五类心智摩擦：

1. **焦点卡闭环门槛高**：`看上次记录` 占据主按钮，真正推动进展的闭环动作退居次位；点击 `处理此项` 弹出 8 个细粒度选项（混杂“本项 / 本阶段 / 整个主题”及多种搁置近义词），且按钮左侧原生下拉指示符易被误读为完成对勾。
2. **同主题跨天碎片刷屏**：同一主题在不同日期产生的单线进展因标题后缀不同被拆为多条独立事项，既在左栏重复占位，又在 7 天后批量沉淀为右栏十余条“待核对旧账”。
3. **待核对积压缺乏减负出口**：`可能遗漏 · 待核对` 复用完整管理菜单（多达 9 项），缺少批量忽略机制，且在晚间收尾时段平铺展示陈旧事项，造成清理挫败感。
4. **右栏智能模块信噪比不足且缺闭环**：`关键变化` 与左栏待续队列重复播报同一进展；`之前的想法` 仅凭泛化词触发弱相关跨界提问，且未提供“不相关 / 收起”负反馈入口。
5. **全局与局部入口重复及命名撞车**：概览页头重复放置与左侧一级导航同功能的 `问一问`；顶部工具栏 `处理任务`（后台生成队列）与待办事项语义混淆。

> [!IMPORTANT]
> **不变式约束（严格遵循 [AGENTS.md](file:///Users/lilin/dev/source_code/local_assistant/AGENTS.md)）**
> - **用户明确触发**：所有状态流转、批量归档、提示隐藏均由用户显式点击触发，不新增任何后台自动模型调用或自动结项。
> - **敏感数据最小化**：新增的忽略/反馈记录仅持久化哈希键与证据 `UUID` 集合，不复制任何 OCR 原文、网址或思考文本。
> - **结果可删除和追溯**：所有完成、延后、批量收起操作均不篡改底层 `CaptureRecord` 与 `DailySummary`，支持即时撤销与随时恢复；删除原始证据后，关联投影与偏好记录自动失效清除。

---

## 2. 总体优先级与改动矩阵

| 优先级 | 模块 | 核心改动摘要 | 主要涉及文件 |
| --- | --- | --- | --- |
| **P0** | **模块一：焦点卡片操作区重构** | 主按钮回归推进闭环（受阻项直达解除阻碍）；拆解 8 项 `处理此项` 为外露 `完成本项` + 4 项 `先放下`；修复下拉箭头渲染位置 | [TodayWorkspaceView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/TodayWorkspaceView.swift)、[ProductComponents.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/ProductComponents.swift) |
| **P0** | **模块二：同主题去重与摘要去噪** | 跨日单线演进自动接替旧切片（仅同日显式多分支或独立下一步才拆分）；概览主队列同主题聚合；裁剪主副标题重复前缀 | [LocalBriefing.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/LocalBriefing.swift)、[TodayPreferences.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TodayPreferences.swift) |
| **P1** | **模块三：待核对减负与时段错峰** | `核对` 菜单收敛为极简三选一；支持一键批量收起旧待核对项（含撤销）；晚间 `evening` 模式默认折叠为单行摘要 | [TodayWorkspaceView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/TodayWorkspaceView.swift)、[ProductExperienceModel.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/ProductExperienceModel.swift) |
| **P1** | **模块四：右栏信噪比与负反馈闭环** | `关键变化` 优先展示已完成成果并剔除左栏已展开项；`之前的想法` 增加主题锚点校验与 `不相关` 一键收起闭环 | [TodayGuidance.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TodayGuidance.swift)、[ThinkingEvidence.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/ThinkingEvidence.swift) |
| **P2** | **模块五：导航去重与工具栏消歧** | 移除概览页头重复的 `问一问` 按钮；顶部工具栏 `处理任务` 更名为 `后台进度`（空闲时仅显示图标，运行/失败时展开状态） | [TodayWorkspaceView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/TodayWorkspaceView.swift)、[RecallRootView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/RecallRootView.swift) |

---

## 3. 分模块详细设计方案

### 3.1 模块一（P0）：焦点卡片 CTA 主次重构与菜单收敛

#### （1）交互结构对比

```text
【改动前】
┌──────────────────────────────────────────────────────────────────┐
│ [受阻]  模型调用稳定性 · 2 天前最后确认                 看主题 > │
│ 建议下一步                                                       │
│ 确认「模型调用稳定性」的阻碍是否已解除                           │
│ 终端执行命令返回 command not found，当前搜索路径未找到对应工具    │
│ 有阻碍需要确认                                      ⌄ 调整推荐   │
│                                                                  │
│ [看上次记录(主)]  [记下进展]  [⌄ 处理此项(含 8 项混合菜单)]       │
└──────────────────────────────────────────────────────────────────┘

【改动后】
┌──────────────────────────────────────────────────────────────────┐
│ [受阻]  模型调用稳定性 · 2 天前最后确认     看上次记录 · 看主题 > │
│ 建议下一步                                                       │
│ 确认「模型调用稳定性」的阻碍是否已解除                           │
│ 终端执行命令返回 command not found，当前搜索路径未找到对应工具    │
│ 有阻碍需要确认                                      调整推荐 ▾   │
│                                                                  │
│ [记进展 / 解除阻碍(主)]   [完成本项]   [先放下 ▾]                │
│                                         ├─ 明天再看              │
│                                         ├─ 下周一再看            │
│                                         ├─ 设个提醒…             │
│                                         └─ 不再跟进              │
└──────────────────────────────────────────────────────────────────┘
```

#### （2）具体规则与状态流转

1. **查看类入口后置为轻量上下文链接**：
   - 卡片右上角统一放置辅助查看入口：`看上次记录`（当 `!item.evidenceIDs.isEmpty` 时显示，点击调用 `model.openSources(item.evidenceIDs)`）与 `看主题 ›`（调用 `openItem(item)`）。
   - 若记录保存了显式网页地址（`savedPageURL != nil`），在底部按钮区右侧保留次级按钮 `打开原网页 ↗`；若有编号令牌（`referenceToken` 如 `PR #42`），保留轻量 `复制` 胶囊。
2. **主按钮回归“推进 / 解阻”动作**：
   - 当 `item.status == .blocked || item.stage == .blocked` 时，主按钮（`.borderedProminent`）文案为 **`记进展 / 解除阻碍`**（英文 `Unblock / Log progress`）。点击打开锁定该主题的 `QuickProgressSheet`，状态默认预选为 `推进中`（用户可直接点保存完成解阻，或补充一句处理结果，也可切换为 `卡住了` / `做完了`）。
   - 其余 `openMatter` 状态主按钮为 **`记下进展`**（英文 `Log progress`）。
3. **完成与延后拆分为直达按钮 + 4 项轻量菜单**：
   - 外露次级按钮 **`完成本项`**（英文 `Done`）：点击立即调用 `changeToday(item, .finished)`，并在页面底部弹出提示条 `已标记「…」完成 · [撤销]`（点击撤销执行 `.restore`）。
   - 下拉按钮 **`先放下`**（英文 `Set aside`）仅保留 4 项：
     - `明天再看`（`.tomorrow`）
     - `下周一再看`（`.nextWeek`）
     - `设个提醒…`（`prepareReminder`）
     - `不再跟进`（`.dropped`）
   - **低频与重度操作归位**：
     - 从概览下拉菜单移除 `本阶段完成` 与 `暂时搁置`（保留底层 `TodayChoice.milestone` 与 `.parked` 枚举解码和时段习惯统计兼容性，不破坏既有存档）。
     - `结束整个主题…`（带破坏性确认弹窗）仅保留在**卡片/列表行的右键菜单**及**主题详情面板**中，避免用户在快速收尾时误关整个长期主题。
4. **修复 `RecallActionMenu` 左侧指示符错位**：
   - 在 [ProductComponents.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/ProductComponents.swift#L181-L205) 中，替换会导致 AppKit 在左侧叠加原生箭头的 `.menuStyle(.borderlessButton)` 组合，统一确保下拉箭头**仅在文字右侧显示一次**（`文字 ▾`），消除“左侧 `⌄` 像对勾 `✓`”的视觉误导。

---

### 3.2 模块二（P0）：同主题跨天去重与行内摘要去噪

#### （1）根因与引擎层收敛规则（`LocalBriefing.computeMatters`）

- **现状根因**：[LocalBriefing.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/LocalBriefing.swift#L622-L648) 在判断 `split` 时，只要 30 天窗口内同一主题下的多条日报标题裁剪后有不同的 `feature` 词干（`Set(topicFeatures.map(\.feature)).count > 1`），就把所有历史日期的标题全部拆成独立 `topic|feature` 线程保留。而日常单线推进的主题每天都会生成不同措辞的标题，导致 2 天前、4 天前、13 天前的历史切片同时存活。
- **改动规则**：
  ```mermaid
  flowchart TD
      A["同一 canonicalKey 下的历史 Mentions"] --> B{"同一自然日内是否存在 >=2 条独立子项?"}
      B -- "是（同日并行子任务，如：缓存待验收 + 录音调试）" --> C["保留同日并行子线程 topic|feature，后续同 feature 状态按时间覆盖"]
      B -- "否（跨日单线演进，每天仅单条进展）" --> D["按主题 key 跨日线性接替：最新进展自动覆盖旧日期切片"]
      D --> E{"旧切片是否含本人未闭环的显式 userLeftNextStep?"}
      E -- "是" --> F["保留该条本人留下的下一步直至完成后覆盖"]
      E -- "否" --> G["仅输出该主题最新 1 条代表状态"]
  ```
  - 当某主题在各日期均为单条记录推进时，视为**同一主题的跨日演进**，最新一天的状态自动接替更早日期的旧切片（不再把 4 天前、13 天前的旧阶段标题留作独立未完成项或待核对项）。
  - 当**同一天内**确实存在多个独立子功能条目（例如同一天日报记录了“模块 A 待验收”和“模块 B 调试中”），保持现有的子项独立生命周期与单项完成能力（确保 `TodayGuidanceVerification` 中同日多子项与“完成一项不误关同日另一子项”的验证契约完全通过）。

#### （2）视图层同主题聚合与摘要前缀去重

- **主队列同主题折叠**：在 `TodayOverview` 首屏收起态（默认 Top 5）中，若同一 `topicID` / `topicHash` 仍存在多条同日并行待续子项，首屏优先展示排序最高的一条，并在行尾副标题附带轻量提示 `同主题另有 N 项`；点击展开全部队列或进入 `看主题` 可查看完整子项。
- **主副标题公共前缀裁剪**：增强 [TodayPreferences.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TodayPreferences.swift#L22-L29) 中的 `compactTitle` 与 `strippedDuplicatePrefix`：
  - 除精确匹配 `topicTitle` 外，当摘要句首与显示标题存在 `≥ 4` 个字符的连续公共前缀（如标题 `周回顾页面排版改造`、摘要 `周回顾页面自动刷新与间距修复`）时，自动剥离重复主语前缀并去除前导连接符，保留高信息密度的增量动作描述。

---

### 3.3 模块三（P1）：`可能遗漏 · 待核对` 减负与晚间错峰

1. **极简三选一核对菜单**：
   - 将 [TodayWorkspaceView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/TodayWorkspaceView.swift#L285-L290) 中 `核对` 按钮的 9 项菜单替换为专注“定性核实”的 3 个动作：
     - **`还在推进…`**：打开锁定该主题的 `QuickProgressSheet`，记一笔新进展后事项自动回到活跃队列。
     - **`其实做完了`**：调用 `changeToday(item, .finished)`，移入已处理。
     - **`不再跟进`**：调用 `changeToday(item, .dropped)`，从待核对收起。
2. **一键批量收起旧事项（附可逆回退）**：
   - 当 `checks.count >= 4` 时，在 `可能遗漏 · 待核对` 卡片标题栏右侧提供轻量操作 **`全部不再跟进`**（英文 `Dismiss all`）。
   - 在 `FileMemoryStore` / `RecallAppModel` 新增批量接口 `dismissTodayChecks(_ items: [LocalBriefing.ResumeItem])`，一次性将当前待核对项写入 `.dropped` 决策并单次落盘，避免逐条写盘卡顿。
   - 操作后底部提示条显示 `已收起 N 件待核对事项 · [撤销]`（点击撤销批量恢复原决策状态，且每条记录仍可在左栏底部 `已处理与暂放` 中单独恢复）。
3. **晚间模式（`moment == .evening`）默认折叠降噪**：
   - 当处于晚间 `收尾与明天的准备` 时段，`可能遗漏 · 待核对` 默认渲染为单行折叠卡片（仅显示标题与待核对件数徽标，点击可原地展开），把首屏注意力留给当天未闭环的焦点工作；早间与工作时段维持默认展示前 3 条。

---

### 3.4 模块四（P1）：右栏智能模块信噪比提升与负反馈闭环

#### （1）`关键变化` 左栏去重与成果优先

- 修改 [TodayGuidance.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TodayGuidance.swift#L180-L198) 中 `TodayOverviewData.addContext` 的 `changes` 提取逻辑：
  1. 提取左栏首屏可见事项（`collapsedActionItems`）的主题键与标准化标题集合。
  2. **已完成项（`status == "completed"`）始终保留**：已结项成果不会出现在左栏未完成队列中，在晚间/次日展示能提供清晰的阶段完成感。
  3. **进行中/受阻项去重**：若某条 `progressed / inProgress / blocked` 变化与左栏首屏已展示事项属于同一主题且标题语义重复，则从 `changes` 中剔除，避免左右两栏复读同一句话。
  4. 若去重后 `changes` 为空，卡片自动退化为紧凑单行入口：`最近回顾（日期） · [打开回顾]`，不展示空白列表。

#### （2）`之前的想法` 相关性阈值收紧 + `不相关` 闭环

1. **相关性强化（双层校验）**：
   - 在 [ThinkingEvidence.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Cognition/ThinkingEvidence.swift#L83-L94) 中补充泛技术高频词过滤（如 `大模型`、`模型`、`接口`、`页面`、`功能`、`优化`、`系统`、`工具`、`内容` 等不能单独作为唯一的 4 字命中依据）。
   - 在 [TodayGuidance.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Memory/TodayGuidance.swift#L223-L239) 匹配 `stance` 与当前焦点项 `focus` 时，要求满足以下任一强关联条件：
     - `stance.subjectLabel`（或 `subjectKey`）与 `focus.topicTitle` / `focus.title` 具有明确主题词重合；
     - 或 `ThinkingEvidence.terms(stance.statement)` 与焦点项文本命中 **至少 2 个高区分度领域实词**。
2. **新增纯本地“不相关”隐藏闭环**：
   - **存储结构（零原文持久化）**：在 `RecallState` 新增 `dismissedTodayHints: [String: TodayHintDismissal]`（默认空字典，解码缺省兼容旧存档），键为 `CognitionHash.sha256(hintID + "|" + focus.topicHash + "|" + sortedSourceIDs)`，值仅存 `sources: Set<UUID>` 与 `updated: Date`。当任一关联 `CaptureRecord` 被删除时，清理逻辑与 `todayDecisions` 同步自动移除该键。
   - **界面操作**：在 `TodayWorkspaceView` 的 `hints` 卡片底部：
     - 左侧：`查看依据`
     - 右侧：**`不相关`**（英文 `Not relevant`，点击调用 `dismissTodayHint(hint, focus: focus)` 立即隐藏该配对，并弹出底部 `已收起这条历史想法提示 · [撤销]`）。

---

### 3.5 模块五（P2）：全局与局部导航去重及术语消歧

1. **清理概览页头重复入口**：
   - 在 [TodayWorkspaceView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/TodayWorkspaceView.swift#L117-L134) 的 `overviewActions` 中，移除与左侧一级导航完全重复的 `问一问` 按钮，仅保留 **`+ 记下进展`** 作为概览页唯一醒目的局部记录入口。
2. **顶部工具栏 `处理任务` 更名与空闲降噪**：
   - 在 [RecallRootView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/RecallRootView.swift#L65-L68) 与 [RecallLocalization.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallKit/Workflow/RecallLocalization.swift#L374) 中，将顶部工具栏按钮文案由 `处理任务`（`Tasks`）更名为 **`后台进度`**（英文 `Activity`），同步更新 [WeeklyReviewView.swift](file:///Users/lilin/dev/source_code/local_assistant/Sources/RecallAppCore/Views/WeeklyReviewView.swift#L309) 中的引导提示文案。
   - **动态展示策略**：
     - 当存在运行中任务（`isRunning`）或最近未读失败任务时，以 `.titleAndIcon` 展示明确状态（如 `后台进度 · 运行中`）；
     - 当无运行中任务时，采用 `.iconOnly` 紧凑时钟图标展示（保留悬停提示 `查看回顾生成与后台处理进度` 及无障碍标签），避免在常规浏览时与正文待办操作抢夺注意力。

---

## 4. 向后兼容、隐私与回退保障

| 维度 | 保障措施 |
| --- | --- |
| **存档向后兼容** | `TodayChoice` 枚举完整保留 `milestone` 与 `parked`；新增 `dismissedTodayHints` 使用 `decodeIfPresent` 默认空字典，旧版 `state.json` / SQLite 状态无需迁移即可无缝读写。 |
| **操作可逆与失败回退** | 单项完成、先放下、批量收起待核对、收起不相关想法均走本地状态写入，写入失败时保持界面原状并通过 `noticeMessage` 提示重试；成功后均支持底部即时撤销与 `已处理与暂放` 列表恢复。 |
| **隐私与删除溯源** | 不新增任何云端请求；`dismissedTodayHints` 仅存 SHA-256 键与证据 UUID，删除任一 `CaptureRecord` 后，对应焦点事项、待核对项、历史想法提示及其隐藏记录同步清除。 |

---

## 5. 分步实施与验证计划

### 5.1 实施顺序

1. **第一步（核心引擎与状态层 `RecallKit`）**：
   - 更新 `LocalBriefing.computeMatters` 跨日单线去重逻辑与 `compactTitle` 公共前缀裁剪；
   - 更新 `TodayGuidance.addContext` 的 `changes` 左右栏去重及 `past` 历史想法相关性阈值；
   - 在 `TodayPreferences` / `RecallState` 增加批量收起待核对与 `dismissedTodayHints` 存储及删除清理支持。
2. **第二步（界面与交互层 `RecallAppCore`）**：
   - 修复 `RecallActionMenu` 右侧单箭头样式；
   - 重构 `TodayWorkspaceView` 焦点卡片 CTA、4 项 `先放下` 菜单、底部即时撤销提示条、待核对 3 项极简菜单 + 批量收起 + 晚间默认折叠、以及 `之前的想法` 的 `不相关` 按钮；
   - 移除概览页头重复 `问一问`，更新 `RecallRootView` 顶部工具栏为 `后台进度` 及空闲紧凑态。
3. **第三步（自动化集成验证 `Verification`）**：
   - 运行既有全量验证，确保 `TodayGuidanceVerification`、`ProductExperienceVerification`、`TopicListVerification` 零回归；
   - 在 `TodayGuidanceVerification` 与 `ProductExperienceVerification` 中补充本次新增场景的合成数据断言。

### 5.2 `RecallVerifier` 新增自动化验证点

在每次核心修改后执行：

```bash
swift build --jobs 1
swift run RecallVerifier
```

新增合成测试断言覆盖：
1. **跨日单线同主题去重 vs 同日多分支保留**：同一主题连续 3 天各有 1 条不同标题的推进记录时，`actionItems` 与 `checks` 合共仅保留最新 1 条，旧切片不掉入 `checks`；同一天内同一主题的 2 条显式子功能记录仍分别保留且可独立完成。
2. **批量收起待核对与恢复**：对多条 `checks` 执行批量收起后 `checks` 清空并进入 `setAside`，执行批量撤销或单条 `.restore` 后精确恢复原列表。
3. **右栏去重与历史想法过滤/忽略**：
   - 左栏首屏已展示的 `progressed` 事项不在 `changes` 中重复出现，而 `completed` 事项正常出现在 `changes`；
   - 仅共享泛技术词（如“大模型”）但主题无关的历史 `StanceSnapshot` 不触发 `past` 提示；主题匹配的 `StanceSnapshot` 触发后，调用忽略可立即隐藏、撤销可恢复、删除来源记录后忽略状态一并清除。

### 5.3 macOS 图形环境手工验收清单（需完整 Xcode 环境）

- [ ] **焦点卡交互**：分别在“受阻事项”、“普通推进事项”、“含网页链接事项”、“到期提醒”四种焦点卡下检查主次按钮层级；确认 `先放下 ▾` 与 `调整推荐 ▾` 仅在文字右侧显示单个下拉箭头。
- [ ] **解阻与撤销手感**：点击受阻卡 `记进展 / 解除阻碍` 默认选中 `推进中` 并可一键保存；点击 `完成本项` 或 `全部不再跟进` 后底部出现撤销条，点击撤销立即恢复。
- [ ] **早 / 中 / 晚三时段布局**：切换晚间时段（18:00 后）确认标题为 `收尾与明天的准备` 且右栏 `可能遗漏 · 待核对` 默认折叠为单行；早间/工作时段正常展开前 3 条。
- [ ] **深浅色与窄窗口自适应**：在 macOS 深色/浅色外观及最小窗口宽度（< 900pt 单栏切换、≥ 900pt 双栏布局）下，检查焦点卡按钮换行、长标题裁剪及顶部 `后台进度` 空闲/运行态切换无挤压重叠。
