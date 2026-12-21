import Foundation

extension FileMemoryStore {
    /// One review revision per checkpoint, coalesced across callers. Cancellation preserves the checkpoint.
    @discardableResult
    public func refreshPersonaProfile(responder: any LLMResponding, now: Date = .now) async throws -> Bool {
        guard !personaRefreshInFlight else { return false }
        state.reconcilePersonaProfile(now: now)
        guard state.personaProfileSettings.enabled, state.isModelReady,
              let index = state.personaRefreshJobs.firstIndex(where: {
                  $0.status == .queued || ($0.status == .failed && $0.attempts < 3 && ($0.retryAt ?? .distantFuture) <= now)
              }) else { return false }
        let job = state.personaRefreshJobs[index]
        guard let summary = state.dailySummaries.first(where: { $0.id == job.summaryID }) else { return false }
        personaRefreshInFlight = true
        defer { personaRefreshInFlight = false }
        let baseline = state, engine = PersonaInsightEngine(), evidence = engine.evidence(for: summary)
        guard evidence.reduce(0, { $0 + $1.quote.count }) >= 24 else {
            state.personaRefreshJobs[index].status = .insufficientEvidence
            try persistReviewState(); return true
        }
        state.personaRefreshJobs[index].status = .running
        try persistReviewState()
        let context = CaptureRecord(eventTemplate: .manualMoment, contentHash: "persona-" + job.sourceVersion,
            ocrText: engine.text(evidence))
        let request = LLMRequest(question: engine.prompt(excluding: Set(state.dismissedPersonaDimensions), knownHabits: knownPersonaHabits()), context: [context], purpose: .personaInsight, outputTokenLimit: 1_600)
        do {
            try validatePersonaJob(job, baseline: baseline)
            let answer = try await responder.answerCancellably(to: request)
            try Task.checkCancellation(); try validatePersonaJob(job, baseline: baseline)
            let observations = try engine.observations(from: answer.content, evidence: evidence, day: summary.day,
                dailySummaryID: summary.id, sourceVersion: job.sourceVersion)
                .filter { !state.dismissedPersonaDimensions.contains($0.dimension) && !Set(state.rejectedPersonaEvidence).contains(PersonaProfileEngine.evidenceKey($0)) }
            guard let live = state.personaRefreshJobs.firstIndex(where: { $0.summaryID == job.summaryID && $0.sourceVersion == job.sourceVersion }) else { throw PersonaInsightError.changed }
            state.personaTraitObservations.removeAll { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }
            state.personaTraitObservations += observations
            state.personaRefreshJobs[live].status = observations.isEmpty ? .insufficientEvidence : .completed
            state.personaRefreshJobs[live].failure = nil; state.personaRefreshJobs[live].retryAt = nil
            state.reconcilePersonaProfile(now: now)
            try persistReviewState()
        } catch {
            guard state.personaProfileRevision == baseline.personaProfileRevision,
                  let live = state.personaRefreshJobs.firstIndex(where: { $0.summaryID == job.summaryID && $0.sourceVersion == job.sourceVersion }) else { return true }
            if ModelCallCancellation.isCancellation(error) || error is PersonaWorkDeferred || (error as? PersonaInsightError) == .changed {
                state.personaRefreshJobs[live].status = .queued
                // The caller's task may already be cancelled. Persist the resumable checkpoint without that check.
                try persist()
                if ModelCallCancellation.isCancellation(error) { throw CancellationError() }
                return false
            }
            state.personaRefreshJobs[live].status = .failed
            state.personaRefreshJobs[live].attempts += 1
            state.personaRefreshJobs[live].failure = error is PersonaInsightError ? "format" : "service"
            state.personaRefreshJobs[live].retryAt = now.addingTimeInterval(state.personaRefreshJobs[live].attempts == 1 ? 30 : 120)
            try persistReviewState()
        }
        return true
    }

