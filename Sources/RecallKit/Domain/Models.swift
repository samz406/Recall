import Foundation
import os

public enum CaptureEventTemplate: String, CaseIterable, Codable, Identifiable, Sendable {
    case manualMoment
    case workCheckpoint
    case webResearchClip
    case meetingSession
    case taskCommitment
    case documentMilestone
    case taskTransition
    case dailyReview
    case enterKeyTrigger

    public var id: String { rawValue }

    /// Keep meetingSession decodable for historical records and saved rules only.
    public var isAvailableForCapture: Bool { self != .meetingSession }
    public var isEssential: Bool { self == .manualMoment || self == .taskCommitment }

    public var title: String {
        switch self {
        case .manualMoment: "手动记录此刻"
        case .workCheckpoint: "当前窗口工作节点"
        case .webResearchClip: "网页研究摘录"
        case .meetingSession: "旧版会议记录"
        case .taskCommitment: "待办或承诺创建"
        case .documentMilestone: "文件或文档里程碑"
        case .taskTransition: "任务切换复盘"
        case .dailyReview: "定时个人回顾"
        case .enterKeyTrigger: "Enter 键触发记录"
        }
    }

    public var summary: String {
        switch self {
        case .manualMoment: "通过菜单栏按钮或组合快捷键主动记录当前上下文。"
        case .workCheckpoint: "在白名单应用中，用组合快捷键保存一个工作节点。"
        case .webResearchClip: "主动保存当前网页或选区，用于后续研究检索。"
        case .meetingSession: "旧版保存的会议截图和纪要。"
        case .taskCommitment: "保存用户确认的待办、承诺或截止事项。"
        case .documentMilestone: "记录文档、设计稿或代码工作中的阶段性版本。"
        case .taskTransition: "在切换任务时形成简短的工作复盘。"
        case .dailyReview: "定时汇总已有的显式记录，不额外截取屏幕。"
        case .enterKeyTrigger: "由你明确启用后，在其他应用按 Enter 时记录当前窗口；默认关闭。"
        }
    }

    public var defaultShortcut: String? {
        switch self {
        case .manualMoment: "⌥↩"
        case .workCheckpoint: "⌃⌥↩"
        case .enterKeyTrigger: "↩"
        default: nil
        }
    }

    public var requiresScreenCapture: Bool {
        switch self {
        case .manualMoment, .workCheckpoint, .webResearchClip, .meetingSession, .documentMilestone, .taskTransition, .enterKeyTrigger:
            true
        case .taskCommitment, .dailyReview:
            false
        }
    }
}

public enum CaptureScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case selectedWindow
    case activeDisplay
    case textOnly

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .selectedWindow: "当前窗口"
        case .activeDisplay: "当前显示器"
        case .textOnly: "仅文本"
        }
    }
}

public enum CloudUsePolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case never
    case onDemand

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .never: "永不发送到云端"
        case .onDemand: "仅在我明确提问时"
        }
    }
}

public struct EventRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var template: CaptureEventTemplate
    public var isEnabled: Bool
    public var scope: CaptureScope
    public var shortcut: String?
    public var appAllowList: [String]
    public var retainImageDays: Int
    public var retainTextDays: Int
    public var participatesInChat: Bool
    public var participatesInReminders: Bool
    public var cloudUsePolicy: CloudUsePolicy

    public init(
        id: UUID = UUID(),
        template: CaptureEventTemplate,
        isEnabled: Bool,
        scope: CaptureScope,
        shortcut: String? = nil,
        appAllowList: [String] = [],
        retainImageDays: Int = 7,
        retainTextDays: Int = 90,
        participatesInChat: Bool = true,
        participatesInReminders: Bool = false,
        cloudUsePolicy: CloudUsePolicy = .never
    ) {
        self.id = id
        self.template = template
        self.isEnabled = isEnabled
        self.scope = scope
        self.shortcut = shortcut
        self.appAllowList = appAllowList
        self.retainImageDays = retainImageDays
        self.retainTextDays = retainTextDays
        self.participatesInChat = participatesInChat
        self.participatesInReminders = participatesInReminders
        self.cloudUsePolicy = cloudUsePolicy
    }

    public static func defaults() -> [EventRule] {
        CaptureEventTemplate.allCases.filter(\.isAvailableForCapture).map { template in
            EventRule(
                template: template,
                isEnabled: [.manualMoment, .workCheckpoint, .taskCommitment, .dailyReview].contains(template),
                scope: template.requiresScreenCapture ? .selectedWindow : .textOnly,
                shortcut: template.defaultShortcut,
                appAllowList: template == .workCheckpoint ? ["com.apple.Notes", "notion.id"] : [],
                retainImageDays: template == .dailyReview ? 0 : 7,
                retainTextDays: 90,
                participatesInChat: true,
                participatesInReminders: [
                    .manualMoment,
                    .workCheckpoint,
                    .taskCommitment,
                    .documentMilestone,
                    .taskTransition
                ].contains(template),
                cloudUsePolicy: .never
            )
        }
    }
}

public enum CaptureTextOrigin: String, Codable, Sendable {
    case userInput
    case importedText
    case screenOCR
    /// Text the user selected in another app and chose to save. Same trust as screen text:
    /// not the user's own statement, not imported material.
    case selectedText
}

public struct CaptureRecord: Identifiable, Codable, Hashable, Sendable {
    private static let generationCounter = OSAllocatedUnfairLock<UInt64>(initialState: 1)
    private static func nextGeneration() -> UInt64 {
        generationCounter.withLock { state in
            state &+= 1
            return state
        }
    }

    private final class Storage: Codable, Hashable, @unchecked Sendable {
        var contentGeneration: UInt64
        var rawSourceGeneration: UInt64

