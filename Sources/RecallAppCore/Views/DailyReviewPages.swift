import RecallKit
import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DailySummariesActionBar: View {
    @EnvironmentObject private var model: RecallAppModel
    @Binding var selectedID: UUID?
    @Binding var selectedDate: Date
    @Binding var hasInitializedSelection: Bool
    @Binding var isConfirmingRegeneration: Bool
    @State private var showsCalendar = false

    var body: some View {
        let snapshot = model.dailyReviewsListSnapshot()
        let resolvedID: UUID? = if hasInitializedSelection {
            selectedID.flatMap { snapshot.byID[$0] != nil ? $0 : nil }
        } else if let openID = model.dailyToOpen, snapshot.byID[openID] != nil {
            openID
        } else {
            snapshot.summaries.first?.id
        }
        let selected = resolvedID.flatMap { snapshot.byID[$0] }
        let displayDate = (!hasInitializedSelection ? selected?.day : nil) ?? selectedDate
        let modelReady = model.isDailyReviewModelAvailable

        HStack(spacing: 10) {
            Button { showsCalendar = true } label: {
                Label(displayDate.formatted(.dateTime.month().day()), systemImage: "calendar")
            }
            .popover(isPresented: $showsCalendar) {
                TimelineCalendarPopover(
                    selectedDay: displayDate,
                    reviewDays: model.isLoadingSavedState ? nil : snapshot.reviewDays,
                    recordedDays: model.isLoadingSavedState ? nil : snapshot.recordedDays
                ) { day in
                    hasInitializedSelection = true
                    selectedDate = day
                    let matchedID = snapshot.summaries.first { Calendar.current.isDate($0.day, inSameDayAs: day) }?.id
                    selectedID = matchedID
                    if let matchedID, model.dailyToOpen != matchedID {
                        model.dailyToOpen = matchedID
                    }
                    showsCalendar = false
                }
            }
            if selected != nil {
                Button(RecallLocalization.text("重新生成")) { isConfirmingRegeneration = true }
                    .buttonStyle(.bordered)
                    .disabled(model.isLoadingSavedState || model.isGeneratingDailySummary || !modelReady)
            }
        }
    }
}

struct DailySummariesView: View {
    var embedded = false
    /// Set by the review workspace so the daily/weekly switch shares this row.
    var periodBinding: Binding<Bool>? = nil
    var showsEmbeddedToolbar = true
    var dataRevision: UInt64 = 0
    var externalSelectedID: Binding<UUID?>? = nil
    var externalSelectedDate: Binding<Date>? = nil
    var externalHasInitialized: Binding<Bool>? = nil
    var externalConfirmingRegeneration: Binding<Bool>? = nil

    @EnvironmentObject private var model: RecallAppModel
    @State private var internalSelectedID: UUID?
    @State private var internalSelectedDate = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
    @State private var internalHasInitialized = false
    @State private var managing: DailySummary?
    @State private var internalConfirmingRegeneration = false
    @State private var visibleCount = 30
    /// The reading pane grows with the window. The cap keeps a line short enough to read.
    private static let readingMaxWidth: CGFloat = 1000

    private var selectedIDBinding: Binding<UUID?> { externalSelectedID ?? $internalSelectedID }
    private var selectedDateBinding: Binding<Date> { externalSelectedDate ?? $internalSelectedDate }
    private var hasInitializedBinding: Binding<Bool> { externalHasInitialized ?? $internalHasInitialized }
    private var confirmingRegenerationBinding: Binding<Bool> { externalConfirmingRegeneration ?? $internalConfirmingRegeneration }

    private func resolvedSelection(in snapshot: ReviewPresentationCache.DailyListSnapshot) -> (id: UUID?, summary: DailySummary?, date: Date) {
        if hasInitializedBinding.wrappedValue {
            if let id = selectedIDBinding.wrappedValue, let found = snapshot.byID[id] {
                return (id, found, found.day)
            }
            return (nil, nil, selectedDateBinding.wrappedValue)
        }
        if let openID = model.dailyToOpen, let found = snapshot.byID[openID] {
            return (openID, found, found.day)
        }
        if let first = snapshot.summaries.first {
            return (first.id, first, first.day)
        }
        return (nil, nil, selectedDateBinding.wrappedValue)
    }

