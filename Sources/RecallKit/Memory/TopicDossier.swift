import Foundation

public enum TopicKind: String, Codable, CaseIterable, Sendable {
    case engineering = "工程", product = "产品", writing = "写作", study = "学习", reflection = "思考"
    case life = "健康与生活", goal = "长期目标", general = "一般"
    public var exploratory: Bool { self == .reflection || self == .study }
    public static func infer(_ title: String) -> Self {
        let signals: [(Self, [String])] = [
            (.goal, ["长期目标", "年度目标", "五年计划"]), (.writing, ["文章", "写作", "随笔", "书稿", "译稿"]),
            (.engineering, ["接口", "仓库", "修复", "服务端", "部署", "重构", "构建", "调度", "开发"]),
            (.product, ["页面", "产品设计", "交互", "原型", "需求", "模块", "体验"]),
            (.study, ["课程", "学习", "研读", "读书", "练习", "wiki"]), (.reflection, ["反思", "思考", "认知", "观点"]),
            (.life, ["生活", "旅行", "跑步", "半马", "睡眠", "健康", "运动"])
        ]
        return signals.first { $0.1.contains(where: title.localizedCaseInsensitiveContains) }?.0 ?? .general
    }

    public var prompt: String {
        switch self {
        case .writing: "文章的主张发生了什么变化？"
        case .study: "哪些内容值得实际练习？"
        case .reflection: "我的判断发生了什么变化？"
        case .life: "这段时间有哪些变化？"
        case .goal: "离目标还差什么？"
        case .product: "哪些需求已经达成一致？"
        default: "下一步做什么？"
        }
    }
}

public enum TopicText {
    /// Prefer a whole sentence, then a clause. Mark an unavoidable hard limit explicitly.
    public static func excerpt(_ raw: String, limit: Int = 100) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 1, text.count > limit else { return text }
        let part = text.prefix(limit - 1)
        if let end = part.lastIndex(where: { "。！？!?\n；;".contains($0) }) {
            return String(part[...end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let end = part.lastIndex(where: { "，,".contains($0) }), end > part.startIndex {
            return String(part[..<end]) + "…"
        }
        return String(part) + "…"
    }

    public static func short(_ raw: String, topic: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty, text.hasPrefix(topic) {
            let rest = text.dropFirst(topic.count).trimmingCharacters(in: CharacterSet(charactersIn: " ：:，·-"))
            if !rest.isEmpty { text = rest }
        }
        return excerpt(LocalBriefing.shortText(text), limit: 60)
    }

    public static func summary(_ file: MatterFile, reading: TopicReading) -> String {
        if reading.hasUpdatedSummary { return excerpt(reading.overview, limit: 150) }
        let entry = TopicTimelineEntry(event: file.latest)
        let head = short(entry.headline, topic: file.title)
        let sentence = entry.body.components(separatedBy: CharacterSet(charactersIn: "。；\n")).first ?? ""
        let detail = sentence.replacingOccurrences(of: #"^(当天笔记记录|当天记录显示|根据当天记录)[， ]*"#, with: "", options: .regularExpression)
        if head.isEmpty || head == file.title { return excerpt(detail.isEmpty ? file.latest.detail : detail) }
        if detail.isEmpty || detail.contains(head) || head.contains(detail) || detail.hasPrefix("目前没有")
            || detail.hasPrefix("当前没有") || detail.hasPrefix("现有记录") { return head }
        return excerpt(head + (head.last == "。" ? "" : "。") + detail, limit: 140)
    }
}

public extension MatterEvent {
    var topicStage: String {
        if status == .blocked { return "受阻" }
        let text = (headline ?? "") + " " + detail
        let stage = LocalBriefing.classify(status.rawValue, text)
        if status == .completed && resultStatus == .completed { return "已完成" }
        if stage == .validation { return stage.title }
        if status == .progressed && (text.contains("开始开发") || text.contains("开发中")) { return "开发中" }
        if stage == .unconfirmed || text.range(of: "没有.{0,18}完成.{0,6}记录|尚未记录|未见.{0,8}回执|暂无.{0,8}结果|未确认|尚无.{0,8}证据", options: .regularExpression) != nil {
            return "未确认"
        }
        if stage == .local || stage == .development { return stage.title }
        if status == .completed { return "已完成" }
        if status == .explored { return "记录" }
        if text.contains("已提交") { return "已提交" }
        return stage.title
    }

    var decisionSentence: String? {
        let entry = TopicTimelineEntry(event: self)
        let lines = [entry.headline, entry.body].flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "。\n")) }
        guard let index = lines.firstIndex(where: { line in
                !line.contains("？") && !line.contains("?") &&
                line.range(of: "建议|未决定|尚未确定|待确定|是否|助手提出|可以考虑|拟改为", options: .regularExpression) == nil &&
                line.range(of: "我决定|已决定|决定采用|决定暂|决定将|确认采用|确定采用|最终选择|改用|明确要求|我要求|不再沿用|达成一致|决定取消|决定不", options: .regularExpression) != nil
            }) else { return nil }
        let choice = lines[index]
        for i in [index + 1, index - 1] where lines.indices.contains(i) {
            let reason = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if ["原因是", "因为", "为了", "这样可以", "考虑到"].contains(where: reason.hasPrefix) {
                return choice + "。" + reason
            }
        }
        return choice
    }
}

