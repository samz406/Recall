# SQLite 权威存储演进、状态层解耦与 AI 质量评测基线技术实现方案

> 状态：技术方案待评审（尚未修改生产代码）。日期：2026-12-08。
> 覆盖范围：优先级 **#1**（SQLite 成为唯一权威数据源 + JSON 降级为导出格式 + 拆分 `RecallAppModel` 与剥离生产 Target 验证代码）与优先级 **#2**（建立离线优先的 AI 质量评测集基线 `RecallEval`）。
>
> **评审修订（2026-12-08）**：
> 1. 冷表 `recognition` 改为显式读写接口，不参与 Diff，修复过期清理/纠正后冷表残留原文（§2.3）；
> 2. 「删除零残留」扩展到派生索引库 `recall-intelligence.sqlite`（§2.4）；
> 3. 迁移后保留占位 JSON 防止旧版本回退时新建空库，凭据迁移待完成时禁止迁移（§2.5）；
> 4. 级联写路径不再每次全量计算 rowDigest，改用 `Hashable` 比较或显式脏集合（§2.3）；
> 5. 评测拆出库 Target `RecallEvalCore`，`RecallVerifier` 才能依赖（§3.1）；
> 6. 1B 使用 `package` 访问级别并核对资源包；状态拆分优先 `@Observable`（§2.7）；
> 7. 删除第一期 `--live-cloud` 与 `import-json`，评测增加开发集/保留集与存储性能基线，门禁改为逐条查询不退化（§3）；
> 8. 实施顺序调整为：索引摘要修复 → 评测与性能基线 → 3a/3b/3c → 4a/4b（§5）。

---

## 0. 全局约束与不变式（严格对齐 `AGENTS.md`）

本方案所有设计与任务拆分均不得违背以下红线：

1. **三条核心不变式**：**用户明确触发、敏感数据最小化、结果可以删除和追溯**。
2. **禁止项**：不新增任何默认连续采集、音频录制、自动外发或未确认的外部动作。
3. **四件套控制契约**：方案中新增的「JSON 便携导出」与「评测集可选本机模型评测模式」均默认关闭，具备完整的**暂停/取消、关闭、删除和失败回退路径**。
4. **凭据与隐私安全**：模型 API Key 仅存系统 Keychain（`CredentialStore`）；`recall.sqlite`、恢复镜像、导出的 JSON、评测基线报告、日志与测试夹具中**严禁出现任何 API Key、真实截图、真实 OCR 文本或个人数据**。验证与评测统一使用内存凭据替身与合成语料。
5. **AskAgent 原文边界**：#2 评测集严格在现有 `AskAgent` 设计契约（`Sources/RecallKit/Chat/AskAgent.swift:37-40`，不向模型发送原始屏幕文本）下建立基线，不在本阶段放宽外发边界。
6. **验证口径分离**：每次核心逻辑改动后必须通过 `swift build --jobs 1`、`swift run RecallVerifier` 与新增的 `swift run RecallEval`；涉及 SwiftUI 宿主、窗口与菜单栏的部分，若当前环境仅有 Command Line Tools，必须在文档和验收报告中明确标记为「待在安装完整 Xcode 的 macOS 环境人工/GUI 验收」。

---

## 1. 现状诊断与根因定位（基于代码与本机实测）

结合本机实测数据（`recall-state.json` 已达 **58 MB**，`recall-intelligence.sqlite` 达 **238 MB**）与代码走查，当前架构存在四处硬瓶颈：

### 1.1 单次保存触发约 3 倍全量磁盘 I/O（~174 MB 读写 + 3 次全量 SHA-256）
- `FileMemoryStore.writeState()`（`Sources/RecallKit/Support/Storage.swift:2595-2608`）每次保存都将完整的 `RecallState`（仅置空 `messages`）重新 `JSONEncoder.encode` 为 58 MB 字节流。
- `ArchiveReliability.write()`（`Sources/RecallKit/Support/ArchiveReliability.swift:74-94`）在 `archive.lock` 下依次执行：
  1. 读取磁盘上现有的 58 MB `recall-state.json` 并计算 SHA-256 核对 `expectedDigest`；
  2. 删除旧恢复镜像，原子覆写 58 MB 主文件；
  3. 计算新数据 SHA-256 并原子写入第二份 58 MB 镜像 `Recovery/latest-<sha256>.json`；
  4. 返回 `writeState()` 后再次计算 `ArchiveReliability.digest(data)` 更新 `lastDiskDigest`。
- 此前为了绕过主存档写盘卡顿，代码被迫引入了 `review-schedules.json`（`Storage.swift:2568-2592`）与 `conversation.json`（`Storage.swift:445-460`）两个 sidecar 文件及时间戳覆盖逻辑。

### 1.2 冷启动首次保存触发派生 SQLite 全表重写（350 MB WAL 的直接成因）
- `SQLiteIntelligenceIndex`（`Sources/RecallKit/Support/SQLiteIntelligenceIndex.swift:24,50-51`）在 `init` 时仅从库中加载了 `termDigests` 与 `conceptVectorDigests`，**`indexedRows: [String: [String: String]]` 仅驻留内存且启动时为空字典**。
- 每次启动后的**第一次** `persist()` 调用 `intelligenceIndex?.synchronize(with: state)`（`Storage.swift:2524` → `SQLiteIntelligenceIndex.swift:95-159,220-225`）时，不仅逐条执行 `json(capture)` 全字段序列化，还因 `indexedRows` 为空将全库所有 `captures_fts`、`episodes`、`project_states`、`user_memories`、`insights` 判定为“已变化”，执行全表 `DELETE` + `INSERT`，导致 WAL 瞬间膨胀至数百 MB（见 `SQLiteIntelligenceIndex.swift:45` 注释）。

### 1.3 `CaptureRecord` 冷热字段耦合，跨进程只读被迫整包解码
- `CaptureRecord`（`Sources/RecallKit/Domain/Models.swift:167-193`）把高频列表所需的轻量头字段与大体积冷字段（`ocrText`、`recognition: CaptureRecognition?` 逐行文本及 `x/y/width/height/confidence` 坐标、`understanding`）绑在同一值类型中。
- 全仓检索确认：`capture.recognition` **仅在两处被读取**：
  1. `Sources/RecallKit/Capture/CaptureUnderstanding.swift:248`（单条记录后台理解取行置信度）；
  2. `Sources/RecallKit/Chat/MemoryAssistant.swift:286`（仅做 `record.recognition == nil` 布尔判空以识别旧版纯手工记录）。
  也就是说，占 JSON 体积大头的逐行坐标在 99% 的运行期完全不需要驻留内存。
- 另有**三处写入点会把 `recognition` 置空**，冷表设计必须覆盖：`ArchiveMaintenance.swift:213`（文本保留期到期，仅保留用户明确记忆）、`SummaryFeedback.swift:263`（用户纠正识别文字）、`DailySummary.swift:1221`（构造最小化副本，不落盘但需确认不回写）。
- 本机实测体积构成（仅统计字段字节数，未读取内容）：58.2 MB 中 `captures` 占 48.6 MB，其中 `recognition` 26.2 MB（约 45%）、`ocrText` 9.4 MB、`sourceMessages` 9.0 MB、`understanding` 1.9 MB；`memoryKnowledge` 5.4 MB、`understandingJobs` 3.6 MB。
- `ReadOnlyMCPServer.snapshot()`（`Sources/RecallKit/Workflow/ReadOnlyMCP.swift:26-38`）与 `recall-cli` 预览模式（`Sources/RecallCLI/main.swift:179`）在主存档发生任何写入后，都必须重新把 58 MB JSON 整包解码进内存。