    var body: some View {
        let _ = dataRevision
        let snapshot = model.dailyReviewsListSnapshot()
        let resolved = resolvedSelection(in: snapshot)
        let selected = resolved.summary
        let activeDate = resolved.date

        VStack(spacing: 0) {
            if embedded {
                if showsEmbeddedToolbar {
                    HStack(spacing: 16) {
                        if let periodBinding { ReviewPeriodPicker(isPeriod: periodBinding).fixedSize() }
                        Spacer()
                        DailySummariesActionBar(
                            selectedID: selectedIDBinding,
                            selectedDate: selectedDateBinding,
                            hasInitializedSelection: hasInitializedBinding,
                            isConfirmingRegeneration: confirmingRegenerationBinding
                        )
                    }.padding(.horizontal, 24).padding(.vertical, 10)
                }
            } else {
                RecallPageHeader(title: "每日回顾", subtitle: "回看一天里值得记住的事") {
                    DailySummariesActionBar(
                        selectedID: selectedIDBinding,
                        selectedDate: selectedDateBinding,
                        hasInitializedSelection: hasInitializedBinding,
                        isConfirmingRegeneration: confirmingRegenerationBinding
                    )
                }
            }

            if model.isLoadingSavedState {
                ProgressView("正在读取已保存的回顾…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    dateList(snapshot: snapshot, selectedID: resolved.id).frame(width: 214)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let task = model.dailyReviewTask(on: activeDate), task.isRunning || task.state == .failed {
                                RecallTaskStatusView(task: task, cancel: model.cancelDailyReview)
                            }
                            if let selected {
                                DailySummaryCard(
                                    summary: selected,
                                    isExpanded: true,
                                    onToggle: {},
                                    onManage: { managing = selected },
                                    onReviewInsight: { model.reviewInsight($0, rating: $1) },
                                    onUpdateRoutine: { model.updateLearnedRoutine($0, status: $1) }
                                )
                            } else {
                                let dayRecordCount = snapshot.recordCountsByDay[Calendar.current.startOfDay(for: activeDate)] ?? 0
                                let modelReady = model.isDailyReviewModelAvailable
                                VStack(spacing: 14) {
                                    Image(systemName: dayRecordCount == 0 ? "calendar.badge.minus" : "calendar")
                                        .font(.system(size: 34, weight: .light))
                                        .foregroundStyle(dayRecordCount == 0 ? RecallPalette.secondary : RecallPalette.accent)
                                    Text(dayRecordCount == 0
                                         ? RecallLocalization.both("这一天没有记录", "No records on this day")
                                         : (snapshot.summaries.isEmpty
                                            ? RecallLocalization.both("还没有每日回顾", "No daily reviews yet")
                                            : RecallLocalization.both("这一天有 \(dayRecordCount) 条记录可整理", "\(dayRecordCount) records ready for review")))
                                        .font(.headline)
                                    Text(dayRecordCount == 0
                                         ? RecallLocalization.both("当天暂无可整理的本地记录，可从右上角日历切换带标记的日期。", "No local records were saved on this day. Pick a marked day from the calendar.")
                                         : (!modelReady
                                            ? RecallLocalization.both("连接本机模型（Ollama / LM Studio，数据不出本机）或云端模型后，即可一键生成结构化每日回顾。", "Connect an on-device model (Ollama / LM Studio) or a cloud model to generate structured daily reviews.")
                                            : RecallLocalization.both("整理这一天值得记住的进展、待办和线索。", "Summarize the key progress, actions, and notes from this day.")))
                                        .foregroundStyle(RecallPalette.secondary)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: 440)
                                    if dayRecordCount > 0 {
                                        if modelReady {
                                            Button(RecallLocalization.text("生成回顾")) { model.generateDailyReview(on: activeDate) }
                                                .buttonStyle(.borderedProminent)
                                                .disabled(model.isGeneratingDailySummary)
                                        } else {
                                            Button(RecallLocalization.both("连接本机或云端模型…", "Connect local or cloud model…")) {
                                                model.showsModelConnectionSheet = true
                                            }
                                            .buttonStyle(.borderedProminent)
                                        }
                                    }
                                }.frame(maxWidth: .infinity, minHeight: 360).recallSurface()
                            }
                        }.frame(maxWidth: 900, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 24)
                            .background(RecallThinScrollerConfigurator())
                    }
                    .clipped()
                    .id(resolved.id)
                }.padding(.horizontal, 24).padding(.bottom, 16)
            }
        }
        .onAppear { openSelection(in: snapshot) }
        .onChange(of: model.dailyToOpen) { _, id in
            if let id { select(id, in: model.dailyReviewsListSnapshot()) }
        }
        .onChange(of: model.state.dailySummaries.map(\.id)) { _, _ in
            let current = model.dailyReviewsListSnapshot()
            if let id = selectedIDBinding.wrappedValue, current.byID[id] != nil { return }
            openSelection(in: current)
        }
        .onChange(of: model.navigationRevision) { _, _ in
            if case .daily(let id) = model.destination {
                select(id, in: model.dailyReviewsListSnapshot())
            }
        }
        .confirmationDialog(RecallLocalization.both("重新生成这一天的回顾？", "Regenerate this day's review?"), isPresented: confirmingRegenerationBinding, titleVisibility: .visible) {
            Button(RecallLocalization.text("重新生成")) { model.generateDailyReview(on: activeDate) }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: {
            Text(RecallLocalization.both("当前版本会保留在这份回顾的「历史版本」中，之后仍可查看。", "The current version stays under Version history, so you can still read it later."))
        }
        .sheet(item: $managing) { DailySummaryManagementSheet(summary: $0).environmentObject(model) }
    }

    private func recentMissingReviewDays(in snapshot: ReviewPresentationCache.DailyListSnapshot) -> [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let savedStarts = Set(snapshot.reviewDays.map { calendar.startOfDay(for: $0) })
        return (1...DailySummarySettings.automaticLookbackDays).compactMap { offset -> Date? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let start = calendar.startOfDay(for: day)
            guard !savedStarts.contains(start), (snapshot.recordCountsByDay[start] ?? 0) > 0 else { return nil }
            return start
        }
    }

    private func openMissingDay(_ day: Date) {
        if !hasInitializedBinding.wrappedValue { hasInitializedBinding.wrappedValue = true }
        if selectedIDBinding.wrappedValue != nil { selectedIDBinding.wrappedValue = nil }
        if selectedDateBinding.wrappedValue != day { selectedDateBinding.wrappedValue = day }
        if model.dailyToOpen != nil { model.dailyToOpen = nil }
    }

    private func dateList(snapshot: ReviewPresentationCache.DailyListSnapshot, selectedID: UUID?) -> some View {
        let summaries = snapshot.summaries
        let missingDays = recentMissingReviewDays(in: snapshot)
        // The list still scrolls, but only the reading pane shows a scroll bar. Two bars side by side
        // read as a rendering glitch.
        return ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(RecallLocalization.both("已保存 \(summaries.count) 天", "\(summaries.count) days saved"))
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary.opacity(0.85))
                    .padding(.bottom, 4)
                if !missingDays.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar.badge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(RecallPalette.warning)
                            Text(RecallLocalization.both("近 \(DailySummarySettings.automaticLookbackDays) 天有 \(missingDays.count) 天未生成", "\(missingDays.count) recent day(s) missing"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.text)
                        }
                        ForEach(missingDays, id: \.self) { day in
                            let count = snapshot.recordCountsByDay[day] ?? 0
                            let isSelected = selectedID == nil && Calendar.current.isDate(selectedDateBinding.wrappedValue, inSameDayAs: day)
                            Button {
                                openMissingDay(day)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(day.formatted(.dateTime.month().day().weekday()))
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.text)
                                        .lineLimit(1)
                                    Text(RecallLocalization.both("\(count) 条记录", "\(count) records"))
                                        .font(.caption2)
                                        .foregroundStyle(RecallPalette.secondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(isSelected ? RecallPalette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if model.isDailyReviewModelAvailable {
                            Button(RecallLocalization.both("一键补齐", "Generate all")) {
                                model.generateMissingDailyReviews(on: missingDays)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.isGeneratingDailySummary)
                            .padding(.top, 2)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RecallPalette.warning.opacity(0.35), lineWidth: 1))
                    .padding(.bottom, 4)
                }
                ForEach(summaries.prefix(visibleCount)) { summary in
                    let meta = snapshot.rowMeta[summary.id]
                    RecallListChoice(
                        title: meta?.title ?? summary.day.formatted(.dateTime.month().day().weekday()),
                        detail: meta?.keywords ?? "查看当天回顾",
                        selected: selectedID == summary.id,
                        plain: true
                    ) { select(summary.id, in: snapshot) }
                }
                if summaries.count > visibleCount { Button(RecallLocalization.text("更早的回顾")) { visibleCount += 30 }.padding(.vertical, 8) }
            }
        }
        .clipped()
    }

    private func select(_ id: UUID, in snapshot: ReviewPresentationCache.DailyListSnapshot) {
        guard let index = snapshot.indexByID[id], let item = snapshot.byID[id] else { return }
        if !hasInitializedBinding.wrappedValue { hasInitializedBinding.wrappedValue = true }
        if selectedIDBinding.wrappedValue != id { selectedIDBinding.wrappedValue = id }
        if selectedDateBinding.wrappedValue != item.day { selectedDateBinding.wrappedValue = item.day }
        if model.dailyToOpen != id { model.dailyToOpen = id }
        if visibleCount < index + 1 { visibleCount = index + 1 }
    }

    private func openSelection(in snapshot: ReviewPresentationCache.DailyListSnapshot) {
        if let id = model.dailyToOpen, snapshot.byID[id] != nil {
            select(id, in: snapshot)
        } else if let id = snapshot.summaries.first?.id {
            select(id, in: snapshot)
        } else {
            if !hasInitializedBinding.wrappedValue { hasInitializedBinding.wrappedValue = true }
            if selectedIDBinding.wrappedValue != nil { selectedIDBinding.wrappedValue = nil }
        }
    }
}

