import Foundation

public enum TopicMatch {
    private static let generic: Set<String> = ["项目", "优化", "开发", "界面", "应用", "功能", "模块", "页面", "系统", "调整", "修复", "处理", "实现", "相关", "方案", "测试", "问题", "代码", "需求", "文档", "仓库", "同步", "部署", "流程", "产品", "本地", "改进", "设计", "使用", "更新", "发布", "状态", "验证", "结果", "完成", "数据", "工程", "构建", "服务", "接口", "体验", "修改", "内容", "管理", "自动", "支持", "进行", "记录", "工具", "分析"]
    private static let productSuffixes = ["应用", "阅读器", "客户端", "平台", "管理系统", "小程序", "模拟器", "工作台"]
    static func product(_ name: String) -> String? {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffix = productSuffixes.compactMap({ text.range(of: $0) }).min(by: { $0.upperBound < $1.upperBound }) {
            let prefix = text[..<suffix.lowerBound]
            if (2...10).contains(prefix.count) && prefix.allSatisfy({ !$0.isASCII && $0.isLetter }) {
                return String(text[..<suffix.upperBound])
            }
        }
        let word = String(text.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        guard word.count >= 2, word.first?.isLetter == true, word.count < text.count,
              !["api","pr","ui","ai","java","swift","git","ios","macos","sql","http","fix","web","app","pdf","ssh","mcp","mr","sdk"].contains(word.lowercased()) else { return nil }
        return word.lowercased()
    }

    public static func conflict(_ a: String, _ b: String) -> Bool {
        guard let x = product(a), let y = product(b), x != y else { return false }
        return !a.lowercased().contains(y) && !b.lowercased().contains(x)
    }

    /// Only an actual shared feature qualifies. Never count a product prefix or two overlapping bigrams.
    public static func feature(_ a: String, _ b: String) -> String? {
        func clean(_ name: String) -> [Substring] {
            let text = name.lowercased().dropFirst(product(name)?.count ?? 0)
            return text.split { !$0.isLetter && !$0.isNumber }
        }
        let left = clean(a), right = clean(b)
        var best: String?
        for x in left {
            let chars = Array(x.prefix(80))
            guard chars.count >= 4 else { continue }
            for start in 0...(chars.count - 4) {
                var term = String(chars[start..<(start + 4)])
                guard right.contains(where: { $0.contains(term) }) else { continue }
                for i in (start + 4)..<chars.count {
                    let longer = term + String(chars[i])
                    guard right.contains(where: { $0.contains(longer) }) else { break }
                    term = longer
                }
                guard !["助手", "客户端", "桌面端", "网页版", "app", "studio", "android", "ios"].contains(term),
                      !(term.allSatisfy(\.isASCII) && (x != term || !right.contains(Substring(term)))),
                      !(generic.contains(String(term.prefix(2))) && generic.contains(String(term.suffix(2)))) else { continue }
                if term.count > (best?.count ?? 0) { best = term }
            }
        }
        return best
    }

    static func routine(_ title: String, events: [MatterEvent]) -> Bool {
        guard ["仓库同步", "代码同步", "同步仓库", "本地构建", "构建启动", "构建运行", "网络接口状态检查"].contains(where: title.contains) else { return false }
        return events.allSatisfy { e in
            e.nextAction == nil && e.status != .blocked && e.status != .pending &&
            !["失败","修复","决定","异常","回滚","解决","故障定位","已发布","排查"].contains(where: e.detail.contains)
        }
    }
}

struct TopicOrganization: Codable, Equatable, Sendable {
    struct Route: Codable, Equatable, Sendable {
        var target: UUID
        var sources: Set<UUID>
        var learnedKey: String?
    }
    struct Lesson: Codable, Equatable, Sendable {
        var text: String?
        var sources: Set<UUID>
        var fingerprint: String
    }
    var routes: [String: Route] = [:]
    var pins = Set<String>()
    var kinds: [String: TopicKind] = [:]
    var dismissed = Set<String>()
    var helpful = Set<String>()
    var lessons: [String: Lesson] = [:]

