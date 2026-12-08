import SwiftUI
import RecallKit

struct ChatAnswerSources: View {
    @EnvironmentObject private var model: RecallAppModel
    @ObservedObject var workspace: ChatSourcesWorkspace
    let citations: [UUID]
    var appliedClaimIDs: [UUID] = []
    var appliedPersonaDimensions: [PersonaDimension] = []
    var appliedStyleBadges: [String] = []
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

    private var liveStyleBadges: [String] {
        guard model.state.memoryKnowledgeSettings.referencesEnabled, !appliedStyleBadges.isEmpty else { return [] }
        let activeNow = Set(model.state.memoryKnowledgeSettings.effectiveResponsePreferences.activeBadges)
        return appliedStyleBadges.filter { activeNow.contains($0) }
    }

    package var body: some View {
        let numbered = workspace.numberedEntries(for: citations).compactMap { entry -> ChatSourceRow? in
            guard entry.record != nil else { return nil }
            return workspace.row(for: entry.id, citationNumber: entry.number)
        }
        let ids = numbered.map(\.id)
        let appliedClaims = liveAppliedClaims
        let styleBadges = liveStyleBadges
        let personalTotal = appliedClaims.count + (styleBadges.isEmpty ? 0 : 1)

        VStack(alignment: .leading, spacing: 8) {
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

            HStack(spacing: 8) {
                if ids.count == 1, let id = ids.first, workspace.record(id: id)?.memoryDirective != nil,
                   model.state.messages.last?.role == .assistant, model.state.messages.last?.content.hasPrefix("已记住：") == true,
                   model.state.messages.last?.citations == citations,
                   model.state.memoryKnowledge.claims.contains(where: { $0.usable() && $0.sourceIDs.contains(id) }) {
                    Button(RecallLocalization.both("撤销记住", "Undo remember")) { model.undoRemembering(id) }.font(.caption)
                }
                ForEach(Array(numbered.prefix(2))) { row in
                    ChatSourceCapsuleButton(row: row) { open(row.id) }
                }
                if numbered.count > 2 {
                    let remaining = numbered.dropFirst(2).map {
                        ChatSourceIndex.NumberedCitation(number: $0.citationNumber ?? 0, id: $0.id)
                    }
                    Button { showsSources = true } label: {
                        HStack(spacing: 5) {
                            Text(RecallLocalization.both("另有 \(numbered.count - 2) 条来源", "\(numbered.count - 2) more sources"))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }.font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RecallPalette.border.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).fixedSize()
                        .popover(isPresented: $showsSources, arrowEdge: .bottom) {
                            ChatSourcesPopover(workspace: workspace, numberedCitations: remaining, onOpen: open)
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
    let row: ChatSourceRow
    let onOpen: () -> Void
    @State private var isHovered = false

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
        return raw.count > 26 ? String(raw.prefix(26)) + "…" : raw
    }

    private var hoverSummary: String {
        let prefix = row.citationNumber.map { "[\($0)] " } ?? ""
        let titleLine = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let metaLine = "\(appLabel) · \(timeLabel)"
        if titleLine.isEmpty {
            return prefix + metaLine
        }
        return "\(prefix)\(titleLine)\n\(metaLine)"
    }

    package var body: some View {
        Button(action: onOpen) {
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

/// Bounded rows in a real popover: opening it never constructs a menu of hundreds of OCR summaries.
package struct ChatSourcesPopover: View {
    @ObservedObject var workspace: ChatSourcesWorkspace
    let numberedCitations: [ChatSourceIndex.NumberedCitation]
    let onOpen: (UUID) -> Void
    @State private var search = ""
    @State private var page = 0
    @State private var loaded: ChatSourcePage?
    @State private var loadedKey: QueryKey?
    @State private var failed = false

    package init(workspace: ChatSourcesWorkspace, numberedCitations: [ChatSourceIndex.NumberedCitation], onOpen: @escaping (UUID) -> Void) {
        self.workspace = workspace
        self.numberedCitations = numberedCitations
        self.onOpen = onOpen
    }

    package init(workspace: ChatSourcesWorkspace, citations: [UUID], onOpen: @escaping (UUID) -> Void) {
        self.workspace = workspace
        self.numberedCitations = citations.enumerated().map {
            ChatSourceIndex.NumberedCitation(number: $0.offset + 1, id: $0.element)
        }
        self.onOpen = onOpen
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

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(RecallLocalization.both("更多来源", "More sources")).font(.headline)
                Spacer()
                Text(RecallLocalization.both("\(workspace.availableIDs(citationIDs).count) 条", "\(workspace.availableIDs(citationIDs).count) sources"))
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
        let appLabel = row.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? RecallLocalization.text("时间线") : row.app
        let timeLabel = row.createdAt.formatted(.dateTime.month().day().hour().minute())
        return HStack(alignment: .top, spacing: 9) {
            if let number = row.citationNumber, number > 0 {
                Text("[\(number)]")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "doc.text").foregroundStyle(RecallPalette.accent).padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 4) {
                if row.title.isEmpty {
                    Text("\(appLabel) · \(timeLabel)")
                        .font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                } else {
                    Text(row.title)
                        .font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    Text("\(appLabel) · \(timeLabel)")
                        .font(.system(size: 11)).foregroundStyle(RecallPalette.secondary).lineLimit(1)
                }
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