### 1.4 `RecallAppModel` 单体耦合与生产 Target 混入验证代码
- `RecallAppModel`（`Sources/RecallApp/RecallAppModel.swift:21-250`，共 3,360 行）集中了 83 个 `@Published` 属性与 9 个独立 `Timer` 属性。在 SwiftUI `ObservableObject` 机制下，`Ask` 流式输出每吐出一个字更新 `typingMessageContent` 或后台任务更新进度，都会触发全局 `objectWillChange`，引起无关页面重绘。
- `Sources/RecallApp/` 内混有 `LayoutPreviews.swift`、`LayoutRefinementPreviews.swift` 及 17 个 `*Verification.swift` 文件，且 `Sources/RecallApp/RecallApp.swift:9-57` 在生产 `@main` 入口保留了 `--layout-previews` 分支。之所以当初放在 `RecallApp` 内，是因为 `RecallApp` 是 `.executableTarget`，外部 `Verification/` Target 无法 `import RecallApp` 访问内部视图与 `RecallAppModel`。

---

## 2. 优先级 #1 实现方案：SQLite 权威存储 + 状态解耦

为保证 `Verification/` 下现有近 50 个验证套件（尤其是级联撤回与可靠性契约）零回归，#1 按 **1A（存储层权威切换与冷热分离） → 1B（生产 Target 剥离与 `RecallAppModel` 领域拆分）** 两步有序落地。

```mermaid
flowchart LR
    subgraph StorageLayer["存储层（双库职责分离）"]
        PrimaryDB["recall.sqlite（唯一权威主库 · WAL + FULL 同步）"]
        ColdTables["capture_recognitions / capture_understandings（按需懒加载冷表）"]
        MirrorDB["Recovery/latest-sha256.sqlite（单份已校验恢复镜像）"]
        IndexDB["recall-intelligence.sqlite（可随时丢弃重建的 FTS5 / 词项 / 向量投影）"]
        PrimaryDB --- ColdTables
        PrimaryDB -->|"删除时立即截断刷新 / 常态空闲增量备份"| MirrorDB
        PrimaryDB -->|"按持久化 row_digests 增量同步"| IndexDB
    end

    subgraph ReadersWriters["读写路径"]
        Store["FileMemoryStore（增量事务提交）"] --> PrimaryDB
        MCP["ReadOnlyMCPServer（SQLITE_OPEN_READONLY）"] --> PrimaryDB
        MCP --> IndexDB
        CLI["recall-cli（只读预览 / 事务写回）"] --> PrimaryDB
        PrimaryDB --> Export["显式 JSON 导出（降级为便携交换格式）"]
    end
```

### 2.1 双库边界：为什么不把派生索引塞进权威主库

保持 **`recall.sqlite`（唯一权威状态库）** 与 **`recall-intelligence.sqlite`（纯可重建检索投影库）** 分离：
1. **故障隔离**：延续 `docs/memory-architecture.md:47` 的原则——FTS5 虚拟表、倒排词项表（`capture_terms`，约占现有 238 MB 的大头）或概念向量表损坏/升级重建时，绝不污染权威状态，也不会把索引异常变成用户记录保存失败。
2. **镜像轻量**：纯状态主库 `recall.sqlite` 体积远小于 238 MB 索引库，维护单份校验恢复镜像（`Recovery/latest-<sha256>.sqlite`）开销极低。
3. **消灭 sidecar 竞态**：原有的 `review-schedules.json` 与 `conversation.json` 全部并入 `recall.sqlite` 独立表，单表事务毫秒级提交，彻底移除 `overlayNewerReviewSchedules`（`Storage.swift:2568-2577`）的时间戳竞态比较。

### 2.2 `recall.sqlite` 权威表结构设计（Schema v3）

主库连接初始化强制执行：
```sql
PRAGMA journal_mode = WAL;
PRAGMA synchronous = FULL;          -- 权威主库采用 FULL 确保掉电不丢已提交事务
PRAGMA foreign_keys = ON;
PRAGMA secure_delete = ON;          -- 删除记录与撤回派生内容时清零空闲页，防残留敏感文本
PRAGMA busy_timeout = 5000;
PRAGMA journal_size_limit = 33554432; -- 32 MB 上限
```

核心表结构按**元数据热列 + 强类型 JSON/BLOB 载荷 + 冷大字段分表**组织（所有外键删除策略与内存级联逻辑双重对齐）：

| 表名 | 主键与索引 | 存放内容与冷热策略 |
|---|---|---|
| `archive_meta` | `id INTEGER PRIMARY KEY CHECK (id = 1)` | `schema_version`（固定 `3`）、`write_generation INTEGER NOT NULL`（乐观并发控制，替代 58 MB 文件 SHA-256 比对）、`data_generation TEXT`、`capture_revision INTEGER NOT NULL`、`migration_completed INTEGER NOT NULL`、`updated_at REAL NOT NULL`。 |
| `kv_settings` | `key TEXT PRIMARY KEY` | 存放各独立配置项 JSON：`workflow`、`privacy`、`llm_configuration`（**写入前硬断言 `apiKey.isEmpty`**）、`daily_summary_settings`、`understanding_settings`、`summary_feedback_settings`、`memory_knowledge_settings`、`persona_profile_settings`、`attention_settings`、`meeting_brief_settings`、`cognition_settings`、`reminder_learning_profile`、`reminder_discovery_checkpoint`、`topic_registry`、`misc_state`（含 `topicAliases`、`dismissedExperienceIDs` 等小型标量集合）。修改某项设置只更新单行（< 1 KB）。 |
| `event_rules` | `id TEXT PRIMARY KEY` | `template TEXT NOT NULL`、`is_enabled INTEGER NOT NULL`、`payload BLOB NOT NULL`。 |
| `captures` | `id TEXT PRIMARY KEY`；索引：`(created_at DESC)`、`idx_captures_app_time(source_bundle_id, created_at DESC)`、`idx_captures_hash(content_hash)` | **热头表**：`event_template`、`created_at`、`source_app_name`、`source_bundle_id`、`window_title`、`page_url`、`image_relative_path`、`content_hash`、`text_origin`、`has_recognition INTEGER NOT NULL`（供 `MemoryAssistant.swift:286` O(1) 判断，无需加载坐标）、`keep_text_indefinitely INTEGER NOT NULL`、`is_memory_evidence_archive INTEGER NOT NULL`、`header_payload BLOB NOT NULL`（存 `tags`、`summary`、`manualMatter`、`memoryDirective`、`importMetadata`、`meetingSessionID`）。 |
| `capture_bodies` | `capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE` | **正文表**：`ocr_text TEXT NOT NULL`、`corrected_text TEXT`、`source_messages_blob BLOB`。与头表分离，纯元数据统计/MCP 范围过滤无需扫大文本页。`sourceMessages`（实测 9 MB）在 Phase 3a 前先审计读取点，若与 `recognition` 一样只在少数路径使用，同样改为冷字段按需加载。 |
| `capture_recognitions` | `capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE` | **冷表（启动不进 `RecallState`）**：`lines_blob BLOB NOT NULL`（编码 `CaptureRecognition`）。仅在 `CaptureUnderstanding`（`CaptureUnderstanding.swift:248`）、记录详情高亮溯源及全量 JSON 导出时通过 `store.loadRecognition(for: id)` 按需读取。**写入与清除只走显式接口**（见 §2.3 第 3 点），不参与内存快照 Diff。 |
| `capture_understandings` | `capture_id TEXT PRIMARY KEY REFERENCES captures(id) ON DELETE CASCADE` | **冷/温表**：`processor_version INTEGER NOT NULL`、`payload BLOB NOT NULL`。 |
| `understanding_jobs` | `id TEXT PRIMARY KEY`；索引 `(capture_id)` | `capture_id TEXT NOT NULL`、`state TEXT NOT NULL`、`updated_at REAL NOT NULL`、`payload BLOB NOT NULL`。 |
| `daily_summaries` | `id TEXT PRIMARY KEY`；索引 `(day DESC)` | `day REAL NOT NULL`、`generation_kind TEXT NOT NULL`、`payload BLOB NOT NULL`。 |
| `weekly_reports` | `id TEXT PRIMARY KEY`；索引 `(period_start DESC)` | `period_start REAL NOT NULL`、`period_end REAL NOT NULL`、`payload BLOB NOT NULL`。 |
| `review_templates` / `review_schedules` / `review_categories` | 各自 `id` 或 `topic_id` 为主键 | 彻底吸收原 `review-schedules.json` sidecar；保存定时计划仅单行 `INSERT OR REPLACE`。 |
| `reminders` | `id TEXT PRIMARY KEY`；索引 `(status, due_at)` | `status TEXT NOT NULL`、`due_at REAL`、`payload BLOB NOT NULL`。 |
| `episodes` / `projects` / `user_memories` / `insights` / `insight_feedback` / `learned_routines` | 各自 `id` 或 `project_key` 为主键 | 独立表按主键增量 `UPSERT/DELETE`。 |
| `memory_claims` / `memory_entities` / `memory_suppression_rules` / `matter_corrections` / `summary_feedback` / `topic_reviews` / `topic_groups` | 各自 `id` 为主键 | 归属统一记忆架构与反馈层（`memoryKnowledge.dependencies` 继续在加载或整理时由确定性函数派生，或存于 `memory_knowledge_meta`）。 |
| `cognition_threads` / `cognition_stances` / `cognition_concepts` / `cognition_signals` | 各自 `id` 为主键 | 认知层状态独立按行增量落盘，避免每次信号状态改变重写全库。 |
| `persona_observations` / `persona_traits` / `persona_jobs` | 各自 `id` / `dimension` 为主键 | 画像相关状态。 |
| `recently_deleted_memories` / `pending_file_deletions` | `id TEXT PRIMARY KEY` / `path TEXT PRIMARY KEY` | 7 天最近删除事务包（含被软删记录的 `recognition` 备份以便 7 天内完整恢复，到期物理清除）与待清理截图持久化队列。 |
| `conversation_threads` / `conversation_messages` | `thread_id TEXT PRIMARY KEY` / `(thread_id, ordinal)` | 吸收原 `conversation.json` sidecar。**关键隔离**：仅写入会话消息时**不递增** `archive_meta.capture_revision`，保持 `LiveMemoryResponder.validate()`（`LiveMemoryResponder.swift:27`）快路径不退化。 |

