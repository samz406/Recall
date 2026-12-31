import Foundation

// Pure derivation on a value snapshot; no disk access, actor waits or model calls.
extension RecallState {
    mutating func reconcileForPersistence(force: Bool = false, now: Date = .now, allowNew: Bool = false, cancellable: Bool = false) throws {
        reconcileDailyReviewCheckpoints()
        let liveIDs = Set(self.captures.map(\.id))
        let excludedIDs = Set(self.captures.filter { self.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }.map(\.id))
        let invalidIDs = Set(self.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let feedbackIDs = Set(self.summaryFeedback.map(\.id))
        var droppedIDs = Set(self.summaryFeedback.filter { entry in
            let referenced = Set(entry.sourceVersions.keys).union(entry.target.items.flatMap(\.sourceIDs))
            return !referenced.isSubset(of: liveIDs) || !referenced.isDisjoint(with: excludedIDs.union(invalidIDs))
                || !Set(entry.dependencyFeedbackIDs ?? []).isSubset(of: feedbackIDs)
        }.map(\.id))
        for _ in self.summaryFeedback.indices {
            let more = Set(self.summaryFeedback.filter { !Set($0.dependencyFeedbackIDs ?? []).isDisjoint(with: droppedIDs) }.map(\.id))
            if more.isSubset(of: droppedIDs) { break }; droppedIDs.formUnion(more)
        }
        let droppedFeedback = self.summaryFeedback.filter { droppedIDs.contains($0.id) }
        if !droppedFeedback.isEmpty {
            let touched = Set(droppedFeedback.flatMap { $0.resolution?.corrections.map(\.sourceID) ?? [] })
            self.summaryFeedback.removeAll { entry in droppedFeedback.contains { $0.id == entry.id } }
            invalidateMemoryOutputs(sourceIDs: touched)
        }
        if cancellable { try Task.checkCancellation() }
        reconcileCaptureUnderstanding()
        self.topicGroups.removeAll { group in group.sourceIDs.map { Set($0).isDisjoint(with: liveIDs) } ?? false }
        let reconciledKnowledge = MemoryKnowledgeEngine().reconcile(self, force: force, now: now, allowNew: allowNew)
        if cancellable { try Task.checkCancellation() }
        let reportsNeedLegacyKnowledge = self.weeklyReports.contains { $0.isReadable && $0.dailySynthesisVersion == nil }
        invalidateWeeklyReports(knowledge: allowNew || reportsNeedLegacyKnowledge ? reconciledKnowledge : nil)
        if !self.topicReviews.isEmpty {
            let topicState = self
            self.topicReviews.removeAll { !$0.sourcesUnchanged(in: topicState) }
        }
        if cancellable { try Task.checkCancellation() }
        applyReconciledKnowledge(reconciledKnowledge)
        if cancellable { try Task.checkCancellation() }
        self.memoryKnowledge.dependencies = MemoryKnowledgeEngine().dependencies(in: self, claims: self.memoryKnowledge.claims)
    }

    mutating func invalidateWeeklyReports(knowledge supplied: MemoryKnowledge? = nil) {
        // Daily-derived reports use their own exact source versions, not a global graph rebuild.
        // Checking a report only needs the current ledger with stale evidence removed. Deriving new claims here
        // took ~16 s on a 3,000-record archive, ran on every save, and its result was discarded, so the next save
        // found the ledger "changed" again. New claims come from the background organize step.
        let hasReadable = self.weeklyReports.contains(where: \.isReadable)
        let hasDeletedReports = self.recentlyDeletedMemories.contains { ($0.weeklyReports ?? []).contains(where: \.isReadable) }
        guard hasReadable || hasDeletedReports else { return }

        let knowledge = supplied ?? (self.weeklyReports.contains { $0.isReadable && $0.dailySynthesisVersion == nil }
            ? MemoryKnowledgeEngine().reconcile(self, allowNew: false) : nil)
        let usabilityIndex = knowledge.map { MemoryKnowledgeEngine.SourceUsabilityIndex(knowledge: $0) }
        let capturesByID = Dictionary(self.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let correctionsByCapture = MemoryKnowledgeEngine.groupCorrectionsByCaptureID(self.matterCorrections)

        for i in self.weeklyReports.indices where self.weeklyReports[i].isReadable {
            if !WeeklyReviewEngine.sourcesUnchanged(
                self.weeklyReports[i],
                in: self,
                knowledge: knowledge,
                capturesByID: capturesByID,
                correctionsByCapture: correctionsByCapture,
                usabilityIndex: usabilityIndex
            ) {
                self.weeklyReports[i].invalidate()
            } else {
                let ids = self.weeklyReports[i].sourceIDs
                let currentVersions = self.weeklyReports[i].sourceVersions
                let needsBackfill = currentVersions.count != ids.count
                    || currentVersions.values.contains(where: { !$0.hasPrefix("memory2:") })
                    || !ids.allSatisfy({ currentVersions[$0] != nil })
                    || ids.contains(where: { id in
                        guard let list = correctionsByCapture[id], list.contains(where: { $0.kind == .completed }),
                              let source = capturesByID[id] else { return false }
                        return currentVersions[id] != WeeklyReviewEngine.sourceVersion(source, state: self, matchingCorrections: list)
                    })
                if needsBackfill {
                    self.weeklyReports[i].sourceVersions = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                        guard let source = capturesByID[id] else { return nil }
                        return (id, WeeklyReviewEngine.sourceVersion(source, state: self, matchingCorrections: correctionsByCapture[id]))
                    })
                }
            }
        }
        for i in self.recentlyDeletedMemories.indices {
            guard var reports = self.recentlyDeletedMemories[i].weeklyReports else { continue }
            // A source in this same deletion transaction can be restored together with its report.
            var restorationState = self
            let existing = Set(capturesByID.keys)
            restorationState.captures += self.recentlyDeletedMemories[i].captures.filter { !existing.contains($0.id) }
            restorationState.matterCorrections += self.recentlyDeletedMemories[i].matterCorrections ?? []
            let restorationKnowledge = reports.contains { $0.isReadable } ? MemoryKnowledgeEngine().reconcile(restorationState, allowNew: false) : nil
            for j in reports.indices where reports[j].isReadable {
                if !WeeklyReviewEngine.sourcesUnchanged(reports[j], in: restorationState, knowledge: restorationKnowledge) { reports[j].invalidate() }
            }
            self.recentlyDeletedMemories[i].weeklyReports = reports
        }
    }