        var id: UUID
        var eventTemplate: CaptureEventTemplate
        var createdAt: Date
        var sourceAppName: String?
        var sourceBundleIdentifier: String?
        var windowTitle: String?
        var imageRelativePath: String?
        var contentHash: String
        var isRedacted: Bool
        var ocrText: String
        var summary: String?
        var tags: [String]
        var textOrigin: CaptureTextOrigin?
        var manualMatter: ManualMatterNote?
        var memoryDirective: MemoryDirective?
        var isMemoryEvidenceArchive: Bool?
        var keepTextIndefinitely: Bool?
        var correctedText: String?
        var sourceMessages: [SourceMessage]?
        var importMetadata: TextImportMetadata?
        var meetingSessionID: UUID?
        var recognition: CaptureRecognition?
        var hasRecognition: Bool
        var understanding: CaptureUnderstanding?
        var userNote: String?
        var pageURL: String?

        init(
            id: UUID,
            eventTemplate: CaptureEventTemplate,
            createdAt: Date,
            sourceAppName: String?,
            sourceBundleIdentifier: String?,
            windowTitle: String?,
            imageRelativePath: String?,
            contentHash: String,
            isRedacted: Bool,
            ocrText: String,
            summary: String?,
            tags: [String],
            textOrigin: CaptureTextOrigin?,
            manualMatter: ManualMatterNote?,
            memoryDirective: MemoryDirective?,
            isMemoryEvidenceArchive: Bool?,
            recognition: CaptureRecognition?,
            hasRecognition: Bool,
            understanding: CaptureUnderstanding?
        ) {
            let gen = CaptureRecord.nextGeneration()
            self.contentGeneration = gen
            self.rawSourceGeneration = gen
            self.id = id
            self.eventTemplate = eventTemplate
            self.createdAt = createdAt
            self.sourceAppName = sourceAppName
            self.sourceBundleIdentifier = sourceBundleIdentifier
            self.windowTitle = windowTitle
            self.imageRelativePath = imageRelativePath
            self.contentHash = contentHash
            self.isRedacted = isRedacted
            self.ocrText = ocrText
            self.summary = summary
            self.tags = tags
            self.textOrigin = textOrigin
            self.manualMatter = manualMatter
            self.memoryDirective = memoryDirective
            self.isMemoryEvidenceArchive = isMemoryEvidenceArchive
            self.keepTextIndefinitely = nil
            self.correctedText = nil
            self.sourceMessages = nil
            self.importMetadata = nil
            self.meetingSessionID = nil
            self.recognition = recognition
            self.hasRecognition = hasRecognition
            self.understanding = understanding
            self.userNote = nil
            self.pageURL = nil
        }

        init(copying other: Storage, contentGeneration: UInt64, rawSourceGeneration: UInt64) {
            self.contentGeneration = contentGeneration
            self.rawSourceGeneration = rawSourceGeneration
            self.id = other.id
            self.eventTemplate = other.eventTemplate
            self.createdAt = other.createdAt
            self.sourceAppName = other.sourceAppName
            self.sourceBundleIdentifier = other.sourceBundleIdentifier
            self.windowTitle = other.windowTitle
            self.imageRelativePath = other.imageRelativePath
            self.contentHash = other.contentHash
            self.isRedacted = other.isRedacted
            self.ocrText = other.ocrText
            self.summary = other.summary
            self.tags = other.tags
            self.textOrigin = other.textOrigin
            self.manualMatter = other.manualMatter
            self.memoryDirective = other.memoryDirective
            self.isMemoryEvidenceArchive = other.isMemoryEvidenceArchive
            self.keepTextIndefinitely = other.keepTextIndefinitely
            self.correctedText = other.correctedText
            self.sourceMessages = other.sourceMessages
            self.importMetadata = other.importMetadata
            self.meetingSessionID = other.meetingSessionID
            self.recognition = other.recognition
            self.hasRecognition = other.hasRecognition
            self.understanding = other.understanding
            self.userNote = other.userNote
            self.pageURL = other.pageURL
        }

        private enum CodingKeys: String, CodingKey {
            case id, eventTemplate, createdAt, sourceAppName, sourceBundleIdentifier, windowTitle
            case imageRelativePath, contentHash, isRedacted, ocrText, summary, tags, textOrigin
            case manualMatter, memoryDirective, isMemoryEvidenceArchive, keepTextIndefinitely
            case correctedText, sourceMessages, importMetadata, meetingSessionID
            case recognition, hasRecognition, understanding, userNote, pageURL
        }

