import SwiftUI
import RecallKit

struct ReminderHistoryView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var filter: ReminderHistoryFilter = .all
    @State private var search = ""
    @State private var sourceID: String?
    @State private var page = 1
    @State private var deletion: HistoryDeletion?
    @State private var confirmsDeletion = false
    @State private var disabledSource: ReminderSourceChoice?
    @State private var confirmsSource = false
    let snapshot: ReminderPageLists
    let previewHover: Bool
    let showSources: (ReminderCandidate) -> Void
    let remindAgain: (ReminderCandidate) -> Void
    private let pageSize = 20

    private var index: ReminderHistoryIndex { snapshot.history }
    @State private var appliedSearch = ""
    @State private var matchingRows: [ReminderHistoryRow] = []
    @State private var rows: [ReminderHistoryRow] = []
    @State private var filterCounts: [ReminderHistoryFilter: Int] = [:]
    @State private var ignoredIDs: Set<UUID> = []
    private var pageCount: Int { max(1, (rows.count + pageSize - 1) / pageSize) }
    private var firstRowID: String? { rows.first?.id }

    private func applyFilters() {
        let matches = appliedSearch.isEmpty && sourceID == nil
            ? snapshot.mergedHistory
            : index.rows(search: appliedSearch, sourceID: sourceID)
        matchingRows = matches
        let completed = matches.lazy.filter { $0.latest.status == .completed }.count
        filterCounts = [.all: matches.count, .completed: completed, .dismissedAndCancelled: matches.count - completed]
        showStatus(filter, in: matches)
    }

    private func showStatus(_ status: ReminderHistoryFilter, in matches: [ReminderHistoryRow]) {
        let visible = status == .all ? matches : matches.filter { status.includes($0.latest.status) }
        rows = visible
        ignoredIDs = visible.reduce(into: Set<UUID>()) { ids, row in
            if row.latest.status == .dismissed { ids.formUnion(row.reminders.map(\.id)) }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                toolbar
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if rows.isEmpty { emptyState }
                            else {
                                let start = min((max(1, min(page, pageCount)) - 1) * pageSize, rows.count)
                                let visible = Array(rows[start..<min(start + pageSize, rows.count)])
                                ForEach(ReminderHistoryIndex.days(for: visible)) { group in
                                    dayGroup(group, compact: geometry.size.width < 1_000)
                                }
                                if pageCount > 1 { pagination }
                            }
                        }.padding(.horizontal, 24).padding(.bottom, 20).id("history-top")
                    }.clipped()
                        .onChange(of: page) { _, _ in proxy.scrollTo("history-top", anchor: .top) }
                }
                footer
            }
            .frame(maxWidth: 1_100)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: filter) { _, value in page = 1; showStatus(value, in: matchingRows) }
        .task(id: search) {
            // Debounce typing; clearing applies immediately.
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, appliedSearch != search else { return }
            appliedSearch = search; page = 1; applyFilters()
        }
        .onChange(of: sourceID) { _, _ in page = 1; applyFilters() }
        .onChange(of: snapshot.revision) { _, _ in applyFilters() }
        .onChange(of: rows.count) { _, _ in page = min(page, pageCount) }
        .onAppear { applyFilters(); openDestination() }
        .onChange(of: model.navigationRevision) { _, _ in openDestination() }
        .confirmationDialog(deletion?.onlyDismissed == true ? "清理已忽略记录？" : "删除历史记录？", isPresented: $confirmsDeletion,
                            titleVisibility: .visible, presenting: deletion) { item in
            Button("删除 \(item.ids.count) 条历史记录", role: .destructive) {
                model.deleteReminderHistory(item.ids, onlyDismissed: item.onlyDismissed)
            }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: { item in
            Text(item.onlyDismissed
                 ? "清理所有页中符合筛选条件的已忽略记录。原始记录、已完成和已取消的待办会保留。忽略规则仍然生效。"
                 : "只删除所选历史记录，原始记忆和待处理待办保留。有效期内的忽略规则继续生效。")
        }
        .confirmationDialog("不再从此应用识别待办？", isPresented: $confirmsSource, titleVisibility: .visible, presenting: disabledSource) { source in
            Button("停止从“\(source.title)”识别", role: .destructive) { model.setReminderApplication(source, disabled: true) }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: { source in
            Text("已有记录、待处理待办和采集设置保持不变。可在“来源”菜单中恢复从“\(source.title)”识别待办。")
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { filters; Spacer(minLength: 12); searchAndSource }
            VStack(alignment: .leading, spacing: 12) { filters; searchAndSource }
        }.padding(.horizontal, 24).padding(.vertical, 16)
    }
    private var filters: some View {
        HStack(spacing: 8) {
            ForEach(ReminderHistoryFilter.allCases) { value in
                let count = filterCounts[value] ?? 0
                Button { filter = value } label: {
                    Text(value.title + " \(count)").font(.system(size: 13, weight: filter == value ? .medium : .regular))
                        .fixedSize().padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundStyle(filter == value ? RecallPalette.onAccent : (count == 0 ? RecallPalette.secondary.opacity(0.55) : RecallPalette.secondary))
                        .background(filter == value ? RecallPalette.accent : RecallPalette.border.opacity(count == 0 ? 0.18 : 0.35), in: Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(filter == value ? .isSelected : [])
            }
        }
    }
    private var searchAndSource: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(RecallPalette.secondary)
                TextField(RecallLocalization.text("搜索历史"), text: $search).textFieldStyle(.plain).font(.system(size: 13))
                    .accessibilityLabel("搜索待办历史")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(RecallPalette.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("清除历史搜索")
                }
            }.padding(.horizontal, 11).frame(minWidth: 150, idealWidth: 180, maxWidth: 200).frame(height: 34)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(RecallPalette.border, lineWidth: 1))
            if showsSourceMenu {
            Menu {
                Button(RecallLocalization.text("全部来源")) { sourceID = nil }
                ForEach(index.sourceChoices) { source in
                    Button(source.title) { sourceID = source.id }
                }
                let blocked = model.state.reminderLearningProfile.disabledReminderApplications
                if !blocked.isEmpty {
                    Divider()
                    Section("已停止识别的应用") {
                        ForEach(blocked.keys.sorted(), id: \.self) { key in
                            Button("恢复从“\(blocked[key] ?? key)”识别") {
                                model.setReminderApplication(ReminderSourceChoice(id: key, title: blocked[key] ?? key), disabled: false)
                            }
                        }
                    }
                }
            } label: {
                Text(RecallLocalization.text("来源：") + (sourceID.flatMap { id in index.sourceChoices.first { $0.id == id }?.title } ?? (sourceID == nil ? "全部" : "所选来源")))
                    .font(.system(size: 13)).lineLimit(1)
            }.menuStyle(.borderlessButton).padding(.horizontal, 12).frame(minWidth: 116, maxWidth: 180).frame(height: 34)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(RecallPalette.border, lineWidth: 1))
            }
        }
    }

    private func againCandidate(_ row: ReminderHistoryRow) -> ReminderCandidate {
        ReminderCandidate(title: row.title, detail: row.latest.detail, confidence: 1, status: .proposed, origin: .manual, recurrence: row.latest.recurrence)
    }

    /// One source needs no picker. Keep it when a source is selected or a blocked app can be restored.
    private var showsSourceMenu: Bool {
        sourceID != nil || index.sourceChoices.count > 1 || !model.state.reminderLearningProfile.disabledReminderApplications.isEmpty
    }
    private func dayGroup(_ group: ReminderHistoryDay, compact: Bool) -> some View {
        VStack(spacing: 9) {
            HStack {
                Text(group.title()).font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            VStack(spacing: 0) {
                ForEach(Array(group.rows.enumerated()), id: \.element.id) { offset, row in
                    if offset > 0 { Divider().overlay(RecallPalette.border) }
                    ReminderHistoryEntry(row: row, compact: compact, previewHovered: previewHover && row.id == firstRowID,
                        busy: model.isUpdatingReminderHistory || search != appliedSearch,
                        source: { showSources(row.sourceReminder) },
                        remindAgain: { remindAgain(againCandidate(row)) },
                        restore: { model.restoreReminderHistory(row.reminderIDs) },
                        block: { disabledSource = $0; confirmsSource = true },
                        delete: { deletion = HistoryDeletion(ids: row.reminderIDs, onlyDismissed: false); confirmsDeletion = true })
                }
            }.background(RecallPalette.surface).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
        }
    }
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 30, weight: .light)).foregroundStyle(RecallPalette.secondary)
            Text(index.reminders.isEmpty ? "还没有历史记录" : "没有符合条件的历史记录").font(.headline)
            Text(index.reminders.isEmpty ? "完成、忽略或取消的提醒会按处理日期保存在这里。" : "换个关键词、状态或来源试试。")
                .font(.system(size: 13)).foregroundStyle(RecallPalette.secondary)
            if !index.reminders.isEmpty { Button(RecallLocalization.text("清除筛选")) { search = ""; sourceID = nil; filter = .all } }
        }.frame(maxWidth: .infinity, minHeight: 270)
    }
    private var pagination: some View {
        HStack(spacing: 12) {
            Spacer()
            Button(RecallLocalization.text("上一页")) { page = max(1, page - 1) }.disabled(page <= 1)
            Text("\(min(page, pageCount)) / \(pageCount) 页").font(.system(size: 12)).foregroundStyle(RecallPalette.secondary)
            Button(RecallLocalization.text("下一页")) { page = min(pageCount, page + 1) }.disabled(page >= pageCount)
        }.buttonStyle(.borderless).padding(.vertical, 4)
    }
    private var footer: some View {
        VStack(spacing: 0) {
            Divider().overlay(RecallPalette.border)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { discoveryStatus; cleanupButton }
                VStack(spacing: 8) { discoveryStatus; cleanupButton }
            }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 12)
        }
    }
    private var discoveryStatus: some View {
        ReminderDiscoveryStatusView()
    }
    @ViewBuilder private var cleanupButton: some View {
        if !ignoredIDs.isEmpty {
            Button(RecallLocalization.both("清理所有页的 \(ignoredIDs.count) 条已忽略记录…", "Clear \(ignoredIDs.count) dismissed across pages…")) {
                deletion = HistoryDeletion(ids: ignoredIDs, onlyDismissed: true); confirmsDeletion = true
            }.font(.system(size: 12)).buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
                .disabled(model.isUpdatingReminderHistory || search != appliedSearch)
                .help(RecallLocalization.text("仅清理当前筛选范围内的已忽略记录，包含其他页"))
        }
    }
    private func openDestination() {
        guard case .reminder(let id) = model.destination,
              model.state.reminders.contains(where: { $0.id == id && $0.status.isHistory }) else { return }
        filter = .all; sourceID = nil; search = ""; appliedSearch = ""
        let all = snapshot.mergedHistory
        let destinationPage = (all.firstIndex { $0.reminderIDs.contains(id) } ?? 0) / pageSize + 1
        Task { @MainActor in await Task.yield(); page = destinationPage }
    }
    private struct HistoryDeletion { let ids: Set<UUID>; let onlyDismissed: Bool }
}

