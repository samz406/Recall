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
    var useTwoColumnLayout: Bool = false
    let compose: (ThinkingSheetContext.ActionType) -> Void

    @State private var selectedTab: LedgerTab = .judgments
    @State private var expandedQuestionID: UUID?
    @State private var expandedJudgmentID: UUID?
    @State private var showAllInTab = false
    @State private var selectedFocus: ThinkingFocusFilter? = nil
    @State private var showsExcludedPopover = false

    private enum Entry: Identifiable {
        case question(CognitiveThread)
        case judgment(StanceSnapshot)

        var id: UUID {
            switch self {
            case .question(let q): return q.id
            case .judgment(let j): return j.id
            }
        }

        var date: Date {
            switch self {
            case .question(let q): return q.lastMentionDate ?? q.updatedAt
            case .judgment(let j): return j.day.date
            }
        }
    }

    private var entries: [Entry] {
        let registry = model.state.topicRegistry
        let questions = history.questions.filter { selectedFocus?.matches(thread: $0, registry: registry) ?? true }
        let judgments = history.journalJudgments.filter { selectedFocus?.matches(stance: $0, registry: registry) ?? true }
        let routine = history.routineIDs
        return (questions.map(Entry.question) + judgments.map(Entry.judgment)).sorted {
            if routine.contains($0.id) != routine.contains($1.id) { return !routine.contains($0.id) }
            return $0.date > $1.date
        }
    }

    private var hasFocusCard: Bool {
        snapshotDiff != nil || history.latestChange != nil || history.pendingQuestions.contains {
            $0.mentionDays.count > 1 && ($0.lastMentionDate ?? $0.updatedAt) >= Date.now.addingTimeInterval(-30 * 86400)
        }
    }

    var body: some View {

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
                            selectedTab = .judgments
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
                            selectedTab = .judgments
                            showAllInTab = false
                        }
                    )
                }
            }
        } else {
            ledgerCard
        }
        PersonalReviewView(review: { compose(.review($0)) }, includeArchive: false)
    }

    private var ledgerCard: some View {
        let all = entries
        let pending = Set(history.pendingQuestions.map(\.id))
        let open = all.filter { pending.contains($0.id) }
        let reviewed = all.filter { entry in
            if case .judgment(let stance) = entry { return history.review(for: stance) != nil }
            return false
        }
        let shown = selectedTab == .judgments ? all : (selectedTab == .questions ? open : reviewed)
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(t("我的思考", "My thoughts")).font(.headline).fixedSize()
                    Spacer()
                    ledgerTabs(all.count, open.count, reviewed.count).fixedSize()
                }
                VStack(alignment: .leading) {
                    Text(t("我的思考", "My thoughts")).font(.headline)
                    ledgerTabs(all.count, open.count, reviewed.count)
                }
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

            if shown.isEmpty {
                Text(selectedFocus != nil ? t("这个主题下暂无匹配记录", "No matches for this topic") :
                     selectedTab == .questions ? t("没有待思考的问题", "No open questions") :
                     selectedTab == .reviewed ? t("复盘后，原判断和结论会一起出现在这里。", "Reviewed judgments will appear here.") :
                     t("写下一个问题或想法，以后可以在这里接着想。", "Write a thought to return to it here."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary).padding(.vertical, 16)
            } else {
                ForEach(Array(shown.prefix(showAllInTab ? shown.count : 6))) { entry in
                    Divider().opacity(0.55)
                    switch entry {
                    case .question(let thread): questionRow(thread)
                    case .judgment(let stance): judgmentRow(stance)
                    }
                }
                if shown.count > 6 { expandToggleButton(totalCount: shown.count) }
            }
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

    private func ledgerTabs(_ total: Int, _ pending: Int, _ reviewed: Int) -> some View {
        HStack(spacing: 3) {
            tabPill(.judgments, title: t("全部", "All"), count: total)
            tabPill(.questions, title: t("待思考", "Open"), count: pending)
            tabPill(.reviewed, title: t("已复盘", "Reviewed"), count: reviewed)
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
                    if thread.isActiveOpen() {
                        statusBadge(t("待思考", "Open"), highlighted: true)
                    } else if thread.parkedUntil == Date.distantFuture {
                    statusBadge(t("已停止推荐", "Hidden"), highlighted: false)
                } else if thread.state == .parked, let until = thread.parkedUntil {
                        statusBadge(until.formatted(.dateTime.month().day()) + t(" 再看", " revisit"), highlighted: false)
                    } else {
                        statusBadge(thread.state.title, highlighted: false)
                    }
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
            }
            HStack(spacing: 8) {
                if thread.isActiveOpen() {
                    ThinkingThreadActions(thread: thread, steps: steps, compose: compose)
                } else {
                    Button(t("重新关注", "Reopen")) { model.reopenCognitiveThread(thread.id) }
                        .buttonStyle(.bordered)
                }
                Spacer()
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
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
                            if stance.isDeferred() {
                            statusBadge(stance.deferredUntil == Date.distantFuture ? t("已停止推荐", "Hidden") : t("稍后再看", "Later"), highlighted: false)
                        } else if badgeHighlighted { statusBadge(badgeText, highlighted: true) }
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
                    if stance.isDeferred() {
                        Button(t("恢复推荐", "Resume")) { model.deferThinkingJudgment(stance, days: 0) }
                            .buttonStyle(.borderless)
                    }
                    Button(t("写下复盘", "Write a review")) { compose(.review(stance)) }
                        .buttonStyle(.bordered)
                }
                if review == nil {
                    Button(t("与 AI 讨论", "Discuss with AI")) { model.discussJudgment(stance, later: later) }
                        .buttonStyle(.bordered)
                }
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