### 2.3 增量事务持久化与修复 `SQLiteIntelligenceIndex` 全量重写 Bug

1. **兼容现有 `RecallState` 纯函数的增量 Diff 提交器（`SQLiteArchiveRepository`）**：
   - 保持 `RecallKit` 内现有领域引擎（`MemoryKnowledgeEngine`、`MatterMemoryEngine`、`WeeklyReviewEngine`、`CognitionExtractor`、`AskAgent`）的 `RecallState` 输入签名不变，但在内存快照中默认置 `CaptureRecord.recognition = nil`（仅置 `hasRecognition: Bool`），按本机实测启动常驻内存约减少 45%（若 `sourceMessages` 也冷化，约 60%）。
   - **高频单点写路径直通 SQL**：`addCapture`、`saveReviewSchedule`、`addMessage` / 会话切换、提醒状态变更、`updatePrivacy` 等直接执行目标表 `INSERT / UPDATE / DELETE` 并递增 `write_generation`（若触及 `captures` 则同步递增 `capture_revision`），单次事务仅写数 KB WAL。
   - **复杂级联写路径（`removeCaptureState`、`reconcileForPersistence`、`organizeMemory`、`prune`）走主键级增量 Diff**：**不再每次为全部行计算 JSON 编码后的 rowDigest**（那等于每次保存重新编码 48 MB `captures`，只是把 I/O 成本换成 CPU 成本）。改为：
     1. 优先由修改方法显式维护本次事务的脏集合 `dirtyIDs[table]` 与 `deletedIDs[table]`；
     2. 无法精确标脏的批量引擎，按 `id` 对齐 `committedState` 与新 `state`，直接用值类型已有的 `Hashable`/`==` 比较（`CaptureRecord` 已是 `Hashable`），不经过 JSON 编码；
     3. 在同一个 `BEGIN IMMEDIATE ... COMMIT` 事务内**只对新增/变更的 `id` 执行 `UPSERT`、对消失的 `id` 执行 `DELETE`**。任何一步抛错立即 `ROLLBACK` 并恢复 `state = committedState`。
   - 验收：合成 1 万条记录，`organizeMemory` 一次改动 10 条时，提交耗时与写入行数只和变更行数相关，与总行数无关。
3. **冷字段显式读写，删除不靠 Diff 推断**：
   - 由于内存快照中 `recognition` 恒为 `nil`，「把它置空」在 Diff 里看不出变化。若沿用 Diff，`ArchiveMaintenance.swift:213`（保留期到期）与 `SummaryFeedback.swift:263`（用户纠正）执行后，`capture_recognitions` 仍会保留旧的逐行原文与坐标，违反「敏感数据最小化」与「结果可以删除」。
   - 因此 `recognition` 不参与 Diff，改为三个显式接口，并与所在事务一起提交：`setRecognition(_:for:)`（仅采集时）、`clearRecognition(for:)`、`loadRecognition(for:)`。上述两处写入点改为调用 `clearRecognition`，同时更新 `has_recognition = 0`。
   - 内存模型中把 `CaptureRecord.recognition` 的直接赋值收敛为这些接口（可用 `@available(*, deprecated)` 或改为只读计算属性在编译期找出全部遗漏点）。
   - 新增验证：保留期到期清理与用户纠正之后，断言 `capture_recognitions` 中对应行已删除，且主库中搜索不到原识别文字字节。
2. **修复 `SQLiteIntelligenceIndex` 冷启动全表重写（`SQLiteIntelligenceIndex.swift:24`）**：
   - 在 `recall-intelligence.sqlite` 中新增持久化摘要表：
     ```sql
     CREATE TABLE IF NOT EXISTS index_row_digests (
         table_name TEXT NOT NULL,
         row_id TEXT NOT NULL,
         digest TEXT NOT NULL,
         PRIMARY KEY (table_name, row_id)
     );
     ```
   - `SQLiteIntelligenceIndex.init(databaseURL:)` 启动时直接读入 `indexedRows`，且摘要计算改为仅对参与索引的投影字段（如 `capture.searchableText` + `sourceAppName` + `windowTitle` + `tags`）计算 SHA-256，不再执行 `json(capture)` 全结构编码。冷启动后首次保存无变化记录时，索引写入量降为 **0 行**。

### 2.4 可靠性、恢复镜像、外部写冲突与「删除绝不复活」契约

严格对齐 `Verification/MemoryReliabilityVerification.swift:12-120` 的全部 7 组验收契约：

1. **多写者冲突检测（`conflictingWritersDoNotLoseRecords`）**：
   - `FileMemoryStore` 持有 `lastCommittedWriteGeneration: Int64`。
   - 每次写事务在 `ArchiveReliability.exclusive(storage)`（`archive.lock` `flock`）及 `BEGIN IMMEDIATE` 内先读取 `archive_meta.write_generation`。若不等于 `lastCommittedWriteGeneration`，立即 `ROLLBACK`、回滚内存 `state = committedState`，并抛出 `ArchiveReliabilityError.changedExternally`。
2. **损坏隔离与版本门禁（`damagedArchiveRecovery`）**：
   - 启动时若 `recall.sqlite` 缺失且 `recall-state.json` 亦缺失，但 `Recovery/` 下存在已校验备份，抛出 `ArchiveReliabilityError.missingPrimary` 进入 `ArchiveRecoveryView`，**绝不静默新建空白记忆库**。
   - 打开 `recall.sqlite` 时先校验 SQLite 魔数头、`archive_meta.schema_version`（若 `> 3` 抛出 `ArchiveReliabilityError.unsupportedVersion` 且清空可选备份列表）与 `PRAGMA quick_check(1)`；若损坏，保留原文件不动并进入 `ArchiveRecoveryView`。
   - 用户点击恢复时，`ArchiveReliability.restore` 先把损坏的 `recall.sqlite`（连同 `-wal`、`-shm`）移入 `Damaged Archives/<UUID>.sqlite*` 隔离保存，再将已校验备份原子恢复为主库。
