import Foundation

public struct ConversationSessionSummary: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var topicID: String?
    public var recentDays: Int?
    public var category: MemoryScopeCategory?
    public var appName: String?
    public var messageCount: Int
    public var updatedAt: Date
    public var isActive: Bool
    public var isPinned: Bool
    public var hasCustomTitle: Bool
    private var bodyEntries: [String]

    public init(
        id: UUID,
        title: String,
        topicID: String?,
        recentDays: Int? = nil,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil,
        messageCount: Int,
        updatedAt: Date,
        isActive: Bool,
        isPinned: Bool = false,
        hasCustomTitle: Bool = false,
        bodyEntries: [String] = []
    ) {
        self.id = id
        self.title = title
        self.topicID = topicID
        self.recentDays = recentDays
        self.category = category
        self.appName = appName
        self.messageCount = messageCount
        self.updatedAt = updatedAt
        self.isActive = isActive
        self.isPinned = isPinned
        self.hasCustomTitle = hasCustomTitle
        self.bodyEntries = bodyEntries
    }

    /// Searches session title, scope label, and lightweight body entries.
    /// Returns a 1-line context snippet when only the conversation body matched.
    public func matches(query: String, scopeLabel: String) -> (matched: Bool, bodySnippet: String?) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (true, nil) }
        if title.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            || scopeLabel.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return (true, nil)
        }
        for text in bodyEntries.reversed() {
            if let range = text.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) {
                return (true, Self.extractSnippet(from: text, around: range))
            }
        }
        return (false, nil)
    }

    private static func extractSnippet(from text: String, around range: Range<String.Index>) -> String {
        let lead = 14
        let tail = 34
        let start = text.index(range.lowerBound, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: tail, limitedBy: text.endIndex) ?? text.endIndex
        let prefix = start > text.startIndex ? "…" : ""
        let suffix = end < text.endIndex ? "…" : ""
        return prefix + String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
    }
}

/// Snapshot captured when deleting a conversation so it can be restored losslessly (including conversation-scoped claims).
public struct DeletedConversationUndoSnapshot: Identifiable, Sendable {
    public let id: UUID
    public let threadID: UUID
    public let title: String
    public let expiresAt: Date
    let thread: ConversationArchive.Thread
    let wasActive: Bool
    let expiredClaims: [(id: UUID, previousValidUntil: Date?)]

    init(
        id: UUID = UUID(),
        thread: ConversationArchive.Thread,
        wasActive: Bool,
        expiredClaims: [(id: UUID, previousValidUntil: Date?)],
        expiresAt: Date
    ) {
        self.id = id
        self.threadID = thread.id
        self.title = thread.displayTitle
        self.expiresAt = expiresAt
        self.thread = thread
        self.wasActive = wasActive
        self.expiredClaims = expiredClaims
    }
}

