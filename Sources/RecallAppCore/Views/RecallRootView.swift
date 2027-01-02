import RecallKit
import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

package struct RecallRootView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: RecallAppModel
    @AppStorage(RecallLocalization.languageKey) private var interfaceLanguage = "system"
    @State private var section: SidebarSection? = .today
    @State private var showingRecordSheet = false
    @State private var returnSection: SidebarSection?

    package init() {}

    package var body: some View {
        NavigationSplitView {
            RecallSidebarView(section: $section)
                .navigationSplitViewColumnWidth(min: 180, ideal: 196, max: 220)
                .navigationTitle("")

        } detail: {
            Group {
                switch section ?? .today {
                case .today: TodayWorkspaceView()
                case .matters: MatterWorkspaceView { topicID in
                    model.startTopicConversation(topicID)

                }
                case .chat: ChatView()
                case .privacy: PrivacyAndModelView()
                }
            }
            .background(RecallPalette.background)
            .toolbar {
                activityToolbar
                // The topic panel is drawn in the content view, under the AppKit toolbar.
                // Hide these items while it is open so their pills do not sit on top of the dimming layer.
                if model.topicToOpen == nil {
                    // Separate toolbar items so macOS can move what does not fit into
                    // the system overflow menu. A single HStack was clipped at the edge.
                    if let back = returnSection {
                        ToolbarItem(id: "recall-return", placement: .automatic) {
                            Button { section = back; returnSection = nil } label: { Label(RecallLocalization.text("返回"), systemImage: "arrow.left") }
                        }
                    }
                    ToolbarItem(id: "recall-record", placement: .automatic) {
                        Menu {
                            if let target = model.lastExternalTarget, let rule = model.state.rules.first(where: { $0.template == .manualMoment && $0.isEnabled }) {
                                Button(RecallLocalization.both("记录当前窗口 · ", "Capture window · ") + target.appName) { model.record(rule: rule, targetOverride: target) }.disabled(model.isRecording || model.state.privacy.screenCapturePaused)
                            } else {
                                Button(RecallLocalization.both("记录当前窗口", "Capture window")) {}.disabled(true)
                            }
                            Button(RecallLocalization.both("快速记录…", "Quick note…")) { model.showsTextEntry = true }
                            Button(RecallLocalization.both("添加资料…", "Add reference…")) { model.referenceRequest = ReferenceRequest() }
                        } label: { Label(RecallLocalization.text("记录此刻"), systemImage: "camera.viewfinder") }
                            .help(RecallLocalization.both("记录当前窗口、快速记录或添加资料", "Capture a window, write a note or add a reference"))
                    }
                    ToolbarItem(id: "recall-search", placement: .automatic) {
                        Button { model.showsGlobalSearch = true } label: { Label(RecallLocalization.text("搜索记忆"), systemImage: "magnifyingglass") }
                            .keyboardShortcut("f", modifiers: [.command, .shift])
                            .labelStyle(.titleAndIcon)
                    }
                    ToolbarItem(id: "recall-tasks", placement: .automatic) {
                        activityButton
                    }
                    ToolbarItem(id: "recall-trailing-inset", placement: .automatic) {
                        Color.clear.frame(width: 16, height: 12).accessibilityHidden(true)
                    }
                }
            }
        }
        .environment(\.locale, RecallLocalization.locale)
        .onChange(of: interfaceLanguage) { _, _ in model.noticeMessage = nil }
        .onAppear {
            model.openMainWindow = { openWindow(id: "main"); RecallAppDelegate.activateMainWindow() }
            if !model.isPreview && !model.isLoadingSavedState && model.state.captures.isEmpty && !model.state.workflow.onboardingCompleted { model.showsOnboarding = true }
            if model.openAskRequested { section = .chat; model.openAskRequested = false }
        }
        .onChange(of: model.openAskRequested) { _, requested in
            if requested {
                if section != .chat { returnSection = section }
                section = .chat
                model.openAskRequested = false
            }
        }
        .onChange(of: model.openMattersSectionRequested) { _, requested in
            if requested {
                returnSection = section
                section = .matters
                DispatchQueue.main.async { model.openMattersSectionRequested = false }
            }
        }
        .onChange(of: model.reviewsRequested) { _, requested in if requested { section = .today; DispatchQueue.main.async { model.reviewsRequested = false } } }
        .onReceive(NotificationCenter.default.publisher(for: .recallOpenAsk)) { _ in section = .chat }
        .onOpenURL { url in
            model.pendingEvidenceURL = url; model.resolveEvidenceURL()
        }
        .onChange(of: model.isLoadingSavedState) { _, loading in
            if !loading && model.state.captures.isEmpty && !model.state.workflow.onboardingCompleted { model.showsOnboarding = true }
        }
        .sheet(isPresented: $model.showsOnboarding) { FirstMomentView().environmentObject(model) }
        .sheet(isPresented: $model.showsModelConnectionSheet) { QuickModelSetupSheet().environmentObject(model) }
        .sheet(isPresented: $model.showsTextEntry) { TextEvidenceEntrySheet().environmentObject(model) }
        .sheet(item: $model.referenceRequest) { request in
            ReferenceImportSheet(request: request).environmentObject(model)
        }
        .sheet(isPresented: $model.showsHistoricalRecordSheet) {
            ManualMatterSheet { await model.saveManualMatter($0) }
        }
        .sheet(isPresented: $model.showsThoughtComposer) { ThoughtComposerSheet().environmentObject(model) }
        .onChange(of: model.navigationRevision) { _, _ in
            let target = model.destination
            guard let target else { return }
            model.showsTaskHistory = false
            switch target {
            case .topic(let id):
                // Open the topic sheet directly over the current page (e.g. Today → Overview)
                // so closing the sheet leaves the user right where they clicked, without switching sections.
                model.topicToOpen = id
                model.destination = nil
            case .record:
                returnSection = section
                section = .matters
            case .daily(let id):
                returnSection = section
                model.dailyToOpen = id
                section = .today
            case .review(let id):
                returnSection = section
                model.foregroundWeeklyReview = nil
                model.weeklyReportToOpen = id
                section = .today
            case .reminder:
                returnSection = section
                section = .today
            case .knowledge(let id):
                returnSection = section
                model.knowledgeToOpen = id
                section = .matters
            }
        }
        .overlay {
            ZStack {
                if let id = model.topicToOpen {
                    TopicDetailOverlay(topicID: id)
                        .environmentObject(model)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(model.topicToOpen != nil)
            .animation(.easeOut(duration: 0.16), value: model.topicToOpen)
        }
        .sheet(item: $model.summaryFeedbackTarget) { SummaryFeedbackSheet(target: $0).environmentObject(model) }
        .sheet(isPresented: $model.showsSummaryFeedbackHistory) { SummaryFeedbackHistoryView().environmentObject(model) }
        .sheet(isPresented: $model.showsGlobalSearch) { GlobalMemorySearchSheet().environmentObject(model) }
        .sheet(item: $model.sourceToOpen) { CaptureDetailSheet(capture: $0).environmentObject(model) }
        .sheet(item: $model.reminderDraft) { reminder in
            ReminderScheduleSheet(reminder: reminder, preferredHour: model.state.reminderLearningProfile.preferredHour) { date, recurrence in
                model.approveReminder(reminder, dueAt: date, recurrence: recurrence)
            }.environmentObject(model)
        }
        .sheet(isPresented: $showingRecordSheet) {
            RecordSheet()
                .environmentObject(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .recallOpenReminders)) { _ in
            section = .today
        }
        .onReceive(NotificationCenter.default.publisher(for: .recallOpenWeeklyReview)) { note in
            if let raw = note.userInfo?["weeklyReportID"] as? String, let id = UUID(uuidString: raw) {
                model.destination = .review(id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .recallOpenDailyReview)) { note in
            if let id = note.userInfo?["dailySummaryID"] as? String, let uuid = UUID(uuidString: id) {
                model.weeklyReportToOpen = nil
                model.reviewTopicToOpen = nil
                model.dailyToOpen = uuid
                model.reviewsRequested = true
            }
            section = .today
        }
        .modifier(RecallNoticeAndUndoModifier())
        .modifier(RecallCaptureEntryPoints())
    }

    @ToolbarContentBuilder
    private var activityToolbar: some ToolbarContent {
        if model.isRecording && model.topicToOpen == nil {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                activityToolbarItem.sharedBackgroundVisibility(.hidden)
            } else {
                activityToolbarItem
            }
            #else
            activityToolbarItem
            #endif
        }
    }

    /// Idle: a compact clock icon (tooltip and accessibility label kept). Running or failed: spell out the specific local activity.
    @ViewBuilder private var activityButton: some View {
        let runningTasks = model.tasks.filter(\.isRunning)
        let activeTask = runningTasks.first
        let running = activeTask != nil
        let warning = model.tasks.first { $0.state == .failed && $0.actionRequired != nil }?.actionRequired
        let failed = warning != nil
        let name = RecallLocalization.text("后台进度")
        let status: String = if let warning {
            warning
        } else if let activeTask {
            runningActivityTitle(for: activeTask, count: runningTasks.count)
        } else {
            name
        }
        let helpText: String = if let warning {
            warning
        } else if let activeTask {
            [activeTask.kind, activeTask.target, activeTask.phase]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        } else {
            RecallLocalization.text("查看处理进度和结果")
        }
        let icon = failed ? "exclamationmark.triangle" : running ? "clock.badge" : "clock"
        let button = Button { model.showsTaskHistory.toggle() } label: { Label(status, systemImage: icon) }
            .help(helpText)
            .accessibilityLabel(status)
            .popover(isPresented: $model.showsTaskHistory) { RecallTaskHistory().environmentObject(model) }
        if running {
            button.labelStyle(.titleAndIcon)
        } else {
            button.labelStyle(.iconOnly)
        }
    }

    private func runningActivityTitle(for task: RecallTaskStatus, count: Int) -> String {
        let base: String
        if task.isCancelling {
            base = RecallLocalization.both("正在取消…", "Cancelling…")
        } else {
            switch task.kind {
            case "主题小结":
                base = RecallLocalization.both("正在整理小结…", "Summarizing topic…")
            case "每日回顾":
                base = RecallLocalization.both("正在整理今日回顾…", "Building daily review…")
            case "周期回顾":
                base = RecallLocalization.both("正在整理周期回顾…", "Building review…")
            case "整理记录", "整理记忆":
                base = RecallLocalization.both("正在本地整理记录…", "Organizing records…")
            case "发现待办":
                base = RecallLocalization.both("正在识别待办…", "Checking action items…")
            case "处理反馈":
                base = RecallLocalization.both("正在应用反馈…", "Applying feedback…")
            case "重新分析认知脉络", "Rebuild cognition":
                base = RecallLocalization.both("正在整理认知脉络…", "Updating cognition…")
            default:
                base = RecallLocalization.isEnglish ? "Running \(task.kind)…" : "正在\(task.kind)…"
            }
        }
        return count > 1 ? "\(base) (\(count))" : base
    }

    private var activityToolbarItem: some ToolbarContent {
        ToolbarItem(id: "recall-activity", placement: .automatic) {
            // Informational progress, not a button. Keep its host square and opt out
            // of the shared glass above so the toolbar cannot draw a narrow capsule.
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .frame(width: 28, height: 28)
                .help(model.isRecording ? "正在保存记录" : "正在处理内容")
                .accessibilityLabel(model.isRecording ? "正在保存记录" : "正在处理内容")
        }
    }


}

private struct RecallSidebarView: View {
    @EnvironmentObject private var model: RecallAppModel
    @Binding var section: SidebarSection?
    private var proposedReminderCount: Int { model.proposedReminderCount }
    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 25) {
                    sidebarGroup("", entries: [(.today, "今天", "sun.max"), (.matters, "记忆", "square.stack.3d.up"),
                                               (.chat, "问一问", "bubble.left.and.bubble.right"), (.privacy, "设置", "gearshape")])
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 12)
                .padding(.top, 40)
                .padding(.bottom, 12)
            }.background(RecallPalette.sidebar)
    }
    private func sidebarGroup(_ title: String, entries: [(SidebarSection, String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !title.isEmpty { Text(RecallLocalization.text(title)).font(.caption).foregroundStyle(RecallPalette.secondary).padding(.horizontal, 12).padding(.bottom, 5) }
            ForEach(entries, id: \.0) { item in
                Button { section = item.0 } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.2).frame(width: 18)
                        Text(RecallLocalization.text(item.1)).fontWeight(section == item.0 ? .semibold : .regular)
                        Spacer(minLength: 0)
                        let pendingTodayBadge = proposedReminderCount + model.state.attentionInbox.count
                        if item.0 == .today && section != .today && pendingTodayBadge > 0 {
                            Text("\(pendingTodayBadge)")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RecallPalette.surface, in: Capsule())
                                .help(RecallLocalization.both("「今天」有 \(pendingTodayBadge) 项待确认或未读通知", "\(pendingTodayBadge) items to confirm in Today"))
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 10)
                        .foregroundStyle(section == item.0 ? RecallPalette.accent : RecallPalette.text)
                        .background(section == item.0 ? RecallPalette.selected : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).focusEffectDisabled(false).accessibilityAddTraits(section == item.0 ? .isSelected : [])
            }
        }
    }

}

/// Renders the same sidebar and page without the OS compositor's split-view material layer.
private struct RecallNavigationPreview: View {
    @State private var section: SidebarSection? = .today
    var body: some View {
        HStack(spacing: 0) {
            RecallSidebarView(section: $section).frame(width: 196)
            MatterWorkspaceView(continueChat: { _ in })
        }
    }
}

private struct DeletionUndoBanner: View {
    let item: RecentlyDeletedMemory
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash.circle.fill")
                .font(.title3)
                .foregroundStyle(RecallPalette.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(RecallLocalization.text("已移到最近删除"))
                    .font(.subheadline.weight(.semibold))
                Text(item.label)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(1)
            }
            Button(RecallLocalization.text("撤销"), action: undo)
                .buttonStyle(.borderedProminent)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(RecallPalette.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
        .shadow(color: RecallPalette.shadow.opacity(0.16), radius: 14, y: 6)
    }
}