        init(from decoder: Decoder) throws {
            let gen = CaptureRecord.nextGeneration()
            self.contentGeneration = gen
            self.rawSourceGeneration = gen
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            eventTemplate = try c.decode(CaptureEventTemplate.self, forKey: .eventTemplate)
            createdAt = try c.decode(Date.self, forKey: .createdAt)
            sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
            sourceBundleIdentifier = try c.decodeIfPresent(String.self, forKey: .sourceBundleIdentifier)
            windowTitle = try c.decodeIfPresent(String.self, forKey: .windowTitle)
            imageRelativePath = try c.decodeIfPresent(String.self, forKey: .imageRelativePath)
            contentHash = try c.decode(String.self, forKey: .contentHash)
            isRedacted = try c.decode(Bool.self, forKey: .isRedacted)
            ocrText = try c.decode(String.self, forKey: .ocrText)
            summary = try c.decodeIfPresent(String.self, forKey: .summary)
            tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
            textOrigin = try c.decodeIfPresent(CaptureTextOrigin.self, forKey: .textOrigin)
            manualMatter = try c.decodeIfPresent(ManualMatterNote.self, forKey: .manualMatter)
            memoryDirective = try c.decodeIfPresent(MemoryDirective.self, forKey: .memoryDirective)
            isMemoryEvidenceArchive = try c.decodeIfPresent(Bool.self, forKey: .isMemoryEvidenceArchive)
            keepTextIndefinitely = try c.decodeIfPresent(Bool.self, forKey: .keepTextIndefinitely)
            correctedText = try c.decodeIfPresent(String.self, forKey: .correctedText)
            sourceMessages = try c.decodeIfPresent([SourceMessage].self, forKey: .sourceMessages)
            importMetadata = try c.decodeIfPresent(TextImportMetadata.self, forKey: .importMetadata)
            meetingSessionID = try c.decodeIfPresent(UUID.self, forKey: .meetingSessionID)
            recognition = try c.decodeIfPresent(CaptureRecognition.self, forKey: .recognition)
            hasRecognition = try c.decodeIfPresent(Bool.self, forKey: .hasRecognition) ?? (recognition != nil)
            understanding = try c.decodeIfPresent(CaptureUnderstanding.self, forKey: .understanding)
            userNote = try c.decodeIfPresent(String.self, forKey: .userNote)
            pageURL = try c.decodeIfPresent(String.self, forKey: .pageURL)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(eventTemplate, forKey: .eventTemplate)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encodeIfPresent(sourceAppName, forKey: .sourceAppName)
            try c.encodeIfPresent(sourceBundleIdentifier, forKey: .sourceBundleIdentifier)
            try c.encodeIfPresent(windowTitle, forKey: .windowTitle)
            try c.encodeIfPresent(imageRelativePath, forKey: .imageRelativePath)
            try c.encode(contentHash, forKey: .contentHash)
            try c.encode(isRedacted, forKey: .isRedacted)
            try c.encode(ocrText, forKey: .ocrText)
            try c.encodeIfPresent(summary, forKey: .summary)
            try c.encode(tags, forKey: .tags)
            try c.encodeIfPresent(textOrigin, forKey: .textOrigin)
            try c.encodeIfPresent(manualMatter, forKey: .manualMatter)
            try c.encodeIfPresent(memoryDirective, forKey: .memoryDirective)
            try c.encodeIfPresent(isMemoryEvidenceArchive, forKey: .isMemoryEvidenceArchive)
            try c.encodeIfPresent(keepTextIndefinitely, forKey: .keepTextIndefinitely)
            try c.encodeIfPresent(correctedText, forKey: .correctedText)
            try c.encodeIfPresent(sourceMessages, forKey: .sourceMessages)
            try c.encodeIfPresent(importMetadata, forKey: .importMetadata)
            try c.encodeIfPresent(meetingSessionID, forKey: .meetingSessionID)
            try c.encodeIfPresent(recognition, forKey: .recognition)
            try c.encode(hasRecognition, forKey: .hasRecognition)
            try c.encodeIfPresent(understanding, forKey: .understanding)
            try c.encodeIfPresent(userNote, forKey: .userNote)
            try c.encodeIfPresent(pageURL, forKey: .pageURL)
        }

        static func == (lhs: Storage, rhs: Storage) -> Bool {
            lhs.id == rhs.id
                && lhs.eventTemplate == rhs.eventTemplate
                && lhs.createdAt == rhs.createdAt
                && lhs.isRedacted == rhs.isRedacted
                && lhs.hasRecognition == rhs.hasRecognition
                && lhs.textOrigin == rhs.textOrigin
                && lhs.isMemoryEvidenceArchive == rhs.isMemoryEvidenceArchive
                && lhs.keepTextIndefinitely == rhs.keepTextIndefinitely
                && lhs.contentHash == rhs.contentHash
                && lhs.sourceAppName == rhs.sourceAppName
                && lhs.sourceBundleIdentifier == rhs.sourceBundleIdentifier
                && lhs.windowTitle == rhs.windowTitle
                && lhs.imageRelativePath == rhs.imageRelativePath
                && lhs.ocrText == rhs.ocrText
                && lhs.summary == rhs.summary
                && lhs.tags == rhs.tags
                && lhs.manualMatter == rhs.manualMatter
                && lhs.memoryDirective == rhs.memoryDirective
                && lhs.correctedText == rhs.correctedText
                && lhs.sourceMessages == rhs.sourceMessages
                && lhs.importMetadata == rhs.importMetadata
                && lhs.meetingSessionID == rhs.meetingSessionID
                && lhs.recognition == rhs.recognition
                && lhs.understanding == rhs.understanding
                && lhs.userNote == rhs.userNote
                && lhs.pageURL == rhs.pageURL
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(eventTemplate)
            hasher.combine(createdAt)
            hasher.combine(sourceAppName)
            hasher.combine(sourceBundleIdentifier)
            hasher.combine(windowTitle)
            hasher.combine(imageRelativePath)
            hasher.combine(contentHash)
            hasher.combine(isRedacted)
            hasher.combine(ocrText)
            hasher.combine(summary)
            hasher.combine(tags)
            hasher.combine(textOrigin)
            hasher.combine(manualMatter)
            hasher.combine(memoryDirective)
            hasher.combine(isMemoryEvidenceArchive)
            hasher.combine(keepTextIndefinitely)
            hasher.combine(correctedText)
            hasher.combine(sourceMessages)
            hasher.combine(importMetadata)
            hasher.combine(meetingSessionID)
            hasher.combine(recognition)
            hasher.combine(hasRecognition)
            hasher.combine(understanding)
            hasher.combine(userNote)
            hasher.combine(pageURL)
        }
    }

    private var storage: Storage

    private mutating func ensureUnique(bumpsRawSource: Bool) -> Storage {
        let nextGen = Self.nextGeneration()
        if isKnownUniquelyReferenced(&storage) {
            storage.contentGeneration = nextGen
            if bumpsRawSource {
                storage.rawSourceGeneration = nextGen
            }
            return storage
        }
        let copy = Storage(
            copying: storage,
            contentGeneration: nextGen,
            rawSourceGeneration: bumpsRawSource ? nextGen : storage.rawSourceGeneration
        )
        storage = copy
        return copy
    }

    var _contentGeneration: UInt64 { storage.contentGeneration }
    var _rawSourceGeneration: UInt64 { storage.rawSourceGeneration }