    mutating func purge(_ ids: Set<UUID>) {
        routes = routes.filter { $0.value.sources.isDisjoint(with: ids) }
        lessons = lessons.filter { $0.value.sources.isDisjoint(with: ids) }
    }
}

public enum TopicEdit: Sendable {
    case pin(String, Bool), kind(String, TopicKind?), dismiss(String), resetSuggestions
    case lesson(MatterFile, String?), removeLesson(String), helpful(String, Bool)
    case move(MatterFile, Set<UUID>, String, Bool), undoMoves([MatterEvent])
}

private extension MatterFile {
    /// Cached claims and raw notes have different IDs. Bind the user's decision to the actual facts.
    var organizationFingerprint: String {
        let parts = events.map { event in
            [event.routingKey, event.status.rawValue, event.detail, event.nextAction ?? "",
             String(Int(event.date.timeIntervalSince1970))].joined(separator: "\u{1f}")
        }
        return CognitionHash.sha256(parts.joined(separator: "\n"))
    }
}

extension MatterEvent {
    var routingKey: String {
        Self.routingKey(headline: headline ?? detail, detail: detail, ids: evidenceIDs)
    }
    static func routingKey(headline: String, detail: String, ids: [UUID]) -> String {
        let raw = detail.hasPrefix(headline + "：") ? String(detail.dropFirst(headline.count + 1)) : detail
        return CognitionHash.sha256(ids.map(\.uuidString).sorted().joined() + "|" + headline + "|" + raw)
    }
    static func learningKey(topic: String, headline: String) -> String? {
        let key = DailyKnowledgeEngine.topicKey(headline)
        guard key.count >= 6, TopicMatch.product(headline) != nil else { return nil }
        return CognitionHash.sha256(DailyKnowledgeEngine.topicKey(topic) + "|" + key)
    }
}

extension TopicRegistry {
    public func pinned(_ id: String) -> Bool { organization?.pins.contains(canonicalID(id)) == true }
    public mutating func setPinned(_ id: String, _ enabled: Bool) {
        var prefs = organization ?? TopicOrganization()
        if enabled { prefs.pins.insert(canonicalID(id)) } else { prefs.pins.remove(canonicalID(id)) }
        organization = prefs
    }
    public func kind(for file: MatterFile) -> TopicKind {
        organization?.kinds[canonicalID(file.id)] ?? TopicKind.infer(file.title)
    }
    public func dismissed(_ key: String) -> Bool {
        guard let dismissed = organization?.dismissed, !dismissed.isEmpty else { return false }
        return dismissed.contains(CognitionHash.sha256(key))
    }
    public var hasDismissals: Bool { organization?.dismissed.isEmpty == false }
    public func helpful(_ key: String) -> Bool { organization?.helpful.contains(CognitionHash.sha256(key)) == true }
    public func wasMoved(_ event: MatterEvent) -> Bool { organization?.routes[event.routingKey] != nil }
    public func lesson(for file: MatterFile) -> String? { savedLesson(file)?.text }
    public func ignoredLesson(_ file: MatterFile) -> Bool {
        guard let lesson = savedLesson(file) else { return false }
        return lesson.text == nil
    }
    private func savedLesson(_ file: MatterFile) -> TopicOrganization.Lesson? {
        guard let lesson = organization?.lessons[canonicalID(file.id)],
              lesson.fingerprint == file.organizationFingerprint else { return nil }
        return lesson
    }

    func route(_ event: MatterEvent) -> Topic? {
        guard let routes = organization?.routes, !routes.isEmpty else { return nil }
        if let route = routes[event.routingKey] { return topic(id: route.target) }
        guard let headline = event.headline, let key = MatterEvent.learningKey(topic: event.title, headline: headline) else { return nil }
        let targets = Set(routes.values.filter { $0.learnedKey == key }.map(\.target))
        guard targets.count == 1, let id = targets.first else { return nil }
        return topic(id: id)
    }