/// Toast and undo banners extracted so the root view modifier chain type-checks instantaneously.
private struct RecallNoticeAndUndoModifier: ViewModifier {
    @EnvironmentObject private var model: RecallAppModel
    @State private var noticeDismissal: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if let notice = model.noticeMessage, model.topicActionUndo == nil, model.addedTodayUndo == nil {
                    NoticeBanner(text: notice) {
                        model.noticeMessage = nil
                    }
                    .frame(width: 380)
                    .padding(.top, 54)
                    .padding(.trailing, 22)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(100)
                }
            }
            .overlay(alignment: .bottom) {
                bottomBanner
            }
            .animation(.easeInOut(duration: 0.22), value: model.noticeMessage)
            .animation(.easeInOut(duration: 0.2), value: model.topicActionUndo)
            .animation(.easeInOut(duration: 0.2), value: model.addedTodayUndo?.id)
            .animation(.easeInOut(duration: 0.22), value: model.activeCognitionEcho?.id)
            .task(id: model.addedTodayUndo?.id) {
                guard let id = model.addedTodayUndo?.id else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, model.addedTodayUndo?.id == id else { return }
                model.addedTodayUndo = nil
            }
            .task(id: model.activeCognitionEcho?.id) {
                guard let id = model.activeCognitionEcho?.id else { return }
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, model.activeCognitionEcho?.id == id else { return }
                model.dismissCognitionEcho()
            }
            .task(id: model.topicActionUndo?.id) {
                guard let id = model.topicActionUndo?.id else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, model.topicActionUndo?.id == id else { return }
                model.topicActionUndo = nil
            }
            .task(id: model.deletionUndoNotice?.id) {
                guard let id = model.deletionUndoNotice?.id else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, model.deletionUndoNotice?.id == id else { return }
                model.dismissDeletionUndoNotice()
            }
            .task(id: model.deletedConversationUndo?.id) {
                guard let id = model.deletedConversationUndo?.id else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, model.deletedConversationUndo?.id == id else { return }
                model.dismissDeletedConversationUndo()
            }
            .onChange(of: model.noticeMessage) { _, notice in
                noticeDismissal?.cancel()
                guard notice != nil else { return }
                noticeDismissal = Task {
                    try? await Task.sleep(nanoseconds: 3_800_000_000)
                    guard !Task.isCancelled else { return }
                    model.noticeMessage = nil
                }
            }
            .onDisappear {
                noticeDismissal?.cancel()
            }
    }

    @ViewBuilder
    private var bottomBanner: some View {
        if let added = model.addedTodayUndo {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(RecallPalette.accent)
                Text(RecallLocalization.both("已确认待办，进入「待处理」", "Confirmed — moved to Pending"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Button(RecallLocalization.both("去查看", "View")) {
                    model.addedTodayUndo = nil
                    model.destination = .reminder(added.id)
                    NotificationCenter.default.post(name: .recallOpenReminders, object: nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(RecallLocalization.both("撤销", "Undo")) { model.undoToday() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.addedTodayUndo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(RecallPalette.secondary)
                    .accessibilityLabel(RecallLocalization.both("关闭", "Dismiss"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(110)
        } else if let topicUndo = model.topicActionUndo {
            HStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(RecallPalette.accent)
                Text(topicUndo.label)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Button(RecallLocalization.both("撤销", "Undo")) { model.undoTopicAction() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.topicActionUndo = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(RecallPalette.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(110)
        } else if let deletedChat = model.deletedConversationUndo {
            HStack(spacing: 14) {
                Image(systemName: "trash")
                    .foregroundStyle(RecallPalette.secondary)
                Text(RecallLocalization.both("已删除对话「\(deletedChat.title)」", "Deleted chat “\(deletedChat.title)”"))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Button(RecallLocalization.both("撤销", "Undo")) { model.undoDeleteChatSession() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button { model.dismissDeletedConversationUndo() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(RecallPalette.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
            .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(110)
        } else if let deletion = model.deletionUndoNotice {
            DeletionUndoBanner(item: deletion, undo: model.undoLastDeletion, dismiss: model.dismissDeletionUndoNotice)
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(110)
        } else if let echo = model.activeCognitionEcho {
            EchoToastBanner(
                echo: echo,
                onApply: { model.applyCognitionEcho(echo) },
                onDismiss: { model.dismissCognitionEcho() }
            )
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(110)
        }
    }
}

/// File drops and the briefing sheets, kept apart so the root body stays small enough to type-check.
private struct RecallCaptureEntryPoints: ViewModifier {
    @EnvironmentObject private var model: RecallAppModel
    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !model.showsTextEntry, model.referenceRequest == nil, !model.showsOnboarding else { return false }
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    // Convert the provider's non-Sendable object before returning to the main actor.
                    let url: URL? = await withCheckedContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, error in
                            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                            continuation.resume(returning: error == nil ? url : nil)
                        }
                    }
                    if let url { urls.append(url) }
                }
                if !urls.isEmpty, model.referenceRequest == nil {
                    model.referenceRequest = ReferenceRequest(urls: urls)
                } else if urls.isEmpty {
                    model.noticeMessage = RecallLocalization.both("无法读取拖入的文件。", "Could not read the dropped files.")
                }
            }
            return true
        }
            .sheet(item: $model.lastTimeQuery) { LastTimeSheet(query: $0).environmentObject(model) }
            .sheet(item: Binding(get: { model.meetingBriefToShow.map(MeetingBriefItem.init) }, set: { if $0 == nil { model.meetingBriefToShow = nil } })) {
            MeetingBriefSheet(brief: $0.brief).environmentObject(model)
        }
    }
}

private enum SidebarSection: Hashable {
    case today, matters, chat, privacy
}

private struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(RecallPalette.accent)
            Text(RecallLocalization.text(text))
                .font(.subheadline)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(RecallPalette.border.opacity(0.6), lineWidth: 1)
        }
        .shadow(color: RecallPalette.shadow.opacity(0.14), radius: 12, y: 5)
    }
}

private struct RecordSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTemplate: CaptureEventTemplate = .manualMoment
    @State private var note = ""

    private var rule: EventRule? {
        model.state.rules.first { $0.template.isAvailableForCapture && $0.template == selectedTemplate }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(RecallLocalization.text("记录一个工作节点"))
                .font(.title2.weight(.semibold))
            Text(RecallLocalization.text("只有在你确认后才会采集。截图、OCR 与索引默认保存在本机。"))
                .foregroundStyle(RecallPalette.secondary)
            Picker(RecallLocalization.text("事件模板"), selection: $selectedTemplate) {
                ForEach(model.state.rules.filter { $0.isEnabled && $0.template.isAvailableForCapture }) { rule in
                    Text(rule.template.title).tag(rule.template)
                }
            }
            TextField(RecallLocalization.text("可选备注或待办内容"), text: $note, axis: .vertical)
                .lineLimit(3...6)
            HStack {
                Button(RecallLocalization.text("取消")) { dismiss() }
                Spacer()
                Button(RecallLocalization.text("开始记录")) {
                    guard let rule else { return }
                    model.record(rule: rule, userText: note.isEmpty ? nil : note)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(rule == nil)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct CaptureDeletionRequest: Identifiable {
    let id = UUID()
    let captures: [CaptureRecord]
    let impact: MemoryDeletionImpact
}

struct RecordTimelineView: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View { TimelineContentView(workspace: model.timelineWorkspace) }
}

private struct TimelineContentView: View {
    @ObservedObject var workspace: TimelineWorkspace
    @EnvironmentObject private var model: RecallAppModel
    @State private var visibleDayCount = 14
    @AppStorage("recall.timeline.hideTitles") private var hideTitles = false
    @AppStorage("recall.timeline.detailed") private var detailed = false
    @AppStorage("recall.timeline.collapseDuplicates") private var collapseDuplicates = true
    @State private var showsCalendar = false
    @State private var isManaging = false
    @State private var selectedCaptureIDs: Set<UUID> = []
    @State private var deletionRequest: CaptureDeletionRequest?
    @State private var captureShowingDetail: CaptureRecord?
    @State private var recordToScroll: UUID?
    @State private var choosingRange = false
    @State private var rangeStart = Date.now
    @State private var rangeEnd = Date.now
    @AppStorage("recall.timeline.activity") private var byActivity = true

    private var selectedDay: Date {
        get { workspace.query.day }
        nonmutating set { workspace.query.day = newValue }
    }
    private var searchText: String {
        get { workspace.query.searchText }
        nonmutating set { search(newValue) }
    }
    private var searchAllDates: Bool {
        get { workspace.query.searchAllDates }
        nonmutating set { workspace.query.searchAllDates = newValue }
    }
    private var sourceFilter: String {
        get { workspace.query.source }
        nonmutating set { workspace.query.source = newValue }
    }
    private var availableDayOptions: [TimelineDayCount] { workspace.days }
    private var captures: [CaptureRecord] { workspace.result.captures }
    private var isSearching: Bool { workspace.query.isSearching }

    var body: some View {
        GeometryReader { viewport in
            // Keep the record detail inside the timeline's assigned width so it cannot resize the sidebar.
            let minimumTimelineWidth: CGFloat = RecallLocalization.isEnglish ? 600 : 560
            let availableDetailWidth = viewport.size.width - minimumTimelineWidth
            let showsInline = availableDetailWidth >= 400
            let detailWidth = showsInline ? min(500, availableDetailWidth) : viewport.size.width
            let showsDetail = captureShowingDetail != nil
            let timelineWidth = showsDetail && showsInline ? viewport.size.width - detailWidth : viewport.size.width
            let coversTimeline = showsDetail && !showsInline

            ZStack(alignment: .trailing) {
                timeline
                    .frame(width: timelineWidth, height: viewport.size.height, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(coversTimeline)
                    .accessibilityHidden(coversTimeline)
                if let capture = captureShowingDetail {
                    CaptureDetailSheet(capture: capture, embedded: true, close: { captureShowingDetail = nil })
                        .frame(width: detailWidth, height: viewport.size.height, alignment: .topLeading)
                        .background(RecallPalette.background)
                        .overlay(alignment: .leading) {
                            if showsInline { Rectangle().fill(RecallPalette.border).frame(width: 1) }
                        }
                }
            }
            .clipped()
        }
        .onAppear {
            updateGrouping()
            openRequestedRecord()
            visibleDayCount = max(visibleDayCount, (availableDayOptions.firstIndex { $0.day == selectedDay } ?? 0) + 1)
        }
        .onChange(of: model.navigationRevision) { _, _ in openRequestedRecord() }
        .onChange(of: collapseDuplicates) { _, _ in updateGrouping() }
        .onChange(of: isManaging) { _, _ in updateGrouping() }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)) { _ in
            workspace.update(captures: model.state.captures)
        }
        .onChange(of: workspace.sourceRevision) { _, _ in
            selectedCaptureIDs.formIntersection(Set(model.state.captures.map(\.id)))
            if let capture = captureShowingDetail {
                captureShowingDetail = model.state.captures.first { $0.id == capture.id }
            }
        }
        .sheet(item: $deletionRequest) { request in
            CaptureDeletionSheet(
                captures: request.captures,
                impact: request.impact
            ) { reason, suppressSimilar in
                model.deleteCaptures(request.captures, reason: reason, suppressSimilar: suppressSimilar)
                selectedCaptureIDs.subtract(request.captures.map(\.id))
                if selectedCaptureIDs.isEmpty { isManaging = false }
            }
        }
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                toolbar
                scopeBar
            }.padding(.horizontal, 24).padding(.vertical, 12)
            if model.isLoadingSavedState {
                ProgressView("正在读取记录…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.state.captures.isEmpty { timelineEmptyState }
            else {
                HStack(alignment: .top, spacing: 18) {
                    dateColumn.frame(width: 158)
                    if workspace.isLoading {
                        ProgressView(isSearching ? "正在搜索记录…" : "正在整理时间线…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if captures.isEmpty { selectedDayEmptyState.frame(maxWidth: .infinity) }
                    else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 20) {
                                    resultsHeading
                                    if byActivity && collapseDuplicates && !isManaging && !workspace.result.activities.isEmpty {
                                        ForEach(workspace.result.activities) { activity in
                                            if activity.clusters.count > 1 {
                                                activityRow(activity)
                                            } else {
                                                clusterRows(activity.clusters)
                                            }
                                        }
                                    } else {
                                        ForEach(workspace.result.hours) { group in
                                            VStack(alignment: .leading, spacing: 10) {
                                                Text(group.date.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.secondary)
                                                clusterRows(group.clusters)
                                            }
                                        }
                                    }
                                }.padding(.bottom, 24)
                                    .background(RecallThinScrollerConfigurator())
                            }
                            .clipped()
                            .onAppear { scrollToRequestedRecord(proxy: proxy) }
                            .onChange(of: recordToScroll) { _, _ in scrollToRequestedRecord(proxy: proxy) }
                        }
                    }
                }.padding(.horizontal, 24).padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom) {
            if isManaging { selectionBar }
        }
    }

    private func openRequestedRecord() {
        guard case .record(let id) = model.destination,
              let capture = model.state.captures.first(where: { $0.id == id }) else { return }
        var query = workspace.query
        query.day = Calendar.current.startOfDay(for: capture.createdAt)
        query.source = ""
        query.searchText = ""
        query.interval = nil
        query.rangeLabel = nil
        query.interpretedText = nil
        query.searchAllDates = false
        query.collapseDuplicates = false
        workspace.query = query
        captureShowingDetail = capture
        recordToScroll = id
    }

    private func scrollToRequestedRecord(proxy: ScrollViewProxy) {
        guard let id = recordToScroll, captures.contains(where: { $0.id == id }) else { return }
        recordToScroll = nil
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
    }
    private var rangeTitle: String {
        if let label = workspace.query.rangeLabel { return label }
        if searchAllDates { return RecallLocalization.both("全部日期", "All dates") }
        if Calendar.current.isDateInToday(selectedDay) { return RecallLocalization.both("今天", "Today") }
        return selectedDay.formatted(.dateTime.year().month().day())
    }

    private func applyRange(_ interval: DateInterval?, label: String? = nil, all: Bool = false, day: Date? = nil) {
        var q = workspace.query
        q.searchText = q.interpretedText ?? q.searchText
        q.interpretedText = nil
        q.day = Calendar.current.startOfDay(for: day ?? selectedDay)
        q.interval = interval
        q.rangeLabel = label
        q.searchAllDates = all
        workspace.query = q
        selectedCaptureIDs.removeAll()
    }

    private func search(_ raw: String) {
        var q = workspace.query
        q.searchText = raw
        if q.interpretedText != nil {
            q.interpretedText = nil
            q.interval = nil
            q.rangeLabel = nil
            q.searchAllDates = true
        }
        if let parsed = TimelineQuery.datedSearch(raw) {
            q.interval = parsed.span
            q.rangeLabel = parsed.label
            q.searchAllDates = false
            q.interpretedText = parsed.text
        }
        workspace.query = q
    }

    private var scopeBar: some View {
        HStack(spacing: 12) {
            Menu {
                Button(RecallLocalization.both("全部日期", "All dates")) { applyRange(nil, all: true) }
                Button(RecallLocalization.both("今天", "Today")) { selectDay(.now) }
                Button(RecallLocalization.both("近 7 天", "Last 7 days")) {
                    let cal = Calendar.current
                    let today = cal.startOfDay(for: .now)
                    if let start = cal.date(byAdding: .day, value: -6, to: today),
                       let end = cal.date(byAdding: .day, value: 1, to: today) {
                        applyRange(DateInterval(start: start, end: end), label: RecallLocalization.both("近 7 天", "Last 7 days"))
                    }
                }
                Button(RecallLocalization.both("自定义日期…", "Custom range…")) { choosingRange = true }
            } label: { Label(rangeTitle, systemImage: "calendar") }
            .menuStyle(.borderlessButton).fixedSize()
            .popover(isPresented: $choosingRange) {
                VStack(alignment: .leading) {
                    DatePicker(RecallLocalization.both("从", "From"), selection: $rangeStart, in: ...Date.now, displayedComponents: .date)
                    DatePicker(RecallLocalization.both("到", "Through"), selection: $rangeEnd, in: ...Date.now, displayedComponents: .date)
                    Button(RecallLocalization.both("应用", "Apply")) {
                        let cal = Calendar.current
                        let start = cal.startOfDay(for: rangeStart)
                        if let end = cal.dateInterval(of: .day, for: rangeEnd)?.end, start < end {
                            applyRange(DateInterval(start: start, end: end), label: start.formatted(date: .numeric, time: .omitted) + " – " + rangeEnd.formatted(date: .numeric, time: .omitted))
                            choosingRange = false
                        }
                    }.disabled(Calendar.current.startOfDay(for: rangeStart) > rangeEnd)
                }.padding()
            }
            if let terms = workspace.query.interpretedText, !terms.isEmpty {
                Text(terms).lineLimit(1).foregroundStyle(RecallPalette.secondary)
            }
            Spacer()
            if collapseDuplicates && !isManaging {
                Toggle(RecallLocalization.both("按活动分组", "Group activity"), isOn: $byActivity).toggleStyle(.checkbox)
            }
        }.font(.callout)
    }

    private func clusterRows(_ clusters: [TimelineRecordCluster]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(clusters) { cluster in
                TimelineClusterRow(cluster: cluster, isManaging: isManaging, selectedIDs: selectedCaptureIDs,
                    detailed: detailed, hideTitles: hideTitles, onSelect: toggleSelection,
                    onDelete: requestDeletion, onOpen: { captureShowingDetail = $0 })
            }
        }.padding(.horizontal, 14).background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func activityRow(_ activity: TimelineActivity) -> some View {
        DisclosureGroup {
            clusterRows(activity.clusters)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(hideTitles ? activity.app : activity.title).lineLimit(1).font(.headline)
                Text(activity.start.formatted(date: .abbreviated, time: .shortened) + " – " +
                     activity.end.formatted(date: .omitted, time: .shortened) + " · " + activity.app +
                     RecallLocalization.both(" · \(activity.count) 条", " · \(activity.count) records"))
                    .font(.caption).foregroundStyle(RecallPalette.secondary)
            }
        }.recallSurface(padding: 12)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField(RecallLocalization.both("搜索记录，例如「上周讨论的支付方案」", "Search notes, e.g. last week payments"),
                      text: Binding(get: { searchText }, set: { search($0) }))
                .textFieldStyle(.roundedBorder).frame(minWidth: 130)
            Menu {
                Toggle(RecallLocalization.text("合并相同内容"), isOn: $collapseDuplicates)
                Toggle(RecallLocalization.text("隐藏记录标题"), isOn: $hideTitles)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(RecallPalette.secondary)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(RecallPalette.text)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RecallPalette.border.opacity(0.42), in: Capsule())
                .overlay(Capsule().strokeBorder(RecallPalette.border, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(RecallLocalization.both("显示选项", "Display options"))
            .help(RecallLocalization.both("显示选项", "Display options"))
            Picker(RecallLocalization.text("来源"), selection: $workspace.query.source) {
                Text(RecallLocalization.text("全部来源")).tag("")
                ForEach(workspace.sources, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 122)
            Picker(RecallLocalization.text("显示"), selection: $detailed) { Text(RecallLocalization.text("精简")).tag(false); Text(RecallLocalization.text("详细")).tag(true) }.labelsHidden().frame(width: RecallLocalization.isEnglish ? 100 : 76).help(RecallLocalization.text("精简显示标题和应用；详细显示摘要和标签"))
            Button(RecallLocalization.text(isManaging ? "完成" : "选择")) { isManaging.toggle(); if !isManaging { selectedCaptureIDs.removeAll() } }.help(RecallLocalization.text("多选并批量删除记录"))
        }
    }
    private var dateColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                Button { showsCalendar = true } label: { Label(RecallLocalization.text("选择日期"), systemImage: "calendar") }.padding(.bottom, 8)
                    .popover(isPresented: $showsCalendar) { TimelineCalendarPopover(selectedDay: selectedDay) { day in selectDay(day); searchAllDates = false; showsCalendar = false } }
                ForEach(Array(availableDayOptions.prefix(visibleDayCount))) { option in
                    let selected = workspace.query.interval == nil && !searchAllDates && Calendar.current.isDate(option.day, inSameDayAs: selectedDay)
                    Button { selectDay(option.day); searchAllDates = false } label: {
                        VStack(spacing: 7) {
                            HStack {
                                Text(option.day.formatted(.dateTime.month().day())).fontWeight(selected ? .semibold : .regular)
                                Spacer(minLength: 4)
                                Text("\(option.count)").font(.caption).foregroundStyle(RecallPalette.secondary)
                            }
                            GeometryReader { geometry in
                                Capsule().fill(RecallPalette.border).frame(height: 3)
                                Capsule().fill(selected ? RecallPalette.accent : RecallPalette.accent.opacity(0.35))
                                    .frame(width: max(3, geometry.size.width * CGFloat(option.count) / CGFloat(workspace.maximumDayCount)), height: 3)
                            }.frame(height: 3)
                        }.padding(10).background(selected ? RecallPalette.selected : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                    }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(selected ? RecallPalette.accent : RecallPalette.text)
                }
                if availableDayOptions.count > visibleDayCount { Button(RecallLocalization.text("更早")) { visibleDayCount += 30 }.padding(10) }
                Text(RecallLocalization.text("仅显示有记录的日期")).font(.caption2).foregroundStyle(RecallPalette.secondary).padding(.top, 8)
            }
            .background(RecallThinScrollerConfigurator())
        }.clipped()
    }
    private var resultsHeading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(rangeTitle).font(.system(size: 16, weight: .semibold))
                Text(RecallLocalization.both("\(captures.count) 条记录", "\(captures.count) records") + (captures.count > workspace.result.clusterCount ? RecallLocalization.both(" · 已合并 \(captures.count - workspace.result.clusterCount) 条重复", " · \(captures.count - workspace.result.clusterCount) duplicates grouped") : "")).font(.caption).foregroundStyle(RecallPalette.secondary)
                Spacer()
            }
            Text(workspace.result.sourceSummary).font(.caption).foregroundStyle(RecallPalette.secondary).lineLimit(2)
        }
    }
    private var timelineEmptyState: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top, spacing: 18) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .frame(width: 58, height: 58)
                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 6) {
                    Text(RecallLocalization.text("从第一条本地记录开始"))
                        .font(.title3.weight(.semibold))
                    Text(RecallLocalization.both("手动记录、导入的资料和启用屏幕采集后保存的内容会出现在这里。", "Notes, imported references and enabled screen captures appear here."))
                        .font(.subheadline)
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(alignment: .top, spacing: 22) {
                TimelineEmptyStateStep(
                    number: "1",
                    icon: "checkmark.shield",
                    title: "确认屏幕权限",
                    detail: "只在你主动确认或启用的事件触发时采集。"
                )
                Divider().frame(height: 48)
                TimelineEmptyStateStep(
                    number: "2",
                    icon: "slider.horizontal.3",
                    title: "设置记录管理",
                    detail: "在左侧“记录管理”中选择需要的触发方式。"
                )
                Divider().frame(height: 48)
                TimelineEmptyStateStep(
                    number: "3",
                    icon: "calendar.badge.clock",
                    title: "回看与总结",
                    detail: "记录会按天整理，并可生成每日回顾。"
                )
            }

            HStack(spacing: 12) {
                Button {
                    model.requestScreenRecordingAccess()
                } label: {
                    Label(RecallLocalization.text("检查屏幕权限"), systemImage: "checkmark.shield")
                }
                .buttonStyle(.borderedProminent)
                Text(RecallLocalization.text("你随时可以在“设置”中暂停采集或删除本地数据。"))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
            }
        }
        .padding(28)
        .frame(maxWidth: 820, alignment: .leading)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(RecallPalette.border, lineWidth: 1))
        .padding(.horizontal, 32)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var selectedDayEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: isSearching ? "magnifyingglass" : "calendar.badge.clock")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(RecallPalette.accent)
            Text(isSearching || !sourceFilter.isEmpty ? "没有符合筛选条件的记录" : "当天没有记录")
                .font(.headline)
            if isSearching && !searchAllDates {
                Button(RecallLocalization.both("在全部日期中搜索", "Search all dates")) { applyRange(nil, all: true) }
                    .buttonStyle(.borderedProminent)
            }
            if !sourceFilter.isEmpty {
                Button(RecallLocalization.both("查看所有来源", "Include all sources")) { sourceFilter = "" }
            }
            if isSearching {
                Button(RecallLocalization.both("清除关键词", "Clear keywords")) { searchText = "" }
            } else if !Calendar.current.isDateInToday(selectedDay) {
                Button(RecallLocalization.text("回到今天")) { selectDay(.now) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func updateGrouping() {
        let enabled = collapseDuplicates && !isManaging
        if workspace.query.collapseDuplicates != enabled { workspace.query.collapseDuplicates = enabled }
    }

    private func selectDay(_ day: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let normalizedDay = min(calendar.startOfDay(for: day), today)
        applyRange(nil, day: normalizedDay)
    }

    private func dayTitle(for day: Date) -> String {
        let calendar = Calendar.current
        let date = day.formatted(.dateTime.month().day().weekday(.wide))
        if calendar.isDateInToday(day) { return "今天 · \(date)" }
        if calendar.isDateInYesterday(day) { return "昨天 · \(date)" }
        return date
    }

    private func toggleSelection(_ capture: CaptureRecord) {
        if selectedCaptureIDs.contains(capture.id) {
            selectedCaptureIDs.remove(capture.id)
        } else {
            selectedCaptureIDs.insert(capture.id)
        }
    }

    private func requestDeletion(_ capture: CaptureRecord) {
        requestDeletion([capture])
    }

    private func requestDeletion(_ requestedCaptures: [CaptureRecord]) {
        guard !requestedCaptures.isEmpty else { return }
        deletionRequest = CaptureDeletionRequest(
            captures: requestedCaptures,
            impact: model.deletionImpact(for: requestedCaptures)
        )
    }

    private var selectionBar: some View {
        let visibleIDs = Set(captures.map(\.id))
        let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedCaptureIDs)
        let hidden = selectedCaptureIDs.subtracting(visibleIDs).count
        return VStack(alignment: .leading, spacing: 8) {
            if hidden > 0 && !workspace.isLoading {
                HStack {
                    Label(RecallLocalization.both("含 \(hidden) 条当前结果之外的记录", "\(hidden) selected outside these results"), systemImage: "eye.slash")
                        .foregroundStyle(RecallPalette.warning)
                    Button(RecallLocalization.both("取消选中这些记录", "Deselect those records")) {
                        selectedCaptureIDs.formIntersection(visibleIDs)
                    }
                }.font(.callout)
            }
            HStack(spacing: 10) {
                Button(allSelected ? RecallLocalization.both("取消全选当前结果", "Deselect results") : RecallLocalization.both("全选当前结果", "Select results")) {
                    if allSelected { selectedCaptureIDs.subtract(visibleIDs) }
                    else { selectedCaptureIDs.formUnion(visibleIDs) }
                }
                .disabled(visibleIDs.isEmpty || workspace.isLoading)
                Spacer()
                Button(RecallLocalization.both("删除所选 \(selectedCaptureIDs.count) 条…", "Delete \(selectedCaptureIDs.count) selected…"), role: .destructive) {
                    requestDeletion(model.state.captures.filter { selectedCaptureIDs.contains($0.id) })
                }
                .buttonStyle(.bordered)
                .disabled(selectedCaptureIDs.isEmpty || workspace.isLoading)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct TimelineClusterRow: View {
    let cluster: TimelineRecordCluster
    let isManaging: Bool
    let selectedIDs: Set<UUID>
    let detailed: Bool
    let hideTitles: Bool
    let onSelect: (CaptureRecord) -> Void
    let onDelete: (CaptureRecord) -> Void
    let onOpen: (CaptureRecord) -> Void
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CaptureRow(capture: cluster.records[0], isManaging: isManaging, isSelected: selectedIDs.contains(cluster.id), onToggleSelection: onSelect, onDelete: onDelete, onOpen: onOpen,
                detailed: detailed, hideTitle: hideTitles, duplicateCount: cluster.records.count).id(cluster.id)
            if cluster.records.count > 1 {
                DisclosureGroup("查看 \(cluster.records.count) 条重复记录", isExpanded: $expanded) {
                    ForEach(Array(cluster.records.dropFirst())) { record in
                        CaptureRow(capture: record, isManaging: isManaging, isSelected: selectedIDs.contains(record.id), onToggleSelection: onSelect, onDelete: onDelete, onOpen: onOpen, detailed: detailed, hideTitle: hideTitles).id(record.id)
                    }
                }.font(.caption).foregroundStyle(RecallPalette.secondary).padding(.bottom, 10)
            }
            Divider()
        }
    }
}

private struct TimelineEmptyStateStep: View {
    let number: String
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(RecallPalette.onAccent)
                .frame(width: 22, height: 22)
                .background(RecallPalette.accent, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TimelineDaySection: View {
    let group: TimelineDayGroup
    let title: String
    let isSearchResult: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    let isManaging: Bool
    let selectedCaptureIDs: Set<UUID>
    let onToggleSelection: (CaptureRecord) -> Void
    let onDelete: (CaptureRecord) -> Void
    let onOpen: (CaptureRecord) -> Void
    var detailed = true
    var collapseDuplicates = false

    var body: some View {
        Section {
            if isExpanded {
                ForEach(TimelineRecordCluster.make(group.captures, enabled: collapseDuplicates)) { cluster in
                    let capture = cluster.records[0]
                    CaptureRow(
                        capture: capture,
                        isManaging: isManaging,
                        isSelected: selectedCaptureIDs.contains(capture.id),
                        onToggleSelection: onToggleSelection,
                        onDelete: onDelete,
                        onOpen: onOpen, detailed: detailed
                    ).id(capture.id)
                        .contextMenu {
                            Button(RecallLocalization.text("查看详情")) { onOpen(capture) }
                            Button(RecallLocalization.text("删除记录"), role: .destructive) { onDelete(capture) }
                        }
                    if cluster.records.count > 1 {
                        DisclosureGroup("另有 \(cluster.records.count - 1) 条相同内容，展开查看") {
                            ForEach(Array(cluster.records.dropFirst())) { duplicate in
                                CaptureRow(capture: duplicate, isManaging: isManaging, isSelected: selectedCaptureIDs.contains(duplicate.id), onToggleSelection: onToggleSelection, onDelete: onDelete, onOpen: onOpen, detailed: detailed).id(duplicate.id)
                            }
                        }.padding(14)
                    }
                    Divider()
                }
            }
        } header: {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RecallLocalization.text(title))
                            .font(.headline)
                        Text(isSearchResult ? "命中 \(group.captures.count) 条" : "\(group.captures.count) 条记录")
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(RecallPalette.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RecallPalette.background)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        }
        .padding(.bottom, 8)
    }
}

private struct CaptureRow: View {
    let capture: CaptureRecord
    let presentation: CapturePresentation
    let isManaging: Bool
    let isSelected: Bool
    let onToggleSelection: (CaptureRecord) -> Void
    let onDelete: (CaptureRecord) -> Void
    let onOpen: (CaptureRecord) -> Void
    var detailed = true
    var collapseDuplicates = false
    var hideTitle = false
    var duplicateCount = 1
    @State private var hovered = false

    init(
        capture: CaptureRecord,
        isManaging: Bool,
        isSelected: Bool,
        onToggleSelection: @escaping (CaptureRecord) -> Void,
        onDelete: @escaping (CaptureRecord) -> Void,
        onOpen: @escaping (CaptureRecord) -> Void,
        detailed: Bool = true,
        collapseDuplicates: Bool = false,
        hideTitle: Bool = false,
        duplicateCount: Int = 1
    ) {
        self.capture = capture
        self.presentation = CapturePresentation(capture: capture)
        self.isManaging = isManaging
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.onDelete = onDelete
        self.onOpen = onOpen
        self.detailed = detailed
        self.collapseDuplicates = collapseDuplicates
        self.hideTitle = hideTitle
        self.duplicateCount = duplicateCount
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if isManaging {
                Button { onToggleSelection(capture) } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? RecallPalette.accent : RecallPalette.secondary)
                }
                .buttonStyle(.plain)
            }
            Button {
                if isManaging { onToggleSelection(capture) } else { onOpen(capture) }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    SourceApplicationIcon(capture: capture)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(hideTitle ? (capture.sourceAppName ?? "本地记录") : presentation.title)
                                .font(.headline)
                                .lineLimit(2)
                            if duplicateCount > 1 { Text("×\(duplicateCount)").font(.caption).foregroundStyle(RecallPalette.secondary).padding(.horizontal, 6).padding(.vertical, 2).background(RecallPalette.sidebar, in: Capsule()) }
                            if capture.isRedacted && detailed {
                                Label(RecallLocalization.text("已脱敏"), systemImage: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                        }
                        if detailed && !hideTitle && presentation.summary != presentation.title { Text(presentation.summary)
                            .lineLimit(2)
                            .foregroundStyle(RecallPalette.secondary)
                        }
                        HStack(spacing: 8) {
                            Text(capture.createdAt.formatted(date: .abbreviated, time: .shortened))
                            if let source = capture.sourceAppName { Text(source) }
                            if detailed { Text(capture.eventTemplate.title) }
                        }
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        if detailed && !presentation.tags.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(presentation.tags.prefix(3), id: \.self) { tag in
                                    Text(tag).lineLimit(1)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(RecallPalette.sidebar, in: Capsule())
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if !isManaging {
                        Text(RecallLocalization.text("详情 ›")).font(.caption).foregroundStyle(RecallPalette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isManaging ? "选择记录：\(presentation.title)" : "查看详情：\(presentation.title)")
            if !isManaging {
                Button(role: .destructive) { onDelete(capture) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .opacity(hovered ? 1 : 0).allowsHitTesting(hovered)
                .accessibilityLabel("删除记录")
            }
        }
        .padding(.vertical, 12).onHover { hovered = $0 }
        .contextMenu { Button(RecallLocalization.text("查看详情")) { onOpen(capture) }; Button(RecallLocalization.text("删除记录"), role: .destructive) { onDelete(capture) } }
    }
}

private struct SourceApplicationIcon: View {
    let capture: CaptureRecord
    var body: some View {
        Group {
            if let id = capture.sourceBundleIdentifier, let icon = SourceApplicationIcons.image(for: id) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: capture.textOrigin == .userInput ? "square.and.pencil" : "app.fill")
                    .resizable().scaledToFit().foregroundStyle(RecallPalette.accent).padding(5)
            }
        }.frame(width: 30, height: 30).accessibilityLabel(capture.sourceAppName ?? "记录来源")
    }
}

@MainActor
private enum SourceApplicationIcons {
    private static let images = NSCache<NSString, NSImage>()
    private static var unavailable: [String: Date] = [:]
    static func image(for identifier: String) -> NSImage? {
        if let cached = images.object(forKey: identifier as NSString) { return cached }
        if let checked = unavailable[identifier], Date.now.timeIntervalSince(checked) < 300 { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            unavailable[identifier] = .now; return nil
        }
        images.countLimit = 128
        let image = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(image, forKey: identifier as NSString)
        return image
    }
}

struct CaptureDeletionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let captures: [CaptureRecord]
    let impact: MemoryDeletionImpact
    let onConfirm: (MemoryDeletionReason, Bool) -> Void
    @State private var reason: MemoryDeletionReason = .noLongerNeeded
    @State private var suppressSimilar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "trash.slash.fill")
                    .font(.title2)
                    .foregroundStyle(RecallPalette.warning)
                    .frame(width: 48, height: 48)
                    .background(RecallPalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecallLocalization.both("将 \(captures.count) 条记录移到最近删除？", "Move \(captures.count) record(s) to Recently Deleted?"))
                        .font(.title2.weight(.semibold))
                    Text(RecallLocalization.both("搜索和问一问会立即排除这些记录。7 天内可恢复。", "Search and Ask will exclude these records immediately. You can restore them within 7 days."))
                        .foregroundStyle(RecallPalette.secondary)
                }
            }

            impactCard

            DisclosureGroup(RecallLocalization.both("删除原因与后续过滤（可选）", "Reason and future filtering (optional)")) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(RecallLocalization.text("删除原因"), selection: $reason) {
                        ForEach(MemoryDeletionReason.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle(RecallLocalization.text("以后也忽略相似内容"), isOn: $suppressSimilar)
                    Text(RecallLocalization.both("开启后会在本机保存内容特征和来源应用。可在设置中移除过滤规则。", "Stores content features and the source app locally. Remove the rule in Settings."))
                        .font(.caption).foregroundStyle(RecallPalette.secondary)
                }.padding(.top, 8)
            }
            if suppressSimilar {
                Label(RecallLocalization.both("以后也会忽略相似内容", "Future similar records will also be ignored"), systemImage: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(RecallPalette.warning)
            }

            HStack {
                Button(RecallLocalization.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(RecallLocalization.text("移到最近删除"), role: .destructive) {
                    onConfirm(reason, suppressSimilar)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(captures.isEmpty)
            }
        }
        .padding(26)
        .frame(width: 580)
    }

    private var impactCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(RecallLocalization.both("本次影响范围", "Affected items")).font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                impactLine(RecallLocalization.both("本地记录", "Records"), impact.captureCount, "doc.text")
                impactLine(RecallLocalization.both("原始截图", "Screenshots"), impact.screenshotCount, "photo")
                impactLine(RecallLocalization.both("每日回顾", "Daily reviews"), impact.summaryCount, "calendar.badge.clock")
                impactLine(RecallLocalization.both("回顾条目", "Review entries"), impact.summaryItemCount, "list.bullet.rectangle")
                impactLine(RecallLocalization.both("关联提醒", "Linked reminders"), impact.reminderCount, "bell.slash")
                impactLine(RecallLocalization.both("历史回答", "Past answers"), impact.conversationCount, "bubble.left.and.bubble.right")
                impactLine(RecallLocalization.both("分析结果", "Analysis results"), impact.intelligenceCount, "brain.head.profile")
            }
        }
        .padding(16)
        .background(RecallPalette.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func impactLine(_ title: String, _ count: Int, _ icon: String) -> some View {
        if count > 0 {
            Label("\(title) · \(count)", systemImage: icon).font(.subheadline)
        }
    }
}

