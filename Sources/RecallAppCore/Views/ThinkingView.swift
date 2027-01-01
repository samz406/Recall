import SwiftUI
import RecallKit

private func t(_ chinese: String, _ english: String) -> String {
    RecallLocalization.both(chinese, english)
}

struct ThinkingSheetContext: Identifiable, Equatable {
    enum ActionType: Equatable {
        case newThought
        case note(CognitiveSignal)
        case review(StanceSnapshot)
        case answerSignal(CognitiveSignal)
        case confirmStanceShift(CognitiveSignal)
        case updateGoal(CognitiveSignal)
        case promotePrinciple(CognitiveSignal)
        case answerThread(CognitiveThread)
        case threadNote(CognitiveThread)
    }

    let id = UUID()
    let action: ActionType
    var initialText: String = ""
}

struct ThinkingThreadActions: View {
    @EnvironmentObject private var model: RecallAppModel
    let thread: CognitiveThread
    let steps: [ThinkingHistory.Step]
    let compose: (ThinkingSheetContext.ActionType) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(t("与 AI 讨论", "Discuss with AI")) { model.continueThinking(thread, steps: steps) }
                .buttonStyle(.borderedProminent)
            Button(t("写下想法", "Write a thought")) { compose(.threadNote(thread)) }
                .buttonStyle(.bordered)
            RecallActionMenu(t("更多", "More"), size: .small) {
                Button(t("3 天后再看", "Revisit in 3 days")) { model.parkCognitiveThread(thread.id, days: 3) }
                Button(t("一周后再看", "Revisit in a week")) { model.parkCognitiveThread(thread.id, days: 7) }
                Button(t("标记已解决", "Mark resolved")) { model.resolveThinkingThread(thread.id) }
                Button(t("不再推荐", "Stop suggesting")) { model.parkCognitiveThread(thread.id, days: nil) }
                if let ev = steps.first?.evidence ?? thread.evidence.first {
                    Button(t("查看原始记录", "View original")) { model.openEvidenceRecord(id: ev.captureID) }
                }
            }
        }
    }
}

// MARK: - Main Thinking Workspace ("思考" Tab)

