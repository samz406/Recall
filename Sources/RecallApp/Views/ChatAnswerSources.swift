import SwiftUI
import RecallKit

struct ChatAnswerSources: View {
    @EnvironmentObject private var model: RecallAppModel
    @ObservedObject var workspace: ChatSourcesWorkspace
    let citations: [UUID]
    var appliedClaimIDs: [UUID] = []
    var appliedPersonaDimensions: [PersonaDimension] = []
    var onRegenerateNeutral: (() -> Void)? = nil
    @State private var showsSources = false
    @State private var showsPersonalContext = false

    private var liveAppliedClaims: [MemoryClaim] {
        guard model.state.memoryKnowledgeSettings.referencesEnabled else { return [] }
        let explicitIDs = Set(appliedClaimIDs)
        let citationSet = Set(workspace.availableIDs(citations))
        return model.state.memoryKnowledge.claims.filter { claim in
            guard claim.kind.isPersonal, claim.usable(), model.state.memoryKnowledgeSettings.references(claim) else { return false }
            return explicitIDs.contains(claim.id) || (!citationSet.isEmpty && claim.sourceIDs.contains(where: citationSet.contains))
        }
    }

    private var liveAppliedTraits: [PersonaTraitState] {
        guard model.state.memoryKnowledgeSettings.referencesEnabled,
              model.state.personaProfileSettings.enabled,
              model.state.personaProfileSettings.personalizesResponses,
              !appliedPersonaDimensions.isEmpty else { return [] }
        let wanted = Set(appliedPersonaDimensions)
        return model.state.confirmedPersonaTraits.filter { wanted.contains($0.dimension) }
    }

