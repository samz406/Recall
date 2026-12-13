import Foundation
import RecallKit

enum TopicDossierVerification {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(errorDescription: message) }
    }

    static func run() async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let now = Date.now.addingTimeInterval(-60)
        let earlier = now.addingTimeInterval(-12 * 86400)
        let title = "Atlas 清单导出接口"
        let first = try await store.addManualMatter(ManualMatterNote(title: title, detail: "决定采用分页，因为整批读取占用内存。已写文档。",
            status: .progressed, eventAt: earlier), now: earlier)
        let second = try await store.addManualMatter(ManualMatterNote(title: title, detail: "分页已完成，PR #431 已合并。",
            status: .completed, eventAt: earlier.addingTimeInterval(300)), now: earlier.addingTimeInterval(300))
        _ = try await store.addManualMatter(ManualMatterNote(title: "Atlas 清单导出格式", detail: "检查格式",
            status: .progressed, eventAt: now), now: now)
        let engine = MatterMemoryEngine()
        let state = await store.snapshot()
        let files = engine.files(in: state)
        guard let file = files.first(where: { $0.title == title }), let other = files.first(where: { $0.title != title }) else {
            throw Failure(errorDescription: "合成主题缺失")
        }
        let dossier = TopicDossier(file, state: state)
        try check(dossier.decisions.count == 1 && dossier.decisions[0].decisionSentence?.contains("因为") == true, "决定或依据缺失")
        try check(dossier.materials.contains { $0.title == "PR #431" } && dossier.materials.allSatisfy { $0.url == nil }, "无链接时只允许回查来源")
        try check(dossier.kind == .engineering && dossier.milestones.count == 2 && dossier.items.count == 2, "事项或阶段丢失")
        try check(dossier.retrospective != nil && state.topicRegistry.lesson(for: file) == nil, "复盘不应自动存为经验")
        try check(TopicMatch.feature("Atlas 接口优化", "Atlas 代码同步") == nil, "仅项目名相同不能推荐")
        try check(TopicMatch.conflict("Atlas 清单导出接口", "Nova 清单导出格式"), "产品冲突应被识别")
        try check(TopicText.excerpt("完整一句。后续很长很长很长", limit: 9) == "完整一句。", "不能在句中生硬截断")
        var uncertain = file.latest
        uncertain.status = .pending
        uncertain.detail = "没有改动完成的明确记录"
        try check(uncertain.topicStage == "未确认", "没有回执不能判定没做")
        uncertain.detail = "已提交，待验收"
        try check(uncertain.topicStage == "待验收", "验收与实现应分开")
        var blocked = file.events[0]
        blocked.detail = "PR #987 缺少权限"
        blocked.status = .blocked
        let independent = MatterFile(id: file.id, title: title, events: [blocked, file.latest])
        try check(TopicListPresentation.lifecycle(for: independent) == .active, "另一个编号的事项完成不能关闭整个主题")
        var delivered = blocked
        delivered.detail = "PR #987 已上线"
        delivered.status = .completed
        let resolved = MatterFile(id: file.id, title: title, events: [blocked, delivered, file.latest])
        try check(TopicListPresentation.lifecycle(for: resolved) == .done, "新状态必须覆盖相同编号的旧阻塞")
        try await store.editTopics(.pin(other.id, true))
        try await store.editTopics(.kind(other.id, .study))
        try await store.editTopics(.dismiss("cluster-test"))
        try await store.editTopics(.lesson(file, "先做分页试验"))
        try await store.setExperienceHints(enabled: true)
        let restored = try verificationStore(storage: storage)
        let saved = await restored.snapshot()
        try check(saved.topicRegistry.pinned(other.id) && saved.topicRegistry.kind(for: other) == .study && saved.topicRegistry.dismissed("cluster-test"), "本地偏好重启后丢失")
        let fresh = engine.files(in: saved)
        let links = TopicMatch.links(for: other, files: fresh, state: saved)
        let hint = TopicMatch.recommended(for: other, links: links, state: saved, excluding: [])
        try check(hint?.past.detail == "先做分页试验" && hint?.currentID == other.id, "只推荐当前主题相关的已确认经验")
        try check(TopicMatch.recommended(for: file, links: links, state: saved, excluding: []) == nil, "已完成不推荐自身")
        try await restored.editTopics(.move(file, [first.id], "Atlas 读取方案", false))
        let moved = await restored.snapshot()
        let split = engine.files(in: moved)
        guard let target = split.first(where: { $0.title == "Atlas 读取方案" }) else { throw Failure(errorDescription: "拆分失败") }
        try check(target.evidenceIDs == [first.id] && split.first(where: { $0.title == title })?.evidenceIDs == [second.id], "移动不得改写其他记录")
        try check(moved.captures.map(\.id) == saved.captures.map(\.id) && moved.captures.map(\.ocrText) == saved.captures.map(\.ocrText) && moved.topicRegistry.wasMoved(target.latest), "原文必须保留，纠正应可撤销")
        try await restored.editTopics(.undoMoves(target.events))
        let undone = await restored.snapshot()
        try check(engine.files(in: undone).first(where: { $0.title == title })?.events.count == 2, "撤销应恢复原归属")
        _ = try await restored.deleteCapture(id: first.id)
        let removed = await restored.snapshot()
        try check(removed.topicRegistry.lesson(for: file) == nil, "删除原始来源后经验必须撤回")
        try await verifySharedCapture(now)
        print("PASS: topic dossier, stage, decisions, materials, suggestions, saved lessons, routing, undo and deletion")
    }

    private static func verifySharedCapture(_ now: Date) async throws {
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let store = try verificationStore(storage: storage)
        let source = CaptureRecord(eventTemplate: .manualMoment, createdAt: now, contentHash: UUID().uuidString, ocrText: "合成记录")
        try await store.addCapture(source)
        let name = "Atlas 库存明细"
        func row(_ topic: String, _ title: String) -> DailySummaryItem {
            let k = DailyItemKnowledge(topic: topic, kind: .matter, status: "progressed", ownedByUser: true, quotes: ["合成记录"])
            return DailySummaryItem(id: UUID(), section: .progress, title: title, detail: title, evidenceIDs: [source.id], knowledge: k)
        }
        let rows = [row(name, "Atlas 清单导出开始开发"), row(name, "Atlas 库存字段已调整"),
                    row(name, "Nova 图片加载已修复"), row("Atlas 仓库同步", "Atlas 仓库同步成功")]
        try await store.upsertDailySummary(DailySummary(day: now, content: "合成记录", sourceCaptureIDs: [source.id],
                                                      todos: [], generationKind: .cloud, items: rows))
        let engine = MatterMemoryEngine()
        let files = engine.files(in: await store.snapshot())
        guard let file = files.first(where: { $0.title == name }), let event = file.events.first(where: { $0.headline == rows[0].title }) else {
            throw Failure(errorDescription: "合成日报归属错误")
        }
        try check(file.events.count == 2 && files.contains(where: { $0.title.hasPrefix("Nova") }) && !files.contains(where: { $0.title.contains("仓库同步") }), "跨产品或低价值记录误入主题")
        try await store.editTopics(.move(file, [event.id], "Atlas 清单导出", true))
        let result = engine.files(in: await store.snapshot())
        try check(result.first(where: { $0.title == name })?.latest.headline == rows[1].title &&
                  result.first(where: { $0.title == "Atlas 清单导出" })?.events.count == 1, "共享来源应按事件移动")
    }
}
