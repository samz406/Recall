import Foundation
import RecallKit

/// 主题身份：别名映射到规范键，换个叫法仍是同一件事。
enum TopicRegistryVerification {
    private struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func run() async throws {
        try aliasesMapToCanonicalKey()
        try await renamedTopicStaysOneTopic()
        try identitySurvivesRenameAndMerge()
        try await migrationIsIdempotent()
        try await savedReviewRegistersTopic()
        try lifecycleFollowsEvidenceAndUserMark()
        try await deletingTopicKeepsRecords()
        try await projectGrouping()
        try await batchProjectGrouping()
        try await renameShelveAndAutoWake()
        try await promotionGateDemotesEphemeralBrowsingAndAutoPromotes()
        print("PASS: 11 topic registry scenarios (alias mapping, renamed topic stays one, stable identity, idempotent migration, review sync, lifecycle, deletion keeps records, project grouping, rename/shelve/auto-wake, promotion gate)")
    }

    private static func aliasesMapToCanonicalKey() throws {
        let key = DailyKnowledgeEngine.topicKey
        let aliases = [key("一键发版上线"): key("一键发版功能")]
        try expect(DailyKnowledgeEngine.canonicalKey("一键发版上线", aliases: aliases) == key("一键发版功能"), "别名应映射到规范键")
        try expect(DailyKnowledgeEngine.canonicalKey("一键发版功能", aliases: aliases) == key("一键发版功能"), "规范名自身不变")
        let loop = [key("甲"): key("乙"), key("乙"): key("甲")]
        try expect(!DailyKnowledgeEngine.canonicalKey("甲", aliases: loop).isEmpty, "别名成环时不能死循环")
    }

    /// 两天用不同叫法记录同一件事：没有别名时是两个主题，写入别名后合成一个，来源取并集。
    private static func renamedTopicStaysOneTopic() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-alias-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let calendar = Calendar(identifier: .gregorian)
        let day1 = calendar.date(byAdding: .day, value: -2, to: .now)!
        let day2 = calendar.date(byAdding: .day, value: -1, to: .now)!
        let first = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-alias", contentHash: UUID().uuidString, ocrText: "合成：一键发版功能第一步", textOrigin: .userInput)
        let second = CaptureRecord(eventTemplate: .manualMoment, createdAt: day2, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-alias", contentHash: UUID().uuidString, ocrText: "合成：一键发版上线发布", textOrigin: .userInput)
        try await store.addCapture(first)
        try await store.addCapture(second)
        try await store.upsertDailySummary(summary(day: day1, topic: "一键发版功能", source: first, title: "完成发版脚本"))
        try await store.upsertDailySummary(summary(day: day2, topic: "一键发版上线", source: second, title: "发版页面上线"))

        let before = await store.snapshot()
        let separate = MatterMemoryEngine().files(in: before)
        try expect(separate.count == 2, "没有别名时不同叫法是两个主题")

        try await store.saveTopicAliases([DailyKnowledgeEngine.topicKey("一键发版上线"): DailyKnowledgeEngine.topicKey("一键发版功能")])
        let after = await store.snapshot()
        let merged = MatterMemoryEngine().files(in: after)
        try expect(merged.count == 1, "写入别名后应合为一个主题")
        try expect(merged.first?.events.count == 2, "合并后的主题应保留两天的事件")
        try expect(Set(merged.first?.evidenceIDs ?? []) == [first.id, second.id], "合并后的来源应为两天的并集")
        try expect(merged.first?.title == "一键发版上线", "显示名应取最新一天的叫法")
    }

