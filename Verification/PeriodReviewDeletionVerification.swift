import Foundation
import RecallKit

enum PeriodReviewDeletionVerification {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private static func expect(_ value: Bool, _ message: String) throws { if !value { throw Failure(errorDescription: message) } }
    static func run() async throws {
        try await scheduledRecovery()
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let source = try ManualMatterNote(title: "Atlas 合成验收归档", detail: "验收归档已完成，保留边界检查结果。", status: .completed,
            eventAt: now.addingTimeInterval(-3600), reviewCategory: .work).capture(recordedAt: now.addingTimeInterval(-3600))
        var sample = RecallState(captures: [source])
        let period = ReviewPeriod(start: now.addingTimeInterval(-86_400), end: now)
        let original = try await WeeklyReviewEngine().generate(in: sample, period: period, template: ReviewTemplate(kind: .work), now: now)
        var sameName = original; sameName.id = UUID()
        var stale = original; stale.id = UUID(); stale.invalidate(at: now)
        var plan = ReviewSchedule(template: original.template)
        plan.lastReportID = stale.id; plan.nextRunAt = now.addingTimeInterval(-60); plan.retryAfter = now.addingTimeInterval(-30); plan.failureCount = 2
        stale.scheduleID = plan.id
        sample.weeklyReports = [original, sameName, stale]; sample.reviewSchedules = [plan]
        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("period-review-delete-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sample).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let before = await store.snapshot()
        guard let deletion = try await store.deleteWeeklyReport(id: stale.id, now: now) else { throw Failure(errorDescription: "待更新回顾没有删除结果") }
        let deleted = await store.snapshot()
        try expect(Set(deleted.weeklyReports.map(\.id)) == [original.id, sameName.id], "删除无效回顾失败，或误删同名同期的另一份回顾")
        try expect(deleted.captures == before.captures && deleted.dailySummaries == before.dailySummaries, "删除回顾删除了原始记录或每日回顾")
        try expect(deletion.weeklyReports?.map(\.id) == [stale.id] && deletion.expiresAt > now, "回顾未进入可恢复的最近删除")
        try expect(deleted.reviewSchedules[0].lastReportID == nil && deleted.reviewSchedules[0].retryAfter == nil && deleted.reviewSchedules[0].nextRunAt! > now,
            "删除后旧计划仍准备立即重建这份回顾")
        let work = WeeklyReviewWork.next(in: deleted, at: now, modelAvailable: true)
        if case .some = work { throw Failure(errorDescription: "删除后立即生成了同一期回顾") }
        let repeated = try await store.deleteWeeklyReport(id: stale.id, now: now)
        try expect(repeated == nil, "重复删除又生成了删除记录")
        try await store.organizeMemory(force: true, now: now)
        let reopened = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        let persisted = await reopened.snapshot()
        try expect(!persisted.weeklyReports.contains { $0.id == stale.id }, "重新整理或重启恢复了已删除回顾")
        _ = try await store.restoreRecentlyDeleted(id: deletion.id, now: now.addingTimeInterval(1))
        try expect(await store.snapshot().weeklyReports.contains { $0.id == stale.id }, "七天内无法显式恢复回顾")

        // A late result may not put the exact deleted ID back into the live list.
        _ = try await store.deleteWeeklyReport(id: original.id, now: now.addingTimeInterval(2))
        do {
            _ = try await store.commitWeeklyReport(original, now: now.addingTimeInterval(3))
            throw Failure(errorDescription: "后台晚到的保存恢复了已删除回顾")
        } catch WeeklyReviewError.changedSources {}
        var regenerated = original
        regenerated.id = UUID()
        do {
            _ = try await store.commitWeeklyReportMeasured(regenerated, requiringExistingReport: original.id, now: now.addingTimeInterval(3))
            throw Failure(errorDescription: "历史批量更新使用新 ID 恢复了已删除的回顾")
        } catch WeeklyReviewError.changedSources {}
        let safe = await store.snapshot()
        let lockURL = storage.rootURL.appendingPathComponent("archive.lock")
        if FileManager.default.fileExists(atPath: lockURL.path) { try FileManager.default.removeItem(at: lockURL) }
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
        do { _ = try await store.deleteWeeklyReport(id: sameName.id); throw Failure(errorDescription: "删除写入失败却返回成功") }
        catch is Failure { throw Failure(errorDescription: "删除写入失败却返回成功") } catch {}
        let failed = await store.snapshot()
        try expect(failed.weeklyReports == safe.weeklyReports && failed.recentlyDeletedMemories.count == safe.recentlyDeletedMemories.count,
            "删除失败没有恢复列表与最近删除")
        try FileManager.default.removeItem(at: lockURL)
        _ = try await store.deleteWeeklyReport(id: sameName.id)
        print("PASS: period-review deletion removes the exact stale/duplicate record, preserves sources, survives maintenance/reopen, supports restore, blocks late saves and rolls back write failures")
    }

    private static func scheduledRecovery() async throws {
        var plan = ReviewSchedule(template: ReviewTemplate(kind: .personal))
        plan.timeZoneIdentifier = "Asia/Shanghai"
        plan.weekday = 6; plan.hour = 22; plan.minute = 40
        let trigger = plan.calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 22, minute: 40))!
        let now = trigger.addingTimeInterval(14 * 3600)
        let source = CaptureRecord(eventTemplate: .workCheckpoint, createdAt: trigger.addingTimeInterval(-3600),
            sourceAppName: "合成记录", sourceBundleIdentifier: "test.week", windowTitle: "合成验收",
            contentHash: UUID().uuidString, ocrText: "已完成合成验收并归档。", textOrigin: .screenOCR)
        var day = DailySummary(day: source.createdAt, content: "合成回顾", sourceCaptureIDs: [source.id], todos: [], generationKind: .cloud)
        day.day = plan.calendar.startOfDay(for: source.createdAt)
        day.items = [DailySummaryItem(section: .progress, title: "合成验收", detail: source.ocrText, evidenceIDs: [source.id])]
        var sample = RecallState(captures: [source], dailySummaries: [day], privacy: PrivacySettings(cloudUseEnabled: true))
        var item = PeriodReviewPresentationVerification.item(.progress, "合成验收")
        item.excerpts[0].sourceIDs = [source.id]; item.excerpts[0].date = source.createdAt
        var report = PeriodReviewPresentationVerification.report(plan.template, items: [item], period: plan.period(at: trigger), createdAt: trigger)
        report.sourceVersions[source.id] = WeeklyReviewEngine.sourceVersion(id: source.id, state: sample)
        report.scheduleID = plan.id; report.scheduledFor = trigger
        plan.lastReportID = report.id; plan.nextRunAt = plan.nextTrigger(after: trigger)
        var stale = report
        stale.invalidate(at: trigger.addingTimeInterval(180))
        sample.weeklyReports = [stale]; sample.reviewSchedules = [plan]
        func work(_ state: RecallState) -> WeeklyReviewWork? {
            WeeklyReviewWork.next(in: state, at: now, modelAvailable: true)
        }
        guard case .recover(let target, _) = work(sample), target.id == stale.id, target.scheduledFor == trigger else {
            throw Failure(errorDescription: "周五失效的定时回顾在周六未按原截止时间补做")
        }
        guard case .generate(_, let next) = WeeklyReviewWork.next(in: sample, at: plan.nextRunAt!, modelAvailable: true),
              next == plan.nextRunAt else { throw Failure(errorDescription: "补做旧回顾阻塞了下一期") }
        try expect(WeeklyReviewWork.next(in: sample, at: now, modelAvailable: false) == nil, "无模型仍排队补做")
        var blocked = sample; blocked.privacy.cloudUseEnabled = false
        try expect(work(blocked) == nil, "关闭云端后仍补做")
        blocked = sample; blocked.reviewSchedules[0].isEnabled = false
        try expect(work(blocked) == nil, "暂停后仍补做")
        blocked = sample; blocked.dailySummaries = []
        try expect(work(blocked) == nil, "补做时重建已删除的每日回顾")
        blocked = sample; blocked.weeklyReports[0].scheduleID = nil
        try expect(work(blocked) == nil, "自动覆盖了手动回顾")
        var edited = report; edited.editedMarkdown = "合成编辑"; edited.invalidate(at: now)
        blocked = sample; blocked.weeklyReports = [edited]
        try expect(work(blocked) == nil, "自动覆盖了编辑版")
        var newer = report; newer.id = UUID(); newer.createdAt = now; newer.scheduleID = nil
        blocked = sample; blocked.weeklyReports.append(newer)
        try expect(work(blocked) == nil, "已有新版仍补做旧版")

        let storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("weekly-recovery-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: storage.rootURL) }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sample).write(to: storage.stateURL)
        let store = try FileMemoryStore(storage: storage, deferMaintenance: true, credentials: InMemoryCredentialStore())
        try await store.deferReviewSchedule(plan, noEvidence: false, now: now, recoveringID: stale.id)
        let delayed = await store.snapshot()
        let retry = now.addingTimeInterval(120)
        try expect(delayed.reviewSchedules[0].retryAfter == retry && work(delayed) == nil, "补做失败没有退避")
        report.id = UUID(); report.updatedAt = retry
        let saved = try await store.commitWeeklyReport(report, replacing: stale.id, schedule: delayed.reviewSchedules[0], now: retry)
        var result = await store.snapshot()
        try expect(saved.id == stale.id && saved.isReadable && result.weeklyReports.count == 1 &&
            result.reviewSchedules == [plan], "补做新增了版本或改变了正常计划")
        result.weeklyReports[0].invalidate(at: retry)
        try expect(WeeklyReviewWork.next(in: result, at: retry, modelAvailable: true) == nil, "同一期陷入反复补做")
    }
}