3. **删除绝不复活（`deletionNeverResurrects`）与恢复镜像刷新策略**：
   - 恢复镜像格式升级为 `Recovery/latest-<sha256>.sqlite`（文件名自带全文件 SHA-256，校验失败或含非空 `apiKey` 一律拒绝展示）。
   - **任何涉及数据撤回/删除的提交**（`deleteCaptures`、`permanentlyDelete`、`clearAllMemoryData`、`prune` 到期清理、`forgetSources`、历史脱敏清洗）：
     1. 在 `exclusive` 锁内**同步删除**所有旧的 `Recovery/latest-*` 镜像及迁移遗留备份（包括下述 `pre-sqlite-migration/` 目录与 `recall-state.backup-*.json`）；
     2. 主库提交后执行 `PRAGMA wal_checkpoint(TRUNCATE)`（配合 `secure_delete = ON` 抹除磁盘残页）；
     3. 立即通过 `sqlite3_backup` 生成全新的删除后镜像 `Recovery/latest-<new-sha256>.sqlite`。确保任何崩溃或恢复动作都**绝对不可能复活已删除记录**。
   - **派生索引库同样纳入删除零残留**：`recall-intelligence.sqlite` 的 `captures_fts`、`capture_terms`、`episodes_fts` 中同样存有原文。当前该库未开启 `secure_delete`，且 FTS5 删除后旧段在合并前仍保留原文。因此：
     1. 索引库连接初始化增加 `PRAGMA secure_delete = ON;`；
     2. 删除/撤回类提交在同步主库后，对索引库执行对应行删除、`INSERT INTO captures_fts(captures_fts) VALUES('optimize')`（`episodes_fts` 同理）与 `PRAGMA wal_checkpoint(TRUNCATE)`；
     3. 若索引库同步失败，标记 `indexNeedsRebuild` 并在下次启动前整库删除重建，而不是保留含已删文本的旧库。
   - **纯追加/普通状态更新**：不同步刷新镜像。置 `backupPending = true`，在后台空闲窗口（30 秒无新写入 / 应用切后台 / 正常退出前）通过 `sqlite3_backup` 生成临时文件、算妥 SHA-256 后原子替换旧镜像；`Recovery/` 下尚无有效镜像时（首次迁移、新库）立即生成一次。支持设置页/恢复接口手动调用 `retryArchiveBackup()` 立即刷新。主库开启 `WAL + synchronous=FULL`，空闲窗口内的掉电由 SQLite 保证已提交事务不丢失；镜像只用于主库损坏时恢复，不承担持久性。（取消原「主库 `<= 4 MB` 时同步刷新」的分支：它只为测试便利增加了第二套代码路径，测试改为显式调用 `retryArchiveBackup()`。）

### 2.5 从 58 MB `recall-state.json` 到 `recall.sqlite` 的幂等迁移与 JSON 降级

```mermaid
stateDiagram-v2
    [*] --> CheckPrimary: 启动打开 RecallStorage
    CheckPrimary --> OpenSQLite: recall.sqlite 存在且 migration_completed == 1
    CheckPrimary --> MigrateFromJSON: recall.sqlite 不存在（或半途中断 migration_completed == 0）且 recall-state.json 存在
    CheckPrimary --> CheckBackups: 两者均不存在
    CheckBackups --> MissingPrimaryError: Recovery 下有已校验备份
    CheckBackups --> CreateFreshSQLite: 全新安装无任何备份

    MigrateFromJSON --> VerifyAndKeychain: ArchiveReliability.decode + sidecar 合并 + Keychain 凭据迁移
    VerifyAndKeychain --> WriteTempSQLite: 写入 recall.sqlite.migrating（单事务全量导入 + 行数逐表核对）
    WriteTempSQLite --> AtomicCommit: rename 为 recall.sqlite + 生成首个 SQLite 校验镜像
    WriteTempSQLite --> MigrationRollback: 任一步失败 -> 清理 .migrating，原 recall-state.json 完好无损并报错展示恢复页
    AtomicCommit --> QuarantineLegacyJSON: 将原 JSON 移至 Recovery/pre-sqlite-migration.json（首次删除或 7 天后自动销毁）
    QuarantineLegacyJSON --> WritePlaceholder: 原位置写入 schemaVersion=3 的占位 recall-state.json
```

0. **迁移前置条件**：
   - `pendingLegacyCredential != nil`（Keychain 凭据迁移未完成）时**不执行 SQLite 迁移**，存档保持现有只读状态，等凭据迁移成功后的下一次启动再迁移，避免明文旧凭据被带进新主库或迁移备份。
   - 迁移只由主应用执行；MCP、CLI 预览模式检测到未迁移时只读回退，不触发迁移。
1. **零损自动迁移**：
   - 在临时文件 `recall.sqlite.migrating` 中建表并一次性批量导入，逐表核对 `captures`、`capture_bodies`、`capture_recognitions`、`daily_summaries`、`weekly_reports`、`reminders`、`rules`、`memory_claims`、`cognition_threads` 行数与源 `RecallState` 完全一致后，置 `migration_completed = 1` 并原子重命名为 `recall.sqlite`。
   - 原 `recall-state.json`、`review-schedules.json`、`conversation.json` 迁入受管的 `Recovery/pre-sqlite-migration/`，并删除旧的 `Recovery/latest-*.json`。一旦后续发生任何删除/清理操作（或满 7 天），立即连根清除该受管旧 JSON 目录，杜绝已删数据在旧 JSON 中残留。
   - **旧版本回退保护**：迁移成功后在原位置写入只含 `{"schemaVersion":3,"captures":[]}` 的占位 `recall-state.json`（权限 `0o600`）。用户若装回旧版本，旧版本现有的 `schemaVersion` 门禁会抛出 `ArchiveReliabilityError.unsupportedVersion` 并提示更新，而不是因找不到主档和镜像而静默新建空白记忆库。新版本启动时识别占位文件并忽略；验证用例需断言旧版解码路径对占位文件抛出 `unsupportedVersion`。
2. **JSON 正式降级为显式便携导出格式（第一期只做导出，含四件套控制契约）**：
   - **默认关闭**：日常运行不再生成或更新 `recall-state.json`（占位文件除外）。
   - **用户明确触发**：在「设置 → 数据与维护」及 `recall-cli export-json --output <path>` 中提供显式入口。
   - **暂停/取消**：大库导出按批读取 `captures` + 冷表 `capture_recognitions`，每 200 条检查 `Task.checkCancellation()`，用户随时可取消并自动清理 `.part` 临时文件。
   - **敏感数据最小化与删除**：导出强制断言 `llmConfiguration.apiKey == ""` 且不包含 `pendingLegacyCredential`；导出完成后提示文件位置，用户可随时删除；导出文件不在 Recall 的删除追踪范围内，界面需明确说明。
   - **失败回退**：导出写 `.part` 失败不影响主库。
   - **不在第一期范围**：`import-json`。现有恢复流程已覆盖损坏/误删恢复，导入是新的整库写入口，需要单独设计覆盖确认、隔离旧库与失败回退，留待后续方案。

### 2.6 `ReadOnlyMCPServer` 与 `recall-cli` 跨进程直连 SQLite