struct ThinkingView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var sheetContext: ThinkingSheetContext?
    @State private var showsBench = false
    @State private var writing = false
    @State private var spotlightID: UUID?

    private enum Spotlight: Identifiable {
        case signal(CognitiveSignal)
        case thread(CognitiveThread)
        case judgment(StanceSnapshot)

        var id: UUID {
            switch self {
            case .signal(let signal): return signal.id
            case .thread(let thread): return thread.id
            case .judgment(let stance): return stance.id
            }
        }
    }

    private var settings: CognitionSettings {
        model.state.cognition.settings
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !settings.enabled {
                        onboardingCard
                    } else {
                        if settings.paused {
                            pausedBanner
                        }
                        SwiftUI.TimelineView(.explicit(refreshDates)) { tick in
                            VStack(alignment: .leading, spacing: 18) {
                                    activeWorkspace(viewportWidth: proxy.size.width, now: max(tick.date, Date.now))
                                }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .clipped()
        }
        .sheet(item: $sheetContext) { ctx in
            ThoughtComposerSheet(context: ctx)
                .environmentObject(model)
        }
        .sheet(isPresented: $writing) {
            QuickProgressSheet(draft: QuickProgressDraft(topicTitle: "", lockedTopic: false),
                               recentTopics: model.matterFiles.prefix(5).map(\.title), quick: true, thinking: true) {
                await model.saveManualMatter($0)
            }.environmentObject(model)
        }
        .onAppear {
            model.trackThinking(.visit)
            model.runCognitionIfNeeded()
        }
    }

    private var onboardingCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(t("从记录里发现新的联系", "Discover connections in your records"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
            }

            Text(t(
                "每天精选最多三条有依据的发现。对照过去的判断和后来的进展，看看哪些想法变了，哪些问题值得再想一次。",
                "Builds on your daily review ledger to surface long-open questions, goal vs. record shifts, stance evolution, and cross-domain concept bridges — always backed by verbatim evidence."
            ))
            .font(.callout)
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                Label(t("默认完全在本地运行，不新增任何屏幕采集，也不推断性格画像。", "Runs locally by default, adds zero screen capture, and never diagnoses personality."), systemImage: "lock.shield")
                Label(t("只使用已核对归属于你本人的回顾记录；资料线索不会被当成你的观点。", "Uses only user-owned ledger entries; reference clips are never treated as your stance."), systemImage: "checkmark.seal")
                Label(t("随时可在设置中暂停、按类别关闭或一键清除整理出的思考内容。", "Pause, disable individual signal types, or wipe derived data anytime in Settings."), systemImage: "slider.horizontal.3")
            }
            .font(.subheadline)
            .foregroundStyle(RecallPalette.text)

            HStack(spacing: 12) {
                Button {
                    var next = settings
                    next.enabled = true
                    next.onboardingAcknowledged = true
                    model.updateCognitionSettings(next)
                } label: {
                    Text(t("开启思考整理", "Turn On Thinking"))
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .recallSurface(padding: 24)
        .frame(maxWidth: 720, alignment: .leading)
    }

    private var pausedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(RecallPalette.warning)
            Text(t("思考整理已暂停，之前的问题和想法仍可查看。", "Cognitive analysis is paused; existing threads and signals remain viewable."))
                .font(.subheadline)
                .foregroundStyle(RecallPalette.text)
            Spacer()
            Button(t("恢复分析", "Resume")) {
                var next = settings
                next.paused = false
                model.updateCognitionSettings(next)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .recallSurface(padding: 14)
    }

    private var refreshDates: [Date] {
        let now = Date.now
        let cognition = model.state.cognition
        var dates = cognition.threads.compactMap(\.parkedUntil)
        dates += cognition.stances.compactMap(\.deferredUntil)
        dates += cognition.signals.compactMap(\.deferredUntil)
        dates += cognition.signals.map(\.expiresAt)
        let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)
        let today = Calendar.current.startOfDay(for: now)
        return [today] + Set(dates.filter { $0 > now && $0 < midnight } + [midnight]).sorted()
    }

    private func suggestions(_ history: ThinkingHistory, now: Date) -> [Spotlight] {
        let pending = Set(history.pendingQuestions.map(\.id))
        let excluded = Set(model.state.cognition.threads.filter { !$0.isActiveOpen(at: now) }.map(\.id))
        let muted = Set(model.state.cognition.stances.filter { $0.isDeferred(at: now) || $0.reviewSourceID != nil }.map(\.id)).union(history.routineIDs)
        let signals = ThinkingDigest.selection(in: model.state, now: now).filter { signal in
            excluded.isDisjoint(with: signal.threadIDs) && muted.isDisjoint(with: signal.stanceIDs)
                && (signal.kind != .openLoop || !pending.isDisjoint(with: signal.threadIDs))
        }
        let sleeping = model.state.cognition.signals.filter { ($0.deferredUntil ?? .distantPast) > now }
        let represented = Set((signals + sleeping).flatMap(\.threadIDs))
        let featured = Set((signals + sleeping).flatMap(\.stanceIDs))
        let threads = history.pendingQuestions.filter { !represented.contains($0.id) }
        let judgments = history.reviewCandidates.filter { !featured.contains($0.id) }
        let due = threads.filter { $0.state == .parked }
        let fresh = judgments.filter { !history.followUps(for: $0).isEmpty }
        let rest = judgments.filter { history.followUps(for: $0).isEmpty }
        var cards = due.map(Spotlight.thread)
        cards += signals.map(Spotlight.signal)
        cards += fresh.map(Spotlight.judgment)
        cards += threads.filter { $0.state != .parked }.map(Spotlight.thread)
        cards += rest.map(Spotlight.judgment)
        return cards
    }

    @ViewBuilder
    private func activeWorkspace(viewportWidth: CGFloat, now: Date) -> some View {
        let history = ThinkingHistory(in: model.state, now: now)
        let cards = suggestions(history, now: now)
        let index = cards.firstIndex(where: { $0.id == spotlightID }) ?? 0
        HStack(spacing: 12) {
            Text(t("值得回看", "Worth revisiting")).font(.title3.weight(.semibold))
            if cards.count > 1 {
                Button(t("换一个", "Next")) {
                    spotlightID = cards[(index + 1) % cards.count].id
                }.buttonStyle(.borderless).font(.callout)
            }
            Spacer()
            ThinkingQuietStatusBar()
            Menu {
                Button(t("对照历史记录推敲想法", "Compare with past notes")) { showsBench = true }
            } label: {
                Label(t("写下想法", "Write a thought"), systemImage: "plus")
            } primaryAction: {
                writing = true
            }
            .fixedSize()
        }
        if showsBench {
            ActiveThinkingBenchCard(
                onCollapse: { showsBench = false },
                onOpenFullSheet: { draft in
                    sheetContext = ThinkingSheetContext(action: .newThought, initialText: draft)
                }
            )
        }

        if cards.isEmpty {
            emptySignalsCard(readiness: CognitionDetectors.sparseDataReadiness(in: model.state))
        } else {
            switch cards[index] {
            case .signal(let signal):
                CognitiveSignalCard(signal: signal, compact: false, onExpandToSheet: { action, draft in
                    sheetContext = ThinkingSheetContext(action: action, initialText: draft)
                }).id(signal.id)
            case .thread(let thread): revisit(thread, history: history).id(thread.id)
            case .judgment(let stance): revisitJudgment(stance, history: history).id(stance.id)
            }
        }
        ThinkingJournal(history: history, snapshotDiff: CognitionDetectors.snapshotDiff(in: model.state),
                        useTwoColumnLayout: viewportWidth >= 840) { action in
            sheetContext = ThinkingSheetContext(action: action)
        }
    }

    private func revisitJudgment(_ stance: StanceSnapshot, history: ThinkingHistory) -> some View {
        let later = history.followUps(for: stance)
        let today = Calendar.current.startOfDay(for: .now)
        let daysAgo = max(1, Calendar.current.dateComponents([.day], from: stance.day.date, to: today).day ?? 1)
        let subject = stance.subjectLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let eyebrowPrefix = later.isEmpty
            ? t("回看 \(daysAgo) 天前的判断", "Revisit a judgment from \(daysAgo)d ago")
            : t("近期有新线索", "New follow-up evidence")
        let eyebrow = subject.isEmpty ? eyebrowPrefix : "\(eyebrowPrefix) · \(subject)"

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(eyebrow)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Spacer(minLength: 8)
                if let original = stance.evidence.first {
                    Button {
                        model.openEvidenceRecord(id: original.captureID)
                    } label: {
                        HStack(spacing: 4) {
                            Text(stance.day.date.formatted(.dateTime.month().day()) + t(" · 查看来源", " · Source"))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("“\(ThinkingEvidence.display(stance.statement))”")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 740, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                if let latest = later.last {
                    Button { model.openEvidenceRecord(id: latest.captureID) } label: {
                        Text(t("后续记录 · ", "Later note · ") + ThinkingEvidence.display(latest.quote))
                            .multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(t("距离当时已经过去 \(daysAgo) 天，这件事实际推进得怎么样？当初的判断还成立吗？",
                           "\(daysAgo) days have passed. How did this play out, and does your original judgment still hold?"))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(RecallPalette.accent.opacity(0.45))
                    .frame(width: 2)
            }

            HStack(spacing: 8) {
                Button(t("与 AI 讨论", "Discuss with AI")) { model.discussJudgment(stance, later: later) }
                    .buttonStyle(.borderedProminent)
                Button(t("写下复盘", "Write a review")) { sheetContext = ThinkingSheetContext(action: .review(stance)) }
                    .buttonStyle(.bordered)
                RecallActionMenu(t("更多", "More"), size: .small) {
                    Button(t("3 天后再看", "Revisit in 3 days")) { model.deferThinkingJudgment(stance) }
                    Button(t("不再推荐", "Stop suggesting")) { model.deferThinkingJudgment(stance, days: nil) }
                    Button(t("确认判断仍成立", "Confirm still valid")) {
                        model.quickReviewJudgment(stance, verdict: t("复盘结论：仍成立", "Review: Still holds"))
                    }
                    if let original = stance.evidence.first {
                        Button(t("这不是我的观点", "Not my words")) { model.rejectThinkingAttribution(original) }
                    }
                }
                Spacer()
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if let id = stance.evidence.first?.captureID {
                model.trackThinking(.viewShown, id: id)
            }
        }
    }

    private func revisit(_ thread: CognitiveThread, history: ThinkingHistory) -> some View {
        let steps = history.timeline(thread)
        let displayQuestion = ThinkingEvidence.display(thread.question)
        let topicTitle = thread.topicIDs.first.flatMap { model.state.topicRegistry.topic(id: $0)?.title }
        let count = thread.mentionDays.count
        let label = thread.origin == .userAdded ? t("待思考", "Open question") : t("可能值得继续思考", "Worth exploring")
        let eyebrow = topicTitle.map { label + " · " + $0 } ?? label
        let key = DailyKnowledgeEngine.topicKey(displayQuestion)
        let clues = steps.dropFirst().filter {
            let text = DailyKnowledgeEngine.topicKey($0.text)
            return !text.isEmpty && text != key && !key.contains(text)
        }

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(eyebrow)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Spacer(minLength: 8)
                if let sourceEv = steps.first?.evidence ?? thread.evidence.first {
                    Button {
                        model.openEvidenceRecord(id: sourceEv.captureID)
                    } label: {
                        HStack(spacing: 4) {
                            Text((sourceEv.eventAt ?? sourceEv.recordedAt).formatted(.dateTime.month().day()) + t(" · 查看来源", " · Source"))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(displayQuestion)
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 740, alignment: .leading)

            if let last = clues.last {
                Button { model.openEvidenceRecord(id: last.evidence.captureID) } label: {
                    Text((last.evidence.eventAt ?? last.evidence.recordedAt).formatted(.dateTime.month().day()) + " · " + last.label + " · " + last.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
            } else if count > 1 {
                Text(t("你在 \(count) 个不同的日子提过这个问题。", "You raised this question on \(count) different days."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if steps.count > 1 {
                DisclosureGroup(t("相关记录 · \(steps.count)", "Related notes · \(steps.count)")) {
                    ForEach(steps) { step in
                        Button { model.openEvidenceRecord(id: step.evidence.captureID) } label: {
                            Text((step.evidence.eventAt ?? step.evidence.recordedAt).formatted(date: .abbreviated, time: .omitted) + " · " + step.text)
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).padding(.vertical, 3)
                    }
                }.font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            ThinkingThreadActions(thread: thread, steps: steps) { sheetContext = ThinkingSheetContext(action: $0) }
                .padding(.top, 4)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func emptySignalsCard(readiness: (isReady: Bool, recordedDays: Int, estimatedDaysRemaining: Int)) -> some View {
        let targetDays = max(3, readiness.recordedDays + readiness.estimatedDaysRemaining)
        let progress = min(1.0, Double(readiness.recordedDays) / Double(max(1, targetDays)))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(RecallPalette.accent)
                Text(readiness.isReady
                     ? t("今天暂时没有新的发现。可以从上方写下此刻的想法，或在下方翻看历史记录。", "No new insights today. Capture a thought above or browse your journal below.")
                     : t("正在积累跨日记录（已记录 \(readiness.recordedDays) / \(targetDays) 天）", "Building cross-day context (\(readiness.recordedDays) / \(targetDays) days)"))
                    .font(.callout.weight(readiness.isReady ? .regular : .medium))
                    .foregroundStyle(readiness.isReady ? RecallPalette.secondary : RecallPalette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            if !readiness.isReady {
                ProgressView(value: progress)
                    .tint(RecallPalette.accent)
                Text(t("不同日期的记录能相互印证后，这里会自动浮现值得再想一次的问题与前后判断变化。现在也可以随时在上方记下你的想法。", "Once records span multiple days, Recall will surface recurring questions and shifts in judgment. You can jot down a thought above anytime."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .recallSurface(padding: 14)
    }
}

// MARK: - Active Thinking Bench (Live Local Mirror + Explicit Critique)

private struct ActiveThinkingBenchCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let onCollapse: () -> Void
    let onOpenFullSheet: (String) -> Void

    @State private var draft = ""
    @State private var reflection = ThoughtReflectionContext(query: "")
    @State private var critique: ThoughtCritiqueResult?
    @State private var isCritiquing = false
    @State private var isSaving = false

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "lightbulb.max")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(t("记下正在想的事", "Thinking through something"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)
                Spacer()
                Button {
                    onOpenFullSheet(draft)
                } label: {
                    Label(t("大窗口编辑", "Full editor"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        onCollapse()
                    }
                } label: {
                    Label(t("收起", "Collapse"), systemImage: "chevron.up")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 54, maxHeight: 110)
                    .padding(6)
                if draft.isEmpty {
                    Text(t("写下你正在纠结的方案、判断或取舍（例如：要不要拆模块、先不上线的原因…），下方会实时对照你的历史原则与原话", "Jot down a live decision or tradeoff — Recall mirrors matching past principles, topic status, and quotes locally…"))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary.opacity(0.65))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))
            .onChange(of: draft) { _, next in
                critique = nil
                let cleaned = next.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.count >= 2 {
                    reflection = model.reflectionContext(for: cleaned)
                } else {
                    reflection = ThoughtReflectionContext(query: "")
                }
            }

            // 毫秒级纯本地历史对照区
            if !reflection.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("本地历史镜子（零网络，实时匹配）", "Local historical mirror (offline)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)

                    if !reflection.matchingPrinciples.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t("关于我 · 相关原则与目标", "About Me · Principles & goals"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RecallPalette.accent)
                            ForEach(reflection.matchingPrinciples.prefix(3)) { claim in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(AboutMeCategoryFilter.badge(for: claim))
                                        .font(.caption2)
                                        .foregroundStyle(RecallPalette.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(RecallPalette.selected, in: Capsule())
                                    Text(claim.content)
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.text)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }

                    if !reflection.relatedTopics.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t("关联主题现状", "Related topic status"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            ForEach(reflection.relatedTopics) { anchor in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(anchor.statusLabel)
                                        .font(.caption2)
                                        .foregroundStyle(RecallPalette.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(RecallPalette.surface, in: Capsule())
                                    Text(anchor.title + " — " + anchor.lastSummary)
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.text)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }

                    if !reflection.relatedEvidences.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t("你过去写过的相关原话", "Your related past notes"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            ForEach(reflection.relatedEvidences.prefix(3)) { hit in
                                Button {
                                    model.openEvidenceRecord(id: hit.evidence.captureID)
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: "quote.opening")
                                            .font(.caption2)
                                            .foregroundStyle(RecallPalette.accent)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(hit.evidence.quote)
                                                .font(.caption)
                                                .foregroundStyle(RecallPalette.text)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            Text((hit.topicTitle.map { "\($0) · " } ?? "") + (hit.evidence.eventAt ?? hit.evidence.recordedAt).formatted(date: .abbreviated, time: .omitted))
                                                .font(.caption2)
                                                .foregroundStyle(RecallPalette.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(6)
                                    .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(10)
                .background(RecallPalette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border.opacity(0.7), lineWidth: 1))
            }

            // 用户明确触发的推演结果
            if let critique {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: critique.usedModel ? "sparkles" : "text.magnifyingglass")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                        Text(critique.usedModel
                             ? t("对照历史推演（已核验原文依据）", "History-grounded critique (verified quotes)")
                             : t("本地历史结构化对照（未调用模型）", "Local history comparison (offline)"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                        Spacer()
                        Button(t("收起", "Hide")) { self.critique = nil }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Text(critique.summary)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(t("值得留意的张力：", "Key tension: ") + critique.tensionOrBlindSpot)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(t("最小下一步：", "Smallest next step: ") + critique.suggestedNextStep)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.accent.opacity(0.4), lineWidth: 1))
            }

            HStack(spacing: 8) {
                Button {
                    runCritique()
                } label: {
                    if isCritiquing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            model.canRunModelReflection
                                ? t("对照历史挑刺", "Pressure-test vs history")
                                : t("本地对照检查", "Check vs local history"),
                            systemImage: "sparkles"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isCritiquing || trimmedDraft.count < 4)

                Button(t("存为判断", "Save judgment")) {
                    saveThought(mode: .thoughtOrStance)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSaving || trimmedDraft.count < 2)

                Button(t("留待以后再想", "Save question")) {
                    saveThought(mode: .openQuestion)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSaving || trimmedDraft.count < 2)

                if trimmedDraft.count >= 4 {
                    Button(t("去问一问深挖", "Explore in Ask")) {
                        model.openAskWithPrompt(trimmedDraft)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                }

                Spacer()
            }
        }
        .recallSurface(padding: 16)
    }

    private func runCritique() {
        let query = trimmedDraft
        guard query.count >= 4, !isCritiquing else { return }
        isCritiquing = true
        let ctx = reflection.query == query ? reflection : model.reflectionContext(for: query)
        reflection = ctx
        Task {
            let result = await model.runThoughtCritique(draft: query, context: ctx)
            critique = result
            isCritiquing = false
        }
    }

    private func saveThought(mode: CognitionThoughtInput.Mode) {
        let query = trimmedDraft
        guard query.count >= 2, !isSaving else { return }
        isSaving = true
        let matchedTopicID = reflection.relatedTopics.first?.id
        Task {
            let ok = await model.submitCognitionThought(CognitionThoughtInput(
                mode: mode,
                text: query,
                topicID: matchedTopicID
            ))
            isSaving = false
            if ok {
                draft = ""
                reflection = ThoughtReflectionContext(query: "")
                critique = nil
            }
        }
    }
}

// MARK: - Signal Card (Shared by ThinkingView & TodayOverview)

struct CognitiveSignalCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let signal: CognitiveSignal
    let compact: Bool
    let onExpandToSheet: (ThinkingSheetContext.ActionType, String) -> Void
    var onOpenThinkingTab: (() -> Void)? = nil

    @State private var showsDetails = false
    @State private var isReplyingInline = false
    @State private var inlineAction: ThinkingSheetContext.ActionType?
    @State private var inlineText = ""
    @State private var isSubmittingInline = false
    @FocusState private var inlineFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: signal.kind.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(signal.insight == nil ? t("记录中的线索", "From your records") : t("模型分析 · 已核对引文", "Model analysis · quotes checked"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Spacer()
                if compact, let onOpenThinkingTab {
                    Button(t("查看全部", "All")) { onOpenThinkingTab() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }

            Text(signal.displayTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
                .fixedSize(horizontal: false, vertical: true)

            Text(ThinkingEvidence.display(signal.body))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 700, alignment: .leading)

            let reflection = signal.reflection
            if !compact && !reflection.interpretation.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("一种可能的解释", "A possible interpretation"))
                        .font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.accent)
                    Text(reflection.interpretation)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(RecallPalette.accent.opacity(0.45)).frame(width: 2) }
            }

            Text(signal.targetGoalClaimID == nil ? reflection.prompt : t("这个目标现在还重要吗？", "Is this goal still important?"))
                .font(.callout.weight(.medium))
                .foregroundStyle(RecallPalette.text)
                .fixedSize(horizontal: false, vertical: true)

            // 展开依据、反证与原因说明
            DisclosureGroup(
                isExpanded: $showsDetails,
                content: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(signal.kind.title + " · " + signal.whyShown)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)

                        ForEach(Array(signal.evidence.enumerated()), id: \.offset) { _, ev in
                            evidenceRow(ev, isCounter: false)
                        }
                        if !signal.counterEvidence.isEmpty {
                            Text(t("同时存在的其他记录（进展/反证）：", "Other records in the same window:"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.secondary)
                                .padding(.top, 2)
                            ForEach(Array(signal.counterEvidence.enumerated()), id: \.offset) { _, ev in
                                evidenceRow(ev, isCounter: true)
                            }
                        }
                    }
                    .padding(.top, 6)
                },
                label: {
                    let days = Set(signal.evidence.map { LocalDay($0.eventAt ?? $0.recordedAt) }).count
                    let count = Set(signal.evidence.map(\.captureID)).count
                    Text(t("查看相关记录 · \(count) 条记录 · \(days) 天", "Evidence · \(count) records · \(days) days"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            )

            HStack(spacing: 8) {
                if let id = signal.targetGoalClaimID,
                   let goal = model.state.memoryKnowledge.claims.first(where: { $0.id == id && $0.kind == .goal }) {
                    GoalReviewActions(goal: goal) { _ in beginInlineReply(.updateGoal(signal)) }
                } else {
                    Button(t("与 AI 讨论", "Discuss with AI")) { model.openAskWithSignalContext(signal) }
                        .buttonStyle(.borderedProminent)
                    Button(t("写下想法", "Write a thought")) { beginInlineReply(.note(signal)) }
                        .buttonStyle(.bordered)
                }
                cardMenu
            }
            .controlSize(.small)
            .padding(.top, 2)

            if isReplyingInline, let activeAction = inlineAction {
                inlineReplyComposer(for: activeAction)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .recallSurface(padding: 16)
        .animation(.easeInOut(duration: 0.18), value: isReplyingInline)
        .onAppear {
            if signal.presentedAt == nil || signal.deferredUntil != nil {
                model.markCognitiveSignalSeen(signal.id)
            }
        }
    }

    private var cardMenu: some View {
        Menu {
            Button(t("3 天内不再显示", "Hide for 3 days")) { model.deferThinkingSignal(signal) }
            Button(t("记下结论", "Record conclusion")) { beginInlineReply(.answerSignal(signal)) }
            if signal.kind == .stanceShift {
                Button(t("确认变化并记下原因", "Confirm change")) { beginInlineReply(.confirmStanceShift(signal)) }
            }
            if signal.targetGoalClaimID != nil {
                Button(t("与 AI 讨论", "Discuss with AI")) { model.openAskWithSignalContext(signal) }
                Button(t("写下想法", "Write a thought")) { beginInlineReply(.note(signal)) }
            }
            if signal.kind == .openLoop, let tid = signal.threadIDs.first {
                Button(t("一个月后再看", "Park for 30 days")) { model.parkCognitiveThread(tid, days: 30) }
            }
            Button(t("转成提醒", "Create reminder")) { model.convertSignalToReminder(signal) }
            Button(t("这个问题已解决", "Resolved")) { model.markCognitiveSignalMovedOn(signal) }
            Divider()
            Button(SignalFeedbackChoice.helpful.title) { model.submitSignalFeedback(signal, choice: .helpful) }
            Button(SignalFeedbackChoice.known.title) { model.submitSignalFeedback(signal, choice: .known) }
            Button(SignalFeedbackChoice.unrelated.title) { model.submitSignalFeedback(signal, choice: .unrelated) }
            Button(SignalFeedbackChoice.lessOften.title) { model.submitSignalFeedback(signal, choice: .lessOften) }
            Menu(t("这不是我的观点", "Not my words")) {
                ForEach(Array(signal.evidence.enumerated()), id: \.offset) { _, ev in
                    if ev.speaker == "user" {
                        Button(String(ThinkingEvidence.display(ev.quote).prefix(40))) { model.rejectThinkingAttribution(ev) }
                    }
                }
            }
            Button(SignalFeedbackChoice.inaccurate.title) { model.submitSignalFeedback(signal, choice: .inaccurate) }
            Divider()
            Button(SignalFeedbackChoice.disableKind.title, role: .destructive) { model.submitSignalFeedback(signal, choice: .disableKind) }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(RecallPalette.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(t("更多操作与评价", "More actions & rating"))
    }

    private func beginInlineReply(_ action: ThinkingSheetContext.ActionType) {
        if isReplyingInline && inlineAction == action {
            cancelInlineReply()
            return
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            inlineAction = action
            inlineText = ""
            isReplyingInline = true
        }
        inlineFocused = true
    }

    private func cancelInlineReply() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isReplyingInline = false
            inlineAction = nil
            inlineText = ""
        }
        inlineFocused = false
    }

    private func inlineHeaderTitle(for action: ThinkingSheetContext.ActionType) -> String {
        switch action {
        case .confirmStanceShift:
            return t("记下改变判断的原因", "Note why your view changed")
        case .updateGoal:
            return t("输入新的主线目标", "Enter updated primary goal")
        case .note:
            return t("只记录想法，保留原问题", "Save a thought and keep the question open")
        default:
            return t("记下结论并结束这次讨论", "Record a conclusion and close this discussion")
        }
    }

    private func inlinePlaceholder(for action: ThinkingSheetContext.ActionType) -> String {
        switch action {
        case .confirmStanceShift:
            return t("例如：实测后发现本地模型在结构化提示词下准确率已达要求…", "e.g., Local model accuracy proved sufficient after testing…")
        case .updateGoal:
            return t("例如：接下来两周优先收尾家装选材，之后再推进发布…", "e.g., Focus on finishing X over the next two weeks…")
        default:
            return t("简短写下你现在的想法或结论…", "Jot down your thought or conclusion…")
        }
    }

    @ViewBuilder
    private func inlineReplyComposer(for action: ThinkingSheetContext.ActionType) -> some View {
        let canSubmit = !isSubmittingInline && inlineText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Text(inlineHeaderTitle(for: action))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button {
                    let draft = inlineText
                    cancelInlineReply()
                    onExpandToSheet(action, draft)
                } label: {
                    Label(t("展开大窗口编辑", "Expand editor"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $inlineText)
                    .font(.callout)
                    .focused($inlineFocused)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 68, maxHeight: 120)
                    .padding(6)
                if inlineText.isEmpty {
                    Text(inlinePlaceholder(for: action))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary.opacity(0.65))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))

            HStack(spacing: 8) {
                Text(t("⌘↩ 快捷提交", "⌘↩ to submit"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button(t("取消", "Cancel")) {
                    cancelInlineReply()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSubmittingInline)

                Button(t("保存", "Save")) {
                    submitInlineReply(action)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmit)
            }
        }
        .padding(.top, 4)
    }

    private func submitInlineReply(_ action: ThinkingSheetContext.ActionType) {
        let trimmed = inlineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSubmittingInline, trimmed.count >= 2 else { return }
        isSubmittingInline = true
        Task {
            let ok: Bool
            switch action {
            case .note(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .thoughtOrStance, text: trimmed, topicID: sig.topicIDs.first, threadID: sig.threadIDs.first))
            case .answerSignal(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .signalAnswer,
                    text: trimmed,
                    topicID: sig.topicIDs.first,
                    threadID: sig.threadIDs.first,
                    signalID: sig.id
                ))
            case .confirmStanceShift(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .stanceChangeConfirmation,
                    text: trimmed,
                    topicID: sig.topicIDs.first,
                    signalID: sig.id,
                    oldStanceID: sig.stanceIDs.first,
                    newStanceID: sig.stanceIDs.count >= 2 ? sig.stanceIDs.last : nil
                ))
            case .updateGoal(let sig):
                ok = await model.updateGoalFromDriftSignal(sig, newGoalText: trimmed)
            default:
                ok = false
            }
            isSubmittingInline = false
            if ok {
                cancelInlineReply()
            }
        }
    }

    private func evidenceRow(_ ev: MemoryEvidence, isCounter: Bool) -> some View {
        let excerpt = signal.insight?.citations.first(where: { ev.quote.contains($0) })
        return Button {
            model.openEvidenceRecord(id: ev.captureID)
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isCounter ? "arrow.triangle.branch" : "quote.opening")
                    .font(.caption2)
                    .foregroundStyle(isCounter ? RecallPalette.warning : RecallPalette.accent)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ThinkingEvidence.display(excerpt ?? ev.quote))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                    let role = ev.speaker == "user" ? t("本人", "You") : t("引用资料", "Reference")
                    Text(role + " · " + (ev.eventAt ?? ev.recordedAt).formatted(date: .abbreviated, time: .omitted) + (ev.sourceApp.map { " · \($0)" } ?? ""))
                        .font(.caption2)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
}

struct TodayCognitiveSignalCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let signal: CognitiveSignal
    @State private var sheetContext: ThinkingSheetContext?

    var body: some View {
        CognitiveSignalCard(
            signal: signal,
            compact: true,
            onExpandToSheet: { action, draft in
                sheetContext = ThinkingSheetContext(action: action, initialText: draft)
            },
            onOpenThinkingTab: { model.openThinkingWorkspace() }
        )
        .id(signal.id)
        .sheet(item: $sheetContext) { ctx in
            ThoughtComposerSheet(context: ctx)
                .environmentObject(model)
        }
        .onAppear {
            model.runCognitionIfNeeded()
        }
    }
}

// MARK: - In-the-Moment Echo Banner (Pure Local, Auto-Dismissing after 8s)

struct EchoToastBanner: View {
    let echo: CognitionEcho
    let onApply: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RecallPalette.accent)

            Text(echo.message)
                .font(.subheadline)
                .foregroundStyle(RecallPalette.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Button(echo.actionTitle) {
                onApply()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(t("忽略", "Dismiss")) {
                onDismiss()
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: 680)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
        .shadow(color: RecallPalette.shadow.opacity(0.16), radius: 14, y: 6)
    }
}

// MARK: - Composer Sheet (Record Thought / Question / Signal Answer / Stance Reason / Goal Update)

struct ThoughtComposerSheet: View {
    private enum ReviewVerdict: String, CaseIterable {
        case stillHolds
        case revised
        case pending

        var label: String {
            switch self {
            case .stillHolds: t("仍成立", "Still holds")
            case .revised: t("已修正", "Revised")
            case .pending: t("待验证", "Still testing")
            }
        }
    }

    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    var context: ThinkingSheetContext = ThinkingSheetContext(action: .newThought)
    var discussion: String? = nil
    var onSaved: (() -> Void)? = nil
    @State private var closesThread = false
    @State private var saveFailed = false
    @FocusState private var writing: Bool
    @State private var noteMode: CognitionThoughtInput.Mode = .openQuestion
    @State private var topicTitle = ""
    @State private var selectedVerdict: ReviewVerdict? = nil
    @State private var text = ""
    @State private var isSaving = false

    private var isReviewAction: Bool {
        if case .review = context.action { return true }
        return false
    }

    private var composedReviewText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let verdict = selectedVerdict else { return trimmed }
        if trimmed.isEmpty {
            return t("复盘结论：\(verdict.label)", "Review: \(verdict.label)")
        }
        return t("复盘结论：\(verdict.label) — \(trimmed)", "Review: \(verdict.label) — \(trimmed)")
    }

    private var canSave: Bool {
        if isSaving { return false }
        if isReviewAction {
            return selectedVerdict != nil || text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    private var titleText: String {
        switch context.action {
        case .newThought: return t("记下一个想法或问题", "Record a Thought or Question")
        case .note: return t("记下想法", "Add a thought")
        case .review: return t("回看当时的判断", "Review a judgment")
        case .answerSignal: return t("记下结论", "Record conclusion")
        case .confirmStanceShift: return t("记下改变判断的原因", "Record Why Your View Changed")
        case .updateGoal: return t("调整目标", "Update Primary Goal")
        case .promotePrinciple: return t("收入「关于我」原则与经验", "Save to About Me")
        case .threadNote: return t("写下想法", "Write a thought")
        case .answerThread: return t("记下问题结论", "Record Conclusion")
        }
    }

    private var promptSubtitle: String {
        switch context.action {
        case .newThought:
            return t("写下的问题或判断会单独保存，用于每日回顾和整理想法。", "Saved as an explicit personal record for reviews and thinking threads.")
        case .review(let stance):
            return stance.statement + "\n\n" + t("后来发生了什么？哪些预期得到支持，哪些需要修正？下次会怎么选？", "What happened? Which expectations held up, and what would you do next time?")
        case .note(let sig), .answerSignal(let sig):
            return sig.displayTitle + " — " + sig.reflection.prompt
        case .confirmStanceShift(let sig):
            return sig.body + " " + t("原因会和这次决定一起保存在主题里。", "Saved into the topic's Decision Log.")
        case .updateGoal(let sig):
            return sig.body + " " + t("新目标会替代旧目标，并保留历史版本。", "Supersedes the previous goal while preserving history.")
        case .promotePrinciple:
            return t("只有适用于以后任务的做法才需要保存。可以先补充适用范围，再确认收入「关于我」。", "Save only if this applies to future tasks. Add any limits before confirming.")
        case .threadNote(let thread), .answerThread(let thread):
            return thread.question
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(titleText).font(.title3.bold())
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }
            }

            Text(promptSubtitle)
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                if let discussion {
                    Text(t("AI 回复摘录 · 仅供参考", "AI excerpt · for reference")).font(.caption.weight(.medium))
                    ScrollView {
                        Text(discussion).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 82)
                }
                if case .threadNote = context.action {
                    Toggle(t("作为结论保存并标记已解决", "Save as conclusion and resolve"), isOn: $closesThread)
                }
                if case .answerThread = context.action {
                    Text(t("保存后将标记为已解决，可在「全部」中回看。", "Saving resolves this question. Find it in All."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }

            if case .newThought = context.action {
                Picker(t("类型", "Type"), selection: $noteMode) {
                    Text(t("正在思考的问题", "Open Question")).tag(CognitionThoughtInput.Mode.openQuestion)
                    Text(t("判断 / 想法 / 假设", "Judgment or Thought")).tag(CognitionThoughtInput.Mode.thoughtOrStance)
                }
                .pickerStyle(.segmented)

                TextField(t("关联主题名称（可选，如 Recall 认知服务）", "Related topic (optional)"), text: $topicTitle)
                    .textFieldStyle(.roundedBorder)
            }

            if isReviewAction {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("现在怎么看？可选", "Your verdict (optional)"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    HStack(spacing: 8) {
                        ForEach(ReviewVerdict.allCases, id: \.self) { verdict in
                            let selected = selectedVerdict == verdict
                            Button {
                                selectedVerdict = selected ? nil : verdict
                            } label: {
                                Text(verdict.label)
                                    .font(.caption.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.text)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        selected ? RecallPalette.selected : RecallPalette.surface,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            selected ? RecallPalette.accent.opacity(0.6) : RecallPalette.border,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .focused($writing)
                    .font(.body)
                    .frame(minHeight: isReviewAction ? 92 : 120)
                    .padding(6)
                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))
                if isReviewAction && text.isEmpty {
                    Text(t("补充一句原因或下次做法（可选）…", "Optional note on why or what you'd do next…"))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary.opacity(0.7))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }

            HStack {
                Spacer()
                if saveFailed {
                    Text(t("保存失败，请检查内容后重试", "Could not save. Check your text and retry."))
                        .font(.caption).foregroundStyle(RecallPalette.warning)
                }
                Button(isReviewAction ? t("保存复盘", "Save review") : t("保存记录", "Save")) {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(RecallPalette.background)
        .onAppear {
            writing = true
            if text.isEmpty && !context.initialText.isEmpty {
                text = context.initialText
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let ok: Bool
            switch context.action {
            case .newThought:
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: noteMode,
                    text: text,
                    topicTitle: topicTitle.isEmpty ? nil : topicTitle
                ))
            case .review(let stance):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .decisionReview, text: composedReviewText, topicID: stance.topicID, oldStanceID: stance.id))
            case .note(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .thoughtOrStance, text: text, topicID: sig.topicIDs.first, threadID: sig.threadIDs.first))
            case .answerSignal(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .signalAnswer,
                    text: text,
                    topicID: sig.topicIDs.first,
                    threadID: sig.threadIDs.first,
                    signalID: sig.id
                ))
            case .confirmStanceShift(let sig):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .stanceChangeConfirmation,
                    text: text,
                    topicID: sig.topicIDs.first,
                    signalID: sig.id,
                    oldStanceID: sig.stanceIDs.first,
                    newStanceID: sig.stanceIDs.count >= 2 ? sig.stanceIDs.last : nil
                ))
            case .updateGoal(let sig):
                ok = await model.updateGoalFromDriftSignal(sig, newGoalText: text)
            case .promotePrinciple(let sig):
                ok = await model.promotePrincipleFromSignal(sig, statement: text)
            case .threadNote(let thread):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: closesThread ? .signalAnswer : .thoughtOrStance, text: text, topicID: thread.topicIDs.first, threadID: thread.id))
            case .answerThread(let thread):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .signalAnswer,
                    text: text,
                    topicID: thread.topicIDs.first,
                    threadID: thread.id
                ))
            }
            isSaving = false
            saveFailed = !ok
            if ok {
                onSaved?()
                dismiss()
            }
        }
    }
}

// MARK: - Topic Detail Components: Re-entry Brief & Stance Evolution (Decision Log)

struct TopicReentryBriefCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicID: String
    let brief: ReentryBrief

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    brief.previousVisit == nil ? t("继续跟进", "Resume") : t("距上次查看 \(brief.idleDays) 天", "\(brief.idleDays) days since last visit"),
                    systemImage: "arrow.uturn.forward.circle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RecallPalette.accent)
                Spacer()
                Button {
                    model.dismissReentryBrief(for: topicID)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)
            }


            if !brief.openThreads.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("仍未决的问题：", "Still open questions:"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    ForEach(brief.openThreads) { thread in
                        Button("• " + thread.question) {
                            if let id = thread.evidence.first?.captureID { model.openEvidenceRecord(id: id) }
                        }.buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.text)
                    }
                }
            }

            if !brief.priorStances.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("此前的判断与前提：", "Prior stances:"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    ForEach(brief.priorStances) { stance in
                        Button("• [\(stance.day.month)/\(stance.day.day)] " + stance.statement) {
                            if let id = stance.evidence.first?.captureID { model.openEvidenceRecord(id: id) }
                        }.buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.text)
                            .lineLimit(2)
                    }
                }
            }

        }
    }
}

