import SwiftUI
import RecallKit

struct MemoryKnowledgeView: View {
    private enum SaveFeedback: Equatable {
        case warning(String)
        case info(String)
        case saved(PersonalMemorySaveResult, scope: MemoryScope, scopeID: String?, validUntil: Date?)
    }

    @EnvironmentObject private var model: RecallAppModel
    let search: String
    @Binding var adding: Bool
    @State private var draft = ""
    @State private var query = ""
    @State private var filter: AboutMeCategoryFilter = .all
    @AppStorage("recall.about.mutedKinds") private var mutedKinds = ""
    @State private var includeHistory = false
    @State private var visibleCount = 20
    @State private var saving = false
    @State private var feedback: SaveFeedback?
    @FocusState private var isInputFocused: Bool
    @State private var editing: MemoryClaim?
    @State private var refiningCandidate: AboutMeCandidate?
    @State private var expandedEvidenceKeys: Set<String> = []
    @State private var showsPreferencesEditor = false
    @State private var aliases: MemoryEntity?
    @State private var source: CaptureRecord?
    @State private var forgetting: MemoryClaim?
    @State private var showsDiagnostics = false
    @State private var confirmsPersonaClear = false
    @State private var dismissing: [AboutMeCandidate] = []
    @State private var showAllCandidates = false
    private struct SuggestionKey: Equatable, Sendable {
        let revision: UInt64
        let cognition: UUID
        let muted: String
        let learnedRules: Bool
        let language: String
        let day: Date
    }

    private var suggestionKey: SuggestionKey {
        SuggestionKey(revision: model.todaySourceRevision, cognition: model.state.cognition.revision,
                      muted: mutedKinds, learnedRules: model.state.summaryFeedbackSettings.useLearnedRules,
                      language: RecallLocalization.locale.identifier, day: Calendar.current.startOfDay(for: .now))
    }

    @State private var suggestions: (key: SuggestionKey, candidates: [AboutMeCandidate], goal: CognitiveSignal?)?

    private func prepareSuggestions(_ key: SuggestionKey) async {
        guard suggestions?.key != key else { return }
        let state = model.state
        let worker = Task.detached(priority: .userInitiated) { () -> ([AboutMeCandidate], CognitiveSignal?) in
            guard !Task.isCancelled else { return ([], nil) }
            let muted = Set(key.muted.split(separator: ",").map(String.init))
            let candidates = AboutMePortraitEngine.build(in: state, excludingKinds: muted).candidates
            guard !Task.isCancelled, state.memoryKnowledgeSettings.referencesEnabled,
                  state.cognition.settings.enabled, !state.cognition.settings.paused,
                  state.cognition.signals.contains(where: { $0.targetGoalClaimID != nil }) else { return (candidates, nil) }
            let goal = ThinkingDigest.selection(in: state).first {
                $0.kind == .attentionDrift && $0.targetGoalClaimID != nil
            }
            return (candidates, goal)
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, suggestionKey == key else { return }
        suggestions = (key, result.0, result.1)
    }

    private var personal: [MemoryClaim] {
        model.state.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.scope != .conversation }
    }