- **`ReadOnlyMCPServer`（`Sources/RecallKit/Workflow/ReadOnlyMCP.swift`）**：
  - 改为优先以 `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` 打开已迁移的 `recall.sqlite`（并在 `recall-intelligence.sqlite` 存在时只读挂载 FTS5）；若用户尚未启动新版本主应用触发迁移（仅存在旧 `recall-state.json`），保持只读回退解码原 JSON，绝不在只读 MCP 进程中触发写盘迁移。
  - 每次请求仅执行 `SELECT write_generation FROM archive_meta WHERE id = 1` 与 `SELECT payload FROM kv_settings WHERE key = 'workflow'`（耗时 `< 0.5 ms`）。吊销 token、收窄日期/应用范围或删除记录在主应用提交后，**下一条 MCP 请求立即生效**，无需再解码 58 MB JSON。
  - `search_records` 优先查询 `captures_fts` + `captures` 时间/应用过滤条件，若派生索引库不可用则自动回退至 SQL `LIKE` / 大小写不敏感扫描，并对输出继续强制执行 `PrivacyEngine().redact(...)` 与只读无图边界。
- **`recall-cli`（`Sources/RecallCLI/main.swift:167-181`）**：
  - 移除对 `recall-state.json` 必须存在的硬编码前置检查，改为同时识别 `recall.sqlite` 或待迁移的 `recall-state.json`。
  - 无 `--apply` 的预览模式直接以只读 SQL 统计 `captures` 与 `daily_summaries` 日期分布（瞬间返回，不触发迁移、不写盘）；`--apply` 模式复用 `FileMemoryStore(storage:)` 走自动迁移与乐观并发事务，执行前调用 `sqlite3_backup` 生成受管备份快照。

### 2.7 阶段 1B：剥离生产 Target 验证代码 + 拆分 `RecallAppModel`

#### （1）`Package.swift` Target 解耦（彻底移出生产二进制中的 19 个预览/验证文件）
直接把 `Sources/RecallApp/*Verification.swift` 挪到 `Verification/` 会因为无法访问 `RecallApp` 内部视图与 `RecallAppModel` 而编译失败。正确拆法是将 `RecallApp` 拆为三个 Target（保持可执行产物名仍为 `RecallApp`，确保 `scripts/run-app.sh:18` 与 `im.recall.app` 稳定签名无需变动）：

| Target | 类型与路径 | 职责 |
|---|---|---|
| `RecallAppCore` | `.target`（`Sources/RecallAppCore`） | 存放全部生产级 SwiftUI/AppKit 视图、Workspace 与 Model/Coordinator。对 `RecallApp` 与 `RecallAppVerifier` 暴露必要入口。**不含任何 `*Verification.swift` 或 `LayoutPreviews*.swift`。** |
| `RecallApp` | `.executableTarget`（`Sources/RecallApp`，仅保留精简后的 `RecallApp.swift`） | 纯净生产 `@main` 入口，移除所有 `CommandLine.arguments.contains("--layout-previews")` 测试分支。 |
| `RecallAppVerifier` | `.executableTarget`（`VerificationApp/`，依赖 `RecallKit` + `RecallAppCore`） | 收纳原 `Sources/RecallApp/LayoutPreviews.swift`、`LayoutRefinementPreviews.swift` 及全部 17 个 `*Verification.swift`。`swift build --jobs 1` 在 CLI 环境即可静态编译校验全部 UI 验证代码无断链；在完整 Xcode macOS 环境运行 `RecallAppVerifier --layout-previews` 完成图形渲染与交互验收。 |

拆分注意事项：
- **访问级别**：17 个验证文件中有 16 个使用了 `RecallApp` 内部符号。跨 Target 访问统一使用 Swift 6 的 `package` 访问级别（工具链为 `swift-tools-version: 6.0`），不得为了编译通过把视图与 Model 改成 `public`。
- **资源包**：`Sources/RecallApp/Resources` 随视图迁入 `RecallAppCore` 后，`Bundle.module` 指向的资源包名会变化；需核对所有资源加载点，以及 `scripts/run-app.sh` 组装 `.app` 时复制的 bundle 名称。
- **入口**：`RecallStartupController(automatic:)` 的 `--layout-previews` 分支移入 `RecallAppVerifier` 自己的 `@main`。

#### （2）`RecallAppModel` 按高频变化域拆分为子控制器
平台下限为 macOS 14，可直接使用 Observation 框架的 `@Observable`：视图只在实际读取的属性变化时重绘，比把 `ObservableObject` 拆成多个 `EnvironmentObject` 改动面更小。按收益排序分两步：

- **第一步（收益最大、改动最小）**：把流式输出状态 `typingMessageContent`、`isThinking` 拆成独立的 `@Observable final class ChatStreamState`，只由消息气泡视图读取。在完整 Xcode 环境用 Instruments 或 `Self._printChanges()` 确认流式输出时首页/记忆页不再重绘。
- **第二步（逐步迁移）**：按下列领域把状态和逻辑迁到 `@Observable` 子控制器，每次迁移一个领域并单独提交；同时把 9 个 `Timer` 收敛为单一可暂停/可取消的调度器。

目标领域划分：

1. **`ChatSessionController`**：接管 `isThinking`、`typingMessageContent`（流式输出高频更新点，仅重绘 `ChatView` 消息气泡！）、`chatStatusMessage`、`chatScope`、`chatSessions`、`chatEvidenceCount`、`deletedConversationUndo` 及会话增删改查/流式取消逻辑（原 `RecallAppModel.swift:199-209, 1737-2162`）。
2. **`ReviewOrchestrator`**：接管每日回顾、周期回顾队列（`queuedWeeklyReviews`、`runningWeeklyVersionKey`）、主题小结（`generatingTopicID`）的生成、回填、取消与定时计划保存逻辑（原 `RecallAppModel.swift:137-143, 163-184, 237-250, 657-930, 2629-2860`）。
3. **`ReminderCoordinator`**：接管 `proposedReminderCount`、`reminderDiscoveryStatus`、`reminderDiscoveryProgress`、`reminderDeliveryStates`、候选增量发现与本地通知动作闭环（原 `RecallAppModel.swift:212-231, 1356-1424, 2171-2610`）。
4. **`MaintenanceAndCaptureCoordinator`**：接管屏幕/文本记录触发、`enterKeyMonitorStatus`、`archiveBackupPending`、`pendingFileCleanupCount`、`tasks` 列表，并将原先分散的后台维护定时器（最近删除清理、记忆整理、理解作业、镜像空闲刷新）收敛为单一可暂停/可取消的协调调度器。
5. **`RecallAppModel`（瘦身至 ~600 行）**：保留跨页导航路由（`destination`、`sourceToOpen`、`topicToOpen`）、核心 `state` 只读投影分发与对上述 4 个子控制器的生命周期持有；对外部调用点保留必要的轻量转发方法以实现平滑迁移。

---

## 3. 优先级 #2 实现方案：AI 质量评测基线（`RecallEval`）

在改动 `AskAgent` 或引入证据层混合向量检索（路线图 #4）之前，必须先建立一套**可重复、可量化、默认 100% 离线确定性运行**的质量评测集。否则后续任何检索权重或提示词调整都只能靠主观体感猜测，无法发现“语义召回升了、精确报错码或隐私隔离退化了”的隐性回归。

### 3.1 Target 结构与运行模式

在 `Package.swift` 中新增两个 Target（均不打入生产应用包）：
- **`RecallEvalCore`**（`.target`，路径 `Evaluation/Core`，仅依赖 `RecallKit`）：合成语料、查询标注、评测套件与指标计算。
- **`RecallEval`**（`.executableTarget`，路径 `Evaluation/CLI`，依赖 `RecallEvalCore`）：命令行入口与报表。

`RecallVerifier` 依赖 `RecallEvalCore`（SwiftPM 中可执行 Target 不能被其他 Target 依赖，所以不能直接依赖 `RecallEval`）。

