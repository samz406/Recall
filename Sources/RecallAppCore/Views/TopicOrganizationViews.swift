import SwiftUI
import RecallKit

struct TopicProjectPreview: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let suggestion: TopicListPresentation.ProjectClusterSuggestion
    @State private var selection: Set<String> = []
    @State private var saveTask: Task<Void, Never>?
    @State private var cancelling = false
    private var saving: Bool { saveTask != nil }
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("归入「\(suggestion.suggestedProjectTitle)」").font(.title2.bold())
            Text("根据名称前缀推荐。仅移动勾选的主题，保留原记录。").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(suggestion.files) { file in
                        Toggle(isOn: Binding(get: { selection.contains(file.id) }, set: { checked in
                            if checked { selection.insert(file.id) } else { selection.remove(file.id) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(file.title).bold()
                                Text(model.topicCardSummary(for: file).headline).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(saving)
            if saving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(cancelling ? "正在取消…" : "正在归入 \(selection.count) 个主题…").foregroundStyle(.secondary)
                }
            } else if failed {
                Text("本次归入未保存。请核对项目和所选主题后重试。").foregroundStyle(RecallPalette.warning)
            }
            HStack {
                Button("全选") { selection = Set(suggestion.files.map(\.id)) }.disabled(saving)
                Button("清空") { selection.removeAll() }.disabled(saving)
                Spacer()
                Button("取消") {
                    if let saveTask {
                        cancelling = true
                        saveTask.cancel()
                    } else {
                        dismiss()
                    }
                }.disabled(cancelling)
                Button("归入 \(selection.count) 个主题") {
                    guard !saving else { return }
                    let files = suggestion.files.filter { selection.contains($0.id) }
                    let destination: FileMemoryStore.ProjectDestination
                    if let id = suggestion.existingProjectID {
                        destination = .existing("topic:" + id.uuidString)
                    } else {
                        destination = .named(suggestion.suggestedProjectTitle)
                    }
                    failed = false
                    saveTask = Task {
                        let saved = await model.organizeProject(destination, files: files)
                        saveTask = nil
                        cancelling = false
                        if saved { dismiss() } else { failed = !Task.isCancelled }
                    }
                }.buttonStyle(.borderedProminent).disabled(saving || selection.isEmpty)
            }
        }.padding(24).frame(width: 500, height: 410).interactiveDismissDisabled(saving)
    }
}