private enum ChatLayout {
    static let readingWidth: CGFloat = 760
    static let edgeInset: CGFloat = 22
    static let avatarSize: CGFloat = 28
    static let avatarGutter: CGFloat = 40
    static let textInset: CGFloat = 20
}

/// Both the scroll document and composer must occupy the viewport before centering
/// their reading column. Reserve the same avatar gutter on each side at narrow widths.
private struct ChatReadingColumn<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .frame(maxWidth: ChatLayout.readingWidth)
            .padding(.horizontal, ChatLayout.edgeInset + ChatLayout.avatarGutter)
            .frame(maxWidth: .infinity)
    }
}

private struct ChatView: View {
    @EnvironmentObject private var model: RecallAppModel
    @State private var question: String
    @State private var draftOwner: String?
    @State private var alternateDrafts: [String] = []
    @State private var reflectionSheet: ThinkingSheetContext?
    private let initiallyFocused: Bool
    @State private var scrollRequest = 0
    @State private var focusTrigger: Int
    @State private var isAtLatestMessage = true
    @State private var contentOverflowsViewport = false
    @State private var messageViewportHeight: CGFloat = 0
    @State private var showsSessionHistory = false
    @State private var confirmsClear = false
    @AppStorage("recall.chat.sidebar") private var prefersHistorySidebar = false

