import SwiftUI
import RecallKit

/// The report and thinking journal share a local projection, never persisted as a second profile.
struct PersonalReviewView: View {
    @EnvironmentObject private var model: RecallAppModel
    var report: WeeklyReport? = nil
    var review: ((StanceSnapshot) -> Void)? = nil
    @State private var lens: PersonalReviewLens?
    @State private var renderedTargetID: String?
    private var targetID: String { report?.id.uuidString ?? "journal" }
    private var key: String {
        "\(model.todayInputsRevision)|\(model.state.cognition.revision)|\(targetID)|\(RecallLocalization.isEnglish)"
    }

    var body: some View {
        if model.state.cognition.settings.isRunningAllowed {
            VStack(alignment: .leading, spacing: 12) {
                if let lens, renderedTargetID == targetID {
                    if report == nil { archive(lens) }
                    if !lens.insights.isEmpty {
                        Label(RecallLocalization.both("Recall 的观察 · 待核对", "Recall observations · For review"),
                              systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                        ForEach(lens.insights) { insight in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(insight.title).font(.subheadline.weight(.semibold))
                                Text(insight.body).font(.callout).textSelection(.enabled)
                                DisclosureGroup(RecallLocalization.both("查看依据", "View evidence")) {
                                    evidence(insight.evidence)
                                }.font(.caption)
                                HStack {
                                    ForEach(ReviewInsightVote.allCases, id: \.rawValue) { choice in
                                        Button {
                                            model.rateReviewInsight(insight, vote: insight.vote == choice ? nil : choice)
                                        } label: {
                                            if insight.vote == choice { Label(choice.title, systemImage: "checkmark") }
                                            else { Text(choice.title) }
                                        }
                                    }
                                }.controlSize(.small)
                            }
                        }
                    }
                    if !lens.hidden.isEmpty {
                        DisclosureGroup(RecallLocalization.both("已隐藏的观察", "Hidden observations")) {
                            ForEach(lens.hidden) { item in
                                HStack {
                                    Text(item.title)
                                    Button(RecallLocalization.both("恢复", "Restore")) { model.rateReviewInsight(item, vote: nil) }
                                }
                            }
                        }.font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private func archive(_ lens: PersonalReviewLens) -> some View {
        DisclosureGroup(RecallLocalization.both("认知、行为与价值观档案", "Views, practice and values")) {
            if !lens.practices.isEmpty {
                DisclosureGroup(RecallLocalization.both("长期行为记录", "Practice history")) {
                    ForEach(lens.practices) { entry in
                        DisclosureGroup(entry.subject) {
                            evidence(entry.actions)
                            if !entry.counterexamples.isEmpty {
                                Text(RecallLocalization.both("相反线索", "Contrary evidence")).font(.subheadline.bold())
                                evidence(entry.counterexamples)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
            if lens.profile.isEmpty && lens.practices.isEmpty {
                Text(RecallLocalization.both("有明确的个人判断或原则后，会在这里按主题回看变化和实践。",
                                             "Your own views and principles will appear here with later practice."))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
            }
            ForEach(lens.profile) { entry in
                DisclosureGroup {
                    ForEach(entry.history) { view in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(view.day.date.formatted(date: .abbreviated, time: .omitted) + " · " + view.kind.title)
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                            Text(ThinkingEvidence.display(view.statement)).font(.body)
                            evidence(view.evidence)
                        }
                    }
                    if !entry.actions.isEmpty {
                        Text(RecallLocalization.both("相关实践", "Related practice")).font(.subheadline.bold())
                        evidence(entry.actions)
                    }
                    if !entry.counterexamples.isEmpty {
                        Text(RecallLocalization.both("相反线索", "Contrary evidence")).font(.subheadline.bold())
                        evidence(entry.counterexamples)
                    }
                    if let view = entry.history.last, let review, view.kind != .principle, view.reviewSourceID == nil {
                        Button(RecallLocalization.both("记下复盘", "Add a retrospective")) { review(view) }
                    }
                } label: {
                    Label(entry.subject, systemImage: entry.isValue ? "heart" : "lightbulb")
                        .font(.subheadline.weight(.medium))
                    if entry.isValue { Text(RecallLocalization.both("价值取向与原则", "Values and principles")).font(.caption) }
                }.padding(.vertical, 4)
            }
        }.font(.headline)
    }

    private func evidence(_ items: [MemoryEvidence]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, ev in
            Button {
                model.openEvidenceRecord(id: ev.captureID)
            } label: {
                Text((ev.eventAt ?? ev.recordedAt).formatted(date: .abbreviated, time: .omitted) + " · " + ThinkingEvidence.display(ev.quote))
                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).font(.caption).foregroundStyle(RecallPalette.accent)
        }
    }
}