/// Synthetic calendar-only layouts use the same saved-day projection as the daily page.
struct DailyReviewCalendarPreview: View {
    @EnvironmentObject private var model: RecallAppModel
    var missingSelection = false
    var empty = false
    var body: some View {
        TimelineCalendarPopover(selectedDay: missingSelection || empty
            ? Calendar.current.date(byAdding: .day, value: -7, to: .now)!
            : model.state.dailySummaries.first?.day ?? .now,
            reviewDays: empty ? [] : Set(model.state.dailySummaries.map(\.day))) { _ in }
            .padding(24)
    }
}

private struct DailySummaryCard: View {
    let summary: DailySummary
    let isExpanded: Bool
    let onToggle: () -> Void
    let onManage: () -> Void
    let onReviewInsight: (PersonalInsight, InsightFeedbackRating) -> Void
    let onUpdateRoutine: (LearnedRoutine, LearnedRoutineStatus) -> Void

    private var displayContent: String {
        if !summary.items.isEmpty {
            return DailySummaryItemParser.markdown(from: summary.items)
        }
        guard summary.generationKind == .cloud else {
            return DailySummaryContentFormatter.normalizingSelfReference(
                in: DailySummaryContentFormatter.removingCitationMarkers(from: summary.content)
            )
        }
        let todoActions = summary.todos.map(\.title)
        let briefingActions = summary.briefing?.nextActions.map { "\($0.title)：\($0.detail)" } ?? []
        return DailySummaryContentFormatter.normalizingSelfReference(
            in: DailySummaryContentFormatter.normalizingNextActionSection(
                in: summary.content,
                fallbackActions: todoActions + briefingActions
            )
        )
    }

