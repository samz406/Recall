import SwiftUI
import RecallKit

struct ChatAnswerSources: View {
    @EnvironmentObject private var model: RecallAppModel
    @ObservedObject var workspace: ChatSourcesWorkspace
    let citations: [UUID]
    var content: String = ""
    var appliedClaimIDs: [UUID] = []
    var appliedPersonaDimensions: [PersonaDimension] = []
    var appliedStyleBadges: [String] = []
    var onRegenerateNeutral: (() -> Void)? = nil
    var onExcludeSources: ((Set<UUID>) -> Void)? = nil
    var isActionDisabled: Bool = false
    @State private var showsSources = false
    @State private var showsPersonalContext = false

    private var liveAppliedClaims: [MemoryClaim] {
        guard model.state.memoryKnowledgeSettings.referencesEnabled, !appliedClaimIDs.isEmpty else { return [] }
        let explicitIDs = Set(appliedClaimIDs)
        let settings = model.state.memoryKnowledgeSettings
        return model.state.memoryKnowledge.claims.filter { claim in
            explicitIDs.contains(claim.id) && claim.kind.isPersonal && claim.usable() && settings.references(claim)
        }
    }

    private var liveStyleBadges: [String] {
        guard model.state.memoryKnowledgeSettings.referencesEnabled, !appliedStyleBadges.isEmpty else { return [] }
        let activeNow = Set(model.state.memoryKnowledgeSettings.effectiveResponsePreferences.activeBadges)
        return appliedStyleBadges.filter { activeNow.contains($0) }
    }