    init(initialQuestion: String = "", initiallyFocused: Bool = false) {
        _question = State(initialValue: initialQuestion)
        self.initiallyFocused = initiallyFocused
        _focusTrigger = State(initialValue: initiallyFocused ? 1 : 0)
    }

    private func stashDraft() {
        guard draftOwner != nil || !question.isEmpty || !alternateDrafts.isEmpty else { return }
        let key = draftOwner ?? draftKey
        model.unsentQuestions[key] = question.isEmpty ? nil : question
        model.alternateQuestions[key] = alternateDrafts.isEmpty ? nil : alternateDrafts
    }

    private func switchDraft(to key: String, suggestion: String = "") {
        if draftOwner != nil || !question.isEmpty { stashDraft() }
        draftOwner = key
        let saved = model.unsentQuestions.removeValue(forKey: key) ?? ""
        alternateDrafts = model.alternateQuestions.removeValue(forKey: key) ?? []
        // Keep the user's text in front when a suggested question arrives for the same scope.
        question = saved.isEmpty ? suggestion : saved
        if !suggestion.isEmpty && !saved.isEmpty && saved != suggestion {
            alternateDrafts.removeAll { $0 == suggestion }
            alternateDrafts.insert(suggestion, at: 0)
        }
        focusTrigger += 1
    }

    private func acceptPendingDraft() {
        guard let draft = model.pendingChatDraft else { return }
        let key = draftKey
        switchDraft(to: key, suggestion: draft)
        model.pendingChatDraft = nil
    }

    private var draftKey: String {
        if let reflection = model.pendingReflection {
            return "reflection-" + String(describing: reflection.target)
        }
        if model.startsSeparateDiscussion {
            return "new-" + (model.chatScope.topicID ?? model.draftSourceID?.uuidString ?? "general")
        }
        return model.chatSessions.first(where: \.isActive).map { String(describing: $0.id) } ?? "new"
    }

    private var scopeTitle: String {
        var parts: [String] = []
        if let id = model.chatScope.topicID {
            parts.append(model.matterFileLookupTable()[id]?.title ?? RecallLocalization.both("所选主题", "Selected topic"))
        } else if let days = model.chatScope.recentDays {
            parts.append(days == 1 ? RecallLocalization.both("今天", "Today") : RecallLocalization.both("最近\(days)天", "Last \(days) days"))
        }
        if let category = model.chatScope.category { parts.append(category.title) }
        if let appName = model.chatScope.appName, !appName.isEmpty {
            parts.append(appName)
        }
        return parts.isEmpty ? RecallLocalization.text("全部记忆") : parts.joined(separator: " · ")
    }

    private var hasChatMessages: Bool {
        model.state.messages.contains { $0.role != .system }
    }

    private var visibleMessages: [ConversationMessage] {
        let messages = model.state.messages
        let lastID = messages.last?.id
        return messages.filter {
            $0.role != .system
                || $0.id == lastID
                || $0.content.hasPrefix("已将前")
                || $0.content.hasPrefix("Compacted ")
        }
    }