    private var preview: String {
        if summary.generationKind == .localFallback, let briefing = summary.briefing {
            return DailySummaryContentFormatter.normalizingSelfReference(
                in: DailySummaryContentFormatter.removingCitationMarkers(from: briefing.headline)
            )
        }
        if let overview = summary.modelOverview, !overview.isEmpty {
            return DailySummaryContentFormatter.cleanDisplayText(overview)
        }
        let text = displayContent
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .prefix(3)
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        return text.isEmpty ? "这条总结暂无可预览内容。" : text
    }

    var body: some View {
        let detail = isExpanded ? model.dailySummaryDetailSnapshot(for: summary) : nil
        VStack(alignment: .leading, spacing: isExpanded ? 15 : 9) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(detail?.dayTitle ?? summary.day.formatted(.dateTime.month().day().weekday())).font(.system(size: 20, weight: .semibold))
                    Text(detail?.updatedStamp ?? (RecallLocalization.text("更新于 ") + summary.createdAt.formatted(date: .omitted, time: .shortened) + " · " + RecallLocalization.text("已保存")))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    copyMarkdown(detail: detail)
                } label: {
                    Label(RecallLocalization.both("复制", "Copy"), systemImage: "doc.on.doc")
                }
                .help(RecallLocalization.both("复制当天回顾的 Markdown 全文", "Copy this daily review as Markdown"))
                Button { model.summaryFeedbackTarget = .daily(summary) } label: {
                    Label(RecallLocalization.text("纠正回顾"), systemImage: "square.and.pencil")
                }.help(RecallLocalization.text("说明遗漏或不准确的地方，对这整篇回顾进行纠正"))
                Menu {
                    Button(RecallLocalization.text("管理这份回顾"), action: onManage)
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("更多回顾操作")
            }
            if isExpanded {
                Divider()
                if let uncovered = detail?.uncoveredCaptureCount, uncovered > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .foregroundStyle(RecallPalette.accent)
                        Text(RecallLocalization.both(
                            "当天新增了 \(uncovered) 条记录尚未纳入这份回顾",
                            "\(uncovered) newer records from this day are not in this review yet"
                        ))
                            .font(.callout)
                            .foregroundStyle(RecallPalette.text.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(RecallLocalization.both("更新回顾", "Update review")) {
                            model.generateDailyReview(on: summary.day)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(model.isGeneratingDailySummary || !model.isDailyReviewModelAvailable)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RecallPalette.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                }
                if let overview = detail?.cleanedOverview {
                    DailyOverviewCard(
                        overview: overview,
                        coverageNotice: summary.modelCoverage?.notice
                    )
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                }
                if !summary.items.isEmpty {
                    DailyReviewContentView(
                        summary: summary,
                        snapshot: detail,
                        showsCoverageNotice: detail?.cleanedOverview == nil
                    )
                } else if summary.generationKind == .cloud {
                    MarkdownDocumentView(markdown: displayContent)
                        .textSelection(.enabled)
                } else if let briefing = summary.briefing {
                    DailyBriefingView(
                        briefing: briefing,
                        feedback: summaryFeedback,
                        routineStates: routineStates,
                        onReviewInsight: onReviewInsight,
                        onUpdateRoutine: onUpdateRoutine
                    )
                } else {
                    MarkdownDocumentView(markdown: displayContent)
                        .textSelection(.enabled)
                }
                SummaryFeedbackFooter(reportID: summary.id, showsFeedbackButton: false, showsHistoryButton: false) {
                    .daily(summary)
                }
            } else {
                Text(preview)
                    .font(.system(size: 15))
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(2)
                    .padding(.leading, 34)
            }
        }
        .padding(isExpanded ? 24 : 15)
        .recallReviewCardSurface()
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    @EnvironmentObject private var model: RecallAppModel

