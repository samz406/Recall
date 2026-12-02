import SwiftUI
import RecallKit

struct MemoryKnowledgeView: View {
    @EnvironmentObject private var model: RecallAppModel
    let search: String
    @Binding var adding: Bool
    @State private var draft = ""
    @State private var query = ""
    @State private var filter: AboutMeCategoryFilter = .all
    @State private var includeHistory = false
    @State private var visibleCount = 20
    @State private var saving = false
    @State private var message: String?
    @State private var editing: MemoryClaim?
    @State private var refiningCandidate: AboutMeCandidate?
    @State private var expandedEvidenceKeys: Set<String> = []
    @State private var hoveredCandidateKey: String?
    @State private var discoveryBadgeFilter: String?
    @State private var selectedCandidateKeys: Set<String> = []
    @State private var confirmsBulkDismiss = false
    @State private var bulkDismissKeys: [String] = []
    @State private var aliases: MemoryEntity?
    @State private var source: CaptureRecord?
    @State private var forgetting: MemoryClaim?
    @State private var showsDiagnostics = false
    @State private var showsPersonaEvidence = false
    @State private var confirmsPersonaRebuild = false
    @State private var confirmsPersonaClear = false

    private var portrait: AboutMePortrait {
        AboutMePortraitEngine.build(in: model.state, files: model.matterFiles)
    }

    private var personal: [MemoryClaim] {
        model.state.memoryKnowledge.claims.filter { $0.kind.isPersonal && $0.scope != .conversation }
    }

    private var active: [MemoryClaim] {
        personal.filter { $0.usable() }
    }

