import Foundation

public enum RecallStorageError: LocalizedError {
    case missingApplicationSupportDirectory

    public var errorDescription: String? {
        switch self {
        case .missingApplicationSupportDirectory: "无法定位应用支持目录。"
        }
    }
}

public struct RecallStorage: Sendable {
    public let rootURL: URL
    public let screenshotsURL: URL
    public let recentlyDeletedScreenshotsURL: URL
    public let primaryDatabaseURL: URL
    public let stateURL: URL
    public let intelligenceDatabaseURL: URL
    public let reviewSchedulesURL: URL
    public let conversationURL: URL
    public let legacyMigrationDirectoryURL: URL

    public init(fileManager: FileManager = .default) throws {
        guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw RecallStorageError.missingApplicationSupportDirectory
        }
        rootURL = appSupport.appendingPathComponent("Recall", isDirectory: true)
        screenshotsURL = rootURL.appendingPathComponent("Screenshots", isDirectory: true)
        recentlyDeletedScreenshotsURL = rootURL.appendingPathComponent("Recently Deleted/Screenshots", isDirectory: true)
        primaryDatabaseURL = rootURL.appendingPathComponent("recall.sqlite")
        stateURL = rootURL.appendingPathComponent("recall-state.json")
        intelligenceDatabaseURL = rootURL.appendingPathComponent("recall-intelligence.sqlite")
        reviewSchedulesURL = rootURL.appendingPathComponent("review-schedules.json")
        conversationURL = rootURL.appendingPathComponent("conversation.json")
        legacyMigrationDirectoryURL = rootURL.appendingPathComponent("Recovery/pre-sqlite-migration", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
        try fileManager.createDirectory(at: screenshotsURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(at: recentlyDeletedScreenshotsURL, withIntermediateDirectories: true)
    }

    public init(rootURL: URL, fileManager: FileManager = .default) throws {
        self.rootURL = rootURL
        screenshotsURL = rootURL.appendingPathComponent("Screenshots", isDirectory: true)
        recentlyDeletedScreenshotsURL = rootURL.appendingPathComponent("Recently Deleted/Screenshots", isDirectory: true)
        primaryDatabaseURL = rootURL.appendingPathComponent("recall.sqlite")
        stateURL = rootURL.appendingPathComponent("recall-state.json")
        intelligenceDatabaseURL = rootURL.appendingPathComponent("recall-intelligence.sqlite")
        reviewSchedulesURL = rootURL.appendingPathComponent("review-schedules.json")
        conversationURL = rootURL.appendingPathComponent("conversation.json")
        legacyMigrationDirectoryURL = rootURL.appendingPathComponent("Recovery/pre-sqlite-migration", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
        try fileManager.createDirectory(at: screenshotsURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(at: recentlyDeletedScreenshotsURL, withIntermediateDirectories: true)
    }

    public func saveScreenshot(_ data: Data, captureID: UUID, fileManager: FileManager = .default) throws -> String {
        let filename = "\(captureID.uuidString.lowercased()).png"
        let destination = screenshotsURL.appendingPathComponent(filename)
        try data.write(to: destination, options: .atomic)
        return "Screenshots/\(filename)"
    }

    public func screenshotURL(relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath)
    }

    public func deleteScreenshot(relativePath: String, fileManager: FileManager = .default) throws {
        let url = screenshotURL(relativePath: relativePath)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    public func moveScreenshotToRecentlyDeleted(relativePath: String, fileManager: FileManager = .default) throws {
        let source = screenshotURL(relativePath: relativePath)
        guard fileManager.fileExists(atPath: source.path) else { return }
        let destination = recentlyDeletedScreenshotsURL.appendingPathComponent(source.lastPathComponent)
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: source, to: destination)
    }

    public func restoreScreenshot(relativePath: String, fileManager: FileManager = .default) throws {
        let destination = screenshotURL(relativePath: relativePath)
        let source = recentlyDeletedScreenshotsURL.appendingPathComponent(destination.lastPathComponent)
        guard fileManager.fileExists(atPath: source.path) else { return }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: source, to: destination)
    }

    public func permanentlyDeleteRecentlyDeletedScreenshot(relativePath: String, fileManager: FileManager = .default) throws {
        let filename = screenshotURL(relativePath: relativePath).lastPathComponent
        let url = recentlyDeletedScreenshotsURL.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }
}

public struct RecallState: Codable, Sendable {
    public var dataGeneration: UUID? = nil
    public var pendingFileDeletions: [String]? = nil
    public var pendingRecoveryCleanup: Bool? = nil
    public var schemaVersion = 2
    public var workflow = WorkflowSettings()
    public var rules: [EventRule]
    public var captures: [CaptureRecord]
    public var messages: [ConversationMessage]
    public var reminders: [ReminderCandidate]
    public var reminderDiscoveryCheckpoint: ReminderDiscoveryCheckpoint
    public var reminderLearningProfile: ReminderLearningProfile
    public var dailySummaries: [DailySummary]
    public var dailySummarySettings: DailySummarySettings
    public var weeklyReports: [WeeklyReport]
    public var reviewTemplates: [ReviewTemplate]
    public var reviewSchedules: [ReviewSchedule]
    public var reviewCategories: [String: ReviewCategory]
    public var privacy: PrivacySettings
    public var llmConfiguration: LLMConfiguration
    public var conversationSummary: String?
    public var conversationSummaryCoveredMessageCount: Int?
    public var episodes: [WorkEpisode]
    public var projects: [ProjectState]
    public var userMemories: [UserMemory]
    public var insights: [PersonalInsight]
    public var insightFeedback: [InsightFeedback]
    public var learnedRoutines: [LearnedRoutine]
    public var recentlyDeletedMemories: [RecentlyDeletedMemory]
    public var memorySuppressionRules: [MemorySuppressionRule]
    public var matterCorrections: [MatterCorrection]
    public var topicReviews: [TopicModelReview] = []
    public var understandingJobs: [CaptureUnderstandingJob] = []
    public var understandingSettings = CaptureUnderstandingSettings()
    public var dailyReviewCheckpoints: [DailyReviewCheckpoint] = []
    public var pendingDailyReviewMaintenance: [UUID] = []
    public var dailyReviewAttemptedDays: [Date] = []
    /// 日期键（yyyy-MM-dd）→ 已针对该定时触发点尝试过「已有回顾增量刷新」的触发时间。
    /// 防止对同一批新增记录在失败或重启后反复自动重跑。
    public var dailyReviewScheduledRefreshTriggers: [String: Date] = [:]
    public var summaryFeedback: [SummaryFeedback] = []
    public var summaryFeedbackSettings = SummaryFeedbackSettings()
    public var chatFeedbackProfile = ChatFeedbackProfile()
    public var topicGroups: [MemoryTopicGroup] = []
    /// 旧主题键 → 规范主题键。用户合并主题后把旧名写进来，换个叫法的新记录仍归到同一主题。
    public var topicAliases: [String: String] = [:]
    /// 主题的稳定身份、别名与生命周期。首次在有每日回顾的存档上启动时自动迁移。
    public var topicRegistry: TopicRegistry = TopicRegistry()
    public var dismissedExperienceIDs: [String]
    public var experienceHintsEnabled: Bool
    public var memoryKnowledge: MemoryKnowledge
    public var memoryKnowledgeSettings: MemoryKnowledgeSettings
    public var pendingPersonaRefresh: [UUID] = []
    public var personaTraitObservations: [PersonaTraitObservation] = []
    public var personaTraits: [PersonaTraitState] = []
    public var dismissedPersonaDimensions: [PersonaDimension] = []
    public var personaProfileSettings = PersonaProfileSettings()
    public var personaRefreshJobs: [PersonaRefreshJob] = []
    public var personaProfileRevision = UUID()
    public var personaProfileVersion = 0
    public var rejectedPersonaEvidence: [String] = []
    /// Outcome and duration only, newest last, capped. No review text or error detail.
    public var reviewAttemptMetrics: [ReviewAttemptMetric] = []
    public var attentionSettings = AttentionSettings()
    var todayDecisions: [String: TodayDecision] = [:]
    var dismissedTodayHints: [String: TodayHintDismissal] = [:]
    /// Proactive notices that went past the daily budget wait here instead of interrupting.
    public var attentionInbox: [AttentionNotice] = []
    public var meetingBriefSettings = MeetingBriefSettings()
    public var cognition = CognitionState()
    public static let currentAboutMeCleanResetVersion = 1
    public var aboutMeCleanResetVersion: Int? = RecallState.currentAboutMeCleanResetVersion

    /// Whether the configured model endpoint is permitted to receive redacted text.
    /// Loopback endpoints (Ollama / LM Studio) never leave this Mac and use `privacy.localModelEnabled`
    /// rather than `privacy.cloudUseEnabled`; remote cloud endpoints always require `privacy.cloudUseEnabled`.
    public var allowsModelTextProcessing: Bool {
        guard llmConfiguration.provider != .localOnly else { return false }
        if llmConfiguration.isLocalEndpoint {
            return privacy.localModelEnabled
        }
        return privacy.cloudUseEnabled
    }

    /// True when a model endpoint is both permitted and has credentials (or is a loopback server).
    public var isModelReady: Bool {
        allowsModelTextProcessing && llmConfiguration.hasCredential
    }

    /// These choices change the Today queue without altering its underlying records.
    package func todayChoicesChanged(from old: RecallState) -> Bool {
        todayDecisions != old.todayDecisions || dismissedTodayHints != old.dismissedTodayHints
    }

    /// Internal worker leases and checkpoints must not invalidate presentation caches.
    package func hasVisibleMemoryInputsChanged(from old: RecallState, includeTodayChoices: Bool = true) -> Bool {
        if captures != old.captures { return true }
        if dailySummaries != old.dailySummaries { return true }
        if weeklyReports != old.weeklyReports { return true }
        if reminders != old.reminders { return true }
        if matterCorrections != old.matterCorrections { return true }
        if summaryFeedback != old.summaryFeedback { return true }
        if topicReviews != old.topicReviews { return true }
        if topicRegistry != old.topicRegistry { return true }
        if topicGroups != old.topicGroups { return true }
        if topicAliases != old.topicAliases { return true }
        if reviewCategories != old.reviewCategories { return true }
        if reviewTemplates != old.reviewTemplates { return true }
        if reviewSchedules != old.reviewSchedules { return true }
        if privacy != old.privacy { return true }
        if llmConfiguration != old.llmConfiguration { return true }
        if rules != old.rules { return true }
        if dailySummarySettings != old.dailySummarySettings { return true }
        if includeTodayChoices && todayChoicesChanged(from: old) { return true }
        if dismissedExperienceIDs != old.dismissedExperienceIDs { return true }
        if experienceHintsEnabled != old.experienceHintsEnabled { return true }
        if memoryKnowledge.claims != old.memoryKnowledge.claims { return true }
        if memoryKnowledge.entities != old.memoryKnowledge.entities { return true }
        if memoryKnowledge.suppressedKeys != old.memoryKnowledge.suppressedKeys { return true }
        if memoryKnowledgeSettings != old.memoryKnowledgeSettings { return true }
        if userMemories != old.userMemories { return true }
        if insights != old.insights { return true }
        if insightFeedback != old.insightFeedback { return true }
        if learnedRoutines != old.learnedRoutines { return true }
        if episodes != old.episodes { return true }
        if projects != old.projects { return true }
        if recentlyDeletedMemories.count != old.recentlyDeletedMemories.count
            || zip(recentlyDeletedMemories, old.recentlyDeletedMemories).contains(where: { $0.id != $1.id }) {
            return true
        }
        if memorySuppressionRules != old.memorySuppressionRules { return true }
        if personaTraits != old.personaTraits { return true }
        if personaTraitObservations != old.personaTraitObservations { return true }
        if dismissedPersonaDimensions != old.dismissedPersonaDimensions { return true }
        if personaProfileSettings != old.personaProfileSettings { return true }
        if cognition.signals != old.cognition.signals || cognition.goalReviewAfter != old.cognition.goalReviewAfter { return true }
        if cognition.threads != old.cognition.threads { return true }
        if cognition.stances != old.cognition.stances { return true }
        if cognition.settings != old.cognition.settings { return true }
        if workflow != old.workflow { return true }
        return false
    }

    public init(
        rules: [EventRule] = EventRule.defaults(),
        captures: [CaptureRecord] = [],
        messages: [ConversationMessage] = [],
        reminders: [ReminderCandidate] = [],
        reminderDiscoveryCheckpoint: ReminderDiscoveryCheckpoint = ReminderDiscoveryCheckpoint(),
        reminderLearningProfile: ReminderLearningProfile = ReminderLearningProfile(),
        dailySummaries: [DailySummary] = [],
        dailySummarySettings: DailySummarySettings = DailySummarySettings(),
        privacy: PrivacySettings = PrivacySettings(),
        llmConfiguration: LLMConfiguration = LLMConfiguration(),
        conversationSummary: String? = nil,
        conversationSummaryCoveredMessageCount: Int? = 0,
        episodes: [WorkEpisode] = [],
        projects: [ProjectState] = [],
        userMemories: [UserMemory] = [],
        insights: [PersonalInsight] = [],
        insightFeedback: [InsightFeedback] = [],
        learnedRoutines: [LearnedRoutine] = [],
        recentlyDeletedMemories: [RecentlyDeletedMemory] = [],
        memorySuppressionRules: [MemorySuppressionRule] = [],
        matterCorrections: [MatterCorrection] = [],
        dismissedExperienceIDs: [String] = [],
        experienceHintsEnabled: Bool = false,
        weeklyReports: [WeeklyReport] = [],
        reviewTemplates: [ReviewTemplate] = [],
        reviewSchedules: [ReviewSchedule] = [],
        reviewCategories: [String: ReviewCategory] = [:],
        memoryKnowledge: MemoryKnowledge = MemoryKnowledge(),
        memoryKnowledgeSettings: MemoryKnowledgeSettings = MemoryKnowledgeSettings()
    ) {
        self.rules = rules
        self.captures = captures
        self.messages = messages
        self.reminders = reminders
        self.reminderDiscoveryCheckpoint = reminderDiscoveryCheckpoint
        self.reminderLearningProfile = reminderLearningProfile
        self.dailySummaries = dailySummaries
        self.dailySummarySettings = dailySummarySettings
        self.privacy = privacy
        self.llmConfiguration = llmConfiguration
        self.conversationSummary = conversationSummary
        self.conversationSummaryCoveredMessageCount = conversationSummaryCoveredMessageCount
        self.episodes = episodes
        self.projects = projects
        self.userMemories = userMemories
        self.insights = insights
        self.insightFeedback = insightFeedback
        self.learnedRoutines = learnedRoutines
        self.recentlyDeletedMemories = recentlyDeletedMemories
        self.memorySuppressionRules = memorySuppressionRules
        self.matterCorrections = matterCorrections
        self.dismissedExperienceIDs = dismissedExperienceIDs
        self.experienceHintsEnabled = experienceHintsEnabled
        self.weeklyReports = weeklyReports
        self.reviewTemplates = reviewTemplates
        self.reviewSchedules = reviewSchedules
        self.reviewCategories = reviewCategories
        self.memoryKnowledge = memoryKnowledge
        self.memoryKnowledgeSettings = memoryKnowledgeSettings
    }

    private enum CodingKeys: String, CodingKey {
        case dataGeneration, pendingFileDeletions, pendingRecoveryCleanup
        case schemaVersion, workflow
        case topicReviews, understandingJobs, understandingSettings, dailyReviewCheckpoints, pendingDailyReviewMaintenance
        case dailyReviewAttemptedDays, dailyReviewScheduledRefreshTriggers
        case summaryFeedback, summaryFeedbackSettings, chatFeedbackProfile
        case rules, captures, messages, reminders, reminderDiscoveryCheckpoint, reminderLearningProfile, dailySummaries, dailySummarySettings
        case privacy, llmConfiguration, conversationSummary, conversationSummaryCoveredMessageCount
        case weeklyReports, reviewTemplates, reviewSchedules, reviewCategories, memoryKnowledge, memoryKnowledgeSettings
        case episodes, projects, userMemories, insights, insightFeedback, learnedRoutines
        case recentlyDeletedMemories, memorySuppressionRules, matterCorrections, dismissedExperienceIDs, experienceHintsEnabled, topicGroups, topicAliases, topicRegistry
        case pendingPersonaRefresh, personaTraitObservations, personaTraits
        case personaProfileSettings, personaRefreshJobs, personaProfileRevision, personaProfileVersion, rejectedPersonaEvidence
        case dismissedPersonaDimensions
        case todayDecisions, dismissedTodayHints, reviewAttemptMetrics, attentionSettings, attentionInbox, meetingBriefSettings, aboutMeCleanResetVersion
        case cognition
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dataGeneration = try container.decodeIfPresent(UUID.self, forKey: .dataGeneration)
        pendingFileDeletions = try container.decodeIfPresent([String].self, forKey: .pendingFileDeletions)
        pendingRecoveryCleanup = try container.decodeIfPresent(Bool.self, forKey: .pendingRecoveryCleanup)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= 2 else { throw WorkflowError.changed }
        schemaVersion = 2
        workflow = try container.decodeIfPresent(WorkflowSettings.self, forKey: .workflow) ?? WorkflowSettings()
        topicReviews = try container.decodeIfPresent([TopicModelReview].self, forKey: .topicReviews) ?? []
        understandingJobs = try container.decodeIfPresent([CaptureUnderstandingJob].self, forKey: .understandingJobs) ?? []
        understandingSettings = try container.decodeIfPresent(CaptureUnderstandingSettings.self, forKey: .understandingSettings) ?? CaptureUnderstandingSettings()
        dailyReviewCheckpoints = try container.decodeIfPresent([DailyReviewCheckpoint].self, forKey: .dailyReviewCheckpoints) ?? []
        pendingDailyReviewMaintenance = try container.decodeIfPresent([UUID].self, forKey: .pendingDailyReviewMaintenance) ?? []
        dailyReviewAttemptedDays = try container.decodeIfPresent([Date].self, forKey: .dailyReviewAttemptedDays) ?? []
        dailyReviewScheduledRefreshTriggers = try container.decodeIfPresent([String: Date].self, forKey: .dailyReviewScheduledRefreshTriggers) ?? [:]
        summaryFeedback = try container.decodeIfPresent([SummaryFeedback].self, forKey: .summaryFeedback) ?? []
        summaryFeedbackSettings = try container.decodeIfPresent(SummaryFeedbackSettings.self, forKey: .summaryFeedbackSettings) ?? SummaryFeedbackSettings()
        chatFeedbackProfile = try container.decodeIfPresent(ChatFeedbackProfile.self, forKey: .chatFeedbackProfile) ?? ChatFeedbackProfile()
        rules = try container.decodeIfPresent([EventRule].self, forKey: .rules) ?? EventRule.defaults()
        captures = try container.decodeIfPresent([CaptureRecord].self, forKey: .captures) ?? []
        messages = try container.decodeIfPresent([ConversationMessage].self, forKey: .messages) ?? []
        reminders = try container.decodeIfPresent([ReminderCandidate].self, forKey: .reminders) ?? []
        reminderDiscoveryCheckpoint = try container.decodeIfPresent(ReminderDiscoveryCheckpoint.self, forKey: .reminderDiscoveryCheckpoint) ?? ReminderDiscoveryCheckpoint()
        reminderLearningProfile = try container.decodeIfPresent(ReminderLearningProfile.self, forKey: .reminderLearningProfile) ?? ReminderLearningProfile()
        dailySummaries = try container.decodeIfPresent([DailySummary].self, forKey: .dailySummaries) ?? []
        dailySummarySettings = try container.decodeIfPresent(DailySummarySettings.self, forKey: .dailySummarySettings) ?? DailySummarySettings()
        privacy = try container.decodeIfPresent(PrivacySettings.self, forKey: .privacy) ?? PrivacySettings()
        llmConfiguration = try container.decodeIfPresent(LLMConfiguration.self, forKey: .llmConfiguration) ?? LLMConfiguration()
        conversationSummary = try container.decodeIfPresent(String.self, forKey: .conversationSummary)
        conversationSummaryCoveredMessageCount = try container.decodeIfPresent(Int.self, forKey: .conversationSummaryCoveredMessageCount) ?? 0
        episodes = try container.decodeIfPresent([WorkEpisode].self, forKey: .episodes) ?? []
        projects = try container.decodeIfPresent([ProjectState].self, forKey: .projects) ?? []
        userMemories = try container.decodeIfPresent([UserMemory].self, forKey: .userMemories) ?? []
        insights = try container.decodeIfPresent([PersonalInsight].self, forKey: .insights) ?? []
        insightFeedback = try container.decodeIfPresent([InsightFeedback].self, forKey: .insightFeedback) ?? []
        learnedRoutines = try container.decodeIfPresent([LearnedRoutine].self, forKey: .learnedRoutines) ?? []
        recentlyDeletedMemories = try container.decodeIfPresent([RecentlyDeletedMemory].self, forKey: .recentlyDeletedMemories) ?? []
        memorySuppressionRules = try container.decodeIfPresent([MemorySuppressionRule].self, forKey: .memorySuppressionRules) ?? []
        topicGroups = try container.decodeIfPresent([MemoryTopicGroup].self, forKey: .topicGroups) ?? []
        topicAliases = try container.decodeIfPresent([String: String].self, forKey: .topicAliases) ?? [:]
        topicRegistry = try container.decodeIfPresent(TopicRegistry.self, forKey: .topicRegistry) ?? TopicRegistry()
        matterCorrections = try container.decodeIfPresent([MatterCorrection].self, forKey: .matterCorrections) ?? []
        dismissedExperienceIDs = try container.decodeIfPresent([String].self, forKey: .dismissedExperienceIDs) ?? []
        experienceHintsEnabled = try container.decodeIfPresent(Bool.self, forKey: .experienceHintsEnabled) ?? false
        weeklyReports = try container.decodeIfPresent([WeeklyReport].self, forKey: .weeklyReports) ?? []
        reviewTemplates = try container.decodeIfPresent([ReviewTemplate].self, forKey: .reviewTemplates) ?? []
        reviewSchedules = try container.decodeIfPresent([ReviewSchedule].self, forKey: .reviewSchedules) ?? []
        reviewCategories = try container.decodeIfPresent([String: ReviewCategory].self, forKey: .reviewCategories) ?? [:]
        memoryKnowledge = try container.decodeIfPresent(MemoryKnowledge.self, forKey: .memoryKnowledge) ?? MemoryKnowledge()
        memoryKnowledgeSettings = try container.decodeIfPresent(MemoryKnowledgeSettings.self, forKey: .memoryKnowledgeSettings) ?? MemoryKnowledgeSettings()
        pendingPersonaRefresh = try container.decodeIfPresent([UUID].self, forKey: .pendingPersonaRefresh) ?? []
        personaTraitObservations = try container.decodeIfPresent([PersonaTraitObservation].self, forKey: .personaTraitObservations) ?? []
        personaTraits = try container.decodeIfPresent([PersonaTraitState].self, forKey: .personaTraits) ?? []
        personaProfileSettings = try container.decodeIfPresent(PersonaProfileSettings.self, forKey: .personaProfileSettings) ?? PersonaProfileSettings()
        personaRefreshJobs = try container.decodeIfPresent([PersonaRefreshJob].self, forKey: .personaRefreshJobs) ?? []
        personaProfileRevision = try container.decodeIfPresent(UUID.self, forKey: .personaProfileRevision) ?? UUID()
        personaProfileVersion = try container.decodeIfPresent(Int.self, forKey: .personaProfileVersion) ?? 0
        rejectedPersonaEvidence = try container.decodeIfPresent([String].self, forKey: .rejectedPersonaEvidence) ?? []
        dismissedPersonaDimensions = try container.decodeIfPresent([PersonaDimension].self, forKey: .dismissedPersonaDimensions) ?? []
        reviewAttemptMetrics = try container.decodeIfPresent([ReviewAttemptMetric].self, forKey: .reviewAttemptMetrics) ?? []
        attentionSettings = try container.decodeIfPresent(AttentionSettings.self, forKey: .attentionSettings) ?? AttentionSettings()
        todayDecisions = try container.decodeIfPresent([String: TodayDecision].self, forKey: .todayDecisions) ?? [:]
        dismissedTodayHints = try container.decodeIfPresent([String: TodayHintDismissal].self, forKey: .dismissedTodayHints) ?? [:]
        attentionInbox = try container.decodeIfPresent([AttentionNotice].self, forKey: .attentionInbox) ?? []
        meetingBriefSettings = try container.decodeIfPresent(MeetingBriefSettings.self, forKey: .meetingBriefSettings) ?? MeetingBriefSettings()
        aboutMeCleanResetVersion = try container.decodeIfPresent(Int.self, forKey: .aboutMeCleanResetVersion)
        cognition = try container.decodeIfPresent(CognitionState.self, forKey: .cognition) ?? CognitionState()
    }