    private var summaryFeedback: [UUID: InsightFeedbackRating] {
        Dictionary(uniqueKeysWithValues: model.state.insightFeedback.map { ($0.insightID, $0.rating) })
    }

    private var routineStates: [UUID: LearnedRoutineStatus] {
        Dictionary(uniqueKeysWithValues: model.state.learnedRoutines.map { ($0.id, $0.status) })
    }

    private var activeActionCount: Int {
        summary.todos.filter { $0.status == .pending || $0.status == .inProgress }.count
    }

    private func copyMarkdown(detail: ReviewPresentationCache.DailyDetailSnapshot?) {
        let heading = "# " + (detail?.dayTitle ?? summary.day.formatted(.dateTime.month().day().weekday()))
        let body = summary.modelCoverage == nil
            ? displayContent
            : DailySummaryItemParser.reviewedMarkdown(from: summary.items)
        var parts = [heading]
        if let overview = detail?.cleanedOverview, !overview.isEmpty {
            parts.append(overview)
        }
        if !body.isEmpty {
            parts.append(body)
        }
        let markdown = parts.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        model.noticeMessage = RecallLocalization.both("已复制当天回顾", "Copied daily review")
    }
}

private struct DailyOverviewCard: View {
    let overview: String
    let coverageNotice: String?