    var body: some View {
        let ids = workspace.availableIDs(citations)
        let appliedClaims = liveAppliedClaims
        let appliedTraits = liveAppliedTraits
        let personalTotal = appliedClaims.count + appliedTraits.count

        VStack(alignment: .leading, spacing: 8) {
            if personalTotal > 0 {
                Button { showsPersonalContext.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text(RecallLocalization.both(
                            "已结合「关于我」的 \(personalTotal) 项背景与原则",
                            "Personalized with \(personalTotal) About Me item\(personalTotal == 1 ? "" : "s")"
                        ))
                        .font(.caption.weight(.medium))
                        let badges = Self.uniqueBadges(appliedClaims.map(AboutMeCategoryFilter.badge) + appliedTraits.map { _ in RecallLocalization.both("近期习惯", "Recent habit") })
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
                        traits: appliedTraits,
                        onOpenClaim: { claim in
                            showsPersonalContext = false
                            model.knowledgeToOpen = claim.id
                            model.destination = .knowledge(claim.id)
                        },
                        onPauseClaim: { claim in
                            model.setMemoryReference(claim, enabled: false)
                        },
                        onDismissTrait: { dim in
                            model.dismissPersonaTrait(dim)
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

            HStack(spacing: 8) {
                if ids.count == 1, let id = ids.first, workspace.record(id: id)?.memoryDirective != nil,
                   model.state.messages.last?.role == .assistant, model.state.messages.last?.content.hasPrefix("已记住：") == true,
                   model.state.messages.last?.citations == citations,
                   model.state.memoryKnowledge.claims.contains(where: { $0.usable() && $0.sourceIDs.contains(id) }) {
                    Button(RecallLocalization.both("撤销记住", "Undo remember")) { model.undoRemembering(id) }.font(.caption)
                }
                ForEach(Array(ids.prefix(2)), id: \.self) { id in
                    if let record = workspace.record(id: id) {
                        ChatSourceCapsuleButton(record: record) { open(id) }
                    }
                }
                if ids.count > 2 {
                    Button { showsSources = true } label: {
                        HStack(spacing: 5) {
                            Text(RecallLocalization.both("另有 \(ids.count - 2) 条来源", "\(ids.count - 2) more sources"))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }.font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RecallPalette.border.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).fixedSize()
                        .popover(isPresented: $showsSources, arrowEdge: .bottom) {
                            ChatSourcesPopover(workspace: workspace, citations: Array(ids.dropFirst(2)), onOpen: open)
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
    let record: CaptureRecord
    let onOpen: () -> Void
    @State private var isHovered = false

    private var row: ChatSourceRow {
        ChatSourceRow(record)
    }

    private var appLabel: String {
        let trimmed = row.app.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? RecallLocalization.text("时间线") : trimmed
    }

    private var timeLabel: String {
        record.createdAt.formatted(.dateTime.month().day().hour().minute())
    }

    private var compactTitle: String {
        let raw = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        return raw.count > 26 ? String(raw.prefix(26)) + "…" : raw
    }

    private var hoverSummary: String {
        let titleLine = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let metaLine = "\(appLabel) · \(timeLabel)"
        if titleLine.isEmpty {
            return metaLine
        }
        return "\(titleLine)\n\(metaLine)"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isHovered ? RecallPalette.accent : RecallPalette.secondary)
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
            .padding(.horizontal, 9)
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
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(hoverSummary)
    }
}

private struct ChatPersonalContextPopover: View {
    @EnvironmentObject private var model: RecallAppModel
    let claims: [MemoryClaim]
    let traits: [PersonaTraitState]
    let onOpenClaim: (MemoryClaim) -> Void
    let onPauseClaim: (MemoryClaim) -> Void
    let onDismissTrait: (PersonaDimension) -> Void
    let onOpenAboutMe: () -> Void
    let onRegenerateNeutral: (() -> Void)?

    var body: some View {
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
                "仅用于理解你的背景、原则与表达偏好，绝不替代客观事实来源；如不适用可随时暂停或无偏好重答。",
                "Shapes background understanding and preferences only — never substitutes for factual evidence."
            ))
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(claims) { claim in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(AboutMeCategoryFilter.badge(for: claim))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RecallPalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 4))
                                Text(RecallLocalization.text(claim.scope.title))
                                    .font(.caption2)
                                    .foregroundStyle(RecallPalette.secondary)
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

                    ForEach(traits) { trait in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(RecallLocalization.both("观察到的习惯", "Observed habit"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RecallPalette.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RecallPalette.border.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                                Spacer()
                                Button(RecallLocalization.both("不准确", "Not right")) { onDismissTrait(trait.dimension) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            Text(RecallLocalization.text(trait.dimension.valueTitle(trait.value)))
                                .font(.callout.weight(.medium))
                            if let guidance = trait.responseGuidance {
                                Text(RecallLocalization.both("配合方式：\(guidance)", "Adapts by: \(guidance)"))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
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

/// Bounded rows in a real popover: opening it never constructs a menu of hundreds of OCR summaries.
struct ChatSourcesPopover: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let citations: [UUID]
    let onOpen: (UUID) -> Void
    @State private var search = ""
    @State private var page = 0
    @State private var loaded: ChatSourcePage?
    @State private var loadedKey: QueryKey?
    @State private var failed = false
    private struct QueryKey: Hashable, Sendable {
        let revision: UUID
        let citations: [UUID]
        let search: String
        let page: Int
    }
    private var key: QueryKey { QueryKey(revision: workspace.revision, citations: citations, search: search, page: page) }
    private var visible: ChatSourcePage? { loadedKey == key ? loaded : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(RecallLocalization.both("更多来源", "More sources")).font(.headline)
                Spacer()
                Text(RecallLocalization.both("\(workspace.availableIDs(citations).count) 条", "\(workspace.availableIDs(citations).count) sources"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
            TextField(RecallLocalization.both("搜索标题或应用", "Search titles or apps"), text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { _, _ in page = 0 }
            Divider()
            results
            Divider()
            pagination
        }
        .padding(16).frame(width: 390, height: 430)
        .background(RecallPalette.surface)
        .task(id: key) { await load() }
    }

    @ViewBuilder private var results: some View {
        if let visible {
            if visible.rows.isEmpty {
                Text(RecallLocalization.both("没有匹配的来源", "No matching sources"))
                    .foregroundStyle(RecallPalette.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id("source-list-top")
                            ForEach(visible.rows) { row in
                                Button { onOpen(row.id) } label: { sourceRow(row) }
                                    .buttonStyle(.plain)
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

    private func sourceRow(_ row: ChatSourceRow) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "doc.text").foregroundStyle(RecallPalette.accent).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title.isEmpty ? RecallLocalization.text("时间线") : row.title)
                    .font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                Text(row.app + " · " + row.createdAt.formatted(.dateTime.month().day().hour().minute()))
                    .font(.system(size: 11)).foregroundStyle(RecallPalette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(RecallPalette.secondary)
        }.padding(.vertical, 10).padding(.horizontal, 3).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
    private var pagination: some View {
        HStack(spacing: 10) {
            if let visible {
                Text("\(visible.firstPosition)–\(visible.lastPosition) / \(visible.total)")
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                Spacer()
                Button(RecallLocalization.text("上一页")) { page = max(0, visible.page - 1) }.disabled(visible.page == 0)
                Button(RecallLocalization.text("下一页")) { page = visible.page + 1 }.disabled(visible.page + 1 >= visible.pageCount)
            } else { Text(" ").font(.caption); Spacer() }
        }.font(.caption).buttonStyle(.borderless)
    }
    private func load() async {
        let requested = key, snapshot = workspace.snapshot()
        failed = false
        do {
            if !requested.search.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            try Task.checkCancellation()
            let worker = Task.detached(priority: .userInitiated) {
                try snapshot.page(citations: requested.citations, search: requested.search, page: requested.page)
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
            contentHash: "preview-source-\(index)", ocrText: "合成的来源正文，点击详情后才读取完整记录。")
        record.summary = index.isMultiple(of: 2) ? "Atlas 发布流程核对 \(index + 1)" : "Nova 方案与验收边界 \(index + 1)"
        return record
    }
    var body: some View {
        ChatSourcesPopover(workspace: workspace, citations: Array(Self.records.dropFirst(2).map(\.id)), onOpen: { _ in })
            .onAppear { workspace.update(RecallState(captures: Self.records)) }
    }
}