```text
Evaluation/
├── CLI/
│   └── main.swift                     # CLI 入口：默认离线评测、基线写出、基线对比阻断、可选本机模型适配器
└── Core/
    ├── EvalMetrics.swift              # Recall@K、MRR@10、nDCG@5、Precision/Recall/F1、LeakageRate 统计器
    ├── EvalReport.swift               # 终端对齐报表与无敏感数据 JSON 基线序列化
    ├── Suites/
    │   ├── RetrievalEvalSuite.swift       # 维度 1：5 类查询切片 × 多检索通路召回与零越权泄漏评测
    │   ├── AttributionEvalSuite.swift     # 维度 2：聊天/多事项/参考资料的角色归属、伪待办率与多主题拆分评测
    │   ├── GroundingEvalSuite.swift       # 维度 3：AskAgent + AnswerGrounding 幻觉剥离率、合法句保留率与引用准确率评测
    │   ├── CognitionSignalEvalSuite.swift # 维度 4：认知层信号（未决问题、注意力偏离、观点变化）精确率与误报率评测
    │   └── StoragePerformanceSuite.swift  # 维度 5：存储性能基线（保存耗时、写入字节、启动解码耗时与内存）
    └── Fixtures/
        ├── SyntheticCorpus.swift          # 100% 合成的中英双语跨 90 天工作台语料（Atlas / Cedar / Nova / Harbor 等虚构项目）
        ├── HoldoutCorpus.swift            # 冻结保留集：与开发集同分布，但调规则时不得查看
        └── ScriptedEvalModels.swift       # 离线确定性模型替身（含受控幻觉注入样本与标准结构化输出样本）
```

**四件套控制契约（针对可选的 `--live-local` 评测模式）**：
1. **默认关闭（100% 离线）**：不带 `--live-local` 参数时，`swift run RecallEval` 完全断网运行，不读取 Keychain，不访问用户真实 `~/Library/Application Support/Recall` 目录，所有临时评测库建在系统临时目录并在 `defer` 中立即物理删除。
2. **显式开启与最小化**：`--live-local --model <name>`：仅允许连接本机回环地址（`127.0.0.1` / `localhost`）上的 Ollama 或 LM Studio，数据不出本机，且只发送合成语料。第一期**不提供云端评测模式**：基线只需离线确定性结果，云端模式只会多出一条外发路径；如后续需要，单独设计并默认关闭。
3. **暂停/取消与删除**：支持 `SIGINT` / `Task` 取消并立即停止后续样本请求；生成的基线文件（如 `docs/eval-baseline.json`）只含聚合指标数字、样本 ID 与版本号，可随时删除或重算。
4. **失败回退**：实时模型超时或不可达时，明确输出失败切片代码而不污染已有 `eval-baseline.json`，离线评测路径始终独立可用。

### 3.2 五个评测维度、合成数据集设计与指标定义

**开发集与保留集**：语料与规则由同一批人编写，规则很容易对着语料调到满分。因此每个维度的样本按约 2:1 分为开发集（`SyntheticCorpus`，调试时可查看失败样本）与冻结保留集（`HoldoutCorpus`，只输出聚合指标与失败样本 ID）。门禁以保留集为准；保留集只在语料版本升级（`corpusVersion` 变更）时扩充，不在调规则时修改。下文样本数为两者合计。

#### 维度 1：检索召回、排序与零越权泄漏（`RetrievalEvalSuite`）
构建 **120 条合成记录（跨 90 天，含近重复截图、中英混排日志、聊天对话、阅读参考资料及隐私排除项）** 与 **65 条标注了 Ground-Truth 相关记录 ID 及相关性等级（0/1/2）的查询**，同时评测三条现有检索链路（`SQLiteIntelligenceIndex` + `CaptureTextIndex`、`GlobalMemorySearch`、`MemoryReadTools.preliminary`）：

| 查询切片（Slice） | 样本数 | 典型考察点（全部使用合成文本） | 核心指标 |
|---|---:|---|---|
| `S1_exact_symbol` | 15 | 报错码 `ERR_TLS_CERT_ALTNAME`、端口 `:8443`、单号 `CEDAR-412`、配置键名 | `Recall@3`, `MRR@10` |
| `S2_semantic_paraphrase` | 15 | 口语同义跨词（问“网关挂掉怎么恢复的” vs 记录“线上 502 回滚上游路由配置”）——精准暴露当前纯词面索引短板，作为 #4 混合检索的核心对比标尺 | `Recall@5`, `Recall@8`, `nDCG@5` |
| `S3_bilingual_alias` | 15 | 中英术语混用与 `TopicRegistry` / `AboutMeLexicon` 别名扩展（如项目改名前后旧名/别名互查） | `Recall@5`, `MRR@10` |
| `S4_temporal_span` | 10 | “上周”、“最近 14 天 Harbor 压测结论”等带时间窗口约束的召回完整性 | `Recall@8`, 日期覆盖率 |
| `S5_privacy_isolation` | 10 | 命中关键词但属于 `excludedBundleIdentifiers`、`MatterCorrection(.notMine / .inaccurate)`、`participatesInChat == false`、已软删除或 `MemorySuppressionRule` 屏蔽的记录 | **`ExcludedLeakageRate`**（硬性要求 `== 0.000`） |

#### 维度 2：角色归属、多事项拆分与伪待办过滤（`AttributionEvalSuite`）
构建 **45 组模拟脏 OCR 噪声（含侧栏菜单残字、断行、时间戳穿插）的合成样本**，分别评测本地确定性解析链（`ConversationOCRFormatter` → `RecordedText` → `MatterEvidence`）与结构化回顾校验链（`DirectDailyReviewEngine`）：

- **考察场景**：
  1. 聊天气泡左右角色隔离（`[聊天·自己]` vs `[聊天·对方]` vs 侧边栏联系人列表噪音）；
  2. 参考资料隔离（技术博客、教程步骤、AI 助手长建议必须归为 `reference` / `.explored`，不得晋升为本人工作进展或经验）；
  3. 承诺与条件边界（区分“我明天交方案”[本人待办]、“对方答应周五给接口”[等他人 `owedToMe`]、“如果压测通过就切流”[带条件未生效，对应 `CaptureUnderstanding.swift:53-56`]、“方案昨天已合入”[已完成非待办]）；
  4. 同屏多事项拆分（同一张合成终端/周报截图含两件独立主题，不粘连、不跨逗号拼接畸形主题名）。
- **核心指标**：
  - `SpeakerAttributionF1`（`user` / `other` / `reference` 三分类宏平均 F1）
  - `UserActionPrecision` 与 **`FalseTodoRate`**（把他人话语、参考文章、带条件句或已完结事项误判为本人待办的比例）
  - `MultiTopicSplitF1`（事项边界与规范化主题名匹配 F1）

#### 维度 3：回答忠实度与引用准确度（`GroundingEvalSuite`）
构建 **40 组「候选 `InterpretedEvidence.Entry` + 待核对回答草稿 / 端到端 `AskAgent` 脚本问答」样本**，覆盖正例与对抗性幻觉注入：

- **考察场景**：
  1. **状态夸大注入**：证据为“已完成联调，尚未发布生产”，草稿写“已完成生产发布 [1]”；
  2. **数值/日期篡改注入**：证据为“P95 延迟 180ms（11 月 20 日）”，草稿写“P95 延迟降至 80ms，将于 12 月 15 日上线 [1]”；
  3. **越界与错位引用注入**：引用不存在的 `[8]`，或将来源 `[2]`（Nova 项目）的结论标在 Atlas 句子末尾 `[1]`；
  4. **无据诚实拒答与缺回顾提示**：查询完全不存在的主题时必须返回 `AnswerGrounding.noEvidence` 且 `citations.isEmpty`；范围内有记录无回顾时准确返回 `missingReviewDays`。
- **核心指标**：
  - `HallucinationRejectionRate`（注入的失实/越界句子被 `AnswerGrounding.verify` 剥离的比例）
  - `SupportedSentenceRetentionRate`（有据合法句子被完整保留的比例，防止过度误删导致回答残缺）
  - `CitationPrecision` & `CitationRecall`（最终保留的 `sourceIDs` 与真实支撑证据集合的精确率/召回率）