    private var bulletPoints: [String] {
        let chunks = overview.split { $0 == "；" || $0 == ";" }.map { chunk -> String in
            var text = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            while text.last == "。" || text.last == "." { text.removeLast() }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        return chunks.count >= 2 ? chunks : []
    }

    var body: some View {
        let points = bulletPoints
        VStack(alignment: .leading, spacing: 9) {
            Text(RecallLocalization.text("当天概览"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.accent)
            if !points.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("·")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(RecallPalette.accent.opacity(0.75))
                            Text(point)
                                .font(.system(size: 14))
                                .lineSpacing(5)
                                .foregroundStyle(RecallPalette.text.opacity(0.92))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .textSelection(.enabled)
            } else {
                Text(overview)
                    .font(.system(size: 14))
                    .lineSpacing(6)
                    .foregroundStyle(RecallPalette.text.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let coverageNotice, !coverageNotice.isEmpty {
                Divider().opacity(0.55)
                Label(RecallLocalization.text(coverageNotice), systemImage: "info.circle")
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(RecallPalette.accent)
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 1)
                .allowsHitTesting(false)
        }
    }
}

private struct DailySummaryManagementSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let summary: DailySummary
    @State private var pendingForgetItem: DailySummaryItem?
    @State private var isConfirmingSummaryDeletion = false
    @State private var sourceItem: DailySummaryItem?

    private var currentSummary: DailySummary {
        model.state.dailySummaries.first(where: { $0.id == summary.id }) ?? summary
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title2)
                    .foregroundStyle(RecallPalette.onAccent)
                    .frame(width: 46, height: 46)
                    .background(RecallPalette.accent, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecallLocalization.text("管理每日回顾"))
                        .font(.title2.weight(.semibold))
                    Text(summary.day.formatted(.dateTime.year().month().day().weekday()))
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(RecallLocalization.text("完成")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(24)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(DailySummarySection.displaySections) { section in
                        let sectionItems = currentSummary.items.filter { $0.section == section }
                        if !sectionItems.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(section.title, systemImage: section.systemImage)
                                    .font(.headline)
                                ForEach(sectionItems) { item in
                                    HStack(alignment: .top, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title).font(.system(size: 15, weight: .semibold))
                                            if !item.detail.isEmpty, item.detail != item.title {
                                                Text(item.detail).font(.system(size: 14)).foregroundStyle(RecallPalette.secondary).lineLimit(3)
                                            }
                                            Label("关联 \(item.evidenceIDs.count) 条原始记忆", systemImage: "link")
                                                .font(.caption)
                                                .foregroundStyle(RecallPalette.secondary)
                                        }
                                        Spacer()
                                        Button {
                                            sourceItem = item
                                        } label: {
                                            Label(RecallLocalization.text("来源"), systemImage: "link")
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(item.evidenceIDs.isEmpty)
                                        Menu {
                                            Button(RecallLocalization.text("只删除这条总结内容")) {
                                                model.removeSummaryItem(item, from: currentSummary, reason: .noLongerNeeded)
                                            }
                                            Button(RecallLocalization.text("连同原始记录一起删除…"), role: .destructive) {
                                                pendingForgetItem = item
                                            }
                                        } label: {
                                            Label(RecallLocalization.text("处理"), systemImage: "ellipsis.circle")
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                    }
                                    .padding(14)
                                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
                                }
                            }
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(RecallLocalization.text("只删除这份总结")).font(.headline)
                            Text(RecallLocalization.text("原始记录会保留，之后仍可重新生成。"))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer()
                        Button(RecallLocalization.text("删除总结"), role: .destructive) { isConfirmingSummaryDeletion = true }
                            .buttonStyle(.bordered)
                    }
                    .padding(16)
                    .background(RecallPalette.danger.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(RecallPalette.danger.opacity(0.18), lineWidth: 1))
                }
                .padding(24)
            }
        }
        .frame(width: 760, height: 720)
        .sheet(item: $sourceItem) { item in
            DailyEvidenceSheet(
                title: item.title,
                quotes: item.knowledge?.quotes ?? [],
                captures: model.state.captures.filter { item.evidenceIDs.contains($0.id) }
            ) { capture in
                sourceItem = nil
                dismiss()
                DispatchQueue.main.async { model.sourceToOpen = capture }
            }
        }
        .sheet(item: $pendingForgetItem) { item in
            SummarySourceDeletionSheet(
                item: item,
                sourceCount: item.evidenceIDs.isEmpty ? currentSummary.sourceCaptureIDs.count : item.evidenceIDs.count
            ) { reason, suppressSimilar in
                model.forgetSources(
                    for: item,
                    in: currentSummary,
                    reason: reason,
                    suppressSimilar: suppressSimilar
                )
            }
        }
        .confirmationDialog("只删除这份总结？", isPresented: $isConfirmingSummaryDeletion) {
            Button(RecallLocalization.text("删除总结"), role: .destructive) {
                model.deleteDailySummary(currentSummary)
                dismiss()
            }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: {
            Text(RecallLocalization.text("原始记录不会被删除，可在 7 天内从最近删除恢复总结。"))
        }
    }
}