    public var id: UUID {
        get { storage.id }
        set { if storage.id != newValue { ensureUnique(bumpsRawSource: true).id = newValue } }
    }
    public var eventTemplate: CaptureEventTemplate {
        get { storage.eventTemplate }
        set { if storage.eventTemplate != newValue { ensureUnique(bumpsRawSource: true).eventTemplate = newValue } }
    }
    public var createdAt: Date {
        get { storage.createdAt }
        set { if storage.createdAt != newValue { ensureUnique(bumpsRawSource: true).createdAt = newValue } }
    }
    public var sourceAppName: String? {
        get { storage.sourceAppName }
        set { if storage.sourceAppName != newValue { ensureUnique(bumpsRawSource: true).sourceAppName = newValue } }
    }
    public var sourceBundleIdentifier: String? {
        get { storage.sourceBundleIdentifier }
        set { if storage.sourceBundleIdentifier != newValue { ensureUnique(bumpsRawSource: true).sourceBundleIdentifier = newValue } }
    }
    public var windowTitle: String? {
        get { storage.windowTitle }
        set { if storage.windowTitle != newValue { ensureUnique(bumpsRawSource: true).windowTitle = newValue } }
    }
    public var imageRelativePath: String? {
        get { storage.imageRelativePath }
        set { if storage.imageRelativePath != newValue { ensureUnique(bumpsRawSource: false).imageRelativePath = newValue } }
    }
    public var contentHash: String {
        get { storage.contentHash }
        set { if storage.contentHash != newValue { ensureUnique(bumpsRawSource: true).contentHash = newValue } }
    }
    public var isRedacted: Bool {
        get { storage.isRedacted }
        set { if storage.isRedacted != newValue { ensureUnique(bumpsRawSource: false).isRedacted = newValue } }
    }
    public var ocrText: String {
        get { storage.ocrText }
        set { if storage.ocrText != newValue { ensureUnique(bumpsRawSource: true).ocrText = newValue } }
    }
    public var summary: String? {
        get { storage.summary }
        set { if storage.summary != newValue { ensureUnique(bumpsRawSource: false).summary = newValue } }
    }
    public var tags: [String] {
        get { storage.tags }
        set { if storage.tags != newValue { ensureUnique(bumpsRawSource: false).tags = newValue } }
    }
    /// 旧记录没有该字段时保持未知；手动触发截图不等于用户亲自写下文本。
    public var textOrigin: CaptureTextOrigin? {
        get { storage.textOrigin }
        set { if storage.textOrigin != newValue { ensureUnique(bumpsRawSource: true).textOrigin = newValue } }
    }
    /// Explicitly entered by the user; never populated from OCR or model output.
    public var manualMatter: ManualMatterNote? {
        get { storage.manualMatter }
        set { if storage.manualMatter != newValue { ensureUnique(bumpsRawSource: true).manualMatter = newValue } }
    }
    public var memoryDirective: MemoryDirective? {
        get { storage.memoryDirective }
        set { if storage.memoryDirective != newValue { ensureUnique(bumpsRawSource: true).memoryDirective = newValue } }
    }
    public var isMemoryEvidenceArchive: Bool? {
        get { storage.isMemoryEvidenceArchive }
        set { if storage.isMemoryEvidenceArchive != newValue { ensureUnique(bumpsRawSource: true).isMemoryEvidenceArchive = newValue } }
    }
    public var keepTextIndefinitely: Bool? {
        get { storage.keepTextIndefinitely }
        set { if storage.keepTextIndefinitely != newValue { ensureUnique(bumpsRawSource: false).keepTextIndefinitely = newValue } }
    }
    public var correctedText: String? {
        get { storage.correctedText }
        set { if storage.correctedText != newValue { ensureUnique(bumpsRawSource: true).correctedText = newValue } }
    }
    public var sourceMessages: [SourceMessage]? {
        get { storage.sourceMessages }
        set { if storage.sourceMessages != newValue { ensureUnique(bumpsRawSource: true).sourceMessages = newValue } }
    }
    public var importMetadata: TextImportMetadata? {
        get { storage.importMetadata }
        set { if storage.importMetadata != newValue { ensureUnique(bumpsRawSource: false).importMetadata = newValue } }
    }
    public var meetingSessionID: UUID? {
        get { storage.meetingSessionID }
        set { if storage.meetingSessionID != newValue { ensureUnique(bumpsRawSource: false).meetingSessionID = newValue } }
    }
    public var recognition: CaptureRecognition? {
        get { storage.recognition }
        set {
            if storage.recognition == nil && newValue == nil { return }
            if storage.recognition != newValue { ensureUnique(bumpsRawSource: false).recognition = newValue }
        }
    }
    /// O(1) metadata flag indicating whether cold `capture_recognitions` data exists in SQLite
    /// even when `recognition` is not loaded into memory.
    public var hasRecognition: Bool {
        get { storage.hasRecognition }
        set { if storage.hasRecognition != newValue { ensureUnique(bumpsRawSource: false).hasRecognition = newValue } }
    }
    public var understanding: CaptureUnderstanding? {
        get { storage.understanding }
        set {
            if storage.understanding == nil && newValue == nil { return }
            if storage.understanding != newValue { ensureUnique(bumpsRawSource: false).understanding = newValue }
        }
    }
    /// One line the user wrote about why this was worth keeping. Never populated from OCR or a model.
    public var userNote: String? {
        get { storage.userNote }
        set { if storage.userNote != newValue { ensureUnique(bumpsRawSource: true).userNote = newValue } }
    }
    /// Scheme, host and path of the browser page, only when the user enabled page addresses.
    /// Query strings and fragments are never stored.
    public var pageURL: String? {
        get { storage.pageURL }
        set { if storage.pageURL != newValue { ensureUnique(bumpsRawSource: true).pageURL = newValue } }
    }