    mutating func projectDayFromMatters(_ day: Date) {
        let calendar = Calendar.current
        let files = MatterMemoryEngine().sourceFiles(in: self)
        let sources = Dictionary(uniqueKeysWithValues: self.captures.map { ($0.id, $0) })
        let episodes: [WorkEpisode] = files.flatMap { file in
            file.events.filter { calendar.isDate($0.date, inSameDayAs: day) }.map { event in
                WorkEpisode(id: event.id, day: day, startedAt: event.date, endedAt: event.date,
                    projectKey: file.id, projectName: file.title, title: file.title, intent: file.title,
                    action: event.detail, outcome: event.resultStatus == .completed || event.status == .completed ? event.detail : nil,
                    nextAction: event.nextAction, status: event.status, importance: event.status == .blocked ? 0.9 : 0.8,
                    confidence: 0.8, sourceApps: event.evidenceIDs.compactMap { sources[$0]?.sourceAppName }.memoryUnique(), evidenceIDs: event.evidenceIDs)
            }
        }
        self.episodes.removeAll { calendar.isDate($0.day, inSameDayAs: day) }
        self.episodes.append(contentsOf: episodes)
        self.episodes.sort { $0.startedAt > $1.startedAt }
        for file in files where file.events.contains(where: { calendar.isDate($0.date, inSameDayAs: day) }) {
            let project = ProjectState(projectKey: file.id, displayName: file.title, currentState: file.latest.detail,
                nextAction: file.latest.nextAction, blockers: file.latest.status == .blocked ? [file.latest.detail] : [],
                evidenceIDs: file.evidenceIDs, confidence: 0.8, lastActiveAt: file.latest.date)
            if let index = self.projects.firstIndex(where: { $0.projectKey == project.projectKey }) {
                self.projects[index] = project
            } else {
                self.projects.append(project)
            }
        }
    }

