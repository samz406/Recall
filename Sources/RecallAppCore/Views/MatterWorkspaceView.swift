import AppKit
import SwiftUI
import RecallKit

private func t(_ chinese: String, _ english: String) -> String { RecallLocalization.both(chinese, english) }

private enum MatterWorkspaceTab: String { case topics = "记忆主题", thinking = "思考", knowledge = "长期记忆", timeline = "时间线" }

private enum TopicListFilter: Int, CaseIterable {
    case active = 0, dormant = 1, completed = 2, all = 3
}

struct MatterWorkspaceView: View {
    @EnvironmentObject private var model: RecallAppModel
    @AppStorage("recall.memory.tab") private var tab: MatterWorkspaceTab = .topics
    @State private var search = ""
    @State private var filter: TopicListFilter = .active
    @State private var collapsedProjectIDs: Set<UUID> = []
    private enum Order: String, CaseIterable { case smart = "智能排序", recent = "最近进展", opened = "最近查看", important = "重要程度", project = "按项目" }
    private enum Scope: String, CaseIterable { case any = "所有事项", pinned = "置顶", recent = "近期活跃", pending = "待处理", blocked = "受阻", quiet = "7 天以上无更新" }
    @State private var order: Order = .smart
    @State private var scope: Scope = .any
    @State private var previewCluster: TopicListPresentation.ProjectClusterSuggestion?
    @State private var selectedTopicID: String?
    @State private var pendingDelete: MatterFile?
    @State private var pendingProjectDelete: Topic?
    @State private var pendingProjectRename: Topic?
    @State private var renameProjectDraft = ""
    @State private var pendingProjectFor: MatterFile?
    @State private var creatingStandaloneProject = false
    @State private var newProjectName = ""
    @State private var limit = 30
    @State private var quickProgressDraft: QuickProgressDraft?
    @State private var addingHistorical = false
    @State private var addingMemory = false
    @State private var merging = false
    @State private var mergeInitialMemberID: String?
    @State private var corrections = false
    @State private var references = false
    let continueChat: (String) -> Void

    private func matchesSearch(_ file: MatterFile) -> Bool {
        guard !search.isEmpty else { return true }
        let aliases = model.state.topicRegistry.resolvedTopic(for: file)?.aliases.joined(separator: " ") ?? ""
        let haystack = file.title + " " + aliases + " " + file.events.map(\.detail).joined(separator: " ")
        return haystack.localizedCaseInsensitiveContains(search)
    }

    private struct TopicsProjection {
        let split: (active: [MatterFile], dormant: [MatterFile], done: [MatterFile])
        let activeFocused: [MatterFile]
        let activeQuiet: [MatterFile]
        let totalCount: Int
        let filtered: [MatterFile]
        let effectiveSelectedID: String?
    }

    private func computeTopicsProjection() -> TopicsProjection {
        let registry = model.state.topicRegistry
        let searched = model.matterFiles.filter { file in
            guard search.isEmpty || matchesSearch(file) else { return false }
            switch scope {
            case .any: return true
            case .pinned: return registry.pinned(file.id)
            case .recent: return TopicListPresentation.daysSince(file.latest.date) < 7
            case .pending: return file.latest.topicStage != "未确认" && (file.latest.status == .pending || file.latest.nextAction != nil || file.latest.topicStage == "待验收")
            case .blocked: return file.latest.status == .blocked
            case .quiet: return TopicListPresentation.daysSince(file.latest.date) >= 7
            }
        }
        let rawSplit = TopicListPresentation.sections(searched, registry: model.state.topicRegistry)
        let orderedActive = TopicListPresentation.orderedActive(rawSplit.active)
        func sorted(_ files: [MatterFile]) -> [MatterFile] {
            func lastOpened(_ file: MatterFile) -> Date {
                guard let id = registry.resolvedTopic(for: file)?.id else { return .distantPast }
                return model.state.cognition.topicLastOpenedAt[id.uuidString] ?? .distantPast
            }
            func weight(_ file: MatterFile) -> Int {
                (file.latest.status == .blocked ? 8 : 0) + (file.latest.nextAction == nil ? 0 : 4) + min(5, file.events.count)
            }
            return files.sorted { a,b in
                if registry.pinned(a.id) != registry.pinned(b.id) { return registry.pinned(a.id) }
                if order == .smart || order == .project { return false }
                if order == .opened && lastOpened(a) != lastOpened(b) { return lastOpened(a) > lastOpened(b) }
                if order == .important && weight(a) != weight(b) { return weight(a) > weight(b) }
                return a.latest.date > b.latest.date
            }
        }
        let sortedActive = sorted(orderedActive.focused + orderedActive.quiet)
        let split = (active: sortedActive, dormant: sorted(rawSplit.dormant), done: sorted(rawSplit.done))
        let allItems = split.active + split.dormant + split.done
        let filtered: [MatterFile] = switch filter {
        case .active: split.active
        case .dormant: split.dormant
        case .completed: split.done
        case .all: allItems
        }
        let resolvedID: String?
        if let selectedTopicID, filtered.contains(where: { $0.id == selectedTopicID }) {
            resolvedID = selectedTopicID
        } else {
            resolvedID = filtered.first?.id
        }
        return TopicsProjection(
            split: split,
            activeFocused: orderedActive.focused,
            activeQuiet: order == .smart && scope == .any ? orderedActive.quiet.filter { !registry.pinned($0.id) } : [],
            totalCount: allItems.count,
            filtered: filtered,
            effectiveSelectedID: resolvedID
        )
    }