struct TopicMoveSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let file: MatterFile
    let event: MatterEvent
    @State private var target = ""
    @State private var saving = false
    @State private var failed = false
    @FocusState private var fieldFocused: Bool

    private var name: String { target.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { name.count >= 2 && name.count <= 80 && name != file.title }

    private var candidateTopics: [MatterFile] {
        let others = model.matterFiles.filter { $0.id != file.id && !$0.id.hasPrefix("group:") }
        guard !name.isEmpty else { return others }
        return others.filter { candidate in
            if candidate.title.localizedCaseInsensitiveContains(name) { return true }
            let aliases = model.state.topicRegistry.resolvedTopic(for: candidate)?.aliases ?? []
            return aliases.contains { $0.localizedCaseInsensitiveContains(name) }
        }
    }

    private var hasExactExistingMatch: Bool {
        let others = model.matterFiles.filter { $0.id != file.id && !$0.id.hasPrefix("group:") }
        return others.contains { $0.title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private func apply(_ change: TopicEdit) {
        guard !saving else { return }
        saving = true
        failed = false
        Task {
            if await model.editTopics(change) { dismiss() } else { failed = true }
            saving = false
        }
    }

    private func submitMove() {
        guard canSubmit else { return }
        apply(.move(file, [event.id], name, false))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(RecallLocalization.both("移动这条记录", "Move this record"))
                    .font(.title2.bold())
                Text(RecallLocalization.both("从「\(file.title)」移到其他主题，原始记录和其他条目保持原样。",
                                             "Move out of “\(file.title)” without affecting source records or other entries."))
                    .font(.callout)
                    .foregroundStyle(RecallPalette.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(event.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                Text(event.detail)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(RecallPalette.border, lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RecallPalette.secondary)
                    TextField(
                        RecallLocalization.both("搜索已有主题，或输入新主题名…", "Search existing topics or type a new name…"),
                        text: $target
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($fieldFocused)
                    .onSubmit(submitMove)
                    if !target.isEmpty {
                        Button { target = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(fieldFocused ? RecallPalette.accent : RecallPalette.border, lineWidth: 1)
                )

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if canSubmit && !hasExactExistingMatch {
                            Button(action: submitMove) {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(RecallPalette.accent)
                                    Text(RecallLocalization.both("新建主题「\(name)」并移入", "Create “\(name)” and move here"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(RecallPalette.accent)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(RecallPalette.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        if candidateTopics.isEmpty && !canSubmit {
                            Text(RecallLocalization.both("没有匹配的已有主题，输入至少 2 个字即可新建主题。",
                                                         "No matching topics. Type at least 2 characters to create a new one."))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .padding(10)
                        } else {
                            ForEach(candidateTopics.prefix(40)) { other in
                                let isSelected = other.title == name
                                Button {
                                    target = other.title
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(other.title)
                                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.text)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(RecallPalette.accent)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(isSelected ? RecallPalette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(4)
                }
                .frame(height: 196)
                .background(RecallPalette.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RecallPalette.border, lineWidth: 1))
            }

            if failed {
                Text(RecallLocalization.both("移动失败，请检查名称、来源和工作与个人分类。", "Could not move record. Please check the target name and category."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.warning)
            }

            HStack {
                if model.state.topicRegistry.wasMoved(event) {
                    Button(RecallLocalization.both("撤销归属纠正", "Undo move")) {
                        apply(.undoMoves([event]))
                    }
                }
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(canSubmit
                       ? RecallLocalization.both(hasExactExistingMatch ? "移入主题" : "新建并移入", hasExactExistingMatch ? "Move to topic" : "Create & move")
                       : RecallLocalization.both("确认移动", "Move")) {
                    submitMove()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 520)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .onAppear {
            DispatchQueue.main.async { fieldFocused = true }
        }
    }
}

struct TopicArchiveView: View {
    @EnvironmentObject private var model: RecallAppModel
    let file: MatterFile
    let dossier: TopicDossier
    var topicUUID: UUID? = nil
    let inspect: (MatterEvent) -> Void
    @State private var draft: String?
    @State private var saving = false
    @State private var showsDetailsDrawer = false

    private var registry: TopicRegistry { model.state.topicRegistry }

    private var stanceCount: Int {
        guard model.state.cognition.settings.enabled, !model.state.cognition.stances.isEmpty else { return 0 }
        let normTitle = DailyKnowledgeEngine.topicKey(file.title)
        return model.state.cognition.stances.filter { stance in
            if let topicUUID, stance.topicID == topicUUID { return true }
            return DailyKnowledgeEngine.topicKey(stance.subjectLabel) == normTitle
        }.count
    }

    var body: some View {
        let links = model.dossierContext(for: file).links
        let hint = TopicMatch.recommended(for: file, links: links, state: model.state, excluding: model.dismissingExperienceIDs)
        let otherLinks = links.filter { $0.file.latest.id != hint?.past.id }
        let linkedMaterials = dossier.materials.filter { $0.url != nil }
        let hasDrawerContent = dossier.items.count > 1
            || !dossier.decisions.isEmpty
            || !linkedMaterials.isEmpty
            || !otherLinks.isEmpty
            || stanceCount > 0

        VStack(alignment: .leading, spacing: 12) {
            if let retrospective = dossier.retrospective {
                retrospectiveView(retrospective)
            }

            if let hint, let source = links.first(where: { $0.file.latest.id == hint.past.id }) {
                recommendedExperienceCard(hint: hint, source: source)
            }

            if hasDrawerContent {
                moreContextDrawer(linkedMaterials: linkedMaterials, otherLinks: otherLinks)
            }
        }
        .font(.callout)
        .tint(RecallPalette.accent)
    }

    private func moreContextDrawer(linkedMaterials: [TopicDossier.Material], otherLinks: [TopicMatch.Link]) -> some View {
        DisclosureGroup(isExpanded: $showsDetailsDrawer) {
            VStack(alignment: .leading, spacing: 10) {
                if !dossier.decisions.isEmpty {
                    decisionsDisclosure
                }
                if stanceCount > 0 {
                    TopicStanceTimelineCard(topicUUID: topicUUID, topicTitle: file.title)
                }
                if !linkedMaterials.isEmpty {
                    materialsDisclosure(linkedMaterials)
                }
                if dossier.items.count > 1 {
                    subthreadsDisclosure
                }
                if !otherLinks.isEmpty {
                    relatedTopicsDisclosure(otherLinks)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .padding(.leading, 8)
        } label: {
            HStack(spacing: 6) {
                Text(RecallLocalization.both("更多脉络与关联", "More context & links"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                Text(drawerSummary(decisions: dossier.decisions.count, stances: stanceCount, materials: linkedMaterials.count, related: otherLinks.count))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
            }
        }
        .recallSurface(padding: 14)
    }

    private var decisionsDisclosure: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(dossier.decisions) { event in
                    sourceRow(event, text: event.decisionSentence ?? event.detail)
                }
            }
            .padding(.leading, 12)
        } label: {
            Text(RecallLocalization.both("关键决策与原因 · \(dossier.decisions.count)", "Key decisions · \(dossier.decisions.count)"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RecallPalette.text)
        }
    }

    private func materialsDisclosure(_ linkedMaterials: [TopicDossier.Material]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(linkedMaterials) { item in
                    HStack {
                        sourceRow(item.event, text: item.title)
                        if let url = item.url {
                            Link(RecallLocalization.both("打开网页", "Open"), destination: url)
                                .font(.caption)
                                .help(url.absoluteString)
                        }
                    }
                }
            }
            .padding(.leading, 12)
        } label: {
            Text(RecallLocalization.both("关联资料与链接 · \(linkedMaterials.count)", "Linked materials · \(linkedMaterials.count)"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RecallPalette.text)
        }
    }

    private var subthreadsDisclosure: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(dossier.items) { item in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(item.events.reversed()) { event in
                                sourceRow(event, text: event.detail)
                            }
                        }
                        .padding(.leading, 12)
                    } label: {
                        Text(item.title + (item.events.last?.topicStage.isEmpty == false ? " · " + (item.events.last?.topicStage ?? "") : ""))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.text)
                    }
                }
            }
            .padding(.leading, 12)
        } label: {
            Text(RecallLocalization.both("子事项脉络 · \(dossier.items.count)", "Sub-threads · \(dossier.items.count)"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RecallPalette.text)
        }
    }

    private func relatedTopicsDisclosure(_ otherLinks: [TopicMatch.Link]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(otherLinks) { link in
                    HStack(spacing: 8) {
                        Button(link.file.title) { model.openTopicInWorkspace(link.id) }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.text)
                        Text(link.reason)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button(RecallLocalization.both("不相关", "Unrelated")) { reject(link.id) }
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 3)
                }
            }
            .padding(.leading, 12)
        } label: {
            Text(RecallLocalization.both("相关主题 · \(otherLinks.count)", "Related topics · \(otherLinks.count)"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RecallPalette.text)
        }
    }

    private func drawerSummary(decisions: Int, stances: Int, materials: Int, related: Int) -> String {
        var parts: [String] = []
        if decisions > 0 { parts.append(RecallLocalization.both("\(decisions) 条决策", "\(decisions) decisions")) }
        if stances > 0 { parts.append(RecallLocalization.both("\(stances) 条观点", "\(stances) stances")) }
        if materials > 0 { parts.append(RecallLocalization.both("\(materials) 条资料", "\(materials) links")) }
        if related > 0 { parts.append(RecallLocalization.both("\(related) 个相关主题", "\(related) related")) }
        return parts.joined(separator: " · ")
    }

    private func recommendedExperienceCard(hint: ExperienceHint, source: TopicMatch.Link) -> some View {
        let helpful = registry.helpful(hint.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                Text(RecallLocalization.both("可参考「\(source.file.title)」", "Related experience: \(source.file.title)"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                Spacer()
                Button(RecallLocalization.both("查看原主题", "Open")) {
                    model.openTopicInWorkspace(source.id)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(RecallPalette.accent)
            }
            Text(TopicText.excerpt(hint.past.detail, limit: 180))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(helpful ? RecallLocalization.both("已标有用", "Marked helpful") : RecallLocalization.both("有用", "Helpful")) {
                    Task { await model.editTopics(.helpful(hint.id, !helpful)) }
                }
                .buttonStyle(.bordered)
                Button(RecallLocalization.both("不相关", "Unrelated")) { reject(source.id) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(RecallPalette.secondary)
                Button(RecallLocalization.both("不再提示", "Don't show again")) { model.dismissExperience(hint) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
            }
            .controlSize(.small)
        }
        .recallSurface(padding: 14)
    }

    private func reject(_ other: String) {
        let key = [file.id, other].sorted().joined(separator: "|")
        Task { await model.editTopics(.dismiss(key)) }
    }

    private func sourceRow(_ event: MatterEvent, text: String) -> some View {
        Button { inspect(event) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(event.date.formatted(date: .numeric, time: .omitted))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(RecallPalette.secondary)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.text)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }

    private func save(_ edit: TopicEdit) {
        saving = true
        Task {
            if await model.editTopics(edit) { draft = nil }
            saving = false
        }
    }

    @ViewBuilder
    private func retrospectiveView(_ candidate: String) -> some View {
        let saved = registry.lesson(for: file)
        if registry.ignoredLesson(file) {
            HStack {
                Text(RecallLocalization.both("已忽略完成复盘建议", "Completion retrospective dismissed"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button(RecallLocalization.both("恢复复盘建议", "Restore")) { save(.removeLesson(file.id)) }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
            }
            .recallSurface(padding: 12)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(saved == nil ? RecallLocalization.both("完成复盘 · 待确认", "Retrospective · For review") : RecallLocalization.both("已保存的经验", "Saved lesson"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                if draft != nil {
                    TextEditor(text: Binding(get: { draft ?? "" }, set: { draft = $0 }))
                        .frame(minHeight: 110)
                        .border(RecallPalette.border)
                } else {
                    Text(saved ?? candidate)
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if let draft {
                        Button(RecallLocalization.both("确认保存", "Save")) { save(.lesson(file, draft)) }
                            .buttonStyle(.borderedProminent)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 2000)
                        Button(RecallLocalization.both("取消", "Cancel")) { self.draft = nil }
                            .buttonStyle(.bordered)
                    } else {
                        Button(saved == nil ? RecallLocalization.both("编辑并确认经验", "Review & save") : RecallLocalization.both("编辑", "Edit")) {
                            draft = saved ?? candidate
                        }
                        .buttonStyle(.bordered)
                        if saved == nil {
                            Button(RecallLocalization.both("忽略", "Skip")) { save(.lesson(file, nil)) }
                                .buttonStyle(.borderless)
                                .foregroundStyle(RecallPalette.secondary)
                        } else {
                            Button(RecallLocalization.both("删除经验", "Delete"), role: .destructive) { save(.removeLesson(file.id)) }
                                .buttonStyle(.borderless)
                        }
                        Spacer()
                        Button(RecallLocalization.both("查看依据", "Sources")) {
                            var source = file.latest
                            source.evidenceIDs = file.evidenceIDs
                            source.quotes = file.events.flatMap(\.quotes)
                            inspect(source)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                }
                .controlSize(.small)
            }
            .recallSurface(padding: 14)
            .disabled(saving)
        }
    }
}
