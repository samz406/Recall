import Foundation

/// Topics, period reviews and long-term memory are projections of the daily reviews, which the model
/// writes once per day from the whole day's original text. Nothing here guesses speakers or subjects
/// with patterns, and every projected event keeps the daily review's source IDs and verbatim quotes.
public struct DailyKnowledgeEngine: Sendable {
    public init() {}

    /// Stable key for a topic name: case, spacing and punctuation do not split one matter in two.
    public static func topicKey(_ name: String) -> String { MatterEvidence.key(name) }

    /// 跟着别名映射到规范键。最多 4 跳，避免别名成环时死循环。
    public static func canonicalKey(_ topic: String, aliases: [String: String]) -> String {
        var key = topicKey(topic)
        var hops = 0
        while let next = aliases[key], next != key, hops < 4 { key = next; hops += 1 }
        return key
    }

    struct Entry: Sendable {
        var summary: DailySummary
        var item: DailySummaryItem
        var knowledge: DailyItemKnowledge
        var sources: [UUID]
    }

    /// Days that already have a structured review. Other days keep the older observed-file path.
    public func structuredDays(in state: RecallState, calendar: Calendar = .current) -> Set<Date> {
        Set(state.dailySummaries.filter { summary in
            !summary.ledger.isEmpty || summary.items.contains { $0.knowledge != nil }
        }.map { calendar.startOfDay(for: $0.day) })
    }

