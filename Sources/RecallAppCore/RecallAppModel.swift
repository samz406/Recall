import Foundation
import RecallKit
import SwiftUI
import AppKit

package enum ReminderDiscoveryStatus: Equatable {
    case idle
    case searching(eligibleRecordCount: Int, analyzingRecordCount: Int)
    case completed(eligibleRecordCount: Int, analyzedRecordCount: Int, discoveredCount: Int, completedAt: Date)
    case unavailable(String), failed(String), cancelled(String), partial(String)
}

package extension Notification.Name {
    static let recallOpenAsk = Notification.Name("im.recall.app.open-ask")
    static let recallReminderAction = Notification.Name("im.recall.app.reminder-action")
    static let recallOpenReminders = Notification.Name("im.recall.app.open-reminders")
    static let recallOpenWeeklyReview = Notification.Name("im.recall.app.open-weekly-review")
    static let recallOpenDailyReview = Notification.Name("im.recall.app.open-daily-review")
}

@MainActor
package final class RecallAppModel: ObservableObject {
    struct TodayOverviewSnapshot: Sendable {
        let signal: CognitiveSignal?
        let weeklyCount: Int
        let recent: [CaptureRecord]
        let overviewData: LocalBriefing.TodayOverviewData
        let proposedReminders: [ReminderCandidate]
        let latestSummary: DailySummary?
    }

    struct TodayOverviewCacheKey: Equatable, Sendable {
        let sourceRevision: UInt64
        let timeZone: String
        let inputsRevision: UInt64
        let minuteBucket: Int
        let language: String
    }

    package struct QueuedWeeklyReview: Identifiable, Equatable {
        package var id: String { versionKey }
        package var versionKey: String { WeeklyReport.versionKey(period: period, template: template, scope: scope) }
        var presentationKey: String { originalVersionKey ?? versionKey }
        package let period: ReviewPeriod
        package let template: ReviewTemplate
        package let scope: ReviewScope
        package let replacing: UUID?
        package let isRetry: Bool
        var requiredReportID: UUID?
        var backfillDays: Set<Date>?
        var fillsCurrentGaps = false
        var originalVersionKey: String?
    }

    /// A period review the user asked for once the listed daily reviews exist.
    package struct PendingPeriodReview {
        package let period: ReviewPeriod
        package let template: ReviewTemplate
        package let scope: ReviewScope
        package let days: Set<Date>
        package var replacing: UUID? = nil
        package var schedule: ReviewSchedule? = nil
        var requiredReportID: UUID? = nil
        var versionKey: String { WeeklyReport.versionKey(period: period, template: template, scope: scope) }
        var originalVersionKey: String?
        var presentationKey: String { originalVersionKey ?? versionKey }
    }

    struct WeeklyReviewDraft {
        let period: ReviewPeriod
        let template: ReviewTemplate
        let scope: ReviewScope
        var versionKey: String { WeeklyReport.versionKey(period: period, template: template, scope: scope) }
    }

    package struct PendingChatContinuation: Equatable {
        package let sessionID: UUID
        package let assistantMessageID: UUID
        package let days: Set<Date>
    }

    // MARK: - Domain Controllers (@Observable)

    package let chatController: ChatSessionController
    package let reviewOrchestrator: ReviewOrchestrator
    package let reminderCoordinator: ReminderCoordinator
    package let maintenanceCoordinator: MaintenanceAndCaptureCoordinator

    // MARK: - Core Archive Projection & Cross-Page Navigation

    @Published package var state = RecallState() {
        didSet {
            cachedOfflineDay = nil
            if oldValue.messages != state.messages { cachedChatHistory = nil }
            let capturesChanged = oldValue.captures != state.captures
            if capturesChanged || oldValue.workflow.linkedTopics != state.workflow.linkedTopics ||
                oldValue.topicRegistry != state.topicRegistry || oldValue.topicGroups != state.topicGroups ||
                oldValue.matterCorrections != state.matterCorrections || oldValue.privacy != state.privacy {
                cachedReferenceIDs = nil
            }
            timelineWorkspace.update(captures: state.captures)
            chatSources.update(state)
            globalSearch.update(state, matters: matterFiles)
            let sourcesChanged = state.hasVisibleMemoryInputsChanged(from: oldValue, includeTodayChoices: false)
            if sourcesChanged {
                if cachedTodayOverview != nil { cachedTodayOverview = nil }
                todaySourceRevision &+= 1
                echoWorker?.cancel()
                echoWorker = nil
            }
            if sourcesChanged || state.todayChoicesChanged(from: oldValue) {
                todayInputsRevision &+= 1
                cachedDossier = nil
            }
            if capturesChanged || oldValue.dailySummaries != state.dailySummaries ||
                oldValue.privacy.excludedBundleIdentifiers != state.privacy.excludedBundleIdentifiers {
                cachedPendingScreens = nil
            }
            let remindersChanged = oldValue.reminders != state.reminders
            if capturesChanged || remindersChanged {
                cachedReminderLists = nil
            }
            if capturesChanged {
                cachedChatApps = nil
                cachedCapturesByID = nil
                if let source = sourceToOpen, !state.captures.contains(where: { $0.id == source.id }) {
                    sourceToOpen = nil
                }
            }
            if oldValue.topicReviews != state.topicReviews || oldValue.topicRegistry != state.topicRegistry
                || oldValue.topicGroups != state.topicGroups {
                mattersRevision &+= 1
                cachedTopicCardSummaries.removeAll()
                cachedTopicReviewsByID = nil
                cachedMatterLookup = nil
            }
            if let echo = activeCognitionEcho,
               (capturesChanged || oldValue.privacy != state.privacy
                || oldValue.matterCorrections != state.matterCorrections
                || oldValue.cognition.settings != state.cognition.settings) {
                let allowedIDs = Set(EvidenceAccess.records(state).map(\.id))
                if !state.cognition.settings.isRunningAllowed || !Set(echo.sourceIDs).isSubset(of: allowedIDs) {
                    activeCognitionEcho = nil
                }
            }
            if remindersChanged {
                reminderCoordinator.proposedReminderCount = state.reminders.reduce(into: 0) { count, item in
                    if item.status == .proposed { count += 1 }
                }
                let active = Set(state.reminders.lazy.filter(\.status.needsNotification).map(\.id))
                for old in oldValue.reminders where old.status.needsNotification && !active.contains(old.id) {
                    notificationScheduler.cancel(old)
                }
            }
        }
    }

    package private(set) var todayInputsRevision: UInt64 = 0
    private(set) var mattersRevision: UInt64 = 0
    private(set) var todaySourceRevision: UInt64 = 0
    @Published private(set) var cachedTodayOverview: (key: TodayOverviewCacheKey, snapshot: TodayOverviewSnapshot)?
    @Published var pendingTodayIDs: Set<String> = []
    let reviewPresentationCache = ReviewPresentationCache()
    private var cachedTopicCardSummaries: [String: TopicReading.TopicCardSummary] = [:]
    private var cachedTopicReviewsByID: [String: TopicModelReview]?
    private var cachedMatterLookup: [String: MatterFile]?
    private var cachedCapturesByID: [UUID: CaptureRecord]?
    private var cachedReferenceIDs: [String: [UUID]]?

    func linkReference(_ id: UUID, to topic: String?) async {
        do {
            try await store.linkReference(id, to: topic)
            state = await store.snapshot()
            noticeMessage = RecallLocalization.both("已更新主题关联", "Topic link updated")
        } catch { noticeMessage = error.localizedDescription }
    }

    func referenceIDs(for topic: String) -> [UUID] {
        if cachedReferenceIDs == nil { cachedReferenceIDs = state.referenceIDsByTopic() }
        return cachedReferenceIDs?[state.canonicalTopicID(topic)] ?? []
    }
    // Keep transcript work independent of composer edits and scroll state.
    struct ChatHistory {
        let messages: [ConversationMessage]
        let rows: [(offset: Int, element: ConversationMessage)]
        let questions: Set<String>
        let shiftedTitle: String?
        let lastAssistantID: UUID?
        let hasConversation: Bool

        init(_ all: [ConversationMessage]) {
            let lastID = all.last?.id
            let visible = all.filter {
                $0.role != .system || $0.id == lastID
                    || $0.content.hasPrefix("已将前") || $0.content.hasPrefix("Compacted ")
            }
            messages = visible
            rows = Array(visible.enumerated())
            questions = Set(all.lazy.filter { $0.role == .user }.map {
                $0.content.trimmingCharacters(in: .whitespacesAndNewlines)
            })
            lastAssistantID = visible.last(where: { $0.role == .assistant })?.id
            hasConversation = visible.contains { $0.role != .system }
            if let shift = all.lastIndex(where: { $0.role == .assistant && $0.startedNewTopic == true }) {
                shiftedTitle = all[..<shift].last(where: { $0.role == .user })?.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                shiftedTitle = nil
            }
        }
    }

    private var cachedChatHistory: ChatHistory?
    var chatHistory: ChatHistory {
        if let cachedChatHistory { return cachedChatHistory }
        let history = ChatHistory(state.messages)
        cachedChatHistory = history
        return history
    }

    private var cachedChatApps: [String]?
    private var cachedPendingScreens: (asOf: Date, validThrough: Date, count: Int)?
    private var cachedReminderLists: ReminderPageLists?

    // The tab badge and the history page must share the same grouping and source snapshot.
    var reminderPageLists: ReminderPageLists {
        if let cachedReminderLists, cachedReminderLists.calendar == Calendar.current { return cachedReminderLists }
        let lists = ReminderPageLists(state.reminders, captures: state.captures)
        cachedReminderLists = lists
        return lists
    }

    var chatScopeApps: [String] {
        if let cachedChatApps { return cachedChatApps }
        var counts: [String: Int] = [:]
        for record in state.captures {
            guard let name = record.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            counts[name, default: 0] += 1
        }
        let apps = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(15).map(\.key)
        cachedChatApps = apps
        return apps
    }

    func pendingScreenCount(now: Date = .now) -> Int {
        if let cached = cachedPendingScreens, now >= cached.asOf, now <= cached.validThrough { return cached.count }
        let cutoff = now.addingTimeInterval(-86_400)
        let excluded = state.privacy.excludedBundleIdentifiers
        var pending: [UUID: Date] = [:]
        for record in state.captures where record.createdAt >= cutoff && record.textOrigin == .screenOCR
            && record.understanding == nil && !excluded.contains(record.sourceBundleIdentifier ?? "") {
            pending[record.id] = record.createdAt
        }
        for summary in state.dailySummaries {
            if pending.isEmpty { break }
            for id in summary.sourceCaptureIDs { pending.removeValue(forKey: id) }
        }
        let expiry = pending.values.min()?.addingTimeInterval(86_400) ?? .distantFuture
        cachedPendingScreens = (now, expiry, pending.count)
        return pending.count
    }
    private var lastActiveRefreshAt: Date?
    private var lastRefreshedArchiveRevision: UInt64?

    let isPreview: Bool
    let globalShortcuts = GlobalShortcutService()
    let captureFeedback = CaptureFeedbackPresenter()
    var shortcutConfigurationID: String?
    var isRecordingShortcut = false

    @Published var credentialMaintenanceWarning: String?
    @Published var shortcutsReady = false
    @Published package var openAskRequested = false
    @Published package var pendingChatDraft: String?
    var unsentQuestions: [String: String] = [:]
    var alternateQuestions: [String: [String]] = [:]
    var draftSourceID: UUID?
    var topicBrowserReturn: (search: String, filter: Int, order: String, scope: String, selection: String?, limit: Int, collapsed: Set<UUID>)?
    @Published var startsSeparateDiscussion = false
    enum ReflectionTarget {
        case thread(UUID)
        case judgment(UUID)
        case signal(UUID)
    }
    @Published var pendingReflection: (prompt: String, target: ReflectionTarget)?
    @Published var reflectionChat: (messageID: UUID, target: ReflectionTarget)?
    @Published var reviewsRequested = false
    @Published var openWeeklyComposerRequested = false
    @Published var pendingEvidenceURL: URL?
    @Published var showsOnboarding = false
    @Published var isShowingOnboardingSample = false
    @Published var showsModelConnectionSheet = false
    @Published package var showsTextEntry = false
    @Published var referenceRequest: ReferenceRequest?
    @Published var showsHistoricalRecordSheet = false
    @Published var showsThoughtComposer = false
    @Published var openThinkingTabRequested = false
    @Published var openAboutMeTabRequested = false
    @Published var isRunningCognition = false
    @Published var reentryBriefByTopicID: [String: ReentryBrief] = [:]
    @Published var activeCognitionEcho: CognitionEcho?
    private var echoWorker: Task<CognitionEcho?, Never>?

    func progressSaved(_ record: CaptureRecord, message: String) {
        echoWorker?.cancel()
        noticeMessage = message
        guard state.cognition.settings.isRunningAllowed else { return }
        let input = state
        let worker = Task.detached(priority: .utility) { () -> CognitionEcho? in
            guard !Task.isCancelled else { return nil }
            return CognitionDetectors.instantEcho(for: record, in: input)
        }
        echoWorker = worker
        Task { [weak self] in
            guard let echo = await worker.value, !worker.isCancelled, let self,
                  self.state.cognition.settings.isRunningAllowed else { return }
            if self.noticeMessage == message { self.noticeMessage = nil }
            self.activeCognitionEcho = echo
        }
    }
    var cognitionTask: Task<Void, Never>?
    @Published var addedTodayUndo: ReminderCandidate?
    @Published package var topicActionUndo: TopicActionUndo?
    @Published var todayUndo: TodayUndoNotice?
    @Published var selectedWorkspaceTopicID: String?
    @Published var openMattersSectionRequested = false
    @Published package var lastExternalTarget: CaptureTarget?
    @Published var lastTimeQuery: LastTimeQuery?
    @Published var meetingBriefToShow: MeetingBrief?
    let serviceProvider = RecallServiceProvider()
    let calendarReader: any CalendarReading = EventKitCalendarReader()
    var openMainWindow: (() -> Void)?
    private var targetObserver: NSObjectProtocol?
    private var shortcutWakeObserver: NSObjectProtocol?

    package let timelineWorkspace = TimelineWorkspace()
    package let chatSources = ChatSourcesWorkspace()
    package let globalSearch = GlobalSearchWorkspace()

    @Published package var isLoadingSavedState = true
    private var isFinishingStartup = true
    @Published var navigationRevision = UUID()
    @Published package var destination: MemorySearchDestination? { didSet { navigationRevision = UUID() } }
    @Published package var sourceToOpen: CaptureRecord?
    @Published var reminderDraft: ReminderCandidate?
    @Published package var showsGlobalSearch = false
    @Published var summaryFeedbackTarget: SummaryFeedbackTarget?
    @Published var showsSummaryFeedbackHistory = false
    @Published var showsTaskHistory = false
    @Published package var dailyToOpen: UUID?
    @Published var topicToOpen: String?
    @Published var knowledgeToOpen: UUID?
    @Published var reviewTopicToOpen: String?
    @Published package var weeklyReportToOpen: UUID?
    @Published var foregroundWeeklyReview: WeeklyReviewDraft?

    @Published package private(set) var matterFiles: [MatterFile] = [] {
        didSet {
            todayInputsRevision &+= 1
            todaySourceRevision &+= 1
            mattersRevision &+= 1
            cachedTopicCardSummaries.removeAll()
            cachedDossier = nil
            cachedMatterLookup = nil
            globalSearch.update(state, matters: matterFiles)
        }
    }
    @Published package private(set) var memoryWorkspace: MemoryWorkspaceProjection?
    package var reviewIndex: ReviewWorkspaceIndex { memoryWorkspace?.review ?? ReviewWorkspaceIndex() }
    private let memoryWorkspaceCache = MemoryWorkspaceCache()
    @Published package private(set) var isBuildingMatters = false
    @Published private(set) var matterBuildMessage: String?
    @Published package var completingMatterIDs: Set<String> = []
    @Published var isMergingTopics = false
    @Published package private(set) var dismissingExperienceIDs: Set<String> = []
    private var matterBuildTask: Task<Void, Never>?

    @Published package var noticeMessage: String?
    @Published package var deletionUndoNotice: RecentlyDeletedMemory?
    @Published package private(set) var isRefreshingPersonaProfile = false
    private let personaResponderOverride: (any LLMResponding)?
    @Published private(set) var isUpdatingPersonaProfile = false

    package let storage: RecallStorage
    package let store: FileMemoryStore
    let pipeline: CapturePipeline
    let assistant: MemoryAssistant
    let diagnosticLog: RecallDiagnosticLogStore
    var wakeRefreshTask: Task<Void, Never>?
    private var reminderActionObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?

    // MARK: - Forwarding Properties (Backed by @Observable Controllers, No Global objectWillChange)

    // ChatSessionController
    package var isThinking: Bool {
        get { chatController.streamState.isThinking }
        set { chatController.streamState.isThinking = newValue }
    }
    package var typingMessageContent: String {
        get { chatController.streamState.typingMessageContent }
        set { chatController.streamState.typingMessageContent = newValue }
    }
    var chatStatusMessage: String? {
        get { chatController.chatStatusMessage }
        set { chatController.chatStatusMessage = newValue }
    }
    package var chatScope: MemoryQueryScope {
        get { chatController.chatScope }
        set { chatController.chatScope = newValue }
    }
    package var chatSessions: [ConversationSessionSummary] {
        get { chatController.chatSessions }
        set { chatController.chatSessions = newValue }
    }
    var chatEvidenceCount: Int? {
        get { chatController.chatEvidenceCount }
        set { chatController.chatEvidenceCount = newValue }
    }
    var deletedConversationUndo: DeletedConversationUndoSnapshot? {
        get { chatController.deletedConversationUndo }
        set { chatController.deletedConversationUndo = newValue }
    }
    package var pendingChatContinuation: PendingChatContinuation? {
        get { chatController.pendingChatContinuation }
        set { chatController.pendingChatContinuation = newValue }
    }
    var chatTask: Task<Void, Never>? {
        get { chatController.chatTask }
        set { chatController.chatTask = newValue }
    }
    var chatRequestID: UUID {
        get { chatController.chatRequestID }
        set { chatController.chatRequestID = newValue }
    }
    var chatResponderOverride: (any LLMResponding)? { chatController.chatResponderOverride }

    // ReviewOrchestrator
    package var isGeneratingDailySummary: Bool {
        get { reviewOrchestrator.isGeneratingDailySummary }
        set { reviewOrchestrator.isGeneratingDailySummary = newValue }
    }
    var generatingDailyReviewDay: Date? {
        get { reviewOrchestrator.generatingDailyReviewDay }
        set { reviewOrchestrator.generatingDailyReviewDay = newValue }
    }
    package var isGeneratingWeeklyReview: Bool {
        get { reviewOrchestrator.isGeneratingWeeklyReview }
        set { reviewOrchestrator.isGeneratingWeeklyReview = newValue }
    }
    var runningWeeklyVersionKey: String? {
        get { reviewOrchestrator.runningWeeklyVersionKey }
        set { reviewOrchestrator.runningWeeklyVersionKey = newValue }
    }
    package var queuedWeeklyReviews: [QueuedWeeklyReview] {
        get { reviewOrchestrator.queuedWeeklyReviews }
        set { reviewOrchestrator.queuedWeeklyReviews = newValue }
    }
    package var weeklyReviewMessage: String? {
        get { reviewOrchestrator.weeklyReviewMessage }
        set { reviewOrchestrator.weeklyReviewMessage = newValue }
    }
    package var savingReviewScheduleIDs: Set<UUID> {
        get { reviewOrchestrator.savingReviewScheduleIDs }
        set { reviewOrchestrator.savingReviewScheduleIDs = newValue }
    }
    package var deletingWeeklyReportIDs: Set<UUID> {
        get { reviewOrchestrator.deletingWeeklyReportIDs }
        set { reviewOrchestrator.deletingWeeklyReportIDs = newValue }
    }
    package var generatingTopicID: String? {
        get { reviewOrchestrator.generatingTopicID }
        set { reviewOrchestrator.generatingTopicID = newValue }
    }
    package var pendingPeriodReview: PendingPeriodReview? {
        get { reviewOrchestrator.pendingPeriodReview }
        set { reviewOrchestrator.pendingPeriodReview = newValue }
    }
    package var completingSummaryActionIDs: Set<UUID> {
        get { reviewOrchestrator.completingSummaryActionIDs }
        set { reviewOrchestrator.completingSummaryActionIDs = newValue }
    }
    package var dailyReviewActionMessages: [UUID: String] {
        get { reviewOrchestrator.dailyReviewActionMessages }
        set { reviewOrchestrator.dailyReviewActionMessages = newValue }
    }
    var automaticTopicSummaryBudget: Int {
        get { reviewOrchestrator.automaticTopicSummaryBudget }
        set { reviewOrchestrator.automaticTopicSummaryBudget = newValue }
    }
    var topicReviewResponderOverride: (any LLMResponding)? { reviewOrchestrator.topicReviewResponderOverride }
    var topicReviewIsAutomatic: Bool {
        get { reviewOrchestrator.topicReviewIsAutomatic }
        set { reviewOrchestrator.topicReviewIsAutomatic = newValue }
    }
    var topicSummaryAttempts: [String: String] {
        get { reviewOrchestrator.topicSummaryAttempts }
        set { reviewOrchestrator.topicSummaryAttempts = newValue }
    }
    var topicReviewTask: Task<Void, Never>? {
        get { reviewOrchestrator.topicReviewTask }
        set { reviewOrchestrator.topicReviewTask = newValue }
    }
    var topicReviewStatusID: UUID? {
        get { reviewOrchestrator.topicReviewStatusID }
        set { reviewOrchestrator.topicReviewStatusID = newValue }
    }
    var weeklyReviewTask: Task<Void, Never>? {
        get { reviewOrchestrator.weeklyReviewTask }
        set { reviewOrchestrator.weeklyReviewTask = newValue }
    }
    var weeklyReviewStatusID: UUID? {
        get { reviewOrchestrator.weeklyReviewStatusID }
        set { reviewOrchestrator.weeklyReviewStatusID = newValue }
    }
    var weeklyReviewMetrics: DailyReviewMetrics? {
        get { reviewOrchestrator.weeklyReviewMetrics }
        set { reviewOrchestrator.weeklyReviewMetrics = newValue }
    }
    var weeklyWakeObserver: NSObjectProtocol? {
        get { reviewOrchestrator.weeklyWakeObserver }
        set { reviewOrchestrator.weeklyWakeObserver = newValue }
    }
    var dailyReviewTask: Task<Void, Never>? {
        get { reviewOrchestrator.dailyReviewTask }
        set { reviewOrchestrator.dailyReviewTask = newValue }
    }
    var dailyReviewResponderOverride: (any LLMResponding)? { reviewOrchestrator.dailyReviewResponderOverride }
    var dailyReviewStatusID: UUID? {
        get { reviewOrchestrator.dailyReviewStatusID }
        set { reviewOrchestrator.dailyReviewStatusID = newValue }
    }
    var dailyReviewBackfillPausedUntil: Date? {
        get { reviewOrchestrator.dailyReviewBackfillPausedUntil }
        set { reviewOrchestrator.dailyReviewBackfillPausedUntil = newValue }
    }
    var isDailyReviewBackfillPaused: Bool { reviewOrchestrator.isDailyReviewBackfillPaused }
    var pendingDailySummaries: [(day: Date, reason: DailySummaryReason)] {
        get { reviewOrchestrator.pendingDailySummaries }
        set { reviewOrchestrator.pendingDailySummaries = newValue }
    }
    var scheduledDailyTransientRetries: [Date: Int] {
        get { reviewOrchestrator.scheduledDailyTransientRetries }
        set { reviewOrchestrator.scheduledDailyTransientRetries = newValue }
    }
    var scheduledDailyRetryAfter: [Date: Date] {
        get { reviewOrchestrator.scheduledDailyRetryAfter }
        set { reviewOrchestrator.scheduledDailyRetryAfter = newValue }
    }
    var attemptedScheduleBackfillTriggers: [UUID: Date] {
        get { reviewOrchestrator.attemptedScheduleBackfillTriggers }
        set { reviewOrchestrator.attemptedScheduleBackfillTriggers = newValue }
    }

    // ReminderCoordinator
    var proposedReminderCount: Int {
        get { reminderCoordinator.proposedReminderCount }
        set { reminderCoordinator.proposedReminderCount = newValue }
    }
    package var reminderDiscoveryStatus: ReminderDiscoveryStatus {
        get { reminderCoordinator.reminderDiscoveryStatus }
        set { reminderCoordinator.reminderDiscoveryStatus = newValue }
    }
    var reminderDiscoveryProgress: ReminderDiscoveryProgress {
        get { reminderCoordinator.reminderDiscoveryProgress }
        set { reminderCoordinator.reminderDiscoveryProgress = newValue }
    }
    var reminderDeliveryStates: [UUID: ReminderDeliveryState] {
        get { reminderCoordinator.reminderDeliveryStates }
        set { reminderCoordinator.reminderDeliveryStates = newValue }
    }
    package var reminderNotificationsAllowed: Bool? {
        get { reminderCoordinator.reminderNotificationsAllowed }
        set { reminderCoordinator.reminderNotificationsAllowed = newValue }
    }
    package var isUpdatingReminderHistory: Bool {
        get { reminderCoordinator.isUpdatingReminderHistory }
        set { reminderCoordinator.isUpdatingReminderHistory = newValue }
    }
    package var completingReminderIDs: Set<UUID> {
        get { reminderCoordinator.completingReminderIDs }
        set { reminderCoordinator.completingReminderIDs = newValue }
    }
    var deliveredOverdueKeys: Set<String> {
        get { reminderCoordinator.deliveredOverdueKeys }
        set { reminderCoordinator.deliveredOverdueKeys = newValue }
    }
    var pendingReminderActions: [(id: UUID, action: String)] {
        get { reminderCoordinator.pendingReminderActions }
        set { reminderCoordinator.pendingReminderActions = newValue }
    }
    var reminderDiscoveryTask: Task<Void, Never>? {
        get { reminderCoordinator.reminderDiscoveryTask }
        set { reminderCoordinator.reminderDiscoveryTask = newValue }
    }
    var reminderDiscoveryRunID: UUID {
        get { reminderCoordinator.reminderDiscoveryRunID }
        set { reminderCoordinator.reminderDiscoveryRunID = newValue }
    }
    var reminderDiscoveryTaskID: UUID? {
        get { reminderCoordinator.reminderDiscoveryTaskID }
        set { reminderCoordinator.reminderDiscoveryTaskID = newValue }
    }
    var notificationScheduler: LocalNotificationScheduler { reminderCoordinator.notificationScheduler }
    var reminderCreationScheduler: any ReminderCreationScheduling { reminderCoordinator.reminderCreationScheduler }

    // MaintenanceAndCaptureCoordinator
    package var isRecording: Bool {
        get { maintenanceCoordinator.isRecording }
        set { maintenanceCoordinator.isRecording = newValue }
    }
    var enterKeyMonitorStatus: GlobalEnterKeyRecorderStatus {
        get { maintenanceCoordinator.enterKeyMonitorStatus }
        set { maintenanceCoordinator.enterKeyMonitorStatus = newValue }
    }
    package var archiveBackupPending: Bool {
        get { maintenanceCoordinator.archiveBackupPending }
        set { maintenanceCoordinator.archiveBackupPending = newValue }
    }
    package var pendingFileCleanupCount: Int {
        get { maintenanceCoordinator.pendingFileCleanupCount }
        set { maintenanceCoordinator.pendingFileCleanupCount = newValue }
    }
    var isClearingAllData: Bool {
        get { maintenanceCoordinator.isClearingAllData }
        set { maintenanceCoordinator.isClearingAllData = newValue }
    }
    var isOrganizingMemory: Bool {
        get { maintenanceCoordinator.isOrganizingMemory }
        set { maintenanceCoordinator.isOrganizingMemory = newValue }
    }
    var memoryMaintenanceMessage: String? {
        get { maintenanceCoordinator.memoryMaintenanceMessage }
        set { maintenanceCoordinator.memoryMaintenanceMessage = newValue }
    }
    package var tasks: [RecallTaskStatus] {
        get { maintenanceCoordinator.tasks }
        set { maintenanceCoordinator.tasks = newValue }
    }
    package var taskRetryActions: [UUID: () -> Void] {
        get { maintenanceCoordinator.taskRetryActions }
        set { maintenanceCoordinator.taskRetryActions = newValue }
    }
    package var diagnosticEntries: [RecallDiagnosticEntry] {
        get { maintenanceCoordinator.diagnosticEntries }
        set { maintenanceCoordinator.diagnosticEntries = newValue }
    }
    var enterKeyRecorder: GlobalEnterKeyRecorder { maintenanceCoordinator.enterKeyRecorder }
    var memoryMaintenanceTask: Task<Void, Never>? {
        get { maintenanceCoordinator.memoryMaintenanceTask }
        set { maintenanceCoordinator.memoryMaintenanceTask = newValue }
    }
    var memoryMaintenanceAfter: Date {
        get { maintenanceCoordinator.memoryMaintenanceAfter }
        set { maintenanceCoordinator.memoryMaintenanceAfter = newValue }
    }
    var recentlyDeletedRetryAfter: Date? {
        get { maintenanceCoordinator.recentlyDeletedRetryAfter }
        set { maintenanceCoordinator.recentlyDeletedRetryAfter = newValue }
    }
    var isPurgingRecentlyDeleted: Bool {
        get { maintenanceCoordinator.isPurgingRecentlyDeleted }
        set { maintenanceCoordinator.isPurgingRecentlyDeleted = newValue }
    }
    var captureUnderstandingTask: Task<Void, Never>? {
        get { maintenanceCoordinator.captureUnderstandingTask }
        set { maintenanceCoordinator.captureUnderstandingTask = newValue }
    }
    var summaryFeedbackTask: Task<Void, Never>? {
        get { maintenanceCoordinator.summaryFeedbackTask }
        set { maintenanceCoordinator.summaryFeedbackTask = newValue }
    }
    var personaProfileTask: Task<Void, Never>? {
        get { maintenanceCoordinator.personaProfileTask }
        set { maintenanceCoordinator.personaProfileTask = newValue }
    }

    package init(
        previewState: RecallState? = nil,
        reminderCreationScheduler: (any ReminderCreationScheduling)? = nil,
        storageOverride: RecallStorage? = nil,
        preloadedStore: FileMemoryStore? = nil,
        dailyReviewResponder: (any LLMResponding)? = nil,
        topicReviewResponder: (any LLMResponding)? = nil,
        personaResponder: (any LLMResponding)? = nil,
        chatResponder: (any LLMResponding)? = nil
    ) throws {
        self.isPreview = previewState != nil
        self.personaResponderOverride = personaResponder
        self.chatController = ChatSessionController(chatResponderOverride: chatResponder)
        self.reviewOrchestrator = ReviewOrchestrator(
            dailyReviewResponderOverride: dailyReviewResponder,
            topicReviewResponderOverride: topicReviewResponder
        )
        self.reminderCoordinator = ReminderCoordinator(reminderCreationScheduler: reminderCreationScheduler)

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
        self.maintenanceCoordinator = MaintenanceAndCaptureCoordinator(diagnosticEntries: diagnosticLog.entries)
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
        maintenanceCoordinator.resignActiveObserver = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.flushRecoveryMirrorIfNeeded() }
        }
        maintenanceCoordinator.willTerminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.flushRecoveryMirrorIfNeeded() }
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
            applyRestoredChatScope(
                topicID: activeChat.topicID,
                recentDays: activeChat.recentDays,
                category: activeChat.category,
                appName: activeChat.appName
            )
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
    }

    private var captureRefreshQueued = false

    /// Publish the committed capture immediately. Do not keep editors open during maintenance.
    func publishSavedCapture() async {
        state = await store.snapshot()
        guard !captureRefreshQueued else { return }
        captureRefreshQueued = true
        Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            self.captureRefreshQueued = false
            await self.refresh()
        }
    }

    package func refresh() async {
        guard !isLoadingSavedState else { return }
        do { try await store.syncDailyReviewReminders() }
        catch { recordError(error, source: "Reminders", message: "从每日回顾更新提醒失败，将重试") }
        do { try await store.maintainReminders() }
        catch { recordError(error, source: "Reminders", message: "整理提醒历史失败，将重试") }
        let storeRev = await store.currentArchiveRevision()
        let storeChanged = lastRefreshedArchiveRevision != storeRev
        if storeChanged {
            state = await store.snapshot()
            lastRefreshedArchiveRevision = storeRev
        }
        let latestSessions = await store.conversationSessions()
        if chatSessions != latestSessions {
            chatSessions = latestSessions
        }
        archiveBackupPending = await store.backupPending
        pendingFileCleanupCount = (state.pendingFileDeletions ?? []).count + (state.pendingRecoveryCleanup == true ? 1 : 0)
        guard !isFinishingStartup else { return }
        automaticTopicSummaryBudget = 3
        if storeChanged || memoryWorkspace == nil {
            rebuildMatterFiles()
        }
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
        if !maintenanceCoordinator.scheduler.isScheduled(.memoryMaintenance) {
            maintenanceCoordinator.scheduler.schedule(id: .memoryMaintenance, interval: 5 * 60, repeats: true) { [weak self] in
                await self?.refresh()
            }
        }
        scheduleIdleRecoveryMirrorRefresh()
        startMemoryMaintenance()
    }


    func organizeMemoryNow() {
        guard !isBuildingMatters, !isOrganizingMemory else { return }
        organizeExistingMatters()
    }

    package func updateMemorySettings(_ settings: MemoryKnowledgeSettings) {
        if topicReviewIsAutomatic && (settings.automaticTopicSummaries != true || !settings.automaticOrganization) { cancelTopicReview() }
        if settings.automaticTopicSummaries == true && state.memoryKnowledgeSettings.automaticTopicSummaries != true { automaticTopicSummaryBudget = 3; topicSummaryAttempts.removeAll() }
        Task {
            do { try await store.updateMemoryKnowledgeSettings(settings); state = await store.snapshot(); scheduleAutomaticTopicReviews() }
            catch { recordError(error, source: "Memory", message: "保存记忆设置失败") }
        }
    }

    package func updateResponsePreferences(_ preferences: ResponseStylePreferences) {
        var settings = state.memoryKnowledgeSettings
        settings.effectiveResponsePreferences = preferences
        updateMemorySettings(settings)
    }

    @Published var lastPersonalMemorySaveResult: PersonalMemorySaveResult?
    @Published package var lastPersonalMemoryValidationMessage: String?

    package func saveMemoryAgreement(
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

    package func retireMemory(_ claim: MemoryClaim) {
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


    func organizeExistingMatters() {
        guard !isBuildingMatters, !isOrganizingMemory else { return }
        matterBuildMessage = nil
        rebuildMatterFiles(announce: true, reorganize: true)
    }

    package func saveManualMatter(_ note: ManualMatterNote) async -> Bool {
        do {
            let savedRecord = try await store.addManualMatter(note)
            state = await store.snapshot()
            rebuildMatterFiles()
            progressSaved(savedRecord, message: RecallLocalization.both("进展已保存。", "Progress saved."))
            return true
        } catch {
            recordError(error, source: "Memory", message: "手动记录事情失败")
            return false
        }
    }

    func clearMatterBuildMessage() {
        matterBuildMessage = nil
    }

    package func rebuildMatterFiles(announce: Bool = false, reorganize: Bool = false) {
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
                if let taskID { finishTask(taskID, state: .failed, message: "整理未完成，可重试", error: error) }
                matterBuildMessage = "这次未能完成重新整理，原始记录仍然保留，请稍后重试。"
                recordError(error, source: "Memory", message: "从原始记录重新整理主题失败")
            }
        }
    }

    func todayOverviewKey(now: Date) -> TodayOverviewCacheKey {
        TodayOverviewCacheKey(
            sourceRevision: todaySourceRevision,
            timeZone: TimeZone.current.identifier,
            inputsRevision: todayInputsRevision,
            minuteBucket: Int(now.timeIntervalSince1970 / 60),
            language: UserDefaults.standard.string(forKey: RecallLocalization.languageKey) ?? "system"
        )
    }

    func prepareTodayOverview(now: Date, key: TodayOverviewCacheKey) async {
        guard key == todayOverviewKey(now: now), cachedTodayOverview?.key != key, !Task.isCancelled else { return }
        let input = state, files = matterFiles
        // A Today-only decision does not invalidate the current minute's evidence or weekly totals.
        let reusable: TodayOverviewSnapshot?
        if let cached = cachedTodayOverview, cached.key.sourceRevision == key.sourceRevision,
           cached.key.minuteBucket == key.minuteBucket, cached.key.language == key.language,
           cached.key.timeZone == key.timeZone {
            reusable = cached.snapshot
        } else {
            reusable = nil
        }
        let worker = Task.detached(priority: .userInitiated) { () throws -> TodayOverviewSnapshot in
            try Task.checkCancellation()
            let data = LocalBriefing.todayOverviewData(in: input, matters: files, now: now)
            try Task.checkCancellation()
            let settings = input.cognition.settings
            let signal: CognitiveSignal?
            if let reusable {
                signal = reusable.signal
            } else {
                signal = settings.enabled && !settings.paused ? ThinkingDigest.selection(in: input, now: now).first : nil
            }
            try Task.checkCancellation()
            let calendar = Calendar.current
            let weekday = calendar.component(.weekday, from: now)
            let wrapWindow = weekday == 7 || weekday == 1 || (weekday == 6 && calendar.component(.hour, from: now) >= 14)
            let week = wrapWindow && reusable == nil ? calendar.dateInterval(of: .weekOfYear, for: now)?.start : nil
            let cutoff = calendar.date(byAdding: .hour, value: -48, to: now) ?? .distantPast
            var weeklyCount = reusable?.weeklyCount ?? 0
            var recent: [CaptureRecord] = []
            if week != nil || data.brief.actionItems.isEmpty {
                for record in input.captures {
                    try Task.checkCancellation()
                    guard record.eventTemplate != .dailyReview, record.memoryDirective == nil,
                          record.isMemoryEvidenceArchive != true,
                          !input.privacy.excludedBundleIdentifiers.contains(record.sourceBundleIdentifier ?? "") else { continue }
                    if let week, record.createdAt >= week, record.createdAt <= now { weeklyCount += 1 }
                    guard data.brief.actionItems.isEmpty, record.createdAt >= cutoff else { continue }
                    if recent.count == 5, let last = recent.last, record.createdAt <= last.createdAt { continue }
                    let index = recent.firstIndex { $0.createdAt < record.createdAt } ?? recent.count
                    recent.insert(record, at: index)
                    if recent.count > 5 { recent.removeLast() }
                }
            }
            return TodayOverviewSnapshot(
                signal: signal, weeklyCount: weeklyCount, recent: recent, overviewData: data,
                proposedReminders: reusable?.proposedReminders ?? ReminderListLocation.proposed(input.reminders),
                latestSummary: input.dailySummaries.first { $0.id == data.reviewID }
            )
        }
        let result = await withTaskCancellationHandler(operation: { try? await worker.value }, onCancel: { worker.cancel() })
        guard let result, !Task.isCancelled, key == todayOverviewKey(now: now) else { return }
        cachedTodayOverview = (key, result)
    }

    // Keep just the open dossier. Typing into the composer must not rescan the archive.
    private var cachedDossier: (id: String, dossier: TopicDossier, links: [TopicMatch.Link])?

    func dossierContext(for file: MatterFile) -> (id: String, dossier: TopicDossier, links: [TopicMatch.Link]) {
        if let cachedDossier, cachedDossier.id == file.id { return cachedDossier }
        let context = (file.id, TopicDossier(file, state: state),
                       TopicMatch.links(for: file, files: matterFiles, state: state))
        cachedDossier = context
        return context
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

    private var cachedOfflineDay: (calendar: Calendar, locale: String, result: LocalBriefing.OfflineDay)?

    func offlineDaySnapshot(_ day: Date) -> LocalBriefing.OfflineDay {
        let calendar = Calendar.current
        let locale = RecallLocalization.locale.identifier
        if let cached = cachedOfflineDay, cached.calendar == calendar, cached.locale == locale,
           calendar.isDate(day, inSameDayAs: cached.result.day) {
            return cached.result
        }
        let result = LocalBriefing.offlineDay(day, in: state, calendar: calendar)
        cachedOfflineDay = (calendar, locale, result)
        return result
    }

    // Deletion and evidence sheets need the live archive even while the workspace refreshes.
    var liveCapturesByID: [UUID: CaptureRecord] {
        if let cachedCapturesByID { return cachedCapturesByID }
        let built = Dictionary(state.captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cachedCapturesByID = built
        return built
    }

    func linkedRecords(_ ids: Set<UUID>) -> [CaptureRecord] {
        guard !ids.isEmpty else { return [] }
        let lookup = liveCapturesByID
        return ids.compactMap { lookup[$0] }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
    }

    func captureRecord(id: UUID) -> CaptureRecord? {
        if let hit = memoryWorkspace?.sources[id] {
            return hit
        }
        return liveCapturesByID[id]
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
        for group in state.topicGroups {
            guard let file = table[group.id] else { continue }
            for id in group.memberIDs {
                table[id] = file
                table[state.canonicalTopicID(id)] = file
            }
        }
        cachedMatterLookup = table
        return table
    }

    func applyTopicMergeInPlace(_ merged: MatterFile, replacing members: Set<String>) {
        matterFiles = (matterFiles.filter { !members.contains($0.id) } + [merged]).sorted {
            $0.latest.date == $1.latest.date ? $0.id < $1.id : $0.latest.date > $1.latest.date
        }
        if let opened = topicToOpen, members.contains(state.canonicalTopicID(opened)) || members.contains(opened) {
            topicToOpen = merged.id
        }
    }

    @discardableResult
    func editTopics(_ edit: TopicEdit) async -> Bool {
        do {
            try await store.editTopics(edit)
            state = await store.snapshot()
            switch edit {
            case .move, .undoMoves:
                reentryBriefByTopicID.removeAll()
                rebuildMatterFiles()
            default: break
            }
            return true
        } catch {
            recordError(error, source: "Memory", message: "未能保存主题调整，请检查记录是否更新或跨越了工作与个人分类")
            return false
        }
    }

    func createProject(named name: String, moving file: MatterFile?) async {
        _ = await organizeProject(.named(name), files: file.map { [$0] } ?? [])
    }

    func assignProject(_ projectID: String?, to file: MatterFile) async {
        let destination = projectID.map(FileMemoryStore.ProjectDestination.existing) ?? .ungrouped
        _ = await organizeProject(destination, files: [file])
    }

    func organizeProject(_ destination: FileMemoryStore.ProjectDestination, files: [MatterFile]) async -> Bool {
        do {
            let result = try await store.organizeProject(destination, topicIDs: files.map(\.id))
            // The list groups by registry. No event, completion or source index changed.
            state = result.state
            if let project = result.project {
                noticeMessage = files.isEmpty
                    ? RecallLocalization.both("已创建项目“\(project.title)”。", "Created project “\(project.title)”.")
                    : RecallLocalization.both("已归入项目“\(project.title)”。", "Moved to project “\(project.title)”.")
            } else {
                noticeMessage = RecallLocalization.both("已从项目中移出。", "Removed from project.")
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            recordError(error, source: "Memory", message: "项目调整未保存，请重新核对所选主题和目标项目")
            return false
        }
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

    package func completeMatter(_ file: MatterFile) async -> Bool {
        guard let current = matterFiles.first(where: { $0.id == file.id }),
              TopicListPresentation.lifecycle(for: current, registry: state.topicRegistry) != .done,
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
                } else if correction.kind == .completed {
                    noticeMessage = RecallLocalization.both("已标记为完成。", "Marked as done.")
                } else {
                    noticeMessage = "已更正；原始记录仍然保留。"
                }
            } catch { recordError(error, source: "Memory", message: "保存纠错失败") }
        }
    }

    /// Marks one daily-review result as done. It reuses the source-level "done" correction, so the weekly
    /// review, reminders and the Today overview agree with the page. Nothing is regenerated.
    func markDailyItemDone(_ item: DailySummaryItem) {
        let live = Set(state.captures.map(\.id))
        let sources = item.evidenceIDs.filter(live.contains)
        guard !sources.isEmpty else {
            noticeMessage = RecallLocalization.both("来源记录已变化，无法标记。", "The source records changed, so this cannot be marked.")
            return
        }
        correctMatter(MatterCorrection(evidenceIDs: sources, kind: .completed))
    }

    /// Takes back a manual "done". Several corrections can cover one item, so all of them are removed.
    func undoDailyItemDone(_ corrections: [MatterCorrection]) {
        for correction in corrections { removeMatterCorrection(correction.id) }
        noticeMessage = RecallLocalization.both("已改回未完成。", "Marked as not done.")
    }

    package func removeMatterCorrection(_ id: UUID) {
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

    package func dismissExperience(_ hint: ExperienceHint) {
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
    package func refreshPersonaProfileIfNeeded() {
        maintenanceCoordinator.scheduler.cancel(id: .personaProfile)
    }

    package enum PersonaProfileAction {
        case enabled(Bool), personalizes(Bool), retry, rebuild, clear, reject(Set<UUID>), keep(PersonaDimension)
        case keepPattern(ContextualPersonaPattern)
        case confirmCandidate(AboutMeCandidate, String?)
        case confirmCandidates([AboutMeCandidate])
        case dismissCandidate(AboutMeCandidate)
        case dismissCandidates([AboutMeCandidate])
        case restoreCandidates
    }
    @discardableResult
    package func updatePersonaProfile(_ action: PersonaProfileAction) async -> Bool {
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

}
