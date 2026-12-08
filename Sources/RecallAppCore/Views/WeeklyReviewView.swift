import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RecallKit

private struct WeeklyListSection: Identifiable {
    let id: String
    let title: String
    let groups: [ReviewVersionGroup]
    let showsTitle: Bool
}

/// Lives inside the workspace's single clipped scroll area; no floating title/overlay.
struct WeeklyReviewView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var template = ReviewTemplate(kind: .personal)
    @State private var periodKind: ReviewPeriodKind = .recentSeven
    @AppStorage("recall.review.moreRanges") private var showsMoreRanges = false
    @State private var rangeNow = Date.now
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -6, to: .now) ?? .now
    @State private var customEnd = Date.now
    @State private var scope = ReviewScope()
    @State private var selectedID: UUID?
    @State private var hasInitializedSelection = false
    @State private var historyCount = 8
    @Binding var showsComposer: Bool
    var activationRevision: UInt64 = 0
    var dataRevision: UInt64 = 0
    @State private var showsTemplates = false
    @State private var showsSchedules = false
    @State private var editing: WeeklyReport?
    @State private var exporting: WeeklyReport?
    @State private var sourceItem: ReviewItem?
    @State private var deleting: WeeklyReport?
    @State private var materials: WeeklyReport?
    @State private var lastSelectedVersionKey: String?
    /// The composer's choice when today has records but no daily review.
    @State private var excludesToday = false
    var scrollToReport: () -> Void = {}

    private var selectedPeriod: ReviewPeriod {
        if periodKind != .custom { return .make(periodKind, at: rangeNow) }
        let c = Calendar.current
        let end = min(rangeNow, c.date(byAdding: .day, value: 1, to: c.startOfDay(for: customEnd)) ?? customEnd)
        return ReviewPeriod(start: c.startOfDay(for: customStart), end: end)
    }
    /// Optionally stops at the start of today, so an unfinished day does not leave a gap.
    private var period: ReviewPeriod {
        let selected = selectedPeriod
        guard excludesToday, let trimmed = PeriodReviewFromDaily.excludingToday(selected, now: rangeNow) else { return selected }
        return trimmed
    }
    private func resolvedReport(in listSnapshot: ReviewPresentationCache.WeeklyListSnapshot) -> WeeklyReport? {
        if hasInitializedSelection {
            guard let id = selectedID else { return nil }
            return listSnapshot.byID[id]
        }
        if let openID = model.weeklyReportToOpen, let report = listSnapshot.byID[openID] {
            return report
        }
        return listSnapshot.defaultReportID.flatMap { listSnapshot.byID[$0] }
    }
    private var allTemplates: [ReviewTemplate] { ReviewTemplate.builtIns + model.state.reviewTemplates }
    private func weeklyTaskMatches(_ task: RecallTaskStatus, versionKey: String, periodLabel: String) -> Bool {
        if let key = task.weeklyVersionKey { return key == versionKey }
        return task.target == periodLabel
    }
    private func visibleWeeklyTask(for currentReport: WeeklyReport?, in groups: [ReviewVersionGroup]) -> RecallTaskStatus? {
        let candidates = model.tasks.filter {
            $0.kind == "周期回顾" && ($0.isRunning || $0.state == .failed || $0.state == .partial)
        }
        guard !candidates.isEmpty else { return nil }
        if let currentReport {
            if let direct = candidates.first(where: { weeklyTaskMatches($0, versionKey: currentReport.versionKey, periodLabel: currentReport.period.label) }) {
                return direct
            }
            // Only show an unrelated task here when it is creating a brand-new review not yet in the sidebar.
            let knownKeys = Set(groups.map(\.id))
            let knownLabels = Set(groups.map(\.latest.period.label))
            return candidates.first { task in
                if let key = task.weeklyVersionKey { return !knownKeys.contains(key) }
                return !knownLabels.contains(task.target)
            }
        }
        return candidates.first
    }
    var body: some View {
        let _ = dataRevision
        let listSnapshot = model.weeklyReviewsListSnapshot()
        let groups = listSnapshot.groups
        let currentReport = resolvedReport(in: listSnapshot)
        let runningWeeklyTask = model.tasks.first(where: { $0.kind == "周期回顾" && $0.isRunning })
        let displayedTask = visibleWeeklyTask(for: currentReport, in: groups)
        let sections = weeklyListSections(groups)
        let orderedGroups = sections.flatMap(\.groups)
        let selectedGroupIndex = currentReport.flatMap { report in
            orderedGroups.firstIndex { $0.versions.contains { $0.id == report.id } }
        }
        let visibleLimit = max(historyCount, (selectedGroupIndex ?? -1) + 1)
        let listSections = visibleWeeklySections(sections, limit: visibleLimit)
        HStack(alignment: .top, spacing: 18) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(RecallLocalization.both("已保存 \(groups.count) 份", "\(groups.count) saved"))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Button(RecallLocalization.both("写一份回顾", "Create a review")) { showsComposer = true }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .fixedSize()
                        }
                        if !model.queuedWeeklyReviews.isEmpty {
                            Button(RecallLocalization.both("清空排队（\(model.queuedWeeklyReviews.count)）", "Clear queue (\(model.queuedWeeklyReviews.count))")) {
                                model.clearQueuedWeeklyReviews()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.accent)
                        }
                    }.padding(.bottom, 4)
                    ForEach(listSections) { section in
                        if section.showsTitle {
                            Text(section.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.secondary)
                                .padding(.top, 6)
                        }
                        ForEach(section.groups) { group in
                            let item = group.latest
                            let meta = listSnapshot.rowMeta[item.id]
                            let selected = currentReport.map { listSnapshot.groupByReportID[$0.id]?.id == group.id } ?? false
                            let isGroupRunning = runningWeeklyTask.map { weeklyTaskMatches($0, versionKey: group.id, periodLabel: item.period.label) } ?? false
                            let isGroupQueued = !isGroupRunning && model.weeklyQueuePosition(for: group.id) != nil
                            RecallListChoice(
                                title: meta?.title ?? item.period.compactLabel,
                                detail: meta?.detail ?? item.displayName,
                                selected: selected,
                                warning: meta?.warning,
                                isRunning: isGroupRunning,
                                isQueued: isGroupQueued
                            ) {
                                if !hasInitializedSelection { hasInitializedSelection = true }
                                selectedID = item.id
                            }
                        }
                    }
                    if orderedGroups.count > visibleLimit {
                        Button(RecallLocalization.text("更早的回顾")) { historyCount = visibleLimit + 20 }
                    }
                    utilityActions.padding(.top, 4)
                }
            }
            .frame(width: 236)
            .clipped()
            .background(RecallThinScrollerConfigurator())
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let task = displayedTask {
                        RecallTaskStatusView(task: task, cancel: model.cancelWeeklyReview, compact: true,
                                             showDetails: { model.showsTaskHistory = true })
                    }
                    if let message = model.weeklyReviewMessage, !message.isEmpty {
                        HStack(spacing: 10) {
                            Text(message).font(.caption).foregroundStyle(RecallPalette.secondary)
                            if model.pendingPeriodReview != nil {
                                Button(RecallLocalization.both("不再自动生成", "Don't generate afterwards")) { model.cancelPendingPeriodReview() }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent)
                            }
                        }
                    }
                    if let currentReport {
                        let detail = model.weeklyReportDetailSnapshot(for: currentReport)
                        let runningOtherGroup: ReviewVersionGroup? = runningWeeklyTask.flatMap { task in
                            guard !weeklyTaskMatches(task, versionKey: currentReport.versionKey, periodLabel: currentReport.period.label) else { return nil }
                            return groups.first { weeklyTaskMatches(task, versionKey: $0.id, periodLabel: $0.latest.period.label) }
                        }
                        reportBody(
                            currentReport,
                            detail: detail,
                            group: listSnapshot.groupByReportID[currentReport.id],
                            runningOtherGroup: runningOtherGroup
                        )
                    } else if !model.isGeneratingWeeklyReview {
                        if model.state.weeklyReports.isEmpty { emptyState }
                        else {
                            VStack(alignment: .leading, spacing: 12) {
                                Image(systemName: "doc.text").font(.title).foregroundStyle(RecallPalette.accent)
                                Text(RecallLocalization.both("从左侧选择一份回顾", "Choose a review on the left")).font(.headline)
                            }.padding(32).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
                        }
                    }
                }.padding(.bottom, 24)
            }
            .clipped()
            .background(RecallThinScrollerConfigurator())
            .id(currentReport?.id)
        }
        .sheet(isPresented: $showsComposer) {
            let range = period
            let preview = model.reviewIndex.preview(in: range, kind: template.kind, scope: scope)
            VStack(alignment: .leading, spacing: 20) {
                HStack { Text(RecallLocalization.text("新建周期回顾")).font(.title2.weight(.semibold)); Spacer(); Button(RecallLocalization.text("取消")) { showsComposer = false } }
                Text(RecallLocalization.text("选择用途和日期，回顾这一段时间的记录。")).foregroundStyle(RecallPalette.secondary)
                composer(range: range, preview: preview)
            }.padding(24).frame(width: 660)
        }
        .onAppear {
            syncSelectionOnActivate(in: listSnapshot)
        }
        .onChange(of: activationRevision) { _, _ in
            syncSelectionOnActivate(in: model.weeklyReviewsListSnapshot())
        }
        .onChange(of: showsComposer) { _, isShowing in
            if isShowing {
                rangeNow = .now
                excludesToday = false
            }
        }
        .onChange(of: model.reviewTopicToOpen) { _, id in
            if let id { openTopicReview(id) }
        }
        .onChange(of: selectedID) { _, id in
            if model.weeklyReportToOpen != id { model.weeklyReportToOpen = id }
            if let id, let report = model.weeklyReviewsListSnapshot().byID[id] {
                lastSelectedVersionKey = report.versionKey
            }
        }
        .onChange(of: model.state.weeklyReports.map(\.id)) { _, ids in
            guard let selectedID, !ids.contains(selectedID) else { return }
            // Deleting one version keeps the review open on its newest remaining version.
            let key = lastSelectedVersionKey
            let nextID = key.flatMap { key in model.weeklyReviewsListSnapshot().groups.first { $0.id == key }?.latest.id }
            if !hasInitializedSelection { hasInitializedSelection = true }
            self.selectedID = nextID
        }
        .onChange(of: customStart) { _, start in if customEnd < start { customEnd = start } }
        .onChange(of: model.memoryWorkspace?.revision) { _, _ in if showsComposer { rangeNow = .now } }
        .onChange(of: model.weeklyReportToOpen) { _, id in
            if !hasInitializedSelection { hasInitializedSelection = true }
            if selectedID != id { selectedID = id }
            if id != nil {
                if showsComposer { showsComposer = false }
                DispatchQueue.main.async { scrollToReport() }
            }
        }
        .sheet(isPresented: $showsTemplates) { ReviewTemplateSheet(template: template) { saved in template = saved }.environmentObject(model) }
        .sheet(isPresented: $showsSchedules) { ReviewSchedulesSheet(template: template, scope: scope).environmentObject(model) }
        .sheet(item: $materials) { ReviewMaterialsSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $editing) { ReviewEditSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $exporting) { ReviewExportSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $sourceItem) { ReviewSourcesSheet(item: $0, reportID: currentReport?.id).environmentObject(model) }
        .alert("删除这份回顾？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
            Button(RecallLocalization.text("取消"), role: .cancel) { deleting = nil }
            Button(RecallLocalization.text("删除回顾"), role: .destructive) {
                let id = target.id
                deleting = nil
                Task { await model.deleteWeeklyReport(id) }
            }
        } message: { _ in Text(RecallLocalization.text("原始记录会保留。这份回顾会进入最近删除，七天内可以恢复。")) }
    }

    private func weeklyListSections(_ groups: [ReviewVersionGroup], now: Date = .now) -> [WeeklyListSection] {
        let themes = groups.filter { $0.latest.template.kind != .personal }.sorted(by: newerWeeklyGroup)
        let personal = groups.filter { $0.latest.template.kind == .personal }
        var buckets: [[ReviewVersionGroup]] = [[], [], []]
        for group in personal {
            buckets[weeklyTimeBucket(group.latest.period, now: now)].append(group)
        }
        let titles = [
            RecallLocalization.both("本周", "This week"),
            RecallLocalization.both("上周", "Last week"),
            RecallLocalization.both("更早", "Earlier")
        ]
        let ids = ["this-week", "last-week", "earlier"]
        var sections: [WeeklyListSection] = []
        for index in 0..<3 {
            let items = buckets[index].sorted(by: newerWeeklyGroup)
            if !items.isEmpty {
                sections.append(WeeklyListSection(id: ids[index], title: titles[index], groups: items, showsTitle: false))
            }
        }
        if !themes.isEmpty {
            sections.append(WeeklyListSection(
                id: "themes",
                title: RecallLocalization.both("主题回顾", "Themed reviews"),
                groups: themes,
                showsTitle: false
            ))
        }
        let showTitles = sections.count > 1
        return sections.map { WeeklyListSection(id: $0.id, title: $0.title, groups: $0.groups, showsTitle: showTitles) }
    }

    private func newerWeeklyGroup(_ lhs: ReviewVersionGroup, _ rhs: ReviewVersionGroup) -> Bool {
        if lhs.latest.period.end != rhs.latest.period.end { return lhs.latest.period.end > rhs.latest.period.end }
        return lhs.latest.createdAt > rhs.latest.createdAt
    }

    private func weeklyTimeBucket(_ period: ReviewPeriod, now: Date) -> Int {
        let calendar = period.calendar
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now) else { return 2 }
        if period.end > thisWeek.start && period.start < thisWeek.end { return 0 }
        let lastStart = calendar.date(byAdding: .day, value: -7, to: thisWeek.start) ?? thisWeek.start
        if period.end > lastStart && period.start < thisWeek.start { return 1 }
        return 2
    }

    private func visibleWeeklySections(_ sections: [WeeklyListSection], limit: Int) -> [WeeklyListSection] {
        var remaining = max(limit, 0)
        var visible: [WeeklyListSection] = []
        for section in sections {
            if remaining <= 0 { break }
            let groups = Array(section.groups.prefix(remaining))
            remaining -= groups.count
            visible.append(WeeklyListSection(id: section.id, title: section.title, groups: groups, showsTitle: section.showsTitle))
        }
        return visible
    }

    private func syncSelectionOnActivate(in listSnapshot: ReviewPresentationCache.WeeklyListSnapshot) {
        if excludesToday { excludesToday = false }
        if scope != ReviewScope() { scope = ReviewScope() }
        if showsComposer && model.reviewTopicToOpen == nil { showsComposer = false }
        if let id = model.reviewTopicToOpen {
            openTopicReview(id)
            return
        }
        if let id = model.weeklyReportToOpen, listSnapshot.byID[id] != nil {
            if !hasInitializedSelection { hasInitializedSelection = true }
            if selectedID != id { selectedID = id }
            if let report = listSnapshot.byID[id], lastSelectedVersionKey != report.versionKey {
                lastSelectedVersionKey = report.versionKey
            }
        } else if !hasInitializedSelection || (selectedID != nil && listSnapshot.byID[selectedID!] == nil) {
            let fallback = listSnapshot.defaultReportID
            hasInitializedSelection = true
            if selectedID != fallback { selectedID = fallback }
            if model.weeklyReportToOpen != fallback { model.weeklyReportToOpen = fallback }
            if let fallback, let report = listSnapshot.byID[fallback] {
                lastSelectedVersionKey = report.versionKey
            }
        }
    }

    private func openTopicReview(_ id: String) {
        rangeNow = .now
        scope = ReviewScope(topicIDs: [id])
        // Opening a topic means reviewing all of it. Historical labels must not silently select
        // a work/learning template; the user can choose a narrower output purpose explicitly.
        template = ReviewTemplate(kind: .personal)
        showsComposer = true
        // Consume navigation intent: revisiting the ordinary tab must not inherit it.
        model.reviewTopicToOpen = nil
    }
    private var introduction: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) { introductionText; Spacer(); utilityActions }
            VStack(alignment: .leading, spacing: 16) { introductionText; utilityActions }
        }
    }
    private var introductionText: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(RecallLocalization.text("把一段时间，整理成一份回顾。")).font(.title2.weight(.semibold))
            Text(RecallLocalization.text("按周、按月或选择日期，找回值得记住的变化。"))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var utilityActions: some View {
        Menu {
            Button(RecallLocalization.text("调整输出格式")) { showsTemplates = true }
            Button(RecallLocalization.text("定时生成")) { showsSchedules = true }
        } label: { Label(RecallLocalization.both("回顾选项", "Review options"), systemImage: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
    }
    private func composer(range: ReviewPeriod, preview: ReviewRangePreview) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 20) {
                    templateControl.frame(width: 220)
                    rangeControl.frame(width: 200)
                    Spacer(minLength: 20)
                    generateButton(range: range, eligibleTopicCount: preview.eligibleTopicCount)
                }
                VStack(alignment: .leading, spacing: 18) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) { templateControl; rangeControl }
                        VStack(alignment: .leading, spacing: 16) { templateControl; rangeControl }
                    }
                    HStack {
                        Spacer(minLength: 0)
                        generateButton(range: range, eligibleTopicCount: preview.eligibleTopicCount)
                    }
                }
            }
            if periodKind == .custom {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { customStartControl; customEndControl; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 14) { customStartControl; customEndControl }
                }
            }
            if scope.useSelectedTopics {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Label(RecallLocalization.text("回顾这件事：") + (model.reviewIndex.topics.first { scope.topicIDs.contains($0.id) }?.title ?? "指定事项"), systemImage: "text.book.closed")
                        .font(.callout).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(RecallLocalization.text("回顾全部内容")) { scope = ReviewScope(); model.reviewTopicToOpen = nil }.fixedSize()
                }
            }
            if range.isValid { coverageNotice(range: range) }
            // Only explain a blocked action; ordinary generation has no diagnostic/configuration panel.
            if !range.isValid {
                Text(RecallLocalization.text("请选择不超过 31 天的有效日期范围。"))
                    .font(.caption).foregroundStyle(RecallPalette.warning)
            } else if !model.isBuildingMatters && preview.eligibleTopicCount == 0 {
                Text(RecallLocalization.both("这段时间暂无可回顾的内容，可以换个日期。", "No review content is available in this range. Try different dates."))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
        }.padding(22).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
    }

    private var templateControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(RecallLocalization.text("回顾模板")).font(.caption).foregroundStyle(RecallPalette.secondary)
            Menu {
                ForEach(allTemplates) { option in
                    Button { template = option } label: {
                        if template.id == option.id { Label(option.name, systemImage: "checkmark") }
                        else { Text(option.name) }
                    }
                }
            } label: { selectionLabel(template.name, symbol: template.kind.symbol) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .accessibilityLabel("回顾模板").accessibilityValue(template.name)
                .help(template.name)
        }
    }
    private var rangeControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(RecallLocalization.text("时间范围")).font(.caption).foregroundStyle(RecallPalette.secondary)
            Menu {
                ForEach(showsMoreRanges || !periodKind.isStable ? ReviewPeriodKind.allCases : ReviewPeriodKind.stableCases) { option in
                    Button { periodKind = option; rangeNow = .now } label: {
                        if periodKind == option { Label(option.title, systemImage: "checkmark") }
                        else { Text(RecallLocalization.text(option.title) + (option.isStable ? "" : RecallLocalization.both("（实验）", " (experimental)"))) }
                    }
                }
                Divider()
                Toggle(RecallLocalization.both("显示按月与自选日期（实验）", "Show monthly and custom ranges (experimental)"), isOn: $showsMoreRanges)
            } label: { selectionLabel(periodKind.title, symbol: "calendar") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .accessibilityLabel("时间范围").accessibilityValue(periodKind.title)
        }
    }
    private func selectionLabel(_ text: String, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(RecallPalette.secondary)
            Text(text).font(.system(size: 15, weight: .medium)).lineLimit(1)
            Spacer(minLength: 10)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(RecallPalette.secondary)
        }
        .foregroundStyle(RecallPalette.text).padding(.horizontal, 13)
        .frame(minWidth: 160, maxWidth: .infinity, minHeight: 44)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(RecallPalette.border, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    private var customStartControl: some View {
        CalendarDateField(title: "开始日期", date: $customStart)
    }
    private var customEndControl: some View {
        CalendarDateField(title: "结束日期", date: $customEnd, earliest: customStart)
    }
    /// Daily-review coverage before generation: which days are missing, and how today is handled.
    @ViewBuilder private func coverageNotice(range: ReviewPeriod) -> some View {
        let full = PeriodReviewFromDaily.gaps(in: model.state, period: selectedPeriod, now: rangeNow)
        let gaps = PeriodReviewFromDaily.gaps(in: model.state, period: range, now: rangeNow)
        if full.todayNeedsUpdate || gaps.hasActionableGaps {
            VStack(alignment: .leading, spacing: 8) {
                Label(gaps.headline, systemImage: "calendar.badge.exclamationmark").font(.callout)
                if full.todayNeedsUpdate {
                    Toggle(RecallLocalization.both(
                        full.todayStale ? "今天有新记录尚未纳入回顾，只回顾到昨天" : "今天的记录还在进行中，只回顾到昨天",
                        "Today is still in progress; stop at yesterday"
                    ), isOn: $excludesToday)
                        .toggleStyle(.checkbox).font(.callout)
                }
                if !gaps.allMissingDays.isEmpty {
                    Text(RecallLocalization.both(
                        gaps.missingRecordedDays.isEmpty && gaps.todayStale
                            ? "周期回顾基于每日回顾生成。可以先将今天的新记录更新到今日回顾后自动生成，也可以直接用已有回顾。"
                            : "周期回顾基于每日回顾生成。可以先补生成缺失的天，完成后自动生成；也可以只用已有的 \(gaps.reviewedDayCount) 天。",
                        "Period reviews are built from daily reviews. Fill the missing days first and the review follows automatically, or use the \(gaps.reviewedDayCount) existing days."
                    ))
                        .font(.caption).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RecallPalette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }
    private func generateButton(range: ReviewPeriod, eligibleTopicCount: Int) -> some View {
        let currentGaps = range.isValid ? PeriodReviewFromDaily.gaps(in: model.state, period: range, now: rangeNow) : nil
        let missing = currentGaps?.allMissingDays ?? []
        let reviewed = currentGaps?.reviewedDayCount ?? 0
        let onlyTodayStale = (currentGaps?.missingRecordedDays.isEmpty == true) && (currentGaps?.todayStale == true)
        return HStack(spacing: 10) {
            if !missing.isEmpty && reviewed > 0 {
                Button(RecallLocalization.both(
                    onlyTodayStale ? "直接用已有回顾" : "只用已有的 \(reviewed) 天",
                    onlyTodayStale ? "Use existing reviews" : "Use \(reviewed) existing days"
                )) {
                    model.generateWeeklyReview(period: range, template: template, scope: scope)
                    showsComposer = false
                }.controlSize(.large).fixedSize()
                    .disabled(model.isBuildingMatters || eligibleTopicCount == 0)
            }
            primaryGenerateButton(range: range, eligibleTopicCount: eligibleTopicCount, missing: missing, onlyTodayStale: onlyTodayStale)
        }
    }
    private func primaryGenerateButton(range: ReviewPeriod, eligibleTopicCount: Int, missing: [Date], onlyTodayStale: Bool = false) -> some View {
        let canQueueDirectly = missing.isEmpty
        let busyWithOther = model.isGeneratingWeeklyReview || model.isGeneratingDailySummary || model.generatingTopicID != nil
        return Button {
            let now = Date.now
            let effectiveRange: ReviewPeriod
            if !excludesToday, range.end > range.calendar.startOfDay(for: now), range.end < now {
                let candidate = ReviewPeriod(start: range.start, end: now, timeZoneIdentifier: range.timeZoneIdentifier)
                effectiveRange = candidate.isValid ? candidate : range
            } else {
                effectiveRange = range
            }
            let liveMissing = effectiveRange.isValid ? PeriodReviewFromDaily.gaps(in: model.state, period: effectiveRange, now: now).allMissingDays : missing
            if liveMissing.isEmpty { model.generateWeeklyReview(period: effectiveRange, template: template, scope: scope) }
            else { model.backfillThenGenerateWeeklyReview(days: liveMissing, period: effectiveRange, template: template, scope: scope) }
            showsComposer = false
        } label: {
            let title: String
            if missing.isEmpty {
                title = RecallLocalization.text(busyWithOther ? "加入生成队列" : "生成回顾")
            } else if onlyTodayStale {
                title = RecallLocalization.both("更新今天后生成", "Update today, then generate")
            } else {
                title = RecallLocalization.both("补生成 \(missing.count) 天后生成", "Fill \(missing.count) days, then generate")
            }
            return Label(title, systemImage: "sparkles")
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 8).frame(minHeight: 30)
        }
            .buttonStyle(.borderedProminent).controlSize(.large).frame(minHeight: 44).fixedSize()
            .disabled((!canQueueDirectly && model.isGeneratingWeeklyReview) || model.isBuildingMatters || !range.isValid
                      || (missing.isEmpty && eligibleTopicCount == 0) || (!canQueueDirectly && model.pendingPeriodReview != nil)
                      || (!missing.isEmpty && !model.state.privacy.cloudUseEnabled))
    }
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "book.closed").font(.system(size: 30, weight: .light)).foregroundStyle(RecallPalette.accent)
            Text(RecallLocalization.text("你的第一份回顾，从这里开始")).font(.title3.weight(.semibold))
            Text(RecallLocalization.text("选一个用途和时间范围，Recall 会回看本人事项与保存的内容。记录线索会单独标明，不会被写成你完成的工作、形成的偏好或已经学会的技能。"))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(32).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
    }

    private func reportBody(
        _ report: WeeklyReport,
        detail: ReviewPresentationCache.WeeklyDetailSnapshot,
        group: ReviewVersionGroup?,
        runningOtherGroup: ReviewVersionGroup? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            reportHeading(report, detail: detail, group: group)
            let isCurrentRunning = model.runningWeeklyVersionKey == report.versionKey
            let queuePosition = model.weeklyQueuePosition(for: report.versionKey)
            let anotherTaskRunning = (model.isGeneratingWeeklyReview && !isCurrentRunning)
                || model.isGeneratingDailySummary || model.generatingTopicID != nil
            if report.isReadable, (report.dailySynthesisVersion ?? 0) < PeriodReviewFromDaily.synthesisVersion {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RecallLocalization.both("这份回顾由旧版规则生成，可重新生成，按完整每日回顾整理。", "This review used earlier rules. Regenerate it from the complete daily reviews."))
                        .font(.callout).foregroundStyle(RecallPalette.secondary)
                    if let queuePosition {
                        HStack(spacing: 10) {
                            Text(RecallLocalization.both("已加入生成队列（第 \(queuePosition) 位）", "Queued (#\(queuePosition))"))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                            Button(RecallLocalization.both("取消排队", "Remove from queue")) {
                                model.cancelQueuedWeeklyReview(versionKey: report.versionKey)
                            }.buttonStyle(.bordered).controlSize(.small)
                        }
                    } else {
                        Button(RecallLocalization.text(isCurrentRunning ? "正在生成…" : (anotherTaskRunning ? "加入生成队列" : "重新生成（保留原版本）"))) { regenerate(report) }
                            .buttonStyle(.bordered).disabled(isCurrentRunning)
                    }
                }
            }
            if report.isReadable, let notice = report.modelCoverage?.notice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if !report.isReadable {
                VStack(alignment: .leading, spacing: 12) {
                    Label(RecallLocalization.text("部分来源已删除或更正，这份回顾需要更新。"), systemImage: "exclamationmark.circle")
                    Text(RecallLocalization.text("失效内容已隐藏，避免重新显示你删除或更正的信息。")).font(.caption)
                    let waitingForDaily = detail.gaps.reviewedDayCount == 0
                    if waitingForDaily {
                        Text(RecallLocalization.text("这段时间还没有每日回顾。周期回顾基于每日回顾生成，请先点上方“补生成这几天”。")).font(.caption)
                    }
                    if let queuePosition {
                        HStack(spacing: 12) {
                            Label(
                                RecallLocalization.both("已加入生成队列（第 \(queuePosition) 位），前一份完成后自动开始。", "Queued (#\(queuePosition)). Starts automatically when the current review finishes."),
                                systemImage: "clock"
                            )
                            .font(.callout)
                            .foregroundStyle(RecallPalette.text)
                            Button(RecallLocalization.both("取消排队", "Remove from queue")) {
                                model.cancelQueuedWeeklyReview(versionKey: report.versionKey)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Button(RecallLocalization.text(isCurrentRunning ? "正在生成…" : (anotherTaskRunning ? "加入生成队列" : "重新生成（保留原版本）"))) {
                            regenerate(report)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isCurrentRunning || waitingForDaily)
                    }
                    if let runningOtherGroup {
                        HStack(spacing: 8) {
                            Text(RecallLocalization.both(
                                "另一份回顾（\(runningOtherGroup.latest.period.label)）正在生成。",
                                "Another review (\(runningOtherGroup.latest.period.label)) is generating."
                            ))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            Button(RecallLocalization.both("查看进度", "View progress")) {
                                if !hasInitializedSelection { hasInitializedSelection = true }
                                selectedID = runningOtherGroup.latest.id
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(RecallPalette.warning).background(RecallPalette.warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            } else if let edited = report.editedMarkdown {
                MarkdownDocumentView(markdown: edited).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .font(.system(size: 15)).lineSpacing(7)
                DisclosureGroup(RecallLocalization.text("查看自动整理的小结")) { reportSections(report, detail: detail).padding(.top, 18) }
            } else if detail.hasNoBody {
                emptyBodyCard(report, detail: detail)
            } else {
                if !detail.readingOverview.isEmpty {
                    overviewCard(detail.readingOverview)
                }
                reportSections(report, detail: detail)
            }
            if report.isReadable && !detail.hasNoBody {
                SummaryFeedbackFooter(reportID: report.id) { .period(report) }
            }
            Text("创建于 \(report.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(RecallPalette.secondary)
        }.padding(28).reviewSurface()
    }
    /// Shown instead of an empty body: why nothing was written and what to do next.
    private func emptyBodyCard(_ report: WeeklyReport, detail: ReviewPresentationCache.WeeklyDetailSnapshot) -> some View {
        let gaps = detail.gaps
        let related = detail.supplementaryCount
        let missing = gaps.allMissingDays
        return VStack(alignment: .leading, spacing: 12) {
            Label(RecallLocalization.both("这段时间没有形成「\(report.template.name)」的正文", "No “\(report.template.name)” content for this period"),
                  systemImage: "doc.text.magnifyingglass").font(.headline)
            Text(emptyBodyReason(report, gaps: gaps, related: related))
                .font(.callout).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { emptyBodyActions(report, related: related, missing: missing) }
                VStack(alignment: .leading, spacing: 10) { emptyBodyActions(report, related: related, missing: missing) }
            }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.selected.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
    private func emptyBodyReason(_ report: WeeklyReport, gaps: PeriodReviewFromDaily.DayGaps, related: Int) -> String {
        var parts = [RecallLocalization.both("本期 \(gaps.reviewedDayCount)/\(max(gaps.spanDayCount, 1)) 天有每日回顾。", "\(gaps.reviewedDayCount) of \(max(gaps.spanDayCount, 1)) days have daily reviews.")]
        if related > 0 {
            parts.append(RecallLocalization.both("其中 \(related) 条记录不属于「\(report.template.name)」，没有写入正文。", "\(related) records don't belong to “\(report.template.name)” and were left out of the body."))
        }
        if !gaps.allMissingDays.isEmpty {
            parts.append(RecallLocalization.both("还有 \(gaps.allMissingDays.count) 天有记录但没有每日回顾。", "\(gaps.allMissingDays.count) more days have records but no daily review."))
        }
        return parts.joined()
    }
    @ViewBuilder private func emptyBodyActions(_ report: WeeklyReport, related: Int, missing: [Date]) -> some View {
        if related > 0 {
            Button(RecallLocalization.both("查看 \(related) 条相关记录", "View \(related) related records")) { materials = report }
        }
        if !missing.isEmpty {
            Button(RecallLocalization.both("补生成 \(missing.count) 天并重新生成", "Fill \(missing.count) days and regenerate")) {
                model.backfillThenGenerateWeeklyReview(days: missing, period: report.period, template: report.template, scope: report.scope)
            }.disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.pendingPeriodReview != nil)
        }
        if report.template.kind != .personal {
            Button(RecallLocalization.both("改用「我的一周」生成", "Use “My week” instead")) {
                model.generateWeeklyReview(period: report.period, template: ReviewTemplate(kind: .personal), scope: report.scope)
            }.disabled(model.isGeneratingWeeklyReview || model.isGeneratingDailySummary)
        }
    }
    private func reportHeading(
        _ report: WeeklyReport,
        detail: ReviewPresentationCache.WeeklyDetailSnapshot,
        group: ReviewVersionGroup?
    ) -> some View {
        let refreshed = detail.refreshedPeriod
        let gaps = detail.gaps
        let metaLine: String = {
            guard report.isReadable else { return detail.periodLabel }
            if detail.hasNoBody {
                let extra = detail.supplementaryCount == 0 ? "" : RecallLocalization.both(" · \(detail.supplementaryCount) 条相关记录", " · \(detail.supplementaryCount) related records")
                return detail.periodLabel + " · " + RecallLocalization.both("暂无正文", "No body") + extra
            }
            let editedSuffix = report.editedMarkdown == nil ? "" : RecallLocalization.both(" · 已编辑", " · Edited")
            let primaryCount = detail.readingRows.count - detail.collapsedReferenceRows.count
            let countPart: String
            if !detail.collapsedReferenceRows.isEmpty && primaryCount > 0 {
                countPart = RecallLocalization.both(
                    "\(primaryCount) 项主线 · \(detail.collapsedReferenceRows.count) 条资料记录 · 涵盖 \(detail.coveredDayCount) 个记录日",
                    "\(primaryCount) highlights · \(detail.collapsedReferenceRows.count) source notes · \(detail.coveredDayCount) recorded days"
                )
            } else {
                countPart = RecallLocalization.both(
                    "\(detail.readingRows.count) 项内容 · 涵盖 \(detail.coveredDayCount) 个记录日",
                    "\(detail.readingRows.count) items · \(detail.coveredDayCount) recorded days"
                )
            }
            return detail.periodLabel + " · " + countPart + editedSuffix
        }()
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    reportTitle(detail.displayName, symbol: report.template.kind.symbol)
                    Spacer(minLength: 12)
                    reportActions(report, detail: detail, group: group)
                }
                VStack(alignment: .leading, spacing: 8) {
                    reportTitle(detail.displayName, symbol: report.template.kind.symbol)
                    reportActions(report, detail: detail, group: group)
                }
            }
            Text(metaLine)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let glanceSentence = detail.glanceSentence {
                DisclosureGroup {
                    Text(glanceSentence)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                } label: {
                    Text(RecallLocalization.both("记录条数与来源", "Record counts and sources"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                .font(.caption)
            }
            if gaps.hasActionableGaps && !detail.hasNoBody {
                HStack(spacing: 12) {
                    Text(gaps.headline)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let buttonTitle = gaps.missingRecordedDays.isEmpty && gaps.todayNeedsUpdate
                        ? RecallLocalization.both("补上今天并重新生成", "Include today and regenerate")
                        : RecallLocalization.both("补生成 \(gaps.allMissingDays.count) 天并重新生成", "Fill \(gaps.allMissingDays.count) days and regenerate")
                    Button(buttonTitle) {
                        model.backfillThenGenerateWeeklyReview(days: gaps.allMissingDays, period: refreshed, template: report.template, scope: report.scope)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.pendingPeriodReview != nil || !model.state.privacy.cloudUseEnabled)
                }
                .padding(.top, 2)
            }
        }
    }
    private func reportActions(
        _ report: WeeklyReport,
        detail: ReviewPresentationCache.WeeklyDetailSnapshot,
        group: ReviewVersionGroup?
    ) -> some View {
        HStack(spacing: 8) {
            if !detail.hasNoBody {
                Button { editing = report } label: { Label(RecallLocalization.text("编辑"), systemImage: "pencil") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!report.isReadable)
                Button { exporting = report } label: { Label(RecallLocalization.text("复制与导出"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!report.isReadable)
            }
            if let group, group.versions.count > 1 {
                Menu {
                    ForEach(group.versions) { version in
                        Button {
                            if !hasInitializedSelection { hasInitializedSelection = true }
                            selectedID = version.id
                        } label: {
                            let title = RecallLocalization.both("第 \(group.number(of: version.id) ?? 1) 版", "Version \(group.number(of: version.id) ?? 1)")
                                + " · " + version.period.end.formatted(date: .abbreviated, time: .shortened)
                                + (version.id == group.latest.id ? RecallLocalization.both("（最新）", " (latest)") : "")
                            if version.id == report.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                } label: {
                    Label(RecallLocalization.both("第 \(group.number(of: report.id) ?? 1)/\(group.versions.count) 版", "v\(group.number(of: report.id) ?? 1)/\(group.versions.count)"),
                          systemImage: "clock.arrow.circlepath")
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
            }
            Menu {
                Button(RecallLocalization.both("查看来源与相关记录", "View sources and related records")) { materials = report }.disabled(!report.isReadable)
                if report.isReadable {
                    Divider()
                    if let pos = model.weeklyQueuePosition(for: report.versionKey) {
                        Button(RecallLocalization.both("取消排队（第 \(pos) 位）", "Remove from queue (#\(pos))")) {
                            model.cancelQueuedWeeklyReview(versionKey: report.versionKey)
                        }
                    } else {
                        let isCurrentRunning = model.runningWeeklyVersionKey == report.versionKey
                        let anotherRunning = (model.isGeneratingWeeklyReview && !isCurrentRunning) || model.isGeneratingDailySummary || model.generatingTopicID != nil
                        Button(RecallLocalization.text(anotherRunning ? "加入生成队列" : "重新生成（保留原版本）")) { regenerate(report) }
                            .disabled(isCurrentRunning)
                    }
                }
                Button(RecallLocalization.text(group.map { $0.versions.count > 1 } == true ? "删除这个版本" : "删除回顾"), role: .destructive) { deleting = report }
                    .accessibilityIdentifier("delete-period-review-" + report.id.uuidString)
            } label: {
                Label(RecallLocalization.both("更多", "More"), systemImage: "ellipsis")
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .disabled(model.deletingWeeklyReportIDs.contains(report.id))
            if model.deletingWeeklyReportIDs.contains(report.id) { ProgressView().controlSize(.small) }
        }
        .fixedSize()
    }

    private func reportTitle(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.title3.weight(.semibold))
            .lineLimit(1)
    }

    private func overviewCard(_ raw: String) -> some View {
        let reading = overviewReading(raw)
        return VStack(alignment: .leading, spacing: 8) {
            if let title = reading.title {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
            }
            if reading.points.count >= 2 {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(reading.points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("·")
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(RecallPalette.secondary)
                            Text(point)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(RecallPalette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else if !reading.body.isEmpty {
                Text(reading.body)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(RecallPalette.text)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.selected.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func overviewReading(_ raw: String) -> (title: String?, body: String, points: [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["本期重点：", "本期重点:", "Period highlights: ", "Period highlights:"]
        var title: String?
        var body = trimmed
        for prefix in prefixes where body.hasPrefix(prefix) {
            title = RecallLocalization.both("本期重点", "Period highlights")
            body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        let points = body.split { $0 == "；" || $0 == ";" }.map { chunk -> String in
            var text = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            while text.last == "。" || text.last == "." { text.removeLast() }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        return (title, body, points.count >= 2 ? points : [])
    }
    private func refreshedPeriod(for report: WeeklyReport, now: Date = .now) -> ReviewPeriod {
        let todayStart = report.period.calendar.startOfDay(for: now)
        guard report.period.end > todayStart, report.period.end < now else { return report.period }
        let candidate = ReviewPeriod(start: report.period.start, end: now, timeZoneIdentifier: report.period.timeZoneIdentifier)
        return candidate.isValid ? candidate : report.period
    }
    private func regenerate(_ report: WeeklyReport) {
        let targetPeriod = refreshedPeriod(for: report)
        let gaps = PeriodReviewFromDaily.gaps(in: model.state, period: targetPeriod)
        if !gaps.allMissingDays.isEmpty, model.state.privacy.cloudUseEnabled {
            model.backfillThenGenerateWeeklyReview(days: gaps.allMissingDays, period: targetPeriod, template: report.template, scope: report.scope)
        } else {
            model.generateWeeklyReview(period: targetPeriod, template: report.template, scope: report.scope, replacing: nil)
        }
    }
    private func reportSections(_ report: WeeklyReport, detail: ReviewPresentationCache.WeeklyDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(report.template.sections) { section in
                if let items = detail.rowsBySection[section], !items.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(report.heading(section), systemImage: section.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(sectionColor(section))
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Divider().padding(.vertical, 14)
                                }
                                reviewItem(row, report: report)
                            }
                        }
                    }
                }
            }
            if !detail.collapsedReferenceRows.isEmpty {
                CollapsedReferenceRecordsView(
                    rows: detail.collapsedReferenceRows,
                    report: report,
                    spanLabel: { itemDateSpanLabel($0, report: report) },
                    onOpenSources: { sourceItem = $0 },
                    onFeedback: { model.summaryFeedbackTarget = .period(report, item: $0) }
                )
            }
            if detail.supplementaryCount > 0 {
                Button {
                    materials = report
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .foregroundStyle(RecallPalette.secondary)
                        Text(RecallLocalization.both(
                            "另有 \(detail.supplementaryCount) 条补充资料未写入正文，点击查看来源与完整材料",
                            "\(detail.supplementaryCount) supplementary source notes kept out of the body — view sources"
                        ))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(RecallPalette.selected.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            PeriodCognitionSectionView(report: report)
        }
    }
    private func reviewItem(_ row: ReviewDigestRow, report: WeeklyReport) -> some View {
        let spanText = itemDateSpanLabel(row.item, report: report)
        let sourceCount = row.item.sourceIDs.count
        let canSetPlanReminder = row.item.section == .plans && row.action == nil && !row.item.id.hasPrefix("reference:")
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if row.isSourceOnly {
                    Text(RecallLocalization.both("资料记录", "Source note"))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RecallPalette.selected, in: Capsule())
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            if !row.summary.isEmpty {
                Text(ReviewTextHighlight.attributed(row.summary))
                    .font(.system(size: 14.5))
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action = row.action {
                VStack(alignment: .leading, spacing: 6) {
                    Text(RecallLocalization.text("已明确的后续安排"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    Text(action)
                        .font(.system(size: 14))
                        .fixedSize(horizontal: false, vertical: true)
                    Button(RecallLocalization.text("设为提醒")) {
                        model.prepareReminder(title: action, detail: row.title, sourceIDs: row.item.nextActionSourceIDs)
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(spacing: 12) {
                if let spanText {
                    Text(spanText)
                        .monospacedDigit()
                        .foregroundStyle(RecallPalette.secondary)
                }
                if sourceCount > 0 {
                    Button {
                        sourceItem = row.item
                    } label: {
                        Text(RecallLocalization.both("\(sourceCount) 条来源", "\(sourceCount) source\(sourceCount == 1 ? "" : "s")"))
                            .foregroundStyle(RecallPalette.accent)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    model.summaryFeedbackTarget = .period(report, item: row.item)
                } label: {
                    Text(RecallLocalization.both("纠偏反馈", "Feedback"))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)

                if canSetPlanReminder {
                    Button {
                        model.prepareReminder(title: row.title, detail: row.summary, sourceIDs: row.item.sourceIDs)
                    } label: {
                        Label(RecallLocalization.both("设为提醒", "Set reminder"), systemImage: "bell")
                            .foregroundStyle(RecallPalette.accent)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .font(RecallTypography.annotation)
        }
        .textSelection(.enabled)
        .padding(.leading, 2)
        .contextMenu {
            Button(RecallLocalization.text("反馈这条内容")) { model.summaryFeedbackTarget = .period(report, item: row.item) }
            Button(RecallLocalization.text("查看这条内容的来源")) { sourceItem = row.item }
        }
    }
    private func itemDateSpanLabel(_ item: ReviewItem, report: WeeklyReport) -> String? {
        let cal = report.period.calendar
        let days = Array(Set(item.excerpts.map { cal.startOfDay(for: $0.date) })).sorted()
        guard let first = days.first, let last = days.last else { return nil }
        if days.count == 1 {
            return stamp(first, report: report)
        }
        return RecallLocalization.both(
            "\(stamp(first, report: report))–\(stamp(last, report: report)) · 跨 \(days.count) 天",
            "\(stamp(first, report: report))–\(stamp(last, report: report)) · \(days.count)d"
        )
    }
    private func stamp(_ date: Date, report: WeeklyReport) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = report.period.calendar.timeZone; formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }
    private func sectionColor(_ section: ReviewSection) -> Color {
        switch section { case .progress: RecallPalette.accent; case .open: RecallPalette.warning; case .plans: RecallPalette.accent; case .notes: RecallPalette.accent }
    }
    private var history: some View {
        let listSnapshot = model.weeklyReviewsListSnapshot()
        let activeID = resolvedReport(in: listSnapshot)?.id
        return VStack(alignment: .leading, spacing: 16) {
            HStack { Text(RecallLocalization.text("已保存的回顾")).font(.headline); Spacer(); Text("\(listSnapshot.groups.count) 份").foregroundStyle(RecallPalette.secondary) }
            if model.state.weeklyReports.isEmpty {
                Text(RecallLocalization.text("生成后会保存在这里，之后可以随时回看或调整。")).font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            ForEach(Array(model.state.weeklyReports.prefix(historyCount))) { report in
                Button {
                    if !hasInitializedSelection { hasInitializedSelection = true }
                    selectedID = report.id
                    DispatchQueue.main.async { scrollToReport() }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: report.template.kind.symbol).foregroundStyle(RecallPalette.accent)
                            .frame(width: 38, height: 38).background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(report.displayName).font(.headline).foregroundStyle(RecallPalette.text)
                            Text(report.period.label).font(.caption.monospacedDigit()).foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer()
                        Text(report.isReadable ? (report.editedMarkdown == nil ? "已保存" : "已编辑") : "待更新")
                            .font(.caption).foregroundStyle(RecallPalette.secondary)
                        Image(systemName: report.id == activeID ? "checkmark.circle.fill" : "chevron.right")
                            .foregroundStyle(report.id == activeID ? RecallPalette.accent : RecallPalette.secondary)
                    }.padding(16).reviewSurface()
                }.buttonStyle(.plain)
            }
            if model.state.weeklyReports.count > historyCount { Button(RecallLocalization.text("再显示 8 份")) { historyCount += 8 } }
        }
    }
}

private extension View {
    func reviewSurface() -> some View {
        background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.text.opacity(0.075), lineWidth: 1).allowsHitTesting(false))
    }
}

private struct ReviewTemplateSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State var template: ReviewTemplate
    let selected: (ReviewTemplate) -> Void
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { Text(RecallLocalization.text("调整输出格式")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text("当前模板：\(template.kind.title)。这里仅调整栏目名称、顺序、篇幅和表达，不改变你选择的日期范围。没有依据的栏目会省略。")
                .foregroundStyle(RecallPalette.secondary)
            TextField(RecallLocalization.text("模板名称"), text: $template.name).textFieldStyle(.roundedBorder)
            HStack {
                Picker(RecallLocalization.text("篇幅"), selection: $template.length) { ForEach(ReviewLength.allCases) { Text($0.title).tag($0) } }
                Picker(RecallLocalization.text("表达"), selection: $template.tone) { ForEach(ReviewTone.allCases) { Text($0.title).tag($0) } }
            }
            Text(template.length.explanation).font(.caption).foregroundStyle(RecallPalette.secondary)
            ForEach(Array(template.sections.enumerated()), id: \.element) { index, section in
                HStack {
                    Image(systemName: section.symbol).frame(width: 22).foregroundStyle(RecallPalette.secondary)
                    TextField(template.heading(section), text: Binding(get: { template.heading(section) }, set: { template.headings[section.rawValue] = $0 }))
                        .textFieldStyle(.roundedBorder)
                    Button { template.sections.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                    Button { template.sections.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }.disabled(index == template.sections.count - 1)
                }
            }
            Toggle(RecallLocalization.both("附上认知变化与下周值得想的事（本地拼装，默认关闭）", "Append Cognitive Shifts & Worth Thinking About (local, off by default)"),
                   isOn: $template.includesCognition)
                .font(.subheadline)
            if !model.state.reviewTemplates.isEmpty {
                DisclosureGroup(RecallLocalization.text("已保存的模板")) {
                    ForEach(model.state.reviewTemplates) { value in
                        HStack {
                            Button(value.name) { template = value }
                            Spacer()
                            Button(RecallLocalization.text("删除"), role: .destructive) { Task { await model.deleteReviewTemplate(value.id) } }
                        }.padding(.vertical, 5)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(RecallPalette.danger).font(.callout) }
            HStack {
                Spacer()
                Button(RecallLocalization.text("保存为新模板")) { save(copy: true) }.disabled(!template.isValid)
                Button(RecallLocalization.text("保存并使用")) { save(copy: false) }.buttonStyle(.borderedProminent).disabled(!template.isValid)
            }
        }.padding(28).frame(width: 620)
    }
    private func save(copy: Bool) {
        var value = template
        if copy || ReviewTemplateKind.allCases.contains(where: { $0.rawValue == value.id }) { value.id = UUID().uuidString }
        value.version += 1
        Task {
            if await model.saveReviewTemplate(value) { selected(value); dismiss() }
            else { error = "未能保存模板，请重试。" }
        }
    }
}

private struct ReviewEditSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let reportID: UUID
    @State private var markdown = ""
    @State private var error: String?
    @State private var isSaving = false
    private var report: WeeklyReport? { model.state.weeklyReports.first { $0.id == reportID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(RecallLocalization.text("调整这份回顾")).font(.title2.bold())
            Text(RecallLocalization.text("可以补充遗漏、调整措辞。修改会单独保存，原始依据仍然保留。")) .foregroundStyle(RecallPalette.secondary)
            TextEditor(text: $markdown).font(.system(size: 15)).scrollContentBackground(.hidden).padding(12)
                .background(RecallPalette.surface)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.secondary.opacity(0.2)))
            if let error { Text(error).foregroundStyle(RecallPalette.danger).font(.callout) }
            HStack {
                Button(RecallLocalization.text("还原为原始整理")) { save(nil) }.disabled(report?.editedMarkdown == nil || isSaving)
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }.disabled(isSaving)
                Button(RecallLocalization.text("保存修改")) { save(markdown) }.buttonStyle(.borderedProminent)
                    .disabled(isSaving || markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || markdown.count > 60_000 || report?.isReadable != true)
            }
        }.padding(28).frame(width: 740, height: 610)
            .onAppear { markdown = report?.markdown ?? "" }.interactiveDismissDisabled(isSaving)
    }
    private func save(_ value: String?) {
        isSaving = true
        Task {
            if await model.editWeeklyReport(reportID, markdown: value) { dismiss() }
            else { error = "来源可能已变化，未能保存。请关闭后重新生成。" }
            isSaving = false
        }
    }
}

private struct ReviewExportSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let reportID: UUID
    @State private var message: String?
    private var report: WeeklyReport? { model.state.weeklyReports.first { $0.id == reportID && $0.isReadable } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("复制与导出")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("下方就是将要输出的完整内容，可以先核对再用于工作汇报或分享。")) .foregroundStyle(RecallPalette.secondary)
            ScrollView {
                MarkdownDocumentView(markdown: report?.markdown(in: model.state) ?? "来源已变化，请重新生成。").textSelection(.enabled)
                    .font(.system(size: 16)).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }.reviewSurface().clipped()
            if let message { Text(message).font(.callout).foregroundStyle(RecallPalette.secondary) }
            HStack {
                Spacer()
                Button(RecallLocalization.text("复制文字")) {
                    Task {
                        if let content = await model.weeklyMarkdownForExport(reportID) {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(content, forType: .string)
                            message = "已复制。"
                        } else { message = "来源已变化，未能复制。请先重新生成。" }
                    }
                }.disabled(report == nil)
                Button(RecallLocalization.text("导出 Markdown")) { export() }.buttonStyle(.borderedProminent).disabled(report == nil)
            }
        }.padding(28).frame(width: 740, height: 620)
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "Recall-" + (report?.displayName ?? "回顾") + ".md"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let content = await model.weeklyMarkdownForExport(reportID) else { message = "来源已变化，请先重新生成。"; return }
                do { try content.write(to: url, atomically: true, encoding: .utf8); message = "文件已导出。" }
                catch { model.logWeeklyExportFailure(error); message = "导出失败，请换一个位置重试。" }
            }
        }
    }
}

/// Materials are deliberately outside the report body and paginated. They are not summaries.
struct PeriodReviewMaterialsPreview: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View {
        if let report = model.state.weeklyReports.first { ReviewMaterialsSheet(reportID: report.id) }
    }
}

private struct ReviewMaterialsSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let reportID: UUID
    @State private var query = ""
    @State private var limit = 20
    @State private var selected: ReviewItem?
    private var report: WeeklyReport? { model.state.weeklyReports.first { $0.id == reportID && $0.isReadable } }
    var body: some View {
        let rows = report?.items.filter { $0.memberTopicIDs == nil && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.narrative?.summary.localizedCaseInsensitiveContains(query) == true) } ?? []
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("本期整理依据")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("这里保留本期的候选材料与完整过程，包含未进入回顾正文的零碎记录；材料标题不代表已确认的真实事项。"))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(RecallLocalization.text("搜索材料标题"), text: $query).textFieldStyle(.roundedBorder)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if report == nil { Text(RecallLocalization.text("来源已删除或更正，请重新生成后再查看。")) }
                    else if rows.isEmpty { Text(RecallLocalization.text("没有匹配的材料。")) }
                    ForEach(Array(rows.prefix(limit))) { item in
                        Button { selected = item } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.headline).lineLimit(2)
                                if report?.separatesSupplementaryRecords == true, item.section == .notes, let text = item.narrative?.summary {
                                    Text(RecallLocalization.both("资料记录 · ", "Source note · ") + text)
                                        .font(.callout).foregroundStyle(RecallPalette.secondary).lineLimit(3)
                                }
                                Text("\(item.sourceIDs.count) 条来源 · 查看完整过程").font(.caption).foregroundStyle(RecallPalette.secondary)
                            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
                        }.buttonStyle(.plain)
                    }
                    if rows.count > limit { Button(RecallLocalization.text("再显示 20 组材料")) { limit += 20 } }
                }
            }.clipped()
        }.padding(28).frame(width: 720, height: 600)
            .onChange(of: query) { _, _ in limit = 20 }
            .sheet(item: $selected) { ReviewSourcesSheet(item: $0, reportID: reportID).environmentObject(model) }
    }
}

private struct ReviewSourcesSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let item: ReviewItem
    let reportID: UUID?
    @State private var source: CaptureRecord?
    private var current: Bool {
        guard let report = model.state.weeklyReports.first(where: { $0.id == reportID && $0.isReadable }),
              report.items.contains(where: { $0.id == item.id }) else { return false }
        return WeeklyReviewEngine.sourcesUnchanged(report, in: model.state)
    }
    var body: some View {
        let sourceIsCurrent = current
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(sourceIsCurrent ? item.title : "依据已变化").font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("回看原始记录，核对发生时间、归属与前后变化。")) .foregroundStyle(RecallPalette.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !sourceIsCurrent { Text(RecallLocalization.text("来源已删除或更正，请关闭后重新生成。")).foregroundStyle(RecallPalette.secondary) }
                    else {
                        if let narrative = item.narrative {
                            Text(narrative.summary).textSelection(.enabled).padding(.bottom, 4)
                        }
                        ForEach((item.previous.map { [$0] } ?? []) + item.excerpts) { entry in
                            VStack(alignment: .leading, spacing: 10) {
                                Text((entry.eventTimeKnown == true ? "发生于 " : "记录于 ") + entry.date.formatted()).font(.caption).foregroundStyle(RecallPalette.secondary)
                                Text(entry.text).textSelection(.enabled)
                                ForEach(model.state.captures.filter { entry.sourceIDs.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }) { capture in
                                    HStack(spacing: 10) {
                                        Button {
                                            source = capture
                                        } label: {
                                            Label(
                                                (capture.sourceAppName ?? RecallLocalization.both("已保存记录", "Saved record"))
                                                    + " · "
                                                    + capture.createdAt.formatted(date: .abbreviated, time: .shortened),
                                                systemImage: capture.imageRelativePath != nil ? "photo" : "doc.text"
                                            )
                                        }
                                        Spacer(minLength: 8)
                                        Button(RecallLocalization.both("去时间线", "Timeline")) {
                                            dismiss()
                                            model.destination = .record(capture.id)
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.secondary)
                                    }
                                }
                            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
                        }
                        if let action = item.nextAction {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(RecallLocalization.text("记录中的后续安排")).font(.caption).foregroundStyle(RecallPalette.secondary)
                                Text(action).textSelection(.enabled)
                                ForEach(model.state.captures.filter { item.nextActionSourceIDs.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }) { capture in
                                    HStack(spacing: 10) {
                                        Button {
                                            source = capture
                                        } label: {
                                            Label(
                                                (capture.sourceAppName ?? RecallLocalization.both("已保存记录", "Saved record"))
                                                    + " · "
                                                    + capture.createdAt.formatted(date: .abbreviated, time: .shortened),
                                                systemImage: capture.imageRelativePath != nil ? "photo" : "doc.text"
                                            )
                                        }
                                        Spacer(minLength: 8)
                                        Button(RecallLocalization.both("去时间线", "Timeline")) {
                                            dismiss()
                                            model.destination = .record(capture.id)
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.secondary)
                                    }
                                }
                            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).reviewSurface()
                        }
                    }
                }
            }.clipped()
        }.padding(28).frame(width: 700, height: 590)
            .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
    }
}

private struct ReviewSchedulesSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let template: ReviewTemplate
    let scope: ReviewScope
    @State private var editing: ReviewSchedule?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("定时生成回顾")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("为不同用途分别设置时间和范围。应用关闭时，将在下次启动后补生成最近一次回顾。"))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if model.state.reviewSchedules.isEmpty {
                        Text(RecallLocalization.text("例如，周五下班前整理工作，周日晚上回看生活。计划默认使用本地记录整理，不会新增采集。")) .foregroundStyle(RecallPalette.secondary)
                    }
                    ForEach(model.state.reviewSchedules) { value in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(value.name).font(.headline)
                                Spacer()
                                Toggle(RecallLocalization.text("开启"), isOn: Binding(get: { value.isEnabled }, set: { enabled in
                                    var updated = value; updated.isEnabled = enabled
                                    Task { _ = await model.saveReviewSchedule(updated) }
                                })).labelsHidden()
                            }
                            Text((value.monthDay.map { "每月 \($0) 日" } ?? "每\(weekday(value.weekday))") + " \(String(format: "%02d:%02d", value.hour, value.minute)) · \(value.template.name)")
                            Text(value.timeZoneIdentifier + " · " + value.periodKind.title).font(.caption).foregroundStyle(RecallPalette.secondary)
                            if value.scope.useSelectedTopics {
                                Text(RecallLocalization.text("仅回顾指定事项；可编辑计划改为整个日期范围。"))
                                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                            }
                            if value.failureCount > 0 { Text(RecallLocalization.text("模型或保存暂未完成，将自动重试；已有的本地版本可以阅读。")) .font(.caption).foregroundStyle(RecallPalette.warning) }
                            else if value.isEnabled, let next = value.nextRunAt { Text(RecallLocalization.text("下次生成：") + next.formatted()).font(.caption).foregroundStyle(RecallPalette.secondary) }
                            HStack {
                                Button(RecallLocalization.text("编辑计划")) { editing = value }
                                Spacer()
                                Button(RecallLocalization.text("删除计划"), role: .destructive) { Task { await model.deleteReviewSchedule(value.id) } }
                            }
                        }.padding(18).reviewSurface().disabled(model.savingReviewScheduleIDs.contains(value.id))
                    }
                }
            }.clipped()
            HStack { Spacer(); Button(RecallLocalization.text("新建生成计划")) { editing = ReviewSchedule(template: template, scope: scope) }.buttonStyle(.borderedProminent) }
        }.padding(28).frame(width: 680, height: 580)
            .sheet(item: $editing) { ReviewScheduleEditor(schedule: $0).environmentObject(model) }
    }
    private func weekday(_ value: Int) -> String { ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"][min(max(value, 1), 7)] }
}

