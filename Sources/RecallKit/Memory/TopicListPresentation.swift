import Foundation

/// 主题列表的纯展示逻辑：分组与相对时间。不读写存档，便于验证。
public enum TopicListPresentation {
    public static func lifecycle(for file: MatterFile, now: Date = .now, calendar: Calendar = .current,
                                 registry: TopicRegistry = TopicRegistry()) -> Topic.Lifecycle {
        let resolvedTopic = registry.topics.isEmpty ? nil : registry.resolvedTopic(for: file)
        return TopicRegistry.lifecycle(for: file, topic: resolvedTopic, now: now, calendar: calendar)
    }

    /// 细分三态：进行中、已搁置（手动放一放、仅观察记录）、已完成/归档。
    public static func sections(_ files: [MatterFile], now: Date = .now, calendar: Calendar = .current,
                                registry: TopicRegistry = TopicRegistry()) -> (active: [MatterFile], dormant: [MatterFile], done: [MatterFile]) {
        guard !files.isEmpty else { return ([], [], []) }
        let lookup = registry.topics.isEmpty ? nil : TopicLookup(registry: registry)
        var active: [MatterFile] = [], dormant: [MatterFile] = [], done: [MatterFile] = []
        active.reserveCapacity(files.count)
        for file in files {
            let resolvedLifecycle = TopicRegistry.lifecycle(for: file, topic: lookup?.resolve(file), now: now, calendar: calendar)
            switch resolvedLifecycle {
            case .active: active.append(file)
            case .dormant: dormant.append(file)
            case .done, .archived: done.append(file)
            }
        }
        return (active, dormant, done)
    }

    /// 进行中：生命周期为 active 的主题；已完成、主动搁置与归档折叠。
    /// 没有登记表时退回按最近事件状态判断。
    public static func group(_ files: [MatterFile], now: Date = .now, calendar: Calendar = .current,
                             registry: TopicRegistry = TopicRegistry()) -> (active: [MatterFile], done: [MatterFile]) {
        let split = sections(files, now: now, calendar: calendar, registry: registry)
        return (split.active, split.dormant + split.done)
    }

    /// 按项目分组：项目 → 主题。没有父项目或项目已不存在的主题归入 `project == nil` 组，排在最后。
    public static func groupedByProject(_ files: [MatterFile], registry: TopicRegistry) -> [(project: Topic?, files: [MatterFile])] {
        guard !registry.topics.isEmpty, !files.isEmpty else { return [(nil, files)] }
        let lookup = TopicLookup(registry: registry)
        var buckets: [UUID: [MatterFile]] = [:]
        var loose: [MatterFile] = []
        for file in files {
            let topic = lookup.resolve(file)
            if let parent = topic?.parentID, let project = lookup.project(id: parent) {
                buckets[project.id, default: []].append(file)
            } else {
                loose.append(file)
            }
        }
        let projects = registry.topics
            .filter { $0.isProject && buckets[$0.id] != nil }
            .sorted { ($0.lastEventAt ?? .distantPast) > ($1.lastEventAt ?? .distantPast) }
            .map { (project: Optional($0), files: buckets[$0.id] ?? []) }
        return projects + (loose.isEmpty ? [] : [(project: nil, files: loose)])
    }

    private struct TopicLookup {
        private let registry: TopicRegistry
        private let byUUID: [UUID: Topic]
        private let byNameKey: [String: Topic]

        init(registry: TopicRegistry) {
            self.registry = registry
            var uuidMap: [UUID: Topic] = [:]
            uuidMap.reserveCapacity(registry.topics.count)
            var nameMap: [String: Topic] = [:]
            nameMap.reserveCapacity(registry.topics.count * 2)
            for topic in registry.topics {
                uuidMap[topic.id] = topic
                let titleKey = DailyKnowledgeEngine.topicKey(topic.title)
                if !titleKey.isEmpty, nameMap[titleKey] == nil {
                    nameMap[titleKey] = topic
                }
                for alias in topic.aliases {
                    let aliasKey = DailyKnowledgeEngine.topicKey(alias)
                    if !aliasKey.isEmpty, nameMap[aliasKey] == nil {
                        nameMap[aliasKey] = topic
                    }
                }
            }
            self.byUUID = uuidMap
            self.byNameKey = nameMap
        }

        func project(id: UUID) -> Topic? {
            guard let topic = byUUID[id], topic.isProject else { return nil }
            return topic
        }

