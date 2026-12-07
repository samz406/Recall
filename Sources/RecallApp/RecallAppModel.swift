import Foundation
import RecallKit
import SwiftUI
import AppKit

enum ReminderDiscoveryStatus: Equatable {
    case idle
    case searching(eligibleRecordCount: Int, analyzingRecordCount: Int)
    case completed(eligibleRecordCount: Int, analyzedRecordCount: Int, discoveredCount: Int, completedAt: Date)
    case unavailable(String), failed(String), cancelled(String), partial(String)
}

extension Notification.Name {
    static let recallOpenAsk = Notification.Name("im.recall.app.open-ask")
    static let recallReminderAction = Notification.Name("im.recall.app.reminder-action")
    static let recallOpenReminders = Notification.Name("im.recall.app.open-reminders")
    static let recallOpenWeeklyReview = Notification.Name("im.recall.app.open-weekly-review")
    static let recallOpenDailyReview = Notification.Name("im.recall.app.open-daily-review")
}

@MainActor
final class RecallAppModel: ObservableObject {
    struct TodayOverviewSnapshot {
        let overviewData: LocalBriefing.TodayOverviewData
        let proposedReminders: [ReminderCandidate]
        let latestSummary: DailySummary?
    }

    private struct TodayOverviewCacheKey: Equatable {
        let inputsRevision: UInt64
        let minuteBucket: Int
        let language: String
    }

    private struct ExperienceHintCacheKey: Equatable {
        let mattersRevision: UInt64
        let enabled: Bool
        let dismissed: [String]
        let dismissing: Set<String>
    }

    @Published var state = RecallState() {
        didSet {
            timelineWorkspace.update(captures: state.captures)
            chatSources.update(state)
            globalSearch.update(state, matters: matterFiles)
            todayInputsRevision &+= 1
            cachedCapturesByID = nil
            if oldValue.topicReviews != state.topicReviews || oldValue.topicRegistry != state.topicRegistry {
                mattersRevision &+= 1
                cachedTopicCardSummaries.removeAll()
                cachedTopicReviewsByID = nil
                cachedMatterLookup = nil
            }
            if let source = sourceToOpen, !state.captures.contains(where: { $0.id == source.id }) {
                sourceToOpen = nil
            }
            if let echo = activeCognitionEcho {
                let allowedIDs = Set(EvidenceAccess.records(state).map(\.id))
                if !state.cognition.settings.isRunningAllowed || !Set(echo.sourceIDs).isSubset(of: allowedIDs) {
                    activeCognitionEcho = nil
                }
            }
            if oldValue.reminders != state.reminders {
                proposedReminderCount = state.reminders.reduce(into: 0) { count, item in
                    if item.status == .proposed { count += 1 }
                }
                let active = Set(state.reminders.lazy.filter(\.status.needsNotification).map(\.id))
                for old in oldValue.reminders where old.status.needsNotification && !active.contains(old.id) {
                    notificationScheduler.cancel(old)
                }
            }
        }
    }
    private(set) var todayInputsRevision: UInt64 = 0
    private(set) var mattersRevision: UInt64 = 0
    @Published private(set) var proposedReminderCount = 0
    private var cachedTodayOverview: (key: TodayOverviewCacheKey, snapshot: TodayOverviewSnapshot)?
    let reviewPresentationCache = ReviewPresentationCache()
    private var cachedExperienceHint: (key: ExperienceHintCacheKey, hint: ExperienceHint?)?
    private var cachedTopicCardSummaries: [String: TopicReading.TopicCardSummary] = [:]
    private var cachedTopicReviewsByID: [String: TopicModelReview]?
    private var cachedMatterLookup: [String: MatterFile]?
    private var cachedCapturesByID: [UUID: CaptureRecord]?
    private var lastActiveRefreshAt: Date?
    let isPreview: Bool
    let globalShortcuts = GlobalShortcutService()
    let captureFeedback = CaptureFeedbackPresenter()
    var shortcutConfigurationID: String?
    var isRecordingShortcut = false
    @Published var archiveBackupPending = false
    @Published var pendingFileCleanupCount = 0
    @Published var isClearingAllData = false
    @Published var credentialMaintenanceWarning: String?
    @Published var shortcutsReady = false
    @Published var openAskRequested = false
    @Published var pendingChatDraft: String?
    @Published var reviewsRequested = false
    @Published var pendingEvidenceURL: URL?
    @Published var showsOnboarding = false
    @Published var showsTextEntry = false
    @Published var showsThoughtComposer = false
    @Published var openThinkingTabRequested = false
    @Published var isRunningCognition = false
    @Published var reentryBriefByTopicID: [String: ReentryBrief] = [:]
    @Published var activeCognitionEcho: CognitionEcho?
    var cognitionTask: Task<Void, Never>?
    @Published var showsMeetingPanel = false
    @Published var addedTodayUndo: ReminderCandidate?
    @Published var topicActionUndo: TopicActionUndo?
    @Published var selectedWorkspaceTopicID: String?
    @Published var openMattersSectionRequested = false
    @Published var lastExternalTarget: CaptureTarget?
    @Published var lastTimeQuery: LastTimeQuery?
    @Published var meetingBriefToShow: MeetingBrief?
    let serviceProvider = RecallServiceProvider()
    var meetingBriefTimer: Timer?
    let calendarReader: any CalendarReading = EventKitCalendarReader()
    var openMainWindow: (() -> Void)?
    private var targetObserver: NSObjectProtocol?
    private var shortcutWakeObserver: NSObjectProtocol?
    let timelineWorkspace = TimelineWorkspace()
    let chatSources = ChatSourcesWorkspace()
    let globalSearch = GlobalSearchWorkspace()
    @Published var isLoadingSavedState = true
    private var isFinishingStartup = true
    @Published var tasks: [RecallTaskStatus] = []
    var taskRetryActions: [UUID: () -> Void] = [:]
    @Published var navigationRevision = UUID()
    @Published var destination: MemorySearchDestination? { didSet { navigationRevision = UUID() } }
    @Published var sourceToOpen: CaptureRecord?
    @Published var reminderDraft: ReminderCandidate?
    @Published var showsGlobalSearch = false
    @Published var summaryFeedbackTarget: SummaryFeedbackTarget?
    @Published var showsSummaryFeedbackHistory = false
    @Published var showsTaskHistory = false
    @Published var generatingTopicID: String?
    var automaticTopicSummaryBudget = 3
    let topicReviewResponderOverride: (any LLMResponding)?
    var topicReviewIsAutomatic = false
    var topicSummaryAttempts: [String: String] = [:]
    var topicReviewTask: Task<Void, Never>?
    var topicReviewStatusID: UUID?
    var captureUnderstandingTask: Task<Void, Never>?
    var captureUnderstandingTimer: Timer?
    var summaryFeedbackTask: Task<Void, Never>?
    var summaryFeedbackTimer: Timer?
    @Published var dailyToOpen: UUID?
    @Published var topicToOpen: String?
    @Published var knowledgeToOpen: UUID?
    @Published private(set) var matterFiles: [MatterFile] = [] {
        didSet {
            todayInputsRevision &+= 1
            mattersRevision &+= 1
            cachedTopicCardSummaries.removeAll()
            cachedMatterLookup = nil
            globalSearch.update(state, matters: matterFiles)
        }
    }
    @Published private(set) var memoryWorkspace: MemoryWorkspaceProjection?
    var reviewIndex: ReviewWorkspaceIndex { memoryWorkspace?.review ?? ReviewWorkspaceIndex() }
    private let memoryWorkspaceCache = MemoryWorkspaceCache()
    struct QueuedWeeklyReview: Identifiable, Equatable {
        let id = UUID()
        let versionKey: String
        let period: ReviewPeriod
        let template: ReviewTemplate
        let scope: ReviewScope
        let replacing: UUID?
        let isRetry: Bool
    }
    @Published private(set) var isGeneratingWeeklyReview = false
    @Published private(set) var runningWeeklyVersionKey: String?
    @Published private(set) var queuedWeeklyReviews: [QueuedWeeklyReview] = []
    @Published var weeklyReviewMessage: String?
    @Published private(set) var savingReviewScheduleIDs: Set<UUID> = []
    @Published private(set) var deletingWeeklyReportIDs: Set<UUID> = []
    @Published var reviewTopicToOpen: String?
    @Published var weeklyReportToOpen: UUID?
    private var weeklyReviewTask: Task<Void, Never>?
    private var weeklyReviewStatusID: UUID?
    private var weeklyReviewMetrics: DailyReviewMetrics?
    private var weeklyScheduleTimer: Timer?
    private var weeklyWakeObserver: NSObjectProtocol?
    @Published private(set) var isBuildingMatters = false
    @Published private(set) var isOrganizingMemory = false
    @Published var memoryMaintenanceMessage: String?
    private var memoryMaintenanceTimer: Timer?
    private var memoryMaintenanceTask: Task<Void, Never>?
    private var memoryMaintenanceAfter: Date = .distantPast
    @Published private(set) var matterBuildMessage: String?
    @Published var completingMatterIDs: Set<String> = []
    @Published private(set) var completingReminderIDs: Set<UUID> = []
    @Published private(set) var completingSummaryActionIDs: Set<UUID> = []
    @Published private(set) var dailyReviewActionMessages: [UUID: String] = [:]
    @Published private(set) var dismissingExperienceIDs: Set<String> = []
    private var matterBuildTask: Task<Void, Never>?
    @Published var isRecording = false
    @Published var isThinking = false
    @Published private(set) var chatStatusMessage: String?
    @Published var chatScope = MemoryQueryScope.all
    @Published private(set) var chatSessions: [ConversationSessionSummary] = []
    @Published private(set) var chatEvidenceCount: Int?
    @Published var typingMessageContent = ""
    private var chatTask: Task<Void, Never>?
    private var chatRequestID = UUID()
    @Published var noticeMessage: String?
    @Published var deletionUndoNotice: RecentlyDeletedMemory?
    @Published var deletedConversationUndo: DeletedConversationUndoSnapshot?
    @Published private(set) var enterKeyMonitorStatus: GlobalEnterKeyRecorderStatus = .disabled
    @Published private(set) var diagnosticEntries: [RecallDiagnosticEntry]
    @Published private(set) var reminderDeliveryStates: [UUID: ReminderDeliveryState] = [:]
    /// One catch-up popup per reminder occurrence for this launch. Cleared notifications must not repeat every refresh.
    private var deliveredOverdueKeys: Set<String> = []
    /// Nil until checked or when this host cannot use notifications. Never prompts.
    @Published private(set) var reminderNotificationsAllowed: Bool?
    /// Notification actions that arrived before the saved archive finished loading.
    private var pendingReminderActions: [(id: UUID, action: String)] = []
    @Published private(set) var isUpdatingReminderHistory = false
    @Published private(set) var reminderDiscoveryStatus: ReminderDiscoveryStatus = .idle

    let storage: RecallStorage
    let store: FileMemoryStore
    let pipeline: CapturePipeline
    private let assistant: MemoryAssistant
    private var reminderDiscoveryTask: Task<Void, Never>?
    private var reminderDiscoveryRunID = UUID()
    private var reminderDiscoveryTaskID: UUID?
    @Published private(set) var reminderDiscoveryProgress = ReminderDiscoveryProgress(completedRecords: 0, totalRecords: 0, phase: "准备记录")
    let notificationScheduler = LocalNotificationScheduler()
    private let reminderCreationScheduler: any ReminderCreationScheduling
    private let enterKeyRecorder = GlobalEnterKeyRecorder()
    private var dailySummaryTimer: Timer?
    private var recentlyDeletedTimer: Timer?
    private var recentlyDeletedRetryAfter: Date?
    private var isPurgingRecentlyDeleted = false
    @Published private(set) var isGeneratingDailySummary = false
    private(set) var generatingDailyReviewDay: Date?
    @Published private(set) var isRefreshingPersonaProfile = false
    private var personaProfileTask: Task<Void, Never>?
    private var personaProfileTimer: Timer?
    private let personaResponderOverride: (any LLMResponding)?
    @Published private(set) var isUpdatingPersonaProfile = false
    private var dailyReviewTask: Task<Void, Never>?
    private let dailyReviewResponderOverride: (any LLMResponding)?
    private let chatResponderOverride: (any LLMResponding)?
    private var dailyReviewStatusID: UUID?
    private var dailyReviewBackfillPausedUntil: Date?
    private var isDailyReviewBackfillPaused: Bool { dailyReviewBackfillPausedUntil.map { Date.now < $0 } ?? false }
    private var pendingDailySummaries: [(day: Date, reason: DailySummaryReason)] = []
    private var wakeRefreshTask: Task<Void, Never>?
    private var scheduledDailyTransientRetries: [Date: Int] = [:]
    private var scheduledDailyRetryAfter: [Date: Date] = [:]
    private var scheduledDailyRetryTimer: Timer?
    /// A period review the user asked for once the listed daily reviews exist.
    struct PendingPeriodReview {
        let period: ReviewPeriod
        let template: ReviewTemplate
        let scope: ReviewScope
        let days: Set<Date>
        var replacing: UUID? = nil
        var schedule: ReviewSchedule? = nil
    }
    @Published private(set) var pendingPeriodReview: PendingPeriodReview?
    struct PendingChatContinuation: Equatable {
        let sessionID: UUID
        let assistantMessageID: UUID
        let days: Set<Date>
    }
    @Published private(set) var pendingChatContinuation: PendingChatContinuation?
    /// Tracks scheduled triggers that already attempted daily-review backfill so a failed day does not loop forever.
    private var attemptedScheduleBackfillTriggers: [UUID: Date] = [:]
    private let diagnosticLog: RecallDiagnosticLogStore
    private var reminderActionObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?