struct ReviewScheduleEditor: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State var schedule: ReviewSchedule
    @State private var showsAdvanced = false
    @State private var error: String?
    @State private var saving = false
    init(schedule: ReviewSchedule, previewSaving: Bool = false) {
        _schedule = State(initialValue: schedule)
        _saving = State(initialValue: previewSaving)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(RecallLocalization.text("安排一份定时回顾")).font(.title2.bold())
            TextField(RecallLocalization.text("计划名称"), text: $schedule.name).textFieldStyle(.roundedBorder)
            Picker(RecallLocalization.text("使用模板"), selection: Binding(get: { schedule.template.id }, set: { id in
                if let value = (ReviewTemplate.builtIns + model.state.reviewTemplates).first(where: { $0.id == id }) { schedule.template = value }
            })) {
                ForEach(ReviewTemplate.builtIns + model.state.reviewTemplates) { Text($0.name).tag($0.id) }
            }
            Picker(RecallLocalization.text("重复周期"), selection: Binding(get: { schedule.monthDay != nil }, set: { schedule.monthDay = $0 ? 1 : nil })) {
                Text(RecallLocalization.text("每周")).tag(false); Text(RecallLocalization.text("每月")).tag(true)
            }.pickerStyle(.segmented)
            HStack {
                if schedule.monthDay != nil {
                    Stepper("每月 \(schedule.monthDay ?? 1) 日", value: Binding(get: { schedule.monthDay ?? 1 }, set: { schedule.monthDay = $0 }), in: 1...28)
                } else {
                Picker(RecallLocalization.text("生成时间"), selection: $schedule.weekday) {
                    Text(RecallLocalization.text("周一")).tag(2); Text(RecallLocalization.text("周二")).tag(3); Text(RecallLocalization.text("周三")).tag(4); Text(RecallLocalization.text("周四")).tag(5)
                    Text(RecallLocalization.text("周五")).tag(6); Text(RecallLocalization.text("周六")).tag(7); Text(RecallLocalization.text("周日")).tag(1)
                }
                }
                DatePicker("时刻", selection: Binding(get: {
                    schedule.calendar.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: .now) ?? .now
                }, set: { date in
                    schedule.hour = schedule.calendar.component(.hour, from: date)
                    schedule.minute = schedule.calendar.component(.minute, from: date)
                }), displayedComponents: .hourAndMinute).labelsHidden().environment(\.timeZone, schedule.calendar.timeZone)
            }
            Picker(RecallLocalization.text("回顾范围"), selection: $schedule.periodKind) {
                // Monthly ranges stay listed only for a schedule that already uses one.
                ForEach(ReviewPeriodKind.allCases.filter { $0 != .custom && ($0.isStable || $0 == schedule.periodKind) }) { Text($0.title).tag($0) }
            }
            if schedule.scope.useSelectedTopics {
                HStack {
                    Label(RecallLocalization.text("此计划仅回顾指定事项"), systemImage: "text.book.closed")
                    Spacer()
                    Button(RecallLocalization.text("改为整个日期范围")) { schedule.scope = ReviewScope() }
                }.font(.callout)
            } else {
                Text(RecallLocalization.text("按所选日期范围自动整理，模板决定内容用途和输出格式。"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            DisclosureGroup(RecallLocalization.text("时区")) {
                TextField(RecallLocalization.text("例如 Asia/Shanghai"), text: $schedule.timeZoneIdentifier).textFieldStyle(.roundedBorder)
            }
            Text("使用 \(schedule.timeZoneIdentifier) 时区。选择‘本周’时，只总结到计划生成时刻；需要完整周一至周日，可在周一生成‘上一个完整周’。")
                .font(.caption).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            Text(RecallLocalization.text("回顾由已连接的模型生成。生成前会先补齐这段时间的记录理解；模型不可用时保留原回顾，稍后重试。"))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            Toggle(RecallLocalization.text("生成后发送系统通知"), isOn: $schedule.notifyWhenReady)
            Text(RecallLocalization.text("支持暂停或删除计划；失败会记录日志并重试，不自动发送周报或创建提醒。"))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            if let error { Text(error).foregroundStyle(RecallPalette.danger).font(.callout) }
            HStack {
                Spacer(); Button(RecallLocalization.text("取消")) { dismiss() }.disabled(saving)
                Button {
                    guard !saving else { return }
                    let submitted = schedule
                    saving = true
                    error = nil
                    Task { @MainActor in
                        defer { saving = false }
                        await Task.yield()
                        var value = submitted; value.useModel = true
                        if await model.saveReviewSchedule(value) { dismiss() }
                        else { error = model.weeklyReviewMessage ?? RecallLocalization.both("保存失败，请重试。", "Unable to save. Please retry.") }
                    }
                } label: {
                    HStack(spacing: 7) {
                        if saving { ProgressView().controlSize(.small) }
                        Text(RecallLocalization.both(saving ? "保存中…" : "保存计划", saving ? "Saving…" : "Save schedule"))
                    }
                }.buttonStyle(.borderedProminent).disabled(!schedule.isValid || saving)
            }
        }.disabled(saving).padding(28).frame(width: 620).interactiveDismissDisabled(saving)
    }
}