    /// One-time clean reset of legacy "关于我" synthetic directives, personal claims, and 14-dimension persona
    /// state for archives predating the redesigned personal context module. Never touches real screenshots,
    /// manual matter notes, topics, daily/weekly reviews, or reminders.
    @discardableResult
    public mutating func resetLegacyAboutMeDataIfNeeded() -> Bool {
        guard (aboutMeCleanResetVersion ?? 0) < Self.currentAboutMeCleanResetVersion else { return false }
        aboutMeCleanResetVersion = Self.currentAboutMeCleanResetVersion
        let legacyDirectiveIDs = Set(captures.filter {
            $0.memoryDirective != nil && $0.imageRelativePath == nil && $0.manualMatter == nil
        }.map(\.id))
        if !legacyDirectiveIDs.isEmpty {
            captures.removeAll { legacyDirectiveIDs.contains($0.id) }
            messages.removeAll { $0.role == .assistant && !Set($0.citations).isDisjoint(with: legacyDirectiveIDs) }
        }
        memoryKnowledge.claims.removeAll { $0.kind.isPersonal }
        memoryKnowledge.entities.removeAll { $0.kind == "person" }
        memoryKnowledge.suppressedKeys = []
        memoryKnowledge.ledgerInputStamp = nil
        memoryKnowledgeSettings.disabledClaimKeys = nil
        memoryKnowledgeSettings.responsePreferences = nil
        personaProfileSettings = PersonaProfileSettings()
        personaProfileSettings.enabled = false
        personaTraitObservations = []
        personaTraits = []
        personaRefreshJobs = []
        pendingPersonaRefresh = []
        rejectedPersonaEvidence = []
        dismissedPersonaDimensions = []
        personaProfileRevision = UUID()
        conversationSummary = nil
        return true
    }

