import SwiftUI
import RecallKit

private func t(_ chinese: String, _ english: String) -> String {
    RecallLocalization.both(chinese, english)
}

struct ThinkingJournal: View {
    @EnvironmentObject private var model: RecallAppModel
    let compose: (ThinkingSheetContext.ActionType) -> Void
    @State private var expandedQuestions: Set<UUID> = []
    @State private var expandedJudgments: Set<UUID> = []
    @State private var showAllQuestions = false
    @State private var showAllJudgments = false
    @State private var reviewedOnly = false

    var body: some View {
        let history = ThinkingHistory(in: model.state)
        RollingFocusShiftCard(history: history)
        questions(history)
        decisions(history)
    }

    private func questions(_ history: ThinkingHistory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(t("我一直在思考的问题", "Questions I keep coming back to"), systemImage: "bubble.left.and.bubble.right")
                .font(.headline)
            if history.questions.isEmpty {
                Text(t("记下一件还没想明白的事。以后再提到它时，可以接着上次的思路往下想。", "Save an open question and pick it up as new evidence appears."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            ForEach(history.questions.prefix(showAllQuestions ? history.questions.count : 4)) { thread in
                Divider()
                DisclosureGroup(isExpanded: expansion(thread.id, in: $expandedQuestions)) {
                    if expandedQuestions.contains(thread.id) {
                        questionDetail(thread, history: history)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(thread.question).font(.body.weight(.medium))
                        let count = thread.mentionDays.count
                        let date = (thread.lastMentionDate ?? thread.updatedAt).formatted(date: .abbreviated, time: .omitted)
                        Text(thread.resolution ?? t("最近提及 \\(date) · 共 \\(count) 天 · \\(thread.state.title)",
                                                   "Last mentioned \\(date) · \\(count) days · \\(thread.state.title)"))
                            .lineLimit(2).font(.caption).foregroundStyle(RecallPalette.secondary)
                    }
                }
            }
            if history.questions.count > 4 {
                Button(showAllQuestions ? t("收起", "Show less") : t("查看全部问题", "All questions")) {
                    showAllQuestions.toggle()
                }.buttonStyle(.borderless)
            }
        }.recallSurface(padding: 18)
    }

    private func questionDetail(_ thread: CognitiveThread, history: ThinkingHistory) -> some View {
        let related = history.related(to: thread)
        let ordered = thread.evidence.sorted { ($0.eventAt ?? $0.recordedAt) < ($1.eventAt ?? $1.recordedAt) }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(ordered.enumerated()), id: \.offset) { _, evidence in
                source(evidence)
            }
            if !related.isEmpty {
                Text(t("同一主题下的判断", "Views on the same topic")).font(.caption.weight(.medium))
                ForEach(related.suffix(4)) { stance in
                    if let ev = stance.evidence.first { source(ev, text: stance.statement) }
                }
            }
            if let conclusion = thread.resolution {
                Text(conclusion).foregroundStyle(RecallPalette.accent)
            } else {
                Text(t("还差哪条证据，就可以做决定？", "Which missing piece would make the decision possible?"))
                    .font(.callout)
            }
            HStack {
                Button(t("接着聊", "Continue in Ask")) {
                    let context = (ordered.suffix(3).map(\.quote) + related.suffix(2).map(\.statement)).joined(separator: "\\n")
                    model.openAskWithPrompt(t("请回顾这个问题的变化，区分已有结论和待验证的猜想，提出下一步。", "Trace this question, separate conclusions from hypotheses and suggest a next step.")
                        + "\\n" + thread.question + "\\n" + context + "\\n" + (thread.resolution ?? ""))
                }
                if thread.isActiveOpen() {
                    Button(t("记下结论", "Record conclusion")) { compose(.answerThread(thread)) }
                    Button(t("放一放", "Park")) { model.parkCognitiveThread(thread.id) }
                } else if thread.state == .parked {
                    Button(t("恢复关注", "Resume")) { model.reopenCognitiveThread(thread.id) }
                }
            }.controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    private func decisions(_ history: ThinkingHistory) -> some View {
        let items = history.judgments.filter { !reviewedOnly || history.review(for: $0) != nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(t("过去的判断，后来怎么样了", "How past judgments turned out"), systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Toggle(t("只看已复盘", "Reviewed only"), isOn: $reviewedOnly).controlSize(.small)
            }
            if items.isEmpty {
                Text(reviewedOnly ? t("还没有记下复盘。", "No reviews recorded yet.") :
                    t("从明天起，可以在这里把今天记下的判断和后来的进展放在一起看。", "Revisit today's judgments here from tomorrow and compare them with later records."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            ForEach(items.prefix(showAllJudgments ? items.count : 4)) { stance in
                Divider()
                DisclosureGroup(isExpanded: expansion(stance.id, in: $expandedJudgments)) {
                    if expandedJudgments.contains(stance.id) {
                        decisionDetail(stance, history: history)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(stance.day.date.formatted(date: .abbreviated, time: .omitted))
                            Text(stance.kind.title)
                            if history.review(for: stance) != nil {
                                Text(t("已复盘", "Reviewed")).foregroundStyle(RecallPalette.accent)
                            } else if stance.supersededBy != nil {
                                Text(t("后来有变化", "Changed later")).foregroundStyle(RecallPalette.accent)
                            }
                        }.font(.caption).foregroundStyle(RecallPalette.secondary)
                        Text(stance.statement).lineLimit(2).font(.body.weight(.medium))
                    }
                }
            }
            if items.count > 4 {
                Button(showAllJudgments ? t("收起", "Show less") : t("查看全部判断", "All judgments")) {
                    showAllJudgments.toggle()
                }.buttonStyle(.borderless)
            }
        }.recallSurface(padding: 18)
    }

    private func decisionDetail(_ stance: StanceSnapshot, history: ThinkingHistory) -> some View {
        let later = history.followUps(for: stance)
        let review = history.review(for: stance)
        return VStack(alignment: .leading, spacing: 10) {
            Text(t("当时的依据", "Original evidence")).font(.caption.weight(.medium))
            ForEach(Array(stance.evidence.enumerated()), id: \.offset) { _, ev in source(ev) }
            if let reason = stance.changeReason, let id = stance.changeReasonSourceID {
                Button { model.openEvidenceRecord(id: id) } label: {
                    Text(t("改变原因 · ", "Why it changed · ") + reason).foregroundStyle(RecallPalette.accent)
                }.buttonStyle(.plain)
            }
            if later.isEmpty {
                Text(t("还没有找到可以对照的后续记录。", "No later records to compare yet."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            } else {
                Text(t("同一主题的后续线索 · 结果待你判断", "Later records on this topic · assess the outcome"))
                    .font(.caption.weight(.medium))
                ForEach(later.suffix(4), id: \.captureID) { ev in source(ev) }
            }
            if let review {
                Button { model.openEvidenceRecord(id: review.id) } label: {
                    Text(t("我的复盘 · ", "My review · ") + (review.manualMatter?.detail ?? review.ocrText))
                        .multilineTextAlignment(.leading).foregroundStyle(RecallPalette.accent)
                }.buttonStyle(.plain)
            } else {
                Text(t("实际结果和预期差在哪里？下次遇到类似的事，你会保留哪条经验？", "What differed from expectations, and what would you carry forward?"))
                    .font(.callout)
            }
            HStack {
                if review == nil {
                    Button(t("记下复盘", "Record review")) { compose(.review(stance)) }
                        .buttonStyle(.borderedProminent)
                }
                Button(t("找找反例", "Look for counterexamples")) {
                    let context = ([stance.statement] + later.suffix(3).map(\.quote)).joined(separator: "\\n")
                    model.openAskWithPrompt(t("对照当初判断和后续记录，找出支持证据、反例和缺失信息。证据不足时保留判断。", "Compare the judgment and later notes. Identify support, counterexamples and gaps without assuming a verdict.")
                        + "\\n" + context, topicID: stance.topicID.map { "topic:\\($0.uuidString)" })
                }
            }.controlSize(.small)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    private func source(_ evidence: MemoryEvidence, text: String? = nil) -> some View {
        Button { model.openEvidenceRecord(id: evidence.captureID) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text((evidence.eventAt ?? evidence.recordedAt).formatted(date: .abbreviated, time: .omitted))
                    .font(.caption.monospacedDigit()).foregroundStyle(RecallPalette.secondary)
                Text(text ?? evidence.quote).font(.callout).multilineTextAlignment(.leading)
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(RecallPalette.accent)
            }
        }.buttonStyle(.plain)
    }

    private func expansion(_ id: UUID, in ids: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { ids.wrappedValue.contains(id) }, set: { expanded in
            if expanded { _ = ids.wrappedValue.insert(id) } else { _ = ids.wrappedValue.remove(id) }
        })
    }
}

struct PrincipleSuggestions: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var editor: ThinkingSheetContext?

    var body: some View {
        let items = ThinkingDigest.selection(in: model.state, principles: true)
        if !items.isEmpty {
            DisclosureGroup(t("可能适合长期保留的做法", "Practices you may want to keep")) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("只在确认后保存。单次任务的要求可以直接忽略。", "Saved only after confirmation. Skip one-off requests."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                    ForEach(items) { signal in
                        let statement = signal.suggestedPrinciple ?? signal.evidence.first?.quote ?? ""
                        Divider()
                        Text(statement).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(t("核对并保存", "Review and save")) {
                                editor = ThinkingSheetContext(action: .promotePrinciple(signal), initialText: statement)
                            }
                            Button(t("忽略", "Skip")) { model.markCognitiveSignalMovedOn(signal) }
                            Spacer()
                            Menu(t("查看依据", "Sources")) {
                                ForEach(Array(signal.evidence.enumerated()), id: \.offset) { _, ev in
                                    Button(String(ev.quote.prefix(45))) { model.openEvidenceRecord(id: ev.captureID) }
                                }
                            }.fixedSize()
                        }.controlSize(.small)
                    }
                }.padding(.top, 8)
            }
            .recallSurface(padding: 16)
            .sheet(item: $editor) { context in
                ThoughtComposerSheet(context: context).environmentObject(model)
            }
        }
    }
}