    private var rows: [MemoryClaim] {
        personal.filter {
            filter.includes($0) && ($0.usable() || includeHistory)
                && (query.isEmpty || ($0.title + $0.content).localizedCaseInsensitiveContains(query))
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var starterPrompts: [(label: String, prefix: String)] {
        [
            (RecallLocalization.both("+ 我在做什么", "+ What I'm working on"),
             RecallLocalization.both("我目前最核心的角色和主线项目是：", "My primary role and active projects right now: ")),
            (RecallLocalization.both("+ 做事原则/红线", "+ Principles & redlines"),
             RecallLocalization.both("我在做决策或写代码时坚持的原则是：", "Principles I always uphold in decisions and work: ")),
            (RecallLocalization.both("+ 讨厌的雷区", "+ Things to avoid"),
             RecallLocalization.both("给我建议或整理回顾时千万不要：", "When advising me or writing reviews, avoid: ")),
            (RecallLocalization.both("+ 专属术语/人物", "+ Terms & people"),
             RecallLocalization.both("在我的记录里，「某词/某人」指的是：", "In my notes, “X” refers to: ")),
            (RecallLocalization.both("+ 回答偏好", "+ Response style"),
             RecallLocalization.both("以后回答先给结论，再展开关键依据", "Give the conclusion first, then key supporting details"))
        ]
    }

    private var content: some View {
        let snapshot = portrait
        return LazyVStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Text(RecallLocalization.both(
                    "让 Recall 记住你的角色主线、做事原则与专属语境，提问与回顾时无需反复交代背景。",
                    "Help Recall understand your active focus, principles, and personal context so you never have to repeat yourself."
                ))
                .font(.subheadline)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                options
            }

            if !model.state.memoryKnowledgeSettings.referencesEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle")
                    Text(RecallLocalization.both("当前已暂停在问答和回顾中参考个人信息，可在设置 → 记忆整理中恢复。", "Personal context is currently paused. Resume it in Settings → Memory."))
                }
                .font(.caption)
                .foregroundStyle(RecallPalette.warning)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8))
            }

            portraitHero(snapshot)

            if !snapshot.candidates.isEmpty {
                discoveryInbox(snapshot.candidates)
            }

            savedMemories

            quickAddCard

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.accent)
            }

            PersonaSummaryView(
                state: model.state,
                portrait: snapshot,
                processing: model.isRefreshingPersonaProfile,
                onEvidence: { showsPersonaEvidence = true },
                onKeep: { dimension in Task { await model.updatePersonaProfile(.keep(dimension)) } },
                onKeepPattern: { pattern in Task { await model.updatePersonaProfile(.keepPattern(pattern)) } },
                onDismiss: { model.dismissPersonaTrait($0) },
                onRejectObservations: { ids in Task { await model.updatePersonaProfile(.reject(ids)) } },
                onRetry: { Task { await model.updatePersonaProfile(.retry) } },
                onAskPrompt: { prompt, topicID in model.openAskWithPrompt(prompt, topicID: topicID) },
                onOpenTopic: { topicID in model.destination = .topic(topicID) }
            )
        }
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity)
    }

    private func showsPortraitSummary(_ snapshot: AboutMePortrait) -> Bool {
        snapshot.narrative != nil
            || snapshot.rhythm.activeDays30d > 0
            || snapshot.rhythm.peakWindowLabel != nil
            || snapshot.rhythm.completedTopics30d > 0
            || !snapshot.stalledTopics.isEmpty
    }

    @ViewBuilder
    private func portraitHero(_ snapshot: AboutMePortrait) -> some View {
        let showRhythm = snapshot.rhythm.peakWindowLabel != nil || snapshot.rhythm.activeDays30d > 0 || snapshot.rhythm.completedTopics30d > 0
        let showStall = !snapshot.stalledTopics.isEmpty || showRhythm
        if showsPortraitSummary(snapshot) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text(RecallLocalization.both("Recall 眼中的你", "How Recall understands you"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RecallPalette.selected, in: Capsule())

                    Spacer()

                    Text(snapshot.narrativeSourceBasis)
                        .font(.caption2)
                        .foregroundStyle(RecallPalette.secondary)
                }

                if let narrative = snapshot.narrative {
                    Text(narrative)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if showRhythm || showStall {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            if showRhythm { rhythmStatBox(snapshot) }
                            if showStall { stalledStatBox(snapshot) }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            if showRhythm { rhythmStatBox(snapshot) }
                            if showStall { stalledStatBox(snapshot) }
                        }
                    }
                }
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(RecallPalette.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(RecallPalette.accent.opacity(0.24), lineWidth: 1)
                    )
            )
        } else if snapshot.arenas.isEmpty && snapshot.candidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.rectangle.stack")
                        .foregroundStyle(RecallPalette.accent)
                    Text(RecallLocalization.both("你的个人画像会随着使用自然生长", "Your personal portrait grows naturally as you use Recall"))
                        .font(.subheadline.weight(.semibold))
                }
                Text(RecallLocalization.both(
                    "当你保存每日回顾、推进主题或在下方点选快填卡片后，Recall 会在这里整理你的核心主线、做事原则与场景习惯，并在「问一问」里主动结合。",
                    "As you generate daily reviews, advance topics, or add quick notes below, Recall builds a concrete picture of your focus, principles, and work patterns."
                ))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .recallSurface(padding: 16)
        }
    }

    private func rhythmStatBox(_ snapshot: AboutMePortrait) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(RecallLocalization.both("活跃节奏", "Active rhythm"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(RecallPalette.secondary)
            if let peak = snapshot.rhythm.peakWindowLabel {
                Text(peak)
                    .font(.caption.weight(.semibold))
            }
            Text(RecallLocalization.both(
                "近 30 天活跃 \(snapshot.rhythm.activeDays30d) 天 · 闭环 \(snapshot.rhythm.completedTopics30d) 项",
                "\(snapshot.rhythm.activeDays30d) active days · \(snapshot.rhythm.completedTopics30d) completed"
            ))
            .font(.caption2)
            .foregroundStyle(RecallPalette.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func stalledStatBox(_ snapshot: AboutMePortrait) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(RecallLocalization.both("当前卡点", "Current bottleneck"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(RecallPalette.secondary)
            if let stalled = snapshot.stalledTopics.first {
                Text(RecallLocalization.both(
                    stalled.isBlocked ? "「\(stalled.title)」当前受阻" : "「\(stalled.title)」搁置 \(stalled.daysIdle) 天",
                    stalled.isBlocked ? "“\(stalled.title)” is blocked" : "“\(stalled.title)” idle \(stalled.daysIdle)d"
                ))
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.warning)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

                if snapshot.stalledTopics.count > 1 {
                    Text(RecallLocalization.both(
                        "另外还有 \(snapshot.stalledTopics.count - 1) 个",
                        "\(snapshot.stalledTopics.count - 1) more"
                    ))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
                }

                Button {
                    model.openAskWithPrompt(stalled.suggestedQuestion, topicID: stalled.id)
                } label: {
                    HStack(spacing: 4) {
                        Text(RecallLocalization.both("去问一问梳理下一步", "Unblock in Ask"))
                        Image(systemName: "arrow.right")
                            .font(.caption2.weight(.bold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 4)
            } else {
                Text(RecallLocalization.both("近期事项推进顺畅，无积压卡点", "No long-stalled matters right now"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func discoveryInbox(_ candidates: [AboutMeCandidate]) -> some View {
        let badges = discoveryBadges(candidates)
        let visible = candidates.filter { discoveryBadgeFilter == nil || $0.badge == discoveryBadgeFilter }
        return VStack(alignment: .leading, spacing: 0) {
            discoveryHeader(candidates, visible: visible)

            if badges.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(title: RecallLocalization.both("全部", "All"), selected: discoveryBadgeFilter == nil) {
                            discoveryBadgeFilter = nil
                        }
                        ForEach(badges, id: \.self) { badge in
                            filterChip(title: badge, selected: discoveryBadgeFilter == badge) {
                                discoveryBadgeFilter = badge
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            VStack(alignment: .leading, spacing: 2) {
                ForEach(visible) { candidate in
                    candidateRow(candidate, allowsSelection: candidates.count >= 2)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .recallSurface(padding: 0)
    }

    private func discoveryBadges(_ candidates: [AboutMeCandidate]) -> [String] {
        var seen: [String] = []
        for candidate in candidates where !seen.contains(candidate.badge) {
            seen.append(candidate.badge)
        }
        return seen
    }

    private func discoveryHeader(_ candidates: [AboutMeCandidate], visible: [AboutMeCandidate]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(RecallLocalization.both("Recall 从近期记录中发现的你", "Discoveries about you"))
                        .font(.headline)
                    Text(RecallLocalization.both("\(candidates.count) 条待确认", "\(candidates.count) to review"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RecallPalette.selected, in: Capsule())
                }
                Text(RecallLocalization.both(
                    "点「记住」后才会在以后的提问和回顾里生效。",
                    "These stay out of future answers until you choose Remember."
                ))
                .font(.subheadline)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            discoveryBulkActions(visible)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func discoveryBulkActions(_ visible: [AboutMeCandidate]) -> some View {
        let selected = visible.filter { selectedCandidateKeys.contains($0.key) }
        if !selected.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                Button(RecallLocalization.both("记住所选（\(selected.count)）", "Remember selected (\(selected.count))")) {
                    rememberCandidates(selected)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isUpdatingPersonaProfile)
                Button(RecallLocalization.both("忽略所选", "Dismiss selected")) {
                    requestDismiss(selected)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .disabled(model.isUpdatingPersonaProfile)
            }
            .fixedSize()
        } else if visible.count >= 2 {
            VStack(alignment: .trailing, spacing: 6) {
                Button(RecallLocalization.both(
                    discoveryBadgeFilter == nil ? "全部记住" : "记住当前 \(visible.count) 条",
                    discoveryBadgeFilter == nil ? "Remember all" : "Remember these \(visible.count)"
                )) {
                    rememberCandidates(visible)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.isUpdatingPersonaProfile)
                .help(RecallLocalization.both("把这些发现记为长期背景", "Save these discoveries as long-term context"))
                Button(RecallLocalization.both(
                    discoveryBadgeFilter == nil ? "忽略全部" : "忽略当前 \(visible.count) 条",
                    discoveryBadgeFilter == nil ? "Dismiss all" : "Dismiss these \(visible.count)"
                )) {
                    requestDismiss(visible)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .disabled(model.isUpdatingPersonaProfile)
            }
            .fixedSize()
        }
    }

    private func candidateRow(_ candidate: AboutMeCandidate, allowsSelection: Bool) -> some View {
        let isExpanded = expandedEvidenceKeys.contains(candidate.key)
        let prominent = hoveredCandidateKey == candidate.key
        let isSelected = selectedCandidateKeys.contains(candidate.key)
        var seenRecordIDs = Set<UUID>()
        let records = candidate.sourceIDs.filter { seenRecordIDs.insert($0).inserted }.compactMap { id in
            model.state.captures.first { $0.id == id }
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if allowsSelection {
                    Button {
                        if isSelected { selectedCandidateKeys.remove(candidate.key) }
                        else { selectedCandidateKeys.insert(candidate.key) }
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.secondary.opacity(0.75))
                            .frame(width: 18, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isUpdatingPersonaProfile)
                    .accessibilityLabel(RecallLocalization.both(isSelected ? "取消选择" : "选择这条", isSelected ? "Deselect" : "Select"))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(candidate.title)
                        .font(.system(size: 15, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                    if let effect = candidate.effectLine, !effect.isEmpty {
                        Text(effect)
                            .font(.subheadline)
                            .foregroundStyle(RecallPalette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(candidate.badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                        Text(candidate.supportLabel)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(2)
                    }

                    if !candidate.evidenceQuote.isEmpty || !records.isEmpty {
                        Button(evidenceTitle(expanded: isExpanded, count: records.count)) {
                            if isExpanded { expandedEvidenceKeys.remove(candidate.key) }
                            else { expandedEvidenceKeys.insert(candidate.key) }
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                candidateActions(candidate, prominent: prominent)
            }

            if isExpanded {
                evidenceDetail(candidate, records: records)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? RecallPalette.selected : (prominent ? RecallPalette.background : Color.clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { inside in
            if inside { hoveredCandidateKey = candidate.key }
            else if hoveredCandidateKey == candidate.key { hoveredCandidateKey = nil }
        }
    }

    private func evidenceTitle(expanded: Bool, count: Int) -> String {
        if count > 0 {
            return RecallLocalization.both(
                expanded ? "收起依据（\(count)）▴" : "依据（\(count)）▾",
                expanded ? "Hide evidence (\(count))" : "Evidence (\(count)) ▾"
            )
        }
        return RecallLocalization.both(expanded ? "收起依据 ▴" : "依据 ▾", expanded ? "Hide evidence" : "Evidence ▾")
    }

    private func evidenceDetail(_ candidate: AboutMeCandidate, records: [CaptureRecord]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !candidate.evidenceQuote.isEmpty {
                Text(candidate.evidenceQuote)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(records.prefix(8))) { record in
                Button {
                    source = record
                } label: {
                    Text((record.sourceAppName ?? RecallLocalization.both("记录", "Record")) + " · " + record.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.plain)
            }
            if records.count > 8 {
                Text(RecallLocalization.both("还有 \(records.count - 8) 条来源", "\(records.count - 8) more sources"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func candidateActions(_ candidate: AboutMeCandidate, prominent: Bool) -> some View {
        HStack(spacing: prominent ? 10 : 8) {
            Button(RecallLocalization.both("记住", "Remember")) {
                Task { await model.updatePersonaProfile(.confirmCandidate(candidate, nil)) }
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundStyle(prominent ? RecallPalette.onAccent : RecallPalette.secondary)
            .padding(.horizontal, prominent ? 10 : 2)
            .padding(.vertical, 4)
            .background(prominent ? RecallPalette.accent : Color.clear, in: Capsule())
            .disabled(model.isUpdatingPersonaProfile)

            Button(RecallLocalization.both("微调", "Edit")) {
                refiningCandidate = candidate
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(prominent ? RecallPalette.accent : RecallPalette.secondary.opacity(0.85))
            .disabled(model.isUpdatingPersonaProfile)

            Button(RecallLocalization.both("忽略", "Dismiss")) {
                requestDismiss([candidate])
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary.opacity(prominent ? 1 : 0.75))
            .disabled(model.isUpdatingPersonaProfile)
        }
        .fixedSize()
    }

    private func rememberCandidates(_ list: [AboutMeCandidate]) {
        let targets = list
        guard !targets.isEmpty, !model.isUpdatingPersonaProfile else { return }
        Task {
            if await model.updatePersonaProfile(.confirmCandidates(targets)) {
                selectedCandidateKeys.subtract(targets.map(\.key))
            }
        }
    }

    private func requestDismiss(_ list: [AboutMeCandidate]) {
        guard !list.isEmpty, !model.isUpdatingPersonaProfile else { return }
        if list.count == 1, let only = list.first {
            selectedCandidateKeys.remove(only.key)
            Task { await model.updatePersonaProfile(.dismissCandidate(only)) }
            return
        }
        bulkDismissKeys = list.map(\.key)
        confirmsBulkDismiss = true
    }

    private var quickAddCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(RecallLocalization.both("补充一条关于你的信息", "Add something about you"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(RecallLocalization.both("点击下方标签可快速填入句式", "Click a chip to prefill"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(starterPrompts, id: \.label) { item in
                        Button(item.label) {
                            draft = item.prefix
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

            HStack(alignment: .bottom, spacing: 12) {
                TextField(
                    RecallLocalization.both("例如：我正在开发什么项目、坚持什么原则、某词代表什么…", "E.g. What you're building, principles you follow, what a term means…"),
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .onSubmit { remember() }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("personal-memory-input")

                Button(RecallLocalization.both(saving ? "保存中…" : "记住", saving ? "Saving…" : "Remember"), action: remember)
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 800)
            }
        }
        .recallSurface(padding: 16)
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? RecallPalette.onAccent : RecallPalette.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(selected ? RecallPalette.accent : RecallPalette.background, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var savedMemories: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(RecallLocalization.both("已记住", "Remembered"))
                        .font(.headline)
                    Text(RecallLocalization.both("\(rows.count) 条", "\(rows.count) items"))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(RecallPalette.secondary)
                    Spacer()
                    if includeHistory {
                        Text(RecallLocalization.both("含已停用内容", "Including inactive"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                }
                if !rows.isEmpty {
                    Text(RecallLocalization.both(
                        "这些已经在提问和回顾里生效，可以修改或不再记住。",
                        "These already shape answers and reviews. Edit one, or stop remembering it."
                    ))
                    .font(.subheadline)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)

            if !personal.isEmpty || !query.isEmpty || filter != .all || includeHistory {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(AboutMeCategoryFilter.allCases, id: \.self) { item in
                                filterChip(title: item.title, selected: filter == item) { filter = item }
                            }
                        }
                    }

                    if personal.count > 5 || !query.isEmpty {
                        TextField(RecallLocalization.both("搜索已记住的背景、原则或语境", "Search saved memories"), text: $query)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }

            if rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(RecallLocalization.both(
                        query.isEmpty && filter == .all ? "还没有已记住的内容" : "当前分类下没有匹配的记忆",
                        query.isEmpty && filter == .all ? "Nothing remembered yet" : "No matching memories in this category"
                    ))
                    .font(.subheadline.weight(.medium))

                    if !query.isEmpty || filter != .all {
                        Button(RecallLocalization.both("清除筛选", "Clear filters")) {
                            query = ""
                            filter = .all
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(RecallPalette.accent)
                    } else {
                        Text(RecallLocalization.both(
                            "确认上方的发现后会出现在这里，也可以在下方补一句你的角色、原则或偏好。",
                            "Confirm a discovery above and it will show up here, or add a role, principle, or preference below."
                        ))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            } else {
                let displayed = Array(rows.prefix(visibleCount))
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(displayed) { claim in
                        memoryRow(claim)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                if rows.count > visibleCount {
                    Button(RecallLocalization.text("再显示 20 条")) { visibleCount += 20 }
                        .buttonStyle(.plain)
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                }
            }
        }
        .recallSurface(padding: 0)
    }

    private func memoryRow(_ claim: MemoryClaim) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(claim.content)
                    .font(RecallTypography.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Text(AboutMeCategoryFilter.badge(for: claim))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                    Text(RecallLocalization.text(claim.scope.title))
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
                        Button(RecallLocalization.both("不再记住这条", "Forget this memory"), role: .destructive) { forgetting = claim }
                        Button(RecallLocalization.both(
                            model.state.memoryKnowledgeSettings.references(claim) ? "暂停参考" : "恢复参考",
                            model.state.memoryKnowledgeSettings.references(claim) ? "Pause use" : "Resume use"
                        )) {
                            model.setMemoryReference(claim, enabled: !model.state.memoryKnowledgeSettings.references(claim))
                        }
                    }
                    if let entity = model.state.memoryKnowledge.entities.first(where: { $0.id == claim.subjectID && $0.kind == "person" }) {
                        Button(RecallLocalization.text("管理人物别名")) { aliases = entity }
                    }
                    Menu(RecallLocalization.both("查看来源", "View sources")) {
                        ForEach(claim.sourceIDs.compactMap { id in model.memoryWorkspace?.sources[id] ?? model.state.captures.first { $0.id == id } }) { record in
                            Button((record.sourceAppName ?? RecallLocalization.both("记录", "Record")) + " · " + record.createdAt.formatted()) { source = record }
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
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
    }

    var body: some View {
        content
            .onChange(of: query) { _, _ in visibleCount = 20 }
            .onChange(of: filter) { _, _ in visibleCount = 20 }
            .onChange(of: includeHistory) { _, _ in visibleCount = 20 }
            .onChange(of: discoveryBadgeFilter) { _, _ in selectedCandidateKeys = [] }
            .onChange(of: portrait.candidates.map(\.key).joined(separator: "\n")) { _, joined in
                let live = Set(joined.split(separator: "\n").map { String($0) })
                selectedCandidateKeys.formIntersection(live)
                expandedEvidenceKeys.formIntersection(live)
                if let badge = discoveryBadgeFilter, !portrait.candidates.contains(where: { $0.badge == badge }) {
                    discoveryBadgeFilter = nil
                }
            }
            .confirmationDialog(
                RecallLocalization.both("忽略这 \(bulkDismissKeys.count) 条发现？", "Dismiss these \(bulkDismissKeys.count) discoveries?"),
                isPresented: $confirmsBulkDismiss
            ) {
                Button(RecallLocalization.both("忽略", "Dismiss"), role: .destructive) {
                    let keys = Set(bulkDismissKeys)
                    let list = portrait.candidates.filter { keys.contains($0.key) }
                    bulkDismissKeys = []
                    selectedCandidateKeys.subtract(keys)
                    guard !list.isEmpty else { return }
                    Task { await model.updatePersonaProfile(.dismissCandidates(list)) }
                }
            } message: {
                Text(RecallLocalization.both(
                    "忽略后不会再出现，可在右上角菜单恢复。已经记住的内容不受影响。",
                    "Dismissed items stay hidden until you restore them from the menu. Saved memories are unchanged."
                ))
            }
            .onAppear { if model.knowledgeToOpen != nil { includeHistory = true } }
            .sheet(isPresented: $adding) { editor(nil) }
            .sheet(item: $editing) { editor($0) }
            .sheet(item: $refiningCandidate) { candidate in
                CandidateRefineSheet(candidate: candidate) { customText in
                    await model.updatePersonaProfile(.confirmCandidate(candidate, customText))
                }
            }
            .sheet(item: $aliases) { entity in MemoryAliasEditor(entity: entity) { await model.saveMemoryAliases(entity: entity, text: $0) } }
            .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
            .background(personaPresentations)
            .sheet(isPresented: $showsDiagnostics) { MemoryOrganizationDetails().environmentObject(model) }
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
                Text(RecallLocalization.both("以后不再按这条信息回答。原始记录与已有回顾保留。", "Future answers will stop using this memory. Source records and saved reviews are kept."))
            }
    }

    private var personaPresentations: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: $showsPersonaEvidence) { PersonaEvidenceSheet().environmentObject(model) }
            .confirmationDialog(RecallLocalization.both("重新分析最近30天的回顾？", "Reanalyze the reviews from the last 30 days?"), isPresented: $confirmsPersonaRebuild) {
                Button(RecallLocalization.both("清空观察并重新分析", "Clear observations and reanalyze")) { Task { await model.updatePersonaProfile(.rebuild) } }
            } message: {
                Text(RecallLocalization.both("会重置行为观察和纠正记录，按当前有效来源重新分析；需要调用已连接的模型。", "This resets observations and corrections, then analyzes current valid reviews using your connected model."))
            }
            .confirmationDialog(RecallLocalization.both("清空行为观察并停止分析？", "Clear observations and stop analysis?"), isPresented: $confirmsPersonaClear) {
                Button(RecallLocalization.both("清空并停止", "Clear and stop"), role: .destructive) { Task { await model.updatePersonaProfile(.clear) } }
            } message: {
                Text(RecallLocalization.both("清除自动行为观察及其纠正记录。需要时可重新开启分析。", "Removes inferred observations and their corrections. You can enable analysis again later."))
            }
    }

    private var options: some View {
        Menu {
            Toggle(RecallLocalization.both("显示已停止使用的内容", "Show inactive memories"), isOn: $includeHistory)
            Button(RecallLocalization.both("查看整理详情", "Organization details")) { showsDiagnostics = true }
            if !model.state.personaProfileSettings.dismissedDiscoveryKeys.isEmpty {
                Button(RecallLocalization.both("恢复已忽略的发现候选", "Restore dismissed discoveries")) {
                    Task { await model.updatePersonaProfile(.restoreCandidates) }
                }
            }
            Section(RecallLocalization.both("近期习惯与画像提炼", "Recent habit & portrait analysis")) {
                Toggle(RecallLocalization.both("自动分析每日回顾", "Analyze daily reviews"), isOn: Binding(
                    get: { model.state.personaProfileSettings.enabled },
                    set: { value in Task { await model.updatePersonaProfile(.enabled(value)) } }
                ))
                Toggle(RecallLocalization.both("用于回答和建议", "Use in answers and suggestions"), isOn: Binding(
                    get: { model.state.personaProfileSettings.personalizesResponses },
                    set: { value in Task { await model.updatePersonaProfile(.personalizes(value)) } }
                ))
                Button(RecallLocalization.both("查看观察与依据", "Review observations and evidence")) { showsPersonaEvidence = true }
                if model.state.personaRefreshJobs.contains(where: { $0.status == .failed }) {
                    Button(RecallLocalization.both("重试未完成的分析", "Retry failed analysis")) { Task { await model.updatePersonaProfile(.retry) } }
                }
                Button(RecallLocalization.both("重新分析最近30天的回顾…", "Reanalyze reviews from the last 30 days…")) { confirmsPersonaRebuild = true }
                    .disabled(!model.state.privacy.cloudUseEnabled || !model.state.llmConfiguration.hasCredential)
                Button(RecallLocalization.both("清空观察并停止分析…", "Clear observations and stop…"), role: .destructive) { confirmsPersonaClear = true }
            }
            .disabled(model.isUpdatingPersonaProfile)

            if model.state.dismissedPersonaDimensions.contains(where: { !$0.isRetired }) {
                Menu(RecallLocalization.both("恢复已停用的行为判断", "Restore stopped trait judgments")) {
                    ForEach(model.state.dismissedPersonaDimensions.filter { !$0.isRetired }, id: \.self) { dimension in
                        Button(RecallLocalization.text(dimension.title)) { model.resumePersonaTrait(dimension) }
                    }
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

    private func editor(_ claim: MemoryClaim?) -> some View {
        MemoryAgreementEditor(claim: claim, topics: model.state.memoryKnowledge.entities.filter { $0.kind == "topic" }) { content, scope, scopeID, until in
            await model.saveMemoryAgreement(content: content, scope: scope, scopeID: scopeID, validUntil: until, replacing: claim)
        }
    }

    private func remember() {
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saving, !content.isEmpty, content.count <= 800 else { return }
        saving = true
        message = nil
        let directive = MemoryDirective.fromUserInput(content)
        if directive?.scope == .conversation {
            saving = false
            message = RecallLocalization.both("「这次/本次」的要求请在「问一问」中输入。", "Use Ask for a one-time instruction.")
            return
        }
        Task {
            defer { saving = false }
            if await model.saveMemoryAgreement(content: content, scope: directive?.scope ?? .global, scopeID: directive?.scopeID, validUntil: directive?.validUntil) {
                draft = ""
                message = model.noticeMessage
            } else {
                message = RecallLocalization.both("未能保存，请重试。", "Could not save. Please retry.")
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

struct MemoryReferenceBrowser: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var limit = 20
    @State private var selected: MemoryClaim?
    var body: some View {
        let rows = model.state.memoryKnowledge.claims.filter { claim in
            claim.kind == .reference && claim.usable() && (query.isEmpty || (claim.title + claim.content).localizedCaseInsensitiveContains(query))
        }
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text(RecallLocalization.text("资料与线索")).font(.title2.bold()); Spacer(); Button(RecallLocalization.text("完成")) { dismiss() } }
            Text(RecallLocalization.text("回看保存过的内容。资料中的观点和他人的话不会作为你的个人偏好。"))
                .foregroundStyle(RecallPalette.secondary)
            TextField(RecallLocalization.text("搜索保存的内容"), text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if rows.isEmpty { Text(RecallLocalization.text("暂时没有匹配的资料，可以在时间线查看原始记录。")).foregroundStyle(RecallPalette.secondary) }
                    ForEach(Array(rows.prefix(limit))) { claim in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(claim.title).font(.headline)
                            if claim.title != claim.content { Text(claim.content).lineLimit(5) }
                            Button(RecallLocalization.text("查看原始来源")) { selected = claim }
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                    if rows.count > limit { Button(RecallLocalization.text("再显示 20 条")) { limit += 20 } }
                }
            }
        }.padding(28).frame(width: 720, height: 600).onChange(of: query) { _, _ in limit = 20 }
            .sheet(item: $selected) { claim in RecallSourcesView(title: claim.title, ids: claim.sourceIDs).environmentObject(model) }
    }
}

struct MemoryAgreementEditor: View {
    @Environment(\.dismiss) private var dismiss
    let claim: MemoryClaim?
    let topics: [MemoryEntity]
    var initialTopic: MemoryEntity? = nil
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
            TextField(RecallLocalization.text("用逗号分隔，例如：账单导出、报表下载"), text: $text).textFieldStyle(.roundedBorder)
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