    /// 改名、合并、删除都作用在稳定 UUID 上；旧 ID 通过迁移表仍能解析。
    private static func identitySurvivesRenameAndMerge() throws {
        var registry = TopicRegistry()
        let first = registry.resolveOrCreate(name: "一键发版功能", at: .now)
        registry.rename(id: first.id, to: "一键发版上线")
        try expect(registry.topic(forName: "一键发版功能")?.id == first.id, "旧名应解析到同一主题")
        try expect(registry.topic(forName: "一键发版上线")?.id == first.id, "新名也应解析到同一主题")
        try expect(registry.topics.count == 1, "改名不应新建主题")

        let second = registry.resolveOrCreate(name: "聊天多段回复合并", at: .now)
        registry.merge(second.id, into: first.id)
        try expect(registry.topics.count == 1, "合并后应只剩一个主题")
        try expect(registry.topic(forName: "聊天多段回复合并")?.id == first.id, "被合并的名字应成为别名")

        var legacy = TopicRegistry(topics: registry.topics, legacyAliases: ["topic:oldkey": first.id])
        try expect(legacy.canonicalID("topic:oldkey") == "topic:" + first.id.uuidString, "旧 ID 应归一为稳定 ID")

        legacy.remove(id: first.id)
        try expect(legacy.topics.isEmpty && legacy.topic(forName: "一键发版功能") == nil, "删除主题应连带删除别名")
        try expect(legacy.legacyAliases.isEmpty, "删除主题应清理指向它的旧 ID 映射")
    }