    /// Labels already observed recently, so the model reuses wording and cross-day counts stay meaningful.
    private func knownPersonaHabits() -> [String] {
        var seen: Set<String> = []
        return state.personaTraitObservations.sorted { $0.day > $1.day }
            .map { $0.dimension.valueTitle($0.value) }.filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }
    private func validatePersonaJob(_ job: PersonaRefreshJob, baseline: RecallState) throws {
        try Task.checkCancellation()
        guard state.personaProfileRevision == baseline.personaProfileRevision,
              state.personaProfileSettings.enabled, state.allowsModelTextProcessing, state.privacy == baseline.privacy,
              state.llmConfiguration == baseline.llmConfiguration,
              state.workflow.identityBindings == baseline.workflow.identityBindings,
              state.matterCorrections == baseline.matterCorrections,
              let summary = state.dailySummaries.first(where: { $0.id == job.summaryID }),
              state.personaSourceVersion(summary) == job.sourceVersion,
              state.personaRefreshJobs.contains(where: { $0.summaryID == job.summaryID && $0.sourceVersion == job.sourceVersion }) else { throw PersonaInsightError.changed }
    }
    public func setPersonaProfileEnabled(_ enabled: Bool) throws {
        state.personaProfileSettings.enabled = enabled; state.personaProfileRevision = UUID()
        for i in state.personaRefreshJobs.indices where state.personaRefreshJobs[i].status == .running { state.personaRefreshJobs[i].status = .queued }
        try persistReviewState()
    }
    public func setPersonaPersonalization(_ enabled: Bool) throws {
        state.personaProfileSettings.personalizesResponses = enabled; state.personaProfileRevision = UUID()
        state.conversationSummary = nil
        try persistReviewState()
    }
    public func clearPersonaProfile(rebuild: Bool = false) throws {
        state.personaProfileRevision = UUID(); state.personaProfileSettings.enabled = rebuild
        state.personaTraitObservations = []; state.personaTraits = []
        state.personaRefreshJobs = []; state.pendingPersonaRefresh = []
        state.rejectedPersonaEvidence = []; state.dismissedPersonaDimensions = []
        state.personaProfileSettings.dismissedDiscoveryKeys = []
        state.conversationSummary = nil
        state.pendingRecoveryCleanup = true
        try persist()
        _ = try? retryPendingFileCleanup()
    }
    public func retryPersonaRefresh() throws {
        for i in state.personaRefreshJobs.indices where state.personaRefreshJobs[i].status == .failed {
            state.personaRefreshJobs[i].status = .queued; state.personaRefreshJobs[i].attempts = 0
            state.personaRefreshJobs[i].failure = nil; state.personaRefreshJobs[i].retryAt = nil
        }
        try persistReviewState()
    }
    public func dismissPersonaTrait(_ dimension: PersonaDimension) throws {
        state.dismissedPersonaDimensions = Array(Set(state.dismissedPersonaDimensions + [dimension])).sorted { $0.rawValue < $1.rawValue }
        state.conversationSummary = nil
        try persistReviewState()
    }
    public func resumePersonaTrait(_ dimension: PersonaDimension) throws {
        state.dismissedPersonaDimensions.removeAll { $0 == dimension }
        try persistReviewState()
    }
    /// Corrects specific evidence instead of silently substituting a different personality label.
    public func rejectPersonaEvidence(_ ids: Set<UUID>) throws {
        let keys = state.personaTraitObservations.filter { ids.contains($0.id) }.map(PersonaProfileEngine.evidenceKey)
        state.rejectedPersonaEvidence = Array(Set(state.rejectedPersonaEvidence + keys)).sorted()
        state.personaTraitObservations.removeAll { ids.contains($0.id) }
        state.personaProfileRevision = UUID(); state.conversationSummary = nil
        state.pendingRecoveryCleanup = true
        try persist()
        _ = try? retryPendingFileCleanup()
    }
    /// Turns a confirmed observation into an explicit, user-owned preference. The explicit memory then
    /// supersedes the inferred dimension in answers and stays until the user retires it.
    @discardableResult
    public func keepPersonaTraitAsPreference(_ dimension: PersonaDimension, now: Date = .now) throws -> CaptureRecord? {
        guard let trait = state.confirmedPersonaTraits(now: now).first(where: { $0.dimension == dimension }),
              let guidance = trait.responseGuidance else { return nil }
        var directive = MemoryDirective(content: "以后回答时" + guidance + "。", key: "persona:" + dimension.rawValue)
        directive.scopeExplicitlySet = true
        return try remember(directive, now: now)
    }