/// 会话消息单独落盘。每条消息原本都会编码包含 OCR 的整份存档，
/// 存档越大越慢；消息与截图内容无关，放到独立的小文件里读写。
enum ConversationStore {
    static func read(from url: URL, decoder: JSONDecoder) -> [ConversationMessage]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode([ConversationMessage].self, from: data)
    }

    static func readArchive(from url: URL, decoder: JSONDecoder) -> ConversationArchive? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return ConversationArchive.decode(data, decoder: decoder)
    }

    static func write(_ messages: [ConversationMessage], to url: URL, encoder: JSONEncoder) throws {
        var archive = ConversationArchive()
        archive.seedLegacyGlobal(messages: messages, summary: nil, coveredCount: 0)
        try writeArchive(archive, to: url, encoder: encoder)
    }

    static func writeArchive(_ archive: ConversationArchive, to url: URL, encoder: JSONEncoder) throws {
        let data = try encoder.encode(archive)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// 会话存档：以独立用户 Session（Thread）为一等公民，兼容旧版按作用域分桶存档及裸消息数组。
struct ConversationArchive: Codable, Sendable {
    struct Scope: Codable, Sendable {
        var messages: [ConversationMessage] = []
        /// 上一轮回答引用的来源，追问时优先作为候选。
        var lastCitedSourceIDs: [UUID] = []
        var updatedAt: Date = .now
    }

    struct Thread: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        var title: String = ""
        var customTitle: String? = nil
        var isPinned: Bool = false
        var topicID: String? = nil
        var recentDays: Int? = nil
        var category: MemoryScopeCategory? = nil
        var appName: String? = nil
        var messages: [ConversationMessage] = []
        var lastCitedSourceIDs: [UUID] = []
        var conversationSummary: String? = nil
        var coveredMessageCount: Int = 0
        var createdAt: Date = .now
        var updatedAt: Date = .now

        init(
            id: UUID = UUID(),
            title: String = "",
            customTitle: String? = nil,
            isPinned: Bool = false,
            topicID: String? = nil,
            recentDays: Int? = nil,
            category: MemoryScopeCategory? = nil,
            appName: String? = nil,
            messages: [ConversationMessage] = [],
            lastCitedSourceIDs: [UUID] = [],
            conversationSummary: String? = nil,
            coveredMessageCount: Int = 0,
            createdAt: Date = .now,
            updatedAt: Date = .now
        ) {
            self.id = id
            self.title = title
            self.customTitle = customTitle
            self.isPinned = isPinned
            self.topicID = topicID
            self.recentDays = recentDays
            self.category = category
            self.appName = appName
            self.messages = messages
            self.lastCitedSourceIDs = lastCitedSourceIDs
            self.conversationSummary = conversationSummary
            self.coveredMessageCount = coveredMessageCount
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, customTitle, isPinned, topicID, recentDays, category, appName, messages, lastCitedSourceIDs, conversationSummary, coveredMessageCount, createdAt, updatedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
            isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
            topicID = try c.decodeIfPresent(String.self, forKey: .topicID)
            recentDays = try c.decodeIfPresent(Int.self, forKey: .recentDays)
            category = try c.decodeIfPresent(MemoryScopeCategory.self, forKey: .category)
            appName = try c.decodeIfPresent(String.self, forKey: .appName)
            messages = try c.decodeIfPresent([ConversationMessage].self, forKey: .messages) ?? []
            lastCitedSourceIDs = try c.decodeIfPresent([UUID].self, forKey: .lastCitedSourceIDs) ?? []
            conversationSummary = try c.decodeIfPresent(String.self, forKey: .conversationSummary)
            coveredMessageCount = try c.decodeIfPresent(Int.self, forKey: .coveredMessageCount) ?? 0
            createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
            updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        }

        var scopeKey: String {
            topicID.map(ConversationArchive.topicScope) ?? ConversationArchive.globalScope
        }

        var nonSystemMessages: [ConversationMessage] {
            messages.filter { $0.role != .system }
        }

        var hasCustomTitle: Bool {
            !(customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }

        var displayTitle: String {
            if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return custom
            }
            let rawTitle = title.isEmpty ? Self.deriveTitle(from: messages) : title
            return rawTitle.isEmpty ? RecallLocalization.both("未命名对话", "Untitled chat") : rawTitle
        }

        static func deriveTitle(from messages: [ConversationMessage]) -> String {
            guard let first = messages.first(where: { $0.role == .user && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") }) else {
                return ""
            }
            let collapsed = first.content
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !collapsed.isEmpty else { return "" }
            return collapsed.count > 36 ? String(collapsed.prefix(36)) + "…" : collapsed
        }
    }

    var activeThreadID: UUID? = nil
    var activeScope: String = ConversationArchive.globalScope
    var scopes: [String: Scope] = [:]
    var threads: [Thread] = []
    var activeThreadByScope: [String: UUID] = [:]

    static let globalScope = "global"
    static func topicScope(_ topicID: String) -> String { "topic:" + topicID }
    static func topicID(fromScope scope: String) -> String? {
        guard scope.hasPrefix("topic:") else { return nil }
        let raw = String(scope.dropFirst("topic:".count))
        return raw.isEmpty ? nil : raw
    }

    mutating func seedLegacyGlobal(messages: [ConversationMessage], summary: String?, coveredCount: Int) {
        let thread = Self.sanitize(Thread(
            title: Thread.deriveTitle(from: messages),
            topicID: nil,
            recentDays: nil,
            messages: messages,
            conversationSummary: summary,
            coveredMessageCount: coveredCount
        ))
        activeThreadID = thread.id
        activeScope = Self.globalScope
        threads = [thread]
        activeThreadByScope = [Self.globalScope: thread.id]
        syncLegacyScopes()
    }

    @discardableResult
    mutating func ensureActiveThread(for scope: String? = nil) -> Thread {
        if let scope {
            if let activeID = activeThreadByScope[scope],
               let existing = threads.first(where: { $0.id == activeID && $0.scopeKey == scope }) {
                activeThreadID = existing.id
                activeScope = scope
                return existing
            }
            if let newest = threads.filter({ $0.scopeKey == scope }).max(by: { $0.updatedAt < $1.updatedAt }) {
                activeThreadID = newest.id
                activeScope = scope
                activeThreadByScope[scope] = newest.id
                return newest
            }
            let created = Thread(topicID: Self.topicID(fromScope: scope))
            threads.append(created)
            activeThreadID = created.id
            activeScope = scope
            activeThreadByScope[scope] = created.id
            syncLegacyScopes()
            return created
        }

        if let activeID = activeThreadID,
           let existing = threads.first(where: { $0.id == activeID }) {
            activeScope = existing.scopeKey
            activeThreadByScope[existing.scopeKey] = existing.id
            return existing
        }
        if let legacyID = activeThreadByScope[activeScope],
           let existing = threads.first(where: { $0.id == legacyID }) {
            activeThreadID = existing.id
            activeScope = existing.scopeKey
            return existing
        }
        if let newest = threads.max(by: { $0.updatedAt < $1.updatedAt }) {
            activeThreadID = newest.id
            activeScope = newest.scopeKey
            activeThreadByScope[newest.scopeKey] = newest.id
            return newest
        }
        let created = Thread(topicID: Self.topicID(fromScope: activeScope))
        threads.append(created)
        activeThreadID = created.id
        activeScope = created.scopeKey
        activeThreadByScope[created.scopeKey] = created.id
        syncLegacyScopes()
        return created
    }

    var currentThreadID: UUID? {
        activeThreadID ?? activeThreadByScope[activeScope]
    }

    mutating func updateCurrentThread(
        messages: [ConversationMessage],
        summary: String?,
        coveredCount: Int,
        touchUpdatedAt: Bool = true
    ) {
        let current = ensureActiveThread()
        guard let index = threads.firstIndex(where: { $0.id == current.id }) else { return }
        threads[index].messages = messages
        threads[index].conversationSummary = summary
        threads[index].coveredMessageCount = max(0, coveredCount)
        let derived = Thread.deriveTitle(from: messages)
        if !derived.isEmpty {
            threads[index].title = derived
        } else if messages.allSatisfy({ $0.role == .system }) {
            threads[index].title = ""
        }
        if touchUpdatedAt {
            threads[index].updatedAt = .now
        }
        syncLegacyScopes()
    }

    /// 在当前 Session 内更新检索范围（不切换 Session，不清空当前聊天记录）。
    mutating func updateCurrentScope(
        topicID: String?,
        recentDays: Int?,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil
    ) {
        let current = ensureActiveThread()
        guard let index = threads.firstIndex(where: { $0.id == current.id }) else { return }
        let normalizedDays = topicID == nil ? recentDays : nil
        let trimmedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedApp = (trimmedApp?.isEmpty ?? true) ? nil : trimmedApp
        guard threads[index].topicID != topicID
                || threads[index].recentDays != normalizedDays
                || threads[index].category != category
                || threads[index].appName != normalizedApp else { return }
        threads[index].topicID = topicID
        threads[index].recentDays = normalizedDays
        threads[index].category = category
        threads[index].appName = normalizedApp
        activeScope = threads[index].scopeKey
        activeThreadByScope[activeScope] = threads[index].id
        syncLegacyScopes()
    }

    mutating func setCurrentCitations(_ ids: [UUID], inScope scope: String? = nil) {
        let current = ensureActiveThread()
        guard let index = threads.firstIndex(where: { $0.id == current.id }) else { return }
        threads[index].lastCitedSourceIDs = ids
        syncLegacyScopes()
    }

    mutating func rewriteTopicID(from oldTopicID: String, to newTopicID: String) {
        guard oldTopicID != newTopicID else { return }
        _ = rewriteTopicIDs([oldTopicID: newTopicID])
    }

    /// All replacements map legacy keys to stable IDs, never to another legacy key.
    mutating func rewriteTopicIDs(_ replacements: [String: String]) -> (changed: Bool, threads: Set<UUID>) {
        guard !replacements.isEmpty else { return (false, []) }
        var updated = Set<UUID>()
        for index in threads.indices {
            guard let old = threads[index].topicID, let new = replacements[old] else { continue }
            threads[index].topicID = new
            updated.insert(threads[index].id)
        }
        var changed = !updated.isEmpty
        for old in replacements.keys.sorted() {
            guard let new = replacements[old] else { continue }
            let oldScope = Self.topicScope(old)
            let newScope = Self.topicScope(new)
            if let activeID = activeThreadByScope.removeValue(forKey: oldScope) {
                if activeThreadByScope[newScope] == nil {
                    activeThreadByScope[newScope] = activeID
                }
                changed = true
            }
            if activeScope == oldScope {
                activeScope = newScope
                changed = true
            }
        }
        if changed { syncLegacyScopes() }
        return (changed, updated)
    }

    func currentCitations() -> [UUID] {
        guard let id = currentThreadID,
              let thread = threads.first(where: { $0.id == id }) else {
            return scopes[activeScope]?.lastCitedSourceIDs ?? []
        }
        return thread.lastCitedSourceIDs
    }

    @discardableResult
    mutating func startNewThread(
        topicID: String?,
        recentDays: Int? = nil,
        category: MemoryScopeCategory? = nil,
        appName: String? = nil
    ) -> Thread {
        let current = ensureActiveThread()
        threads.removeAll { $0.id != current.id && $0.nonSystemMessages.isEmpty }
        let normalizedDays = topicID == nil ? recentDays : nil
        let trimmedApp = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedApp = (trimmedApp?.isEmpty ?? true) ? nil : trimmedApp
        if current.nonSystemMessages.isEmpty {
            threads.removeAll { $0.id == current.id }
        }
        let fresh = Thread(topicID: topicID, recentDays: normalizedDays, category: category, appName: normalizedApp)
        threads.append(fresh)
        activeThreadID = fresh.id
        activeScope = fresh.scopeKey
        activeThreadByScope[fresh.scopeKey] = fresh.id
        syncLegacyScopes()
        return fresh
    }

    mutating func selectThread(id: UUID) -> Thread? {
        guard let thread = threads.first(where: { $0.id == id }) else { return nil }
        threads.removeAll { $0.id != id && $0.nonSystemMessages.isEmpty }
        activeThreadID = thread.id
        let scope = thread.scopeKey
        activeScope = scope
        activeThreadByScope[scope] = thread.id
        syncLegacyScopes()
        return thread
    }

    mutating func deleteThread(id: UUID) -> Thread {
        if let result = deleteThreadCapturingSnapshot(id: id) {
            return result.active
        }
        return ensureActiveThread()
    }

    mutating func deleteThreadCapturingSnapshot(id: UUID) -> (removed: Thread, wasActive: Bool, active: Thread)? {
        guard let removed = threads.first(where: { $0.id == id }) else { return nil }
        let wasActive = currentThreadID == id
        threads.removeAll { $0.id == id }
        if activeThreadByScope[removed.scopeKey] == id {
            activeThreadByScope.removeValue(forKey: removed.scopeKey)
        }
        if activeThreadID == id {
            activeThreadID = nil
        }
        let active = ensureActiveThread()
        syncLegacyScopes()
        return (removed, wasActive, active)
    }

    mutating func restoreThread(_ thread: Thread, makeActive: Bool) {
        threads.removeAll { $0.id == thread.id }
        threads.append(thread)
        if makeActive {
            threads.removeAll { $0.id != thread.id && $0.nonSystemMessages.isEmpty }
            activeThreadID = thread.id
            activeScope = thread.scopeKey
            activeThreadByScope[thread.scopeKey] = thread.id
        }
        syncLegacyScopes()
    }

    @discardableResult
    mutating func renameThread(id: UUID, customTitle: String?) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        threads[index].customTitle = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
        return true
    }

    @discardableResult
    mutating func setThreadPinned(id: UUID, isPinned: Bool) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return false }
        threads[index].isPinned = isPinned
        return true
    }

    @discardableResult
    mutating func deleteThreads(forTopicID topicID: String) -> Bool {
        let scope = Self.topicScope(topicID)
        let beforeCount = threads.count
        let hadLegacy = scopes.removeValue(forKey: scope) != nil
        let removedIDs = Set(threads.filter { $0.scopeKey == scope }.map(\.id))
        threads.removeAll { $0.scopeKey == scope }
        activeThreadByScope.removeValue(forKey: scope)
        guard threads.count != beforeCount || hadLegacy else { return false }
        if let activeID = activeThreadID, removedIDs.contains(activeID) {
            activeThreadID = nil
        }
        if activeScope == scope {
            activeScope = Self.globalScope
        }
        _ = ensureActiveThread()
        syncLegacyScopes()
        return true
    }

    func summaries() -> [ConversationSessionSummary] {
        let activeID = currentThreadID
        return threads
            .filter { !$0.nonSystemMessages.isEmpty }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt == rhs.updatedAt ? lhs.createdAt > rhs.createdAt : lhs.updatedAt > rhs.updatedAt
            }
            .map { thread in
                let bodyEntries = thread.nonSystemMessages.suffix(40).map { msg in
                    let collapsed = msg.content
                        .components(separatedBy: .whitespacesAndNewlines)
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    return String(collapsed.prefix(400))
                }
                return ConversationSessionSummary(
                    id: thread.id,
                    title: thread.displayTitle,
                    topicID: thread.topicID,
                    recentDays: thread.recentDays,
                    category: thread.category,
                    appName: thread.appName,
                    messageCount: thread.nonSystemMessages.count,
                    updatedAt: thread.updatedAt,
                    isActive: thread.id == activeID,
                    isPinned: thread.isPinned,
                    hasCustomTitle: thread.hasCustomTitle,
                    bodyEntries: bodyEntries
                )
            }
    }

    mutating func syncLegacyScopes() {
        var mapped: [String: Scope] = [:]
        let scopeKeys = Set(threads.map(\.scopeKey)).union([activeScope])
        for key in scopeKeys {
            let chosen: Thread?
            if let id = activeThreadByScope[key], let match = threads.first(where: { $0.id == id && $0.scopeKey == key }) {
                chosen = match
            } else {
                chosen = threads.filter { $0.scopeKey == key }.max { $0.updatedAt < $1.updatedAt }
            }
            if let chosen {
                mapped[key] = Scope(messages: chosen.messages, lastCitedSourceIDs: chosen.lastCitedSourceIDs, updatedAt: chosen.updatedAt)
            }
        }
        scopes = mapped
    }

    static func sanitize(_ thread: Thread) -> Thread {
        var restored = thread
        for i in restored.messages.indices where !restored.messages[i].citations.isEmpty {
            let message = restored.messages[i]
            if message.role == .assistant && AnswerGrounding.isNoEvidenceReply(message.content) {
                restored.messages[i].citations = []
                restored.messages[i].sourceVersions = nil
            }
        }
        if let last = restored.messages.last(where: { $0.role == .assistant }), AnswerGrounding.isNoEvidenceReply(last.content) {
            restored.lastCitedSourceIDs = []
        }
        if restored.title.isEmpty {
            restored.title = Thread.deriveTitle(from: restored.messages)
        }
        return restored
    }

    /// 兼容旧的按作用域单会话存档及裸消息数组。
    static func decode(_ data: Data, decoder: JSONDecoder) -> ConversationArchive? {
        var archive: ConversationArchive
        if let decoded = try? decoder.decode(Self.self, from: data) {
            archive = decoded
            if archive.threads.isEmpty, !archive.scopes.isEmpty {
                for (scopeKey, scope) in archive.scopes.sorted(by: { $0.key < $1.key }) {
                    let thread = sanitize(Thread(
                        title: Thread.deriveTitle(from: scope.messages),
                        topicID: topicID(fromScope: scopeKey),
                        messages: scope.messages,
                        lastCitedSourceIDs: scope.lastCitedSourceIDs,
                        createdAt: scope.updatedAt,
                        updatedAt: scope.updatedAt
                    ))
                    archive.threads.append(thread)
                    archive.activeThreadByScope[scopeKey] = thread.id
                }
            } else {
                archive.threads = archive.threads.map(sanitize)
            }
        } else if let legacy = try? decoder.decode([ConversationMessage].self, from: data) {
            archive = ConversationArchive()
            archive.seedLegacyGlobal(messages: legacy, summary: nil, coveredCount: 0)
        } else {
            return nil
        }
        _ = archive.ensureActiveThread()
        archive.threads.removeAll { $0.id != archive.activeThreadID && $0.nonSystemMessages.isEmpty }
        archive.syncLegacyScopes()
        return archive
    }
}