    private func filteredRows(_ personal: [MemoryClaim]) -> [MemoryClaim] {
        let effectiveQuery = query.isEmpty ? search : query
        return personal.filter {
            filter.includes($0) && ($0.usable() || includeHistory)
                && (effectiveQuery.isEmpty || ($0.title + $0.content).localizedCaseInsensitiveContains(effectiveQuery))
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var starterPrompts: [(label: String, prefix: String)] {
        [
            (RecallLocalization.both("+ 我在做什么", "+ What I work on"),
             RecallLocalization.both("我目前负责的核心方向是：", "My primary role and focus: ")),
            (RecallLocalization.both("+ 人物与专属术语", "+ People & terms"),
             RecallLocalization.both("在我的记录里，", "In my records, ")),
            (RecallLocalization.both("+ 原则与不要做", "+ Principles & redlines"),
             RecallLocalization.both("整理回顾和回答时请遵守：", "When advising me or writing reviews, follow: "))
        ]
    }

    var body: some View {
        content
            .task(id: suggestionKey) { await prepareSuggestions(suggestionKey) }
            .confirmationDialog(RecallLocalization.both("忽略这 \(dismissing.count) 条建议？", "Dismiss these \(dismissing.count) suggestions?"),
                                isPresented: Binding(get: { !dismissing.isEmpty }, set: { if !$0 { dismissing = [] } }),
                                titleVisibility: .visible, presenting: dismissing) { batch in
                Button(RecallLocalization.both("忽略建议", "Dismiss suggestions"), role: .destructive) {
                    expandedEvidenceKeys.removeAll()
                    Task { await model.updatePersonaProfile(.dismissCandidates(batch)) }
                }
                Button(RecallLocalization.text("取消"), role: .cancel) {}
            } message: { _ in
                Text(RecallLocalization.both("包括未展开的建议。我确认的信息和原始记录会保留。", "Includes collapsed suggestions. Your saved information and sources are kept."))
            }
            .onChange(of: query) { _, _ in visibleCount = 20 }
            .onChange(of: filter) { _, _ in visibleCount = 20 }
            .onChange(of: includeHistory) { _, _ in visibleCount = 20 }
            .onChange(of: draft) { oldValue, newValue in
                if oldValue != newValue, !newValue.isEmpty {
                    feedback = nil
                }
            }
            .onAppear { if model.knowledgeToOpen != nil { includeHistory = true } }
            .sheet(isPresented: $adding) { editor(nil, expandAdvanced: true) }
            .sheet(item: $editing) { editor($0, expandAdvanced: false) }
            .sheet(item: $refiningCandidate) { candidate in
                CandidateRefineSheet(candidate: candidate) { customText in
                    await model.updatePersonaProfile(.confirmCandidate(candidate, customText))
                }
            }
            .sheet(item: $aliases) { entity in
                MemoryAliasEditor(entity: entity) { await model.saveMemoryAliases(entity: entity, text: $0) }
            }
            .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
            .sheet(isPresented: $showsDiagnostics) { MemoryOrganizationDetails().environmentObject(model) }
            .confirmationDialog(
                RecallLocalization.both("清空旧版行为观察数据？", "Clear legacy behavior observations?"),
                isPresented: $confirmsPersonaClear
            ) {
                Button(RecallLocalization.both("清空", "Clear"), role: .destructive) {
                    Task { await model.updatePersonaProfile(.clear) }
                }
            } message: {
                Text(RecallLocalization.both(
                    "仅清除旧版后台观察缓存，不影响已保存的个人背景、截图与回顾。",
                    "Removes legacy inferred observation data only. Saved memories, captures, and reviews are kept."
                ))
            }
            .confirmationDialog(
                RecallLocalization.both("不再参考这条记忆？", "Stop using this memory?"),
                isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                presenting: forgetting
            ) { target in
                Button(RecallLocalization.both("不再记住", "Forget"), role: .destructive) {
                    model.retireMemory(target)
                    forgetting = nil
                }
            } message: { _ in
                Text(RecallLocalization.both(
                    "后续问答和回顾不再参考这条背景；原始记录与已有回顾保留。",
                    "Future answers and reviews will stop using this memory. Source records and saved reviews are kept."
                ))
            }
    }

    private var content: some View {
        let snapshot = suggestions?.key == suggestionKey ? suggestions : nil
        let pendingCandidates = snapshot?.candidates ?? []
        return ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    Text(RecallLocalization.both(
                        "Recall 对我的理解", "How Recall understands me"
                    ))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    options
                }

                if !model.state.memoryKnowledgeSettings.referencesEnabled {
                    pausedBanner
                }

                personalBackgroundCard(pendingCount: pendingCandidates.count) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo("about-me-inbox", anchor: .top)
                    }
                }