    private var recentTopicTitles: [String] {
        Array(TopicListPresentation.sections(model.matterFiles, registry: model.state.topicRegistry).active.map(\.title).prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            compactWorkspaceHeader
            Divider()

            switch tab {
            case .timeline:
                RecordTimelineView()
            case .thinking:
                ThinkingView()
                    .environmentObject(model)
            case .knowledge:
                ScrollView {
                    MemoryKnowledgeView(search: "", adding: $addingMemory)
                        .environmentObject(model)
                        .padding(24)
                        .frame(maxWidth: 1100)
                        .frame(maxWidth: .infinity)
                }
                .clipped()
            case .topics:
                topicsWorkspace
            }
        }
        .onAppear {
            if model.openThinkingTabRequested {
                tab = .thinking
                model.openThinkingTabRequested = false
            }
            syncSelectionAndDestination()
        }
        .onChange(of: model.openThinkingTabRequested) { _, requested in
            if requested {
                tab = .thinking
                model.openThinkingTabRequested = false
            }
        }
        .onChange(of: model.navigationRevision) { _, _ in syncSelectionAndDestination() }
        .onChange(of: model.selectedWorkspaceTopicID) { _, id in
            if let id {
                tab = .topics
                search = ""; filter = .all; scope = .any
                selectedTopicID = id
                model.selectedWorkspaceTopicID = nil
            }
        }
        .onChange(of: search) { _, _ in limit = 30 }
        .onChange(of: scope) { _, _ in limit = 30 }
        .onChange(of: filter) { _, _ in limit = 30 }
        .sheet(item: $quickProgressDraft) { draft in
            QuickProgressSheet(
                draft: draft,
                recentTopics: recentTopicTitles,
                onOpenHistoricalForm: { addingHistorical = true }
            ) { note in
                await model.saveManualMatter(note)
            }
        }
        .sheet(isPresented: $addingHistorical) {
            ManualMatterSheet { await model.saveManualMatter($0) }
        }
        .alert(t("新建项目", "New project"),
               isPresented: Binding(
                get: { pendingProjectFor != nil || creatingStandaloneProject },
                set: { if !$0 { pendingProjectFor = nil; creatingStandaloneProject = false } }
               )) {
            TextField(t("例如：Recall 优化", "e.g. Recall polish"), text: $newProjectName)
            Button(t("取消", "Cancel"), role: .cancel) {
                pendingProjectFor = nil
                creatingStandaloneProject = false
            }
            Button(t("创建", "Create")) {
                let file = pendingProjectFor
                let name = newProjectName
                pendingProjectFor = nil
                creatingStandaloneProject = false
                Task { await model.createProject(named: name, moving: file) }
            }
        }
        .alert(t("重命名项目", "Rename project"),
               isPresented: Binding(
                get: { pendingProjectRename != nil },
                set: { if !$0 { pendingProjectRename = nil } }
               )) {
            TextField(t("项目名称", "Project name"), text: $renameProjectDraft)
            Button(t("取消", "Cancel"), role: .cancel) { pendingProjectRename = nil }
            Button(t("保存", "Save")) {
                if let project = pendingProjectRename {
                    let targetName = renameProjectDraft
                    pendingProjectRename = nil
                    Task { _ = await model.renameProject(project, to: targetName) }
                }
            }
        }
        .confirmationDialog(t("解散这个项目？", "Remove this project?"),
                            isPresented: Binding(get: { pendingProjectDelete != nil }, set: { if !$0 { pendingProjectDelete = nil } }),
                            presenting: pendingProjectDelete) { project in
            Button(t("解散项目（保留旗下主题）", "Remove project (keep topics)"), role: .destructive) {
                pendingProjectDelete = nil
                Task { await model.deleteProject(project) }
            }
        } message: { _ in
            Text(t("旗下的主题会回到未归入项目列表，任何记录都不会删除。", "Topics inside will return to Unassigned. No records are deleted."))
        }
        .confirmationDialog(t("删除这个主题？", "Delete this topic?"),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { file in
            Button(t("删除主题（保留原始记录）", "Delete topic (keep records)"), role: .destructive) {
                if selectedTopicID == file.id { selectedTopicID = nil }
                pendingDelete = nil
                Task { await model.deleteTopic(file) }
            }
        } message: { _ in
            Text(t("只移除主题、小结与完成标记，原始记录和截图不会删除。", "Only the topic, its summary and completion mark are removed. Records and screenshots are kept."))
        }
        .sheet(item: $previewCluster) { suggestion in
            TopicProjectPreview(suggestion: suggestion).environmentObject(model)
        }
        .sheet(isPresented: $merging, onDismiss: { mergeInitialMemberID = nil }) {
            TopicMergeSheet(initialMemberID: mergeInitialMemberID).environmentObject(model)
        }
        .sheet(isPresented: $references) { MemoryReferenceBrowser().environmentObject(model) }
        .sheet(isPresented: $corrections) { MatterCorrectionHistorySheet().environmentObject(model) }
    }

    // MARK: - Compact Top Header

    private var compactWorkspaceHeader: some View {
        HStack(alignment: .center, spacing: 20) {
            Text(t("记忆", "Memory"))
                .font(RecallTypography.section)
                .foregroundStyle(RecallPalette.text)

            HStack(spacing: 22) {
                tabButton("主题", english: "Topics", value: .topics)
                tabButton("思考", english: "Thinking", value: .thinking)
                tabButton("时间线", english: "Timeline", value: .timeline)
                tabButton("关于我", english: "About me", value: .knowledge)
            }

            Spacer(minLength: 12)

            if tab == .topics {
                HStack(spacing: 8) {
                    Button {
                        quickProgressDraft = QuickProgressDraft(topicTitle: "", lockedTopic: false)
                    } label: {
                        Label(t("新建主题", "New topic"), systemImage: "plus")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Menu {
                        Button(t("新建项目…", "New project…")) {
                            newProjectName = ""
                            creatingStandaloneProject = true
                        }
                        Button(RecallLocalization.text("合并主题")) {
                            mergeInitialMemberID = computeTopicsProjection().effectiveSelectedID
                            merging = true
                        }
                        Button(t("补记历史时间的记录…", "Backdate a record…")) { addingHistorical = true }
                        if model.state.topicRegistry.hasDismissals {
                            Button(t("重新显示项目归组建议", "Show project grouping suggestions")) {
                                Task { await model.editTopics(.resetSuggestions) }
                            }
                        }
                        Divider()
                        Button(RecallLocalization.text("资料与线索")) { references = true }
                        Button(RecallLocalization.text("更正记录")) { corrections = true }
                        Button(RecallLocalization.text("更新记忆")) { model.organizeMemoryNow() }
                            .disabled(model.isBuildingMatters || model.isOrganizingMemory)
                        Divider()
                        Toggle(RecallLocalization.text("显示历史经验提示"), isOn: Binding(
                            get: { model.state.experienceHintsEnabled },
                            set: { model.setExperienceHints($0) }
                        ))
                    } label: {
                        HStack(spacing: 5) {
                            Text(t("整理", "Manage"))
                                .font(.system(size: 13, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(RecallPalette.text)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(RecallPalette.border, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .background(RecallPalette.background)
    }

    // MARK: - Topics Split / Adaptive Workspace

    private var topicsWorkspace: some View {
        let projection = computeTopicsProjection()
        return GeometryReader { viewport in
            let splitMode = viewport.size.width >= 840 && !model.matterFiles.isEmpty
            if splitMode {
                let masterWidth = min(360, max(312, floor(viewport.size.width * 0.32)))
                HStack(spacing: 0) {
                    topicsMasterPane(splitMode: true, projection: projection)
                        .frame(width: masterWidth, height: viewport.size.height, alignment: .topLeading)
                    Rectangle()
                        .fill(RecallPalette.border)
                        .frame(width: 1, height: viewport.size.height)
                    Group {
                        if let activeID = projection.effectiveSelectedID {
                            TopicDetailContentView(
                                topicID: activeID,
                                embedded: true,
                                requestNewProject: { file in
                                    newProjectName = ""
                                    pendingProjectFor = file
                                },
                                requestMergeTopic: { file in
                                    mergeInitialMemberID = file.id
                                    merging = true
                                },
                                requestDeleteTopic: { file in
                                    pendingDelete = file
                                },
                                onAsk: { id, question in
                                    if let question {
                                        model.openTopicConversation(id, question: question)
                                    } else {
                                        model.openTopicConversation(id)
                                    }
                                }
                            )
                            .id(activeID)
                        } else {
                            emptyDetailPlaceholder
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(RecallPalette.background)
                }
            } else {
                ScrollView {
                    topicsListBody(splitMode: false, projection: projection)
                        .padding(24)
                        .frame(maxWidth: 960)
                        .frame(maxWidth: .infinity)
                        .background(RecallThinScrollerConfigurator())
                }
                .clipped()
            }
        }
    }

    private func topicsMasterPane(splitMode: Bool, projection: TopicsProjection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                topicSearchField(placeholder: t("搜索主题、进展或旧名称", "Search topics, progress or old names"))
                filterChipsRow(split: projection.split, totalCount: projection.totalCount)
                if !model.matterFiles.isEmpty { topicListControls }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 2)

            if let message = model.matterBuildMessage {
                HStack(spacing: 6) {
                    Text(RecallLocalization.text(message))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        model.clearMatterBuildMessage()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("关闭提示", "Dismiss notice"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))
                .padding(.horizontal, 14)
            }

            ScrollView {
                topicsListBody(splitMode: splitMode, projection: projection)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 18)
                    .background(RecallThinScrollerConfigurator())
            }
            .clipped()
        }
        .background(RecallPalette.background)
    }

    private func topicSearchField(placeholder: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(RecallPalette.secondary)
            TextField(placeholder, text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("清空搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(RecallPalette.border, lineWidth: 1)
        )
    }

    private func filterChipsRow(split: (active: [MatterFile], dormant: [MatterFile], done: [MatterFile]), totalCount: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(t("进行中 \(split.active.count)", "Active \(split.active.count)"), value: .active)
                if !split.dormant.isEmpty || filter == .dormant {
                    filterChip(t("已搁置 \(split.dormant.count)", "Shelved \(split.dormant.count)"), value: .dormant)
                }
                filterChip(t("已做完 \(split.done.count)", "Done \(split.done.count)"), value: .completed)
                filterChip(t("全部 \(totalCount)", "All \(totalCount)"), value: .all)
            }
        }
    }

    private func filterChip(_ title: String, value: TopicListFilter) -> some View {
        let active = filter == value
        return Button { filter = value } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(active ? RecallPalette.accent : RecallPalette.secondary)
                .padding(.horizontal, 6).padding(.vertical, 5)
                .background(active ? RecallPalette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var topicListControls: some View {
        HStack(spacing: 12) {
            Menu {
                Picker(t("排序", "Order"), selection: $order) {
                    ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Label(order.rawValue, systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            Spacer(minLength: 0)
            Menu {
                Picker(t("筛选", "Filter"), selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Label(scope.rawValue, systemImage: "line.3.horizontal.decrease.circle")
            }
            .fixedSize()
            .foregroundStyle(scope == .any ? RecallPalette.secondary : RecallPalette.accent)
        }
        .font(RecallTypography.annotation)
        .foregroundStyle(RecallPalette.secondary)
        .menuStyle(.borderlessButton)
        .controlSize(.small)
    }

    @ViewBuilder
    private func topicsListBody(splitMode: Bool, projection: TopicsProjection) -> some View {
        let split = projection.split
        let filteredFiles = projection.filtered
        let selectedIDForList = projection.effectiveSelectedID
        LazyVStack(alignment: .leading, spacing: 2) {
            if !splitMode && !model.matterFiles.isEmpty {
                topicListControls
                HStack(spacing: 10) {
                    filterChipsRow(split: split, totalCount: projection.totalCount)
                    Spacer(minLength: 8)
                    topicSearchField(placeholder: t("搜索主题、进展或旧名称", "Search topics, progress or old names"))
                        .frame(maxWidth: 250)
                }
                .padding(.bottom, 8)
                if let message = model.matterBuildMessage {
                    Text(RecallLocalization.text(message))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                        .padding(.bottom, 6)
                }
            }

            if filteredFiles.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(t(model.matterFiles.isEmpty ? "从一件事开始" : (filter == .active && search.isEmpty ? "当前没有进行中的主题" : "没有匹配的主题"),
                           model.matterFiles.isEmpty ? "Start with a topic" : (filter == .active && search.isEmpty ? "No active topics right now" : "No matching topics")))
                        .font(.headline)
                    Text(t(model.matterFiles.isEmpty
                           ? "找回一件事的经过，让 Recall 更了解你。保存的相关记录会串联在这里，点开即可十秒看清现状与下一步。"
                           : "可以切换筛选状态或清空搜索词查看其他主题。",
                           model.matterFiles.isEmpty
                           ? "Trace how things unfolded and help Recall understand you. Related records appear together here."
                           : "Try switching status filters or clearing your search query."))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                    if model.matterFiles.isEmpty {
                        Button(t("新建主题", "New topic")) {
                            quickProgressDraft = QuickProgressDraft(topicTitle: "", lockedTopic: false)
                        }
                        .buttonStyle(.borderedProminent)
                    } else if projection.totalCount > 0 {
                        Button(t("查看全部（\(projection.totalCount)）", "Show all (\(projection.totalCount))")) {
                            search = ""
                            filter = .all
                        }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    } else {
                        Button(t("重置筛选", "Reset filters")) { search = ""; filter = .all; scope = .any }
                            .buttonStyle(.plain)
                            .foregroundStyle(RecallPalette.accent)
                    }
                }
                .recallSurface()
                .padding(.top, 4)
            } else {
                let knownLifecycle: Topic.Lifecycle? = switch filter {
                case .all: nil
                case .active: .active
                case .dormant: .dormant
                case .completed: .done
                }
                groupedTopicList(
                    Array(filteredFiles.prefix(limit)),
                    splitMode: splitMode,
                    activeID: selectedIDForList,
                    lifecycleOverride: knownLifecycle,
                    showLifecycleBadges: filter == .all,
                    quietActiveIDs: filter == .active && search.isEmpty ? Set(projection.activeQuiet.map(\.id)) : []
                )
            }

            if filteredFiles.count > limit {
                Button(RecallLocalization.text("再显示 20 条")) { limit += 20 }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }

        }
    }

    @ViewBuilder
    private func groupedTopicList(
        _ items: [MatterFile],
        splitMode: Bool,
        activeID: String?,
        lifecycleOverride: Topic.Lifecycle? = nil,
        showLifecycleBadges: Bool = false,
        quietActiveIDs: Set<String> = []
    ) -> some View {
        let hasProjects = order == .project && model.state.topicRegistry.topics.contains(where: \.isProject)
        let groups = TopicListPresentation.groupedByProject(items, registry: model.state.topicRegistry)
        let suggestion = search.isEmpty
            ? TopicListPresentation.suggestedProjectClusters(from: items, registry: model.state.topicRegistry)
                .first(where: { !model.state.topicRegistry.dismissed($0.dismissalKey) })
            : nil

        if !hasProjects || (groups.count == 1 && groups[0].project == nil) {
            if let suggestion {
                projectSuggestionStrip(suggestion)
                    .padding(.bottom, 6)
            }
            activeSplitOrFlatRows(
                items,
                splitMode: splitMode,
                activeID: activeID,
                lifecycleOverride: lifecycleOverride,
                showLifecycleBadges: showLifecycleBadges,
                quietActiveIDs: quietActiveIDs
            )
        } else {
            ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, group in
                if let project = group.project {
                    let isCollapsed = collapsedProjectIDs.contains(project.id)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Button {
                                if isCollapsed { collapsedProjectIDs.remove(project.id) }
                                else { collapsedProjectIDs.insert(project.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 10, weight: .bold))
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                    Text(project.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text("\(group.files.count)")
                                        .font(.system(size: 12).monospacedDigit())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(RecallPalette.border.opacity(0.55), in: Capsule())
                                }
                                .foregroundStyle(RecallPalette.secondary)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Menu {
                                Button(t("重命名项目…", "Rename project…")) {
                                    renameProjectDraft = project.title
                                    pendingProjectRename = project
                                }
                                Divider()
                                Button(t("解散项目…", "Remove project…"), role: .destructive) {
                                    pendingProjectDelete = project
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(RecallPalette.secondary)
                                    .frame(width: 24, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help(t("项目操作", "Project actions"))
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, groupIndex == 0 ? 4 : 10)
                        .padding(.bottom, 4)

                        if !isCollapsed {
                            compactTopicRows(group.files, splitMode: splitMode, activeID: activeID, lifecycleOverride: lifecycleOverride, showLifecycleBadges: showLifecycleBadges)
                        }
                    }
                } else {
                    if groups.count > 1 {
                        Text(t("未归入项目", "Unassigned"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                    }
                    if let suggestion {
                        projectSuggestionStrip(suggestion)
                            .padding(.bottom, 6)
                    }
                    activeSplitOrFlatRows(
                        group.files,
                        splitMode: splitMode,
                        activeID: activeID,
                        lifecycleOverride: lifecycleOverride,
                        showLifecycleBadges: showLifecycleBadges,
                        quietActiveIDs: quietActiveIDs
                    )
                }
            }
        }
    }

    private func projectSuggestionStrip(_ suggestion: TopicListPresentation.ProjectClusterSuggestion) -> some View {
        let count = suggestion.files.count
        let name = suggestion.suggestedProjectTitle
        let prompt = suggestion.existingProjectID != nil
            ? t("\(count) 个主题可归入「\(name)」", "Move \(count) topics to “\(name)”")
            : t("\(count) 个主题可新建项目「\(name)」", "Group \(count) topics in a new project “\(name)”")
        return HStack(spacing: 8) {
            Button { previewCluster = suggestion } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                    Text(prompt).foregroundStyle(RecallPalette.text).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(t("预览", "Preview")).fontWeight(.medium).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(RecallPalette.accent)
            .help(prompt)
            Button {
                Task { await model.editTopics(.dismiss(suggestion.dismissalKey)) }
            } label: {
                Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(RecallPalette.secondary)
            .help(t("忽略这组", "Dismiss this group"))
            .accessibilityLabel(t("忽略这组", "Dismiss this group"))
        }
        .font(RecallTypography.annotation)
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(RecallPalette.border))
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func activeSplitOrFlatRows(
        _ items: [MatterFile],
        splitMode: Bool,
        activeID: String?,
        lifecycleOverride: Topic.Lifecycle?,
        showLifecycleBadges: Bool,
        quietActiveIDs: Set<String>
    ) -> some View {
        let focused = quietActiveIDs.isEmpty ? items : items.filter { !quietActiveIDs.contains($0.id) }
        let quiet = quietActiveIDs.isEmpty ? [] : items.filter { quietActiveIDs.contains($0.id) }
        if !focused.isEmpty {
            compactTopicRows(focused, splitMode: splitMode, activeID: activeID, lifecycleOverride: lifecycleOverride, showLifecycleBadges: showLifecycleBadges)
        }
        if !quiet.isEmpty {
            DisclosureGroup("7 天以上未更新（\(quiet.count)）") {
                compactTopicRows(quiet, splitMode: splitMode, activeID: activeID, lifecycleOverride: lifecycleOverride, showLifecycleBadges: showLifecycleBadges)
            }.font(.caption).padding(.top, 8)
        }
    }

    @ViewBuilder
    private func compactTopicRows(
        _ items: [MatterFile],
        splitMode: Bool,
        activeID: String?,
        lifecycleOverride: Topic.Lifecycle?,
        showLifecycleBadges: Bool
    ) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, file in
            let summary = model.topicCardSummary(for: file)
            let lifecycle = lifecycleOverride ?? TopicListPresentation.lifecycle(for: file, registry: model.state.topicRegistry)
            let isSelected = splitMode && activeID == file.id

            TopicListRowView(
                file: file,
                summary: summary,
                lifecycle: lifecycle,
                isSelected: isSelected,
                isPinned: model.state.topicRegistry.pinned(file.id),
                isSaving: model.completingMatterIDs.contains(file.id),
                showLifecycleBadge: showLifecycleBadges,
                onSelect: {
                    if splitMode {
                        selectedTopicID = file.id
                    } else {
                        model.topicToOpen = file.id
                    }
                },
                onMarkDone: {
                    Task { await model.completeMatter(file) }
                },
                onShelve: {
                    Task { await model.setTopicLifecycle(id: file.id, fallbackTitle: file.title, lifecycle: .dormant) }
                },
                onResume: {
                    Task { await model.reopenTopic(file) }
                }
            )
            .accessibilityIdentifier("open-topic-" + file.id)
            .contextMenu {
                topicContextMenu(file, lifecycle: lifecycle)
            }

            if index < items.count - 1 {
                Divider()
                    .opacity(0.35)
                    .padding(.horizontal, 10)
            }
        }
    }

    private var emptyDetailPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(RecallPalette.accent)
            Text(t("选择一个主题查看现状与经过", "Select a topic to see where it stands"))
                .font(.headline)
            Text(t("左侧点选任意主题，快速看清现状、卡点、经过，并顺手往下推。", "Choose any topic on the left to inspect its status, timeline, and next actions."))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tabButton(_ title: String, english: String, value: MatterWorkspaceTab) -> some View {
        Button { tab = value } label: {
            Text(RecallLocalization.both(title, english))
                .font(.system(size: 14, weight: tab == value ? .semibold : .regular))
                .foregroundStyle(tab == value ? RecallPalette.accent : RecallPalette.secondary)
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) {
                    if tab == value { Rectangle().fill(RecallPalette.accent).frame(height: 2) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    /// Unified right-click menu matching the Topic Detail action vocabulary (`记下进展`、`做完了`、`先放下`、`继续问`、`归入项目`).
    @ViewBuilder
    private func topicContextMenu(_ file: MatterFile, lifecycle: Topic.Lifecycle) -> some View {
        let pinned = model.state.topicRegistry.pinned(file.id)
        Button(pinned ? "取消置顶" : "置顶主题") { Task { await model.editTopics(.pin(file.id, !pinned)) } }
        Button(t("记下进展", "Log progress")) {
            quickProgressDraft = QuickProgressDraft(topicTitle: file.title, lockedTopic: true)
        }
        if lifecycle == .active {
            Button(t("标记已完成", "Mark as done")) {
                Task { await model.completeMatter(file) }
            }
            .disabled(model.completingMatterIDs.contains(file.id))

            Button(t("先放下（搁置）", "Shelve for now")) {
                Task { await model.setTopicLifecycle(id: file.id, fallbackTitle: file.title, lifecycle: .dormant) }
            }
        } else {
            Button(t("恢复跟进", "Resume")) {
                Task { await model.reopenTopic(file) }
            }
            if lifecycle == .dormant {
                Button(t("标记已完成", "Mark as done")) {
                    Task { await model.completeMatter(file) }
                }
            }
        }

        Button(t("继续问", "Continue asking")) {
            model.openTopicConversation(file.id)
        }

        Divider()

        Menu(t("归入项目", "Project")) {
            let currentParentID = model.state.topicRegistry.resolvedTopic(for: file)?.parentID
            ForEach(model.state.topicRegistry.topics.filter(\.isProject)) { project in
                Button {
                    Task { await model.assignProject("topic:" + project.id.uuidString, to: file) }
                } label: {
                    if currentParentID == project.id {
                        Label(project.title, systemImage: "checkmark")
                    } else {
                        Text(project.title)
                    }
                }
            }
            if currentParentID != nil {
                Divider()
                Button(t("移出项目", "Remove from project")) {
                    Task { await model.assignProject(nil, to: file) }
                }
            }
            Divider()
            Button(t("新建项目…", "New project…")) {
                newProjectName = ""
                pendingProjectFor = file
            }
        }
        Button(t("合并到其他主题…", "Merge with another topic…")) {
            mergeInitialMemberID = file.id
            merging = true
        }
        if file.id.hasPrefix("group:") {
            Button(t("拆分合并主题", "Undo merge")) {
                model.undoTopicMerge(file.id)
            }
        }
        Divider()
        Button(t("删除主题（保留原始记录）…", "Delete topic (keep records)…"), role: .destructive) {
            pendingDelete = file
        }
    }

    private func syncSelectionAndDestination() {
        let split = TopicListPresentation.sections(model.matterFiles, registry: model.state.topicRegistry)
        if filter == .active && split.active.isEmpty && !model.matterFiles.isEmpty {
            filter = .all
        }
        if let requestedID = model.selectedWorkspaceTopicID {
            tab = .topics
            search = ""; filter = .all; scope = .any
            selectedTopicID = requestedID
            model.selectedWorkspaceTopicID = nil
        } else if selectedTopicID == nil {
            selectedTopicID = computeTopicsProjection().effectiveSelectedID
        }
        if case .knowledge = model.destination { tab = .knowledge; model.destination = nil }
        if case .record = model.destination { tab = .timeline }
    }
}

private struct TopicListRowView: View {
    let file: MatterFile
    let summary: TopicReading.TopicCardSummary
    let lifecycle: Topic.Lifecycle
    let isSelected: Bool
    let isPinned: Bool
    let isSaving: Bool
    let showLifecycleBadge: Bool
    let onSelect: () -> Void
    let onMarkDone: () -> Void
    let onShelve: () -> Void
    let onResume: () -> Void

    @State private var isHovered = false

    private var quietLabel: String? {
        TopicListPresentation.quietActiveLabel(for: file, lifecycle: lifecycle)
    }

    private var statusBadge: (title: String, tone: RecallStatusTone)? {
        if lifecycle == .active {
            if file.latest.status == .blocked {
                return (t("卡住了", "Blocked"), .warning)
            }
            if file.latest.status == .pending {
                return (file.latest.topicStage, .neutral)
            }
            if ["待验收","未确认","本地提交"].contains(file.latest.topicStage) { return (file.latest.topicStage, .neutral) }
            if TopicListPresentation.isSubmittedWaiting(file) {
                return (t("已提交", "Submitted"), .neutral)
            }
            return nil
        }
        guard showLifecycleBadge else { return nil }
        switch lifecycle {
        case .dormant:
            return (t("已搁置", "Shelved"), .neutral)
        case .done, .archived:
            return (t("已做完", "Done"), .accent)
        case .active:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(RecallPalette.accent) }
                Text(file.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isHovered && !isSaving && (lifecycle == .active || lifecycle == .dormant) {
                    HStack(spacing: 4) {
                        if lifecycle == .dormant {
                            Button(action: onResume) {
                                Image(systemName: "arrow.uturn.backward.circle")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(RecallPalette.accent)
                                    .frame(width: 22, height: 18)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(t("恢复跟进", "Resume"))
                        }
                        Button(action: onMarkDone) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(RecallPalette.accent)
                                .frame(width: 22, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(t("完成整个主题", "Complete topic"))
                        if lifecycle == .active {
                            Button(action: onShelve) {
                                Image(systemName: "pause.circle")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(RecallPalette.secondary)
                                    .frame(width: 22, height: 18)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(t("先放下（已搁置）", "Shelve for now"))
                        }
                    }
                    .fixedSize()
                } else if let quietLabel {
                    Text(quietLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize()
                } else {
                    Text(TopicListPresentation.relativeTime(file.latest.date))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize()
                }
            }

            HStack(alignment: .center, spacing: 6) {
                if let badge = statusBadge {
                    RecallStatusBadge(title: badge.title, tone: badge.tone, compact: true)
                        .fixedSize()
                }

                Text(summary.headline)
                    .font(.system(size: 12.5))
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isSaving {
                    Text(t("保存中…", "Saving…"))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize()
                } else if summary.timelineCount > 1 {
                    Text(t("\(summary.timelineCount) 条进展", "\(summary.timelineCount) updates"))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize()
                        .help(t("共 \(summary.timelineCount) 条进展记录", "\(summary.timelineCount) recorded updates"))
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? RecallPalette.selected : (isHovered ? RecallPalette.surface.opacity(0.75) : Color.clear))
        }
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(RecallPalette.accent)
                    .frame(width: 3)
                    .padding(.vertical, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Floating Topic Detail (from Today / Global Search / Narrow Mode)

struct TopicDetailView: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicID: String
    let onDismiss: () -> Void
    @State private var pendingProjectFor: MatterFile?
    @State private var newProjectName = ""
    @State private var pendingDelete: MatterFile?
    @State private var mergeInitialMemberID: String?

    private var preferredHeight: CGFloat {
        let count = model.matterFiles.first(where: { $0.id == topicID })?.events.count ?? 2
        return min(720, max(480, 380 + CGFloat(min(count, 4)) * 80))
    }

    var body: some View {
        TopicDetailContentView(
            topicID: topicID,
            embedded: false,
            onDismiss: onDismiss,
            requestNewProject: { file in
                newProjectName = ""
                pendingProjectFor = file
            },
            requestMergeTopic: { file in
                mergeInitialMemberID = file.id
            },
            requestDeleteTopic: { file in
                pendingDelete = file
            },
            onAsk: { id, question in
                onDismiss()
                if let question {
                    model.openTopicConversation(id, question: question)
                } else {
                    model.openTopicConversation(id)
                }
            }
        )
        .frame(minWidth: 620, idealWidth: 760, minHeight: 400, idealHeight: preferredHeight)
        .background(RecallPalette.background)
        .alert(t("新建项目", "New project"),
               isPresented: Binding(get: { pendingProjectFor != nil }, set: { if !$0 { pendingProjectFor = nil } })) {
            TextField(t("例如：Recall 优化", "e.g. Recall polish"), text: $newProjectName)
            Button(t("取消", "Cancel"), role: .cancel) { pendingProjectFor = nil }
            Button(t("创建", "Create")) {
                let file = pendingProjectFor
                let name = newProjectName
                pendingProjectFor = nil
                Task { await model.createProject(named: name, moving: file) }
            }
        }
        .sheet(isPresented: Binding(get: { mergeInitialMemberID != nil }, set: { if !$0 { mergeInitialMemberID = nil } })) {
            TopicMergeSheet(initialMemberID: mergeInitialMemberID).environmentObject(model)
        }
        .confirmationDialog(t("删除这个主题？", "Delete this topic?"),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { file in
            Button(t("删除主题（保留原始记录）", "Delete topic (keep records)"), role: .destructive) {
                pendingDelete = nil
                Task {
                    await model.deleteTopic(file)
                    onDismiss()
                }
            }
        } message: { _ in
            Text(t("只移除主题、小结与完成标记，原始记录和截图不会删除。", "Only the topic, its summary and completion mark are removed. Records and screenshots are kept."))
        }
    }
}

// MARK: - Three-Layer Topic Detail: 「现状 → 经过 → 动作」

private struct TopicSourcesSheetRequest: Identifiable {
    let id = UUID()
    let title: String
    let evidenceIDs: [UUID]
    let quotes: [String]
    let context: String
}

private struct TopicDetailContentView: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicID: String
    let embedded: Bool
    var onDismiss: (() -> Void)? = nil
    let requestNewProject: (MatterFile) -> Void
    let requestMergeTopic: (MatterFile) -> Void
    let requestDeleteTopic: (MatterFile) -> Void
    let onAsk: (String, String?) -> Void

    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var showsInlineComposer = false
    @State private var progressStatus: WorkEpisodeStatus = .progressed
    @State private var composerMarksNextStep = false
    @State private var showsOlderEntries = false
    @State private var agreement = false
    @State private var aliases = false
    @State private var sourcesSheet: TopicSourcesSheetRequest?
    @State private var movingRecords = false
    @State private var milestonesOnly = false
    @State private var mergePreview: MatterFile?
    @State private var correcting: MatterEvent?
    @State private var expandedTimelineIDs: Set<UUID> = []
    @State private var isShelving = false
    @State private var shelvingFailed = false

    private var file: MatterFile? {
        let lookup = model.matterFileLookupTable()
        return lookup[topicID] ?? lookup[model.state.canonicalTopicID(topicID)]
    }

    private func topicAgreements(for file: MatterFile) -> [MemoryClaim] {
        let canonical = model.state.canonicalTopicID(file.id)
        return model.state.memoryKnowledge.claims.filter { claim in
            claim.usable() && claim.kind.isPersonal && claim.scope == .project
                && (claim.scopeID == file.id || model.state.canonicalTopicID(claim.scopeID ?? "") == canonical)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let file {
                let reading = TopicReading(file: file, review: model.state.topicReviews.first { $0.id == file.id })
                let lifecycle = TopicListPresentation.lifecycle(for: file, registry: model.state.topicRegistry)
                let registered = model.state.topicRegistry.resolvedTopic(for: file)
                let parentProject = registered?.parentID.flatMap { model.state.topicRegistry.topic(id: $0) }
                let linkedReminders = model.relatedReminders(for: file)
                let dossier = model.dossierContext(for: file).dossier

                dossierHeader(file: file, reading: reading, lifecycle: lifecycle, registered: registered, parentProject: parentProject)
                    .onAppear { model.checkReentryBrief(for: file.id) }
                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if showsInlineComposer {
                            TopicInlineProgressComposer(
                                file: file,
                                isPresented: $showsInlineComposer,
                                status: $progressStatus,
                                marksNextStep: $composerMarksNextStep
                            )
                        }

                        if model.generatingTopicID == file.id {
                            summaryProgressRow
                        }

                        if let mergeSuggestion = TopicListPresentation.suggestedMergePartner(
                            for: file,
                            in: model.matterFiles,
                            state: model.state
                        ), !model.state.topicRegistry.dismissed(mergeSuggestion.id) {
                            similarTopicMergeBanner(file: file, suggestion: mergeSuggestion)
                        }

                        topicSummaryCard(
                            file: file,
                            reading: reading,
                            lifecycle: lifecycle,
                            linkedReminders: linkedReminders,
                            dossier: dossier
                        )
                        TopicArchiveView(file: file, dossier: dossier) { event in
                            sourcesSheet = TopicSourcesSheetRequest(title: file.title, evidenceIDs: event.evidenceIDs,
                                quotes: event.quotes, context: event.detail)
                        }

                        let agreements = topicAgreements(for: file)
                        if !agreements.isEmpty {
                            agreementsBanner(agreements)
                        }

                        TopicStanceTimelineCard(topicUUID: registered?.id, topicTitle: file.title)

                        if embedded || reading.timelineEntries.count > 1 || reading.hasUpdatedSummary {
                            storyTimelineSection(file: file, reading: reading, dossier: dossier)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, embedded ? 24 : 28)
                    .frame(maxWidth: 880, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RecallThinScrollerConfigurator())
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    if !embedded {
                        LinearGradient(
                            colors: [RecallPalette.background.opacity(0), RecallPalette.background.opacity(0.92)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 18)
                        .allowsHitTesting(false)
                    }
                }

                TopicDetailActionFooter(
                    file: file,
                    reading: reading,
                    lifecycle: lifecycle,
                    embedded: embedded,
                    isComposerPresented: showsInlineComposer,
                    isShelving: isShelving,
                    shelvingFailed: shelvingFailed,
                    onToggleComposer: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            composerMarksNextStep = false
                            progressStatus = file.latest.status == .blocked ? .blocked : .progressed
                            showsInlineComposer.toggle()
                        }
                    },
                    onShelve: { shelve(file) },
                    onScheduleReminder: { openScheduleReminder(file: file, reading: reading) },
                    onAsk: onAsk
                )
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("这个主题已移除或暂无内容", "This topic is no longer available"))
                        .font(.headline)
                    if let onDismiss {
                        Button(t("关闭", "Close"), action: onDismiss)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .sheet(isPresented: $agreement) {
            if let file {
                let topic = MemoryEntity(id: file.id, name: file.title, aliases: [], kind: "topic", sourceIDs: file.evidenceIDs)
                MemoryAgreementEditor(claim: nil, topics: [topic], initialTopic: topic) { content, scope, scopeID, until in
                    await model.saveMemoryAgreement(content: content, scope: scope, scopeID: scopeID, validUntil: until)
                }
            }
        }
        .sheet(isPresented: $aliases) {
            if let file, let entity = model.state.memoryKnowledge.entities.first(where: { $0.id == file.id }) {
                MemoryAliasEditor(entity: entity) { await model.saveMemoryAliases(entity: entity, text: $0) }
            }
        }
        .sheet(item: $sourcesSheet) { request in
            RecallSourcesView(
                title: request.title,
                ids: request.evidenceIDs,
                quotes: request.quotes,
                context: request.context
            ).environmentObject(model)
        }
        .sheet(isPresented: $movingRecords) {
            if let file { TopicMoveSheet(file: file).environmentObject(model) }
        }
        .sheet(item: $mergePreview) { partner in
            TopicMergeSheet(initialMemberID: topicID, partnerID: partner.id).environmentObject(model)
        }
        .sheet(item: $correcting) { event in
            MatterCorrectionSheet(event: event) { model.correctMatter($0); correcting = nil }
        }
    }

    // MARK: - Header

    private func dossierHeader(
        file: MatterFile,
        reading: TopicReading,
        lifecycle: Topic.Lifecycle,
        registered: Topic?,
        parentProject: Topic?
    ) -> some View {
        let allAliases = Array(Set((registered?.aliases ?? []) + (model.state.memoryKnowledge.entities.first { $0.id == file.id }?.aliases ?? []))).sorted()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                if isRenaming {
                    HStack(spacing: 8) {
                        TextField(t("输入新的主题名称", "New topic name"), text: $renameDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.headline)
                            .onSubmit { commitRename(file) }
                        Button(t("保存", "Save")) { commitRename(file) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        Button(t("取消", "Cancel")) { isRenaming = false }
                            .controlSize(.small)
                    }
                } else {
                    Text(file.title)
                        .font(.title2.bold())
                        .foregroundStyle(RecallPalette.text)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if !embedded {
                    Button {
                        model.openTopicInWorkspace(file.id)
                    } label: {
                        HStack(spacing: 4) {
                            Text(t("在记忆中查看", "Open in Memory"))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(RecallTypography.annotation.weight(.medium))
                        .foregroundStyle(RecallPalette.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(RecallPalette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(RecallPalette.border.opacity(0.75), lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(t("在「记忆」完整时间线中打开这个主题", "Open full timeline in Memory"))
                }

                headerOverflowMenu(file: file, hasAliases: !allAliases.isEmpty)

                if !embedded, let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(t("关闭", "Close"))
                }
            }

            TopicFlowLayout(spacing: 10, lineSpacing: 6) {
                lifecyclePillMenu(file: file, lifecycle: lifecycle)
                Menu {
                    Button("自动识别") { Task { await model.editTopics(.kind(file.id, nil)) } }
                    ForEach(TopicKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { Task { await model.editTopics(.kind(file.id, kind)) } }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.state.topicRegistry.kind(for: file).rawValue)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RecallPalette.surface, in: Capsule())
                    .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                projectAssignmentMenu(file: file, parentProject: parentProject)
                Text(headerUpdatedMeta(reading.lastConfirmedDate))
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
            }

            if !allAliases.isEmpty {
                Text(t("旧名称：", "Formerly: ") + allAliases.joined(separator: "、"))
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private func projectAssignmentMenu(file: MatterFile, parentProject: Topic?) -> some View {
        let projects = model.state.topicRegistry.topics.filter(\.isProject)
        return Menu {
            ForEach(projects) { project in
                Button {
                    Task { await model.assignProject("topic:" + project.id.uuidString, to: file) }
                } label: {
                    if parentProject?.id == project.id {
                        Label(project.title, systemImage: "checkmark")
                    } else {
                        Text(project.title)
                    }
                }
            }
            if parentProject != nil {
                Divider()
                Button(t("移出项目", "Remove from project")) {
                    Task { await model.assignProject(nil, to: file) }
                }
            }
            if !projects.isEmpty { Divider() }
            Button(t("新建项目…", "New project…")) {
                requestNewProject(file)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                Text(parentProject?.title ?? t("未归入项目", "No project"))
                    .lineLimit(1)
                    .frame(maxWidth: 180)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(RecallTypography.annotation)
            .foregroundStyle(parentProject == nil ? RecallPalette.secondary : RecallPalette.text.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RecallPalette.surface, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(t("点击归入或更换所属项目", "Assign or change project"))
    }

    private func headerOverflowMenu(
        file: MatterFile,
        hasAliases: Bool
    ) -> some View {
        let canEditEntityAliases = hasAliases && model.state.memoryKnowledge.entities.contains(where: { $0.id == file.id })
        return Menu {
            let pinned = model.state.topicRegistry.pinned(file.id)
            Button(pinned ? t("取消置顶", "Unpin topic") : t("置顶主题", "Pin topic")) {
                Task { await model.editTopics(.pin(file.id, !pinned)) }
            }
            Button(t("重命名…", "Rename…")) {
                renameDraft = file.title
                isRenaming = true
            }
            Button(t("拆分或移动记录…", "Split or move records…")) { movingRecords = true }
            Button(t("合并到其他主题…", "Merge with another topic…")) {
                requestMergeTopic(file)
            }
            if file.id.hasPrefix("group:") {
                Button(t("拆分合并主题", "Undo merge")) {
                    model.undoTopicMerge(file.id)
                }
            }
            if canEditEntityAliases {
                Button(t("合并曾用名…", "Manage former names…")) { aliases = true }
            }
            Divider()
            Button(t("重新整理小结", "Refresh summary")) {
                model.generateTopicReview(file)
            }
            .disabled(model.generatingTopicID != nil)

            Button(t("小结整理偏好…", "Summary preferences…")) {
                agreement = true
            }
            Button(t("整理成报告…", "Create report…")) {
                model.reviewTopicToOpen = WeeklyReviewEngine.topicID(for: file)
                model.reviewsRequested = true
                onDismiss?()
            }
            Divider()
            Button(t("删除主题（保留原始记录）…", "Delete topic (keep records)…"), role: .destructive) {
                requestDeleteTopic(file)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RecallPalette.secondary)
                .frame(width: 28, height: 28)
                .background(RecallPalette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(RecallPalette.border.opacity(0.75), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(t("更多操作", "More actions"))
        .accessibilityLabel(t("更多操作", "More actions"))
    }

    private func openAllTopicSources(file: MatterFile, reading: TopicReading) {
        guard !file.evidenceIDs.isEmpty else { return }
        let allQuotes = file.events.reversed().flatMap(\.quotes)
        let context = ([file.title, reading.conciseStatusLine] + file.events.suffix(3).map(\.detail))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        sourcesSheet = TopicSourcesSheetRequest(
            title: file.title,
            evidenceIDs: file.evidenceIDs,
            quotes: allQuotes,
            context: context
        )
    }

    private func openScheduleReminder(file: MatterFile, reading: TopicReading) {
        let hint = reading.openNextAction ?? reading.headline
        model.prepareReminder(
            title: file.title + (hint.isEmpty ? "" : "：" + String(hint.prefix(36))),
            detail: reading.currentStatusSummary,
            sourceIDs: file.latest.evidenceIDs
        )
    }

    private func headerUpdatedMeta(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0
        if days <= 0 { return t("状态更新于今天", "Updated today") }
        if days == 1 { return t("状态更新于昨天", "Updated yesterday") }
        let monthDay = date.formatted(.dateTime.month().day())
        return t("状态更新于 \(monthDay)", "Updated \(monthDay)")
    }

    private func commitRename(_ file: MatterFile) {
        let targetName = renameDraft
        Task {
            if await model.renameTopic(file, to: targetName) {
                isRenaming = false
            }
        }
    }

    private func lifecyclePillMenu(file: MatterFile, lifecycle: Topic.Lifecycle) -> some View {
        let tone: RecallStatusTone
        let labelText: String
        switch lifecycle {
        case .done, .archived:
            tone = .accent
            labelText = t("已完成", "Done")
        case .dormant:
            tone = .neutral
            labelText = t("已搁置", "Shelved")
        case .active:
            if file.latest.status == .blocked {
                tone = .warning
                labelText = t("卡住了", "Blocked")
            } else {
                tone = .accent
                labelText = t("推进中", "In progress")
            }
        }

        return Menu {
            if lifecycle != .active {
                Button(t("恢复跟进（推进中）", "Resume (In progress)")) {
                    Task { await model.reopenTopic(file) }
                }
            }
            if lifecycle == .active {
                Button(t("先放下（已搁置）", "Shelve for now")) {
                    shelve(file)
                }
            }
            if lifecycle != .done {
                Button(t("标记已完成", "Mark as done")) {
                    Task { await model.completeMatter(file) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(labelText)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tone.foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(tone.background, in: Capsule())
            .overlay(Capsule().stroke(tone.foreground.opacity(0.35), lineWidth: 1))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isShelving)
        .help(t("点击切换主题状态", "Change topic status"))
    }

    private func openComposer(status: WorkEpisodeStatus, markNextStep: Bool) {
        withAnimation(.easeInOut(duration: 0.16)) {
            progressStatus = status
            composerMarksNextStep = markNextStep
            showsInlineComposer = true
        }
    }

    // MARK: - Layer 1: 「现状 / 卡点 / 下一步 / 相关提醒」 Summary Card

    private var summaryProgressRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(t("正在整理跨日小结，下方记录仍可随时阅读…", "Updating cross-day summary; records remain readable…"))
                .font(RecallTypography.annotation)
                .foregroundStyle(RecallPalette.secondary)
            Spacer()
            Button(RecallLocalization.text("停止生成")) { model.cancelTopicReview() }
                .controlSize(.mini)
        }
    }

    private func similarTopicMergeBanner(
        file: MatterFile,
        suggestion: TopicListPresentation.TopicMergeSuggestion
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.triangle.merge")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(RecallPalette.accent)
            Text(t("可能与「\(suggestion.partner.title)」是同一件事",
                   "Looks related to “\(suggestion.partner.title)”"))
                .font(.system(size: 13))
                .foregroundStyle(RecallPalette.text.opacity(0.9))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("预览合并") { mergePreview = suggestion.partner }
                .buttonStyle(.bordered).controlSize(.small)
            Button("忽略") { Task { await model.editTopics(.dismiss(suggestion.id)) } }
                .buttonStyle(.plain).font(RecallTypography.annotation)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(RecallPalette.border, lineWidth: 1)
        )
    }

    private func topicSummaryCard(
        file: MatterFile,
        reading: TopicReading,
        lifecycle: Topic.Lifecycle,
        linkedReminders: [ReminderCandidate],
        dossier: TopicDossier
    ) -> some View {
        let isBlocked = lifecycle == .active && file.latest.status == .blocked
        let blockerText: String? = {
            guard isBlocked, let reason = reading.blockerReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
                return nil
            }
            return reason
        }()
        let summary = TopicText.summary(file, reading: reading)
        let showsSeparateBlocker = blockerText != nil
            && DailyKnowledgeEngine.topicKey(blockerText ?? "") != DailyKnowledgeEngine.topicKey(summary)
        let anchorLabel = reading.hasUpdatedSummary
            ? t("跨日小结", "Cross-day summary")
            : TopicListPresentation.relativeTime(file.latest.date) + "记录"
        let canOfferCrossDaySummary = !reading.hasUpdatedSummary
            && reading.timelineEntries.count >= 3
            && file.events.contains(where: { !$0.quotes.isEmpty })
            && model.generatingTopicID == nil

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(dossier.kind.exploratory ? "最近思考" : (dossier.kind == .writing ? "写作进展" : "现状"))
                    Text("· " + (lifecycle == .active && file.latest.topicStage == "已完成" ? "最近事项已完成" : file.latest.topicStage))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isBlocked ? RecallPalette.warning : RecallPalette.secondary)
                    Text("· " + anchorLabel)
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer(minLength: 8)
                    if canOfferCrossDaySummary {
                        Button {
                            model.generateTopicReview(file)
                        } label: {
                            Label(t("更新跨日小结", "Summarize timeline"), systemImage: "sparkles")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(RecallPalette.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    if !file.evidenceIDs.isEmpty {
                        Button {
                            openAllTopicSources(file: file, reading: reading)
                        } label: {
                            HStack(spacing: 3) {
                                Text(t("\(file.evidenceIDs.count) 条依据", "\(file.evidenceIDs.count) \(file.evidenceIDs.count == 1 ? "source" : "sources")"))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .font(RecallTypography.annotation.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(t("查看全部关联记录与引用依据", "View all linked source records and quotes"))
                    }
                }
                if lifecycle != .active || reading.openNextAction != summary {
                    Text(summary)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(RecallPalette.text)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if let blockerText, showsSeparateBlocker {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(RecallPalette.warning)
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("卡点", "Blocker"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(RecallPalette.warning)
                        Text(blockerText)
                            .font(.system(size: 13.5))
                            .foregroundStyle(RecallPalette.text.opacity(0.92))
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RecallPalette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            let suggestion = (reading.openNextAction == nil && !dossier.kind.exploratory) ? dossier.suggestion : nil
            if lifecycle == .active, (reading.openNextAction != nil || suggestion != nil || !showsInlineComposer) {
                Divider().opacity(0.5)
                if let next = reading.openNextAction {
                    let provenance = reading.nextActionOrigin == .userNote
                        ? t("来自你的留话", "From your note")
                        : t("来自当日记录", "From a saved record")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(t("下一步", "Next step"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(RecallPalette.accent)
                            Text("· " + provenance)
                                .font(RecallTypography.annotation)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        Text(next)
                            .font(.system(size: 14, weight: .medium))
                            .lineSpacing(3.5)
                            .foregroundStyle(RecallPalette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                } else {
                    HStack(spacing: 8) {
                        if let suggestion {
                            Text("建议 · " + suggestion).font(.callout).foregroundStyle(RecallPalette.secondary)
                        }
                        Spacer(minLength: 8)
                        if !showsInlineComposer {
                            Button {
                                openComposer(status: file.latest.status == .blocked ? .blocked : .progressed, markNextStep: true)
                            } label: {
                                Label(t("留一句下次从哪开始", "Add next step"), systemImage: "plus")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(RecallPalette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if model.state.cognition.settings.enabled, let brief = model.reentryBriefByTopicID[file.id],
               brief.lastStoppedDate == nil || brief.lastStoppedDate == file.latest.date,
               Set(brief.sourceIDs).isSubset(of: Set(EvidenceAccess.records(model.state).map(\.id))) {
                DisclosureGroup(t("上次跟进", "Previous context")) {
                    TopicReentryBriefCard(topicID: file.id, brief: brief)
                        .padding(.top, 6)
                    if let decision = dossier.decisions.first, let line = decision.decisionSentence, !summary.contains(line) {
                        Text(t("上次决定 · ", "Previous decision · ") + TopicText.excerpt(line)).font(.callout)
                    }
                }
                .font(RecallTypography.annotation)
                .foregroundStyle(RecallPalette.secondary)
                .id(file.id)
            }

            if !linkedReminders.isEmpty {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Label(t("相关提醒", "Reminders"), systemImage: "bell")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(RecallPalette.secondary)
                        Spacer(minLength: 8)
                        if !file.latest.evidenceIDs.isEmpty {
                            Button {
                                openScheduleReminder(file: file, reading: reading)
                            } label: {
                                Text(t("+ 设为提醒", "+ Add reminder"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(RecallPalette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !linkedReminders.isEmpty {
                        ForEach(linkedReminders.prefix(2)) { reminder in
                            Button {
                                model.destination = .reminder(reminder.id)
                                onDismiss?()
                            } label: {
                                HStack(spacing: 8) {
                                    Text(reminder.title)
                                        .font(.system(size: 13))
                                        .foregroundStyle(RecallPalette.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(reminderMetaLabel(reminder))
                                        .font(RecallTypography.annotation)
                                        .foregroundStyle(ReminderTimeline.isOverdue(reminder) ? RecallPalette.danger : RecallPalette.secondary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(RecallPalette.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .recallSurface(padding: 16)
    }

    private func reminderMetaLabel(_ reminder: ReminderCandidate) -> String {
        if reminder.status == .proposed {
            return t("待确认", "To confirm")
        }
        if let due = ReminderTimeline.effectiveDueAt(reminder) {
            return due.formatted(date: .abbreviated, time: .shortened)
        }
        return t("待处理", "Pending")
    }

    // MARK: - Layer 2: 「经过」 (De-duplicated Reverse Timeline with Adaptive Folding)

    private func storyTimelineSection(file: MatterFile, reading: TopicReading, dossier: TopicDossier) -> some View {
        let shouldFoldOlder = !milestonesOnly && reading.collapsesHistoryByDefault && !showsOlderEntries
        let visibleEntries = milestonesOnly ? dossier.milestones.reversed().map(TopicTimelineEntry.init) :
            (shouldFoldOlder ? Array(reading.timelineEntries.prefix(1)) : reading.timelineEntries)
        let olderEntries = Array(reading.timelineEntries.dropFirst())

        let lastVisibleID = (!shouldFoldOlder || olderEntries.isEmpty) ? visibleEntries.last?.id : nil

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("经过", "Timeline"))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)
                if reading.timelineEntries.count > 1 {
                    Picker("范围", selection: $milestonesOnly) {
                        Text("全部 \(reading.timelineEntries.count)").tag(false)
                        Text("演化脉络 \(dossier.milestones.count)").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Spacer()
                if embedded {
                    Button("拆分或移动…") { movingRecords = true }.buttonStyle(.plain)
                        .font(RecallTypography.annotation.monospacedDigit())
                        .foregroundStyle(RecallPalette.secondary)
                }
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(visibleEntries) { entry in
                    TopicTimelineRowView(
                        entry: entry,
                        topicTitle: file.title,
                        isLast: entry.id == lastVisibleID,
                        isExpanded: expandedTimelineIDs.contains(entry.id),
                        sources: entry.evidenceIDs.compactMap { model.captureRecord(id: $0) },
                        onToggleExpand: {
                            if expandedTimelineIDs.contains(entry.id) {
                                expandedTimelineIDs.remove(entry.id)
                            } else {
                                expandedTimelineIDs.insert(entry.id)
                            }
                        },
                        onCorrect: { correcting = entry.event },
                        onInspectSources: { title, context in
                            sourcesSheet = TopicSourcesSheetRequest(
                                title: title,
                                evidenceIDs: entry.evidenceIDs,
                                quotes: entry.event.quotes,
                                context: context
                            )
                        }
                    )
                }
            }

            if !milestonesOnly && reading.collapsesHistoryByDefault && !olderEntries.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showsOlderEntries.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showsOlderEntries ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                        Text(olderEntriesDisclosureLabel(olderEntries, expanded: showsOlderEntries))
                            .font(.callout.weight(.medium))
                    }
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func olderEntriesDisclosureLabel(_ older: [TopicTimelineEntry], expanded: Bool) -> String {
        if expanded {
            return t("收起之前的记录（\(older.count) 条）", "Hide earlier records (\(older.count))")
        }
        guard let nextOlder = older.first else {
            return t("之前的记录（\(older.count)）", "Earlier records (\(older.count))")
        }
        let dateLabel = nextOlder.date.formatted(.dateTime.month().day())
        let shortHead = String((nextOlder.headline.isEmpty ? nextOlder.body : nextOlder.headline).prefix(20))
        if older.count == 1 {
            return t("之前的记录（1 条：\(dateLabel) \(shortHead)）", "Earlier records (1: \(dateLabel) \(shortHead))")
        }
        return t("之前的记录（\(older.count) 条：\(dateLabel) \(shortHead) 等）", "Earlier records (\(older.count): \(dateLabel) \(shortHead)…)")
    }

    private func agreementsBanner(_ claims: [MemoryClaim]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(t("已启用小结整理偏好", "Summary preferences"), systemImage: "pin.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                Spacer()
                Button(t("添加", "Add")) { agreement = true }
                    .buttonStyle(.plain)
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.accent)
            }
            ForEach(claims) { claim in
                HStack(alignment: .top, spacing: 8) {
                    Text("· " + claim.content)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(t("移除", "Remove")) {
                        model.retireMemory(claim)
                    }
                    .buttonStyle(.plain)
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                }
            }
        }
        .padding(14)
        .background(RecallPalette.selected.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(RecallPalette.border, lineWidth: 1))
    }

    private func shelve(_ file: MatterFile) {
        guard !isShelving, !model.completingMatterIDs.contains(file.id) else { return }
        isShelving = true
        shelvingFailed = false
        Task {
            let saved = await model.setTopicLifecycle(id: file.id, fallbackTitle: file.title, lifecycle: .dormant)
            shelvingFailed = !saved
            isShelving = false
        }
    }
}

// MARK: - Isolated Timeline Row & Footer Views (Avoid Invalidating ScrollView on Hover / Typing)

private struct TopicTimelineRowView: View {
    let entry: TopicTimelineEntry
    let topicTitle: String
    let isLast: Bool
    let isExpanded: Bool
    let sources: [CaptureRecord]
    let onToggleExpand: () -> Void
    let onCorrect: () -> Void
    let onInspectSources: (String, String) -> Void

    @State private var isHovered = false

    private var dotColor: Color {
        switch entry.status {
        case .blocked: RecallPalette.warning
        case .pending, .explored: RecallPalette.secondary
        case .progressed, .completed: RecallPalette.accent
        }
    }

    var body: some View {
        let points = TopicProse.bullets(from: entry.body)
        let visiblePoints = isExpanded ? points : Array(points.prefix(3))
        let hiddenCount = max(0, points.count - visiblePoints.count)
        let conclusion = timelineConclusion(entry.headline, topicTitle: topicTitle)
        let showsRail = !isLast || !visiblePoints.isEmpty || !sources.isEmpty

        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .padding(.top, 6)
                    .help(RecallLocalization.text(entry.status.matterLabel))
                if showsRail {
                    Rectangle()
                        .fill(RecallPalette.border)
                        .frame(width: 1.5)
                        .frame(maxHeight: .infinity)
                        .padding(.top, 4)
                }
            }
            .frame(width: 12, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(timelineWhen(entry.date))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize()
                    if entry.status == .blocked {
                        RecallStatusBadge(title: t("卡住了", "Blocked"), tone: .warning, compact: true)
                            .fixedSize()
                    } else if entry.status == .pending {
                        RecallStatusBadge(title: entry.event.topicStage, tone: .neutral, compact: true)
                            .fixedSize()
                    }
                    if !conclusion.isEmpty {
                        Text(conclusion)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(RecallPalette.text)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    Button(action: onCorrect) {
                        Label(t("有误？", "Correct"), systemImage: "pencil")
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(RecallPalette.border.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .opacity(isHovered ? 1 : 0)
                    .animation(.easeOut(duration: 0.14), value: isHovered)
                    .help(t("更正这条记录的内容、状态或时间", "Correct what this record says, its status, or when it happened"))
                }

                if !visiblePoints.isEmpty {
                    TopicTimelineBulletsView(visiblePoints: visiblePoints)
                        .equatable()
                }

                if hiddenCount > 0 || (isExpanded && points.count > 3) {
                    Button(action: onToggleExpand) {
                        Text(isExpanded
                             ? t("收起", "Show less")
                             : t("其余 \(hiddenCount) 点", "\(hiddenCount) more"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(RecallPalette.accent)
                    }
                    .buttonStyle(.plain)
                }

                if !sources.isEmpty {
                    evidenceSummaryButton(conclusion: conclusion)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, isLast ? 0 : 18)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private func timelineWhen(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0
        let monthDay = date.formatted(.dateTime.month().day())
        if days <= 0 { return t("今天 · \(monthDay)", "Today · \(monthDay)") }
        if days == 1 { return t("昨天 · \(monthDay)", "Yesterday · \(monthDay)") }
        return monthDay
    }

    private func timelineConclusion(_ headline: String, topicTitle: String) -> String {
        let trimmed = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let topic = topicTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty, trimmed.hasPrefix(topic) else { return trimmed }
        let rest = trimmed.dropFirst(topic.count).trimmingCharacters(in: CharacterSet(charactersIn: "：:，,、 "))
        return rest.isEmpty ? trimmed : String(rest)
    }

    private func evidenceSummaryButton(conclusion: String) -> some View {
        let label = evidenceSummaryLabel(for: sources)
        let isUserOnly = sources.allSatisfy { $0.textOrigin == .userInput }
        return Button {
            let context = [topicTitle, conclusion, entry.body]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            onInspectSources(conclusion.isEmpty ? topicTitle : conclusion, context)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isUserOnly ? "square.and.pencil" : "doc.text")
                    .font(.system(size: 11))
                Text(label)
                    .font(RecallTypography.annotation)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .opacity(0.7)
            }
            .foregroundStyle(RecallPalette.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(RecallPalette.border.opacity(0.22), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: true)
        .help(t("查看这条进展的关键依据与关联记录", "View key quotes and source records for this update"))
    }

    private func evidenceSummaryLabel(for sources: [CaptureRecord]) -> String {
        var apps: [String] = []
        var seen: Set<String> = []
        for record in sources {
            let name = record.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolved = name.isEmpty ? t("记录", "Record") : name
            if seen.insert(resolved).inserted {
                apps.append(resolved)
            }
        }
        let appText: String
        if apps.count <= 2 {
            appText = apps.joined(separator: RecallLocalization.isEnglish ? ", " : "、")
        } else {
            let head = apps.prefix(2).joined(separator: RecallLocalization.isEnglish ? ", " : "、")
            appText = RecallLocalization.isEnglish ? "\(head)…" : "\(head) 等"
        }
        if sources.count == 1, let only = sources.first {
            let time = only.createdAt.formatted(date: .omitted, time: .shortened)
            return t("\(appText) \(time) · 1 条依据", "\(appText) \(time) · 1 source")
        }
        return t("\(appText) · \(sources.count) 条依据", "\(appText) · \(sources.count) sources")
    }
}

private struct TopicTimelineBulletsView: View, Equatable {
    let visiblePoints: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(visiblePoints.enumerated()), id: \.offset) { _, point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("·")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary)
                    Text(TopicProse.attributed(point))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct TopicInlineProgressComposer: View {
    @EnvironmentObject private var model: RecallAppModel
    let file: MatterFile
    @Binding var isPresented: Bool
    @Binding var status: WorkEpisodeStatus
    @Binding var marksNextStep: Bool
    @State private var progressText = ""
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(marksNextStep ? t("给下次的自己留一句", "Note for next time") : t("记下进展", "Log progress"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 6) {
                    ForEach([WorkEpisodeStatus.progressed, .blocked, .completed], id: \.self) { item in
                        RecallFilterChip(title: item.progressChoiceLabel, selected: (status == .pending ? .progressed : status) == item, capsule: true) {
                            status = item
                        }
                    }
                }
            }

            TextField(
                marksNextStep
                    ? t("写下下次接手时先从哪一步开始…", "Write what to pick up first next time…")
                    : t("写下这次做了什么、结果怎样，或给下次的自己留一句“下次从哪开始”…", "Write what happened, the outcome, or where to start next…"),
                text: $progressText,
                axis: .vertical
            )
            .lineLimit(2...5)
            .textFieldStyle(.plain)
            .padding(10)
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border, lineWidth: 1))

            HStack {
                if status != .completed {
                    Toggle(
                        t("置顶为下次首办（排到「今天」第一位）", "Pin to top of Today for next time"),
                        isOn: $marksNextStep
                    )
                    .toggleStyle(.checkbox)
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.secondary)
                } else {
                    Text(t("保存后该主题会归入已完成", "Saving marks this topic as done"))
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                }

                Spacer()

                Button(t("取消", "Cancel")) {
                    isPresented = false
                    marksNextStep = false
                    progressText = ""
                }
                .controlSize(.small)
                .disabled(isSaving)

                Button(isSaving ? t("保存中…", "Saving…") : t("保存", "Save")) {
                    let effectiveStatus: WorkEpisodeStatus = status == .pending ? .progressed : status
                    let trimmed = progressText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let nextStep: String? = (effectiveStatus != .completed && marksNextStep && !trimmed.isEmpty)
                        ? (ManualMatterNote.extractedNextAction(from: trimmed) ?? LocalBriefing.firstClause(trimmed))
                        : nil
                    let note = ManualMatterNote(
                        title: file.title,
                        detail: progressText,
                        status: effectiveStatus,
                        eventAt: .now,
                        nextAction: nextStep
                    )
                    guard note.isValid else { return }
                    isSaving = true
                    Task { @MainActor in
                        if await model.saveManualMatter(note) {
                            progressText = ""
                            marksNextStep = false
                            isPresented = false
                        }
                        isSaving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSaving || progressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .recallSurface(padding: 16)
    }
}

private struct TopicDetailActionFooter: View {
    @EnvironmentObject private var model: RecallAppModel
    let file: MatterFile
    let reading: TopicReading
    let lifecycle: Topic.Lifecycle
    let embedded: Bool
    let isComposerPresented: Bool
    let isShelving: Bool
    let shelvingFailed: Bool
    let onToggleComposer: () -> Void
    let onShelve: () -> Void
    let onScheduleReminder: () -> Void
    let onAsk: (String, String?) -> Void

    @State private var quickQuestion = ""
    @State private var isAskExpanded = false
    @FocusState private var askFieldFocused: Bool

    var body: some View {
        let kind = model.state.topicRegistry.kind(for: file)
        let prompts = lifecycle == .active && kind != .general && kind != .engineering
            ? [kind.prompt, "梳理关键决定与变化"] : Array(reading.suggestedPrompts(for: file).prefix(3))
        let hasTypedQuestion = !quickQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isBlocked = lifecycle == .active && file.latest.status == .blocked
        let prefersCompactAsk = !embedded && file.evidenceIDs.count <= 2
        let showsAskBar = !prefersCompactAsk || isAskExpanded || hasTypedQuestion
        let showsShelveError = shelvingFailed && lifecycle == .active

        if !isComposerPresented || showsAskBar || showsShelveError {
            VStack(spacing: 0) {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if !isComposerPresented {
                        HStack(spacing: 8) {
                            Button(action: onToggleComposer) {
                                Label(t("记下进展", "Log progress"), systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)

                            if lifecycle == .active {
                                if isBlocked {
                                    shelveButton
                                    markDoneButton
                                } else {
                                    markDoneButton
                                    shelveButton
                                }
                            } else {
                                Button {
                                    Task { await model.reopenTopic(file) }
                                } label: {
                                    Label(t("恢复跟进", "Resume"), systemImage: "arrow.uturn.backward")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)

                                if lifecycle == .dormant {
                                    markDoneButton
                                }
                            }

                            Spacer(minLength: 0)

                            if !showsAskBar {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        isAskExpanded = true
                                    }
                                    DispatchQueue.main.async {
                                        askFieldFocused = true
                                    }
                                } label: {
                                    Label(t("问一问", "Ask"), systemImage: "bubble.left")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .help(t("围绕这个主题提问", "Ask about this topic"))
                            }

                            if !file.latest.evidenceIDs.isEmpty {
                                Button(action: onScheduleReminder) {
                                    Image(systemName: "bell.badge")
                                }
                                .help(t("设为提醒", "Set reminder"))
                            }
                        }
                    }

                    if showsShelveError {
                        Label(t("未能放下这件事，请重试。", "Could not shelve this topic. Please retry."), systemImage: "exclamationmark.circle")
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.warning)
                    }

                    if showsAskBar {
                        HStack(spacing: 8) {
                            if !prompts.isEmpty {
                                Menu {
                                    ForEach(prompts, id: \.self) { prompt in
                                        Button(prompt) {
                                            askFieldFocused = false
                                            quickQuestion = ""
                                            onAsk(file.id, prompt)
                                        }
                                    }
                                } label: {
                                    Label(t("快捷提问", "Quick questions"), systemImage: "bubble.left")
                                        .font(RecallTypography.annotation)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                Divider().frame(height: 16)
                            } else {
                                Image(systemName: "bubble.left").foregroundStyle(RecallPalette.secondary)
                            }
                            TextField(t("问一问这件事…", "Ask about this…"), text: $quickQuestion)
                                .textFieldStyle(.plain)
                                .font(.callout)
                                .focused($askFieldFocused)
                                .onSubmit(submitQuickQuestion)
                            Button(action: submitQuickQuestion) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(hasTypedQuestion ? RecallPalette.text : RecallPalette.secondary)
                                    .frame(width: 22, height: 22)
                                    .background(RecallPalette.border.opacity(hasTypedQuestion ? 0.55 : 0.28), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hasTypedQuestion ? t("提问", "Ask") : t("打开对话", "Open chat"))
                            .help(hasTypedQuestion ? t("提问", "Ask") : t("打开对话", "Open chat"))
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 6)
                        .padding(.vertical, 7)
                        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(RecallPalette.border.opacity(askFieldFocused ? 0.95 : 0.65), lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(RecallPalette.background)
            }
        }
    }

    private var markDoneButton: some View {
        Button {
            Task { await model.completeMatter(file) }
        } label: {
            Label(model.state.topicRegistry.kind(for: file).exploratory ? t("结束跟进", "Finish") : t("标记已完成", "Mark done"), systemImage: "checkmark")
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .disabled(isShelving || model.completingMatterIDs.contains(file.id))
    }

    private var shelveButton: some View {
        Button(action: onShelve) {
            Label(isShelving ? t("正在放下…", "Shelving…") : t("先放下", "Shelve"), systemImage: "pause")
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .disabled(isShelving || model.completingMatterIDs.contains(file.id))
    }

    private func submitQuickQuestion() {
        let submitted = quickQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        quickQuestion = ""
        askFieldFocused = false
        onAsk(file.id, submitted.isEmpty ? nil : submitted)
    }
}

private struct MatterCorrectionHistorySheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var visibleCount = 20
    @State private var source: CaptureRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RecallLocalization.text("更正记录")).font(.title2.bold())
                    Text(RecallLocalization.text("回看你对内容归属、状态、主题和发生时间的调整。"))
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(RecallLocalization.text("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(24)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if model.state.matterCorrections.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(RecallPalette.accent)
                            Text(RecallLocalization.text("暂无更正记录")).font(.title3.bold())
                            Text(RecallLocalization.text("查看主题的来源时，可以更正内容。原始记录会保留，所有调整都能在这里回看。"))
                                .foregroundStyle(RecallPalette.secondary)
                        }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(model.state.matterCorrections.reversed().prefix(visibleCount))) { correction in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label(correction.kind.title, systemImage: "pencil.circle").font(.headline)
                                Spacer()
                                Text(correction.createdAt.formatted()).font(.caption).foregroundStyle(RecallPalette.secondary)
                            }
                            if !correction.text.isEmpty { Text(correction.text).textSelection(.enabled) }
                            if correction.kind == .eventDate, let date = correction.eventAt {
                                Text("发生时间改为 \(date.formatted())")
                            }
                            let sources = model.state.captures.filter { correction.evidenceIDs.contains($0.id) }
                            HStack {
                                RecallActionMenu("查看来源（\(sources.count)）") {
                                    ForEach(sources) { capture in
                                        Button((capture.sourceAppName ?? "记录") + " · " + capture.createdAt.formatted()) { source = capture }
                                    }
                                }.disabled(sources.isEmpty)
                                Spacer()
                                Button(RecallLocalization.text("删除这条更正"), role: .destructive) { model.removeMatterCorrection(correction.id) }
                            }
                            Text(RecallLocalization.text("删除更正后，会重新使用原始记录；已完成的提醒不会自动恢复。"))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                    if model.state.matterCorrections.count > visibleCount {
                        Button(RecallLocalization.text("再显示 20 条")) { visibleCount += 20 }
                    }
                }.padding(24)
            }.clipped()
        }.frame(minWidth: 640, idealWidth: 760, minHeight: 480, idealHeight: 640)
            .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
    }
}

private struct ManualMatterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let save: (ManualMatterNote) async -> Bool
    @State private var title = ""
    @State private var detail = ""
    @State private var status: WorkEpisodeStatus = .progressed
    @State private var category: ReviewCategory = .unclassified
    @State private var eventAt = Date.now
    @State private var isSaving = false
    @State private var saveError: String?
    private var note: ManualMatterNote { ManualMatterNote(title: title, detail: detail, status: status, eventAt: eventAt, reviewCategory: category) }

    init(title: String = "", save: @escaping (ManualMatterNote) async -> Bool) {
        _title = State(initialValue: title)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("补记历史时间的记录", "Backdate a record")).font(.title2.bold())
            Text(RecallLocalization.text("记下一段进展或经历。使用已有主题名称，可以接着上次的记录。"))
                .foregroundStyle(RecallPalette.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text(RecallLocalization.text("主题名称")).font(.headline)
                TextField(RecallLocalization.text("例如：账单导出修复（3–80 字）"), text: $title).textFieldStyle(.roundedBorder)
            }
            Picker(RecallLocalization.text("回顾分类"), selection: $category) {
                ForEach(ReviewCategory.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                Picker(RecallLocalization.text("当前状态"), selection: $status) {
                    ForEach([WorkEpisodeStatus.progressed, .pending, .blocked, .completed, .explored], id: \.self) {
                        Text($0.manualMatterLabel).tag($0)
                    }
                }
                DatePicker("发生时间", selection: $eventAt, in: ...Date.now)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(RecallLocalization.text("具体内容")).font(.headline)
                Text(RecallLocalization.text("记录做了什么、得到的结果，或还需要处理什么（最多 4000 字）。"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                TextEditor(text: $detail).scrollContentBackground(.hidden).frame(height: 160).padding(8)
                    .background(RecallPalette.surface)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(RecallPalette.border.opacity(0.25)))
            }
            Text(RecallLocalization.text("只保存文字到本机，不会截图或自动安排通知；原始记录可在记忆时间线查看和删除。"))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            if let saveError { Text(saveError).foregroundStyle(RecallPalette.danger).font(.callout) }
            HStack {
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }.disabled(isSaving)
                Button(isSaving ? "正在保存…" : "保存记录") {
                    isSaving = true
                    saveError = nil
                    let submitted = note
                    Task { @MainActor in
                        if await save(submitted) { dismiss() }
                        else { saveError = "未能保存，请重试。错误详情已记录到日志。" }
                        isSaving = false
                    }
                }.buttonStyle(.borderedProminent).disabled(isSaving || !note.isValid)
            }
        }.padding(28).frame(width: 660).disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
    }
}

private struct MatterCorrectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let event: MatterEvent
    let save: (MatterCorrection) -> Void
    @State private var kind: MatterCorrectionKind = .inaccurate
    @State private var text = ""
    @State private var eventDate = Date.now
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(RecallLocalization.text("更正内容")).font(.title2.bold())
            Text(event.detail).lineLimit(5).foregroundStyle(RecallPalette.secondary)
            Picker(RecallLocalization.text("如何更正"), selection: $kind) {
                ForEach(MatterCorrectionKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if kind == .separate { TextField(RecallLocalization.text("归入的主题名称"), text: $text).textFieldStyle(.roundedBorder) }
            if kind == .eventDate { DatePicker("实际发生时间", selection: $eventDate) }
            Text("更正作用于这段内容关联的 \(event.evidenceIDs.count) 条来源。原始记录保留。“不是我说的”和“结论不准确”会停止用这些来源推断；已安排的提醒只有选择“已经完成”才会关闭。")
                .font(.callout).foregroundStyle(RecallPalette.secondary)
            HStack {
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }
                Button(RecallLocalization.text("保存更正")) {
                    save(MatterCorrection(evidenceIDs: event.evidenceIDs, kind: kind, text: kind == .completed ? event.title : text, eventAt: kind == .eventDate ? eventDate : nil))
                }.buttonStyle(.borderedProminent)
                    .disabled(kind == .separate && text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
            }
        }.padding(28).frame(width: 560)
    }
}

// MARK: - Topic detail reading, flow layout, thin scroller, floating panel

struct TopicDetailOverlay: View {
    @EnvironmentObject private var model: RecallAppModel
    let topicID: String

    private func panelHeight(for containerHeight: CGFloat) -> CGFloat {
        let maxAvailable = max(480, containerHeight - 72)
        let desired = max(680, containerHeight * 0.84)
        return min(860, min(maxAvailable, desired))
    }

    private func close() {
        guard model.topicToOpen == topicID else { return }
        model.topicToOpen = nil
    }

    var body: some View {
        ZStack {
            ZStack {
                TopicDetailWindowBlur()
                Color.black.opacity(0.55)
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: close)

            GeometryReader { proxy in
                TopicDetailView(topicID: topicID, onDismiss: close)
                    .frame(
                        width: min(780, max(640, proxy.size.width - 72)),
                        height: panelHeight(for: proxy.size.height)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(RecallPalette.background)
                            .shadow(color: Color.black.opacity(0.55), radius: 36, y: 18)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }
}

private struct TopicDetailWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

@MainActor
private enum TopicProse {
    private struct Token {
        var range: Range<String.Index>
        var kind: Kind
    }

    private enum Kind {
        case file(String)
        case diff(added: Int, removed: Int)
    }

    static func bullets(from body: String) -> [String] {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var sentences: [String] = []
        var current = ""
        for character in trimmed {
            if "。！？\n".contains(character) {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { sentences.append(piece) }
                current = ""
            } else {
                current.append(character)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences.flatMap { splitGapClause($0) }
    }

    static func attributed(_ text: String) -> AttributedString {
        let tokens = tokens(in: text)
        var result = AttributedString()
        var cursor = text.startIndex
        for token in tokens where token.range.lowerBound >= cursor {
            if token.range.lowerBound > cursor {
                result += prose(String(text[cursor..<token.range.lowerBound]))
            }
            result += chip(token)
            cursor = token.range.upperBound
        }
        if cursor < text.endIndex {
            result += prose(String(text[cursor...]))
        }
        return result
    }

    private static func splitGapClause(_ sentence: String) -> [String] {
        let markers = ["，缺少", "，尚未", "，没有", "，仍未", "，还未", "，仍缺"]
        for marker in markers {
            guard let range = sentence.range(of: marker) else { continue }
            let head = sentence[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let gap = (String(marker.dropFirst()) + sentence[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.count >= 8, !gap.isEmpty { return [head, gap] }
        }
        return [sentence]
    }

    private static let addedRemovedRegex = try? NSRegularExpression(pattern: #"(?:有\s*)?(\d+)\s*行新增\s*[、，,]\s*(\d+)\s*行删除"#)
    private static let removedAddedRegex = try? NSRegularExpression(pattern: #"(?:有\s*)?(\d+)\s*行删除\s*[、，,]\s*(\d+)\s*行新增"#)
    private static let fileTokenRegex = try? NSRegularExpression(pattern: #"[A-Za-z0-9_][A-Za-z0-9_./-]*\.(?:swift|py|ts|tsx|js|jsx|json|md|go|rs|kt|java|rb|yml|yaml|toml|css|html|cpp|h|m|mm)\b"#)

    private static func tokens(in text: String) -> [Token] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var found: [(NSRange, Kind)] = []
        func collect(_ expression: NSRegularExpression?, kind: (NSTextCheckingResult, NSString) -> Kind?) {
            guard let expression else { return }
            for match in expression.matches(in: text, range: full) {
                if let value = kind(match, ns) { found.append((match.range, value)) }
            }
        }
        collect(addedRemovedRegex) { match, source in
            let added = Int(source.substring(with: match.range(at: 1))) ?? 0
            let removed = Int(source.substring(with: match.range(at: 2))) ?? 0
            return .diff(added: added, removed: removed)
        }
        collect(removedAddedRegex) { match, source in
            let removed = Int(source.substring(with: match.range(at: 1))) ?? 0
            let added = Int(source.substring(with: match.range(at: 2))) ?? 0
            return .diff(added: added, removed: removed)
        }
        collect(fileTokenRegex) { match, source in
            .file(source.substring(with: match.range))
        }
        found.sort { $0.0.location < $1.0.location }
        var accepted: [Token] = []
        var occupied = 0
        for (range, kind) in found {
            if range.location < occupied { continue }
            guard let swiftRange = Range(range, in: text) else { continue }
            accepted.append(Token(range: swiftRange, kind: kind))
            occupied = range.location + range.length
        }
        return accepted
    }

    private static func prose(_ text: String) -> AttributedString {
        var piece = AttributedString(text)
        piece.font = .system(size: 14)
        piece.foregroundColor = RecallPalette.text.opacity(0.9)
        return piece
    }

    private static func chip(_ token: Token) -> AttributedString {
        let label: String
        switch token.kind {
        case .file(let name):
            label = " \(name) "
        case .diff(let added, let removed):
            label = " +\(added) −\(removed) "
        }
        var piece = AttributedString(label)
        piece.font = .system(size: 12, weight: .medium, design: .monospaced)
        piece.foregroundColor = RecallPalette.text
        piece.backgroundColor = RecallPalette.border.opacity(0.55)
        return piece
    }
}

private struct TopicFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 640
        let rows = rows(in: width, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rows(in: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let itemY = y + floor((row.height - item.size.height) / 2)
                item.view.place(at: CGPoint(x: x, y: itemY), proposal: ProposedViewSize(width: item.size.width, height: item.size.height))
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Item {
        var view: LayoutSubview
        var size: CGSize
    }

    private struct Row {
        var items: [Item]
        var height: CGFloat
    }

    private func rows(in width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current: [Item] = []
        var x: CGFloat = 0
        var rowHeight: CGFloat = 0
        let limit = max(width, 1)
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
            if !current.isEmpty, x + size.width > limit {
                rows.append(Row(items: current, height: rowHeight))
                current = []
                x = 0
                rowHeight = 0
            }
            current.append(Item(view: subview, size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        if !current.isEmpty {
            rows.append(Row(items: current, height: rowHeight))
        }
        return rows
    }
}
