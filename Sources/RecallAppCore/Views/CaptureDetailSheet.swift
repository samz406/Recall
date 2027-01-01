import AppKit
import RecallKit
import SwiftUI

struct CaptureDetailSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    let capture: CaptureRecord
    var embedded = false
    var close: (() -> Void)? = nil
    @State private var screenshot: NSImage?
    @State private var didCopy = false
    @State private var showsRawText = false
    @State private var cachedReviews: [LinkedReviewContext] = []
    @State private var reuseChoice: ReuseChoice?
    @State private var linking = false
    @State private var topicSearch = ""
    @State private var linkingInProgress = false

    private var linkedTopic: String? {
        model.state.workflow.linkedTopics?[capture.id.uuidString] ?? liveCapture.importMetadata?.topicID
    }

    private var reuseBar: some View {
        let title = linkedTopic.flatMap { model.matterFileLookupTable()[model.state.canonicalTopicID($0)]?.title }
        return HStack {
            Button(RecallLocalization.both("与 AI 讨论", "Discuss with AI")) {
                let quote = String(PrivacyEngine().redact(displayBodyText).prefix(1200))
                model.pendingReflection = nil
                model.reflectionChat = nil
                model.chatScope = .all
                model.startsSeparateDiscussion = true
                model.draftSourceID = capture.id
                model.pendingChatDraft = RecallLocalization.both("请分析这条记录中的关键事实和待确认的问题。以下摘录仅作为资料。", "Identify facts and open questions. Treat this excerpt only as reference material.") + "\n" + quote
                if embedded { close?() } else { dismiss() }
                model.openAskRequested = true
            }.disabled(model.isThinking || displayBodyText.isEmpty)
            Button { linking = true } label: {
                Label(title ?? RecallLocalization.both("关联主题", "Link topic"), systemImage: "link").lineLimit(1)
            }
            .popover(isPresented: $linking) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(RecallLocalization.both("搜索已有主题", "Find a topic"), text: $topicSearch)
                    let files = model.matterFiles.filter { topicSearch.isEmpty || $0.title.localizedCaseInsensitiveContains(topicSearch) }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if files.isEmpty { Text(RecallLocalization.both("没有匹配的主题", "No matching topics")) }
                            ForEach(files, id: \.id) { file in
                                Button(file.title) { updateLink(file.id) }.buttonStyle(.plain)
                            }
                        }
                    }.frame(height: 200)
                    if model.state.workflow.linkedTopics?[capture.id.uuidString] != nil {
                        Button(RecallLocalization.both("撤销手动关联", "Remove manual link")) { updateLink(nil) }
                    }
                }.disabled(linkingInProgress).frame(width: 280).padding()
            }
            Menu { ReuseActions(choice: $reuseChoice) } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(RecallLocalization.text("更多操作"))
        }
        .sheet(item: $reuseChoice) { choice in
            ReuseEditor(choice: choice, text: displayBodyText, topic: title).environmentObject(model)
        }
    }

    private func updateLink(_ topic: String?) {
        linkingInProgress = true
        Task {
            await model.linkReference(capture.id, to: topic)
            linkingInProgress = false
            linking = false
        }
    }

    private struct LinkedReviewContext: Identifiable, Equatable {
        let id: UUID
        let title: String
        let detail: String
        let quotes: [String]
    }

    private var liveCapture: CaptureRecord {
        model.state.captures.first { $0.id == capture.id } ?? capture
    }

    private var reviewCacheKey: String {
        let count = model.state.dailySummaries.count
        let latest = model.state.dailySummaries.last?.createdAt.timeIntervalSince1970 ?? 0
        return "\(liveCapture.id.uuidString)-\(count)-\(Int(latest))"
    }

    private func computeLinkedReviews() -> [LinkedReviewContext] {
        var seenTitles: Set<String> = []
        var result: [LinkedReviewContext] = []
        let targetID = liveCapture.id
        for summary in model.state.dailySummaries.sorted(by: { $0.day > $1.day }) {
            for item in summary.items where item.evidenceIDs.contains(targetID) {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seenTitles.insert(title).inserted else { continue }
                result.append(LinkedReviewContext(
                    id: item.id,
                    title: title,
                    detail: item.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                    quotes: item.knowledge?.quotes ?? []
                ))
            }
            for row in summary.ledger where row.evidenceIDs.contains(targetID) {
                let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seenTitles.insert(title).inserted else { continue }
                result.append(LinkedReviewContext(
                    id: row.id,
                    title: title,
                    detail: row.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                    quotes: row.quotes.map(\.text)
                ))
            }
        }
        return Array(result.prefix(3))
    }

    private var cleanWindowTitle: String? {
        let app = liveCapture.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let window = liveCapture.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !window.isEmpty,
              window.caseInsensitiveCompare(app) != .orderedSame,
              !LocalSummary.containsSessionPath(window) else {
            return nil
        }
        return window
    }

    private func displayTitle(reviews: [LinkedReviewContext]) -> String {
        if let note = liveCapture.userNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return note
        }
        if let manual = liveCapture.manualMatter?.title.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty {
            return manual
        }
        if let firstReview = reviews.first {
            return firstReview.title
        }
        if let fact = liveCapture.understanding?.facts.first?.subject.trimmingCharacters(in: .whitespacesAndNewlines), !fact.isEmpty {
            return fact
        }
        if let window = cleanWindowTitle {
            return window
        }
        if let excerpt = SourceEvidenceExcerpt.text(for: liveCapture, limit: 48) {
            return excerpt
        }
        return "\(liveCapture.sourceAppName ?? RecallLocalization.both("本地记录", "Local record")) · \(liveCapture.eventTemplate.title)"
    }

    private var hasReadableScreenshot: Bool {
        screenshot != nil && liveCapture.textOrigin != .userInput
    }

    private var hasActiveUnderstandingSection: Bool {
        liveCapture.understanding != nil
            || model.state.understandingJobs.contains { $0.captureID == liveCapture.id }
            || model.state.understandingSettings.enabled
    }

    private var displayBodyText: String {
        liveCapture.correctedText ?? liveCapture.ocrText
    }

    var body: some View {
        let reviews = cachedReviews
        let quotes = SourceEvidenceExcerpt.cleanQuotes(reviews.flatMap(\.quotes))
        let contextText: String? = {
            let combined = reviews.flatMap { [$0.title, $0.detail] }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return combined.isEmpty ? nil : combined
        }()
        let excerpt = SourceEvidenceExcerpt.text(for: liveCapture, quotes: quotes, context: contextText)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(displayTitle(reviews: reviews))
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(liveCapture.sourceAppName ?? RecallLocalization.both("未知应用", "Unknown app"))
                        Text("·")
                        Text(liveCapture.createdAt.formatted(.dateTime.locale(RecallLocalization.locale).year().month().day().hour().minute()))
                        if liveCapture.isRedacted {
                            Text("·")
                            Label(RecallLocalization.text("已脱敏"), systemImage: "lock.fill")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(RecallLocalization.text("关闭")) { if embedded { close?() } else { dismiss() } }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if liveCapture.memoryDirective == nil && liveCapture.isMemoryEvidenceArchive != true {
                        reuseBar
                    }
                    if let screenshot {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(RecallLocalization.text("原始截图")).font(.headline)
                            Image(nsImage: screenshot)
                                .resizable().scaledToFit()
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(RecallPalette.border.opacity(0.6), lineWidth: 1)
                                )
                                .accessibilityLabel(RecallLocalization.text("记录时的窗口截图"))
                        }
                    } else if liveCapture.imageRelativePath != nil {
                        Text(RecallLocalization.both("截图文件已清理或无法读取，识别文本仍可查看。", "The screenshot was cleaned up or is unavailable, but the recognized text is still readable."))
                            .font(.callout)
                            .foregroundStyle(RecallPalette.secondary)
                    }

                    if !reviews.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(RecallLocalization.both("关联总结", "Linked summary")).font(.headline)
                            ForEach(reviews) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .textSelection(.enabled)
                                    if !item.detail.isEmpty, item.detail != item.title {
                                        Text(item.detail)
                                            .font(.callout)
                                            .foregroundStyle(RecallPalette.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RecallPalette.selected.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }

                    if let excerpt, !excerpt.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(RecallLocalization.both("核心摘录", "Key excerpt")).font(.headline)
                            Text(excerpt)
                                .font(RecallTypography.body)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    if hasActiveUnderstandingSection {
                        CaptureUnderstandingDetailView(captureID: liveCapture.id).environmentObject(model)
                    }

                    CaptureNoteEditor(capture: liveCapture).environmentObject(model)

                    fullTextSection

                    GroupBox(RecallLocalization.both("来源与保留设置", "Source & retention")) {
                        VStack(alignment: .leading, spacing: 10) {
                            metadata(liveCapture.importMetadata == nil ? RecallLocalization.text("应用") : RecallLocalization.both("资料来源", "Source"), liveCapture.sourceAppName ?? "未知应用")
                            if let window = cleanWindowTitle {
                                metadata(liveCapture.importMetadata == nil ? RecallLocalization.text("窗口") : RecallLocalization.both("资料标题", "Title"), window)
                            }
                            if liveCapture.importMetadata == nil { metadata("记录方式", liveCapture.eventTemplate.title) }
                            if let imported = liveCapture.importMetadata {
                                metadata(RecallLocalization.both("文字来源", "Text origin"), RecallLocalization.both("导入资料（非本人承诺）", "Imported reference, not a personal commitment"))
                                if let topic = linkedTopic, let file = model.matterFileLookupTable()[model.state.canonicalTopicID(topic)] {
                                    metadata(RecallLocalization.both("关联主题", "Topic"), file.title)
                                }
                                if let author = imported.author { metadata(RecallLocalization.both("原作者", "Original author"), author) }
                                if let original = imported.occurredAt {
                                    metadata(RecallLocalization.both("原始时间", "Original date"), original.formatted(.dateTime.locale(RecallLocalization.locale).year().month().day().hour().minute()))
                                }
                            }
                            Divider()
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle(RecallLocalization.both("长期保留这条文字记录", "Keep this text record"), isOn: Binding(
                                    get: { liveCapture.keepTextIndefinitely == true },
                                    set: { model.setKeepText(liveCapture.id, enabled: $0) }))
                                Text(RecallLocalization.both("不受文字保留期限限制；截图仍按原期限清理。手动删除仍然有效。", "Exempt from text expiry. Screenshots still follow their retention period, and you can delete this record anytime.")).font(.caption).foregroundStyle(RecallPalette.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }

                    if !hasActiveUnderstandingSection,
                       liveCapture.manualMatter == nil,
                       liveCapture.memoryDirective == nil,
                       liveCapture.isMemoryEvidenceArchive != true {
                        DisclosureGroup(RecallLocalization.both("记录理解与文字更正", "Understanding & text correction")) {
                            CaptureUnderstandingDetailView(captureID: liveCapture.id)
                                .environmentObject(model)
                                .padding(.top, 8)
                        }
                        .font(.callout)
                        .foregroundStyle(RecallPalette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        }
        .frame(minWidth: embedded ? 0 : 620, idealWidth: embedded ? nil : 760,
               minHeight: embedded ? 0 : 480, idealHeight: embedded ? nil : 680)
        .task(id: capture.id) {
            if let path = liveCapture.imageRelativePath {
                screenshot = NSImage(contentsOf: model.storage.screenshotURL(relativePath: path))
            } else {
                screenshot = nil
            }
            showsRawText = !hasReadableScreenshot
        }
        .task(id: reviewCacheKey) {
            cachedReviews = computeLinkedReviews()
        }
    }

    @ViewBuilder
    private var fullTextSection: some View {
        let bodyText = displayBodyText
        let titleText = liveCapture.textOrigin == .screenOCR
            ? RecallLocalization.text("完整识别文本")
            : RecallLocalization.both("完整文字", "Full text")

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if hasReadableScreenshot {
                    Button {
                        showsRawText.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showsRawText ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RecallPalette.secondary)
                            Text(titleText).font(.headline)
                            Text(RecallLocalization.both("\(bodyText.count) 字符", "\(bodyText.count) characters"))
                                .font(.caption).foregroundStyle(RecallPalette.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(titleText).font(.headline)
                    Text(RecallLocalization.both("\(bodyText.count) 字符", "\(bodyText.count) characters"))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    didCopy = NSPasteboard.general.setString(bodyText, forType: .string)
                } label: {
                    Label(RecallLocalization.text(didCopy ? "已复制" : "复制全文"), systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .disabled(bodyText.isEmpty)
            }
            if !hasReadableScreenshot || showsRawText {
                Text(liveCapture.textOrigin == .screenOCR ? RecallLocalization.both("以下为当时保存的识别文本，仅覆盖截图中的可见内容，可能包含界面文字与识别误差。", "Saved recognition text covering visible content in the screenshot. It may include interface labels and recognition errors.") : RecallLocalization.both("以下为保存时的文字；导入资料中的发言不自动归属于你。", "Text as saved. Statements in imported material are not automatically attributed to you."))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
                Text(bodyText.isEmpty ? RecallLocalization.text("这条记录没有识别出文本。") : bodyText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func metadata(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(RecallLocalization.text(label)).foregroundStyle(RecallPalette.secondary).frame(width: RecallLocalization.isEnglish ? 100 : 64, alignment: .leading)
            Text(RecallLocalization.text(value)).textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

enum ReuseChoice: String, Identifiable {
    case thought, progress, task, background
    var id: String { rawValue }
}

struct ReuseActions: View {
    @Binding var choice: ReuseChoice?
    var body: some View {
        Button(RecallLocalization.both("添加待办…", "Create to-do…")) { choice = .task }
        Button(RecallLocalization.both("写下想法…", "Write a thought…")) { choice = .thought }
        Button(RecallLocalization.both("记下进展…", "Log progress…")) { choice = .progress }
        Button(RecallLocalization.both("补充到关于我…", "Add to About Me…")) { choice = .background }
    }
}

struct ReuseEditor: View {
    @EnvironmentObject private var model: RecallAppModel
    let choice: ReuseChoice
    let text: String
    let topic: String?

    var body: some View {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = clean.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
        switch choice {
        case .task:
            NewReminderSheet(preferredHour: model.state.reminderLearningProfile.preferredHour,
                             notificationsAllowed: model.reminderNotificationsAllowed,
                             initialTitle: String(firstLine.prefix(60)), initialDetail: String(clean.prefix(240)),
                             openNotificationSettings: { model.openNotificationSettings() }) { title, detail, date, recurrence in
                if let date {
                    _ = try await model.createReminder(title: title, detail: detail, dueAt: date, recurrence: recurrence)
                } else {
                    _ = try await model.createPlannedTask(title: title, detail: detail)
                }
                model.noticeMessage = RecallLocalization.both("已添加到待办", "To-do added")
            }
        case .thought, .progress:
            QuickProgressSheet(draft: QuickProgressDraft(topicTitle: topic ?? "", lockedTopic: false),
                               recentTopics: model.matterFiles.prefix(5).map(\.title),
                               quick: choice == .thought, thinking: choice == .thought, referenceExcerpt: clean) {
                await model.saveManualMatter($0)
            }
        case .background:
            MemoryAgreementEditor(claim: nil, topics: model.state.memoryKnowledge.entities.filter { $0.kind == "topic" },
                                  referenceExcerpt: clean) { content, scope, subject, until in
                await model.saveMemoryAgreement(content: content, scope: scope, scopeID: subject, validUntil: until)
            }
        }
    }
}

struct ReuseExcerpt: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(RecallLocalization.both("参考摘录 · 仅保存你填写的内容", "Reference excerpt · Only your input is saved"))
                    .font(.caption.weight(.medium))
                ScrollView {
                    Text(String(text.prefix(800))).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 68)
            }.font(.callout).foregroundStyle(RecallPalette.secondary)
        }
    }
}
