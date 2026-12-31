import SwiftUI
import RecallKit

private func t(_ chinese: String, _ english: String) -> String {
    RecallLocalization.both(chinese, english)
}

struct ThinkingJournal: View {
    private enum LedgerTab: String, CaseIterable {
        case judgments
        case questions
        case reviewed
    }

    @EnvironmentObject private var model: RecallAppModel
    let history: ThinkingHistory
    var snapshotDiff: CognitiveSnapshotDiff? = nil
    var featuredJudgmentID: UUID? = nil
    var featuredThreadID: UUID? = nil
    var useTwoColumnLayout: Bool = false
    let compose: (ThinkingSheetContext.ActionType) -> Void

    @State private var selectedTab: LedgerTab = .judgments
    @State private var expandedQuestionID: UUID?
    @State private var expandedJudgmentID: UUID?
    @State private var showAllInTab = false
    @State private var selectedFocus: ThinkingFocusFilter? = nil
    @State private var showsExcludedPopover = false

    private var reviewedJudgments: [StanceSnapshot] {
        let base = history.judgments.filter { history.review(for: $0) != nil }
        guard let selectedFocus else { return base }
        return base.filter { selectedFocus.matches(stance: $0, registry: model.state.topicRegistry) }
    }

    private var orderedJudgments: [StanceSnapshot] {
        let readyIDs = Set(history.ready.map(\.id))
        let all = history.ready + history.judgments.filter { !readyIDs.contains($0.id) }
        if let selectedFocus {
            return all.filter { selectedFocus.matches(stance: $0, registry: model.state.topicRegistry) }
        }
        guard let featuredJudgmentID else { return all }
        return all.filter { $0.id != featuredJudgmentID }
    }

    private var visibleQuestions: [CognitiveThread] {
        if let selectedFocus {
            return history.questions.filter { selectedFocus.matches(thread: $0, registry: model.state.topicRegistry) }
        }
        guard let featuredThreadID else { return history.questions }
        return history.questions.filter { $0.id != featuredThreadID }
    }

    private var hasFocusCard: Bool {
        snapshotDiff != nil || history.latestChange != nil
    }

    var body: some View {
        PersonalReviewView(review: { compose(.review($0)) }, includeArchive: false)

        if hasFocusCard {
            if useTwoColumnLayout {
                HStack(alignment: .top, spacing: 16) {
                    ledgerCard
                        .frame(minWidth: 440, maxWidth: .infinity, alignment: .topLeading)
                    RollingFocusShiftCard(
                        history: history,
                        diff: snapshotDiff,
                        selectedFocus: selectedFocus,
                        onSelectFocus: { next in
                            selectedFocus = next
                            showAllInTab = false
                        }
                    )
                    .frame(width: 320, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ledgerCard
                    RollingFocusShiftCard(
                        history: history,
                        diff: snapshotDiff,
                        selectedFocus: selectedFocus,
                        onSelectFocus: { next in
                            selectedFocus = next
                            showAllInTab = false
                        }
                    )
                }
            }
        } else {
            ledgerCard
        }
    }

    private var ledgerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Label(t("我的思考账本", "My thinking journal"), systemImage: "book.pages")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(RecallPalette.text)
                Spacer(minLength: 8)
                ledgerTabs
            }

