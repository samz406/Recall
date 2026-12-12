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

// MARK: - Main Thinking Workspace ("思考" Tab)

struct ThinkingView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var sheetContext: ThinkingSheetContext?
    @State private var showsBench = false

    private var settings: CognitionSettings {
        model.state.cognition.settings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !settings.enabled {
                    onboardingCard
                } else {
                    if settings.paused {
                        pausedBanner
                    }
                    activeWorkspace
                }
            }
            .padding(24)
            .frame(maxWidth: 940, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $sheetContext) { ctx in
            ThoughtComposerSheet(context: ctx)
                .environmentObject(model)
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
                Label(t("只使用已核对归属于你本人的账本条目；资料线索不会被当成你的观点。", "Uses only user-owned ledger entries; reference clips are never treated as your stance."), systemImage: "checkmark.seal")
                Label(t("随时可在设置中暂停、按类别关闭或一键清除全部认知派生数据。", "Pause, disable individual signal types, or wipe derived data anytime in Settings."), systemImage: "slider.horizontal.3")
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
                    Text(t("开启思考脉络", "Turn On Thinking"))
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
            Text(t("持续认知分析已暂停，已有问题线与思考记录仍可查看。", "Cognitive analysis is paused; existing threads and signals remain viewable."))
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

    @ViewBuilder
    private var activeWorkspace: some View {
        let signals = ThinkingDigest.selection(in: model.state)
        let history = ThinkingHistory(in: model.state)
        HStack {
            Text(t("最近值得你思考的事", "Worth thinking about"))
                .font(.title3.weight(.semibold))
            Spacer()
            Button {
                showsBench.toggle()
            } label: {
                Label(showsBench ? t("收起", "Collapse") : t("我有个想法", "Explore a thought"),
                      systemImage: showsBench ? "chevron.up" : "square.and.pencil")
            }
            .buttonStyle(.borderless)
        }
        ThinkingAnalysisPanel()
        if showsBench {
            ActiveThinkingBenchCard { draft in
                sheetContext = ThinkingSheetContext(action: .newThought, initialText: draft)
            }
        }
        if signals.isEmpty {
            if let old = ThinkingDigest.selection(in: model.state, history: true).first {
                Text(t("回看之前的发现", "Revisit an earlier finding")).font(.subheadline.weight(.medium))
                CognitiveSignalCard(signal: old, compact: false, onExpandToSheet: { action, draft in
                    sheetContext = ThinkingSheetContext(action: action, initialText: draft)
                })
            } else if !model.isRunningCognition, let thread = history.questions.first(where: { $0.isActiveOpen() }) {
                revisit(thread, history: history)
            } else if !model.isRunningCognition {
                emptySignalsCard(readiness: CognitionDetectors.sparseDataReadiness(in: model.state))
            }
        } else {
            ForEach(signals) { signal in
                CognitiveSignalCard(signal: signal, compact: false, onExpandToSheet: { action, draft in
                    sheetContext = ThinkingSheetContext(action: action, initialText: draft)
                })
            }
        }
        ThinkingJournal(history: history) { action in sheetContext = ThinkingSheetContext(action: action) }
    }

    private func revisit(_ thread: CognitiveThread, history: ThinkingHistory) -> some View {
        let style = ThinkingQuestionStyle(thread.question)
        let steps = history.timeline(thread)
        return VStack(alignment: .leading, spacing: 8) {
            Label(t("回看旧问题", "Revisit a question"), systemImage: "clock.arrow.circlepath")
                .font(.caption.weight(.medium)).foregroundStyle(RecallPalette.accent)
            Text(ThinkingEvidence.display(thread.question)).font(.headline)
            if let last = steps.last {
                Button { model.openEvidenceRecord(id: last.evidence.captureID) } label: {
                    Text(last.label + " · " + last.text).lineLimit(2)
                }.buttonStyle(.plain).foregroundStyle(RecallPalette.secondary)
            }
            Text(style.prompt).font(.callout)
            HStack {
                Button(t("接着聊", "Continue in Ask")) {
                    model.continueThinking(thread, steps: steps)
                }.buttonStyle(.borderedProminent)
                Button(style.action) { sheetContext = ThinkingSheetContext(action: .threadNote(thread)) }
                Button(t("放一放", "Park")) { model.parkCognitiveThread(thread.id) }
            }.controlSize(.small)
        }.frame(maxWidth: .infinity, alignment: .leading).recallSurface(padding: 16)
    }

    private func emptySignalsCard(readiness: (isReady: Bool, recordedDays: Int, estimatedDaysRemaining: Int)) -> some View {
        HStack {
            Text(readiness.isReady
                 ? t("今天暂时没有新的发现。可以回看一个旧问题，或记下此刻的想法。", "No new insights today. Revisit an old question or capture a thought.")
                 : t("已有 \(readiness.recordedDays) 天回顾。等到不同日期的记录能相互印证，这里就会出现新的发现。", "Reviews on \(readiness.recordedDays) days. Insights appear when the records support a comparison."))
                .font(.callout).foregroundStyle(RecallPalette.secondary)
            Spacer()
            Button(t("记一笔", "Add a note")) { sheetContext = ThinkingSheetContext(action: .newThought) }
                .controlSize(.small)
        }
        .recallSurface(padding: 16)
    }
}

