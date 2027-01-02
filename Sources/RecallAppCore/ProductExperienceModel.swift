import Foundation
import RecallKit

struct TodayUndoNotice: Identifiable, Equatable {

    enum Kind: Equatable {
        case items([LocalBriefing.ResumeItem])
        case keptOpen(LocalBriefing.ResumeItem)
        case unblocked(LocalBriefing.ResumeItem)
        case hint(LocalBriefing.Hint, focus: LocalBriefing.ResumeItem?)
        case dismissedReminder(previous: ReminderCandidate, previousProfile: ReminderLearningProfile)
        case dismissedAttention([AttentionNotice])
    }
    let id = UUID()
    let label: String
    let kind: Kind
    var completionNoteTopicTitle: String? = nil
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
                    label: RecallLocalization.both("已暂停跟进：\(name)", "Paused: \(name)"),
                    topicID: id,
                    fallbackTitle: fallbackTitle,
                    correctionID: nil,
                    previousLifecycle: previous
                )
                noticeMessage = RecallLocalization.both("已暂停跟进，可在“记忆 → 已暂停”随时恢复。", "Paused. Resume anytime under Memory → Paused.")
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
        guard pendingTodayIDs.insert(item.id).inserted else { return false }
        defer { pendingTodayIDs.remove(item.id) }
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

    /// A Today action never changes the lifecycle of its parent topic.
    @discardableResult
    func finishTodayItem(_ item: LocalBriefing.ResumeItem) async -> Bool {
        guard await completeResumeItem(item) else { return false }
        if item.kind == .openMatter || item.kind == .waitingOnOthers {
            addedTodayUndo = nil
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已完成这一步：\(item.displayHeadline)", "Step completed: \(item.displayHeadline)"),
                kind: .items([item]),
                completionNoteTopicTitle: item.displayHeadline
            )
        }
        return true
    }

    /// Moves a check item back into Today's active list when the user confirms "还在做".
    @discardableResult
    func keepTodayCheckOpen(_ item: LocalBriefing.ResumeItem, destinationTitle: String? = nil) async -> Bool {
        guard await changeToday(item, .keepOpen) else { return false }
        let displayName = item.displayHeadline
        let target = destinationTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        if let target, !target.isEmpty {
            label = RecallLocalization.both("已将「\(displayName)」放回「\(target)」", "Returned “\(displayName)” to \(target)")
        } else {
            label = RecallLocalization.both("已将「\(displayName)」放回左侧待续", "Returned “\(displayName)” to your active list")
        }
        addedTodayUndo = nil
        todayUndo = TodayUndoNotice(
            label: label,
            kind: .keptOpen(item)
        )
        return true
    }

    /// Removes a Today item (defer or drop) with a one-click Undo safety net.
    @discardableResult
    func setAsideTodayItem(_ item: LocalBriefing.ResumeItem, choice: TodayChoice) async -> Bool {
        guard await changeToday(item, choice) else { return false }
        let displayName = item.displayHeadline
        let label: String
        switch choice {
        case .tomorrow:
            label = RecallLocalization.both("已将「\(displayName)」推迟到明天", "Moved “\(displayName)” to tomorrow")
        case .nextWeek:
            label = RecallLocalization.both("已将「\(displayName)」推迟到下周一", "Moved “\(displayName)” to Monday")
        case .dropped:
            label = RecallLocalization.both("已忽略这条事项「\(displayName)」", "Ignored “\(displayName)”")
        default:
            return true
        }
        addedTodayUndo = nil
        todayUndo = TodayUndoNotice(
            label: label,
            kind: .items([item])
        )
        return true
    }

    /// Immediately clears the blocked state on a Today card without requiring a form or modal.
    @discardableResult
    func unblockTodayItem(_ item: LocalBriefing.ResumeItem, announceUndo: Bool = true) async -> Bool {
        guard await changeToday(item, .unblock) else { return false }
        if announceUndo {
            let displayName = item.topicTitle ?? item.compactTitle
            addedTodayUndo = nil
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已解除「\(displayName)」的阻碍", "Unblocked “\(displayName)”"),
                kind: .unblocked(item)
            )
        }
        return true
    }

    /// Inline progress update anchored directly to a Today card. Saves a traceable ManualMatterNote
    /// and links the older Today card as superseded so multi-branch topics never duplicate.
    @discardableResult
    func logProgressForTodayItem(
        _ item: LocalBriefing.ResumeItem,
        detail: String,
        status: WorkEpisodeStatus,
        pinToTop: Bool
    ) async -> Bool {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        let rawTitle = (item.topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? item.topicTitle : nil) ?? item.title
        let title = rawTitle.count < 3 ? rawTitle + RecallLocalization.both("事项", " task") : String(rawTitle.prefix(80))
        let nextAction: String? = (status != .completed && pinToTop)
            ? (ManualMatterNote.extractedNextAction(from: trimmed) ?? LocalBriefing.firstClause(trimmed))
            : nil
        let note = ManualMatterNote(
            title: title,
            detail: String(trimmed.prefix(4000)),
            status: status,
            eventAt: .now,
            nextAction: nextAction
        )
        do {
            let savedRecord = try await store.addManualMatter(note, superseding: item)
            state = await store.snapshot()
            rebuildMatterFiles()
            progressSaved(savedRecord, message: RecallLocalization.both("已更新进展并记入时间线。", "Progress saved and updated."))
            return true
        } catch {
            recordError(error, source: "Today", message: "更新卡片进展失败")
            noticeMessage = RecallLocalization.both("未能保存进展，请稍后重试。", "Could not save progress. Please try again.")
            return false
        }
    }

    /// A step outcome is a note, not a manual completion of the entire topic.
    @discardableResult
    func appendCompletionResultNote(topicTitle: String, detail: String) async -> Bool {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        do {
            _ = try await store.saveText(String(trimmed.prefix(4000)), title: PrivacyEngine().redact(topicTitle), recordedAt: .now)
            await publishSavedCapture()
            todayUndo = nil
            noticeMessage = RecallLocalization.both("已补记结果，可在时间线查看。", "Outcome saved to Timeline.")
            return true
        } catch {
            noticeMessage = RecallLocalization.both("结果未保存，请重试。", "Could not save the outcome. Try again.")
            return false
        }
    }

    @discardableResult
    func restoreTodayItem(_ item: LocalBriefing.ResumeItem) async -> Bool {
        await changeToday(item, .restore)
    }

    @discardableResult
    func dismissTodayChecks(_ items: [LocalBriefing.ResumeItem]) async -> Bool {
        let ids = Set(items.map(\.id))
        guard !ids.isEmpty, pendingTodayIDs.isDisjoint(with: ids) else { return false }
        pendingTodayIDs.formUnion(ids)
        defer { pendingTodayIDs.subtract(ids) }
        do {
            let count = try await store.dismissTodayChecks(items)
            state = await store.snapshot()
            addedTodayUndo = nil
            todayUndo = TodayUndoNotice(
                label: RecallLocalization.both("已忽略 \(count) 件待确认事项", "Dismissed \(count) items"),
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
            addedTodayUndo = nil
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
                case .items(let items):
                    try await store.restoreTodayChecks(items)
                case .keptOpen(let item):
                    try await store.updateToday(item, choice: .restore)
                case .unblocked(let item):
                    try await store.updateToday(item, choice: .restoreBlocker)
                case .hint(let hint, let focus):
                    try await store.restoreTodayHint(hint, focus: focus)
                case .dismissedReminder(let previous, let previousProfile):
                    try await store.updateReminder(previous, learningProfile: previousProfile)
                case .dismissedAttention(let notices):
                    try await store.restoreAttention(notices)
                }
                state = await store.snapshot()
            } catch {
                recordError(error, source: "Today", message: "撤销概览操作失败")
                noticeMessage = RecallLocalization.both("未能撤销，请在「已处理与暂放」中恢复。", "Could not undo. Restore it from Handled or paused.")
            }
        }
    }

    /// Prepare a scoped draft. Only the composer sends the question.
    func openTopicConversation(_ topicID: String, question: String? = nil, fallbackEvidenceIDs: [UUID] = []) {
        guard !isThinking else {
            noticeMessage = RecallLocalization.both("上一个回答还在生成，请稍后再打开主题讨论。", "Wait for the current answer before starting a topic discussion.")
            return
        }
        pendingReflection = nil
        reflectionChat = nil
        let file = matterFiles.first { state.canonicalTopicID($0.id) == state.canonicalTopicID(topicID) || $0.id == topicID }
        let evidence = Set(file?.evidenceIDs ?? fallbackEvidenceIDs).union(referenceIDs(for: file?.id ?? topicID))
        let resolvedID = file?.id ?? topicID
        let scope = MemoryQueryScope(topicID: resolvedID, topicEvidenceIDs: evidence.isEmpty ? nil : evidence)
        chatScope = scope
        startsSeparateDiscussion = true
        draftSourceID = nil
        pendingChatDraft = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        openAskRequested = true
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
    private func requiredTaskAction(_ error: Error?) -> String? {
        guard let error else { return nil }
        if (error as? LLMResponseFailure)?.reason == .authentication || error is CredentialError {
            return RecallLocalization.both("请检查模型凭据和访问权限", "Check model credentials and permissions")
        }
        if let failure = error as? LLMError, case .missingAPIKey = failure {
            return RecallLocalization.both("请在设置中填写 API Key", "Add an API key in Settings")
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return RecallLocalization.both("请检查文件访问权限", "Check file permissions")
            case NSFileWriteOutOfSpaceError, NSFileWriteVolumeReadOnlyError, NSFileWriteUnknownError, NSFileReadCorruptFileError:
                return RecallLocalization.both("请检查本地存储", "Check local storage")
            default: break
            }
        }
        return nil
    }

    func finishTask(_ id: UUID, state: RecallTaskState, message: String, destination: MemorySearchDestination? = nil,
                    detail: String? = nil, error: Error? = nil) {
        guard let i = tasks.firstIndex(where: { $0.id == id && $0.isRunning }) else { return }
        tasks[i].state = state; tasks[i].phase = message; tasks[i].destination = destination
        tasks[i].detail = detail
        if state == .succeeded || state == .partial { taskRetryActions[id] = nil }
        if state == .failed { tasks[i].actionRequired = requiredTaskAction(error) }
        let finished = tasks[i]
        recordReviewMetric(finished)
        guard state == .succeeded || state == .failed else { return }
        // The newest attempt wins even when two runs finish in reverse order.
        func matches(_ task: RecallTaskStatus) -> Bool {
            guard task.kind == finished.kind else { return false }
            if let day = finished.reviewDay {
                return task.reviewDay.map { Calendar.current.isDate(day, inSameDayAs: $0) } == true
            }
            if let version = finished.weeklyVersionKey { return task.weeklyVersionKey == version }
            return task.reviewDay == nil && task.weeklyVersionKey == nil && task.target == finished.target
        }
        let obsolete: Set<UUID>
        if state == .succeeded {
            obsolete = Set(tasks.dropFirst(i + 1).filter { $0.state == .failed && matches($0) }.map(\.id))
        } else {
            obsolete = tasks.prefix(i).contains { $0.state == .succeeded && matches($0) } ? [id] : []
        }
        if !obsolete.isEmpty {
            tasks.removeAll { obsolete.contains($0.id) }
            for old in obsolete { taskRetryActions[old] = nil }
        }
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

