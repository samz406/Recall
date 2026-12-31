import Foundation

public struct ThinkingAnalysis: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case local, unavailable, insufficient, failed, analyzed
    }
    public enum Depth: String, Codable, Sendable { case daily, weekly, monthly }
    public internal(set) var status: Status = .local
    public internal(set) var depth: Depth = .daily
    public internal(set) var lastRun: Date?
    public internal(set) var records = 0
    public internal(set) var sampled = 0
    public internal(set) var candidates = 0
    public internal(set) var rejected = 0
    public internal(set) var duplicates = 0
    public internal(set) var selected = 0
    public internal(set) var quotaLimited = false
    var lastWeek: Date?
    var lastMonth: Date?
    var fingerprint: String?
    var labels: [String: Meaning] = [:]
    var events: [Event] = []

    enum Meaning: String, Codable, Sendable {
        case opinion, decision, assumption, question, fact, task, preference, implementation, reference, assistant, uncertain
        var personal: Bool { self != .reference && self != .assistant && self != .uncertain }
        var isView: Bool { self == .opinion || self == .decision || self == .assumption }
    }

    static func key(_ ev: MemoryEvidence) -> String {
        ev.captureID.uuidString + "|" + CognitionHash.sha256(ev.sourceVersion + "|" + ThinkingEvidence.key(ev))
    }

    mutating func invalidate(_ ids: Set<UUID>) {
        let prefixes = Set(ids.map(\.uuidString))
        labels = labels.filter { !prefixes.contains(String($0.key.prefix(36))) }
        events.removeAll { event in event.id.map(ids.contains) == true }
        fingerprint = nil
    }

    public enum Action: String, Codable, Sendable {
        case visit, shown, discussed, revisited, corrected, helpful, reviewed, revised, viewShown
    }
    struct Event: Codable, Equatable, Sendable {
        let action: Action
        let date: Date
        let id: UUID?
    }
    mutating func track(_ action: Action, id: UUID? = nil, now: Date) {
        events.removeAll { $0.date < now.addingTimeInterval(-30 * 86400) }
        guard !events.contains(where: { $0.action == action && $0.id == id && Calendar.current.isDate($0.date, inSameDayAs: now) }) else { return }
        events.append(Event(action: action, date: now, id: id))
        events = Array(events.suffix(2000))
    }

    public func count(_ action: Action, now: Date = .now) -> Int {
        let recent = events.filter { $0.action == action && $0.date <= now && $0.date >= now.addingTimeInterval(-30 * 86400) }
        if action == .visit { return Set(recent.map { LocalDay($0.date) }).count }
        return Set(recent.compactMap(\.id)).count
    }

    public func rate(_ action: Action, among denominator: Action, now: Date = .now) -> String {
        let recent = events.filter { $0.date <= now && $0.date >= now.addingTimeInterval(-30 * 86400) }
        let seen = Set(recent.filter { $0.action == denominator }.compactMap(\.id))
        guard !seen.isEmpty else { return "—" }
        let acted = Set(recent.filter { $0.action == action }.compactMap(\.id))
        return "\(Int((100 * Double(seen.intersection(acted).count) / Double(seen.count)).rounded()))%"
    }

    // A model may veto an automatic inference. It cannot overwrite an explicit thinking entry or reviewed judgment.
    static func isExplicitThinkingEntry(_ view: StanceSnapshot, records: [UUID: CaptureRecord]?) -> Bool {
        guard let records, !view.evidence.isEmpty else { return false }
        let explicitModes: Set<String> = [
            CognitionThoughtInput.Mode.thoughtOrStance.rawValue,
            CognitionThoughtInput.Mode.signalAnswer.rawValue,
            CognitionThoughtInput.Mode.stanceChangeConfirmation.rawValue
        ]
        return view.evidence.contains { ev in
            guard let record = records[ev.captureID],
                  record.textOrigin == .userInput,
                  record.tags.contains("cognition") else { return false }
            return !explicitModes.isDisjoint(with: record.tags)
        }
    }

    func permits(_ view: StanceSnapshot, records: [UUID: CaptureRecord]? = nil) -> Bool {
        if view.reviewSourceID != nil || Self.isExplicitThinkingEntry(view, records: records) {
            return true
        }
        guard ThinkingEvidence.plausibleView(view.statement) else { return false }
        guard !view.originSummaryIDs.isEmpty else { return true }
        let meanings = view.evidence.compactMap { labels[Self.key($0)] }
        guard !meanings.isEmpty else { return ThinkingEvidence.hasPosition(view.statement) }
        return meanings.allSatisfy { $0.isView } && (view.kind != .decision || meanings.contains(.decision))
    }

    func permitsQuestion(_ ev: MemoryEvidence) -> Bool {
        guard !ThinkingEvidence.editorialActivity(ev.quote) else { return false }
        guard let meaning = labels[Self.key(ev)] else { return true }
        return meaning == .question || meaning.isView
    }
}