    /// Removes broken third-person LLM meta-narration entries (such as "用户将 “33333333” 写入个人背景。")
    /// without touching legitimate personal context or response preferences.
    @discardableResult
    public mutating func pruneCorruptedPersonalDirectivesIfNeeded() -> Bool {
        let corruptedIDs = Set(captures.filter { record in
            guard let directive = record.memoryDirective,
                  directive.scope != .conversation,
                  record.imageRelativePath == nil,
                  record.manualMatter == nil else { return false }
            return AboutMeStatementNormalizer.containsMetaNarration(directive.content, comparedTo: "")
                || directive.content.filter(\.isLetter).isEmpty
        }.map(\.id))
        guard !corruptedIDs.isEmpty else { return false }
        captures.removeAll { corruptedIDs.contains($0.id) }
        messages.removeAll { $0.role == .assistant && !Set($0.citations).isDisjoint(with: corruptedIDs) }
        memoryKnowledge.claims.removeAll { $0.kind.isPersonal && !Set($0.sourceIDs).isDisjoint(with: corruptedIDs) }
        let remainingPersonIDs = Set(memoryKnowledge.claims.filter { $0.kind == .person && $0.usable() }.map(\.subjectID))
        memoryKnowledge.entities.removeAll { $0.kind == "person" && !remainingPersonIDs.contains($0.id) }
        memoryKnowledge.ledgerInputStamp = nil
        conversationSummary = nil
        return true
    }
}

private struct ReviewScheduleSidecar: Codable {
    var reviewSchedules: [ReviewSchedule]
}

public actor FileMemoryStore {
    let storage: RecallStorage
    let credentials: any CredentialStore
    var pendingLegacyCredential: (id: UUID, key: String)?
    public internal(set) var credentialMaintenanceWarning: String?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    var state: RecallState
    var activeDailyReviewDays: Set<Date> = []
    // Runtime identity prevents an in-flight answer from repopulating a cleared session.
    private var conversationID = UUID()
    var archiveStore: SQLiteArchiveStore?
    private var lastCommittedWriteGeneration: Int64 = 0
    var intelligenceIndex: SQLiteIntelligenceIndex?
    private var indexNeedsRebuild = false
    /// Corrected copy reused by 问一问 until a memory write. Chat messages do not clear it.
    var personaRefreshInFlight = false
    var cognitionRefreshInFlight = false
    private var chatAnalysis: RecallState?
    private var startupMaintenancePending = false
    private var committedState: RecallState?
    var archiveRevision: UInt64 = 0
    /// Changes only when the set of captures or their searchable text changes. Chat writes,
    /// reminders and preferences do not bump it, so 问一问 can skip re-comparing every screenshot.
    /// 各作用域的会话消息与上一轮来源，保存在 `recall.sqlite` 的 `conversation_threads` / `conversation_messages` 表中。
    private var conversationArchive = ConversationArchive()
    private var captureDigest: Int?
    private var captureContentRev: UInt64 = 0

    public func captureContentRevision() -> UInt64 { captureContentRev }
    package func currentArchiveRevision() -> UInt64 { archiveRevision }

    private static func computeCaptureDigest(_ captures: [CaptureRecord]) -> Int {
        var hasher = Hasher()
        for capture in captures {
            hasher.combine(capture.id)
            hasher.combine(capture.searchableText)
        }
        return hasher.finalize()
    }

    private func refreshCaptureRevision() -> Bool {
        if let committed = committedState, state.captures == committed.captures {
            return false
        }
        let digest = Self.computeCaptureDigest(state.captures)
        if digest != captureDigest {
            captureDigest = digest
            captureContentRev &+= 1
            return true
        }
        return false
    }
    var backgroundMaintenanceInFlight = false
    private var lastMaintenanceRevision: UInt64?
    public internal(set) var backupPending = false

    public init() throws {
        try self.init(storage: RecallStorage())
    }

    /// Reading, verifying and decoding a large archive must not block the main thread.
    public static func open(storage: RecallStorage, deferMaintenance: Bool = false, credentials: any CredentialStore = KeychainCredentialStore.shared) async throws -> FileMemoryStore {
        try await Task.detached(priority: .userInitiated) {
            try FileMemoryStore(storage: storage, deferMaintenance: deferMaintenance, credentials: credentials)
        }.value
    }

    public init(storage: RecallStorage, deferMaintenance: Bool = false, credentials: any CredentialStore = KeychainCredentialStore.shared) throws {
        self.credentials = credentials
        self.storage = storage
        let indexRebuildMarker = storage.rootURL.appendingPathComponent(".index-needs-rebuild")
        if FileManager.default.fileExists(atPath: indexRebuildMarker.path) {
            Self.removeSQLiteFiles(at: storage.intelligenceDatabaseURL)
            try? FileManager.default.removeItem(at: indexRebuildMarker)
            indexNeedsRebuild = true
        }
        intelligenceIndex = try? SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let fm = FileManager.default
        let primaryExists = fm.fileExists(atPath: storage.primaryDatabaseURL.path)
        let legacyJSONExists = fm.fileExists(atPath: storage.stateURL.path)
            && !SQLiteArchiveMigration.isPlaceholderJSON(at: storage.stateURL)

        var shouldMigrateFromLegacy = false
        if primaryExists {
            do {
                let validation = try SQLiteArchiveStore.validateDatabase(at: storage.primaryDatabaseURL)
                if !validation.migrationCompleted && legacyJSONExists {
                    shouldMigrateFromLegacy = true
                } else if !validation.migrationCompleted {
                    throw ArchiveReliabilityError.invalidArchive
                }
            } catch ArchiveReliabilityError.unsupportedVersion {
                throw ArchiveReliabilityError.unsupportedVersion
            } catch {
                // Corrupt primary DB: never overwrite it; rethrow so recovery UI handles it.
                throw error
            }
        } else if legacyJSONExists {
            shouldMigrateFromLegacy = true
        }

        if primaryExists && !shouldMigrateFromLegacy {
            let db = try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: false)
            let loaded = try db.loadState()
            archiveStore = db
            lastCommittedWriteGeneration = loaded.writeGeneration
            var restoredState = loaded.state
            var loadedConversation = loaded.conversationArchive ?? ConversationArchive()

            // Compatibility: if a legacy conversation.json sidecar exists alongside recall.sqlite,
            // absorb it cleanly (preserving no-evidence citation sanitization) and remove the sidecar.
            var absorbedLegacyConversation = false
            if var sidecar = ConversationStore.readArchive(from: storage.conversationURL, decoder: decoder) {
                let active = sidecar.ensureActiveThread()
                loadedConversation = sidecar
                restoredState.messages = active.messages
                if active.conversationSummary != nil || active.coveredMessageCount > 0 {
                    restoredState.conversationSummary = active.conversationSummary
                    restoredState.conversationSummaryCoveredMessageCount = active.coveredMessageCount
                }
                absorbedLegacyConversation = true
            } else {
                let active = loadedConversation.ensureActiveThread()
                restoredState.messages = active.messages
                if active.conversationSummary != nil || active.coveredMessageCount > 0 {
                    restoredState.conversationSummary = active.conversationSummary
                    restoredState.conversationSummaryCoveredMessageCount = active.coveredMessageCount
                }
            }
            conversationArchive = loadedConversation

            let preNormalize = restoredState
            Self.applyStartupRuleAndTopicMigrations(to: &restoredState)
            state = restoredState
            committedState = preNormalize

            if absorbedLegacyConversation {
                let archiveSnapshot = loadedConversation
                let currentGen = lastCommittedWriteGeneration
                lastCommittedWriteGeneration = try ArchiveReliability.exclusive(storage) {
                    try db.saveConversationArchive(archiveSnapshot, expectedGeneration: currentGen)
                }
                try? fm.removeItem(at: storage.conversationURL)
            }
            if !deferMaintenance {
                SQLiteArchiveMigration.purgeExpiredLegacyMigrationIfNeeded(storage: storage)
                do { try Self.scrubLegacyBackups(in: storage.rootURL) }
                catch { credentialMaintenanceWarning = "Legacy backup cleanup failed; retry from Settings." }
            }
            if Self.stateNeedsStartupCommit(from: preNormalize, to: state) {
                lastCommittedWriteGeneration = try Self.commitStartupDelta(
                    storage: storage,
                    from: preNormalize,
                    to: state,
                    db: db,
                    expectedGeneration: lastCommittedWriteGeneration
                )
            }
            committedState = state
        } else if shouldMigrateFromLegacy {
            let data = try Data(contentsOf: storage.stateURL)
            var restoredState = try ArchiveReliability.decode(data)
            Self.overlayNewerReviewSchedules(&restoredState, storage: storage, decoder: decoder)
            if var archive = ConversationStore.readArchive(from: storage.conversationURL, decoder: decoder) {
                let active = archive.ensureActiveThread()
                conversationArchive = archive
                restoredState.messages = active.messages
                if active.conversationSummary != nil || active.coveredMessageCount > 0 {
                    restoredState.conversationSummary = active.conversationSummary
                    restoredState.conversationSummaryCoveredMessageCount = active.coveredMessageCount
                }
            } else if !restoredState.messages.isEmpty {
                conversationArchive.seedLegacyGlobal(
                    messages: restoredState.messages,
                    summary: restoredState.conversationSummary,
                    coveredCount: restoredState.conversationSummaryCoveredMessageCount ?? 0
                )
            }

            if !restoredState.llmConfiguration.apiKey.isEmpty {
                var config = restoredState.llmConfiguration
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let savedConfig = json?["llmConfiguration"] as? [String: Any]
                if savedConfig?["connectionID"] == nil {
                    config.connectionID = MatterEvidence.eventID(source: UUID(uuidString: "9BC4F467-7190-4A65-AC39-E591E87A1817")!, topic: storage.rootURL.standardizedFileURL.path, ordinal: 0)
                }
                do {
                    if try credentials.read(config.connectionID) == nil { try credentials.write(config.apiKey, id: config.connectionID) }
                    guard try credentials.read(config.connectionID) != nil else { throw CredentialError.unavailable }
                    config.apiKey = ""
                    config.credentialReference = config.connectionID.uuidString
                    config.credentialRevision += 1
                    restoredState.llmConfiguration = config
                } catch {
                    pendingLegacyCredential = (config.connectionID, config.apiKey)
                    config.apiKey = ""
                    config.credentialReference = nil
                    restoredState.llmConfiguration = config
                    credentialMaintenanceWarning = "Credential migration pending. Local records are read-only until Keychain is available."
                }
            }

            Self.applyStartupRuleAndTopicMigrations(to: &restoredState)

            if pendingLegacyCredential != nil {
                // Precondition (§2.5.0): NEVER migrate to SQLite while legacy credential migration is pending!
                archiveStore = nil
                state = restoredState
                committedState = state
                backupPending = false
                indexNeedsRebuild = true
                captureDigest = Self.computeCaptureDigest(restoredState.captures)
                return
            }

            if !deferMaintenance {
                do { try Self.scrubLegacyBackups(in: storage.rootURL) }
                catch { credentialMaintenanceWarning = "Legacy backup cleanup failed; retry from Settings." }
            }

            let migrationConversation = conversationArchive
            let migrated = try ArchiveReliability.exclusive(storage) {
                try SQLiteArchiveMigration.migrate(
                    state: restoredState,
                    conversationArchive: migrationConversation,
                    storage: storage
                )
            }
            archiveStore = migrated.store
            lastCommittedWriteGeneration = migrated.writeGeneration
            // Drop cold recognition lines from in-memory snapshot immediately after migration
            for idx in restoredState.captures.indices {
                if restoredState.captures[idx].recognition != nil {
                    restoredState.captures[idx].hasRecognition = true
                    restoredState.captures[idx].recognition = nil
                }
            }
            state = restoredState
            committedState = state
        } else {
            // Neither valid recall.sqlite nor non-placeholder recall-state.json exists.
            guard ArchiveReliability.backups(storage).isEmpty else {
                throw ArchiveReliabilityError.missingPrimary
            }
            let fresh = RecallState()
            let freshConversation = conversationArchive
            let (db, gen) = try ArchiveReliability.exclusive(storage) { () -> (SQLiteArchiveStore, Int64) in
                guard !fm.fileExists(atPath: storage.primaryDatabaseURL.path) else {
                    throw ArchiveReliabilityError.changedExternally
                }
                let created = try SQLiteArchiveStore(databaseURL: storage.primaryDatabaseURL, readOnly: false)
                let initialGen = try created.bulkWriteInitial(
                    state: fresh,
                    conversationArchive: freshConversation,
                    markCompleted: true
                )
                _ = try? ArchiveReliability.refreshSQLiteMirror(from: created, storage: storage)
                try SQLiteArchiveMigration.writePlaceholderJSON(to: storage.stateURL)
                return (created, initialGen)
            }
            archiveStore = db
            lastCommittedWriteGeneration = gen
            state = fresh
            committedState = fresh
        }

        backupPending = !ArchiveReliability.hasValidSQLiteMirror(storage)
        captureDigest = Self.computeCaptureDigest(state.captures)
        captureContentRev = 1

        // Withdraw invalid original sources before displaying or rebuilding the archive.
        let loaded = state
        let invalid = Set(loaded.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        let usable = Set(loaded.captures.filter {
            !loaded.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") && !invalid.contains($0.id)
        }.map(\.id))
        let referenced = Set(loaded.dailySummaries.flatMap(\.sourceCaptureIDs))
            .union(loaded.topicReviews.flatMap { $0.sourceVersions.keys })
            .union(loaded.weeklyReports.flatMap { $0.sourceIDs })
        state.invalidateMemoryOutputs(sourceIDs: referenced.subtracting(usable))
        state.reconcilePersonaProfile(recoveringInterrupted: true)
        if deferMaintenance {
            startupMaintenancePending = true
            indexNeedsRebuild = true
            return
        }
        var organizedState = state
        let knowledge = MemoryKnowledgeEngine().reconcile(organizedState)
        organizedState.applyReconciledKnowledge(knowledge)
        state = organizedState
        let migrationState = state
        for i in migrationState.weeklyReports.indices where migrationState.weeklyReports[i].isReadable {
            let report = migrationState.weeklyReports[i]
            if WeeklyReviewEngine.sourcesUnchanged(report, in: migrationState) {
                state.weeklyReports[i].sourceVersions = Dictionary(uniqueKeysWithValues: report.sourceIDs.compactMap { id in
                    WeeklyReviewEngine.sourceVersion(id: id, state: migrationState).map { (id, $0) }
                })
            }
        }
        if let db = archiveStore, let prev = committedState, Self.stateNeedsStartupCommit(from: prev, to: state) {
            lastCommittedWriteGeneration = try Self.commitStartupDelta(
                storage: storage,
                from: prev,
                to: state,
                db: db,
                expectedGeneration: lastCommittedWriteGeneration
            )
            captureDigest = Self.computeCaptureDigest(state.captures)
        }
        if indexNeedsRebuild {
            do {
                try intelligenceIndex?.replace(with: state)
                indexNeedsRebuild = false
            } catch {
                indexNeedsRebuild = true
            }
        } else {
            do { try intelligenceIndex?.synchronize(with: state) } catch { indexNeedsRebuild = true }
        }
        committedState = state
        backupPending = !ArchiveReliability.hasValidSQLiteMirror(storage)
    }

    private static func removeSQLiteFiles(at url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func applyStartupRuleAndTopicMigrations(to restoredState: inout RecallState) {
        let existingTemplates = Set(restoredState.rules.map(\.template))
        let missingRules = EventRule.defaults().filter { !existingTemplates.contains($0.template) }
        if !missingRules.isEmpty {
            restoredState.rules.append(contentsOf: missingRules)
        }
        let legacyReminderTemplates: Set<CaptureEventTemplate> = [.taskCommitment, .dailyReview]
        let currentReminderTemplates = Set(restoredState.rules.filter(\.participatesInReminders).map(\.template))
        if currentReminderTemplates == legacyReminderTemplates {
            let nextDefaults = Dictionary(uniqueKeysWithValues: EventRule.defaults().map { ($0.template, $0.participatesInReminders) })
            restoredState.rules = restoredState.rules.map { rule in
                var updated = rule
                updated.participatesInReminders = nextDefaults[rule.template] ?? rule.participatesInReminders
                return updated
            }
        }
        if restoredState.topicRegistry.topics.isEmpty, !restoredState.dailySummaries.isEmpty {
            let registry = TopicRegistry.migrated(from: restoredState)
            if !registry.topics.isEmpty {
                restoredState.topicRegistry = registry
                for i in restoredState.topicReviews.indices {
                    restoredState.topicReviews[i].id = registry.rewritten(restoredState.topicReviews[i].id)
                }
                for i in restoredState.matterCorrections.indices {
                    if let topicID = restoredState.matterCorrections[i].topicID {
                        restoredState.matterCorrections[i].topicID = registry.rewritten(topicID)
                    }
                }
                for i in restoredState.topicGroups.indices {
                    restoredState.topicGroups[i].memberIDs = restoredState.topicGroups[i].memberIDs.map { registry.rewritten($0) }
                }
            }
        }
        _ = restoredState.resetLegacyAboutMeDataIfNeeded()
        _ = restoredState.pruneCorruptedPersonalDirectivesIfNeeded()
    }

    private static func stateNeedsStartupCommit(from prev: RecallState, to next: RecallState) -> Bool {
        if prev.rules != next.rules { return true }
        if prev.captures != next.captures { return true }
        if prev.dailySummaries != next.dailySummaries { return true }
        if prev.weeklyReports != next.weeklyReports { return true }
        if prev.reminders != next.reminders { return true }
        if prev.memoryKnowledge.claims != next.memoryKnowledge.claims { return true }
        if prev.memoryKnowledge.entities != next.memoryKnowledge.entities { return true }
        if prev.memoryKnowledge.ledgerInputStamp != next.memoryKnowledge.ledgerInputStamp { return true }
        if prev.matterCorrections != next.matterCorrections { return true }
        if prev.topicReviews != next.topicReviews { return true }
        if prev.topicGroups != next.topicGroups { return true }
        if prev.topicRegistry.topics != next.topicRegistry.topics { return true }
        if prev.personaTraits != next.personaTraits || prev.personaRefreshJobs != next.personaRefreshJobs { return true }
        if prev.aboutMeCleanResetVersion != next.aboutMeCleanResetVersion { return true }
        return false
    }

    private static func commitStartupDelta(
        storage: RecallStorage,
        from prev: RecallState,
        to next: RecallState,
        db: SQLiteArchiveStore,
        expectedGeneration: Int64
    ) throws -> Int64 {
        let bumped = computeCaptureDigest(prev.captures) != computeCaptureDigest(next.captures)
        return try ArchiveReliability.exclusive(storage) {
            try db.commitDiff(
                from: prev,
                to: next,
                expectedGeneration: expectedGeneration,
                bumpCaptureRevision: bumped,
                purgeDeleted: next.captures.count < prev.captures.count
            )
        }
    }

    // MARK: - Explicit Cold Table APIs (`capture_recognitions`)

    public func loadRecognition(for captureID: UUID) throws -> CaptureRecognition? {
        if let db = archiveStore {
            return try db.loadRecognition(for: captureID)
        }
        return state.captures.first(where: { $0.id == captureID })?.recognition
    }

    public func setRecognition(_ recognition: CaptureRecognition, for captureID: UUID) throws {
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        guard let idx = state.captures.firstIndex(where: { $0.id == captureID }) else { return }
        guard let db = archiveStore else { throw CredentialError.unavailable }
        let before = state
        state.captures[idx].hasRecognition = true
        state.captures[idx].recognition = nil
        do {
            lastCommittedWriteGeneration = try ArchiveReliability.exclusive(storage) {
                try db.setRecognition(recognition, for: captureID, expectedGeneration: lastCommittedWriteGeneration)
            }
            committedState = state
            archiveRevision &+= 1
            backupPending = true
        } catch {
            state = before
            throw error
        }
    }

    public func clearRecognition(for captureID: UUID) throws {
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        guard let idx = state.captures.firstIndex(where: { $0.id == captureID }) else { return }
        guard let db = archiveStore else { throw CredentialError.unavailable }
        let before = state
        state.captures[idx].hasRecognition = false
        state.captures[idx].recognition = nil
        do {
            try ArchiveReliability.exclusive(storage) {
                try ArchiveReliability.removeAllMirrors(storage)
                try ArchiveReliability.discardHistory(storage)
                lastCommittedWriteGeneration = try db.clearRecognition(for: captureID, expectedGeneration: lastCommittedWriteGeneration)
                backupPending = try !ArchiveReliability.refreshSQLiteMirror(from: db, storage: storage)
            }
            committedState = state
            archiveRevision &+= 1
        } catch {
            state = before
            throw error
        }
    }

    /// Reads must not re-hash every recent review and its raw screenshots. Writes reconcile the profile.
    public func snapshot() -> RecallState { state }

    public func currentReviewSchedules() -> [ReviewSchedule] { state.reviewSchedules }

    public func conversationSnapshot() -> (id: UUID, state: RecallState) {
        (conversationID, state)
    }

    /// Snapshot and capture revision read in one actor call. 问一问 compares the revision later
    /// instead of re-reading every screenshot, which needs the two values to be consistent.
    public func conversationSnapshotWithRevision() -> (id: UUID, state: RecallState, captureRevision: UInt64) {
        (conversationID, state, captureContentRev)
    }

    /// Lightweight conversation-only snapshot so saving a chat message doesn't copy all captures/reviews across actors.
    public func activeConversationMessagesSnapshot() -> (messages: [ConversationMessage], summary: String?, coveredMessageCount: Int?) {
        (state.messages, state.conversationSummary, state.conversationSummaryCoveredMessageCount)
    }

    /// In-actor privacy and source-immutability validation for live Ask requests, avoiding copying `RecallState`
    /// across actor boundaries before every planning/answer/verification model call.
    public func validateLiveMemoryAccess(original: RecallState, originalCaptureRevision: UInt64) throws {
        try Task.checkCancellation()
        guard state.allowsModelTextProcessing,
              state.privacy.excludedBundleIdentifiers == original.privacy.excludedBundleIdentifiers,
              state.llmConfiguration == original.llmConfiguration,
              state.matterCorrections == original.matterCorrections,
              state.memoryKnowledgeSettings == original.memoryKnowledgeSettings,
              state.workflow.identityBindings == original.workflow.identityBindings,
              state.dataGeneration == original.dataGeneration,
              state.personaProfileRevision == original.personaProfileRevision,
              state.dismissedPersonaDimensions == original.dismissedPersonaDimensions,
              state.memoryKnowledge.suppressedKeys == original.memoryKnowledge.suppressedKeys,
              SummaryFeedbackLearning.revision(in: state) == SummaryFeedbackLearning.revision(in: original) else {
            throw LLMError.serviceError(RecallLocalization.both("记忆或隐私设置已变化，请重新提问。", "Memory or privacy settings changed. Ask again to use the current scope."))
        }
        if captureContentRev == originalCaptureRevision { return }
        func text(_ record: CaptureRecord) -> String { record.searchableText }
        // Captures are normally append-only, so a positional comparison avoids building a dictionary on every call.
        let unchanged = state.captures.count >= original.captures.count
            && zip(original.captures, state.captures).allSatisfy { $0.id == $1.id && text($0) == text($1) }
        if unchanged { return }
        guard Set(original.captures.map(\.id)).isSubset(of: Set(state.captures.map(\.id))) else {
            throw LLMError.serviceError(RecallLocalization.both("记忆或隐私设置已变化，请重新提问。", "Memory or privacy settings changed. Ask again to use the current scope."))
        }
        let versions = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0) })
        guard original.captures.allSatisfy({ source in
            guard let current = versions[source.id] else { return false }
            return text(source) == text(current)
        }) else { throw LLMError.serviceError("记忆已更正，请重新提问。") }
    }

    @discardableResult
    public func clearConversation() throws -> ConversationMessage {
        try Task.checkCancellation()
        let previous = state
        let previousArchive = conversationArchive
        let previousID = conversationID
        let currentSessionID = conversationArchive.ensureActiveThread().id
        let otherLiveSessionIDs = Set(
            conversationArchive.threads
                .filter { $0.id != currentSessionID }
                .map { $0.id.uuidString }
        )
        let result = ConversationMessage(role: .system, content: "已清空当前会话，可以开始新的对话。")
        state.messages = [result]
        for i in state.memoryKnowledge.claims.indices where state.memoryKnowledge.claims[i].scope == .conversation
            && !otherLiveSessionIDs.contains(state.memoryKnowledge.claims[i].scopeID ?? "") {
            state.memoryKnowledge.claims[i].state = .expired
            state.memoryKnowledge.claims[i].validUntil = .now
        }
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        conversationArchive.setCurrentCitations([])
        conversationID = UUID()
        // 会话清空要同时落盘 sidecar 与主存档（后者含记忆与摘要的变更）；
        // 失败时把两边都还原。
        do {
            try persistConversation()
            try writeState()
        } catch {
            state = previous
            conversationArchive = previousArchive
            conversationID = previousID
            try? persistConversation()
            throw error
        }
        return result
    }

    @discardableResult
    public func compactConversation(
        summary: String,
        compactedCount: Int,
        inConversation expectedID: UUID? = nil
    ) throws -> ConversationMessage {
        try Task.checkCancellation()
        if let expectedID, expectedID != conversationID { throw CancellationError() }
        let previous = state
        let previousArchive = conversationArchive
        let previousID = conversationID
        let receipt = ConversationMessage(
            role: .system,
            content: RecallLocalization.both(
                "已将前 \(compactedCount) 条消息压缩为上下文摘要，后续追问将基于摘要继续。",
                "Compacted \(compactedCount) messages into a context summary for follow-ups."
            )
        )
        state.messages.append(receipt)
        state.conversationSummary = summary
        state.conversationSummaryCoveredMessageCount = state.messages.count
        conversationID = UUID()
        do {
            try persistConversation(touchUpdatedAt: false)
            try writeState()
        } catch {
            state = previous
            conversationArchive = previousArchive
            conversationID = previousID
            try? persistConversation(touchUpdatedAt: false)
            throw error
        }
        return receipt
    }

    public func saveMatterCorrection(_ correction: MatterCorrection) throws {
        let available = Set(state.captures.map(\.id))
        var correction = correction
        correction.evidenceIDs = correction.evidenceIDs.filter(available.contains)
        if correction.isTopicCompletion {
            guard !correction.evidenceIDs.isEmpty else { throw LLMError.serviceError("主题来源已变化，请更新记忆后重试。") }
            guard !state.matterCorrections.contains(where: {
                $0.isTopicCompletion && $0.topicID == correction.topicID && Set($0.evidenceIDs) == Set(correction.evidenceIDs)
            }) else { return }
            // Completion is a user-authored status overlay. Daily reviews and captured text
            // remain historical evidence; deleting them would force a fresh model analysis.
            state.matterCorrections.append(correction)
            state.topicReviews.removeAll { $0.id == correction.topicID }
            // 用户标记完成同时写入登记表，改名后也不会丢。
            if let topicID = correction.topicID, !state.topicRegistry.topics.isEmpty,
               let uuid = UUID(uuidString: String(topicID.dropFirst("topic:".count))),
               let topic = state.topicRegistry.topic(id: uuid) {
                var registry = state.topicRegistry
                var copy = topic; copy.manualLifecycle = .done; registry.upsert(copy)
                state.topicRegistry = registry
            }
            state.conversationSummary = nil
            state.conversationSummaryCoveredMessageCount = state.messages.count
            try persistReviewState()
            return
        }
        guard !correction.evidenceIDs.isEmpty else { return }
        let calendar = Calendar.current
        let affectedDays = Set(state.dailySummaries
            .filter { !Set($0.sourceCaptureIDs).isDisjoint(with: correction.evidenceIDs) }
            .map { calendar.startOfDay(for: $0.day) })
        state.pendingRecoveryCleanup = true
        state.matterCorrections.append(correction)
        if correction.kind == .notMine || correction.kind == .inaccurate {
            state.topicRegistry.organization?.purge(Set(correction.evidenceIDs))
        }
        // Marking a result done only changes a status overlay. Saved historical daily and weekly reviews
        // remain intact (and the day is neither treated as unattempted nor queued for regeneration);
        // only topic reviews and derived projections refresh. Excluding or disputing a source still withdraws reviews.
        state.invalidateMemoryOutputs(sourceIDs: Set(correction.evidenceIDs), keepingDailyReviewText: correction.kind == .completed)
        if !affectedDays.isEmpty, correction.kind != .completed {
            state.dailyReviewAttemptedDays.removeAll { affectedDays.contains(calendar.startOfDay(for: $0)) }
            for day in affectedDays {
                state.dailyReviewScheduledRefreshTriggers.removeValue(forKey: RecallState.dailyReviewDayKey(for: day, calendar: calendar))
            }
        }
        // Prevent old assistant conclusions from surviving a correction via conversation compression.
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = state.messages.count
        if correction.kind == .completed || correction.kind == .notMine || correction.kind == .inaccurate {
            for i in state.reminders.indices {
                guard !Set(state.reminders[i].sourceCaptureIDs).isDisjoint(with: correction.evidenceIDs) else { continue }
                if correction.kind == .completed {
                    state.reminders[i].status = .completed
                    state.reminders[i].completedAt = correction.createdAt
                    state.reminders[i].closedAt = correction.createdAt
                } else if state.reminders[i].origin == .discovered && state.reminders[i].status == .proposed {
                    state.reminders[i].status = .dismissed
                    state.reminders[i].closedAt = correction.createdAt
                }
                state.reminders[i].updatedAt = correction.createdAt
            }
        }
        state.reminderDiscoveryCheckpoint = ReminderDiscoveryCheckpoint()
        state.memoryKnowledge.ledgerInputStamp = nil
        state.syncPersonalCandidatesFromDailyReviews(now: correction.createdAt)
        DailyReviewReminderEngine.reconcile(&state, now: correction.createdAt)
        for day in affectedDays { projectDayFromMatters(day) }
        try persist()
    }

    public func removeMatterCorrection(id: UUID) throws {
        if let correction = state.matterCorrections.first(where: { $0.id == id && $0.isTopicCompletion }) {
            state.matterCorrections.removeAll { $0.id == id }
            state.topicReviews.removeAll { $0.id == correction.topicID }
            if let topicID = correction.topicID,
               let uuid = UUID(uuidString: String(topicID.dropFirst("topic:".count))),
               let topic = state.topicRegistry.topic(id: uuid) {
                var registry = state.topicRegistry
                var copy = topic; copy.manualLifecycle = nil; registry.upsert(copy)
                state.topicRegistry = registry
            }
            state.conversationSummary = nil
            state.conversationSummaryCoveredMessageCount = state.messages.count
            try persistReviewState()
            return
        }
        let removed = state.matterCorrections.filter { $0.id == id }
        let sourceIDs = Set(removed.flatMap(\.evidenceIDs))
        // Taking back a "done" mark is also a status-only change: keep the saved daily review text.
        state.invalidateMemoryOutputs(sourceIDs: sourceIDs, keepingDailyReviewText: !removed.isEmpty && removed.allSatisfy { $0.kind == .completed })
        state.matterCorrections.removeAll { $0.id == id }
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        try persist()
    }

    public func setExperienceHints(enabled: Bool) throws {
        guard state.experienceHintsEnabled != enabled else { return }
        let previous = state
        state.experienceHintsEnabled = enabled
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
    }

    public func dismissExperience(id: String) throws {
        guard !id.isEmpty, !state.dismissedExperienceIDs.contains(id) else { return }
        let previous = state
        state.dismissedExperienceIDs.append(id)
        do { try persistReviewState(invalidateAnalysis: false) } catch { state = previous; throw error }
    }

    public func isIntelligenceIndexAvailable() -> Bool { intelligenceIndex != nil }
    public func memoryIndexNeedsRebuild() -> Bool { indexNeedsRebuild || intelligenceIndex == nil }

    func finishStartupMaintenanceIfNeeded() {
        guard startupMaintenancePending else { return }
        state.migrateLegacyWeeklyVersions()
    }

    /// Reconcile a value copy on a worker. Actor reads and safety checks remain available
    /// throughout the slow work. A concurrent write makes this result obsolete, never authoritative.
    @discardableResult
    public func organizeMemoryInBackground(force: Bool = false, now: Date = .now, pruningExpired: Bool = false,
        onPreparing: (@Sendable () async -> Void)? = nil) async throws -> Bool {
        try Task.checkCancellation()
        guard !backgroundMaintenanceInFlight else { return false }
        backgroundMaintenanceInFlight = true
        defer { backgroundMaintenanceInFlight = false }
        let baseline = state, revision = archiveRevision, migrating = startupMaintenancePending
        let needsDerivation = force || migrating || lastMaintenanceRevision != revision || indexNeedsRebuild
            || !state.pendingDailyReviewMaintenance.isEmpty
        let prepared: RecallState? = try await LocalOperation.run(stage: "整理本地记忆", timeout: nil) {
            await onPreparing?()
            try Task.checkCancellation()
            var copy = baseline
            let pruned = pruningExpired ? try copy.pruneExpiredSources(now: now) : false
            guard needsDerivation || pruned else { return nil }
            if migrating { copy.migrateLegacyWeeklyVersions() }
            try Task.checkCancellation()
            if let id = copy.pendingDailyReviewMaintenance.first {
                copy.pendingDailyReviewMaintenance.removeFirst()
                if let summary = copy.dailySummaries.first(where: { $0.id == id }) { copy.projectDayFromMatters(summary.day) }
            }
            try copy.reconcileForPersistence(force: force, now: now, allowNew: true, cancellable: true)
            try Task.checkCancellation()
            return copy
        }
        try Task.checkCancellation()
        guard archiveRevision == revision else { return false }
        guard let prepared else {
            if !indexNeedsRebuild { lastMaintenanceRevision = archiveRevision }
            return false
        }
        let stateMutated = migrating
            || Self.stateNeedsStartupCommit(from: baseline, to: prepared)
            || baseline.pendingDailyReviewMaintenance != prepared.pendingDailyReviewMaintenance
            || baseline.memoryKnowledge.pendingScreenshotDeletions != prepared.memoryKnowledge.pendingScreenshotDeletions
            || baseline.pendingRecoveryCleanup != prepared.pendingRecoveryCleanup
        state = prepared
        if stateMutated {
            do { try persistReviewState(indexChanged: true); markStartupMaintenanceComplete() }
            catch { state = baseline; throw error }
        } else {
            markStartupMaintenanceComplete()
        }
        let indexedState = state, indexedRevision = archiveRevision
        let needsFullReplace = indexNeedsRebuild || intelligenceIndex == nil
        do {
            if intelligenceIndex == nil {
                do {
                    intelligenceIndex = try SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
                } catch {
                    // Derived SQLite index failed to open (corrupted header/schema/FTS5). Unlink and recreate cleanly.
                    Self.removeSQLiteFiles(at: storage.intelligenceDatabaseURL)
                    intelligenceIndex = try? SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
                }
            }
            guard let index = intelligenceIndex else {
                indexNeedsRebuild = true
                return stateMutated || force
            }
            try await LocalOperation.run(stage: "更新本地索引", timeout: nil) {
                try Task.checkCancellation()
                if needsFullReplace {
                    try index.replace(with: indexedState)
                } else {
                    try index.synchronize(with: indexedState, force: force)
                }
                try Task.checkCancellation()
            }
            // If a new capture arrived while updating the index, catch up incrementally before flagging rebuild.
            if archiveRevision != indexedRevision {
                let latestState = state, latestRevision = archiveRevision
                if (try? index.synchronize(with: latestState, force: false)) != nil, archiveRevision == latestRevision {
                    indexNeedsRebuild = false
                    lastMaintenanceRevision = archiveRevision
                } else {
                    indexNeedsRebuild = true
                }
            } else {
                indexNeedsRebuild = false
                lastMaintenanceRevision = archiveRevision
            }
        } catch {
            if ModelCallCancellation.isCancellation(error) {
                indexNeedsRebuild = true
                throw CancellationError()
            }
            // Derived SQLite index corruption (e.g. malformed FTS5 inverted index) cannot heal via
            // in-place DELETE. Close, unlink the rebuildable index files, and rebuild cleanly once.
            intelligenceIndex?.close()
            intelligenceIndex = nil
            Self.removeSQLiteFiles(at: storage.intelligenceDatabaseURL)
            if let recreated = try? SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL) {
                intelligenceIndex = recreated
                do {
                    let rebuildState = state, rebuildRevision = archiveRevision
                    try await LocalOperation.run(stage: "重建本地索引", timeout: nil) {
                        try Task.checkCancellation()
                        try recreated.replace(with: rebuildState)
                        try Task.checkCancellation()
                    }
                    if archiveRevision != rebuildRevision {
                        let latestState = state, latestRevision = archiveRevision
                        if (try? recreated.synchronize(with: latestState, force: false)) != nil, archiveRevision == latestRevision {
                            indexNeedsRebuild = false
                            lastMaintenanceRevision = archiveRevision
                        } else {
                            indexNeedsRebuild = true
                        }
                    } else {
                        indexNeedsRebuild = false
                        lastMaintenanceRevision = archiveRevision
                    }
                } catch {
                    indexNeedsRebuild = true
                    if ModelCallCancellation.isCancellation(error) { throw CancellationError() }
                }
            } else {
                indexNeedsRebuild = true
            }
        }
        return stateMutated || force
    }

    func markStartupMaintenanceComplete() { startupMaintenancePending = false }

    /// Analysis view of the current memory. Recomputed after a memory write, not after each question.
    /// Messages are copied from the live session so a new question does not rebuild the ledger.
    public func preparedForChat() -> RecallState {
        var prepared: RecallState
        if let chatAnalysis {
            prepared = chatAnalysis
        } else {
            prepared = state.correctedForAnalysis()
            chatAnalysis = prepared
        }
        prepared.messages = state.messages
        prepared.conversationSummary = state.conversationSummary
        prepared.conversationSummaryCoveredMessageCount = state.conversationSummaryCoveredMessageCount
        prepared.llmConfiguration = state.llmConfiguration
        prepared.privacy = state.privacy
        guard !state.matterCorrections.isEmpty else { return prepared }
        let cutoff = state.matterCorrections.map(\.createdAt).max() ?? .distantPast
        let before = prepared.messages.count
        prepared.messages.removeAll { $0.createdAt <= cutoff }
        let removed = before - prepared.messages.count
        prepared.conversationSummaryCoveredMessageCount = max(0, (prepared.conversationSummaryCoveredMessageCount ?? 0) - removed)
        return prepared
    }

    public func indexedCaptureIDs(matching query: String, limit: Int = 12) -> [UUID] {
        guard !indexNeedsRebuild, let intelligenceIndex else { return [] }
        do { return try intelligenceIndex.searchCaptureIDs(matching: query, limit: limit) }
        catch { indexNeedsRebuild = true; return [] }
    }

    /// Term index written when the screenshot text was saved. Nil when that index cannot be used yet.
    public func captureTextIndex() -> CaptureTextIndex? {
        guard let intelligenceIndex, !indexNeedsRebuild else { return nil }
        return CaptureTextIndex(index: intelligenceIndex)
    }

    public func updateRules(_ rules: [EventRule]) throws {
        state.rules = rules
        try persist()
    }

    public func updatePrivacy(_ privacy: PrivacySettings) throws {
        if state.privacy.excludedBundleIdentifiers != privacy.excludedBundleIdentifiers {
            let newlyExcluded = privacy.excludedBundleIdentifiers.subtracting(state.privacy.excludedBundleIdentifiers)
            let sources = Set(state.captures.filter { newlyExcluded.contains($0.sourceBundleIdentifier ?? "") }.map(\.id))
            invalidateMemoryOutputs(sourceIDs: sources)
            state.pendingRecoveryCleanup = true
        }
        state.privacy = privacy
        try persist()
    }

    public func updateLLMConfiguration(_ configuration: LLMConfiguration) throws {
        let before = state
        var config = configuration
        guard let origin = LLMConfiguration.credentialOrigin(config.baseURLString) else { throw LLMError.invalidBaseURL }
        var candidateCredentialID: UUID?
        if !config.apiKey.isEmpty {
            // Never overwrite the currently referenced Key. A failed state write, even with
            // a failed cleanup, cannot bind the new service's Key to the previous connection.
            let id = UUID()
            try credentials.write(config.apiKey, id: id)
            candidateCredentialID = id
            config.credentialReference = id.uuidString
            config.credentialRevision = max(config.credentialRevision, state.llmConfiguration.credentialRevision) + 1
        } else if config.isLocalEndpoint && origin != LLMConfiguration.credentialOrigin(state.llmConfiguration.baseURLString) {
            // A cloud key is never carried over to a local server: the reference is dropped, the key deleted after saving.
            config.credentialReference = nil
            config.credentialRevision = max(config.credentialRevision, state.llmConfiguration.credentialRevision) + 1
        } else if config.hasCredential && origin != LLMConfiguration.credentialOrigin(state.llmConfiguration.baseURLString) {
            throw CredentialError.endpointChanged
        }
        config.apiKey = ""; state.llmConfiguration = config
        reconcileDailyReviewCheckpoints()
        do { try persistReviewState() }
        catch {
            state = before
            if let candidateCredentialID { try? credentials.delete(candidateCredentialID) }
            throw error
        }
        if candidateCredentialID != nil || (config.credentialReference == nil && before.llmConfiguration.credentialReference != nil),
           before.llmConfiguration.credentialReference != nil,
           before.llmConfiguration.credentialID != config.credentialID || config.credentialReference == nil {
            try? credentials.delete(before.llmConfiguration.credentialID)
        }
    }
    static func scrubLegacyBackups(in root: URL) throws {
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where url.lastPathComponent.hasPrefix("recall-state.backup-") && url.pathExtension == "json" {
            guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                  var config = json["llmConfiguration"] as? [String: Any], config["apiKey"] != nil else { continue }
            config.removeValue(forKey: "apiKey"); json["llmConfiguration"] = config
            try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: url, options: .atomic)
        }
    }

    private func invalidateWeeklyReports() { state.invalidateWeeklyReports() }

    public func saveReviewTemplate(_ template: ReviewTemplate) throws {
        guard template.isValid else { throw WeeklyReviewError.invalidTemplate }
        let before = state
        state.reviewTemplates.removeAll { $0.id == template.id }
        state.reviewTemplates.append(template)
        do { try persist() } catch { state = before; throw error }
    }

    public func deleteReviewTemplate(id: String) throws {
        let before = state
        state.reviewTemplates.removeAll { $0.id == id }
        do { try persist() } catch { state = before; throw error }
    }

    @discardableResult
    public func saveTopicGroup(_ group: MemoryTopicGroup) throws -> (file: MatterFile, state: RecallState, backupPending: Bool) {
        let trimmedTitle = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedIDs = Set(group.memberIDs)
        guard selectedIDs.count >= 2, selectedIDs.count == group.memberIDs.count, !trimmedTitle.isEmpty,
              !state.topicGroups.contains(where: { !selectedIDs.isDisjoint(with: $0.memberIDs) }) else {
            throw WeeklyReviewError.changedSources
        }
        let baseFiles = MemoryKnowledgeEngine().files(in: state) ?? MatterMemoryEngine().sourceFiles(in: state)
        let selectedFiles = MemoryTopicGroup.applying(state.topicGroups, to: baseFiles).filter { selectedIDs.contains($0.id) }
        guard selectedIDs.isSubset(of: Set(selectedFiles.map(\.id))) else {
            throw WeeklyReviewError.changedSources
        }

        // Allow merging an already-merged `group:` topic with additional topics by flattening its underlying members.
        let supersededGroups = state.topicGroups.filter { group.memberIDs.contains($0.id) }
        let supersededIDs = Set(supersededGroups.map(\.id))
        var flattenedMembers: [String] = []
        for id in group.memberIDs {
            if let existing = supersededGroups.first(where: { $0.id == id }) {
                flattenedMembers.append(contentsOf: existing.memberIDs)
            } else {
                flattenedMembers.append(id)
            }
        }
        let uniqueMembers = Array(Set(flattenedMembers)).sorted()
        guard uniqueMembers.count >= 2 else { throw WeeklyReviewError.changedSources }
        let remainingGroups = state.topicGroups.filter { !supersededIDs.contains($0.id) }
        guard !remainingGroups.contains(where: { !Set($0.memberIDs).isDisjoint(with: uniqueMembers) }) else {
            throw WeeklyReviewError.changedSources
        }

        // Preserve work/personal privacy isolation (personal records must never leak into work reports),
        // while allowing work + learning topics (which models frequently alternate on technical work) to merge.
        let index = ReviewCategoryIndex(state: state)
        let categories = Set(selectedFiles.map { index.category(for: state.applyingTopicCompletion(to: $0)) })
        guard !(categories.contains(.personal) && categories.contains(.work)) else { throw WeeklyReviewError.noWorkScope }
        var resolvedGroup = group
        resolvedGroup.title = trimmedTitle
        // The visible selection may include an existing group ID rather than its flattened members.
        guard let mergedFile = MemoryTopicGroup.applying([resolvedGroup], to: selectedFiles).first else {
            throw WeeklyReviewError.changedSources
        }

        let before = state
        resolvedGroup.memberIDs = uniqueMembers
        resolvedGroup.sourceIDs = mergedFile.evidenceIDs

        // Resolve real title keys (never raw UUID strings!) so future daily reviews map old names to the merged topic.
        let memberIDs = Set(uniqueMembers)
        let memberFiles = baseFiles.filter { memberIDs.contains($0.id) }
        let primaryFile = memberFiles.max {
            $0.evidenceIDs.count == $1.evidenceIDs.count ? $0.id > $1.id : $0.evidenceIDs.count < $1.evidenceIDs.count
        }
        let canonical = primaryFile.map { DailyKnowledgeEngine.topicKey($0.title) }
            ?? DailyKnowledgeEngine.topicKey(trimmedTitle)

        var addedAliases = Set(supersededGroups.flatMap { $0.addedAliasKeys ?? [] })
        var allTitleCandidates: [String] = [trimmedTitle] + supersededGroups.map(\.title)
        for file in memberFiles {
            allTitleCandidates.append(file.title)
            if let registered = state.topicRegistry.resolvedTopic(for: file) {
                allTitleCandidates.append(registered.title)
                allTitleCandidates.append(contentsOf: registered.aliases)
            }
        }
        for name in allTitleCandidates {
            let key = DailyKnowledgeEngine.topicKey(name)
            if !key.isEmpty, key != canonical, state.topicAliases[key] == nil {
                state.topicAliases[key] = canonical
                addedAliases.insert(key)
            }
        }
        resolvedGroup.addedAliasKeys = addedAliases.isEmpty ? nil : Array(addedAliases).sorted()

        // Also record merged member names on the primary TopicRegistry entry so `knownTopics` & alias lookups stay in sync.
        var mergedRegAliases = supersededGroups.reduce(into: [UUID: [String]]()) { acc, old in
            for (id, names) in old.mergedRegistryAliases ?? [:] {
                acc[id, default: []].append(contentsOf: names)
            }
        }
        if let primaryFile, !state.topicRegistry.topics.isEmpty,
           var primaryTopic = state.topicRegistry.resolvedTopic(for: primaryFile) {
            var memberUUIDs = Set<UUID>()
            for file in memberFiles {
                if let resolved = state.topicRegistry.resolvedTopic(for: file), resolved.id != primaryTopic.id {
                    memberUUIDs.insert(resolved.id)
                }
            }
            for memberID in uniqueMembers {
                if let resolved = state.topicRegistry.resolvedTopic(id: memberID), resolved.id != primaryTopic.id {
                    memberUUIDs.insert(resolved.id)
                }
            }

            var registry = state.topicRegistry
            let primaryKey = DailyKnowledgeEngine.topicKey(primaryTopic.title)
            var existingKeys = Set(([primaryTopic.title] + primaryTopic.aliases).map(DailyKnowledgeEngine.topicKey))
            var newlyAdded: [String] = []
            for name in allTitleCandidates {
                let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = DailyKnowledgeEngine.topicKey(clean)
                guard !clean.isEmpty, key != primaryKey, existingKeys.insert(key).inserted else { continue }
                primaryTopic.aliases.append(clean)
                newlyAdded.append(clean)
            }
            if !newlyAdded.isEmpty {
                registry.upsert(primaryTopic)
                state.topicRegistry = registry
                mergedRegAliases[primaryTopic.id, default: []].append(contentsOf: newlyAdded)
            }
            for memberUUID in memberUUIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                state.cognition.mergeTopicReferences(from: memberUUID, into: primaryTopic.id)
            }
        }
        resolvedGroup.mergedRegistryAliases = mergedRegAliases.isEmpty ? nil : mergedRegAliases

        state.topicGroups = remainingGroups + [resolvedGroup]
        invalidateGroupedReports(Set(uniqueMembers + Array(supersededIDs) + [resolvedGroup.id]))
        do { try persistReviewState() } catch { state = before; throw error }
        return (state.applyingTopicCompletion(to: mergedFile), state, backupPending)
    }
    /// 写入主题别名（旧键 → 规范键）。合并主题时自动调用，也用于迁移。
    public func saveTopicAliases(_ aliases: [String: String]) throws {
        let merged = aliases.filter { $0.key != $0.value && state.topicAliases[$0.key] != $0.value }
        guard !merged.isEmpty else { return }
        let before = state
        for (old, canonical) in merged { state.topicAliases[old] = canonical }
        do { try persist() } catch { state = before; throw error }
    }

    /// 删除主题：登记表条目、别名、主题小结、完成标记、合并组成员一并清除；
    /// 原始记录与截图不删除，仍可在时间线回看。
    public func deleteTopic(id: String) throws {
        guard !state.topicRegistry.topics.isEmpty || state.topicRegistry.organization != nil ||
              state.topicReviews.contains(where: { $0.id == id }) else { return }
        let before = state
        let canonical = state.topicRegistry.canonicalID(id)
        state.topicRegistry.organization?.lessons.removeValue(forKey: canonical)
        state.topicRegistry.organization?.kinds.removeValue(forKey: canonical)
        state.topicRegistry.organization?.pins.remove(canonical)
        let uuid = canonical.hasPrefix("topic:") ? UUID(uuidString: String(canonical.dropFirst("topic:".count))) : nil
        if let uuid, state.topicRegistry.topic(id: uuid) != nil {
            var registry = state.topicRegistry
            registry.remove(id: uuid)
            state.topicRegistry = registry
            state.cognition.removeTopicReferences(topicUUID: uuid)
        }
        // 闭包里读 state 会和 removeAll 的写冲突，先把登记表取出来。
        let registry = state.topicRegistry
        state.topicReviews.removeAll { registry.canonicalID($0.id) == canonical }
        state.matterCorrections.removeAll { registry.canonicalID($0.topicID ?? "") == canonical }
        for index in state.topicGroups.indices {
            state.topicGroups[index].memberIDs.removeAll { registry.canonicalID($0) == canonical }
        }
        state.topicGroups.removeAll { $0.memberIDs.count < 2 }
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = state.messages.count
        try? deleteSession(topicID: id)
        do { try persistReviewState() } catch { state = before; throw error }
    }

    /// 确保任意主题 ID（含尚未迁入登记表的 `topic:<键>`）都在登记表中有稳定条目。
    private func ensureRegisteredTopic(id: String, fallbackTitle: String? = nil) -> Topic? {
        var registry = state.topicRegistry
        if let found = registry.resolvedTopic(id: id, fallbackTitle: fallbackTitle) {
            if id.hasPrefix("topic:"), UUID(uuidString: String(id.dropFirst("topic:".count))) == nil {
                let newTopicID = "topic:" + found.id.uuidString
                registry.legacyAliases[id] = found.id
                state.topicRegistry = registry
                conversationArchive.rewriteTopicID(from: id, to: newTopicID)
            }
            return found
        }
        let resolvedTitle = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? MatterMemoryEngine().files(in: state).first(where: { $0.id == id })?.title
        guard let title = resolvedTitle, !title.isEmpty else { return nil }
        let created = registry.resolveOrCreate(name: title, at: .now)
        if id.hasPrefix("topic:"), UUID(uuidString: String(id.dropFirst("topic:".count))) == nil {
            let newTopicID = "topic:" + created.id.uuidString
            registry.legacyAliases[id] = created.id
            conversationArchive.rewriteTopicID(from: id, to: newTopicID)
        }
        state.topicRegistry = registry
        return created
    }

    /// 重命名主题显示名：旧名自动进入别名，历史来源与新记录继续归入同一主题。
    @discardableResult
    public func renameTopic(id: String, fallbackTitle: String? = nil, to newTitle: String) throws -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...80).contains(trimmed.count) else { return false }
        let before = state
        guard let target = ensureRegisteredTopic(id: id, fallbackTitle: fallbackTitle) else {
            state = before
            return false
        }
        var registry = state.topicRegistry
        // 若新名字已经属于另一个普通主题，不允许隐式撞名覆盖；合并应走显式合并入口。
        if let conflict = registry.topic(forName: trimmed), conflict.id != target.id {
            state = before
            return false
        }
        registry.rename(id: target.id, to: trimmed)
        state.topicRegistry = registry
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = state.messages.count
        do { try persistReviewState(indexChanged: true) } catch { state = before; throw error }
        return true
    }

    /// 手动调整主题生命周期（例如「先放一放」设为 `.dormant`，「恢复跟进」设为 `.active` 或 `nil`）。
    /// 不伪造完成记录、不改动原始截图与文本。
    @discardableResult
    public func setTopicLifecycle(id: String, fallbackTitle: String? = nil, lifecycle: Topic.Lifecycle?,
                                  observedEventDate: Date? = nil) throws -> Bool {
        let before = state
        guard var target = ensureRegisteredTopic(id: id, fallbackTitle: fallbackTitle) else {
            state = before
            return false
        }
        var registry = state.topicRegistry
        if lifecycle == .dormant {
            // A displayed topic already has a projection. Use the event the user saw
            // as the automatic reopen boundary, even if the archive projection differs.
            let latestKnown = observedEventDate ?? MatterMemoryEngine().files(in: state)
                .first { registry.resolvedTopic(for: $0)?.id == target.id }?.latest.date
            if let latestKnown, (target.lastEventAt ?? .distantPast) < latestKnown {
                target.lastEventAt = latestKnown
            } else if target.lastEventAt == nil {
                target.lastEventAt = .now
            }
        }
        target.manualLifecycle = lifecycle
        registry.upsert(target)
        state.topicRegistry = registry
        if lifecycle != .done {
            let canonical = registry.canonicalID(id)
            state.matterCorrections.removeAll { $0.isTopicCompletion && registry.canonicalID($0.topicID ?? "") == canonical }
        }
        // If promoting a previously demoted reference topic to `.active`, invalidate cached ledger fingerprint
        // so `MatterMemoryEngine.files` and `MemoryReferenceBrowser` immediately reflect the promotion.
        if lifecycle == .active {
            let targetKey = DailyKnowledgeEngine.topicKey(target.title)
            if state.memoryKnowledge.claims.contains(where: { $0.kind == .reference && DailyKnowledgeEngine.topicKey($0.title) == targetKey }) {
                state.memoryKnowledge.dailyFingerprint = nil
            }
        }
        do { try persistReviewState() } catch { state = before; throw error }
        return true
    }

    public enum ProjectDestination: Sendable {
        case named(String)
        case existing(String)
        case ungrouped
    }

    /// Stage the entire selection before writing. A stale selection or a failed
    /// generation check must not create an empty project or move a subset.
    public func organizeProject(_ destination: ProjectDestination, topicIDs: [String]) throws
        -> (project: Topic?, state: RecallState) {
        try Task.checkCancellation()
        var registry = state.topicRegistry
        let project: Topic?
        switch destination {
        case .named(let title):
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
            let key = DailyKnowledgeEngine.topicKey(name)
            if let existing = registry.topics.first(where: { $0.isProject && DailyKnowledgeEngine.topicKey($0.title) == key }) {
                project = existing
            } else {
                let created = Topic(title: name, isProject: true)
                registry.upsert(created)
                project = created
            }
        case .existing(let id):
            guard let existing = registry.resolvedTopic(id: id), existing.isProject, existing.parentID == nil else {
                throw WeeklyReviewError.changedSources
            }
            project = existing
        case .ungrouped:
            project = nil
        }

        var seen = Set<String>()
        var titles: [String: String]?
        var rewrites: [String: String] = [:]
        for id in topicIDs where seen.insert(id).inserted {
            try Task.checkCancellation()
            let target: Topic
            if let resolved = registry.resolvedTopic(id: id) {
                target = resolved
            } else {
                // Manual or legacy topics may not have a registry row yet. Build
                // the live lookup once for the batch and never trust stale titles.
                if titles == nil {
                    let files = MatterMemoryEngine().files(in: state)
                    titles = Dictionary(files.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
                }
                guard let title = titles?[id], !title.isEmpty else { throw WeeklyReviewError.changedSources }
                target = registry.resolveOrCreate(name: title)
            }
            guard !target.isProject else { throw WeeklyReviewError.changedSources }
            if id.hasPrefix("topic:"), UUID(uuidString: String(id.dropFirst("topic:".count))) == nil {
                registry.legacyAliases[id] = target.id
                rewrites[id] = "topic:" + target.id.uuidString
            }
            if target.parentID != project?.id, !registry.setParent(project?.id, of: target.id) {
                throw WeeklyReviewError.changedSources
            }
        }
        guard registry != state.topicRegistry else { return (project, state) }
        guard pendingLegacyCredential == nil, let db = archiveStore else { throw CredentialError.unavailable }

        var conversations = conversationArchive
        let migration = conversations.rewriteTopicIDs(rewrites)
        let updatedConversations = migration.changed ? conversations : nil
        try ArchiveReliability.exclusive(storage) {
            try Task.checkCancellation()
            lastCommittedWriteGeneration = try db.saveProjectGrouping(
                registry, conversations: updatedConversations, changedThreads: migration.threads,
                expectedGeneration: lastCommittedWriteGeneration
            )
        }
        state.topicRegistry = registry
        committedState?.topicRegistry = registry
        if let updatedConversations { conversationArchive = updatedConversations }
        chatAnalysis = nil
        archiveRevision &+= 1
        backupPending = true
        return (project, state)
    }

    @discardableResult
    public func createProject(title: String) throws -> Topic? {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try organizeProject(.named(title), topicIDs: []).project
    }

    public func setTopicParent(topicID: String, parentID: String?) throws {
        _ = try organizeProject(parentID.map(ProjectDestination.existing) ?? .ungrouped, topicIDs: [topicID])
    }

    /// 删除项目：子主题回到顶层，不删除主题本身。
    public func deleteProject(id: String) throws {
        let value = state.topicRegistry.canonicalID(id)
        guard let uuid = UUID(uuidString: value.hasPrefix("topic:") ? String(value.dropFirst("topic:".count)) : value),
              state.topicRegistry.topic(id: uuid) != nil else { return }
        let before = state
        var registry = state.topicRegistry
        registry.deleteProject(id: uuid)
        state.topicRegistry = registry
        do { try persist() } catch { state = before; throw error }
    }

    public func undoTopicGroup(_ id: String) throws {
        guard let group = state.topicGroups.first(where: { $0.id == id }) else { return }
        let before = state
        state.topicGroups.removeAll { $0.id == id }
        for key in group.addedAliasKeys ?? [] {
            state.topicAliases.removeValue(forKey: key)
        }
        let keys = Set(group.memberIDs.map { $0.hasPrefix("topic:") ? String($0.dropFirst("topic:".count)) : $0 })
        let staleAliases = state.topicAliases.filter { keys.contains($0.key) && keys.contains($0.value) }.map(\.key)
        for key in staleAliases { state.topicAliases.removeValue(forKey: key) }
        if let regAliases = group.mergedRegistryAliases, !regAliases.isEmpty {
            var registry = state.topicRegistry
            for (topicID, added) in regAliases {
                guard var topic = registry.topic(id: topicID) else { continue }
                let addedKeys = Set(added.map(DailyKnowledgeEngine.topicKey))
                topic.aliases.removeAll { addedKeys.contains(DailyKnowledgeEngine.topicKey($0)) }
                registry.upsert(topic)
            }
            state.topicRegistry = registry
        }
        invalidateGroupedReports(Set(group.memberIDs + [id]))
        do { try persistReviewState() } catch { state = before; throw error }
    }
    private func invalidateGroupedReports(_ ids: Set<String>) {
        for i in state.weeklyReports.indices where state.weeklyReports[i].items.contains(where: { ids.contains($0.id) }) { state.weeklyReports[i].invalidate() }
        for i in state.recentlyDeletedMemories.indices {
            guard var reports = state.recentlyDeletedMemories[i].weeklyReports else { continue }
            for j in reports.indices where reports[j].items.contains(where: { ids.contains($0.id) }) { reports[j].invalidate() }
            state.recentlyDeletedMemories[i].weeklyReports = reports
        }
    }
    public func saveReviewCategory(topicID: String, category: ReviewCategory) throws {
        let before = state
        state.reviewCategories[topicID] = category
        // A work/life boundary changed. Old exported drafts must be reviewed again.
        for i in state.weeklyReports.indices where state.weeklyReports[i].items.contains(where: { $0.id == topicID }) {
            state.weeklyReports[i].invalidate()
        }
        for i in state.recentlyDeletedMemories.indices {
            guard var reports = state.recentlyDeletedMemories[i].weeklyReports else { continue }
            for j in reports.indices where reports[j].items.contains(where: { $0.id == topicID }) { reports[j].invalidate() }
            state.recentlyDeletedMemories[i].weeklyReports = reports
        }
        do { try persist() } catch { state = before; throw error }
    }

    public func saveReviewSchedule(_ schedule: ReviewSchedule, now: Date = .now) throws {
        guard schedule.isValid else { throw WeeklyReviewError.invalidTemplate }
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        let before = state
        var value = schedule
        let old = state.reviewSchedules.first { $0.id == value.id }
        guard old != value || value.nextRunAt == nil else { return }
        value.nextRunAt = value.nextTrigger(after: now); value.retryAfter = nil
        value.failureCount = 0; value.lastReportID = nil
        state.reviewSchedules.removeAll { $0.id == value.id }; state.reviewSchedules.append(value)
        do {
            try saveReviewScheduleDirectly(value)
        } catch {
            state = before
            throw error
        }
    }

    public func deleteReviewSchedule(id: UUID) throws {
        guard state.reviewSchedules.contains(where: { $0.id == id }) else { return }
        let before = state
        state.reviewSchedules.removeAll { $0.id == id }
        do { try persistReviewState() } catch { state = before; throw error }
    }

    public func commitWeeklyReport(_ submitted: WeeklyReport, replacing id: UUID? = nil,
                                   schedule expected: ReviewSchedule? = nil, categories: [String: ReviewCategory]? = nil,
                                   now: Date = .now) throws -> WeeklyReport {
        try commitWeeklyReportMeasured(submitted, replacing: id, schedule: expected, categories: categories, now: now).report
    }

    public func commitWeeklyReportMeasured(_ submitted: WeeklyReport, replacing id: UUID? = nil,
                                          schedule expected: ReviewSchedule? = nil, categories: [String: ReviewCategory]? = nil,
                                          requiringExistingReport requiredReportID: UUID? = nil,
                                          now: Date = .now) throws -> (report: WeeklyReport, metrics: WeeklyReviewSaveMetrics) {
        let started = Date.now
        try Task.checkCancellation()
        if let requiredReportID, !state.weeklyReports.contains(where: { $0.id == requiredReportID }) {
            throw WeeklyReviewError.changedSources
        }
        guard state.weeklyReports.contains(where: { $0.id == submitted.id })
                || !state.recentlyDeletedMemories.contains(where: { $0.weeklyReports?.contains(where: { $0.id == submitted.id }) == true }) else {
            throw WeeklyReviewError.changedSources
        }
        guard submitted.feedbackRevision == nil || submitted.feedbackRevision == SummaryFeedbackLearning.revision(in: state) else { throw WeeklyReviewError.changedSources }
        guard WeeklyReviewEngine.sourcesUnchanged(submitted, in: state),
              categories == nil || categories == state.reviewCategories else { throw WeeklyReviewError.changedSources }
        var recovering = false
        if let expected {
            guard state.reviewSchedules.contains(expected),
                  let trigger = submitted.scheduledFor ?? expected.effectiveTrigger(at: now),
                  submitted.period == expected.period(at: trigger),
                  submitted.template == expected.template, submitted.scope == expected.scope else { throw WeeklyReviewError.changedSources }
            if let id, let target = expected.recoveryTarget(in: state, at: now), target.id == id,
               target.scheduledFor == trigger, submitted.isReadable, !submitted.hasNoBody {
                recovering = true
            } else {
                guard expected.isDue(at: now), trigger == expected.effectiveTrigger(at: now) else {
                    throw WeeklyReviewError.changedSources
                }
            }
        }
        let sourceCheckMs = Int(Date.now.timeIntervalSince(started) * 1000)
        let before = state
        var report = submitted
        if let id, !state.weeklyReports.contains(where: { $0.id == id }) { throw WeeklyReviewError.changedSources }
        if let id, let old = state.weeklyReports.first(where: { $0.id == id }) {
            // Never silently overwrite an edited draft during a scheduled retry.
            guard expected == nil || old.editedMarkdown == nil else { throw WeeklyReviewError.changedSources }
            report.id = id; report.createdAt = old.createdAt
        }
        if let expected {
            report.scheduleID = expected.id; report.scheduledFor = submitted.scheduledFor ?? expected.effectiveTrigger(at: now)
            guard let i = state.reviewSchedules.firstIndex(where: { $0.id == expected.id }) else { throw WeeklyReviewError.changedSources }
            state.reviewSchedules[i].lastReportID = report.id
            if recovering {
                report.automaticRecoveryClosed = true
            } else {
                state.reviewSchedules[i].nextRunAt = expected.nextTrigger(after: now)
            }
            state.reviewSchedules[i].retryAfter = nil; state.reviewSchedules[i].failureCount = 0
            if report.refinementPending { report.recordRefinementAttempt(at: now) }
        }

        state.weeklyReports.removeAll { $0.id == report.id }; state.weeklyReports.insert(report, at: 0)
        // Saving a derived report changes no original source or understanding. Its dependencies
        // were checked above; avoid reconciling every historical report and the entire archive again.
        let written: ArchiveWriteMetrics
        do { try Task.checkCancellation(); written = try persistReviewStateMeasured() } catch { state = before; throw error }
        return (report, WeeklyReviewSaveMetrics(sourceCheckMilliseconds: sourceCheckMs,
            encodeMilliseconds: written.encodeMilliseconds, writeMilliseconds: written.writeMilliseconds,
            archiveBytes: written.bytes, totalMilliseconds: Int(Date.now.timeIntervalSince(started) * 1000)))
    }

    public func commitWeeklyRefinement(_ submitted: WeeklyReport, expected original: WeeklyReport,
                                       schedule: ReviewSchedule, categories: [String: ReviewCategory]? = nil,
                                       now: Date = .now) throws -> WeeklyReport {
        try Task.checkCancellation()
        guard state.weeklyReports.contains(original), original.canRefine(at: now),
              state.reviewSchedules.contains(schedule), schedule.isEnabled, schedule.useModel,
              schedule.id == original.scheduleID, schedule.lastReportID == original.id,
              schedule.template == original.template, schedule.scope == original.scope,
              submitted.id == original.id, submitted.period == original.period,
              submitted.template == original.template, submitted.scope == original.scope,
              submitted.sourceVersions == original.sourceVersions,
              WeeklyReviewEngine.sourcesUnchanged(submitted, in: state),
              categories == nil || categories == state.reviewCategories else { throw WeeklyReviewError.changedSources }
        let before = state
        var report = submitted
        report.recordRefinementAttempt(at: now)
        state.weeklyReports.removeAll { $0.id == original.id }; state.weeklyReports.insert(report, at: 0)
        do { try persist() } catch { state = before; throw error }
        return report
    }

    public func deferWeeklyRefinement(_ original: WeeklyReport, schedule: ReviewSchedule, now: Date = .now) throws {
        var deferred = original; deferred.updatedAt = now; deferred.refinementPending = true
        _ = try commitWeeklyRefinement(deferred, expected: original, schedule: schedule, now: now)
    }

    public func deferReviewSchedule(_ expected: ReviewSchedule, noEvidence: Bool, now: Date = .now,
                                    recoveringID: UUID? = nil) throws {
        guard let i = state.reviewSchedules.firstIndex(where: { $0 == expected }) else { return }
        let before = state
        if let recoveringID {
            guard expected.recoveryTarget(in: state, at: now)?.id == recoveringID,
                  let index = state.weeklyReports.firstIndex(where: { $0.id == recoveringID }),
                  let next = expected.nextRunAt else { return }
            // Cancellation or three failed attempts end recovery for this occurrence only.
            if noEvidence || expected.failureCount >= 2 {
                state.weeklyReports[index].automaticRecoveryClosed = true
                state.reviewSchedules[i].failureCount = 0
                state.reviewSchedules[i].retryAfter = nil
            } else {
                state.reviewSchedules[i].failureCount += 1
                let delay: TimeInterval = expected.failureCount == 0 ? 120 : 240
                state.reviewSchedules[i].retryAfter = min(next, now.addingTimeInterval(delay))
            }
        } else if noEvidence {
            state.reviewSchedules[i].nextRunAt = expected.nextTrigger(after: now)
            state.reviewSchedules[i].retryAfter = nil; state.reviewSchedules[i].failureCount = 0
        } else {
            state.reviewSchedules[i].failureCount += 1
            state.reviewSchedules[i].retryAfter = now.addingTimeInterval(min(3600, 60 * pow(2, Double(min(state.reviewSchedules[i].failureCount, 6)))))
        }
        do { try persist() } catch { state = before; throw error }
    }

    public func editWeeklyReport(id: UUID, markdown: String?) throws {
        guard let i = state.weeklyReports.firstIndex(where: { $0.id == id && $0.isReadable }) else { throw WeeklyReviewError.changedSources }
        let before = state
        if let markdown {
            let text = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty && text.count <= 60_000 else { throw WeeklyReviewError.invalidTemplate }
            state.weeklyReports[i].editedMarkdown = text
            state.weeklyReports[i].refinementPending = false
        } else { state.weeklyReports[i].editedMarkdown = nil }
        state.weeklyReports[i].updatedAt = .now
        do { try persist() } catch { state = before; throw error }
    }

    @discardableResult
    public func deleteWeeklyReport(id: UUID, now: Date = .now) throws -> RecentlyDeletedMemory? {
        guard let report = state.weeklyReports.first(where: { $0.id == id }) else { return nil }
        let before = state
        var deleted = RecentlyDeletedMemory(label: report.template.name + " · " + report.period.label, reason: .noLongerNeeded,
            deletedAt: now, expiresAt: Calendar.current.date(byAdding: .day, value: 7, to: now) ?? now)
        deleted.weeklyReports = [report]
        for i in state.reviewSchedules.indices where state.reviewSchedules[i].lastReportID == id {
            state.reviewSchedules[i].nextRunAt = state.reviewSchedules[i].nextTrigger(after: now)
            state.reviewSchedules[i].lastReportID = nil
            state.reviewSchedules[i].retryAfter = nil; state.reviewSchedules[i].failureCount = 0
        }
        forgetSummaryFeedback(reportID: id)
        state.weeklyReports.removeAll { $0.id == id }; state.recentlyDeletedMemories.insert(deleted, at: 0)
        do { try persist() } catch { state = before; throw error }
        return deleted
    }

    public func updateDailySummarySettings(_ settings: DailySummarySettings) throws {
        state.dailySummarySettings = settings
        try persist()
    }

    public func upsertDailySummary(_ summary: DailySummary) throws {
        state.dailySummaries.removeAll { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }
        state.dailySummaries.append(summary)
        state.dailySummaries.sort { $0.day > $1.day }
        syncTopicRegistry(for: summary)
        try persist()
    }

    /// 每日回顾写入后补齐登记表：仅对通过主题晋升门的事项登记或刷新最近活动时间，
    /// 避免单日一次性浏览噪音污染登记表与后续提示词名额。只记录名字与时间，不含原文。
    func syncTopicRegistry(for summary: DailySummary) {
        var registry = state.topicRegistry
        let promotedFiles = DailyKnowledgeEngine().matterFiles(in: state)
        var promotedUUIDs = Set<UUID>()
        var promotedNameKeys = Set<String>()
        for file in promotedFiles {
            let canonical = state.canonicalTopicID(file.id)
            if canonical.hasPrefix("topic:"), let uuid = UUID(uuidString: String(canonical.dropFirst("topic:".count))) {
                promotedUUIDs.insert(uuid)
            }
            promotedNameKeys.insert(DailyKnowledgeEngine.topicKey(file.title))
            if let existing = registry.resolvedTopic(for: file) {
                promotedUUIDs.insert(existing.id)
                promotedNameKeys.insert(DailyKnowledgeEngine.topicKey(existing.title))
                for alias in existing.aliases { promotedNameKeys.insert(DailyKnowledgeEngine.topicKey(alias)) }
            }
        }
        func recordTopic(name: String, topicID: UUID?, status: String, occurredAt: Date) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let nameKey = DailyKnowledgeEngine.topicKey(trimmed)
            let isPromoted = (topicID.map(promotedUUIDs.contains) == true) || promotedNameKeys.contains(nameKey)
            guard isPromoted else { return }
            var topic: Topic
            if let id = topicID, let existing = registry.topic(id: id) { topic = existing }
            else { topic = registry.resolveOrCreate(name: trimmed, at: occurredAt) }
            let isNewerOpenActivity = occurredAt > (topic.lastEventAt ?? .distantPast)
                && ["pending", "blocked", "inProgress", "progressed"].contains(status)
            if isNewerOpenActivity, topic.manualLifecycle == .dormant {
                topic.manualLifecycle = nil
            } else if status == "completed", topic.manualLifecycle == .dormant {
                topic.manualLifecycle = nil
            }
            if (topic.lastEventAt ?? .distantPast) < occurredAt { topic.lastEventAt = occurredAt }
            registry.upsert(topic)
        }
        for item in summary.items {
            guard let knowledge = item.knowledge, knowledge.kind == .matter, knowledge.ownedByUser,
                  let name = knowledge.topic else { continue }
            recordTopic(name: name, topicID: knowledge.topicID, status: knowledge.status, occurredAt: summary.day)
        }
        for entry in summary.ledger where entry.kind == .matter && entry.ownedByUser {
            guard let name = entry.topic else { continue }
            recordTopic(name: name, topicID: entry.topicID, status: entry.status, occurredAt: entry.occurredAt ?? summary.day)
        }
        state.topicRegistry = registry
    }

    public func applyIntelligence(_ consolidation: IntelligenceConsolidation, for day: Date) throws {
        applyIntelligenceState(consolidation, for: day)
        try persist()
    }

    public func commitDailySummary(_ submitted: DailySummary, consolidation: IntelligenceConsolidation) throws {
        try Task.checkCancellation()
        let before = state
        var summary = submitted
        if let old = state.dailySummaries.first(where: { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }) {
            summary.versions = Array(([DailyReviewVersion(summary: old)] + (old.versions ?? [])).prefix(8))
            summary.sourceCaptureIDs = Array(Set(summary.sourceCaptureIDs + (summary.versions ?? []).flatMap(\.sourceIDs)))
        }
        state.dailySummaries.removeAll { Calendar.current.isDate($0.day, inSameDayAs: summary.day) }
        state.dailySummaries.append(summary)
        state.dailySummaries.sort { $0.day > $1.day }
        syncTopicRegistry(for: summary)
        applyIntelligenceState(consolidation, for: summary.day)
        do { try Task.checkCancellation(); try persist() } catch { state = before; throw error }
    }

    /// Updates one day's episodes and the projects touched that day. Other days' projects, user memories and routines stay.
    func projectDayFromMatters(_ day: Date) { state.projectDayFromMatters(day) }

    func applyIntelligenceState(_ consolidation: IntelligenceConsolidation, for day: Date) {
        let calendar = Calendar.current
        state.episodes.removeAll { calendar.isDate($0.day, inSameDayAs: day) }
        state.episodes.append(contentsOf: consolidation.episodes)
        state.episodes.sort { $0.startedAt > $1.startedAt }
        state.projects = consolidation.projectStates
        state.userMemories = consolidation.memories
        state.insights.removeAll { calendar.isDate($0.day, inSameDayAs: day) }
        state.insights.append(contentsOf: consolidation.insights)
        state.insights.sort { $0.createdAt > $1.createdAt }
        state.learnedRoutines = consolidation.routines
    }

    public func reviewInsight(id: UUID, rating: InsightFeedbackRating) throws {
        guard let insight = state.insights.first(where: { $0.id == id }) else { return }
        state.insightFeedback.removeAll { $0.insightID == id }
        state.insightFeedback.append(InsightFeedback(insightID: id, insightKind: insight.kind, rating: rating))
        try persist()
    }

    public func reviewUserMemory(id: UUID, status: MemoryReviewStatus) throws {
        guard let index = state.userMemories.firstIndex(where: { $0.id == id }) else { return }
        state.userMemories[index].status = status
        state.userMemories[index].updatedAt = .now
        try persist()
    }

    public func updateRoutine(id: UUID, status: LearnedRoutineStatus) throws {
        guard let index = state.learnedRoutines.firstIndex(where: { $0.id == id }) else { return }
        state.learnedRoutines[index].status = status
        state.learnedRoutines[index].updatedAt = .now
        try persist()
    }

    public func deleteDailySummary(id: UUID) throws {
        forgetSummaryFeedback(reportID: id)
        invalidateMemoryOutputs(sourceIDs: [id])
        state.dailySummaries.removeAll { $0.id == id }
        state.pendingPersonaRefresh.removeAll { $0 == id }
        state.syncPersonalCandidatesFromDailyReviews()
        try persist()
    }

    public func deletionImpact(for captureIDs: Set<UUID>) -> MemoryDeletionImpact {
        MemoryGovernance.impact(of: captureIDs, in: state)
    }

    /// 将记录立即移出所有在线读取路径，并保留七天可恢复快照。
    @discardableResult
    public func moveCapturesToRecentlyDeleted(
        ids: Set<UUID>,
        reason: MemoryDeletionReason,
        suppressSimilar: Bool,
        now: Date = .now
    ) throws -> RecentlyDeletedMemory? {
        let previousState = state
        var removedCaptures = state.captures.filter { ids.contains($0.id) }
        guard !removedCaptures.isEmpty else { return nil }
        // Hydrate cold recognition into the 7-day soft-delete bundle so restore recovers it completely.
        if let db = archiveStore {
            for idx in removedCaptures.indices where removedCaptures[idx].hasRecognition && removedCaptures[idx].recognition == nil {
                removedCaptures[idx].recognition = try? db.loadRecognition(for: removedCaptures[idx].id)
            }
        }
        let actualIDs = Set(removedCaptures.map(\.id))
        let removedSummaries = state.dailySummaries.filter { !$0.sourceCaptureIDs.filter(actualIDs.contains).isEmpty }
        let removedMessages = state.messages.filter { $0.role == .assistant && !$0.citations.filter(actualIDs.contains).isEmpty }
        let removedReminders = state.reminders.filter { $0.status != .planned && $0.origin != .manual && !$0.sourceCaptureIDs.filter(actualIDs.contains).isEmpty }
        let removedEpisodes = state.episodes.filter { !$0.evidenceIDs.filter(actualIDs.contains).isEmpty }
        let affectedProjects = state.projects.filter { !$0.evidenceIDs.filter(actualIDs.contains).isEmpty }
        let removedMemories = state.userMemories.filter { !$0.evidenceIDs.filter(actualIDs.contains).isEmpty }
        let removedInsights = state.insights.filter { !$0.evidenceIDs.filter(actualIDs.contains).isEmpty }
        let removedInsightIDs = Set(removedInsights.map(\.id))
        let removedFeedback = state.insightFeedback.filter { removedInsightIDs.contains($0.insightID) }
        let removedRoutines = state.learnedRoutines.filter { !$0.evidenceIDs.filter(actualIDs.contains).isEmpty }
        let checkpointHashes = Dictionary(uniqueKeysWithValues: actualIDs.compactMap { id in
            state.reminderDiscoveryCheckpoint.processedCaptureHashes[id.uuidString].map { (id.uuidString, $0) }
        })
        var addedRules: [MemorySuppressionRule] = []
        if suppressSimilar {
            let candidates = removedCaptures.compactMap { capture in
                MemorySuppressionRule.phrase(for: capture).map {
                    MemorySuppressionRule(phrase: $0, sourceBundleIdentifier: capture.sourceBundleIdentifier, reason: reason)
                }
            }
            var seen = Set(state.memorySuppressionRules.map { "\($0.sourceBundleIdentifier ?? "*")|\($0.normalizedPhrase)" })
            addedRules = candidates.filter { rule in
                seen.insert("\(rule.sourceBundleIdentifier ?? "*")|\(rule.normalizedPhrase)").inserted
            }
            state.memorySuppressionRules.append(contentsOf: addedRules)
        }
        let calendar = Calendar.current
        let days = Set(removedCaptures.map { calendar.startOfDay(for: $0.createdAt) })
            .union(Set(removedSummaries.map { calendar.startOfDay(for: $0.day) }))
            .sorted()
        var transaction = RecentlyDeletedMemory(
            label: removedCaptures.count == 1 ? (removedCaptures[0].summary ?? "1 条记忆") : "\(removedCaptures.count) 条记忆",
            reason: reason,
            deletedAt: now,
            expiresAt: calendar.date(byAdding: .day, value: MemoryGovernance.retentionDays, to: now) ?? now,
            captures: removedCaptures,
            summaries: removedSummaries,
            messages: removedMessages,
            reminders: removedReminders,
            episodes: removedEpisodes,
            projects: affectedProjects,
            userMemories: removedMemories,
            insights: removedInsights,
            insightFeedback: removedFeedback,
            routines: removedRoutines,
            checkpointHashes: checkpointHashes,
            affectedDays: days,
            previousConversationSummary: state.conversationSummary,
            previousConversationSummaryCoveredMessageCount: state.conversationSummaryCoveredMessageCount,
            addedSuppressionRuleIDs: addedRules.map(\.id)
        )
        var knowledgeSnapshot = MemoryKnowledge()
        knowledgeSnapshot.claims = state.memoryKnowledge.claims.filter { !Set($0.sourceIDs).isDisjoint(with: actualIDs) }
        knowledgeSnapshot.entities = state.memoryKnowledge.entities.filter { !Set($0.sourceIDs).isDisjoint(with: actualIDs) }
        let affectedKeys = Set(knowledgeSnapshot.claims.map(\.key))
        knowledgeSnapshot.suppressedKeys = state.memoryKnowledge.suppressedKeys.filter(affectedKeys.contains)
        let meetingIDs = Set(removedCaptures.compactMap(\.meetingSessionID)).filter { id in
            state.captures.filter { $0.meetingSessionID == id }.allSatisfy { actualIDs.contains($0.id) }
        }
        transaction.meetingSessions = state.workflow.meetings.filter { meetingIDs.contains($0.id) }
        state.workflow.meetings.removeAll { meetingIDs.contains($0.id) }
        transaction.memoryKnowledge = knowledgeSnapshot
        transaction.weeklyReports = state.weeklyReports.filter { !$0.sourceIDs.isDisjoint(with: actualIDs) }
        transaction.topicReviews = state.topicReviews.filter { !Set($0.sourceVersions.keys).isDisjoint(with: actualIDs) }
        transaction.topicGroups = state.topicGroups.filter { !Set($0.sourceIDs ?? []).isDisjoint(with: actualIDs) }
        transaction.matterCorrections = state.matterCorrections.filter { !Set($0.evidenceIDs).isDisjoint(with: actualIDs) }
        state.matterCorrections.removeAll { !Set($0.evidenceIDs).isDisjoint(with: actualIDs) }
        state.topicRegistry.organization?.purge(actualIDs)
        state.todayDecisions = state.todayDecisions.filter { $0.value.sources.isDisjoint(with: actualIDs) }
        state.dismissedTodayHints = state.dismissedTodayHints.filter { $0.value.sources.isDisjoint(with: actualIDs) }
        state.captures.removeAll { actualIDs.contains($0.id) }
        state.dailySummaries.removeAll { summary in removedSummaries.contains(where: { $0.id == summary.id }) }
        state.messages.removeAll { message in removedMessages.contains(where: { $0.id == message.id }) }
        for i in state.messages.indices where state.messages[i].role == .assistant {
            state.messages[i].purgeRevisions(referencing: actualIDs)
        }
        for i in state.reminders.indices where state.reminders[i].status == .planned && !Set(state.reminders[i].sourceCaptureIDs).isDisjoint(with: actualIDs) {
            state.reminders[i].sourceCaptureIDs.removeAll { actualIDs.contains($0) }
            state.reminders[i].analysis = nil
        }
        state.reminders.removeAll { reminder in removedReminders.contains(where: { $0.id == reminder.id }) }
        state.reminderLearningProfile.removeHistorySources(actualIDs)
        state.chatFeedbackProfile.purgeSources(actualIDs)
        state.episodes.removeAll { episode in removedEpisodes.contains(where: { $0.id == episode.id }) }
        state.projects = state.projects.compactMap { project in
            guard actualIDs.contains(where: project.evidenceIDs.contains) else { return project }
            return nil
        }
        state.userMemories.removeAll { memory in removedMemories.contains(where: { $0.id == memory.id }) }
        state.insights.removeAll { insight in removedInsights.contains(where: { $0.id == insight.id }) }
        state.insightFeedback.removeAll { removedInsightIDs.contains($0.insightID) }
        state.learnedRoutines.removeAll { routine in removedRoutines.contains(where: { $0.id == routine.id }) }
        for day in days { projectDayFromMatters(day) }
        for id in actualIDs { state.reminderDiscoveryCheckpoint.processedCaptureHashes.removeValue(forKey: id.uuidString) }
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        state.recentlyDeletedMemories.insert(transaction, at: 0)
        state.pendingRecoveryCleanup = true
        do {
            for path in transaction.screenshotPaths { try storage.moveScreenshotToRecentlyDeleted(relativePath: path) }
            try persist()
        } catch {
            state = previousState
            for path in transaction.screenshotPaths { try? storage.restoreScreenshot(relativePath: path) }
            throw error
        }
        return transaction
    }

    @discardableResult
    public func moveDailySummaryToRecentlyDeleted(
        id: UUID,
        reason: MemoryDeletionReason = .noLongerNeeded,
        now: Date = .now
    ) throws -> RecentlyDeletedMemory? {
        guard let summary = state.dailySummaries.first(where: { $0.id == id }) else { return nil }
        let transaction = RecentlyDeletedMemory(
            label: summary.day.formatted(date: .abbreviated, time: .omitted) + " 的每日总结",
            reason: reason,
            deletedAt: now,
            expiresAt: Calendar.current.date(byAdding: .day, value: MemoryGovernance.retentionDays, to: now) ?? now,
            summaries: [summary],
            affectedDays: [summary.day]
        )
        forgetSummaryFeedback(reportID: id)
        state.dailySummaries.removeAll { $0.id == id }
        state.memoryKnowledge.ledgerInputStamp = nil
        state.syncPersonalCandidatesFromDailyReviews(now: now)
        DailyReviewReminderEngine.reconcile(&state, now: now)
        projectDayFromMatters(summary.day)
        state.recentlyDeletedMemories.insert(transaction, at: 0)
        try persist()
        return transaction
    }

    @discardableResult
    public func removeDailySummaryItem(
        summaryID: UUID,
        itemID: UUID,
        reason: MemoryDeletionReason,
        now: Date = .now
    ) throws -> RecentlyDeletedMemory? {
        guard let index = state.dailySummaries.firstIndex(where: { $0.id == summaryID }),
              let item = state.dailySummaries[index].items.first(where: { $0.id == itemID }) else { return nil }
        let original = state.dailySummaries[index]
        let transaction = RecentlyDeletedMemory(
            label: item.title,
            reason: reason,
            deletedAt: now,
            expiresAt: Calendar.current.date(byAdding: .day, value: MemoryGovernance.retentionDays, to: now) ?? now,
            summaries: [original],
            affectedDays: [original.day]
        )
        state.dailySummaries[index].items.removeAll { $0.id == itemID }
        state.dailySummaries[index].ledger.removeAll { DailySummary.ledgerEntry($0, matches: item) }
        if state.dailySummaries[index].items.isEmpty
            || DailySummary.overview(state.dailySummaries[index].modelOverview, mentions: item) {
            state.dailySummaries[index].modelOverview = nil
        }
        state.dailySummaries[index].content = state.dailySummaries[index].modelCoverage == nil
            ? DailySummaryItemParser.markdown(from: state.dailySummaries[index].items)
            : DailySummaryItemParser.reviewedMarkdown(from: state.dailySummaries[index].items)
        if item.section.canonical == .actions {
            let itemEvidence = Set(item.evidenceIDs)
            state.dailySummaries[index].todos.removeAll { todo in
                todo.id == item.actionCandidateID || todo.title == item.title || (!itemEvidence.isEmpty && !todo.sourceCaptureIDs.filter(itemEvidence.contains).isEmpty)
            }
        }
        state.memoryKnowledge.ledgerInputStamp = nil
        state.syncPersonalCandidatesFromDailyReviews(now: now)
        DailyReviewReminderEngine.reconcile(&state, now: now)
        projectDayFromMatters(original.day)
        state.recentlyDeletedMemories.insert(transaction, at: 0)
        try persist()
        return transaction
    }

    @discardableResult
    public func restoreRecentlyDeleted(id: UUID, now: Date = .now) throws -> RecentlyDeletedMemory? {
        let previousState = state
        guard let index = state.recentlyDeletedMemories.firstIndex(where: { $0.id == id }) else { return nil }
        guard state.recentlyDeletedMemories[index].expiresAt > now else {
            throw RecentlyDeletedRestoreError.expired
        }
        let transaction = state.recentlyDeletedMemories.remove(at: index)
        let captureIDs = Set(transaction.captures.map(\.id))
        var restoredRecognitionUpserts: [UUID: CaptureRecognition] = [:]
        var restoredCaptures: [CaptureRecord] = []
        for var cap in transaction.captures {
            if let rec = cap.recognition {
                restoredRecognitionUpserts[cap.id] = rec
                cap.hasRecognition = true
                cap.recognition = nil
            }
            restoredCaptures.append(cap)
        }
        state.captures.removeAll { captureIDs.contains($0.id) }
        state.captures.append(contentsOf: restoredCaptures)
        state.captures.sort { $0.createdAt > $1.createdAt }
        for summary in transaction.summaries {
            state.dailySummaries.removeAll { $0.id == summary.id || Calendar.current.isDate($0.day, inSameDayAs: summary.day) }
            state.dailySummaries.append(summary)
        }
        state.dailySummaries.sort { $0.day > $1.day }
        let groupedMembers = Set(state.topicGroups.flatMap(\.memberIDs))
        let restoredGroups = (transaction.topicGroups ?? []).filter { Set($0.memberIDs).isDisjoint(with: groupedMembers) }
        Self.restoreUnique(restoredGroups, to: &state.topicGroups, id: \.id)
        Self.restoreUnique(transaction.weeklyReports ?? [], to: &state.weeklyReports, id: \.id)
        Self.restoreUnique(transaction.topicReviews ?? [], to: &state.topicReviews, id: \.id)
        Self.restoreUnique(transaction.messages, to: &state.messages, id: \.id)
        state.messages.sort { $0.createdAt < $1.createdAt }
        Self.restoreUnique(transaction.reminders, to: &state.reminders, id: \.id)
        Self.restoreUnique(transaction.meetingSessions ?? [], to: &state.workflow.meetings, id: \.id)
        let calendar = Calendar.current
        state.episodes.removeAll { episode in transaction.affectedDays.contains(where: { calendar.isDate(episode.day, inSameDayAs: $0) }) }
        Self.restoreUnique(transaction.episodes, to: &state.episodes, id: \.id)
        Self.restoreUnique(transaction.matterCorrections ?? [], to: &state.matterCorrections, id: \.id)
        for project in transaction.projects {
            state.projects.removeAll { $0.projectKey == project.projectKey }
            state.projects.append(project)
        }
        let memoryKeys = Set(transaction.userMemories.map(\.key))
        state.userMemories.removeAll { memoryKeys.contains($0.key) }
        Self.restoreUnique(transaction.userMemories, to: &state.userMemories, id: \.id)
        state.insights.removeAll { insight in transaction.affectedDays.contains(where: { calendar.isDate(insight.day, inSameDayAs: $0) }) }
        Self.restoreUnique(transaction.insights, to: &state.insights, id: \.id)
        Self.restoreUnique(transaction.insightFeedback, to: &state.insightFeedback, id: \.id)
        let routineKeys = Set(transaction.routines.map(\.key))
        state.learnedRoutines.removeAll { routineKeys.contains($0.key) }
        Self.restoreUnique(transaction.routines, to: &state.learnedRoutines, id: \.id)
        state.reminderDiscoveryCheckpoint.processedCaptureHashes.merge(transaction.checkpointHashes) { _, restored in restored }
        if !transaction.captures.isEmpty {
            state.conversationSummary = transaction.previousConversationSummary
            state.conversationSummaryCoveredMessageCount = transaction.previousConversationSummaryCoveredMessageCount
        }
        let addedRuleIDs = Set(transaction.addedSuppressionRuleIDs)
        state.memorySuppressionRules.removeAll { addedRuleIDs.contains($0.id) }
        if let knowledge = transaction.memoryKnowledge {
            Self.restoreUnique(knowledge.claims, to: &state.memoryKnowledge.claims, id: \.id)
            let currentEntityIDs = Set(state.memoryKnowledge.entities.map(\.id))
            state.memoryKnowledge.entities += knowledge.entities.filter { !currentEntityIDs.contains($0.id) }
            state.memoryKnowledge.suppressedKeys = (state.memoryKnowledge.suppressedKeys + knowledge.suppressedKeys).memoryUnique()
        }
        if !transaction.captures.isEmpty { applyKnowledge(MemoryKnowledgeEngine().reconcile(state, force: true)) }
        if !transaction.summaries.isEmpty {
            state.memoryKnowledge.ledgerInputStamp = nil
            for summary in transaction.summaries {
                syncTopicRegistry(for: summary)
                projectDayFromMatters(summary.day)
            }
            state.syncPersonalCandidatesFromDailyReviews(now: now)
            DailyReviewReminderEngine.reconcile(&state, now: now)
        }
        do {
            for path in transaction.screenshotPaths { try storage.restoreScreenshot(relativePath: path) }
            try persist(recognitionUpserts: restoredRecognitionUpserts)
        } catch {
            state = previousState
            for path in transaction.screenshotPaths { try? storage.moveScreenshotToRecentlyDeleted(relativePath: path) }
            throw error
        }
        return transaction
    }

    public func purgeRecentlyDeleted(id: UUID) throws {
        guard let item = state.recentlyDeletedMemories.first(where: { $0.id == id }) else { return }
        let before = state
        queueDeletedScreenshots(item.screenshotPaths)
        state.pendingRecoveryCleanup = true
        state.recentlyDeletedMemories.removeAll { $0.id == id }
        do { try persist() } catch { state = before; throw error }
        _ = try retryPendingFileCleanup()
    }

    @discardableResult
    public func purgeExpiredRecentlyDeleted(now: Date = .now) throws -> Int {
        let expired = state.recentlyDeletedMemories.filter { $0.expiresAt <= now }
        guard !expired.isEmpty else { return 0 }
        let before = state
        queueDeletedScreenshots(expired.flatMap(\.screenshotPaths))
        state.pendingRecoveryCleanup = true
        let ids = Set(expired.map(\.id))
        state.recentlyDeletedMemories.removeAll { ids.contains($0.id) }
        do { try persist() } catch { state = before; throw error }
        _ = try retryPendingFileCleanup()
        return expired.count
    }

    public func removeSuppressionRule(id: UUID) throws {
        state.memorySuppressionRules.removeAll { $0.id == id }
        try persist()
    }

    private static func restoreUnique<Element, ID: Hashable>(_ values: [Element], to target: inout [Element], id: KeyPath<Element, ID>) {
        let ids = Set(values.map { $0[keyPath: id] })
        target.removeAll { ids.contains($0[keyPath: id]) }
        target.append(contentsOf: values)
    }

    public func clearDailySummaries() throws {
        for id in state.dailySummaries.map(\.id) { forgetSummaryFeedback(reportID: id) }
        state.dailySummaries = []
        try persist()
    }

    public func clearPersonalIntelligence() throws {
        for key in state.todayDecisions.keys {
            state.todayDecisions[key]?.completionHour = nil
            state.todayDecisions[key]?.vote = nil
        }
        state.todayDecisions = state.todayDecisions.filter { !$0.value.isEmpty }
        state.dismissedTodayHints = [:]
        state.memoryKnowledge = MemoryKnowledge()
        state.episodes = []
        state.projects = []
        state.userMemories = []
        state.insights = []
        state.insightFeedback = []
        state.learnedRoutines = []
        try persist()
    }

    /// 永久清除全部记忆内容，但保留用户的事件、隐私、模型与定时设置。
    public func clearAllMemoryData() throws {
        let before = state
        let activePaths = (state.captures.compactMap(\.imageRelativePath) + state.memoryKnowledge.pendingScreenshotDeletions).memoryUnique()
        let deletedPaths = state.recentlyDeletedMemories.flatMap(\.screenshotPaths)
        state.dataGeneration = UUID()
        state.captures = []
        state.todayDecisions = [:]
        state.dismissedTodayHints = [:]
        state.topicRegistry = TopicRegistry()
        state.topicAliases = [:]
        state.messages = []
        state.reminders = []
        state.reminderDiscoveryCheckpoint = ReminderDiscoveryCheckpoint()
        state.reminderLearningProfile = ReminderLearningProfile()
        state.chatFeedbackProfile = ChatFeedbackProfile()
        state.dailySummaries = []
        state.weeklyReports = []
        state.reviewCategories = [:]
        state.topicGroups = []
        state.conversationSummary = nil
        state.conversationSummaryCoveredMessageCount = 0
        state.memoryKnowledge = MemoryKnowledge()
        state.episodes = []
        state.projects = []
        state.userMemories = []
        state.insights = []
        state.insightFeedback = []
        state.learnedRoutines = []
        state.recentlyDeletedMemories = []
        state.memorySuppressionRules = []
        state.matterCorrections = []
        state.summaryFeedback = []
        state.understandingJobs = []
        state.dismissedExperienceIDs = []
        state.workflow.meetings = []
        state.topicReviews = []
        state.dailyReviewCheckpoints = []
        state.pendingDailyReviewMaintenance = []
        state.dailyReviewAttemptedDays = []
        state.dailyReviewScheduledRefreshTriggers = [:]
        state.pendingPersonaRefresh = []
        state.personaTraitObservations = []
        state.personaTraits = []
        state.dismissedPersonaDimensions = []
        state.personaRefreshJobs = []; state.personaProfileRevision = UUID()
        state.rejectedPersonaEvidence = []
        state.cognition.clearDerivedData(keepSuppressedKeys: false)
        state.attentionInbox.removeAll { $0.kind == .cognition }
        try? intelligenceIndex?.clearConceptVectors()
        state.pendingFileDeletions = ((state.pendingFileDeletions ?? []) + activePaths + deletedPaths.map { "Recently Deleted/Screenshots/" + URL(fileURLWithPath: $0).lastPathComponent } + managedScreenshotFiles()).memoryUnique()
        state.pendingRecoveryCleanup = true
        let beforeArchive = conversationArchive
        conversationArchive = ConversationArchive()
        _ = conversationArchive.ensureActiveThread()
        do {
            try saveConversationArchiveToStore()
            try persist(purgeDeleted: true)
            if FileManager.default.fileExists(atPath: storage.conversationURL.path) {
                try? FileManager.default.removeItem(at: storage.conversationURL)
            }
        } catch {
            state = before
            conversationArchive = beforeArchive
            throw error
        }
        conversationID = UUID()
        _ = try retryPendingFileCleanup()
    }

    public func updateConversationSummary(_ summary: String?, coveredMessageCount: Int, inConversation expectedID: UUID? = nil) throws {
        if expectedID != nil { try Task.checkCancellation() }
        if let expectedID, expectedID != conversationID { throw CancellationError() }
        state.conversationSummary = summary
        state.conversationSummaryCoveredMessageCount = coveredMessageCount
        try persistConversation(touchUpdatedAt: false)
        try persistReviewState(invalidateAnalysis: false)
    }

    public func addCapture(_ capture: CaptureRecord) throws {
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        let before = state
        var inMemory = capture
        if capture.recognition != nil {
            inMemory.hasRecognition = true
            inMemory.recognition = nil
        }
        state.captures.insert(inMemory, at: 0)
        do {
            try persistAppended(capture)
        } catch {
            state = before
            throw error
        }
    }

    /// Direct single-row SQLite fast path for appending a capture (writes only 1 row + optional cold recognition).
    private func persistAppended(_ rawCapture: CaptureRecord) throws {
        chatAnalysis = nil
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        guard let db = archiveStore else {
            try writeState(recognitionUpserts: rawCapture.recognition.map { [rawCapture.id: $0] } ?? [:])
            return
        }
        do {
            captureDigest = nil
            captureContentRev &+= 1
            try ArchiveReliability.exclusive(storage) {
                lastCommittedWriteGeneration = try db.insertCapture(
                    rawCapture,
                    expectedGeneration: lastCommittedWriteGeneration
                )
            }
            if !ArchiveReliability.hasValidSQLiteMirror(storage) {
                _ = try ArchiveReliability.exclusive(storage) {
                    backupPending = try !ArchiveReliability.refreshSQLiteMirror(from: db, storage: storage)
                }
            } else {
                backupPending = true
            }
            committedState = state
            archiveRevision &+= 1
        } catch {
            if let committedState { state = committedState }
            chatAnalysis = nil
            throw error
        }
        guard !indexNeedsRebuild else { return }
        do { try intelligenceIndex?.synchronize(with: state) } catch { indexNeedsRebuild = true }
    }

    @discardableResult
    public func addManualMatter(_ note: ManualMatterNote, now: Date = .now) throws -> CaptureRecord {
        try addManualMatter(note, superseding: nil, now: now)
    }

    package func addManualMatter(_ note: ManualMatterNote, superseding item: LocalBriefing.ResumeItem?, now: Date = .now) throws -> CaptureRecord {
        let record = try note.capture(recordedAt: now)
        let previous = state
        do {
            state.captures.insert(record, at: 0)
            if let item { _ = linkTodayProgress(item, by: record.id, now: now) }
            if var topic = state.topicRegistry.topic(forName: note.title) {
                if note.status.isOpenMatter, topic.manualLifecycle == .dormant {
                    topic.manualLifecycle = nil
                } else if note.status == .completed, topic.manualLifecycle == .dormant {
                    topic.manualLifecycle = nil
                }
                if (topic.lastEventAt ?? .distantPast) < note.eventAt { topic.lastEventAt = note.eventAt }
                var registry = state.topicRegistry
                registry.upsert(topic)
                state.topicRegistry = registry
            }
            try persist()
        } catch {
            state = previous
            throw error
        }
        return record
    }

    public func deleteCapture(id: UUID) throws -> CaptureRecord? {
        let before = state
        guard let removed = removeCaptureState(id: id) else { return nil }
        state.pendingFileDeletions = ((state.pendingFileDeletions ?? []) + [removed.imageRelativePath].compactMap { $0 }).memoryUnique()
        state.pendingRecoveryCleanup = true
        do { try persist() } catch { state = before; throw error }
        _ = try retryPendingFileCleanup()
        return removed
    }

    private func removeCaptureState(id: UUID) -> CaptureRecord? { state.removeCaptureState(id: id) }

    private func saveConversationArchiveToStore() throws {
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        guard let db = archiveStore else { throw CredentialError.unavailable }
        try ArchiveReliability.exclusive(storage) {
            lastCommittedWriteGeneration = try db.saveConversationArchive(
                conversationArchive,
                expectedGeneration: lastCommittedWriteGeneration
            )
        }
        archiveRevision &+= 1
    }

    /// 会话消息直接写入 SQLite `conversation_threads` / `conversation_messages` 表，不递增 `capture_revision`。
    /// 凭据迁移未完成时整份存档只读，这里同样要拦住，否则消息会在只读状态下落盘。
    private func persistConversation(touchUpdatedAt: Bool = true) throws {
        try Task.checkCancellation()
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        conversationArchive.updateCurrentThread(
            messages: state.messages,
            summary: state.conversationSummary,
            coveredCount: state.conversationSummaryCoveredMessageCount ?? 0,
            touchUpdatedAt: touchUpdatedAt
        )
        try saveConversationArchiveToStore()
    }

    /// 返回当前激活 Session 的稳定身份及其持久化的检索范围。
    public func activeConversationState() -> (sessionID: UUID, topicID: String?, recentDays: Int?, category: MemoryScopeCategory?, appName: String?) {
        let active = conversationArchive.ensureActiveThread()
        return (active.id, active.topicID, active.recentDays, active.category, active.appName)
    }

    /// 仅更新当前 Session 的检索范围（全部记忆 / 时间 / 记忆性质 / 指定应用 / 指定主题），不切换 Session 也不清空聊天记录。
    public func updateConversationScope(
        topicID: String?,
        recentDays: Int? = nil,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil
    ) throws {
        try Task.checkCancellation()
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        let canonicalTopicID = topicID.map { state.topicRegistry.canonicalID($0) }
        let previousArchive = conversationArchive
        do {
            conversationArchive.updateCurrentScope(
                topicID: canonicalTopicID,
                recentDays: recentDays,
                category: category,
                appName: appName
            )
            try saveConversationArchiveToStore()
        } catch {
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 切到某个作用域的会话：全局传 nil，主题传主题 ID。消息互不相通。
    public func activateSession(topicID: String?) throws {
        let canonicalTopicID = topicID.map { state.topicRegistry.canonicalID($0) }
        let scope = canonicalTopicID.map(ConversationArchive.topicScope) ?? ConversationArchive.globalScope
        let current = conversationArchive.ensureActiveThread()
        guard current.scopeKey != scope || conversationArchive.activeScope != scope else { return }
        let previousState = state
        let previousArchive = conversationArchive
        do {
            try persistConversation(touchUpdatedAt: false)
            conversationArchive.activeScope = scope
            let thread = conversationArchive.ensureActiveThread(for: scope)
            state.messages = thread.messages
            state.conversationSummary = thread.conversationSummary
            state.conversationSummaryCoveredMessageCount = thread.coveredMessageCount
            // 在途回答不应再写进新切换的会话。
            conversationID = UUID()
            try saveConversationArchiveToStore()
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 返回全部有实质消息的历史会话摘要（按最近活跃时间倒序）。
    public func conversationSessions() -> [ConversationSessionSummary] {
        conversationArchive.summaries()
    }

    /// 保留当前非空会话到历史记录，并开启一个全新的空白 Session（默认回到全部记忆，除非显式指定范围）。
    @discardableResult
    public func startNewConversation(
        topicID: String? = nil,
        recentDays: Int? = nil,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil
    ) throws -> UUID {
        try Task.checkCancellation()
        let previousState = state
        let previousArchive = conversationArchive
        let previousID = conversationID
        do {
            try persistConversation(touchUpdatedAt: false)
            let canonicalTopicID = topicID.map { state.topicRegistry.canonicalID($0) }
            let fresh = conversationArchive.startNewThread(
                topicID: canonicalTopicID,
                recentDays: recentDays,
                category: category,
                appName: appName
            )
            state.messages = fresh.messages
            state.conversationSummary = nil
            state.conversationSummaryCoveredMessageCount = 0
            conversationID = UUID()
            try saveConversationArchiveToStore()
            return fresh.id
        } catch {
            state = previousState
            conversationArchive = previousArchive
            conversationID = previousID
            throw error
        }
    }

    /// 切换到指定的历史会话线程，并返回该线程所属的主题 ID（全局为 nil）。
    @discardableResult
    public func selectConversation(id: UUID) throws -> String? {
        try selectConversationSession(id: id).topicID
    }

    /// 切换到指定的历史 Session，并返回该 Session 持久化的检索范围。
    public func selectConversationSession(id: UUID) throws -> (topicID: String?, recentDays: Int?, category: MemoryScopeCategory?, appName: String?) {
        try Task.checkCancellation()
        let previousState = state
        let previousArchive = conversationArchive
        do {
            try persistConversation(touchUpdatedAt: false)
            guard let thread = conversationArchive.selectThread(id: id) else {
                let fallback = conversationArchive.ensureActiveThread()
                return (fallback.topicID, fallback.recentDays, fallback.category, fallback.appName)
            }
            state.messages = thread.messages
            state.conversationSummary = thread.conversationSummary
            state.conversationSummaryCoveredMessageCount = thread.coveredMessageCount
            conversationID = UUID()
            try saveConversationArchiveToStore()
            return (thread.topicID, thread.recentDays, thread.category, thread.appName)
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 重命名指定历史 Session；传入空字符串或 nil 恢复自动标题。
    public func renameConversation(id: UUID, customTitle: String?) throws {
        try Task.checkCancellation()
        let previousArchive = conversationArchive
        do {
            try persistConversation(touchUpdatedAt: false)
            guard conversationArchive.renameThread(id: id, customTitle: customTitle) else { return }
            try saveConversationArchiveToStore()
        } catch {
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 设置指定历史 Session 的置顶状态。
    public func setConversationPinned(id: UUID, isPinned: Bool) throws {
        try Task.checkCancellation()
        let previousArchive = conversationArchive
        do {
            try persistConversation(touchUpdatedAt: false)
            guard conversationArchive.setThreadPinned(id: id, isPinned: isPinned) else { return }
            try saveConversationArchiveToStore()
        } catch {
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 删除单条历史 Session；若删除的是当前 Session，自动回退到最新剩余 Session 或新空白 Session。
    public func deleteConversation(id: UUID) throws {
        _ = try deleteConversationCapturingUndo(id: id)
    }

    /// 删除单条历史 Session 并返回可无损撤销的快照（含被连带标记过期的会话级记忆指令）。
    @discardableResult
    public func deleteConversationCapturingUndo(id: UUID, ttl: TimeInterval = 5, now: Date = .now) throws -> DeletedConversationUndoSnapshot? {
        try Task.checkCancellation()
        let previousState = state
        let previousArchive = conversationArchive
        let previousConversationID = conversationID
        let wasCurrent = conversationArchive.currentThreadID == id
        do {
            try persistConversation(touchUpdatedAt: false)
            guard let deleted = conversationArchive.deleteThreadCapturingSnapshot(id: id) else { return nil }
            var expiredClaims: [(id: UUID, previousValidUntil: Date?)] = []
            for i in state.memoryKnowledge.claims.indices where state.memoryKnowledge.claims[i].scope == .conversation
                && state.memoryKnowledge.claims[i].scopeID == id.uuidString
                && state.memoryKnowledge.claims[i].state == .active {
                expiredClaims.append((id: state.memoryKnowledge.claims[i].id, previousValidUntil: state.memoryKnowledge.claims[i].validUntil))
                state.memoryKnowledge.claims[i].state = .expired
                state.memoryKnowledge.claims[i].validUntil = now
            }
            if wasCurrent {
                state.messages = deleted.active.messages
                state.conversationSummary = deleted.active.conversationSummary
                state.conversationSummaryCoveredMessageCount = deleted.active.coveredMessageCount
                conversationID = UUID()
            }
            try saveConversationArchiveToStore()
            if !expiredClaims.isEmpty { try writeState() }
            return DeletedConversationUndoSnapshot(
                thread: deleted.removed,
                wasActive: deleted.wasActive,
                expiredClaims: expiredClaims,
                expiresAt: now.addingTimeInterval(ttl)
            )
        } catch {
            state = previousState
            conversationArchive = previousArchive
            conversationID = previousConversationID
            throw error
        }
    }

    /// 无损恢复此前通过 `deleteConversationCapturingUndo` 删除的会话与关联会话级指令。
    public func restoreDeletedConversation(_ snapshot: DeletedConversationUndoSnapshot) throws {
        try Task.checkCancellation()
        let previousState = state
        let previousArchive = conversationArchive
        let previousConversationID = conversationID
        do {
            try persistConversation(touchUpdatedAt: false)
            conversationArchive.restoreThread(snapshot.thread, makeActive: snapshot.wasActive)
            var restoredClaim = false
            for entry in snapshot.expiredClaims {
                if let index = state.memoryKnowledge.claims.firstIndex(where: { $0.id == entry.id }) {
                    state.memoryKnowledge.claims[index].state = .active
                    state.memoryKnowledge.claims[index].validUntil = entry.previousValidUntil
                    restoredClaim = true
                }
            }
            if snapshot.wasActive {
                state.messages = snapshot.thread.messages
                state.conversationSummary = snapshot.thread.conversationSummary
                state.conversationSummaryCoveredMessageCount = snapshot.thread.coveredMessageCount
                conversationID = UUID()
            }
            try saveConversationArchiveToStore()
            if restoredClaim { try writeState() }
        } catch {
            state = previousState
            conversationArchive = previousArchive
            conversationID = previousConversationID
            throw error
        }
    }

    /// 重新回答某条助手消息前：原地移除该轮问答（避免旧坏回答残留在上下文），并返回对应的问题文本。
    public func prepareRegeneration(removingAssistantMessageID id: UUID) throws -> String? {
        try prepareRegenerationContext(removingAssistantMessageID: id)?.question
    }

    /// 重新回答某条助手消息前：捕获该条消息已提交的负反馈纠偏信号、手动排除来源与已有版本历史，再原地移除该轮问答。
    public func prepareRegenerationContext(
        removingAssistantMessageID id: UUID,
        explicitlyExcludedSourceIDs: Set<UUID> = []
    ) throws -> (question: String, retryFeedback: ChatRetryFeedback?, preservedRevisions: [ConversationMessageRevision])? {
        try Task.checkCancellation()
        guard let assistantIndex = state.messages.firstIndex(where: { $0.id == id && $0.role == .assistant }),
              let userIndex = state.messages[..<assistantIndex].lastIndex(where: { $0.role == .user }) else {
            return nil
        }
        let previousState = state
        let previousArchive = conversationArchive
        let question = state.messages[userIndex].content
        let targetMessage = state.messages[assistantIndex]
        let preservedRevisions = targetMessage.collectedRevisions(limit: 4)
        if !explicitlyExcludedSourceIDs.isEmpty && state.chatFeedbackProfile.settings.learningEnabled {
            var updatedReasons = (targetMessage.feedbackReasons ?? []).memoryUnique()
            if !updatedReasons.contains(.irrelevantSources) {
                updatedReasons.append(.irrelevantSources)
            }
            let activeTopic = conversationArchive.ensureActiveThread().topicID
            state.chatFeedbackProfile.record(
                messageID: targetMessage.id,
                helpful: false,
                reasons: updatedReasons,
                citedSourceIDs: Array(explicitlyExcludedSourceIDs),
                topicID: activeTopic,
                answerLength: targetMessage.content.count,
                hadConclusionLead: ChatFeedbackLearning.hasConclusionLead(targetMessage.content)
            )
        }
        let retryFeedback = ChatFeedbackLearning.retryFeedback(
            for: targetMessage,
            in: state.chatFeedbackProfile,
            explicitlyExcludedSourceIDs: explicitlyExcludedSourceIDs
        )
        state.messages.removeSubrange(userIndex...)
        if (state.conversationSummaryCoveredMessageCount ?? 0) > state.messages.count {
            state.conversationSummary = nil
            state.conversationSummaryCoveredMessageCount = 0
        }
        let remainingCitations = state.messages.last(where: { $0.role == .assistant })?.citations ?? []
        conversationArchive.setCurrentCitations(remainingCitations)
        conversationID = UUID()
        do {
            try persistConversation()
            if !explicitlyExcludedSourceIDs.isEmpty && state.chatFeedbackProfile.settings.learningEnabled {
                try writeState()
            }
            return (question: question, retryFeedback: retryFeedback, preservedRevisions: preservedRevisions)
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 在某条助手消息的多个重答版本之间切换（`< 1 / 2 >`），支持随时对比或回退到上一版。
    @discardableResult
    public func switchAssistantMessageVersion(messageID id: UUID, toIndex index: Int) throws -> Bool {
        try Task.checkCancellation()
        guard let msgIndex = state.messages.firstIndex(where: { $0.id == id && $0.role == .assistant }) else {
            return false
        }
        let previousState = state
        let previousArchive = conversationArchive
        guard state.messages[msgIndex].applyRevision(at: index) else { return false }
        if state.messages.last(where: { $0.role == .assistant })?.id == id {
            conversationArchive.setCurrentCitations(state.messages[msgIndex].citations)
        }
        do {
            try persistConversation(touchUpdatedAt: false)
            return true
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 编辑某条用户提问并重发前：原地移除从该条提问起的后续轮次，准备在同一 Session 内重新提问。
    public func prepareEditResend(fromUserMessageID id: UUID) throws -> Bool {
        try Task.checkCancellation()
        guard let userIndex = state.messages.firstIndex(where: { $0.id == id && $0.role == .user }) else {
            return false
        }
        let previousState = state
        let previousArchive = conversationArchive
        state.messages.removeSubrange(userIndex...)
        if (state.conversationSummaryCoveredMessageCount ?? 0) > state.messages.count {
            state.conversationSummary = nil
            state.conversationSummaryCoveredMessageCount = 0
        }
        let remainingCitations = state.messages.last(where: { $0.role == .assistant })?.citations ?? []
        conversationArchive.setCurrentCitations(remainingCitations)
        conversationID = UUID()
        do {
            try persistConversation()
            return true
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 中断在途生成：旋转会话运行时身份阻断迟到写入，并在已有流式正文时将其落盘保留。
    @discardableResult
    public func cancelCurrentGeneration(
        preservingReply reply: ConversationMessage? = nil,
        fallbackUserMessage: ConversationMessage? = nil
    ) throws -> Bool {
        conversationID = UUID()
        guard let reply, reply.role == .assistant,
              !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let previousState = state
        let previousArchive = conversationArchive
        if state.messages.last(where: { $0.role != .system })?.role != .user {
            if let fallbackUserMessage, fallbackUserMessage.role == .user,
               !state.messages.contains(where: { $0.id == fallbackUserMessage.id }) {
                state.messages.append(fallbackUserMessage)
            } else {
                return false
            }
        }
        guard !state.messages.contains(where: { $0.id == reply.id }) else { return false }
        state.messages.append(reply)
        do {
            try persistConversation()
            return true
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 删除某个作用域的会话（删除主题时联动）。
    public func deleteSession(topicID: String) throws {
        let canonical = state.topicRegistry.canonicalID(topicID)
        let previousState = state
        let previousArchive = conversationArchive
        let previousActiveID = conversationArchive.currentThreadID
        let removedCanonical = conversationArchive.deleteThreads(forTopicID: canonical)
        let removedRaw = canonical != topicID ? conversationArchive.deleteThreads(forTopicID: topicID) : false
        guard removedCanonical || removedRaw else { return }
        let active = conversationArchive.ensureActiveThread()
        if active.id != previousActiveID {
            state.messages = active.messages
            state.conversationSummary = active.conversationSummary
            state.conversationSummaryCoveredMessageCount = active.coveredMessageCount
            conversationID = UUID()
        }
        do {
            try saveConversationArchiveToStore()
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    /// 当前会话上一轮回答引用的来源，追问时优先作为候选。
    public func lastCitedSourceIDs() -> [UUID] {
        conversationArchive.currentCitations()
    }

    /// 只写回答案所属的会话：发起后被切走或清空的答案不再改任何会话。
    public func recordAnswerCitations(_ ids: [UUID], inConversation expectedID: UUID, topicID: String? = nil) {
        guard expectedID == conversationID else { return }
        conversationArchive.setCurrentCitations(ids)
    }

    func addAnswer(_ message: ConversationMessage, inConversation expectedID: UUID, topicID: String?) throws {
        try Task.checkCancellation()
        guard expectedID == conversationID else { throw CancellationError() }
        let previous = conversationArchive
        recordAnswerCitations(message.citations, inConversation: expectedID, topicID: topicID)
        do { try addMessage(message, inConversation: expectedID) }
        catch { conversationArchive = previous; throw error }
    }

    public func addMessage(_ message: ConversationMessage, inConversation expectedID: UUID? = nil) throws {
        if expectedID != nil { try Task.checkCancellation() }
        if let expectedID, expectedID != conversationID { throw CancellationError() }
        let before = state
        var message = message
        if message.role == .assistant {
            message.sourceVersions = Dictionary(uniqueKeysWithValues: message.citations.compactMap { id in
                state.captures.first(where: { $0.id == id }).map { (id.uuidString, CaptureUnderstandingEngine.sourceVersion($0, in: state)) }
            })
        }
        state.messages.append(message)
        do { try persistConversation() } catch { state = before; throw error }
    }

    public func rateMessage(id: UUID, helpful: Bool?, reasons: [ChatFeedbackReason]? = nil) throws {
        guard let index = state.messages.firstIndex(where: { $0.id == id && $0.role == .assistant }) else { return }
        let previousState = state
        let previousArchive = conversationArchive
        let resolvedReasons: [ChatFeedbackReason]
        if helpful == false {
            resolvedReasons = (reasons ?? state.messages[index].feedbackReasons ?? []).memoryUnique()
        } else {
            resolvedReasons = []
        }
        let topicID = conversationArchive.ensureActiveThread().topicID
        let targetMessage = state.messages[index]
        do {
            state.messages[index].helpful = helpful
            state.messages[index].feedbackReasons = (helpful == false && !resolvedReasons.isEmpty) ? resolvedReasons : nil
            state.chatFeedbackProfile.record(
                messageID: targetMessage.id,
                helpful: helpful,
                reasons: resolvedReasons,
                citedSourceIDs: targetMessage.citations,
                topicID: topicID,
                answerLength: targetMessage.content.count,
                hadConclusionLead: ChatFeedbackLearning.hasConclusionLead(targetMessage.content)
            )
            try persistConversation()
            try persist()
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    public func updateChatFeedbackSettings(_ settings: ChatFeedbackSettings) throws {
        let previousState = state
        do {
            state.chatFeedbackProfile.settings = settings
            try persist()
        } catch {
            state = previousState
            throw error
        }
    }

    public func clearChatFeedbackLearning() throws {
        let previousState = state
        let previousArchive = conversationArchive
        do {
            state.chatFeedbackProfile.clearEntries()
            for index in state.messages.indices where state.messages[index].role == .assistant {
                state.messages[index].helpful = nil
                state.messages[index].feedbackReasons = nil
            }
            for tIdx in conversationArchive.threads.indices {
                for mIdx in conversationArchive.threads[tIdx].messages.indices where conversationArchive.threads[tIdx].messages[mIdx].role == .assistant {
                    conversationArchive.threads[tIdx].messages[mIdx].helpful = nil
                    conversationArchive.threads[tIdx].messages[mIdx].feedbackReasons = nil
                }
            }
            try persistConversation(touchUpdatedAt: false)
            try persist()
        } catch {
            state = previousState
            conversationArchive = previousArchive
            throw error
        }
    }

    public func replaceReminders(_ reminders: [ReminderCandidate]) throws {
        state.reminders = reminders
        try persist()
    }

    public func commitReminderDiscovery(
        reminders: [ReminderCandidate],
        checkpoint: ReminderDiscoveryCheckpoint
    ) throws {
        state.reminders = reminders
        state.reminderDiscoveryCheckpoint = checkpoint
        try persist()
    }

    public func updateReminder(_ reminder: ReminderCandidate) throws {
        let previous = state
        let wasExisting = state.reminders.contains(where: { $0.id == reminder.id })
        if let index = state.reminders.firstIndex(where: { $0.id == reminder.id }) {
            state.reminders[index] = reminder
        } else {
            state.reminders.insert(reminder, at: 0)
        }
        recordCognitionReminderConversionIfNeeded(for: reminder, wasExisting: wasExisting, now: reminder.updatedAt)
        do {
            if reminder.origin == .manual && reminder.sourceCaptureIDs.isEmpty {
                try persistReviewState()
            } else { try persist() }
        } catch { state = previous; throw error }
    }

    /// 将提醒状态与用户反馈一次写入，避免只保存了其中一部分。
    public func updateReminder(
        _ reminder: ReminderCandidate,
        learningProfile: ReminderLearningProfile
    ) throws {
        try saveReminder(reminder, learningProfile: learningProfile, isCompletion: false)
    }

    public func completeReminder(_ original: ReminderCandidate, updated: ReminderCandidate, semanticKey: String) throws {
        guard updated.id == original.id, state.reminders.contains(original),
              original.status == .planned || original.status.needsNotification else {
            throw DailyReviewActionError.changed
        }
        var profile = state.reminderLearningProfile
        profile.record(.completed, semanticKey: semanticKey)
        try saveReminder(updated, learningProfile: profile, isCompletion: true)
    }

    private func saveReminder(_ reminder: ReminderCandidate, learningProfile: ReminderLearningProfile, isCompletion: Bool) throws {
        let previous = state
        let wasExisting = state.reminders.contains(where: { $0.id == reminder.id })
        if let index = state.reminders.firstIndex(where: { $0.id == reminder.id }) {
            state.reminders[index] = reminder
        } else {
            state.reminders.insert(reminder, at: 0)
        }
        recordCognitionReminderConversionIfNeeded(for: reminder, wasExisting: wasExisting, now: reminder.updatedAt)
        state.reminderLearningProfile = learningProfile
        if reminder.status == .completed || reminder.status == .cancelled || reminder.status == .dismissed {
            let sources = Set(reminder.sourceCaptureIDs)
            for i in state.dailySummaries.indices {
                for j in state.dailySummaries[i].todos.indices {
                    let action = state.dailySummaries[i].todos[j]
                    guard action.id == reminder.id || (action.title == reminder.title && !sources.isDisjoint(with: action.sourceCaptureIDs)) else { continue }
                    state.dailySummaries[i].todos[j].status = reminder.status == .completed ? .completed : .ignored
                }
            }
        }
        do {
            if isCompletion {
                try persistReviewState(indexChanged: true)
            } else if reminder.origin == .manual && reminder.sourceCaptureIDs.isEmpty {
                try persistReviewState()
            } else { try persist() }
        } catch { state = previous; throw error }
    }

    public func removeReminders(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        state.reminders.removeAll { ids.contains($0.id) }
        try persist()
    }

    /// 批量忽略尚未被用户确认的候选提醒；已安排的系统通知不会受到影响。
    @discardableResult
    public func dismissAllProposedReminders() throws -> Int {
        var dismissedCount = 0
        var learningProfile = state.reminderLearningProfile
        state.reminders = state.reminders.map { reminder in
            guard reminder.status == .proposed else { return reminder }
            var updated = reminder
            updated.status = .dismissed
            updated.dismissedUntil = Calendar.current.date(byAdding: .day, value: 30, to: .now)
            updated.updatedAt = .now
            updated.closedAt = updated.updatedAt
            let semanticKey = reminder.semanticKey.isEmpty
                ? String(reminder.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).filter { $0.isLetter || $0.isNumber })
                : reminder.semanticKey
            learningProfile.record(.dismissed, semanticKey: semanticKey)
            dismissedCount += 1
            return updated
        }
        guard dismissedCount > 0 else { return 0 }
        state.reminderLearningProfile = learningProfile
        let dismissedIDs = Set(state.reminders.filter { $0.status == .dismissed }.map(\.id))
        for i in state.dailySummaries.indices {
            for j in state.dailySummaries[i].todos.indices where dismissedIDs.contains(state.dailySummaries[i].todos[j].id) {
                state.dailySummaries[i].todos[j].status = .ignored
            }
        }
        try persist()
        return dismissedCount
    }

    public func clearReminderData() throws {
        state.reminders = []
        state.reminderDiscoveryCheckpoint = ReminderDiscoveryCheckpoint()
        state.reminderLearningProfile = ReminderLearningProfile()
        try persist()
    }

    /// New captures are inserted at index 0, so a 12-second window only needs the newest records.
    public func hasRecentHash(_ hash: String, within seconds: TimeInterval = 12, now: Date = .now) -> Bool {
        state.captures.prefix(Self.recentCaptureWindow).contains { record in
            record.contentHash == hash && now.timeIntervalSince(record.createdAt) <= seconds
        }
    }

    /// Consecutive screenshots of the same screen differ by a clock tick or cursor, so an exact hash
    /// misses them. A capture from the same app within the window whose lines are almost all already
    /// recorded adds nothing but duplicate evidence.
    public func hasRecentNearDuplicate(text: String, bundleIdentifier: String?, within seconds: TimeInterval = 12,
                                       threshold: Double = 0.9, now: Date = .now) -> Bool {
        let lines = CaptureTextFingerprint.lines(text)
        guard lines.count >= 4 else { return false }
        return state.captures.prefix(Self.recentCaptureWindow).contains { record in
            guard now.timeIntervalSince(record.createdAt) <= seconds, record.eventTemplate != .dailyReview,
                  record.sourceBundleIdentifier == bundleIdentifier else { return false }
            let other = CaptureTextFingerprint.lines(record.ocrText)
            guard !other.isEmpty else { return false }
            return Double(lines.intersection(other).count) / Double(lines.count) >= threshold
        }
    }
    private static let recentCaptureWindow = 64

    public func prune(now: Date = .now) throws -> [String] {
        let previous = state
        let previousHadRec = Set(previous.captures.filter(\.hadRecognitionData).map(\.id))
        var copy = state
        guard try copy.pruneExpiredSources(now: now) else { return state.memoryKnowledge.pendingScreenshotDeletions }
        let clearedRecognitions = Set(copy.captures.filter { previousHadRec.contains($0.id) && !$0.hadRecognitionData }.map(\.id))
        state = copy
        do {
            try persist(recognitionClears: clearedRecognitions, purgeDeleted: true)
        } catch {
            state = previous
            throw error
        }
        return state.memoryKnowledge.pendingScreenshotDeletions
    }

    func persist(
        preservingReviewsFrom previous: RecallState? = nil,
        recognitionClears: Set<UUID> = [],
        recognitionUpserts: [UUID: CaptureRecognition] = [:],
        purgeDeleted: Bool = false
    ) throws {
        do {
            chatAnalysis = nil
            guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
            try state.reconcileForPersistence()
            if let previous { preserveReviewHistory(from: previous) }
            let didPurge = isDeletionCommit(
                explicitPurge: purgeDeleted,
                recognitionClears: recognitionClears
            )
            try writeState(
                recognitionClears: recognitionClears,
                recognitionUpserts: recognitionUpserts,
                purgeDeleted: didPurge
            )
            if didPurge {
                do {
                    try intelligenceIndex?.synchronize(with: state, purgeDeletedText: true)
                } catch {
                    handleIndexPurgeFailure()
                }
            } else if !indexNeedsRebuild {
                do { try intelligenceIndex?.synchronize(with: state) } catch { indexNeedsRebuild = true }
            }
        } catch {
            if let committedState { state = committedState }
            chatAnalysis = nil
            throw error
        }
    }

    private func handleIndexPurgeFailure() {
        indexNeedsRebuild = true
        intelligenceIndex?.close()
        Self.removeSQLiteFiles(at: storage.intelligenceDatabaseURL)
        let marker = storage.rootURL.appendingPathComponent(".index-needs-rebuild")
        try? Data("1".utf8).write(to: marker, options: .atomic)
        intelligenceIndex = try? SQLiteIntelligenceIndex(databaseURL: storage.intelligenceDatabaseURL)
    }

    private func isDeletionCommit(explicitPurge: Bool, recognitionClears: Set<UUID>) -> Bool {
        if explicitPurge || !recognitionClears.isEmpty || state.pendingRecoveryCleanup == true {
            return true
        }
        if let prev = committedState {
            if state.captures.count < prev.captures.count { return true }
            if state.recentlyDeletedMemories.count < prev.recentlyDeletedMemories.count { return true }
        }
        return false
    }

    /// Only review-owned fields changed. Full reconciliation/index maintenance follows
    /// on the existing maintenance cycle; queries use their memory fallback meanwhile.
    func persistReviewState(indexChanged: Bool = false, invalidateAnalysis: Bool = true) throws {
        _ = try persistReviewStateMeasured(indexChanged: indexChanged, invalidateAnalysis: invalidateAnalysis)
    }

    private func persistReviewStateMeasured(indexChanged: Bool = false, invalidateAnalysis: Bool = true) throws -> ArchiveWriteMetrics {
        do {
            if invalidateAnalysis { chatAnalysis = nil }
            guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
            try Task.checkCancellation()
            let didPurge = isDeletionCommit(explicitPurge: false, recognitionClears: [])
            let metrics = try writeState(purgeDeleted: didPurge)
            if indexChanged { indexNeedsRebuild = true }
            return metrics
        } catch {
            if let committedState { state = committedState }
            chatAnalysis = nil
            throw error
        }
    }

    /// A newer sidecar wins on legacy JSON migration. Once migrated to SQLite, `review_schedules` is authoritative.
    private static func overlayNewerReviewSchedules(_ state: inout RecallState, storage: RecallStorage, decoder: JSONDecoder) {
        let sidecar = storage.reviewSchedulesURL
        guard FileManager.default.fileExists(atPath: sidecar.path),
              let sideDate = try? sidecar.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let mainDate = try? storage.stateURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              sideDate >= mainDate,
              let data = try? Data(contentsOf: sidecar),
              let saved = try? decoder.decode(ReviewScheduleSidecar.self, from: data) else { return }
        state.reviewSchedules = saved.reviewSchedules
    }

    private func saveReviewScheduleDirectly(_ schedule: ReviewSchedule) throws {
        chatAnalysis = nil
        guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
        guard let db = archiveStore else {
            try writeState()
            return
        }
        try ArchiveReliability.exclusive(storage) {
            lastCommittedWriteGeneration = try db.saveReviewSchedule(
                schedule,
                expectedGeneration: lastCommittedWriteGeneration
            )
        }
        committedState = state
        archiveRevision &+= 1
        backupPending = true
    }

    @discardableResult
    private func writeState(
        recognitionClears: Set<UUID> = [],
        recognitionUpserts: [UUID: CaptureRecognition] = [:],
        purgeDeleted: Bool = false
    ) throws -> ArchiveWriteMetrics {
        do {
            state.reconcilePersonaProfile()
            let captureRevBumped = refreshCaptureRevision()
            let started = Date.now

            // If startup had pendingLegacyCredential and the user just completed credential migration,
            // perform the deferred JSON -> SQLite migration now.
            if archiveStore == nil {
                guard pendingLegacyCredential == nil else { throw CredentialError.unavailable }
                let migrated = try ArchiveReliability.exclusive(storage) {
                    try SQLiteArchiveMigration.migrate(
                        state: state,
                        conversationArchive: conversationArchive,
                        storage: storage
                    )
                }
                archiveStore = migrated.store
                lastCommittedWriteGeneration = migrated.writeGeneration
                for idx in state.captures.indices where state.captures[idx].recognition != nil {
                    state.captures[idx].hasRecognition = true
                    state.captures[idx].recognition = nil
                }
                committedState = state
                archiveRevision &+= 1
                backupPending = !ArchiveReliability.hasValidSQLiteMirror(storage)
                let elapsed = Int(Date.now.timeIntervalSince(started) * 1000)
                return ArchiveWriteMetrics(encodeMilliseconds: 0, writeMilliseconds: elapsed, bytes: 0)
            }

            guard let db = archiveStore else { throw ArchiveReliabilityError.invalidArchive }
            let previous = committedState ?? RecallState()
            let effectivePurge = isDeletionCommit(explicitPurge: purgeDeleted, recognitionClears: recognitionClears)
            let writing = Date.now

            try ArchiveReliability.exclusive(storage) {
                if effectivePurge {
                    // Invalidate old mirrors & pre-migration JSON BEFORE commit so a crash can never resurrect deleted data.
                    try ArchiveReliability.removeAllMirrors(storage)
                    try ArchiveReliability.discardHistory(storage)
                }
                lastCommittedWriteGeneration = try db.commitDiff(
                    from: previous,
                    to: state,
                    expectedGeneration: lastCommittedWriteGeneration,
                    recognitionClears: recognitionClears,
                    recognitionUpserts: recognitionUpserts,
                    bumpCaptureRevision: captureRevBumped,
                    purgeDeleted: effectivePurge
                )
                if effectivePurge {
                    backupPending = try !ArchiveReliability.refreshSQLiteMirror(from: db, storage: storage)
                } else if !ArchiveReliability.hasValidSQLiteMirror(storage) {
                    backupPending = try !ArchiveReliability.refreshSQLiteMirror(from: db, storage: storage)
                } else {
                    backupPending = true
                }
            }

            committedState = state
            archiveRevision &+= 1
            let walURL = URL(fileURLWithPath: storage.primaryDatabaseURL.path + "-wal")
            let walBytes = (try? FileManager.default.attributesOfItem(atPath: walURL.path)[.size] as? NSNumber)?.intValue ?? 0
            return ArchiveWriteMetrics(
                encodeMilliseconds: Int(writing.timeIntervalSince(started) * 1000),
                writeMilliseconds: Int(Date.now.timeIntervalSince(writing) * 1000),
                bytes: walBytes
            )
        } catch {
            if let committedState { state = committedState }
            backupPending = !ArchiveReliability.hasValidSQLiteMirror(storage)
            chatAnalysis = nil
            throw error
        }
    }
}


enum CaptureTextFingerprint {
    /// Normalized, order-independent set of meaningful lines.
    static func lines(_ text: String) -> Set<String> {
        Set(text.components(separatedBy: .newlines).compactMap { raw in
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return line.count >= 4 ? line : nil
        })
    }
    static func normalized(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