    public init(
        id: UUID = UUID(),
        eventTemplate: CaptureEventTemplate,
        createdAt: Date = .now,
        sourceAppName: String? = nil,
        sourceBundleIdentifier: String? = nil,
        windowTitle: String? = nil,
        imageRelativePath: String? = nil,
        contentHash: String,
        isRedacted: Bool = false,
        ocrText: String,
        summary: String? = nil,
        tags: [String] = [],
        textOrigin: CaptureTextOrigin? = nil,
        manualMatter: ManualMatterNote? = nil,
        memoryDirective: MemoryDirective? = nil,
        isMemoryEvidenceArchive: Bool? = nil,
        recognition: CaptureRecognition? = nil,
        hasRecognition: Bool? = nil,
        understanding: CaptureUnderstanding? = nil
    ) {
        self.storage = Storage(
            id: id,
            eventTemplate: eventTemplate,
            createdAt: createdAt,
            sourceAppName: sourceAppName,
            sourceBundleIdentifier: sourceBundleIdentifier,
            windowTitle: windowTitle,
            imageRelativePath: imageRelativePath,
            contentHash: contentHash,
            isRedacted: isRedacted,
            ocrText: ocrText,
            summary: summary,
            tags: tags,
            textOrigin: textOrigin,
            manualMatter: manualMatter,
            memoryDirective: memoryDirective,
            isMemoryEvidenceArchive: isMemoryEvidenceArchive,
            recognition: recognition,
            hasRecognition: hasRecognition ?? (recognition != nil),
            understanding: understanding
        )
    }

    public init(from decoder: Decoder) throws {
        self.storage = try Storage(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        try storage.encode(to: encoder)
    }

    public static func == (lhs: CaptureRecord, rhs: CaptureRecord) -> Bool {
        if lhs.storage === rhs.storage { return true }
        return lhs.storage == rhs.storage
    }

    public func hash(into hasher: inout Hasher) {
        storage.hash(into: &hasher)
    }

    public var hadRecognitionData: Bool { storage.hasRecognition || storage.recognition != nil }
}

public extension CaptureRecord {
    /// Recognized or corrected text followed by the user's note. Search and retrieval read this.
    var searchableText: String {
        let body = correctedText ?? ocrText
        guard let note = userNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return body }
        return body.isEmpty ? note : body + "\n" + note
    }
}

public struct MemoryChunk: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var captureID: UUID
    public var text: String
    public var ordinal: Int

    public init(id: UUID = UUID(), captureID: UUID, text: String, ordinal: Int) {
        self.id = id
        self.captureID = captureID
        self.text = text
        self.ordinal = ordinal
    }
}

public enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

public struct ChatReminderAttachment: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable {
        case scheduledDirectly
        case needsTimeConfirmation
    }

    public var reminderID: UUID
    public var title: String
    public var detail: String
    public var dueAt: Date
    public var recurrence: ReminderRecurrence
    public var mode: Mode
    public var notificationIssue: String?

    public init(
        reminderID: UUID,
        title: String,
        detail: String = "",
        dueAt: Date,
        recurrence: ReminderRecurrence = .none,
        mode: Mode,
        notificationIssue: String? = nil
    ) {
        self.reminderID = reminderID
        self.title = title
        self.detail = detail
        self.dueAt = dueAt
        self.recurrence = recurrence
        self.mode = mode
        self.notificationIssue = notificationIssue
    }
}

/// Preserved snapshot of an earlier generated version of an assistant reply, enabling reversible `< 1 / 2 >` comparison.
public struct ConversationMessageRevision: Codable, Hashable, Sendable {
    public var content: String
    public var createdAt: Date
    public var citations: [UUID]
    public var appliedMemoryClaimIDs: [UUID]? = nil
    public var appliedPersonaDimensions: [PersonaDimension]? = nil
    public var appliedStyleBadges: [String]? = nil
    public var missingReviewDays: [Date]? = nil
    public var suggestsBroadeningScope: Bool? = nil

    public init(
        content: String,
        createdAt: Date = .now,
        citations: [UUID] = [],
        appliedMemoryClaimIDs: [UUID]? = nil,
        appliedPersonaDimensions: [PersonaDimension]? = nil,
        appliedStyleBadges: [String]? = nil,
        missingReviewDays: [Date]? = nil,
        suggestsBroadeningScope: Bool? = nil
    ) {
        self.content = content
        self.createdAt = createdAt
        self.citations = citations
        self.appliedMemoryClaimIDs = appliedMemoryClaimIDs
        self.appliedPersonaDimensions = appliedPersonaDimensions
        self.appliedStyleBadges = appliedStyleBadges
        self.missingReviewDays = missingReviewDays
        self.suggestsBroadeningScope = suggestsBroadeningScope
    }
}