        func resolve(_ file: MatterFile) -> Topic? {
            let canonical = registry.canonicalID(file.id)
            if canonical.hasPrefix("topic:"),
               let uuid = UUID(uuidString: String(canonical.dropFirst("topic:".count))),
               let found = byUUID[uuid] {
                return found
            }
            if let uuid = UUID(uuidString: canonical), let found = byUUID[uuid] {
                return found
            }
            let trimmed = file.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return byNameKey[DailyKnowledgeEngine.topicKey(trimmed)]
        }
    }

    public static func relativeTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return RecallLocalization.both("今天", "Today")
        case 1: return RecallLocalization.both("昨天", "Yesterday")
        case 2...30: return RecallLocalization.both("\(days) 天前", "\(days) days ago")
        default: return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    public static func daysSince(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
    }

    /// Objective quiet-period indicator for active topics without recent records (7+ days).
    /// Reports only the recorded gap, never inferring procrastination or stagnation.
    public static func quietActiveLabel(
        for file: MatterFile,
        lifecycle: Topic.Lifecycle,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> String? {
        guard lifecycle == .active else { return nil }
        let days = daysSince(file.latest.date, now: now, calendar: calendar)
        guard days >= 7 else { return nil }
        return RecallLocalization.both("\(days) 天无新记录", "No updates for \(days)d")
    }

    /// Pure local detector for handed-off / PR-submitted topics (e.g. "提交 PR #214", "等待评审/合入/上线")
    /// that have no local next action or blocker, so the list can distinguish them from hands-on active work.
    public static func isSubmittedWaiting(_ file: MatterFile) -> Bool {
        guard file.latest.status == .progressed,
              file.latest.nextAction == nil,
              ManualMatterNote.extractedNextAction(from: file.latest.detail) == nil else {
            return false
        }
        let text = [file.latest.headline ?? "", file.latest.detail].joined(separator: " ")
        let lower = text.lowercased()
        let activeHandsonCues = ["卡住", "受阻", "报错", "异常", "失败", "需要我", "待我", "还没做", "尚未修复", "继续开发", "待修复"]
        if activeHandsonCues.contains(where: { lower.contains($0) }) { return false }
        let submittedCues = [
            "已提交", "提交了", "提交移除", "提交 pr", "pr #", "pr#", "发起了 pr", "发起评审",
            "待合入", "等待评审", "等待合入", "已合入 main", "已合入主干", "等待上线", "等待发版",
            "等待部署", "等待对方", "等对方反馈", "待对方确认", "等待运维"
        ]
        return submittedCues.contains(where: { lower.contains($0) })
    }

    /// Orders active topics by actionable priority rather than raw chronology, and separates
    /// recent/urgent items (`focused`) from 7+ day quiet items (`quiet`).
    public static func orderedActive(
        _ files: [MatterFile],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (focused: [MatterFile], quiet: [MatterFile]) {
        guard !files.isEmpty else { return ([], []) }
        func priorityRank(_ file: MatterFile) -> Int {
            if file.latest.status == .pending, file.latest.topicStage == "未确认" { return 3 }
            if file.latest.status == .blocked || file.latest.nextAction != nil { return 0 }
            if file.latest.status == .pending { return 1 }
            if isSubmittedWaiting(file) { return 3 }
            return 2
        }
        var focused: [MatterFile] = []
        var quiet: [MatterFile] = []
        focused.reserveCapacity(files.count)
        for file in files {
            let days = daysSince(file.latest.date, now: now, calendar: calendar)
            let isUrgent = file.latest.status == .blocked
            if days >= 7 && !isUrgent {
                quiet.append(file)
            } else {
                focused.append(file)
            }
        }
        focused.sort { lhs, rhs in
            let leftRank = priorityRank(lhs), rightRank = priorityRank(rhs)
            if leftRank != rightRank { return leftRank < rightRank }
            return lhs.latest.date == rhs.latest.date ? lhs.id < rhs.id : lhs.latest.date > rhs.latest.date
        }
        quiet.sort { lhs, rhs in
            lhs.latest.date == rhs.latest.date ? lhs.id < rhs.id : lhs.latest.date > rhs.latest.date
        }
        return (focused, quiet)
    }

    /// Workspace filter buckets that automatically cool 7+ day quiet, unblocked, unpinned active
    /// topics into the "先放下" bucket without mutating or mislabeling their underlying lifecycle.
    public static func workspaceBuckets(
        _ files: [MatterFile],
        registry: TopicRegistry = TopicRegistry(),
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (active: [MatterFile], shelved: [MatterFile], cooledIDs: Set<String>, done: [MatterFile]) {
        let split = sections(files, now: now, calendar: calendar, registry: registry)
        let ordered = orderedActive(split.active, now: now, calendar: calendar)
        var pinnedQuiet: [MatterFile] = []
        var cooledQuiet: [MatterFile] = []
        for file in ordered.quiet {
            if registry.pinned(file.id) {
                pinnedQuiet.append(file)
            } else {
                cooledQuiet.append(file)
            }
        }
        let activeBucket = pinnedQuiet + ordered.focused
        let shelvedBucket = split.dormant + cooledQuiet
        return (
            active: activeBucket,
            shelved: shelvedBucket,
            cooledIDs: Set(cooledQuiet.map(\.id)),
            done: split.done
        )
    }

    public struct TopicMergeSuggestion: Identifiable, Equatable, Sendable {
        public let id: String
        public let partner: MatterFile
        public let sharedTerms: [String]

        public init(id: String, partner: MatterFile, sharedTerms: [String]) {
            self.id = id
            self.partner = partner
            self.sharedTerms = sharedTerms
        }
    }

    /// Purely local, deterministic near-duplicate topic suggestion based on shared subject terms
    /// and time proximity. Respects work/personal privacy boundaries and never calls a model.
    public static func suggestedMergePartner(
        for file: MatterFile,
        in files: [MatterFile],
        state: RecallState
    ) -> TopicMergeSuggestion? {
        let memberIDs = Set(state.topicGroups.flatMap(\.memberIDs))
        let groupIDs = Set(state.topicGroups.map(\.id))
        func isAvailable(_ id: String) -> Bool {
            !memberIDs.contains(id) && (!id.hasPrefix("group:") || groupIDs.contains(id))
        }
        guard isAvailable(file.id) else { return nil }
        let sourceKey = DailyKnowledgeEngine.topicKey(file.title)
        let sourceTerms = MatterMemoryEngine.subjectTerms(file.title)
        guard !sourceKey.isEmpty, sourceTerms.count >= 2 || sourceKey.count >= 4 else { return nil }

        let categoryIndex = ReviewCategoryIndex(state: state)
        let sourceCategory = categoryIndex.category(for: file)

        var best: (partner: MatterFile, score: Double, shared: [String])?
        for candidate in files where candidate.id != file.id && isAvailable(candidate.id) {
            let candidateCategory = categoryIndex.category(for: candidate)
            if (sourceCategory == .personal && candidateCategory == .work)
                || (sourceCategory == .work && candidateCategory == .personal) {
                continue
            }
            if abs(candidate.latest.date.timeIntervalSince(file.latest.date)) > 45 * 86_400 {
                continue
            }
            let a = state.topicRegistry.resolvedTopic(for: file)?.parentID
            let b = state.topicRegistry.resolvedTopic(for: candidate)?.parentID
            guard a == nil || b == nil || a == b, !TopicMatch.conflict(file.title, candidate.title),
                  TopicMatch.feature(file.title, candidate.title) != nil else { continue }
            let candidateKey = DailyKnowledgeEngine.topicKey(candidate.title)
            let candidateTerms = MatterMemoryEngine.subjectTerms(candidate.title)
            let shared = Array(sourceTerms.intersection(candidateTerms)).sorted()
            let smallerCount = max(1, min(sourceTerms.count, candidateTerms.count))
            let overlap = Double(shared.count) / Double(smallerCount)
            let substringMatch = min(sourceKey.count, candidateKey.count) >= 4
                && (sourceKey.contains(candidateKey) || candidateKey.contains(sourceKey))

            guard substringMatch || (shared.count >= 2 && overlap >= 0.5) || (shared.count >= 3 && overlap >= 0.4) else {
                continue
            }
            let score = Double(shared.count) * 2.0 + overlap * 4.0 + (substringMatch ? 3.0 : 0.0)
            if let current = best {
                if score > current.score || (score == current.score && candidate.latest.date > current.partner.latest.date) {
                    best = (candidate, score, shared)
                }
            } else {
                best = (candidate, score, shared)
            }
        }
        guard let best else { return nil }
        let pairID = [file.id, best.partner.id].sorted().joined(separator: "|")
        return TopicMergeSuggestion(id: pairID, partner: best.partner, sharedTerms: Array(best.shared.prefix(4)))
    }

    public struct ProjectClusterSuggestion: Identifiable, Equatable, Sendable {
        public let id: String
        public var dismissalKey: String { id + "|" + files.map(\.id).sorted().joined(separator: "|") }
        public let suggestedProjectTitle: String
        public let existingProjectID: UUID?
        public let files: [MatterFile]

        public init(id: String, suggestedProjectTitle: String, existingProjectID: UUID?, files: [MatterFile]) {
            self.id = id
            self.suggestedProjectTitle = suggestedProjectTitle
            self.existingProjectID = existingProjectID
            self.files = files
        }
    }

    /// Purely local, deterministic grouping suggestions for ungrouped topics based on shared
    /// leading subject/product prefixes or existing project names. Never calls a model.
    public static func suggestedProjectClusters(
        from files: [MatterFile],
        registry: TopicRegistry
    ) -> [ProjectClusterSuggestion] {
        guard !files.isEmpty else { return [] }
        let lookup = TopicLookup(registry: registry)
        let existingProjects = registry.topics.filter(\.isProject)
        let ungrouped = files.filter { file in
            guard let topic = lookup.resolve(file), let parentID = topic.parentID else { return true }
            return lookup.project(id: parentID) == nil
        }
        guard !ungrouped.isEmpty else { return [] }

        var matchedToExisting: [UUID: [MatterFile]] = [:]
        var remaining: [MatterFile] = []

        for file in ungrouped {
            if let project = matchingExistingProject(for: file.title, projects: existingProjects) {
                matchedToExisting[project.id, default: []].append(file)
            } else {
                remaining.append(file)
            }
        }

        var suggestions: [ProjectClusterSuggestion] = []
        for project in existingProjects {
            if let matches = matchedToExisting[project.id], !matches.isEmpty {
                suggestions.append(ProjectClusterSuggestion(
                    id: "existing:\(project.id.uuidString)",
                    suggestedProjectTitle: project.title,
                    existingProjectID: project.id,
                    files: matches
                ))
            }
        }

        var buckets: [String: (display: String, files: [MatterFile])] = [:]
        for file in remaining {
            guard let prefix = leadingClusterPrefix(from: file.title) else { continue }
            let key = prefix.lowercased()
            var entry = buckets[key] ?? (display: prefix, files: [])
            if entry.display.first?.isLowercase == true && prefix.first?.isUppercase == true {
                entry.display = prefix
            }
            entry.files.append(file)
            buckets[key] = entry
        }

        let newSuggestions = buckets
            .filter { $0.value.files.count >= 2 }
            .sorted {
                if $0.value.files.count != $1.value.files.count {
                    return $0.value.files.count > $1.value.files.count
                }
                return $0.key < $1.key
            }
            .map { key, value in
                ProjectClusterSuggestion(
                    id: "prefix:\(key)",
                    suggestedProjectTitle: value.display,
                    existingProjectID: nil,
                    files: value.files
                )
            }

        suggestions.append(contentsOf: newSuggestions)
        return Array(suggestions.prefix(3))
    }

    private static func matchingExistingProject(for title: String, projects: [Topic]) -> Topic? {
        let lowerTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerTitle.isEmpty else { return nil }
        for project in projects {
            let trimmed = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            if lowerTitle.hasPrefix(trimmed.lowercased()) { return project }
            if let prefix = leadingClusterPrefix(from: trimmed),
               prefix.count >= 3,
               let titlePrefix = leadingClusterPrefix(from: title),
               titlePrefix.lowercased() == prefix.lowercased() {
                return project
            }
        }
        return nil
    }

    private static func leadingClusterPrefix(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Leading ASCII identifier/brand (e.g. "Gmaker 桌面端本地预览" -> "Gmaker", "Recall 概览明细" -> "Recall")
        var asciiEnd = trimmed.startIndex
        while asciiEnd < trimmed.endIndex {
            let scalar = trimmed[asciiEnd]
            if scalar.isASCII && (scalar.isLetter || scalar.isNumber || scalar == "-" || scalar == "_") {
                asciiEnd = trimmed.index(after: asciiEnd)
            } else {
                break
            }
        }
        if asciiEnd > trimmed.startIndex {
            let token = String(trimmed[..<asciiEnd])
            let remainder = trimmed[asciiEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
            if token.count >= 3, token.contains(where: \.isLetter), !remainder.isEmpty {
                return token
            }
        }

        // 2. Leading segment before space or colon/dash separator (2–8 chars)
        let separators = CharacterSet(charactersIn: " ：:-—/·")
        if let range = trimmed.rangeOfCharacter(from: separators) {
            let head = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let generic: Set<String> = ["关于", "问题", "修复", "优化", "检查", "支持", "实现", "新增", "调整", "处理", "排查", "讨论", "需求", "测试"]
            if (2...8).contains(head.count), !tail.isEmpty, !generic.contains(head) {
                return head
            }
        }
        return nil
    }
}