    package var body: some View {
        let citedNumbers = content.isEmpty ? nil : ChatSourceIndex.inlineCitationNumbers(in: content)
        let clusters = workspace.clusters(for: citations, citedNumbers: citedNumbers)
        let appliedClaims = liveAppliedClaims
        let styleBadges = liveStyleBadges
        let personalTotal = appliedClaims.count + (styleBadges.isEmpty ? 0 : 1)

        VStack(alignment: .leading, spacing: 8) {
            if let citedNumbers, !citedNumbers.isEmpty,
               !citedNumbers.isSubset(of: Set(clusters.flatMap(\.citationNumbers))) {
                Label(RecallLocalization.both("部分引用已无法查看，请核对相关结论。", "Some citations are unavailable. Verify the affected claims."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(RecallPalette.warning)
            } else if citedNumbers?.isEmpty == true, !clusters.isEmpty, !content.hasPrefix("已记住：") {
                Text(RecallLocalization.both("以下是参考记录，回答未逐条标注出处。", "These are reference records. Individual claims have no inline citations."))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            if personalTotal > 0 {
                Button { showsPersonalContext.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text(RecallLocalization.both(
                            "已结合「关于我」的 \(personalTotal) 项背景与偏好",
                            "Personalized with \(personalTotal) About Me setting\(personalTotal == 1 ? "" : "s")"
                        ))
                        .font(.caption.weight(.medium))
                        let badges = Self.uniqueBadges(styleBadges + appliedClaims.map(AboutMeCategoryFilter.badge))
                        if !badges.isEmpty {
                            Text("· " + badges.joined(separator: " / "))
                                .font(.caption)
                                .foregroundStyle(RecallPalette.secondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RecallPalette.selected, in: Capsule())
                    .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .popover(isPresented: $showsPersonalContext, arrowEdge: .bottom) {
                    ChatPersonalContextPopover(
                        claims: appliedClaims,
                        styleBadges: styleBadges,
                        onOpenClaim: { claim in
                            showsPersonalContext = false
                            model.knowledgeToOpen = claim.id
                            model.destination = .knowledge(claim.id)
                        },
                        onPauseClaim: { claim in
                            model.setMemoryReference(claim, enabled: false)
                        },
                        onOpenAboutMe: {
                            showsPersonalContext = false
                            model.destination = .knowledge(appliedClaims.first?.id ?? UUID())
                        },
                        onRegenerateNeutral: onRegenerateNeutral.map { action in
                            {
                                showsPersonalContext = false
                                action()
                            }
                        }
                    )
                    .environmentObject(model)
                }
            }

            if !clusters.isEmpty {
                let visibleClusters = Array(clusters.prefix(3))
                let hiddenClusters = clusters.dropFirst(3)
                SettingsChipFlow(spacing: 8) {
                    if clusters.count == 1, let members = clusters.first?.memberIDs, members.count == 1,
                       let id = members.first, workspace.record(id: id)?.memoryDirective != nil,
                       model.state.messages.last?.role == .assistant, model.state.messages.last?.content.hasPrefix("已记住：") == true,
                       model.state.messages.last?.citations == citations,
                       model.state.memoryKnowledge.claims.contains(where: { $0.usable() && $0.sourceIDs.contains(id) }) {
                        Button(RecallLocalization.both("撤销记住", "Undo remember")) { model.undoRemembering(id) }.font(.caption)
                    }
                    ForEach(visibleClusters) { cluster in
                        ChatSourceCapsuleButton(
                            workspace: workspace,
                            cluster: cluster,
                            onOpen: open,
                            onExclude: onExcludeSources.map { exclude in
                                { exclude(Set(cluster.memberIDs)) }
                            },
                            isActionDisabled: isActionDisabled
                        )
                    }
                    if !hiddenClusters.isEmpty {
                        Button { showsSources = true } label: {
                            HStack(spacing: 5) {
                                Text(RecallLocalization.both("查看全部 \(clusters.count) 组来源", "View all \(clusters.count) source groups"))
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(RecallPalette.border.opacity(0.25), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .popover(isPresented: $showsSources, arrowEdge: .bottom) {
                            ChatSourcesPopover(
                                workspace: workspace,
                                clusters: clusters,
                                onOpen: open,
                                onExcludeAndRegenerate: onExcludeSources.map { exclude in
                                    { ids in
                                        showsSources = false
                                        exclude(ids)
                                    }
                                },
                                isActionDisabled: isActionDisabled
                            )
                        }
                    }
                }
            }
        }
    }
    private func open(_ id: UUID) {
        showsSources = false
        // Resolve on click, not from the record snapshot captured when a row was constructed.
        guard let current = workspace.record(id: id) else { return }
        model.sourceToOpen = current
    }
    private static func uniqueBadges(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        return Array(raw.filter { seen.insert($0).inserted }.prefix(2))
    }
}

private struct ChatSourceCapsuleButton: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let cluster: ChatSourceCluster
    let onOpen: (UUID) -> Void
    let onExclude: (() -> Void)?
    let isActionDisabled: Bool
    @State private var isHovered = false
    @State private var showsClusterMembers = false

    private var row: ChatSourceRow { cluster.primaryRow }

    private var appLabel: String {
        let trimmed = row.app.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? RecallLocalization.text("时间线") : trimmed
    }

    private var timeLabel: String {
        row.createdAt.formatted(.dateTime.month().day().hour().minute())
    }

    private var compactTitle: String {
        let raw = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        return raw.count > 22 ? String(raw.prefix(22)) + "…" : raw
    }

    private var hoverSummary: String {
        let prefix = row.citationNumber.map { "[\($0)] " } ?? ""
        let titleLine = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let countSuffix = cluster.count > 1 ? RecallLocalization.both(" · 含 \(cluster.count) 条同事件记录（点 ×\(cluster.count) 可翻看全部）", " · \(cluster.count) grouped records") : ""
        let metaLine = "\(appLabel) · \(timeLabel)\(countSuffix)"
        var lines: [String] = []
        if !titleLine.isEmpty { lines.append(prefix + titleLine) }
        if let snippet = row.snippet, !snippet.isEmpty { lines.append(snippet) }
        lines.append(titleLine.isEmpty ? prefix + metaLine : metaLine)
        return lines.joined(separator: "\n")
    }

    package var body: some View {
        HStack(spacing: 4) {
            Button {
                onOpen(row.id)
            } label: {
                HStack(spacing: 5) {
                    if let number = row.citationNumber, number > 0 {
                        Text("\(number)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(isHovered ? RecallPalette.onAccent : RecallPalette.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                isHovered ? RecallPalette.accent : RecallPalette.accent.opacity(0.14),
                                in: Capsule()
                            )
                    } else {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(isHovered ? RecallPalette.accent : RecallPalette.secondary)
                    }
                    if compactTitle.isEmpty {
                        Text("\(appLabel) · \(timeLabel)")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    } else {
                        Text(compactTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(RecallPalette.text.opacity(0.88))
                            .lineLimit(1)
                        Text("· \(appLabel)")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)

            if cluster.count > 1 {
                Button {
                    showsClusterMembers = true
                } label: {
                    Text("×\(cluster.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RecallPalette.accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(RecallLocalization.both("展开查看该组全部 \(cluster.count) 条记录", "Browse all \(cluster.count) grouped records"))
                .popover(isPresented: $showsClusterMembers, arrowEdge: .bottom) {
                    ChatClusterMembersPopover(
                        workspace: workspace,
                        cluster: cluster,
                        onOpen: { id in
                            showsClusterMembers = false
                            onOpen(id)
                        },
                        onExcludeAll: onExclude.map { action in
                            {
                                showsClusterMembers = false
                                action()
                            }
                        },
                        isActionDisabled: isActionDisabled
                    )
                }
            }

            if let onExclude, isHovered {
                Button(action: onExclude) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(RecallPalette.warning)
                        .frame(width: 16, height: 16)
                        .background(RecallPalette.warning.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isActionDisabled)
                .help(RecallLocalization.both("排除此来源并原地重答", "Exclude this source and regenerate"))
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, (onExclude != nil && isHovered) ? 6 : 9)
        .padding(.vertical, 4.5)
        .background(
            isHovered ? RecallPalette.selected.opacity(0.85) : RecallPalette.border.opacity(0.24),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                isHovered ? RecallPalette.accent.opacity(0.35) : Color.clear,
                lineWidth: 1
            )
        )
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .help(hoverSummary)
    }
}

/// Lightweight popover listing all sibling records collapsed inside a single source cluster (`×N`),
/// allowing quick inspection of every frame or 1-click exclusion of the entire cluster.
private struct ChatClusterMembersPopover: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let cluster: ChatSourceCluster
    let onOpen: (UUID) -> Void
    let onExcludeAll: (() -> Void)?
    let isActionDisabled: Bool

    var body: some View {
        let rows = cluster.memberIDs.compactMap { workspace.row(for: $0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cluster.primaryRow.title.isEmpty ? cluster.primaryRow.app : cluster.primaryRow.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(RecallLocalization.both("同事件聚合的 \(rows.count) 条记录", "\(rows.count) grouped records for this event"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer(minLength: 8)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        Button { onOpen(row.id) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RecallPalette.secondary)
                                    .frame(width: 18, alignment: .leading)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(row.app.isEmpty ? RecallLocalization.text("时间线") : row.app) · \(row.createdAt.formatted(.dateTime.month().day().hour().minute()))")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(RecallPalette.text)
                                    if let snippet = row.snippet, !snippet.isEmpty {
                                        Text(snippet)
                                            .font(.caption2)
                                            .foregroundStyle(RecallPalette.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index + 1 < rows.count { Divider() }
                    }
                }
            }
            .frame(maxHeight: 260)

            if let onExcludeAll {
                Divider()
                HStack {
                    Spacer()
                    Button {
                        onExcludeAll()
                    } label: {
                        Label(
                            RecallLocalization.both("排除这 \(rows.count) 条并重答", "Exclude all \(rows.count) & retry"),
                            systemImage: "minus.circle"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isActionDisabled)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(RecallPalette.surface)
    }
}

/// Lightweight inline preview card opened when clicking a `[n]` citation marker inside an answer,
/// letting the user verify the quote/date without immediately jumping into a heavyweight full-screen sheet.
struct ChatInlineCitationPreviewPopover: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let citationNumber: Int
    let recordID: UUID
    let cluster: ChatSourceCluster?
    let onOpenDetail: (UUID) -> Void
    let onExcludeAndRegenerate: ((Set<UUID>) -> Void)?
    let isActionDisabled: Bool

    var body: some View {
        let row = workspace.row(for: recordID, citationNumber: citationNumber)
        let appLabel = (row?.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            ? RecallLocalization.text("时间线")
            : (row?.app ?? "")
        let timeLabel = row?.createdAt.formatted(.dateTime.month().day().hour().minute()) ?? ""
        let excludeIDs = Set(cluster?.memberIDs ?? [recordID])
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Text("[\(citationNumber)]")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 3) {
                    Text((row?.title.isEmpty ?? true) ? appLabel : (row?.title ?? appLabel))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RecallPalette.text)
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Text("\(appLabel) · \(timeLabel)")
                        if let count = cluster?.count, count > 1 {
                            Text(RecallLocalization.both("· 同事件 \(count) 条", "· \(count) grouped"))
                                .foregroundStyle(RecallPalette.accent)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                }
                Spacer(minLength: 0)
            }

            if let snippet = row?.snippet, !snippet.isEmpty {
                Text(snippet)
                    .font(.callout)
                    .foregroundStyle(RecallPalette.text.opacity(0.9))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                if let onExcludeAndRegenerate {
                    Button {
                        onExcludeAndRegenerate(excludeIDs)
                    } label: {
                        Text(excludeIDs.count > 1
                             ? RecallLocalization.both("排除这 \(excludeIDs.count) 条重答", "Exclude \(excludeIDs.count) & retry")
                             : RecallLocalization.both("排除此来源重答", "Exclude & retry"))
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isActionDisabled)
                }
                Spacer()
                Button(RecallLocalization.both("查看原图与完整记录", "Open full record")) {
                    onOpenDetail(recordID)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(RecallPalette.surface)
    }
}

private struct ChatPersonalContextPopover: View {
    @EnvironmentObject private var model: RecallAppModel
    let claims: [MemoryClaim]
    let styleBadges: [String]
    let onOpenClaim: (MemoryClaim) -> Void
    let onPauseClaim: (MemoryClaim) -> Void
    let onOpenAboutMe: () -> Void
    let onRegenerateNeutral: (() -> Void)?

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(RecallLocalization.both("本次回答结合的「关于我」", "About Me context used here"))
                    .font(.headline)
                Spacer()
                Button(RecallLocalization.both("管理关于我", "Manage")) { onOpenAboutMe() }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RecallPalette.accent)
            }
            Text(RecallLocalization.both(
                "仅用于理解你的背景、语境与回答偏好，绝不替代客观事实来源；如不适用可随时暂停或无偏好重答。",
                "Shapes background context and response style only — never substitutes for factual evidence."
            ))
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !styleBadges.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(RecallLocalization.both("回答与整理偏好", "Response preferences"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RecallPalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                                Spacer()
                                Button(RecallLocalization.both("调整", "Adjust")) { onOpenAboutMe() }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.accent)
                            }
                            Text(styleBadges.joined(separator: " · "))
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
                    }

                    ForEach(claims) { claim in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(AboutMeCategoryFilter.badge(for: claim))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RecallPalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                                if claim.scope != .global {
                                    Text(RecallLocalization.text(claim.scope.title))
                                        .font(.caption2)
                                        .foregroundStyle(RecallPalette.secondary)
                                }
                                Spacer()
                                Button(RecallLocalization.both("修改", "Edit")) { onOpenClaim(claim) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.accent)
                                Button(RecallLocalization.both("暂停", "Pause")) { onPauseClaim(claim) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            Text(claim.content)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxHeight: 240)

            if let onRegenerateNeutral {
                Divider()
                HStack {
                    Spacer()
                    Button(RecallLocalization.both("本次不带个人偏好重新回答", "Regenerate without personal preferences")) {
                        onRegenerateNeutral()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isThinking)
                }
            }
        }
        .padding(16)
        .frame(width: 400)
        .background(RecallPalette.surface)
    }
}

/// Bounded rows in a real popover: supports both raw numbered citations and clustered event/note sources,
/// plus optional inline exclusion to regenerate an answer without irrelevant sources.
package struct ChatSourcesPopover: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let numberedCitations: [ChatSourceIndex.NumberedCitation]
    let clusteredSources: [ChatSourceCluster]?
    private let clusterByPrimaryID: [UUID: ChatSourceCluster]
    let onOpen: (UUID) -> Void
    let onExcludeAndRegenerate: ((Set<UUID>) -> Void)?
    let isActionDisabled: Bool
    @State private var search = ""
    @State private var page = 0
    @State private var loaded: ChatSourcePage?
    @State private var loadedKey: QueryKey?
    @State private var failed = false
    @State private var excludedClusterIDs: Set<UUID> = []

    package init(
        workspace: ChatSourcesWorkspace,
        numberedCitations: [ChatSourceIndex.NumberedCitation],
        onOpen: @escaping (UUID) -> Void,
        onExcludeAndRegenerate: ((Set<UUID>) -> Void)? = nil,
        isActionDisabled: Bool = false
    ) {
        self.workspace = workspace
        self.numberedCitations = numberedCitations
        self.clusteredSources = nil
        self.clusterByPrimaryID = [:]
        self.onOpen = onOpen
        self.onExcludeAndRegenerate = onExcludeAndRegenerate
        self.isActionDisabled = isActionDisabled
    }

    package init(
        workspace: ChatSourcesWorkspace,
        clusters: [ChatSourceCluster],
        onOpen: @escaping (UUID) -> Void,
        onExcludeAndRegenerate: ((Set<UUID>) -> Void)? = nil,
        isActionDisabled: Bool = false
    ) {
        self.workspace = workspace
        self.numberedCitations = clusters.map {
            ChatSourceIndex.NumberedCitation(number: $0.primaryRow.citationNumber ?? 0, id: $0.primaryRow.id)
        }
        self.clusteredSources = clusters
        self.clusterByPrimaryID = Dictionary(clusters.map { ($0.primaryRow.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.onOpen = onOpen
        self.onExcludeAndRegenerate = onExcludeAndRegenerate
        self.isActionDisabled = isActionDisabled
    }

    package init(
        workspace: ChatSourcesWorkspace,
        citations: [UUID],
        onOpen: @escaping (UUID) -> Void,
        onExcludeAndRegenerate: ((Set<UUID>) -> Void)? = nil,
        isActionDisabled: Bool = false
    ) {
        self.workspace = workspace
        self.numberedCitations = citations.enumerated().map {
            ChatSourceIndex.NumberedCitation(number: $0.offset + 1, id: $0.element)
        }
        self.clusteredSources = nil
        self.clusterByPrimaryID = [:]
        self.onOpen = onOpen
        self.onExcludeAndRegenerate = onExcludeAndRegenerate
        self.isActionDisabled = isActionDisabled
    }

    private struct QueryKey: Hashable, Sendable {
        let revision: UUID
        let citations: [ChatSourceIndex.NumberedCitation]
        let search: String
        let page: Int
    }
    private var key: QueryKey { QueryKey(revision: workspace.revision, citations: numberedCitations, search: search, page: page) }
    private var visible: ChatSourcePage? { loadedKey == key ? loaded : nil }
    private var citationIDs: [UUID] { numberedCitations.map(\.id) }
    private var supportsExclude: Bool { onExcludeAndRegenerate != nil }

    private var selectedExcludedSourceIDs: Set<UUID> {
        var ids = Set<UUID>()
        for primaryID in excludedClusterIDs {
            if let cluster = clusterByPrimaryID[primaryID] {
                ids.formUnion(cluster.memberIDs)
            } else {
                ids.insert(primaryID)
            }
        }
        return ids
    }

    package var body: some View {
        let totalCount = clusteredSources?.count ?? workspace.availableIDs(citationIDs).count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(supportsExclude
                     ? RecallLocalization.both("核对或排除引用来源", "Check or exclude sources")
                     : RecallLocalization.both("全部引用来源", "All cited sources"))
                    .font(.headline)
                Spacer()
                Text(clusteredSources != nil
                     ? RecallLocalization.both("\(totalCount) 组", "\(totalCount) groups")
                     : RecallLocalization.both("\(totalCount) 条", "\(totalCount) sources"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            if supportsExclude {
                Text(RecallLocalization.both(
                    "点标题查看原文。勾选后重新回答时，会排除整组来源，原始记录会保留。",
                    "Open a title to check the original. Retrying excludes selected groups without deleting records."
                ))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            TextField(RecallLocalization.both("搜索标题或应用", "Search titles or apps"), text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { _, _ in page = 0 }
            Divider()
            results
            if let visible, visible.pageCount > 1 {
                Divider()
                pagination(visible)
            }
            if let onExcludeAndRegenerate {
                let selectedIDs = selectedExcludedSourceIDs
                HStack(spacing: 8) {
                    if !selectedIDs.isEmpty {
                        Text(RecallLocalization.both("排除 \(selectedIDs.count) 条记录", "Exclude \(selectedIDs.count) records"))
                            .font(.caption.weight(.medium)).foregroundStyle(RecallPalette.warning)
                        Button(RecallLocalization.both("清空选择", "Deselect all")) { excludedClusterIDs.removeAll() }
                            .buttonStyle(.borderless).font(.caption)
                    }
                    Spacer()
                    Button(RecallLocalization.both("排除所选并重答", "Exclude & retry")) {
                        onExcludeAndRegenerate(selectedIDs)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(selectedIDs.isEmpty || isActionDisabled || visible == nil)
                }
            }
        }
        .padding(16).frame(width: 410, height: supportsExclude ? 480 : 430)
        .background(RecallPalette.surface)
        .task(id: key) { await load() }
    }

    @ViewBuilder private var results: some View {
        if let visible {
            if visible.rows.isEmpty {
                VStack(spacing: 8) {
                    Text(RecallLocalization.both("没有匹配的来源", "No matching sources"))
                        .foregroundStyle(RecallPalette.secondary)
                    if !search.isEmpty {
                        Button(RecallLocalization.both("清除搜索", "Clear search")) { search = "" }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id("source-list-top")
                            ForEach(visible.rows) { row in
                                let cluster = clusterByPrimaryID[row.id]
                                let isExcluded = excludedClusterIDs.contains(row.id)
                                HStack(alignment: .top, spacing: 8) {
                                    if supportsExclude {
                                        Button {
                                            if isExcluded { excludedClusterIDs.remove(row.id) }
                                            else { excludedClusterIDs.insert(row.id) }
                                        } label: {
                                            Image(systemName: isExcluded ? "checkmark.square.fill" : "square")
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(isExcluded ? RecallPalette.warning : RecallPalette.secondary.opacity(0.7))
                                                .frame(width: 28, height: 36).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(isExcluded ? RecallLocalization.both("保留这组来源", "Keep this group") : RecallLocalization.both("排除这组来源", "Exclude this group"))
                                        .help(isExcluded
                                              ? RecallLocalization.both("取消排除", "Keep this source")
                                              : RecallLocalization.both("标记为无关并排除", "Mark irrelevant to exclude"))
                                    }
                                    Button { onOpen(row.id) } label: {
                                        sourceRow(row, cluster: cluster, isExcluded: isExcluded)
                                    }
                                    .buttonStyle(.plain)
                                }
                                if row.id != visible.rows.last?.id { Divider() }
                            }
                        }
                    }
                    .onChange(of: loadedKey) { _, _ in proxy.scrollTo("source-list-top", anchor: .top) }
                }
            }
        } else {
            VStack(spacing: 10) {
                if failed { Text(RecallLocalization.both("来源加载未完成", "Unable to load sources")) }
                else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sourceRow(_ row: ChatSourceRow, cluster: ChatSourceCluster?, isExcluded: Bool) -> some View {
        let appLabel = row.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? RecallLocalization.text("时间线") : row.app
        let timeLabel = row.createdAt.formatted(.dateTime.month().day().hour().minute())
        let groupBadge = (cluster?.count ?? 1) > 1
            ? RecallLocalization.both(" · 含 \(cluster!.count) 条同事件记录", " · \(cluster!.count) records")
            : ""
        return HStack(alignment: .top, spacing: 9) {
            if let number = row.citationNumber, number > 0 {
                Text("[\(number)]")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(isExcluded ? RecallPalette.warning : RecallPalette.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background((isExcluded ? RecallPalette.warning.opacity(0.14) : RecallPalette.selected), in: RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "doc.text").foregroundStyle(RecallPalette.accent).padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 4) {
                if row.title.isEmpty {
                    Text("\(appLabel) · \(timeLabel)\(groupBadge)")
                        .font(.system(size: 13, weight: .medium))
                        .strikethrough(isExcluded)
                        .foregroundStyle(isExcluded ? RecallPalette.secondary : RecallPalette.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                } else {
                    Text(row.title)
                        .font(.system(size: 13, weight: .medium))
                        .strikethrough(isExcluded)
                        .foregroundStyle(isExcluded ? RecallPalette.secondary : RecallPalette.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    if let snippet = row.snippet, !snippet.isEmpty {
                        Text(snippet)
                            .font(.system(size: 11.5))
                            .foregroundStyle(RecallPalette.secondary.opacity(0.9))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Text("\(appLabel) · \(timeLabel)\(groupBadge)")
                        .font(.system(size: 11)).foregroundStyle(RecallPalette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(RecallPalette.secondary)
        }.padding(.vertical, 10).padding(.horizontal, 3).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
    private func pagination(_ visible: ChatSourcePage) -> some View {
        HStack(spacing: 10) {
            Text("\(visible.firstPosition)–\(visible.lastPosition) / \(visible.total)")
                .font(.caption).foregroundStyle(RecallPalette.secondary)
            Spacer()
            Button(RecallLocalization.text("上一页")) { page = max(0, visible.page - 1) }.disabled(visible.page == 0)
            Button(RecallLocalization.text("下一页")) { page = visible.page + 1 }.disabled(visible.page + 1 >= visible.pageCount)
        }.font(.caption).buttonStyle(.borderless)
    }
    private func load() async {
        let requested = key, snapshot = workspace.snapshot()
        failed = false
        do {
            if !requested.search.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            try Task.checkCancellation()
            let worker = Task.detached(priority: .userInitiated) {
                try snapshot.page(numberedCitations: requested.citations, search: requested.search, page: requested.page)
            }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, key == requested else { return }
            loaded = result; loadedKey = requested
        } catch {
            guard !Task.isCancelled, key == requested else { return }
            failed = true
        }
    }
}

/// Synthetic preview of the same popover, including the hundreds-of-sources case.
struct ChatSourcesPreview: View {
    @StateObject private var workspace = ChatSourcesWorkspace()
    private static let records: [CaptureRecord] = (0..<452).map { index in
        var record = CaptureRecord(eventTemplate: .manualMoment, sourceAppName: index.isMultiple(of: 2) ? "Synthetic Browser" : "Synthetic Chat",
            windowTitle: index.isMultiple(of: 2) ? "Atlas 发布流程核对 \(index + 1)" : "Nova 方案与验收边界 \(index + 1)",
            contentHash: "preview-source-\(index)", ocrText: "合成的来源正文，点击详情后才读取完整记录。")
        record.summary = record.windowTitle
        return record
    }
    package var body: some View {
        ChatSourcesPopover(workspace: workspace, citations: Array(Self.records.dropFirst(2).map(\.id)), onOpen: { _ in })
            .onAppear { workspace.update(RecallState(captures: Self.records)) }
    }
}