public struct TopicDossier: Sendable {
    public struct Item: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let events: [MatterEvent]
    }
    public struct Material: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let url: URL?
        public let event: MatterEvent
    }

    public let kind: TopicKind
    public let items: [Item]
    public let milestones: [MatterEvent]
    public let decisions: [MatterEvent]
    public let materials: [Material]
    public let suggestion: String?
    public let retrospective: String?

    public init(_ file: MatterFile, state: RecallState) {
        let kind = state.topicRegistry.kind(for: file)
        self.kind = kind
        var milestones = [MatterEvent](), decisions = [MatterEvent](), materials = [Material]()
        var seen = Set<String>(), choices = Set<String>()
        var groups = [String: [MatterEvent]](), names = [String: String]()
        let ids = Set(file.evidenceIDs)
        let records = Dictionary(uniqueKeysWithValues: EvidenceAccess.records(state).filter { ids.contains($0.id) }.map { ($0.id, $0) })
        for event in file.events {
            let text = event.detail
            let reference = LocalBriefing.extractReferenceToken(from: text)
            let subject = event.headline ?? event.title
            let stem = subject.replacingOccurrences(of: #"(已完成|已提交|已修复|已发布|已上线|已合并|已开始|待验收|仍待|开始开发|开发中|已通过|未完成|受阻|修复完成|待处理).*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = reference ?? (stem.count >= 3 ? stem : event.title)
            let key = DailyKnowledgeEngine.topicKey(name)
            groups[key, default: []].append(event)
            names[key] = name
            var pivotal = milestones.last?.topicStage != event.topicStage
            if let choice = event.decisionSentence, choices.insert(choice).inserted {
                decisions.append(event)
                pivotal = true
            }
            if pivotal { milestones.append(event) }
            func add(_ title: String, _ url: URL? = nil) {
                let token = url?.absoluteString ?? title
                if seen.insert(token).inserted {
                    materials.append(Material(id: token, title: title, url: url, event: event))
                }
            }
            for id in event.evidenceIDs {
                if let saved = LocalBriefing.firstSavedWebURL(in: [id], records: records),
                   let url = URL(string: saved), let host = url.host, url.user == nil, url.password == nil {
                    add(records[id]?.windowTitle ?? host, url)
                }
            }
            if let reference { add(reference) }
            if let match = text.range(of: #"(?i)(?:commit|提交)\s*[:：]?\s*[0-9a-f]{7,40}\b"#, options: .regularExpression) {
                add(String(text[match]))
            }
            if let label = ["原型", "文档", "草稿", "笔记", "对话", "文章", "报告", "脚本", "代码"].first(where: text.contains) {
                add(label + " · " + TopicText.excerpt(TopicTimelineEntry(event: event).headline, limit: 56))
            }
        }
        if milestones.last?.id != file.latest.id { milestones.append(file.latest) }
        self.milestones = milestones
        self.decisions = decisions.reversed()
        self.materials = materials.reversed()
        items = groups.map { Item(id: $0.key, title: names[$0.key] ?? file.title, events: $0.value) }
            .sorted { ($0.events.last?.date ?? .distantPast) > ($1.events.last?.date ?? .distantPast) }
        let current = file.latest
        switch current.topicStage {
        case "未确认": suggestion = "核对最近一次记录的实际结果，再决定是否继续。"
        case "待验收": suggestion = "按上次记录的场景核对实际效果。"
        case "本地提交": suggestion = "先检查这次提交的远端状态。"
        case "开发中" where file.events.contains(where: { $0.detail.contains("验收场景") }):
            suggestion = "对照已有验收场景，核对当前实现。"
        default: suggestion = nil
        }
        if TopicListPresentation.lifecycle(for: file, registry: state.topicRegistry) == .done {
            let problem = file.events.first(where: { $0.status == .blocked })?.detail ?? file.title
            let action = decisions.last?.decisionSentence ?? file.events.dropLast().last(where: { $0.status == .progressed })?.detail
            var lines = ["问题或目标 · " + TopicText.excerpt(problem)]
            if let action { lines.append("做法 · " + TopicText.excerpt(action)) }
            lines.append("结果 · " + TopicText.excerpt(current.detail))
            if let action {
                let technique = TopicText.excerpt(action, limit: 65)
                lines.append("经验候选 · 遇到类似问题时，先判断这次做法的适用条件，再尝试「" + technique + "」。")
            }
            retrospective = lines.joined(separator: "\n")
        } else { retrospective = nil }
    }
}
