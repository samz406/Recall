import SwiftUI
import RecallKit

struct DailyEvidenceTopic {
    let name: String
    let detail: String
}

private struct DailyEvidenceInspection: Identifiable {
    let id = UUID()
    let title: String
    let quotes: [String]
    let sourceIDs: [UUID]
    var topic: DailyEvidenceTopic? = nil
}

/// The report is read and corrected as one document. Rows only expose real actions.
struct DailyReviewContentView: View {
    @EnvironmentObject private var model: RecallAppModel
    let summary: DailySummary
    var snapshot: ReviewPresentationCache.DailyDetailSnapshot? = nil
    var showsCoverageNotice = true
    @State private var pendingCorrection: (evidenceIDs: [UUID], kind: MatterCorrectionKind)?
    @State private var inspectingEvidence: DailyEvidenceInspection?
    /// Direct daily reviews already cap featured highlights at 7; only collapse
    /// unusually long legacy or edited sections so overview items stay visible.
    @State private var expandedGroups: Set<String> = []
    static let visiblePerSection = 7

    var body: some View {
        let prepared = snapshot ?? model.dailySummaryDetailSnapshot(for: summary)
        let completed = prepared.completedActions
        let extraLedger = prepared.additionalLedgerEntries
        VStack(alignment: .leading, spacing: 24) {
            if let message = model.dailyReviewActionMessages[summary.id] {
                Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if showsCoverageNotice, let notice = summary.modelCoverage?.notice {
                Label(RecallLocalization.text(notice), systemImage: "info.circle")
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
            }
            if summary.formatVersion != 2 {
                Text(RecallLocalization.text("这份回顾使用较早的整理规则，可以重新生成；原版本会保留。"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            if !prepared.hasRows && completed.isEmpty { Text(RecallLocalization.text("这一天暂无可以可靠整理的内容，原始记录仍可在时间线查看。")) }
            ForEach(displayGroups(prepared.rowsBySection)) { group in
                let sectionRows = group.rows
                if !sectionRows.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        sectionHeading(group, count: sectionRows.count)
                        let expanded = expandedGroups.contains(group.id)
                        let visible = expanded ? sectionRows : Array(sectionRows.prefix(Self.visiblePerSection))
                        VStack(alignment: .leading, spacing: 16) {
                            // A hairline between items gives the eye a stopping point;
                            // spacing alone made long items run together.
                            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { Divider().opacity(0.45) }
                                itemRow(
                                    item,
                                    highlighted: prepared.highlightedDetails[item.id],
                                    liveSourceCount: prepared.liveEvidenceCounts[item.id] ?? 0
                                )
                            }
                            if sectionRows.count > Self.visiblePerSection {
                                let remaining = sectionRows.count - Self.visiblePerSection
                                let sectionName = group.title
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if expanded { expandedGroups.remove(group.id) } else { expandedGroups.insert(group.id) }
                                    }
                                } label: {
                                    Label(
                                        expanded
                                            ? RecallLocalization.both("收起部分\(sectionName)", "Show fewer")
                                            : RecallLocalization.both("展开其余 \(remaining) 条\(sectionName)", "Show \(remaining) more"),
                                        systemImage: expanded ? "chevron.up" : "chevron.down"
                                    )
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(RecallPalette.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(RecallPalette.border.opacity(0.75))
                                .frame(width: 1.5)
                                .padding(.vertical, 3)
                                .allowsHitTesting(false)
                        }
                        .padding(.leading, 8)
                    }
                }
            }
            if !extraLedger.isEmpty {
                DailySupplementaryLedgerCard(
                    entries: extraLedger,
                    highlightedDetails: prepared.highlightedDetails,
                    liveCaptureIDs: model.dailyReviewsListSnapshot().liveCaptureIDs,
                    resolveTopicFileID: { model.resolveTopicFileID(topicID: $0, topicName: $1) },
                    onOpenTopic: { model.destination = .topic($0) },
                    onInspectEvidence: { inspectingEvidence = $0 },
                    onFeedbackSummary: { model.summaryFeedbackTarget = .daily(summary) },
                    onExcludeSources: { ids, kind in pendingCorrection = (ids, kind) }
                )
            }
            if !completed.isEmpty {
                DisclosureGroup(RecallLocalization.both("已完成待办（\(completed.count)）", "Completed actions (\(completed.count))")) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(completed) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    DailyItemTitleText(title: item.title, kind: item.knowledge?.kind, detail: item.detail, size: 15)
                                    Spacer(minLength: 8)
                                    RecallStatusBadge(title: RecallLocalization.text("已完成"), tone: .accent, compact: true).fixedSize()
                                }
                                if !item.detail.isEmpty {
                                    Text(prepared.highlightedDetails[item.id] ?? ReviewTextHighlight.attributed(item.detail))
                                        .font(.system(size: 14)).lineSpacing(5)
                                        .foregroundStyle(RecallPalette.secondary)
                                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                }
                            }
                        }
                    }.padding(.top, 10)
                }.font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if let versions = summary.versions, !versions.isEmpty {
                DisclosureGroup("历史版本（\(versions.count)）") {
                    ForEach(versions) { version in
                        DisclosureGroup(version.createdAt.formatted()) {
                            MarkdownDocumentView(markdown: DailySummaryItemParser.markdown(from: version.items))
                                .font(RecallTypography.body).textSelection(.enabled).padding(.vertical, 12)
                        }.padding(.vertical, 8)
                    }
                }.font(.callout).foregroundStyle(RecallPalette.secondary)
            }
        }
        .sheet(item: $inspectingEvidence) { target in
            let sourceIDs = Set(target.sourceIDs)
            let excludedApps = model.state.privacy.excludedBundleIdentifiers
            let excludedIDs = Set(model.state.matterCorrections
                .filter { $0.kind == .notMine || $0.kind == .inaccurate }
                .flatMap(\.evidenceIDs))
            let captures = model.state.captures.filter {
                sourceIDs.contains($0.id) && !excludedIDs.contains($0.id)
                    && !excludedApps.contains($0.sourceBundleIdentifier ?? "")
            }
            DailyEvidenceSheet(
                title: target.title,
                quotes: captures.count == sourceIDs.count ? target.quotes : [],
                captures: captures,
                topic: target.topic
            ) { capture in
                inspectingEvidence = nil
                DispatchQueue.main.async { model.sourceToOpen = capture }
            }
        }
        .confirmationDialog(
            RecallLocalization.both("确认排除相关来源记录？", "Exclude source records?"),
            isPresented: Binding(get: { pendingCorrection != nil }, set: { if !$0 { pendingCorrection = nil } }),
            titleVisibility: .visible
        ) {
            Button(RecallLocalization.both("确认排除", "Exclude"), role: .destructive) {
                if let pending = pendingCorrection { model.correctMatter(MatterCorrection(evidenceIDs: pending.evidenceIDs, kind: pending.kind)) }
                pendingCorrection = nil
            }
            Button(RecallLocalization.text("取消"), role: .cancel) { pendingCorrection = nil }
        } message: {
            Text(model.isDailyReviewModelAvailable
                 ? RecallLocalization.both("该内容的来源记录将不再用于分析；如当天还有其他记录，会自动重新生成这份回顾。原始记录仍保留。", "The source records will be excluded from analysis, and this day's review will regenerate automatically if other records remain. Original records are kept.")
                 : RecallLocalization.both("该内容的来源记录将不再用于分析；连接模型后可手动重新生成当天回顾。原始记录仍保留。", "The source records will be excluded from analysis. Connect a model to regenerate this day's review. Original records are kept."))
        }
    }

    /// A display group is a stored section, except that blocked progress rows form their own group.
    private struct DisplayGroup: Identifiable {
        let id: String
        let section: DailySummarySection
        let title: String
        let systemImage: String
        let isWarning: Bool
        let rows: [DailySummaryItem]
    }

    private func sectionTitle(_ section: DailySummarySection) -> String {
        RecallLocalization.text(section == .progress ? "主线进展" : (section == .insights ? "值得留意" : "接下来要处理"))
    }

    private func displayGroups(_ rowsBySection: [DailySummarySection: [DailySummaryItem]]) -> [DisplayGroup] {
        var groups: [DisplayGroup] = []
        for section in DailySummarySection.displaySections {
            let rows = rowsBySection[section] ?? []
            if section == .progress {
                let split = DailyReviewPresentation.splittingUnresolved(rows.map { DailyReviewPresentation.resolvingStatus($0, in: model.state) })
                groups.append(DisplayGroup(id: "progress", section: .progress, title: sectionTitle(.progress),
                    systemImage: section.systemImage, isWarning: false, rows: split.progress))
                groups.append(DisplayGroup(id: "unresolved", section: .progress, title: RecallLocalization.text("尚未解决"),
                    systemImage: "exclamationmark.circle", isWarning: true, rows: split.unresolved))
            } else {
                groups.append(DisplayGroup(id: section.rawValue, section: section, title: sectionTitle(section),
                    systemImage: section.systemImage, isWarning: section == .actions, rows: rows))
            }
        }
        return groups
    }

    private func sectionHeading(_ group: DisplayGroup, count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: group.systemImage).font(.system(size: 16, weight: .medium))
                .foregroundStyle(group.isWarning ? RecallPalette.warning : RecallPalette.accent).frame(width: 18)
            Text(group.title)
                .font(.system(size: 16.5, weight: .semibold)).foregroundStyle(RecallPalette.text)
            if count > 1 {
                Text(RecallLocalization.both("\(count) 项", "\(count)"))
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }.accessibilityAddTraits(.isHeader)
    }

    private func itemRow(_ original: DailySummaryItem, highlighted: AttributedString?, liveSourceCount: Int) -> some View {
        // The badge shows the status the user would call true: a manual "done" wins over the model's guess.
        let manual = DailyReviewPresentation.manualCompletions(for: original, in: model.state)
        let item = DailyReviewPresentation.resolvingStatus(original, in: model.state)
        let isProgress = original.section.canonical == .progress
        let canMarkDone = isProgress && manual.isEmpty && original.knowledge?.status != "completed"
        let action = DailyReviewPresentation.action(for: item, in: summary)
        let reminder = action.flatMap { DailyReviewPresentation.reminder(for: $0, item: item, in: model.state) }
        let topicName = item.knowledge?.topic?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topicFileID = model.resolveTopicFileID(topicID: item.knowledge?.topicID, topicName: topicName)
        return DailySummaryItemRow(
            item: item,
            highlighted: highlighted,
            liveSourceCount: liveSourceCount,
            action: action,
            reminder: reminder,
            topicName: topicName,
            topicFileID: topicFileID,
            isCompletingAction: model.completingSummaryActionIDs.contains(item.id),
            onAddToToday: { model.addActionToToday($0) },
            onPrepareReminder: { action in
                model.prepareReminder(
                    title: item.title,
                    detail: item.detail,
                    sourceIDs: Array(Set(action.sourceCaptureIDs + item.evidenceIDs)),
                    candidateID: action.id
                )
            },
            onCompleteAction: { Task { await model.completeSummaryAction(item, summary: summary) } },
            onOpenTopic: { model.destination = .topic($0) },
            onInspectEvidence: { inspectingEvidence = $0 },
            onFeedback: { model.summaryFeedbackTarget = .daily(summary, item: item) },
            onExcludeSources: { kind in pendingCorrection = (item.evidenceIDs, kind) },
            onMarkDone: canMarkDone ? { model.markDailyItemDone(item) } : nil,
            onUndoDone: isProgress && !manual.isEmpty ? { model.undoDailyItemDone(manual) } : nil
        )
    }
}