    private var activeSessionTitle: String {
        if !hasChatMessages {
            return RecallLocalization.text("问一问")
        }
        let activeSession = model.chatSessions.first(where: \.isActive)
        if let activeSession, activeSession.hasCustomTitle, !activeSession.title.isEmpty {
            return activeSession.title
        }
        // When a later turn in the same session shifted to a brand-new topic, reflect the current topic in the header
        // so the top bar never lies by showing an unrelated first question.
        let messages = model.state.messages
        if let lastShiftIndex = messages.lastIndex(where: { $0.role == .assistant && $0.startedNewTopic == true }),
           let shiftedUser = messages[..<lastShiftIndex].last(where: { $0.role == .user }) {
            let trimmed = shiftedUser.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.count > 34 ? String(trimmed.prefix(34)) + "…" : trimmed
            }
        }
        if let activeSession, !activeSession.title.isEmpty {
            return activeSession.title
        }
        if let firstUser = messages.first(where: { $0.role == .user }) {
            let trimmed = firstUser.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.count > 34 ? String(trimmed.prefix(34)) + "…" : trimmed
            }
        }
        return RecallLocalization.text("问一问")
    }

    private var latestSystemReceipt: String? {
        model.state.messages.last.flatMap { $0.role == .system ? $0.content : nil }
    }

    private var showsLatestButton: Bool {
        hasChatMessages && messageViewportHeight > 0
            && contentOverflowsViewport
            && !isAtLatestMessage
    }

    private struct QuickPromptItem: Identifiable, Hashable {
        var id: String { prompt }
        let label: String
        let prompt: String
    }

    private var askedQuestionsSet: Set<String> {
        Set(
            model.state.messages
                .lazy
                .filter { $0.role == .user }
                .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
    }

    private var emptyStatePromptItems: [QuickPromptItem] {
        let candidates: [QuickPromptItem]
        if let id = model.chatScope.topicID {
            var items: [QuickPromptItem] = []
            if let file = model.matterFileLookupTable()[id] {
                let latest = file.latest
                if latest.status == .blocked {
                    items.append(.init(label: RecallLocalization.both("卡在哪里？", "Blockers"),
                                       prompt: RecallLocalization.both("上次卡在哪里？有哪些办法还没试过？", "Where did I get stuck and what haven't I tried?")))
                }
                let cognition = model.state.cognition
                if cognition.settings.enabled, !cognition.settings.paused,
                   let topic = model.state.topicRegistry.resolvedTopic(for: file),
                   cognition.stances.contains(where: { stance in
                       stance.topicID == topic.id && stance.supersededBy == nil && !stance.isDeferred(at: .now)
                       && stance.evidence.contains { $0.speaker == "user" && file.evidenceIDs.contains($0.captureID) }
                   }) {
                    items.append(.init(label: RecallLocalization.both("当时为什么这样选？", "Decision history"),
                                       prompt: RecallLocalization.both("当时为什么做这个决定？后来有哪些新情况？", "Why did I decide this and what has changed since?")))
                }
                if latest.status != .completed, (Calendar.current.dateComponents([.day], from: latest.date, to: Date.now).day ?? 0) >= 3 {
                    items.append(.init(label: RecallLocalization.both("上次停在哪？", "Pick up"),
                                       prompt: RecallLocalization.both("上次停在哪一步？从哪里接着做？", "Where did I stop and how can I pick this up?")))
                } else if latest.nextAction != nil && latest.status != .completed {
                    items.append(.init(label: RecallLocalization.both("下一步怎么做？", "Next step"),
                                       prompt: RecallLocalization.both("按上次留下的下一步，我需要先准备什么？", "What should I prepare for the next step I recorded?")))
                }
            }
            items.append(.init(label: RecallLocalization.both("最近有何进展？", "Recent progress"),
                               prompt: RecallLocalization.both("梳理最近的进展与当前状态", "Summarize recent progress and current status")))
            items.append(.init(label: RecallLocalization.both("还有什么没解决？", "Open questions"),
                               prompt: RecallLocalization.both("还有哪些问题没解决？请附上相关记录。", "Which questions remain open? Include the relevant records.")))
            candidates = items
        } else {
            var items: [QuickPromptItem] = []
            if let recentTopic = model.matterFiles.first {
                let rawTitle = recentTopic.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawTitle.isEmpty {
                    let short = rawTitle.count > 12 ? String(rawTitle.prefix(12)) + "…" : rawTitle
                    items.append(QuickPromptItem(
                        label: RecallLocalization.both("「\(short)」进展", "“\(short)” progress"),
                        prompt: RecallLocalization.both("围绕「\(rawTitle)」最近有哪些进展和待办？", "What are the recent updates and to-dos for “\(rawTitle)”?")
                    ))
                }
            }
            items.append(contentsOf: [
                QuickPromptItem(
                    label: RecallLocalization.both("总结本周进展", "This week's progress"),
                    prompt: RecallLocalization.both("总结本周进展", "Summarize this week's progress")
                ),
                QuickPromptItem(
                    label: RecallLocalization.both("我答应了谁什么事？", "My commitments"),
                    prompt: RecallLocalization.both("我答应了谁什么事？", "What did I promise others?")
                ),
                QuickPromptItem(
                    label: RecallLocalization.both("上次讨论的结论", "Last decision"),
                    prompt: RecallLocalization.both("上次讨论的结论是什么？", "What was decided last time?")
                )
            ])
            candidates = items
        }
        let asked = askedQuestionsSet
        let unasked = candidates.filter { !asked.contains($0.prompt) }
        return Array((unasked.isEmpty ? candidates : unasked).prefix(3))
    }

    private func contextualFollowUpItems(in displayed: [ConversationMessage]) -> [QuickPromptItem] {
        guard !model.isThinking, question.isEmpty,
              let last = displayed.last,
              last.role == .assistant,
              !last.citations.isEmpty else {
            return []
        }
        let lastQuestion = displayed.dropLast().last(where: { $0.role == .user })?.content ?? ""
        return ChatFollowUpGenerator.suggestions(
            lastQuestion: lastQuestion,
            lastAnswer: last,
            scope: model.chatScope,
            matterFiles: model.matterFiles,
            state: model.state,
            askedPrompts: askedQuestionsSet
        ).map { QuickPromptItem(label: $0.label, prompt: $0.prompt) }
    }

    var body: some View {
        GeometryReader { rootGeo in
            let canUseInlineSidebar = rootGeo.size.width >= 880
            let showingInlineSidebar = canUseInlineSidebar && prefersHistorySidebar
            ZStack {
                RecallPalette.background
                    .ignoresSafeArea()
                HStack(spacing: 0) {
                    if showingInlineSidebar {
                        ChatSessionSidebar(
                            sessions: model.chatSessions,
                            isCurrentDraft: !hasChatMessages,
                            currentScopeLabel: scopeTitle,
                            isDisabled: model.isThinking,
                            topicTitle: { id in model.matterFiles.first { $0.id == id }?.title ?? RecallLocalization.both("主题对话", "Topic chat") },
                            onSelect: { session in
                                switchDraft(to: String(describing: session.id))
                        model.selectChatSession(session)
                            },
                            onDelete: { session in
                                model.deleteChatSession(session)
                            },
                            onRename: { session, newTitle in
                                model.renameChatSession(session, customTitle: newTitle)
                            },
                            onTogglePin: { session in
                                model.togglePinChatSession(session)
                            },
                            onNewChat: startFreshChat,
                            onCollapse: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    prefersHistorySidebar = false
                                }
                            }
                        )
                        .frame(width: 256)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        Divider().opacity(0.55)
                    }

                    VStack(spacing: 0) {
                        chatTopBar(canUseInlineSidebar: canUseInlineSidebar, showingInlineSidebar: showingInlineSidebar)
                        Divider().opacity(0.45)
                    if (model.chatScope.isRestricted || model.startsSeparateDiscussion) && model.pendingReflection == nil {
                        HStack {
                            Label((model.startsSeparateDiscussion ? RecallLocalization.both("新讨论 · ", "New discussion · ") : "") + scopeTitle, systemImage: "scope").lineLimit(1)
                            Spacer()
                            Button(RecallLocalization.both("切换到全部记忆", "Use all memories")) {
                                model.setChatScope(.all)
                            }.buttonStyle(.borderless).disabled(model.isThinking || !model.chatScope.isRestricted)
                        }.font(.caption).padding(.horizontal, 16).padding(.vertical, 6)
                    }
                        if model.pendingReflection != nil {
                        HStack {
                            Label(RecallLocalization.both("发送后新开讨论，可将结论存回思考", "Start a new discussion and save your conclusion back to Thoughts"), systemImage: "link")
                            Spacer()
                            Button(RecallLocalization.both("取消关联", "Unlink")) { model.pendingReflection = nil }
                                .buttonStyle(.borderless)
                        }.font(.caption).foregroundStyle(RecallPalette.secondary).padding(10)
                    }
                    if let alternate = alternateDrafts.first {
                    HStack {
                        Text(alternate).lineLimit(1).truncationMode(.tail).help(alternate)
                        Spacer()
                        Button(RecallLocalization.both("切换草稿", "Switch drafts")) {
                            guard alternateDrafts.first == alternate else { return }
                            alternateDrafts.removeFirst()
                            if !question.isEmpty && question != alternate { alternateDrafts.append(question) }
                            question = alternate
                            focusTrigger += 1
                        }.buttonStyle(.borderless)
                    }.font(.caption).padding(.horizontal, 16).padding(.vertical, 6)
                }
                if (!hasChatMessages || model.startsSeparateDiscussion) && !model.isThinking {
                            emptyStateWorkspace
                        } else {
                            messageTimeline
                            unorganizedStatusBanner
                            ChatComposer(
                                question: $question,
                                isSending: model.isThinking,
                                scopeTitle: scopeTitle,
                                onSend: send,
                                initiallyFocused: initiallyFocused,
                                focusTrigger: focusTrigger,
                                compactVerticalPadding: false
                            )
                            .zIndex(2)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            if model.pendingChatDraft != nil {
                acceptPendingDraft()
            } else if question.isEmpty {
                switchDraft(to: draftKey)
            } else {
                draftOwner = draftKey
            }
        }
        .onDisappear { stashDraft() }
        .onChange(of: model.pendingChatDraft) { _, _ in acceptPendingDraft() }
        .onChange(of: draftKey) { _, key in
            if model.pendingChatDraft == nil && question.isEmpty { draftOwner = key }
        }
        .confirmationDialog(RecallLocalization.both("清空当前对话？", "Clear this chat?"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(RecallLocalization.both("清空对话", "Clear chat"), role: .destructive) {
                if ChatCommand.parse(question) == .clear { submitQuestion() }
            }
            Button(RecallLocalization.text("取消"), role: .cancel) {}
        } message: {
            Text(RecallLocalization.both("当前消息会被清空，保存的原始记录会保留。", "Messages in this chat will be cleared. Saved records will remain."))
        }
        .coordinateSpace(name: ChatCommandLayoutAnchor.space)
        .onExitCommand {
            if model.isThinking { model.stopChat() }
        }
    }

    private func chatTopBar(canUseInlineSidebar: Bool, showingInlineSidebar: Bool) -> some View {
        HStack(spacing: 12) {
            if !showingInlineSidebar {
                Button {
                    if canUseInlineSidebar {
                        withAnimation(.easeOut(duration: 0.18)) {
                            prefersHistorySidebar = true
                        }
                    } else {
                        showsSessionHistory.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: canUseInlineSidebar ? "sidebar.leading" : "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .medium))
                        Text(RecallLocalization.text("历史对话"))
                            .font(.subheadline)
                        if !model.chatSessions.isEmpty {
                            Text("\(model.chatSessions.count)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(RecallPalette.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(RecallPalette.border.opacity(0.32), in: Capsule())
                        }
                    }
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RecallPalette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RecallPalette.border.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.isThinking && !canUseInlineSidebar)
                .help(RecallLocalization.both("查看、搜索或切换历史对话", "Browse, search, or switch saved chats"))
                .popover(isPresented: $showsSessionHistory, arrowEdge: .bottom) {
                    ChatSessionHistoryPopover(
                        sessions: model.chatSessions,
                        isCurrentDraft: !hasChatMessages,
                        currentScopeLabel: scopeTitle,
                        isDisabled: model.isThinking,
                        topicTitle: { id in model.matterFiles.first { $0.id == id }?.title ?? RecallLocalization.both("主题对话", "Topic chat") },
                        onSelect: { session in
                            showsSessionHistory = false
                            switchDraft(to: String(describing: session.id))
                        model.selectChatSession(session)
                        },
                        onDelete: { session in
                            model.deleteChatSession(session)
                        },
                        onRename: { session, newTitle in
                            model.renameChatSession(session, customTitle: newTitle)
                        },
                        onTogglePin: { session in
                            model.togglePinChatSession(session)
                        }
                    )
                }
            }

            Text(activeSessionTitle)
                .font(.system(size: 14, weight: hasChatMessages ? .medium : .semibold))
                .foregroundStyle(hasChatMessages ? RecallPalette.secondary : RecallPalette.text)
                .lineLimit(1)

            Spacer(minLength: 12)

            Button(action: startFreshChat) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                    Text(RecallLocalization.text("新对话"))
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(RecallPalette.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RecallPalette.border.opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(model.isThinking && !hasChatMessages)
            .help(RecallLocalization.both("新建一个独立的对话会话", "Start a new chat session"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .background(RecallPalette.background)
    }

    private var emptyStateWorkspace: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            ChatReadingColumn {
                ChatWelcomeView(receipt: latestSystemReceipt)
            }
            .padding(.bottom, 18)

            ChatComposer(
                question: $question,
                isSending: model.isThinking,
                scopeTitle: scopeTitle,
                onSend: send,
                initiallyFocused: initiallyFocused,
                focusTrigger: focusTrigger,
                compactVerticalPadding: true
            )
            .zIndex(2)

            Group {
                ChatReadingColumn {
                    HStack(spacing: 8) {
                        ForEach(question.isEmpty ? emptyStatePromptItems : []) { item in
                            ChatQuickPromptChip(label: item.label, symbol: "arrow.up.right") {
                                insertPrompt(item.prompt)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.top, 12)
            }
            .opacity(question.isEmpty ? 1 : 0)
            .allowsHitTesting(question.isEmpty)
            .accessibilityHidden(!question.isEmpty)

            Spacer(minLength: 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var latestAssistantCoversTodayMissingReview: Bool {
        guard let lastAssistant = model.state.messages.last(where: { $0.role == .assistant }) else { return false }
        let today = Calendar.current.startOfDay(for: .now)
        let liveMissing = ChatMissingReviewPresentation.liveMissingDays(from: lastAssistant.missingReviewDays, in: model.state)
        return liveMissing.contains(today)
    }

    @ViewBuilder
    private var unorganizedStatusBanner: some View {
        let pendingCount = model.pendingScreenCount()
        if pendingCount > 0 {
            let coveredByInlineAction = latestAssistantCoversTodayMissingReview
            ChatReadingColumn {
                HStack(spacing: 8) {
                    if model.isOrganizingMemory || model.isGeneratingDailySummary {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    Text(
                        (model.isOrganizingMemory || model.isGeneratingDailySummary)
                            ? RecallLocalization.both(
                                "正在整理 \(pendingCount) 条近期屏幕记录，完成后可重新提问。",
                                "Organizing \(pendingCount) recent screen records. Ask again when ready."
                            )
                            : coveredByInlineAction
                                ? RecallLocalization.both(
                                    "近 24 小时有 \(pendingCount) 条屏幕记录待整理。可在上方补生成回顾。",
                                    "\(pendingCount) screen records from the last 24 hours are pending. Use the review action above."
                                )
                                : RecallLocalization.both(
                                    "近 24 小时有 \(pendingCount) 条屏幕记录尚未整理。",
                                    "\(pendingCount) screen records from the last 24 hours are pending."
                                )
                    )
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !coveredByInlineAction && model.state.allowsModelTextProcessing && !model.isGeneratingDailySummary && !model.isOrganizingMemory {
                        Button(RecallLocalization.both("立即整理今天", "Organize today")) {
                            model.backfillDailyReviews([Calendar.current.startOfDay(for: .now)])
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RecallPalette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(RecallPalette.border.opacity(0.45), lineWidth: 1))
            }
            .padding(.top, 4)
        }
    }

    private var messageTimeline: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    ChatReadingColumn {
                        VStack(spacing: 16) {
                            let displayed = visibleMessages
                            let lastAssistant = displayed.last(where: { $0.role == .assistant })?.id
                            ForEach(Array(displayed.enumerated()), id: \.element.id) { index, message in
                                let startsFreshTopic = index > 0
                                    && message.role == .user
                                    && index + 1 < displayed.count
                                    && displayed[index + 1].role == .assistant
                                    && displayed[index + 1].startedNewTopic == true
                                if startsFreshTopic {
                                    HStack(spacing: 10) {
                                        Rectangle()
                                            .fill(RecallPalette.border.opacity(0.55))
                                            .frame(height: 1)
                                        Text(RecallLocalization.both("已按新话题独立检索", "Switched to a new topic"))
                                            .font(.caption2)
                                            .foregroundStyle(RecallPalette.secondary)
                                            .fixedSize()
                                        Rectangle()
                                            .fill(RecallPalette.border.opacity(0.55))
                                            .frame(height: 1)
                                    }
                                    .padding(.vertical, 4)
                                }
                                RecallMessageCard(
                                    message: message,
                                    isLatestAssistant: message.id == lastAssistant,
                                    userMaxWidth: min(ChatLayout.readingWidth, max(100, viewport.size.width - 2 * (ChatLayout.edgeInset + ChatLayout.avatarGutter))) * 0.7
                                )
                                .id(message.id)
                            }
                            if let chat = model.reflectionChat, model.pendingReflection == nil, !model.isThinking,
                               displayed.first(where: { $0.role == .user })?.id == chat.messageID,
                               let reply = displayed.last, reply.role == .assistant {
                                Button {
                                    reflectionSheet = model.reflectionComposer()
                                    if reflectionSheet == nil {
                                    model.reflectionChat = nil
                                    model.noticeMessage = RecallLocalization.both("原记录已更新，请回到思考页查看。", "The original note changed. Reopen Thoughts.")
                                }
                                } label: {
                                    Label(RecallLocalization.both("写下我的结论", "Write my conclusion"), systemImage: "square.and.pencil")
                                }
                                .buttonStyle(.bordered)
                                .sheet(item: $reflectionSheet) { context in
                                    ThoughtComposerSheet(context: context, discussion: String(reply.content.prefix(600))) {
                                        model.reflectionChat = nil
                                    }.environmentObject(model)
                                }
                            }
                            let followUps = contextualFollowUpItems(in: displayed)
                            if !followUps.isEmpty {
                                HStack(spacing: 8) {
                                    ForEach(followUps) { item in
                                        ChatQuickPromptChip(label: item.label, symbol: "arrow.turn.down.right") {
                                            insertPrompt(item.prompt)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.top, 2)
                            }
                            if model.chatController.streamState.isThinking {
                                ThinkingCard(
                                    streamState: model.chatController.streamState,
                                    chatController: model.chatController,
                                    onOpenSource: openPreviewSource
                                ) {
                                    if isAtLatestMessage { scrollToLatest(using: proxy, animated: false) }
                                }
                            } else if let failedTurn = model.chatController.failedAskTurn {
                                ChatFailedTurnCard(
                                    turn: failedTurn,
                                    onRetry: { model.retryFailedChatTurn() },
                                    onDismiss: { model.dismissFailedChatTurn() }
                                )
                            }
                            Color.clear
                                .frame(height: 1)
                                .id(ChatScrollAnchor.bottom)
                        }
                    }
                    .padding(.vertical, 26)
                    .background {
                        GeometryReader { content in
                            Color.clear.preference(
                                key: ChatContentFrameKey.self,
                                value: content.frame(in: .named(ChatScrollAnchor.viewport))
                            )
                        }
                    }
                }
                .coordinateSpace(name: ChatScrollAnchor.viewport)
                .onPreferenceChange(ChatContentFrameKey.self) { frame in
                    // Older SwiftUI SDKs expose this callback as Sendable, not MainActor.
                    // Update `@State` only when derived scroll-state booleans actually flip,
                    // avoiding 60–120fps full-timeline Markdown re-renders on every scroll pixel.
                    Task { @MainActor in
                        let nextAtLatest = frame.maxY <= messageViewportHeight + 48
                        let nextOverflows = frame.height > messageViewportHeight + 2
                        if isAtLatestMessage != nextAtLatest { isAtLatestMessage = nextAtLatest }
                        if contentOverflowsViewport != nextOverflows { contentOverflowsViewport = nextOverflows }
                    }
                }
                .overlay(alignment: .bottom) {
                    if showsLatestButton {
                        ChatReadingColumn {
                            HStack {
                                Spacer(minLength: 0)
                                Button {
                                    scrollToLatest(using: proxy)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(RecallPalette.accent)
                                        .frame(width: 36, height: 36)
                                        .background(RecallPalette.surface, in: Circle())
                                        .overlay(Circle().stroke(RecallPalette.border.opacity(0.65), lineWidth: 1))
                                        .shadow(color: RecallPalette.shadow.opacity(0.12), radius: 4, y: 2)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help(RecallLocalization.text("跳到最新消息"))
                                .accessibilityLabel("跳到最新消息")
                            }
                        }
                        .padding(.bottom, 18)
                    }
                }
                .onAppear {
                    messageViewportHeight = viewport.size.height
                    scrollToLatest(using: proxy, animated: false)
                }
                .onChange(of: viewport.size.height) { _, height in
                    messageViewportHeight = height
                }
                .onChange(of: model.state.messages.last?.id) { _, _ in
                    if isAtLatestMessage || model.state.messages.last?.role == .user || !hasChatMessages {
                        scrollToLatest(using: proxy)
                    }
                }
                .onChange(of: model.chatController.streamState.isThinking) { _, _ in
                    if isAtLatestMessage { scrollToLatest(using: proxy) }
                }
                .onChange(of: scrollRequest) { _, _ in
                    scrollToLatest(using: proxy, animated: false)
                }
            }
        }
    }

    private func openPreviewSource(_ id: UUID) {
        guard let current = model.chatSources.record(id: id) else { return }
        model.sourceToOpen = current
    }

    private func scrollToLatest(using proxy: ScrollViewProxy, animated: Bool = true) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(ChatScrollAnchor.bottom, anchor: .bottom)
            }
        }
    }

    private func startFreshChat() {
        stashDraft()
        draftOwner = nil
        alternateDrafts = []
        question = ""
        focusTrigger += 1
        model.startNewChat()
    }

    private func insertPrompt(_ prompt: String) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.isEmpty, !text.isEmpty, !model.isThinking else { return }
        question = text
        focusTrigger += 1
    }

    private func send() {
        if ChatCommand.parse(question) == .clear && (hasChatMessages || model.isThinking) {
            confirmsClear = true
        } else {
            submitQuestion()
        }
    }

    private func submitQuestion() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.isThinking || ChatCommand.parse(text) == .clear else { return }
        if let link = model.pendingReflection { model.pendingReflection = (text, link.target) }
        let key = draftOwner ?? draftKey
        model.unsentQuestions[key] = alternateDrafts.first
        model.alternateQuestions[key] = alternateDrafts.count > 1 ? Array(alternateDrafts.dropFirst()) : nil
        alternateDrafts = []
        draftOwner = nil
        question = ""
        scrollRequest += 1
        model.ask(text)
    }
}

private struct ChatQuickPromptChip: View {
    let label: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(isHovered ? RecallPalette.text : RecallPalette.secondary)
                    .lineLimit(1)
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHovered ? RecallPalette.accent : RecallPalette.secondary.opacity(0.75))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                isHovered ? RecallPalette.selected.opacity(0.85) : RecallPalette.surface.opacity(0.85),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isHovered ? RecallPalette.accent.opacity(0.35) : RecallPalette.border.opacity(0.55),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

enum ChatCommandLayoutAnchor {
    static let space = "chat-command-layout-space"
}

package struct ChatCommandFramesKey: PreferenceKey {
    package static let defaultValue: [ChatCommand: CGRect] = [:]
    package static func reduce(value: inout [ChatCommand: CGRect], nextValue: () -> [ChatCommand: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private enum ChatScrollAnchor {
    static let bottom = "chat-scroll-bottom"
    static let viewport = "chat-scroll-viewport"
}

private struct ChatContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private struct ChatWelcomeView: View {
    let receipt: String?
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(RecallPalette.accent)
            Text(RecallLocalization.text("今天想回忆什么？"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(RecallPalette.text)
            Text(RecallLocalization.text("从过去的记录里，找回进展、约定和当时的结论。"))
                .font(.callout)
                .foregroundStyle(RecallPalette.secondary)
                .multilineTextAlignment(.center)
            if let receipt {
                Text(receipt)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.accent)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ChatSessionSidebar: View {
    let sessions: [ConversationSessionSummary]
    let isCurrentDraft: Bool
    let currentScopeLabel: String
    let isDisabled: Bool
    let topicTitle: (String) -> String
    let onSelect: (ConversationSessionSummary) -> Void
    let onDelete: (ConversationSessionSummary) -> Void
    let onRename: (ConversationSessionSummary, String?) -> Void
    let onTogglePin: (ConversationSessionSummary) -> Void
    let onNewChat: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onCollapse) {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(RecallLocalization.both("收起侧栏", "Hide sidebar"))

                Text(RecallLocalization.text("历史对话"))
                    .font(.subheadline.weight(.semibold))
                if !sessions.isEmpty {
                    Text("\(sessions.count)")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled && isCurrentDraft)
                .help(RecallLocalization.text("新对话"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)

            ChatSessionListContent(
                sessions: sessions,
                isCurrentDraft: isCurrentDraft,
                currentScopeLabel: currentScopeLabel,
                isDisabled: isDisabled,
                topicTitle: topicTitle,
                onSelect: onSelect,
                onDelete: onDelete,
                onRename: onRename,
                onTogglePin: onTogglePin
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .frame(maxHeight: .infinity)
        .background(RecallPalette.surface.opacity(0.55))
    }
}

private struct ChatSessionHistoryPopover: View {
    let sessions: [ConversationSessionSummary]
    let isCurrentDraft: Bool
    let currentScopeLabel: String
    var isDisabled: Bool = false
    let topicTitle: (String) -> String
    let onSelect: (ConversationSessionSummary) -> Void
    let onDelete: (ConversationSessionSummary) -> Void
    let onRename: (ConversationSessionSummary, String?) -> Void
    let onTogglePin: (ConversationSessionSummary) -> Void

    var body: some View {
        let visibleCount = sessions.count + (isCurrentDraft && !sessions.isEmpty ? 1 : 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(RecallLocalization.text("历史对话")).font(.headline)
                if !sessions.isEmpty {
                    Text("\(sessions.count)")
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer()
            }
            ChatSessionListContent(
                sessions: sessions,
                isCurrentDraft: isCurrentDraft,
                currentScopeLabel: currentScopeLabel,
                isDisabled: isDisabled,
                topicTitle: topicTitle,
                onSelect: onSelect,
                onDelete: onDelete,
                onRename: onRename,
                onTogglePin: onTogglePin
            )
        }
        .padding(14)
        .frame(width: 360, height: min(max(CGFloat(visibleCount) * 58 + 112, 220), 430))
        .background(RecallPalette.surface)
    }
}

private struct ChatSessionListContent: View {
    let sessions: [ConversationSessionSummary]
    let isCurrentDraft: Bool
    let currentScopeLabel: String
    let isDisabled: Bool
    let topicTitle: (String) -> String
    let onSelect: (ConversationSessionSummary) -> Void
    let onDelete: (ConversationSessionSummary) -> Void
    let onRename: (ConversationSessionSummary, String?) -> Void
    let onTogglePin: (ConversationSessionSummary) -> Void

    @State private var searchQuery = ""
    @State private var renamingSessionID: UUID?
    @State private var renameDraft = ""
    @State private var hoveredID: UUID?
    @FocusState private var renameFieldFocused: Bool

    private func scopeLabel(for session: ConversationSessionSummary) -> String {
        var parts: [String] = []
        if let topicID = session.topicID {
            parts.append(topicTitle(topicID))
        } else if let days = session.recentDays {
            parts.append(days == 1 ? RecallLocalization.both("今天", "Today") : RecallLocalization.both("最近\(days)天", "Last \(days) days"))
        }
        if let category = session.category {
            parts.append(category.title)
        }
        if let appName = session.appName, !appName.isEmpty {
            parts.append(appName)
        }
        return parts.isEmpty ? RecallLocalization.text("全部记忆") : parts.joined(separator: " · ")
    }

    private struct FilteredSession: Identifiable {
        let session: ConversationSessionSummary
        let bodySnippet: String?
        var id: UUID { session.id }
    }

    private var filteredSessions: [FilteredSession] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return sessions.map { FilteredSession(session: $0, bodySnippet: nil) }
        }
        return sessions.compactMap { session in
            let match = session.matches(query: query, scopeLabel: scopeLabel(for: session))
            guard match.matched else { return nil }
            return FilteredSession(session: session, bodySnippet: match.bodySnippet)
        }
    }

    private func beginRenaming(_ session: ConversationSessionSummary) {
        renamingSessionID = session.id
        renameDraft = session.title
        renameFieldFocused = true
    }

    private func commitRename(_ session: ConversationSessionSummary) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingSessionID = nil
        renameFieldFocused = false
        onRename(session, trimmed.isEmpty ? nil : trimmed)
    }

    private func cancelRename() {
        renamingSessionID = nil
        renameFieldFocused = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !sessions.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RecallPalette.secondary)
                    TextField(RecallLocalization.both("搜索标题、范围或对话内容…", "Search title, scope, or messages…"), text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(RecallPalette.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(RecallPalette.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RecallPalette.border.opacity(0.55), lineWidth: 1))
                .onChange(of: searchQuery) { _, _ in
                    cancelRename()
                }
            }

            if sessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(RecallPalette.secondary)
                    Text(RecallLocalization.text("暂无历史对话"))
                        .font(.subheadline.weight(.medium))
                    Text(RecallLocalization.both("每次新建对话都是一个独立会话，提问后自动保存在本地。", "Each new chat is a separate session, saved locally once you ask a question."))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
            } else if filteredSessions.isEmpty {
                VStack(spacing: 6) {
                    Text(RecallLocalization.both("没有匹配的历史对话", "No matching chats"))
                        .font(.subheadline)
                        .foregroundStyle(RecallPalette.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if isCurrentDraft && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(RecallPalette.accent)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 6)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(RecallLocalization.text("新对话"))
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(RecallPalette.text)
                                        Text(RecallLocalization.text("当前"))
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(RecallPalette.accent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(RecallPalette.surface, in: Capsule())
                                    }
                                    Text(currentScopeLabel + " · " + RecallLocalization.both("提问后自动保存", "Saved after first message"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(RecallPalette.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .background(
                                RecallPalette.selected.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }

                        ForEach(filteredSessions) { entry in
                            let session = entry.session
                            let highlighted = session.isActive && !isCurrentDraft
                            let isRenaming = renamingSessionID == session.id
                            if isRenaming {
                                HStack(spacing: 6) {
                                    TextField(
                                        RecallLocalization.both("留空恢复默认标题", "Leave blank for default title"),
                                        text: $renameDraft
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5))
                                    .focused($renameFieldFocused)
                                    .onSubmit { commitRename(session) }
                                    .onExitCommand { cancelRename() }

                                    Button(RecallLocalization.both("保存", "Save")) {
                                        commitRename(session)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button(RecallLocalization.text("取消")) {
                                        cancelRename()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(RecallPalette.secondary)
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)
                                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RecallPalette.accent.opacity(0.45), lineWidth: 1))
                            } else {
                                HStack(spacing: 2) {
                                    Button {
                                        cancelRename()
                                        onSelect(session)
                                    } label: {
                                        HStack(alignment: .top, spacing: 8) {
                                            if session.isPinned {
                                                Image(systemName: "pin.fill")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(RecallPalette.accent)
                                                    .frame(width: 10)
                                                    .padding(.top, 4)
                                            } else {
                                                Circle()
                                                    .fill(highlighted ? RecallPalette.accent : Color.clear)
                                                    .frame(width: 6, height: 6)
                                                    .padding(.top, 6)
                                                    .padding(.horizontal, 2)
                                            }
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(session.title)
                                                    .font(.system(size: 13, weight: highlighted ? .semibold : .regular))
                                                    .foregroundStyle(RecallPalette.text)
                                                    .lineLimit(1)
                                                if let snippet = entry.bodySnippet {
                                                    Text(snippet)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(RecallPalette.accent.opacity(0.9))
                                                        .lineLimit(1)
                                                } else {
                                                    HStack(spacing: 5) {
                                                        Text(scopeLabel(for: session))
                                                        Text("·")
                                                        Text(RecallLocalization.both("\(session.messageCount) 条", "\(session.messageCount) msgs"))
                                                        Text("·")
                                                        Text(session.updatedAt.formatted(.dateTime.month().day().hour().minute()))
                                                    }
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(RecallPalette.secondary)
                                                    .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.vertical, 7)
                                        .padding(.leading, 6)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isDisabled)

                                    if hoveredID == session.id || highlighted {
                                        RecallOverflowMenu(
                                            accessibilityLabel: RecallLocalization.both("对话操作", "Chat actions"),
                                            helpText: RecallLocalization.both("更多操作", "More actions")
                                        ) {
                                            Button {
                                                onTogglePin(session)
                                            } label: {
                                                Label(
                                                    session.isPinned ? RecallLocalization.both("取消置顶", "Unpin") : RecallLocalization.both("置顶", "Pin"),
                                                    systemImage: session.isPinned ? "pin.slash" : "pin"
                                                )
                                            }
                                            Button {
                                                beginRenaming(session)
                                            } label: {
                                                Label(RecallLocalization.both("重命名", "Rename"), systemImage: "pencil")
                                            }
                                            Divider()
                                            Button(role: .destructive) {
                                                cancelRename()
                                                onDelete(session)
                                            } label: {
                                                Label(RecallLocalization.text("删除对话"), systemImage: "trash")
                                            }
                                        }
                                        .disabled(isDisabled)
                                        .padding(.trailing, 4)
                                    }
                                }
                                .background(
                                    highlighted
                                        ? RecallPalette.selected.opacity(0.65)
                                        : (hoveredID == session.id ? RecallPalette.border.opacity(0.18) : Color.clear),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .onHover { hovering in
                                    hoveredID = hovering ? session.id : (hoveredID == session.id ? nil : hoveredID)
                                }
                                .contextMenu {
                                    Button {
                                        onTogglePin(session)
                                    } label: {
                                        Label(
                                            session.isPinned ? RecallLocalization.both("取消置顶", "Unpin") : RecallLocalization.both("置顶", "Pin"),
                                            systemImage: session.isPinned ? "pin.slash" : "pin"
                                        )
                                    }
                                    Button {
                                        beginRenaming(session)
                                    } label: {
                                        Label(RecallLocalization.both("重命名", "Rename"), systemImage: "pencil")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        cancelRename()
                                        onDelete(session)
                                    } label: {
                                        Label(RecallLocalization.text("删除对话"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct RecallMessageCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let message: ConversationMessage
    var isLatestAssistant: Bool = false
    var userMaxWidth: CGFloat = ChatLayout.readingWidth * 0.7

    @State private var reuseChoice: ReuseChoice?
    @State private var isHovered = false
    @State private var copiedFeedback = false
    @State private var isEditingUserMessage = false
    @State private var editedQuestion = ""
    @State private var showsDislikeSources = false
    @State private var inlineCitationPreview: (number: Int, id: UUID)? = nil

    private func copyContent(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedback = true
        Task {
            try? await Task.sleep(for: .milliseconds(1600))
            copiedFeedback = false
        }
    }

    var body: some View {
        Group {
            if message.role == .system {
                Text(message.content)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else if message.role == .user {
                userMessageView
            } else {
                assistantMessageView
            }
        }
    }

    @ViewBuilder
    private var userMessageView: some View {
        if isEditingUserMessage {
            HStack {
                Spacer(minLength: 24)
                VStack(alignment: .leading, spacing: 10) {
                    TextField(
                        RecallLocalization.both("修改提问内容…", "Edit question…"),
                        text: $editedQuestion,
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(RecallTypography.body)
                    .lineLimit(1...8)
                    .onSubmit {
                        submitEditedQuestion()
                    }

                    HStack(spacing: 8) {
                        Spacer()
                        Button(RecallLocalization.text("取消")) {
                            isEditingUserMessage = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(RecallLocalization.both("重新发送", "Resend")) {
                            submitEditedQuestion()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(editedQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isThinking)
                    }
                }
                .padding(12)
                .frame(maxWidth: max(userMaxWidth, 420), alignment: .leading)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(RecallPalette.accent.opacity(0.6), lineWidth: 1.5)
                )
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                Spacer(minLength: 24)
                HStack(spacing: 6) {
                    Button {
                        copyContent(message.content)
                    } label: {
                        Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(copiedFeedback ? RecallPalette.accent : RecallPalette.secondary)
                            .frame(width: 24, height: 24)
                            .background(RecallPalette.surface.opacity(0.85), in: Circle())
                            .overlay(Circle().strokeBorder(RecallPalette.border.opacity(0.5), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(copiedFeedback ? RecallLocalization.both("已复制", "Copied") : RecallLocalization.text("复制"))

                    Button {
                        editedQuestion = message.content
                        isEditingUserMessage = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .frame(width: 24, height: 24)
                            .background(RecallPalette.surface.opacity(0.85), in: Circle())
                            .overlay(Circle().strokeBorder(RecallPalette.border.opacity(0.5), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isThinking)
                    .help(RecallLocalization.both("编辑并重发", "Edit and resend"))
                }
                .opacity(isHovered || copiedFeedback ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: isHovered)

                Text(message.content)
                    .font(RecallTypography.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RecallPalette.selected, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: userMaxWidth, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
        }
    }

    private func submitEditedQuestion() {
        let trimmed = editedQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isThinking else { return }
        isEditingUserMessage = false
        model.editAndResendChatQuestion(message, newQuestion: trimmed)
    }

    private var assistantMessageView: some View {
        let showsActions = isLatestAssistant || isHovered || copiedFeedback || message.helpful != nil || message.versionCount > 1
        let actionableItems = isLatestAssistant ? ChatActionableExtractor.extract(from: message, limit: 1) : []
        let liveMissingDays = ChatMissingReviewPresentation.liveMissingDays(from: message.missingReviewDays, in: model.state)
        let syncedContent = ChatMissingReviewPresentation.synchronizedContent(
            message.content,
            originalDays: message.missingReviewDays,
            liveDays: liveMissingDays
        )
        return VStack(alignment: .leading, spacing: 12) {
            MarkdownParagraphText(
                markdown: ChatResponseFormatter().format(syncedContent),
                citations: message.citations
            )
            .environment(\.openURL, OpenURLAction { url in
                guard let captureID = EvidenceLinkRouter.captureID(url) else { return .discarded }
                if let index = message.citations.firstIndex(of: captureID) {
                    inlineCitationPreview = (number: index + 1, id: captureID)
                } else {
                    model.openChatCitationURL(url)
                }
                return .handled
            })
            .popover(
                isPresented: Binding(
                    get: { inlineCitationPreview != nil },
                    set: { if !$0 { inlineCitationPreview = nil } }
                ),
                arrowEdge: .bottom
            ) {
                if let preview = inlineCitationPreview {
                    let citedNumbers = ChatSourceIndex.inlineCitationNumbers(in: message.content)
                    let clusters = model.chatSources.clusters(for: message.citations, citedNumbers: citedNumbers.isEmpty ? nil : citedNumbers)
                    let matchedCluster = clusters.first { $0.memberIDs.contains(preview.id) }
                    ChatInlineCitationPreviewPopover(
                        workspace: model.chatSources,
                        citationNumber: preview.number,
                        recordID: preview.id,
                        cluster: matchedCluster,
                        onOpenDetail: { id in
                            inlineCitationPreview = nil
                            if let record = model.chatSources.record(id: id) {
                                model.sourceToOpen = record
                            }
                        },
                        onExcludeAndRegenerate: { excluded in
                            inlineCitationPreview = nil
                            model.regenerateChatAnswer(message, excludingSourceIDs: excluded)
                        },
                        isActionDisabled: model.isThinking
                    )
                }
            }
            if let attachment = message.reminderAttachment {
                ChatInlineReminderCard(attachment: attachment, sourceCaptureIDs: message.citations)
            }
            if !actionableItems.isEmpty {
                SettingsChipFlow(spacing: 6) {
                    ForEach(actionableItems) { item in
                        Button {
                            model.openActionableReminderDraft(
                                title: item.title,
                                detail: item.detail,
                                sourceCaptureIDs: item.sourceIDs
                            )
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bell.badge.plus")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(RecallPalette.accent)
                                Text(RecallLocalization.both("设为提醒：\(item.label)", "Remind: \(item.label)"))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.text.opacity(0.88))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(RecallPalette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.28), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help(item.detail)
                    }
                }
            }
            if let pending = model.pendingChatContinuation, pending.assistantMessageID == message.id {
                let remaining = model.remainingDays(for: pending)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(RecallLocalization.both(
                        "正在补生成回顾（剩余 \(remaining) 天），完成后将自动重新回答…",
                        "Generating reviews (\(remaining) day\(remaining == 1 ? "" : "s") left); will re-answer automatically…"
                    ))
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    Button(RecallLocalization.both("取消自动续答", "Cancel auto-continue")) {
                        model.cancelPendingChatContinuation()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(RecallPalette.border.opacity(0.6), lineWidth: 1))
            } else if !liveMissingDays.isEmpty {
                let days = liveMissingDays
                HStack(spacing: 8) {
                    Button(RecallLocalization.both(
                        days.count == 1 ? "生成这天的回顾并继续回答" : "生成这 \(days.count) 天的回顾并继续回答",
                        days.count == 1 ? "Generate review & re-answer" : "Generate \(days.count) reviews & re-answer"
                    )) {
                        model.backfillReviewsAndContinueChat(message: message, days: days)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.isGeneratingDailySummary || model.isThinking)

                    Button(RecallLocalization.both("仅生成回顾", "Generate only")) {
                        model.backfillDailyReviews(days)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isGeneratingDailySummary)
                }
            }
            if message.suggestsBroadeningScope == true, model.chatScope.isRestricted {
                Button {
                    model.broadenScopeAndRegenerate(message)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(RecallLocalization.both("在全部记忆中重新查找", "Search again across all memories"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(RecallPalette.selected, in: Capsule())
                    .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(model.isThinking)
            }
            ChatAnswerSources(
                workspace: model.chatSources,
                citations: message.citations,
                content: message.content,
                appliedClaimIDs: message.appliedMemoryClaimIDs ?? [],
                appliedPersonaDimensions: message.appliedPersonaDimensions ?? [],
                appliedStyleBadges: message.appliedStyleBadges ?? [],
                onRegenerateNeutral: { model.regenerateChatAnswer(message, skipPersonalContext: true) },
                onExcludeSources: { excluded in
                    model.regenerateChatAnswer(message, excludingSourceIDs: excluded)
                },
                isActionDisabled: model.isThinking
            )
            HStack(spacing: 14) {
                if message.versionCount > 1 {
                    let currentIdx = message.activeVersionIndex
                    HStack(spacing: 4) {
                        Button {
                            model.switchChatAnswerVersion(message, toIndex: currentIdx - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .disabled(currentIdx <= 0 || model.isThinking)
                        .help(RecallLocalization.both("查看上一版回答", "Previous answer version"))

                        Text("\(currentIdx + 1) / \(message.versionCount)")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .monospacedDigit()

                        Button {
                            model.switchChatAnswerVersion(message, toIndex: currentIdx + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .disabled(currentIdx + 1 >= message.versionCount || model.isThinking)
                        .help(RecallLocalization.both("查看下一版回答", "Next answer version"))
                    }
                    .foregroundStyle(RecallPalette.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(RecallPalette.border.opacity(0.22), in: Capsule())
                }
                Button {
                    copyContent(message.content)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                        Text(copiedFeedback ? RecallLocalization.both("已复制", "Copied") : RecallLocalization.text("复制"))
                    }
                    .foregroundStyle(copiedFeedback ? RecallPalette.accent : RecallPalette.secondary)
                }
                Menu {
                    Button(RecallLocalization.text("复制并附来源")) { model.exportAnswer(message, toFile: false) }.disabled(message.citations.isEmpty)
                    Button(RecallLocalization.text("导出 Markdown")) { model.exportAnswer(message, toFile: true) }
                Divider()
                ReuseActions(choice: $reuseChoice)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(RecallPalette.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(RecallLocalization.both("保存、导出或继续处理", "Save, export or follow up"))
                .sheet(item: $reuseChoice) { choice in
                    ReuseEditor(choice: choice, text: message.content, topic: model.chatScope.topicID.flatMap { model.matterFileLookupTable()[$0]?.title })
                        .environmentObject(model)
                }
                Button(RecallLocalization.text("重新回答")) { model.regenerateChatAnswer(message) }.disabled(model.isThinking)
                Button { model.rateChatMessage(message, helpful: true) } label: {
                    Image(systemName: message.helpful == true ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .foregroundStyle(message.helpful == true ? RecallPalette.accent : RecallPalette.secondary)
                }.help(RecallLocalization.text("回答有帮助"))
                Button { model.rateChatMessage(message, helpful: false) } label: {
                    Image(systemName: message.helpful == false ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .foregroundStyle(message.helpful == false ? RecallPalette.warning : RecallPalette.secondary)
                }.help(RecallLocalization.text("回答不准确"))
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)
            .opacity(showsActions ? 1 : 0)
            .animation(.easeOut(duration: 0.14), value: showsActions)

            if message.helpful == true {
                Text(
                    model.state.chatFeedbackProfile.settings.learningEnabled
                        ? RecallLocalization.both("已记录反馈，将用于优化后续回答与来源排序", "Feedback saved to improve future answers and source ranking")
                        : RecallLocalization.both("已保存标记（问一问反馈学习已暂停）", "Saved (Ask feedback learning is paused)")
                )
                .font(.caption2)
                .foregroundStyle(RecallPalette.secondary)
            } else if message.helpful == false {
                dislikeTroubleshootingRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .overlay(alignment: .topLeading) {
            Image(systemName: "sparkle").font(.caption.weight(.semibold)).foregroundStyle(RecallPalette.onAccent)
                .frame(width: ChatLayout.avatarSize, height: ChatLayout.avatarSize)
                .background(RecallPalette.accent, in: RoundedRectangle(cornerRadius: 8)).offset(x: -ChatLayout.avatarGutter)
        }
    }

    @ViewBuilder
    private var dislikeTroubleshootingRow: some View {
        let citedNumbers = ChatSourceIndex.inlineCitationNumbers(in: message.content)
        let clusters = model.chatSources.clusters(for: message.citations, citedNumbers: citedNumbers.isEmpty ? nil : citedNumbers)
        let hasPersonalContext = !(message.appliedMemoryClaimIDs ?? []).isEmpty || !(message.appliedStyleBadges ?? []).isEmpty
        let selectedReasons = Set(message.feedbackReasons ?? [])
        let hasNonVerboseReason = !selectedReasons.subtracting([.tooVerbose]).isEmpty
        let learningEnabled = model.state.chatFeedbackProfile.settings.learningEnabled

        VStack(alignment: .leading, spacing: 8) {
            SettingsChipFlow(spacing: 6) {
                ForEach(ChatFeedbackReason.allCases) { reason in
                    let active = selectedReasons.contains(reason)
                    Button {
                        model.toggleChatFeedbackReason(message, reason: reason)
                    } label: {
                        HStack(spacing: 3) {
                            if active {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text(reason.title)
                        }
                        .font(.caption)
                        .foregroundStyle(active ? RecallPalette.warning : RecallPalette.secondary)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3.5)
                        .background(active ? RecallPalette.warning.opacity(0.14) : RecallPalette.surface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                active ? RecallPalette.warning.opacity(0.5) : RecallPalette.border.opacity(0.75),
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            SettingsChipFlow(spacing: 8) {
                if hasNonVerboseReason {
                    Button {
                        model.regenerateChatAnswer(message)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text(RecallLocalization.both("按所选反馈重答", "Retry with feedback"))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RecallPalette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(RecallPalette.selected, in: Capsule())
                        .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.32), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isThinking)
                }

                if !clusters.isEmpty {
                    Button {
                        showsDislikeSources = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 10.5))
                            Text(RecallLocalization.both("核对或排除引用来源", "Check or exclude sources"))
                        }
                        .font(.caption)
                        .foregroundStyle(RecallPalette.text.opacity(0.88))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(RecallPalette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(RecallPalette.border.opacity(0.75), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showsDislikeSources, arrowEdge: .bottom) {
                        ChatSourcesPopover(
                            workspace: model.chatSources,
                            clusters: clusters,
                            onOpen: { id in
                                showsDislikeSources = false
                                if let record = model.chatSources.record(id: id) {
                                    model.sourceToOpen = record
                                }
                            },
                            onExcludeAndRegenerate: { excluded in
                                showsDislikeSources = false
                                model.regenerateChatAnswer(message, excludingSourceIDs: excluded)
                            },
                            isActionDisabled: model.isThinking
                        )
                    }
                }

                if !selectedReasons.contains(.tooBrief) && !(hasNonVerboseReason && selectedReasons.contains(.tooVerbose)) {
                    Button {
                        model.simplifyDislikedAnswer(message, isLatestAssistant: isLatestAssistant)
                    } label: {
                        Text(hasNonVerboseReason
                             ? RecallLocalization.both("精简并按反馈重答", "Simplify & retry")
                             : RecallLocalization.both("精简重答", "Answer more concisely"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.text.opacity(0.88))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(RecallPalette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.border.opacity(0.75), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isThinking)
                }

                if hasPersonalContext {
                    Button {
                        model.regenerateChatAnswer(message, skipPersonalContext: true)
                    } label: {
                        Text(RecallLocalization.both("不带个人偏好重答", "Retry without preferences"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.text.opacity(0.88))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(RecallPalette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.border.opacity(0.75), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isThinking)
                }

                if model.chatScope.isRestricted {
                    Button {
                        model.broadenScopeAndRegenerate(message)
                    } label: {
                        Text(RecallLocalization.both("切换全部记忆重答", "Retry across all memories"))
                            .font(.caption)
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(RecallPalette.selected, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.accent.opacity(0.28), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isThinking)
                }
            }

            Text(
                !learningEnabled
                    ? RecallLocalization.both("已保存标记（问一问反馈学习已暂停，可在设置中开启；仍可手动排除来源重答）", "Saved (Ask feedback learning is paused; manual source exclusion still works)")
                    : (selectedReasons.isEmpty
                        ? RecallLocalization.both("已记录反馈；可选具体原因，点击重答将原地重新核对并调整", "Feedback saved; pick a reason to guide in-place regeneration")
                        : RecallLocalization.both("已记入反馈学习，点击重答将结合全部所选原因原地重新生成", "Saved to feedback learning; retrying will regenerate in place using all selected reasons"))
            )
            .font(.caption2)
            .foregroundStyle(RecallPalette.secondary)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

private struct MarkdownParagraphText: View, Equatable {
    let markdown: String
    var citations: [UUID] = []

    var body: some View {
        let blocks = MarkdownParagraphCache.paragraphs(for: markdown, citations: citations)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(.system(size: 15))
                    .textSelection(.enabled)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private enum MarkdownParagraphCache {
    private final class Box {
        let blocks: [AttributedString]
        init(_ blocks: [AttributedString]) { self.blocks = blocks }
    }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 128
        return c
    }()

    static func paragraphs(for markdown: String, citations: [UUID] = []) -> [AttributedString] {
        let keyString = citations.isEmpty
            ? markdown
            : markdown + "\u{0}" + citations.map(\.uuidString).joined(separator: ",")
        let key = keyString as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        let parsed = ChatResponseFormatter().attributedParagraphs(markdown, citations: citations)
        cache.setObject(Box(parsed), forKey: key)
        return parsed
    }
}

private struct ThinkingCard: View {
    let streamState: ChatStreamState
    let chatController: ChatSessionController
    var onOpenSource: ((UUID) -> Void)? = nil
    let onStreamUpdate: () -> Void

    private static let zhPreviewDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let enPreviewDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static func previewDayText(_ date: Date) -> String {
        RecallLocalization.both(
            zhPreviewDayFormatter.string(from: date),
            enPreviewDayFormatter.string(from: date)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: (chatController.chatEvidenceCount != nil || !streamState.evidencePreviews.isEmpty) ? "checkmark.circle" : "text.bubble")
                    .foregroundStyle(RecallPalette.accent)
                Text(chatController.chatStatusMessage ?? RecallLocalization.both("正在理解这个问题…", "Reading the question…"))
                    .font(.callout).foregroundStyle(RecallPalette.secondary)
                ChatThinkingWave()
                Spacer(minLength: 0)
            }
            if !streamState.evidencePreviews.isEmpty {
                let visible = Array(streamState.evidencePreviews.prefix(3))
                let overflow = max(0, streamState.evidencePreviews.count - visible.count)
                SettingsChipFlow(spacing: 6) {
                    ForEach(visible) { item in
                        Button {
                            if let firstID = item.sourceIDs.first {
                                onOpenSource?(firstID)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(Self.previewDayText(item.day))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(RecallPalette.accent)
                                    .fixedSize()
                                Text(item.title)
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: 230, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(RecallPalette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.border.opacity(0.65), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(onOpenSource == nil || item.sourceIDs.isEmpty)
                        .help(item.label)
                    }
                    if overflow > 0 {
                        Text("+\(overflow)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RecallPalette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecallPalette.border.opacity(0.5), lineWidth: 1))
                    }
                }
            }
            if !streamState.typingMessageContent.isEmpty {
                MarkdownParagraphText(markdown: streamState.typingMessageContent)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: streamState.typingMessageContent) { _, _ in
            onStreamUpdate()
        }
        .onChange(of: streamState.evidencePreviews) { _, _ in
            onStreamUpdate()
        }
    }
}

private struct ChatFailedTurnCard: View {
    let turn: FailedChatTurn
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(RecallPalette.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(RecallLocalization.both("本次回答未能完成", "Could not finish this reply"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RecallPalette.text)
                Text(turn.reason)
                    .font(.caption)
                    .foregroundStyle(RecallPalette.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(RecallLocalization.both("重试", "Retry"), action: onRetry)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(RecallPalette.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(RecallLocalization.both("关闭提示", "Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(RecallPalette.warning.opacity(0.38), lineWidth: 1)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChatComposer: View {
    @EnvironmentObject private var model: RecallAppModel
    @Binding var question: String
    let isSending: Bool
    let scopeTitle: String
    let onSend: () -> Void
    let focusTrigger: Int
    let compactVerticalPadding: Bool
    @State private var isFocused: Bool
    @State private var localFocusRequest: Int
    @State private var editorHeight: CGFloat = 44
    @State private var dismissedCommandQuery: String?
    @State private var selectedCommandIndex = 0

    init(
        question: Binding<String>,
        isSending: Bool,
        scopeTitle: String,
        onSend: @escaping () -> Void,
        initiallyFocused: Bool = false,
        focusTrigger: Int = 0,
        compactVerticalPadding: Bool = false
    ) {
        _question = question
        self.isSending = isSending
        self.scopeTitle = scopeTitle
        self.onSend = onSend
        self.focusTrigger = focusTrigger
        self.compactVerticalPadding = compactVerticalPadding
        _isFocused = State(initialValue: initiallyFocused)
        _localFocusRequest = State(initialValue: initiallyFocused ? 1 : 0)
    }

    private var isScoped: Bool {
        model.chatScope.topicID != nil || model.chatScope.recentDays != nil || model.chatScope.appName != nil
    }

    private var scopeSymbol: String {
        if model.chatScope.topicID != nil { return "square.stack.3d.up" }
        if model.chatScope.appName != nil { return "app.badge" }
        if model.chatScope.recentDays != nil { return "calendar" }
        return "line.3.horizontal.decrease"
    }

    private var commandSuggestions: [ChatCommand] {
        guard isFocused, dismissedCommandQuery != question else { return [] }
        return ChatCommand.suggestions(for: question)
    }

    private var activeCommandIndex: Int {
        guard !commandSuggestions.isEmpty else { return 0 }
        return min(max(0, selectedCommandIndex), commandSuggestions.count - 1)
    }

    private var activeCommand: ChatCommand? {
        guard !commandSuggestions.isEmpty else { return nil }
        return commandSuggestions[activeCommandIndex]
    }

    var body: some View {
        ChatReadingColumn { editor }
            .padding(.vertical, compactVerticalPadding ? 4 : 14)
            .onChange(of: question) { _, value in
                selectedCommandIndex = 0
                if value != dismissedCommandQuery { dismissedCommandQuery = nil }
            }
            .onChange(of: focusTrigger) { _, _ in
                localFocusRequest += 1
            }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            RecallChatInput(
                text: $question,
                height: $editorHeight,
                placeholder: RecallLocalization.text("向 Recall 提问…"),
                focusRequest: localFocusRequest,
                onFocus: { isFocused = $0 },
                onSubmit: {
                    if let command = activeCommand { insertCommand(command) } else { submit() }
                },
                onTab: {
                    guard let command = activeCommand else { return false }
                    insertCommand(command); return true
                },
                onEscape: {
                    if !commandSuggestions.isEmpty { dismissedCommandQuery = question }
                    else if isSending { model.stopChat() }
                },
                onMoveVertical: { step in
                    guard !commandSuggestions.isEmpty else { return false }
                    let count = commandSuggestions.count
                    selectedCommandIndex = (activeCommandIndex + step + count) % count
                    return true
                }
            )
            .frame(height: editorHeight)
            .frame(minHeight: 42, alignment: .topLeading)

            HStack(spacing: 8) {
                composerScopeControl
                composerCategoryControl
                Spacer(minLength: 8)
                sendControl
            }
        }
        .padding(.top, 12)
        .padding(.leading, ChatLayout.textInset)
        .padding(.trailing, 10)
        .padding(.bottom, 10)
        .frame(minHeight: 92, alignment: .top)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isFocused ? RecallPalette.accent.opacity(0.65) : RecallPalette.border.opacity(0.55), lineWidth: isFocused ? 1.5 : 1)
        }
        .shadow(color: RecallPalette.shadow.opacity(isFocused ? 0.09 : 0.055), radius: isFocused ? 20 : 14, y: 6)
        .animation(.easeOut(duration: 0.16), value: isFocused)
        .overlay(alignment: .top) {
            if !commandSuggestions.isEmpty {
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottom) {
                        commandMenu
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 10)
                    }
            }
        }
    }

    private var composerScopeControl: some View {
        let currentCategory = model.chatScope.category
        let currentApp = model.chatScope.appName
        let apps = model.chatScopeApps
        return HStack(spacing: 3) {
            Menu {
                Button {
                    model.setChatScope(MemoryQueryScope(category: currentCategory))
                } label: {
                    if !isScoped {
                        Label(RecallLocalization.text("全部记忆"), systemImage: "checkmark")
                    } else {
                        Text(RecallLocalization.text("全部记忆"))
                    }
                }
                Divider()
                Button {
                    model.setChatScope(MemoryQueryScope(recentDays: 1, category: currentCategory, appName: currentApp))
                } label: {
                    if model.chatScope.recentDays == 1 && model.chatScope.topicID == nil {
                        Label(RecallLocalization.both("今天", "Today"), systemImage: "checkmark")
                    } else {
                        Text(RecallLocalization.both("今天", "Today"))
                    }
                }
                Button {
                    model.setChatScope(MemoryQueryScope(recentDays: 7, category: currentCategory, appName: currentApp))
                } label: {
                    if model.chatScope.recentDays == 7 && model.chatScope.topicID == nil {
                        Label(RecallLocalization.text("最近七天"), systemImage: "checkmark")
                    } else {
                        Text(RecallLocalization.text("最近七天"))
                    }
                }
                Button {
                    model.setChatScope(MemoryQueryScope(recentDays: 30, category: currentCategory, appName: currentApp))
                } label: {
                    if model.chatScope.recentDays == 30 && model.chatScope.topicID == nil {
                        Label(RecallLocalization.text("最近三十天"), systemImage: "checkmark")
                    } else {
                        Text(RecallLocalization.text("最近三十天"))
                    }
                }
                if !apps.isEmpty || currentApp != nil {
                    Divider()
                    Menu(RecallLocalization.both("指定应用", "By app")) {
                        Button {
                            var next = model.chatScope
                            next.appName = nil
                            model.setChatScope(next)
                        } label: {
                            if currentApp == nil {
                                Label(RecallLocalization.both("全部应用", "All apps"), systemImage: "checkmark")
                            } else {
                                Text(RecallLocalization.both("全部应用", "All apps"))
                            }
                        }
                        Divider()
                        ForEach(apps, id: \.self) { app in
                            Button {
                                var next = model.chatScope
                                next.appName = app
                                model.setChatScope(next)
                            } label: {
                                if currentApp?.caseInsensitiveCompare(app) == .orderedSame {
                                    Label(app, systemImage: "checkmark")
                                } else {
                                    Text(app)
                                }
                            }
                        }
                    }
                }
                if !model.matterFiles.isEmpty {
                    Divider()
                    Menu(RecallLocalization.text("指定主题")) {
                        ForEach(model.matterFiles) { file in
                            Button {
                                model.setChatScope(MemoryQueryScope(
                                    topicID: file.id,
                                    category: currentCategory,
                                    appName: currentApp,
                                    topicEvidenceIDs: Set(file.evidenceIDs)
                                ))
                            } label: {
                                if model.chatScope.topicID == file.id {
                                    Label(file.title, systemImage: "checkmark")
                                } else {
                                    Text(file.title)
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: scopeSymbol)
                        .font(.system(size: 11, weight: .medium))
                    Text(scopeTitle)
                        .font(.caption.weight(isScoped ? .medium : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: 165, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(isScoped ? RecallPalette.accent : RecallPalette.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isSending)

            if isScoped {
                Button {
                    model.setChatScope(MemoryQueryScope(category: currentCategory))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RecallPalette.accent.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .accessibilityLabel(RecallLocalization.both("清除时间、应用和主题限制", "Clear date, app and topic filters"))
                .help(RecallLocalization.both("清除时间、应用和主题限制，保留记忆类型", "Clear date, app and topic filters, keeping the memory type"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            isScoped ? RecallPalette.selected : RecallPalette.border.opacity(0.24),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                isScoped ? RecallPalette.accent.opacity(0.28) : Color.clear,
                lineWidth: 1
            )
        )
        .help(RecallLocalization.text("限制本次提问检索的时间、应用或主题范围"))
    }

    private var composerCategoryControl: some View {
        let selected = model.chatScope.category
        return HStack(spacing: 3) {
            Menu {
                Button {
                    var next = model.chatScope
                    next.category = nil
                    model.setChatScope(next)
                } label: {
                    if selected == nil {
                        Label(RecallLocalization.both("全部类型", "All types"), systemImage: "checkmark")
                    } else {
                        Text(RecallLocalization.both("全部类型", "All types"))
                    }
                }
                Divider()
                ForEach(MemoryScopeCategory.allCases) { category in
                    Button {
                        var next = model.chatScope
                        next.category = category
                        model.setChatScope(next)
                    } label: {
                        if selected == category {
                            Label(category.title, systemImage: "checkmark")
                        } else {
                            Label(category.title, systemImage: category.symbol)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: selected?.symbol ?? "square.grid.2x2")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(selected?.title ?? RecallLocalization.both("记忆类型", "Memory type"))
                        .font(.caption.weight(selected != nil ? .medium : .regular))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(selected != nil ? RecallPalette.accent : RecallPalette.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isSending)

            if selected != nil {
                Button {
                    var next = model.chatScope
                    next.category = nil
                    model.setChatScope(next)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RecallPalette.accent.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(isSending)
                .help(RecallLocalization.both("恢复全部记忆类型", "Reset memory type"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            selected != nil ? RecallPalette.selected : RecallPalette.border.opacity(0.24),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                selected != nil ? RecallPalette.accent.opacity(0.28) : Color.clear,
                lineWidth: 1
            )
        )
        .help(RecallLocalization.both("按沟通承诺、工作进展或笔记资料筛选（输入 / 仍可使用快捷指令）", "Filter by chats/promises, work, or notes (type / for slash commands)"))
    }

    private var canSend: Bool {
        (!isSending || ChatCommand.parse(question) == .clear)
            && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var sendControl: some View {
        if isSending && ChatCommand.parse(question) != .clear {
            Button {
                model.stopChat()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(RecallPalette.surface)
                    .frame(width: 32, height: 32)
                    .background(RecallPalette.text.opacity(0.86), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(RecallLocalization.both("停止生成", "Stop generating"))
            .help(RecallLocalization.both("停止生成 (Esc)", "Stop generating (Esc)"))
        } else {
            Button(action: submit) {
                Image(systemName: ChatCommand.parse(question) == .clear ? "trash" : "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(RecallPalette.onAccent)
                    .frame(width: 32, height: 32)
                    .background(sendButtonColor, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(ChatCommand.parse(question) == .clear ? RecallLocalization.both("清空当前对话", "Clear this chat") : RecallLocalization.text("发送消息"))
            .help(ChatCommand.parse(question) == .clear ? RecallLocalization.both("清空当前对话…", "Clear this chat…") : RecallLocalization.text("发送消息"))
        }
    }

    private var commandMenu: some View {
        let highlightedIndex = activeCommandIndex
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(commandSuggestions.enumerated()), id: \.element.id) { index, command in
                let isHighlighted = index == highlightedIndex
                Button { insertCommand(command) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: command.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isHighlighted ? RecallPalette.accent : RecallPalette.secondary)
                            .frame(width: 24)
                        Text(command.rawValue)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .foregroundStyle(RecallPalette.text)
                            .frame(minWidth: 84, alignment: .leading)
                        Text(command.detail)
                            .font(.system(size: 13.5))
                            .foregroundStyle(RecallPalette.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.turn.down.left")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isHighlighted ? RecallPalette.accent : RecallPalette.secondary.opacity(0.7))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(
                        isHighlighted ? RecallPalette.selected : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { selectedCommandIndex = index }
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: ChatCommandFramesKey.self,
                            value: [command: proxy.frame(in: .named(ChatCommandLayoutAnchor.space))]
                        )
                    }
                }
                .accessibilityLabel(command.rawValue + "，" + command.title)
                .focusable(false)
                .help(RecallLocalization.text("填入命令后，发送才会执行"))
            }
            Text(RecallLocalization.text("点击或按 Tab / 回车填入，发送后执行"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 4)
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(RecallPalette.surface)
                .shadow(color: RecallPalette.shadow.opacity(0.12), radius: 18, y: 6)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(RecallPalette.border.opacity(0.65), lineWidth: 1)
        }
    }

    private func insertCommand(_ command: ChatCommand) {
        let inserted = command == .remind ? command.rawValue + " " : command.rawValue
        dismissedCommandQuery = inserted
        question = inserted
        isFocused = true
        localFocusRequest += 1
    }

    private var sendButtonColor: Color {
        canSend ? RecallPalette.accent : RecallPalette.secondary.opacity(0.45)
    }

    private func submit() {
        guard canSend else { return }
        onSend()
    }
}

private struct ChatInlineReminderCard: View {
    @EnvironmentObject private var model: RecallAppModel
    let attachment: ChatReminderAttachment
    let sourceCaptureIDs: [UUID]

    private var liveReminder: ReminderCandidate? {
        model.state.reminders.first { $0.id == attachment.reminderID }
    }

    private var displayTitle: String {
        liveReminder?.title ?? attachment.title
    }

    private var displayDetail: String {
        liveReminder?.detail ?? attachment.detail
    }

    private var effectiveDue: Date {
        if let liveReminder, let due = ReminderTimeline.effectiveDueAt(liveReminder) {
            return due
        }
        return attachment.dueAt
    }

    private var effectiveRecurrence: ReminderRecurrence {
        liveReminder?.recurrence ?? attachment.recurrence
    }

    private var formattedDueText: String {
        let base = effectiveDue.formatted(date: .abbreviated, time: .shortened)
        if effectiveRecurrence == .none { return base }
        return base + RecallLocalization.both(" · \(effectiveRecurrence.title)", " · \(effectiveRecurrence.title)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let live = liveReminder {
                switch live.status {
                case .scheduled, .snoozed, .planned:
                    scheduledContent
                case .proposed:
                    if attachment.notificationIssue != nil && attachment.mode == .scheduledDirectly {
                        permissionFallbackContent
                    } else {
                        draftConfirmationContent
                    }
                case .completed:
                    completedContent
                case .dismissed, .cancelled:
                    undoneContent
                }
            } else {
                undoneContent
            }
        }
        .padding(14)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(RecallPalette.border.opacity(0.65), lineWidth: 1)
        )
    }

    private var scheduledContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(displayTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(RecallPalette.text)
                        Text(RecallLocalization.both("已安排", "Scheduled"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(RecallPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RecallPalette.selected, in: Capsule())
                    }
                    Text(formattedDueText)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                    if !displayDetail.isEmpty {
                        Text(displayDetail)
                            .font(.caption)
                            .foregroundStyle(RecallPalette.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button(RecallLocalization.both("改时间", "Reschedule")) {
                    model.editChatReminder(attachment, sourceCaptureIDs: sourceCaptureIDs)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(RecallLocalization.both("撤销提醒", "Undo")) {
                    model.undoChatReminder(id: attachment.reminderID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button(RecallLocalization.both("在提醒中查看", "View in Reminders")) {
                    model.destination = .reminder(attachment.reminderID)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.accent)
            }
        }
    }

    private var draftConfirmationContent: some View {
        let preferredHour = model.state.reminderLearningProfile.preferredHour
        let quickOptions = ReminderSnoozeOption.allCases.filter { $0.isAvailable() }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "clock.badge.questionmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(displayTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(RecallPalette.text)
                        Text(RecallLocalization.both("待确认时间", "Confirm time"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(RecallPalette.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RecallPalette.border.opacity(0.35), in: Capsule())
                    }
                    Text(RecallLocalization.both("预填时间：", "Prefilled: ") + formattedDueText)
                        .font(.caption)
                        .foregroundStyle(RecallPalette.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                ForEach(quickOptions) { option in
                    Button(option.title(preferredHour: preferredHour)) {
                        model.confirmChatReminderDraft(
                            attachment,
                            sourceCaptureIDs: sourceCaptureIDs,
                            dueAt: option.date(preferredHour: preferredHour),
                            recurrence: effectiveRecurrence
                        )
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RecallPalette.selected.opacity(0.7), in: Capsule())
                }
            }
            HStack(spacing: 10) {
                Button(RecallLocalization.both("确认创建", "Confirm")) {
                    model.confirmChatReminderDraft(attachment, sourceCaptureIDs: sourceCaptureIDs)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(RecallLocalization.both("自选时间…", "Pick time…")) {
                    model.editChatReminder(attachment, sourceCaptureIDs: sourceCaptureIDs)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(RecallLocalization.both("取消", "Cancel")) {
                    model.undoChatReminder(id: attachment.reminderID)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            }
        }
    }

    private var permissionFallbackContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RecallPalette.warning)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(RecallPalette.text)
                    Text(RecallLocalization.both("已保存在「待确认」，系统通知尚未安排（\(formattedDueText)）", "Saved under To confirm; notification not scheduled yet (\(formattedDueText))"))
                        .font(.caption)
                        .foregroundStyle(RecallPalette.warning)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button(RecallLocalization.both("去系统设置", "System Settings")) {
                    model.openNotificationSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(RecallLocalization.both("重试安排", "Retry")) {
                    model.confirmChatReminderDraft(attachment, sourceCaptureIDs: sourceCaptureIDs)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(RecallLocalization.both("改时间", "Reschedule")) {
                    model.editChatReminder(attachment, sourceCaptureIDs: sourceCaptureIDs)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(RecallLocalization.both("撤销提醒", "Undo")) {
                    model.undoChatReminder(id: attachment.reminderID)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
            }
        }
    }

    private var completedContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(RecallPalette.accent)
            Text(displayTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(RecallPalette.secondary)
            Spacer(minLength: 0)
            Text(RecallLocalization.both("已完成", "Completed"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
        }
    }

    private var undoneContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle")
                .foregroundStyle(RecallPalette.secondary)
            Text(RecallLocalization.both("已撤销定时提醒：\(displayTitle)", "Reminder undone: \(displayTitle)"))
                .font(.caption)
                .foregroundStyle(RecallPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(RecallLocalization.both("重新安排…", "Schedule again…")) {
                model.editChatReminder(attachment, sourceCaptureIDs: sourceCaptureIDs)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

extension RecallRootView {
    @MainActor package static func previewPage(_ name: String) -> AnyView {
        switch name {
        case "global-search": AnyView(GlobalMemorySearchSheet())
        case "global-search-results": AnyView(GlobalMemorySearchSheet(initialQuery: "Atlas"))
        case "global-search-dates": AnyView(GlobalMemorySearchSheet(initialQuery: "Atlas", initialDates: true))
        case "global-search-calendar": AnyView(TimelineCalendarPopover(selectedDay: .now, selectDay: { _ in }).padding(24))
        case "archive-recovery": AnyView(ArchiveRecoveryView(startup: RecallStartupController.preview()))
        case "archive-safety": AnyView(LocalArchiveSafetyCard().padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(RecallPalette.background))
        case "record-retention": AnyView(RetentionDetailPreview())
        case "preferences": AnyView(PrivacyAndModelView(initialCategory: "使用偏好"))
        case "first-moment": AnyView(FirstMomentView())
        case "sample": AnyView(FirstMomentView(sampleMode: true))
        case "navigation": AnyView(RecallNavigationPreview())
        case "navigation-timeline-detail": AnyView(RecallRootView())
        case "daily", "daily-long": AnyView(DailySummariesView())
        case "daily-calendar", "daily-calendar-missing", "daily-calendar-empty":
            AnyView(DailyReviewCalendarPreview(missingSelection: name.hasSuffix("missing"), empty: name.hasSuffix("empty")))
        case "period", "period-stale", "period-updating", "period-stale-updating", "period-work", "period-work-empty":
            AnyView(ReviewWorkspaceView(initialPeriod: true))
        case "period-work-sources": AnyView(PeriodReviewMaterialsPreview())
        case "topic-detail": AnyView(TopicDetailView(topicID: "topic:atlas发布流程优化", onDismiss: {}))
        case "topics", "knowledge", "knowledge-empty", "knowledge-many", "knowledge-persona", "knowledge-persona-kept", "knowledge-persona-paused", "knowledge-persona-failed": AnyView(MatterWorkspaceView(continueChat: { _ in }))
        case "persona-evidence": AnyView(PersonaEvidenceSheet())
        case "rules": AnyView(EventRulesView())
        case "reminders": AnyView(RemindersView())
        case "reminder-new": AnyView(NewReminderSheet(preferredHour: 9, onCreate: { _, _, _, _ in }))
        case "reminder-calendar": AnyView(ReminderCalendarPreview())
        case "review-schedule", "review-schedule-saving": AnyView(ReviewScheduleEditor(schedule: ReviewSchedule(template: ReviewTemplate(kind: .personal)), previewSaving: name.hasSuffix("saving")))
        case "reminder-history", "reminder-history-empty": AnyView(RemindersView(initialTab: 2))
        case "reminder-history-hover": AnyView(RemindersView(initialTab: 2, previewHistoryHover: true))
        case "timeline": AnyView(RecordTimelineView())
        case "today": AnyView(TodayWorkspaceView())
        case "today-offline": AnyView(ScrollView { OfflineDayCard().padding(24) })
        case "settings-sensitive": AnyView(ScrollView { VStack(spacing: 14) { SensitiveContentSettings(); DiskEncryptionCard(); AttentionSettingsCard() }.padding(24) })
        case "last-time": AnyView(LastTimeSheet(query: LastTimeQuery(title: "Atlas 发布计划", appName: "Synthetic Notes", records: [])))
        case "settings": AnyView(PrivacyAndModelView())
        case "appearance": AnyView(PrivacyAndModelView(initialCategory: "外观"))
        case "appearance-compact": AnyView(RecallSettingsPreview())
        case "model-editor": AnyView(ModelConnectionEditorSheet(configuration: LLMConfiguration(provider: .anthropicCompatible, baseURLString: "https://model.example.invalid/anthropic", model: "Example-Flash", apiKey: "synthetic-layout-credential"), savedKeyExists: true, onSave: { _, _ in }))
        case "model-editor-new": AnyView(ModelConnectionEditorSheet(configuration: LLMConfiguration(), savedKeyExists: false, onSave: { _, _ in }))
        case "model-editor-success", "model-editor-failure": AnyView(ModelConnectionStatusPreview(fails: name.hasSuffix("failure")))
        case "chat-sources": AnyView(ChatSourcesPreview())
        case "chat-commands": AnyView(ChatView(initialQuestion: "/", initiallyFocused: true))
        default: AnyView(ChatView())
        }
    }
}

private struct RecallSettingsPreview: View {
    var body: some View { PrivacyAndModelView(initialCategory: "外观").padding() }
}

private struct ModelConnectionStatusPreview: View {
    let fails: Bool
    @StateObject private var draft = ModelConnectionDraft(configuration: LLMConfiguration(baseURLString: "https://model.example.invalid/v1", model: "Example-Flash", apiKey: "synthetic-layout-credential"), savedKeyExists: true)
    var body: some View {
        ModelConnectionEditorSheet(draft: draft).task {
            let fails = fails
            draft.test { _ in if fails { throw URLError(.cannotConnectToHost) } }
        }
    }
}

private struct RetentionDetailPreview: View {
    @EnvironmentObject private var model: RecallAppModel
    var body: some View {
        if let source = model.state.captures.first { CaptureDetailSheet(capture: source) }
    }
}