                if query.isEmpty, search.isEmpty {
                GoalReviewCard(current: snapshot?.goal) { editing = $0 }
            }
            if !pendingCandidates.isEmpty {
                    unifiedInboxCard(candidates: pendingCandidates)
                        .id("about-me-inbox")
                }
                responsePreferencesCompactCard
            }
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
    }

    private func responsePreferencesSummary(_ prefs: ResponseStylePreferences) -> String {
        var parts: [String] = []
        parts.append(RecallLocalization.both("篇幅：\(prefs.length.title)", "Length: \(prefs.length.title)"))
        if prefs.conclusionFirst {
            parts.append(RecallLocalization.both("先给结论", "Conclusion first"))
        }
        if prefs.includeVerifiableSources {
            parts.append(RecallLocalization.both("附可核对依据", "Cite sources"))
        }
        if prefs.tone != ResponseStylePreferences().tone {
            parts.append(RecallLocalization.both("语气：\(prefs.tone.title)", "Tone: \(prefs.tone.title)"))
        }
        return parts.joined(separator: " · ")
    }

    private var responsePreferencesCompactCard: some View {
        let prefs = model.state.memoryKnowledgeSettings.effectiveResponsePreferences
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                    Text(RecallLocalization.both("回答与整理偏好", "Response style"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(RecallPalette.text)
                    Text(responsePreferencesSummary(prefs))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if showsPreferencesEditor && !prefs.isEmpty {
                    Button(RecallLocalization.both("恢复默认", "Reset")) {
                        model.updateResponsePreferences(ResponseStylePreferences())
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showsPreferencesEditor.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showsPreferencesEditor
                             ? RecallLocalization.both("收起", "Done")
                             : RecallLocalization.both("调整", "Adjust"))
                        Image(systemName: showsPreferencesEditor ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if showsPreferencesEditor {
                Divider().padding(.horizontal, 16)
                responsePreferencesRows(prefs: prefs)
            }
        }
        .recallSurface(padding: 0)
    }

    private func unifiedInboxCard(candidates: [AboutMeCandidate]) -> some View {
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(RecallLocalization.both("待确认的发现", "Recent observations · unconfirmed"))
                        .font(.system(size: 15, weight: .semibold))
                    Text(RecallLocalization.both("\(candidates.count) 条", "\(candidates.count)"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RecallPalette.selected, in: Capsule())
                    Spacer()
                    if candidates.count >= 2 {
                        Button(RecallLocalization.both("全部忽略…", "Dismiss all…")) {
                            dismissing = candidates
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.secondary)
                        .disabled(model.isUpdatingPersonaProfile)
                    }
                }
                Text(RecallLocalization.both(
                    "根据近期记录提出，只有确认后才会记住。",
                    "Based on recent notes. Only confirmed suggestions will be saved."
                ))
                .font(RecallTypography.annotation)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Divider().padding(.horizontal, 16)

            VStack(alignment: .leading, spacing: 0) {
                let visible = showAllCandidates ? candidates : Array(candidates.prefix(3))
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, candidate in
                    if index > 0 {
                        Divider().padding(.horizontal, 16)
                    }
                    candidateRow(candidate)
                }
                if candidates.count > 3 {
                    Button(showAllCandidates ? RecallLocalization.text("收起") : RecallLocalization.both("查看其余 \(candidates.count - 3) 条", "Show \(candidates.count - 3) more")) { showAllCandidates.toggle() }
                        .buttonStyle(.borderless).padding(12)
                }
            }
        }
        .recallSurface(padding: 0)
    }

    private var pausedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(RecallPalette.warning)
            Text(RecallLocalization.both(
                "当前已暂停在问答和回顾中参考「关于我」的信息。",
                "Personal context and preferences are currently paused for answers and reviews."
            ))
            .font(.caption)
            .foregroundStyle(RecallPalette.text)
            Spacer()
            Button(RecallLocalization.both("恢复参考", "Resume")) {
                var settings = model.state.memoryKnowledgeSettings
                settings.referenceInChat = true
                model.updateMemorySettings(settings)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(RecallPalette.warning.opacity(0.35), lineWidth: 1)
        )
    }

    private func responsePreferencesRows(prefs: ResponseStylePreferences) -> some View {
        VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RecallLocalization.both("回答篇幅", "Response length"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(RecallLocalization.both("控制默认详略程度，避免啰嗦铺垫或信息过少", "Control default verbosity"))
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    Picker(
                        RecallLocalization.both("回答篇幅", "Response length"),
                        selection: Binding(
                            get: { prefs.length },
                            set: { newValue in
                                var copy = prefs
                                copy.length = newValue
                                model.updateResponsePreferences(copy)
                            }
                        )
                    ) {
                        ForEach(ResponseLengthPreference.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 228)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.horizontal, 16)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RecallLocalization.both("先给结论再展开", "Conclusion first"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(RecallLocalization.both("回答开头直接给出核心判断，再补充关键背景或步骤", "Lead with the main takeaway before details"))
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefs.conclusionFirst },
                            set: { newValue in
                                var copy = prefs
                                copy.conclusionFirst = newValue
                                model.updateResponsePreferences(copy)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.horizontal, 16)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RecallLocalization.both("给结论时附上可核对依据", "Include verifiable basis"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(RecallLocalization.both("优先列出事实依据与本地记录来源，便于快速核对", "Attach supporting facts and local record references"))
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefs.includeVerifiableSources },
                            set: { newValue in
                                var copy = prefs
                                copy.includeVerifiableSources = newValue
                                model.updateResponsePreferences(copy)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().padding(.horizontal, 16)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RecallLocalization.both("表达语气", "Tone"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(RecallLocalization.both("选择日常沟通或整理报告时的行文风格", "Preferred phrasing style"))
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    Picker(
                        RecallLocalization.both("表达语气", "Tone"),
                        selection: Binding(
                            get: { prefs.tone },
                            set: { newValue in
                                var copy = prefs
                                copy.tone = newValue
                                model.updateResponsePreferences(copy)
                            }
                        )
                    ) {
                        ForEach(ResponseTonePreference.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 228)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
    }

    private func candidateRow(_ candidate: AboutMeCandidate) -> some View {
        let expanded = expandedEvidenceKeys.contains(candidate.key)
        let records = candidate.sourceIDs.compactMap { id in
            model.memoryWorkspace?.sources[id] ?? model.captureRecord(id: id)
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(candidate.title)
                        .font(.system(size: 14.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(candidate.badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))

                        Text(candidate.supportLabel)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)

                        if !candidate.evidenceQuote.isEmpty || !records.isEmpty {
                            Button {
                                if expanded { expandedEvidenceKeys.remove(candidate.key) }
                                else { expandedEvidenceKeys.insert(candidate.key) }
                            } label: {
                                Text(expanded
                                    ? RecallLocalization.both("收起依据", "Hide quote")
                                    : RecallLocalization.both("查看相关记录", "View quote"))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    Button(RecallLocalization.both("记住", "Remember")) {
                        Task { await model.updatePersonaProfile(.confirmCandidate(candidate, nil)) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isUpdatingPersonaProfile)

                    Button(RecallLocalization.both("修改后记住", "Edit first")) {
                        refiningCandidate = candidate
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                    .disabled(model.isUpdatingPersonaProfile)

                    Menu(RecallLocalization.both("忽略", "Dismiss")) {
                        Button(RecallLocalization.both("忽略这条", "Dismiss this one")) {
                            expandedEvidenceKeys.remove(candidate.key)
                            Task { await model.updatePersonaProfile(.dismissCandidate(candidate)) }
                        }
                        Button(RecallLocalization.both("不再推荐同类建议", "Hide suggestions of this type")) {
                            mutedKinds += candidate.kind.rawValue + ","
                        }
                    }.fixedSize().controlSize(.small).disabled(model.isUpdatingPersonaProfile)
                }
                .fixedSize()
            }

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !candidate.evidenceQuote.isEmpty {
                        Text("“\(candidate.evidenceQuote)”")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !records.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(records.prefix(3)) { record in
                                Button {
                                    source = record
                                } label: {
                                    Text((record.sourceAppName ?? RecallLocalization.both("记录", "Record")) + " · " + record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(RecallPalette.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func personalBackgroundCard(pendingCount: Int, onShowPending: @escaping () -> Void) -> some View {
        let personal = self.personal
        let active = personal.filter { $0.usable() }
        let rows = filteredRows(personal)
        let showsFilterControls = active.count >= 2 || !query.isEmpty || filter != .all || includeHistory
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(RecallLocalization.both("已保存的信息", "Saved context"))
                        .font(.system(size: 15, weight: .semibold))
                    if !active.isEmpty {
                        Text(RecallLocalization.both("\(active.count) 条生效", "\(active.count) active"))
                            .font(RecallTypography.annotation)
                            .monospacedDigit()
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    if pendingCount > 0 {
                        Button(action: onShowPending) {
                            Text(RecallLocalization.both("待确认 \(pendingCount) 条", "\(pendingCount) pending"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RecallPalette.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(RecallPalette.selected, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if includeHistory {
                        Text(RecallLocalization.both("含已停用记录", "Including inactive"))
                            .font(RecallTypography.annotation)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                }

                quickAddBar

                if let feedback {
                    feedbackBanner(feedback)
                }
            }
            .padding(16)

            if showsFilterControls {
                Divider().padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(AboutMeCategoryFilter.allCases, id: \.self) { item in
                                RecallFilterChip(title: item.title, selected: filter == item) { filter = item }
                            }
                        }
                    }

                    if personal.count > 5 || !query.isEmpty {
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(RecallPalette.secondary)
                            TextField(
                                RecallLocalization.both("搜索已保存的角色、人物、术语或原则", "Search saved background & terms"),
                                text: $query
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            if !query.isEmpty {
                                Button {
                                    query = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(RecallPalette.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(RecallLocalization.both("清空搜索", "Clear search"))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(RecallPalette.border, lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }

            if rows.isEmpty {
                Divider().padding(.horizontal, 16)
                VStack(alignment: .leading, spacing: 6) {
                    let hasHiddenInactive = query.isEmpty && filter == .all && active.isEmpty && !personal.isEmpty && !includeHistory
                    Text(RecallLocalization.both(
                        hasHiddenInactive ? "当前没有生效中的个人背景（另有 \(personal.count) 条已停用）"
                            : (query.isEmpty && filter == .all ? "还没有保存个人背景" : "当前筛选下没有匹配的条目"),
                        hasHiddenInactive ? "No active context (\(personal.count) inactive)"
                            : (query.isEmpty && filter == .all ? "No personal context saved yet" : "No matching items in this filter")
                    ))
                    .font(.subheadline.weight(.medium))

                    if hasHiddenInactive {
                        Button(RecallLocalization.both("显示已停用记录", "Show inactive memories")) {
                            includeHistory = true
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    } else if !query.isEmpty || filter != .all {
                        Button(RecallLocalization.both("清除筛选", "Clear filters")) {
                            query = ""
                            filter = .all
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                    } else {
                        Text(RecallLocalization.both(
                            "可以从一个长期目标开始，例如「今年想独立做出第一个付费产品」。",
                            "Start with a goal, such as shipping your first paid product this year."
                        ))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            } else {
                Divider().padding(.horizontal, 16)
                let displayed = Array(rows.prefix(visibleCount))
                VStack(alignment: .leading, spacing: 0) {
                    if filter == .all && query.isEmpty && search.isEmpty {
                        let goals = displayed.filter { $0.kind == .goal }
                        let background = displayed.filter { $0.kind != .goal }
                        if !goals.isEmpty {
                            Text(RecallLocalization.both("目标与方向", "Goals and priorities")).font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            ForEach(goals) { claim in memoryRow(claim) }
                        }
                        if !background.isEmpty {
                            Text(RecallLocalization.both("个人背景与做事原则", "Background and principles")).font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            ForEach(background) { claim in memoryRow(claim) }
                        }
                    } else {
                        ForEach(displayed) { claim in memoryRow(claim) }
                    }
                }
                if rows.count > visibleCount {
                    Button(RecallLocalization.both("再显示 20 条", "Show 20 more")) { visibleCount += 20 }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(16)
                }
            }
        }
        .recallSurface(padding: 0)
    }

    private var quickAddBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(starterPrompts, id: \.label) { item in
                        Button(item.label) {
                            feedback = nil
                            draft = item.prefix
                            isInputFocused = true
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RecallPalette.selected, in: Capsule())
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    RecallLocalization.both(
                        "写下一句希望 Recall 长期知道的角色职责、人物/术语含义或做事原则…",
                        "Add a durable role, person/term definition, or personal rule…"
                    ),
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .focused($isInputFocused)
                .onSubmit { remember() }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier("personal-memory-input")

                Button(RecallLocalization.both(saving ? "保存中…" : "记住", saving ? "Saving…" : "Remember"), action: remember)
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || !AboutMeStatementNormalizer.isSubmittableDraft(draft))
            }
        }
    }

    @ViewBuilder
    private func feedbackBanner(_ state: SaveFeedback) -> some View {
        switch state {
        case .warning(let reason):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(.caption)
                Text(reason)
                    .font(RecallTypography.annotation)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(RecallPalette.warning)

        case .info(let note):
            Text(note)
                .font(RecallTypography.annotation)
                .foregroundStyle(RecallPalette.accent)

        case .saved(let outcome, let scope, let scopeID, let validUntil):
            switch outcome {
            case .absorbedIntoStylePreferences(let badges):
                let summary = badges.joined(separator: " · ")
                Text(RecallLocalization.both(
                    summary.isEmpty ? "已同步到上方「回答与整理偏好」。" : "已同步开启上方回答偏好：\(summary)",
                    summary.isEmpty ? "Synced to Response Preferences above." : "Enabled in Response Preferences above: \(summary)"
                ))
                .font(RecallTypography.annotation)
                .foregroundStyle(RecallPalette.accent)

            case .saved(let statement, let originalInput, let wasRewritten, let mergedExisting, let claimID, let sourceID):
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(
                        wasRewritten
                            ? RecallLocalization.both("已整理并记住：「\(statement)」", "Refined & remembered: “\(statement)”")
                            : (mergedExisting
                                ? RecallLocalization.both("已合并更新到已有背景。", "Merged into your existing context.")
                                : (model.noticeMessage ?? RecallLocalization.both("已记住，后续相关回答与回顾会参考。", "Remembered for relevant future answers and reviews.")))
                    )
                    .font(RecallTypography.annotation)
                    .foregroundStyle(RecallPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)

                    if wasRewritten, let claimID {
                        Button(RecallLocalization.both("保留原话", "Keep original")) {
                            Task {
                                if await model.revertPersonalMemoryToOriginal(
                                    claimID: claimID,
                                    originalContent: originalInput,
                                    scope: scope,
                                    scopeID: scopeID,
                                    validUntil: validUntil
                                ) {
                                    feedback = .info(RecallLocalization.both("已恢复为你的原始表述。", "Restored your original wording."))
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(RecallTypography.annotation.weight(.medium))
                        .foregroundStyle(RecallPalette.text)
                    }

                    if let sourceID {
                        Button(RecallLocalization.both("撤回", "Undo")) {
                            Task {
                                if await model.undoPersonalMemorySave(sourceID: sourceID) {
                                    feedback = nil
                                    draft = originalInput
                                    isInputFocused = true
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(RecallTypography.annotation)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                }
            }
        }
    }

    private func scopeBadgeText(for claim: MemoryClaim) -> String? {
        switch claim.scope {
        case .global, .conversation:
            return nil
        case .project:
            if let scopeID = claim.scopeID,
               let topic = model.state.memoryKnowledge.entities.first(where: { $0.id == scopeID }) {
                return RecallLocalization.both("仅限「\(topic.name)」", "Only in “\(topic.name)”")
            }
            return RecallLocalization.both("仅限指定主题", "Scoped to topic")
        case .work, .personal, .learning:
            return RecallLocalization.text(claim.scope.title)
        }
    }

    private func memoryRow(_ claim: MemoryClaim) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(claim.content)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Text(AboutMeCategoryFilter.badge(for: claim))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))

                    if let scopeText = scopeBadgeText(for: claim) {
                        Text(scopeText)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                    }

                    Text(claim.updatedAt.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)

                    if !claim.usable() {
                        Text("· " + RecallLocalization.text(claim.state.title))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                    } else if !model.state.memoryKnowledgeSettings.references(claim) {
                        Text("· " + RecallLocalization.both("已暂停参考", "Paused"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.warning)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 12) {
                Button(RecallLocalization.both("修改", "Edit")) { editing = claim }
                    .buttonStyle(.plain)
                    .foregroundStyle(RecallPalette.accent)

                Menu {
                    if claim.usable() {
                        Button(RecallLocalization.both(
                            model.state.memoryKnowledgeSettings.references(claim) ? "暂停参考" : "恢复参考",
                            model.state.memoryKnowledgeSettings.references(claim) ? "Pause use" : "Resume use"
                        )) {
                            model.setMemoryReference(claim, enabled: !model.state.memoryKnowledgeSettings.references(claim))
                        }
                        Button(RecallLocalization.both("不再记住这条", "Forget this memory"), role: .destructive) {
                            forgetting = claim
                        }
                    }
                    if claim.kind == .person,
                       !AboutMeCategoryFilter.isLexicon(claim),
                       let entity = model.state.memoryKnowledge.entities.first(where: { $0.id == claim.subjectID && $0.kind == "person" && $0.name.count <= 16 }) {
                        Button(RecallLocalization.text("管理人物别名")) { aliases = entity }
                    }
                    let claimRecords = claim.sourceIDs.compactMap { id in model.memoryWorkspace?.sources[id] ?? model.captureRecord(id: id) }
                    if !claimRecords.isEmpty {
                        Menu(RecallLocalization.both("查看来源", "View sources")) {
                            ForEach(claimRecords) { record in
                                Button((record.sourceAppName ?? RecallLocalization.both("记录", "Record")) + " · " + record.createdAt.formatted()) {
                                    source = record
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(RecallLocalization.both("这条记忆的更多操作", "More actions for this memory"))
            }
            .font(.subheadline)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var options: some View {
        let isReferencing = model.state.memoryKnowledgeSettings.referencesEnabled
        return Menu {
            Button(RecallLocalization.both("补充带适用范围或有效期的背景…", "Add scoped or expiring context…")) { adding = true }
            Toggle(RecallLocalization.both("显示历史信息（已停用）", "Show inactive memories"), isOn: $includeHistory)
            Divider()
            Button(RecallLocalization.both(
                isReferencing ? "暂停在问答和回顾中参考" : "恢复在问答和回顾中参考",
                isReferencing ? "Pause use in Ask & reviews" : "Resume use in Ask & reviews"
            )) {
                var settings = model.state.memoryKnowledgeSettings
                settings.referenceInChat = !isReferencing
                model.updateMemorySettings(settings)
            }
            if !mutedKinds.isEmpty {
                Button(RecallLocalization.both("恢复已隐藏的建议类型", "Restore hidden suggestion types")) { mutedKinds = "" }
            }
            let hasDismissedPrinciples = model.state.cognition.signals.contains {
                $0.kind == .principleCandidate && $0.state == .dismissed
            }
            if !model.state.personaProfileSettings.dismissedDiscoveryKeys.isEmpty || hasDismissedPrinciples {
                Button(RecallLocalization.both("恢复已忽略的待确认提议", "Restore dismissed suggestions")) {
                    Task {
                        await model.updatePersonaProfile(.restoreCandidates)
                    }
                }
            }
            if !model.state.personaTraitObservations.isEmpty {
                Divider()
                Button(RecallLocalization.both("清除历史观察缓存…", "Clear legacy observations…"), role: .destructive) {
                    confirmsPersonaClear = true
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(RecallLocalization.both("关于我的更多操作", "More personal memory actions"))
    }

    private func editor(_ claim: MemoryClaim?, expandAdvanced: Bool = false) -> some View {
        MemoryAgreementEditor(
            claim: claim,
            topics: model.state.memoryKnowledge.entities.filter { $0.kind == "topic" },
            expandAdvancedInitially: expandAdvanced
        ) { content, scope, scopeID, until in
            await model.saveMemoryAgreement(content: content, scope: scope, scopeID: scopeID, validUntil: until, replacing: claim)
        }
    }

    private func remember() {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, !content.isEmpty else { return }
        if let invalidReason = AboutMeStatementNormalizer.validationFailureReason(for: content) {
            feedback = .warning(invalidReason)
            return
        }
        let directive = MemoryDirective.fromUserInput(content)
        if directive?.scope == .conversation {
            feedback = .warning(RecallLocalization.both("「这次/本次」的要求请在「问一问」中输入。", "Use Ask for a one-time instruction."))
            return
        }
        let targetScope = directive?.scope ?? .global
        let targetScopeID = directive?.scopeID
        let targetUntil = directive?.validUntil
        saving = true
        feedback = nil
        Task {
            defer { saving = false }
            if await model.saveMemoryAgreement(
                content: content,
                scope: targetScope,
                scopeID: targetScopeID,
                validUntil: targetUntil,
                absorbPureStylePreferences: true
            ) {
                draft = ""
                if let outcome = model.lastPersonalMemorySaveResult {
                    feedback = .saved(outcome, scope: targetScope, scopeID: targetScopeID, validUntil: targetUntil)
                } else if let note = model.noticeMessage {
                    feedback = .info(note)
                }
            } else {
                feedback = .warning(
                    model.lastPersonalMemoryValidationMessage
                        ?? RecallLocalization.both("未能保存，请重试。", "Could not save. Please retry.")
                )
            }
        }
    }
}

private struct CandidateRefineSheet: View {
    @Environment(\.dismiss) private var dismiss
    let candidate: AboutMeCandidate
    let onSave: (String) async -> Bool
    @State private var text = ""
    @State private var saving = false
    @State private var validationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(RecallLocalization.both("微调并记住", "Refine and remember"))
                    .font(.title2.bold())
                Spacer()
                Text(candidate.badge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RecallPalette.selected, in: Capsule())
            }
            Text(RecallLocalization.both("按你的真实想法修改这句话，保存后会在后续提问与回顾中参考。", "Adjust the wording to match what you want Recall to keep in mind."))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)

            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(height: 130)
                .padding(10)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !candidate.evidenceQuote.isEmpty {
                Text(RecallLocalization.both("原始依据：", "Source quote: ") + candidate.evidenceQuote)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(3)
            }

            HStack {
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(RecallLocalization.both(saving ? "保存中…" : "确认记住", saving ? "Saving…" : "Remember")) {
                    if let reason = AboutMeStatementNormalizer.validationFailureReason(for: text) {
                        validationError = reason
                        return
                    }
                    validationError = nil
                    saving = true
                    Task {
                        if await onSave(text) { dismiss() }
                        saving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 800)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { text = candidate.directiveContent }
        .onChange(of: text) { _, _ in validationError = nil }
    }
}

struct MemoryOrganizationSettings: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecallSwitchRow(title: "在问答和回顾中参考关于我的信息", isOn: Binding(get: { model.state.memoryKnowledgeSettings.referencesEnabled }, set: { value in
                var settings = model.state.memoryKnowledgeSettings; settings.referenceInChat = value; model.updateMemorySettings(settings)
            }))
            SettingsDivider()
            RecallSwitchRow(title: "自动更新主题小结", detail: "开启后，使用已配置的模型在后台整理有新内容的主题；可随时暂停，已有内容仍可阅读。", isOn: Binding(get: { model.state.memoryKnowledgeSettings.automaticTopicSummaries == true }, set: { value in
                var settings = model.state.memoryKnowledgeSettings; settings.automaticTopicSummaries = value; model.updateMemorySettings(settings)
            }))
            SettingsDivider()
            RecallSwitchRow(title: "在后台整理已有记录", isOn: Binding(get: { model.state.memoryKnowledgeSettings.automaticOrganization }, set: { value in
                var settings = model.state.memoryKnowledgeSettings; settings.automaticOrganization = value; model.updateMemorySettings(settings)
            }))
            SettingsDivider()
            RecallSwitchRow(title: "保留我明确要求记住的内容", detail: "只整理已保存的文本。截图与文本按记录管理中的期限清理；你明确要求记住的必要文字单独保留，直到停用、删除或关闭此项。应用关闭时，到期清理在下次启动后执行。", isOn: Binding(get: { model.state.memoryKnowledgeSettings.retainExplicitMemories }, set: { value in
                var settings = model.state.memoryKnowledgeSettings; settings.retainExplicitMemories = value; model.updateMemorySettings(settings)
            }))
            SettingsDivider()
            RecallSwitchRow(
                title: RecallLocalization.text("显示历史经验提示"),
                detail: RecallLocalization.both("开启后，在主题详情中匹配已完成的相关历史主题作为参考，可随时关闭或忽略单条提示。", "When enabled, surfaces relevant past completed topics as optional references inside topic details."),
                isOn: Binding(
                    get: { model.state.experienceHintsEnabled },
                    set: { model.setExperienceHints($0) }
                )
            )
            SettingsDivider()
            SettingsRow(
                title: RecallLocalization.text("更新记忆"),
                detail: RecallLocalization.both("手动触发一次本地记录与主题整理，不会自动外发数据。", "Manually refresh local memory organization.")
            ) {
                Button(RecallLocalization.both("立即更新", "Update now")) { model.organizeMemoryNow() }
                    .settingsSecondaryButton()
                    .disabled(model.isBuildingMatters || model.isOrganizingMemory)
            }
            if model.state.topicRegistry.hasDismissals {
                SettingsDivider()
                SettingsRow(
                    title: RecallLocalization.both("项目归组建议", "Project grouping suggestions"),
                    detail: RecallLocalization.both("重新显示此前已忽略的项目归组建议。", "Restore previously dismissed project grouping suggestions.")
                ) {
                    Button(RecallLocalization.both("恢复显示", "Restore")) {
                        Task { await model.editTopics(.resetSuggestions) }
                    }
                    .settingsSecondaryButton()
                }
            }
        }.toggleStyle(.switch).controlSize(.small)
    }
}

private struct MemoryOrganizationDetails: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let summary = model.memoryWorkspace?.summary ?? MemoryOrganizationSummary()
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("记忆整理详情")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text("\(summary.records) 条记录 · \(summary.textRecords) 条含文字 · \(summary.attributedRecords) 条带本人归属")
            Text("\(summary.matters) 个本人事项 · \(summary.references) 个资料主题 · \(summary.agreements) 条明确记忆")
                .foregroundStyle(RecallPalette.secondary)
            Text(RecallLocalization.text("记录数量不等于有效记忆数量。临时表达、归属不明或存在冲突的内容不会直接用于个性化回答。"))
                .font(.callout).foregroundStyle(RecallPalette.secondary)
            if let task = model.tasks.first(where: { $0.kind == "整理记忆" }) { RecallTaskStatusView(task: task) }
            Spacer()
        }.padding(28).frame(width: 620, height: 320)
    }
}

struct MemoryAgreementEditor: View {
    @Environment(\.dismiss) private var dismiss
    let claim: MemoryClaim?
    let topics: [MemoryEntity]
    var initialTopic: MemoryEntity? = nil
    var referenceExcerpt = ""
    var expandAdvancedInitially: Bool = false
    let save: (String, MemoryScope, String?, Date?) async -> Bool
    @State private var content = ""
    @State private var scope: MemoryScope = .global
    @State private var subjectID = ""
    @State private var expires = false
    @State private var until = Date.now.addingTimeInterval(86_400 * 7)
    @State private var saving = false
    @State private var advanced = false
    @State private var scopeChanged = false
    @State private var expiryChanged = false
    @State private var saveError: String?
    private var suggested: MemoryDirective? { MemoryDirective.fromUserInput(content) }
    private var conversationRequest: Bool { suggested?.scope == .conversation }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(claim == nil ? "记住一件事" : "更正记忆").font(.title2.bold())
            Text(RecallLocalization.both("写下一句以后希望参考的信息，适用范围可按需调整。", "Write something to remember for later. Adjust the scope if needed."))
                .foregroundStyle(RecallPalette.secondary)
            ReuseExcerpt(text: referenceExcerpt)
            TextEditor(text: $content).font(.body).scrollContentBackground(.hidden).frame(height: 150).padding(10)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            DisclosureGroup(RecallLocalization.both("适用范围与有效期", "Scope and expiry"), isExpanded: $advanced) {
                Picker(RecallLocalization.text("适用范围"), selection: Binding(get: { scope }, set: { scope = $0; scopeChanged = true })) {
                    ForEach(MemoryScope.allCases.filter { $0 != .conversation }, id: \.self) { Text(RecallLocalization.text($0.title)).tag($0) }
                }
                if scope == .project {
                    Picker(RecallLocalization.text("适用主题"), selection: $subjectID) {
                        Text(RecallLocalization.text("选择主题")).tag("")
                        ForEach(topics) { Text($0.name).tag($0.id) }
                        if !subjectID.isEmpty && !topics.contains(where: { $0.id == subjectID }) {
                            Text(RecallLocalization.text("内容中提及的项目")).tag(subjectID)
                        }
                    }
                }
                Toggle(RecallLocalization.text("设置有效期"), isOn: Binding(get: { expires }, set: { expires = $0; expiryChanged = true }))
                if expires { DatePicker("有效至", selection: Binding(get: { until }, set: { until = $0; expiryChanged = true }), in: Date.now...) }
            }
            if conversationRequest {
                Text(RecallLocalization.text("‘这次/本次’的要求只适用于当前会话，请在问一问中输入。"))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if let saveError { Text(saveError).font(.callout).foregroundStyle(RecallPalette.warning) }
            HStack {
                Spacer()
                Button(RecallLocalization.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "正在保存…" : "保存") {
                    if let invalidReason = AboutMeStatementNormalizer.validationFailureReason(for: content) {
                        saveError = invalidReason
                        return
                    }
                    saving = true
                    Task {
                        if await save(content, scope, scope == .project ? subjectID : nil, expires ? until : nil) { dismiss() }
                        else { saveError = "未能保存，请检查内容、适用范围与有效期后重试。" }
                        saving = false
                    }
                }.buttonStyle(.borderedProminent).disabled(saving || conversationRequest || (expires && until <= .now) || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || content.count > 800 || (scope == .project && subjectID.isEmpty))
            }
        }.padding(28).frame(width: 620).disabled(saving).interactiveDismissDisabled(saving)
            .onAppear {
                content = claim?.content ?? ""; scope = claim?.scope ?? (initialTopic == nil ? .global : .project); subjectID = claim?.scopeID ?? initialTopic?.id ?? ""
                scopeChanged = initialTopic != nil
                expires = claim?.validUntil != nil; until = max(Date.now, claim?.validUntil ?? Date.now.addingTimeInterval(86_400 * 7))
                advanced = expandAdvancedInitially || scope != .global || expires
            }
            .onChange(of: content) { _, _ in
                saveError = nil
                guard claim == nil, let suggested, !conversationRequest else { return }
                if !scopeChanged { scope = suggested.scope; subjectID = suggested.scopeID ?? "" }
                if !expiryChanged {
                    expires = suggested.validUntil != nil
                    if let date = suggested.validUntil { until = date }
                }
            }
    }
}

struct MemoryAliasEditor: View {
    @Environment(\.dismiss) private var dismiss
    let entity: MemoryEntity
    let save: (String) async -> Bool
    @State private var text = ""
    @State private var saving = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(RecallLocalization.text("编辑别名")).font(.title2.bold())
            Text(entity.name).font(.headline)
            TextField(
                entity.kind == "person"
                    ? RecallLocalization.both("用逗号分隔，例如：王明、Ming、老王", "Comma-separated, e.g. Alex, Al")
                    : RecallLocalization.both("用逗号分隔，例如：账单导出、报表下载", "Comma-separated aliases"),
                text: $text
            ).textFieldStyle(.roundedBorder)
            Text(RecallLocalization.text("最多 12 个别名，每个 2–60 字。别名只帮助定位内容，不会合并不同人的身份或修改原始事实。"))
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            HStack {
                Spacer(); Button(RecallLocalization.text("取消")) { dismiss() }
                Button(RecallLocalization.text("保存")) { saving = true; Task { if await save(text) { dismiss() }; saving = false } }
                    .buttonStyle(.borderedProminent).disabled(saving)
            }
        }.padding(28).frame(width: 560).onAppear { text = entity.aliases.joined(separator: "，") }
    }
}

struct GoalReviewActions: View {
    @EnvironmentObject private var model: RecallAppModel
    let goal: MemoryClaim
    let edit: (MemoryClaim) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(RecallLocalization.both("仍然重要", "Still important")) { model.keepGoalImportant(goal) }
                .help(RecallLocalization.both("30 天内不再询问这个目标", "Hide this question for 30 days"))
            Button(RecallLocalization.both("调整目标", "Edit goal")) { edit(goal) }
            Button(RecallLocalization.both("不再关注", "Pause goal")) { model.setMemoryReference(goal, enabled: false) }
                .help(RecallLocalization.both("暂停参考，可在「关于我」中恢复", "Pause this goal. Restore it in About Me."))
        }.controlSize(.small)
    }
}

private struct GoalReviewCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let current: CognitiveSignal?
    let edit: (MemoryClaim) -> Void

    var body: some View {
        if let signal = current, let id = signal.targetGoalClaimID,
           let goal = model.state.memoryKnowledge.claims.first(where: { $0.id == id && $0.explicit && $0.usable() && $0.scope != .conversation }) {
            VStack(alignment: .leading, spacing: 10) {
                Text(RecallLocalization.both("这个目标现在还重要吗？", "Is this goal still important?")).font(.headline)
                Text(signal.body).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(RecallLocalization.both("查看相关记录", "See evidence")) {
                    ForEach(Array((signal.evidence + signal.counterEvidence).enumerated()), id: \.offset) { _, evidence in
                        Button {
                            model.openEvidenceRecord(id: evidence.captureID)
                        } label: {
                            Text((evidence.eventAt ?? evidence.recordedAt).formatted(date: .abbreviated, time: .omitted)
                                 + " · " + ThinkingEvidence.display(evidence.quote))
                                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }.font(.callout)
                GoalReviewActions(goal: goal, edit: edit)
            }
            .recallSurface(padding: 16)
            .onAppear { if signal.presentedAt == nil { model.markCognitiveSignalSeen(signal.id) } }
        }
    }
}