private struct DailyItemTitleText: View {
    let title: String
    let kind: DailyItemKind?
    let detail: String
    var size: CGFloat = 15.5

    var body: some View {
        Text(DailySummaryContentFormatter.dailyDisplayTitle(title, kind: kind, detail: detail))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(RecallPalette.text)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private struct DailyItemMetadataBadge: View {
    let status: String?
    let kind: DailyItemKind?

    private var resolved: (title: String, tone: RecallStatusTone)? {
        switch status {
        case "completed": return ("已完成", .accent)
        case "inProgress": return ("进行中", .accent)
        case "blocked": return ("受阻", .warning)
        case "pending": return ("待处理", .warning)
        default: break
        }
        switch kind {
        case .reference: return (RecallLocalization.both("参考资料", "Reference"), .neutral)
        case .preference: return (RecallLocalization.both("个人偏好", "Preference"), .neutral)
        case .agreement: return (RecallLocalization.both("个人原则", "Principle"), .neutral)
        case .person: return (RecallLocalization.both("人物线索", "Person"), .neutral)
        case .matter, .none: return nil
        }
    }

    var body: some View {
        if let resolved {
            RecallStatusBadge(title: RecallLocalization.text(resolved.title), tone: resolved.tone, compact: true)
                .fixedSize()
        }
    }
}

private struct DailyTopicPillButton: View {
    let name: String
    let fileID: String?
    let onOpenTopic: (String) -> Void
    let onFallback: () -> Void

    var body: some View {
        Button {
            if let fileID {
                onOpenTopic(fileID)
            } else {
                onFallback()
            }
        } label: {
            Label(name, systemImage: "folder")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(RecallPalette.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(fileID == nil
              ? RecallLocalization.both("查看当天条目与来源", "View this day's entry and sources")
              : RecallLocalization.both("打开所属主题详情", "Open topic details"))
    }
}

/// Isolated row view so hover-revealed secondary actions never invalidate sibling rows.
private struct DailySummaryItemRow: View {
    let item: DailySummaryItem
    let highlighted: AttributedString?
    let liveSourceCount: Int
    let action: DailySummaryTodo?
    let reminder: ReminderCandidate?
    let topicName: String?
    let topicFileID: String?
    let isCompletingAction: Bool
    let onAddToToday: (UUID) -> Void
    let onPrepareReminder: (DailySummaryTodo) -> Void
    let onCompleteAction: () -> Void
    let onOpenTopic: (String) -> Void
    let onInspectEvidence: (DailyEvidenceInspection) -> Void
    let onFeedback: () -> Void
    let onExcludeSources: (MatterCorrectionKind) -> Void
    /// nil when the item cannot be marked done here: it is already done, or it is an action (which has its own button).
    var onMarkDone: (() -> Void)? = nil
    /// Set when the user marked this item done by hand, so the same menu can take it back.
    var onUndoDone: (() -> Void)? = nil
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The status chip is pinned to the trailing edge so a long title wraps
            // underneath it instead of pushing it onto its own broken line.
            HStack(alignment: .center, spacing: 10) {
                DailyItemTitleText(title: item.title, kind: item.knowledge?.kind, detail: item.detail)
                Spacer(minLength: 8)
                DailyItemMetadataBadge(status: item.knowledge?.status, kind: item.knowledge?.kind)
                correctionMenu
            }
            if !item.detail.isEmpty {
                Text(highlighted ?? ReviewTextHighlight.attributed(item.detail))
                    .font(.system(size: 14))
                    .lineSpacing(5.5)
                    .foregroundStyle(RecallPalette.text.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if item.section == .actions, let action {
                HStack(spacing: 16) {
                    if let reminder, reminder.status == .proposed {
                        Button(RecallLocalization.text("确认待办")) { onAddToToday(reminder.id) }
                    }
                    Button(reminder == nil ? RecallLocalization.text("定时提醒") : RecallLocalization.text("查看待办")) {
                        onPrepareReminder(action)
                    }
                    Button(isCompletingAction ? RecallLocalization.both("保存中…", "Saving…") : RecallLocalization.both("标记完成", "Mark complete")) {
                        onCompleteAction()
                    }.accessibilityIdentifier("complete-daily-action-" + item.id.uuidString)
                        .help(RecallLocalization.both("确认这条待办已处理，完成后从待处理列表移除。", "Confirm this action is done and remove it from pending actions."))
                }.buttonStyle(.bordered).controlSize(.small).font(.caption).padding(.top, 2)
                    .textSelection(.disabled).disabled(isCompletingAction)
            }
            let hasFooterMeta = (topicName?.isEmpty == false) || liveSourceCount > 0
            if hasFooterMeta || isHovered {
                HStack(spacing: 10) {
                    if let topicName, !topicName.isEmpty {
                        DailyTopicPillButton(name: topicName, fileID: topicFileID, onOpenTopic: onOpenTopic) {
                            onInspectEvidence(DailyEvidenceInspection(
                                title: item.title,
                                quotes: item.knowledge?.quotes ?? [],
                                sourceIDs: item.evidenceIDs,
                                topic: DailyEvidenceTopic(name: topicName, detail: item.detail)
                            ))
                        }
                    }
                    if liveSourceCount > 0 {
                        Button {
                            onInspectEvidence(DailyEvidenceInspection(
                                title: item.title,
                                quotes: item.knowledge?.quotes ?? [],
                                sourceIDs: item.evidenceIDs
                            ))
                        } label: {
                            Label(
                                RecallLocalization.both("\(liveSourceCount) 条来源", "\(liveSourceCount) source\(liveSourceCount == 1 ? "" : "s")"),
                                systemImage: "doc.text"
                            )
                            .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if isHovered {
                        Button(action: onFeedback) {
                            Text(RecallLocalization.both("纠正", "Correct"))
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                }
                .font(RecallTypography.annotation)
                .textSelection(.disabled)
                .animation(.easeInOut(duration: 0.14), value: isHovered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(RecallLocalization.both("纠偏这条内容…", "Feedback on this item…"), action: onFeedback)
            if liveSourceCount > 0 {
                Button(RecallLocalization.both("查看来源与原话", "View sources and quotes")) {
                    onInspectEvidence(DailyEvidenceInspection(
                        title: item.title,
                        quotes: item.knowledge?.quotes ?? [],
                        sourceIDs: item.evidenceIDs
                    ))
                }
            }
            if let topicFileID {
                Button(RecallLocalization.both("打开所属主题", "Open topic")) {
                    onOpenTopic(topicFileID)
                }
            }
        }
    }

    private var correctionMenu: some View {
        Menu {
            if let onMarkDone {
                Button(RecallLocalization.both("标记为已完成", "Mark as done"), action: onMarkDone)
            }
            if let onUndoDone {
                Button(RecallLocalization.both("改回未完成", "Mark as not done"), action: onUndoDone)
            }
            if onMarkDone != nil || onUndoDone != nil { Divider() }
            Button(RecallLocalization.both("纠偏这条内容…", "Feedback on this item…"), action: onFeedback)
            if liveSourceCount > 0 {
                Button(RecallLocalization.both("查看来源与原话", "View sources and quotes")) {
                    onInspectEvidence(DailyEvidenceInspection(
                        title: item.title,
                        quotes: item.knowledge?.quotes ?? [],
                        sourceIDs: item.evidenceIDs
                    ))
                }
            }
            Divider()
            Button(RecallLocalization.both("不是我说的（排除来源）", "Not my words (exclude source)"), role: .destructive) {
                onExcludeSources(.notMine)
            }
            Button(RecallLocalization.both("内容不准确（排除来源）", "Inaccurate (exclude source)"), role: .destructive) {
                onExcludeSources(.inaccurate)
            }
        } label: { Image(systemName: "ellipsis").foregroundStyle(RecallPalette.secondary) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(RecallLocalization.text("纠正内容"))
            .help(RecallLocalization.both("可对该条提交温和纠偏，或将来源记录排除出后续分析。", "Submit targeted feedback on this item, or exclude its source records from future analysis."))
    }
}

private struct DailySupplementaryLedgerCard: View {
    let entries: [DailyMatterLedgerEntry]
    let highlightedDetails: [UUID: AttributedString]
    let liveCaptureIDs: Set<UUID>
    let resolveTopicFileID: (UUID?, String?) -> String?
    let onOpenTopic: (String) -> Void
    let onInspectEvidence: (DailyEvidenceInspection) -> Void
    let onFeedbackSummary: () -> Void
    let onExcludeSources: ([UUID], MatterCorrectionKind) -> Void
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
                            "未归入主线的其余记录（\(entries.count) 条）",
                            "Other recorded items (\(entries.count))"
                        ))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(RecallPalette.text)
                        Text(RecallLocalization.both(
                            "支线操作与参考线索，未计入上方概览，可按需展开核对",
                            "Secondary activities and references kept separate from the overview above"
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
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            Divider().opacity(0.5).padding(.vertical, 12)
                        }
                        ledgerRow(entry)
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

    private func ledgerRow(_ entry: DailyMatterLedgerEntry) -> some View {
        let liveSourceCount = Set(entry.evidenceIDs).intersection(liveCaptureIDs).count
        let topic = entry.topic?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topicFileID = resolveTopicFileID(entry.topicID, topic)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                DailyItemTitleText(title: entry.title, kind: entry.kind, detail: entry.detail, size: 14.5)
                Spacer(minLength: 8)
                DailyItemMetadataBadge(status: entry.status, kind: entry.kind)
                ledgerMenu(entry, liveSourceCount: liveSourceCount)
            }
            if !entry.detail.isEmpty {
                Text(highlightedDetails[entry.id] ?? ReviewTextHighlight.attributed(entry.detail))
                    .font(.system(size: 13.5)).lineSpacing(5)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack(spacing: 10) {
                if let topic, !topic.isEmpty {
                    DailyTopicPillButton(name: topic, fileID: topicFileID, onOpenTopic: onOpenTopic) {
                        onInspectEvidence(DailyEvidenceInspection(
                            title: entry.title,
                            quotes: entry.quotes.map(\.text),
                            sourceIDs: entry.evidenceIDs,
                            topic: DailyEvidenceTopic(name: topic, detail: entry.detail)
                        ))
                    }
                }
                if liveSourceCount > 0 {
                    Button {
                        onInspectEvidence(DailyEvidenceInspection(
                            title: entry.title,
                            quotes: entry.quotes.map(\.text),
                            sourceIDs: entry.evidenceIDs
                        ))
                    } label: {
                        Label(
                            RecallLocalization.both("\(liveSourceCount) 条来源", "\(liveSourceCount) source\(liveSourceCount == 1 ? "" : "s")"),
                            systemImage: "doc.text"
                        )
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .font(RecallTypography.annotation)
            .textSelection(.disabled)
        }
        .contextMenu {
            if liveSourceCount > 0 {
                Button(RecallLocalization.both("查看来源与原话", "View sources and quotes")) {
                    onInspectEvidence(DailyEvidenceInspection(
                        title: entry.title,
                        quotes: entry.quotes.map(\.text),
                        sourceIDs: entry.evidenceIDs
                    ))
                }
            }
            if let topicFileID {
                Button(RecallLocalization.both("打开所属主题", "Open topic")) {
                    onOpenTopic(topicFileID)
                }
            }
            Button(RecallLocalization.both("纠正这份回顾…", "Feedback on this review…"), action: onFeedbackSummary)
        }
    }

    private func ledgerMenu(_ entry: DailyMatterLedgerEntry, liveSourceCount: Int) -> some View {
        Menu {
            if liveSourceCount > 0 {
                Button(RecallLocalization.both("查看来源与原话", "View sources and quotes")) {
                    onInspectEvidence(DailyEvidenceInspection(
                        title: entry.title,
                        quotes: entry.quotes.map(\.text),
                        sourceIDs: entry.evidenceIDs
                    ))
                }
            }
            Button(RecallLocalization.both("纠正这份回顾…", "Feedback on this review…"), action: onFeedbackSummary)
            if !entry.evidenceIDs.isEmpty {
                Divider()
                Button(RecallLocalization.both("不是我说的（排除来源）", "Not my words (exclude source)"), role: .destructive) {
                    onExcludeSources(entry.evidenceIDs, .notMine)
                }
                Button(RecallLocalization.both("内容不准确（排除来源）", "Inaccurate (exclude source)"), role: .destructive) {
                    onExcludeSources(entry.evidenceIDs, .inaccurate)
                }
            }
        } label: { Image(systemName: "ellipsis").foregroundStyle(RecallPalette.secondary) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(RecallLocalization.text("纠正内容"))
            .help(RecallLocalization.both("可查看来源，或将来源记录排除出后续分析。", "Inspect sources, or exclude its source records from future analysis."))
    }
}

struct DailyEvidenceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let quotes: [String]
    let captures: [CaptureRecord]
    var topic: DailyEvidenceTopic? = nil
    let openCapture: (CaptureRecord) -> Void

    private var uniqueQuotes: [String] {
        var seen = Set<String>()
        return quotes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(topic?.name ?? RecallLocalization.both("来源与核对依据", "Sources and quotes"))
                        .font(.title2.weight(.semibold))
                    Text(title).foregroundStyle(RecallPalette.secondary).lineLimit(2)
                }
                Spacer()
                Button(RecallLocalization.text("关闭")) { dismiss() }.buttonStyle(.borderedProminent)
            }
            .padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let topic, !topic.detail.isEmpty {
                        Text(ReviewTextHighlight.attributed(topic.detail))
                            .font(RecallTypography.body)
                            .lineSpacing(5)
                            .foregroundStyle(RecallPalette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if !uniqueQuotes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(RecallLocalization.both("逐字依据", "Verbatim quotes"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            ForEach(uniqueQuotes, id: \.self) { quote in
                                Text("“\(quote)”")
                                    .font(RecallTypography.body)
                                    .foregroundStyle(RecallPalette.text.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RecallPalette.selected.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(RecallLocalization.both("原始记录（\(captures.count)）", "Source records (\(captures.count))"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.secondary)
                        if captures.isEmpty {
                            ContentUnavailableView(
                                RecallLocalization.text("来源已不可用"),
                                systemImage: "link.badge.plus",
                                description: Text(RecallLocalization.text("这可能是旧总结，或关联记录已经被删除。"))
                            )
                        } else {
                            ForEach(captures.sorted { $0.createdAt > $1.createdAt }) { capture in
                                Button {
                                    openCapture(capture)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            let appName = capture.sourceAppName ?? capture.eventTemplate.title
                                            Text(appName)
                                                .font(.headline)
                                                .foregroundStyle(RecallPalette.text)
                                            if let window = cleanWindowTitle(capture.windowTitle, appName: appName) {
                                                Text("· " + window)
                                                    .font(.caption)
                                                    .foregroundStyle(RecallPalette.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text(capture.createdAt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption)
                                                .foregroundStyle(RecallPalette.secondary)
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(RecallPalette.secondary)
                                        }
                                        Text(capturePreviewText(capture))
                                            .font(.callout)
                                            .foregroundStyle(RecallPalette.secondary)
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(22)
            }
        }
        .frame(width: 680, height: 540)
        .background(RecallPalette.background)
    }

    private func cleanWindowTitle(_ raw: String?, appName: String) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare(appName) != .orderedSame,
              !LocalSummary.containsSessionPath(trimmed) else { return nil }
        return trimmed
    }

    private func capturePreviewText(_ capture: CaptureRecord) -> String {
        if let excerpt = SourceEvidenceExcerpt.text(for: capture, quotes: uniqueQuotes, context: title, limit: 180) {
            return excerpt
        }
        return RecallLocalization.both("查看原始截图与完整记录", "Open screenshot and full record")
    }
}

struct TopicMergeSheet: View {
    @EnvironmentObject var model: RecallAppModel
    @Environment(\.dismiss) var dismiss
    let initialMemberID: String?
    @State private var selected: Set<String> = []
    @State private var title = ""
    @State private var search = ""
    @State private var saving = false
    @State private var error: String?

    let partnerID: String?
    @State private var projectFilter: UUID?
    @State private var rankedCandidates: [(file: MatterFile, reason: String)] = []
    @State private var rankedAnchorID: String?
    @State private var rankedMattersRevision: UInt64 = .max

    init(initialMemberID: String? = nil, partnerID: String? = nil) {
        self.initialMemberID = initialMemberID
        self.partnerID = partnerID
    }

    private var picked: [MatterFile] { model.matterFiles.filter { selected.contains($0.id) } }
    private var anchor: MatterFile? {
        model.matterFiles.first { $0.id == initialMemberID } ?? picked.first
    }

    private func refreshRankedCandidates(force: Bool = false) {
        guard !saving else { return }
        let nextAnchor = anchor
        let nextAnchorID = nextAnchor?.id
        guard force || rankedAnchorID != nextAnchorID || rankedMattersRevision != model.mattersRevision else { return }
        rankedAnchorID = nextAnchorID
        rankedMattersRevision = model.mattersRevision
        if let nextAnchor {
            let links = TopicMatch.links(for: nextAnchor, files: model.matterFiles, state: model.state, includeUnrelated: true)
            rankedCandidates = [(nextAnchor, "当前主题")] + links.map { ($0.file, $0.reason) }
        } else {
            rankedCandidates = model.matterFiles.map { ($0, "") }
        }
    }

    private var candidates: [(file: MatterFile, reason: String)] {
        rankedCandidates.filter { item in
            let topic = model.state.topicRegistry.resolvedTopic(for: item.file)
            guard projectFilter == nil || projectFilter == topic?.parentID else { return false }
            return search.isEmpty || item.file.title.localizedCaseInsensitiveContains(search) ||
                item.file.latest.detail.localizedCaseInsensitiveContains(search)
        }
    }

    @ViewBuilder private var preview: some View {
        if !picked.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(picked) { file in
                        Button { selected.remove(file.id) } label: { Label(file.title, systemImage: "xmark.circle") }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            if let latest = picked.max(by: { $0.latest.date < $1.latest.date }) {
                let count = Set(picked.flatMap(\.events).map(\.id)).count
                Text("合并预览 · \(count) 条记录 · \(latest.latest.topicStage) · \(model.topicCardSummary(for: latest).headline)")
                    .lineLimit(2).foregroundStyle(.secondary)
                if let suggestion = picked.min(by: { $0.title.count < $1.title.count })?.title, suggestion != title {
                    Button("采用较短名称「\(suggestion)」") { title = suggestion }.buttonStyle(.link)
                }
            }
        }
    }

    private var choices: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(candidates, id: \.file.id) { row in
                    let file = row.file
                    let parent = model.state.topicRegistry.resolvedTopic(for: file)?.parentID
                    let project = parent.flatMap { model.state.topicRegistry.topic(id: $0)?.title } ?? "未归入项目"
                    Toggle(isOn: Binding(get: { selected.contains(file.id) }, set: { value in
                        if value {
                            selected.insert(file.id)
                            if title.isEmpty { title = file.title }
                        } else { selected.remove(file.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(file.title).font(.headline)
                                Text(row.reason).foregroundStyle(RecallPalette.accent)
                            }
                            Text("\(project) · \(TopicListPresentation.relativeTime(file.latest.date)) · \(file.events.count) 条 · \(model.topicCardSummary(for: file).headline)")
                                .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.clipped()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(RecallLocalization.text("合并为同一个主题")).font(.title2.bold())
            Text(RecallLocalization.text("只合并浏览方式，原始记录、时间和状态都会保留。可以在主题中撤销合并，相关旧回顾需重新生成。"))
                .foregroundStyle(RecallPalette.secondary)
            TextField(RecallLocalization.text("合并后的主题名称"), text: $title).textFieldStyle(.roundedBorder)
            preview
            HStack {
                TextField("筛选主题或最近进展", text: $search).textFieldStyle(.roundedBorder)
                Picker("项目", selection: $projectFilter) {
                    Text("所有项目").tag(nil as UUID?)
                    ForEach(model.state.topicRegistry.topics.filter(\.isProject)) { project in
                        Text(project.title).tag(Optional(project.id))
                    }
                }.fixedSize()
            }
            choices
            if let error { Text(error).foregroundStyle(RecallPalette.warning) }
            HStack {
                Text("已选 \(selected.count) 个主题").font(.caption)
                Spacer(); Button(RecallLocalization.text("取消")) { dismiss() }.disabled(saving)
                Button {
                    saving = true
                    error = nil
                    Task {
                        if await model.mergeTopics(title: title, members: selected) {
                            dismiss()
                        } else {
                            error = "未能合并：工作与个人生活主题不能混并，或列表已更新。"
                            saving = false
                        }
                    }
                } label: {
                    if saving {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(RecallLocalization.both("合并中…", "Merging…"))
                        }
                    } else {
                        Text(RecallLocalization.text("合并主题"))
                    }
                }.buttonStyle(.borderedProminent).disabled(saving || model.isMergingTopics || selected.count < 2 || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 660, height: 600).interactiveDismissDisabled(saving)
        .onAppear {
            if let initialMemberID, selected.isEmpty,
               let file = model.matterFiles.first(where: { $0.id == initialMemberID }) {
                selected.insert(file.id)
                if let partnerID { selected.insert(partnerID) }
                if title.isEmpty { title = file.title }
            }
            refreshRankedCandidates(force: true)
        }
        .onChange(of: selected) { _, _ in
            refreshRankedCandidates()
        }
        .onChange(of: model.mattersRevision) { _, _ in
            refreshRankedCandidates()
        }
    }
}

/// Marks code-like tokens (snake_case names, ALL-CAPS markers, hex ids) inside
/// review prose so they are scannable. It only changes rendering; the stored
/// text and the copied text keep their original form.
@MainActor
enum ReviewTextHighlight {
    private static let regex = try? NSRegularExpression(
        pattern: #"\b[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+\b|\b[A-Z]{2,}\b|\b[0-9a-f]{7,40}\b"#
    )

    static func attributed(_ text: String) -> AttributedString {
        guard let regex, !text.isEmpty else { return AttributedString(text) }
        var result = AttributedString()
        var cursor = text.startIndex
        let full = NSRange(location: 0, length: (text as NSString).length)
        for match in regex.matches(in: text, range: full) {
            guard let range = Range(match.range, in: text), range.lowerBound >= cursor else { continue }
            result.append(AttributedString(String(text[cursor..<range.lowerBound])))
            var token = AttributedString(String(text[range]))
            token.font = .system(size: 13, weight: .medium, design: .monospaced)
            token.backgroundColor = RecallPalette.border.opacity(0.45)
            result.append(token)
            cursor = range.upperBound
        }
        result.append(AttributedString(String(text[cursor..<text.endIndex])))
        return result
    }
}

