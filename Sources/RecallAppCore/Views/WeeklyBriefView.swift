import SwiftUI
import RecallKit

/// Keep the original review row (sources, reminders, correction sheet) at the detail level.
struct WeeklyBriefView<Detail: View>: View {
    @EnvironmentObject private var model: RecallAppModel
    let report: WeeklyReport
    let detail: (ReviewDigestRow) -> Detail
    @State private var brief: WeeklyBrief?
    @State private var displayedReportID: UUID?
    @State private var thought: ThinkingSheetContext?
    @State private var expanded = Set<String>()
    @State private var saving = false

    init(report: WeeklyReport, @ViewBuilder detail: @escaping (ReviewDigestRow) -> Detail) {
        self.report = report
        self.detail = detail
    }

    private var key: String {
        "\(report.id)|\(model.todayInputsRevision)|\(model.state.cognition.revision)|\(RecallLocalization.isEnglish)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let brief, displayedReportID == report.id {
                let visibleLines = model.state.cognition.settings.isRunningAllowed
                    ? brief.lines
                    : brief.lines.filter { $0.insight == nil }
                if visibleLines.isEmpty {
                    Text(RecallLocalization.both("本期没有需要放到摘要里的内容，可展开下方记录查看。",
                                                  "Nothing to highlight. Expand the records below."))
                        .foregroundStyle(RecallPalette.secondary)
                }
                ForEach(visibleLines) { line in
                    section(line)
                }
                Divider()
                DisclosureGroup(isExpanded: binding("all")) {
                    ForEach(brief.groups) { group in
                        DisclosureGroup(isExpanded: binding("group:" + group.id)) {
                            if expanded.contains("group:" + group.id) {
                                ForEach(group.rows) { row in detailWithRating(row) }
                            }
                        } label: {
                            Text(group.title).font(.callout.weight(.medium))
                            Text("· \(group.rows.count)").font(.caption).foregroundStyle(RecallPalette.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                } label: {
                    Label(RecallLocalization.both("全部主题与记录", "All topics and records"), systemImage: "list.bullet")
                        .font(.headline)
                }
                if let votes = report.weeklyRatings, !votes.isEmpty {
                    DisclosureGroup(RecallLocalization.both("我的反馈 · \(votes.count)", "My feedback · \(votes.count)")) {
                        ForEach(report.items.filter { votes[$0.id] != nil }) { item in
                            HStack {
                                Text(item.title).lineLimit(2)
                                Spacer()
                                Text(votes[item.id]?.title ?? "")
                                Button(RecallLocalization.both("撤销", "Undo")) { rate(item, nil) }.disabled(saving)
                            }.padding(.vertical, 3)
                        }
                    }.font(.callout)
                }
                if model.state.cognition.settings.isRunningAllowed &&
                    (report.template.includesCognition || model.state.cognition.settings.includeInPeriodReview) {
                    DisclosureGroup(RecallLocalization.both("更多观察与反馈", "More observations and feedback"),
                                    isExpanded: binding("more")) {
                        if expanded.contains("more") { PeriodCognitionSectionView(report: report) }
                    }
                } else if model.state.cognition.settings.isRunningAllowed {
                    Button(RecallLocalization.both("在周期回顾中加入认知变化与跨周实践", "Include reflection and practice in period reviews")) {
                        var settings = model.state.cognition.settings
                        settings.includeInPeriodReview = true
                        model.updateCognitionSettings(settings)
                    }.buttonStyle(.borderless).font(.callout)
                }
            } else {
                ProgressView(RecallLocalization.both("整理本周重点…", "Preparing highlights…")).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: key) {
            let snapshot = model.state, target = report, token = key
            let value = await Task.detached(priority: .userInitiated) {
                WeeklyBrief(report: target, in: snapshot)
            }.value
            guard !Task.isCancelled, key == token else { return }
            brief = value
            displayedReportID = target.id
        }
        .sheet(item: $thought) { context in
            ThoughtComposerSheet(context: context).environmentObject(model)
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { value in
            if value { expanded.insert(id) } else { expanded.remove(id) }
        })
    }

    private func section(_ line: WeeklyBrief.Line) -> some View {
        let emphasized = line.kind == .question || line.kind == .thought
        return VStack(alignment: .leading, spacing: 8) {
            Text(line.heading)
                .font(RecallTypography.title)
                .foregroundStyle(emphasized ? RecallPalette.accent : RecallPalette.text)
                .accessibilityAddTraits(.isHeader)
            Text(line.text).font(RecallTypography.body).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let goal = line.goal {
                Label(RecallLocalization.both("关联目标 · ", "Related goal · ") + goal, systemImage: "target")
                    .font(RecallTypography.annotation).foregroundStyle(RecallPalette.secondary)
            }
            if !line.rows.isEmpty {
                DisclosureGroup(RecallLocalization.both("详情与依据 · \(line.rows.count) 项", "Details and evidence · \(line.rows.count)"),
                                isExpanded: binding(line.id)) {
                    if expanded.contains(line.id) {
                        ForEach(line.rows) { row in detailWithRating(row) }
                    }
                }.font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            if let insight = line.insight {
                DisclosureGroup(RecallLocalization.both("查看依据与反馈", "Evidence & feedback")) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(insight.evidence.enumerated()), id: \.offset) { _, ev in
                            Button {
                                model.openEvidenceRecord(id: ev.captureID)
                            } label: {
                                Text((ev.eventAt ?? ev.recordedAt).formatted(date: .abbreviated, time: .omitted)
                                    + " · " + ThinkingEvidence.display(ev.quote))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).padding(.vertical, 2)
                        }
                        HStack(spacing: 8) {
                            insightVoteChip(insight, vote: .accurate)
                            insightVoteChip(insight, vote: .inaccurate)
                            Menu {
                                Button((insight.vote == .plausible ? "✓ " : "") + ReviewInsightVote.plausible.title) {
                                    model.rateReviewInsight(insight, vote: insight.vote == .plausible ? nil : .plausible)
                                }
                                Button((insight.vote == .observe ? "✓ " : "") + ReviewInsightVote.observe.title) {
                                    model.rateReviewInsight(insight, vote: insight.vote == .observe ? nil : .observe)
                                }
                            } label: {
                                Text(insight.vote == .plausible || insight.vote == .observe
                                     ? "✓ \(insight.vote?.title ?? "")"
                                     : RecallLocalization.both("更多", "More"))
                                    .font(.caption)
                                    .foregroundStyle(insight.vote == .plausible || insight.vote == .observe ? RecallPalette.accent : RecallPalette.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                    .padding(.top, 4)
                    .padding(.leading, 8)
                }.font(.callout)
            }
            if line.kind == .question {
                HStack {
                    Button(RecallLocalization.both("接着聊", "Discuss")) {
                        model.openAskWithPrompt(line.text)
                    }
                    if model.state.cognition.settings.isRunningAllowed {
                        Button(RecallLocalization.both("记入思考", "Save to Thinking")) {
                            thought = ThinkingSheetContext(action: .newThought, initialText: line.text)
                        }
                    }
                }.controlSize(.small)
            }
        }
        .padding(emphasized ? 14 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(emphasized ? RecallPalette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private func insightVoteChip(_ insight: ReviewInsight, vote: ReviewInsightVote) -> some View {
        let selected = insight.vote == vote
        return Button {
            model.rateReviewInsight(insight, vote: selected ? nil : vote)
        } label: {
            Text((selected ? "✓ " : "") + vote.title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(selected ? RecallPalette.selected : RecallPalette.background, in: Capsule())
                .overlay(Capsule().stroke(selected ? RecallPalette.accent.opacity(0.45) : RecallPalette.border.opacity(0.75), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func detailWithRating(_ row: ReviewDigestRow) -> some View {
        let current = report.weeklyRatings?[row.id]
        return VStack(alignment: .leading, spacing: 6) {
            detail(row).foregroundStyle(RecallPalette.text)
            HStack(spacing: 8) {
                Text(RecallLocalization.both("摘要评价：", "Highlight:"))
                    .font(.caption2)
                    .foregroundStyle(RecallPalette.secondary.opacity(0.85))
                ForEach(WeeklyRating.allCases, id: \.rawValue) { vote in
                    let selected = current == vote
                    Button {
                        rate(row.item, selected ? nil : vote)
                    } label: {
                        Text((selected ? "✓ " : "") + vote.title)
                            .font(.caption2.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? RecallPalette.accent : RecallPalette.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(selected ? RecallPalette.selected : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(selected ? RecallPalette.accent.opacity(0.45) : RecallPalette.border.opacity(0.55), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .disabled(saving)
            .help(RecallLocalization.both("重要性会影响以后同主题的排序。判断错误仅移出摘要，原始记录保留。",
                                          "Importance affects future ranking. Incorrect hides this item from highlights only."))
        }
        .padding(.vertical, 10)
    }

    private func rate(_ item: ReviewItem, _ rating: WeeklyRating?) {
        guard !saving else { return }
        saving = true
        Task {
            await model.rateWeeklyItem(report, item: item, rating: rating)
            saving = false
        }
    }
}
