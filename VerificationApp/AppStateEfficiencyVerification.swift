import AppKit
import Foundation
import RecallAppCore
import RecallKit

extension RecallLayoutPreviews {
    private struct AppEfficiencyFailure: LocalizedError {
        let message: String
        var errorDescription: String? { "AppStateEfficiencyVerification: \(message)" }
    }

    @MainActor
    static func verifyAppStateEfficiency() async throws {
        var state = try await fixture()
        let now = Date(timeIntervalSince1970: 1_798_000_000)

        // Expand fixture with 45 weekly reports and 300 captures + background understandingJobs
        for i in 0..<300 {
            state.captures.append(CaptureRecord(
                eventTemplate: .workCheckpoint,
                createdAt: now.addingTimeInterval(Double(-i * 600)),
                sourceAppName: "Synthetic Editor",
                sourceBundleIdentifier: "com.synthetic.editor",
                windowTitle: "Atlas Editor \(i % 15)",
                contentHash: "app-eff-\(i)",
                ocrText: "[聊天·自己] Atlas 视图渲染缓存验证记录 \(i)。",
                textOrigin: .screenOCR
            ))
        }
        if let baseReport = state.weeklyReports.first {
            for w in 1..<45 {
                var copy = baseReport
                copy.id = UUID()
                copy.createdAt = now.addingTimeInterval(Double(-w * 86_400))
                copy.period = ReviewPeriod(
                    start: now.addingTimeInterval(Double(-(w + 7) * 86_400)),
                    end: now.addingTimeInterval(Double(-w * 86_400))
                )
                state.weeklyReports.append(copy)
            }
        }
        for i in 0..<20 {
            state.understandingJobs.append(CaptureUnderstandingJob(captureID: state.captures[i].id, now: now))
        }

        let model = try RecallAppModel(previewState: state)
        defer { try? FileManager.default.removeItem(at: model.storage.rootURL) }
        while model.isBuildingMatters {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Prime daily & weekly list/detail caches
        _ = model.dailyReviewsListSnapshot()
        let weeklyList = model.weeklyReviewsListSnapshot()
        guard let activeReport = weeklyList.byID.values.first(where: \.isReadable) else {
            throw AppEfficiencyFailure(message: "缺少可读的周期回顾样本")
        }

        // 1. Measure cold weeklyReportDetailSnapshot across 45 weekly reports (20 reports)
        let clock = ContinuousClock()
        let tDetail = clock.now
        let sampleReports = Array(state.weeklyReports.filter(\.isReadable).prefix(20))
        // Advance minuteBucket once to measure uncached computation of 20 distinct report details
        let detailNow = now.addingTimeInterval(120)
        for rep in sampleReports {
            _ = model.weeklyReportDetailSnapshot(for: rep, now: detailNow)
        }
        let detail20Ms = Double(tDetail.duration(to: clock.now).components.seconds) * 1_000.0
            + Double(tDetail.duration(to: clock.now).components.attoseconds) / 1e15

        // 2. Mutate ONLY background queue metadata (`understandingJobs` lease / state / attempts)
        //    and verify `todayInputsRevision` does NOT bump (preventing WeeklyBriefView Task.detached
        //    respawns and full Today/Daily/Weekly presentation cache invalidation every 30s).
        let revBefore = model.todayInputsRevision
        let timelineBuildsBefore = model.timelineWorkspace.indexBuildCount
        let chatBuildsBefore = model.chatSources.buildCount

        var backgroundMutated = model.state
        backgroundMutated.understandingJobs[0].state = .processing
        backgroundMutated.understandingJobs[0].lease = UUID()
        backgroundMutated.understandingJobs[0].attempts = 1
        backgroundMutated.understandingJobs[0].updatedAt = now.addingTimeInterval(5)
        model.state = backgroundMutated

        let revAfterJobLease = model.todayInputsRevision
        let timelineBuildsAfter = model.timelineWorkspace.indexBuildCount
        let chatBuildsAfter = model.chatSources.buildCount

        // 3. Mutate an actual user-visible capture and verify `todayInputsRevision` DOES bump!
        var visibleMutated = model.state
        visibleMutated.captures[0].correctedText = "用户明确更正后的正文，必须立即刷新所有视图缓存。"
        model.state = visibleMutated
        let revAfterCaptureEdit = model.todayInputsRevision

        _ = activeReport
        print(String(
            format: "APP-PERF-AUDIT: weeklyDetail(20/45)=%.1f ms | revDeltaOnBackgroundJob=%llu | revDeltaOnCaptureEdit=%llu",
            detail20Ms,
            revAfterJobLease &- revBefore,
            revAfterCaptureEdit &- revAfterJobLease
        ))

        if revAfterJobLease != revBefore {
            throw AppEfficiencyFailure(
                message: "后台 understandingJobs 租约更新错误递增了 todayInputsRevision (\(revBefore) -> \(revAfterJobLease))，会导致所有前台回顾缓存与 WeeklyBrief 异步任务每 30 秒失效重算"
            )
        }
        if timelineBuildsAfter != timelineBuildsBefore || chatBuildsAfter != chatBuildsBefore {
            throw AppEfficiencyFailure(message: "后台 understandingJobs 变化错误触发了时间线或问答来源重建")
        }
        if revAfterCaptureEdit == revAfterJobLease {
            throw AppEfficiencyFailure(message: "真实来源更正未递增 todayInputsRevision，缓存失效过宽修复破坏了实时性")
        }
        if detail20Ms >= 60.0 {
            throw AppEfficiencyFailure(message: "45 份周报下 20 次 weeklyReportDetailSnapshot 耗时过长：\(String(format: "%.1f", detail20Ms)) ms")
        }
    }
}
