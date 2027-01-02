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
                    let cached = model.cachedTodayOverview
                    let first = cached?.key == model.todayOverviewKey(now: .now)
                        ? cached?.snapshot.overviewData.brief.actionItems.first : nil
                    let topic = first.flatMap { $0.kind == .openMatter ? model.resolveMatterFile(for: $0)?.title : nil }
                    quickProgressDraft = QuickProgressDraft(topicTitle: topic ?? "", lockedTopic: false)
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
    @AppStorage("recall.today.wrappedDay") private var wrappedDay = 0
    @State private var showsAllResume = false
    @State private var showsSetAside = false
    @State private var showsAllChecks = false
    @State private var showsAllWaiting = false
    @State private var showsAllProposed = false
    @State private var showsAllCommitments = false

    @State private var showsOverflowContext = false
    @State private var confirmingDismissChecks: [LocalBriefing.ResumeItem]?

    @State private var confirmingClearInbox = false
    @AppStorage("recall.today.dismissedWeeklyPromptWeek") private var dismissedWeeklyPromptWeek = ""
    @State private var inlineNoteCaptureID: UUID?
    @State private var inlineNoteDraft = ""
    @State private var inlineComposer: InlineTodayComposer?
    @State private var inlineText = ""
    @State private var inlineIsBlocked = false
    @State private var inlinePinToTop = false
    @State private var isSavingInline = false
    @State private var confirmDiscardInline = false

    private var hasInlineText: Bool {
        !inlineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canStartEntry() -> Bool {
        guard !isSavingInline else { return false }
        guard let current = inlineComposer, hasInlineText else { return true }
        focusedInlineField = .cardComposer(current.itemID)
        model.noticeMessage = t("请先保存或取消正在写的进展。", "Save or cancel your current note first.")
        return false
    }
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
        case waiting, missing, weekly, proposed, notices, persona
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
            case .waiting: return t("等结果", "Waiting")
            case .missing: return t("补回顾", "Missing review")
            case .weekly: return t("一周回顾", "Weekly review")
            case .proposed: return t("建议待办", "Suggestions")
            case .notices: return t("通知", "Notices")
            case .persona: return t("个人偏好", "Preferences")
            case .latestReview: return t("关键变化", "Key changes")
            case .checks: return t("待确认", "Are these done?")
            case .commitments: return t("我答应的事", "Promises")
            case .cognitiveSignal: return t("值得回看的想法", "Thinking")
            case .hints: return t("历史提示", "Hints")
            case .offlineDay: return t("本地回顾", "Local review")
            }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let key = model.todayOverviewKey(now: context.date)
            VStack(alignment: .leading, spacing: 0) {
                if let cached = model.cachedTodayOverview, cached.key.sourceRevision == key.sourceRevision {
                    // Keep the scroll position while a choice is being applied, never after source edits.
                    overview(cached.snapshot, now: context.date)
                        .disabled(cached.key.inputsRevision != key.inputsRevision)
                        .overlay(alignment: .topTrailing) {
                            if cached.key.inputsRevision != key.inputsRevision {
                                ProgressView().controlSize(.small)
                            }
                        }
                } else {
                    ProgressView(t("正在整理今天的记录…", "Loading today…"))
                        .controlSize(.small).frame(maxWidth: .infinity, minHeight: 100)
                }
            }
            .task(id: key) { [now = context.date] in await model.prepareTodayOverview(now: now, key: key) }
        }
        .confirmationDialog(t("放弃正在写的内容？", "Discard this draft?"), isPresented: $confirmDiscardInline, titleVisibility: .visible) {
            Button(t("放弃草稿", "Discard draft"), role: .destructive) {
                guard let current = inlineComposer, !isSavingInline else { return }
                inlineText = ""
                if current.mode == .unblockedFollowUp { skipUnblockFollowUp(for: current.item) }
                else { cancelInlineProgress() }
            }
            Button(t("继续编辑", "Keep editing"), role: .cancel) {}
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
            t("从今天移出这 \(confirmingDismissChecks?.count ?? 0) 件待确认事项？",
              "Dismiss all \(confirmingDismissChecks?.count ?? 0) items?"),
            isPresented: Binding(
                get: { confirmingDismissChecks != nil },
                set: { if !$0 { confirmingDismissChecks = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(t("从今天移出", "Dismiss all"), role: .destructive) {
                if let items = confirmingDismissChecks {
                    Task { await model.dismissTodayChecks(items) }
                }
                confirmingDismissChecks = nil
            }
            Button(t("取消", "Cancel"), role: .cancel) { confirmingDismissChecks = nil }
        } message: {
            Text(t("仅从「今天」移出，可在「最近处理」或底部撤销栏一键恢复。",
                   "Only removed from Today. Restore anytime from Handled or paused, or via Undo."))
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
        let primary = visibleActionItems.filter { $0.kind != .dueReminder || $0.id == fullBrief.actionItems.first?.id }
        brief.actionItems = showsAllResume ? primary : Array(primary.prefix(4))
        let proposed = snapshot.proposedReminders
        let iOweCommitments = snapshot.overviewData.iOweCommitments
        let latestSummary = snapshot.latestSummary
        let topCognitiveSignal = snapshot.signal
        let offlineMode = !model.state.isModelReady
        let sparseBeginner = model.state.captures.count < 15 && model.matterFiles.isEmpty
        let day = LocalDay(now).sortKey
        let canWrap = data.moment == .evening && (data.completedToday > 0 || data.updatedTopicsToday > 0)
        let wrapped = canWrap && wrappedDay == day
        let due = fullBrief.actionItems.filter { $0.kind == .dueReminder && (wrapped || $0.id != fullBrief.actionItems.first?.id) }
        let recentChecks = fullBrief.checks
        let wrapUp = fridayWeeklyWrapUpPrompt(now: now, weekCount: snapshot.weeklyCount)
        let activeSlots: [ContextSlot] = {
            var slots: [ContextSlot] = []
            if !due.isEmpty { slots.append(.dueReminders) }
            if !brief.waitingItems.isEmpty { slots.append(.waiting) }
            if !proposed.isEmpty { slots.append(.proposed) }
            if brief.missingReview != nil { slots.append(.missing) }
            if wrapUp != nil { slots.append(.weekly) }
            if !model.state.attentionInbox.isEmpty { slots.append(.notices) }
            if model.shouldAskAboutPersona { slots.append(.persona) }
            if data.moment == .evening, latestSummary != nil { slots.append(.latestReview) }
            if !iOweCommitments.isEmpty { slots.append(.commitments) }
            if data.moment == .morning, latestSummary != nil { slots.append(.latestReview) }
            if !sparseBeginner, topCognitiveSignal != nil { slots.append(.cognitiveSignal) }
            if !recentChecks.isEmpty { slots.append(.checks) }
            if !sparseBeginner, !data.hints.isEmpty { slots.append(.hints) }
            if data.moment == .working, latestSummary != nil { slots.append(.latestReview) }
            if offlineMode { slots.append(.offlineDay) }
            return slots
        }()
        let overflowSlots = activeSlots.filter { $0 != .dueReminders }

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
                checkSection(recentChecks: recentChecks, moment: data.moment, now: now)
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
                            Button(t("查看相关记录", "View evidence")) { model.openSources(hint.sources) }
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
            case .waiting: waitingSubsection(brief.waitingItems)
            case .proposed: proposedRemindersCard(proposed)
            case .notices: inbox
            case .persona: personaQuestion
            case .missing:
                if let missing = brief.missingReview { missingReviewSubsection(missing) }
            case .weekly:
                if let wrapUp { weeklyWrapUpBanner(count: wrapUp.count, weekKey: wrapUp.weekKey) }
            case .offlineDay:
                OfflineDayCard()
            }
        }

        let actions = resumeSection(brief, fullBrief: fullBrief, moment: data.moment, sameTopicExtra: data.sameTopicExtraCount, recent: snapshot.recent, now: now)
        return VStack(alignment: .leading, spacing: 16) {
            if canWrap {
                eveningCard(data, day: day, wrapped: wrapped)
            }
            if wrapped {
                if !due.isEmpty { renderSlot(.dueReminders) }
            } else if wideLayout && !due.isEmpty {
                HStack(alignment: .top, spacing: 24) {
                    actions.frame(maxWidth: .infinity, alignment: .topLeading)
                    renderSlot(.dueReminders).frame(width: 352)
                }
            } else {
                actions
                if !due.isEmpty { renderSlot(.dueReminders) }
            }
            if !overflowSlots.isEmpty {
                RecallExpandToggle(
                    title: showsOverflowContext ? t("收起其他内容", "Show less") : t("其他事项与回顾", "More items and reviews"),
                    subtitle: overflowSlots.prefix(4).map(\.label).joined(separator: " · ") + (overflowSlots.count > 4 ? " …" : ""),
                    isExpanded: showsOverflowContext,
                    prominentSurface: true
                ) {
                    withAnimation(.snappy(duration: 0.2, extraBounce: 0)) { showsOverflowContext.toggle() }
                }
                if showsOverflowContext {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(overflowSlots) { slot in renderSlot(slot) }
                    }
                }
            }
        }
        .frame(maxWidth: wideLayout && !due.isEmpty ? .infinity : 800, alignment: .leading)
    }

    private func eveningCard(_ data: LocalBriefing.TodayOverviewData, day: Int, wrapped: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(wrapped ? t("今天就到这里", "Done for today") : t("今日小结", "Today's summary")).font(.headline)
                Spacer()
                Button(t("查看回顾", "Reviews"), action: switchToReviewsTab)
                    .buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
            }
            let summary = [
                data.completedToday > 0 ? t("完成 \(data.completedToday) 件事", "\(data.completedToday) completed") : "",
                data.updatedTopicsToday > 0 ? t("\(data.updatedTopicsToday) 个主题有更新", "\(data.updatedTopicsToday) topics updated") : ""
            ].filter { !$0.isEmpty }.joined(separator: " · ")
            Text(summary).font(.callout)
            if let next = data.brief.actionItems.first(where: { $0.kind == .openMatter }) {
                let step = next.nextAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                Button { openItem(next) } label: {
                    Text(t("明天可以接着做 · ", "Pick up tomorrow · ") + (step.isEmpty ? next.title : step))
                        .lineLimit(2).multilineTextAlignment(.leading)
                }.buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
            }
            Button(wrapped ? t("继续工作", "Resume work") : t("今天告一段落", "Wrap up for today")) {
                wrappedDay = wrapped ? 0 : day
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(!wrapped && (inlineComposer != nil || inlineNoteCaptureID != nil))
            .help(t("只收起今天的工作列表，到期提醒照常显示", "Hide today's queue only. Due reminders stay visible."))
        }.recallSurface(padding: 16)
    }

    private func resumeSectionTitle(for moment: LocalBriefing.Moment) -> String {
        switch moment {
        case .morning: t("今天先做什么", "Start your day")
        case .evening: t("收尾与明天的准备", "Wrap up and plan")
        case .working: t("接着干", "Resume")
        }
    }

    private func checkSection(recentChecks: [LocalBriefing.ResumeItem], moment: LocalBriefing.Moment, now: Date) -> some View {
        let destinationTitle = resumeSectionTitle(for: moment)
        return VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(t("待确认", "Review")).font(.headline)

                        RecallStatusBadge(title: t("\(recentChecks.count) 件", "\(recentChecks.count)"))
                        Spacer(minLength: 8)
                        if recentChecks.count >= 2 {
                            Button(t("全部移出…", "Dismiss all")) {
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
                        checkRow(item, destinationTitle: destinationTitle, now: now)
                    .disabled(isSaving(item))
                    .overlay { if isSaving(item) { ProgressView().controlSize(.small) } }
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
                }
        .recallSurface(padding: 16)
    }

    private func isSaving(_ item: LocalBriefing.ResumeItem) -> Bool {
        model.pendingTodayIDs.contains(item.id) || (item.reminderID.map { model.completingReminderIDs.contains($0) } ?? false)
    }

    private func checkRow(_ item: LocalBriefing.ResumeItem, destinationTitle: String, now: Date) -> some View {
        TodayCheckRowView(
            item: item,
            reasonText: item.checkReason(now: now),
            destinationTitle: destinationTitle,
            onOpenEvidence: { model.openSources(item.evidenceIDs) },
            onLogProgress: {
                openQuickProgress(QuickProgressDraft(
                    topicTitle: item.topicTitle ?? item.title,
                    lockedTopic: true,
                    sourceCheckItem: item
                ))
            },
            onMarkDone: { Task { await model.finishTodayItem(item) } },
            onKeepOpen: { Task { await model.keepTodayCheckOpen(item, destinationTitle: destinationTitle) } },
            onDrop: { setAsideItem(item, .dropped) }
        )
    }

    // MARK: - Resume ("接着干": Top Focus Card + Compact Queue + Waiting + Review Prompt)

    private func resumeSection(_ brief: LocalBriefing.TodayBrief, fullBrief: LocalBriefing.TodayBrief, moment: LocalBriefing.Moment, sameTopicExtra: [String: Int], recent: [CaptureRecord], now: Date) -> some View {
        // While the user is viewing the inline unblocked follow-up bar, hold that item in the Focus slot
        // so removing the blocked badge does not abruptly jump the card out from under their cursor.
        let orderedActionItems: [LocalBriefing.ResumeItem] = {
            guard let composer = inlineComposer else {
                return brief.actionItems
            }
            if composer.mode == .logProgress && brief.actionItems.contains(where: { $0.id == composer.itemID }) {
                return brief.actionItems
            }
            if let held = fullBrief.actionItems.first(where: { $0.id == composer.itemID }) {
                return [held] + brief.actionItems.filter { $0.id != held.id }
            }
            return brief.actionItems
        }()
        let blockedCount = orderedActionItems.filter(\.isBlocked).count
        let primaryCount = fullBrief.actionItems.filter { $0.kind != .dueReminder || $0.id == fullBrief.actionItems.first?.id }.count
        let hiddenOpenCount = max(0, primaryCount - orderedActionItems.count)
        let queueItems = Array(orderedActionItems.dropFirst())

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(resumeSectionTitle(for: moment))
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

            if let composer = inlineComposer, !orderedActionItems.contains(where: { $0.id == composer.itemID }) {
                // The task may have left Today while the editor was open.
                HStack {
                    Text(t("这条事项已移出今天。", "This item has left Today."))
                    Spacer()
                    if hasInlineText {
                        Button(t("复制草稿", "Copy draft")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(inlineText, forType: .string)
                            model.noticeMessage = t("草稿已复制", "Draft copied")
                        }
                    }
                    Button(t("关闭", "Close")) { cancelInlineProgress() }
                }.font(.callout).disabled(isSavingInline)
            }
            if let focus = orderedActionItems.first {
                focusMatterCard(focus, now: now)
                    .disabled(isSaving(focus))
                    .overlay { if isSaving(focus) { ProgressView().controlSize(.small) } }

                if !queueItems.isEmpty {
                    Text(t("接下来", "Up next")).font(.subheadline.weight(.medium))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(queueItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().opacity(0.5) }
                            compactQueueRow(item, extraSameTopic: showsAllResume ? 0 : sameTopicExtra[item.id] ?? 0, now: now)
                            .disabled(isSaving(item))
                            .overlay { if isSaving(item) { ProgressView().controlSize(.small) } }
                            .disabled(inlineComposer?.itemID == item.id)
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
                emptyActionState(hasWaiting: !brief.waitingItems.isEmpty, recent: recent)
            }



            if !brief.setAside.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    RecallExpandToggle(
                        title: t("最近处理 · \(brief.setAside.count)", "Handled or paused · \(brief.setAside.count)"),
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

        }
        .recallSurface()
    }

    private func resumeSubtitle(orderedActionItems: [LocalBriefing.ResumeItem], brief: LocalBriefing.TodayBrief, hiddenOpenCount: Int) -> String {
        let totalActions = orderedActionItems.count + hiddenOpenCount
        if totalActions == 0 {
            if !brief.waitingItems.isEmpty {
                return t("有 \(brief.waitingItems.count) 件在等结果，可展开「其他事项与回顾」查看", "Nothing needs immediate action right now; \(brief.waitingItems.count) waiting on others below")
            }
            return t("暂无需要继续处理的事项。", "Only evidence-backed unfinished work from recent reviews and notes.")
        }
        if totalActions == 1 {
            return t("当前有 1 件可接续的事", "One item to resume")
        }
        let rest = totalActions - 1
        return t("另有 \(rest) 件可接续", "Start with the top focus item; \(rest) more below ordered by urgency")
    }

    private func fridayWeeklyWrapUpPrompt(now: Date, weekCount: Int) -> (count: Int, weekKey: String)? {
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

    private func emptyActionState(hasWaiting: Bool, recent: [CaptureRecord]) -> some View {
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

    private func focusMatterCard(_ item: LocalBriefing.ResumeItem, now: Date) -> some View {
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
                        Menu(t("稍后处理", "Later")) { setAsideChoices(item) }
                        if item.isBlocked {
                            Button(t("记下进展", "Log progress")) {
                                toggleInlineProgress(for: item)
                            }
                        }
                        Divider()
                        feedback(item)
                        if model.resolveMatterFile(for: item)?.latest.status.isOpenMatter == true {
                            Divider()
                            Button(t("结束整个主题…", "Finish entire topic…"), role: .destructive) {
                                finishingTopic = item
                            }
                        }
                    }
                }.disabled(inlineComposer?.itemID == item.id)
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

            if inlineComposer?.itemID == item.id {
                inlineComposerPanel(for: item)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { focusControls(item) }
                    VStack(alignment: .leading, spacing: 6) { focusControls(item) }
                }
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
        .contextMenu { if inlineComposer?.itemID != item.id { rowContextMenu(item) } }
    }

    /// Single-primary-button hierarchy:
    /// - Blocked card: solid primary = 阻碍已解除 | secondary = 做完了
    /// - Non-blocked card: solid primary = 记下进展 | secondary = 做完了
    @ViewBuilder private func focusControls(_ item: LocalBriefing.ResumeItem) -> some View {
        if item.kind == .openMatter {
            if item.isBlocked {
                Button {
                    startUnblockFlow(for: item)
                } label: {
                    Label(t("阻碍已解除", "Unblocked"), systemImage: "lock.open")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    closeInlineIfMatching(item)
                    Task { await model.finishTodayItem(item) }
                } label: {
                    Label(t("做完了", "Done"), systemImage: "checkmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button(t("记下进展", "Log progress")) { toggleInlineProgress(for: item) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Button(t("做完了", "Done")) {
                    closeInlineIfMatching(item)
                    Task { await model.finishTodayItem(item) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if item.kind == .dueReminder,
                  let id = item.reminderID,
                  let reminder = model.state.reminders.first(where: { $0.id == id }) {
            Button {
                Task { await model.completeResumeItem(item) }
            } label: {
                Label(t("做完了", "Done"), systemImage: "checkmark")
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
        guard canStartEntry() else { return }
        Task {
            guard await model.unblockTodayItem(item, announceUndo: false) else { return }
            guard inlineComposer == nil || !hasInlineText else { return }
            withAnimation(.snappy(duration: 0.15, extraBounce: 0)) {
                inlineComposer = InlineTodayComposer(itemID: item.id, item: item, mode: .unblockedFollowUp)
                inlineText = ""
                inlineIsBlocked = false
                inlinePinToTop = false
            }
            focusedInlineField = .cardComposer(item.id)
        }
    }

    private func toggleInlineProgress(for item: LocalBriefing.ResumeItem) {
        guard canStartEntry() else { return }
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
        guard !isSavingInline else { return }
        if hasInlineText { confirmDiscardInline = true; return }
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
        guard !isSavingInline else { return }
        if hasInlineText { confirmDiscardInline = true; return }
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
                    Text(t("阻碍已解除。下一步做什么？（选填）", "Unblocked. Jot down a quick next step? (Optional)"))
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

                    Button(hasInlineText ? t("取消", "Cancel") : t("跳过", "Skip")) {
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
                    Toggle(t("排到最前", "Pin to top"), isOn: $inlinePinToTop)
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
        .disabled(isSavingInline)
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
        case .dropped: return t("已忽略", "Ignored")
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
        Button(t("忽略这条事项", "Ignore this item")) { setAsideItem(item, .dropped) }
    }

    /// Full set for context menus. Ending a whole topic stays out of the quick drop-down.
    @ViewBuilder private func itemChoices(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("做完了", "Done")) { Task { await model.finishTodayItem(item) } }
        if item.kind == .openMatter, item.status == .blocked || item.stage == .blocked {
            Button(t("阻碍已解除", "Unblocked")) {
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
            Button(t("记下进展", "Log progress")) {
                toggleInlineProgress(for: item)
            }
            itemChoices(item)
            Menu(t("调整推荐", "Tune ranking")) { feedback(item) }
            Divider()
            if let topicID = model.resolveMatterFile(for: item)?.id ?? item.topicID {
                Button(t("继续问", "Continue asking")) {
                    model.openTopicConversation(topicID, fallbackEvidenceIDs: item.evidenceIDs)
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
                    if let first = proposed.first { model.destination = .reminder(first.id) }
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
                        Button(t("加入待处理", "Add to pending")) {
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
                    .disabled(model.completingReminderIDs.contains(reminder.id))
                    .overlay { if model.completingReminderIDs.contains(reminder.id) { ProgressView().controlSize(.small) } }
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
                    Button(t("阻碍已解除", "Unblocked")) {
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
                        Button(t("阻碍已解除", "Unblocked")) {
                            Task { await model.unblockTodayItem(item, announceUndo: true) }
                        }
                    }
                    Button(t("做完了", "Done")) {
                        Task { await model.finishTodayItem(item) }
                    }
                    Button(t("记下进展", "Log progress")) {
                        onStartInlineProgress()
                    }
                    Divider()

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
                    Button(t("做完了", "Done")) {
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
    let destinationTitle: String
    let onOpenEvidence: () -> Void
    let onLogProgress: () -> Void
    let onMarkDone: () -> Void
    let onKeepOpen: () -> Void
    let onDrop: () -> Void
    @State private var isHovered = false

    private var hasEvidence: Bool { !item.evidenceIDs.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpenEvidence) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.displayHeadline)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Group {
                        if hasEvidence {
                            Text(reasonText)
                                .foregroundStyle(RecallPalette.secondary)
                            + Text(" · ")
                                .foregroundStyle(RecallPalette.secondary)
                            + Text(t("查看记录", "View records"))
                                .foregroundStyle(RecallPalette.accent)
                        } else {
                            Text(reasonText)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                    }
                    .font(.caption)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(false)
            .disabled(!hasEvidence)

            HStack(spacing: 6) {
                Button(t("做完了", "Done"), action: onMarkDone)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(t("标记这件事已经做完，可随时撤销", "Mark this done (undoable)"))

                Button(t("还在做", "Still open"), action: onKeepOpen)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(t("放回「\(destinationTitle)」继续推进，可随时撤销", "Return to \(destinationTitle) (undoable)"))

                Button(t("忽略", "Dismiss"), action: onDrop)
                    .buttonStyle(.plain)
                    .focusEffectDisabled(false)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .help(t("不再在「今天」提醒，保留所有记录，可随时撤销", "Dismiss from Today without deleting records (undoable)"))

                RecallOverflowMenu(
                    accessibilityLabel: t("更多待确认操作", "More check actions"),
                    helpText: t("更多操作", "More actions")
                ) {
                    Button(t("记下进展…", "Log progress…"), action: onLogProgress)
                    if hasEvidence {
                        Button(t("查看相关记录", "View evidence"), action: onOpenEvidence)
                    }
                    Divider()
                    Button(t("忽略这条事项", "Ignore this item"), role: .destructive, action: onDrop)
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
            Button(t("做完了", "Done"), action: onMarkDone)
            Button(t("还在做（放回\(destinationTitle)）", "Still open (return to \(destinationTitle))"), action: onKeepOpen)
            Button(t("记下进展…", "Log progress…"), action: onLogProgress)
            if hasEvidence {
                Button(t("查看相关记录", "View evidence"), action: onOpenEvidence)
            }
            Divider()
            Button(t("忽略这条事项", "Ignore this item"), role: .destructive, action: onDrop)
        }
    }
}

/// The same body-first composer handles an unclassified note and contextual progress.
struct QuickProgressSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: RecallAppModel
    let draft: QuickProgressDraft
    let recentTopics: [String]
    let quick: Bool
    let referenceExcerpt: String
    let thinking: Bool
    let save: (ManualMatterNote) async -> Bool

    private enum Intent: Hashable { case note, progress, thought, question, reference }
    @State private var intent: Intent
    @State private var title: String
    @State private var detail = ""
    @State private var status: WorkEpisodeStatus
    @State private var markAsNextStep: Bool
    @State private var category: ReviewCategory = .unclassified
    @State private var backdate = false
    @State private var date = Date.now
    @State private var saving = false
    @State private var errorText: String?
    @State private var linkedFileID: String?
    @State private var offerReminder = false
    @State private var reference = ReferenceDraft()
    @FocusState private var writing: Bool
    @State private var confirmDiscard = false

    init(draft: QuickProgressDraft, recentTopics: [String] = [], quick: Bool = false, thinking: Bool = false, referenceExcerpt: String = "",
         save: @escaping (ManualMatterNote) async -> Bool) {
        self.draft = draft
        self.recentTopics = recentTopics
        self.referenceExcerpt = referenceExcerpt
        self.quick = quick
        self.save = save
        self.thinking = thinking
        _intent = State(initialValue: thinking ? .thought : (quick ? .note : .progress))
        _title = State(initialValue: draft.topicTitle)
        _markAsNextStep = State(initialValue: draft.markAsNextStep)
        _status = State(initialValue: draft.defaultStatus == .pending ? .progressed : draft.defaultStatus)
    }

    private var hasDraft: Bool {
        !bodyText.isEmpty || (!topic.isEmpty && title != draft.topicTitle) || !reference.reason.isEmpty
    }
    private var bodyText: String { detail.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var topic: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var action: String {
        switch intent {
        case .note: return t("保存 ⌘↩", "Save ⌘↩")
        case .progress: return t("保存进展", "Save progress")
        case .question: return t("保存问题", "Save question")
        case .thought: return t("保存想法", "Save thought")
        case .reference: return t("保存资料", "Save reference")
        }
    }

    private var validation: String? {
        if bodyText.utf8.count > 250_000 { return t("文字超过 250 KB，请分段保存。", "Over 250 KB. Save in smaller parts.") }
        switch intent {
        case .progress:
            if !(3...80).contains(topic.count) || topic.filter({ $0.isLetter || $0.isNumber }).count < 2 {
                return t("请选择主题或填写 3–80 字的主题名。", "Choose a topic or enter a 3–80 character name.")
            }
            if bodyText.count > 4000 { return t("每条进展最多 4000 字。", "Progress is limited to 4,000 characters.") }
        case .question, .thought:
            if bodyText.count > 2000 || bodyText.filter({ $0.isLetter || $0.isNumber }).count < 2 {
                return t("想法或问题需要 2–2000 字。", "Enter 2–2,000 characters.")
            }
            if !topic.isEmpty && !(3...80).contains(topic.count) { return t("主题名需为 3–80 字。", "Use 3–80 characters for the topic.") }
        case .reference:
            if reference.reason.count > 500 { return t("备注最多 500 字。", "Use up to 500 characters for the note.") }
        case .note: break
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(thinking ? t("写下想法", "Write a thought") : quick ? t("快速记录", "Quick note") : (draft.markAsNextStep ? t("留给下次", "Next step") : t("记下进展", "Log progress")))
                    .font(.title2.bold())
                Spacer()
            if quick && (thinking || intent != .note) {
                    Picker(t("保存为", "Save as"), selection: $intent) {
                        if !thinking {
                            Text(t("随手记", "Note")).tag(Intent.note)
                            Text(t("主题进展", "Progress")).tag(Intent.progress)
                        }
                        Text(t("我的想法", "Thought")).tag(Intent.thought)
                        Text(t("待想的问题", "Question")).tag(Intent.question)
                        if !thinking { Text(t("引用资料", "Reference")).tag(Intent.reference) }
                    }.fixedSize()

                }
            }
            ReuseExcerpt(text: referenceExcerpt)
            TextEditor(text: $detail)
                .font(.system(size: 15))
                .focused($writing)
                .scrollContentBackground(.hidden)
                .frame(height: 128)
                .padding(10)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(writing ? RecallPalette.accent : RecallPalette.border))
                .overlay(alignment: .topLeading) {
                    if detail.isEmpty {
                        Text(intent == .progress ? t("进展如何？下次从哪里继续？", "What changed? Where should you pick up?") :
                             intent == .question ? t("有什么问题想留着再想？", "What would you like to revisit?") :
                             intent == .reference ? t("粘贴想保留的原文", "Paste the text to keep") :
                             t("写下此刻的想法…", "What's on your mind?"))
                            .foregroundStyle(RecallPalette.secondary).padding(15)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(t("记录正文", "Note text"))
            if intent == .reference {
                ReferenceFields(draft: $reference)
            } else {
                if intent != .note { topicOptions }
                if intent == .progress { progressOptions }
                if intent != .note || backdate {
                    HStack {
                        Toggle(t("补记时间", "Backdate"), isOn: $backdate).toggleStyle(.checkbox)
                        if backdate {
                            DatePicker(t("发生时间", "When"), selection: $date, in: ...Date.now).labelsHidden()
                        }
                        Spacer()
                        if thinking && intent == .thought && (bodyText.hasSuffix("？") || bodyText.hasSuffix("?")) {
                            Button(t("作为问题跟进", "Track as question")) { intent = .question }
                        }
                    }.font(.callout)
                }
                if backdate && intent == .note {
                    Text(t("时间线和保留期限按所选时间计算。", "Timeline and retention use this date.")).font(.caption)
                }
            }
            if let message = errorText ?? (bodyText.isEmpty ? nil : validation) {
                Text(message).font(.callout).foregroundStyle(RecallPalette.danger)
            }
            HStack {
                if quick && intent == .note { noteOptions.controlSize(.small) }
                Spacer()
                Button(t("取消", "Cancel")) {
                    if hasDraft { confirmDiscard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button(saving ? t("保存中…", "Saving…") : action) { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(bodyText.isEmpty || validation != nil)
                    .help(t("按 ⌘ Return 保存", "Save with ⌘ Return"))
            }
        }
        .padding(22).frame(width: 560)
        .disabled(saving).interactiveDismissDisabled(saving || hasDraft)
        .confirmationDialog(t("放弃这条记录？", "Discard this entry?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(t("放弃记录", "Discard"), role: .destructive) { dismiss() }
            Button(t("继续编辑", "Keep editing"), role: .cancel) {}
        }
        .onAppear { writing = true }
        .onChange(of: detail) { _, _ in if errorText != nil { errorText = nil } }
        .onChange(of: intent) { old, new in
            errorText = nil
            if new == .note {
                linkedFileID = model.matterFiles.first { $0.title == topic }?.id
            }
            if new == .reference {
                reference.hasDate = backdate
                reference.date = date
                if !topic.isEmpty { reference.topicID = model.matterFiles.first { $0.title == topic }?.id }
            } else if old == .reference {
                backdate = reference.hasDate
                date = min(reference.date, .now)
            }
        }
    }

    @ViewBuilder private var noteOptions: some View {
        let linked = linkedFileID.flatMap { id in model.matterFiles.first { $0.id == id } }
        Menu {
            if linkedFileID != nil {
                Button(t("取消关联", "Unlink")) { linkedFileID = nil; title = "" }
                Divider()
            }
            ForEach(model.matterFiles.prefix(8), id: \.id) { file in
                Button(file.title) { linkedFileID = file.id; title = file.title }
            }
            Divider()
            Button(t("记为主题进展…", "Log topic progress…")) {
                title = linked?.title ?? ""
                intent = .progress
            }
        } label: {
            Label(linked?.title ?? t("关联主题", "Link topic"), systemImage: "paperclip").lineLimit(1)
        }
        .menuStyle(.borderlessButton).frame(maxWidth: 136)
        Menu {
            Toggle(t("补记时间", "Backdate"), isOn: $backdate)
            Toggle(t("保存后提示设置提醒", "Offer reminder after saving"), isOn: $offerReminder)
        } label: {
            Label(offerReminder ? t("提醒待确认", "Review reminder") : t("提醒与时间", "Reminder & time"), systemImage: "clock")
        }.menuStyle(.borderlessButton).fixedSize()
        Menu {
            Button(t("我的想法", "Thought")) { intent = .thought }
            Button(t("待想的问题", "Question")) { intent = .question }
            Button(t("引用资料", "Reference")) { intent = .reference }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel(t("其他记录类型", "Other note types"))
    }

    private var topicOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(intent == .progress ? t("主题名称（必填）", "Topic (required)") : t("关联主题（可选）", "Topic (optional)"), text: $title)
                .textFieldStyle(.roundedBorder)
            if !recentTopics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(recentTopics, id: \.self) { recent in
                            RecallFilterChip(title: recent, selected: topic == recent) { title = recent }
                        }
                    }
                }
            }
        }
    }

    private var progressOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ForEach([WorkEpisodeStatus.progressed, .pending, .blocked, .completed, .explored], id: \.self) { item in
                    RecallFilterChip(title: item.progressChoiceLabel, selected: status == item) { status = item }
                }
            }
            if status != .completed {
                Toggle(t("把这句话作为下一步", "Use this note as the next step"), isOn: $markAsNextStep)
                    .toggleStyle(.checkbox)
            }
            if backdate {
                Picker(t("回顾分类", "Review category"), selection: $category) {
                    ForEach(ReviewCategory.allCases) { Text($0.title).tag($0) }
                }
            }
        }
    }

    private func submit() {
        guard !saving, !bodyText.isEmpty, validation == nil else { return }
        saving = true
        errorText = nil
        let eventTime = backdate ? date : Date.now
        Task { @MainActor in
            defer { saving = false }
            do {
                switch intent {
                case .note:
                    try await model.saveQuickNote(bodyText, recordedAt: eventTime, topicID: linkedFileID,
                                              offerReminder: offerReminder, backdated: backdate)
                case .reference:
                    var item = reference
                    item.text = bodyText
                    let record = try await model.saveReference(item)
                    await model.publishSavedCapture()
                    model.showSavedFeedback(record, target: nil)
                case .progress:
                    let next: String? = status != .completed && markAsNextStep ? (ManualMatterNote.extractedNextAction(from: bodyText) ?? LocalBriefing.firstClause(bodyText)) : nil
                    let note = ManualMatterNote(title: topic, detail: bodyText, status: status, eventAt: eventTime,
                                                reviewCategory: backdate ? category : nil, nextAction: next)
                    guard await save(note) else { throw WorkflowError.changed }
                case .question, .thought:
                    let input = CognitionThoughtInput(mode: intent == .question ? .openQuestion : .thoughtOrStance,
                                                      text: bodyText, topicTitle: topic.isEmpty ? nil : topic)
                    guard await model.submitCognitionThought(input, occurredAt: eventTime) else { throw WorkflowError.changed }
                }
                dismiss()
            } catch { errorText = error.localizedDescription }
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