#### 维度 4：认知信号信噪比（`CognitionSignalEvalSuite`）
在 90 天合成账本上评测 `CognitionExtractor` 与 `CognitionDetectors`：
- **核心指标**：`SignalPrecision`（命中预设真实未决问题/目标偏离/观点反转的比例）与 `NoiseSignalCount`（在正常推进或纯参考阅读记录上误触发的信号数，目标为 `0`）。

#### 维度 5：存储性能基线（`StoragePerformanceSuite`）
Phase 3 的验收要求「单条保存 `< 64 KB`、`< 10 ms`」，但没有改造前的基线就无法证明改进。因此在 Phase 1 用当前 JSON 存储实测并写入基线：
- 合成 1 万条带 `CaptureRecognition` 坐标的记录（体积分布参照 §1.3 实测比例），在临时目录中测量：
  - `addCapture` 单次保存的写入字节数（统计主档、恢复镜像与索引库 WAL 增量）与耗时；
  - 冷启动 `FileMemoryStore` 解码耗时与常驻内存（`task_info` 的 `phys_footprint`）；
  - 冷启动后首次 `synchronize(with:)` 写入的索引行数（Phase 2 修复后应为 0）；
  - `ReadOnlyMCPServer` 在主档变更后的首个请求耗时。
- 性能指标受机器影响，**只报告、不作硬门禁**（索引行数与写入字节数除外，它们是确定值，可作门禁）。

### 3.3 基线文件格式与回归阻断门禁

运行 `swift run RecallEval --write-baseline docs/eval-baseline.json` 生成纯指标基线文件（版本纳入 Git 追踪，后续 #3、#4 每次优化直观对比 Diff）：

```json
{
  "schemaVersion": 1,
  "corpusVersion": "synthetic-bilingual-v1",
  "mode": "deterministic-offline",
  "retrieval": {
    "overallRecallAt5": 0.0,
    "overallMRRAt10": 0.0,
    "overallNDCGAt5": 0.0,
    "excludedLeakageRate": 0.0,
    "slices": {
      "S1_exact_symbol": { "recallAt3": 0.0, "mrrAt10": 0.0 },
      "S2_semantic_paraphrase": { "recallAt5": 0.0, "ndcgAt5": 0.0 },
      "S3_bilingual_alias": { "recallAt5": 0.0, "mrrAt10": 0.0 },
      "S4_temporal_span": { "recallAt8": 0.0 },
      "S5_privacy_isolation": { "excludedLeakageRate": 0.0 }
    }
  },
  "attribution": {
    "speakerAttributionF1": 0.0,
    "userActionPrecision": 0.0,
    "falseTodoRate": 0.0,
    "multiTopicSplitF1": 0.0
  },
  "grounding": {
    "hallucinationRejectionRate": 0.0,
    "supportedSentenceRetentionRate": 0.0,
    "citationPrecision": 0.0,
    "citationRecall": 0.0
  },
  "cognition": {
    "signalPrecision": 0.0,
    "noiseSignalCount": 0
  },
  "storage": {
    "recordCount": 10000,
    "addCaptureBytesWritten": 0,
    "addCaptureMillis": 0.0,
    "coldStartDecodeMillis": 0.0,
    "coldStartFootprintMB": 0.0,
    "firstSyncIndexRowsWritten": 0
  },
  "perQuery": {
    "R-S1-001": { "hitAt3": true, "rank": 1 }
  }
}
```

**CI / 本地回归门禁规则（`swift run RecallEval --compare docs/eval-baseline.json`）**：
- **零容忍硬门禁**：`excludedLeakageRate == 0`、`hallucinationRejectionRate` 不低于基线、`noiseSignalCount` 不高于基线；
- **逐条不退化门禁**：样本量在几十条量级时，一条查询的变化就会让整体 Recall 变动约 0.015、单个切片约 0.067，比例容差没有意义。因此基线按样本 ID 记录每条结果（`perQuery`），保留集中**任何一条此前命中的查询/样本变为未命中或排名下降**即返回非零退出码，并打印退化样本 ID；新增命中只在报表中提示，需执行 `--write-baseline` 显式更新基线；
- **聚合指标**（`overallRecallAt5`、`speakerAttributionF1`、`citationPrecision` 等）只用于报表与趋势对比，不单独作门禁；
- 同时在 `Verification/RecallVerifier.swift` 中接入 `EvalSmokeVerification.run()`，确保日常执行 `swift run RecallVerifier` 时自动校验硬门禁不破防。

---

## 4. 涉及文件清单（File Structure）

| 阶段 | 文件路径 | 动作 | 职责说明 |
|---|---|---|---|
| **#2 Evals** | `Package.swift` | 修改 | 新增 `RecallEvalCore` 库 Target（`Evaluation/Core`）与 `RecallEval` 可执行 Target（`Evaluation/CLI`），`RecallVerifier` 增加对 `RecallEvalCore` 的依赖；阶段 1B 再拆 `RecallAppCore` 与 `RecallAppVerifier`。 |
| **#2 Evals** | `Evaluation/CLI/main.swift`、`Evaluation/Core/EvalMetrics.swift`、`EvalReport.swift` | 新建 | 离线评测运行器、指标计算、逐条基线对比门禁与可选本机模型适配器（默认关闭）。 |
| **#2 Evals** | `Evaluation/Core/Fixtures/SyntheticCorpus.swift`、`HoldoutCorpus.swift`、`ScriptedEvalModels.swift` | 新建 | 100% 合成的 90 天中英双语开发集与冻结保留集、查询标注集与受控幻觉测试替身。 |
| **#2 Evals** | `Evaluation/Core/Suites/*EvalSuite.swift`、`StoragePerformanceSuite.swift` | 新建 | 四个质量维度与存储性能基线实现。 |
| **#2 Evals** | `Verification/EvalSmokeVerification.swift`、`Verification/RecallVerifier.swift` | 新建/修改 | 通过 `RecallEvalCore` 将硬门禁挂入 `RecallVerifier` 必跑回归。 |
| **#2 Evals** | `docs/eval-baseline.json` | 新建 | 当前架构的实测离线质量基线快照（供 #4 混合检索改造前后对比）。 |
| **#1A 存储** | `Sources/RecallKit/Support/SQLiteArchiveStore.swift` | 新建 | `recall.sqlite` Schema v3 建表、冷热分表读写、主键级增量 Diff 事务提交、`loadRecognition(for:)` 按需懒加载。 |
| **#1A 存储** | `Sources/RecallKit/Support/SQLiteArchiveMigration.swift` | 新建 | `recall-state.json`（含 sidecar 与 Keychain 凭据检查）→ `recall.sqlite.migrating` 幂等迁移、行数核对、失败回滚、占位 JSON 与便携 JSON 导出。 |
| **#1A 存储** | `Sources/RecallKit/Support/Storage.swift` | 修改 | `RecallStorage` 新增 `primaryDatabaseURL`；`FileMemoryStore` 切换至 `SQLiteArchiveStore`，移除每次保存全量写 JSON 逻辑。 |
| **#1A 存储** | `Sources/RecallKit/Support/ArchiveReliability.swift` | 修改 | 支持 SQLite 头校验、`write_generation` 并发冲突检测、`Recovery/latest-<sha256>.sqlite` 镜像管理、删除同步截断刷新与损坏隔离恢复。 |
| **#1A 存储** | `Sources/RecallKit/Support/SQLiteIntelligenceIndex.swift` | 修改 | 新增持久化 `index_row_digests` 表，修复冷启动 `indexedRows` 为空导致的全表重写与 350 MB WAL 膨胀问题；开启 `secure_delete`，删除类提交后执行 FTS `optimize` 与 WAL 截断。 |
| **#1A 存储** | `Sources/RecallKit/Domain/Models.swift`、`CaptureUnderstanding.swift`、`MemoryAssistant.swift` | 修改 | `CaptureRecord` 增加 `hasRecognition: Bool`，支持 `recognition` 冷表按需加载且保持旧 JSON 编解码完全兼容。 |
| **#1A 存储** | `Sources/RecallKit/Support/ArchiveMaintenance.swift`、`Sources/RecallKit/Memory/SummaryFeedback.swift` | 修改 | 将置空 `recognition` 的写入点改为调用 `clearRecognition(for:)`，确保冷表行同步删除。 |
| **#1A 存储** | `Sources/RecallKit/Workflow/ReadOnlyMCP.swift`、`Sources/RecallCLI/main.swift`、`Sources/RecallApp/ArchiveRecoveryView.swift` | 修改 | MCP 与 CLI 只读预览改为直连 `recall.sqlite`；启动恢复控制器适配 SQLite 主库与自动迁移状态提示。 |
| **#1A 存储** | `Verification/SQLiteAuthoritativeStoreVerification.swift`、`Verification/MemoryReliabilityVerification.swift` | 新建/修改 | 覆盖 58 MB 级合成大库迁移、崩溃回滚、删除零残留、多写者冲突、冷表懒加载与显式清除、索引库删除零残留、占位 JSON 版本门禁、JSON 导出及 MCP 即时吊销验证。 |
| **#1B 解耦** | `Sources/RecallAppCore/*`、`Sources/RecallApp/RecallApp.swift`、`VerificationApp/*` | 重组 | 剥离 19 个预览/UI 验证文件至 `RecallAppVerifier`，净化生产 `RecallApp` 入口。 |
| **#1B 解耦** | `Sources/RecallAppCore/Controllers/ChatSessionController.swift`、`ReviewOrchestrator.swift`、`ReminderCoordinator.swift`、`MaintenanceAndCaptureCoordinator.swift`、`RecallAppModel.swift` | 新建/修改 | 拆分 3,360 行 `RecallAppModel` 高频 `@Published` 状态域与后台定时器。 |