    func arranging(_ files: [MatterFile], manual: Set<UUID>) -> [MatterFile] {
        var buckets = [String: (String, [MatterEvent])]()
        for file in files {
            for var event in file.events {
                var id = file.id, name = file.title
                if let target = route(event) {
                    id = "topic:" + target.id.uuidString
                    name = target.title
                    event.title = name
                } else if let headline = event.headline, TopicMatch.conflict(name, headline),
                          manual.isDisjoint(with: event.evidenceIDs) {
                    name = headline
                    id = topic(forName: name).map { "topic:" + $0.id.uuidString } ?? "topic:" + DailyKnowledgeEngine.topicKey(name)
                    event.title = name
                }
                buckets[id, default: (name, [])].1.append(event)
            }
        }
        return buckets.map { id, bucket in
            let events = bucket.1.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.recordedAt != $1.recordedAt { return $0.recordedAt < $1.recordedAt }
                return $0.sequence == $1.sequence ? $0.id.uuidString < $1.id.uuidString : $0.sequence < $1.sequence
            }
            return MatterFile(id: id, title: bucket.0, events: events)
        }
    }
}

extension FileMemoryStore {
    public func editTopics(_ edit: TopicEdit) throws {
        var registry = state.topicRegistry
        var prefs = registry.organization ?? TopicOrganization()
        func validate(_ file: MatterFile) throws {
            guard !file.evidenceIDs.isEmpty, Set(file.evidenceIDs).isSubset(of: Set(EvidenceAccess.records(state).map(\.id))),
                  let live = MatterMemoryEngine().files(in: state).first(where: { $0.id == file.id }),
                  live.organizationFingerprint == file.organizationFingerprint else { throw CocoaError(.fileNoSuchFile) }
        }
        var changedRoutes = false
        switch edit {
        case let .pin(id, enabled):
            if enabled { prefs.pins.insert(registry.canonicalID(id)) } else { prefs.pins.remove(registry.canonicalID(id)) }
        case let .kind(id, kind): prefs.kinds[registry.canonicalID(id)] = kind
        case let .dismiss(key): prefs.dismissed.insert(CognitionHash.sha256(key))
        case .resetSuggestions: prefs.dismissed.removeAll()
        case let .helpful(key, enabled):
            if enabled { prefs.helpful.insert(CognitionHash.sha256(key)) } else { prefs.helpful.remove(CognitionHash.sha256(key)) }
        case let .removeLesson(id): prefs.lessons.removeValue(forKey: registry.canonicalID(id))
        case let .lesson(file, text):
            try validate(file)
            guard TopicListPresentation.lifecycle(for: file, registry: registry) == .done else { throw CocoaError(.fileWriteInvalidFileName) }
            let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean == nil || (1...2000).contains(clean?.count ?? 0) else { throw CocoaError(.fileWriteInvalidFileName) }
            prefs.lessons[registry.canonicalID(file.id)] = .init(text: clean, sources: Set(file.evidenceIDs), fingerprint: file.organizationFingerprint)
        case let .move(file, ids, name, remember):
            try validate(file)
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let selected = file.events.filter { ids.contains($0.id) }
            guard !ids.isEmpty, ids.count == selected.count, (2...80).contains(title.count),
                  !DailyKnowledgeEngine.topicKey(title).isEmpty, registry.topic(forName: title)?.isProject != true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let target = registry.resolveOrCreate(name: title, at: selected.map(\.date).max() ?? .now)
            guard registry.resolvedTopic(for: file)?.id != target.id, DailyKnowledgeEngine.topicKey(title) != DailyKnowledgeEngine.topicKey(file.title) else { throw CocoaError(.fileWriteInvalidFileName) }
            let categories = ReviewCategoryIndex(state: state)
            if let other = MatterMemoryEngine().files(in: state).first(where: { $0.title == target.title }) {
                let pair = Set([categories.category(for: file), categories.category(for: other)])
                guard !(pair.contains(.work) && pair.contains(.personal)) else { throw CocoaError(.fileWriteNoPermission) }
            }
            for event in selected {
                let key = remember ? event.headline.flatMap { MatterEvent.learningKey(topic: event.title, headline: $0) } : nil
                prefs.routes[event.routingKey] = .init(target: target.id, sources: Set(event.evidenceIDs), learnedKey: key)
            }
            changedRoutes = true
        case let .undoMoves(events):
            for event in events { prefs.routes.removeValue(forKey: event.routingKey) }
            changedRoutes = true
        }
        registry.organization = prefs
        state.topicRegistry = registry
        if changedRoutes {
            state.memoryKnowledge.ledgerInputStamp = nil
            let live = MatterMemoryEngine().files(in: state)
            let lookup = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            state.topicReviews.removeAll { review in
                guard let file = lookup[review.id] else { return true }
                return review.inputFingerprint != TopicReading.fingerprint(file)
            }
        }
        try persistReviewState(invalidateAnalysis: changedRoutes)
    }
}