private struct CollapsedReferenceRecordsView: View {
    let rows: [ReviewDigestRow]
    let report: WeeklyReport
    let spanLabel: (ReviewItem) -> String?
    let onOpenSources: (ReviewItem) -> Void
    let onFeedback: (ReviewItem) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RecallLocalization.both(
                            "资料与零散记录（\(rows.count) 条）",
                            "Source notes & references (\(rows.count))"
                        ))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(RecallPalette.text)
                        Text(RecallLocalization.both(
                            "未归入主线进展的外部参考与状态线索，可按需展开查看",
                            "Reference records and loose cues kept separate from main progress"
                        ))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Divider().padding(.vertical, 10)
                        }
                        compactReferenceRow(row)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .background(RecallPalette.selected.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(RecallPalette.border.opacity(0.75), lineWidth: 1)
        )
    }

    private func compactReferenceRow(_ row: ReviewDigestRow) -> some View {
        let spanText = spanLabel(row.item)
        let sourceCount = row.item.sourceIDs.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.title)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(RecallPalette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(RecallLocalization.both("资料", "Note"))
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(RecallPalette.background, in: Capsule())
                    .fixedSize()
                Spacer(minLength: 0)
            }
            if !row.summary.isEmpty {
                Text(ReviewTextHighlight.attributed(row.summary))
                    .font(.system(size: 13.5))
                    .foregroundStyle(RecallPalette.secondary)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                if let spanText {
                    Text(spanText)
                        .monospacedDigit()
                        .foregroundStyle(RecallPalette.secondary)
                }
                if sourceCount > 0 {
                    Button {
                        onOpenSources(row.item)
                    } label: {
                        Text(RecallLocalization.both("\(sourceCount) 条来源", "\(sourceCount) source\(sourceCount == 1 ? "" : "s")"))
                            .foregroundStyle(RecallPalette.accent)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    onFeedback(row.item)
                } label: {
                    Text(RecallLocalization.both("纠偏反馈", "Feedback"))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .font(RecallTypography.annotation)
        }
        .textSelection(.enabled)
        .contextMenu {
            Button(RecallLocalization.text("反馈这条内容")) { onFeedback(row.item) }
            Button(RecallLocalization.text("查看这条内容的来源")) { onOpenSources(row.item) }
        }
    }
}