private struct ReminderHistoryEntry: View {
    let row: ReminderHistoryRow
    let compact: Bool
    let previewHovered: Bool
    let busy: Bool
    let source: () -> Void
    let remindAgain: () -> Void
    let restore: () -> Void
    let block: (ReminderSourceChoice) -> Void
    let delete: () -> Void
    @State private var hovered = false
    @State private var expanded = false
    private enum Focus: Hashable { case row, source, restore, block, delete, more, remind }
    @FocusState private var focus: Focus?
    private var showsActions: Bool { hovered || focus != nil || previewHovered }
    private var color: Color {
        switch row.latest.status { case .completed: RecallPalette.accent; case .cancelled: RecallPalette.warning; default: RecallPalette.secondary }
    }
    private var label: String {
        switch row.latest.status { case .completed: "已完成"; case .cancelled: "已取消"; default: "已忽略" }
    }
    private var icon: String {
        switch row.latest.status { case .completed: "checkmark"; case .cancelled: "xmark"; default: "nosign" }
    }
    // Keep layout, input handling and accessibility in separate opaque view boundaries.
    // Bound each inference problem for older SwiftUI toolchains as well as the latest SDK.
    // Explicit closure and result types avoid overload inference across the whole row.
    var body: some View {
        accessibleRow.disabled(busy)
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                stateIcon
                entryTitle
                trailingControls
            }
            if expanded { expandedDetail }
        }
    }

    private var styledRow: some View {
        rowContent
            .font(.system(size: 12))
            .foregroundStyle(RecallPalette.accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 54)
            .background { rowBackground }
    }

    private var rowBackground: Color {
        showsActions ? RecallPalette.selected : RecallPalette.surface
    }

    private var pointerRow: some View {
        styledRow
            .contentShape(Rectangle())
            .onHover { isHovered in hovered = isHovered }
    }

    private var keyboardRow: some View {
        pointerRow
            .focusable()
            .focused($focus, equals: Focus.row)
            .onKeyPress(.return) { handleReturnKey() }
    }

    private func handleReturnKey() -> KeyPress.Result {
        guard focus == Focus.row else { return .ignored }
        expanded.toggle()
        return .handled
    }

    private var describedRow: some View {
        keyboardRow
            .contextMenu {
                Button(RecallLocalization.both("再提醒一次", "Remind again"), action: remindAgain)
                Button(RecallLocalization.both("详情", "Details"), action: source)
                actions
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityDescription)
    }

    private var accessibilityDescription: String {
        [row.title, label, row.sourceDescription].joined(separator: "，")
    }

    private var accessibleRow: some View {
        describedRow
            .accessibilityAction(named: Text(RecallLocalization.both("再提醒一次", "Remind again"))) { remindAgain() }
            .accessibilityAction(named: Text(RecallLocalization.both("详情", "Details"))) { source() }
            .accessibilityAction(named: Text(RecallLocalization.text("恢复为待确认"))) { restore() }
            .accessibilityAction(named: Text(RecallLocalization.text("删除历史记录"))) { delete() }
    }

    private var stateIcon: some View {
        let completed = row.latest.status == .completed
        return Image(systemName: icon).font(.system(size: 13, weight: .medium))
            .foregroundStyle(completed ? RecallPalette.onAccent : color)
            .frame(width: 30, height: 30)
            .background(completed ? color : color.opacity(0.10), in: Circle())
    }
    private var entryTitle: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(row.title).font(.system(size: 15)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(row.latest.status == .dismissed || row.latest.status == .completed ? RecallPalette.secondary : RecallPalette.text)
                if row.reminders.count > 1 { duplicateBadge }
            }
            Text(row.sourceDescription + " · " + historyClosure(row))
                .font(.system(size: 13)).foregroundStyle(RecallPalette.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { expanded.toggle() }
        .help(row.title)
    }
    private var duplicateBadge: some View {
        Text("×\(row.reminders.count)").font(.system(size: 11)).foregroundStyle(RecallPalette.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2).background(RecallPalette.border.opacity(0.35), in: Capsule())
            .fixedSize().help("同一天、同来源和同状态的 \(row.reminders.count) 条记录；恢复或删除会处理这整组")
    }
    private var expandedDetail: some View {
        VStack(alignment: .leading, spacing: 4) {
            let detail = row.latest.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 13)).foregroundStyle(RecallPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(RecallLocalization.both("重复：", "Repeats: ") + RecallLocalization.text(row.latest.recurrence.title))
                .font(.system(size: 12)).foregroundStyle(RecallPalette.secondary)
        }
        .padding(.leading, 42)
        .padding(.bottom, 4)
    }
    @ViewBuilder private var trailingControls: some View {
        if showsActions {
            HStack(spacing: 8) {
                Button(RecallLocalization.both("再提醒一次", "Remind again"), action: remindAgain)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .focused($focus, equals: Focus.remind)
                RecallOverflowMenu(
                    accessibilityLabel: RecallLocalization.text("更多历史操作"),
                    helpText: RecallLocalization.both("更多操作", "More actions")
                ) {
                    visibleActions
                }
                .focused($focus, equals: Focus.more)
            }
            .fixedSize()
        }
    }
    @ViewBuilder private var actions: some View {
        Button(RecallLocalization.text("恢复为待确认"), action: restore)
        applicationActions
        Divider()
        Button(row.reminders.count > 1
            ? RecallLocalization.both("删除整组 \(row.reminders.count) 条历史记录…", "Delete all \(row.reminders.count) records in this group…")
            : RecallLocalization.both("删除历史记录…", "Delete history entry…"), role: .destructive, action: delete)
    }
    @ViewBuilder private var visibleActions: some View {
        Button(RecallLocalization.both("详情", "Details"), action: source)
        actions
    }
    @ViewBuilder private var applicationActions: some View {
        ForEach(row.sources.filter(\.isApplication)) { application in
            Button("不再从“\(application.title)”识别") { block(application) }
        }
    }
}

private func reminderHistoryTime(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
}

private func historyClosure(_ row: ReminderHistoryRow) -> String {
    let time = reminderHistoryTime(row.date)
    switch row.latest.status {
    case .completed: return RecallLocalization.both("已于 \(time) 完成", "Completed at \(time)")
    case .cancelled: return RecallLocalization.both("已于 \(time) 取消", "Cancelled at \(time)")
    case .dismissed: return RecallLocalization.both("已于 \(time) 忽略", "Dismissed at \(time)")
    default: return time
    }
}