// MARK: - Active Thinking Bench (Live Local Mirror + Explicit Critique)

private struct ActiveThinkingBenchCard: View {
    @EnvironmentObject private var model: RecallAppModel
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
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.max")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(t("正在想一件事…", "Thinking through something…"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)
                Spacer()
                Button {
                    model.rebuildCognitionNow()
                } label: {
                    if model.isRunningCognition {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label(t("重新分析", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)
                .disabled(model.isRunningCognition || !model.state.cognition.settings.isRunningAllowed)
                .help(t("按最新规则从每日账本重新整理思考脉络", "Rebuild thinking signals from daily ledgers"))

                Button {
                    onOpenFullSheet(draft)
                } label: {
                    Label(t("大窗口记下", "Full editor"), systemImage: "square.and.pencil")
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

                Button(t("存为未决问题", "Save question")) {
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

            Text(reflection.prompt)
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
                    Text(t("查看依据 · \(count) 条记录 · \(days) 天", "Evidence · \(count) records · \(days) days"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            )

            HStack(spacing: 8) {
                Button(t("和我聊聊", "Discuss")) { model.openAskWithSignalContext(signal) }
                    .buttonStyle(.borderedProminent)
                Button(t("记下想法", "Add a thought")) { beginInlineReply(.note(signal)) }
                    .buttonStyle(.bordered)
                Button(t("暂时放下", "Set aside")) { model.deferThinkingSignal(signal) }
                    .buttonStyle(.borderless)
                    .help(t("三天内不再展示，原来的到期时间不变", "Hide for three days without extending expiry"))
                Spacer()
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
            Button(t("记下结论", "Record conclusion")) { beginInlineReply(.answerSignal(signal)) }
            if signal.kind == .stanceShift {
                Button(t("确认变化并记下原因", "Confirm change")) { beginInlineReply(.confirmStanceShift(signal)) }
            }
            if signal.kind == .attentionDrift, signal.targetGoalClaimID != nil {
                Button(t("更新目标", "Update goal")) { beginInlineReply(.updateGoal(signal)) }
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
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    var context: ThinkingSheetContext = ThinkingSheetContext(action: .newThought)

    @State private var noteMode: CognitionThoughtInput.Mode = .openQuestion
    @State private var topicTitle = ""
    @State private var text = ""
    @State private var isSaving = false

    private var titleText: String {
        switch context.action {
        case .newThought: return t("记下一个想法或问题", "Record a Thought or Question")
        case .note: return t("记下想法", "Add a thought")
        case .review: return t("回看当时的判断", "Review a judgment")
        case .answerSignal: return t("记下结论", "Record conclusion")
        case .confirmStanceShift: return t("记下改变判断的原因", "Record Why Your View Changed")
        case .updateGoal: return t("更新当前主线目标", "Update Primary Goal")
        case .promotePrinciple: return t("收入「关于我」原则与经验", "Save to About Me")
        case .threadNote: return t("补充当前看法", "Add my current view")
        case .answerThread: return t("记下问题结论", "Record Conclusion")
        }
    }

    private var promptSubtitle: String {
        switch context.action {
        case .newThought:
            return t("由你明确写下的问题或判断会作为独立本人记录保存，后续参与每日回顾与思考脉络整理。", "Saved as an explicit personal record for reviews and thinking threads.")
        case .review(let stance):
            return stance.statement + "\n\n" + t("后来发生了什么？哪些预期得到支持，哪些需要修正？下次会怎么选？", "What happened? Which expectations held up, and what would you do next time?")
        case .note(let sig), .answerSignal(let sig):
            return sig.displayTitle + " — " + sig.reflection.prompt
        case .confirmStanceShift(let sig):
            return sig.body + " " + t("写下原因后会进入该主题的「观点演进」决策日志。", "Saved into the topic's Decision Log.")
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
                .fixedSize(horizontal: false, vertical: true)

            if case .newThought = context.action {
                Picker(t("类型", "Type"), selection: $noteMode) {
                    Text(t("正在思考的问题", "Open Question")).tag(CognitionThoughtInput.Mode.openQuestion)
                    Text(t("判断 / 想法 / 假设", "Judgment or Thought")).tag(CognitionThoughtInput.Mode.thoughtOrStance)
                }
                .pickerStyle(.segmented)

                TextField(t("关联主题名称（可选，如 Recall 认知服务）", "Related topic (optional)"), text: $topicTitle)
                    .textFieldStyle(.roundedBorder)
            }

            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
                .padding(6)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))

            HStack {
                Spacer()
                Button(t("保存记录", "Save")) {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || text.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(RecallPalette.background)
        .onAppear {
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
                    mode: .decisionReview, text: text, topicID: stance.topicID, oldStanceID: stance.id))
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
                    mode: .thoughtOrStance, text: text, topicID: thread.topicIDs.first, threadID: thread.id))
            case .answerThread(let thread):
                ok = await model.submitCognitionThought(CognitionThoughtInput(
                    mode: .signalAnswer,
                    text: text,
                    topicID: thread.topicIDs.first,
                    threadID: thread.id
                ))
            }
            isSaving = false
            if ok { dismiss() }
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
                    t("重新进入简报（距上次查看或记录已 \(brief.idleDays) 天）", "Re-entry Brief (\(brief.idleDays) days since last visit)"),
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

            Text(t("上次停在：", "Last stopped at: ") + brief.lastStoppedSummary)
                .font(.callout)
                .foregroundStyle(RecallPalette.text)

            if !brief.openThreads.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("仍未决的问题：", "Still open questions:"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    ForEach(brief.openThreads) { thread in
                        Text("• " + thread.question)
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
                        Text("• [\(stance.day.month)/\(stance.day.day)] " + stance.statement)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.text)
                            .lineLimit(2)
                    }
                }
            }

            if let relatedTitle = brief.relatedTopicTitle {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                    Text(t("可能相关的主题：", "Related topic: ") + relatedTitle + (brief.relatedReason.map { "（\($0)）" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }
        }
        .recallSurface(padding: 16)
    }
}

struct TopicStanceTimelineCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicUUID: UUID?
    let topicTitle: String

    private var stances: [StanceSnapshot] {
        guard model.state.cognition.settings.enabled else { return [] }
        let allowedIDs = Set(EvidenceAccess.records(model.state).map(\.id))
        let normTitle = DailyKnowledgeEngine.topicKey(topicTitle)
        return model.state.cognition.stances.filter { stance in
            guard Set(stance.sourceIDs).isSubset(of: allowedIDs) else { return false }
            if let topicUUID, stance.topicID == topicUUID { return true }
            return DailyKnowledgeEngine.topicKey(stance.subjectLabel) == normTitle
        }.sorted { $0.day.sortKey == $1.day.sortKey ? $0.createdAt > $1.createdAt : $0.day.sortKey > $1.day.sortKey }
    }

    var body: some View {
        let items = stances
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(t("观点演进（决策日志）", "Stance Evolution (Decision Log)"), systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(RecallPalette.text)
                    Text("\(items.count)")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer()
                }

                ForEach(items.prefix(8)) { stance in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("\(stance.day.year)-\(String(format: "%02d-%02d", stance.day.month, stance.day.day))")
                                .font(.caption.monospacedDigit())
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
                                Button(t("查看来源", "Source")) {
                                    model.openEvidenceRecord(id: cid)
                                }
                                .buttonStyle(.plain)
                                .font(.caption2)
                                .foregroundStyle(RecallPalette.secondary)
                            }
                        }
                        Text(stance.statement)
                            .font(.subheadline)
                            .foregroundStyle(stance.supersededBy == nil ? RecallPalette.text : RecallPalette.secondary)
                        if let reason = stance.changeReason, !reason.isEmpty {
                            Text(t("改变原因：", "Why it changed: ") + reason)
                                .font(.caption)
                                .foregroundStyle(RecallPalette.accent)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .recallSurface(padding: 16)
        }
    }
}

// MARK: - Thinking: Rolling 30-Day Focus & Thinking Shift Card

struct RollingFocusShiftCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let history: ThinkingHistory
    @State private var showDistribution = false

    var body: some View {
        let comparison = history.latestChange
        if let diff = CognitionDetectors.snapshotDiff(in: model.state),
           let summary = ThinkingDigest.focusSummary(diff) {
            let maxShare = max(diff.shareDeltas.map(\.currentShare).max() ?? 0.01, 0.01)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label(
                        t("我最近发生了什么变化", "What has changed lately"),
                        systemImage: "chart.bar.xaxis"
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)

                    Spacer()

                    Text(sampleSummary(for: diff))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                }

                Text(summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let practice = history.recentPractice {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t("你又回到了这个问题", "You returned to this question"))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(RecallPalette.accent)
                        Text(ThinkingEvidence.display(practice.thread.question)).font(.callout)
                        Button { model.openEvidenceRecord(id: practice.evidence.captureID) } label: {
                            Label(ThinkingEvidence.display(practice.evidence.quote), systemImage: "arrow.up.right")
                                .font(.callout).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                    }
                }
                if let comparison {
                    change(before: comparison.before, after: comparison.after)
                }
                DisclosureGroup(t("查看近 30 天记录分布", "Explore the last 30 days"), isExpanded: $showDistribution) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(diff.shareDeltas) { item in
                            focusRow(item, hasPrevious: diff.previous != nil, maxShare: maxShare)
                        }
                    }
                }

                if !diff.current.droppedFocuses.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(t("较前 30 天明显降温：", "Cooled down vs. prior 30d: "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                        Text(diff.current.droppedFocuses.joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text(t("记录占比受记录习惯影响，不能用来估算工时或判断目标是否完成。", "Record share depends on note-taking habits. It cannot measure hours or goal completion."))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            .recallSurface(padding: 16)
        } else if let comparison {
            change(before: comparison.before, after: comparison.after).recallSurface(padding: 16)
        }
    }

    private func change(before: StanceSnapshot, after: StanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("你确认过的观点变化", "A change you confirmed"))
                .font(.subheadline.weight(.semibold)).foregroundStyle(RecallPalette.accent)
            ForEach([before, after]) { view in
                if let evidence = view.evidence.first {
                    Button { model.openEvidenceRecord(id: evidence.captureID) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(view.day.date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                            Text(view.statement).font(.callout).multilineTextAlignment(.leading)
                        }
                    }.buttonStyle(.plain)
                }
            }
            if let reason = before.changeReason, let id = before.changeReasonSourceID {
                Button { model.openEvidenceRecord(id: id) } label: {
                    Text(t("当时的原因 · ", "Reason · ") + reason).font(.callout).multilineTextAlignment(.leading)
                }.buttonStyle(.borderless)
            }
        }
    }

