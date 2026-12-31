import SwiftUI
import AppKit
import RecallKit

private func t(_ chinese: String, _ english: String) -> String { RecallLocalization.both(chinese, english) }

private func todayHeaderDateLabel(_ date: Date, calendar: Calendar = .current) -> String {
    if RecallLocalization.isEnglish {
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
    let comps = calendar.dateComponents([.month, .day, .weekday], from: date)
    let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let weekday = (comps.weekday ?? 1)
    let weekdayLabel = weekdays.indices.contains(weekday) ? weekdays[weekday] : ""
    return "\(comps.month ?? 1)月\(comps.day ?? 1)日 \(weekdayLabel)"
}

private func reviewDayAnchorLabel(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
    let dateText = todayHeaderDateLabel(day, calendar: calendar)
    let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
    if offset == 0 { return t("今天 · \(dateText)", "Today · \(dateText)") }
    if offset == 1 { return t("昨天 · \(dateText)", "Yesterday · \(dateText)") }
    if offset == 2 { return t("前天 · \(dateText)", "2 days ago · \(dateText)") }
    return dateText
}

struct QuickProgressDraft: Identifiable, Equatable {
    let id = UUID()
    var topicTitle: String
    var lockedTopic: Bool
    var markAsNextStep: Bool = false
    var defaultStatus: WorkEpisodeStatus = .progressed
    /// Lets a one-tap "unblock" save with an empty body; the sheet fills in a neutral line.
    var allowsEmptyDetail = false
    /// Original check item when opened from "可能遗漏 · 待核对" so renaming the topic retires the superseded check row.
    var sourceCheckItem: LocalBriefing.ResumeItem? = nil

    static func == (lhs: QuickProgressDraft, rhs: QuickProgressDraft) -> Bool {
        lhs.id == rhs.id
    }
}

/// "Today": ten-second context recovery — focus on the top #1 matter, scan the urgency-sorted queue,
/// keep waiting-on-others and missing-review prompts cleanly separated at the bottom.
package struct TodayWorkspaceView: View {
    @EnvironmentObject private var model: RecallAppModel
    @AppStorage("recall.today.tab") private var tab = TodayTab.overview.rawValue
    @State private var quickProgressDraft: QuickProgressDraft?
    @State private var isAddingCompletionNote = false
    @State private var completionNoteText = ""
    @State private var isSavingCompletionNote = false
    @FocusState private var isCompletionNoteFocused: Bool
    enum TodayTab: String { case overview, reviews, reminders }

    package init() {}

    private var proposedReminderCount: Int {
        model.proposedReminderCount
    }

    private var recentTopicTitles: [String] {
        Array(
            TopicListPresentation.sections(model.matterFiles, registry: model.state.topicRegistry)
                .active
                .map(\.title)
                .prefix(4)
        )
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.everyMinute) { context in
                todayHeader(now: context.date)
            }
            Divider()
            switch TodayTab(rawValue: tab) ?? .overview {
            case .overview:
                GeometryReader { viewport in
                    ScrollView {
                        TodayOverview(
                            wideLayout: viewport.size.width >= 940,
                            openQuickProgress: { draft in quickProgressDraft = draft },
                            switchToRemindersTab: { tab = TodayTab.reminders.rawValue },
                            switchToReviewsTab: { tab = TodayTab.reviews.rawValue }
                        )
                        .padding(24)
                        .frame(maxWidth: 1120, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            case .reviews:
                ReviewWorkspaceView(showsHeader: false)
            case .reminders:
                RemindersView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Navigation can switch to Today before this view exists, so read the request on appear as well.
        .onAppear { followDestination(); if model.reviewsRequested { tab = TodayTab.reviews.rawValue } }
        .onChange(of: model.navigationRevision) { _, _ in followDestination() }
        .onReceive(NotificationCenter.default.publisher(for: .recallOpenReminders)) { _ in tab = TodayTab.reminders.rawValue }
        .onChange(of: model.reviewsRequested) { _, requested in if requested { tab = TodayTab.reviews.rawValue } }
        .overlay(alignment: .bottom) { todayUndoBar }
        .animation(.easeInOut(duration: 0.2), value: model.todayUndo)
        .onChange(of: model.todayUndo?.id) { _, _ in
            isAddingCompletionNote = false
            completionNoteText = ""
            isSavingCompletionNote = false
        }
        .task(id: "\(model.todayUndo?.id.uuidString ?? "")|\(isAddingCompletionNote)") {
            guard let id = model.todayUndo?.id, !isAddingCompletionNote else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, model.todayUndo?.id == id, !isAddingCompletionNote else { return }
            model.todayUndo = nil
        }
        .sheet(item: $quickProgressDraft) { draft in
            QuickProgressSheet(draft: draft, recentTopics: recentTopicTitles) { note in
                let saved = await model.saveManualMatter(note)
                if saved, let sourceCheck = draft.sourceCheckItem {
                    let oldKey = DailyKnowledgeEngine.topicKey(sourceCheck.topicTitle ?? sourceCheck.title)
                    let newKey = DailyKnowledgeEngine.topicKey(note.title)
                    if oldKey != newKey {
                        await model.changeToday(sourceCheck, .dropped)
                    }
                }
                return saved
            }
        }
    }

    private var selectedTab: TodayTab { TodayTab(rawValue: tab) ?? .overview }

    @ViewBuilder private var todayUndoBar: some View {
        if let undo = model.todayUndo, selectedTab != .reviews {
            Group {
                if isAddingCompletionNote, let topicTitle = undo.completionNoteTopicTitle {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(RecallPalette.accent)
                        TextField(
                            t("写一句结果或结论，回车保存…", "Add a quick outcome note, press Return to save…"),
                            text: $completionNoteText
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .focused($isCompletionNoteFocused)
                        .disabled(isSavingCompletionNote)
                        .onSubmit { submitCompletionResultNote(topicTitle: topicTitle) }
                        .onExitCommand { cancelCompletionResultNote() }
                        Button(isSavingCompletionNote ? t("保存中…", "Saving…") : t("保存", "Save")) {
                            submitCompletionResultNote(topicTitle: topicTitle)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSavingCompletionNote || completionNoteText.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        Button(t("取消", "Cancel")) {
                            cancelCompletionResultNote()
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    .onExitCommand { cancelCompletionResultNote() }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(RecallPalette.accent)
                        Text(undo.label).font(.subheadline.weight(.medium)).lineLimit(1)
                        if undo.completionNoteTopicTitle != nil {
                            Button(t("补一句结果", "Add outcome")) {
                                withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                                    isAddingCompletionNote = true
                                }
                                DispatchQueue.main.async {
                                    isCompletionNoteFocused = true
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button(t("撤销", "Undo")) { model.undoTodayAction() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button { model.todayUndo = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(RecallPalette.secondary)
                            .accessibilityLabel(t("关闭", "Dismiss"))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
            .padding(.bottom, 22)
            .animation(.snappy(duration: 0.2, extraBounce: 0), value: isAddingCompletionNote)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func cancelCompletionResultNote() {
        isCompletionNoteFocused = false
        withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
            isAddingCompletionNote = false
            completionNoteText = ""
        }
    }

    private func submitCompletionResultNote(topicTitle: String) {
        let trimmed = completionNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !isSavingCompletionNote else { return }
        isSavingCompletionNote = true
        Task {
            let saved = await model.appendCompletionResultNote(topicTitle: topicTitle, detail: trimmed)
            isSavingCompletionNote = false
            if saved {
                isAddingCompletionNote = false
                completionNoteText = ""
            }
        }
    }

    private func todayHeader(now: Date) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                dateAndTabs(now: now)
                Spacer(minLength: 12)
                overviewActions
            }
            .frame(minHeight: 38)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    dateAnchor(now: now)
                    Spacer(minLength: 8)
                    overviewActions
                }
                tabRow
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .background(RecallPalette.background)
    }

    private func dateAnchor(now: Date) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(RecallPalette.secondary)
                .accessibilityHidden(true)
            Text(todayHeaderDateLabel(now))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func dateAndTabs(now: Date) -> some View {
        HStack(alignment: .center, spacing: 18) {
            dateAnchor(now: now)
            Rectangle()
                .fill(RecallPalette.border)
                .frame(width: 1, height: 16)
                .accessibilityHidden(true)
            tabRow
        }
    }

    private var tabRow: some View {
        HStack(spacing: 18) {
            tabButton(t("概览", "Overview"), .overview)
            tabButton(t("回顾", "Reviews"), .reviews)
            tabButton(
                t("待办", "To-dos"),
                .reminders,
                badgeLabel: proposedReminderCount > 0 ? t("\(proposedReminderCount) 待确认", "\(proposedReminderCount) pending") : nil,
                helpText: proposedReminderCount > 0
                    ? t("有 \(proposedReminderCount) 条从回顾识别到的待办等你确认", "\(proposedReminderCount) suggested to-dos waiting to confirm")
                    : nil
            )
        }
    }

    @ViewBuilder private var overviewActions: some View {
        if selectedTab == .overview {
            HStack(spacing: 10) {
                Button {
                    quickProgressDraft = QuickProgressDraft(topicTitle: "", lockedTopic: false)
                } label: {
                    Label(t("记下进展", "Log progress"), systemImage: "square.and.pencil")
                }
                .buttonStyle(RecallTonalButtonStyle())
                .help(t("记一条工作进展或给下次的自己留一句", "Log work progress or pin a next step"))
            }
        }
    }

    private func followDestination() {
        switch model.destination {
        case .daily?, .review?: tab = TodayTab.reviews.rawValue
        case .reminder?: tab = TodayTab.reminders.rawValue
        default: break
        }
    }

    private func tabButton(_ title: String, _ value: TodayTab, badgeLabel: String? = nil, helpText: String? = nil) -> some View {
        let selected = tab == value.rawValue
        return Button { tab = value.rawValue } label: {
            HStack(spacing: 6) {
                ZStack {
                    Text(title).font(.system(size: 15, weight: .semibold)).hidden()
                    Text(title).font(.system(size: 15, weight: selected ? .semibold : .regular))
                }
                if let badgeLabel {
                    Text(badgeLabel)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(RecallPalette.accent)
                        .background(RecallPalette.selected, in: Capsule())
                        .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.22), lineWidth: 1))
                }
            }
            .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 9)
            .overlay(alignment: .bottom) {
                if selected {
                    Rectangle().fill(RecallPalette.accent).frame(height: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(false)
        .help(helpText ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TodayOverview: View {
    @EnvironmentObject private var model: RecallAppModel
    let wideLayout: Bool
    let openQuickProgress: (QuickProgressDraft) -> Void
    let switchToRemindersTab: () -> Void
    let switchToReviewsTab: () -> Void

    @State private var finishingTopic: LocalBriefing.ResumeItem?
    @State private var showsAllResume = false
    @State private var showsSetAside = false
    @State private var showsAllChecks = false
    @State private var showsAllWaiting = false
    @State private var showsAllProposed = false
    @State private var showsAllCommitments = false
    @State private var showsEveningChecks = false
    @State private var showsOverflowContext = false
    @State private var confirmingDismissChecks: [LocalBriefing.ResumeItem]?
    @State private var confirmingDismissStaleChecks: [LocalBriefing.ResumeItem]?
    @State private var confirmingClearInbox = false
    @AppStorage("recall.today.dismissedWeeklyPromptWeek") private var dismissedWeeklyPromptWeek = ""
    @State private var inlineNoteCaptureID: UUID?
    @State private var inlineNoteDraft = ""
    @State private var inlineComposer: InlineTodayComposer?
    @State private var inlineText = ""
    @State private var inlineIsBlocked = false
    @State private var inlinePinToTop = false
    @State private var isSavingInline = false
    @FocusState private var focusedInlineField: InlineFieldFocus?

    private enum InlineFieldFocus: Hashable {
        case cardComposer(String)
        case recentCapture(UUID)
    }

    private struct InlineTodayComposer: Equatable {
        enum Mode: Equatable { case unblockedFollowUp, logProgress }
        let itemID: String
        let item: LocalBriefing.ResumeItem
        let mode: Mode
    }

    private enum ContextSlot: String, Identifiable {
        case dueReminders
        case latestReview
        case checks
        case commitments
        case cognitiveSignal
        case hints
        case offlineDay

        var id: String { rawValue }

        var label: String {
            switch self {
            case .dueReminders: return t("到期提醒", "Due reminders")
            case .latestReview: return t("关键变化", "Key changes")
            case .checks: return t("这几件做完了吗？", "Are these done?")
            case .commitments: return t("我答应的事", "Promises")
            case .cognitiveSignal: return t("思考线索", "Thinking")
            case .hints: return t("历史提示", "Hints")
            case .offlineDay: return t("本地回顾", "Local review")
            }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            overview(model.todayOverviewSnapshot(now: context.date), now: context.date)
        }
        .alert(t("结束整个主题？", "Finish the entire topic?"), isPresented: Binding(
            get: { finishingTopic != nil }, set: { if !$0 { finishingTopic = nil } }
        ), presenting: finishingTopic) { item in
            Button(t("结束整个主题", "Finish topic"), role: .destructive) {
                if let file = model.resolveMatterFile(for: item) { Task { await model.completeMatter(file) } }
            }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(t("「\(item.topicTitle ?? item.title)」下的其他待续事项也会移出概览。", "This removes all other items under this topic from Today."))
        }
        .confirmationDialog(
            t("确认忽略这 \(confirmingDismissChecks?.count ?? 0) 件待确认事项？",
              "Dismiss all \(confirmingDismissChecks?.count ?? 0) items?"),
            isPresented: Binding(
                get: { confirmingDismissChecks != nil },
                set: { if !$0 { confirmingDismissChecks = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(t("确认忽略", "Dismiss all"), role: .destructive) {
                if let items = confirmingDismissChecks {
                    Task { await model.dismissTodayChecks(items) }
                }
                confirmingDismissChecks = nil
            }
            Button(t("取消", "Cancel"), role: .cancel) { confirmingDismissChecks = nil }
        } message: {
            Text(t("仅从「今天」移出，可在「已处理与暂放」或底部撤销栏一键恢复。",
                   "Only removed from Today. Restore anytime from Handled or paused, or via Undo."))
        }
        .confirmationDialog(
            t("确认清理这 \(confirmingDismissStaleChecks?.count ?? 0) 件两周前的旧记录？",
              "Dismiss \(confirmingDismissStaleChecks?.count ?? 0) records older than 2 weeks?"),
            isPresented: Binding(
                get: { confirmingDismissStaleChecks != nil },
                set: { if !$0 { confirmingDismissStaleChecks = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(t("确认清理", "Dismiss"), role: .destructive) {
                if let items = confirmingDismissStaleChecks {
                    Task { await model.dismissTodayChecks(items) }
                }
                confirmingDismissStaleChecks = nil
            }
            Button(t("取消", "Cancel"), role: .cancel) { confirmingDismissStaleChecks = nil }
        } message: {
            Text(t("仅从「今天」移出，原始记录仍保留在回顾与时间线中，可在底部撤销栏一键恢复。",
                   "Only removed from Today. Original records remain in Reviews and Timeline, and you can undo right away."))
        }
        .confirmationDialog(
            t("确认清除全部 \(model.state.attentionInbox.count) 条收件箱通知？",
              "Clear all \(model.state.attentionInbox.count) inbox notices?"),
            isPresented: $confirmingClearInbox,
            titleVisibility: .visible
        ) {
            Button(t("确认清除", "Clear all"), role: .destructive) {
                model.dismissAttention(Set(model.state.attentionInbox.map(\.id)), allowUndo: true)
            }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(t("清除后可在底部撤销栏一键恢复。", "You can restore them from the Undo bar right away."))
        }
    }

    private func overview(_ snapshot: RecallAppModel.TodayOverviewSnapshot, now: Date) -> some View {
        let data = snapshot.overviewData
        let fullBrief = snapshot.overviewData.brief
        let visibleActionItems = showsAllResume ? fullBrief.actionItems : snapshot.overviewData.collapsedActionItems
        var brief = fullBrief
        // Secondary reminders have their own list in the context column.
        brief.actionItems = visibleActionItems.filter { $0.kind != .dueReminder || $0.id == fullBrief.actionItems.first?.id }
        let proposed = snapshot.proposedReminders
        let iOweCommitments = snapshot.overviewData.iOweCommitments
        let latestSummary = snapshot.latestSummary
        let topCognitiveSignal = model.topTodayCognitiveSignal()
        let offlineMode = !model.state.isModelReady
        let sparseBeginner = model.state.captures.count < 15 && model.matterFiles.isEmpty
        let due = fullBrief.actionItems.filter { $0.kind == .dueReminder && $0.id != fullBrief.actionItems.first?.id }
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -14, to: todayStart) ?? .distantPast
        let recentChecks = fullBrief.checks.filter { $0.date >= cutoff }
        let staleChecks = fullBrief.checks.filter { $0.date < cutoff }
        // Only promote Checks into a primary card when there are actionable checks within 14 days;
        // older >2-week records sit quietly in a compact one-line strip at the bottom.
        let activeSlots: [ContextSlot] = {
            var slots: [ContextSlot] = []
            if !due.isEmpty { slots.append(.dueReminders) }
            if data.moment == .evening, latestSummary != nil { slots.append(.latestReview) }
            if !recentChecks.isEmpty { slots.append(.checks) }
            if !iOweCommitments.isEmpty { slots.append(.commitments) }
            if data.moment == .morning, latestSummary != nil { slots.append(.latestReview) }
            if !sparseBeginner, topCognitiveSignal != nil { slots.append(.cognitiveSignal) }
            if !sparseBeginner, !data.hints.isEmpty { slots.append(.hints) }
            if data.moment == .working, latestSummary != nil { slots.append(.latestReview) }
            if offlineMode { slots.append(.offlineDay) }
            return slots
        }()
        let hasRightColumnContent = !activeSlots.isEmpty || !staleChecks.isEmpty
        // Keep up to 3 reference cards balanced with the left column; fold 4+ into one unified toggle.
        let primarySlots = Array(activeSlots.prefix(3))
        let overflowSlots = Array(activeSlots.dropFirst(3))

        @ViewBuilder
        func renderSlot(_ slot: ContextSlot) -> some View {
            switch slot {
            case .dueReminders:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(t("到期提醒", "Due reminders")).font(.headline).lineLimit(1)
                        RecallStatusBadge(title: t("\(due.count) 条", "\(due.count)"), tone: .warning, icon: "clock")
                        Spacer(minLength: 8)
                        Button(t("查看全部", "All")) { switchToRemindersTab() }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(false)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                            .fixedSize()
                    }
                    ForEach(due.prefix(4)) { item in
                        Button { openItem(item) } label: {
                            HStack(spacing: 6) {
                                Text(item.title).font(.callout).lineLimit(1)
                                Spacer()
                                HStack(spacing: 3) {
                                    Image(systemName: item.date < now ? "clock.badge.exclamationmark" : "clock")
                                        .font(.caption2)
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                }
                                .foregroundStyle(item.date < now ? RecallPalette.warning : RecallPalette.secondary)
                                .fixedSize()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled(false)
                    }
                }.recallSurface(padding: 16)
            case .latestReview:
                if let latestSummary {
                    recentReview(latestSummary, changes: data.changes, now: now)
                }
            case .checks:
                checkSection(recentChecks: recentChecks, staleChecks: staleChecks, moment: data.moment, now: now)
            case .commitments:
                commitmentsSection(iOweCommitments)
            case .cognitiveSignal:
                if let topCognitiveSignal {
                    TodayCognitiveSignalCard(signal: topCognitiveSignal)
                }
            case .hints:
                ForEach(data.hints) { hint in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(hint.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.secondary)
                        Text(hint.text)
                            .font(.callout)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(t("查看依据", "View evidence")) { model.openSources(hint.sources) }
                                .buttonStyle(.plain).focusEffectDisabled(false).foregroundStyle(RecallPalette.accent)
                            Spacer()
                            Button(t("不相关", "Not relevant")) {
                                Task { await model.dismissTodayHint(hint, focus: fullBrief.actionItems.first) }
                            }
                            .buttonStyle(.plain).focusEffectDisabled(false).foregroundStyle(RecallPalette.secondary)
                        }
                        .font(.caption.weight(.medium))
                        .padding(.top, 2)
                    }.recallSurface(padding: 16)
                }
            case .offlineDay:
                OfflineDayCard()
            }
        }

        let contextColumn = VStack(alignment: .leading, spacing: 14) {
            ForEach(primarySlots) { slot in
                renderSlot(slot)
            }
            if !overflowSlots.isEmpty {
                if showsOverflowContext {
                    ForEach(overflowSlots) { slot in
                        renderSlot(slot)
                    }
                }
                RecallExpandToggle(
                    title: showsOverflowContext
                        ? t("收起更多参考", "Hide additional context")
                        : t("更多背景参考（\(overflowSlots.count)）", "More context (\(overflowSlots.count))"),
                    subtitle: overflowSlots.map(\.label).joined(separator: " · "),
                    isExpanded: showsOverflowContext,
                    prominentSurface: true
                ) {
                    withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                        showsOverflowContext.toggle()
                    }
                }
            }
            if recentChecks.isEmpty && !staleChecks.isEmpty {
                staleChecksCompactStrip(staleChecks)
            }
        }
        .animation(.snappy(duration: 0.2, extraBounce: 0), value: showsOverflowContext)
        let actions = VStack(alignment: .leading, spacing: 16) {
            if let wrapUp = fridayWeeklyWrapUpPrompt(now: now) {
                weeklyWrapUpBanner(count: wrapUp.count, weekKey: wrapUp.weekKey)
            }
            resumeSection(brief, fullBrief: fullBrief, moment: data.moment, sameTopicExtra: data.sameTopicExtraCount, now: now)
            if !proposed.isEmpty { proposedRemindersCard(proposed) }
        }
        return VStack(alignment: .leading, spacing: 18) {
            if model.shouldAskAboutPersona { personaQuestion }
            if !model.state.attentionInbox.isEmpty { inbox }
            if wideLayout && hasRightColumnContent {
                HStack(alignment: .top, spacing: 24) {
                    actions.frame(maxWidth: .infinity, alignment: .topLeading)
                    contextColumn.frame(width: 352, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    actions
                    contextColumn
                }
                .frame(maxWidth: 740, alignment: .leading)
            }
        }
    }

    private func staleChecksCompactStrip(_ staleChecks: [LocalBriefing.ResumeItem]) -> some View {
        HStack(spacing: 8) {
            Text(t("\(staleChecks.count) 件两周前的旧记录", "\(staleChecks.count) records older than 2 weeks"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button(t("清理", "Dismiss")) {
                confirmingDismissStaleChecks = staleChecks
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)
            .font(.caption.weight(.medium))
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize()
            Text("·")
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            Button(t("去回顾查看", "View in Reviews")) {
                switchToReviewsTab()
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)
            .font(.caption.weight(.medium))
            .foregroundStyle(RecallPalette.accent)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RecallPalette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(RecallPalette.border.opacity(0.75), lineWidth: 1))
    }

    private func checkSection(recentChecks: [LocalBriefing.ResumeItem], staleChecks: [LocalBriefing.ResumeItem], moment: LocalBriefing.Moment, now: Date) -> some View {
        let folded = moment == .evening && !showsEveningChecks
        return Group {
            if folded {
                HStack(spacing: 8) {
                    Text(t("这几件做完了吗？", "Are these done?")).font(.headline).lineLimit(1)
                    RecallStatusBadge(title: t("\(recentChecks.count) 件", "\(recentChecks.count)"))
                    Spacer(minLength: 8)
                    Button(t("展开", "Show")) { withAnimation(.snappy(duration: 0.2, extraBounce: 0)) { showsEveningChecks = true } }
                        .buttonStyle(.plain)
                        .focusEffectDisabled(false)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .fixedSize()
                }
                .recallSurface(padding: 16)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(t("这几件做完了吗？", "Are these done?")).font(.headline).lineLimit(1)
                        RecallStatusBadge(title: t("\(recentChecks.count) 件", "\(recentChecks.count)"))
                        Spacer(minLength: 8)
                        if recentChecks.count >= 2 {
                            Button(t("全部忽略", "Dismiss all")) {
                                confirmingDismissChecks = recentChecks
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(false)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize()
                        }
                    }
                    let visibleChecks = showsAllChecks ? recentChecks : Array(recentChecks.prefix(3))
                    ForEach(Array(visibleChecks.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().opacity(0.45) }
                        checkRow(item, now: now)
                    }
                    if recentChecks.count > 3 {
                        RecallExpandToggle(
                            title: showsAllChecks
                                ? t("收起其余 \(recentChecks.count - 3) 件", "Show fewer")
                                : t("展开其余 \(recentChecks.count - 3) 件", "Show \(recentChecks.count - 3) more"),
                            isExpanded: showsAllChecks
                        ) {
                            withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                                showsAllChecks.toggle()
                            }
                        }
                    }
                    if !staleChecks.isEmpty {
                        Divider().opacity(0.45)
                        HStack(spacing: 8) {
                            Text(t("另有 \(staleChecks.count) 件两周前旧记录", "\(staleChecks.count) older than 2 weeks"))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Button(t("清理", "Dismiss")) {
                                confirmingDismissStaleChecks = staleChecks
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(false)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize()
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                            Button(t("去回顾查看", "View in Reviews")) {
                                switchToReviewsTab()
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(false)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                            .fixedSize()
                        }
                    }
                }
                .recallSurface(padding: 16)
            }
        }
    }

    private func checkRow(_ item: LocalBriefing.ResumeItem, now: Date) -> some View {
        TodayCheckRowView(
            item: item,
            reasonText: item.checkReason(now: now),
            onOpenEvidence: { model.openSources(item.evidenceIDs) },
            onLogProgress: {
                openQuickProgress(QuickProgressDraft(
                    topicTitle: item.topicTitle ?? item.title,
                    lockedTopic: true,
                    sourceCheckItem: item
                ))
            },
            onMarkDone: { Task { await model.finishTodayItem(item) } },
            onKeepOpen: { Task { await model.keepTodayCheckOpen(item) } },
            onDrop: { setAsideItem(item, .dropped) }
        )
    }

    // MARK: - Resume ("接着干": Top Focus Card + Compact Queue + Waiting + Review Prompt)

    private func resumeSection(_ brief: LocalBriefing.TodayBrief, fullBrief: LocalBriefing.TodayBrief, moment: LocalBriefing.Moment, sameTopicExtra: [String: Int], now: Date) -> some View {
        // While the user is viewing the inline unblocked follow-up bar, hold that item in the Focus slot
        // so removing the blocked badge does not abruptly jump the card out from under their cursor.
        let orderedActionItems: [LocalBriefing.ResumeItem] = {
            guard let composer = inlineComposer, composer.mode == .unblockedFollowUp else {
                return brief.actionItems
            }
            if let held = fullBrief.actionItems.first(where: { $0.id == composer.itemID }) {
                return [held] + brief.actionItems.filter { $0.id != held.id }
            }
            return brief.actionItems
        }()
        let blockedCount = orderedActionItems.filter(\.isBlocked).count
        let shownMatterCount = orderedActionItems.filter { $0.kind == .openMatter }.count
        let fullOpenMatterCount = fullBrief.actionItems.filter { $0.kind == .openMatter }.count
        let hiddenOpenCount = max(0, fullOpenMatterCount - shownMatterCount)
        let queueItems = Array(orderedActionItems.dropFirst())

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(moment == .morning ? t("今天先做什么", "Start your day") :
                         moment == .evening ? t("收尾与明天的准备", "Wrap up and plan") : t("接着干", "Resume"))
                        .font(.headline)
                    if blockedCount > 0 {
                        RecallStatusBadge(
                            title: t("\(blockedCount) 项卡住了", "\(blockedCount) blocked"),
                            warning: true,
                            icon: "exclamationmark.triangle.fill"
                        )
                    }
                }
                Text(resumeSubtitle(orderedActionItems: orderedActionItems, brief: brief, hiddenOpenCount: hiddenOpenCount))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }

            if let focus = orderedActionItems.first {
                focusMatterCard(focus, fullBrief: fullBrief, now: now)

                if !queueItems.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(queueItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().opacity(0.5) }
                            compactQueueRow(item, extraSameTopic: showsAllResume ? 0 : sameTopicExtra[item.id] ?? 0, now: now)
                            if inlineComposer?.itemID == item.id {
                                inlineComposerPanel(for: item)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 10)
                            }
                        }
                    }
                    .animation(.snappy(duration: 0.22, extraBounce: 0), value: inlineComposer)
                }

                if hiddenOpenCount > 0 || showsAllResume {
                    RecallExpandToggle(
                        title: showsAllResume
                            ? t("收起较早事项", "Show fewer")
                            : t("展开其余 \(hiddenOpenCount) 件待续事项", "Show \(hiddenOpenCount) more items"),
                        isExpanded: showsAllResume
                    ) {
                        withAnimation(.snappy(duration: 0.18, extraBounce: 0)) { showsAllResume.toggle() }
                    }
                }
            } else {
                emptyActionState(hasWaiting: !brief.waitingItems.isEmpty)
            }

            if !brief.waitingItems.isEmpty {
                waitingSubsection(brief.waitingItems)
            }

            if !brief.setAside.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    RecallExpandToggle(
                        title: t("已处理与暂放 · \(brief.setAside.count)", "Handled or paused · \(brief.setAside.count)"),
                        isExpanded: showsSetAside
                    ) {
                        withAnimation(.snappy(duration: 0.18, extraBounce: 0)) { showsSetAside.toggle() }
                    }
                    if showsSetAside {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(brief.setAside) { item in
                                TodaySetAsideRowView(
                                    label: dispositionLabel(item),
                                    title: item.title,
                                    onRestore: { Task { await model.restoreTodayItem(item) } }
                                )
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.top, 2)
                    }
                }
            }
            if let missing = brief.missingReview {
                missingReviewSubsection(missing)
            }
        }
        .recallSurface()
    }

    private func resumeSubtitle(orderedActionItems: [LocalBriefing.ResumeItem], brief: LocalBriefing.TodayBrief, hiddenOpenCount: Int) -> String {
        let totalActions = orderedActionItems.count + hiddenOpenCount
        if totalActions == 0 {
            if !brief.waitingItems.isEmpty {
                return t("下方有 \(brief.waitingItems.count) 件正在等结果", "Nothing needs immediate action right now; \(brief.waitingItems.count) waiting on others below")
            }
            return t("来自最近回顾和手动记录里尚未闭环的事，有据才列。", "Only evidence-backed unfinished work from recent reviews and notes.")
        }
        if totalActions == 1 {
            return t("当前有 1 件可接续的事", "One item to resume")
        }
        let rest = totalActions - 1
        return t("另有 \(rest) 件可接续", "Start with the top focus item; \(rest) more below ordered by urgency")
    }

    private func recentRawCapturesForToday() -> [CaptureRecord] {
        let cutoff = Calendar.current.date(byAdding: .hour, value: -48, to: .now) ?? .distantPast
        let excluded = model.state.privacy.excludedBundleIdentifiers
        var recent: [CaptureRecord] = []
        recent.reserveCapacity(6)
        for record in model.state.captures {
            guard record.createdAt >= cutoff, record.eventTemplate != .dailyReview,
                  record.memoryDirective == nil, record.isMemoryEvidenceArchive != true,
                  !excluded.contains(record.sourceBundleIdentifier ?? "") else { continue }
            if recent.count == 5, let oldest = recent.last, record.createdAt <= oldest.createdAt { continue }
            let position = recent.firstIndex { $0.createdAt < record.createdAt } ?? recent.count
            recent.insert(record, at: position)
            if recent.count > 5 { recent.removeLast() }
        }
        return recent
    }

    private func fridayWeeklyWrapUpPrompt(now: Date = .now) -> (count: Int, weekKey: String)? {
        let calendar = Calendar.current
        let weekday = calendar.component(.weekday, from: now) // 1 = Sun, 6 = Fri, 7 = Sat
        let hour = calendar.component(.hour, from: now)
        let isWrapUpWindow = (weekday == 6 && hour >= 14) || weekday == 7 || weekday == 1
        guard isWrapUpWindow else { return nil }
        let weekOfYear = calendar.component(.weekOfYear, from: now)
        let yearForWeek = calendar.component(.yearForWeekOfYear, from: now)
        let weekKey = "\(yearForWeek)-W\(weekOfYear)"
        guard dismissedWeeklyPromptWeek != weekKey else { return nil }
        guard let weekInterval = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
        let alreadyReviewedThisWeek = model.state.weeklyReports.contains { report in
            report.isReadable && report.period.end >= weekInterval.start && report.createdAt >= weekInterval.start
        }
        guard !alreadyReviewedThisWeek else { return nil }
        let weekCount = model.state.captures.lazy.filter {
            $0.createdAt >= weekInterval.start && $0.createdAt <= now && $0.eventTemplate != .dailyReview && $0.memoryDirective == nil
        }.count
        guard weekCount >= 3 else { return nil }
        return (weekCount, weekKey)
    }

    private func weeklyWrapUpBanner(count: Int, weekKey: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.title3)
                .foregroundStyle(RecallPalette.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(t("本周已保存 \(count) 条工作记录", "\(count) work records saved this week"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                Text(t("选择时间范围和模板，整理一份可查看来源的周报。", "Choose dates and a template for a weekly review with sources."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
            Spacer(minLength: 8)
            if model.state.isModelReady {
                Button(t("新建周报…", "New weekly review…")) {
                    model.weeklyReportToOpen = nil
                    model.openWeeklyComposerRequested = true
                    switchToReviewsTab()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button(t("连接模型生成…", "Connect model…")) {
                    model.showsModelConnectionSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button {
                dismissedWeeklyPromptWeek = weekKey
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
            .buttonStyle(.plain)
            .help(t("本周先不提示", "Dismiss for this week"))
            .accessibilityLabel(t("本周不再提示生成周报", "Hide the weekly review prompt for this week"))
        }
        .padding(14)
        .background(RecallPalette.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(RecallPalette.accent.opacity(0.28), lineWidth: 1))
    }

    private func emptyActionState(hasWaiting: Bool) -> some View {
        let recent = recentRawCapturesForToday()
        return VStack(alignment: .leading, spacing: 12) {
            if recent.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.title3)
                        .foregroundStyle(RecallPalette.accent)
                    Text(t("当前没有明确的下一步", "No confirmed next step"))
                        .font(.subheadline.weight(.semibold))
                }
                if !hasWaiting {
                    Text(t("点「记下进展」写下做到哪一步，下次打开时接着做。", "Use Log progress to leave a starting point for next time."))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(t("近 48 小时的记录", "Records from the last 48 hours"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RecallPalette.text)
                        RecallStatusBadge(title: "\(recent.count)")
                        Spacer()
                        if !model.state.isModelReady {
                            Button(t("连接模型…", "Connect model…")) {
                                model.showsModelConnectionSheet = true
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                        }
                    }
                    Text(t("最多显示最近 5 条。点标题查看原文，在更多操作中设置提醒。", "Up to five recent records. Open a title for details or use More to set a reminder."))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(recent) { record in
                            recentCaptureHomeRow(record)
                        }
                    }
                }
            }
            HStack(spacing: 12) {
                Button(t("记下进展", "Log progress")) {
                    openQuickProgress(QuickProgressDraft(topicTitle: "", lockedTopic: false))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(t("快速记一句", "Quick note")) {
                    model.showsTextEntry = true
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(RecallPalette.accent)
                if !model.matterFiles.isEmpty {
                    Button(t("浏览全部主题", "Browse topics")) {
                        model.openMattersSectionRequested = true
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func recentCaptureHomeRow(_ record: CaptureRecord) -> some View {
        let title = CapturePresentation(capture: record).title
        let appName = record.sourceAppName ?? t("本机记录", "Local record")
        let isEditingNote = inlineNoteCaptureID == record.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    model.sourceToOpen = record
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.userNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? (record.userNote ?? title) : title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(RecallPalette.text)
                            .lineLimit(1)
                        Text("\(appName) · \(TopicListPresentation.relativeTime(record.createdAt))")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    if !isEditingNote {
                        Button(record.userNote == nil ? t("添加备注", "Add note") : t("编辑备注", "Edit note")) {
                            inlineNoteDraft = record.userNote ?? ""
                            inlineNoteCaptureID = record.id
                            DispatchQueue.main.async { focusedInlineField = .recentCapture(record.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(inlineNoteCaptureID != nil)
                        .help(inlineNoteCaptureID == nil ? t("编辑这条记录的备注", "Edit this note") : t("请先保存或取消正在编辑的备注", "Save or cancel the current note first"))
                    }

                    RecallOverflowMenu(
                        accessibilityLabel: t("更多记录操作", "More record actions"),
                        helpText: t("更多操作", "More actions")
                    ) {
                        Button(t("设提醒…", "Remind me…")) {
                            model.prepareReminder(
                                title: record.userNote ?? title,
                                detail: appName,
                                sourceIDs: [record.id]
                            )
                        }
                        Button(t("查看详情", "View details")) {
                            model.sourceToOpen = record
                        }
                    }
                }
                .fixedSize()
            }
            if isEditingNote {
                HStack(spacing: 6) {
                    TextField(t("下一步打算做什么？", "What do you want to do next?"), text: $inlineNoteDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedInlineField, equals: .recentCapture(record.id))
                        .onSubmit {
                            model.setNote(record.id, note: inlineNoteDraft)
                            inlineNoteCaptureID = nil
                        }
                        .onExitCommand {
                            focusedInlineField = nil
                            inlineNoteCaptureID = nil
                        }
                    Button(t("保存", "Save")) {
                        model.setNote(record.id, note: inlineNoteDraft)
                        inlineNoteCaptureID = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button(t("取消", "Cancel")) { inlineNoteCaptureID = nil }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .onDisappear {
            if inlineNoteCaptureID == record.id { inlineNoteCaptureID = nil }
        }
        .background(RecallPalette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RecallPalette.border.opacity(0.7), lineWidth: 1))
    }

    // MARK: - Top Expanded Focus Card

    private func focusMatterCard(_ item: LocalBriefing.ResumeItem, fullBrief: LocalBriefing.TodayBrief, now: Date) -> some View {
        let isWarning = item.isBlocked || (item.kind == .dueReminder && item.date < now)
        let primaryHeadline: String = {
            if item.kind == .dueReminder { return item.title }
            return item.displayHeadline
        }()
        let contextBody: String = {
            let raw = item.kind == .dueReminder ? item.summaryText : item.compactContext
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != primaryHeadline, !primaryHeadline.contains(trimmed) else { return "" }
            return trimmed
        }()
        let showFocusBadge: String? = {
            if isWarning { return statusBadgeText(for: item, now: now) }
            if item.hasUserNextStep { return t("下一步", "Next step") }
            if item.stage == .validation || item.stage == .local { return item.stage.title }
            return nil
        }()
        let highlightReason: String? = {
            guard item.kind == .openMatter else { return nil }
            let informative = item.reason.contains("长期目标") || item.reason.contains("优先处理")
                || item.reason.contains("这个时段") || item.reason.contains("goal")
                || item.reason.contains("preferred") || item.reason.contains("around this time")
            return informative ? item.reason : nil
        }()
        let siblingOpenCount = model.otherOpenCountInSameTopic(for: item, in: fullBrief)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if let badge = showFocusBadge {
                    semanticStatusPill(badge, icon: statusIcon(for: item, now: now), isWarning: isWarning)
                }
                HStack(spacing: 4) {
                    if item.kind == .dueReminder {
                        Image(systemName: item.date < now ? "clock.badge.exclamationmark" : "clock")
                            .font(.caption2)
                            .accessibilityHidden(true)
                    }
                    Text(focusMetaLine(for: item, now: now))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(RecallPalette.secondary)
                Spacer(minLength: 8)
                RecallOverflowMenu(
                    accessibilityLabel: t("更多操作", "More actions"),
                    helpText: t("更多操作", "More actions")
                ) {
                    if !item.evidenceIDs.isEmpty {
                        Button(t("查看上次记录", "View last record")) { model.openSources(item.evidenceIDs) }
                    }
                    Button(item.kind == .dueReminder ? t("查看提醒详情", "Open reminder") : t("打开主题详情", "Open topic")) {
                        openItem(item)
                    }
                    if item.kind == .openMatter {
                        if item.isBlocked {
                            Button(t("记一句进展", "Log progress")) {
                                toggleInlineProgress(for: item)
                            }
                        }
                        Divider()
                        feedback(item)
                        if siblingOpenCount > 0, model.resolveMatterFile(for: item)?.latest.status.isOpenMatter == true {
                            Divider()
                            Button(t("结束整个主题…", "Finish entire topic…"), role: .destructive) {
                                finishingTopic = item
                            }
                        }
                    }
                }
            }

            Button {
                openItem(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(primaryHeadline)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(RecallPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    if !contextBody.isEmpty {
                        Text(contextBody)
                            .font(.system(size: 14))
                            .foregroundStyle(RecallPalette.text.opacity(0.86))
                            .lineLimit(2)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }

                    if let highlightReason {
                        Text(highlightReason)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { focusControls(item) }
                VStack(alignment: .leading, spacing: 6) { focusControls(item) }
            }

            if inlineComposer?.itemID == item.id {
                inlineComposerPanel(for: item)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.28), lineWidth: 1)
        )
        .animation(.snappy(duration: 0.22, extraBounce: 0), value: inlineComposer)
        .contextMenu { rowContextMenu(item) }
    }

    /// Single-primary-button hierarchy:
    /// - Blocked card: solid primary = 已解除阻碍 | secondary = 完成了 | text button = 暂不跟进
    /// - Non-blocked card: no forced solid primary | secondary = 完成了, 记一句进展 | text button = 暂不跟进
    @ViewBuilder private func focusControls(_ item: LocalBriefing.ResumeItem) -> some View {
        if item.kind == .openMatter {
            if item.isBlocked {
                Button {
                    startUnblockFlow(for: item)
                } label: {
                    Label(t("已解除阻碍", "Unblocked"), systemImage: "lock.open")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    closeInlineIfMatching(item)
                    Task { await model.finishTodayItem(item) }
                } label: {
                    Label(t("完成了", "Done"), systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button {
                    closeInlineIfMatching(item)
                    Task { await model.finishTodayItem(item) }
                } label: {
                    Label(t("完成了", "Done"), systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(t("记一句进展", "Log progress")) {
                    toggleInlineProgress(for: item)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            RecallActionMenu(t("暂不跟进", "Pause"), size: .small, textOnly: true) { setAsideChoices(item) }
                .help(t("推迟到明天或下周，或不再在「今天」提醒；保留所有记录", "Defer to tomorrow or next week, or stop reminding in Today while keeping all records"))
        } else if item.kind == .dueReminder,
                  let id = item.reminderID,
                  let reminder = model.state.reminders.first(where: { $0.id == id }) {
            Button {
                Task { await model.completeResumeItem(item) }
            } label: {
                Label(t("完成了", "Done"), systemImage: "checkmark")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            RecallActionMenu(t("稍后提醒", "Snooze"), size: .small, textOnly: true) {
                ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                    Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                        model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                    }
                }
            }
            .help(t("推迟这条提醒的时间", "Snooze this reminder"))
        }
        focusPrimaryEntryControls(for: item)
    }

    private func startUnblockFlow(for item: LocalBriefing.ResumeItem) {
        withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
            inlineComposer = InlineTodayComposer(itemID: item.id, item: item, mode: .unblockedFollowUp)
            inlineText = ""
            inlineIsBlocked = false
            inlinePinToTop = false
        }
        DispatchQueue.main.async {
            focusedInlineField = .cardComposer(item.id)
        }
        Task {
            await model.unblockTodayItem(item, announceUndo: false)
        }
    }

    private func toggleInlineProgress(for item: LocalBriefing.ResumeItem) {
        let closing = inlineComposer?.itemID == item.id && inlineComposer?.mode == .logProgress
        withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
            if closing {
                inlineComposer = nil
                inlineText = ""
            } else {
                inlineComposer = InlineTodayComposer(itemID: item.id, item: item, mode: .logProgress)
                inlineText = ""
                inlineIsBlocked = item.status == .blocked
                inlinePinToTop = false
            }
        }
        if closing {
            focusedInlineField = nil
        } else {
            DispatchQueue.main.async {
                focusedInlineField = .cardComposer(item.id)
            }
        }
    }

    private func closeInlineIfMatching(_ item: LocalBriefing.ResumeItem) {
        if inlineComposer?.itemID == item.id {
            focusedInlineField = nil
            withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                inlineComposer = nil
                inlineText = ""
            }
        }
    }

    private func skipUnblockFollowUp(for item: LocalBriefing.ResumeItem) {
        let original = inlineComposer?.item ?? item
        focusedInlineField = nil
        withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
            inlineComposer = nil
            inlineText = ""
        }
        let displayName = original.topicTitle ?? original.compactTitle
        model.todayUndo = TodayUndoNotice(
            label: t("已解除「\(displayName)」的阻碍", "Unblocked “\(displayName)”"),
            kind: .unblocked(original)
        )
    }

    private func cancelInlineProgress() {
        focusedInlineField = nil
        withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
            inlineComposer = nil
            inlineText = ""
        }
    }

    private func submitInlineComposer(for item: LocalBriefing.ResumeItem, mode: InlineTodayComposer.Mode) {
        let trimmed = inlineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !isSavingInline else { return }
        isSavingInline = true
        let status: WorkEpisodeStatus = (mode == .logProgress && inlineIsBlocked) ? .blocked : .progressed
        let pin = (mode == .logProgress) ? inlinePinToTop : false
        Task {
            let saved = await model.logProgressForTodayItem(item, detail: trimmed, status: status, pinToTop: pin)
            isSavingInline = false
            if saved {
                focusedInlineField = nil
                withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                    inlineComposer = nil
                    inlineText = ""
                }
            }
        }
    }

    @ViewBuilder
    private func inlineComposerPanel(for item: LocalBriefing.ResumeItem) -> some View {
        let mode = inlineComposer?.mode ?? .logProgress
        let trimmedCount = inlineText.trimmingCharacters(in: .whitespacesAndNewlines).count

        VStack(alignment: .leading, spacing: 8) {
            if mode == .unblockedFollowUp {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                    Text(t("阻碍已解除，要顺手留一句接下来做什么吗？（可不填）", "Unblocked. Jot down a quick next step? (Optional)"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.text.opacity(0.85))
                }
                HStack(spacing: 8) {
                    TextField(
                        t("例如：已删完缓存，下一步清理旧镜像…", "e.g. Cache cleared, next check remaining files…"),
                        text: $inlineText
                    )
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedInlineField, equals: .cardComposer(item.id))
                    .disabled(isSavingInline)
                    .onSubmit { submitInlineComposer(for: item, mode: .unblockedFollowUp) }
                    .onExitCommand { skipUnblockFollowUp(for: item) }

                    Button(isSavingInline ? t("保存中…", "Saving…") : t("保存", "Save")) {
                        submitInlineComposer(for: item, mode: .unblockedFollowUp)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSavingInline || trimmedCount < 2)

                    Button(t("跳过", "Skip")) {
                        skipUnblockFollowUp(for: item)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                }
            } else {
                TextField(
                    t("推进到哪了，或写一句下次从哪开始…", "What moved forward, or where to start next…"),
                    text: $inlineText
                )
                .textFieldStyle(.roundedBorder)
                .focused($focusedInlineField, equals: .cardComposer(item.id))
                .disabled(isSavingInline)
                .onSubmit { submitInlineComposer(for: item, mode: .logProgress) }
                .onExitCommand { cancelInlineProgress() }

                HStack(spacing: 12) {
                    Toggle(t("卡住了", "Blocked"), isOn: $inlineIsBlocked)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    Toggle(t("置顶为首办", "Pin to top"), isOn: $inlinePinToTop)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer()
                    Button(t("取消", "Cancel")) {
                        cancelInlineProgress()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)

                    Button(isSavingInline ? t("保存中…", "Saving…") : t("保存", "Save")) {
                        submitInlineComposer(for: item, mode: .logProgress)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSavingInline || trimmedCount < 2)
                }
            }
        }
        .padding(10)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(RecallPalette.border, lineWidth: 1))
        .onExitCommand {
            if mode == .unblockedFollowUp {
                skipUnblockFollowUp(for: item)
            } else {
                cancelInlineProgress()
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func choose(_ item: LocalBriefing.ResumeItem, _ choice: TodayChoice) {
        Task { await model.changeToday(item, choice) }
    }

    private func setAsideItem(_ item: LocalBriefing.ResumeItem, _ choice: TodayChoice) {
        Task { await model.setAsideTodayItem(item, choice: choice) }
    }

    private func dispositionLabel(_ item: LocalBriefing.ResumeItem) -> String {
        switch item.disposition {
        case .finished: return t("✓ 今日已处理", "✓ Handled today")
        case .milestone: return t("✓ 阶段已处理", "✓ Phase done")
        case .dropped: return t("不再跟进", "Dropped")
        default: return item.until?.date.formatted(date: .abbreviated, time: .omitted) ?? t("已暂停", "Paused")
        }
    }

    @ViewBuilder private func feedback(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("优先推荐这类事", "Prefer this topic")) { choose(item, .prefer) }
        Button(t("降低这类事的优先级", "Lower priority")) { choose(item, .demote) }
        if item.vote != nil { Button(t("撤销这次反馈", "Reset feedback")) { choose(item, .reset) } }
    }

    @ViewBuilder private func setAsideChoices(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("明天再看", "Tomorrow")) { setAsideItem(item, .tomorrow) }
        Button(t("下周一再看", "Revisit Monday")) { setAsideItem(item, .nextWeek) }
        Button(t("设个提醒…", "Set reminder…")) {
            model.prepareReminder(title: item.title, detail: item.summaryText, sourceIDs: item.evidenceIDs)
        }
        Button(t("不再提醒", "Stop reminding")) { setAsideItem(item, .dropped) }
    }

    /// Full set for context menus. Ending a whole topic stays out of the quick drop-down.
    @ViewBuilder private func itemChoices(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("完成了", "Done")) { Task { await model.finishTodayItem(item) } }
        if item.kind == .openMatter, item.status == .blocked || item.stage == .blocked {
            Button(t("已解除阻碍", "Unblocked")) {
                Task { await model.unblockTodayItem(item, announceUndo: true) }
            }
        }
        Divider()
        setAsideChoices(item)
        if item.kind == .openMatter, model.resolveMatterFile(for: item)?.latest.status.isOpenMatter == true {
            Divider()
            Button(t("结束整个主题…", "Finish entire topic…")) { finishingTopic = item }
        }
    }

    @ViewBuilder
    private func focusPrimaryEntryControls(for item: LocalBriefing.ResumeItem) -> some View {
        if let rawURL = item.savedPageURL, let url = URL(string: rawURL) {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Label(t("打开原网页 ↗", "Open page ↗"), systemImage: "safari")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        if let token = item.referenceToken {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(token, forType: .string)
                model.noticeMessage = t("已复制 \(token)", "Copied \(token)")
            } label: {
                Label(t("复制 \(token)", "Copy \(token)"), systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func focusMetaLine(for item: LocalBriefing.ResumeItem, now: Date) -> String {
        if item.kind == .dueReminder {
            return item.date < now
                ? t("到期时间：", "Due: ") + item.date.formatted(date: .abbreviated, time: .shortened)
                : t("今天 ", "Today ") + item.date.formatted(date: .omitted, time: .shortened)
        }
        let relative = lastConfirmedShortLabel(item.date, now: now)
        if let topic = item.topicTitle, !topic.isEmpty {
            return "\(topic) · \(relative)"
        }
        return relative
    }

    private func lastConfirmedShortLabel(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return t("今天", "Today") }
        if days == 1 { return t("昨天", "Yesterday") }
        return t("\(days) 天前", "\(days)d ago")
    }

    // MARK: - Compact Single-Line Queue Row

    private func compactQueueRow(_ item: LocalBriefing.ResumeItem, extraSameTopic: Int, now: Date) -> some View {
        TodayCompactQueueRow(
            item: item,
            now: now,
            extraSameTopic: extraSameTopic,
            badgeText: statusBadgeText(for: item, now: now),
            badgeIcon: statusIcon(for: item, now: now),
            openItem: { openItem(item) },
            onStartInlineProgress: { toggleInlineProgress(for: item) },
            setAsideMenuBuilder: { AnyView(setAsideChoices(item)) },
            contextMenuBuilder: { AnyView(rowContextMenu(item)) }
        )
    }

    // MARK: - Waiting on Others ("等结果") & Bottom Review Prompt ("整理")

    private func waitingSubsection(_ items: [LocalBriefing.ResumeItem]) -> some View {
        let visibleWaiting = showsAllWaiting ? items : Array(items.prefix(4))
        return VStack(alignment: .leading, spacing: 8) {
            labeledDivider(t("等结果（\(items.count)）", "Waiting on results (\(items.count))"))

            ForEach(visibleWaiting) { item in
                TodayWaitingRow(
                    item: item,
                    openItem: { openItem(item) },
                    openQuickProgress: openQuickProgress,
                    moreMenuBuilder: { AnyView(itemChoices(item)) }
                ).contextMenu { itemChoices(item) }
            }
            if items.count > 4 {
                RecallExpandToggle(
                    title: showsAllWaiting
                        ? t("收起其余 \(items.count - 4) 件", "Show fewer")
                        : t("展开其余 \(items.count - 4) 件", "Show \(items.count - 4) more"),
                    isExpanded: showsAllWaiting
                ) {
                    withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                        showsAllWaiting.toggle()
                    }
                }
            }
        }
    }

    private func missingReviewSubsection(_ missing: LocalBriefing.MissingReviewPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            labeledDivider(t("整理", "Organize"))

            HStack(spacing: 10) {
                Image(systemName: "doc.badge.plus")
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                if model.generatingDailyReviewDay == missing.day {
                    ProgressView().controlSize(.mini)
                    Text(t("正在生成\(missing.dayLabel)的回顾…", "Generating review for \(missing.dayLabel)…"))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer()
                } else {
                    Text(missing.title)
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer()
                    if model.state.isModelReady {
                        Button(t("生成回顾", "Generate review")) {
                            model.generateDailyReview(on: missing.day)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button(t("连接模型生成…", "Connect model…")) {
                            model.showsModelConnectionSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func labeledDivider(_ label: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize()
            Rectangle()
                .fill(RecallPalette.border.opacity(0.75))
                .frame(height: 1)
        }
        .padding(.top, 2)
    }

    private func semanticStatusPill(_ text: String, icon: String? = nil, isWarning: Bool) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .foregroundStyle(isWarning ? RecallPalette.warning : RecallPalette.accent)
        .background((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.12), in: Capsule())
        .overlay {
            if isWarning {
                Capsule().strokeBorder(RecallPalette.warning.opacity(0.35), lineWidth: 1)
            }
        }
        .fixedSize()
    }

    private func statusIcon(for item: LocalBriefing.ResumeItem, now: Date) -> String? {
        if item.hasUserNextStep { return "arrow.turn.down.right" }
        switch item.kind {
        case .openMatter:
            switch item.stage {
            case .blocked: return "exclamationmark.triangle.fill"
            case .validation: return "checkmark.seal"
            case .local: return "arrow.up.circle"
            case .development: return "hammer"
            case .pending: return "circle.dotted"
            default: return nil
            }
        case .dueReminder:
            return item.date < now ? "clock.badge.exclamationmark" : "clock"
        case .waitingOnOthers:
            return "hourglass"
        case .missingReview:
            return nil
        }
    }

    private func statusBadgeText(for item: LocalBriefing.ResumeItem, now: Date) -> String? {
        if item.hasUserNextStep {
            return t("下一步", "Next step")
        }
        switch item.kind {
        case .openMatter:
            return item.stage.title
        case .dueReminder:
            return item.date < now ? t("已到期", "Overdue") : t("今天到期", "Due today")
        case .waitingOnOthers:
            return t("等结果", "Waiting")
        case .missingReview:
            return nil
        }
    }

    private func openItem(_ item: LocalBriefing.ResumeItem) {
        if item.kind == .missingReview {
            model.generateDailyReview(on: item.date)
        } else if item.kind == .openMatter, let file = model.resolveMatterFile(for: item) {
            model.destination = .topic(file.id)
        } else {
            model.destination = item.destination
        }
    }

    @ViewBuilder
    private func rowContextMenu(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("看主题", "Open topic")) { openItem(item) }
        if item.kind == .openMatter {
            Button(t("记一句进展", "Log progress")) {
                toggleInlineProgress(for: item)
            }
            itemChoices(item)
            Menu(t("调整推荐", "Tune ranking")) { feedback(item) }
            Divider()
            if let topicID = model.resolveMatterFile(for: item)?.id ?? item.topicID {
                Button(t("继续问", "Continue asking")) {
                    model.openTopicConversation(topicID, fallbackEvidenceIDs: item.evidenceIDs)
                }
                Button(t("在记忆主题中打开", "Open in Topics")) {
                    model.openTopicInWorkspace(topicID)
                }
            }
            if !item.evidenceIDs.isEmpty {
                Button(t("看上次记录", "Last record")) {
                    model.openSources(item.evidenceIDs)
                }
            }
        } else if item.kind == .dueReminder, let id = item.reminderID,
                  let reminder = model.state.reminders.first(where: { $0.id == id }) {
            Button(t("做完了", "Mark done")) { model.completeReminder(reminder) }
            Menu(t("稍后提醒", "Snooze")) {
                ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                    Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                        model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                    }
                }
            }
        }
    }

    // MARK: - Proposed To-dos Triage

    private func proposedRemindersCard(_ proposed: [ReminderCandidate]) -> some View {
        let visibleProposed = showsAllProposed ? proposed : Array(proposed.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 8) {
                    Text(t("从回顾发现的待办", "To-dos found in reviews"))
                        .font(.headline)
                    RecallStatusBadge(title: t("\(proposed.count) 条", "\(proposed.count)"))
                }
                Spacer()
                Button(t("去「待办」查看全部", "All in To-dos")) {
                    switchToRemindersTab()
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(false)
                .font(.caption.weight(.medium))
                .foregroundStyle(RecallPalette.accent)
                .fixedSize()
            }
            Text(t("从最近回顾识别到的明确承诺，与「待办」页待确认同步。", "Explicit commitments from recent reviews, synced with To-dos."))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .frame(maxWidth: 620, alignment: .leading)

            ForEach(Array(visibleProposed.enumerated()), id: \.element.id) { index, reminder in
                if index > 0 { Divider().opacity(0.5) }
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(reminder.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                        if !reminder.detail.isEmpty {
                            Text(reminder.detail)
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Button(t("确认待办", "Confirm")) {
                            model.addActionToToday(reminder.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button(t("定时提醒", "Remind")) {
                            model.reminderDraft = reminder
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button {
                            model.dismissReminder(reminder)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled(false)
                        .accessibilityLabel(t("忽略这条建议", "Dismiss suggestion"))
                        .help(t("忽略这条建议（可撤销）", "Dismiss suggestion (undoable)"))
                    }
                    .fixedSize()
                }
                .padding(.vertical, 4)
            }

            if proposed.count > 3 {
                RecallExpandToggle(
                    title: showsAllProposed
                        ? t("收起其余 \(proposed.count - 3) 条", "Show fewer")
                        : t("展开其余 \(proposed.count - 3) 条", "Show \(proposed.count - 3) more"),
                    isExpanded: showsAllProposed
                ) {
                    withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                        showsAllProposed.toggle()
                    }
                }
            }
        }
        .recallSurface()
    }

    // MARK: - Recent Review & Own Commitments

    @ViewBuilder private func recentReview(_ summary: DailySummary, changes: [String], now: Date) -> some View {
        let dayAnchor = reviewDayAnchorLabel(summary.day, now: now)
        if changes.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("最近回顾 · \(dayAnchor)", "Last review · \(dayAnchor)"))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(t("看完整回顾", "Full review")) { model.destination = .daily(summary.id) }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(false)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                    .fixedSize()
            }.recallSurface(padding: 16)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(t("关键变化", "Key changes"))
                            .font(.headline)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button(t("看完整回顾", "Full review")) { model.destination = .daily(summary.id) }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(false)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                            .fixedSize()
                            .help(t("在「回顾」标签页打开该日完整回顾", "Open full daily review in Reviews tab"))
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text(dayAnchor)
                            .font(.caption)
                    }
                    .foregroundStyle(RecallPalette.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, title in
                        TodayKeyChangeRow(title: title) {
                            model.destination = .daily(summary.id)
                        }
                    }
                }
            }.recallSurface(padding: 16)
        }
    }

    private func commitmentsSection(_ iOwe: [LocalBriefing.Commitment]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(t("我答应的事", "Promises I made")).font(.headline).lineLimit(1)
                RecallStatusBadge(title: t("\(iOwe.count) 项", "\(iOwe.count)"))
                Spacer(minLength: 8)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(iOwe.prefix(showsAllCommitments ? 30 : 5)) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Button { model.destination = .record(row.sourceID) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                                Text(row.counterpart + (row.deadline.map { " · " + $0 } ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled(false)
                        Button {
                            model.prepareReminder(title: row.title, detail: row.counterpart, sourceIDs: [row.sourceID])
                        } label: {
                            Image(systemName: "bell")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled(false)
                        .accessibilityLabel(t("设为提醒", "Schedule reminder"))
                        .help(t("设为提醒", "Schedule reminder"))
                    }
                }
            }
            if iOwe.count > 5 {
                RecallExpandToggle(
                    title: showsAllCommitments
                        ? t("收起其余 \(iOwe.count - 5) 项", "Show less")
                        : t("展开其余 \(iOwe.count - 5) 项", "Show \(iOwe.count - 5) more"),
                    isExpanded: showsAllCommitments
                ) {
                    withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                        showsAllCommitments.toggle()
                    }
                }
            }
        }
        .recallSurface(padding: 16)
    }

    private var personaQuestion: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("要不要让 Recall 了解你的工作习惯？", "Let Recall learn your working habits?")).font(.headline)
            Text(t("开启后，模型会从已保存的回顾里归纳习惯（例如“你常在下午集中回复消息”），写在“记忆 → 关于我”，每条都附依据，可逐条标记不准确或清空。默认不开启，只问这一次。",
                   "If you turn this on, the model summarizes habits from saved reviews (for example, \"you tend to reply to messages in the afternoon\") under Memory → About me. Each one shows its evidence and can be marked inaccurate or cleared. Off by default; Recall asks only once."))
                .font(.callout).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("开启", "Turn on")) { model.answerPersonaQuestion(enable: true) }.buttonStyle(.bordered)
                Button(t("暂不", "Not now")) { model.answerPersonaQuestion(enable: false) }
            }
        }.recallSurface()
    }

    private var inbox: some View {
        section(t("收件箱", "Inbox"), detail: t("今天的主动通知已达上限（\(model.state.attentionSettings.dailyProactiveLimit) 条），其余放在这里。", "Today's proactive notification limit (\(model.state.attentionSettings.dailyProactiveLimit)) was reached; the rest wait here.")) {
            ForEach(model.state.attentionInbox.prefix(6)) { notice in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.title).font(.subheadline.weight(.medium))
                        Text(notice.body + " · " + notice.createdAt.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    if notice.dailyReviewID != nil || notice.weeklyReportID != nil { Button(t("打开", "Open")) { model.openAttention(notice) } }
                    Button { model.dismissAttention([notice.id], allowUndo: true) } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(false)
                    .accessibilityLabel(t("移除这条通知", "Dismiss notice"))
                    .help(t("移除通知（可撤销）", "Dismiss notice (undoable)"))
                }
            }
            if model.state.attentionInbox.count > 1 {
                Button(t("全部清除", "Clear all")) { confirmingClearInbox = true }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(false)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
            }
        }
    }

    private func section<Content: View>(_ title: String, detail: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(RecallPalette.secondary)
            content()
        }.recallSurface()
    }
}

/// Clean clickable row for a key change item: uses a subtle typographic dot (never a radio-like `⊕`)
/// and opens the corresponding daily review on click.
private struct TodayKeyChangeRow: View {
    let title: String
    let openReview: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: openReview) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(RecallPalette.accent.opacity(0.75))
                    .frame(width: 5, height: 5)
                    .offset(y: -2)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(RecallPalette.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? RecallPalette.selected.opacity(0.75) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(false)
        .onHover { isHovered = $0 }
        .help(t("点击查看该日完整回顾", "Open this day's full review"))
    }
}

/// Isolated row subview with its own `@State isHovered` so moving the cursor across expanded items
/// only updates the single hovered row instead of re-evaluating the entire `TodayOverview` page.
private struct TodayCompactQueueRow: View {
    @EnvironmentObject private var model: RecallAppModel
    let item: LocalBriefing.ResumeItem
    let now: Date
    let extraSameTopic: Int
    let badgeText: String?
    let badgeIcon: String?
    let openItem: () -> Void
    let onStartInlineProgress: () -> Void
    let setAsideMenuBuilder: () -> AnyView
    let contextMenuBuilder: () -> AnyView

    @State private var isHovered = false

    var body: some View {
        let isWarning = item.isBlocked || (item.kind == .dueReminder && item.date < now)
        let displayTitle = item.displayHeadline
        let topicPrefix: String? = {
            guard let topic = item.topicTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !topic.isEmpty,
                  DailyKnowledgeEngine.topicKey(topic) != DailyKnowledgeEngine.topicKey(displayTitle) else { return nil }
            return topic
        }()

        HStack(alignment: .center, spacing: 10) {
            Button(action: openItem) {
                HStack(alignment: .center, spacing: 8) {
                    if let badgeText {
                        HStack(spacing: 4) {
                            if let badgeIcon {
                                Image(systemName: badgeIcon)
                                    .font(.system(size: 10, weight: .semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(badgeText)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .foregroundStyle(isWarning ? RecallPalette.warning : RecallPalette.accent)
                        .background((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.12), in: Capsule())
                        .overlay {
                            if isWarning {
                                Capsule().strokeBorder(RecallPalette.warning.opacity(0.35), lineWidth: 1)
                            }
                        }
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(topicPrefix ?? displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            if !isHovered {
                                HStack(spacing: 3) {
                                    if item.kind == .dueReminder {
                                        Image(systemName: item.date < now ? "clock.badge.exclamationmark" : "clock")
                                            .font(.caption2)
                                            .accessibilityHidden(true)
                                    }
                                    Text(item.kind == .dueReminder ? item.date.formatted(date: .omitted, time: .shortened)
                                         : TopicListPresentation.relativeTime(item.date))
                                        .font(.caption)
                                }
                                .foregroundStyle(item.kind == .dueReminder && item.date < now ? RecallPalette.warning : RecallPalette.secondary)
                                .fixedSize()
                            }
                        }
                        let subtitle: String? = topicPrefix != nil ? displayTitle
                            : (!item.compactContext.isEmpty && item.compactContext != displayTitle ? item.compactContext : nil)
                        let more = extraSameTopic > 0 ? t("同主题另有 \(extraSameTopic) 项", "\(extraSameTopic) more in this topic") : nil
                        if subtitle != nil || more != nil {
                            Text([subtitle, more].compactMap { $0 }.joined(separator: " · "))
                                .font(.callout).foregroundStyle(RecallPalette.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)

            rowActions
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? RecallPalette.selected : Color.clear)
        )
        .onHover { isHovered = $0 }
        .contextMenu { contextMenuBuilder() }
    }

    @ViewBuilder
    private var rowActions: some View {
        let blocked = item.isBlocked
        HStack(spacing: 6) {
            if isHovered {
                if blocked {
                    Button(t("已解除阻碍", "Unblocked")) {
                        Task { await model.unblockTodayItem(item, announceUndo: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        Task { await model.finishTodayItem(item) }
                    } label: {
                        Label(t("完成", "Done"), systemImage: "checkmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            RecallOverflowMenu(
                accessibilityLabel: t("更多事项操作", "More item actions"),
                helpText: t("更多操作", "More actions")
            ) {
                if item.kind == .openMatter {
                    if blocked {
                        Button(t("已解除阻碍", "Unblocked")) {
                            Task { await model.unblockTodayItem(item, announceUndo: true) }
                        }
                    }
                    Button(t("完成了", "Done")) {
                        Task { await model.finishTodayItem(item) }
                    }
                    Button(t("记一句进展", "Log progress")) {
                        onStartInlineProgress()
                    }
                    Divider()
                    Button(t("今天暂不跟进", "Pause for today")) {
                        Task { await model.setAsideTodayItem(item, choice: .tomorrow) }
                    }
                    setAsideMenuBuilder()
                    Divider()
                    Button(t("打开主题详情", "Open topic"), action: openItem)
                    if !item.evidenceIDs.isEmpty {
                        Button(t("查看上次记录", "View last record")) {
                            model.openSources(item.evidenceIDs)
                        }
                    }
                } else if item.kind == .dueReminder,
                          let id = item.reminderID,
                          let reminder = model.state.reminders.first(where: { $0.id == id }) {
                    Button(t("完成了", "Done")) {
                        model.completeReminder(reminder)
                    }
                    Divider()
                    ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                        Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                            model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                        }
                    }
                    Divider()
                    Button(t("查看提醒详情", "Open reminder"), action: openItem)
                } else {
                    Button(t("打开详情", "Open"), action: openItem)
                }
            }
            .opacity(isHovered ? 1 : 0.72)
        }
        .fixedSize()
    }
}

private struct TodayWaitingRow: View {
    @EnvironmentObject private var model: RecallAppModel
    let item: LocalBriefing.ResumeItem
    let openItem: () -> Void
    let openQuickProgress: (QuickProgressDraft) -> Void
    let moreMenuBuilder: () -> AnyView

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: openItem) {
                HStack(spacing: 6) {
                    Text(item.stage.title).font(.caption).foregroundStyle(RecallPalette.secondary)
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(RecallPalette.secondary)
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)

            HStack(spacing: 6) {
                if isHovered {
                    Button(t("我来跟进", "Follow up")) {
                        openQuickProgress(QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: false, markAsNextStep: true))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                RecallOverflowMenu(
                    accessibilityLabel: t("更多操作", "More actions"),
                    helpText: t("更多操作", "More actions")
                ) {
                    Button(t("我来跟进", "Follow up")) {
                        openQuickProgress(QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: false, markAsNextStep: true))
                    }
                    if !item.evidenceIDs.isEmpty {
                        Button(t("设提醒…", "Remind me…")) {
                            model.prepareReminder(title: item.title, detail: item.detail, sourceIDs: item.evidenceIDs)
                        }
                    }
                    Button(t("打开详情", "Open"), action: openItem)
                    Divider()
                    moreMenuBuilder()
                }
                .opacity(isHovered ? 1 : 0.72)
            }
            .fixedSize()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? RecallPalette.selected : Color.clear)
        )
        .onHover { isHovered = $0 }
    }
}

private struct TodaySetAsideRowView: View {
    let label: String
    let title: String
    let onRestore: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize()
            Text(title)
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: onRestore) {
                Text(t("撤销", "Undo"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isHovered ? RecallPalette.text : RecallPalette.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        (isHovered ? RecallPalette.border.opacity(0.55) : RecallPalette.border.opacity(0.28)),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)
            .accessibilityAction(named: Text(t("撤销", "Undo")), onRestore)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? RecallPalette.selected.opacity(0.6) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct TodayCheckRowView: View {
    let item: LocalBriefing.ResumeItem
    let reasonText: String
    let onOpenEvidence: () -> Void
    let onLogProgress: () -> Void
    let onMarkDone: () -> Void
    let onKeepOpen: () -> Void
    let onDrop: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpenEvidence) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayHeadline)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(reasonText)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)

            HStack(spacing: 6) {
                Button(action: onMarkDone) {
                    Label(t("确认完成", "Confirm done"), systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(t("确认这件事已经做完，可随时撤销", "Confirm this is done (undoable)"))

                Button(t("还没完", "Not yet"), action: onKeepOpen)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(t("放回「接着干」继续推进，可随时撤销", "Return to Resume list (undoable)"))

                RecallOverflowMenu(
                    accessibilityLabel: t("更多待确认操作", "More check actions"),
                    helpText: t("更多操作", "More actions")
                ) {
                    Button(t("记一句进展…", "Log progress…"), action: onLogProgress)
                    Button(t("查看依据", "View evidence"), action: onOpenEvidence)
                    Divider()
                    Button(t("不再跟进", "Stop following"), role: .destructive, action: onDrop)
                }

                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? RecallPalette.selected.opacity(0.55) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(t("确认完成", "Confirm done"), action: onMarkDone)
            Button(t("还没完（放回接着干）", "Not yet (return to Resume)"), action: onKeepOpen)
            Button(t("记一句进展…", "Log progress…"), action: onLogProgress)
            Button(t("查看依据", "View evidence"), action: onOpenEvidence)
            Divider()
            Button(t("不再跟进", "Stop following"), role: .destructive, action: onDrop)
        }
    }
}

/// Minimalist progress logger shared across Today and Topics:
/// When opened for an existing topic (`lockedTopic == true`), shows a clickable topic pill in the header
/// (tap to tweak or switch topic) and keeps status choices concise (`推进中` / `卡住了` / `做完了`).
struct QuickProgressSheet: View {
    @Environment(\.dismiss) private var dismiss
    let draft: QuickProgressDraft
    var recentTopics: [String] = []
    var onOpenHistoricalForm: (() -> Void)? = nil
    let save: (ManualMatterNote) async -> Bool

    @State private var title: String
    @State private var detail = ""
    @State private var status: WorkEpisodeStatus
    @State private var markAsNextStep: Bool
    @State private var isEditingLockedTopic = false
    @State private var isSaving = false
    @State private var saveError: String?
    /// True while the caret is in the editor, including while an input method is still composing.
    @State private var detailInputActive = false

    init(
        draft: QuickProgressDraft,
        recentTopics: [String] = [],
        onOpenHistoricalForm: (() -> Void)? = nil,
        save: @escaping (ManualMatterNote) async -> Bool
    ) {
        self.draft = draft
        self.recentTopics = recentTopics
        self.onOpenHistoricalForm = onOpenHistoricalForm
        self.save = save
        _title = State(initialValue: draft.topicTitle)
        _markAsNextStep = State(initialValue: draft.markAsNextStep)
        _status = State(initialValue: draft.defaultStatus == .pending ? .progressed : draft.defaultStatus)
    }

    private var resolvedNextStep: String? {
        guard status != .completed, markAsNextStep else { return nil }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ManualMatterNote.extractedNextAction(from: trimmed) ?? LocalBriefing.firstClause(trimmed)
    }

    private var savedDetail: String {
        guard draft.allowsEmptyDetail, detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return detail }
        switch status {
        case .blocked: return t("仍被阻碍，待处理。", "Still blocked.")
        case .completed: return t("已完成。", "Done.")
        default: return t("已解除阻碍，继续推进。", "Unblocked; continuing.")
        }
    }

    private var note: ManualMatterNote {
        ManualMatterNote(
            title: title,
            detail: savedDetail,
            status: status,
            eventAt: .now,
            nextAction: resolvedNextStep
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(draft.markAsNextStep ? t("给下次的自己留一句", "Note for next time") : t("记下进展", "Log progress"))
                    .font(.title2.bold())
                Spacer()
                if draft.lockedTopic && !isEditingLockedTopic {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isEditingLockedTopic = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tag.fill")
                                .font(.system(size: 10))
                            Text(title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "pencil")
                                .font(.system(size: 9.5, weight: .semibold))
                                .opacity(0.75)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(RecallPalette.accent)
                        .background(RecallPalette.selected, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(t("点击修改或切换关联主题", "Click to edit or switch topic"))
                }
            }

            if !draft.lockedTopic || isEditingLockedTopic {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("哪件事", "Topic")).font(.subheadline.weight(.semibold))
                    TextField(t("例如：Atlas 问答改造（3–80 字）", "e.g. Atlas Q&A redesign (3–80 chars)"), text: $title)
                        .textFieldStyle(.roundedBorder)
                    if !recentTopics.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(recentTopics, id: \.self) { recent in
                                    Button(recent) { title = recent }
                                        .buttonStyle(.plain)
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .foregroundStyle(title == recent ? RecallPalette.accent : RecallPalette.secondary)
                                        .background(title == recent ? RecallPalette.selected : RecallPalette.border.opacity(0.28), in: Capsule())
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(t("状态", "Status")).font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    ForEach([WorkEpisodeStatus.progressed, .blocked, .completed], id: \.self) { item in
                        RecallFilterChip(title: item.progressChoiceLabel, selected: status == item) {
                            status = item
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(markAsNextStep
                     ? t("下次接手先做什么", "Where to start next time")
                     : t("这次做了什么 / 下次从哪开始", "What happened / where to start next"))
                    .font(.subheadline.weight(.semibold))

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $detail)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(height: 112)
                        .padding(8)
                        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                        .background(EditorCaretActivity { detailInputActive = $0 })
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(RecallPalette.border, lineWidth: 1))

                    // Marked IME text is drawn before it reaches `detail`. Hide the hint
                    // once the caret is in the field so it does not sit on the composing text.
                    if detail.isEmpty && !detailInputActive {
                        Text(status == .completed
                             ? t("写一句最终结果或验收结论…", "Jot down the final outcome or verification result…")
                             : t("写下这次推进了什么、卡在哪，或写一句“下一步：…”留给下次接手…", "Write what moved forward, what blocked you, or “Next step: …” for next time…"))
                            .font(.callout)
                            .foregroundStyle(RecallPalette.secondary.opacity(0.75))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 15)
                            .allowsHitTesting(false)
                    }
                }

                if status != .completed {
                    Toggle(
                        t("置顶为下次首办（排到「今天」第一位）", "Pin to top of Today for next time"),
                        isOn: $markAsNextStep
                    )
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.top, 2)
                }
            }

            if let saveError {
                Text(saveError).font(.callout).foregroundStyle(RecallPalette.danger)
            }

            HStack {
                if let onOpenHistoricalForm, !draft.lockedTopic {
                    Button(t("补记更早时间的记录…", "Backdate an earlier entry…")) {
                        dismiss()
                        onOpenHistoricalForm()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.accent)
                } else {
                    Text(t("仅保存在本机，可在时间线追溯或删除", "Saved locally only; traceable and deletable in Timeline"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(isSaving ? t("正在保存…", "Saving…") : t("保存", "Save")) {
                    isSaving = true
                    saveError = nil
                    let submitted = note
                    Task { @MainActor in
                        if await save(submitted) { dismiss() }
                        else { saveError = t("未能保存，请检查字数后重试。", "Could not save. Check length and try again.") }
                        isSaving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || !note.isValid)
            }
        }
        .padding(24)
        .frame(width: 540)
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
    }
}

/// Reports when the nearest text view owns the caret or is composing marked text.
private struct EditorCaretActivity: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onChange = onChange
    }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var last = false
        private var observing = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !observing else { return }
            observing = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(refresh), name: NSText.didBeginEditingNotification, object: nil)
            center.addObserver(self, selector: #selector(refresh), name: NSText.didEndEditingNotification, object: nil)
            center.addObserver(self, selector: #selector(refresh), name: NSText.didChangeNotification, object: nil)
            center.addObserver(self, selector: #selector(refresh), name: NSTextView.didChangeSelectionNotification, object: nil)
        }

        @objc private func refresh() {
            guard let editor = nearestTextView() else { return }
            let active = editor.window?.firstResponder === editor || editor.hasMarkedText()
            guard active != last else { return }
            last = active
            let report = onChange
            DispatchQueue.main.async { report?(active) }
        }

        private func nearestTextView() -> NSTextView? {
            var ancestor: NSView? = self
            var depth = 0
            while let current = ancestor, depth < 8 {
                if let text = Self.findTextView(in: current, skip: self) { return text }
                ancestor = current.superview
                depth += 1
            }
            return nil
        }

        private static func findTextView(in view: NSView, skip: NSView) -> NSTextView? {
            if view !== skip, let text = view as? NSTextView { return text }
            for child in view.subviews where child !== skip {
                if let found = findTextView(in: child, skip: skip) { return found }
            }
            return nil
        }
    }
}

/// The review that works without any model: grouped by app, with rule-based leads and the user's notes.
struct OfflineDayCard: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var day = Date.now
    @State private var hasInitializedDay = false

    private func preferredInitialDay() -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var latest: Date?
        var hasYesterday = false
        for record in model.state.captures where record.eventTemplate != .dailyReview {
            if record.createdAt >= today && calendar.isDate(record.createdAt, inSameDayAs: today) { return today }
            if record.createdAt >= yesterday && record.createdAt < today { hasYesterday = true }
            latest = max(latest ?? record.createdAt, record.createdAt)
        }
        return hasYesterday ? yesterday : (latest ?? today)
    }

    var body: some View {
        let result = model.offlineDaySnapshot(day)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("本地记录足迹", "Local activity")).font(.headline)
                    Text(t("未连接模型时按应用在本地整理，不发送任何内容。", "Grouped locally by app with zero outbound requests."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                DatePicker(t("查看日期", "Review date"), selection: $day, in: ...Date.now, displayedComponents: .date).labelsHidden().fixedSize()
            }
            if result.recordCount == 0 {
                Text(t("这一天没有保存的记录。", "No records were saved on this day.")).foregroundStyle(RecallPalette.secondary)
            } else {
                Text(t("共 \(result.recordCount) 条记录", "\(result.recordCount) records")).font(.subheadline.weight(.medium))
                ForEach(result.groups.prefix(6)) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(group.app).font(.subheadline.weight(.medium))
                            Text("\(group.count) · " + group.first.formatted(date: .omitted, time: .shortened) + "–" + group.last.formatted(date: .omitted, time: .shortened))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                            Spacer()
                            if let first = group.sourceIDs.first {
                                Button(t("查看首条", "First record")) { model.destination = .record(first) }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent)
                            }
                        }
                        ForEach(group.titles, id: \.self) { Text("· " + $0).font(.caption).foregroundStyle(RecallPalette.secondary).lineLimit(1) }
                    }
                }
                if !result.notes.isEmpty {
                    Divider()
                    Text(t("你的备注", "Your notes")).font(.subheadline.weight(.semibold))
                    ForEach(result.notes, id: \.id) { note in
                        Button { model.destination = .record(note.id) } label: { Text("· " + note.text).font(.callout).lineLimit(2).multilineTextAlignment(.leading) }.buttonStyle(.plain)
                    }
                }
                if !result.actionLeads.isEmpty {
                    Divider()
                    Text(t("可能的待办线索", "Possible to-dos")).font(.subheadline.weight(.semibold))
                    Text(t("这些建议还没有定时。选择「设置提醒」后确认时间。", "No alerts are scheduled yet. Choose Set reminder to confirm a time."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                    ForEach(result.actionLeads) { lead in
                        HStack {
                            Text("· " + lead.title).font(.callout).lineLimit(2)
                            Spacer()
                            Button(t("设置提醒…", "Set reminder…")) { model.prepareReminder(title: lead.title, detail: "", sourceIDs: lead.sourceIDs) }.font(.caption)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(t("支持本机 Ollama（不出本机）或云端模型", "Works with local Ollama or cloud models"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button(t("连接模型…", "Connect model…")) {
                    model.showsModelConnectionSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .recallSurface()
        .onAppear {
            guard !hasInitializedDay else { return }
            day = preferredInitialDay()
            hasInitializedDay = true
        }
        .onChange(of: model.state.captures.count) { _, _ in
            if model.offlineDaySnapshot(day).recordCount == 0 {
                day = preferredInitialDay()
            }
        }
    }
}