    init(previewState: RecallState? = nil, reminderCreationScheduler: (any ReminderCreationScheduling)? = nil, storageOverride: RecallStorage? = nil, preloadedStore: FileMemoryStore? = nil, dailyReviewResponder: (any LLMResponding)? = nil, topicReviewResponder: (any LLMResponding)? = nil, personaResponder: (any LLMResponding)? = nil, chatResponder: (any LLMResponding)? = nil) throws {
        self.isPreview = previewState != nil
        self.personaResponderOverride = personaResponder
        self.topicReviewResponderOverride = topicReviewResponder
        self.dailyReviewResponderOverride = dailyReviewResponder
        self.chatResponderOverride = chatResponder
        self.reminderCreationScheduler = reminderCreationScheduler ?? LocalNotificationScheduler()
        do {
            let storage: RecallStorage
            if let storageOverride { storage = storageOverride }
            else if previewState == nil { storage = try RecallStorage() }
            else { storage = try RecallStorage(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent("recall-layout-" + UUID().uuidString)) }
            if let previewState {
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(previewState).write(to: storage.stateURL)
            }
            self.storage = storage
            self.diagnosticLog = RecallDiagnosticLogStore(storage: storage)
            self.diagnosticEntries = diagnosticLog.entries
            let startupRead = Date.now
            self.store = try preloadedStore ?? FileMemoryStore(storage: storage, deferMaintenance: true, credentials: previewState == nil ? KeychainCredentialStore.shared : InMemoryCredentialStore())
            self.pipeline = CapturePipeline(store: store, storage: storage, contextReader: previewState == nil ? LiveCaptureContextReader() : nil)
            self.assistant = MemoryAssistant(store: store)
            if let previewState {
                state = previewState; isLoadingSavedState = false; isFinishingStartup = false
                chatSources.update(previewState)
                globalSearch.update(previewState, matters: matterFiles)
                rebuildMatterFiles()
                Task { self.chatSessions = await store.conversationSessions() }
                return
            }
            targetObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    if let target = CaptureTargetResolver.current(), target.bundleIdentifier != Bundle.main.bundleIdentifier { self?.lastExternalTarget = target }
                }
            }
            shortcutWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.shortcutConfigurationID = nil; self?.configureShortcuts() }
            }
            recordDiagnostic(.info, source: "App", message: "应用已启动")
            serviceProvider.model = self
            NSApp.servicesProvider = serviceProvider
            reminderActionObserver = NotificationCenter.default.addObserver(
                forName: .recallReminderAction,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let idText = notification.userInfo?["reminderID"] as? String,
                      let id = UUID(uuidString: idText),
                      let action = notification.userInfo?["action"] as? String else { return }
                Task { @MainActor [weak self] in self?.handleReminderNotificationAction(id: id, action: action) }
            }
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isLoadingSavedState else { return }
                    let now = Date.now
                    let hasExpiredDeleted = self.state.recentlyDeletedMemories.contains { $0.expiresAt <= now }
                    if !hasExpiredDeleted,
                       let last = self.lastActiveRefreshAt,
                       now.timeIntervalSince(last) < 20 {
                        return
                    }
                    self.lastActiveRefreshAt = now
                    await self.cleanupExpiredRecentlyDeleted()
                    await self.refresh()
                }
            }
            weeklyWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.wakeRefreshTask?.cancel()
                    // Allow Wi-Fi / VPN a brief settle window after macOS wake before firing scheduled reviews.
                    self.wakeRefreshTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(4))
                        guard let self, !Task.isCancelled else { return }
                        await self.refresh()
                    }
                }
            }
            Task {
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                let activeChat = await store.activeConversationState()
                applyRestoredChatScope(topicID: activeChat.topicID, recentDays: activeChat.recentDays)
                credentialMaintenanceWarning = await store.credentialMaintenanceWarning
                isLoadingSavedState = false
                configureShortcuts()
                resolveEvidenceURL()
                recordDiagnostic(.info, source: "Startup", message: "已载入保存的页面数据", metadata: [
                    "readMilliseconds": "\(max(0, Int(Date.now.timeIntervalSince(startupRead) * 1000)))",
                    "dailyReviewCount": "\(state.dailySummaries.count)", "captureCount": "\(state.captures.count)"])
                // Publish saved reports before recovery, cleanup, projection or indexing.
                await Task.yield()
                // Backup cleanup can read large legacy files; keep it off the first-frame path.
                // A failed Keychain migration requires the user's explicit retry, not repeated prompts.
                if credentialMaintenanceWarning == nil {
                    do { try await store.retryCredentialMaintenance() }
                    catch { recordError(error, source: "Credentials", message: "旧凭据备份清理未完成，可在设置中重试") }
                    credentialMaintenanceWarning = await store.credentialMaintenanceWarning
                }
                do { try await store.recoverCaptureUnderstandingJobs(); try await store.recoverSummaryFeedbackJobs() }
                catch { recordError(error, source: "Feedback", message: "恢复反馈任务失败，将稍后重试") }
                await cleanupExpiredRecentlyDeleted()
                isFinishingStartup = false
                await refresh()
                armMeetingBriefs()
                try? notificationScheduler.configureReminderActions()
            }
        } catch {
            throw error
        }
    }


    func refresh() async {
        guard !isLoadingSavedState else { return }
        do { try await store.syncDailyReviewReminders() }
        catch { recordError(error, source: "Reminders", message: "从每日回顾更新提醒失败，将重试") }
        do { try await store.maintainReminders() }
        catch { recordError(error, source: "Reminders", message: "整理提醒历史失败，将重试") }
        state = await store.snapshot()
        chatSessions = await store.conversationSessions()
        archiveBackupPending = await store.backupPending
        pendingFileCleanupCount = (state.pendingFileDeletions ?? []).count + (state.pendingRecoveryCleanup == true ? 1 : 0)
        guard !isFinishingStartup else { return }
        automaticTopicSummaryBudget = 3
        rebuildMatterFiles()
        if let topicID = chatScope.topicID, chatScope.topicEvidenceIDs == nil,
           let matched = matterFiles.first(where: { $0.id == topicID }) {
            chatScope = MemoryQueryScope(topicID: topicID, topicEvidenceIDs: Set(matched.evidenceIDs))
        }
        configureShortcuts()
        updateEnterKeyRecorder()
        await refreshReminderDeliveryStates(repair: true)
        drainPendingReminderActions()
        armDailySummaryTimer()
        armRecentlyDeletedTimer()
        generateMissedDailySummaryIfNeeded()
        armWeeklySchedules()
        runDueWeeklySchedule()
        startSummaryFeedbackWorker()
        startCaptureUnderstandingWorker()
        runCognitionIfNeeded()
        if memoryMaintenanceTimer == nil {
            memoryMaintenanceTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
        }
        startMemoryMaintenance()
    }

    private func startMemoryMaintenance() {
        guard memoryMaintenanceTask == nil, !isThinking, !isGeneratingDailySummary, !isGeneratingWeeklyReview,
              topicReviewTask == nil, Date.now >= memoryMaintenanceAfter else { return }
        memoryMaintenanceTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.memoryMaintenanceTask = nil }
            await self.maintainMemory()
            guard !Task.isCancelled else { return }
            self.rebuildMatterFiles()
        }
    }

    func maintainMemory(force: Bool = false) async {
        guard !isOrganizingMemory, force || Date.now >= memoryMaintenanceAfter else { return }
        isOrganizingMemory = true
        defer { isOrganizingMemory = false }
        memoryMaintenanceAfter = Date.now.addingTimeInterval(5 * 60)
        do {
            let before = await store.snapshot()
            guard try await store.organizeMemoryInBackground(force: force, pruningExpired: true) else { return }
            try Task.checkCancellation()
            let paths = (await store.snapshot()).memoryKnowledge.pendingScreenshotDeletions
            _ = try await store.queueOrphanScreenshots()
            _ = try await store.retryPendingFileCleanup()
            var cleaned: [String] = []
            var failed = false
            for path in paths {
                do { try storage.deleteScreenshot(relativePath: path); cleaned.append(path) }
                catch { failed = true; recordError(error, source: "Memory", message: "到期截图清理失败，将重试") }
            }
            if !cleaned.isEmpty { try await store.finishScreenshotCleanup(paths: cleaned) }
            let after = await store.snapshot()
            state = after
            if await store.memoryIndexNeedsRebuild() {
                recordDiagnostic(.warning, source: "Memory", message: "本地索引暂不可用，已回退内存检索，将重建索引")
                memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
            }
            let remaining = Set(after.reminders.map(\.id))
            for reminder in before.reminders where !remaining.contains(reminder.id) { notificationScheduler.cancel(reminder) }
            if failed { memoryMaintenanceAfter = Date.now.addingTimeInterval(60) }
            if force {
                memoryMaintenanceMessage = await Task.detached(priority: .utility) {
                    MemoryOrganizationSummary(state: after).message
                }.value
            }
        } catch let error where ModelCallCancellation.isCancellation(error) {
            // Foreground reviews preempt optional local organization; the next idle cycle resumes it.
            memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
        } catch {
            memoryMaintenanceAfter = Date.now.addingTimeInterval(60)
            recordError(error, source: "Memory", message: "记忆整理或到期清理失败，将重试")
            memoryMaintenanceMessage = "暂未完成整理，稍后会自动重试。"
        }
    }

    func organizeMemoryNow() {
        guard !isBuildingMatters, !isOrganizingMemory else { return }
        organizeExistingMatters()
    }

    func updateMemorySettings(_ settings: MemoryKnowledgeSettings) {
        if topicReviewIsAutomatic && (settings.automaticTopicSummaries != true || !settings.automaticOrganization) { cancelTopicReview() }
        if settings.automaticTopicSummaries == true && state.memoryKnowledgeSettings.automaticTopicSummaries != true { automaticTopicSummaryBudget = 3; topicSummaryAttempts.removeAll() }
        Task {
            do { try await store.updateMemoryKnowledgeSettings(settings); state = await store.snapshot(); scheduleAutomaticTopicReviews() }
            catch { recordError(error, source: "Memory", message: "保存记忆设置失败") }
        }
    }

    func updateResponsePreferences(_ preferences: ResponseStylePreferences) {
        var settings = state.memoryKnowledgeSettings
        settings.effectiveResponsePreferences = preferences
        updateMemorySettings(settings)
    }

    @Published var lastPersonalMemorySaveResult: PersonalMemorySaveResult?
    @Published var lastPersonalMemoryValidationMessage: String?

    func saveMemoryAgreement(
        content: String,
        scope: MemoryScope,
        scopeID: String? = nil,
        validUntil: Date? = nil,
        replacing: MemoryClaim? = nil,
        absorbPureStylePreferences: Bool = false,
        responder overrideResponder: (any LLMResponding)? = nil
    ) async -> Bool {
        lastPersonalMemorySaveResult = nil
        lastPersonalMemoryValidationMessage = nil
        do {
            let activeResponder = overrideResponder ?? (isPreview ? nil : dailySummaryResponder())
            let outcome = try await store.saveRefinedPersonalMemory(
                content: content,
                scope: scope,
                scopeID: scopeID,
                validUntil: validUntil,
                replacing: replacing,
                absorbPureStylePreferences: absorbPureStylePreferences,
                responder: activeResponder
            )
            state = await store.snapshot()
            rebuildMatterFiles()
            lastPersonalMemorySaveResult = outcome
            switch outcome {
            case .absorbedIntoStylePreferences(let badges):
                let joined = badges.joined(separator: " · ")
                noticeMessage = RecallLocalization.both(
                    joined.isEmpty ? "已同步到上方「回答与整理偏好」。" : "已同步开启上方偏好：\(joined)",
                    joined.isEmpty ? "Synced to Response Preferences above." : "Enabled in Response Preferences: \(joined)"
                )
            case .saved:
                noticeMessage = state.memoryKnowledgeSettings.referencesEnabled
                    ? RecallLocalization.both("已记住，后续相关回答与回顾会参考。", "Remembered for relevant future answers and reviews.")
                    : RecallLocalization.both("已记住，目前已暂停参考，可在设置中恢复。", "Remembered. Personal context is paused; resume it in Settings.")
            }
            return true
        } catch let validationError as PersonalMemoryValidationError {
            lastPersonalMemoryValidationMessage = validationError.message
            return false
        } catch {
            recordError(error, source: "Memory", message: "保存记忆约定失败")
            return false
        }
    }

    func undoPersonalMemorySave(sourceID: UUID) async -> Bool {
        do {
            try await store.undoRemembering(sourceID: sourceID)
            state = await store.snapshot()
            rebuildMatterFiles()
            lastPersonalMemorySaveResult = nil
            noticeMessage = RecallLocalization.both("已撤回刚刚保存的内容。", "Undid the saved memory.")
            return true
        } catch {
            recordError(error, source: "Memory", message: "撤回记忆失败")
            return false
        }
    }

    func revertPersonalMemoryToOriginal(
        claimID: UUID,
        originalContent: String,
        scope: MemoryScope,
        scopeID: String?,
        validUntil: Date?
    ) async -> Bool {
        do {
            _ = try await store.correctMemory(
                id: claimID,
                content: originalContent,
                scope: scope,
                scopeID: scopeID,
                validUntil: validUntil
            )
            state = await store.snapshot()
            rebuildMatterFiles()
            noticeMessage = RecallLocalization.both("已恢复为你的原始表述。", "Restored your original wording.")
            return true
        } catch {
            recordError(error, source: "Memory", message: "恢复原始表述失败")
            return false
        }
    }

    func retireMemory(_ claim: MemoryClaim) {
        Task {
            do { try await store.retireMemory(id: claim.id); state = await store.snapshot(); noticeMessage = RecallLocalization.both("已不再参考这条记忆。", "This memory is no longer used.") }
            catch { noticeMessage = RecallLocalization.both("未能停止参考，请重试。", "Could not stop using this memory. Please retry."); recordError(error, source: "Memory", message: "停用记忆失败") }
        }
    }

    func saveMemoryAliases(entity: MemoryEntity, text: String) async -> Bool {
        do {
            try await store.updateMemoryAliases(entityID: entity.id, aliases: text.components(separatedBy: CharacterSet(charactersIn: "，,\n")))
            await refresh(); return true
        } catch { recordError(error, source: "Memory", message: "保存主题别名失败"); return false }
    }

    /// 到期时间触发清理；睡眠或应用不在前台时错过的触发在重新激活时补跑。
    private func armRecentlyDeletedTimer() {
        recentlyDeletedTimer?.invalidate()
        recentlyDeletedTimer = nil
        let expiry = state.recentlyDeletedMemories.map(\.expiresAt).min()
        let pending = !(state.pendingFileDeletions ?? []).isEmpty || state.pendingRecoveryCleanup == true || archiveBackupPending
        let deadline = pending ? min(expiry ?? Date.now, Date.now) : expiry
        guard let expiry = deadline else { return }
        let now = Date.now
        let nextAttempt = expiry <= now ? max(now, recentlyDeletedRetryAfter ?? now) : expiry
        recentlyDeletedTimer = Timer.scheduledTimer(withTimeInterval: max(1, nextAttempt.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.cleanupExpiredRecentlyDeleted() }
        }
    }

    private func cleanupExpiredRecentlyDeleted() async {
        guard !isPurgingRecentlyDeleted else { return }
        isPurgingRecentlyDeleted = true
        defer {
            isPurgingRecentlyDeleted = false
            armRecentlyDeletedTimer()
        }
        do {
            _ = try await store.queueOrphanScreenshots()
            if await store.backupPending { try await store.retryArchiveBackup() }
            let count = try await store.purgeExpiredRecentlyDeleted()
            let cleanup = try await store.retryPendingFileCleanup()
            pendingFileCleanupCount = cleanup.pendingCount
            if cleanup.pendingCount > 0 {
                recentlyDeletedRetryAfter = Date.now.addingTimeInterval(60)
                recordDiagnostic(.warning, source: "MemoryGovernance", message: "文件清理未完成，将自动重试", metadata: ["pendingCount": String(cleanup.pendingCount)])
            }
            archiveBackupPending = await store.backupPending
            state = await store.snapshot()
            if cleanup.pendingCount == 0 && !archiveBackupPending { recentlyDeletedRetryAfter = nil }
            else if archiveBackupPending { recentlyDeletedRetryAfter = Date.now.addingTimeInterval(60) }
            if count > 0 {
                state = await store.snapshot()
                if let undo = deletionUndoNotice, undo.expiresAt <= .now { deletionUndoNotice = nil }
                recordDiagnostic(.info, source: "MemoryGovernance", message: "到期内容已永久清理", metadata: ["count": String(count)])
            }
        } catch {
            recentlyDeletedRetryAfter = Date.now.addingTimeInterval(15 * 60)
            recordError(error, source: "MemoryGovernance", message: "到期内容清理失败，将自动重试")
        }
    }

    func weeklyQueuePosition(for versionKey: String) -> Int? {
        queuedWeeklyReviews.firstIndex(where: { $0.versionKey == versionKey }).map { $0 + 1 }
    }

    func cancelQueuedWeeklyReview(versionKey: String) {
        queuedWeeklyReviews.removeAll { $0.versionKey == versionKey }
    }

    func clearQueuedWeeklyReviews() {
        queuedWeeklyReviews.removeAll()
    }

    func generateWeeklyReview(period: ReviewPeriod, template: ReviewTemplate, scope: ReviewScope,
                              replacing: UUID? = nil, schedule: ReviewSchedule? = nil, isRetry: Bool = false) {
        let versionKey = WeeklyReport.versionKey(period: period, template: template, scope: scope)
        if isGeneratingWeeklyReview || isGeneratingDailySummary || generatingTopicID != nil {
            guard schedule == nil else {
                weeklyReviewMessage = "另一份回顾正在生成，完成后可以继续。"
                return
            }
            if runningWeeklyVersionKey == versionKey || queuedWeeklyReviews.contains(where: { $0.versionKey == versionKey }) {
                return
            }
            queuedWeeklyReviews.append(QueuedWeeklyReview(
                versionKey: versionKey,
                period: period,
                template: template,
                scope: scope,
                replacing: replacing,
                isRetry: isRetry
            ))
            return
        }
        queuedWeeklyReviews.removeAll { $0.versionKey == versionKey }
        isGeneratingWeeklyReview = true
        runningWeeklyVersionKey = versionKey
        memoryMaintenanceTask?.cancel()
        weeklyReviewMessage = nil
        // Retrying reuses this session's verified synthesis (memory only) and redoes just the failed part.
        let taskID = beginTask("周期回顾", target: period.label, phase: "准备记录", weeklyVersionKey: versionKey, retry: { [weak self] in
            self?.generateWeeklyReview(period: period, template: template, scope: scope, replacing: replacing, isRetry: true)
        })
        let scheduledTrigger = schedule?.effectiveTrigger(at: .now)
        weeklyReviewStatusID = taskID
        weeklyReviewMetrics = nil
        weeklyReviewTask = Task {
            defer {
                isGeneratingWeeklyReview = false
                runningWeeklyVersionKey = nil
                weeklyReviewTask = nil
                weeklyReviewStatusID = nil
                weeklyReviewMetrics = nil
                processNextDailySummary()
            }
            let runStarted = Date.now
            do {
                let modelStore = store
                let preparationStarted = Date.now
                let configuration = state.llmConfiguration
                let responder: any LLMResponding
                if let injected = dailyReviewResponderOverride { responder = injected }
                else {
                    guard state.privacy.cloudUseEnabled, state.llmConfiguration.provider != .localOnly else { throw ModelReviewError.unavailable }
                    updateReviewTask(taskID, progress: ReviewGenerationProgress(.preparing, detail: "正在读取模型连接。"))
                    responder = try await LocalOperation.run(stage: "读取模型连接") {
                        try ModelResponderFactory.make(configuration: configuration, credentials: KeychainCredentialStore(interactionAllowed: false))
                    }
                }
                updateReviewTask(taskID, progress: ReviewGenerationProgress(.preparing, detail: "正在读取所选日期的已保存回顾。"))
                let dailyState = try await LocalOperation.run(stage: "读取每日回顾") { await modelStore.snapshot() }
                guard dailyReviewResponderOverride != nil || dailyState.llmConfiguration == configuration else { throw ModelReviewError.changed }
                let preparationWaitMs = Int(Date.now.timeIntervalSince(preparationStarted) * 1000)
                try Task.checkCancellation()
                let topicKeys: Set<String>? = scope.useSelectedTopics
                    ? Set(matterFiles.filter { scope.topicIDs.contains(WeeklyReviewEngine.topicID(for: $0)) }.map { DailyKnowledgeEngine.topicKey($0.title) })
                    : nil
                let snapshot = dailyState
                let generated = try await PeriodReviewFromDaily().generate(in: snapshot, period: period, template: template, scope: scope, topicKeys: topicKeys,
                    reuseVerifiedDraft: isRetry || schedule == nil,
                    sourceCheck: { try await modelStore.validateDailyDerivedReviewMeasured(snapshot) },
                    onProgress: { progress in await self.updateReviewTask(taskID, progress: progress) },
                    onMetrics: { metrics in await self.updateWeeklyReviewMetrics(metrics, taskID: taskID) }, responder: responder)
                let result = generated.draft
                try Task.checkCancellation()
                guard !result.items.isEmpty else { throw WeeklyReviewError.noEvidence }
                var report = result.weeklyReport(period: period, template: template, scope: scope, in: snapshot)
                // A body with nothing in it is not a review. Keep the previous version and explain why.
                guard !report.hasNoBody else {
                    throw WeeklyReviewError.noReadableContent(template: template.name, relatedCount: report.supplementaryRows.count)
                }
                report.scheduledFor = scheduledTrigger
                let current = try await LocalOperation.run(stage: "确认回顾来源") { await modelStore.snapshot() }
                guard current.privacy.cloudUseEnabled == snapshot.privacy.cloudUseEnabled,
                      current.privacy.excludedBundleIdentifiers == snapshot.privacy.excludedBundleIdentifiers,
                      SummaryFeedbackLearning.revision(in: current) == SummaryFeedbackLearning.revision(in: snapshot) else { throw WeeklyReviewError.changedSources }
                updateReviewTask(taskID, progress: ReviewGenerationProgress(.saving, detail: "核对完成，正在保存回顾。"))
                let saveStarted = Date.now
                let outcome = try await store.commitWeeklyReportMeasured(report, replacing: replacing, schedule: schedule, categories: snapshot.reviewCategories)
                let saved = outcome.report
                let publishing = Date.now
                state = await store.snapshot()
                let publishMs = Int(Date.now.timeIntervalSince(publishing) * 1000)
                var metrics = generated.metrics
                metrics.sourceWaitMilliseconds += preparationWaitMs
                metrics.saveMilliseconds = Int(Date.now.timeIntervalSince(saveStarted) * 1000)
                let saveQueueMs = max(0, metrics.saveMilliseconds - outcome.metrics.totalMilliseconds - publishMs)
                metrics.totalMilliseconds = Int(Date.now.timeIntervalSince(runStarted) * 1000)
                var metadata = metrics.diagnosticMetadata
                metadata.merge(outcome.metrics.diagnosticMetadata) { _, new in new }
                metadata["saveQueueMs"] = String(saveQueueMs)
                metadata["saveWaitAndPublishMs"] = String(saveQueueMs + publishMs)
                metadata["publishMs"] = String(publishMs)
                metadata["generation"] = "period-from-daily-v4"
                metadata["sourceNotes"] = String(result.items.filter { $0.kind == "reference" }.count)
                recordDiagnostic(.info, source: "WeeklyReview", message: "周期回顾处理统计", metadata: metadata)
                let openVersionKey = weeklyReportToOpen.flatMap { id in state.weeklyReports.first(where: { $0.id == id })?.versionKey }
                if schedule == nil, (queuedWeeklyReviews.isEmpty || openVersionKey == nil || openVersionKey == saved.versionKey) {
                    weeklyReportToOpen = saved.id
                }
                let unverified = result.coverage.unverifiedItemCount ?? 0
                let uncertain = result.coverage.isPartial
                finishTask(taskID, state: uncertain ? .partial : .succeeded,
                    message: unverified > 0
                        ? RecallLocalization.both("回顾已保存；\(unverified) 条事项未通过核对，暂未写入", "Review saved; \(unverified) items failed checks and were left out")
                        : uncertain ? "回顾已保存，部分原文暂无法确认" : "回顾已保存", destination: .review(saved.id),
                    detail: RecallLocalization.both(
                        "共 \(metrics.sourceCount) 天 · \(metrics.documentCount) 项 · 模型请求 \(metrics.modelCalls) 次 · 模型等待 \(max(1, metrics.modelMilliseconds / 1000)) 秒 · 本地读取 \(metrics.readMilliseconds) 毫秒 · 核对 \(metrics.checkMilliseconds) 毫秒 · 本地等待 \(metrics.sourceWaitMilliseconds) 毫秒 · 保存共 \(metrics.saveMilliseconds) 毫秒（排队 \(saveQueueMs) · 来源校验 \(outcome.metrics.sourceCheckMilliseconds) · 编码 \(outcome.metrics.encodeMilliseconds) · 写入 \(outcome.metrics.writeMilliseconds) · 界面刷新 \(publishMs)）",
                        "\(metrics.sourceCount) days · \(metrics.documentCount) items · \(metrics.modelCalls) model requests · Model \(max(1, metrics.modelMilliseconds / 1000))s · Read \(metrics.readMilliseconds)ms · Check \(metrics.checkMilliseconds)ms · Local wait \(metrics.sourceWaitMilliseconds)ms · Save total \(metrics.saveMilliseconds)ms (queue \(saveQueueMs) · sources \(outcome.metrics.sourceCheckMilliseconds) · encode \(outcome.metrics.encodeMilliseconds) · write \(outcome.metrics.writeMilliseconds) · UI \(publishMs))"))
                weeklyReviewMessage = nil
                if !Task.isCancelled, let schedule, schedule.notifyWhenReady, !saved.refinementPending, !saved.digestRows.isEmpty {
                    let notice = AttentionNotice(kind: .periodReview, title: RecallLocalization.both("周期回顾已整理好", "Period review ready"),
                                                 body: saved.period.label, weeklyReportID: saved.id)
                    if await admitAttention(notice) {
                        do { try await notificationScheduler.deliverWeeklyReview(saved) }
                        catch { recordError(error, source: "WeeklyReview", message: "一周回顾已保存，通知投递失败") }
                    }
                }
            } catch let error where ModelCallCancellation.isCancellation(error) {
                finishTask(taskID, state: .cancelled, message: "已取消，已有回顾保持不变")
                weeklyReviewMessage = nil
                if let schedule {
                    do { try await store.deferReviewSchedule(schedule, noEvidence: true); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "记录本期取消状态失败") }
                }
            } catch {
                // The headline already says the saved review is unaffected; details only add what happened.
                let elapsed = max(1, Int(Date.now.timeIntervalSince(runStarted)))
                let metrics = weeklyReviewMetrics ?? DailyReviewMetrics()
                let trace = (error as? ReviewPreparationFailure)?.detail
                let format = (error as? PeriodReviewOutputFailure)?.detail
                let timing = RecallLocalization.both(
                    "共用时 \(elapsed) 秒 · 模型请求 \(metrics.modelCalls) 次 · 模型等待 \(Self.seconds(metrics.modelMilliseconds)) 秒 · 本地读取与核对 \(Self.seconds(metrics.readMilliseconds + metrics.checkMilliseconds + metrics.sourceWaitMilliseconds)) 秒",
                    "Elapsed \(elapsed)s · \(metrics.modelCalls) model requests · Model \(Self.seconds(metrics.modelMilliseconds))s · Local read and checks \(Self.seconds(metrics.readMilliseconds + metrics.checkMilliseconds + metrics.sourceWaitMilliseconds))s")
                let hint = (metrics.cacheHits == 0 && metrics.modelCalls > 0 && error is ModelReviewError)
                    ? RecallLocalization.both("重试会复用本次已核对的内容，只重做未通过的部分。", "Retrying reuses what was verified this time and redoes only the failed part.") : nil
                finishTask(taskID, state: .failed, message: error.localizedDescription,
                    detail: [trace, format, timing, hint].compactMap { $0 }.joined(separator: "\n"))
                var metadata = metrics.diagnosticMetadata
                metadata["generation"] = "period-from-daily-v4"
                metadata["elapsedMs"] = String(Int(Date.now.timeIntervalSince(runStarted) * 1000))
                metadata["failureCode"] = ReviewProcessingDiagnostics.code(for: error)
                if let failure = error as? PeriodReviewOutputFailure { metadata["formatField"] = failure.field }
                recordDiagnostic(.warning, source: "WeeklyReview", message: "周期回顾未完成", metadata: metadata)
                weeklyReviewMessage = nil
                recordError(error, source: "WeeklyReview", message: "一周回顾生成失败")
                if let schedule {
                    let skip: Bool
                    switch error as? WeeklyReviewError {
                    case .noEvidence, .noWorkScope, .invalidPeriod, .noReadableContent: skip = true
                    default: skip = false
                    }
                    do { try await store.deferReviewSchedule(schedule, noEvidence: skip); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "保存回顾重试状态失败") }
                }
            }
        }
    }

    /// Durations shown to people use seconds with one decimal; milliseconds stay in diagnostics.
    nonisolated static func seconds(_ milliseconds: Int) -> String {
        milliseconds < 100 ? "<0.1" : String(format: "%.1f", Double(milliseconds) / 1000)
    }

    private func updateWeeklyReviewMetrics(_ metrics: DailyReviewMetrics, taskID: UUID) {
        guard weeklyReviewStatusID == taskID else { return }
        weeklyReviewMetrics = metrics
    }

    func weeklyMarkdownForExport(_ id: UUID) async -> String? {
        let snapshot = await store.snapshot()
        guard let report = snapshot.weeklyReports.first(where: { $0.id == id && $0.isReadable }),
              WeeklyReviewEngine.sourcesUnchanged(report, in: snapshot) else { return nil }
        let gaps = PeriodReviewFromDaily.gaps(in: snapshot, period: report.period)
        return gaps.headline + "\n\n" + report.markdown(in: snapshot)
    }

    func logWeeklyExportFailure(_ error: Error) { recordError(error, source: "WeeklyReview", message: "导出一周回顾失败") }

    func cancelWeeklyReview() {
        guard let id = weeklyReviewStatusID, requestTaskCancellation(id) else { return }
        weeklyReviewTask?.cancel()
    }

    func saveReviewTemplate(_ template: ReviewTemplate) async -> Bool {
        do { try await store.saveReviewTemplate(template); state = await store.snapshot(); return true }
        catch { recordError(error, source: "WeeklyReview", message: "保存回顾模板失败"); return false }
    }

    func deleteReviewTemplate(_ id: String) async {
        do { try await store.deleteReviewTemplate(id: id); state = await store.snapshot() }
        catch { recordError(error, source: "WeeklyReview", message: "删除回顾模板失败") }
    }

    func setReviewCategory(topicID: String, category: ReviewCategory) async {
        do { try await store.saveReviewCategory(topicID: topicID, category: category); await refresh() }
        catch { recordError(error, source: "WeeklyReview", message: "保存主题分类失败") }
    }

    func saveReviewSchedule(_ value: ReviewSchedule) async -> Bool {
        guard savingReviewScheduleIDs.insert(value.id).inserted else { return false }
        defer { savingReviewScheduleIDs.remove(value.id) }
        var schedule = value
        var notificationMessage: String?
        if schedule.notifyWhenReady {
            do {
                let granted = try await notificationScheduler.requestAuthorization()
                if !granted {
                    schedule.notifyWhenReady = false
                    notificationMessage = "自动生成会照常执行；系统通知未授权。"
                }
            } catch {
                schedule.notifyWhenReady = false
                notificationMessage = RecallLocalization.both("计划会照常执行；系统通知暂不可用。", "The schedule will run, but system notifications are unavailable.")
                recordError(error, source: "WeeklyReview", message: "回顾通知授权失败")
            }
        }
        do {
            try await store.saveReviewSchedule(schedule)
            state.reviewSchedules = await store.currentReviewSchedules()
            // Saving a future plan does not require reminder scans, topic rebuilding,
            // capture understanding, missed reviews or other refresh-time maintenance.
            if !isPreview { armWeeklySchedules() }
            weeklyReviewMessage = notificationMessage ?? RecallLocalization.both("计划已保存。", "Schedule saved.")
            return true
        } catch {
            weeklyReviewMessage = RecallLocalization.both("计划未能保存，原有计划保持不变，请重试。", "Unable to save the schedule. The previous schedule is unchanged; please retry.")
            recordError(error, source: "WeeklyReview", message: "保存回顾计划失败")
            return false
        }
    }

    func deleteReviewSchedule(_ id: UUID) async {
        do { try await store.deleteReviewSchedule(id: id); state.reviewSchedules = await store.currentReviewSchedules() }
        catch { recordError(error, source: "WeeklyReview", message: "删除回顾计划失败") }
    }

    func editWeeklyReport(_ id: UUID, markdown: String?) async -> Bool {
        do { try await store.editWeeklyReport(id: id, markdown: markdown); state = await store.snapshot(); return true }
        catch { recordError(error, source: "WeeklyReview", message: "保存回顾修改失败"); return false }
    }

    @discardableResult
    func deleteWeeklyReport(_ id: UUID) async -> Bool {
        guard state.weeklyReports.contains(where: { $0.id == id }), deletingWeeklyReportIDs.insert(id).inserted else { return false }
        defer { deletingWeeklyReportIDs.remove(id) }
        do {
            let deleted = try await store.deleteWeeklyReport(id: id)
            state = await store.snapshot()
            archiveBackupPending = await store.backupPending
            if let deleted { deletionUndoNotice = deleted }
            if weeklyReportToOpen == id { weeklyReportToOpen = nil }
            if destination == .review(id) { destination = nil }
            weeklyReviewMessage = RecallLocalization.both("回顾已删除，可在最近删除中恢复。", "Review deleted. It can be restored from Recently Deleted.")
            noticeMessage = weeklyReviewMessage
            // Deletion only needs the saved report list. A full refresh also launches
            // scheduled reviews and unrelated maintenance, obscuring this local action.
            return true
        } catch {
            weeklyReviewMessage = RecallLocalization.both("未能删除回顾，请重试。", "Unable to delete this review. Please retry.")
            noticeMessage = weeklyReviewMessage
            recordError(error, source: "WeeklyReview", message: "删除一周回顾失败")
            return false
        }
    }

    private func armWeeklySchedules() {
        guard weeklyScheduleTimer == nil else { return }
        weeklyScheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.runDueWeeklySchedule() }
        }
    }

    private func runDueWeeklySchedule() {
        guard !isGeneratingWeeklyReview, !isGeneratingDailySummary, pendingPeriodReview == nil,
              let work = WeeklyReviewWork.next(in: state, at: .now, modelAvailable: dailyReviewResponderOverride != nil || dailySummaryResponder() != nil) else { return }
        switch work {
        case .generate(let schedule, let trigger):
            // Coalesce missed runs using the scheduled cutoff, never app reopen time.
            let report = schedule.lastReportID.flatMap { id in state.weeklyReports.first { $0.id == id && $0.scheduledFor == trigger } }
            if report?.editedMarkdown != nil {
                Task {
                    do { try await store.deferReviewSchedule(schedule, noEvidence: true); state = await store.snapshot() }
                    catch { recordError(error, source: "WeeklyReview", message: "更新已编辑回顾的计划状态失败") }
                }
                return
            }
            let period = schedule.period(at: trigger)
            let gaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: max(trigger, .now))
            let canRunCloudBackfill = schedule.useModel && state.privacy.cloudUseEnabled
                && (dailyReviewResponderOverride != nil || dailySummaryResponder() != nil)
                && !isDailyReviewBackfillPaused
            if !gaps.allMissingDays.isEmpty, canRunCloudBackfill, attemptedScheduleBackfillTriggers[schedule.id] != trigger {
                attemptedScheduleBackfillTriggers[schedule.id] = trigger
                backfillThenGenerateWeeklyReview(
                    days: gaps.allMissingDays,
                    period: period,
                    template: schedule.template,
                    scope: schedule.scope,
                    replacing: report?.id,
                    schedule: schedule,
                    announcesNotice: false
                )
                return
            }
            // Weekly reviews are built from daily reviews; wait for them rather than failing and backing off.
            if gaps.reviewedDayCount == 0, gaps.hasActionableGaps {
                weeklyReviewMessage = "到点了，但这段时间的每日回顾还没生成；生成后会自动补做这份周期回顾。"
                return
            }
            generateWeeklyReview(period: period, template: schedule.template, scope: schedule.scope,
                replacing: report?.id, schedule: schedule)
        case .refine(let report, let schedule):
            Task {
                do { try await store.stopLegacyReviewRefinement(report, schedule: schedule); state = await store.snapshot() }
                catch { recordError(error, source: "WeeklyReview", message: "更新旧回顾状态失败") }
            }
        }
    }

    func organizeExistingMatters() {
        guard !isBuildingMatters, !isOrganizingMemory else { return }
        matterBuildMessage = nil
        rebuildMatterFiles(announce: true, reorganize: true)
    }

    func saveManualMatter(_ note: ManualMatterNote) async -> Bool {
        do {
            let savedRecord = try await store.addManualMatter(note)
            state = await store.snapshot()
            rebuildMatterFiles()
            if let echo = CognitionDetectors.instantEcho(for: savedRecord, in: state) {
                activeCognitionEcho = echo
            } else {
                noticeMessage = RecallLocalization.both("记录已保存，同名主题的相关内容会串联在一起。", "Progress saved and linked to matching topics.")
            }
            return true
        } catch {
            recordError(error, source: "Memory", message: "手动记录事情失败")
            return false
        }
    }

    func clearMatterBuildMessage() {
        matterBuildMessage = nil
    }

    func rebuildMatterFiles(announce: Bool = false, reorganize: Bool = false) {
        matterBuildTask?.cancel()
        isBuildingMatters = true
        let taskID = announce ? beginTask("整理记忆", target: "已保存记录", phase: "整理主题与来源") : nil
        matterBuildTask = Task {
            do {
                if reorganize {
                    // Rebuild the persisted fact ledger, not merely its unchanged UI projection.
                    _ = try await store.organizeMemoryInBackground(force: true)
                    try Task.checkCancellation()
                    state = await store.snapshot()
                }
                let snapshot = state
                let cache = memoryWorkspaceCache
                let job = Task.detached(priority: .utility) {
                    try await cache.prepare(in: snapshot)
                }
                let prepared = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                try Task.checkCancellation()
                // A completion can commit while this older snapshot is on the worker.
                // Publish the latest user status, even when the archive build finishes later.
                let result = prepared.applyingTopicCompletions(in: state)
                if memoryWorkspace?.revision != result.revision {
                    matterFiles = result.matters
                    memoryWorkspace = result
                }
                isBuildingMatters = false
                scheduleAutomaticTopicReviews()
                if let taskID { finishTask(taskID, state: .succeeded, message: "记忆已更新") }
                if announce {
                    if snapshot.captures.isEmpty {
                        matterBuildMessage = "还没有保存的记录。补充一条记录，从这里开始。"
                    } else {
                        matterBuildMessage = result.summary.message
                    }
                }
            } catch is CancellationError { if let taskID { finishTask(taskID, state: .cancelled, message: "已取消整理") } }
            catch {
                guard !Task.isCancelled else { return }
                isBuildingMatters = false
                if let taskID { finishTask(taskID, state: .failed, message: "整理未完成，可重试") }
                matterBuildMessage = "这次未能完成重新整理，原始记录仍然保留，请稍后重试。"
                recordError(error, source: "Memory", message: "从原始记录重新整理主题失败")
            }
        }
    }

    func todayOverviewSnapshot(now: Date = .now) -> TodayOverviewSnapshot {
        let key = TodayOverviewCacheKey(
            inputsRevision: todayInputsRevision,
            minuteBucket: Int(now.timeIntervalSince1970 / 60),
            language: UserDefaults.standard.string(forKey: RecallLocalization.languageKey) ?? "system"
        )
        if let cached = cachedTodayOverview, cached.key == key {
            return cached.snapshot
        }
        let overviewData = LocalBriefing.todayOverviewData(in: state, matters: matterFiles, now: now)
        let proposed = ReminderListLocation.proposed(state.reminders)
        let latestSummary = state.dailySummaries.max(by: { $0.day < $1.day })
        let snapshot = TodayOverviewSnapshot(
            overviewData: overviewData,
            proposedReminders: proposed,
            latestSummary: latestSummary
        )
        cachedTodayOverview = (key, snapshot)
        return snapshot
    }

    func topicCardSummary(for file: MatterFile) -> TopicReading.TopicCardSummary {
        if let cached = cachedTopicCardSummaries[file.id] {
            return cached
        }
        let reviewsByID: [String: TopicModelReview]
        if let existing = cachedTopicReviewsByID {
            reviewsByID = existing
        } else {
            let built = Dictionary(state.topicReviews.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cachedTopicReviewsByID = built
            reviewsByID = built
        }
        let summary = TopicReading.cardSummary(for: file, review: reviewsByID[file.id])
        cachedTopicCardSummaries[file.id] = summary
        return summary
    }

    func captureRecord(id: UUID) -> CaptureRecord? {
        if let hit = memoryWorkspace?.sources[id] {
            return hit
        }
        if let lookup = cachedCapturesByID {
            return lookup[id]
        }
        let built = Dictionary(state.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cachedCapturesByID = built
        return built[id]
    }

    func matterFileLookupTable() -> [String: MatterFile] {
        if let existing = cachedMatterLookup {
            return existing
        }
        var table: [String: MatterFile] = [:]
        table.reserveCapacity(matterFiles.count * 3)
        for file in matterFiles {
            table[file.id] = table[file.id] ?? file
            let canonical = state.canonicalTopicID(file.id)
            table[canonical] = table[canonical] ?? file
            let titleKey = "title:" + DailyKnowledgeEngine.topicKey(file.title)
            table[titleKey] = table[titleKey] ?? file
        }
        cachedMatterLookup = table
        return table
    }

    var experienceHint: ExperienceHint? {
        guard state.experienceHintsEnabled else { return nil }
        let key = ExperienceHintCacheKey(
            mattersRevision: mattersRevision,
            enabled: state.experienceHintsEnabled,
            dismissed: state.dismissedExperienceIDs,
            dismissing: dismissingExperienceIDs
        )
        if let cached = cachedExperienceHint, cached.key == key {
            return cached.hint
        }
        var resolved: ExperienceHint?
        let dismissedAll = state.dismissedExperienceIDs + Array(dismissingExperienceIDs)
        for file in matterFiles.filter({ $0.latest.status.isOpenMatter && !$0.needsStatusUpdate() }).prefix(3) {
            if let hint = MatterMemoryEngine().experiences(for: file, in: matterFiles)
                .first(where: { !$0.isDismissed(using: dismissedAll) }) {
                resolved = hint
                break
            }
        }
        cachedExperienceHint = (key, resolved)
        return resolved
    }

    /// 新建项目并可同时把单个或多个主题移入。
    func createProject(named name: String, moving file: MatterFile?) async {
        await createProject(named: name, moving: file.map { [$0] } ?? [])
    }

    func createProject(named name: String, moving files: [MatterFile]) async {
        do {
            guard let project = try await store.createProject(title: name) else { return }
            let projectID = "topic:" + project.id.uuidString
            for file in files {
                try await store.setTopicParent(topicID: file.id, parentID: projectID)
            }
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            noticeMessage = files.isEmpty
                ? RecallLocalization.both("已创建项目“\(project.title)”。", "Created project “\(project.title)”.")
                : RecallLocalization.both("已归入项目“\(project.title)”。", "Moved to project “\(project.title)”.")
        } catch { recordError(error, source: "Memory", message: "新建项目失败") }
    }

    func assignProject(_ projectID: String?, to file: MatterFile) async {
        await assignProject(projectID, to: [file])
    }

    func assignProject(_ projectID: String?, to files: [MatterFile]) async {
        guard !files.isEmpty else { return }
        do {
            for file in files {
                try await store.setTopicParent(topicID: file.id, parentID: projectID)
            }
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            noticeMessage = projectID == nil
                ? RecallLocalization.both("已从项目中移出。", "Removed from project.")
                : RecallLocalization.both("已更新所属项目。", "Updated project.")
        } catch { recordError(error, source: "Memory", message: "设置所属项目失败") }
    }

    @discardableResult
    func renameProject(_ project: Topic, to newTitle: String) async -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...80).contains(trimmed.count) else {
            noticeMessage = RecallLocalization.both("项目名称需为 2–80 字。", "Project name must be 2–80 characters.")
            return false
        }
        do {
            guard try await store.renameTopic(id: "topic:" + project.id.uuidString, fallbackTitle: project.title, to: trimmed) else {
                noticeMessage = RecallLocalization.both("已存在同名项目或主题。", "A project or topic with that name already exists.")
                return false
            }
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            noticeMessage = RecallLocalization.both("已重命名为“\(trimmed)”。", "Renamed to “\(trimmed)”.")
            return true
        } catch {
            recordError(error, source: "Memory", message: "重命名项目失败")
            noticeMessage = RecallLocalization.both("未能重命名项目，请重试。", "Could not rename project. Please retry.")
            return false
        }
    }

    func deleteProject(_ project: Topic) async {
        do {
            try await store.deleteProject(id: "topic:" + project.id.uuidString)
            state = await store.snapshot()
            applyTopicOverlayInPlace()
            noticeMessage = RecallLocalization.both("已移除项目分组，旗下主题保留。", "Project removed. Its topics were kept.")
        } catch { recordError(error, source: "Memory", message: "删除项目失败") }
    }

    func applyTopicOverlayInPlace() {
        if let projection = memoryWorkspace?.applyingTopicCompletions(in: state) {
            matterFiles = projection.matters
            memoryWorkspace = projection
        } else {
            matterFiles = matterFiles.map { state.applyingTopicCompletion(to: $0) }
        }
    }

    /// 删除主题只清理登记表、小结与完成标记；原始记录与截图保留。
    func deleteTopic(_ file: MatterFile) async {
        do {
            try await store.deleteTopic(id: file.id)
            state = await store.snapshot()
            rebuildMatterFiles()
            noticeMessage = RecallLocalization.both("已删除主题，原始记录仍然保留。", "Topic deleted. Original records are kept.")
        } catch { recordError(error, source: "Memory", message: "删除主题失败") }
    }

    func completeMatter(_ file: MatterFile) async -> Bool {
        guard let current = matterFiles.first(where: { $0.id == file.id }), current.latest.status.isOpenMatter,
              completingMatterIDs.insert(file.id).inserted else { return false }
        defer { completingMatterIDs.remove(file.id) }
        let previousLifecycle = state.topicRegistry.resolvedTopic(for: current)?.manualLifecycle
        do {
            try await store.saveMatterCorrection(MatterCorrection(evidenceIDs: current.evidenceIDs, kind: .completed,
                text: current.title, topicID: current.id))
            state = await store.snapshot()
            // Durable save is the completion boundary. Do not keep the button busy while
            // OCR, all topics and the review index are rebuilt on a large archive.
            applyTopicOverlayInPlace()
            let savedCorrectionID = state.matterCorrections.last(where: { $0.isTopicCompletion && state.canonicalTopicID($0.topicID ?? "") == state.canonicalTopicID(current.id) })?.id
            topicActionUndo = TopicActionUndo(
                label: RecallLocalization.both("已标为做完：\(current.title)", "Marked done: \(current.title)"),
                topicID: current.id,
                fallbackTitle: current.title,
                correctionID: savedCorrectionID,
                previousLifecycle: previousLifecycle
            )
            noticeMessage = RecallLocalization.both("已标为做完，可在“已做完”中查看。", "Marked done. Find it in Done.")
            return true
        } catch {
            noticeMessage = RecallLocalization.both("未能保存完成状态，请重试。", "Unable to save completion. Please retry.")
            recordError(error, source: "Memory", message: "保存主题完成状态失败")
            return false
        }
    }

    func correctMatter(_ correction: MatterCorrection) {
        let calendar = Calendar.current
        let affectedDays = Set(state.dailySummaries
            .filter { !Set($0.sourceCaptureIDs).isDisjoint(with: correction.evidenceIDs) }
            .map { calendar.startOfDay(for: $0.day) })
        Task {
            do {
                try await store.saveMatterCorrection(correction)
                if correction.kind == .completed {
                    for reminder in state.reminders where !Set(reminder.sourceCaptureIDs).isDisjoint(with: correction.evidenceIDs) {
                        notificationScheduler.cancel(reminder)
                    }
                }
                await refresh()
                if !affectedDays.isEmpty, correction.kind == .notMine || correction.kind == .inaccurate {
                    let liveByDay = eligibleDailyReviewRecordDays(in: state, calendar: calendar)
                    let rebuildable = affectedDays.filter { liveByDay.contains($0) }.sorted()
                    if !rebuildable.isEmpty, isDailyReviewModelAvailable {
                        enqueueDailyReviews(rebuildable, reason: .rebuildAfterDeletion)
                        noticeMessage = RecallLocalization.both(
                            "已排除该来源记录，正在重新生成受影响的每日回顾。",
                            "Source excluded. Regenerating the affected daily review."
                        )
                    } else if !rebuildable.isEmpty {
                        noticeMessage = RecallLocalization.both(
                            "已排除该来源记录；连接模型并允许发送脱敏文本后，可重新生成当天回顾。",
                            "Source excluded. Connect a model and enable redacted text to regenerate the review."
                        )
                    } else {
                        noticeMessage = RecallLocalization.both("已更正；当天暂无其他可整理记录，原始记录仍然保留。", "Corrected. No other records remain for that day; originals are kept.")
                    }
                } else {
                    noticeMessage = "已更正；原始记录仍然保留。"
                }
            } catch { recordError(error, source: "Memory", message: "保存纠错失败") }
        }
    }

    func removeMatterCorrection(_ id: UUID) {
        Task {
            do {
                let isTopicCompletion = state.matterCorrections.contains { $0.id == id && $0.isTopicCompletion }
                try await store.removeMatterCorrection(id: id)
                if isTopicCompletion {
                    state = await store.snapshot()
                    rebuildMatterFiles()
                    await matterBuildTask?.value
                    noticeMessage = RecallLocalization.both("已撤销完成标记。", "Completion undone.")
                } else { await refresh() }
            }
            catch { recordError(error, source: "Memory", message: "删除纠错失败") }
        }
    }

    func setExperienceHints(_ enabled: Bool) {
        Task {
            do { try await store.setExperienceHints(enabled: enabled); state.experienceHintsEnabled = enabled }
            catch { recordError(error, source: "Memory", message: "保存经验提示设置失败") }
        }
    }

    func dismissExperience(_ hint: ExperienceHint) {
        let id = hint.id
        guard dismissingExperienceIDs.insert(id).inserted else { return }
        Task {
            defer { dismissingExperienceIDs.remove(id) }
            do {
                try await store.dismissExperience(id: id)
                state.dismissedExperienceIDs = await store.snapshot().dismissedExperienceIDs
                noticeMessage = RecallLocalization.both("已关闭这条历史经验提示。", "This historical suggestion has been dismissed.")
            } catch {
                noticeMessage = RecallLocalization.both("未能保存关闭操作，请重试。", "Unable to save the dismissal. Please try again.")
                recordError(error, source: "Memory", message: "关闭经验提示失败")
            }
        }
    }

    func verifyReminderDelivery() {
        Task {
            await refreshReminderDeliveryStates(repair: true)
            let scheduled = state.reminders.filter(\.status.needsNotification)
            let missing = scheduled.filter { reminderDeliveryStates[$0.id] == .notFound }.count
            noticeMessage = scheduled.isEmpty ? "当前没有已安排的提醒。"
                : (missing == 0 ? "已核验 \(scheduled.count) 项提醒，系统通知均已就绪。" : "有 \(missing) 项提醒未能写入系统通知，请检查通知权限。")
        }
    }

    /// Re-registers every scheduled reminder whose system request is missing (relaunch, permission
    /// regained, cleared queue) and tops up monthly dates. Never prompts for permission.
    private func refreshReminderDeliveryStates(repair: Bool = false) async {
        let scheduled = state.reminders.filter(\.status.needsNotification)
        reminderNotificationsAllowed = await reminderCreationScheduler.notificationsAllowed()
        guard !scheduled.isEmpty else {
            reminderDeliveryStates = [:]
            return
        }
        do {
            var nextStates = try await reminderCreationScheduler.deliveryStates(for: scheduled)
            if repair, reminderNotificationsAllowed == true {
                var repaired = 0
                for reminder in scheduled where !ReminderTimeline.requests(for: reminder).isEmpty {
                    // Monthly dates are explicit one-offs; refresh them so the lookahead never runs dry.
                    let monthly = reminder.recurrence == .monthly
                    guard nextStates[reminder.id] != .pending || monthly else { continue }
                    do { try await reminderCreationScheduler.schedule(reminder); nextStates[reminder.id] = .pending; repaired += monthly ? 0 : 1 }
                    catch { continue }
                }
                if repaired > 0 { recordDiagnostic(.info, source: "Reminders", message: "已重新写入缺失的系统通知", metadata: ["count": "\(repaired)"]) }
            }
            let byID = Dictionary(uniqueKeysWithValues: scheduled.map { ($0.id, $0) })
            let missing = nextStates.filter { id, value in
                value == .notFound && byID[id].map { !ReminderTimeline.requests(for: $0).isEmpty } == true
            }.count
            if missing > 0, missing != reminderDeliveryStates.values.filter({ $0 == .notFound }).count {
                recordDiagnostic(.warning, source: "Reminders", message: "已安排提醒未出现在系统通知队列", metadata: ["count": "\(missing)"])
            }
            await deliverMissedReminders(scheduled, states: &nextStates)
            reminderDeliveryStates = nextStates
        } catch {
            reminderDeliveryStates = [:]
            recordDiagnostic(.warning, source: "Reminders", message: "无法核验系统通知队列", metadata: ["error": String(describing: type(of: error))])
        }
    }

    /// Past one-off times are omitted from the system queue, so a missed request never pops.
    /// Repeating reminders keep their own trigger. Only the last 36 hours are caught up, so an old
    /// overdue item does not pop again on every launch.
    private func deliverMissedReminders(_ scheduled: [ReminderCandidate], states: inout [UUID: ReminderDeliveryState]) async {
        guard reminderNotificationsAllowed == true else { return }
        let now = Date.now
        for reminder in scheduled where ReminderTimeline.requests(for: reminder, now: now).isEmpty && ReminderTimeline.isOverdue(reminder, now: now) {
            guard states[reminder.id] != .delivered, states[reminder.id] != .pending else { continue }
            guard let due = ReminderTimeline.effectiveDueAt(reminder), now.timeIntervalSince(due) < 36 * 60 * 60 else { continue }
            let key = "\(reminder.id.uuidString)|\(due.timeIntervalSince1970)"
            guard deliveredOverdueKeys.insert(key).inserted else { continue }
            do {
                try await reminderCreationScheduler.deliverOverdue(reminder)
                states[reminder.id] = .pending
                recordDiagnostic(.info, source: "Reminders", message: "已补发错过时间的提醒", metadata: ["id": reminder.id.uuidString])
            } catch {
                deliveredOverdueKeys.remove(key)
                recordDiagnostic(.warning, source: "Reminders", message: "补发错过的提醒失败", metadata: ["error": String(describing: type(of: error))])
            }
        }
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        NSWorkspace.shared.open(url)
    }

    func clearDiagnosticLog() {
        diagnosticLog.clear()
        diagnosticEntries = diagnosticLog.entries
    }

    func recordDiagnostic(
        _ level: RecallDiagnosticLevel,
        source: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        diagnosticLog.record(level, source: source, message: message, metadata: metadata)
        diagnosticEntries = diagnosticLog.entries
    }

    func recordError(_ error: Error, source: String, message: String) {
        var metadata = ["error": recallSafeErrorCode(error)]
        if let failure = error as? LLMResponseFailure { metadata.merge(failure.diagnosticMetadata) { current, _ in current } }
        recordDiagnostic(.error, source: source, message: message, metadata: metadata)
    }

    private func updateEnterKeyRecorder() {
        guard let rule = state.rules.first(where: { $0.template == .enterKeyTrigger }) else {
            enterKeyRecorder.stop()
            enterKeyMonitorStatus = .disabled
            return
        }
        let shouldMonitor = rule.isEnabled && !state.privacy.screenCapturePaused
        let nextStatus = enterKeyRecorder.update(isEnabled: shouldMonitor) { [weak self] in
            guard let self else { return }
            guard let currentRule = self.state.rules.first(where: { $0.template == .enterKeyTrigger }), currentRule.isEnabled else { return }
            self.recordDiagnostic(.info, source: "GlobalEnter", message: "收到其他应用的 Enter 事件", metadata: ["scope": currentRule.scope.rawValue])
            self.record(rule: currentRule, diagnosticSource: "GlobalEnter")
        }
        if enterKeyMonitorStatus != nextStatus {
            recordDiagnostic(
                nextStatus == .inputMonitoringPermissionRequired ? .warning : .info,
                source: "GlobalEnter",
                message: "跨应用 Enter 监听状态更新：\(nextStatus.title)",
                metadata: ["ruleEnabled": rule.isEnabled ? "true" : "false", "capturePaused": state.privacy.screenCapturePaused ? "true" : "false"]
            )
        }
        enterKeyMonitorStatus = nextStatus
    }

    func updateRule(_ updatedRule: EventRule) {
        var rules = state.rules
        guard let index = rules.firstIndex(where: { $0.id == updatedRule.id }) else { return }
        rules[index] = updatedRule
        state.rules = rules
        updateEnterKeyRecorder()
        persistRules(rules)
        if updatedRule.template == .enterKeyTrigger && updatedRule.isEnabled {
            switch enterKeyMonitorStatus {
            case .monitoring:
                noticeMessage = "Enter 键记录已启用，正在监听 Recall 以外应用中的 Enter 键。"
            case .inputMonitoringPermissionRequired:
                noticeMessage = "Enter 键记录已启用，但需要在系统设置中允许 Recall 的输入监控和辅助功能权限。"
            case .disabled:
                break
            }
        }
        if updatedRule.template == .dailyReview {
            noticeMessage = updatedRule.isEnabled
                ? "“定时个人回顾”事件可手动记录；自动每日回顾请在“设置”中单独开启。"
                : "已关闭手动定时个人回顾事件。"
        }
    }

    func checkEnterKeyMonitor() {
        recordDiagnostic(.info, source: "GlobalEnter", message: "用户请求检查跨应用权限")
        enterKeyRecorder.requestRequiredPermissions()
        updateEnterKeyRecorder()
        switch enterKeyMonitorStatus {
        case .monitoring:
            noticeMessage = "键盘输入监控已可用：Recall 正在监听其他应用中的 Enter 键。"
        case .inputMonitoringPermissionRequired:
            noticeMessage = "尚未获得跨应用键盘监听权限。请在系统设置 → 隐私与安全性中允许 Recall 的“输入监控”和“辅助功能”，然后回到此处再次检查。"
        case .disabled:
            noticeMessage = "请先启用“Enter 键触发记录”规则。"
        }
    }

    func toggleRule(_ rule: EventRule, isEnabled: Bool) {
        var updated = rule
        updated.isEnabled = isEnabled
        updateRule(updated)
    }

    private func persistRules(_ rules: [EventRule]) {
        Task {
            do {
                try await store.updateRules(rules)
                await refresh()
            } catch {
                recordError(error, source: "Rules", message: "保存记录规则失败")
            }
        }
    }

    func requestScreenRecordingAccess() {
        let granted = ScreenCaptureService().requestScreenRecordingAccess()
        recordDiagnostic(granted ? .info : .warning, source: "ScreenCapture", message: granted ? "屏幕权限检查通过" : "屏幕权限检查未通过")
        noticeMessage = granted ? "屏幕记录权限已可用。" : "请在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”中允许 Recall。"
    }

    func record(rule: EventRule, userText: String? = nil, diagnosticSource: String = "Capture", targetOverride: CaptureTarget? = nil, backgroundFeedback: Bool = false) {
        guard !isRecording else { return }
        guard !showsOnboarding else { noticeMessage = RecallLocalization.both("请先退出样例，再保存真实记录。", "Leave the sample before saving a real record."); return }
        if rule.template == .dailyReview {
            guard rule.isEnabled else { noticeMessage = "请先启用这条记录规则。"; return }
            generateDailyReview(on: .now)
            return
        }
        isRecording = true
        captureFeedback.dismiss()
        noticeMessage = nil
        recordDiagnostic(
            .info,
            source: diagnosticSource,
            message: "开始记录",
            metadata: ["eventTemplate": rule.template.rawValue, "scope": rule.scope.rawValue]
        )
        let target = targetOverride ?? CaptureTargetResolver.current()
        Task {
            var saved: CaptureRecord?
            defer {
                isRecording = false
                // Every record started outside the main window gets the floating panel, success or failure.
                if backgroundFeedback {
                    if let saved { showSavedFeedback(saved, target: target) }
                    else if let message = noticeMessage { captureFeedback.show(RecallLocalization.text(message), target: target) }
                }
            }
            do {
                let record = try await pipeline.record(using: rule, userText: userText, targetOverride: target)
                saved = record
                await refresh()
                recordDiagnostic(
                    .info,
                    source: diagnosticSource,
                    message: "记录已写入时间线",
                    metadata: ["eventTemplate": record.eventTemplate.rawValue, "hasScreenshot": record.imageRelativePath == nil ? "false" : "true"]
                )
                noticeMessage = Self.savedMessage(for: record) + (record.summary.map { "：" + $0 } ?? "")
            } catch CapturePipelineError.screenRecordingPermissionRequired {
                recordDiagnostic(.warning, source: diagnosticSource, message: "屏幕权限不可用", metadata: ["eventTemplate": rule.template.rawValue])
                // 记录失败不应阻塞其他本地功能；提醒发现只读取已有记录，无需此权限。
                noticeMessage = "未能截图记录：如需保存屏幕内容，请在系统设置中允许屏幕与系统音频录制。"
            } catch CapturePipelineError.suppressedByUser {
                noticeMessage = CapturePipelineError.suppressedByUser.localizedDescription
                recordDiagnostic(.info, source: diagnosticSource, message: "内容命中本地忽略规则，已跳过")
            } catch {
                recordDiagnostic(.error, source: diagnosticSource, message: "记录失败", metadata: ["eventTemplate": rule.template.rawValue, "error": recallSafeErrorCode(error)])
                noticeMessage = error is CapturePipelineError || error is CredentialError ? error.localizedDescription : RecallLocalization.both("未能保存记录，请检查屏幕权限或重试。", "Unable to save. Check Screen Recording permission or try again.")
            }
        }
    }

    func deletionImpact(for captures: [CaptureRecord]) -> MemoryDeletionImpact {
        MemoryGovernance.impact(of: Set(captures.map(\.id)), in: state)
    }

    func deleteCaptures(
        _ captures: [CaptureRecord],
        reason: MemoryDeletionReason,
        suppressSimilar: Bool
    ) {
        let ids = Set(captures.map(\.id))
        let derivedReminders = state.reminders.filter { reminder in
            reminder.origin != .manual && ids.contains(where: reminder.sourceCaptureIDs.contains)
        }
        Task {
            do {
                guard let transaction = try await store.moveCapturesToRecentlyDeleted(
                    ids: ids,
                    reason: reason,
                    suppressSimilar: suppressSimilar
                ) else { return }
                notificationScheduler.cancelAll(derivedReminders)
                await refresh()
                deletionUndoNotice = transaction
                scheduleDerivedDataRebuild(after: transaction)
            } catch {
                recordError(error, source: "Capture", message: "删除记录失败")
            }
        }
    }

    func deleteCapture(_ capture: CaptureRecord) {
        deleteCaptures([capture], reason: .noLongerNeeded, suppressSimilar: false)
    }

    func deleteDailySummary(_ summary: DailySummary) {
        Task {
            do {
                guard let transaction = try await store.moveDailySummaryToRecentlyDeleted(id: summary.id) else { return }
                await refresh()
                deletionUndoNotice = transaction
            } catch {
                recordError(error, source: "DailySummary", message: "删除每日回顾失败")
            }
        }
    }

    func removeSummaryItem(_ item: DailySummaryItem, from summary: DailySummary, reason: MemoryDeletionReason) {
        Task {
            do {
                guard let transaction = try await store.removeDailySummaryItem(
                    summaryID: summary.id,
                    itemID: item.id,
                    reason: reason
                ) else { return }
                await refresh()
                deletionUndoNotice = transaction
            } catch {
                recordError(error, source: "DailySummary", message: "移除总结条目失败")
            }
        }
    }

    func forgetSources(for item: DailySummaryItem, in summary: DailySummary, reason: MemoryDeletionReason, suppressSimilar: Bool) {
        let ids = Set(item.evidenceIDs.isEmpty ? summary.sourceCaptureIDs : item.evidenceIDs)
        let captures = state.captures.filter { ids.contains($0.id) }
        deleteCaptures(captures, reason: reason, suppressSimilar: suppressSimilar)
    }

    func restoreRecentlyDeleted(_ item: RecentlyDeletedMemory) {
        Task {
            do {
                guard let restored = try await store.restoreRecentlyDeleted(id: item.id) else { return }
                await refresh()
                if deletionUndoNotice?.id == item.id { deletionUndoNotice = nil }
                for reminder in restored.reminders where reminder.status == .scheduled || reminder.status == .snoozed {
                    try? await notificationScheduler.schedule(reminder)
                }
                noticeMessage = "已恢复“\(restored.label)”。"
            } catch RecentlyDeletedRestoreError.expired {
                await cleanupExpiredRecentlyDeleted()
                noticeMessage = "已超过 7 天恢复期限，无法恢复。"
            } catch {
                recordError(error, source: "MemoryGovernance", message: "恢复删除内容失败")
            }
        }
    }

    func undoLastDeletion() {
        guard let item = deletionUndoNotice else { return }
        restoreRecentlyDeleted(item)
    }

    func dismissDeletionUndoNotice() {
        deletionUndoNotice = nil
    }

    func permanentlyDelete(_ item: RecentlyDeletedMemory) {
        Task {
            do {
                try await store.purgeRecentlyDeleted(id: item.id)
                await refresh()
                if deletionUndoNotice?.id == item.id { deletionUndoNotice = nil }
                noticeMessage = "已永久删除。"
            } catch {
                recordError(error, source: "MemoryGovernance", message: "永久删除失败")
            }
        }
    }

    func removeSuppressionRule(_ rule: MemorySuppressionRule) {
        Task {
            do {
                try await store.removeSuppressionRule(id: rule.id)
                await refresh()
            } catch {
                recordError(error, source: "MemoryGovernance", message: "删除忽略规则失败")
            }
        }
    }

    private func scheduleDerivedDataRebuild(after transaction: RecentlyDeletedMemory) {
        guard !transaction.affectedDays.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))
            let current = await store.snapshot()
            guard current.recentlyDeletedMemories.contains(where: { $0.id == transaction.id }) else { return }
            guard current.privacy.cloudUseEnabled, dailyReviewResponderOverride != nil || dailySummaryResponder() != nil else { return }
            let calendar = Calendar.current
            let liveDays = eligibleDailyReviewRecordDays(in: current, calendar: calendar)
            let rebuildable = transaction.affectedDays.map { calendar.startOfDay(for: $0) }.filter { liveDays.contains($0) }
            guard !rebuildable.isEmpty else { return }
            enqueueDailyReviews(rebuildable, reason: .rebuildAfterDeletion)
        }
    }

    private func applyRestoredChatScope(topicID: String?, recentDays: Int?) {
        if let topicID {
            let evidenceIDs = matterFiles.first(where: { $0.id == topicID }).map { Set($0.evidenceIDs) }
            chatScope = MemoryQueryScope(topicID: topicID, topicEvidenceIDs: evidenceIDs)
        } else if let recentDays {
            chatScope = MemoryQueryScope(recentDays: recentDays)
        } else {
            chatScope = .all
        }
    }

    func startTopicConversation(_ topicID: String) {
        guard let file = matterFiles.first(where: { $0.id == topicID }) else { return }
        chatScope = MemoryQueryScope(topicID: topicID, topicEvidenceIDs: Set(file.evidenceIDs))
        openAskRequested = true
        ask(
            RecallLocalization.both(
                "梳理一下“\(file.title)”最近的进展和当前状态。",
                "Summarize the recent progress and current status of “\(file.title)”."
            ),
            startingNewSession: true
        )
    }

    func setChatScope(_ scope: MemoryQueryScope) {
        guard !isThinking else { return }
        chatScope = scope
        Task {
            do {
                try await store.updateConversationScope(topicID: scope.topicID, recentDays: scope.recentDays)
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "更新检索范围失败")
            }
        }
    }

    func startNewChat() {
        pendingChatContinuation = nil
        chatTask?.cancel()
        chatTask = nil
        chatRequestID = UUID()
        isThinking = false
        chatStatusMessage = nil
        typingMessageContent = ""
        chatEvidenceCount = nil
        chatScope = .all
        state.messages = []
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        Task {
            do {
                _ = try await store.startNewConversation(topicID: nil, recentDays: nil)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "新建对话失败")
            }
        }
    }

    func selectChatSession(_ session: ConversationSessionSummary) {
        guard !isThinking else { return }
        pendingChatContinuation = nil
        Task {
            do {
                let restored = try await store.selectConversationSession(id: session.id)
                applyRestoredChatScope(topicID: restored.topicID, recentDays: restored.recentDays)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "切换历史对话失败")
            }
        }
    }

    func deleteChatSession(_ session: ConversationSessionSummary) {
        guard !isThinking else { return }
        pendingChatContinuation = nil
        Task {
            do {
                let undoSnapshot = try await store.deleteConversationCapturingUndo(id: session.id)
                let active = await store.activeConversationState()
                applyRestoredChatScope(topicID: active.topicID, recentDays: active.recentDays)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                deletedConversationUndo = undoSnapshot
            } catch {
                recordError(error, source: "Chat", message: "删除历史对话失败")
            }
        }
    }

    func undoDeleteChatSession() {
        guard let snapshot = deletedConversationUndo, !isThinking else { return }
        deletedConversationUndo = nil
        Task {
            do {
                try await store.restoreDeletedConversation(snapshot)
                let active = await store.activeConversationState()
                applyRestoredChatScope(topicID: active.topicID, recentDays: active.recentDays)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "恢复已删除对话失败")
            }
        }
    }

    func dismissDeletedConversationUndo() {
        deletedConversationUndo = nil
    }

    func renameChatSession(_ session: ConversationSessionSummary, customTitle: String?) {
        Task {
            do {
                try await store.renameConversation(id: session.id, customTitle: customTitle)
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "重命名历史对话失败")
            }
        }
    }

    func togglePinChatSession(_ session: ConversationSessionSummary) {
        Task {
            do {
                try await store.setConversationPinned(id: session.id, isPinned: !session.isPinned)
                chatSessions = await store.conversationSessions()
            } catch {
                recordError(error, source: "Chat", message: "更新对话置顶状态失败")
            }
        }
    }

    func openAskWithPrompt(_ prompt: String, topicID: String? = nil) {
        if let topicID {
            startTopicConversation(topicID)
        }
        pendingChatDraft = prompt
        openAskRequested = true
    }

    func regenerateChatAnswer(_ message: ConversationMessage, skipPersonalContext: Bool = false) {
        guard !isThinking else { return }
        Task {
            do {
                guard let question = try await store.prepareRegeneration(removingAssistantMessageID: message.id) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(question, skipPersonalContext: skipPersonalContext)
            } catch {
                recordError(error, source: "Chat", message: "准备重新回答失败")
            }
        }
    }

    func broadenScopeAndRegenerate(_ message: ConversationMessage) {
        guard !isThinking else { return }
        pendingChatContinuation = nil
        chatScope = .all
        Task {
            do {
                try await store.updateConversationScope(topicID: nil, recentDays: nil)
                guard let question = try await store.prepareRegeneration(removingAssistantMessageID: message.id) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(question)
            } catch {
                recordError(error, source: "Chat", message: "切换范围并重查失败")
            }
        }
    }

    func editAndResendChatQuestion(_ message: ConversationMessage, newQuestion: String) {
        let trimmed = newQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        Task {
            do {
                guard try await store.prepareEditResend(fromUserMessageID: message.id) else { return }
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
                ask(trimmed)
            } catch {
                recordError(error, source: "Chat", message: "编辑并重发失败")
            }
        }
    }

    func ask(_ question: String, startingNewSession: Bool = false, skipPersonalContext: Bool = false) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let isClear = ChatCommand.parse(question) == .clear
        let isCompact = ChatCommand.compactFocus(question) != nil
        guard isClear || !isThinking else { return }
        chatTask?.cancel()
        let requestID = UUID()
        chatRequestID = requestID
        typingMessageContent = ""
        chatEvidenceCount = nil
        chatStatusMessage = isCompact
            ? RecallLocalization.both("正在压缩当前对话上下文…", "Compacting conversation context…")
            : RecallLocalization.both("正在理解这个问题…", "Reading the question…")
        let userMessage = ConversationMessage(role: .user, content: question)
        let isCommand = ChatCommand.isCommandInput(question)
        let isSystemCommand = isCommand && !ChatReminderParser.isSlashRemindCommand(question)
        let requestScope = chatScope
        if isClear { state.messages = [] }
        if !isSystemCommand {
            if startingNewSession {
                state.messages = [userMessage]
                state.conversationSummary = nil
                state.conversationSummaryCoveredMessageCount = 0
            } else {
                state.messages.append(userMessage)
            }
        }
        isThinking = true
        chatTask = Task {
            do {
                if startingNewSession {
                    _ = try? await store.startNewConversation(topicID: requestScope.topicID, recentDays: requestScope.recentDays)
                } else {
                    try? await store.updateConversationScope(topicID: requestScope.topicID, recentDays: requestScope.recentDays)
                }
                _ = try await assistant.ask(
                    question,
                    userMessage: userMessage,
                    scope: requestScope,
                    onUserMessageSaved: { [weak self] in
                        guard let self else { return }
                        let snapshot = await self.store.snapshot()
                        let sessions = await self.store.conversationSessions()
                        guard !Task.isCancelled, self.chatRequestID == requestID else { return }
                        self.state = snapshot
                        self.chatSessions = sessions
                    },
                    onRetrievalWarning: { [weak self] in
                        self?.recordDiagnostic(.warning, source: "Memory", message: "语义补查未完成，已使用本地检索结果")
                    },
                    onEvidenceReady: { [weak self] count in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.chatEvidenceCount = count
                    },
                    onStatus: { [weak self] text in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.chatStatusMessage = text
                    },
                    model: chatResponderOverride,
                    onPartial: { [weak self] text in
                        guard let self, self.chatRequestID == requestID else { return }
                        self.typingMessageContent = text
                    },
                    onStep: { [weak self] name, ms in
                        let isReason = name.hasPrefix("grounding:") || name.hasPrefix("agent-fallback:")
                        self?.recordDiagnostic(isReason ? .warning : .info, source: "Chat", message: isReason ? "问一问回退原因" : "问一问耗时", metadata: ["step": name, "ms": "\(ms)"])
                    },
                    scheduleReminder: { [weak self] candidate in
                        guard let self else { return ReminderCreationError.scheduleSaveFailed.localizedDescription }
                        return await self.scheduleReminderFromChat(candidate)
                    },
                    cancelScheduledReminder: { [weak self] candidate in
                        await self?.cancelChatReminderSchedule(candidate)
                    },
                    skipPersonalContext: skipPersonalContext
                )
                let snapshot = await store.snapshot()
                let sessions = await store.conversationSessions()
                guard !Task.isCancelled, chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                typingMessageContent = ""
                state = snapshot
                chatSessions = sessions
                if chatRequestID == requestID { chatTask = nil }
            } catch is CancellationError {
                guard chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                chatTask = nil
            } catch {
                guard !Task.isCancelled, chatRequestID == requestID else { return }
                isThinking = false
                chatStatusMessage = nil
                typingMessageContent = ""
                chatTask = nil
                recordDiagnostic(.error, source: "Chat", message: "问一问请求失败", metadata: ["error": recallSafeErrorCode(error)])
                noticeMessage = "未能完成回答，请检查模型连接或重试。"
                if isSystemCommand {
                    state.messages.append(ConversationMessage(role: .system, content: "命令执行失败，请重试。"))
                }
            }
        }
    }

    func scheduleReminderFromChat(_ reminder: ReminderCandidate) async -> String? {
        do {
            let granted = try await reminderCreationScheduler.requestAuthorization()
            reminderNotificationsAllowed = granted
            guard granted else {
                return ReminderNotificationError.authorizationRequired.errorDescription
                    ?? RecallLocalization.both("系统通知未授权，尚未安排提醒。", "System notifications are not authorized.")
            }
            try await reminderCreationScheduler.schedule(reminder)
            return nil
        } catch {
            recordError(error, source: "Reminders", message: "问一问安排提醒通知失败")
            return (error as? ReminderNotificationError)?.errorDescription
                ?? (error as? ReminderCreationError)?.errorDescription
                ?? ReminderCreationError.scheduleSaveFailed.localizedDescription
        }
    }

    func cancelChatReminderSchedule(_ reminder: ReminderCandidate) {
        reminderCreationScheduler.cancel(reminder)
        notificationScheduler.cancel(reminder)
    }

    func undoChatReminder(id: UUID) {
        Task {
            do {
                if let existing = state.reminders.first(where: { $0.id == id }) {
                    reminderCreationScheduler.cancel(existing)
                    notificationScheduler.cancel(existing)
                }
                try await store.removeReminders(ids: Set([id]))
                await refresh()
                noticeMessage = RecallLocalization.both("已撤销定时提醒。", "Reminder undone.")
            } catch {
                recordError(error, source: "Reminders", message: "撤销问一问提醒失败")
            }
        }
    }

    func confirmChatReminderDraft(
        _ attachment: ChatReminderAttachment,
        sourceCaptureIDs: [UUID],
        dueAt: Date? = nil,
        recurrence: ReminderRecurrence? = nil
    ) {
        let targetDue = dueAt ?? attachment.dueAt
        let targetRecurrence = recurrence ?? attachment.recurrence
        if let existing = state.reminders.first(where: { $0.id == attachment.reminderID }) {
            guard targetDue > Date.now else {
                reminderDraft = existing
                noticeMessage = RecallLocalization.both("预设时间已过，请选择新的提醒时间。", "The prefilled time has passed; choose a new time.")
                return
            }
            approveReminder(existing, dueAt: targetDue, recurrence: targetRecurrence)
        } else {
            let fallbackDue = targetDue > Date.now
                ? targetDue
                : ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour)
            let rebuilt = rebuiltChatReminderCandidate(from: attachment, dueAt: fallbackDue, recurrence: targetRecurrence, sourceCaptureIDs: sourceCaptureIDs)
            if targetDue > Date.now {
                approveReminder(rebuilt, dueAt: targetDue, recurrence: targetRecurrence)
            } else {
                reminderDraft = rebuilt
            }
        }
    }

    func editChatReminder(_ attachment: ChatReminderAttachment, sourceCaptureIDs: [UUID]) {
        if let existing = state.reminders.first(where: { $0.id == attachment.reminderID }) {
            reminderDraft = existing
        } else {
            let fallbackDue = attachment.dueAt > Date.now
                ? attachment.dueAt
                : ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour)
            reminderDraft = rebuiltChatReminderCandidate(
                from: attachment,
                dueAt: fallbackDue,
                recurrence: attachment.recurrence,
                sourceCaptureIDs: sourceCaptureIDs
            )
        }
    }

    private func rebuiltChatReminderCandidate(
        from attachment: ChatReminderAttachment,
        dueAt: Date,
        recurrence: ReminderRecurrence,
        sourceCaptureIDs: [UUID]
    ) -> ReminderCandidate {
        let semanticKey = String(
            attachment.title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
        return ReminderCandidate(
            id: attachment.reminderID,
            title: attachment.title,
            detail: attachment.detail,
            dueAt: dueAt,
            sourceCaptureIDs: sourceCaptureIDs,
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: recurrence,
            semanticKey: semanticKey
        )
    }

    func stopChat() {
        pendingChatContinuation = nil
        let partial = typingMessageContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastUser = state.messages.last(where: { $0.role == .user })
        chatRequestID = UUID()
        chatTask?.cancel(); chatTask = nil
        isThinking = false; chatStatusMessage = nil; typingMessageContent = ""
        if !partial.isEmpty {
            let suffix = RecallLocalization.both("\n\n*（已停止生成）*", "\n\n*(Stopped generating)*")
            let preserved = ConversationMessage(role: .assistant, content: partial + suffix)
            if state.messages.last(where: { $0.role != .system })?.role == .user {
                state.messages.append(preserved)
            }
            noticeMessage = RecallLocalization.both("已停止生成，保留了已输出内容", "Stopped generating; partial answer kept")
            Task {
                _ = try? await store.cancelCurrentGeneration(preservingReply: preserved, fallbackUserMessage: lastUser)
                state = await store.snapshot()
                chatSessions = await store.conversationSessions()
            }
        } else {
            noticeMessage = RecallLocalization.both("已停止回答", "Stopped answering")
            Task {
                _ = try? await store.cancelCurrentGeneration()
            }
        }
    }

    func rateChatMessage(_ message: ConversationMessage, helpful: Bool) {
        Task {
            do { try await store.rateMessage(id: message.id, helpful: message.helpful == helpful ? nil : helpful); state = await store.snapshot() }
            catch { recordError(error, source: "Chat", message: "保存回答反馈失败") }
        }
    }

    func setMemoryReference(_ claim: MemoryClaim, enabled: Bool) {
        var settings = state.memoryKnowledgeSettings
        var keys = Set(settings.disabledClaimKeys ?? [])
        if enabled { keys.remove(claim.key) } else { keys.insert(claim.key) }
        settings.disabledClaimKeys = keys.sorted()
        updateMemorySettings(settings)
    }

    func proposeReminders() {
        discoverReminders(force: true, announce: true)
    }

    func retryReminderDiscovery() {
        discoverReminders(force: false, announce: true)
    }

    func setReviewReminderDiscovery(_ enabled: Bool) {
        Task {
            do {
                try await store.setReviewReminderDiscovery(enabled)
                await refresh()
                noticeMessage = enabled ? "每日回顾中的明确承诺会进入待确认，不增加模型调用；时间仍由你确认。" : "已暂停从每日回顾更新提醒，已有提醒保留。"
            } catch {
                noticeMessage = "设置未保存，请重试。"
                recordError(error, source: "Reminders", message: "保存回顾提醒设置失败")
            }
        }
    }

    func cancelReminderDiscovery() {
        guard reminderDiscoveryTask != nil else { return }
        if let id = reminderDiscoveryTaskID { _ = requestTaskCancellation(id) }
        reminderDiscoveryProgress.phase = "正在停止，保留已完成的分析…"
        reminderDiscoveryTask?.cancel()
    }

    /// Raw OCR discovery is a manual deep scan. Automatic updates only reuse saved daily reviews.
    func discoverReminders(force: Bool, announce: Bool = true, extendEarlier: Bool = false, responder: (any LLMResponding)? = nil) {
        // Automatic triggers only project saved daily reviews; raw OCR analysis is explicitly manual.
        if !announce { return }
        guard reminderDiscoveryTask == nil else { return }
        let config = state.llmConfiguration
        guard state.privacy.cloudUseEnabled, config.provider != .localOnly, config.hasCredential else {
            if announce {
                let message = ReminderDiscoveryError.unavailable.localizedDescription
                reminderDiscoveryStatus = .unavailable(message); noticeMessage = message
            }
            return
        }
        let runID = UUID(); reminderDiscoveryRunID = runID
        let taskID = beginTask("发现待办", target: "已保存记录", phase: "准备脱敏文本", retry: { [weak self] in self?.retryReminderDiscovery() })
        reminderDiscoveryTaskID = taskID
        reminderDiscoveryProgress = ReminderDiscoveryProgress(completedRecords: 0, totalRecords: 0, phase: "准备脱敏文本")
        reminderDiscoveryStatus = .searching(eligibleRecordCount: 0, analyzingRecordCount: 0)
        let store = self.store
        reminderDiscoveryTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.reminderDiscoveryRunID == runID {
                    self.reminderDiscoveryTask = nil; self.reminderDiscoveryTaskID = nil
                }
            }
            do {
                let result = try await store.discoverRemindersUsingModel(force: force, automatic: false, extendEarlier: extendEarlier,
                    responder: responder ?? (try ModelResponderFactory.make(configuration: config)), progress: { [weak self] value in
                        await self?.updateReminderDiscovery(value, runID: runID, taskID: taskID)
                    })
                try Task.checkCancellation()
                guard reminderDiscoveryRunID == runID else { return }
                await refresh()
                reminderDiscoveryStatus = .completed(eligibleRecordCount: result.eligibleRecords, analyzedRecordCount: result.analyzedRecords,
                    discoveredCount: result.added, completedAt: .now)
                let message: String
                if result.unconfirmedRecords > 0 {
                    message = "已保存通过核对的结果，新增 \(result.added) 项待确认；\(result.unconfirmedRecords) 条记录尚未核对完整，可以继续发现。"
                    reminderDiscoveryStatus = .partial(message)
                }
                else if result.eligibleRecords == 0 { message = "当前没有允许参与分析的记录，可检查记录规则与来源设置。" }
                else if result.analyzedRecords == 0 { message = "没有新增或变化的记录，已保留上次分析结果。" }
                else { message = result.added > 0 ? "新增 \(result.added) 项待确认" : "模型已核对本次记录，没有新的待办。" }
                finishTask(taskID, state: .succeeded, message: message)
                if announce { noticeMessage = message }
            } catch {
                guard reminderDiscoveryRunID == runID else { return }
                let cancelled = ModelCallCancellation.isCancellation(error)
                let message = cancelled ? "本次已停止，已完成的分析已保存；可以继续发现。"
                    : ((error as? ReminderDiscoveryError)?.errorDescription ?? "本次模型分析未完成，已有提醒和已完成进度已保留。请重试或检查模型连接。")
                state = await store.snapshot()
                reminderDiscoveryStatus = cancelled ? .cancelled(message) : .failed(message)
                finishTask(taskID, state: cancelled ? .cancelled : .failed, message: message)
                if announce { noticeMessage = message }
                if !cancelled { recordError(error, source: "Reminders", message: "模型待办分析未完成，已有提醒保留") }
            }
        }
    }

    private func updateReminderDiscovery(_ progress: ReminderDiscoveryProgress, runID: UUID, taskID: UUID) {
        guard reminderDiscoveryRunID == runID, reminderDiscoveryTask?.isCancelled != true else { return }
        reminderDiscoveryProgress = progress
        reminderDiscoveryStatus = .searching(eligibleRecordCount: progress.totalRecords, analyzingRecordCount: progress.totalRecords)
        updateTask(taskID, phase: progress.phase, detail: "已保存 \(progress.completedRecords)/\(progress.totalRecords) 条记录的分析结果")
    }

    func approveReminder(_ reminder: ReminderCandidate, dueAt: Date, recurrence: ReminderRecurrence = .none) {
        guard dueAt > Date.now else {
            recordDiagnostic(.warning, source: "Reminders", message: "提醒时间不是未来时间")
            return
        }
        Task {
            do {
                var updated = ReminderTimeline.rescheduling(reminder, dueAt: dueAt, recurrence: recurrence)
                let granted = try await reminderCreationScheduler.requestAuthorization()
                reminderNotificationsAllowed = granted
                guard granted else {
                    updated.status = .proposed
                    try await store.updateReminder(updated)
                    await refresh()
                    noticeMessage = "事项已保存为待确认；系统通知未授权，尚未安排提醒。"
                    return
                }
                // schedule() already confirms the request is in the system queue.
                try await reminderCreationScheduler.schedule(updated)
                var learningProfile = state.reminderLearningProfile
                learningProfile.record(
                    .confirmed(hour: Calendar.current.component(.hour, from: dueAt)),
                    semanticKey: reminderSemanticKey(updated)
                )
                do {
                    try await store.updateReminder(updated, learningProfile: learningProfile)
                } catch {
                    reminderCreationScheduler.cancel(updated)
                    throw error
                }
                await refresh()
                noticeMessage = "提醒已安排，将在 \(dueAt.formatted(date: .abbreviated, time: .shortened)) 推送。"
            } catch {
                noticeMessage = (error as? ReminderNotificationError)?.errorDescription ?? "安排提醒失败，请重试。"
                recordError(error, source: "Reminders", message: "安排提醒失败")
            }
        }
    }

    func createReminder(title: String, detail: String, dueAt: Date, recurrence: ReminderRecurrence) async throws -> ReminderCreationResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, dueAt > .now else { throw ReminderCreationError.invalidInput }
        var reminder = ReminderCandidate(
            title: cleanTitle,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            dueAt: dueAt,
            sourceCaptureIDs: [],
            confidence: 1,
            status: .proposed,
            origin: .manual,
            recurrence: recurrence,
            semanticKey: String(
                cleanTitle
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .filter { $0.isLetter || $0.isNumber }
            )
        )
        // Persist the user's text before asking macOS for notification permission.
        // A denied or unavailable notification service must never lose the reminder.
        do { try await store.updateReminder(reminder) }
        catch {
            recordError(error, source: "Reminders", message: "手动提醒保存失败")
            throw ReminderCreationError.saveFailed
        }
        state = await store.snapshot()
        do {
            guard try await reminderCreationScheduler.requestAuthorization() else { throw ReminderNotificationError.authorizationRequired }
            guard dueAt > .now else { throw ReminderCreationError.invalidInput }
            reminder = ReminderTimeline.rescheduling(reminder, dueAt: dueAt, recurrence: recurrence)
            try await reminderCreationScheduler.schedule(reminder)
            do {
                var profile = await store.snapshot().reminderLearningProfile
                profile.record(.confirmed(hour: Calendar.current.component(.hour, from: dueAt)), semanticKey: reminder.semanticKey)
                try await store.updateReminder(reminder, learningProfile: profile)
            }
            catch { reminderCreationScheduler.cancel(reminder); throw ReminderCreationError.scheduleSaveFailed }
            state = await store.snapshot()
            let result = ReminderCreationResult(reminder: reminder, notificationIssue: nil)
            noticeMessage = result.message
            return result
        } catch {
            // The durable proposed record remains retryable under To confirm, with its date and text.
            state = await store.snapshot()
            guard let saved = state.reminders.first(where: { $0.id == reminder.id }) else { throw ReminderCreationError.saveFailed }
            recordError(error, source: "Reminders", message: "手动提醒已保存，系统通知尚未安排")
            let issue = (error as? ReminderNotificationError)?.errorDescription
                ?? (error as? ReminderCreationError)?.errorDescription
                ?? ReminderCreationError.scheduleSaveFailed.localizedDescription
            let result = ReminderCreationResult(reminder: saved, notificationIssue: issue)
            noticeMessage = result.message
            return result
        }
    }

    func dismissReminder(_ reminder: ReminderCandidate) {
        Task {
            do {
                var updated = reminder
                if reminder.status == .proposed {
                    updated.status = .dismissed
                    updated.dismissedUntil = Calendar.current.date(byAdding: .day, value: 30, to: .now)
                } else {
                    updated.status = .cancelled
                }
                updated.updatedAt = .now
                updated.closedAt = updated.updatedAt
                var learningProfile = state.reminderLearningProfile
                if reminder.status == .proposed {
                    learningProfile.record(.dismissed, semanticKey: reminderSemanticKey(updated))
                }
                try await store.updateReminder(updated, learningProfile: learningProfile)
                notificationScheduler.cancel(updated)
                await refresh()
                noticeMessage = reminder.status == .proposed ? "已忽略该候选，30 天内不会重复建议。"
                    : (reminder.status == .planned ? "已从今天的安排中移除。" : "提醒已取消，系统通知已撤回。")
            } catch {
                recordError(error, source: "Reminders", message: "更新提醒状态失败")
            }
        }
    }

    @discardableResult
    func completeSummaryAction(_ item: DailySummaryItem, summary: DailySummary) async -> Bool {
        guard completingSummaryActionIDs.insert(item.id).inserted else { return false }
        defer { completingSummaryActionIDs.remove(item.id) }
        var queued: DailyReviewActionCompletion?
        do {
            let snapshot = await store.snapshot()
            guard let current = snapshot.dailySummaries.first(where: { $0.id == summary.id }),
                  let action = DailyReviewPresentation.action(for: item, in: current) else { throw DailyReviewActionError.changed }
            guard action.status == .pending || action.status == .inProgress else { return false }
            let completion = try DailyReviewActionCompletion(summaryID: summary.id, itemID: item.id, state: snapshot)
            if completion.schedulesNextOccurrence {
                try await reminderCreationScheduler.schedule(completion.reminder)
                queued = completion
            }
            try await store.completeDailyReviewAction(completion)
            if !completion.schedulesNextOccurrence { reminderCreationScheduler.cancel(completion.reminder) }
            state = await store.snapshot()
            let message = completion.schedulesNextOccurrence
                ? RecallLocalization.both("本次已标记完成，下次提醒时间已更新。", "This occurrence is complete. The next reminder has been updated.")
                : RecallLocalization.both("已标记完成，已从待处理列表移除。", "Marked complete and removed from pending actions.")
            dailyReviewActionMessages[summary.id] = message; noticeMessage = message
            return true
        } catch {
            state = await store.snapshot()
            if let queued {
                reminderCreationScheduler.cancel(queued.reminder)
                if let previous = queued.previousReminder, state.reminders.contains(previous),
                   previous.status == .scheduled || previous.status == .snoozed {
                    try? await reminderCreationScheduler.schedule(previous)
                }
            }
            let message = RecallLocalization.both("未能保存完成状态，请重试。", "Unable to save completion. Please retry.")
            dailyReviewActionMessages[summary.id] = message; noticeMessage = message
            recordError(error, source: "DailySummary", message: "保存每日回顾待办完成状态失败")
            return false
        }
    }

    func completeReminder(_ reminder: ReminderCandidate) {
        guard reminder.status == .planned || reminder.status.needsNotification,
              state.reminders.contains(reminder), completingReminderIDs.insert(reminder.id).inserted else { return }
        Task {
            defer { completingReminderIDs.remove(reminder.id) }
            let updated = ReminderTimeline.completing(reminder)
            var scheduledNext = false
            do {
                if updated.status == .scheduled {
                    do {
                        try await reminderCreationScheduler.schedule(updated)
                        scheduledNext = true
                    } catch { recordError(error, source: "Reminders", message: "下次重复提醒未写入系统通知") }
                }
                try await store.completeReminder(reminder, updated: updated, semanticKey: reminderSemanticKey(updated))
                if updated.status == .scheduled, let nextDueAt = updated.dueAt {
                    reminderDeliveryStates[updated.id] = scheduledNext ? .pending : .notFound
                    noticeMessage = scheduledNext
                        ? "本次已完成，下次将在 \(nextDueAt.formatted(date: .abbreviated, time: .shortened)) 提醒。"
                        : "本次已完成。系统通知未开启，下次提醒暂不会推送。"
                } else {
                    reminderCreationScheduler.cancel(updated)
                    reminderDeliveryStates.removeValue(forKey: updated.id)
                    noticeMessage = "提醒已完成。"
                }
                state = await store.snapshot()
            } catch {
                state = await store.snapshot()
                if scheduledNext {
                    reminderCreationScheduler.cancel(updated)
                    if let current = state.reminders.first(where: { $0.id == reminder.id }), current.status.needsNotification {
                        try? await reminderCreationScheduler.schedule(current)
                    }
                }
                noticeMessage = "未能保存完成状态，请重试。"
                recordError(error, source: "Reminders", message: "完成提醒失败")
            }
        }
    }

    func snoozeReminder(_ reminder: ReminderCandidate, until dueAt: Date) {
        guard dueAt > .now else { return }
        Task {
            do {
                let updated = ReminderTimeline.snoozing(reminder, until: dueAt)
                var learningProfile = state.reminderLearningProfile
                learningProfile.record(
                    .snoozed(hour: Calendar.current.component(.hour, from: dueAt)),
                    semanticKey: reminderSemanticKey(updated)
                )
                try await reminderCreationScheduler.schedule(updated)
                do {
                    try await store.updateReminder(updated, learningProfile: learningProfile)
                } catch {
                    try? await reminderCreationScheduler.schedule(reminder)
                    throw error
                }
                await refresh()
                let series = reminder.recurrence == .none ? "" : "，之后仍按\(reminder.recurrence.title)的原时间提醒"
                noticeMessage = "已稍后到 \(dueAt.formatted(date: .abbreviated, time: .shortened))\(series)。"
            } catch {
                noticeMessage = (error as? ReminderNotificationError)?.errorDescription ?? "稍后提醒未能安排，原提醒保留。"
                recordError(error, source: "Reminders", message: "稍后提醒失败")
            }
        }
    }

    func removeReminder(_ reminder: ReminderCandidate) {
        Task {
            do {
                notificationScheduler.cancel(reminder)
                try await store.removeReminders(ids: Set([reminder.id]))
                await refresh()
            } catch {
                recordError(error, source: "Reminders", message: "移除提醒失败")
            }
        }
    }

    func restoreReminderHistory(_ ids: Set<UUID>) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                let count = try await store.restoreReminderHistory(ids: ids)
                await refresh()
                noticeMessage = count > 0 ? "已恢复 \(count) 条到待确认；选择时间后才会通知。" : "记录状态已变化，请刷新后查看。"
            } catch {
                noticeMessage = (error as? ReminderHistoryError)?.errorDescription ?? "恢复未完成，请重试。"
                recordError(error, source: "Reminders", message: "恢复历史提醒失败")
            }
        }
    }

    func deleteReminderHistory(_ ids: Set<UUID>, onlyDismissed: Bool) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                let count = try await store.removeReminderHistory(ids: ids, onlyDismissed: onlyDismissed)
                await refresh()
                noticeMessage = "已清理 \(count) 条历史记录，原始记忆已保留。"
            } catch {
                noticeMessage = "清理历史记录未完成，请重试。原始记忆已保留。"
                recordError(error, source: "Reminders", message: "清理历史提醒失败")
            }
        }
    }

    func setReminderApplication(_ source: ReminderSourceChoice, disabled: Bool) {
        guard !isUpdatingReminderHistory else { return }
        isUpdatingReminderHistory = true
        Task {
            defer { isUpdatingReminderHistory = false }
            do {
                try await store.setReminderApplication(source, disabled: disabled)
                await refresh()
                noticeMessage = disabled ? "不再从“\(source.title)”识别待办，已有提醒和原始记录保留。" : "已恢复从“\(source.title)”识别待办。"
            } catch {
                noticeMessage = "来源设置未保存，请重试。"
                recordError(error, source: "Reminders", message: "保存提醒来源设置失败")
            }
        }
    }

    /// Notification buttons can arrive before the archive loads on a cold launch; queue them instead of dropping.
    func handleReminderNotificationAction(id: UUID, action: String) {
        guard !isLoadingSavedState else { pendingReminderActions.append((id, action)); return }
        guard let reminder = state.reminders.first(where: { $0.id == id }) else { return }
        switch action {
        case LocalNotificationScheduler.completeActionIdentifier:
            completeReminder(reminder)
        case LocalNotificationScheduler.snoozeHourActionIdentifier:
            snoozeReminder(reminder, until: .now.addingTimeInterval(60 * 60))
        case LocalNotificationScheduler.snoozeTomorrowActionIdentifier:
            snoozeReminder(reminder, until: ReminderSnoozeOption.tomorrow.date(preferredHour: state.reminderLearningProfile.preferredHour))
        default:
            // Tapping the notification itself opens and highlights the reminder.
            destination = .reminder(id)
        }
    }

    private func drainPendingReminderActions() {
        let queued = pendingReminderActions; pendingReminderActions = []
        for item in queued { handleReminderNotificationAction(id: item.id, action: item.action) }
    }

    func confirmAllProposedForToday() {
        Task {
            do {
                let count = try await store.addAllProposedToToday()
                await refresh()
                noticeMessage = count > 0 ? "已将 \(count) 项加入今天。未设提醒时间，不会弹出系统通知。" : "待确认事项已变化，请刷新后重试。"
            } catch {
                noticeMessage = "未能加入今天，请重试。"
                recordError(error, source: "Reminders", message: "批量加入今天失败")
            }
        }
    }

    private func reminderSemanticKey(_ reminder: ReminderCandidate) -> String {
        if !reminder.semanticKey.isEmpty { return reminder.semanticKey }
        return String(
            reminder.title
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .filter { $0.isLetter || $0.isNumber }
        )
    }

    func dismissAllProposedReminders() {
        Task {
            do {
                let dismissedCount = try await store.dismissAllProposedReminders()
                await refresh()
                noticeMessage = dismissedCount > 0
                    ? "已忽略 \(dismissedCount) 项待确认提醒。"
                    : "当前没有待确认提醒。"
            } catch {
                recordError(error, source: "Reminders", message: "批量忽略提醒失败")
            }
        }
    }

    func updatePrivacy(_ privacy: PrivacySettings) {
        if !privacy.cloudUseEnabled {
            clearQueuedWeeklyReviews()
            personaProfileTask?.cancel()
            Task { await PeriodReviewFromDaily.discardRetryCheckpoints() }
        }
        state.privacy = privacy
        updateEnterKeyRecorder()
        Task {
            do {
                try await store.updatePrivacy(privacy)
                await refresh()
            } catch {
                recordError(error, source: "Privacy", message: "保存隐私设置失败")
            }
        }
    }

    func updateDailySummarySettings(_ settings: DailySummarySettings) {
        dailyReviewBackfillPausedUntil = nil
        state.dailySummarySettings = settings
        Task {
            do {
                var persisted = settings
                if settings.isEnabled && settings.notifyWhenReady == true {
                    let granted = try await notificationScheduler.requestAuthorization()
                    guard granted else {
                        persisted.notifyWhenReady = false
                        try await store.updateDailySummarySettings(persisted)
                        await refresh()
                        noticeMessage = "系统通知未授权；自动总结仍会执行，但完成后不会推送。"
                        return
                    }
                } else {
                    notificationScheduler.cancelDailyReview()
                }
                try await store.updateDailySummarySettings(persisted)
                await refresh()
                if settings.isEnabled {
                    let scopeLabel = settings.resolvedTargetDay == .sameDay ? "当天" : "前一天"
                    noticeMessage = "每日回顾已开启：将在每天 \(dailySummaryTimeText(settings)) 汇总\(scopeLabel)记录。"
                } else {
                    noticeMessage = "每日回顾已关闭；已有总结会继续保留，直到你手动删除。"
                }
            } catch {
                recordError(error, source: "DailySummary", message: "保存每日回顾设置失败")
            }
        }
    }

    func generateDailyReview(on day: Date) {
        guard day <= Date.now else { return }
        pauseAutomaticDailyReviews()
        let reason: DailySummaryReason = state.dailyReview(on: day) == nil ? .generate : .regenerate
        enqueueDailyReviews([day], reason: reason)
    }
    /// A manual date selection must not resume an unrelated automatic backlog on completion.
    private func pauseAutomaticDailyReviews() {
        let now = Date.now, calendar = Calendar.current
        let trigger = state.dailySummarySettings.triggerDate(on: now)
        dailyReviewBackfillPausedUntil = trigger > now ? trigger : state.dailySummarySettings.triggerDate(on: calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400))
        pendingDailySummaries.removeAll { $0.reason == .scheduled }
    }
    func dailyReviewTask(on day: Date) -> RecallTaskStatus? {
        tasks.first { task in
            task.kind == "每日回顾" && task.reviewDay.map { Calendar.current.isDate($0, inSameDayAs: day) } == true
        }
    }
    /// Generates or refreshes structured daily reviews (including today when newer captures arrived), then generates the period review automatically.
    func backfillThenGenerateWeeklyReview(
        days: [Date],
        period: ReviewPeriod,
        template: ReviewTemplate,
        scope: ReviewScope,
        replacing: UUID? = nil,
        schedule: ReviewSchedule? = nil,
        announcesNotice: Bool = true
    ) {
        let calendar = Calendar.current
        let now = Date.now
        let today = calendar.startOfDay(for: now)
        let normalized = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= now }
        let periodGaps = PeriodReviewFromDaily.gaps(in: state, period: period, now: max(period.end, now))
        let missingDays = normalized.filter { state.dailyReview(on: $0, calendar: calendar) == nil }
        let refreshDays = normalized.filter { $0 == today && state.dailyReview(on: $0, calendar: calendar) != nil && periodGaps.todayStale }
        let actionable = missingDays.union(refreshDays)
        guard !actionable.isEmpty else {
            generateWeeklyReview(period: period, template: template, scope: scope, replacing: replacing, schedule: schedule)
            return
        }
        guard state.privacy.cloudUseEnabled else {
            if announcesNotice { noticeMessage = "请先允许发送脱敏文本，再补生成这些天的每日回顾。" }
            return
        }
        pendingPeriodReview = PendingPeriodReview(period: period, template: template, scope: scope, days: actionable, replacing: replacing, schedule: schedule)
        weeklyReviewMessage = actionable == [today] && !refreshDays.isEmpty
            ? RecallLocalization.both("正在将今天的新记录更新到今日回顾，完成后自动生成这份回顾。", "Updating today's daily review with the latest records; the period review will follow automatically.")
            : RecallLocalization.both("正在补生成 \(actionable.count) 天的每日回顾，完成后自动生成这份回顾。", "Generating \(actionable.count) missing daily reviews; the period review will follow automatically.")
        if schedule == nil { pauseAutomaticDailyReviews() }
        if announcesNotice {
            noticeMessage = !refreshDays.isEmpty && missingDays.isEmpty
                ? "将先更新今天的每日回顾。"
                : "将依次补生成 \(actionable.count) 天的每日回顾。"
        }
        if !missingDays.isEmpty { enqueueDailyReviews(Array(missingDays), reason: .generate) }
        if !refreshDays.isEmpty { enqueueDailyReviews(Array(refreshDays), reason: .regenerate) }
    }
    func cancelPendingPeriodReview() {
        pendingPeriodReview = nil; weeklyReviewMessage = nil
    }
    /// Runs the queued period review once no requested day is still waiting or running.
    private func continuePendingPeriodReviewIfReady() {
        guard let pending = pendingPeriodReview, !isGeneratingDailySummary, !isGeneratingWeeklyReview else { return }
        let calendar = Calendar.current
        let waiting = pendingDailySummaries.contains { item in pending.days.contains { calendar.isDate($0, inSameDayAs: item.day) } }
        guard !waiting else { return }
        pendingPeriodReview = nil
        let failed = pending.days.filter { state.dailyReview(on: $0) == nil }
        if !failed.isEmpty {
            if PeriodReviewFromDaily.gaps(in: state, period: pending.period).reviewedDayCount == 0, pending.schedule != nil {
                weeklyReviewMessage = "到点了，但这段时间的每日回顾未能完成；稍后生成每日回顾后再自动补做。"
                return
            }
            weeklyReviewMessage = RecallLocalization.both("有 \(failed.count) 天的每日回顾未能生成，已用现有的每日回顾继续生成。",
                "\(failed.count) daily reviews could not be generated; continuing with the existing ones.")
        }
        generateWeeklyReview(period: pending.period, template: pending.template, scope: pending.scope, replacing: pending.replacing, schedule: pending.schedule)
    }
    func backfillDailyReviews(_ days: [Date]) {
        let calendar = Calendar.current
        let missing = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= Date.now && state.dailyReview(on: $0) == nil }
        guard !missing.isEmpty else { return }
        guard state.privacy.cloudUseEnabled else { noticeMessage = "请先允许发送脱敏文本，再补生成这些天的每日回顾。"; return }
        pauseAutomaticDailyReviews()
        noticeMessage = "将依次补生成 \(missing.count) 天的每日回顾。"
        enqueueDailyReviews(Array(missing), reason: .generate)
    }

    func backfillReviewsAndContinueChat(message: ConversationMessage, days: [Date]) {
        let calendar = Calendar.current
        let missing = Set(days.map { calendar.startOfDay(for: $0) }).filter { $0 <= Date.now && state.dailyReview(on: $0) == nil }
        guard !missing.isEmpty else { return }
        guard state.privacy.cloudUseEnabled else { noticeMessage = "请先允许发送脱敏文本，再补生成这些天的每日回顾。"; return }
        let immediateSessionID = chatSessions.first(where: { $0.isActive })?.id
        let placeholderID = immediateSessionID ?? UUID()
        pendingChatContinuation = PendingChatContinuation(
            sessionID: placeholderID,
            assistantMessageID: message.id,
            days: missing
        )
        if immediateSessionID == nil {
            Task {
                let realID = await store.activeConversationState().sessionID
                if let current = self.pendingChatContinuation,
                   current.sessionID == placeholderID,
                   current.assistantMessageID == message.id {
                    self.pendingChatContinuation = PendingChatContinuation(
                        sessionID: realID,
                        assistantMessageID: current.assistantMessageID,
                        days: current.days
                    )
                }
            }
        }
        backfillDailyReviews(Array(missing))
    }

    func cancelPendingChatContinuation() {
        pendingChatContinuation = nil
    }

    func remainingDays(for pending: PendingChatContinuation) -> Int {
        let calendar = Calendar.current
        let remaining = pending.days.filter { day in
            state.dailyReview(on: day) == nil
                && (generatingDailyReviewDay.map { calendar.isDate($0, inSameDayAs: day) } == true
                    || pendingDailySummaries.contains { calendar.isDate($0.day, inSameDayAs: day) })
        }
        return max(1, remaining.count)
    }

    private func continuePendingChatIfReady() {
        guard let pending = pendingChatContinuation, !isGeneratingDailySummary, !isGeneratingWeeklyReview else { return }
        let calendar = Calendar.current
        let waiting = pendingDailySummaries.contains { item in pending.days.contains { calendar.isDate($0, inSameDayAs: item.day) } }
        guard !waiting else { return }
        pendingChatContinuation = nil
        let generatedCount = pending.days.filter { state.dailyReview(on: $0) != nil }.count
        guard generatedCount > 0 else {
            noticeMessage = RecallLocalization.both(
                "每日回顾未能生成，未自动重新回答；请稍后重试。",
                "Daily reviews could not be generated; auto-continuation cancelled."
            )
            return
        }
        Task {
            let liveSession = await store.activeConversationState()
            let liveState = await store.snapshot()
            guard liveSession.sessionID == pending.sessionID,
                  let target = liveState.messages.first(where: { $0.id == pending.assistantMessageID && $0.role == .assistant }) else {
                return
            }
            self.state = liveState
            self.regenerateChatAnswer(target)
        }
    }

    func cancelDailyReview() {
        pendingChatContinuation = nil
        guard let id = dailyReviewStatusID, requestTaskCancellation(id) else { return }
        // Stopping the backfill also drops the period review that was waiting for it.
        pendingPeriodReview = nil
        pauseAutomaticDailyReviews()
        pendingDailySummaries.removeAll()
        scheduledDailyRetryTimer?.invalidate()
        scheduledDailyRetryTimer = nil
        dailyReviewTask?.cancel()
    }
    /// Days whose saved daily review predates the structured format. Regenerating them is an explicit,
    /// user-started action; each day is one model call over that day's text and replaces nothing until it succeeds.
    var daysNeedingStructuredReview: [Date] {
        let calendar = Calendar.current
        return state.dailySummaries.filter { summary in
            summary.generationKind == .cloud && !summary.items.contains { $0.knowledge != nil }
        }.map { calendar.startOfDay(for: $0.day) }.sorted(by: >)
    }
    func upgradeDailyReviewsForMemory(limit: Int = 14) {
        guard state.privacy.cloudUseEnabled else { noticeMessage = "请先允许发送脱敏文本，再用每日回顾整理记忆。"; return }
        let days = Array(daysNeedingStructuredReview.prefix(limit))
        guard !days.isEmpty else { noticeMessage = "最近的每日回顾都已包含主题信息。"; return }
        pauseAutomaticDailyReviews()
        noticeMessage = "将依次重新生成 \(days.count) 天的每日回顾，用于整理主题与长期记忆；旧版本会保留。"
        enqueueDailyReviews(days, reason: .regenerate)
    }

    func generatePreviousDaySummaryNow() {
        let previousDay = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
        generateDailyReview(on: previousDay)
    }

    func updateLLM(configuration: LLMConfiguration, apiKey: String?) {
        Task {
            do {
                var updatedConfiguration = configuration
                if let apiKey, !apiKey.isEmpty {
                    updatedConfiguration.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                try await store.updateLLMConfiguration(updatedConfiguration)
                await refresh()
                noticeMessage = configuration.provider == .localOnly ? "已切换为本地检索模式；正式回顾需要连接模型。" : "模型配置已保存；允许云端文本使用后，只发送当前任务需要的脱敏文本。"
            } catch {
                recordError(error, source: "Model", message: "保存模型配置失败")
            }
        }
    }

    /// 模型连接表单的提交入口。用户主动点击后，下一次“问一问”会直接使用此配置。
    func saveModelConnection(configuration: LLMConfiguration, apiKey: String, excludedBundleIdentifiers: Set<String>) {
        Task {
            do {
                let cleanedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                var updatedConfiguration = configuration
                if !cleanedKey.isEmpty {
                    updatedConfiguration.apiKey = cleanedKey
                }
                var privacy = state.privacy
                privacy.excludedBundleIdentifiers = excludedBundleIdentifiers
                privacy.cloudUseEnabled = true
                try await store.updatePrivacy(privacy)
                try await store.updateLLMConfiguration(updatedConfiguration)
                await refresh()
                noticeMessage = "模型连接已保存；下一次“问一问”将使用 \(updatedConfiguration.model)。"
            } catch {
                recordError(error, source: "Model", message: "保存模型连接失败")
            }
        }
    }

    private enum DailySummaryReason {
        case scheduled, generate, regenerate, rebuildAfterDeletion

        var policy: DailyReviewGenerationPolicy {
            switch self {
            case .scheduled: .scheduled
            case .regenerate: .replaceExisting
            case .generate, .rebuildAfterDeletion: .fillMissing
            }
        }
    }

    private func canGenerateDailyReview(on day: Date, reason: DailySummaryReason) -> Bool {
        let start = Calendar.current.startOfDay(for: day)
        let existing = state.dailyReview(on: start)
        guard reason == .scheduled else {
            if reason.policy != .replaceExisting, existing != nil { return false }
            return true
        }
        guard state.dailySummarySettings.isEnabled && !isDailyReviewBackfillPaused else { return false }
        if let retryAfter = scheduledDailyRetryAfter[start], Date.now < retryAfter { return false }
        if (scheduledDailyTransientRetries[start] ?? 0) >= 3 { return false }
        let existingTask = dailyReviewTask(on: start)
        let blockedByTask = existingTask.map { $0.isRunning || ($0.state == .failed && scheduledDailyTransientRetries[start] == nil) } ?? false
        guard !blockedByTask else { return false }
        if existing != nil {
            return state.canRunScheduledDailyReviewRefresh(on: start, now: .now)
        }
        return !state.hasAttemptedDailyReview(on: start)
    }

    private func enqueueDailyReviews(_ days: [Date], reason: DailySummaryReason) {
        let calendar = Calendar.current
        for date in days {
            let day = calendar.startOfDay(for: date)
            guard day <= Date.now, generatingDailyReviewDay != day, canGenerateDailyReview(on: day, reason: reason) else { continue }
            if let index = pendingDailySummaries.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: day) }) {
                if reason == .regenerate || pendingDailySummaries[index].reason == .scheduled {
                    pendingDailySummaries[index].reason = reason
                }
            } else {
                pendingDailySummaries.append((day, reason))
            }
        }
        pendingDailySummaries.sort { $0.day < $1.day }
        processNextDailySummary()
    }

    private func startDailyReview(on day: Date, reason: DailySummaryReason) {
        let calendar = Calendar.current
        let responder = dailyReviewResponderOverride ?? dailySummaryResponder()
        if reason == .scheduled {
            guard responder != nil, state.captures.contains(where: {
                $0.eventTemplate != .dailyReview && calendar.isDate($0.createdAt, inSameDayAs: day)
            }) else { return }
        }
        let replacingID = (reason == .regenerate || reason == .scheduled) ? state.dailyReview(on: day)?.id : nil
        let taskID = beginTask("每日回顾", target: day.formatted(date: .abbreviated, time: .omitted), phase: "准备记录",
                               reviewDay: day, replacingDailyReviewID: replacingID) { [weak self] in
            self?.generateDailyReview(on: day)
        }
        guard let responder else {
            finishTask(taskID, state: .failed, message: ModelReviewError.unavailable.localizedDescription)
            return
        }
        isGeneratingDailySummary = true
        generatingDailyReviewDay = day
        let start = calendar.startOfDay(for: day)
        let end = min(calendar.date(byAdding: .day, value: 1, to: start) ?? day, .now)
        let period = ReviewPeriod(start: start, end: end, timeZoneIdentifier: calendar.timeZone.identifier)
        let modelStore = store
        let requestState = state
        dailyReviewStatusID = taskID
        dailyReviewTask = Task {
            defer {
                isGeneratingDailySummary = false; generatingDailyReviewDay = nil
                dailyReviewTask = nil; dailyReviewStatusID = nil; processNextDailySummary()
            }
            do {
                let outcome = try await modelStore.generateDirectDailyReview(day: day, period: period, responder: responder,
                    policy: reason.policy,
                    expectedConfiguration: requestState.llmConfiguration, expectedPrivacy: requestState.privacy,
                    onProgress: { progress in await self.updateReviewTask(taskID, progress: progress) },
                    onMetrics: { metrics in
                        await self.recordDiagnostic(.info, source: "DailySummary", message: "每日回顾处理统计", metadata: metrics.diagnosticMetadata)
                    })
                let summary = outcome.summary
                let partial = (summary.modelCoverage?.uncertainBlockCount ?? 0) > 0
                let normalizedDay = calendar.startOfDay(for: day)
                scheduledDailyTransientRetries.removeValue(forKey: normalizedDay)
                scheduledDailyRetryAfter.removeValue(forKey: normalizedDay)
                state = await modelStore.snapshot()
                let reminderNotice = outcome.reminders.added > 0 ? "，新增 \(outcome.reminders.added) 项待确认" : ""
                finishTask(taskID, state: partial ? .partial : .succeeded,
                    message: "回顾已保存" + reminderNotice, destination: .daily(summary.id), detail: outcome.metrics.detail)
                if (reason == .generate || reason == .regenerate), pendingPeriodReview == nil, pendingChatContinuation == nil { dailyToOpen = summary.id }
                // Do not run whole-archive maintenance in the user's completion path.
                // Pending local derived work is drained on the existing maintenance cycle.
                let shouldDeliverSystemNotice = reason == .scheduled || !NSApp.isActive
                if !Task.isCancelled, shouldDeliverSystemNotice, state.dailySummarySettings.notifyWhenReady == true {
                    let notice = AttentionNotice(kind: .dailyReview, title: RecallLocalization.both("每日回顾已整理好", "Daily review ready"),
                                                 body: summary.day.formatted(date: .abbreviated, time: .omitted), dailyReviewID: summary.id)
                    if await admitAttention(notice) {
                        do { try await notificationScheduler.deliverDailyBriefing(summary) }
                        catch { recordError(error, source: "DailySummary", message: "回顾已保存，通知投递失败") }
                    }
                }
            } catch is DailyReviewSkipped {
                tasks.removeAll { $0.id == taskID }
                taskRetryActions[taskID] = nil
                state = await store.snapshot()
            } catch {
                let cancelled = ModelCallCancellation.isCancellation(error)
                state = await store.snapshot()
                let saved = state.dailyReview(on: day)
                let normalizedDay = calendar.startOfDay(for: day)
                if !cancelled, reason == .scheduled, FileMemoryStore.isTransientNetworkError(error) {
                    let retries = (scheduledDailyTransientRetries[normalizedDay] ?? 0) + 1
                    scheduledDailyTransientRetries[normalizedDay] = retries
                    if retries <= 2 {
                        let delay: TimeInterval = retries == 1 ? 30 : 120
                        scheduledDailyRetryAfter[normalizedDay] = Date.now.addingTimeInterval(delay)
                        scheduleTransientDailyRetry(after: delay)
                    }
                }
                finishTask(taskID, state: cancelled ? .cancelled : .failed,
                    message: dailyReviewFailureMessage(error, cancelled: cancelled, hasSaved: saved != nil),
                    destination: saved.map { .daily($0.id) },
                    detail: (error as? ReviewPreparationFailure)?.detail)
                if !cancelled { recordError(error, source: "DailySummary", message: "回顾未完成，未用本地摘录替换") }
            }
        }
    }

    private func dailyReviewFailureMessage(_ error: Error, cancelled: Bool, hasSaved: Bool) -> String {
        if cancelled {
            return hasSaved ? RecallLocalization.both("已取消，原回顾可继续查看。", "Cancelled. The saved review is still available.")
                : RecallLocalization.both("已取消，可手动重试。", "Cancelled. You can retry.")
        }
        if let reviewError = error as? ModelReviewError, case .validation(let issue) = reviewError {
            let message = RecallLocalization.both("回顾未完成，\(issue.explanation)，自动修正后仍未通过。",
                "The review did not pass validation after repair. \(issue.explanation).")
            return hasSaved ? message + RecallLocalization.both("原回顾可继续查看。", " The saved review is still available.") : message
        }
        return error.localizedDescription
    }

    func processNextDailySummary() {
        guard !isGeneratingDailySummary, !isGeneratingWeeklyReview, generatingTopicID == nil else { return }
        while !pendingDailySummaries.isEmpty, !isGeneratingDailySummary {
            let next = pendingDailySummaries.removeFirst()
            if canGenerateDailyReview(on: next.day, reason: next.reason) {
                startDailyReview(on: next.day, reason: next.reason)
            }
        }
        continuePendingPeriodReviewIfReady()
        continuePendingChatIfReady()
        processNextWeeklyReviewIfReady()
    }

    private func processNextWeeklyReviewIfReady() {
        guard !isGeneratingWeeklyReview, !isGeneratingDailySummary, generatingTopicID == nil,
              pendingPeriodReview == nil, !queuedWeeklyReviews.isEmpty else { return }
        guard state.privacy.cloudUseEnabled || dailyReviewResponderOverride != nil else {
            clearQueuedWeeklyReviews()
            return
        }
        let next = queuedWeeklyReviews.removeFirst()
        generateWeeklyReview(
            period: next.period,
            template: next.template,
            scope: next.scope,
            replacing: next.replacing,
            isRetry: next.isRetry
        )
    }

    func reviewInsight(_ insight: PersonalInsight, rating: InsightFeedbackRating) {
        Task {
            do {
                try await store.reviewInsight(id: insight.id, rating: rating)
                await refresh()
                noticeMessage = rating == .inaccurate || rating == .dismissed
                    ? "已记住这类判断不适合你，后续会降低或停止推送。"
                    : "反馈已记录，Recall 会据此调整后续判断。"
            } catch {
                recordError(error, source: "Insights", message: "保存洞察反馈失败")
            }
        }
    }

    /// Retired: 30-second background 14-dimension persona polling is disabled.
    func refreshPersonaProfileIfNeeded() {
        personaProfileTimer?.invalidate()
        personaProfileTimer = nil
    }

    enum PersonaProfileAction {
        case enabled(Bool), personalizes(Bool), retry, rebuild, clear, reject(Set<UUID>), keep(PersonaDimension)
        case keepPattern(ContextualPersonaPattern)
        case confirmCandidate(AboutMeCandidate, String?)
        case confirmCandidates([AboutMeCandidate])
        case dismissCandidate(AboutMeCandidate)
        case dismissCandidates([AboutMeCandidate])
        case restoreCandidates
    }
    @discardableResult
    func updatePersonaProfile(_ action: PersonaProfileAction) async -> Bool {
        guard !isUpdatingPersonaProfile else { return false }
        isUpdatingPersonaProfile = true
        defer { isUpdatingPersonaProfile = false; refreshPersonaProfileIfNeeded() }
        if let worker = personaProfileTask { worker.cancel(); await worker.value }
        do {
            var batchNote: String?
            switch action {
            case .enabled(let enabled): try await store.setPersonaProfileEnabled(enabled)
            case .personalizes(let enabled): try await store.setPersonaPersonalization(enabled)
            case .retry: try await store.retryPersonaRefresh()
            case .rebuild: try await store.clearPersonaProfile(rebuild: true)
            case .clear: try await store.clearPersonaProfile()
            case .reject(let ids): try await store.rejectPersonaEvidence(ids)
            case .keep(let dimension):
                guard try await store.keepPersonaTraitAsPreference(dimension) != nil else { return false }
            case .keepPattern(let pattern):
                guard try await store.keepContextualPattern(pattern) != nil else { return false }
            case .confirmCandidate(let candidate, let custom):
                _ = try await store.confirmAboutMeCandidate(candidate, customContent: custom)
            case .confirmCandidates(let list):
                var saved = 0
                var failed = false
                for candidate in list {
                    do {
                        _ = try await store.confirmAboutMeCandidate(candidate)
                        saved += 1
                    } catch {
                        failed = true
                        if saved == 0 { throw error }
                        break
                    }
                }
                batchNote = failed
                    ? RecallLocalization.both("已记住 \(saved) 条，其余未能保存，请重试。", "Remembered \(saved). The rest could not be saved. Try again.")
                    : RecallLocalization.both("已记住 \(saved) 条，后续提问和回顾会结合这些内容。", "Remembered \(saved). Future answers and reviews will use them.")
            case .dismissCandidate(let candidate):
                try await store.dismissAboutMeCandidate(candidate)
            case .dismissCandidates(let list):
                var dismissed = 0
                var failed = false
                for candidate in list {
                    do {
                        try await store.dismissAboutMeCandidate(candidate)
                        dismissed += 1
                    } catch {
                        failed = true
                        if dismissed == 0 { throw error }
                        break
                    }
                }
                batchNote = failed
                    ? RecallLocalization.both("已忽略 \(dismissed) 条，其余未能忽略，请重试。", "Dismissed \(dismissed). The rest could not be dismissed. Try again.")
                    : RecallLocalization.both("已忽略 \(dismissed) 条发现，可在右上角菜单恢复。", "Dismissed \(dismissed). Restore them from the menu if needed.")
            case .restoreCandidates:
                try await store.restoreDismissedAboutMeCandidates()
            }
            state = await store.snapshot()
            switch action {
            case .keep, .keepPattern, .confirmCandidate:
                rebuildMatterFiles()
                noticeMessage = RecallLocalization.both("已记入「关于我」，后续相关提问和回顾会主动结合。", "Saved to About Me for relevant future answers and reviews.")
            case .confirmCandidates:
                rebuildMatterFiles()
                noticeMessage = batchNote
            case .dismissCandidate:
                noticeMessage = RecallLocalization.both("已忽略这条发现，可在右上角菜单恢复。", "Dismissed. You can restore dismissed discoveries from the menu.")
            case .dismissCandidates:
                noticeMessage = batchNote
            case .restoreCandidates:
                noticeMessage = RecallLocalization.both("已恢复之前忽略的发现候选。", "Restored previously dismissed discoveries.")
            default:
                break
            }
            return true
        } catch {
            recordError(error, source: "PersonaProfile", message: "保存行为观察设置失败")
            noticeMessage = RecallLocalization.both("保存失败，原有观察和设置已保留，请重试。", "Couldn't save. Your previous observations and settings were kept. Try again.")
            return false
        }
    }

    func dismissPersonaTrait(_ dimension: PersonaDimension) {
        Task {
            do {
                try await store.dismissPersonaTrait(dimension)
                state = await store.snapshot()
                noticeMessage = RecallLocalization.both("已停止根据“\(RecallLocalization.text(dimension.title))”推断你的特征。", "Recall will stop using “\(RecallLocalization.text(dimension.title))” to judge you.")
            } catch {
                recordError(error, source: "PersonaProfile", message: "更新个人特征失败")
            }
        }
    }

    func resumePersonaTrait(_ dimension: PersonaDimension) {
        Task {
            do {
                try await store.resumePersonaTrait(dimension)
                state = await store.snapshot()
            } catch {
                recordError(error, source: "PersonaProfile", message: "更新个人特征失败")
            }
        }
    }

    func reviewUserMemory(_ memory: UserMemory, status: MemoryReviewStatus) {
        Task {
            do {
                try await store.reviewUserMemory(id: memory.id, status: status)
                await refresh()
                noticeMessage = status == .confirmed ? "这条认识已加入长期用户档案。" : "这条认识已否定，不会用于后续个性化。"
            } catch {
                recordError(error, source: "Memory", message: "保存用户记忆反馈失败")
            }
        }
    }

    func updateLearnedRoutine(_ routine: LearnedRoutine, status: LearnedRoutineStatus) {
        Task {
            do {
                try await store.updateRoutine(id: routine.id, status: status)
                await refresh()
                noticeMessage = status == .enabled
                    ? "已启用该个人规则；它只会提出建议或提醒候选，不会自动执行外部动作。"
                    : "已忽略该个人规则。"
            } catch {
                recordError(error, source: "Routines", message: "更新个人规则失败")
            }
        }
    }

    var isDailyReviewModelAvailable: Bool {
        dailyReviewResponderOverride != nil || dailySummaryResponder() != nil
    }

    func dailySummaryResponder() -> (any LLMResponding)? {
        guard state.privacy.cloudUseEnabled, state.llmConfiguration.provider != .localOnly, state.llmConfiguration.hasCredential else { return nil }
        return try? ModelResponderFactory.make(configuration: state.llmConfiguration)
    }

    private func eligibleDailyReviewRecordDays(in targetState: RecallState, calendar: Calendar = .current) -> Set<Date> {
        let invalid = Set(targetState.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let excluded = targetState.privacy.excludedBundleIdentifiers
        var days = Set<Date>()
        for capture in targetState.captures {
            guard !invalid.contains(capture.id),
                  !excluded.contains(capture.sourceBundleIdentifier ?? ""),
                  capture.eventTemplate != .dailyReview,
                  capture.memoryDirective == nil,
                  capture.isMemoryEvidenceArchive != true else { continue }
            let body = capture.correctedText ?? capture.ocrText
            let hasBody = body.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            let hasNote = capture.userNote?.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
            guard hasBody || hasNote else { continue }
            days.insert(calendar.startOfDay(for: capture.createdAt))
        }
        return days
    }

    private func scheduleTransientDailyRetry(after delay: TimeInterval) {
        scheduledDailyRetryTimer?.invalidate()
        scheduledDailyRetryTimer = Timer.scheduledTimer(withTimeInterval: max(delay, 1), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.generateMissedDailySummaryIfNeeded()
            }
        }
    }

    private func armDailySummaryTimer() {
        dailySummaryTimer?.invalidate()
        dailySummaryTimer = nil
        let settings = state.dailySummarySettings
        guard settings.isEnabled else { return }

        let calendar = Calendar.current
        let now = Date.now
        var nextTrigger = settings.triggerDate(on: now, calendar: calendar)
        if nextTrigger <= now {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            nextTrigger = settings.triggerDate(on: tomorrow, calendar: calendar)
        }
        // +0.25s ensures wall-clock time has crossed `nextTrigger` when Timer fires slightly early.
        let interval = max(nextTrigger.timeIntervalSince(now) + 0.25, 1)
        dailySummaryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = Date.now
                let targetDay: Date
                if self.state.dailySummarySettings.resolvedTargetDay == .sameDay {
                    targetDay = now
                } else {
                    targetDay = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
                }
                self.armDailySummaryTimer()
                self.generateScheduledDailyReview(on: targetDay)
            }
        }
    }

    func generateScheduledDailyReview(on day: Date) {
        enqueueDailyReviews([day], reason: .scheduled)
    }

    func generateMissedDailySummaryIfNeeded() {
        let settings = state.dailySummarySettings
        guard settings.isEnabled, !isGeneratingDailySummary, !isDailyReviewBackfillPaused else { return }
        let now = Date.now
        let calendar = Calendar.current
        let capturedDays = eligibleDailyReviewRecordDays(in: state, calendar: calendar)
        let startOffset = settings.resolvedTargetDay == .sameDay ? 0 : 1
        let refreshMaxOffset = startOffset + DailySummarySettings.automaticRefreshLookbackDays - 1
        let offsets = Array(startOffset...DailySummarySettings.automaticLookbackDays)
        let dueDays = offsets.compactMap { offset -> Date? in
            guard let candidate = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let day = calendar.startOfDay(for: candidate)
            guard now >= settings.scheduledTriggerDate(forTargetDay: day, calendar: calendar) else { return nil }
            guard capturedDays.contains(day) else { return nil }
            if state.dailyReview(on: day, calendar: calendar) != nil, offset > refreshMaxOffset {
                return nil
            }
            guard canGenerateDailyReview(on: day, reason: .scheduled) else { return nil }
            return day
        }
        enqueueDailyReviews(dueDays, reason: .scheduled)
    }

    private func dailySummaryTimeText(_ settings: DailySummarySettings) -> String {
        String(format: "%02d:%02d", settings.hour, settings.minute)
    }

    func clearAllData() {
        guard !isClearingAllData else { return }
        isClearingAllData = true
        stopChat()
        cancelDailyReview()
        wakeRefreshTask?.cancel()
        scheduledDailyRetryTimer?.invalidate()
        scheduledDailyRetryTimer = nil
        scheduledDailyTransientRetries.removeAll()
        scheduledDailyRetryAfter.removeAll()
        clearQueuedWeeklyReviews()
        cancelWeeklyReview()
        cancelReminderDiscovery()
        captureUnderstandingTask?.cancel()
        summaryFeedbackTask?.cancel()
        memoryMaintenanceTask?.cancel()
        topicReviewTask?.cancel()
        Task {
            defer { isClearingAllData = false }
            do {
                let reminders = state.reminders
                try await store.clearAllMemoryData()
                await PeriodReviewFromDaily.discardRetryCheckpoints()
                notificationScheduler.cancelAll(reminders)
                await cleanupExpiredRecentlyDeleted()
                await refresh()
                deletionUndoNotice = nil
                noticeMessage = pendingFileCleanupCount == 0
                    ? RecallLocalization.both("已删除全部本地记忆记录和应用管理的备份。", "Local memory and app-managed backups have been cleared.")
                    : RecallLocalization.both("记忆已移除，仍有文件待清理。将自动重试，也可在设置中重试。", "Memory is removed. Some files still need cleanup; Recall will retry. You can also retry in Settings.")
            } catch { recordError(error, source: "Data", message: "清除本地数据失败") }
        }
    }
}