public struct ConversationMessage: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var role: ChatRole
    public var content: String
    public var createdAt: Date
    public var citations: [UUID]
    public var sourceVersions: [String: String]? = nil
    public var helpful: Bool? = nil
    /// Structured negative-feedback reasons chosen by the user for this assistant message.
    public var feedbackReasons: [ChatFeedbackReason]? = nil
    /// Days the answer could not cover because they have records but no daily review. The UI offers to generate them.
    public var missingReviewDays: [Date]? = nil
    /// Inline reminder created or drafted directly from 问一问.
    public var reminderAttachment: ChatReminderAttachment? = nil
    /// IDs of personal `MemoryClaim`s referenced while composing this answer. Resolved live against current state.
    public var appliedMemoryClaimIDs: [UUID]? = nil
    /// Confirmed `PersonaDimension`s referenced while organizing this answer. Resolved live against current state.
    public var appliedPersonaDimensions: [PersonaDimension]? = nil
    /// Structured response-style preference badges applied while composing this answer.
    public var appliedStyleBadges: [String]? = nil
    /// Set when a restricted scope (recent days or topic) yielded no usable citations, prompting the UI to offer broadening to all memories.
    public var suggestsBroadeningScope: Bool? = nil
    /// Saved answer versions (oldest -> newest, max 5) when regenerated so users can compare or revert via `< 1 / 2 >`.
    public var revisions: [ConversationMessageRevision]? = nil
    /// 0-based index of the active entry in `revisions`.
    public var activeRevisionIndex: Int? = nil
    /// Set when Ask detected an unrelated topic shift in a global session and retrieved independently from prior turns.
    public var startedNewTopic: Bool? = nil

    public init(id: UUID = UUID(), role: ChatRole, content: String, createdAt: Date = .now, citations: [UUID] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.citations = citations
    }

    public var versionCount: Int {
        max(1, revisions?.count ?? 0)
    }

    public var activeVersionIndex: Int {
        guard let revisions, !revisions.isEmpty else { return 0 }
        let idx = activeRevisionIndex ?? (revisions.count - 1)
        return min(max(0, idx), revisions.count - 1)
    }

    public func asRevision() -> ConversationMessageRevision {
        ConversationMessageRevision(
            content: content,
            createdAt: createdAt,
            citations: citations,
            appliedMemoryClaimIDs: appliedMemoryClaimIDs,
            appliedPersonaDimensions: appliedPersonaDimensions,
            appliedStyleBadges: appliedStyleBadges,
            missingReviewDays: missingReviewDays,
            suggestsBroadeningScope: suggestsBroadeningScope
        )
    }

    public func collectedRevisions(limit: Int = 4) -> [ConversationMessageRevision] {
        let base: [ConversationMessageRevision]
        if let existing = revisions, !existing.isEmpty {
            base = existing
        } else {
            base = [asRevision()]
        }
        return Array(base.suffix(max(1, limit)))
    }

    @discardableResult
    public mutating func applyRevision(at index: Int) -> Bool {
        guard let revisions, revisions.indices.contains(index) else { return false }
        let chosen = revisions[index]
        content = chosen.content
        citations = chosen.citations
        appliedMemoryClaimIDs = chosen.appliedMemoryClaimIDs
        appliedPersonaDimensions = chosen.appliedPersonaDimensions
        appliedStyleBadges = chosen.appliedStyleBadges
        missingReviewDays = chosen.missingReviewDays
        suggestsBroadeningScope = chosen.suggestsBroadeningScope
        activeRevisionIndex = index
        return true
    }

    public mutating func purgeRevisions(referencing deletedIDs: Set<UUID>) {
        guard !deletedIDs.isEmpty, var existing = revisions, !existing.isEmpty else { return }
        let currentIndex = activeVersionIndex
        let kept = existing.enumerated().filter { Set($0.element.citations).isDisjoint(with: deletedIDs) }
        guard kept.count != existing.count else { return }
        if kept.count <= 1 {
            revisions = nil
            activeRevisionIndex = nil
            return
        }
        existing = kept.map(\.element)
        revisions = existing
        if let mappedIndex = kept.firstIndex(where: { $0.offset == currentIndex }) {
            activeRevisionIndex = mappedIndex
        } else {
            activeRevisionIndex = existing.count - 1
        }
    }
}

public enum ReminderStatus: String, Codable, Sendable {
    case planned
    case proposed
    case scheduled
    case snoozed
    case completed
    case dismissed
    case cancelled
}

public enum ReminderOrigin: String, Codable, CaseIterable, Sendable {
    case discovered
    case manual
    case migrated

    public var title: String {
        switch self {
        case .discovered: "从记忆发现"
        case .manual: "手动创建"
        case .migrated: "历史提醒"
        }
    }
}

public enum ReminderRecurrence: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case daily
    case weekly
    case monthly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: "不重复"
        case .daily: "每天"
        case .weekly: "每周"
        case .monthly: "每月"
        }
    }

    /// The n-th occurrence counted from the series anchor. Always derived from the anchor, never chained,
    /// so completing late, snoozing or a short month never shifts later occurrences.
    /// Months without the anchor's day use their last day (31st → Feb 28/29 → Mar 31).
    public func occurrence(_ n: Int, anchor: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .none: n == 0 ? anchor : nil
        case .daily: calendar.date(byAdding: .day, value: n, to: anchor)
        case .weekly: calendar.date(byAdding: .day, value: 7 * n, to: anchor)
        case .monthly: calendar.date(byAdding: .month, value: n, to: anchor)
        }
    }
    private func estimatedIndex(of date: Date, anchor: Date, calendar: Calendar) -> Int {
        switch self {
        case .none: 0
        case .daily: calendar.dateComponents([.day], from: anchor, to: date).day ?? 0
        case .weekly: (calendar.dateComponents([.day], from: anchor, to: date).day ?? 0) / 7
        case .monthly: calendar.dateComponents([.month], from: anchor, to: date).month ?? 0
        }
    }
    /// First occurrence strictly after `date`.
    public func occurrence(after date: Date, anchor: Date, calendar: Calendar = .current) -> Date? {
        guard self != .none else { return anchor > date ? anchor : nil }
        var n = max(0, estimatedIndex(of: date, anchor: anchor, calendar: calendar) - 2)
        while let value = occurrence(n, anchor: anchor, calendar: calendar) {
            if value > date { return value }
            n += 1
        }
        return nil
    }
    /// Latest occurrence at or before `date`, or nil when the series has not started.
    public func latestOccurrence(atOrBefore date: Date, anchor: Date, calendar: Calendar = .current) -> Date? {
        guard self != .none else { return anchor <= date ? anchor : nil }
        guard anchor <= date else { return nil }
        var n = max(0, estimatedIndex(of: date, anchor: anchor, calendar: calendar) + 2)
        while n >= 0 {
            if let value = occurrence(n, anchor: anchor, calendar: calendar), value <= date { return value }
            n -= 1
        }
        return nil
    }
}