extension TopicMatch {
    public struct Link: Identifiable, Sendable {
        public var id: String { file.id }
        public let file: MatterFile
        public let reason: String
        public let score: Int
    }

    public static func links(for file: MatterFile, files: [MatterFile], state: RecallState,
                             includeUnrelated: Bool = false) -> [Link] {
        let registry = state.topicRegistry
        let categories = ReviewCategoryIndex(state: state)
        let category = categories.category(for: file)
        let parent = registry.resolvedTopic(for: file)?.parentID
        let project = parent.flatMap { registry.topic(id: $0)?.title }
        let dependency = LocalBriefing.extractReferenceToken(from: file.latest.detail)
        let allowed = Set(EvidenceAccess.records(state).map(\.id))
        guard Set(file.evidenceIDs).isSubset(of: allowed) else { return [] }
        var result = [Link]()
        for other in files where other.id != file.id {
            guard Set(other.evidenceIDs).isSubset(of: allowed) else { continue }
            let opposite = categories.category(for: other)
            if (category == .personal && opposite == .work) || (category == .work && opposite == .personal) { continue }
            let otherParent = registry.resolvedTopic(for: other)?.parentID
            let sameProject = parent != nil && parent == otherParent
            let pair = [file.id, other.id].sorted().joined(separator: "|")
            var reason = "", score = 0
            if !registry.dismissed(pair) {
                if sameProject, let dependency, LocalBriefing.extractReferenceToken(from: other.latest.detail) == dependency {
                    reason = "同一项目的 " + dependency
                    score = 100
                } else if let shared = feature(file.title, other.title), project?.localizedCaseInsensitiveContains(shared) != true {
                    reason = "都涉及「" + shared + "」"
                    score = shared.count + (sameProject ? 5 : 0)
                }
            }
            if score > 0 || includeUnrelated { result.append(Link(file: other, reason: reason, score: score)) }
        }
        return result.sorted { $0.score == $1.score ? $0.file.latest.date > $1.file.latest.date : $0.score > $1.score }
    }

    public static func recommended(for file: MatterFile, links: [Link], state: RecallState,
                                   excluding: Set<String>) -> ExperienceHint? {
        let registry = state.topicRegistry
        guard state.experienceHintsEnabled, TopicListPresentation.lifecycle(for: file, registry: registry) == .active else { return nil }
        var best: (Int, ExperienceHint)?
        for link in links where link.score > 0 {
            let source = link.file
            guard TopicListPresentation.lifecycle(for: source, registry: registry) == .done,
                  !registry.ignoredLesson(source), source.latest.date < file.latest.date,
                  Set(source.evidenceIDs).isDisjoint(with: file.evidenceIDs),
                  source.latest.topicStage == "已完成" else { continue }
            var event = source.latest
            let lesson = registry.lesson(for: source)
            if let lesson { event.detail = lesson }
            let hint = ExperienceHint(currentID: file.id, past: event, matchingTerms: [link.reason])
            guard !hint.isDismissed(using: state.dismissedExperienceIDs + Array(excluding)) else { continue }
            let rank = link.score + (lesson == nil ? 0 : 10) + (registry.helpful(hint.id) ? 6 : 0)
            if rank > (best?.0 ?? 0) { best = (rank, hint) }
        }
        return best?.1
    }
}
