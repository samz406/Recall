import SwiftUI
import AppKit
import RecallKit

private func t(_ chinese: String, _ english: String) -> String { RecallLocalization.both(chinese, english) }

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
            todayHeader
            Divider()
            switch TodayTab(rawValue: tab) ?? .overview {
            case .overview:
                GeometryReader { viewport in
                    ScrollView {
                        TodayOverview(
                            wideLayout: viewport.size.width >= 900,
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
        .task(id: model.todayUndo?.id) {
            guard let id = model.todayUndo?.id else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, model.todayUndo?.id == id else { return }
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
        if let undo = model.todayUndo, selectedTab == .overview {
            HStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(RecallPalette.accent)
                Text(undo.label).font(.subheadline.weight(.medium)).lineLimit(1)
                Button(t("撤销", "Undo")) { model.undoTodayAction() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.todayUndo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(RecallPalette.secondary)
                    .accessibilityLabel(t("关闭", "Dismiss"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var todayHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 22) {
                titleAndTabs
                Spacer(minLength: 12)
                overviewActions
            }
            .frame(minHeight: 38)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    Text(t("今天", "Today"))
                        .font(RecallTypography.section)
                        .foregroundStyle(RecallPalette.text)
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

    private var titleAndTabs: some View {
        HStack(alignment: .center, spacing: 22) {
            Text(t("今天", "Today"))
                .font(RecallTypography.section)
                .foregroundStyle(RecallPalette.text)
            tabRow
        }
    }

    private var tabRow: some View {
        HStack(spacing: 18) {
            tabButton(t("概览", "Overview"), .overview)
            tabButton(t("回顾", "Reviews"), .reviews)
            tabButton(t("提醒", "Reminders"), .reminders, badge: proposedReminderCount)
        }
    }

    @ViewBuilder private var overviewActions: some View {
        if selectedTab == .overview {
            HStack(spacing: 10) {
                Button {
                    quickProgressDraft = QuickProgressDraft(topicTitle: "", lockedTopic: false)
                } label: {
                    Label(t("记下进展", "Log progress"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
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

    private func tabButton(_ title: String, _ value: TodayTab, badge: Int = 0) -> some View {
        let selected = tab == value.rawValue
        return Button { tab = value.rawValue } label: {
            HStack(spacing: 6) {
                ZStack {
                    Text(title).font(.system(size: 15, weight: .semibold)).hidden()
                    Text(title).font(.system(size: 15, weight: selected ? .semibold : .regular))
                }
                if badge > 0 {
                    Text("\(badge)")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RecallPalette.selected, in: Capsule())
                }
            }
            .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
            .padding(.vertical, 9)
            .overlay(alignment: .bottom) {
                if selected {
                    Rectangle().fill(RecallPalette.accent).frame(height: 2)
                }
            }
        }
        .buttonStyle(.plain)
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
    @State private var showsAllCommitments = false
    @State private var showsEveningChecks = false
    @State private var showsOverflowContext = false
    @AppStorage("recall.today.dismissedWeeklyPromptWeek") private var dismissedWeeklyPromptWeek = ""
    @State private var inlineNoteCaptureID: UUID?
    @State private var inlineNoteDraft = ""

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
            case .latestReview: return t("最近回顾", "Last review")
            case .checks: return t("待核对", "Worth checking")
            case .commitments: return t("我答应的事", "Promises")
            case .cognitiveSignal: return t("思考线索", "Thinking")
            case .hints: return t("历史提示", "Hints")
            case .offlineDay: return t("本地回顾", "Local review")
            }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            overview(model.todayOverviewSnapshot(now: context.date))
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
    }

    private func overview(_ snapshot: RecallAppModel.TodayOverviewSnapshot) -> some View {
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
        let activeSlots: [ContextSlot] = {
            var slots: [ContextSlot] = []
            if !due.isEmpty { slots.append(.dueReminders) }
            if data.moment == .evening, latestSummary != nil { slots.append(.latestReview) }
            if !fullBrief.checks.isEmpty { slots.append(.checks) }
            if !iOweCommitments.isEmpty { slots.append(.commitments) }
            if data.moment == .morning, latestSummary != nil { slots.append(.latestReview) }
            if !sparseBeginner, topCognitiveSignal != nil { slots.append(.cognitiveSignal) }
            if !sparseBeginner, !data.hints.isEmpty { slots.append(.hints) }
            if data.moment == .working, latestSummary != nil { slots.append(.latestReview) }
            if offlineMode { slots.append(.offlineDay) }
            return slots
        }()
        let hasRightColumnContent = !activeSlots.isEmpty
        let primarySlots = Array(activeSlots.prefix(3))
        let overflowSlots = Array(activeSlots.dropFirst(3))

        @ViewBuilder
        func renderSlot(_ slot: ContextSlot) -> some View {
            switch slot {
            case .dueReminders:
                section(t("到期提醒", "Due reminders"), detail: t("按提醒时间排列", "In due time order")) {
                    ForEach(due.prefix(4)) { item in
                        Button { openItem(item) } label: {
                            HStack {
                                Text(item.title).lineLimit(1)
                                Spacer()
                                Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                            }
                        }.buttonStyle(.plain)
                    }
                    Button(t("查看全部提醒", "All reminders")) { switchToRemindersTab() }.buttonStyle(.plain)
                }
            case .latestReview:
                if let latestSummary {
                    recentReview(latestSummary, changes: data.changes)
                }
            case .checks:
                checkSection(fullBrief.checks, moment: data.moment)
            case .commitments:
                commitmentsSection(iOweCommitments)
            case .cognitiveSignal:
                if let topCognitiveSignal {
                    TodayCognitiveSignalCard(signal: topCognitiveSignal)
                }
            case .hints:
                ForEach(data.hints) { hint in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(hint.title).font(.headline)
                        Text(hint.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(t("查看依据", "View evidence")) { model.openSources(hint.sources) }
                                .buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
                            Spacer()
                            Button(t("不相关", "Not relevant")) {
                                Task { await model.dismissTodayHint(hint, focus: fullBrief.actionItems.first) }
                            }
                            .buttonStyle(.plain).foregroundStyle(RecallPalette.secondary)
                        }
                        .font(.caption.weight(.medium))
                    }.recallSurface()
                }
            case .offlineDay:
                OfflineDayCard()
            }
        }

        let contextColumn = VStack(alignment: .leading, spacing: 16) {
            ForEach(primarySlots) { slot in
                renderSlot(slot)
            }
            if !overflowSlots.isEmpty {
                if showsOverflowContext {
                    ForEach(overflowSlots) { slot in
                        renderSlot(slot)
                    }
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showsOverflowContext.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(showsOverflowContext
                                 ? t("收起其余参考信息", "Hide additional context")
                                 : t("其余 \(overflowSlots.count) 项参考信息", "\(overflowSlots.count) more context cards"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.text)
                            if !showsOverflowContext {
                                Text(overflowSlots.map(\.label).joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: showsOverflowContext ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .recallSurface(padding: 12)
            }
        }
        let actions = VStack(alignment: .leading, spacing: 16) {
            if let wrapUp = fridayWeeklyWrapUpPrompt() {
                weeklyWrapUpBanner(count: wrapUp.count, weekKey: wrapUp.weekKey)
            }
            resumeSection(brief, moment: data.moment, sameTopicExtra: data.sameTopicExtraCount)
            if !proposed.isEmpty { proposedRemindersCard(proposed) }
        }
        return VStack(alignment: .leading, spacing: 18) {
            if model.shouldAskAboutPersona { personaQuestion }
            if !model.state.attentionInbox.isEmpty { inbox }
            if wideLayout && hasRightColumnContent {
                HStack(alignment: .top, spacing: 20) {
                    actions.frame(maxWidth: .infinity, alignment: .topLeading)
                    contextColumn.frame(width: 340, alignment: .topLeading)
                }
            } else {
                actions
                contextColumn
            }
        }
    }

    private func checkSection(_ items: [LocalBriefing.ResumeItem], moment: LocalBriefing.Moment) -> some View {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: .now)
        let recentChecks = items.filter { item in
            let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: item.date), to: todayStart).day ?? 0
            return age <= 14
        }
        let staleChecks = items.filter { item in
            let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: item.date), to: todayStart).day ?? 0
            return age > 14
        }
        let folded = moment == .evening && !showsEveningChecks
        return Group {
            if folded {
                HStack(spacing: 8) {
                    Text(t("可能遗漏 · 待核对", "Worth checking")).font(.headline)
                    RecallStatusBadge(title: "\(items.count)")
                    Spacer(minLength: 8)
                    Button(t("展开", "Show")) { withAnimation(.easeInOut(duration: 0.16)) { showsEveningChecks = true } }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                }
                .recallSurface()
            } else {
                section(t("可能遗漏 · 待核对", "Worth checking"), detail: t("记录较早或结果不明，核对后再决定是否跟进。", "Older or uncertain records. Check before following up.")) {
                    if recentChecks.count >= 4 {
                        HStack {
                            Spacer()
                            Button(t("全部不再跟进", "Dismiss all")) { Task { await model.dismissTodayChecks(recentChecks) } }
                                .buttonStyle(.plain)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.accent)
                        }
                    }
                    ForEach(recentChecks.prefix(3)) { item in checkRow(item) }
                    if recentChecks.count > 3 {
                        DisclosureGroup(t("其余 \(recentChecks.count - 3) 件", "More (\(recentChecks.count - 3))")) {
                            ForEach(recentChecks.dropFirst(3)) { item in checkRow(item) }
                        }
                    }
                    if !staleChecks.isEmpty {
                        if !recentChecks.isEmpty {
                            Divider().opacity(0.45)
                        }
                        HStack(spacing: 8) {
                            Text(t("另有 \(staleChecks.count) 件两周前的旧记录", "\(staleChecks.count) records older than 2 weeks"))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                            Spacer(minLength: 6)
                            Button(t("不再跟进", "Dismiss")) {
                                Task { await model.dismissTodayChecks(staleChecks) }
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary.opacity(0.6))
                            Button(t("去回顾查看 →", "Open Reviews →")) {
                                switchToReviewsTab()
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                        }
                        .padding(.top, recentChecks.isEmpty ? 0 : 2)
                    }
                }
            }
        }
    }

    private func checkRow(_ item: LocalBriefing.ResumeItem) -> some View {
        TodayCheckRowView(
            item: item,
            onOpenEvidence: { model.openSources(item.evidenceIDs) },
            onLogProgress: {
                openQuickProgress(QuickProgressDraft(
                    topicTitle: item.topicTitle ?? item.title,
                    lockedTopic: true,
                    sourceCheckItem: item
                ))
            },
            onMarkDone: { Task { await model.finishTodayItem(item) } },
            onDrop: { choose(item, .dropped) }
        )
    }

    // MARK: - Resume    // MARK: - Resume ("接着干": Top Focus Card + Compact Queue + Waiting + Review Prompt)

    private func resumeSection(_ brief: LocalBriefing.TodayBrief, moment: LocalBriefing.Moment, sameTopicExtra: [String: Int]) -> some View {
        let blockedCount = brief.actionItems.filter { $0.status == .blocked }.count
        let shownMatterCount = brief.actionItems.filter { $0.kind == .openMatter }.count
        let hiddenOpenCount = max(0, brief.totalOpenMatterCount - shownMatterCount)
        let queueItems = Array(brief.actionItems.dropFirst())

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(moment == .morning ? t("今天先做什么", "Start your day") :
                         moment == .evening ? t("收尾与明天的准备", "Wrap up and plan") : t("接着干", "Resume"))
                        .font(.headline)
                    if blockedCount > 0 {
                        RecallStatusBadge(title: t("\(blockedCount) 项卡住了", "\(blockedCount) blocked"), warning: true)
                    }
                }
                Text(resumeSubtitle(brief, hiddenOpenCount: hiddenOpenCount))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }

            if let focus = brief.actionItems.first {
                focusMatterCard(focus)

                if !queueItems.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(queueItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().opacity(0.5) }
                            compactQueueRow(item, extraSameTopic: showsAllResume ? 0 : sameTopicExtra[item.id] ?? 0)
                        }
                    }
                }

                if hiddenOpenCount > 0 || showsAllResume {
                    Button(showsAllResume
                           ? t("收起较早事项", "Show fewer")
                           : t("展开其余 \(hiddenOpenCount) 件待续事项", "Show \(hiddenOpenCount) more items")) {
                        withAnimation(.easeInOut(duration: 0.16)) { showsAllResume.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
            } else {
                emptyActionState(hasWaiting: !brief.waitingItems.isEmpty)
            }

            if !brief.waitingItems.isEmpty {
                waitingSubsection(brief.waitingItems)
            }

            if !brief.setAside.isEmpty {
                DisclosureGroup(t("已处理与暂放 · \(brief.setAside.count)", "Handled or paused · \(brief.setAside.count)")) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(brief.setAside) { item in
                            TodaySetAsideRowView(
                                label: dispositionLabel(item),
                                title: item.title,
                                onRestore: { choose(item, .restore) }
                            )
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
            }
            if let missing = brief.missingReview {
                missingReviewSubsection(missing)
            }
        }
        .recallSurface()
    }

    private func resumeSubtitle(_ brief: LocalBriefing.TodayBrief, hiddenOpenCount: Int) -> String {
        let totalActions = brief.actionItems.count + hiddenOpenCount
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
        return model.state.captures
            .filter {
                $0.createdAt >= cutoff
                    && $0.eventTemplate != .dailyReview
                    && $0.memoryDirective == nil
                    && $0.isMemoryEvidenceArchive != true
                    && !excluded.contains($0.sourceBundleIdentifier ?? "")
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(5)
            .map { $0 }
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
        let weekCount = model.state.captures.filter {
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
                Text(t("本周已积累 \(count) 条工作记录，30 秒生成工作周报", "\(count) records saved this week — draft your weekly wrap-up in 30s"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                Text(t("每条进展附带原始截图与文字出处，不瞎编、可直接复制 Markdown。", "Every bullet cites saved local records and exports cleanly to Markdown."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
            Spacer(minLength: 8)
            if model.state.isModelReady {
                Button(t("去生成周报", "Create weekly review")) {
                    model.weeklyReportToOpen = nil
                    model.openWeeklyComposerRequested = true
                    switchToReviewsTab()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button(t("连接模型生成…", "Connect model…")) {
                    model.showsModelConnectionSheet = true
                }
                .buttonStyle(.borderedProminent)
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
                    Text(t("在工作应用中按快捷键截一屏，或点「记下进展」留一句下次从哪开始，隔天打开就能十秒接上。", "Press the shortcut in any app or log progress before switching context so you can resume in ten seconds."))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(t("刚刚留下的记录", "Recently captured"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RecallPalette.text)
                        RecallStatusBadge(title: "\(recent.count)")
                        Spacer()
                        if !model.state.isModelReady {
                            Button(t("连接模型自动整理 →", "Connect model to organize →")) {
                                model.showsModelConnectionSheet = true
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                        }
                    }
                    Text(t("你最近保存的片段都在这里。补一句备注或设为提醒，下次打开直接排在第一位。", "Your latest saved moments are right here. Add a quick note or reminder to pin your next step."))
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
                    Button(record.userNote == nil ? t("补备注", "Note") : t("改备注", "Edit note")) {
                        inlineNoteDraft = record.userNote ?? ""
                        inlineNoteCaptureID = isEditingNote ? nil : record.id
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button(t("设提醒", "Remind")) {
                        model.prepareReminder(
                            title: record.userNote ?? title,
                            detail: appName,
                            sourceIDs: [record.id]
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .fixedSize()
            }
            if isEditingNote {
                HStack(spacing: 6) {
                    TextField(t("一句话说明为什么存这条 / 下一步做什么…", "One line on why this matters or your next step…"), text: $inlineNoteDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            model.setNote(record.id, note: inlineNoteDraft)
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
        .background(RecallPalette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RecallPalette.border.opacity(0.7), lineWidth: 1))
    }

    // MARK: - Top Expanded Focus Card

    private func focusMatterCard(_ item: LocalBriefing.ResumeItem) -> some View {
        let isWarning = item.status == .blocked || (item.kind == .dueReminder && item.date < .now)
        let primaryHeadline = item.kind == .dueReminder ? item.title : item.suggestedAction
        let contextBody = item.kind == .dueReminder ? item.summaryText : item.compactContext

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if let badge = statusBadgeText(for: item) {
                    semanticStatusPill(badge, isWarning: isWarning)
                }
                Text(focusMetaLine(for: item))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if !item.evidenceIDs.isEmpty {
                    Button(t("看上次记录", "Last record")) { model.openSources(item.evidenceIDs) }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    Text("·").font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                Button {
                    openItem(item)
                } label: {
                    HStack(spacing: 3) {
                        Text(item.kind == .dueReminder ? t("看提醒", "Reminder") : t("看主题", "Topic"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.plain)
            }

            Button {
                openItem(item)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if item.kind == .openMatter && item.nextAction == nil {
                        Text(t("建议下一步", "Suggested next step")).font(.caption).foregroundStyle(RecallPalette.accent)
                    }
                    Text(primaryHeadline)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(RecallPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    if !contextBody.isEmpty && contextBody != primaryHeadline {
                        Text(contextBody)
                            .font(.system(size: 14))
                            .foregroundStyle(RecallPalette.text.opacity(0.84))
                            .lineLimit(2)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack {
                Text(item.reason).font(.caption).foregroundStyle(RecallPalette.secondary)
                Spacer()
                if item.kind == .openMatter {
                    RecallActionMenu(t("调整推荐", "Tune ranking"), size: .small, subtle: true) { feedback(item) }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { focusControls(item) }
                VStack(alignment: .leading, spacing: 6) { focusControls(item) }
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
        .contextMenu { rowContextMenu(item) }
    }

    @ViewBuilder private func focusControls(_ item: LocalBriefing.ResumeItem) -> some View {
        if item.kind == .openMatter {
            let blocked = item.status == .blocked || item.stage == .blocked
            Button(blocked ? t("记进展 / 解除阻碍", "Unblock / Log progress") : t("记下进展", "Log progress")) {
                var draft = QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: true)
                if blocked {
                    draft.defaultStatus = .progressed
                    draft.allowsEmptyDetail = true
                }
                openQuickProgress(draft)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Button(t("完成本项", "Done")) { Task { await model.finishTodayItem(item) } }
                .buttonStyle(.bordered)
                .controlSize(.small)
            RecallActionMenu(t("先放下", "Set aside"), size: .small) { setAsideChoices(item) }
        } else if item.kind == .dueReminder,
                  let id = item.reminderID,
                  let reminder = model.state.reminders.first(where: { $0.id == id }) {
            Button(t("完成提醒", "Done")) { Task { await model.completeResumeItem(item) } }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            RecallActionMenu(t("今天先放下", "Snooze"), size: .small) {
                ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                    Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                        model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                    }
                }
            }
        }
        focusPrimaryEntryControls(for: item)
    }

    private func choose(_ item: LocalBriefing.ResumeItem, _ choice: TodayChoice) {
        Task { await model.changeToday(item, choice) }
    }

    private func dispositionLabel(_ item: LocalBriefing.ResumeItem) -> String {
        switch item.disposition {
        case .finished: return t("✓ 今日已处理", "✓ Handled today")
        case .milestone: return t("✓ 阶段已处理", "✓ Phase done")
        case .dropped: return t("不再跟进", "Dropped")
        default: return item.until?.date.formatted(date: .abbreviated, time: .omitted) ?? t("暂时搁置", "Paused")
        }
    }

    @ViewBuilder private func feedback(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("优先推荐这类事", "Prefer this topic")) { choose(item, .prefer) }
        Button(t("降低这类事的优先级", "Lower priority")) { choose(item, .demote) }
        if item.vote != nil { Button(t("撤销这次反馈", "Reset feedback")) { choose(item, .reset) } }
    }

    @ViewBuilder private func setAsideChoices(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("明天再看", "Tomorrow")) { choose(item, .tomorrow) }
        Button(t("下周一再看", "Revisit Monday")) { choose(item, .nextWeek) }
        Button(t("设个提醒…", "Set reminder…")) {
            model.prepareReminder(title: item.title, detail: item.summaryText, sourceIDs: item.evidenceIDs)
        }
        Button(t("不再跟进", "Stop following")) { choose(item, .dropped) }
    }

    /// Full set for context menus. Ending a whole topic stays out of the quick drop-down.
    @ViewBuilder private func itemChoices(_ item: LocalBriefing.ResumeItem) -> some View {
        Button(t("完成本项", "Done")) { Task { await model.finishTodayItem(item) } }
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

    private func focusMetaLine(for item: LocalBriefing.ResumeItem) -> String {
        if item.kind == .dueReminder {
            return item.date < .now
                ? t("到期时间：", "Due: ") + item.date.formatted(date: .abbreviated, time: .shortened)
                : t("今天 ", "Today ") + item.date.formatted(date: .omitted, time: .shortened)
        }
        let relative = lastConfirmedShortLabel(item.date)
        if let topic = item.topicTitle, !topic.isEmpty {
            return "\(topic) · \(relative)"
        }
        return relative
    }

    private func lastConfirmedShortLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0
        if days <= 0 { return t("今天最后确认", "Confirmed today") }
        if days == 1 { return t("昨天最后确认", "Confirmed yesterday") }
        return t("\(days) 天前最后确认", "Confirmed \(days)d ago")
    }

    // MARK: - Compact Single-Line Queue Row

    private func compactQueueRow(_ item: LocalBriefing.ResumeItem, extraSameTopic: Int) -> some View {
        TodayCompactQueueRow(
            item: item,
            extraSameTopic: extraSameTopic,
            badgeText: statusBadgeText(for: item),
            openItem: { openItem(item) },
            openQuickProgress: openQuickProgress,
            contextMenuBuilder: { AnyView(rowContextMenu(item)) }
        )
    }

    // MARK: - Waiting on Others ("等结果") & Bottom Review Prompt ("整理")

    private func waitingSubsection(_ items: [LocalBriefing.ResumeItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            labeledDivider(t("等结果（\(items.count)）", "Waiting on results (\(items.count))"))

            ForEach(items.prefix(4)) { item in
                TodayWaitingRow(
                    item: item,
                    openItem: { openItem(item) },
                    openQuickProgress: openQuickProgress
                ).contextMenu { itemChoices(item) }
            }
            if items.count > 4 {
                DisclosureGroup(t("其余 \(items.count - 4) 件", "More (\(items.count - 4))")) {
                    ForEach(items.dropFirst(4)) { item in
                        TodayWaitingRow(item: item, openItem: { openItem(item) }, openQuickProgress: openQuickProgress)
                            .contextMenu { itemChoices(item) }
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

    private func semanticStatusPill(_ text: String, isWarning: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .foregroundStyle(isWarning ? RecallPalette.warning : RecallPalette.accent)
            .background((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.12), in: Capsule())
            .fixedSize()
    }

    private func statusBadgeText(for item: LocalBriefing.ResumeItem) -> String? {
        if item.hasUserNextStep {
            return t("下一步", "Next step")
        }
        switch item.kind {
        case .openMatter:
            return item.stage.title
        case .dueReminder:
            return item.date < .now ? t("已到期", "Overdue") : t("今天到期", "Due today")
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
                openQuickProgress(QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: true))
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
            Menu(t("今天先放下", "Snooze")) {
                ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                    Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                        model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                    }
                }
            }
        }
    }

    // MARK: - Proposed Reminders Triage

    private func proposedRemindersCard(_ proposed: [ReminderCandidate]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 8) {
                    Text(t("待确认的待办", "Suggested reminders"))
                        .font(.headline)
                    RecallStatusBadge(title: "\(proposed.count)")
                }
                Spacer()
                Button(t("查看全部", "View all")) {
                    switchToRemindersTab()
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(RecallPalette.accent)
            }
            Text(t("从最近回顾识别到的明确承诺，由你决定是否加入今天或安排提醒时间。", "Explicit commitments found in recent reviews. Add to today or pick an alert time."))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)

            ForEach(Array(proposed.prefix(3).enumerated()), id: \.element.id) { index, reminder in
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
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Button(t("加入今天", "Today")) {
                            model.addActionToToday(reminder.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button(t("设时间", "Schedule")) {
                            model.reminderDraft = reminder
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button {
                            model.dismissReminder(reminder)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help(t("忽略这条候选", "Dismiss suggestion"))
                    }
                    .fixedSize()
                }
                .padding(.vertical, 4)
            }
        }
        .recallSurface()
    }

    // MARK: - Recent Review & Own Commitments

    @ViewBuilder private func recentReview(_ summary: DailySummary, changes: [String]) -> some View {
        if changes.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("最近回顾（\(summary.day.formatted(.dateTime.month().day().weekday()))）", "Last review (\(summary.day.formatted(.dateTime.month().day().weekday())))"))
                    .font(.callout.weight(.medium))
                Text("·").foregroundStyle(RecallPalette.secondary)
                Button(t("打开回顾", "Open review")) { model.destination = .daily(summary.id) }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                Spacer(minLength: 0)
            }.recallSurface()
        } else {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("关键变化", "Key changes")).font(.headline)
                Text(summary.day.formatted(.dateTime.month().day().weekday()))
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .foregroundStyle(RecallPalette.secondary)
                    .background(RecallPalette.border.opacity(0.4), in: Capsule())
                Spacer(minLength: 8)
                Button(t("打开回顾", "Open review")) { model.destination = .daily(summary.id) }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
            }
            ForEach(Array(changes.enumerated()), id: \.offset) { _, title in
                Label(title, systemImage: "smallcircle.filled.circle").font(.callout)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }.recallSurface()
        }
    }

    private func commitmentsSection(_ iOwe: [LocalBriefing.Commitment]) -> some View {
        section(
            t("我答应的事", "Promises I made"),
            detail: t("仅列出有明确承诺的记录，点击查看原对话。", "From understood conversations; items owed to you appear under Waiting on results.")
        ) {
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
                        Button {
                            model.prepareReminder(title: row.title, detail: row.counterpart, sourceIDs: [row.sourceID])
                        } label: {
                            Image(systemName: "bell")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(t("设为提醒", "Schedule reminder"))
                    }
                }
            }
            if iOwe.count > 5 {
                Button(showsAllCommitments ? t("收起", "Show less") : t("显示全部 \(iOwe.count) 项", "Show all \(iOwe.count)")) {
                    showsAllCommitments.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.accent)
            }
        }
    }

    private var personaQuestion: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("要不要让 Recall 了解你的工作习惯？", "Let Recall learn your working habits?")).font(.headline)
            Text(t("开启后，模型会从已保存的回顾里归纳习惯（例如“你常在下午集中回复消息”），写在“记忆 → 关于我”，每条都附依据，可逐条标记不准确或清空。默认不开启，只问这一次。",
                   "If you turn this on, the model summarizes habits from saved reviews (for example, \"you tend to reply to messages in the afternoon\") under Memory → About me. Each one shows its evidence and can be marked inaccurate or cleared. Off by default; Recall asks only once."))
                .font(.callout).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("开启", "Turn on")) { model.answerPersonaQuestion(enable: true) }.buttonStyle(.borderedProminent)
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
                    Button { model.dismissAttention([notice.id]) } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
            }
            if model.state.attentionInbox.count > 1 {
                Button(t("全部清除", "Clear all")) { model.dismissAttention(Set(model.state.attentionInbox.map(\.id))) }.buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent)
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

/// Isolated row subview with its own `@State isHovered` so moving the cursor across expanded items
/// only updates the single hovered row instead of re-evaluating the entire `TodayOverview` page.
private struct TodayCompactQueueRow: View {
    @EnvironmentObject private var model: RecallAppModel
    let item: LocalBriefing.ResumeItem
    let extraSameTopic: Int
    let badgeText: String?
    let openItem: () -> Void
    let openQuickProgress: (QuickProgressDraft) -> Void
    let contextMenuBuilder: () -> AnyView

    @State private var isHovered = false

    var body: some View {
        let isWarning = item.status == .blocked || (item.kind == .dueReminder && item.date < .now)
        let displayTitle = item.compactTitle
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
                        Text(badgeText)
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .foregroundStyle(isWarning ? RecallPalette.warning : RecallPalette.accent)
                            .background((isWarning ? RecallPalette.warning : RecallPalette.accent).opacity(0.12), in: Capsule())
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(topicPrefix ?? displayTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Spacer()
                            Text(item.kind == .dueReminder ? item.date.formatted(date: .omitted, time: .shortened)
                                 : TopicListPresentation.relativeTime(item.date)).font(.caption).foregroundStyle(RecallPalette.secondary)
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

            if isHovered {
                hoverActions
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(RecallPalette.secondary.opacity(0.6))
            }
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
    private var hoverActions: some View {
        HStack(spacing: 6) {
            if item.kind == .openMatter {
                Button(t("记下进展", "Log")) {
                    openQuickProgress(QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: true))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            Button(t("完成本项", "Done")) {
                Task { await model.finishTodayItem(item) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            if item.kind == .openMatter {
                Button(t("先放下", "Pause")) {
                    Task { await model.shelveResumeItem(item) }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if item.kind == .dueReminder,
                      let id = item.reminderID,
                      let reminder = model.state.reminders.first(where: { $0.id == id }) {
                RecallActionMenu(t("先放下", "Snooze"), size: .mini) {
                    ForEach(ReminderSnoozeOption.allCases.filter { $0.isAvailable() }) { option in
                        Button(option.title(preferredHour: model.state.reminderLearningProfile.preferredHour)) {
                            model.snoozeReminder(reminder, until: option.date(preferredHour: model.state.reminderLearningProfile.preferredHour))
                        }
                    }
                }
            }
        }
        .fixedSize()
    }
}

private struct TodayWaitingRow: View {
    @EnvironmentObject private var model: RecallAppModel
    let item: LocalBriefing.ResumeItem
    let openItem: () -> Void
    let openQuickProgress: (QuickProgressDraft) -> Void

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

            if isHovered {
                HStack(spacing: 6) {
                    Button(t("我来跟进", "Follow up")) {
                        openQuickProgress(QuickProgressDraft(topicTitle: item.topicTitle ?? item.title, lockedTopic: false, markAsNextStep: true))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if !item.evidenceIDs.isEmpty {
                        Button(t("设提醒", "Remind me")) {
                            model.prepareReminder(title: item.title, detail: item.detail, sourceIDs: item.evidenceIDs)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .fixedSize()
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(RecallPalette.secondary.opacity(0.6))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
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
                .foregroundStyle(RecallPalette.secondary.opacity(0.85))
                .fixedSize()
            Text(title)
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: onRestore) {
                Text(t("撤销", "Undo"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RecallPalette.border.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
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
    let onOpenEvidence: () -> Void
    let onLogProgress: () -> Void
    let onMarkDone: () -> Void
    let onDrop: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpenEvidence) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.callout)
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(item.stage.title + " · " + TopicListPresentation.relativeTime(item.date))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            RecallActionMenu(t("核对", "Check")) {
                Button(t("还在推进…", "Still working on it…"), action: onLogProgress)
                Button(t("其实做完了", "Actually done"), action: onMarkDone)
                Button(t("不再跟进", "Stop following"), action: onDrop)
            }
            .opacity(isHovered ? 0 : 1)
            .allowsHitTesting(!isHovered)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? RecallPalette.selected.opacity(0.65) : Color.clear)
        )
        .overlay(alignment: .trailing) {
            if isHovered {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [RecallPalette.surface.opacity(0), RecallPalette.surface],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 24)
                    .allowsHitTesting(false)

                    HStack(spacing: 5) {
                        Button(t("✓ 已完结", "✓ Done"), action: onMarkDone)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help(t("标记为已完结", "Mark as done"))
                        Button(t("✕ 不跟进", "✕ Dismiss"), action: onDrop)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help(t("从今天收起，不再跟进", "Stop following"))
                        Button(t("记进展", "Log"), action: onLogProgress)
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.leading, 2)
                    }
                    .padding(.vertical, 4)
                    .padding(.trailing, 6)
                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .fixedSize()
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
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
        if model.state.captures.contains(where: { calendar.isDate($0.createdAt, inSameDayAs: today) && $0.eventTemplate != .dailyReview }) {
            return today
        }
        if model.state.captures.contains(where: { calendar.isDate($0.createdAt, inSameDayAs: yesterday) && $0.eventTemplate != .dailyReview }) {
            return yesterday
        }
        if let latest = model.state.captures.filter({ $0.eventTemplate != .dailyReview }).map(\.createdAt).max() {
            return latest
        }
        return today
    }

    var body: some View {
        let result = LocalBriefing.offlineDay(day, in: model.state)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("本地记录足迹", "Local activity")).font(.headline)
                    Text(t("未连接模型时按应用在本地整理，不发送任何内容。", "Grouped locally by app with zero outbound requests."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                DatePicker("", selection: $day, in: ...Date.now, displayedComponents: .date).labelsHidden().fixedSize()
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
                            if let first = group.sourceIDs.first { Button(t("查看", "View")) { model.destination = .record(first) }.buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent) }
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
                    Text(t("按本地规则识别，可能有误；需要时点“提醒我”再安排时间。", "Found by local rules and may be wrong. Choose Remind me to schedule one."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                    ForEach(result.actionLeads) { lead in
                        HStack {
                            Text("· " + lead.title).font(.callout).lineLimit(2)
                            Spacer()
                            Button(t("提醒我", "Remind me")) { model.prepareReminder(title: lead.title, detail: "", sourceIDs: lead.sourceIDs) }.font(.caption)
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
            if LocalBriefing.offlineDay(day, in: model.state).recordCount == 0 {
                day = preferredInitialDay()
            }
        }
    }
}