    /// An entry stays while at least one cited screenshot is still valid. Deleted or corrected
    /// screenshots are removed from its evidence. If the only first-person quote is gone, the entry
    /// is kept as a clue (not the user's own matter) instead of disappearing.
    func entries(in state: RecallState, alreadyCorrected: Bool = false, includingHighlights: Bool = false) -> [Entry] {
        let invalid = Set(state.matterCorrections.filter { $0.kind == .notMine || $0.kind == .inaccurate }.flatMap(\.evidenceIDs))
        // This projection only needs source existence and dates, not OCR overlays or understood
        // facts. Reprocessing every capture here made each period preflight scan the entire archive.
        var dates: [UUID: Date] = [:]
        if !alreadyCorrected {
            for correction in state.matterCorrections where !correction.isTopicCompletion && correction.kind == .eventDate {
                if let date = correction.eventAt { for id in correction.evidenceIDs { dates[id] = date } }
            }
        }
        let captures = state.captures.filter { !invalid.contains($0.id)
            && !state.privacy.excludedBundleIdentifiers.contains($0.sourceBundleIdentifier ?? "") }
        let live = Set(captures.map(\.id))
        let recordedAt = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, dates[$0.id] ?? $0.createdAt) })
        return state.dailySummaries.flatMap { summary -> [Entry] in
            var ledgerEntries: [Entry] = summary.ledger.compactMap { row in
                makeEntry(summary: summary, id: row.id, section: row.section, title: row.title, detail: row.detail,
                    topic: row.topic, kind: row.kind, status: row.status, owned: row.ownedByUser, category: row.category,
                    quotes: row.quotes, evidenceIDs: row.evidenceIDs, live: live, invalid: invalid, recordedAt: recordedAt,
                    topicID: row.topicID)
            }
            guard ledgerEntries.isEmpty || includingHighlights else { return ledgerEntries }
            let highlights = summary.items.compactMap { item -> Entry? in
                // Older daily reading items may predate topic/ownership metadata. Period reviews
                // still account for their text, as references; never invent first-person ownership.
                guard let knowledge = item.knowledge ?? (includingHighlights ? DailyItemKnowledge(topic: nil, kind: .reference,
                    status: "unknown", ownedByUser: false, quotes: [item.title, item.detail]) : nil) else { return nil }
                let quotes = knowledge.quotes.map { DailyLedgerQuote(text: $0, sourceIDs: item.evidenceIDs, speaker: knowledge.ownedByUser ? "user" : "unknown") }
                return makeEntry(summary: summary, id: item.id, section: item.section.rawValue, title: item.title, detail: item.detail,
                    topic: knowledge.topic, kind: knowledge.kind, status: knowledge.status, owned: knowledge.ownedByUser, category: knowledge.category,
                    quotes: quotes, evidenceIDs: item.evidenceIDs, live: live, invalid: invalid, recordedAt: recordedAt,
                    topicID: knowledge.topicID, reminderID: knowledge.reminderID, explicitCommitment: knowledge.explicitCommitment, condition: knowledge.condition, sourceVersions: knowledge.sourceVersions)
            }
            // Carry `topicID` / `reminderID` onto deduplicated ledger entries so period synthesis keeps exact identity links.
            // Also absorb same-day highlights that describe the exact same topic and subset of captures with
            // slightly different wording, keeping all quotes (and edited highlight prose) so nothing is lost
            // and concurrent edit fingerprints still observe any change to display items.
            var absorbedHighlightIDs = Set<UUID>()
            for idx in ledgerEntries.indices {
                let entryTopicKey = ledgerEntries[idx].knowledge.topic.map(Self.topicKey)
                let entrySources = Set(ledgerEntries[idx].sources)
                for highlight in highlights where !absorbedHighlightIDs.contains(highlight.item.id) {
                    let sameID = ledgerEntries[idx].item.id == highlight.item.id
                    let highlightSources = Set(highlight.sources)
                    let sameTopicIdentity: Bool = {
                        if let lid = ledgerEntries[idx].knowledge.topicID, let hid = highlight.knowledge.topicID {
                            return lid == hid
                        }
                        guard let lKey = entryTopicKey, !lKey.isEmpty,
                              let hKey = highlight.knowledge.topic.map(Self.topicKey), !hKey.isEmpty else {
                            return false
                        }
                        return lKey == hKey
                    }()
                    let sameExactRecord = ledgerEntries[idx].knowledge.topic == highlight.knowledge.topic
                        && ledgerEntries[idx].item.title == highlight.item.title
                        && entrySources == highlightSources
                    let sameDaySameSourceTopic = sameTopicIdentity
                        && ledgerEntries[idx].knowledge.kind == highlight.knowledge.kind
                        && ledgerEntries[idx].knowledge.ownedByUser == highlight.knowledge.ownedByUser
                        && !highlightSources.isEmpty && highlightSources.isSubset(of: entrySources)
                    guard sameID || sameExactRecord || sameDaySameSourceTopic else { continue }
                    if ledgerEntries[idx].knowledge.topicID == nil { ledgerEntries[idx].knowledge.topicID = highlight.knowledge.topicID }
                    if ledgerEntries[idx].knowledge.reminderID == nil { ledgerEntries[idx].knowledge.reminderID = highlight.knowledge.reminderID }
                    if ledgerEntries[idx].knowledge.explicitCommitment == nil { ledgerEntries[idx].knowledge.explicitCommitment = highlight.knowledge.explicitCommitment }
                    if ledgerEntries[idx].knowledge.condition == nil { ledgerEntries[idx].knowledge.condition = highlight.knowledge.condition }
                    var mergedQuotes = ledgerEntries[idx].knowledge.quotes
                    for candidate in highlight.knowledge.quotes where !candidate.isEmpty && !mergedQuotes.contains(candidate) {
                        mergedQuotes.append(candidate)
                    }
                    if highlight.item.title != ledgerEntries[idx].item.title, !highlight.item.title.isEmpty,
                       !mergedQuotes.contains(highlight.item.title) {
                        mergedQuotes.append(highlight.item.title)
                    }
                    if highlight.item.detail != ledgerEntries[idx].item.detail, !highlight.item.detail.isEmpty,
                       !mergedQuotes.contains(highlight.item.detail) {
                        mergedQuotes.append(highlight.item.detail)
                    }
                    ledgerEntries[idx].knowledge.quotes = mergedQuotes
                    ledgerEntries[idx].item.knowledge = ledgerEntries[idx].knowledge
                    absorbedHighlightIDs.insert(highlight.item.id)
                }
            }
            // The daily reading view and its ledger are written independently. A highlight missing
            // from the ledger must still reach period synthesis.
            return ledgerEntries + highlights.filter { highlight in
                !absorbedHighlightIDs.contains(highlight.item.id) && !ledgerEntries.contains { entry in
                    entry.item.id == highlight.item.id || (entry.knowledge.topic == highlight.knowledge.topic
                        && entry.knowledge.kind == highlight.knowledge.kind
                        && entry.knowledge.ownedByUser == highlight.knowledge.ownedByUser
                        && entry.knowledge.status == highlight.knowledge.status
                        && entry.knowledge.category == highlight.knowledge.category
                        && entry.item.title == highlight.item.title && entry.item.detail == highlight.item.detail
                        && Set(entry.sources) == Set(highlight.sources))
                }
            }
        }.map { original in
            guard original.knowledge.kind == .matter, let title = original.knowledge.topic else { return original }
            let registry = state.topicRegistry
            guard registry.organization?.routes.isEmpty == false else { return original }
            var probe = MatterEvent(id: original.item.id, title: title, detail: original.item.detail,
                                    recordedAt: original.summary.day, status: .explored, evidenceIDs: original.sources)
            probe.headline = original.item.title
            var entry = original
            if let target = registry.route(probe) {
                entry.knowledge.topicID = target.id
                entry.knowledge.topic = target.title
            } else { return original }
            entry.item.knowledge = entry.knowledge
            return entry
        }
    }

    private func makeEntry(summary: DailySummary, id: UUID, section: String, title: String, detail: String,
                           topic: String?, kind: DailyItemKind, status: String, owned: Bool, category: String?,
                           quotes: [DailyLedgerQuote], evidenceIDs: [UUID], live: Set<UUID>, invalid: Set<UUID>,
                           recordedAt: [UUID: Date], topicID: UUID? = nil, reminderID: UUID? = nil, explicitCommitment: Bool? = nil,
                           condition: String? = nil, sourceVersions: [String: String]? = nil) -> Entry? {
        let sources = evidenceIDs.filter { live.contains($0) && !invalid.contains($0) }
        guard !sources.isEmpty else { return nil }
        let sourceSet = Set(sources)
        let userQuotes = quotes.filter { $0.speaker == "user" && !$0.sourceIDs.isEmpty }
        var keptKind = kind
        var keptOwned = owned
        if keptOwned && !userQuotes.isEmpty && !userQuotes.contains(where: { !$0.sourceIDs.filter(sourceSet.contains).isEmpty }) {
            keptOwned = false
            if keptKind != .reference { keptKind = .reference }
        }
        let keptQuotes = quotes.filter { $0.sourceIDs.isEmpty || !$0.sourceIDs.filter(sourceSet.contains).isEmpty }.map(\.text)
        var knowledge = DailyItemKnowledge(topic: topic, kind: keptKind, status: status, ownedByUser: keptOwned,
            quotes: keptQuotes.isEmpty ? quotes.map(\.text) : keptQuotes, category: category)
        knowledge.topicID = topicID
        knowledge.reminderID = reminderID
        knowledge.explicitCommitment = explicitCommitment
        knowledge.condition = condition
        knowledge.sourceVersions = sourceVersions
        let sectionValue = DailySummarySection(rawValue: section) ?? .progress
        let item = DailySummaryItem(id: id, section: sectionValue, title: title, detail: detail, evidenceIDs: sources, knowledge: knowledge)
        return Entry(summary: summary, item: item, knowledge: knowledge, sources: sources)
    }

    /// Changes when any structured daily item (or the evidence it depends on) changes.
    public func fingerprint(in state: RecallState, includingHighlights: Bool = false) -> String {
        let rows = entries(in: state, includingHighlights: includingHighlights).map { entry -> String in
            var fields: [String] = [entry.item.id.uuidString, entry.knowledge.topic ?? "", entry.knowledge.kind.rawValue, entry.knowledge.status]
            fields += [entry.item.title, entry.item.detail, String(entry.knowledge.ownedByUser), entry.knowledge.category ?? ""]
            fields.append(String(entry.summary.day.timeIntervalSince1970))
            fields.append(entry.sources.map(\.uuidString).sorted().joined())
            fields.append(entry.knowledge.quotes.joined(separator: "\n"))
            return fields.joined(separator: "\u{1f}")
        }.sorted()
        return CaptureUnderstandingEngine.digest(rows.joined(separator: "\n"))
    }
    public func hasStructuredReviews(in state: RecallState) -> Bool {
        state.dailySummaries.contains { $0.items.contains { $0.knowledge != nil } }
    }

    static func status(_ value: String) -> WorkEpisodeStatus {
        switch value {
        case "completed": .completed
        case "pending": .pending
        case "inProgress", "progressed": .progressed
        case "blocked": .blocked
        default: .explored
        }
    }

    private static let metaActivityExact: Set<String> = [
        "当日工作学习记录", "当天工作学习记录", "今日工作学习记录", "每日工作学习记录", "日常工作学习记录",
        "当日工作与学习记录", "当天工作与学习记录", "今日工作与学习记录", "每日工作与学习记录",
        "工作学习记录", "工作与学习记录", "当日工作记录", "当天工作记录", "今日工作记录", "每日工作记录", "日常工作记录",
        "当日学习记录", "当天学习记录", "今日学习记录", "每日学习记录", "日常学习记录",
        "工作日志记录", "日常日志记录", "每日笔记整理", "当日笔记整理", "今日笔记整理", "笔记记录", "随手记录", "零散记录",
        "网页浏览", "日常浏览", "网页搜索", "随手浏览"
    ]
    private static let metaActivityRegex = try! NSRegularExpression(
        pattern: #"^(?:当日|当天|今日|今天|每日|每天|日常)(?:工作|学习|生活|个人|待办|事项|笔记|日志|记录|内容|工作与学习|工作学习)+(?:记录|日志|笔记|整理|清单|条目|汇总)$"#
    )

    /// 容器型/元活动主题（如“当日工作学习记录”“每日笔记整理”）：
    /// 记录动作本身不是一条业务主题，除非用户手动固定，否则不应占领顶层主题列表。
    public static func isMetaActivityTopic(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = topicKey(trimmed)
        if metaActivityExact.contains(normalized) { return true }
        return metaActivityRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
    }

    /// 识别单日单次“纯浏览未果 / 随手试玩 / 无后续查资料”类噪音，避免将路过式浏览拔高成正式主题。
    /// 只要包含明确产出、改动、决策、交付或下单等实质信号，就一律放行。
    static func looksLikeEphemeralBrowsing(title: String, entries: [Entry]) -> Bool {
        guard !entries.isEmpty else { return false }
        let combined = ([title] + entries.flatMap { [$0.item.title, $0.item.detail] }).joined(separator: " ")
        let lowerCombined = combined.lowercased()

        let deliverableCues = [
            "提交", "合入", "合并", "修复", "实现", "开发", "编写", "部署", "上线", "发布",
            "验证通过", "测试通过", "定位", "排查", "重构", "迁移", "方案", "设计", "输出",
            "创建", "搭建", "下单", "已购买", "已支付", "已预约", "回复", "发送", "安装",
            "配置", "接入", "评审", "验收", "完成", "已解决", "已确认", "决定", "结论",
            "pr #", "pr#", "commit", "mr #", "mr#", "issue #"
        ]
        // "未见下单" / "未下单" / "未购买" / "未完成" are explicitly negative; strip them before checking positive cues.
        let positiveScan = lowerCombined
            .replacingOccurrences(of: "未见下单", with: "")
            .replacingOccurrences(of: "未下单", with: "")
            .replacingOccurrences(of: "无下单", with: "")
            .replacingOccurrences(of: "未见购买", with: "")
            .replacingOccurrences(of: "未购买", with: "")
            .replacingOccurrences(of: "未完成", with: "")
            .replacingOccurrences(of: "未解决", with: "")
        if deliverableCues.contains(where: { positiveScan.contains($0) }) {
            return false
        }

        let noOutcomeBrowsingCues = [
            "未见下单", "未下单", "无下单", "未见购买", "未购买",
            "尚无后续结果", "暂无后续结果", "无后续结果", "未见后续",
            "仅浏览", "仅查看", "随手浏览", "逛了",
            "浏览了搜索结果", "浏览了商品", "浏览了首页", "的搜索结果"
        ]
        if noOutcomeBrowsingCues.contains(where: { combined.contains($0) }) {
            return true
        }

        // Pure casual trial or passive page viewing across every entry in this single-day bucket.
        let passiveVerbs = ["浏览", "逛了", "试用", "试玩", "查看京东", "查看天猫", "查看淘宝", "看了下", "随手看"]
        return entries.allSatisfy { entry in
            let text = entry.item.title + " " + entry.item.detail
            return passiveVerbs.contains(where: { text.contains($0) })
        }
    }

    private struct TopicBucket {
        var key: String
        var name: String
        var events: [MatterEvent]
        var entries: [Entry]
        var latestDay: Date
        var registeredTopic: Topic?
    }

    /// 将每日回顾中的 `matter` 条目按主题分桶并经过准入晋升门：
    /// - 满足用户显式意图、跨多日出现或单日有实质推进/待办/阻塞/完成信号 → 进入正式 `promoted` 主题；
    /// - 单日单次的纯观察（`.explored`）、纯 `insights` 现象、路过式浏览未果或容器型元活动 → 下沉到 `demoted`（资料与线索），
    ///   不删除任何原始记录；若改天再次出现，则因跨日印证自动晋升回正式主题。
    private func partitionedTopics(in state: RecallState, alreadyCorrected: Bool, calendar: Calendar = .current) -> (promoted: [MatterFile], demoted: [MatterFile]) {
        var groups: [String: TopicBucket] = [:]
        var recordedAt: [UUID: Date] = [:]
        recordedAt.reserveCapacity(state.captures.count)
        var manualOrNotedIDs = Set<UUID>()
        for capture in state.captures {
            recordedAt[capture.id] = capture.createdAt
            if (capture.textOrigin == .userInput && capture.manualMatter != nil)
                || (capture.userNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) {
                manualOrNotedIDs.insert(capture.id)
            }
        }
        let reminderSourceIDs = Set(state.reminders.filter { $0.status != .cancelled && $0.status != .dismissed }.flatMap(\.sourceCaptureIDs))
        let groupedTopicIDs = Set(state.topicGroups.flatMap { [$0.id] + $0.memberIDs }.map { state.canonicalTopicID($0) })
        let reviewedTopicIDs = Set(state.topicReviews.map { state.canonicalTopicID($0.id) })
        let correctedTopicIDs = Set(state.matterCorrections.compactMap { $0.topicID.map { state.canonicalTopicID($0) } })
        let separateSourceIDs = Set(state.matterCorrections.filter { $0.kind == .separate }.flatMap(\.evidenceIDs))

        for entry in entries(in: state, alreadyCorrected: alreadyCorrected) where entry.knowledge.kind == .matter && entry.knowledge.ownedByUser {
            guard var topic = entry.knowledge.topic, !Self.topicKey(topic).isEmpty else { continue }
            // 登记表启用后主题 ID 不再由名字决定；名字只作为显示与匹配依据。
            // 条目自带 topicID 时以它为准，避免改名后接到别的主题上。
            var registered = entry.knowledge.topicID.flatMap { state.topicRegistry.topic(id: $0) }
                ?? state.topicRegistry.topic(forName: topic)
            let moved = state.topicRegistry.organization?.routes[MatterEvent.routingKey(headline: entry.item.title, detail: entry.item.detail, ids: entry.sources)] != nil
            if !moved, TopicMatch.conflict(registered?.title ?? topic, entry.item.title) {
                if TopicMatch.conflict(topic, entry.item.title) { topic = entry.item.title }
                registered = state.topicRegistry.topic(forName: topic)
            }
            let key = registered.map { "topic:" + $0.id.uuidString }
                ?? "topic:" + Self.canonicalKey(topic, aliases: state.topicAliases)
            let earliest = entry.sources.compactMap { recordedAt[$0] }.min()
            var event = MatterEvent(id: Self.eventID(entry, key: key), title: topic,
                detail: entry.item.detail.isEmpty ? entry.item.title : entry.item.title + "：" + entry.item.detail,
                recordedAt: earliest ?? entry.summary.day, eventAt: earliest, status: Self.status(entry.knowledge.status),
                evidenceIDs: entry.sources.sorted { $0.uuidString < $1.uuidString },
                nextAction: entry.item.section.canonical == .actions ? entry.item.title : nil)
            event.quotes = entry.knowledge.quotes
            event.headline = entry.item.title
            event.sequence = 0
            var current = groups[key] ?? TopicBucket(key: key, name: topic, events: [], entries: [], latestDay: entry.summary.day, registeredTopic: registered)
            if current.registeredTopic == nil, let registered { current.registeredTopic = registered }
            // The latest name wins as the display title; compare days so order of iteration cannot decide it.
            if entry.summary.day >= current.latestDay {
                current.name = topic
                current.latestDay = entry.summary.day
            }
            current.events.append(event)
            current.entries.append(entry)
            groups[key] = current
        }

        var promoted: [MatterFile] = []
        var demoted: [MatterFile] = []
        promoted.reserveCapacity(groups.count)

        for bucket in groups.values {
            let ordered = bucket.events.sorted {
                $0.date == $1.date ? ($0.recordedAt == $1.recordedAt ? $0.id.uuidString < $1.id.uuidString : $0.recordedAt < $1.recordedAt) : $0.date < $1.date
            }
            let canonicalID = state.canonicalTopicID(bucket.key)
            let sourceIDs = Set(ordered.flatMap(\.evidenceIDs))

            let hasExplicitUserIntent: Bool = {
                if ordered.contains(where: state.topicRegistry.wasMoved) { return true }
                if !sourceIDs.isDisjoint(with: manualOrNotedIDs) { return true }
                if !sourceIDs.isDisjoint(with: reminderSourceIDs) { return true }
                if !sourceIDs.isDisjoint(with: separateSourceIDs) { return true }
                if bucket.entries.contains(where: { $0.knowledge.reminderID != nil }) { return true }
                if groupedTopicIDs.contains(canonicalID) || reviewedTopicIDs.contains(canonicalID) || correctedTopicIDs.contains(canonicalID) { return true }
                if let reg = bucket.registeredTopic {
                    if reg.parentID != nil || reg.manualLifecycle != nil || !reg.aliases.isEmpty { return true }
                }
                return false
            }()

            let shouldPromote: Bool = {
                if hasExplicitUserIntent { return true }
                if Self.isMetaActivityTopic(bucket.name) { return false }
                if TopicMatch.routine(bucket.name, events: ordered) && !bucket.entries.contains(where: { $0.knowledge.explicitCommitment == true }) { return false }
                let summaryDays = Set(bucket.entries.map { calendar.startOfDay(for: $0.summary.day) }).count
                let eventDays = Set(ordered.map { calendar.startOfDay(for: $0.date) }).count
                if max(summaryDays, eventDays) >= 2 { return true }

                // Single-day gate: require substantive work/action signal, not pure `.explored` / observation / passive browsing.
                let hasSubstantiveStatus = ordered.contains { $0.status != .explored }
                guard hasSubstantiveStatus else { return false }
                let onlyInsights = bucket.entries.allSatisfy { $0.item.section.canonical == .insights }
                if onlyInsights { return false }

                let hasStrongSignal = ordered.contains { $0.status == .completed || $0.status == .blocked || $0.nextAction != nil }
                    || bucket.entries.contains { $0.item.section.canonical == .actions || $0.knowledge.explicitCommitment == true }
                if !hasStrongSignal && Self.looksLikeEphemeralBrowsing(title: bucket.name, entries: bucket.entries) {
                    return false
                }
                return true
            }()

            if shouldPromote {
                promoted.append(state.applyingTopicCompletion(to: MatterFile(id: bucket.key, title: bucket.name, events: ordered)))
            } else {
                let refKey = "reference:" + Self.topicKey(bucket.name)
                let refEvents = ordered.map { event -> MatterEvent in
                    var copy = event
                    copy.status = .explored
                    copy.isReference = true
                    copy.nextAction = nil
                    return copy
                }
                demoted.append(MatterFile(id: refKey, title: bucket.name, events: refEvents))
            }
        }

        let sortedPromoted = promoted.sorted { $0.latest.date == $1.latest.date ? $0.id < $1.id : $0.latest.date > $1.latest.date }
        let sortedDemoted = demoted.sorted { $0.latest.date == $1.latest.date ? $0.id < $1.id : $0.latest.date > $1.latest.date }
        return (sortedPromoted, sortedDemoted)
    }

    /// Own matters grouped by topic, each day's item becoming one event. A later day's state replaces
    /// the earlier one in the topic's timeline order; nothing is merged away.
    public func matterFiles(in state: RecallState, alreadyCorrected: Bool = false) -> [MatterFile] {
        partitionedTopics(in: state, alreadyCorrected: alreadyCorrected).promoted
    }

    /// Material the user read or received, plus single-day ephemeral browsing/observations demoted by
    /// the topic promotion gate. Kept as references: searchable and inspectable without cluttering Topics.
    public func referenceFiles(in state: RecallState, alreadyCorrected: Bool = false) -> [MatterFile] {
        var groups: [String: (name: String, events: [MatterEvent])] = [:]
        let recordedAt = Dictionary(uniqueKeysWithValues: state.captures.map { ($0.id, $0.createdAt) })
        for entry in entries(in: state, alreadyCorrected: alreadyCorrected) where entry.knowledge.kind == .reference || !entry.knowledge.ownedByUser
            && entry.knowledge.kind == .matter {
            let name = entry.knowledge.topic ?? entry.item.title
            let key = "reference:" + Self.topicKey(name)
            let earliest = entry.sources.compactMap { recordedAt[$0] }.min()
            var event = MatterEvent(id: Self.eventID(entry, key: key), title: name,
                detail: entry.item.detail.isEmpty ? entry.item.title : entry.item.title + "：" + entry.item.detail,
                recordedAt: earliest ?? entry.summary.day, eventAt: earliest, status: .explored, evidenceIDs: entry.sources)
            event.quotes = entry.knowledge.quotes
            event.isReference = true
            groups[key, default: (name, [])].events.append(event)
        }
        for demoted in partitionedTopics(in: state, alreadyCorrected: alreadyCorrected).demoted {
            var bucket = groups[demoted.id] ?? (demoted.title, [])
            bucket.events.append(contentsOf: demoted.events)
            groups[demoted.id] = bucket
        }
        return groups.map { key, value in
            MatterFile(id: key, title: value.name, events: value.events.sorted { $0.date < $1.date })
        }.sorted { $0.latest.date > $1.latest.date }
    }

    /// Long-term personal context, principles and people/terminology stated by the user.
    /// Business/implementation rules belonging to a specific ticket stay in `matterFiles` and are excluded here.
    public func personalClaims(in state: RecallState, now: Date = .now) -> [MemoryClaim] {
        let safe = state.correctedForAnalysis()
        let sourcesByID = Dictionary(uniqueKeysWithValues: safe.captures.map { ($0.id, $0) })
        let kinds: [DailyItemKind: MemoryClaimKind] = [.preference: .preference, .agreement: .constraint, .person: .person]
        let grouped = Dictionary(grouping: entries(in: state).filter { entry in
            guard kinds[entry.knowledge.kind] != nil, entry.knowledge.ownedByUser else { return false }
            return AboutMeStatementNormalizer.qualifiesAsPersonalBackground(
                title: entry.item.title,
                detail: entry.item.detail,
                quotes: entry.knowledge.quotes,
                kind: entry.knowledge.kind,
                topic: entry.knowledge.topic
            )
        }) { entry in kinds[entry.knowledge.kind]!.rawValue + ":" + Self.topicKey(entry.item.title) }
        return grouped.compactMap { key, entries -> MemoryClaim? in
            guard let first = entries.min(by: { $0.summary.day < $1.summary.day }),
                  let last = entries.max(by: { $0.summary.day < $1.summary.day }),
                  let kind = kinds[first.knowledge.kind] else { return nil }
            let evidence = entries.flatMap { entry in
                entry.sources.map { id in
                    MemoryEvidence(captureID: id, fragment: 0, quote: entry.knowledge.quotes.first ?? entry.item.title,
                        speaker: "每日回顾（本人表述）",
                        sourceVersion: sourcesByID[id].map { MemoryKnowledgeEngine.version(of: $0, corrections: state.matterCorrections) } ?? "",
                        recordedAt: entry.summary.day, eventAt: nil, sourceApp: nil, sourceBundle: nil)
                }
            }
            let identifier = MemoryKnowledgeEngine.id("daily:" + key)
            let cleanedTitle = AboutMeStatementNormalizer.cleanUserStatement(last.item.title)
            let cleanedDetail = AboutMeStatementNormalizer.cleanUserStatement(last.item.detail)
            let statement = cleanedTitle.count >= 6 ? cleanedTitle : (cleanedDetail.isEmpty ? cleanedTitle : cleanedDetail)
            guard !statement.isEmpty else { return nil }
            var claim = MemoryClaim(id: identifier, key: identifier.uuidString, subjectID: "user",
                title: cleanedTitle.isEmpty ? statement : cleanedTitle, content: statement, kind: kind,
                state: .tentative, scope: .global, scopeID: nil, evidence: evidence,
                dependencies: [], supersedes: [], status: nil, resultStatus: nil, nextAction: nil,
                validFrom: first.summary.day, validUntil: Calendar.current.date(byAdding: .day, value: kind == .goal ? 30 : 180, to: last.summary.day),
                updatedAt: last.summary.day, explicit: false)
            if let until = claim.validUntil, until <= now { claim.state = .expired }
            return claim
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 最近活跃的主题显示名，按最近一次出现排序。只含名字，不含原文，
    /// 用于让每日回顾复用已有叫法，而不是为同一件事再起一个名字。
    public func recentTopicNames(in state: RecallState, now: Date = .now, days: Int = 30,
                                 limit: Int = 40, calendar: Calendar = .current) -> [String] {
        let cutoff = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        return matterFiles(in: state).filter { $0.latest.date >= cutoff }.prefix(limit).map(\.title)
    }

    /// 登记表里最近活跃的高质量主题（只含 id、名称与所属项目名）。
    /// 过滤掉已被晋升门降级的一次性浏览噪音和元活动容器，并优先保留多日活跃或已归入项目的主题，
    /// 避免噪音挤占 40 个名额导致真正需要复用的主题被反复起新名。
    func recentTopics(in state: RecallState, now: Date = .now, days: Int = 30,
                      limit: Int = 40) -> [DailyReviewInput.KnownTopic] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now)) ?? now
        let projectTitles = Dictionary(uniqueKeysWithValues: state.topicRegistry.topics.filter(\.isProject).map { ($0.id, $0.title) })
        let promotedFiles = matterFiles(in: state)
        var promotedByUUID: [UUID: MatterFile] = [:]
        var promotedByKey: [String: MatterFile] = [:]
        for file in promotedFiles {
            let canonical = state.canonicalTopicID(file.id)
            if canonical.hasPrefix("topic:"), let uuid = UUID(uuidString: String(canonical.dropFirst("topic:".count))) {
                promotedByUUID[uuid] = file
            }
            promotedByKey[Self.topicKey(file.title)] = file
        }
        let hasDailySummaries = !state.dailySummaries.isEmpty

        let candidates = state.topicRegistry.topics.filter { topic in
            guard !topic.isProject, !Self.isMetaActivityTopic(topic.title) else { return false }
            let matched = promotedByUUID[topic.id] ?? promotedByKey[Self.topicKey(topic.title)]
            let lastAt = max(topic.lastEventAt ?? .distantPast, matched?.latest.date ?? .distantPast)
            guard lastAt >= cutoff else { return false }
            if hasDailySummaries && matched == nil && topic.parentID == nil && topic.manualLifecycle != .active {
                return false
            }
            return true
        }

        let ranked = candidates.sorted { lhs, rhs in
            let leftFile = promotedByUUID[lhs.id] ?? promotedByKey[Self.topicKey(lhs.title)]
            let rightFile = promotedByUUID[rhs.id] ?? promotedByKey[Self.topicKey(rhs.title)]
            func score(_ topic: Topic, _ file: MatterFile?) -> Int {
                var value = 0
                if topic.parentID != nil { value += 2 }
                if let file {
                    if TopicRegistry.lifecycle(for: file, topic: topic, now: now) == .active { value += 2 }
                    if file.events.count >= 2 { value += 2 }
                }
                return value
            }
            let leftScore = score(lhs, leftFile), rightScore = score(rhs, rightFile)
            if leftScore != rightScore { return leftScore > rightScore }
            let leftAt = max(lhs.lastEventAt ?? .distantPast, leftFile?.latest.date ?? .distantPast)
            let rightAt = max(rhs.lastEventAt ?? .distantPast, rightFile?.latest.date ?? .distantPast)
            return leftAt > rightAt
        }

        return ranked
            .prefix(limit)
            .map { topic in
                DailyReviewInput.KnownTopic(
                    id: topic.id,
                    title: topic.title,
                    project: topic.parentID.flatMap { projectTitles[$0] }
                )
            }
    }

    /// 用户已创建的项目名（只含名称，不含原文），供每日回顾统一收敛主题粒度。
    func recentProjectNames(in state: RecallState, limit: Int = 20) -> [String] {
        state.topicRegistry.topics
            .filter(\.isProject)
            .sorted { ($0.lastEventAt ?? $0.createdAt) > ($1.lastEventAt ?? $1.createdAt) }
            .prefix(limit)
            .map(\.title)
    }

    /// Topics whose name the question mentions. Matching uses the topic's identifying words, not the whole question,
    /// so "后台理解流程" reaches the topic "Recall 后台理解流程" and a bare word like "进展" reaches nothing.
    public func topics(matching question: String, in state: RecallState, limit: Int = 3, alreadyCorrected: Bool = false) -> [MatterFile] {
        let wanted = Set(QuestionTerms.topicTerms(question).filter { $0.count >= 2 })
        guard !wanted.isEmpty else { return [] }
        let asked = question.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let scored = matterFiles(in: state, alreadyCorrected: alreadyCorrected).compactMap { file -> (MatterFile, Int)? in
            let name = file.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            var score = 0
            if asked.contains(name) { score += 100 }
            // Longer shared pieces say more than short ones; one short piece alone is too weak to select a topic.
            let own = Set(QuestionTerms.topicTerms(file.title).filter { $0.count >= 2 })
            let shared = wanted.intersection(own)
            score += shared.reduce(0) { $0 + $1.count * 3 }
            let long = shared.filter { $0.count >= 3 }.count
            guard score >= 100 || (long >= 1 && shared.count >= 2) || shared.count >= 3 else { return nil }
            return (file, score)
        }
        return scored.sorted { $0.1 == $1.1 ? $0.0.latest.date > $1.0.latest.date : $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    private static func eventID(_ entry: Entry, key: String) -> UUID {
        MatterEvidence.eventID(source: entry.summary.id, topic: key + "|" + entry.item.id.uuidString, ordinal: 0)
    }
}