    /// Promotes any observed contextual pattern (even before 3 identical days) into an explicit user-confirmed memory.
    @discardableResult
    public func keepContextualPattern(_ pattern: ContextualPersonaPattern, now: Date = .now) throws -> CaptureRecord? {
        let text: String
        if let guidance = pattern.responseGuidance {
            text = "以后回答时" + guidance + "。"
        } else {
            text = pattern.habitTitle
        }
        var directive = MemoryDirective(content: text, key: "persona-pattern:" + CaptureUnderstandingEngine.digest(pattern.id), kind: .preference)
        directive.scopeExplicitlySet = true
        return try remember(directive, now: now)
    }

    /// Confirms a discovery card from "关于我" as an explicit, user-owned `MemoryClaim`.
    @discardableResult
    public func confirmAboutMeCandidate(_ candidate: AboutMeCandidate, customContent: String? = nil, now: Date = .now) throws -> CaptureRecord {
        let content = (customContent ?? candidate.directiveContent).trimmingCharacters(in: .whitespacesAndNewlines)
        if let signalID = candidate.signalID,
           state.cognition.signals.contains(where: { $0.id == signalID && $0.isVisible(at: now) }) {
            return try promotePrincipleFromSignal(
                signalID: signalID,
                statement: content,
                kind: candidate.kind,
                scope: candidate.scope,
                now: now
            )
        }
        var directive = MemoryDirective.fromUserInput(content)
            ?? MemoryDirective(content: content, key: "discovery:" + CaptureUnderstandingEngine.digest(candidate.key), kind: candidate.kind, scope: candidate.scope, scopeID: candidate.scopeID)
        directive.kind = candidate.kind
        directive.scope = candidate.scope
        directive.scopeID = candidate.scopeID
        directive.scopeExplicitlySet = true
        return try remember(directive, now: now)
    }

    /// Dismisses a candidate card from "关于我" so it won't keep reappearing unless reset.
    public func dismissAboutMeCandidate(_ candidate: AboutMeCandidate) throws {
        let before = state
        do {
            if !candidate.observationIDs.isEmpty {
                let ids = Set(candidate.observationIDs)
                let keys = state.personaTraitObservations.filter { ids.contains($0.id) }.map(PersonaProfileEngine.evidenceKey)
                state.rejectedPersonaEvidence = Array(Set(state.rejectedPersonaEvidence + keys)).sorted()
                state.personaTraitObservations.removeAll { ids.contains($0.id) }
            }
            if !state.personaProfileSettings.dismissedDiscoveryKeys.contains(candidate.key) {
                state.personaProfileSettings.dismissedDiscoveryKeys.append(candidate.key)
            }
            if let signalID = candidate.signalID,
               let sIdx = state.cognition.signals.firstIndex(where: { $0.id == signalID }) {
                let sig = state.cognition.signals[sIdx]
                state.cognition.signals[sIdx].state = .dismissed
                state.cognition.suppress(subjectKey: sig.subjectKey)
                state.attentionInbox.removeAll { $0.kind == .cognition && $0.signalID == signalID }
                state.cognition.revision = UUID()
            }
            state.personaProfileRevision = UUID()
            try persistReviewState()
        } catch {
            state = before
            throw error
        }
    }

    public func restoreDismissedAboutMeCandidates() throws {
        let before = state
        do {
            state.personaProfileSettings.dismissedDiscoveryKeys = []
            let dismissedIndices = state.cognition.signals.indices.filter {
                state.cognition.signals[$0].kind == .principleCandidate
                    && state.cognition.signals[$0].state == .dismissed
            }
            if !dismissedIndices.isEmpty {
                for idx in dismissedIndices {
                    let key = state.cognition.signals[idx].subjectKey
                    state.cognition.signals[idx].state = .new
                    state.cognition.unsuppress(subjectKey: key)
                }
                state.cognition.revision = UUID()
            }
            state.personaProfileRevision = UUID()
            try persistReviewState()
        } catch {
            state = before
            throw error
        }
    }
}