private struct SummarySourceDeletionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: DailySummaryItem
    let sourceCount: Int
    let onConfirm: (MemoryDeletionReason, Bool) -> Void
    @State private var reason: MemoryDeletionReason = .noLongerNeeded
    @State private var suppressSimilar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "trash.slash.fill")
                    .font(.title2)
                    .foregroundStyle(RecallPalette.warning)
                    .frame(width: 48, height: 48)
                    .background(RecallPalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecallLocalization.text("删除内容和原始记录？"))
                        .font(.title2.weight(.semibold))
                    Text(item.title)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("本次会删除 \(sourceCount) 条来源记录", systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                Text(RecallLocalization.text("相关内容会退出时间线、搜索、问一问和派生提醒，并在“最近删除”中保留 7 天。"))
                    .foregroundStyle(RecallPalette.secondary)
            }
            .padding(16)
            .background(RecallPalette.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))

            Picker(RecallLocalization.text("为什么删除（仅用于本机整理）"), selection: $reason) {
                ForEach(MemoryDeletionReason.allCases) { Text($0.title).tag($0) }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(RecallLocalization.text("以后不再记录类似内容"), isOn: $suppressSimilar)
                Text(RecallLocalization.text("可选。它只影响之后的新采集，不会改变本次删除的内容和范围；过滤规则可在“设置”中移除。"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }

            HStack {
                Button(RecallLocalization.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(RecallLocalization.text("删除内容和原始记录"), role: .destructive) {
                    onConfirm(reason, suppressSimilar)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(26)
        .frame(width: 590)
    }
}

private struct DailyBriefingView: View {
    let briefing: DailyBriefing
    let feedback: [UUID: InsightFeedbackRating]
    let routineStates: [UUID: LearnedRoutineStatus]
    let onReviewInsight: (PersonalInsight, InsightFeedbackRating) -> Void
    let onUpdateRoutine: (LearnedRoutine, LearnedRoutineStatus) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "scope")
                    .font(.title2)
                    .foregroundStyle(RecallPalette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecallLocalization.text("当天进展")).font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.secondary)
                    Text(clean(briefing.headline)).font(.system(size: 15, weight: .semibold))
                }
            }
            if !briefing.progress.isEmpty {
                briefingSection("具体进展", icon: "checkmark.seal.fill", color: RecallPalette.accent, items: briefing.progress, empty: "")
            }
            if !actionItems.isEmpty {
                briefingSection("接下来要处理", icon: "checklist", color: RecallPalette.warning, items: actionItems, empty: "")
            }

            let visibleInsights = briefing.insights.filter { $0.confidence >= 0.75 }
            if !visibleInsights.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionTitle("值得留意", icon: "sparkles", color: RecallPalette.accent)
                    ForEach(visibleInsights) { insight in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(clean(insight.title))
                                .font(.system(size: 15, weight: .semibold))
                            Text(clean(insight.detail)).font(.system(size: 15)).foregroundStyle(RecallPalette.secondary)
                            if let recommendation = insight.recommendation {
                                Label(clean(recommendation), systemImage: "arrow.right.circle.fill")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(RecallPalette.accent)
                            }
                            insightFeedbackControls(insight)
                        }
                        .padding(12)
                        .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            routineReview
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func briefingSection(_ title: String, icon: String, color: Color, items: [BriefingItem], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title, icon: icon, color: color)
            if items.isEmpty {
                Text(empty).font(.system(size: 15)).foregroundStyle(RecallPalette.secondary)
            } else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clean(item.title)).font(.system(size: 15, weight: .semibold))
                        Text(clean(item.detail)).font(.system(size: 15)).foregroundStyle(RecallPalette.secondary)
                    }
                    .padding(.leading, 2)
                }
            }
        }
    }

    private func sectionTitle(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
    }

    private var actionItems: [BriefingItem] {
        var seen: Set<String> = []
        return (briefing.openLoops + briefing.nextActions).filter { item in
            let key = "\(item.title)\(item.detail)"
                .replacingOccurrences(of: #"[\s\p{P}\p{S}]+"#, with: "", options: .regularExpression)
                .lowercased()
            return seen.insert(key).inserted
        }
    }

    @ViewBuilder
    private func insightFeedbackControls(_ insight: PersonalInsight) -> some View {
        if let rating = feedback[insight.id] {
            Label(feedbackTitle(rating), systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(RecallPalette.secondary)
        } else {
            // One tap for "this is wrong" is all most people give; it still feeds the same suppression rule.
            Button { onReviewInsight(insight, .inaccurate) } label: {
                Label(RecallLocalization.both("不准确", "Not accurate"), systemImage: "hand.thumbsdown")
            }.help(RecallLocalization.both("标记后，同类判断会减少出现", "Similar insights will appear less often"))
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }

    @ViewBuilder
    private var routineReview: some View {
        if !briefing.routineCandidates.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                sectionTitle("可学习的个人规则", icon: "wand.and.stars", color: RecallPalette.accent)
                ForEach(briefing.routineCandidates) { routine in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(clean(routine.title)).font(.system(size: 15, weight: .semibold))
                            Text(clean("\(routine.trigger)，\(routine.suggestedAction)")).font(.system(size: 15)).foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer()
                        let status = routineStates[routine.id] ?? routine.status
                        if status == .proposed {
                            Button(RecallLocalization.text("启用")) { onUpdateRoutine(routine, .enabled) }
                            Button(RecallLocalization.text("忽略")) { onUpdateRoutine(routine, .dismissed) }
                        } else {
                            Text(status == .enabled ? "已启用" : "已忽略").font(.caption).foregroundStyle(RecallPalette.secondary)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(12)
            .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func feedbackTitle(_ rating: InsightFeedbackRating) -> String {
        switch rating {
        case .accurate: "已反馈：准确"
        case .partiallyAccurate: "已反馈：部分准确"
        case .inaccurate: "已反馈：不准确"
        case .acted: "已反馈：已采取行动"
        case .dismissed: "已忽略"
        }
    }

    private func clean(_ text: String) -> String {
        DailySummaryContentFormatter.normalizingSelfReference(
            in: DailySummaryContentFormatter.removingCitationMarkers(from: text)
        )
    }
}

struct MarkdownDocumentView: View {
    private enum Block {
        case heading(level: Int, text: String)
        case unorderedList(text: String)
        case orderedList(marker: String, text: String)
        case divider
        case paragraph(text: String)
        case spacer
    }

    let markdown: String

    private var blocks: [Block] {
        markdown
            .components(separatedBy: .newlines)
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { return .spacer }
                if trimmed == "---" || trimmed == "***" || trimmed == "___" { return .divider }
                if trimmed.hasPrefix("### ") { return .heading(level: 3, text: String(trimmed.dropFirst(4))) }
                if trimmed.hasPrefix("## ") { return .heading(level: 2, text: String(trimmed.dropFirst(3))) }
                if trimmed.hasPrefix("# ") { return .heading(level: 1, text: String(trimmed.dropFirst(2))) }
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                    return .unorderedList(text: String(trimmed.dropFirst(2)))
                }
                if let ordered = orderedListParts(from: trimmed) {
                    return .orderedList(marker: ordered.marker, text: ordered.text)
                }
                return .paragraph(text: trimmed)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case let .heading(level, text):
                    inlineText(text)
                        .font(headingFont(for: level))
                        .padding(.top, level == 1 ? 8 : 4)
                case let .unorderedList(text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").font(.system(size: 15, weight: .bold))
                        inlineText(text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)
                case let .orderedList(marker, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).font(.system(size: 15, weight: .semibold)).foregroundStyle(RecallPalette.secondary)
                        inlineText(text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 4)
                case .divider:
                    Divider().padding(.vertical, 4)
                case let .paragraph(text):
                    inlineText(text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .spacer:
                    Spacer().frame(height: 4)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func inlineText(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let attributed = try? AttributedString(markdown: text, options: options) else {
            return Text(text).font(.system(size: 15))
        }
        return Text(attributed).font(.system(size: 15))
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: .title2.weight(.bold)
        case 2: .title3.weight(.bold)
        default: .system(size: 15, weight: .semibold)
        }
    }

    private func orderedListParts(from line: String) -> (marker: String, text: String)? {
        guard let dot = line.firstIndex(of: ".") else { return nil }
        let markerDigits = line[..<dot]
        guard !markerDigits.isEmpty, markerDigits.allSatisfy(\.isNumber) else { return nil }
        let contentStart = line.index(after: dot)
        guard contentStart < line.endIndex, line[contentStart] == " " else { return nil }
        let textStart = line.index(after: contentStart)
        return (marker: "\(markerDigits).", text: String(line[textStart...]))
    }
}


