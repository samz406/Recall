import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RecallKit

private struct WeeklyListSection: Identifiable {
    let id: String
    let title: String
    let groups: [ReviewVersionGroup]
}

@MainActor
private extension View {
    func weeklyActivityStyle() -> some View {
        self.font(.callout)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct WeeklyReviewSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isActive: Bool
    private static let widths: [CGFloat] = [1, 0.82, 0.9, 0.55, 0.92, 0.72]

    var body: some View {
        Group {
            if isActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { context in
                    lines(elapsed: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                lines(elapsed: nil)
            }
        }
        .padding(.vertical, 16)
        .accessibilityHidden(true)
    }

    private func lines(elapsed: TimeInterval?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Self.widths.indices, id: \.self) { index in
                // Stagger the pulse down the page without moving the text layout.
                let opacity: Double = elapsed.map { time in
                    0.7 + 0.3 * cos((time - Double(index) * 0.16) * Double.pi)
                } ?? 1
                Capsule().fill(RecallPalette.border)
                    .scaleEffect(x: Self.widths[index], y: 1, anchor: .leading)
                    .frame(height: 7)
                    .opacity(opacity)
            }
        }
    }
}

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
    @State private var showsThemedReviews = true
    @State private var showsDateFilter = false
    @State private var dateFilter: ClosedRange<Date>?
    @State private var filterStart = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
    @State private var filterEnd = Date.now
    @State private var batchUpdateIDs: [UUID] = []
    @State private var showsBatchConfirmation = false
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
    var body: some View {
        let _ = dataRevision
        let snapshot = model.weeklyReviewsListSnapshot()
        let draft = model.foregroundWeeklyReview
        let report = draft == nil ? resolvedReport(in: snapshot) : nil
        let sections = weeklyListSections(snapshot.groups)
        workspace(snapshot: snapshot, sections: sections, report: report, draft: draft)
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
            syncSelectionOnActivate(in: snapshot)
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
        }
        .onChange(of: model.navigationRevision) { _, _ in
            if case .review(let id) = model.destination, model.weeklyReviewsListSnapshot().byID[id] != nil {
                showsComposer = false
                dateFilter = nil
                selectReport(id)
            }
        }
        .sheet(isPresented: $showsTemplates) { ReviewTemplateSheet(template: template) { saved in template = saved }.environmentObject(model) }
        .sheet(isPresented: $showsSchedules) { ReviewSchedulesSheet(template: template, scope: scope).environmentObject(model) }
        .sheet(item: $materials) { ReviewMaterialsSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $editing) { ReviewEditSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $exporting) { ReviewExportSheet(reportID: $0.id).environmentObject(model) }
        .sheet(item: $sourceItem) { ReviewSourcesSheet(item: $0, reportID: report?.id).environmentObject(model) }
        .alert("删除这份回顾？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
            Button(RecallLocalization.text("取消"), role: .cancel) { deleting = nil }
            Button(RecallLocalization.text("删除回顾"), role: .destructive) {
                let id = target.id
                deleting = nil
                Task { await model.deleteWeeklyReport(id) }
            }
        } message: { _ in Text(RecallLocalization.text("原始记录会保留。这份回顾会进入最近删除，七天内可以恢复。")) }
    }

    private func workspace(snapshot: ReviewPresentationCache.WeeklyListSnapshot, sections: [WeeklyListSection],
                           report: WeeklyReport?, draft: RecallAppModel.WeeklyReviewDraft?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            historyList(snapshot: snapshot, sections: sections, selected: report, draft: draft)
                .frame(width: 214)
            Divider()
            reader(snapshot: snapshot, report: report, draft: draft)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    private func reader(snapshot: ReviewPresentationCache.WeeklyListSnapshot, report: WeeklyReport?,
                        draft: RecallAppModel.WeeklyReviewDraft?) -> some View {
        ScrollView {
            readerContent(snapshot: snapshot, report: report, draft: draft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .recallReviewCardSurface()
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 24)
                .background(RecallThinScrollerConfigurator())
        }
        .clipped()
        .id(report?.id)
    }

    @ViewBuilder private func readerContent(snapshot: ReviewPresentationCache.WeeklyListSnapshot,
                                            report: WeeklyReport?, draft: RecallAppModel.WeeklyReviewDraft?) -> some View {
        if let draft {
            draftBody(draft)
        } else if let report {
            reportBody(report, detail: model.weeklyReportDetailSnapshot(for: report), group: snapshot.groupByReportID[report.id])
        } else if snapshot.groups.isEmpty {
            emptyState
        } else {
            Text(RecallLocalization.both("从左侧选择一份回顾", "Choose a review on the left"))
                .font(.headline).foregroundStyle(RecallPalette.secondary)
        }
    }

    private func weeklyListSections(_ groups: [ReviewVersionGroup]) -> [WeeklyListSection] {
        let calendar = Calendar.current
        let filtered = groups.filter { group in
            guard let dateFilter else { return true }
            let start = calendar.startOfDay(for: dateFilter.lowerBound)
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: dateFilter.upperBound)) ?? dateFilter.upperBound
            return group.latest.period.end > start && group.latest.period.start < end
        }.sorted {
            if $0.latest.period.end != $1.latest.period.end { return $0.latest.period.end > $1.latest.period.end }
            return $0.latest.createdAt > $1.latest.createdAt
        }
        return [
            WeeklyListSection(id: "period", title: RecallLocalization.both("周期回顾", "Period reviews"),
                              groups: filtered.filter { !isThemed($0) }),
            WeeklyListSection(id: "themes", title: RecallLocalization.both("主题回顾", "Themed reviews"),
                              groups: filtered.filter { isThemed($0) })
        ]
    }

    private func isThemed(_ group: ReviewVersionGroup) -> Bool {
        group.latest.template.kind != .personal || group.latest.scope.useSelectedTopics
    }

    private func reportMonth(_ report: WeeklyReport) -> String {
        let calendar = report.period.calendar
        var format = Date.FormatStyle().year().month(.wide).locale(RecallLocalization.locale)
        format.timeZone = calendar.timeZone
        return report.period.inclusiveEnd.formatted(format)
    }

    private func historyList(snapshot: ReviewPresentationCache.WeeklyListSnapshot, sections: [WeeklyListSection],
                             selected: WeeklyReport?, draft: RecallAppModel.WeeklyReviewDraft?) -> some View {
        let eligibleIDs = sections.flatMap(\.groups).compactMap { group -> UUID? in
            guard !group.latest.isReadable, model.weeklyQueuePosition(for: group.id) == nil,
                  model.runningWeeklyVersionKey != group.id, model.pendingPeriodReview?.presentationKey != group.id else { return nil }
            return group.latest.id
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { showsDateFilter.toggle() } label: {
                    Label(RecallLocalization.both("筛选日期", "Filter dates"), systemImage: "calendar")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(dateFilter == nil ? RecallPalette.secondary : RecallPalette.accent)
                .popover(isPresented: $showsDateFilter, arrowEdge: .bottom) { dateFilterControls }
                if dateFilter != nil {
                    Button { dateFilter = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help(RecallLocalization.both("清除日期筛选", "Clear date filter"))
                        .accessibilityLabel(RecallLocalization.both("清除日期筛选", "Clear date filter"))
                }
                Spacer(minLength: 0)
                if !eligibleIDs.isEmpty {
                    Button(RecallLocalization.both("更新 \(eligibleIDs.count) 份", "Update \(eligibleIDs.count)")) {
                        batchUpdateIDs = eligibleIDs
                        showsBatchConfirmation = true
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.borderless)
                    .help(RecallLocalization.both("批量更新当前列表中过期的最新版", "Update outdated latest versions in this list"))
                    .disabled(!model.state.allowsModelTextProcessing)
                }
                Menu {
                    Button(RecallLocalization.text("调整输出格式")) { showsTemplates = true }
                    Button(RecallLocalization.text("定时生成")) { showsSchedules = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityLabel(RecallLocalization.both("回顾选项", "Review options"))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.vertical, 4)
            .confirmationDialog(RecallLocalization.both("更新 \(batchUpdateIDs.count) 份回顾？", "Update \(batchUpdateIDs.count) reviews?"),
                                isPresented: $showsBatchConfirmation,
                                titleVisibility: .visible) {
                Button(RecallLocalization.both("加入更新队列", "Queue updates")) {
                    model.updateWeeklyReviews(batchUpdateIDs)
                    batchUpdateIDs = []
                }
                Button(RecallLocalization.text("取消"), role: .cancel) { batchUpdateIDs = [] }
            } message: {
                Text(RecallLocalization.both("将依次补齐所需的每日回顾并更新。可在「后台进度」中查看和取消。",
                                             "Missing daily reviews will be filled before each update. View or cancel jobs in Activity."))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if let draft {
                            RecallListChoice(title: draft.period.compactLabel, detail: draft.template.name,
                                             selected: true, plain: true, status: statusLabel(key: draft.versionKey), action: {})
                                .id("draft:" + draft.versionKey)
                        }
                        ForEach(sections.filter { !$0.groups.isEmpty }) { section in
                            historySection(section, snapshot: snapshot, selectedID: selected?.id)
                        }
                        if sections.allSatisfy({ $0.groups.isEmpty }), dateFilter != nil {
                            Text(RecallLocalization.both("所选日期内没有回顾", "No reviews in this date range"))
                                .font(.caption).foregroundStyle(RecallPalette.secondary).padding(8)
                        }
                    }
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RecallThinScrollerConfigurator())
                }
                .clipped()
                .onChange(of: draft?.versionKey) { _, key in
                    if let key { proxy.scrollTo("draft:" + key, anchor: .top) }
                }
                .onChange(of: selected?.versionKey) { _, key in
                    if let key { proxy.scrollTo(key) }
                }
            }
        }
    }

    @ViewBuilder private func historySection(_ section: WeeklyListSection, snapshot: ReviewPresentationCache.WeeklyListSnapshot,
                                             selectedID: UUID?) -> some View {
        if section.id == "themes" {
            Button { showsThemedReviews.toggle() } label: {
                Label(section.title, systemImage: showsThemedReviews ? "chevron.down" : "chevron.right")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain).font(.caption.weight(.semibold))
            .foregroundStyle(RecallPalette.secondary).padding(.horizontal, 8).padding(.top, 12)
            .accessibilityValue(showsThemedReviews ? RecallLocalization.both("已展开", "Expanded") : RecallLocalization.both("已折叠", "Collapsed"))
        } else if snapshot.groups.contains(where: { isThemed($0) }) {
            Text(section.title).font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.secondary).padding(.horizontal, 8).padding(.top, 10)
        }
        if section.id != "themes" || showsThemedReviews {
            ForEach(Array(section.groups.enumerated()), id: \.element.id) { index, group in
                let month = reportMonth(group.latest)
                if index == 0 || reportMonth(section.groups[index - 1].latest) != month {
                    Text(month).font(.caption).foregroundStyle(RecallPalette.secondary)
                        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                }
                let row = snapshot.row(for: group, selectedID: selectedID)
                RecallListChoice(title: row.meta.title, detail: row.meta.detail,
                    selected: selectedID == row.report.id, plain: true,
                    status: statusLabel(key: group.id, report: row.report, warning: row.meta.warning)) {
                    selectReport(row.report.id)
                }
                .id(group.id)
            }
        }
    }

    private var dateFilterControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            DatePicker(RecallLocalization.both("开始日期", "Start date"), selection: $filterStart, displayedComponents: .date)
            DatePicker(RecallLocalization.both("结束日期", "End date"), selection: $filterEnd, in: filterStart..., displayedComponents: .date)
            HStack {
                Button(RecallLocalization.both("全部日期", "All dates")) { dateFilter = nil; showsDateFilter = false }
                Spacer()
                Button(RecallLocalization.both("应用筛选", "Apply filter")) {
                    guard filterStart <= filterEnd else { return }
                    dateFilter = filterStart...filterEnd
                    showsDateFilter = false
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(16).frame(width: 270)
        .onChange(of: filterStart) { _, start in if filterEnd < start { filterEnd = start } }
    }

    private func selectReport(_ id: UUID) {
        model.foregroundWeeklyReview = nil
        hasInitializedSelection = true
        selectedID = id
        if let group = model.weeklyReviewsListSnapshot().groupByReportID[id], isThemed(group) {
            showsThemedReviews = true
        }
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
                    submitDraft(range, missing: [])
                }.controlSize(.large).fixedSize()
                    .disabled(model.isBuildingMatters || eligibleTopicCount == 0)
            }
            primaryGenerateButton(range: range, eligibleTopicCount: eligibleTopicCount, missing: missing, onlyTodayStale: onlyTodayStale)
        }
    }
    private func primaryGenerateButton(range: ReviewPeriod, eligibleTopicCount: Int, missing: [Date], onlyTodayStale: Bool = false) -> some View {
        let busyWithOther = model.isGeneratingWeeklyReview || model.isGeneratingDailySummary || model.generatingTopicID != nil || model.pendingPeriodReview != nil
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
            submitDraft(effectiveRange, missing: liveMissing)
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
            .disabled(model.isBuildingMatters || !range.isValid || (missing.isEmpty && eligibleTopicCount == 0)
                      || (!missing.isEmpty && !model.state.allowsModelTextProcessing))
    }
    private func submitDraft(_ period: ReviewPeriod, missing: [Date]) {
        let draft = RecallAppModel.WeeklyReviewDraft(period: period, template: template, scope: scope)
        if let group = model.weeklyReviewsListSnapshot().groups.first(where: { $0.id == draft.versionKey }) {
            dateFilter = nil
            selectReport(group.latest.id)
        } else {
            model.foregroundWeeklyReview = draft
        }
        if missing.isEmpty {
            model.generateWeeklyReview(period: period, template: template, scope: scope)
        } else {
            model.backfillThenGenerateWeeklyReview(days: missing, period: period, template: template, scope: scope)
        }
        showsComposer = false
    }

    private enum ReviewActivity {
        case task(RecallTaskStatus)
        case fillingDays
        case queued(Int)

        var isPending: Bool {
            switch self {
            case .task(let task): task.isRunning
            case .fillingDays, .queued: true
            }
        }

        var animatesSkeleton: Bool {
            switch self {
            case .task(let task): task.isRunning && !task.isCancelling
            case .fillingDays: true
            case .queued: false
            }
        }
    }

    private func activity(for key: String) -> ReviewActivity? {
        let task = model.tasks.first { $0.weeklyVersionKey == key }
        if let task, task.isRunning { return .task(task) }
        if model.pendingPeriodReview?.presentationKey == key { return .fillingDays }
        if let position = model.weeklyQueuePosition(for: key) { return .queued(position) }
        if let task, task.state == .failed || task.state == .cancelled { return .task(task) }
        return nil
    }

    private func statusLabel(key: String, report: WeeklyReport? = nil, warning: String? = nil) -> RecallListChoice.Status? {
        switch activity(for: key) {
        case .task(let task) where task.isRunning:
            if task.isCancelling { return .init(RecallLocalization.both("取消中", "Cancelling"), color: RecallPalette.secondary) }
            return .init(report == nil ? RecallLocalization.both("生成中", "Generating") : RecallLocalization.both("更新中", "Updating"),
                         color: RecallPalette.accent)
        case .task(let task) where task.state == .failed:
            return .init(RecallLocalization.both("失败", "Failed"), color: RecallPalette.warning)
        case .fillingDays:
            return .init(RecallLocalization.both("补回顾中", "Filling days"), color: RecallPalette.accent)
        case .queued:
            return .init(RecallLocalization.both("排队中", "Queued"), color: RecallPalette.secondary)
        default:
            if let warning { return .init(warning, color: RecallPalette.warning) }
            return nil
        }
    }

    @ViewBuilder private func activityBar(_ activity: ReviewActivity, key: String, updating: Bool) -> some View {
        switch activity {
        case .task(let task):
            if task.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(task.isCancelling ? RecallLocalization.both("正在取消", "Cancelling") :
                        updating ? RecallLocalization.both("正在更新回顾", "Updating review") : RecallLocalization.both("正在生成回顾", "Generating review"))
                        .help(task.phase)
                    TimelineView(.periodic(from: task.startedAt, by: 1)) { context in
                        let seconds = max(0, Int(context.date.timeIntervalSince(task.startedAt)))
                        Text(RecallLocalization.both("已用时 \(seconds) 秒", "\(seconds)s elapsed"))
                            .font(.caption.monospacedDigit()).foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer(minLength: 0)
                    taskDetailsButton
                    Button(RecallLocalization.text("取消")) { model.cancelWeeklyReview() }.disabled(task.isCancelling)
                }.weeklyActivityStyle()
            } else if task.state == .failed {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(RecallPalette.warning)
                    Text(task.phase).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    taskDetailsButton
                    if model.canRetryTask(task) {
                        Button(RecallLocalization.text("重试")) { model.retryTask(task.id) }
                            .disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.generatingTopicID != nil)
                    }
                }.weeklyActivityStyle()
            } else if !updating {
                Label(RecallLocalization.both("已取消生成", "Generation cancelled"), systemImage: "xmark.circle")
                    .weeklyActivityStyle()
            }
        case .fillingDays:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(RecallLocalization.both("正在补齐每日回顾", "Filling missing daily reviews"))
                Spacer(minLength: 0)
                taskDetailsButton
                Button(RecallLocalization.text("取消")) { model.cancelPendingPeriodReview() }
            }.weeklyActivityStyle()
        case .queued(let position):
            HStack(spacing: 8) {
                Label(RecallLocalization.both("排队中 · 第 \(position) 位", "Queued · #\(position)"), systemImage: "clock")
                Spacer(minLength: 0)
                taskDetailsButton
                Button(RecallLocalization.both("取消排队", "Remove from queue")) { model.cancelQueuedWeeklyReview(versionKey: key) }
            }.weeklyActivityStyle()
        }
    }

    private var taskDetailsButton: some View {
        Button(RecallLocalization.both("详情", "Details")) { model.showsTaskHistory = true }
    }

    private func draftBody(_ draft: RecallAppModel.WeeklyReviewDraft) -> some View {
        let activity = activity(for: draft.versionKey)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                reportTitle(draft.template.name)
                Spacer(minLength: 12)
                Button(RecallLocalization.both("返回回顾列表", "Back to saved reviews")) { model.foregroundWeeklyReview = nil }
                    .buttonStyle(.borderless)
            }
            Text(draft.period.readingLabel).font(.subheadline).foregroundStyle(RecallPalette.secondary)
            if let activity {
                activityBar(activity, key: draft.versionKey, updating: false)
            } else {
                Text(RecallLocalization.both("这份回顾尚未生成。", "This review has not been generated."))
                    .foregroundStyle(RecallPalette.secondary)
            }
            if let activity, activity.isPending {
                WeeklyReviewSkeleton(isActive: activity.animatesSkeleton)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "book.closed").font(.system(size: 30, weight: .light)).foregroundStyle(RecallPalette.accent)
            Text(RecallLocalization.text("你的第一份回顾，从这里开始")).font(.title3.weight(.semibold))
            Text(RecallLocalization.text("选一个用途和时间范围，Recall 会回看本人事项与保存的内容。记录线索会单独标明，不会被写成你完成的工作或偏好。"))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            Button {
                showsComposer = true
            } label: {
                Label(RecallLocalization.both("新建周期回顾", "New period review"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
    }

    private func reportBody(_ report: WeeklyReport, detail: ReviewPresentationCache.WeeklyDetailSnapshot,
                            group: ReviewVersionGroup?) -> some View {
        let activity = activity(for: report.versionKey)
        let hasRetry = if case .task(let task) = activity, task.state == .failed { model.canRetryTask(task) } else { false }
        return VStack(alignment: .leading, spacing: 16) {
            reportHeading(report, detail: detail, group: group)
            if let activity {
                activityBar(activity, key: report.versionKey, updating: true)
            }
            if !report.isReadable {
                staleNotice(report, gaps: detail.gaps, showUpdate: activity?.isPending != true && !hasRetry)
                if let activity, activity.isPending {
                    WeeklyReviewSkeleton(isActive: activity.animatesSkeleton)
                }
            } else {
                if (report.dailySynthesisVersion ?? 0) < PeriodReviewFromDaily.synthesisVersion,
                   activity?.isPending != true {
                    Text(RecallLocalization.both("可用完整的每日回顾重新整理此版本。", "You can regenerate this version from the complete daily reviews."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                if let notice = report.modelCoverage?.notice {
                    Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(RecallPalette.secondary)
                }
                if let edited = report.editedMarkdown {
                    MarkdownDocumentView(markdown: edited).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .font(.system(size: 15)).lineSpacing(7)
                    DisclosureGroup(RecallLocalization.text("查看自动整理的小结")) { reportSections(report, detail: detail).padding(.top, 12) }
                } else if report.usesWeeklyBrief && !detail.hasNoBody {
                    WeeklyBriefView(report: report) { row in
                        reviewItem(row, report: report)
                    }
                    if let archived = report.modelCoverage?.archivedFragments, !archived.isEmpty {
                        ArchivedFragmentsDisclosureView(fragments: archived)
                    }
                } else if detail.hasNoBody {
                    emptyBodyCard(report, detail: detail)
                } else {
                    if !detail.readingOverview.isEmpty { overviewCard(detail.readingOverview) }
                    reportSections(report, detail: detail)
                }
                if !detail.hasNoBody {
                    if report.usesWeeklyBrief {
                        if !detail.relatedReviews.isEmpty {
                            DisclosureGroup(RecallLocalization.both("对照以往回顾", "Compare earlier reviews")) {
                                relatedReviews(detail.relatedReviews)
                            }
                        }
                    } else {
                        relatedReviews(detail.relatedReviews)
                    }
                    SummaryFeedbackFooter(reportID: report.id) { .period(report) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func staleNotice(_ report: WeeklyReport, gaps: PeriodReviewFromDaily.DayGaps, showUpdate: Bool) -> some View {
        let cloudUnavailable = !model.state.allowsModelTextProcessing
        let noSources = gaps.reviewedDayCount == 0 && gaps.allMissingDays.isEmpty
        let message = VStack(alignment: .leading, spacing: 5) {
            Label(RecallLocalization.both("原始记录有变动，需要重新整理这份回顾", "Source records changed — refresh needed"),
                  systemImage: "arrow.triangle.2.circlepath.circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(RecallPalette.warning)
            if showUpdate {
                if noSources {
                    Text(RecallLocalization.both("这段时间暂无可用于更新的记录。", "No records are available for this period."))
                } else if cloudUnavailable {
                    Text(RecallLocalization.both("为避免已删除或已排除的旧内容残留，旧正文已收起。请在「设置 → 模型连接」启用模型后更新。", "Previous text was cleared to protect deleted or excluded sources. Enable a model in Settings to refresh."))
                } else if gaps.hasActionableGaps {
                    Text(RecallLocalization.both("为避免旧内容残留，这份回顾已清空旧正文。点击更新将先补齐 \(gaps.allMissingDays.count) 天的每日回顾，再生成新版。",
                                                  "Previous text was cleared so changes take effect. Updating will refresh \(gaps.allMissingDays.count) daily reviews first."))
                } else {
                    Text(RecallLocalization.both("为避免旧内容残留，这份回顾已清空旧正文。可直接根据 \(gaps.reviewedDayCount) 天的最新回顾重新生成。",
                                                  "Previous text was cleared so changes take effect. Generate an updated version from \(gaps.reviewedDayCount) daily reviews."))
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(RecallPalette.secondary)
        .fixedSize(horizontal: false, vertical: true)
        let update = Button(RecallLocalization.both("更新回顾", "Update review")) { regenerate(report) }
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(cloudUnavailable || noSources)

        return Group {
            if showUpdate {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { message; Spacer(minLength: 0); update }
                    VStack(alignment: .leading, spacing: 10) { message; update }
                }
            } else {
                message
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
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
                model.backfillThenGenerateWeeklyReview(days: missing, period: report.period, template: report.template,
                                                       scope: report.scope, requiredReportID: report.id)
            }.disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.pendingPeriodReview != nil)
        }
        if report.template.kind != .personal {
            Button(RecallLocalization.both("改用「我的一周」生成", "Use “My week” instead")) {
                let personal = ReviewTemplate(kind: .personal)
                let key = WeeklyReport.versionKey(period: report.period, template: personal, scope: report.scope)
                if let existing = model.weeklyReviewsListSnapshot().groups.first(where: { $0.id == key }) {
                    selectReport(existing.latest.id)
                } else {
                    model.foregroundWeeklyReview = RecallAppModel.WeeklyReviewDraft(period: report.period, template: personal, scope: report.scope)
                }
                model.generateWeeklyReview(period: report.period, template: personal, scope: report.scope)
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
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    reportTitle(detail.displayName)
                    Spacer(minLength: 12)
                    reportActions(report, detail: detail, group: group)
                }
                VStack(alignment: .leading, spacing: 8) {
                    reportTitle(detail.displayName)
                    reportActions(report, detail: detail, group: group)
                }
            }
            let dates = Text(report.period.readingLabel).font(.subheadline.monospacedDigit())
            let stamp = Text(RecallLocalization.both("创建于 \(report.createdAt.formatted(date: .abbreviated, time: .shortened))",
                                                    "Created \(report.createdAt.formatted(date: .abbreviated, time: .shortened))"))
                .font(.caption.monospacedDigit())
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { dates; Text("·"); stamp }
                VStack(alignment: .leading, spacing: 4) { dates; stamp }
            }
            .foregroundStyle(RecallPalette.secondary)
            .help(report.period.label)
            if let group, group.latest.id != report.id {
                Button { selectReport(group.latest.id) } label: {
                    Label(RecallLocalization.both("返回最新版（第 \(group.versions.count) 版）", "Return to latest (v\(group.versions.count))"),
                          systemImage: "arrow.uturn.forward")
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
            }
            if report.isReadable {
                Button { materials = report } label: {
                    Label(RecallLocalization.both("查看记录与来源", "View records and sources"), systemImage: "chevron.right")
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.secondary)
                .help(detail.glanceSentence ?? "")
            }
            if gaps.hasActionableGaps, report.isReadable, !detail.hasNoBody,
               activity(for: report.versionKey)?.isPending != true {
                HStack(spacing: 12) {
                    Text(gaps.headline)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let buttonTitle = gaps.missingRecordedDays.isEmpty && gaps.todayNeedsUpdate
                        ? RecallLocalization.both("补上今天并重新生成", "Include today and regenerate")
                        : RecallLocalization.both("补生成 \(gaps.allMissingDays.count) 天并重新生成", "Fill \(gaps.allMissingDays.count) days and regenerate")
                    Button(buttonTitle) {
                        model.backfillThenGenerateWeeklyReview(days: gaps.allMissingDays, period: refreshed, template: report.template,
                                                           scope: report.scope, requiredReportID: report.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isGeneratingDailySummary || model.isGeneratingWeeklyReview || model.pendingPeriodReview != nil || !model.state.allowsModelTextProcessing)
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
            if report.isReadable && !detail.hasNoBody {
                Button(RecallLocalization.text("编辑")) { editing = report }.buttonStyle(.borderless)
                Button(RecallLocalization.both("导出", "Export")) { exporting = report }.buttonStyle(.borderless)
            }
            if let group, group.versions.count > 1 {
                Menu {
                    ForEach(group.versions) { version in
                        Button {
                            selectReport(version.id)
                        } label: {
                            let title = RecallLocalization.both("第 \(group.number(of: version.id) ?? 1) 版", "Version \(group.number(of: version.id) ?? 1)")
                                + " · " + version.createdAt.formatted(date: .abbreviated, time: .shortened)
                                + (version.id == group.latest.id ? RecallLocalization.both("（最新）", " (latest)") : "")
                            if version.id == report.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                } label: {
                    Text(RecallLocalization.both("第 \(group.number(of: report.id) ?? 1)/\(group.versions.count) 版", "v\(group.number(of: report.id) ?? 1)/\(group.versions.count)"))
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Menu {
                if report.isReadable {
                    Button(RecallLocalization.text("重新生成（保留原版本）")) { regenerate(report) }
                        .disabled(activity(for: report.versionKey)?.isPending == true || !model.state.allowsModelTextProcessing)
                    Divider()
                }
                Button(RecallLocalization.text(group.map { $0.versions.count > 1 } == true ? "删除这个版本" : "删除回顾"), role: .destructive) { deleting = report }
                    .accessibilityIdentifier("delete-period-review-" + report.id.uuidString)
            } label: {
                Image(systemName: "ellipsis").accessibilityLabel(RecallLocalization.both("更多", "More"))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(model.deletingWeeklyReportIDs.contains(report.id))
            if model.deletingWeeklyReportIDs.contains(report.id) { ProgressView().controlSize(.small) }
        }
        .fixedSize()
    }

    private func reportTitle(_ title: String) -> some View {
        Text(title).font(RecallTypography.section)
            .accessibilityAddTraits(.isHeader)
    }

    private func overviewCard(_ raw: String) -> some View {
        let reading = overviewReading(raw)
        return VStack(alignment: .leading, spacing: 8) {
            Text(reading.title ?? RecallLocalization.both("本期概览", "Period overview"))
                .font(.headline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
        var candidate = report.period
        candidate.end = now
        return candidate.isValid ? candidate : report.period
    }
    private func regenerate(_ report: WeeklyReport) {
        let targetPeriod = refreshedPeriod(for: report)
        let gaps = PeriodReviewFromDaily.gaps(in: model.state, period: targetPeriod)
        if !gaps.allMissingDays.isEmpty, model.state.allowsModelTextProcessing {
            model.backfillThenGenerateWeeklyReview(days: gaps.allMissingDays, period: targetPeriod, template: report.template,
                                                   scope: report.scope, requiredReportID: report.id)
        } else {
            model.generateWeeklyReview(period: targetPeriod, template: report.template, scope: report.scope, requiredReportID: report.id)
        }
    }
    private func reportSections(_ report: WeeklyReport, detail: ReviewPresentationCache.WeeklyDetailSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(report.template.sections) { section in
                ForEach(report.readingGroups(detail.rowsBySection[section] ?? [], section: section)) { group in
                    VStack(alignment: .leading, spacing: 14) {
                        Label(group.title, systemImage: group.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(sectionColor(section))
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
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
            if let archived = report.modelCoverage?.archivedFragments, !archived.isEmpty {
                ArchivedFragmentsDisclosureView(fragments: archived)
            } else if let archivedCount = report.modelCoverage?.archivedFragmentCount, archivedCount > 0 {
                Text(RecallLocalization.both(
                    "已收起 \(archivedCount) 条零散操作记录，原始每日回顾均保留。",
                    "\(archivedCount) minor operational entries folded; original daily reviews are preserved."
                ))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            }
            if detail.supplementaryCount > 0 {
                Button {
                    materials = report
                } label: {
                    HStack(spacing: 6) {
                        Text(RecallLocalization.both(
                            "查看本期全部补充材料（\(detail.supplementaryCount) 条）",
                            "View all \(detail.supplementaryCount) supplementary notes"
                        ))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)
            }
            PeriodCognitionSectionView(report: report)
        }
    }
    @ViewBuilder private func relatedReviews(_ links: [PeriodReviewConnection]) -> some View {
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(RecallLocalization.both("与过去的关联", "Connections to past reviews"))
                    .font(.headline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(links) { link in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(link.currentTitle).font(.callout.weight(.medium))
                        if link.priorTitle != link.currentTitle {
                            Text(link.priorTitle).font(.callout).foregroundStyle(RecallPalette.secondary)
                        }
                        if let previous = link.previousStatus, let current = link.currentStatus, previous != current {
                            Text(statusTitle(previous) + " → " + statusTitle(current))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                        } else if link.previousSection != link.currentSection {
                            Text(link.previousSectionTitle + " → " + link.currentSectionTitle)
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                        }
                        Button {
                            dateFilter = nil
                            selectReport(link.priorReportID)
                        } label: {
                            Label(link.priorPeriod.compactLabel + " · " + link.priorReportTitle, systemImage: "arrow.up.left")
                        }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent)
                    }
                }
            }
        }
    }

    private func statusTitle(_ status: WorkEpisodeStatus) -> String {
        switch status {
        case .explored: RecallLocalization.both("记录线索", "Recorded")
        case .progressed: RecallLocalization.both("有进展", "Progressed")
        case .completed: RecallLocalization.both("已完成", "Completed")
        case .pending: RecallLocalization.both("待处理", "Pending")
        case .blocked: RecallLocalization.both("受阻", "Blocked")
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
            if let reason = row.decisionReason {
                Text(reason).font(.callout).foregroundStyle(RecallPalette.secondary)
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
                    Text(RecallLocalization.both("纠正", "Correct"))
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
            .textSelection(.disabled)
        }
        .textSelection(.enabled)
        .padding(.leading, 2)
        .contextMenu {
            Button(RecallLocalization.both("纠正这条内容…", "Correct this item…")) { model.summaryFeedbackTarget = .period(report, item: row.item) }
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
    @State private var full = false
    @State private var preview = ""
    @State private var renderedKey = ""
    private var previewKey: String { "\(model.todayInputsRevision)|\(model.state.cognition.revision)|\(full)|\(reportID)" }
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let reportID: UUID
    @State private var message: String?
    private var report: WeeklyReport? { model.state.weeklyReports.first { $0.id == reportID && $0.isReadable } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("复制与导出")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("下方就是将要输出的完整内容，可以先核对再用于工作汇报或分享。")) .foregroundStyle(RecallPalette.secondary)
            if report?.usesWeeklyBrief == true {
                Picker(RecallLocalization.both("内容", "Content"), selection: $full) {
                    Text(RecallLocalization.both("核心摘要", "Highlights")).tag(false)
                    Text(RecallLocalization.both("完整回顾", "Full review")).tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 300)
            }
            ScrollView {
                if renderedKey == previewKey {
                    MarkdownDocumentView(markdown: preview).textSelection(.enabled)
                        .font(.system(size: 16)).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading).padding(18)
                } else { ProgressView().controlSize(.small) }
            }.reviewSurface().clipped()
            .task(id: previewKey) {
                let token = previewKey
                let content = await model.weeklyMarkdownForExport(reportID, full: full)
                guard !Task.isCancelled, token == previewKey else { return }
                preview = content ?? RecallLocalization.both("来源已变化，请重新生成。", "Sources changed. Regenerate this review.")
                renderedKey = token
            }
            if let message { Text(message).font(.callout).foregroundStyle(RecallPalette.secondary) }
            HStack {
                Spacer()
                Button(RecallLocalization.text("复制文字")) {
                    Task {
                        if let content = await model.weeklyMarkdownForExport(reportID, full: full), content == preview, renderedKey == previewKey {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(content, forType: .string)
                            message = "已复制。"
                        } else { message = "来源已变化，未能复制。请先重新生成。" }
                    }
                }.disabled(report == nil || renderedKey != previewKey)
                Button(RecallLocalization.text("导出 Markdown")) { export() }.buttonStyle(.borderedProminent).disabled(report == nil || renderedKey != previewKey)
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
                guard let content = await model.weeklyMarkdownForExport(reportID, full: full), content == preview, renderedKey == previewKey else { message = "来源已变化，请先重新生成。"; return }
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
        let report = self.report
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = report?.items.filter { $0.memberTopicIDs == nil && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
            || $0.narrative?.summary.localizedCaseInsensitiveContains(term) == true) } ?? []
        let matchingArchived = (report?.modelCoverage?.archivedFragments ?? []).filter {
            term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
                || $0.reason.localizedCaseInsensitiveContains(term)
                || $0.quote.localizedCaseInsensitiveContains(term)
        }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(RecallLocalization.both("本期回顾的来源", "Review sources")).font(.title2.bold())
                Spacer()
                Button(RecallLocalization.text("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let report { Text(report.period.label).font(.caption).foregroundStyle(RecallPalette.secondary) }
            Text(RecallLocalization.both("这里也列出了未写入正文的记录。点击材料可核对原文。", "Includes records omitted from the review. Open an item to check its sources."))
                .foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(RecallLocalization.both("搜索标题、摘要或折叠片段", "Search titles, summaries or folded excerpts"), text: $query).textFieldStyle(.roundedBorder)
                if !self.query.isEmpty {
                    Button(RecallLocalization.both("清除搜索", "Clear search")) { self.query = "" }
                }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if report == nil { Text(RecallLocalization.text("来源已删除或更正，请重新生成后再查看。")) }
                    else if rows.isEmpty && matchingArchived.isEmpty {
                        Text(term.isEmpty ? RecallLocalization.both("本期没有可查看的材料。", "No sources available.") : RecallLocalization.text("没有匹配的材料。"))
                    }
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
                    if rows.count > limit {
                        let more = min(20, rows.count - limit)
                        Button(RecallLocalization.both("再显示 \(more) 组材料", "Show \(more) more")) { limit += more }
                    }
                        if !matchingArchived.isEmpty {
                            Divider().padding(.vertical, 6)
                            Text(RecallLocalization.both(
                                "未写入正文的片段（\(matchingArchived.count) 条）",
                                "Excerpts omitted from the review (\(matchingArchived.count))"
                            ))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RecallPalette.secondary)
                            ForEach(matchingArchived) { fragment in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(fragment.title).font(.subheadline.weight(.medium))
                                        Spacer(minLength: 8)
                                        Text(fragment.date).font(.caption).foregroundStyle(RecallPalette.secondary)
                                    }
                                    if !fragment.reason.isEmpty {
                                        Text(RecallLocalization.both("折叠原因：", "Reason: ") + fragment.reason)
                                            .font(.caption).foregroundStyle(RecallPalette.secondary)
                                    }
                                    if !fragment.quote.isEmpty {
                                        Text(fragment.quote)
                                            .font(.caption).foregroundStyle(RecallPalette.secondary)
                                            .lineLimit(3)
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .reviewSurface()
                            }
                        }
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
            HStack {
                Text(sourceIsCurrent ? item.title : RecallLocalization.both("来源已变化", "Sources changed")).font(.title2.bold())
                Spacer()
                Button(RecallLocalization.text("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if sourceIsCurrent {
                Text(RecallLocalization.both("点击记录查看原文，或在时间线查看前后记录。", "Open a record or view surrounding entries in Timeline.")).foregroundStyle(RecallPalette.secondary)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !sourceIsCurrent { Text(RecallLocalization.text("来源已删除或更正，请关闭后重新生成。")).foregroundStyle(RecallPalette.secondary) }
                    else {
                        if let interpretation = item.interpretation, interpretation.movement != .coexists {
                            Text(interpretation.sourceLabel).font(.callout.weight(.medium))
                        }
                        if let narrative = item.narrative {
                            Text(narrative.summary).textSelection(.enabled).padding(.bottom, 4)
                        }
                        ForEach((item.previous.map { [$0] } ?? []) + item.excerpts) { entry in
                            VStack(alignment: .leading, spacing: 10) {
                                Text((entry.eventTimeKnown == true ? "发生于 " : "记录于 ") + entry.date.formatted()).font(.caption).foregroundStyle(RecallPalette.secondary)
                                Text(entry.text).textSelection(.enabled)
                                ForEach(model.linkedRecords(Set(entry.sourceIDs))) { capture in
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
                                ForEach(model.linkedRecords(Set(item.nextActionSourceIDs))) { capture in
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
                    Text(RecallLocalization.both("纠正", "Correct"))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .font(RecallTypography.annotation)
            .textSelection(.disabled)
        }
        .textSelection(.enabled)
        .contextMenu {
            Button(RecallLocalization.both("纠正这条内容…", "Correct this item…")) { onFeedback(row.item) }
            Button(RecallLocalization.text("查看这条内容的来源")) { onOpenSources(row.item) }
        }
    }
}

private struct ArchivedFragmentsDisclosureView: View {
    let fragments: [ArchivedReviewFragment]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RecallPalette.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RecallLocalization.both(
                            "已收起 \(fragments.count) 条零散操作记录",
                            "\(fragments.count) minor operational entries folded"
                        ))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(RecallPalette.text)
                        Text(RecallLocalization.both(
                            "临时报错或未完成的零碎操作不占正文，原始每日回顾完整保留",
                            "Transient errors or incomplete ops kept out of the body; original daily reviews stay intact"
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
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fragments) { fragment in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(fragment.title)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(RecallPalette.text)
                                Spacer(minLength: 8)
                                Text(fragment.date)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            if !fragment.reason.isEmpty {
                                Text(RecallLocalization.both("折叠原因：", "Reason: ") + fragment.reason)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            if !fragment.quote.isEmpty {
                                Text(fragment.quote)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .background(RecallPalette.selected.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(RecallPalette.border.opacity(0.6), lineWidth: 1)
        )
    }
}

private extension PeriodInterpretation {
    var sourceLabel: String {
        let status = switch state {
        case .unfinished: RecallLocalization.both("未完成", "Unfinished")
        case .unconfirmed: RecallLocalization.both("结果未确认", "Unconfirmed")
        case .cancelled: RecallLocalization.both("已取消", "Cancelled")
        case .deferred: RecallLocalization.both("已搁置", "Deferred")
        case .closed: RecallLocalization.both("已停止跟进", "Closed")
        case .completed: RecallLocalization.both("已完成", "Completed")
        case .advancing: RecallLocalization.both("进行中", "In progress")
        case .blocked: RecallLocalization.both("受阻", "Blocked")
        }
        guard state == .completed || state == .advancing else { return status }
        let stage = switch proof {
        case .recorded: ""
        case .implemented: RecallLocalization.both("已实现", "Implemented")
        case .tested: RecallLocalization.both("测试通过", "Tested")
        case .committed: RecallLocalization.both("已提交", "Committed")
        case .released: RecallLocalization.both("已发布", "Released")
        case .accepted: RecallLocalization.both("验收通过", "Accepted")
        }
        return stage.isEmpty ? status : stage
    }
}
