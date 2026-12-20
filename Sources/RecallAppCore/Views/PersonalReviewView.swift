import SwiftUI
import RecallKit

/// The report and thinking journal share a local projection, never persisted as a second profile.
struct PersonalReviewView: View {
    @EnvironmentObject private var model: RecallAppModel
    var report: WeeklyReport? = nil
    var review: ((StanceSnapshot) -> Void)? = nil
    var includeArchive: Bool = true
    @State private var lens: PersonalReviewLens?
    @State private var renderedTargetID: String?
    private var targetID: String { report?.id.uuidString ?? "journal" }
    private var key: String {
        "\(model.todayInputsRevision)|\(model.state.cognition.revision)|\(targetID)|\(RecallLocalization.isEnglish)"
    }

    var body: some View {
        if model.state.cognition.settings.isRunningAllowed {
            Group {
                if let lens, renderedTargetID == targetID {
                    let showsArchive = report == nil && includeArchive
                    let hasContent = showsArchive || !lens.insights.isEmpty || !lens.hidden.isEmpty
                    if hasContent {
                        content(lens, showsArchive: showsArchive)
                    }
                }
            }
            .task(id: key) {
                let snapshot = model.state, target = report, token = key, targetToken = targetID
                let result = await Task.detached(priority: .utility) {
                    PersonalReviewLens(in: snapshot, report: target)
                }.value
                guard !Task.isCancelled, token == key else { return }
                lens = result
                renderedTargetID = targetToken
            }
        }
    }

    @ViewBuilder
    private func content(_ lens: PersonalReviewLens, showsArchive: Bool) -> some View {
        let stack = VStack(alignment: .leading, spacing: 12) {
            if showsArchive {
                archive(lens)
            }
            if !lens.insights.isEmpty {
                Label(
                    RecallLocalization.both("Recall 的观察 · 待核对", "Recall observations · For review"),
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RecallPalette.text)

                ForEach(lens.insights) { insight in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(insight.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RecallPalette.text)
                        Text(insight.body)
                            .font(.callout)
                            .foregroundStyle(RecallPalette.secondary)
                            .textSelection(.enabled)
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                evidence(insight.evidence)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .padding(.leading, 12)
                        } label: {
                            Text(RecallLocalization.both("查看依据", "View evidence"))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        HStack(spacing: 8) {
                            ForEach(ReviewInsightVote.allCases, id: \.rawValue) { choice in
                                Button {
                                    model.rateReviewInsight(insight, vote: insight.vote == choice ? nil : choice)
                                } label: {
                                    if insight.vote == choice {
                                        Label(choice.title, systemImage: "checkmark")
                                    } else {
                                        Text(choice.title)
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            Spacer()
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !lens.hidden.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(lens.hidden) { item in
                            HStack {
                                Text(item.title)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                                Spacer()
                                Button(RecallLocalization.both("恢复", "Restore")) {
                                    model.rateReviewInsight(item, vote: nil)
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .padding(.leading, 12)
                } label: {
                    Text(RecallLocalization.both("已隐藏的观察", "Hidden observations"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if report == nil {
            stack.recallSurface(padding: 16)
        } else {
            stack
        }
    }

    private func archive(_ lens: PersonalReviewLens) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if !lens.practices.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(lens.practices) { entry in
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: 6) {
                                        evidence(entry.actions)
                                        if !entry.counterexamples.isEmpty {
                                            Text(RecallLocalization.both("相反线索", "Contrary evidence"))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(RecallPalette.secondary)
                                            evidence(entry.counterexamples)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 4)
                                    .padding(.leading, 12)
                                } label: {
                                    Text(entry.subject)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(RecallPalette.text)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                        .padding(.leading, 12)
                    } label: {
                        Text(RecallLocalization.both("长期行为记录", "Practice history"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RecallPalette.text)
                    }
                }
                if lens.profile.isEmpty && lens.practices.isEmpty {
                    Text(RecallLocalization.both("有明确的个人判断或原则后，会在这里按主题回看变化和实践。",
                                                 "Your own views and principles will appear here with later practice."))
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                }
                ForEach(lens.profile) { entry in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(entry.history) { view in
                                let statementText = ThinkingEvidence.display(view.statement)
                                let statementKey = DailyKnowledgeEngine.topicKey(statementText)
                                let distinct = view.evidence.filter {
                                    DailyKnowledgeEngine.topicKey(ThinkingEvidence.display($0.quote)) != statementKey
                                }
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(view.day.date.formatted(date: .abbreviated, time: .omitted) + " · " + view.kind.title)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(RecallPalette.secondary)
                                    Text(statementText)
                                        .font(.callout)
                                        .foregroundStyle(RecallPalette.text)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if !distinct.isEmpty {
                                        evidence(distinct)
                                    } else if let first = view.evidence.first {
                                        Button {
                                            model.openEvidenceRecord(id: first.captureID)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(RecallLocalization.both("查看原文", "View source"))
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 9, weight: .semibold))
                                            }
                                            .font(.caption)
                                            .foregroundStyle(RecallPalette.accent)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            if !entry.actions.isEmpty {
                                Text(RecallLocalization.both("相关实践", "Related practice"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RecallPalette.secondary)
                                evidence(entry.actions)
                            }
                            if !entry.counterexamples.isEmpty {
                                Text(RecallLocalization.both("相反线索", "Contrary evidence"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(RecallPalette.secondary)
                                evidence(entry.counterexamples)
                            }
                            if let view = entry.history.last, let review, view.kind != .principle, view.reviewSourceID == nil {
                                HStack {
                                    Button(RecallLocalization.both("记下复盘", "Add a retrospective")) {
                                        review(view)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    Spacer()
                                }
                                .padding(.top, 2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                        .padding(.leading, 14)
                    } label: {
                        HStack(spacing: 8) {
                            Label(entry.subject, systemImage: entry.isValue ? "bookmark" : "lightbulb")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(RecallPalette.text)
                            if entry.isValue {
                                Text(RecallLocalization.both("原则", "Principle"))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(RecallPalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(RecallPalette.selected, in: Capsule())
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .padding(.leading, 12)
        } label: {
            Text(RecallLocalization.both("认知、行为与价值观档案", "Views, practice and values"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
        }
    }

    private func evidence(_ items: [MemoryEvidence]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, ev in
            Button {
                model.openEvidenceRecord(id: ev.captureID)
            } label: {
                Text((ev.eventAt ?? ev.recordedAt).formatted(date: .abbreviated, time: .omitted) + " · " + ThinkingEvidence.display(ev.quote))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(RecallPalette.accent)
        }
    }
}