            if let selectedFocus {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                    Text(t("已按「\(selectedFocus.title)」筛选", "Filtered by \(selectedFocus.title)"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.text)
                    Spacer(minLength: 6)
                    Button(t("显示全部", "Clear")) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            self.selectedFocus = nil
                        }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RecallPalette.selected.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            switch selectedTab {
            case .judgments:
                judgmentsList(items: orderedJudgments, isReviewedFilter: false)
            case .questions:
                questionsList
            case .reviewed:
                judgmentsList(items: reviewedJudgments, isReviewedFilter: true)
            }

            Divider()
                .opacity(0.6)

            HStack(spacing: 10) {
                Text(t("长期原则与价值取向已归入「关于我」", "Long-term principles & values live in About Me"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary)
                Spacer(minLength: 4)
                let excluded = model.state.cognition.excludedQuotes
                if !excluded.isEmpty {
                    Button {
                        showsExcludedPopover.toggle()
                    } label: {
                        Text(t("已隐藏 \(excluded.count) 条", "\(excluded.count) hidden"))
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showsExcludedPopover, arrowEdge: .bottom) {
                        excludedQuotesPopover(excluded)
                    }
                }
                Button {
                    model.openAboutMeWorkspace()
                } label: {
                    HStack(spacing: 3) {
                        Text(t("前往查看", "Open"))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .recallSurface(padding: 16)
    }

    private func excludedQuotesPopover(_ items: [ExcludedThinkingQuote]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("已手动隐藏的引文", "Manually hidden quotes"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.text)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items.reversed()) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Text(item.snippet)
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(t("恢复", "Restore")) {
                                model.restoreThinkingAttribution(key: item.key)
                                if model.state.cognition.excludedQuotes.count <= 1 {
                                    showsExcludedPopover = false
                                }
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxHeight: 200)
        }
        .padding(14)
        .frame(width: 320)
    }

    private var ledgerTabs: some View {
        HStack(spacing: 3) {
            tabPill(.judgments, title: t("历史判断", "Judgments"), count: orderedJudgments.count)
            tabPill(.questions, title: t("未决问题", "Questions"), count: visibleQuestions.count)
            tabPill(.reviewed, title: t("已复盘", "Reviewed"), count: reviewedJudgments.count)
        }
        .padding(3)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(RecallPalette.border.opacity(0.8), lineWidth: 1))
    }

    private func tabPill(_ tab: LedgerTab, title: String, count: Int) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedTab = tab
                showAllInTab = false
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(
                        isSelected
                            ? RecallPalette.accent
                            : RecallPalette.secondary.opacity(count == 0 ? 0.65 : 1)
                    )
            }
            .font(.caption.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? RecallPalette.text : RecallPalette.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isSelected ? RecallPalette.surface : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var questionsList: some View {
        if visibleQuestions.isEmpty {
            HStack(spacing: 12) {
                let emptyCopy: String = {
                    if let selectedFocus {
                        return t("「\(selectedFocus.title)」下还没有记录未决问题。", "No open questions under \(selectedFocus.title) yet.")
                    }
                    if featuredThreadID != nil {
                        return t("当前唯一一个未决问题已在上方展示，记下结论或新增问题后会归档在这里。", "Your only open question is highlighted above. Additional questions will collect here.")
                    }
                    return t("还没有持续跟进的问题。记下一件还没想明白的事，之后有新记录时会自动接上思路。", "No open questions yet. Save something you are still working through to pick it up later.")
                }()
                Text(emptyCopy)
                    .font(.callout)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(t("记个问题", "Add question")) {
                    compose(.newThought)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 6)
        } else {
            let visible = showAllInTab ? visibleQuestions : Array(visibleQuestions.prefix(4))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, thread in
                    if index > 0 {
                        Divider().opacity(0.55)
                    }
                    questionRow(thread)
                }
            }
            if visibleQuestions.count > 4 {
                expandToggleButton(totalCount: visibleQuestions.count)
            }
        }
    }

    private func questionRow(_ thread: CognitiveThread) -> some View {
        let isExpanded = expandedQuestionID == thread.id
        let count = thread.mentionDays.count
        let date = (thread.lastMentionDate ?? thread.updatedAt).formatted(date: .abbreviated, time: .omitted)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    expandedQuestionID = (expandedQuestionID == thread.id) ? nil : thread.id
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(width: 12)
                        .padding(.top, 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ThinkingEvidence.display(thread.question))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(RecallPalette.text)
                            .multilineTextAlignment(.leading)
                            .lineLimit(isExpanded ? nil : 2)
                        Text(thread.resolution.map(ThinkingEvidence.display) ?? t("\(date) · 提及 \(count) 天", "\(date) · \(count)d"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    statusBadge(thread.state.title, highlighted: thread.isActiveOpen())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                questionDetail(thread)
                    .padding(.leading, 20)
            }
        }
        .padding(.vertical, 9)
    }