public struct ReminderDiscoveryCheckpoint: Codable, Hashable, Sendable {
    public var processedCaptureHashes: [String: String]
    public var lastRunAt: Date?
    public var eligibleRecordCount: Int
    public var analyzedRecordCount: Int
    public var discoveredCount: Int
    public var extractorVersion: Int?
    public var excludedRecordCount: Int? = nil
    public var unchangedRecordCount: Int? = nil
    public var lastAttemptAt: Date? = nil
    public var failureReason: String? = nil
    public var unconfirmedRecordCount: Int? = nil
    /// How far back the last manual scan reached. Nil means the next run starts at 14 days.
    public var scanHorizonDays: Int? = nil
    public var earlierEligibleCount: Int? = nil

    public init(
        processedCaptureHashes: [String: String] = [:],
        lastRunAt: Date? = nil,
        eligibleRecordCount: Int = 0,
        analyzedRecordCount: Int = 0,
        discoveredCount: Int = 0,
        extractorVersion: Int? = nil
    ) {
        self.processedCaptureHashes = processedCaptureHashes
        self.lastRunAt = lastRunAt
        self.eligibleRecordCount = eligibleRecordCount
        self.analyzedRecordCount = analyzedRecordCount
        self.discoveredCount = discoveredCount
        self.extractorVersion = extractorVersion
    }
}

public struct ReminderFeedbackStats: Codable, Hashable, Sendable {
    public var confirmed: Int
    public var dismissed: Int
    public var completed: Int
    public var snoozed: Int
    public var updatedAt: Date

    public init(confirmed: Int = 0, dismissed: Int = 0, completed: Int = 0, snoozed: Int = 0, updatedAt: Date = .now) {
        self.confirmed = confirmed
        self.dismissed = dismissed
        self.completed = completed
        self.snoozed = snoozed
        self.updatedAt = updatedAt
    }
}

public enum ReminderFeedbackEvent: Sendable {
    case confirmed(hour: Int)
    case dismissed
    case completed
    case snoozed(hour: Int)
}

public struct ReminderLearningProfile: Codable, Hashable, Sendable {
    public var semanticFeedback: [String: ReminderFeedbackStats]
    public var preferredHourHistogram: [String: Int]
    public var excludedApplications: [String: String]?
    public var clearedHistory: [ReminderHistorySuppression]?
    /// Explicit opt-in. Connecting a model does not enable background model requests.
    public var automaticDiscovery: Bool? = nil
    /// Local reuse of saved daily reviews, with no additional model requests.
    public var reviewDiscoveryEnabled: Bool? = nil
    public var reviewedDailyFingerprints: [String: String]? = nil

    public init(
        semanticFeedback: [String: ReminderFeedbackStats] = [:],
        preferredHourHistogram: [String: Int] = [:]
    ) {
        self.semanticFeedback = semanticFeedback
        self.preferredHourHistogram = preferredHourHistogram
    }

    public mutating func record(_ event: ReminderFeedbackEvent, semanticKey: String, now: Date = .now) {
        guard !semanticKey.isEmpty else { return }
        var stats = semanticFeedback[semanticKey] ?? ReminderFeedbackStats(updatedAt: now)
        switch event {
        case .confirmed(let hour):
            stats.confirmed += 1
            preferredHourHistogram[String(hour), default: 0] += 1
        case .dismissed:
            stats.dismissed += 1
        case .completed:
            stats.completed += 1
        case .snoozed(let hour):
            stats.snoozed += 1
            preferredHourHistogram[String(hour), default: 0] += 1
        }
        stats.updatedAt = now
        semanticFeedback[semanticKey] = stats
    }

    public func confidenceAdjustment(for semanticKey: String) -> Double {
        guard let stats = semanticFeedback[semanticKey] else { return 0 }
        return min(Double(stats.confirmed + stats.completed) * 0.04, 0.12)
            - min(Double(stats.dismissed) * 0.08, 0.24)
    }

    public var preferredHour: Int {
        var bestHour = 9
        var bestCount = 0
        for (key, count) in preferredHourHistogram {
            guard let hour = Int(key), (0...23).contains(hour) else { continue }
            if count > bestCount || (count == bestCount && hour < bestHour) {
                bestHour = hour
                bestCount = count
            }
        }
        return bestHour
    }
}

