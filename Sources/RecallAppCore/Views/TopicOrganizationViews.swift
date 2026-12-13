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
    @State private var selected = Set<UUID>()
    @State private var target = ""
    @State private var remember = false
    @State private var saving = false
    @State private var failed = false
    private var chosen: [MatterEvent] { file.events.filter { selected.contains($0.id) } }
    private var name: String { target.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func apply(_ change: TopicEdit) {
        saving = true
        Task {
            if await model.editTopics(change) { dismiss() } else { failed = true }
            saving = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从「\(file.title)」拆分或移动记录").font(.title2.bold())
            Text("只调整所选记录的归属，同一来源里的其他记录保持原样。").foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(file.events.reversed()) { event in
                        Toggle(isOn: Binding(get: { selected.contains(event.id) }, set: { on in
                            if on { selected.insert(event.id) } else { selected.remove(event.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.date.formatted(date: .abbreviated, time: .shortened) + " · " + event.topicStage)
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(event.detail).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            HStack {
                TextField("输入新主题名，或选择已有主题", text: $target).textFieldStyle(.roundedBorder)
                Menu("已有主题") {
                    ForEach(model.matterFiles.filter { $0.id != file.id && !$0.id.hasPrefix("group:") }) { other in
                        Button(other.title) { target = other.title }
                    }
                }.fixedSize()
            }
            Toggle("以后遇到原主题和产品标题完全相同的记录，也按此归类", isOn: $remember)
            if failed { Text("移动失败，请检查名称、来源和工作与个人分类。").foregroundStyle(RecallPalette.warning) }
            HStack {
                Button("全选") { selected = Set(file.events.map(\.id)) }
                Button("清空") { selected.removeAll() }
                if !chosen.isEmpty && chosen.allSatisfy(model.state.topicRegistry.wasMoved) {
                    Button("撤销所选归属纠正") { apply(.undoMoves(chosen)) }
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("移动 \(selected.count) 条") { apply(.move(file, selected, name, remember)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || name.count < 2 || name.count > 80 || name == file.title)
            }
        }.padding(24).frame(width: 620, height: 500).disabled(saving).interactiveDismissDisabled(saving)
    }
}

struct TopicArchiveView: View {
    @EnvironmentObject private var model: RecallAppModel
    let file: MatterFile
    let dossier: TopicDossier
    let inspect: (MatterEvent) -> Void
    @State private var draft: String?
    @State private var saving = false

    private var registry: TopicRegistry { model.state.topicRegistry }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if dossier.items.count > 1 {
                DisclosureGroup("事项 · \(dossier.items.count)") {
                    ForEach(dossier.items) { item in
                        DisclosureGroup(item.title + " · " + (item.events.last?.topicStage ?? "")) {
                            ForEach(item.events.reversed()) { event in
                                sourceRow(event, text: event.detail)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
            if !dossier.decisions.isEmpty {
                DisclosureGroup("关键决策与原因 · \(dossier.decisions.count)") {
                    ForEach(dossier.decisions) { event in
                        sourceRow(event, text: event.decisionSentence ?? event.detail)
                    }
                }
            }
            if !dossier.materials.isEmpty {
                DisclosureGroup("成果与资料 · \(dossier.materials.count)") {
                    ForEach(dossier.materials) { item in
                        HStack {
                            sourceRow(item.event, text: item.title)
                            if let url = item.url {
                                Link("打开网页", destination: url).help(url.absoluteString)
                            }
                        }
                    }
                }
            }
            if let retrospective = dossier.retrospective {
                retrospectiveView(retrospective)
            }
            TopicConnectionsView(file: file)
        }.font(.callout).tint(RecallPalette.accent)
    }

    private func sourceRow(_ event: MatterEvent, text: String) -> some View {
        Button { inspect(event) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(event.date.formatted(date: .numeric, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                Text(text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "doc.text.magnifyingglass")
            }.padding(.vertical, 4)
        }.buttonStyle(.plain)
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
            Button("恢复复盘建议") { save(.removeLesson(file.id)) }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(saved == nil ? "完成复盘 · 待确认" : "已保存的经验").font(.headline)
                if draft != nil {
                    TextEditor(text: Binding(get: { draft ?? "" }, set: { draft = $0 }))
                        .frame(minHeight: 110).border(RecallPalette.border)
                } else {
                    Text(saved ?? candidate).textSelection(.enabled)
                }
                HStack {
                    if let draft {
                        Button("确认保存") { save(.lesson(file, draft)) }
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 2000)
                        Button("取消") { self.draft = nil }
                    } else {
                        Button(saved == nil ? "编辑并确认经验" : "编辑") { draft = saved ?? candidate }
                        if saved == nil {
                            Button("忽略") { save(.lesson(file, nil)) }
                        } else {
                            Button("删除经验", role: .destructive) { save(.removeLesson(file.id)) }
                        }
                        Button("查看依据") {
                            var source = file.latest
                            source.evidenceIDs = file.evidenceIDs
                            source.quotes = file.events.flatMap(\.quotes)
                            inspect(source)
                        }
                    }
                }.controlSize(.small)
            }.recallSurface(padding: 12).disabled(saving)
        }
    }
}

private struct TopicConnectionsView: View {
    @EnvironmentObject private var model: RecallAppModel
    let file: MatterFile

    var body: some View {
        let registry = model.state.topicRegistry
        let links = model.dossierContext(for: file).links
        let hint = TopicMatch.recommended(for: file, links: links, state: model.state, excluding: model.dismissingExperienceIDs)
        if let hint, let source = links.first(where: { $0.file.latest.id == hint.past.id }) {
            VStack(alignment: .leading, spacing: 6) {
                Label("可参考「\(source.file.title)」", systemImage: "lightbulb")
                    .font(.headline).foregroundStyle(RecallPalette.accent)
                Text(source.reason).foregroundStyle(.secondary)
                Text(TopicText.excerpt(hint.past.detail, limit: 180))
                HStack {
                    Button("查看原主题") { model.openTopicInWorkspace(source.id) }
                    let helpful = registry.helpful(hint.id)
                    Button(helpful ? "撤销有用" : "有用") { Task { await model.editTopics(.helpful(hint.id, !helpful)) } }
                    Button("不相关") { reject(source.id) }
                    Button("不再提示这条经验") { model.dismissExperience(hint) }
                }.controlSize(.small)
            }.recallSurface(padding: 12)
        }
        let others = links.filter { $0.file.latest.id != hint?.past.id }
        if !others.isEmpty {
            DisclosureGroup("相关主题 · \(others.count)") {
                ForEach(others) { link in
                    HStack {
                        Button(link.file.title) { model.openTopicInWorkspace(link.id) }
                        Text(link.reason).foregroundStyle(.secondary)
                        Spacer()
                        Button("不相关") { reject(link.id) }
                    }.buttonStyle(.plain).padding(.vertical, 5)
                }
            }
        }
    }

    private func reject(_ other: String) {
        let key = [file.id, other].sorted().joined(separator: "|")
        Task { await model.editTopics(.dismiss(key)) }
    }
}