    private func questionDetail(_ thread: CognitiveThread) -> some View {
        let steps = history.timeline(thread)
        let style = ThinkingQuestionStyle(thread.question)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 3) {
                    Text(step.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RecallPalette.accent)
                    source(step.evidence, text: step.text)
                }
            }
            if let conclusion = thread.resolution {
                if let id = thread.resolutionSourceID {
                    Button(t("结论 · ", "Conclusion · ") + ThinkingEvidence.display(conclusion)) {
                        model.openEvidenceRecord(id: id)
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(RecallPalette.accent)
                } else {
                    Text(ThinkingEvidence.display(conclusion))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.accent)
                }
            } else {
                Text(style.prompt)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
            HStack(spacing: 8) {
                Button(t("接着聊", "Continue in Ask")) {
                    model.continueThinking(thread, steps: steps)
                }
                .buttonStyle(.bordered)
                if thread.isActiveOpen() {
                    Button(style.action) { compose(.threadNote(thread)) }
                        .buttonStyle(.bordered)
                    if style == .decision {
                        Button(t("记下决定", "Record decision")) { compose(.answerThread(thread)) }
                            .buttonStyle(.bordered)
                    } else {
                        RecallActionMenu(t("更多", "More"), size: .small) {
                            Button(t("记下结论并结束", "Record conclusion and close")) { compose(.answerThread(thread)) }
                        }
                    }
                    Button(t("放一放", "Park")) { model.parkCognitiveThread(thread.id) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(RecallPalette.secondary)
                } else if thread.state == .parked {
                    Button(t("恢复关注", "Resume")) { model.reopenCognitiveThread(thread.id) }
                        .buttonStyle(.bordered)
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func judgmentsList(items: [StanceSnapshot], isReviewedFilter: Bool) -> some View {
        if items.isEmpty {
            let emptyText: String = {
                if let selectedFocus {
                    return isReviewedFilter
                        ? t("「\(selectedFocus.title)」下还没有已复盘的判断。", "No reviewed judgments under \(selectedFocus.title) yet.")
                        : t("「\(selectedFocus.title)」下还没有沉淀的历史判断，点击上方「记一笔」可随时记录。", "No judgments under \(selectedFocus.title) yet. Capture one anytime above.")
                }
                if isReviewedFilter {
                    return t("还没有复盘记录。在「历史判断」中展开任意一条，即可记下当时的结果与经验。", "No reviews yet. Expand any judgment to record how it turned out.")
                }
                if featuredJudgmentID != nil {
                    return t("当前唯一一条待复盘判断已在上方展示，完成复盘或写下新判断后会归档在这里。", "Your only unreviewed judgment is highlighted above. More judgments and reviews will collect here.")
                }
                return t("写下明确的个人判断或方案取舍后，会沉淀在这里供日后对照复盘。", "Your explicit judgments and tradeoffs will be collected here for later review.")
            }()
            Text(emptyText)
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
        } else {
            let visible = showAllInTab ? items : Array(items.prefix(4))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, stance in
                    if index > 0 {
                        Divider().opacity(0.55)
                    }
                    judgmentRow(stance)
                }
            }
            if items.count > 4 {
                expandToggleButton(totalCount: items.count)
            }
        }
    }

    private func judgmentRow(_ stance: StanceSnapshot) -> some View {
        let isExpanded = expandedJudgmentID == stance.id
        let hasReview = history.review(for: stance) != nil
        let followUps = history.followUps(for: stance)
        let subject = stance.subjectLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let dateText = stance.day.date.formatted(date: .abbreviated, time: .omitted)

        let badgeText: String
        let badgeHighlighted: Bool
        if hasReview {
            badgeText = t("已复盘", "Reviewed")
            badgeHighlighted = true
        } else if !followUps.isEmpty {
            badgeText = t("有新线索", "New clues")
            badgeHighlighted = true
        } else if stance.supersededBy != nil {
            badgeText = t("已有变化", "Changed")
            badgeHighlighted = true
        } else {
            badgeText = t("待复盘", "Unreviewed")
            badgeHighlighted = false
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expandedJudgmentID = (expandedJudgmentID == stance.id) ? nil : stance.id
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(width: 12, height: 18)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            expandedJudgmentID = (expandedJudgmentID == stance.id) ? nil : stance.id
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(subject.isEmpty ? ThinkingEvidence.display(stance.statement) : subject)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(RecallPalette.text)
                                    .lineLimit(1)
                                if !subject.isEmpty {
                                    Text(ThinkingEvidence.display(stance.statement))
                                        .font(.caption)
                                        .foregroundStyle(RecallPalette.secondary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(isExpanded ? nil : 2)
                                }
                            }
                            Spacer(minLength: 8)
                            statusBadge(badgeText, highlighted: badgeHighlighted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 5) {
                        Text(dateText + " · " + stance.kind.title)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(RecallPalette.secondary.opacity(0.85))
                        if let original = stance.evidence.first {
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(RecallPalette.secondary.opacity(0.6))
                            Button {
                                model.openEvidenceRecord(id: original.captureID)
                            } label: {
                                HStack(spacing: 2) {
                                    Text(t("原文", "Source"))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8.5, weight: .semibold))
                                }
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(RecallPalette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if isExpanded {
                decisionDetail(stance)
                    .padding(.leading, 20)
                    .onAppear {
                        if let id = stance.evidence.first?.captureID {
                            model.trackThinking(.viewShown, id: id)
                        }
                    }
            }
        }
        .padding(.vertical, 9)
    }

    private func decisionDetail(_ stance: StanceSnapshot) -> some View {
        let later = history.followUps(for: stance)
        let review = history.review(for: stance)
        let statementKey = DailyKnowledgeEngine.topicKey(ThinkingEvidence.display(stance.statement))
        let distinctEvidence = stance.evidence.filter {
            DailyKnowledgeEngine.topicKey(ThinkingEvidence.display($0.quote)) != statementKey
        }
        let hasSupplementalContext = !distinctEvidence.isEmpty
            || (stance.changeReason != nil && stance.changeReasonSourceID != nil)
            || !later.isEmpty
            || review != nil

        return VStack(alignment: .leading, spacing: 9) {
            if !distinctEvidence.isEmpty {
                Text(t("当时的补充依据", "Supporting context"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                ForEach(Array(distinctEvidence.enumerated()), id: \.offset) { _, ev in
                    source(ev)
                }
            }

            if let reason = stance.changeReason, let id = stance.changeReasonSourceID {
                Button { model.openEvidenceRecord(id: id) } label: {
                    Text(t("改变原因 · ", "Why it changed · ") + reason)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.accent)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
            }

            if !later.isEmpty {
                Text(t("后续相关线索", "Related later notes"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RecallPalette.secondary)
                ForEach(later.suffix(3), id: \.captureID) { ev in
                    source(ev)
                }
            }

            if let review {
                Button { model.openEvidenceRecord(id: review.id) } label: {
                    Text(t("我的复盘 · ", "My review · ") + (review.manualMatter?.detail ?? review.ocrText))
                        .font(.callout)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(RecallPalette.accent)
                }
                .buttonStyle(.plain)
            }

            if !hasSupplementalContext {
                Text(t("暂无后续线索，可直接记下复盘或对照历史记录找找反例。", "No follow-up clues yet. Record a review or check for counterexamples."))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if review == nil {
                    Button(t("记下复盘", "Record review")) { compose(.review(stance)) }
                        .buttonStyle(.bordered)
                }
                Button(t("找找反例", "Look for counterexamples")) {
                    let context = ([stance.statement] + later.suffix(3).map(\.quote)).joined(separator: "\n")
                    model.openAskWithPrompt(
                        t("对照当初判断和后续记录，找出支持证据、反例和缺失信息。证据不足时保留判断。",
                          "Compare the judgment and later notes. Identify support, counterexamples and gaps without assuming a verdict.")
                            + "\n" + context,
                        topicID: stance.topicID.map { "topic:\($0.uuidString)" }
                    )
                }
                .buttonStyle(.bordered)
                if let original = stance.evidence.first {
                    Button(t("非本人观点", "Not my words")) {
                        model.rejectThinkingAttribution(original)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    private func expandToggleButton(totalCount: Int) -> some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showAllInTab.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(showAllInTab ? t("收起", "Show less") : t("展开全部 \(totalCount) 条", "Show all \(totalCount)"))
                    Image(systemName: showAllInTab ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(RecallPalette.secondary)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.top, 4)
    }

    private func statusBadge(_ label: String, highlighted: Bool) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(highlighted ? RecallPalette.accent : RecallPalette.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                highlighted ? RecallPalette.selected : RecallPalette.background,
                in: Capsule()
            )
    }

    private func source(_ evidence: MemoryEvidence, text: String? = nil) -> some View {
        Button { model.openEvidenceRecord(id: evidence.captureID) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((evidence.eventAt ?? evidence.recordedAt).formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(RecallPalette.secondary)
                Text(ThinkingEvidence.display(text ?? evidence.quote))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.text)
                    .multilineTextAlignment(.leading)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(t("这不是我的观点", "Not my words")) { model.rejectThinkingAttribution(evidence) }
        }
    }
}
