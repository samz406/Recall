import Foundation
import RecallKit

struct TodayUndoNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        case items([LocalBriefing.ResumeItem])
        case hint(LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?)
    }
    let id = UUID()
    let label: String
    let kind: Kind
}

package struct TopicActionUndo: Identifiable, Equatable {
    package let id = UUID()
    package let label: String
    package let topicID: String
    package let fallbackTitle: String?
    package let correctionID: UUID?
    package let previousLifecycle: Topic.Lifecycle?
    package var restoredCorrections: [MatterCorrection] = []
}

@MainActor
package extension RecallAppModel {
    func renameTopic(_ file: MatterFile, to newTitle: String) async -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...80).contains(trimmed.count) else {
            noticeMessage = RecallLocalization.both("主题名称需为 2–80 字。", "Topic name must be 2–80 characters.")
            return false
        }
        do {
            guard try await store.renameTopic(id: file.id, fallbackTitle: file.title, to: trimmed) else {
                noticeMessage = RecallLocalization.both("已存在同名主题，如需合入请使用“合并主题”。", "A topic with that name already exists. Use Merge topics instead.")
                return false
            }
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            noticeMessage = RecallLocalization.both("已重命名为“\(trimmed)”，原名称保留为别名。", "Renamed to “\(trimmed)”. Previous name kept as alias.")
            return true
        } catch {
            recordError(error, source: "Memory", message: "重命名主题失败")
            noticeMessage = RecallLocalization.both("未能保存新名称，请重试。", "Could not rename topic. Please retry.")
            return false
        }
    }

    @discardableResult
    func setTopicLifecycle(id: String, fallbackTitle: String?, lifecycle: Topic.Lifecycle?) async -> Bool {
        let previous = state.topicRegistry.resolvedTopic(id: id, fallbackTitle: fallbackTitle)?.manualLifecycle
        let observedEventDate: Date?
        if lifecycle == .dormant {
            let lookup = matterFileLookupTable()
            observedEventDate = (lookup[id] ?? lookup[state.canonicalTopicID(id)])?.latest.date
        } else {
            observedEventDate = nil
        }
        do {
            guard try await store.setTopicLifecycle(id: id, fallbackTitle: fallbackTitle, lifecycle: lifecycle,
                                                    observedEventDate: observedEventDate) else {
                noticeMessage = RecallLocalization.both("找不到这件事，请刷新后重试。", "Topic unavailable. Refresh and try again.")
                return false
            }
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            let name = fallbackTitle ?? matterFiles.first(where: { state.canonicalTopicID($0.id) == state.canonicalTopicID(id) })?.title ?? ""
            if lifecycle == .dormant {
                topicActionUndo = TopicActionUndo(
                    label: RecallLocalization.both("已先放下：\(name)", "Paused for today: \(name)"),
                    topicID: id,
                    fallbackTitle: fallbackTitle,
                    correctionID: nil,
                    previousLifecycle: previous
                )
                noticeMessage = RecallLocalization.both("今天已先放下，可在“记忆 → 已搁置”随时恢复。", "Paused for today. Resume anytime under Memory → Shelved.")
            } else if lifecycle == .active || lifecycle == nil {
                topicActionUndo = TopicActionUndo(
                    label: RecallLocalization.both("已恢复跟进：\(name)", "Resumed: \(name)"),
                    topicID: id,
                    fallbackTitle: fallbackTitle,
                    correctionID: nil,
                    previousLifecycle: previous
                )
                noticeMessage = RecallLocalization.both("已恢复到推进中。", "Resumed to in progress.")
            }
            return true
        } catch {
            recordError(error, source: "Memory", message: "更新主题状态失败")
            noticeMessage = RecallLocalization.both("未能更新状态，请重试。", "Could not update topic status. Please retry.")
            return false
        }
    }

    @discardableResult
    func reopenTopic(_ file: MatterFile) async -> Bool {
        let canonical = state.canonicalTopicID(file.id)
        let previousLifecycle = state.topicRegistry.resolvedTopic(for: file)?.manualLifecycle
        let completionCorrections = state.matterCorrections.filter {
            $0.isTopicCompletion && state.canonicalTopicID($0.topicID ?? "") == canonical
        }
        do {
            for correction in completionCorrections {
                try await store.removeMatterCorrection(id: correction.id)
            }
            try await store.setTopicLifecycle(id: file.id, fallbackTitle: file.title, lifecycle: .active)
            state = await store.snapshot()
            rebuildMatterFiles()
            topicActionUndo = TopicActionUndo(
                label: RecallLocalization.both("已恢复跟进：\(file.title)", "Resumed: \(file.title)"),
                topicID: file.id,
                fallbackTitle: file.title,
                correctionID: nil,
                previousLifecycle: previousLifecycle,
                restoredCorrections: completionCorrections
            )
            noticeMessage = RecallLocalization.both("已恢复跟进。", "Resumed.")
            return true
        } catch {
            recordError(error, source: "Memory", message: "恢复主题跟进失败")
            noticeMessage = RecallLocalization.both("未能恢复跟进，请重试。", "Could not reopen topic. Please retry.")
            return false
        }
    }

    func undoTopicAction() {
        guard let undo = topicActionUndo else { return }
        topicActionUndo = nil
        Task {
            do {
                if !undo.restoredCorrections.isEmpty {
                    try await store.setTopicLifecycle(id: undo.topicID, fallbackTitle: undo.fallbackTitle, lifecycle: undo.previousLifecycle)
                    for correction in undo.restoredCorrections {
                        try await store.saveMatterCorrection(correction)
                    }
                    state = await store.snapshot()
                    applyTopicOverlayInPlace()
                } else if let correctionID = undo.correctionID {
                    try await store.removeMatterCorrection(id: correctionID)
                    if undo.previousLifecycle != nil {
                        try await store.setTopicLifecycle(id: undo.topicID, fallbackTitle: undo.fallbackTitle, lifecycle: undo.previousLifecycle)
                    }
                    state = await store.snapshot()
                    rebuildMatterFiles()
                } else {
                    try await store.setTopicLifecycle(id: undo.topicID, fallbackTitle: undo.fallbackTitle, lifecycle: undo.previousLifecycle)
                    state = await store.snapshot()
                    applyTopicOverlayInPlace()
                }
                noticeMessage = RecallLocalization.both("已撤销刚才的操作。", "Action undone.")
            } catch {
                recordError(error, source: "Memory", message: "撤销主题操作失败")
            }
        }
    }

    func resolveMatterFile(for item: LocalBriefing.ResumeItem) -> MatterFile? {
        let lookup = matterFileLookupTable()
        if let topicID = item.topicID {
            if let hit = lookup[topicID] ?? lookup[state.canonicalTopicID(topicID)] {
                return hit
            }
        }
        if let title = item.topicTitle, !title.isEmpty {
            let key = "title:" + DailyKnowledgeEngine.topicKey(title)
            if let hit = lookup[key] {
                return hit
            }
        }
        return nil
    }

    @discardableResult
    func completeResumeItem(_ item: LocalBriefing.ResumeItem) async -> Bool {
        if item.kind == .dueReminder, let id = item.reminderID,
           let reminder = state.reminders.first(where: { $0.id == id }) {
            completeReminder(reminder)
            return true
        }
        return await changeToday(item, .finished)
    }

    @discardableResult
    func shelveResumeItem(_ item: LocalBriefing.ResumeItem) async -> Bool {
        await changeToday(item, .tomorrow)
    }

    @discardableResult
    func changeToday(_ item: LocalBriefing.ResumeItem, _ choice: TodayChoice) async -> Bool {
        do {
            try await store.updateToday(item, choice: choice)
            state = await store.snapshot()
            return true
        } catch {
            recordError(error, source: "Today", message: "保存概览选择失败")
            noticeMessage = RecallLocalization.both("未能保存这次选择，请刷新后重试。", "Could not save. Refresh and try again.")
            return false
        }
    }

    /// Finishing one item stays reversible from a bottom bar; the underlying records are untouched.
    @discardableResult
    func finishTodayItem(_ item: LocalBriefing.ResumeItem) async -> Bool {
        guard await completeResumeItem(item) else { return false }
        if item.kind == .openMatter || item.kind == .waitingOnOthers {
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已标记「\(item.compactTitle)」完成", "Marked “\(item.compactTitle)” done"),
                kind: .items([item]))
        }
        return true
    }

    @discardableResult
    func dismissTodayChecks(_ items: [LocalBriefing.ResumeItem]) async -> Bool {
        do {
            let count = try await store.dismissTodayChecks(items)
            state = await store.snapshot()
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已收起 \(count) 件待核对事项", "Dismissed \(count) items to check"),
                kind: .items(items))
            return true
        } catch {
            recordError(error, source: "Today", message: "批量收起待核对失败")
            noticeMessage = RecallLocalization.both("未能保存这次选择，请刷新后重试。", "Could not save. Refresh and try again.")
            return false
        }
    }

    @discardableResult
    func dismissTodayHint(_ hint: LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?) async -> Bool {
        do {
            try await store.dismissTodayHint(hint, focus: focus)
            state = await store.snapshot()
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已收起这条历史想法提示", "Hid this earlier-thought hint"),
                kind: .hint(hint, focus: focus))
            return true
        } catch {
            recordError(error, source: "Today", message: "收起概览提示失败")
            noticeMessage = RecallLocalization.both("未能保存这次选择，请刷新后重试。", "Could not save. Refresh and try again.")
            return false
        }
    }

    func undoTodayAction() {
        guard let undo = todayUndo else { return }
        todayUndo = nil
        Task {
            do {
                switch undo.kind {
                case .items(let items): try await store.restoreTodayChecks(items)
                case .hint(let hint, let focus): try await store.restoreTodayHint(hint, focus: focus)
                }
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Today", message: "撤销概览操作失败")
                noticeMessage = RecallLocalization.both("未能撤销，请在「已处理与暂放」中恢复。", "Could not undo. Restore it from Handled or paused.")
            }
        }
    }

    /// 打开围绕指定主题的会话；传入 `question` 时直接发送用户自己的问题，不传则只切入该主题已有会话而不强制自动发话。
    func openTopicConversation(_ topicID: String, question: String? = nil, fallbackEvidenceIDs: [UUID] = []) {
        let file = matterFiles.first { state.canonicalTopicID($0.id) == state.canonicalTopicID(topicID) || $0.id == topicID }
        let evidence = Set(file?.evidenceIDs ?? fallbackEvidenceIDs)
        let resolvedID = file?.id ?? topicID
        let scope = MemoryQueryScope(topicID: resolvedID, topicEvidenceIDs: evidence.isEmpty ? nil : evidence)
        openAskRequested = true
        if let trimmed = question?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            chatScope = scope
            ask(trimmed)
        } else {
            setChatScope(scope)
        }
    }

    func openTopicInWorkspace(_ topicID: String) {
        topicToOpen = nil
        selectedWorkspaceTopicID = topicID
        openMattersSectionRequested = true
    }
    @discardableResult
    func beginTask(_ kind: String, target: String, phase: String, reviewDay: Date? = nil,
                   weeklyVersionKey: String? = nil,
                   replacingDailyReviewID: UUID? = nil, retry: (() -> Void)? = nil) -> UUID {
        var task = RecallTaskStatus(kind: kind, target: target, phase: phase, reviewDay: reviewDay)
        task.weeklyVersionKey = weeklyVersionKey
        task.replacingDailyReviewID = replacingDailyReviewID
        tasks.removeAll { !$0.isRunning && Date.now.timeIntervalSince($0.startedAt) > 86_400 }
        if let reviewDay {
            tasks.removeAll { previous in
                !previous.isRunning && previous.kind == kind
                    && previous.reviewDay.map { Calendar.current.isDate($0, inSameDayAs: reviewDay) } == true
            }
        }
        if let weeklyVersionKey {
            tasks.removeAll { previous in
                !previous.isRunning && previous.kind == kind && previous.weeklyVersionKey == weeklyVersionKey
            }
        }
        if tasks.count >= 20, let index = tasks.lastIndex(where: { !$0.isRunning }) { tasks.remove(at: index) }
        tasks.insert(task, at: 0)
        taskRetryActions = taskRetryActions.filter { id, _ in tasks.contains { $0.id == id } }
        taskRetryActions[task.id] = retry
        return task.id
    }
    func updateTask(_ id: UUID, phase: String, detail: String? = nil) {
        guard let i = tasks.firstIndex(where: { $0.id == id && $0.isRunning }) else { return }
        tasks[i].updateProgress(phase: phase, detail: detail)
    }
    func requestTaskCancellation(_ id: UUID) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        return tasks[index].requestCancellation()
    }
    func updateReviewTask(_ id: UUID, progress: ReviewGenerationProgress) {
        updateTask(id, phase: progress.title, detail: progress.detail)
    }
    func canRetryTask(_ task: RecallTaskStatus) -> Bool {
        guard !task.isRunning, taskRetryActions[task.id] != nil else { return false }
        if let day = task.reviewDay { return state.dailyReview(on: day)?.id == task.replacingDailyReviewID }
        return true
    }
    func retryTask(_ id: UUID) {
        guard !isGeneratingDailySummary, !isGeneratingWeeklyReview, topicReviewTask == nil,
              let task = tasks.first(where: { $0.id == id }), canRetryTask(task),
              let retry = taskRetryActions.removeValue(forKey: id) else { return }
        retry()
    }
    func finishTask(_ id: UUID, state: RecallTaskState, message: String, destination: MemorySearchDestination? = nil, detail: String? = nil) {
        guard let i = tasks.firstIndex(where: { $0.id == id && $0.isRunning }) else { return }
        tasks[i].state = state; tasks[i].phase = message; tasks[i].destination = destination
        tasks[i].detail = detail
        if state == .succeeded || state == .partial { taskRetryActions[id] = nil }
        recordReviewMetric(tasks[i])
    }

    /// Outcome and duration of every daily and period review, for the reliability card in Settings.
    private func recordReviewMetric(_ task: RecallTaskStatus) {
        guard !isPreview else { return }
        let kind: ReviewAttemptMetric.Kind
        switch task.kind { case "每日回顾": kind = .daily; case "周期回顾": kind = .period; default: return }
        let outcome: ReviewAttemptMetric.Outcome
        switch task.state {
        case .succeeded: outcome = .succeeded
        case .partial: outcome = .partial
        case .cancelled: outcome = .cancelled
        case .failed: outcome = .failed
        case .running, .cancelling: return
        }
        let metric = ReviewAttemptMetric(kind: kind, outcome: outcome, milliseconds: Int(Date.now.timeIntervalSince(task.startedAt) * 1000))
        Task {
            do { try await store.recordReviewAttempt(metric); state.reviewAttemptMetrics = await store.snapshot().reviewAttemptMetrics }
            catch { recordError(error, source: "ReviewMetrics", message: "记录回顾统计失败") }
        }
    }
    func mergeTopics(title: String, members: Set<String>) async -> Bool {
        guard !isMergingTopics, members.count >= 2, members.isSubset(of: Set(matterFiles.map(\.id))) else { return false }
        isMergingTopics = true
        defer { isMergingTopics = false }
        let group = MemoryTopicGroup(title: title, memberIDs: Array(members))
        do {
            let saved = try await store.saveTopicGroup(group)
            state = saved.state
            applyTopicMergeInPlace(saved.file, replacing: members)
            archiveBackupPending = saved.backupPending
            scheduleIdleRecoveryMirrorRefresh()
            noticeMessage = RecallLocalization.both("已合并为「\(saved.file.title)」。", "Merged into “\(saved.file.title)”.")
            rebuildMatterFiles()
            return true
        } catch {
            recordError(error, source: "Memory", message: "合并主题失败")
            return false
        }
    }
    func undoTopicMerge(_ id: String) {
        Task {
            do { try await store.undoTopicGroup(id); await refresh() }
            catch { recordError(error, source: "Memory", message: "撤销合并失败") }
        }
    }

    /// 将「资料与线索」里的某条记录手动提升为正式跟进主题（不改写原始截图/回顾，随时可删除或搁置）。
    @discardableResult
    func promoteReferenceToTopic(_ claim: MemoryClaim) async -> Bool {
        let rawTitle = claim.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = String(rawTitle.prefix(80))
        guard !title.isEmpty else { return false }
        let titleKey = DailyKnowledgeEngine.topicKey(title)
        let candidateID = "topic:" + titleKey
        do {
            try await store.setTopicLifecycle(id: candidateID, fallbackTitle: title, lifecycle: .active)
            try await store.organizeMemory(force: true)
            state = await store.snapshot()
            rebuildMatterFiles()
            if let promoted = matterFiles.first(where: {
                DailyKnowledgeEngine.topicKey($0.title) == titleKey
                    || state.canonicalTopicID($0.id) == state.canonicalTopicID(candidateID)
            }) {
                openTopicInWorkspace(promoted.id)
                noticeMessage = RecallLocalization.both("已转为跟进主题：\(promoted.title)", "Promoted to topic: \(promoted.title)")
                return true
            }
            // Originally a pure `kind == .reference` item (no daily `matter` row): create a deletable manual note to track it.
            let paddedTitle = title.count >= 3 ? title : title + " 跟进"
            let detail = claim.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? paddedTitle : claim.content
            let note = ManualMatterNote(title: paddedTitle, detail: String(detail.prefix(4000)), status: .progressed, eventAt: .now)
            guard note.isValid, await saveManualMatter(note) else { return false }
            if let created = matterFiles.first(where: { DailyKnowledgeEngine.topicKey($0.title) == DailyKnowledgeEngine.topicKey(note.title) }) {
                openTopicInWorkspace(created.id)
            }
            return true
        } catch {
            recordError(error, source: "Memory", message: "转为跟进主题失败")
            noticeMessage = RecallLocalization.both("未能转为主题，请重试。", "Could not promote to topic. Please retry.")
            return false
        }
    }
    func relatedReminders(for file: MatterFile) -> [ReminderCandidate] {
        let evidence = Set(file.evidenceIDs)
        guard !evidence.isEmpty else { return [] }
        let eligibleStatuses: Set<ReminderStatus> = [.scheduled, .snoozed, .proposed]
        return state.reminders
            .filter { eligibleStatuses.contains($0.status) && !Set($0.sourceCaptureIDs).isDisjoint(with: evidence) }
            .sorted { lhs, rhs in
                let lhsActive = lhs.status != .proposed
                let rhsActive = rhs.status != .proposed
                if lhsActive != rhsActive { return lhsActive }
                return (ReminderTimeline.effectiveDueAt(lhs) ?? lhs.createdAt) < (ReminderTimeline.effectiveDueAt(rhs) ?? rhs.createdAt)
            }
    }

    func reminder(for title: String, sourceIDs: [UUID], candidateID: UUID? = nil) -> ReminderCandidate? {
        let key = title.filter { $0.isLetter || $0.isNumber }.lowercased()
        return state.reminders.first {
            $0.id == candidateID || ($0.title.filter { $0.isLetter || $0.isNumber }.lowercased() == key
                && !Set($0.sourceCaptureIDs).isDisjoint(with: sourceIDs))
        }
    }
    func prepareReminder(title: String, detail: String, sourceIDs: [UUID], candidateID: UUID? = nil) {
        let live = Set(state.captures.map(\.id))
        guard !sourceIDs.isEmpty, Set(sourceIDs).isSubset(of: live) else { noticeMessage = "来源已变化，请重新生成后再安排。"; return }
        if let existing = reminder(for: title, sourceIDs: sourceIDs, candidateID: candidateID) {
            if [.scheduled, .snoozed, .completed, .cancelled, .dismissed].contains(existing.status) {
                destination = .reminder(existing.id); return
            }
            reminderDraft = existing
        } else {
            reminderDraft = ReminderCandidate(id: candidateID ?? UUID(), title: title, detail: detail,
                sourceCaptureIDs: sourceIDs, confidence: 1, origin: .discovered)
        }
    }
    func openSources(_ ids: [UUID]) {
        if let record = state.captures.first(where: { ids.contains($0.id) }) { sourceToOpen = record }
        else { noticeMessage = "来源已删除或不再可用。" }
    }
}