struct TopicStanceTimelineCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicUUID: UUID?
    let topicTitle: String

    @State private var expandedTopic: String?

    private var stances: [StanceSnapshot] {
        guard model.state.cognition.settings.enabled, !model.state.cognition.stances.isEmpty else { return [] }
        let normTitle = DailyKnowledgeEngine.topicKey(topicTitle)
        let matching = model.state.cognition.stances.filter { stance in
            if let topicUUID, let linked = stance.topicID { return linked == topicUUID }
            return DailyKnowledgeEngine.topicKey(stance.subjectLabel) == normTitle
        }
        guard !matching.isEmpty else { return [] }
        let allowedIDs = Set(EvidenceAccess.records(model.state).map(\.id))
        return matching.filter { stance in
            !stance.evidence.isEmpty && stance.evidence.allSatisfy { $0.speaker == "user" } &&
                Set(stance.sourceIDs).isSubset(of: allowedIDs) && ThinkingEvidence.isDisplayableStance(stance)
        }.sorted { $0.day.sortKey == $1.day.sortKey ? $0.createdAt > $1.createdAt : $0.day.sortKey > $1.day.sortKey }
    }

    var body: some View {
        let items = stances
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(items.count == 1
                     ? t("观点记录 · 1", "Key judgment · 1")
                     : t("历次判断 · \(items.count)", "Judgments · \(items.count)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                let key = topicUUID?.uuidString ?? topicTitle
                if items.count > 3 {
                    Button(expandedTopic == key ? t("收起", "Show less") : t("查看全部 \(items.count) 条判断", "All \(items.count) judgments")) {
                        expandedTopic = expandedTopic == key ? nil : key
                    }.buttonStyle(.borderless).font(.caption)
                }
                ForEach(items.prefix(expandedTopic == key ? items.count : 3)) { stance in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: String(format: "%04d-%02d-%02d", stance.day.year, stance.day.month, stance.day.day))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(RecallPalette.secondary)
                            Text(stance.kind.title)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(RecallPalette.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(RecallPalette.selected, in: Capsule())
                            if stance.supersededBy != nil {
                                Text(t("已更新判断", "Superseded"))
                                    .font(.caption2)
                                    .foregroundStyle(RecallPalette.warning)
                            }
                            Spacer()
                            if let cid = stance.evidence.first?.captureID {
                                Button {
                                    model.openEvidenceRecord(id: cid)
                                } label: {
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(RecallPalette.accent)
                                }
                                .buttonStyle(.plain)
                                .help(t("查看来源", "View source"))
                                .accessibilityLabel(t("查看来源", "View source"))
                            }
                        }
                        Text(stance.statement)
                            .font(.caption)
                            .foregroundStyle(stance.supersededBy == nil ? RecallPalette.text : RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let reason = stance.changeReason, !reason.isEmpty {
                            Text(t("改变原因：", "Why it changed: ") + reason)
                                .font(.caption2)
                                .foregroundStyle(RecallPalette.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .id(topicUUID?.uuidString ?? topicTitle)
        }
    }
}

// MARK: - Thinking: Focus Filter & Rolling 30-Day Focus Shift Card

struct ThinkingFocusFilter: Equatable {
    let key: String
    let title: String
    let targetTopicID: String?
    let subtopics: [String]

    init(item: CognitiveSnapshotDiff.ShareDelta) {
        self.key = item.id
        self.title = item.title
        self.targetTopicID = item.targetTopicID
        self.subtopics = item.subtopics
    }

    func matches(topicID: UUID?, label: String?, registry: TopicRegistry) -> Bool {
        if let topicID {
            let candidate = "topic:\(topicID.uuidString)"
            if targetTopicID == candidate { return true }
            if let topic = registry.topic(id: topicID) {
                if let parentID = topic.parentID, targetTopicID == "topic:\(parentID.uuidString)" { return true }
                if matchesLabel(topic.title) { return true }
                if let parentID = topic.parentID, let parent = registry.topic(id: parentID), matchesLabel(parent.title) {
                    return true
                }
            }
        }
        if let label, matchesLabel(label) { return true }
        return false
    }

    func matches(stance: StanceSnapshot, registry: TopicRegistry) -> Bool {
        matches(topicID: stance.topicID, label: stance.subjectLabel, registry: registry)
    }

    func matches(thread: CognitiveThread, registry: TopicRegistry) -> Bool {
        for tid in thread.topicIDs {
            if matches(topicID: tid, label: nil, registry: registry) { return true }
        }
        return matches(topicID: nil, label: thread.question, registry: registry)
    }

    private func matchesLabel(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let foldedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        if !foldedTitle.isEmpty && (folded == foldedTitle || folded.hasPrefix(foldedTitle)) {
            return true
        }
        return subtopics.contains { sub in
            let foldedSub = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return !foldedSub.isEmpty && folded.contains(foldedSub)
        }
    }
}

struct RollingFocusShiftCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let history: ThinkingHistory
    let diff: CognitiveSnapshotDiff?
    var selectedFocus: ThinkingFocusFilter? = nil
    var onSelectFocus: ((ThinkingFocusFilter?) -> Void)? = nil
    @State private var showAll = false

    var body: some View {
        let comparison = history.latestChange
        if let diff {
            let items = diff.shareDeltas
            let maxShare = max(items.map(\.currentShare).max() ?? 0.01, 0.01)
            let scaleCeiling = max(0.5, min(1.0, maxShare * 1.25))
            let hasReliablePrevious = (diff.previous?.recordedDays ?? 0) >= 5 && (diff.previous?.totalEntryCount ?? 0) >= 15
            let visibleItems = showAll ? items : Array(items.prefix(3))
            let hasMore = items.count > 3 || !diff.current.droppedFocuses.isEmpty
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(
                        t("近期发现", "Recent findings"),
                        systemImage: "chart.bar.xaxis"
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)

                    Spacer(minLength: 6)

                    Text(compactSampleSummary(for: diff))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                }

                repeatedQuestion
                if let practice = history.recentPractice, practice.thread.id != repeated?.id {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t("你又回到了这个问题", "You returned to this question"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                        Text(ThinkingEvidence.display(practice.thread.question))
                            .font(.callout)
                            .foregroundStyle(RecallPalette.text)
                        Button { model.openEvidenceRecord(id: practice.evidence.captureID) } label: {
                            Label(ThinkingEvidence.display(practice.evidence.quote), systemImage: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }.buttonStyle(.plain)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
                }

                if let comparison {
                    change(before: comparison.before, after: comparison.after)
                }

                            if let top = items.first, top.currentShare > 0 {
                                let pct = Int((top.currentShare * 100).rounded())
                                let delta = pct - Int((top.previousShare * 100).rounded())
                                Text(t("近 30 天，「\(top.title)」占记录的 \(pct)%。", "In the past 30 days, \(top.title) accounted for \(pct)% of notes.") +
                                     (hasReliablePrevious && delta != 0 ? t("较前 30 天\(delta > 0 ? "增加" : "减少")了 \(abs(delta)) 个百分点。", " \(abs(delta)) percentage points \(delta > 0 ? "higher" : "lower") than the previous period.") : ""))
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visibleItems) { item in
                        focusRow(item, hasPrevious: hasReliablePrevious, scaleCeiling: scaleCeiling, showsSubtopics: showAll)
                    }
                }

                if showAll, !diff.current.droppedFocuses.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(t("较前 30 天减少：", "Less active vs. prior 30d: "))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                        Text(diff.current.droppedFocuses.joined(separator: "、"))
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }

                Divider()
                    .opacity(0.6)

                HStack(alignment: .center, spacing: 8) {
                    Text(hasReliablePrevious
                         ? t("占比变化对比前 30 天", "Compared with prior 30 days")
                         : t("近 30 天 · 按记录条数", "Last 30 days · by note count"))
                        .font(.caption2)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if hasMore {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showAll.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(showAll ? t("收起", "Less") : t("全部 \(items.count) 项", "All \(items.count)"))
                                Image(systemName: showAll ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .recallSurface(padding: 16)
        } else if comparison != nil || repeated != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text(t("近期发现", "Recent findings")).font(.headline)
                repeatedQuestion
                if let comparison { change(before: comparison.before, after: comparison.after) }
            }.recallSurface(padding: 16)
        }
        }

        private var repeated: CognitiveThread? {
            history.pendingQuestions.first {
            $0.mentionDays.count > 1 && ($0.lastMentionDate ?? $0.updatedAt) >= Date.now.addingTimeInterval(-30 * 86400)
        }
        }

        @ViewBuilder private var repeatedQuestion: some View {
            if let thread = repeated, let ev = thread.evidence.last {
                let days = thread.mentionDays.count
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("在 \(days) 个不同的日子提过", "Mentioned on \(days) days"))
                        .font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.accent)
                    Button { model.openEvidenceRecord(id: ev.captureID) } label: {
                        Label(ThinkingEvidence.display(thread.question), systemImage: "arrow.up.right")
                            .font(.callout).multilineTextAlignment(.leading).lineLimit(3)
                    }.buttonStyle(.plain)
                }
            }
        }

    private func change(before: StanceSnapshot, after: StanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("你确认过的观点变化", "A change you confirmed"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.accent)
            ForEach([before, after]) { view in
                if let evidence = view.evidence.first {
                    Button { model.openEvidenceRecord(id: evidence.captureID) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(view.day.date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(RecallPalette.secondary)
                            Text(view.statement)
                                .font(.caption)
                                .foregroundStyle(RecallPalette.text)
                                .multilineTextAlignment(.leading)
                        }
                    }.buttonStyle(.plain)
                }
            }
            if let reason = before.changeReason, let id = before.changeReasonSourceID {
                Button { model.openEvidenceRecord(id: id) } label: {
                    Text(t("当时的原因 · ", "Reason · ") + reason)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                        .multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func compactSampleSummary(for diff: CognitiveSnapshotDiff) -> String {
        let days = diff.current.recordedDays
        let entries = diff.current.totalEntryCount
        if days > 0 && entries > 0 {
            return t("\(days) 天 · \(entries) 条", "\(days)d · \(entries)")
        }
        return t("仅本人记录", "Personal only")
    }

    private func reflectionSummary(for filter: ThinkingFocusFilter, share: Double) -> String? {
        let registry = model.state.topicRegistry
        let jCount = history.journalJudgments.filter { filter.matches(stance: $0, registry: registry) }.count
        let qCount = history.pendingQuestions.filter { filter.matches(thread: $0, registry: registry) }.count
        if jCount > 0 && qCount > 0 {
            return t("\(jCount) 条判断 · \(qCount) 个问题", "\(jCount) judgments · \(qCount) open")
        }
        if jCount > 0 {
            return t("\(jCount) 条判断", "\(jCount) judgments")
        }
        if qCount > 0 {
            return t("\(qCount) 个待想清的问题", "\(qCount) open questions")
        }
        return nil
    }

    @ViewBuilder
    private func focusRow(_ item: CognitiveSnapshotDiff.ShareDelta, hasPrevious: Bool, scaleCeiling: Double, showsSubtopics: Bool) -> some View {
        let filter = ThinkingFocusFilter(item: item)
        let isSelected = selectedFocus?.key == filter.key
        let reflectionCue = reflectionSummary(for: filter, share: item.currentShare)

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        onSelectFocus?(isSelected ? nil : filter)
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.text)
                                .lineLimit(1)
                            if showsSubtopics, !item.subtopics.isEmpty {
                                Text(t("含 ", "Includes ") + item.subtopics.joined(separator: "、"))
                                    .font(.caption2)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .lineLimit(1)
                            } else if let reflectionCue {
                                Text(reflectionCue)
                                    .font(.caption2)
                                    .foregroundStyle(RecallPalette.secondary.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 5) {
                            Text(compactMetricsLabel(for: item, detailed: showsSubtopics))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(RecallPalette.secondary)
                            if hasPrevious {
                                deltaBadge(for: item)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t("按「\(item.title)」筛选我的思考", "Filter thoughts by \(item.title)"))

                if let topicID = item.targetTopicID {
                    Button {
                        model.openTopicInWorkspace(topicID)
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary.opacity(0.75))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help(t("前往「主题」查看「\(item.title)」记录", "Open \(item.title) in Topics"))
                }
            }

            GeometryReader { geo in
                let ratio = min(1, max(0.05, item.currentShare / scaleCeiling))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(RecallPalette.border.opacity(0.55))
                    Capsule()
                        .fill(RecallPalette.accent.opacity(isSelected ? 0.92 : (item.isNew ? 0.82 : 0.68)))
                        .frame(width: geo.size.width * ratio)
                }
            }
            .frame(height: 5)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.14)) {
                    onSelectFocus?(isSelected ? nil : filter)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isSelected ? RecallPalette.selected.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .padding(.horizontal, -8)
    }

    private func compactMetricsLabel(for item: CognitiveSnapshotDiff.ShareDelta, detailed: Bool) -> String {
        let pct = Int((item.currentShare * 100).rounded())
        if detailed && item.activeDays > 0 && item.entryCount > 0 {
            return t("\(item.activeDays)天·\(item.entryCount)条 (\(pct)%)", "\(item.activeDays)d·\(item.entryCount) (\(pct)%)")
        }
        return "\(pct)%"
    }

    @ViewBuilder
    private func deltaBadge(for item: CognitiveSnapshotDiff.ShareDelta) -> some View {
        if item.isNew {
            Text(t("新增", "New"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(RecallPalette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(RecallPalette.selected, in: Capsule())
        } else {
            let deltaPP = Int((item.currentShare * 100).rounded()) - Int((item.previousShare * 100).rounded())
            if deltaPP > 0 {
                Text(t("↑\(deltaPP)点", "+\(deltaPP)pt"))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                    .help(t("较前 30 天记录占比上升 \(deltaPP) 个百分点", "Up \(deltaPP) percentage points vs. prior 30 days"))
            } else if deltaPP < 0 {
                Text(t("↓\(abs(deltaPP))点", "-\(abs(deltaPP))pt"))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(RecallPalette.warning)
                    .help(t("较前 30 天记录占比下降 \(abs(deltaPP)) 个百分点", "Down \(abs(deltaPP)) percentage points vs. prior 30 days"))
            } else {
                Text(t("持平", "Flat"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }
    }

}

// MARK: - Period Review Optional Local Cognition Section

struct PeriodCognitionSectionView: View {
    @EnvironmentObject private var model: RecallAppModel
    let report: WeeklyReport

    var body: some View {
        let shouldShow = report.editedMarkdown == nil && model.state.cognition.settings.isRunningAllowed
            && (report.template.includesCognition || model.state.cognition.settings.includeInPeriodReview)
        if shouldShow {
            if report.template.kind == .personal { PersonalReviewView(report: report) }
            let entries = CognitionDetectors.periodReviewEntries(
                for: report.period,
                scope: report.scope,
                in: model.state
            )
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Label(report.period.cognitionHeading, systemImage: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(RecallPalette.accent)

                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(entry.headline)（\(entry.kindTitle)）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RecallPalette.text)
                            Text(entry.body)
                                .font(.callout)
                                .foregroundStyle(RecallPalette.secondary)
                            Text(t("思考问题：", "Question: ") + entry.question)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(RecallPalette.text)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

// MARK: - Settings Card (Embedded in Settings -> 记忆整理)

struct CognitionSettingsCard: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var confirmsClear = false

    private var settings: CognitionSettings {
        model.state.cognition.settings
    }

    var body: some View {
        let diag = model.state.cognition.diagnostics()

        SettingsCard(
            title: t("整理我的思考", "Continuous Cognitive Service (Thinking)"),
            subtitle: t("从每日回顾中找出还没想清的问题，看看自己的判断和关注点有哪些变化。默认关闭，可随时暂停或清除。", "Surfaces open loops, goal drift, stance shifts, and cross-domain bridges from your daily ledgers. Off by default.")
        ) {
            SettingsRow(
                title: t("启用思考整理", "Enable cognitive service"),
                detail: t("开启后在「记忆 → 思考」与「今天」展示基于自己的记录的思考问题。", "Shows evidence-backed thinking prompts in Memory → Thinking and Today.")
            ) {
                Toggle("", isOn: Binding(
                    get: { settings.enabled },
                    set: { enabled in
                        var next = settings
                        next.enabled = enabled
                        if enabled { next.paused = false }
                        model.updateCognitionSettings(next)
                    }
                ))
                .labelsHidden()
            }

            if settings.enabled {
                SettingsDivider()

                SettingsRow(
                    title: t("暂停认知分析", "Pause cognitive analysis"),
                    detail: t("暂停期间不运行任何抽取或检测任务，已生成的问题线和记录保留。", "Stops background extraction and detectors while keeping existing threads.")
                ) {
                    Toggle("", isOn: Binding(
                        get: { settings.paused },
                        set: { paused in
                            var next = settings
                            next.paused = paused
                            model.updateCognitionSettings(next)
                        }
                    ))
                    .labelsHidden()
                }

                SettingsDivider()

                SettingsRow(
                    title: t("允许模型分析证据、生成洞察与跨领域联系", "Optional model refinement"),
                    detail: t("默认关闭。精炼每批最多 40 条，洞察每轮最多 3 组、每组最多 6 条脱敏引文，每条最多 200 字。仅使用本机或已授权的云端模型。失败时使用本地线索。", "Off by default. Up to 40 excerpts per refinement batch and 3 groups of 6 for insights. Redacted, up to 200 characters each, local or authorized cloud only. Local fallback.")
                ) {
                    Toggle("", isOn: Binding(
                        get: { settings.modelRefinement },
                        set: { value in
                            var next = settings
                            next.modelRefinement = value
                            if !value { next.activeDiscovery = false }
                            model.updateCognitionSettings(next)
                        }
                    ))
                    .labelsHidden()
                }

                SettingsDivider()

                SettingsRow(
                    title: t("主动发现与语义分类", "Proactive discovery and classification"),
                    detail: t("默认关闭。启用模型后，按日、周、月分别选取最多 16、28、40 条本人脱敏引文，每条最多 200 字。包括有原文依据的手记和目标。沿用当前本机或已授权云端模型。", "Off by default. Uses the configured local or authorized cloud model with up to 16, 28 or 40 redacted excerpts daily, weekly or monthly, including sourced notes and goals. Up to 200 characters each.")
                ) {
                    ThinkingDiscoveryToggle()
                }
                SettingsDivider()

                SettingsRow(
                    title: t("主动思考通知", "Proactive thinking notifications"),
                    detail: t("默认关闭。开启后每周最多推送 1 条高优思考问题，并与系统其他主动通知共用每日打扰预算。", "Off by default. At most 1 notification per week, governed by your daily attention budget.")
                ) {
                    Toggle("", isOn: Binding(
                        get: { settings.proactiveNotifications },
                        set: { value in
                            var next = settings
                            next.proactiveNotifications = value
                            model.updateCognitionSettings(next)
                        }
                    ))
                    .labelsHidden()
                }

                SettingsDivider()

                SettingsRow(
                    title: t("在周期回顾中附上认知变化", "Include in period reviews"),
                    detail: t("在周期回顾中附上认知变化。个人回顾还会对照此前记录，展示跨主题联系和实践线索，支持反馈。", "Adds cognitive shifts locally. Personal reviews also compare earlier records and accept feedback on connections and practice.")
                ) {
                    Toggle("", isOn: Binding(
                        get: { settings.includeInPeriodReview },
                        set: { value in
                            var next = settings
                            next.includeInPeriodReview = value
                            model.updateCognitionSettings(next)
                        }
                    ))
                    .labelsHidden()
                }

                SettingsDivider()

                SettingsRow(
                    title: t("每周信号上限", "Weekly signal limit"),
                    detail: t("控制每周最多新浮现多少条思考信号，宁缺毋滥。", "Caps newly surfaced signals per week.")
                ) {
                    Stepper("\(settings.weeklySignalLimit)", value: Binding(
                        get: { settings.weeklySignalLimit },
                        set: { val in
                            var next = settings
                            next.weeklySignalLimit = val
                            model.updateCognitionSettings(next)
                        }
                    ), in: 1...8)
                }

                SettingsDivider()

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(t("信号类别开关", "Signal types"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(RecallPalette.text)
                            ForEach(CognitiveSignal.Kind.allCases.filter { $0 != .reentryBrief && $0 != .discovery }) { kind in
                                Toggle(kind.title, isOn: Binding(
                                    get: { !settings.disabledKinds.contains(kind) },
                                    set: { isOn in
                                        var next = settings
                                        if isOn {
                                            next.disabledKinds.removeAll { $0 == kind }
                                        } else if !next.disabledKinds.contains(kind) {
                                            next.disabledKinds.append(kind)
                                        }
                                        model.updateCognitionSettings(next)
                                    }
                                ))
                                .font(.subheadline)
                            }
                            ForEach(diag.throttledKinds, id: \.kind) { item in
                                Text("• \(item.kind.title)：\(item.reason)")
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.warning)
                            }
                        }

                        Divider()

                        // 本地北极星指标与诊断（不上报）
                        VStack(alignment: .leading, spacing: 6) {
                            Text(t("本地认知服务指标（仅保存在本机）", "Local diagnostics (on-device only)"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            let helpfulText = diag.helpfulRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                            let answerText = diag.answerRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                            Text(t(
                                "近 7 天回答或采取行动：\(diag.weeklyActedOrAnsweredCount) 次 · 有启发率：\(helpfulText) · 回答率：\(answerText) · 待想清的问题：\(diag.openThreadCount) 条 · 历史想法：\(diag.stanceCount) 条 · 相关概念：\(diag.conceptCount) 个",
                                "7d acted/answered: \(diag.weeklyActedOrAnsweredCount) · Helpful: \(helpfulText) · Answer rate: \(answerText) · Open threads: \(diag.openThreadCount)"
                            ))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)

                            let report = model.state.cognition.analysis
                            if report.lastRun != nil {
                                Text(t(
                                    "最近分析：可用来源 \(report.records) · 抽样 \(report.sampled) · 候选 \(report.candidates) · 未通过 \(report.rejected) · 重复 \(report.duplicates) · 新收录 \(report.selected)",
                                    "Last run: sources \(report.records) · sampled \(report.sampled) · candidates \(report.candidates) · rejected \(report.rejected) · duplicates \(report.duplicates) · added \(report.selected)"
                                ))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                if report.quotaLimited {
                                    Text(t("已达到本周收录上限。重新分析会保留配额和反馈。", "Weekly limit reached. Reanalysis respects limits and feedback."))
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.secondary)
                                }
                            }
                            Text(t(
                                "近 30 天使用：访问 \(report.count(.visit)) 天 · 标为有用 \(report.count(.helpful)) 条 · 发起讨论 \(report.rate(.discussed, among: .shown)) · 重谈问题 \(report.count(.revisited)) 个 · 记下复盘 \(report.count(.reviewed)) 次 · 归属纠正率 \(report.rate(.corrected, among: .viewShown))",
                                "30d usage: visited \(report.count(.visit))d · helpful \(report.count(.helpful)) · discussed \(report.rate(.discussed, among: .shown)) · revisited \(report.count(.revisited)) · reviews \(report.count(.reviewed)) · attribution correction \(report.rate(.corrected, among: .viewShown))"
                            ))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.leading, 8)
                } label: {
                    Text(t("高级信号类别与本地诊断", "Signal types & local diagnostics"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RecallPalette.text)
                }
                .padding(.vertical, 12)

                SettingsDivider()

                HStack(spacing: 12) {
                    Button(t("重新整理记录", "Rebuild from ledger")) {
                        model.rebuildCognitionNow()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isRunningCognition || settings.paused)

                    Button(t("清除认知数据…", "Clear cognition data…"), role: .destructive) {
                        confirmsClear = true
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 12)
            }
        }
        .confirmationDialog(
            t("清除整理出的思考内容？", "Clear all derived cognitive data?"),
            isPresented: $confirmsClear
        ) {
            Button(t("清除认知数据（保留原始记录与回顾）", "Clear cognitive data (keep records)"), role: .destructive) {
                model.clearCognitionDataNow()
            }
        } message: {
            Text(t("将清空所有问题线、历史想法、概念向量、思考信号与月度对比快照；原始记录、截图与每日回顾不会删除。", "Removes all threads, stance snapshots, concept vectors, and signals. Source records and reviews are untouched."))
        }
    }
}

private struct ThinkingDiscoveryToggle: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View {
        let settings = model.state.cognition.settings
        Toggle("", isOn: Binding(
            get: { settings.activeDiscovery && !settings.disabledKinds.contains(.discovery) },
            set: { value in
                var next = settings
                next.activeDiscovery = value
                if value { next.disabledKinds.removeAll { $0 == .discovery } }
                model.updateCognitionSettings(next)
            }
        ))
        .labelsHidden()
        .disabled(!settings.modelRefinement || settings.paused)
    }
}

private struct ThinkingQuietStatusBar: View {
    @EnvironmentObject private var model: RecallAppModel

    private func label(_ report: ThinkingAnalysis, _ settings: CognitionSettings) -> String {
        if settings.paused { return t("分析已暂停", "Paused") }
        if model.isRunningCognition { return t("正在整理想法…", "Updating…") }
        let modeText: String
        if !settings.modelRefinement || !settings.activeDiscovery || settings.disabledKinds.contains(.discovery) {
            modeText = t("纯本地整理", "Local only")
        } else if !CognitionRefiner.canUseModel(in: model.state) || report.status == .failed || report.status == .unavailable {
            modeText = t("本地线索", "Local fallback")
        } else {
            modeText = t("模型辅助整理", "Model-assisted")
        }
        if let date = report.lastRun {
            return modeText + " · " + date.formatted(date: .omitted, time: .shortened)
        }
        return modeText
    }

    var body: some View {
        let settings = model.state.cognition.settings
        let report = model.state.cognition.analysis
        HStack(spacing: 8) {
            if model.isRunningCognition {
                ProgressView()
                    .controlSize(.mini)
            }
            if report.status == .failed && !model.isRunningCognition {
                Text(t("整理失败，可重试", "Update failed · retry"))
                    .font(.caption).foregroundStyle(RecallPalette.warning)
            }

            Button {
                model.runCognitionIfNeeded(forceDetectors: true, forceDiscovery: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!settings.isRunningAllowed || model.isRunningCognition)
            .accessibilityLabel(t("重新整理", "Refresh"))
            .help(label(report, settings) + t(" · 重新整理", " · Refresh"))
        }
    }
}