    private func sampleSummary(for diff: CognitiveSnapshotDiff) -> String {
        let days = diff.current.recordedDays
        let entries = diff.current.totalEntryCount
        if diff.previous != nil {
            if days > 0 && entries > 0 {
                return t("对比前 30 天 · 已记录 \(days) 天 / \(entries) 条", "vs. prior 30d · \(days)d / \(entries) records")
            }
            return t("对比前 30 天 · 仅基于本人记录分布", "vs. prior 30d · personal records only")
        }
        if days > 0 && entries > 0 {
            return t("已记录 \(days) 天 / \(entries) 条 · 仅基于本人记录分布", "\(days)d / \(entries) records · personal records only")
        }
        return t("仅基于本人记录分布统计", "Based on personal record distribution")
    }

    @ViewBuilder
    private func focusRow(_ item: CognitiveSnapshotDiff.ShareDelta, hasPrevious: Bool, maxShare: Double) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(RecallPalette.text)
                            .lineLimit(1)
                        if item.targetTopicID != nil {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(RecallPalette.secondary.opacity(0.6))
                        }
                    }
                    if !item.subtopics.isEmpty {
                        Text(t("含 ", "Includes ") + item.subtopics.joined(separator: "、"))
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Text(metricsLabel(for: item))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                    if hasPrevious {
                        deltaBadge(for: item)
                    }
                }
            }

            GeometryReader { geo in
                let ratio = min(1, max(0.04, item.currentShare / maxShare))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(RecallPalette.border.opacity(0.4))
                    Capsule()
                        .fill(RecallPalette.accent.opacity(item.isNew ? 0.82 : 0.62))
                        .frame(width: geo.size.width * ratio)
                }
            }
            .frame(height: 4)
        }
        .contentShape(Rectangle())

        if let topicID = item.targetTopicID {
            Button {
                model.openTopicInWorkspace(topicID)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .help(t("点击跳转到「主题」查看相关记录", "Open in Topics to inspect source records"))
        } else {
            content
        }
    }

    private func metricsLabel(for item: CognitiveSnapshotDiff.ShareDelta) -> String {
        let pct = Int((item.currentShare * 100).rounded())
        if item.activeDays > 0 && item.entryCount > 0 {
            return t("活跃 \(item.activeDays) 天 · \(item.entryCount) 条（\(pct)%）", "\(item.activeDays)d · \(item.entryCount) (\(pct)%)")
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
                .padding(.vertical, 1.5)
                .background(RecallPalette.selected, in: Capsule())
        } else {
            let deltaPP = Int((item.currentShare * 100).rounded()) - Int((item.previousShare * 100).rounded())
            if deltaPP > 0 {
                Text(t("↑ \(deltaPP) 百分点", "+\(deltaPP)pp"))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                    .frame(minWidth: 56, alignment: .trailing)
            } else if deltaPP < 0 {
                Text(t("↓ \(abs(deltaPP)) 百分点", "-\(abs(deltaPP))pp"))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(RecallPalette.warning)
                    .frame(minWidth: 56, alignment: .trailing)
            } else {
                Text(t("持平", "Flat"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
                    .frame(minWidth: 56, alignment: .trailing)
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
            title: t("持续认知服务（思考）", "Continuous Cognitive Service (Thinking)"),
            subtitle: t("基于每日回顾账本发现长期未决问题、目标与记录分布变化、观点演进和跨领域联系。默认关闭，支持随时暂停与清除。", "Surfaces open loops, goal drift, stance shifts, and cross-domain bridges from your daily ledgers. Off by default.")
        ) {
            SettingsRow(
                title: t("启用持续认知服务", "Enable cognitive service"),
                detail: t("开启后在「记忆 → 思考」与「今天」展示基于本人账本的思考问题。", "Shows evidence-backed thinking prompts in Memory → Thinking and Today.")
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

                VStack(alignment: .leading, spacing: 8) {
                    Text(t("信号类别开关", "Signal types"))
                        .font(.system(size: 14, weight: .medium))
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
                .padding(.vertical, 12)

                SettingsDivider()

                // 本地北极星指标与诊断（不上报）
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("本地认知服务指标（仅保存在本机）", "Local diagnostics (on-device only)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    let helpfulText = diag.helpfulRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                    let answerText = diag.answerRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
                    Text(t(
                        "近 7 天回答或采取行动：\(diag.weeklyActedOrAnsweredCount) 次 · 有启发率：\(helpfulText) · 回答率：\(answerText) · 未决问题线：\(diag.openThreadCount) 条 · 观点快照：\(diag.stanceCount) 条 · 概念节点：\(diag.conceptCount) 个",
                        "7d acted/answered: \(diag.weeklyActedOrAnsweredCount) · Helpful: \(helpfulText) · Answer rate: \(answerText) · Open threads: \(diag.openThreadCount)"
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                }
                .padding(.vertical, 10)

                SettingsDivider()

                HStack(spacing: 12) {
                    Button(t("重新分析账本", "Rebuild from ledger")) {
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
            t("清除全部认知派生数据？", "Clear all derived cognitive data?"),
            isPresented: $confirmsClear
        ) {
            Button(t("清除认知数据（保留原始记录与回顾）", "Clear cognitive data (keep records)"), role: .destructive) {
                model.clearCognitionDataNow()
            }
        } message: {
            Text(t("将清空所有问题线、观点快照、概念向量、思考信号与月度对比快照；原始记录、截图与每日回顾不会删除。", "Removes all threads, stance snapshots, concept vectors, and signals. Source records and reviews are untouched."))
        }
    }
}

private struct ThinkingDiscoveryToggle: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View {
        let settings = model.state.cognition.settings
        Toggle(t("主动发现", "Proactive discovery"), isOn: Binding(
            get: { settings.activeDiscovery && !settings.disabledKinds.contains(.discovery) },
            set: { value in
                var next = settings
                next.activeDiscovery = value
                if value { next.disabledKinds.removeAll { $0 == .discovery } }
                model.updateCognitionSettings(next)
            }
        )).disabled(!settings.modelRefinement || settings.paused)
    }
}

private struct ThinkingAnalysisPanel: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var expanded = false

    private func status(_ report: ThinkingAnalysis, _ settings: CognitionSettings) -> String {
        if settings.paused { return t("分析已暂停", "Analysis paused") }
        if model.isRunningCognition { return t("正在分析记录…", "Analyzing records…") }
        if !settings.modelRefinement { return t("本地分析 · 模型已关闭", "Local analysis · model off") }
        if !settings.activeDiscovery || settings.disabledKinds.contains(.discovery) {
            return t("主动发现已关闭", "Proactive discovery off")
        }
        if !CognitionRefiner.canUseModel(in: model.state) { return t("模型不可用 · 使用本地线索", "Model unavailable · local results") }
        switch report.status {
        case .local: return t("等待首次分析", "Awaiting analysis")
        case .failed: return t("模型分析失败 · 保留本地结果", "Model analysis failed · local results retained")
        case .unavailable: return t("模型不可用 · 使用本地线索", "Model unavailable · local results")
        case .insufficient: return t("暂时没有可核实的引文", "No verified excerpts yet")
        case .analyzed:
            switch report.depth {
            case .daily: return t("每日增量分析", "Daily update")
            case .weekly: return t("每周跨主题分析", "Weekly cross-topic analysis")
            case .monthly: return t("每月长期回看", "Monthly retrospective")
            }
        }
    }

    var body: some View {
        let settings = model.state.cognition.settings
        let report = model.state.cognition.analysis
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if report.lastRun != nil {
                    Text(t("可用来源 \(report.records) · 主动分析抽样 \(report.sampled) · 候选 \(report.candidates) · 核验未通过 \(report.rejected) · 重复 \(report.duplicates) · 新收录 \(report.selected)",
                           "Sources \(report.records) · Sampled \(report.sampled) · Candidates \(report.candidates) · Rejected \(report.rejected) · Duplicates \(report.duplicates) · Added \(report.selected)"))
                    if report.quotaLimited {
                        Text(t("已达到本周收录上限。重新分析会保留配额和反馈。", "Weekly limit reached. Reanalysis respects limits and feedback."))
                    }
                }
                if settings.modelRefinement {
                    ThinkingDiscoveryToggle()
                    Text(t("使用当前本机或已授权云端模型，按日、周、月最多分析 16、28、40 条脱敏引文，含手记和目标，每条最多 200 字。", "The configured local or authorized cloud model receives up to 16, 28 or 40 redacted excerpts daily, weekly or monthly, including notes and goals. Up to 200 characters each."))
                } else {
                    Text(t("可在认知设置中启用模型分析和主动发现。", "Enable model analysis and proactive discovery in cognition settings."))
                }
                Divider()
                Text(t("近 30 天 · 仅在本机统计", "Last 30 days · local only")).fontWeight(.medium)
                Text(t("访问 \(report.count(.visit)) 天 · 标为有用 \(report.count(.helpful)) 条 · 发起讨论 \(report.rate(.discussed, among: .shown)) · 重谈问题 \(report.count(.revisited)) 个",
                       "Days visited \(report.count(.visit)) · Helpful \(report.count(.helpful)) · Discussion rate \(report.rate(.discussed, among: .shown)) · Questions revisited \(report.count(.revisited))"))
                Text(t("记下复盘 \(report.count(.reviewed)) 次 · 修正观点 \(report.count(.revised)) 次 · 来源归属纠正率 \(report.rate(.corrected, among: .viewShown))",
                       "Reviews \(report.count(.reviewed)) · Revisions \(report.count(.revised)) · Attribution correction rate \(report.rate(.corrected, among: .viewShown))"))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        } label: {
            HStack {
                if model.isRunningCognition { ProgressView().controlSize(.small) }
                Text(status(report, settings))
                if let date = report.lastRun {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
                Spacer()
                Button(t("重新分析", "Analyze again")) {
                    model.runCognitionIfNeeded(forceDetectors: true, forceDiscovery: true)
                }.controlSize(.small).disabled(!settings.isRunningAllowed || model.isRunningCognition)
            }
        }
        .font(.caption).foregroundStyle(RecallPalette.secondary)
    }
}