public struct ReminderCandidate: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var dueAt: Date?
    public var sourceCaptureIDs: [UUID]
    public var confidence: Double
    public var status: ReminderStatus
    public var createdAt: Date
    public var updatedAt: Date
    public var origin: ReminderOrigin
    public var recurrence: ReminderRecurrence
    public var semanticKey: String
    public var scheduledAt: Date?
    public var completedAt: Date?
    public var dismissedUntil: Date?
    public var snoozeCount: Int
    /// Stable terminal timestamp; rescans and metadata updates must not move history to today.
    public var closedAt: Date?
    public var plannedForDay: LocalDay? = nil
    public var acceptedAt: Date? = nil
    public var analysis: ReminderAnalysis? = nil
    /// First occurrence of a repeating series. Later occurrences are computed from it, not from `dueAt`.
    public var recurrenceAnchor: Date? = nil
    /// A temporary one-off delay. `dueAt` keeps the regular time so snoozing never moves the series.
    public var snoozedUntil: Date? = nil

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        dueAt: Date? = nil,
        sourceCaptureIDs: [UUID] = [],
        confidence: Double,
        status: ReminderStatus = .proposed,
        createdAt: Date = .now,
        updatedAt: Date? = nil,
        origin: ReminderOrigin = .discovered,
        recurrence: ReminderRecurrence = .none,
        semanticKey: String = "",
        scheduledAt: Date? = nil,
        completedAt: Date? = nil,
        dismissedUntil: Date? = nil,
        snoozeCount: Int = 0,
        closedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.dueAt = dueAt
        self.sourceCaptureIDs = sourceCaptureIDs
        self.confidence = confidence
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.origin = origin
        self.recurrence = recurrence
        self.semanticKey = semanticKey
        self.scheduledAt = scheduledAt
        self.completedAt = completedAt
        self.dismissedUntil = dismissedUntil
        self.snoozeCount = snoozeCount
        self.closedAt = closedAt ?? (status.isHistory ? ((status == .completed ? completedAt : nil) ?? updatedAt ?? createdAt) : nil)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, detail, dueAt, sourceCaptureIDs, confidence, status, createdAt
        case updatedAt, origin, recurrence, semanticKey, scheduledAt, completedAt, dismissedUntil, snoozeCount, closedAt, analysis
        case plannedForDay, acceptedAt, recurrenceAnchor, snoozedUntil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        dueAt = try container.decodeIfPresent(Date.self, forKey: .dueAt)
        sourceCaptureIDs = try container.decodeIfPresent([UUID].self, forKey: .sourceCaptureIDs) ?? []
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.7
        status = try container.decodeIfPresent(ReminderStatus.self, forKey: .status) ?? .proposed
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        origin = try container.decodeIfPresent(ReminderOrigin.self, forKey: .origin) ?? .migrated
        recurrence = try container.decodeIfPresent(ReminderRecurrence.self, forKey: .recurrence) ?? .none
        semanticKey = try container.decodeIfPresent(String.self, forKey: .semanticKey) ?? ""
        scheduledAt = try container.decodeIfPresent(Date.self, forKey: .scheduledAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        dismissedUntil = try container.decodeIfPresent(Date.self, forKey: .dismissedUntil)
        snoozeCount = try container.decodeIfPresent(Int.self, forKey: .snoozeCount) ?? 0
        closedAt = try container.decodeIfPresent(Date.self, forKey: .closedAt) ?? (status.isHistory ? ((status == .completed ? completedAt : nil) ?? updatedAt) : nil)
        analysis = try container.decodeIfPresent(ReminderAnalysis.self, forKey: .analysis)
        plannedForDay = try container.decodeIfPresent(LocalDay.self, forKey: .plannedForDay)
        acceptedAt = try container.decodeIfPresent(Date.self, forKey: .acceptedAt)
        recurrenceAnchor = try container.decodeIfPresent(Date.self, forKey: .recurrenceAnchor)
        snoozedUntil = try container.decodeIfPresent(Date.self, forKey: .snoozedUntil)
    }
}

public struct PrivacySettings: Codable, Hashable, Sendable {
    public static let defaultExcludedTitleKeywords = ["Private Browsing", "InPrivate", "Incognito", "无痕", "隐私浏览", "隐身"]
    public var excludedBundleIdentifiers: Set<String>
    public var cloudUseEnabled: Bool
    /// Governs on-device loopback endpoints (Ollama / LM Studio) separately from cloud outbound permission.
    public var localModelEnabled: Bool
    public var retainScreenshots: Bool
    public var screenCapturePaused: Bool
    /// Skip a record while macOS reports secure text entry (a focused password field in any app).
    public var skipDuringSecureInput: Bool
    /// Window titles containing any keyword are not recorded. Covers private browsing windows that name themselves.
    public var excludedTitleKeywords: [String]
    /// Pages on these domains (and their subdomains) are not recorded. Needs Accessibility to read the address.
    public var excludedDomains: [String]
    /// Off by default. When on, a browser record keeps the page address without query or fragment.
    public var recordPageAddress: Bool

    public init(
        excludedBundleIdentifiers: Set<String> = ["com.apple.keychainaccess", "com.apple.Passwords", "com.apple.MobileSMS"],
        cloudUseEnabled: Bool = false,
        localModelEnabled: Bool = true,
        retainScreenshots: Bool = true,
        screenCapturePaused: Bool = false,
        skipDuringSecureInput: Bool = true,
        excludedTitleKeywords: [String] = PrivacySettings.defaultExcludedTitleKeywords,
        excludedDomains: [String] = [],
        recordPageAddress: Bool = false
    ) {
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.cloudUseEnabled = cloudUseEnabled
        self.localModelEnabled = localModelEnabled
        self.retainScreenshots = retainScreenshots
        self.screenCapturePaused = screenCapturePaused
        self.skipDuringSecureInput = skipDuringSecureInput
        self.excludedTitleKeywords = excludedTitleKeywords
        self.excludedDomains = excludedDomains
        self.recordPageAddress = recordPageAddress
    }

    private enum CodingKeys: String, CodingKey {
        case excludedBundleIdentifiers, cloudUseEnabled, localModelEnabled, retainScreenshots, screenCapturePaused
        case skipDuringSecureInput, excludedTitleKeywords, excludedDomains, recordPageAddress
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        excludedBundleIdentifiers = try c.decode(Set<String>.self, forKey: .excludedBundleIdentifiers)
        cloudUseEnabled = try c.decode(Bool.self, forKey: .cloudUseEnabled)
        localModelEnabled = try c.decodeIfPresent(Bool.self, forKey: .localModelEnabled) ?? true
        retainScreenshots = try c.decode(Bool.self, forKey: .retainScreenshots)
        screenCapturePaused = try c.decode(Bool.self, forKey: .screenCapturePaused)
        // Archives written before these settings existed get the protective defaults.
        skipDuringSecureInput = try c.decodeIfPresent(Bool.self, forKey: .skipDuringSecureInput) ?? true
        excludedTitleKeywords = try c.decodeIfPresent([String].self, forKey: .excludedTitleKeywords) ?? Self.defaultExcludedTitleKeywords
        excludedDomains = try c.decodeIfPresent([String].self, forKey: .excludedDomains) ?? []
        recordPageAddress = try c.decodeIfPresent(Bool.self, forKey: .recordPageAddress) ?? false
    }
}

public struct CapturePayload: Sendable {
    public var imageData: Data?
    public var sourceAppName: String?
    public var sourceBundleIdentifier: String?
    public var windowTitle: String?

    public init(imageData: Data?, sourceAppName: String?, sourceBundleIdentifier: String?, windowTitle: String?) {
        self.imageData = imageData
        self.sourceAppName = sourceAppName
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.windowTitle = windowTitle
    }
}
