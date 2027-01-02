import SwiftUI
import RecallKit

struct GlobalMemorySearchSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    var initialQuery = ""
    var initialDates = false
    var body: some View { GlobalMemorySearchContent(workspace: model.globalSearch, initialQuery: initialQuery, initialDates: initialDates) }
}

struct GlobalMemorySearchContent: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: GlobalSearchWorkspace
    @State private var query: String
    @State private var usesDates: Bool
    @FocusState private var queryFocused: Bool
    @State private var app = ""
    @State private var topicID = ""
    @State private var start = Calendar.current.date(byAdding: .day, value: -6, to: .now) ?? .now
    @State private var end = Date.now
    private var hasFilters: Bool { !app.isEmpty || !topicID.isEmpty || usesDates || TimelineQuery.datedSearch(query) != nil }

    init(workspace: GlobalSearchWorkspace, initialQuery: String = "", initialDates: Bool = false) {
        self.workspace = workspace
        _query = State(initialValue: initialQuery); _usesDates = State(initialValue: initialDates)
    }
    private var request: GlobalMemorySearchQuery {
        let calendar = Calendar.current
        let parsed = TimelineQuery.datedSearch(query)
        return GlobalMemorySearchQuery(text: parsed?.text ?? query,
            start: usesDates ? calendar.startOfDay(for: start) : parsed?.span.start,
            end: usesDates ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) : parsed?.span.end,
            app: app.isEmpty ? nil : app,
            topicSources: topicID.isEmpty ? nil : workspace.topics.first(where: { $0.id == topicID })?.sourceIDs ?? [])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(RecallLocalization.text("搜索记忆")).font(.title2.bold())
                Spacer()
                Button(RecallLocalization.text("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            TextField(RecallLocalization.both("搜索关键词，或试试「上个月讨论的支付方案」", "Search keywords or try ‘last month payments’"), text: Binding(get: { query }, set: { input in
                query = input
                acceptSourcePrefix(input)
            }))
                .font(.system(size: 16)).textFieldStyle(.plain).focused($queryFocused)
                .padding(.horizontal, 14).padding(.vertical, 12).frame(minHeight: 52)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(queryFocused ? RecallPalette.accent : RecallPalette.border, lineWidth: queryFocused ? 1.5 : 1))
                .accessibilityIdentifier("global-memory-search-input")
            .onSubmit {
                guard workspace.query == request, !workspace.isLoading, !workspace.partial, workspace.hits.count == 1,
                      let hit = workspace.hits.first else { return }
                model.destination = hit.destination
                dismiss()
            }
            HStack {
                Picker(RecallLocalization.text("来源"), selection: $app) {
                    Text(RecallLocalization.text("全部应用")).tag("")
                    ForEach(workspace.sources, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 220)
                Picker(RecallLocalization.text("主题"), selection: $topicID) {
                    Text(RecallLocalization.text("全部主题")).tag("")
                    ForEach(workspace.topics) { Text($0.title).tag($0.id) }
                }.frame(maxWidth: 240)
                Spacer()
                if hasFilters {
                    Button(RecallLocalization.both("清除筛选", "Clear filters")) {
                        clearFilters()
                    }
                    .help(RecallLocalization.both("保留关键词，移除来源、主题和日期限制", "Keep keywords and remove app, topic and date filters"))
                }
            }
            HStack(spacing: 16) {
                Toggle(RecallLocalization.text("限定日期"), isOn: $usesDates).fixedSize()
                    .help(RecallLocalization.both("记录按保存日期、回顾按涵盖日期、提醒按提醒日期筛选。", "Filter records by saved date, reviews by covered dates, and reminders by their date."))
                if usesDates {
                    CalendarDateField(title: RecallLocalization.text("从"), date: $start)
                    CalendarDateField(title: RecallLocalization.text("到"), date: $end, earliest: start)
                }
                Spacer(minLength: 0)
            }
            Divider()
            filterChips
            HStack(spacing: 8) {
                if workspace.isLoading {
                    ProgressView().controlSize(.small)
                    Text(RecallLocalization.both("正在搜索…", "Searching…"))
                } else if !workspace.hits.isEmpty {
                    let count = workspace.hits.count
                    if workspace.partial {
                        Text(RecallLocalization.both("没有完全匹配的记录，按相关程度显示 \(count) 条", "No exact matches. Showing \(count) results by relevance."))
                    } else {
                        Text(count >= 50
                             ? RecallLocalization.both("已显示前 50 项，可添加筛选条件缩小范围", "Showing the first 50 results. Add filters to narrow them down.")
                             : RecallLocalization.both("\(count) 项结果", "\(count) results"))
                    }
                }
                Spacer()
            }.font(.caption).foregroundStyle(RecallPalette.secondary).frame(height: 18)
            if let message = workspace.message {
                HStack {
                    Text(message)
                    Button(RecallLocalization.text("重试")) { workspace.setQuery(request, debounce: false) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !workspace.isLoading, request.hasCriteria, workspace.hits.isEmpty, workspace.message == nil {
                    if hasFilters && !request.text.isEmpty {
                        Button(RecallLocalization.both("当前范围内没找到，搜索全部记录", "No matches here. Search all records")) {
                            clearFilters()
                        }.buttonStyle(.borderless)
                    } else {
                        Text(hasFilters
                             ? RecallLocalization.both("这个范围内还没有记录。", "No records in this scope.")
                             : RecallLocalization.both("没有匹配的记忆。试试更短的关键词。", "No matches. Try fewer words."))
                    }
                    }
                    if !request.hasCriteria {
                        Text(RecallLocalization.both("输入关键词或选择筛选条件，在本机查找记录、主题、回顾、提醒和长期记忆。", "Type keywords or choose filters to search local records, topics, reviews, reminders and long-term memories."))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    let words = highlightWords
                ForEach(workspace.hits) { hit in
                        Button { model.destination = hit.destination; dismiss() } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(RecallLocalization.text(hit.kind) + " · " + dateLabel(hit))
                                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                                Text(highlight(hit.title, words: words)).font(.headline)
                                Text(highlight(hit.detail, words: words)).lineLimit(3).foregroundStyle(RecallPalette.secondary)
                            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    }
                }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            }.clipped()
            if !workspace.isLoading, !request.text.isEmpty, workspace.message == nil,
               request.text.count > 10 || workspace.hits.count < 3 || workspace.partial {
                Button(RecallLocalization.both("带到「问一问」继续查找 →", "Find by meaning in Ask →")) {
                    let prompt = RecallLocalization.both("帮我找与以下描述相关的记录", "Find records related to")
                    let scope = [dateFilterLabel, app].filter { !$0.isEmpty }.joined(separator: " · ")
                    model.openAskWithPrompt([prompt, scope, request.text].filter { !$0.isEmpty }.joined(separator: "  "), topicID: topicID.isEmpty ? nil : topicID)
                    dismiss()
                }.disabled(model.isThinking).buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
                .help(model.isThinking ? RecallLocalization.both("请等当前回答结束", "Wait for the current reply") :
                    RecallLocalization.both("只填入草稿，由你决定是否发送", "Prepare a draft without sending it"))
            }

        }.padding(24).frame(minWidth: 720, idealWidth: 820, minHeight: 540, idealHeight: 670)
            .onAppear { queryFocused = true; workspace.activate(request) }
            .onDisappear { workspace.deactivate() }
            .onChange(of: workspace.sources) { _, _ in acceptSourcePrefix(query) }
        .onChange(of: request) { _, value in workspace.setQuery(value) }
            .onChange(of: start) { _, value in if end < value { end = value } }
    }
    /// Only convert a complete source name followed by a space, never a partial app name.
    private func acceptSourcePrefix(_ input: String) {
        guard app.isEmpty else { return }
        let parsed = TimelineQuery.datedSearch(input)
        let words = parsed?.text ?? input
        let lower = words.lowercased()
        guard let source = workspace.sources.filter({ !$0.isEmpty && lower.hasPrefix($0.lowercased() + " ") })
            .max(by: { $0.count < $1.count }) else { return }
        app = source
        query = (parsed?.label ?? "") + String(words.dropFirst(source.count + 1))
    }

    private var dateFilterLabel: String {
        if usesDates {
            return start.formatted(date: .abbreviated, time: .omitted) + " – " + end.formatted(date: .abbreviated, time: .omitted)
        }
        return TimelineQuery.datedSearch(query)?.label ?? ""
    }

    @ViewBuilder private var filterChips: some View {
        if hasFilters || request.text.split(whereSeparator: \.isWhitespace).count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !dateFilterLabel.isEmpty {
                        chip(dateFilterLabel) { query = request.text; usesDates = false }
                    }
                    if !app.isEmpty { chip(app) { app = "" } }
                    if !topicID.isEmpty {
                        chip(workspace.topics.first { $0.id == topicID }?.title ?? RecallLocalization.text("主题")) { topicID = "" }
                    }
                    let terms = request.text.split(whereSeparator: \.isWhitespace).map(String.init)
                    ForEach(Array(terms.prefix(10).indices), id: \.self) { index in
                        chip(terms[index]) {
                            var remaining = terms
                            remaining.remove(at: index)
                            query = (TimelineQuery.datedSearch(query)?.label ?? "") + remaining.joined(separator: " ")
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chip(_ label: String, remove: @escaping () -> Void) -> some View {
        Button { remove(); queryFocused = true } label: {
            HStack(spacing: 5) {
                Text(label).lineLimit(1).frame(maxWidth: 200)
                Image(systemName: "xmark")
            }.font(.caption).padding(.horizontal, 9).padding(.vertical, 4)
                .background(RecallPalette.selected, in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel(RecallLocalization.both("移除", "Remove") + " " + label)
    }

    private func clearFilters() {
        let words = request.text
        app = ""
        topicID = ""
        usesDates = false
        query = words
        queryFocused = true
    }

    private func dateLabel(_ hit: MemorySearchHit) -> String {
        let first = hit.date.formatted(date: .abbreviated, time: .omitted)
        guard let end = hit.endDate else { return first }
        return first + " – " + end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
    }
    private var highlightWords: [String] {
        let text = request.text
        return workspace.partial ? GlobalMemorySearch.fallbackTerms(text) : text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func highlight(_ text: String, words: [String]) -> AttributedString {
        var value = AttributedString(text)
        for term in words.prefix(16) {
            if let range = value.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive]) {
                value[range].foregroundColor = RecallPalette.accent
                value[range].font = .body.bold()
            }
        }
        return value
    }
}