    mutating func reconcileDailyReviewCheckpoints(now: Date = .now) {
        let liveSummaries = Set(self.dailySummaries.map(\.id))
        self.pendingDailyReviewMaintenance.removeAll { !liveSummaries.contains($0) }
        self.pendingPersonaRefresh.removeAll { !liveSummaries.contains($0) }
        guard self.allowsModelTextProcessing else { self.dailyReviewCheckpoints = []; return }
        guard !self.dailyReviewCheckpoints.isEmpty else { return }
        let configuration = DailyReviewInput.configurationVersion(self.llmConfiguration)
        let revision = SummaryFeedbackLearning.revision(in: self)
        let tracked = Set(self.dailyReviewCheckpoints.flatMap { $0.sourceVersions.keys })
        let excluded = Set(self.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let versions = Dictionary(uniqueKeysWithValues: self.captures.filter {
            tracked.contains($0.id) && !excluded.contains($0.id) && !self.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "")
        }.map { ($0.id, CaptureUnderstandingEngine.sourceVersion($0, in: self)) })
        self.dailyReviewCheckpoints.removeAll { checkpoint in
            checkpoint.configurationVersion != configuration || checkpoint.feedbackRevision != revision
                || now.timeIntervalSince(checkpoint.createdAt) > 7 * 86_400
                || !checkpoint.sourceVersions.allSatisfy { versions[$0.key] == $0.value }
        }
    }

    mutating func reconcileCaptureUnderstanding() {
        var validator = CaptureUnderstandingEngine.Validator(state: self)
        var live = Set<UUID>()
        live.reserveCapacity(self.captures.count)
        for capture in self.captures where validator.isEligible(capture) {
            live.insert(capture.id)
        }
        var invalid: Set<UUID> = []
        for i in self.captures.indices {
            if let result = self.captures[i].understanding {
                if !validator.isCurrent(result) {
                    invalid.insert(self.captures[i].id)
                    self.captures[i].understanding = nil
                }
            }
        }
        self.understandingJobs.removeAll { !live.contains($0.captureID) }
        for i in self.understandingJobs.indices {
            let job = self.understandingJobs[i]
            if invalid.contains(job.captureID) || (!job.sourceVersions.isEmpty && !job.sourceVersions.allSatisfy({ validator.currentSourceVersion(for: $0.key) == $0.value })) {
                self.understandingJobs[i] = CaptureUnderstandingJob(captureID: job.captureID)
            }
        }
        if !invalid.isEmpty {
            invalidateMemoryOutputs(sourceIDs: invalid)
            self.reminderDiscoveryCheckpoint = ReminderDiscoveryCheckpoint()
            self.reminders.removeAll { $0.origin == .discovered && $0.status == .proposed && !Set($0.sourceCaptureIDs).isDisjoint(with: invalid) }
        }
    }

    mutating func migrateLegacyWeeklyVersions() {
        let snapshot = self
        for i in snapshot.weeklyReports.indices where snapshot.weeklyReports[i].isReadable
            && snapshot.weeklyReports[i].sourceVersions.values.contains(where: { !$0.hasPrefix("memory2:") }) {
            let report = snapshot.weeklyReports[i]
            if WeeklyReviewEngine.sourcesUnchanged(report, in: snapshot) {
                self.weeklyReports[i].sourceVersions = Dictionary(uniqueKeysWithValues: report.sourceIDs.compactMap { id in
                    WeeklyReviewEngine.sourceVersion(id: id, state: snapshot).map { (id, $0) }
                })
            }
        }
    }


