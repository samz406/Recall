import Foundation
import RecallKit

@MainActor
extension RecallAppModel {
    func setCaptureUnderstandingEnabled(_ enabled: Bool) {
        if !enabled { captureUnderstandingTask?.cancel() }
        Task {
            do {
                var settings = state.understandingSettings; settings.enabled = enabled; settings.automatic = enabled
                try await store.updateCaptureUnderstandingSettings(settings)
                await refresh()
            } catch { recordError(error, source: "Understanding", message: "保存记录整理设置失败") }
        }
    }
    func queueCaptureUnderstanding(captureID: UUID? = nil, retryFailed: Bool = false) {
        Task {
            do {
                var count = 0
                if retryFailed {
                    for job in state.understandingJobs where job.state == .failed {
                        count += try await store.retryCaptureUnderstanding(job.captureID)
                    }
                } else if let captureID, state.understandingJobs.contains(where: { $0.captureID == captureID && [.failed, .retrying, .paused].contains($0.state) }) {
                    count = try await store.retryCaptureUnderstanding(captureID)
                } else {
                    let start = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
                    count = try await store.enqueueCaptureUnderstanding(since: start, captureID: captureID, force: captureID != nil)
                }
                noticeMessage = count > 0 ? "已加入 \(count) 条记录，将在后台逐段整理。" : "所选范围没有需要整理的新记录。"
                await refresh()
            } catch { noticeMessage = error.localizedDescription; recordError(error, source: "Understanding", message: "添加整理任务失败") }
        }
    }
    func removeCaptureUnderstanding(_ id: UUID) {
        Task {
            do { try await store.removeCaptureUnderstanding(id); await refresh(); noticeMessage = "已删除整理结果，原始记录仍保留。" }
            catch { recordError(error, source: "Understanding", message: "删除整理结果失败") }
        }
    }
    func startCaptureUnderstandingWorker() {
        if !maintenanceCoordinator.scheduler.isScheduled(.captureUnderstanding) {
            maintenanceCoordinator.scheduler.schedule(id: .captureUnderstanding, interval: 30, repeats: true) { [weak self] in
                self?.startCaptureUnderstandingWorker()
            }
        }
        // The daily review is the single understanding step. Per-record model calls run only when the
        // user turned them on, and never as a prerequisite of a topic, period review or long-term memory.
        // A question in progress goes first: this worker saves the whole archive after each page.
        guard captureUnderstandingTask == nil, !isThinking, !isGeneratingDailySummary, !isGeneratingWeeklyReview, topicReviewTask == nil,
              state.understandingSettings.enabled, state.understandingSettings.automatic == true else { return }
        let now = Date.now
        let hasReadyLocalJob = state.understandingJobs.contains { job in
            if job.isReviewPreparation == true { return false }
            if job.state == .queued { return true }
            if job.state == .retrying, (job.retryAt ?? .distantPast) <= now { return true }
            if job.state == .processing, now.timeIntervalSince(job.updatedAt) > 600 { return true }
            return false
        }
        captureUnderstandingTask = Task { [weak self] in
            guard let self else { return }
            defer { self.captureUnderstandingTask = nil }
            do {
                let currentRev = await self.store.currentArchiveRevision()
                if !hasReadyLocalJob, self.maintenanceCoordinator.lastIdleUnderstandingRevision == currentRev {
                    return
                }
                _ = try await store.enqueueCaptureUnderstanding()
                // Drain a small serial burst when new records arrive; keep backoff and
                // yield to explicit reviews between pages, without waiting 30s per page.
                for _ in 0..<3 {
                    guard !Task.isCancelled, !isThinking, !isGeneratingDailySummary, !isGeneratingWeeklyReview,
                          topicReviewTask == nil, state.understandingSettings.enabled else { return }
                    guard let job = try await store.claimCaptureUnderstanding() else {
                        let latest = await store.snapshot()
                        if latest.understandingJobs != self.state.understandingJobs {
                            self.state = latest
                        }
                        self.maintenanceCoordinator.lastIdleUnderstandingRevision = await self.store.currentArchiveRevision()
                        return
                    }
                    let snapshot = await store.snapshot()
                    self.state = snapshot
                    let config = snapshot.llmConfiguration
                    let taskID = beginTask("整理记录", target: "后台理解", phase: "正在整理新记录")
                    updateTask(taskID, phase: "正在整理新记录", detail: "第 \(job.nextPage + 1)/\(job.pageCount) 段")
                    let store = self.store
                    do {
                        let outcome = try await store.processCaptureUnderstandingPage(job,
                            responder: (try ModelResponderFactory.make(configuration: config)),
                            configuration: config, privacy: snapshot.privacy, onRepair: { issue in
                                await self.updateTask(taskID, phase: "正在修正记录理解", detail: issue.explanation + "；自动修正一次后重新核对。")
                            })
                        if case .subdivided = outcome {
                            finishTask(taskID, state: .succeeded, message: "已自动拆成更小段，将接续处理；原文和已完成进度保留")
                            self.state = await store.snapshot()
                            continue
                        }
                        finishTask(taskID, state: .succeeded, message: job.nextPage + 1 == job.pageCount ? "已保存核对结果" : "本段已保存，稍后继续下一段")
                        self.state = await store.snapshot()
                        self.rebuildMatterFiles()
                        self.discoverReminders(force: false, announce: false)
                    } catch {
                        let cancelled = ModelCallCancellation.isCancellation(error)
                        let changed = (error as? CaptureUnderstandingError).map {
                            if case .changed = $0 { return true }; return false
                        } == true
                        if cancelled { try await store.releaseCaptureUnderstanding(job) }
                        else { try await store.failCaptureUnderstanding(job, changed: changed, error: error) }
                        // Provider errors may contain request/response text. Log a safe category only.
                        if !cancelled { recordError(error,
                            source: "Understanding", message: changed ? "记录整理已暂停或输入已变化" : "记录整理未完成，原文保留；最多自动重试三次")
                        }
                        finishTask(taskID, state: cancelled ? .cancelled : .failed,
                            message: cancelled || changed ? "本次已停止，保留已完成的记录" : ReviewProcessingDiagnostics.reason(for: error) + "；将按重试策略继续")
                        self.state = await store.snapshot()
                        return
                    }
                }
            } catch {
                recordError(error, source: "Understanding", message: "后台整理任务保存失败，将稍后重试")
            }
        }
    }
}