    /// 启动迁移：旧存档（没有登记表）在打开时补齐，重复打开得到同一组 UUID。
    private static func migrationIsIdempotent() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-migrate-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-migrate", contentHash: UUID().uuidString, ocrText: "合成：迁移夹具", textOrigin: .userInput)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(RecallState(captures: [source],
            dailySummaries: [summary(day: .now, topic: "迁移主题", source: source, title: "迁移夹具条目")])).write(to: storage.stateURL)
        let first = try verificationStore(storage: storage)
        let once = await first.snapshot().topicRegistry
        try expect(once.topics.count == 1 && once.topics.first?.title == "迁移主题", "启动时没有迁移旧主题")
        try expect(once.legacyAliases["topic:" + DailyKnowledgeEngine.topicKey("迁移主题")] == once.topics.first?.id, "应记录旧主题 ID 映射")
        let second = try verificationStore(storage: storage)
        let twice = await second.snapshot().topicRegistry
        try expect(twice.topics.map(\.id) == once.topics.map(\.id), "迁移不是幂等的")
    }

    /// 每日回顾保存后，主题进入登记表；同名第二天只刷新最近活动时间，不新建。
    private static func savedReviewRegistersTopic() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-sync-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let day1 = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let day2 = Date.now
        let first = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-sync", contentHash: UUID().uuidString, ocrText: "合成：发版第一步", textOrigin: .userInput)
        let second = CaptureRecord(eventTemplate: .manualMoment, createdAt: day2, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-sync", contentHash: UUID().uuidString, ocrText: "合成：发版第二步", textOrigin: .userInput)
        try await store.addCapture(first)
        try await store.addCapture(second)
        try await store.upsertDailySummary(summary(day: day1, topic: "发版流水线", source: first, title: "开始搭流水线"))
        let afterFirst = await store.snapshot().topicRegistry
        try expect(afterFirst.topics.count == 1 && afterFirst.topics.first?.title == "发版流水线", "保存回顾后主题应进入登记表")
        let registeredID = afterFirst.topics.first?.id
        try await store.upsertDailySummary(summary(day: day2, topic: "发版流水线", source: second, title: "流水线跑通"))
        let afterSecond = await store.snapshot().topicRegistry
        try expect(afterSecond.topics.count == 1 && afterSecond.topics.first?.id == registeredID, "同名第二天不应新建主题")
        try expect(afterSecond.topics.first?.lastEventAt.map { Calendar.current.isDate($0, inSameDayAs: day2) } == true, "最近活动时间没有刷新")
    }

    /// 状态推断：完成事件算完成；无更新不自动搁置；用户手动标记优先。
    private static func lifecycleFollowsEvidenceAndUserMark() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        func file(daysAgo: Int, status: WorkEpisodeStatus) -> MatterFile {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            let event = MatterEvent(id: UUID(), title: "t", detail: "d", recordedAt: day, eventAt: day,
                                    status: status, evidenceIDs: [UUID()], nextAction: nil)
            return MatterFile(id: "topic:x", title: "x", events: [event])
        }
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 2, status: .progressed), topic: nil, now: now, calendar: calendar) == .active, "近期未完成应为进行中")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 13, status: .progressed), topic: nil, now: now, calendar: calendar) == .active, "不足 14 天仍应保持进行中")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 14, status: .progressed), topic: nil, now: now, calendar: calendar) == .active, "满 14 天无新记录仍保留跟进状态")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 30, status: .progressed), topic: nil, now: now, calendar: calendar) == .active, "超过 14 天没有动静不能推断为主动搁置")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 2, status: .completed), topic: nil, now: now, calendar: calendar) == .done, "最近事件完成应为已完成")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 2, status: .explored), topic: nil, now: now, calendar: calendar) == .dormant, "仅有 explored 观察记录的主题不应占用进行中")
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 23, status: .explored), topic: nil, now: now, calendar: calendar) == .dormant, "旧 explored 记录不应永久卡在进行中")
        let completedThenExplored = MatterFile(
            id: "topic:done-then-view",
            title: "已完成再回看",
            events: [
                MatterEvent(id: UUID(), title: "已完成再回看", detail: "已验收", recordedAt: calendar.date(byAdding: .day, value: -3, to: now)!, status: .completed, evidenceIDs: [UUID()]),
                MatterEvent(id: UUID(), title: "已完成再回看", detail: "再次查看旧页面", recordedAt: calendar.date(byAdding: .day, value: -1, to: now)!, status: .explored, evidenceIDs: [UUID()])
            ]
        )
        try expect(TopicRegistry.lifecycle(for: completedThenExplored, topic: nil, now: now, calendar: calendar) == .done, "完成后再出现 explored 观察不应重新拉回进行中")
        var topic = Topic(title: "x")
        topic.manualLifecycle = .done
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 1, status: .progressed), topic: topic, now: now, calendar: calendar) == .done, "用户手动标记应优先")
        topic.manualLifecycle = nil
        try expect(TopicRegistry.lifecycle(for: file(daysAgo: 1, status: .progressed), topic: topic, now: now, calendar: calendar) == .active, "清除手动标记后应回到推断")
    }

    /// 删除主题清理登记表、小结与完成标记，但不动原始记录。
    private static func deletingTopicKeepsRecords() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-delete-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.topic-delete", contentHash: UUID().uuidString, ocrText: "合成：删除夹具", textOrigin: .userInput)
        try await store.addCapture(source)
        try await store.upsertDailySummary(summary(day: .now, topic: "待删主题", source: source, title: "待删条目"))
        let before = await store.snapshot()
        guard let topic = before.topicRegistry.topics.first else { throw Failure(message: "应已登记主题") }
        let fileID = "topic:" + topic.id.uuidString
        try await store.saveMatterCorrection(MatterCorrection(evidenceIDs: [source.id], kind: .completed, text: "待删主题", topicID: fileID))
        try await store.deleteTopic(id: fileID)
        let after = await store.snapshot()
        try expect(after.topicRegistry.topics.isEmpty, "删除后登记表不应残留该主题")
        try expect(after.topicRegistry.legacyAliases.isEmpty, "删除后不应残留旧 ID 映射")
        try expect(!after.matterCorrections.contains { $0.topicID == fileID }, "删除后不应残留完成标记")
        try expect(after.captures.contains { $0.id == source.id }, "删除主题不应删除原始记录")
    }

    /// 项目只是两级分组：只能挂到项目上，删除项目时子主题回到顶层。
    private static func projectGrouping() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-project-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: .now, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.project", contentHash: UUID().uuidString, ocrText: "合成：项目夹具", textOrigin: .userInput)
        try await store.addCapture(source)
        try await store.upsertDailySummary(summary(day: .now, topic: "发版流水线", source: source, title: "项目夹具条目"))
        guard let project = try await store.createProject(title: "Recall 发布") else { throw Failure(message: "应创建项目") }
        var registry = await store.snapshot().topicRegistry
        guard let topic = registry.topics.first(where: { !$0.isProject }) else { throw Failure(message: "应已有主题") }

        // 不能挂到普通主题上（只允许两级）。
        try expect(!registry.setParent(topic.id, of: topic.id), "不允许自指")
        try expect(!registry.setParent(registry.topics.first?.id, of: topic.id) || registry.topics.first?.isProject == true, "普通主题不能作为父级")
        try expect(registry.setParent(project.id, of: topic.id), "应能挂到项目下")

        try await store.setTopicParent(topicID: "topic:" + topic.id.uuidString, parentID: "topic:" + project.id.uuidString)
        registry = await store.snapshot().topicRegistry
        try expect(registry.topic(id: topic.id)?.parentID == project.id, "所属项目没有写入")
        let grouped = TopicListPresentation.groupedByProject(
            [MatterFile(id: "topic:" + topic.id.uuidString, title: topic.title,
                        events: [MatterEvent(id: UUID(), title: topic.title, detail: "d", recordedAt: .now,
                                             status: .progressed, evidenceIDs: [source.id], nextAction: nil)])],
            registry: registry)
        try expect(grouped.count == 1 && grouped.first?.project?.id == project.id, "应按项目分组")

        try await store.deleteProject(id: "topic:" + project.id.uuidString)
        registry = await store.snapshot().topicRegistry
        try expect(registry.topic(id: project.id) == nil, "项目应被删除")
        try expect(registry.topic(id: topic.id)?.parentID == nil, "删除项目后子主题应回到顶层")
        try expect(registry.topic(id: topic.id) != nil, "删除项目不应删除主题")
    }

    private static func batchProjectGrouping() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recall-group-batch-" + UUID().uuidString)
        let storage = try RecallStorage(rootURL: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try verificationStore(storage: storage, deferMaintenance: true)
        let titles = ["合成导览", "合成路线", "合成票务", "合成布展", "合成灯光", "合成展品"]
        let now = Date.now
        for title in titles {
            _ = try await store.addManualMatter(ManualMatterNote(title: title, detail: "合成进展 " + title,
                status: .progressed, eventAt: now), now: now)
        }
        let before = await store.snapshot()
        let files = MatterMemoryEngine().files(in: before)
        let selected = files.filter { titles.prefix(5).contains($0.title) }
        guard selected.count == 5, let first = selected.first, let other = files.first(where: { $0.title == titles.last }) else {
            throw Failure(message: "批量分组夹具缺少主题")
        }
        let ids = selected.map(\.id)
        let session = try await store.startNewConversation(topicID: first.id)
        func disk() throws -> SQLiteArchiveLoadResult {
            try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: true).loadState()
        }

        let initial = try disk()
        let batch = try await store.organizeProject(.named("合成展览"), topicIDs: ids + [first.id])
        guard let project = batch.project else { throw Failure(message: "缺少批量创建的项目") }
        let saved = try disk()
        try expect(saved.writeGeneration == initial.writeGeneration + 1, "建项目并归入五个主题应只提交一次")
        try expect(saved.captureRevision == initial.captureRevision && saved.state.captures == initial.state.captures,
                   "归入项目不能重写或更改原始记录")
        let registry = saved.state.topicRegistry
        try expect(selected.allSatisfy { registry.resolvedTopic(for: $0)?.parentID == project.id },
                   "全部勾选主题须在同一事务中归入项目")
        try expect(registry.resolvedTopic(for: other)?.parentID == nil, "未勾选的主题应原样保留")
        let oldID = first.id
        let active = await store.activeConversationState()
        try expect(active.sessionID == session && active.topicID == registry.canonicalID(oldID), "归入后原会话应指向稳定主题")

        let parent = "topic:" + project.id.uuidString
        _ = try await store.organizeProject(.existing(parent), topicIDs: ids)
        let noop = try disk()
        try expect(noop.writeGeneration == saved.writeGeneration, "重复归入不应产生写入")
        do {
            _ = try await store.organizeProject(.named("不得残留"), topicIDs: [first.id, "topic:" + UUID().uuidString])
            throw Failure(message: "过期选择应整批拒绝")
        } catch WeeklyReviewError.changedSources {}
        let failed = try disk()
        let current = await store.snapshot()
        try expect(failed.writeGeneration == saved.writeGeneration && current.topicRegistry == batch.state.topicRegistry,
                   "失败不能留下空项目、部分归入或内存状态变化")

        _ = try await store.organizeProject(.ungrouped, topicIDs: ids)
        let removed = try disk()
        try expect(removed.writeGeneration == saved.writeGeneration + 1 && removed.state.topicRegistry.children(of: project.id).isEmpty,
                   "整批移出应只提交一次")
        _ = try await store.organizeProject(.existing(parent), topicIDs: ids)
        let assigned = try disk()
        try expect(assigned.writeGeneration == removed.writeGeneration + 1 && assigned.state.topicRegistry.children(of: project.id).count == 5,
                   "归入已有项目应只提交一次")
        let reopened = try verificationStore(storage: storage, deferMaintenance: true)
        let restored = await reopened.activeConversationState()
        try expect(restored.sessionID == session && restored.topicID == registry.canonicalID(oldID), "重启后会话归属须保持一致")
    }

    /// 主题重命名、手动搁置（移出今天接着干）与后续新进展自动唤醒，以及手动记录主题直接归入项目。
    private static func renameShelveAndAutoWake() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-shelve-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!

        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: yesterday, sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.shelve", contentHash: UUID().uuidString, ocrText: "合成：帮助入口改造 PR 已合入", textOrigin: .userInput)
        try await store.addCapture(source)
        try await store.upsertDailySummary(summary(day: yesterday, topic: "帮助入口移除", source: source, title: "帮助入口改造已合入但未发版"))

        var state = await store.snapshot()
        var files = MatterMemoryEngine().files(in: state)
        guard let file = files.first else { throw Failure(message: "未生成初始主题") }
        let initialResume = LocalBriefing.resume(in: state, matters: files)
        try expect(initialResume.contains { $0.kind == .openMatter && $0.topicTitle == "帮助入口移除" && $0.status == .progressed }, "接着干应携带主题名与结构化状态")

        // 重命名后显示名立即更新，旧名保留为别名。
        let renamed = try await store.renameTopic(id: file.id, fallbackTitle: file.title, to: "帮助中心入口清理")
        try expect(renamed, "重命名主题应成功")
        state = await store.snapshot()
        files = MatterMemoryEngine().files(in: state)
        try expect(files.first?.title == "帮助中心入口清理", "重命名后主题列表显示名应立即变为新名称")
        try expect(state.topicRegistry.topic(forName: "帮助入口移除")?.title == "帮助中心入口清理", "旧名应能通过别名解析到新名称")

        // 先放一放（搁置）：不伪造完成更正，立即移出今天接着干，并进入已搁置分组。
        guard var displayed = files.first else { throw Failure(message: "缺少详情页主题") }
        let observedEventDate = yesterday.addingTimeInterval(6 * 3600)
        displayed.events[displayed.events.count - 1].eventAt = observedEventDate
        let saved = try await store.setTopicLifecycle(id: file.id, fallbackTitle: "帮助中心入口清理", lifecycle: .dormant,
                                                       observedEventDate: observedEventDate)
        try expect(saved, "先放下应保存成功")
        state = await store.snapshot()
        try expect(TopicListPresentation.lifecycle(for: displayed, registry: state.topicRegistry) == .dormant,
                   "详情页已显示的进展不能立刻唤醒刚放下的主题")
        files = MatterMemoryEngine().files(in: state)
        try expect(state.matterCorrections.isEmpty, "先放一放不应伪造已完成更正")
        try expect(!LocalBriefing.resume(in: state, matters: files).contains { $0.kind == .openMatter }, "搁置后的主题不应继续出现在今天接着干")
        let split = TopicListPresentation.sections(files, registry: state.topicRegistry)
        try expect(split.dormant.count == 1 && split.active.isEmpty, "搁置后的主题应进入已搁置分组")

        // 新一天出现未完新进展时，自动唤醒回到进行中与今天接着干。
        let newerSource = CaptureRecord(eventTemplate: .manualMoment, createdAt: today.addingTimeInterval(3600), sourceAppName: "合成验证",
            sourceBundleIdentifier: "example.shelve", contentHash: UUID().uuidString, ocrText: "合成：开始灰度验证帮助中心入口清理", textOrigin: .userInput)
        try await store.addCapture(newerSource)
        try await store.upsertDailySummary(summary(day: today, topic: "帮助入口移除", source: newerSource, title: "开始灰度验证帮助中心入口清理"))
        state = await store.snapshot()
        files = MatterMemoryEngine().files(in: state)
        try expect(TopicListPresentation.sections(files, registry: state.topicRegistry).active.count == 1, "新一天的新进展应自动唤醒已搁置主题")
        try expect(LocalBriefing.resume(in: state, matters: files).contains { $0.kind == .openMatter && $0.topicTitle == "帮助中心入口清理" }, "唤醒后仍应保持用户重命名后的主题名")

        // 尚未经过每日回顾迁移的手动记录主题也应支持直接归入项目分组。
        let firstNoteAt = Date.now.addingTimeInterval(-60)
        _ = try await store.addManualMatter(ManualMatterNote(title: "未迁移手动事项", detail: "合成手动进展", status: .progressed, eventAt: firstNoteAt), now: firstNoteAt)
        guard let project = try await store.createProject(title: "合成迭代项目") else { throw Failure(message: "创建项目失败") }
        state = await store.snapshot()
        files = MatterMemoryEngine().files(in: state)
        guard let manualFile = files.first(where: { $0.title == "未迁移手动事项" }) else { throw Failure(message: "缺少手动记录主题") }
        try await store.setTopicParent(topicID: manualFile.id, parentID: "topic:" + project.id.uuidString)
        state = await store.snapshot()
        files = MatterMemoryEngine().files(in: state)
        let grouped = TopicListPresentation.groupedByProject(files, registry: state.topicRegistry)
        try expect(grouped.contains { $0.project?.id == project.id && $0.files.contains { $0.title == "未迁移手动事项" } }, "手动记录主题未能归入项目分组")

        // 先放下的主题在补记「做完了」后应直接转入已做完，不再滞留于已搁置。
        try await store.setTopicLifecycle(id: manualFile.id, fallbackTitle: "未迁移手动事项", lifecycle: .dormant)
        let doneNoteAt = Date.now
        _ = try await store.addManualMatter(ManualMatterNote(title: "未迁移手动事项", detail: "全部验证通过并结项", status: .completed, eventAt: doneNoteAt), now: doneNoteAt)
        state = await store.snapshot()
        files = MatterMemoryEngine().files(in: state)
        let afterDoneSections = TopicListPresentation.sections(files, registry: state.topicRegistry)
        try expect(afterDoneSections.done.contains { $0.title == "未迁移手动事项" } && !afterDoneSections.dormant.contains { $0.title == "未迁移手动事项" },
                   "已搁置主题记下做完了结果后应进入已做完分组")
    }

    /// 主题晋升门（方案 A）：单日路过式浏览、纯 explored 观察与容器型元活动下沉到「资料与线索」，
    /// 不污染主列表与登记表；同一浏览话题跨天再次出现时自动晋升回主列表；实质工作始终保留。
    private static func promotionGateDemotesEphemeralBrowsingAndAutoPromotes() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-topic-gate-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let calendar = Calendar.current
        let day1 = calendar.date(byAdding: .day, value: -3, to: .now)!
        let day2 = calendar.date(byAdding: .day, value: -1, to: .now)!

        let browsingShot = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "Browser",
            sourceBundleIdentifier: "example.browser", contentHash: UUID().uuidString, ocrText: "合成：浏览商城户外鞋服搜索结果，未见下单或购买记录", textOrigin: .screenOCR)
        let trialShot = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "Browser",
            sourceBundleIdentifier: "example.browser", contentHash: UUID().uuidString, ocrText: "合成：在演示站试用小游戏生成页面", textOrigin: .screenOCR)
        let metaShot = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "Notes",
            sourceBundleIdentifier: "example.notes", contentHash: UUID().uuidString, ocrText: "合成：笔记软件记录当天工作与学习条目", textOrigin: .screenOCR)
        let realWorkShot = CaptureRecord(eventTemplate: .manualMoment, createdAt: day1, sourceAppName: "IDE",
            sourceBundleIdentifier: "example.ide", contentHash: UUID().uuidString, ocrText: "合成：提交 PR #214 移除引擎选择器并验证构建通过", textOrigin: .screenOCR)
        for shot in [browsingShot, trialShot, metaShot, realWorkShot] { try await store.addCapture(shot) }

        var firstSummary = DailySummary(day: day1, content: "合成首日回顾",
            sourceCaptureIDs: [browsingShot.id, trialShot.id, metaShot.id, realWorkShot.id],
            todos: [], generationKind: .cloud, items: [
                DailySummaryItem(section: .progress, title: "提交引擎选择器清理 PR #214", detail: "已提交 PR #214 并通过本地构建",
                    evidenceIDs: [realWorkShot.id],
                    knowledge: DailyItemKnowledge(topic: "引擎创建流程改造", kind: .matter, status: "inProgress", ownedByUser: true, quotes: [realWorkShot.ocrText]))
            ])
        firstSummary.ledger = [
            DailyMatterLedgerEntry(topic: "引擎创建流程改造", kind: .matter, status: "inProgress", section: "progress",
                title: "提交引擎选择器清理 PR #214", detail: "已提交 PR #214 并通过本地构建", ownedByUser: true,
                quotes: [DailyLedgerQuote(text: realWorkShot.ocrText, sourceIDs: [realWorkShot.id], speaker: "user")],
                evidenceIDs: [realWorkShot.id], occurredAt: day1),
            DailyMatterLedgerEntry(topic: "户外装备浏览", kind: .matter, status: "unknown", section: "progress",
                title: "查看商城户外装备", detail: "浏览了商城户外鞋服搜索结果，未见下单或购买记录", ownedByUser: true,
                quotes: [DailyLedgerQuote(text: browsingShot.ocrText, sourceIDs: [browsingShot.id], speaker: "user")],
                evidenceIDs: [browsingShot.id], occurredAt: day1),
            DailyMatterLedgerEntry(topic: "演示站小游戏试用", kind: .matter, status: "inProgress", section: "progress",
                title: "在演示站试用小游戏生成", detail: "在演示站试用小游戏生成页面", ownedByUser: true,
                quotes: [DailyLedgerQuote(text: trialShot.ocrText, sourceIDs: [trialShot.id], speaker: "user")],
                evidenceIDs: [trialShot.id], occurredAt: day1),
            DailyMatterLedgerEntry(topic: "当日工作学习记录", kind: .matter, status: "inProgress", section: "progress",
                title: "笔记记录当天工作与学习条目", detail: "在笔记软件记录当天工作与学习条目", ownedByUser: true,
                quotes: [DailyLedgerQuote(text: metaShot.ocrText, sourceIDs: [metaShot.id], speaker: "user")],
                evidenceIDs: [metaShot.id], occurredAt: day1)
        ]
        try await store.upsertDailySummary(firstSummary)

        let afterDay1 = await store.snapshot()
        let day1Topics = Set(MatterMemoryEngine().files(in: afterDay1).map(\.title))
        let day1Refs = Set(DailyKnowledgeEngine().referenceFiles(in: afterDay1).map(\.title))
        try expect(day1Topics == ["引擎创建流程改造"], "首日只有实质推进事项应进入主主题列表，实际：\(day1Topics)")
        try expect(day1Refs.isSuperset(of: ["户外装备浏览", "演示站小游戏试用", "当日工作学习记录"]),
                   "被降级的单日浏览、试玩与容器记录应下沉到资料与线索，实际：\(day1Refs)")
        try expect(afterDay1.topicRegistry.topics.map(\.title) == ["引擎创建流程改造"],
                   "未通过晋升门的噪音不应写入主题登记表")
        try expect(DirectDailyReviewEngine.cleanTopic("当日工作学习记录") == nil,
                   "cleanTopic 应直接拦截容器型元活动名称")
        try expect(DirectDailyReviewEngine.cleanTopic("每周阅读笔记") == "每周阅读笔记",
                   "cleanTopic 不应误伤真实的周期阅读主题")

        // 第二天再次浏览「户外装备浏览」→ 跨日印证后自动晋升回主主题列表并写入登记表。
        let secondBrowsingShot = CaptureRecord(eventTemplate: .manualMoment, createdAt: day2, sourceAppName: "Browser",
            sourceBundleIdentifier: "example.browser", contentHash: UUID().uuidString, ocrText: "合成：再次对比两款户外跑鞋尺码与评价", textOrigin: .screenOCR)
        try await store.addCapture(secondBrowsingShot)
        var secondSummary = DailySummary(day: day2, content: "合成次日回顾",
            sourceCaptureIDs: [secondBrowsingShot.id], todos: [], generationKind: .cloud, items: [])
        secondSummary.ledger = [
            DailyMatterLedgerEntry(topic: "户外装备浏览", kind: .matter, status: "unknown", section: "progress",
                title: "对比户外跑鞋尺码与评价", detail: "再次查看户外装备页面并对比两款跑鞋尺码", ownedByUser: true,
                quotes: [DailyLedgerQuote(text: secondBrowsingShot.ocrText, sourceIDs: [secondBrowsingShot.id], speaker: "user")],
                evidenceIDs: [secondBrowsingShot.id], occurredAt: day2)
        ]
        try await store.upsertDailySummary(secondSummary)

        let afterDay2 = await store.snapshot()
        let day2Topics = Set(MatterMemoryEngine().files(in: afterDay2).map(\.title))
        try expect(day2Topics.contains("户外装备浏览"), "跨天再次出现的事项应自动晋升回主主题列表")
        try expect(afterDay2.topicRegistry.topic(forName: "户外装备浏览") != nil, "跨日自动晋升后应同步写入主题登记表")
        let sections = TopicListPresentation.sections(MatterMemoryEngine().files(in: afterDay2), registry: afterDay2.topicRegistry)
        try expect(sections.dormant.contains { $0.title == "户外装备浏览" } && !sections.active.contains { $0.title == "户外装备浏览" },
                   "仅包含 explored 观察事件的跨日主题应归入已搁置，不占用进行中")
    }

    private static func summary(day: Date, topic: String, source: CaptureRecord, title: String) -> DailySummary {
        let knowledge = DailyItemKnowledge(topic: topic, kind: .matter, status: "progressed", ownedByUser: true, quotes: [source.ocrText])
        let item = DailySummaryItem(id: UUID(), section: .progress, title: title, detail: title, evidenceIDs: [source.id], knowledge: knowledge)
        return DailySummary(day: day, content: title, sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud, items: [item])
    }
}