    mutating func removeCaptureState(id: UUID) -> CaptureRecord? {
        guard let index = self.captures.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = self.captures.remove(at: index)
        self.topicRegistry.organization?.purge([id])
        self.todayDecisions = todayDecisions.compactMapValues { decision in
            guard !decision.sources.contains(id) else { return nil }
            var copy = decision
            if copy.supersededBy == id { copy.supersededBy = nil }
            return copy.isEmpty ? nil : copy
        }
        self.dismissedTodayHints = dismissedTodayHints.filter { !$0.value.sources.contains(id) }
        self.matterCorrections.removeAll { $0.evidenceIDs.contains(id) }
        // 总结正文可能包含这条记录的内容；删除来源时一并删除受影响总结，避免残留可识别文本。
        self.dailySummaries.removeAll { $0.sourceCaptureIDs.contains(id) }
        self.episodes.removeAll { $0.evidenceIDs.contains(id) }
        self.insights.removeAll { $0.evidenceIDs.contains(id) }
        self.userMemories.removeAll { $0.evidenceIDs.contains(id) }
        self.learnedRoutines.removeAll { $0.evidenceIDs.contains(id) }
        // 提醒正文同样可能包含来源记录中的可识别文本。删除来源时删除其派生提醒，
        // 由用户手动创建且没有来源关联的提醒不受影响。
        for i in self.reminders.indices where self.reminders[i].status == .planned && self.reminders[i].sourceCaptureIDs.contains(id) {
            self.reminders[i].sourceCaptureIDs.removeAll { $0 == id }; self.reminders[i].analysis = nil
        }
        self.reminders.removeAll { $0.sourceCaptureIDs.contains(id) }
        self.reminderLearningProfile.removeHistorySources([id])
        self.chatFeedbackProfile.purgeSources([id])
        self.messages.removeAll { $0.role == .assistant && $0.citations.contains(id) }
        for i in self.messages.indices where self.messages[i].role == .assistant {
            self.messages[i].purgeRevisions(referencing: [id])
        }
        self.conversationSummary = nil
        self.conversationSummaryCoveredMessageCount = 0
        self.reminderDiscoveryCheckpoint.processedCaptureHashes.removeValue(forKey: id.uuidString)
        self.projects = self.projects.compactMap { project in
            return project.evidenceIDs.contains(id) ? nil : project
        }
        self.cognition.invalidateSources([id])
        let liveSignalIDs = Set(self.cognition.signals.map(\.id))
        self.attentionInbox.removeAll { notice in
            guard notice.kind == .cognition, let sid = notice.signalID else { return false }
            return !liveSignalIDs.contains(sid)
        }
        return removed
    }

    mutating func pruneExpiredSources(now: Date) throws -> Bool {
        try Task.checkCancellation()
        var changed = false
        var paths = Set(self.memoryKnowledge.pendingScreenshotDeletions)
        var expired: [UUID] = []
        let durableIDs = Set(self.memoryKnowledge.claims.filter { $0.explicit && $0.usable(at: now) }.flatMap(\.sourceIDs))
        for i in self.captures.indices {
            let record = self.captures[i]
            guard let rule = self.rules.first(where: { $0.template == record.eventTemplate }) else { continue }
            let age = now.timeIntervalSince(record.createdAt)
            if let path = record.imageRelativePath, age > Double(rule.retainImageDays) * 86_400 {
                paths.insert(path)
                self.captures[i].imageRelativePath = nil
                changed = true
            }
            guard record.keepTextIndefinitely != true, age > Double(rule.retainTextDays) * 86_400 else { continue }
            if let directive = record.memoryDirective, self.memoryKnowledgeSettings.retainExplicitMemories,
               directive.scope != .conversation, durableIDs.contains(record.id) {
                if let path = record.imageRelativePath { paths.insert(path) }
                if record.isMemoryEvidenceArchive == true && record.ocrText == directive.content { continue }
                // Keep only the user's explicit agreement and minimal attribution, not the original screen.
                self.captures[i].ocrText = directive.content
                self.captures[i].recognition = nil
                self.captures[i].hasRecognition = false
                self.captures[i].understanding = nil
                self.captures[i].correctedText = nil
                self.captures[i].summary = nil
                self.captures[i].windowTitle = nil
                self.captures[i].tags = []
                self.captures[i].imageRelativePath = nil
                self.captures[i].isMemoryEvidenceArchive = true
                changed = true
            } else {
                if let path = record.imageRelativePath { paths.insert(path) }
                expired.append(record.id)
            }
        }
        // Idle retention used to run the complete graph/index pipeline on every timer tick.
        guard changed || !expired.isEmpty || paths != Set(self.memoryKnowledge.pendingScreenshotDeletions) else {
            return false
        }
        for id in expired { try Task.checkCancellation(); _ = removeCaptureState(id: id) }
        if !expired.isEmpty || !paths.isEmpty { self.pendingRecoveryCleanup = true }
        self.memoryKnowledge.pendingScreenshotDeletions = Array(paths).sorted()
        return true
    }
}