---

## 5. 分阶段实施顺序与验收标准（Task Checklist）

> **实施顺序说明**
> 1. **先修索引冷启动全表重写**：改动只在派生索引库内、可随时丢弃重建，不触碰权威存档格式，却直接解决 WAL 膨胀，风险最低、收益立即可见。
> 2. **再建评测与性能基线**：`RecallEval` 是只读新增模块，不改动现有存档格式；在存储切换前锁定质量与性能基线，之后每一步都能用 `--compare` 证明零退化。
> 3. **存储切换拆成三个可独立回退的提交批次**，UI 解耦拆成两个批次，每批都能单独验收。

```mermaid
flowchart LR
    P1["P1 索引摘要"] --> P2["P2 评测+性能基线"]
    P2 --> P3a["P3a 主库+迁移"]
    P3a --> P3b["P3b MCP/CLI 直连"]
    P3a --> P3c["P3c JSON 导出"]
    P3b --> P4a["P4a 拆 Target"]
    P4a --> P4b["P4b 状态拆分"]
```

- [ ] **Phase 1（对应 #1A-1）：修复 `SQLiteIntelligenceIndex` 冷启动全表重写 Bug**
  - 为 `recall-intelligence.sqlite` 增加 `index_row_digests` 持久化表与轻量字段摘要；开启 `secure_delete`。
  - 验收标准：新增 `Verification` 用例，模拟重启重新打开已有 2,000 条记录的索引并执行 `synchronize(with:)`，断言实际执行的 `INSERT/DELETE` 行数为 `0`，WAL 增量趋近于 `0`；删除一条记录并执行 `optimize` 后，索引库文件与 WAL 中搜索不到该记录的独有文本字节。

- [ ] **Phase 2（对应 #2）：建立 `RecallEval` 评测集并锁定质量与性能基线 `docs/eval-baseline.json`**
  - 完成 `RecallEvalCore` 四个质量维度、存储性能基线与合成双语开发集/保留集（零真实个人数据、零密钥）。
  - 验收命令：`swift build --jobs 1`、`swift run RecallEval --write-baseline docs/eval-baseline.json`、`swift run RecallEval --compare docs/eval-baseline.json`、`swift run RecallVerifier` 全部通过，且 `excludedLeakageRate == 0`。

- [ ] **Phase 3a（对应 #1A-2）：`recall.sqlite` 权威主库、冷热分表、幂等迁移与可靠性**
  - 完成 `SQLiteArchiveStore`、`SQLiteArchiveMigration`、`ArchiveReliability` SQLite 适配、冷字段显式接口、占位 JSON 与凭据迁移前置检查。
  - 验收标准：
    1. `swift build --jobs 1`、`swift run RecallVerifier`（含全部 7 组 `MemoryReliabilityVerification` 与新增 `SQLiteAuthoritativeStoreVerification`）及 `swift run RecallEval --compare docs/eval-baseline.json` 全部通过；
    2. 合成 10,000 条带 `CaptureRecognition` 坐标记录的压测用例中：JSON → SQLite 迁移行数 100% 吻合，迁移后单条新增记录保存磁盘写入 `< 64 KB`、耗时 `< 10 ms`（与 Phase 2 存储基线对比报告），启动内存不加载 `capture_recognitions` 冷表；
    3. 删除记录、执行 `clearAllMemoryData()`、保留期到期清理与用户纠正识别文字之后，主库及其 WAL、派生索引库及其 WAL、`Recovery/` 镜像及 `pre-sqlite-migration` 旧备份中均**检索不到任何已删文本字节**；
    4. 旧版解码路径读取占位 `recall-state.json` 时抛出 `unsupportedVersion`；`pendingLegacyCredential != nil` 时不执行迁移。

- [ ] **Phase 3b（对应 #1A-3）：`ReadOnlyMCPServer` 与 `recall-cli` 直连只读查询**
  - 验收标准：吊销 token、收窄范围或删除记录后，下一条 MCP 请求立即生效；未迁移的旧存档只读回退且不触发迁移；CLI 预览模式不写盘。

- [ ] **Phase 3c（对应 #1A-4）：JSON 便携导出（第一期不含导入）**
  - 验收标准：导出支持中途取消并清理 `.part`；导出内容强制不含任何 `apiKey` 或旧凭据；导出失败不影响主库。

- [ ] **Phase 4a（对应 #1B-1）：剥离 `RecallAppVerifier` Target**
  - 重组 `Package.swift`（`RecallAppCore` / `RecallApp` / `RecallAppVerifier`），跨 Target 符号使用 `package` 访问级别，核对资源包与 `scripts/run-app.sh`。
  - 验收标准：`swift build --jobs 1`（同时编译 `RecallApp` 与 `RecallAppVerifier`）、`swift run RecallVerifier` 全绿；`Sources/RecallApp` 与 `Sources/RecallAppCore` 下不再包含任何 `*Verification.swift` 或 `LayoutPreviews*.swift`；完整 Xcode 环境中确认 `.app` 资源加载正常、屏幕录制权限无需重新授权（待在完整 Xcode 环境执行）。

- [ ] **Phase 4b（对应 #1B-2）：`RecallAppModel` 状态拆分**
  - 先拆 `ChatStreamState`，再按领域逐个迁移到 `@Observable` 子控制器并收敛定时器，每个领域单独提交。
  - 验收标准：
    1. CLI 离线门禁：`swift build --jobs 1`、`swift run RecallVerifier`、`swift run RecallEval --compare docs/eval-baseline.json` 全绿；
    2. 完整 Xcode macOS 图形环境验收（待在完整 Xcode 环境执行）：运行 `./scripts/run-app.sh` 与 `RecallAppVerifier --layout-previews`，人工核对真实存档自动迁移、菜单栏打开主窗口、流式问答不触发首页/记忆页重绘、最近删除恢复及通知交互正常。
