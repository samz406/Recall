import SwiftUI
import RecallKit

struct PersonaSummaryView: View {
    let state: RecallState
    var portrait: AboutMePortrait? = nil
    let processing: Bool
    let onEvidence: () -> Void
    let onKeep: (PersonaDimension) -> Void
    var onKeepPattern: ((ContextualPersonaPattern) -> Void)? = nil
    let onDismiss: (PersonaDimension) -> Void
    var onRejectObservations: ((Set<UUID>) -> Void)? = nil
    let onRetry: () -> Void
    var onAskPrompt: ((String, String?) -> Void)? = nil
    var onOpenTopic: ((String) -> Void)? = nil

    private var computedPortrait: AboutMePortrait {
        portrait ?? AboutMePortraitEngine.build(in: state)
    }
    private var traits: [PersonaTraitState] { state.confirmedPersonaTraits }
    private var mixed: [PersonaTraitState] { state.mixedPersonaTraits }
    private var failures: Int { state.personaRefreshJobs.filter { $0.status == .failed }.count }
    private var observedDays: Int { Set(state.personaTraitObservations.map(\.day)).count }
    private var unkeptPatterns: [ContextualPersonaPattern] {
        let claimed = Set(computedPortrait.candidates.flatMap(\.observationIDs))
        return computedPortrait.contextualPatterns.filter { pattern in
            !pattern.isKeptExplicitly && Set(pattern.observationIDs).isDisjoint(with: claimed)
        }
    }
    private var playbooks: [AboutMePlaybook] {
        computedPortrait.playbooks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecallLocalization.both("场景化习惯与沉淀经验", "Contextual habits & playbooks"))
                        .font(.headline)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(RecallLocalization.both("查看依据", "View evidence"), action: onEvidence)
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(RecallPalette.accent)
                    .fixedSize()
                    .accessibilityIdentifier("persona-evidence")
            }
            .padding(16)

            ForEach(Array(unkeptPatterns.prefix(4))) { pattern in
                patternRow(pattern).padding(.horizontal, 16).padding(.vertical, 12)
            }

            if !computedPortrait.contextualPatterns.isEmpty && computedPortrait.contextualPatterns.allSatisfy(\.isKeptExplicitly) && playbooks.isEmpty {
                Divider().padding(.horizontal, 16)
                Text(RecallLocalization.both(
                    "近期观察到的习惯都已收入上方「已记住」，目前没有新的待确认习惯。",
                    "All observed habits are already saved in “Remembered” above."
                ))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            }

            if !playbooks.isEmpty {
                Divider().padding(.horizontal, 16)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "lightbulb.max")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                        Text(RecallLocalization.both("已验证有效的破局与推进经验", "Verified problem-solving playbooks"))
                            .font(.subheadline.weight(.semibold))
                    }
                    ForEach(playbooks) { playbook in
                        playbookCard(playbook)
                    }
                }
                .padding(16)
            }

            if failures > 0 {
                Divider().padding(.horizontal, 16)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(RecallLocalization.both(
                        "有 \(failures) 天的后台习惯提取未完成，不影响已有画像与经验展示。",
                        "Background extraction incomplete for \(failures)d; existing insights are unaffected."
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(RecallLocalization.both("重试", "Retry"), action: onRetry)
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            if !traits.isEmpty {
                Divider().padding(.horizontal, 16)
                Text(RecallLocalization.both(
                    "稳定满 3 天的习惯会温和辅助「问一问」的组织方式；你明确保存的原则与当次要求始终优先。",
                    "Habits seen across 3+ days gently adapt Ask responses; your explicit rules and current prompt always come first."
                ))
                .font(.caption2)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .recallSurface(padding: 0)
    }

    private func patternRow(_ pattern: ContextualPersonaPattern) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(RecallLocalization.text(pattern.habitTitle))
                    .font(.system(size: 15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)

                if let guidance = pattern.responseGuidance {
                    Text(RecallLocalization.both("记住后，回答时会：\(guidance)", "Once remembered, answers will: \(guidance)"))
                        .font(.subheadline)
                        .foregroundStyle(RecallPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    if let scene = pattern.scene, !scene.isEmpty {
                        Text(RecallLocalization.text(scene))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 5))
                    }
                    Text(RecallLocalization.both(
                        "近 30 天 \(pattern.observationDays) 天体现",
                        "Seen on \(pattern.observationDays)d in last 30d"
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)

                    if pattern.isConfirmed {
                        Text(RecallLocalization.both("· 已稳定生效", "· Active"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RecallPalette.accent)
                    } else {
                        Text(RecallLocalization.both("· 场景观察", "· Emerging"))
                            .font(.caption2)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button(RecallLocalization.both("记住", "Remember")) {
                    if let onKeepPattern {
                        onKeepPattern(pattern)
                    } else if pattern.isConfirmed {
                        onKeep(pattern.dimension)
                    }
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(RecallPalette.accent)
                .help(RecallLocalization.both("保存为你的长期明确偏好，可在上方随时修改或停用。", "Save as an explicit preference."))

                Button(RecallLocalization.both("不准确", "Not right")) {
                    if pattern.isConfirmed || onRejectObservations == nil {
                        onDismiss(pattern.dimension)
                    } else {
                        onRejectObservations?(Set(pattern.observationIDs))
                    }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .help(RecallLocalization.both("撤回这条观察或停止判断该维度。", "Retract this observation or stop inferring this dimension."))
            }
            .fixedSize()
        }
    }

    private func playbookCard(_ playbook: AboutMePlaybook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(playbook.title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                HStack(spacing: 12) {
                    if let topicID = playbook.topicID, let onOpenTopic {
                        Button(RecallLocalization.both("查看主题", "Open topic")) {
                            onOpenTopic(topicID)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                    if let onAskPrompt {
                        Button(RecallLocalization.both("在问一问中复用 →", "Reuse in Ask →")) {
                            onAskPrompt(playbook.suggestedQuestion, playbook.topicID)
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    }
                }
            }
            Text(playbook.summary)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 9))
    }

    private var status: String {
        if !state.personaProfileSettings.enabled {
            return playbooks.isEmpty
                ? RecallLocalization.both("后台习惯观察已停止；已有闭环事项经验仍会自动保留。", "Automatic habit analysis is stopped; verified playbooks remain available.")
                : RecallLocalization.both("后台习惯观察已停止；下方展示从已闭环事项提炼的实战经验。", "Habit analysis is stopped; showing verified playbooks from completed matters.")
        }
        if !state.privacy.cloudUseEnabled || !state.llmConfiguration.hasCredential {
            return RecallLocalization.both("连接模型并开启脱敏文本处理后可自动提炼场景习惯；已有依据仍可核对。", "Connect a model and allow redacted text processing to infer habits.")
        }
        if processing {
            return RecallLocalization.both("正在后台结合每日回顾提炼习惯，主动提问或生成回顾优先。", "Analyzing recent reviews in the background; foreground tasks take priority.")
        }
        if !unkeptPatterns.isEmpty {
            if !state.personaProfileSettings.personalizesResponses || !state.memoryKnowledgeSettings.referencesEnabled {
                return RecallLocalization.both("已暂停自动用于回答；你仍可将认同的习惯点「记住」保存。", "Paused for automatic use; you can still click Remember on habits you endorse.")
            }
            return RecallLocalization.both("按具体场景保留你的做事与思考习惯，认同的可一键「记住」，不对可撤回。", "Preserves scene-specific habits from your daily reviews. Keep what fits or retract what doesn't.")
        }
        if traits.isEmpty && !mixed.isEmpty {
            return RecallLocalization.both("你在不同事项场景下的做法各有侧重，可点击「查看依据」挑选贴合你的习惯记住。", "Your approach varies across contexts; open View evidence to pick habits worth keeping.")
        }
        if traits.isEmpty {
            return observedDays > 0
                ? RecallLocalization.both("已从 \(observedDays) 天回顾中收集线索，继续积累后会按具体场景呈现。", "Collected clues from \(observedDays) review days; scene-specific habits appear as evidence grows.")
                : RecallLocalization.both("生成每日回顾后，这里会按具体场景沉淀你的做事习惯与破局经验。", "Generate daily reviews to surface scene-specific habits and verified playbooks here.")
        }
        return RecallLocalization.both("根据你的每日回顾与闭环事项整理，不对可直接标记。", "Organized from your daily reviews and completed matters.")
    }
}

struct PersonaEvidenceSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: CaptureRecord?
    private var observations: [PersonaTraitObservation] { model.state.personaTraitObservations.sorted { $0.day > $1.day } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(RecallLocalization.both("观察与依据", "Observations and evidence")).font(.title2.bold())
                Spacer()
                Button(RecallLocalization.both("关闭", "Close")) { dismiss() }
            }
            Text(RecallLocalization.both(
                "每条观察均绑定当天的本人事项引用。归属不对或不够准确时可逐条撤回，喜欢的也可以直接在上一页点「记住」转为长期约定。",
                "Every observation is grounded in a verbatim quote from your own reviewed items. Retract anything inaccurate."
            ))
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(model.state.personaRefreshJobs.filter { $0.status == .failed }) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            if let summary = model.state.dailySummaries.first(where: { $0.id == job.summaryID }) {
                                Text(summary.day.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                            }
                            Text(job.failure == "format"
                                ? RecallLocalization.both("模型返回格式或引用片段未通过本地核对。", "The response format or quote did not pass local verification.")
                                : RecallLocalization.both("模型服务暂未完成请求，可能是网络或超时。", "The model request did not finish, possibly due to connectivity or timeout."))
                            HStack {
                                Text(RecallLocalization.both("已尝试 \(job.attempts)/3 次；已有观察保留。", "Attempted \(job.attempts)/3 times. Existing observations are kept.")).font(.caption)
                                Spacer()
                                Button(RecallLocalization.both("重试未完成的分析", "Retry incomplete analysis")) { Task { await model.updatePersonaProfile(.retry) } }
                                    .disabled(model.isUpdatingPersonaProfile)
                            }
                        }
                        .recallSurface(padding: 16)
                    }

                    if observations.isEmpty {
                        Text(RecallLocalization.both(
                            "还没有有效观察。新回顾或重新分析后会显示有依据的内容；没有足够证据时保留为空。",
                            "No valid observations yet. New or reanalyzed reviews can supply evidence; insufficient evidence leaves this empty."
                        ))
                        .foregroundStyle(RecallPalette.secondary)
                    }

                    ForEach(observations) { observation in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                if let scene = observation.scene, !scene.isEmpty {
                                    Text(scene)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(RecallPalette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                                }
                                Text(RecallLocalization.text(observation.dimension.valueTitle(observation.value)))
                                    .font(.headline)
                                Spacer()
                                Text(observation.day.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            Text(observation.evidenceQuote)
                                .textSelection(.enabled)
                            HStack(spacing: 16) {
                                Button(RecallLocalization.both("查看当天回顾", "Open daily review")) {
                                    model.destination = .daily(observation.sourceDailySummaryID)
                                    dismiss()
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(RecallPalette.accent)

                                Menu(RecallLocalization.both("查看来源", "View source")) {
                                    ForEach(sources(for: observation)) { record in
                                        Button(record.sourceAppName ?? RecallLocalization.both("原始记录", "Source record")) { source = record }
                                    }
                                }
                                .fixedSize()

                                Spacer()

                                Button(RecallLocalization.both("依据不足，撤回这条", "Insufficient evidence — retract")) {
                                    Task { await model.updatePersonaProfile(.reject([observation.id])) }
                                }
                                .buttonStyle(.plain)
                                .disabled(model.isUpdatingPersonaProfile)

                                Menu {
                                    Button(RecallLocalization.both("不再判断这个维度", "Stop inferring this dimension")) {
                                        model.dismissPersonaTrait(observation.dimension)
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                            .font(.caption)

                            if model.state.dismissedPersonaDimensions.contains(observation.dimension) {
                                Text(RecallLocalization.both("这个维度已停止使用，可在「关于我」的菜单恢复。", "This dimension is stopped. Restore it from the About me menu."))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                        }
                        .recallSurface(padding: 16)
                    }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 660, idealWidth: 760, minHeight: 460, idealHeight: 620)
        .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
    }

    private func sources(for observation: PersonaTraitObservation) -> [CaptureRecord] {
        guard let summary = model.state.dailySummaries.first(where: { $0.id == observation.sourceDailySummaryID }),
              let proof = PersonaInsightEngine().evidence(for: summary).first(where: { $0.id == observation.evidenceID }) else { return [] }
        let ids = Set(proof.sourceIDs)
        return model.state.captures.filter { ids.contains($0.id) }
    }
}
