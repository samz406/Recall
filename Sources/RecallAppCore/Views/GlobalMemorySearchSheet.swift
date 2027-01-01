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
                        app = ""
                        topicID = ""
                        usesDates = false
                    query = request.text
                        queryFocused = true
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
            if workspace.isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(RecallLocalization.both("正在搜索…", "Searching…")).font(.callout).foregroundStyle(RecallPalette.secondary)
                }
            }
            filterChips
            if workspace.partial {
                Text(RecallLocalization.both("没有完全匹配的记录，以下 \(workspace.hits.count) 条可能相关", "No exact matches. Showing \(workspace.hits.count) possible matches."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if let message = workspace.message {
                HStack {
                    Text(message)
                    Button(RecallLocalization.text("重试")) { workspace.setQuery(request, debounce: false) }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !workspace.isLoading, request.hasCriteria, workspace.hits.isEmpty, workspace.message == nil {
                        let parts = Self.shorterQueries(request.text)
                    if !parts.isEmpty {
                        HStack {
                            Text(RecallLocalization.both("单独搜索", "Try one keyword"))
                            ForEach(Array(parts.prefix(4).enumerated()), id: \.offset) { _, token in
                                Button(String(token)) {
                                    query = (TimelineQuery.datedSearch(query)?.label ?? "") + String(token)
                                }
                            }
                        }
                    }
                    Text(hasFilters
                            ? RecallLocalization.both("当前范围内没有结果。试试清除筛选，保留关键词。", "No matches in this scope. Clear filters to keep searching with the same keywords.")
                            : RecallLocalization.both("没有匹配的记忆。试试更短的关键词。", "No matches. Try fewer words."))
                    }
                    if !request.hasCriteria {
                        Text(RecallLocalization.both("输入关键词或选择筛选条件，在本机查找记录、主题、回顾、提醒和长期记忆。", "Type keywords or choose filters to search local records, topics, reviews, reminders and long-term memories."))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    ForEach(workspace.hits) { hit in
                        Button { model.destination = hit.destination; dismiss() } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(RecallLocalization.text(hit.kind) + " · " + dateLabel(hit))
                                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                                Text(highlight(hit.title)).font(.headline)
                                Text(highlight(hit.detail)).lineLimit(3).foregroundStyle(RecallPalette.secondary)
                            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    }
                }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            }.clipped()
            if !workspace.isLoading, !request.text.isEmpty, workspace.message == nil,
               request.text.count > 10 || workspace.hits.count < 3 || workspace.partial {
                Button(RecallLocalization.both("去「问一问」按大意帮我找 →", "Find by meaning in Ask →")) {
                    let prompt = RecallLocalization.both("帮我找与以下描述相关的记录", "Find records related to")
                    let scope = [dateFilterLabel, app].filter { !$0.isEmpty }.joined(separator: " · ")
                    model.openAskWithPrompt([prompt, scope, request.text].filter { !$0.isEmpty }.joined(separator: "  "), topicID: topicID.isEmpty ? nil : topicID)
                    dismiss()
                }.disabled(model.isThinking).buttonStyle(.plain).foregroundStyle(RecallPalette.accent)
            }
            if !workspace.isLoading && !workspace.hits.isEmpty {
                Text(workspace.hits.count >= 50
                    ? RecallLocalization.both("仅显示前 50 项，添加关键词或筛选条件可缩小范围。", "Showing the first 50 results. Add keywords or filters to narrow the search.")
                    : RecallLocalization.both("\(workspace.hits.count) 项结果", "\(workspace.hits.count) results"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
        }.padding(24).frame(minWidth: 720, idealWidth: 820, minHeight: 540, idealHeight: 670)
            .onAppear { queryFocused = true; workspace.activate(request) }
            .onDisappear { workspace.deactivate() }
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

    private static func shorterQueries(_ text: String) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 1 { return words }
        var options: [String] = []
        let sample = String(text.prefix(120))
        sample.enumerateSubstrings(in: sample.startIndex..<sample.endIndex, options: .byWords) { word, _, _, _ in
            if let word, word.count >= 2, word != text, !options.contains(word) { options.append(word) }
        }
        return options
    }

    private func dateLabel(_ hit: MemorySearchHit) -> String {
        let first = hit.date.formatted(date: .abbreviated, time: .omitted)
        guard let end = hit.endDate else { return first }
        return first + " – " + end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
    }
    private func highlight(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        let terms = TimelineQuery.datedSearch(query)?.text ?? query
        for term in terms.split(whereSeparator: \.isWhitespace) {
            if let range = value.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive]) {
                value[range].foregroundColor = RecallPalette.accent
                value[range].font = .body.bold()
            }
        }
        return value
    }
}