extension ThinkingEvidence {
    static func editorialActivity(_ text: String) -> Bool {
        let s = display(text)
        let pattern = #"(?:在|存入|移入|保存到).{0,5}草稿箱|(?:编辑|发布|撰写|打开|保存).{0,10}《.+》|^(?:文章|文档|标题|选题).{0,6}《.+》$|^(?:editing|saving|publishing) (?:a |the )?draft\b"#
        return s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func isExplicitReflectionQuestion(_ text: String) -> Bool {
        let s = display(text)
        let prefixPattern = #"^(?:本周|今天|近期|最近|目前|这周|现在)?(?:思考|在想|纠结|讨论|待思考|待决定|核心)的问题[：:]"#
        return s.range(of: prefixPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func isOpenQuestionFraming(_ text: String) -> Bool {
        let s = display(text)
        if isExplicitReflectionQuestion(s) {
            return true
        }
        let dilemmaPattern = #"(?:到底(?:是|用|选|要)|究竟(?:是|用|选|要)).{2,60}还是"#
        let hedgePattern = #"(?:分|看)(?:具体)?情况|还没想好|还不确定|不好说|再看看|有待观察|待定"#
        let decisivePattern = #"决定采用|决定先|最终选择|拍板|定下来"#
        if s.range(of: dilemmaPattern, options: [.regularExpression, .caseInsensitive]) != nil,
           s.range(of: hedgePattern, options: [.regularExpression, .caseInsensitive]) != nil,
           s.range(of: decisivePattern, options: [.regularExpression, .caseInsensitive]) == nil {
            return true
        }
        return false
    }

    public static func plausibleView(_ text: String) -> Bool {
        let s = display(text)
        guard acceptable(s), !editorialActivity(s), !isOpenQuestionFraming(s) else { return false }
        let metaPromptPattern = #"(?:你要|请你|麻烦你|帮我|给我|让你|用你).{0,16}(?:批评|优化|改好|改掉|重构|审查|评审|分析|看看|修一下|写一下|发挥|能力)"#
        if s.range(of: metaPromptPattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }
        let danglingTargetPattern = #"(?:砍掉|删掉|去掉|改掉|留着|保留|优化|调整)(?:这个|那个|这块|它)(?:吧|了|就行|就可以)?[。！!]*$"#
        if s.count <= 48, s.range(of: danglingTargetPattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }
        if s.hasPrefix("假设"), let clause = s.split(separator: "，").first, clause.count >= 8,
           !clause.contains("？"), !clause.contains("?") { return true }
        guard validDecision(s) else { return false }
        let pattern = #"(?:还是|或者|以及|然后|由于|因为|但是|另一种|和|或|instead of|whether| or)[。.]?$|(?:是不是|要不要|能不能|可不可以|是否可以|做什么|[？?])|^\d+[.、)]\s*|^[a-zA-Z]+_[a-zA-Z_]+ |(?:应该|大概|可能)(?:就)?是\s*(?:\d{1,2}|[一二三四五六七八九十两半]{1,3})\s*(?:点|:)|(?:去掉|改掉|改成|删掉).{0,10}(?:就行|就可以)|(?:不要|别).{0,6}(?:展示|显示|改动).{0,4}(?:吧|了)"#
        return s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// True when a stored stance snapshot should be surfaced in topic context or timelines.
    /// Explicit thinking entries and reviewed stances always pass; others must pass the quality gate.
    public static func isDisplayableStance(_ stance: StanceSnapshot, records: [UUID: CaptureRecord]? = nil) -> Bool {
        let statement = display(stance.statement)
        guard !statement.isEmpty else { return false }
        if stance.reviewSourceID != nil || ThinkingAnalysis.isExplicitThinkingEntry(stance, records: records) {
            return true
        }
        return stance.kind == .principle || plausibleView(statement)
    }

    static func hasPosition(_ text: String) -> Bool {
        let pattern = #"(?:我|我们)(?:现在|仍然|最终|更|已经|也)?(?:认为|判断|相信|预测|预计|怀疑|假设|倾向|决定|选择|打算|计划|觉得)|(?:^假设|^前提是|预计会|应该会|决定采用|决定先|最终选择|我的判断|如果.{3,40}(?:那么|就会)|这意味着|大概率|先切回)|\b(?:i|we) (?:believe|think|expect|decided|chose|plan|suspect|assume)\b"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

public enum ThinkingQuestionStyle: String, Sendable {
    case explore, decision, cognition, growth, prediction

    public init(_ question: String) {
        func has(_ pattern: String) -> Bool {
            question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if has(#"未来|将来|趋势|预测|会不会|多久后|will |forecast"#) { self = .prediction }
        else if has(#"取舍|是否应该|怎么选|如何选|要不要|选哪|还是|should (?:i|we)|choose"#) { self = .decision }
        else if has(#"提高|提升|训练|练习|养成|改进|坚持|improve|practice"#) { self = .growth }
        else if has(#"为什么|为何|机制|导致|根因|原因|why |cause"#) { self = .cognition }
        else { self = .explore }
    }

    public var prompt: String {
        switch self {
        case .explore: RecallLocalization.both("换一个场景，你会怎样回答这个问题？", "How would your answer change in another setting?")
        case .decision: RecallLocalization.both("哪个取舍会改变你的选择？还缺什么证据？", "Which trade-off might change your choice? What evidence is missing?")
        case .cognition: RecallLocalization.both("还有哪种解释也能说得通？怎样区分它们？", "What other explanation fits? How could you distinguish them?")
        case .growth: RecallLocalization.both("下次可以试哪个小改变？怎样看出它有效？", "What small change could you try and how would you measure it?")
        case .prediction: RecallLocalization.both("到什么时候，出现什么信号会让你修正预测？", "By when, and on what signal, would you revise your forecast?")
        }
    }
    public var action: String {
        switch self {
        case .explore: RecallLocalization.both("补充思路", "Add an idea")
        case .decision: RecallLocalization.both("记录取舍", "Add a trade-off")
        case .cognition: RecallLocalization.both("补充解释", "Add an explanation")
        case .growth: RecallLocalization.both("记录尝试", "Log an experiment")
        case .prediction: RecallLocalization.both("记下预测", "Note a forecast")
        }
    }
}
